import type { FamilyPurchase, Prisma } from "@prisma/client";
import { prisma } from "../db.js";
import { AnswerOvertaken, openStoreRef } from "../lib/entitlement.js";
import { reportUnansweredRefunds, retryUnansweredRefunds } from "./unansweredRefunds.js";
import { acknowledgeIfPending, applyPurchase, effectiveAt, refundAppStorePurchase, storeFailureReason, type BillingLog } from "../lib/billing/apply.js";
import { AppStoreUnavailable } from "../lib/billing/apple.js";
import { PlayUnavailable, type PlayClient, type VerifiedPurchase } from "../lib/billing/google.js";
import { playFromEnv } from "../routes/billing.js";
import { statusReaderFromEnv } from "../routes/billingApple.js";

/**
 * #815: ask the store again about a purchase whose notice got lost, so a family that paid gets its plan back.
 *
 * Asked about: a purchase that should have renewed, recovered or ended by now and nothing was heard, and one
 * that another family's purchase says it replaced. The answer goes through `applyPurchase` like any notice, but
 * counts only while the row is as this job claimed it, so a notice that arrives meanwhile wins.
 *
 * Only the store's own answer changes a plan. No answer, a refusal, "not found" and a reference that does not
 * open all leave the row as it is and count as unresolved.
 *
 * Refunds that still wait for Google's answer are asked about first, inside the same hourly number (osra-security#230).
 *
 * Asking is off unless `PLAY_RECHECK_ENABLED=true` or `APPLE_RECHECK_ENABLED=true`, each for its own store, and Karim
 * has to agree before either goes on. Karim agreed to the hourly number, 100 for both stores together, on 30 Dec 2026
 * (osra#617). Changing a number here needs a new agreement.
 */
const HOUR_MS = 3_600_000;
const DAY_MS = 24 * HOUR_MS;
const TICK_MS = HOUR_MS;
/** Notices normally come within minutes of the paid time passing. */
export const FIRST_CHECK_MS = HOUR_MS;
/** Counted from the paid time or the store's last news, whichever is later. Longer than a hold (60 days) or a pause (3 months). */
export const LAST_CHECK_MS = 100 * DAY_MS;
export const MAX_PER_RUN = 100;
/** The store is down rather than one purchase odd: its other purchases wait for the next run. */
const MAX_FAILURES_IN_A_ROW = 3;

export interface RecheckRun {
  asked: number;
  /** The store's answer changed the state or the date. */
  repaired: number;
  unchanged: number;
  unresolved: number;
}

const logLine: BillingLog = (event, fields) => console.log(JSON.stringify({ event, ...fields }));

/**
 * The gap grows with the silence, so it doubles: 1, 2, 4 hours and so on, at most a day. Silence counts from the
 * paid time or the store's last news, whichever is later.
 */
function nextCheck(row: FamilyPurchase, now: Date): Date {
  const silence = now.getTime() - Math.max(row.expiresAt?.getTime() ?? 0, row.storeNewsAt?.getTime() ?? 0);
  return new Date(now.getTime() + (silence > 0 ? Math.min(Math.max(silence, FIRST_CHECK_MS), DAY_MS) : DAY_MS));
}

/** The stores this process may ask. Apple's part is one read; Google also waits to hear that a plan was delivered. */
export interface RecheckStores {
  google_play?: PlayClient;
  app_store?: (storeRef: string) => Promise<VerifiedPurchase>;
}

function dueRows(now: Date, source: string): Prisma.FamilyPurchaseWhereInput {
  const anHourAgo = { lte: new Date(now.getTime() - FIRST_CHECK_MS) };
  const recent = { gt: new Date(now.getTime() - LAST_CHECK_MS) };
  const overdue = { nextCheckAt: null, expiresAt: anHourAgo, storeNewsAt: anHourAgo };
  return {
    source,
    storeRefEnc: { not: null },
    AND: [
      // Both, because a yearly plan has no news for most of its year.
      { OR: [{ expiresAt: recent }, { storeNewsAt: recent }] },
      {
        OR: [
          { nextCheckAt: { lte: now }, status: { in: ["active", "grace", "on_hold", "paused"] } },
          { ...overdue, status: { in: ["grace", "on_hold", "paused"] } },
          { ...overdue, status: "active", autoRenews: true },
        ],
      },
    ],
  };
}

