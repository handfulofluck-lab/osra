import type { FamilyPurchase, Prisma } from "@prisma/client";
import { prisma } from "../db.js";
import { openStoreRef } from "../lib/entitlement.js";
import { reportUnansweredRefunds, retryUnansweredRefunds } from "./unansweredRefunds.js";
import { acknowledgeIfPending, applyPurchase, type BillingLog } from "../lib/billing/apply.js";
import { PlayUnavailable, PurchaseRejected, type PlayClient } from "../lib/billing/google.js";
import { playFromEnv } from "../routes/billing.js";

/**
 * #815: ask Google again about a purchase whose notice got lost, so a family that paid gets its plan back.
 *
 * Asked about: a purchase that should have renewed, recovered or ended by now and nothing was heard, and one
 * that another family's purchase says it replaced. The answer goes through `applyPurchase` like any notice,
 * dated from before the question, so a notice that arrives meanwhile wins.
 *
 * Only the store's own answer changes a plan. No answer, a refusal, "not found" and a reference that does not
 * open all leave the row as it is and count as unresolved.
 *
 * Refunds that still wait for Google's answer are asked about first, inside the same hourly number (osra-security#230).
 *
 * Asking is off unless `PLAY_RECHECK_ENABLED=true`. The numbers below are limits and need Karim's approval first.
 */
const HOUR_MS = 3_600_000;
const DAY_MS = 24 * HOUR_MS;
const TICK_MS = HOUR_MS;
/** Notices normally come within minutes of the paid time passing. */
export const FIRST_CHECK_MS = HOUR_MS;
/** Counted from the paid time or the store's last news, whichever is later. Longer than a hold (60 days) or a pause (3 months). */
export const LAST_CHECK_MS = 100 * DAY_MS;
export const MAX_PER_RUN = 100;
/** Google is down rather than one purchase odd: the rest wait for the next run. */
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

function dueRows(now: Date): Prisma.FamilyPurchaseWhereInput {
  const anHourAgo = { lte: new Date(now.getTime() - FIRST_CHECK_MS) };
  const recent = { gt: new Date(now.getTime() - LAST_CHECK_MS) };
  const overdue = { nextCheckAt: null, expiresAt: anHourAgo, storeNewsAt: anHourAgo };
  return {
    source: "google_play",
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

export async function runBillingRecheck(play: PlayClient, clock: () => Date = () => new Date(), log: BillingLog = logLine): Promise<RecheckRun> {
  const run: RecheckRun = { asked: 0, repaired: 0, unchanged: 0, unresolved: 0 };
  const refunds = await retryUnansweredRefunds(play, clock, log, MAX_PER_RUN);
  if (refunds.playDown) return run;
  const rows = await prisma.familyPurchase.findMany({
    where: dueRows(clock()),
    orderBy: { nextCheckAt: { sort: "asc", nulls: "first" } },
    take: MAX_PER_RUN - refunds.asked,
  });
  let failures = 0;
  for (const row of rows) {
    if (failures >= MAX_FAILURES_IN_A_ROW) break;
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
      const purchase = await play.verifySubscription(storeRef);
      const state = await applyPurchase("google_play", purchase, row.familyId, "recheck", askedAt.toISOString(), log);
      await acknowledgeIfPending(play, purchase, state, "recheck", log);
      const after = await prisma.familyPurchase.findUnique({ where: { id: row.id } });
      const changed = after?.status !== row.status || after?.expiresAt?.getTime() !== row.expiresAt?.getTime();
      run[changed ? "repaired" : "unchanged"]++;
      failures = 0;
      // Back in step with the store: nothing to ask until its paid time passes again.
      if (after?.expiresAt && after.expiresAt > askedAt) {
        await prisma.familyPurchase.updateMany({ where: { id: row.id, nextCheckAt: next }, data: { nextCheckAt: null } });
      }
    } catch (err) {
      run.unresolved++;
      failures = err instanceof PlayUnavailable ? failures + 1 : 0;
      log("billing.recheck.unresolved", { familyId: row.familyId, ref: row.storeRefHash, reason: reasonOf(err) });
    }
  }
  if (rows.length > 0) log("billing.recheck", { ...run });
  return run;
}

class Unresolved extends Error {
  constructor(readonly reason: string) {
    super(reason);
  }
}

/** Never the error's own text: a network or database error can carry what was sent. */
function reasonOf(err: unknown): string {
  if (err instanceof PlayUnavailable || err instanceof PurchaseRejected || err instanceof Unresolved) return err.reason.split(":")[0];
  return "error";
}

let timer: NodeJS.Timeout | null = null;

export function startBillingRecheckScheduler(env: NodeJS.ProcessEnv = process.env): void {
  if (env.JOBS_ENABLED === "0" || env.NODE_ENV === "test") return;
  if (timer) return;
  const tick = async () => {
    try {
      // Also with the switch off, and before asking: an unanswered refund must be known after a day.
      await reportUnansweredRefunds(new Date(), logLine);
      const play = env.PLAY_RECHECK_ENABLED === "true" ? await playFromEnv(logLine) : null;
      if (play) await runBillingRecheck(play);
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