export async function runBillingRecheck(stores: RecheckStores, clock: () => Date = () => new Date(), log: BillingLog = logLine): Promise<RecheckRun> {
  const run: RecheckRun = { asked: 0, repaired: 0, unchanged: 0, unresolved: 0 };
  // Half at most for the refunds that wait, so they never take the whole hour from Apple.
  const refunds = stores.google_play
    ? await retryUnansweredRefunds(stores.google_play, clock, log, stores.app_store ? MAX_PER_RUN / 2 : MAX_PER_RUN)
    : { asked: 0, playDown: false };
  // Google is down: its other purchases wait for the next hour too, and Apple is still asked.
  const sources = (Object.keys(stores) as Array<keyof RecheckStores>)
    .filter((source) => stores[source] && (source !== "google_play" || !refunds.playDown));
  const due = await Promise.all(sources.map((source) => prisma.familyPurchase.findMany({
    where: dueRows(clock(), source),
    orderBy: { nextCheckAt: { sort: "asc", nulls: "first" } },
    take: MAX_PER_RUN,
  })));
  // In turn, one of each store, so a long queue in one never takes the whole hour from the other.
  const rows = due.flatMap((list) => list.map((row, turn) => ({ row, turn })))
    .sort((a, b) => a.turn - b.turn).slice(0, MAX_PER_RUN - refunds.asked).map(({ row }) => row);
  const failures: Record<string, number> = {};
  for (const row of rows) {
    if ((failures[row.source] ?? 0) >= MAX_FAILURES_IN_A_ROW) continue;
    const askedAt = clock();
    const next = nextCheck(row, askedAt);
    // Claimed before asking: another server sees the new time, and a row that always fails waits its turn.
    const claim = await prisma.familyPurchase.updateMany({
      where: { id: row.id, nextCheckAt: row.nextCheckAt, lastVerifiedAt: row.lastVerifiedAt },
      data: { nextCheckAt: next },
    });
    if (claim.count !== 1) continue;
    try {
      const storeRef = openStoreRef(row);
      if (storeRef === null) throw new Unresolved("reference_unreadable");
      run.asked++;
      await askStore(stores, { ...row, nextCheckAt: next }, storeRef, askedAt, log);
      const after = await prisma.familyPurchase.findUnique({ where: { id: row.id } });
      const changed = after?.status !== row.status || after?.expiresAt?.getTime() !== row.expiresAt?.getTime();
      run[changed ? "repaired" : "unchanged"]++;
      failures[row.source] = 0;
      // Back in step with the store: nothing to ask until its paid time passes again.
      if (after?.expiresAt && after.expiresAt > askedAt) {
        await prisma.familyPurchase.updateMany({ where: { id: row.id, nextCheckAt: next }, data: { nextCheckAt: null } });
      }
    } catch (err) {
      if (err instanceof AnswerOvertaken) {
        run.unchanged++;
        failures[row.source] = 0;
        continue;
      }
      run.unresolved++;
      const down = err instanceof PlayUnavailable || err instanceof AppStoreUnavailable;
      failures[row.source] = down ? (failures[row.source] ?? 0) + 1 : 0;
      log("billing.recheck.unresolved", { source: row.source, familyId: row.familyId, ref: row.storeRefHash, reason: err instanceof Unresolved ? err.reason : storeFailureReason(err) });
    }
  }
  if (rows.length > 0) log("billing.recheck", { ...run });
  return run;
}

/** One question about one purchase, outside the hourly run. Its answer is applied; no answer throws. */
export async function askAgain(stores: RecheckStores, row: FamilyPurchase, now: Date, log: BillingLog): Promise<void> {
  const storeRef = openStoreRef(row);
  if (storeRef === null) throw new Unresolved("reference_unreadable");
  if (!stores[row.source as keyof RecheckStores]) throw new Unresolved("store_not_asked");
  await askStore(stores, row, storeRef, now, log);
}

/** [row] is the row as this job claimed it: the answer counts only while it is still so. */
async function askStore(stores: RecheckStores, row: FamilyPurchase, storeRef: string, askedAt: Date, log: BillingLog): Promise<void> {
  const at = askedAt.toISOString();
  if (row.source === "app_store" && stores.app_store) {
    const purchase = await stores.app_store(storeRef);
    if (purchase.state !== "refunded") {
      await applyPurchase("app_store", purchase, row.familyId, "recheck", at, log, { ifStill: row });
      return;
    }
    // A refund is remembered for its period, the same as when Apple's notice says it. Dated by the refund itself, so
    // it never outranks a reversal that came after it.
    await refundAppStorePurchase(purchase, effectiveAt(purchase.refundedAt, askedAt.getTime()), "recheck", row);
  } else if (row.source === "google_play" && stores.google_play) {
    const purchase = await stores.google_play.verifySubscription(storeRef);
    const state = await applyPurchase("google_play", purchase, row.familyId, "recheck", at, log, { ifStill: row });
    await acknowledgeIfPending(stores.google_play, purchase, state, "recheck", log);
  }
}

class Unresolved extends Error {
  constructor(readonly reason: string) {
    super(reason);
  }
}

/** Only the stores whose switch is on, and only where this server can ask. */
export async function recheckStoresFromEnv(env: NodeJS.ProcessEnv): Promise<RecheckStores> {
  const stores: RecheckStores = {};
  if (env.PLAY_RECHECK_ENABLED === "true") {
    await playFromEnv(logLine).then((play) => { if (play) stores.google_play = play; }, () => logLine("billing.recheck.play_not_ready"));
  }
  const reader = env.APPLE_RECHECK_ENABLED === "true" ? statusReaderFromEnv() : null;
  if (reader) stores.app_store = reader;
  return stores;
}

let timer: NodeJS.Timeout | null = null;

export function startBillingRecheckScheduler(env: NodeJS.ProcessEnv = process.env): void {
  if (env.JOBS_ENABLED === "0" || env.NODE_ENV === "test") return;
  if (timer) return;
  const tick = async () => {
    try {
      // Also with the switches off, and before asking: an unanswered refund must be known after a day.
      await reportUnansweredRefunds(new Date(), logLine);
      const stores = await recheckStoresFromEnv(env);
      if (Object.keys(stores).length > 0) await runBillingRecheck(stores);
    } catch (err) {
      console.error("[billing-recheck] run failed", (err as Error).name);
    }
  };
  timer = setInterval(() => void tick(), TICK_MS);
  timer.unref();
  console.log(`[billing-recheck] scheduler started (tick=${TICK_MS / 60_000}m)`);
}

export function stopBillingRecheckScheduler(): void {
  if (timer) clearInterval(timer);
  timer = null;
}
