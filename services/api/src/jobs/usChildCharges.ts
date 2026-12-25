import type { FamilyCharge, Prisma } from "@prisma/client";
import { prisma } from "../db.js";
import { AppStoreUnavailable } from "../lib/billing/apple.js";
import type { BillingLog } from "../lib/billing/apply.js";
import type { StoreCharge } from "../lib/billing/charge.js";
import { PlayUnavailable, PurchaseRejected } from "../lib/billing/google.js";
import { usChargeEmail } from "../lib/email/usConsentEmails.js";
import { hashStoreRef, isGranting, openStoreRef, type EntitlementState } from "../lib/entitlement.js";
import { familyZone, releaseGatesEnforced, usConsentStepOn, usConsentText } from "../lib/marketGate.js";
import { decryptSecret, encryptSecret } from "../lib/secretVault.js";
import { completeUsConsents, emailAccepted, firstUsAgreement } from "../lib/usChildConsent.js";
import { playFromEnv } from "../routes/billing.js";
import { statusReaderFromEnv } from "../routes/billingApple.js";

/**
 * #1477: reads what the store charged a family with a US child under 13, tells the owner by email, and completes the
 * consent that waited for it (`lib/usChildConsent.ts`). It goes on after that: the law asks for a notice of every charge.
 *
 * One `FamilyCharge` per paid period. Only a period that is not in the table yet is asked about, so a family costs the
 * store one or two questions per renewal. Each charge gets one verdict for good:
 * - `counts`: real money, taken after the parent agreed to the first notice. The only one that is emailed.
 * - `before_notice`, `free` (a trial, or nothing charged), `test`, `refunded`: does not count.
 * - `not_needed`: the family has no such child now, so the store is not asked.
 * - `missed`: the plan ended or moved on before the store answered. Logged, because a charge went unannounced.
 *
 * Runs on every server; a charge is claimed before it is worked on. A log line holds the store, a verdict, counts and
 * fixed reasons, never a purchase, an amount or an error text.
 *
 * The numbers below are limits and need Karim's approval before the step is switched on.
 */
const MINUTE_MS = 60_000;
const TICK_MS = MINUTE_MS;
const MAX_PER_RUN = 100;
const MAX_WAIT_MINUTES = 60;
/** The store is down rather than one purchase odd: its other charges wait for the next run. */
const MAX_FAILURES_IN_A_ROW = 3;

type ChargeSource = "google_play" | "app_store";
export type ChargeReaders = Partial<Record<ChargeSource, (storeRef: string) => Promise<StoreCharge | undefined>>>;

const logLine: BillingLog = (event, fields) => console.log(JSON.stringify({ event, ...fields }));

class Unresolved extends Error {
  constructor(readonly reason: string) {
    super(reason);
  }
}

function reasonOf(err: unknown): string {
  if (err instanceof PlayUnavailable || err instanceof AppStoreUnavailable || err instanceof PurchaseRejected || err instanceof Unresolved) return err.reason.split(":")[0];
  return "error";
}

/** Remember every paid period we have not looked at, for families in which a parent agreed to a notice. */
async function findNewCharges(familyId: string | undefined, now: Date): Promise<void> {
  const found = await prisma.$queryRaw<Array<{ familyId: string; source: string; storeRefHash: string; periodRefHash: string }>>`
    SELECT p."family_id" AS "familyId", p."source", p."store_ref" AS "storeRefHash", p."period_ref" AS "periodRefHash"
    FROM "family_purchases" p
    WHERE p."source" IN ('google_play', 'app_store') AND p."status" IN ('active', 'grace')
      AND p."period_ref" IS NOT NULL AND p."store_ref_enc" IS NOT NULL
      AND (${familyId ?? null}::text IS NULL OR p."family_id" = ${familyId ?? null}::text)
      AND EXISTS (
        SELECT 1 FROM "us_child_consents" u JOIN "Child" c ON c."id" = u."child_id"
        WHERE c."familyId" = p."family_id" AND u."agreed_at" IS NOT NULL AND u."withdrawn_at" IS NULL)
      AND NOT EXISTS (SELECT 1 FROM "family_charges" f WHERE f."source" = p."source" AND f."period_ref" = p."period_ref")
    ORDER BY p."last_verified_at"
    LIMIT ${MAX_PER_RUN}`;
  if (found.length > 0) {
    await prisma.familyCharge.createMany({ data: found.map((row) => ({ ...row, nextTryAt: now })), skipDuplicates: true });
  }
}

export interface ChargeRun { settled: number; unresolved: number; completed: number }

export async function runUsChildCharges(
  readers: ChargeReaders, options: { familyId?: string; now?: () => Date; log?: BillingLog } = {},
): Promise<ChargeRun> {
  const { familyId, now = () => new Date(), log = logLine } = options;
  const run: ChargeRun = { settled: 0, unresolved: 0, completed: 0 };
  if (!usConsentStepOn()) return run;
  await findNewCharges(familyId, now());
  const due = await prisma.familyCharge.findMany({
    where: { nextTryAt: { lte: now() }, ...(familyId ? { familyId } : {}) },
    orderBy: { nextTryAt: "asc" },
    take: MAX_PER_RUN,
  });
  const failures: Record<string, number> = {};
  for (const charge of due) {
    if ((failures[charge.source] ?? 0) >= MAX_FAILURES_IN_A_ROW) continue;
    // 1, 2, 4 minutes and so on, at most an hour. Claimed before asking, so another server or a crash waits its turn.
    const wait = Math.min(2 ** charge.tries, MAX_WAIT_MINUTES) * MINUTE_MS;
    const claim = await prisma.familyCharge.updateMany({
      where: { id: charge.id, nextTryAt: charge.nextTryAt, tries: charge.tries },
      data: { nextTryAt: new Date(now().getTime() + wait), tries: { increment: 1 } },
    });
    if (claim.count !== 1) continue;
    try {
      const verdict = await settle(charge, readers);
      log("us_child_charge.settled", { source: charge.source, verdict });
      run.settled += 1;
      failures[charge.source] = 0;
    } catch (err) {
      run.unresolved += 1;
      const down = err instanceof PlayUnavailable || err instanceof AppStoreUnavailable;
      failures[charge.source] = down ? (failures[charge.source] ?? 0) + 1 : 0;
      log("us_child_charge.unresolved", { source: charge.source, tries: charge.tries + 1, reason: reasonOf(err) });
    }
  }
  run.completed = await completeUsConsents(familyId);
  if (run.completed > 0) log("us_child_consent.completed", { count: run.completed });
  return run;
}

const FAMILY_SELECT = {
  region: true,
  timezone: true,
  timezoneSource: true,
  parents: { where: { role: "owner" }, select: { email: true, displayName: true }, take: 1 },
} satisfies Prisma.FamilySelect;

/** Decide one charge and send its email. Throws [Unresolved] or the store's error when it has to be tried again. */
async function settle(charge: FamilyCharge, readers: ChargeReaders): Promise<string> {
  const finish = async (verdict: string) => {
    await prisma.familyCharge.update({ where: { id: charge.id }, data: { verdict, nextTryAt: null } });
    return verdict;
  };
  const [family, plan] = await Promise.all([
    prisma.family.findUniqueOrThrow({ where: { id: charge.familyId }, select: FAMILY_SELECT }),
    prisma.familyPurchase.findUnique({ where: { source_storeRefHash: { source: charge.source, storeRefHash: charge.storeRefHash } } }),
  ]);
  let paid = charge;
  if (charge.verdict === "unread") {
    const agreedAt = await firstUsAgreement(charge.familyId);
    if (!agreedAt) return finish("not_needed");
    if (!plan || plan.periodRefHash !== charge.periodRefHash || !isGranting(plan.status as EntitlementState)) return finish("missed");
    const storeRef = openStoreRef(plan);
    const read = readers[charge.source as ChargeSource];
    if (!storeRef) throw new Unresolved("reference_unreadable");
    if (!read) throw new Unresolved("store_not_configured");
    const answer = await read(storeRef);
    if (!answer) throw new Unresolved("no_charge_in_answer");
    // The store is already at a later period. Its notice is on the way, and moves the plan on.
    if (hashStoreRef(answer.ref) !== charge.periodRefHash) throw new Unresolved("another_period");
    if (answer.state === "waiting") throw new Unresolved("not_charged_yet");
    const refunds = await prisma.refundedPurchase.count({
      where: { source: charge.source, storeRefHash: { in: [charge.storeRefHash, charge.periodRefHash] }, reversed: false },
    });
    const verdict = judgeCharge(answer, agreedAt, refunds > 0);
    paid = await prisma.familyCharge.update({
      where: { id: charge.id },
      data: {
        verdict, productId: plan.productId, amount: answer.amount, currency: answer.currency, chargedAt: new Date(answer.chargedAt),
        orderRefEnc: encryptSecret(answer.ref),
        ...(verdict === "counts" ? {} : { nextTryAt: null }),
      },
    });
    if (verdict !== "counts") return verdict;
  }
  const text = usConsentText();
  const owner = family.parents[0];
  if (!text || !owner) throw new Unresolved("nobody_to_tell");
  const day = dayIn(familyZone(family) ?? "UTC");
  const sent = await emailAccepted({
    ...usChargeEmail(owner.email, text, {
      parentName: owner.displayName?.trim() || owner.email,
      amount: money(paid.amount!, paid.currency!),
      store: STORE_NAMES[paid.source as ChargeSource],
      date: day(paid.chargedAt!),
      ...planWords(paid.productId!),
      renewalDate: plan?.autoRenews && plan.expiresAt ? day(plan.expiresAt) : null,
      orderNumber: decryptSecret(paid.orderRefEnc),
    }),
    idempotencyKey: `us-child-charge-${paid.id}`,
  });
  if (!sent) throw new Unresolved("email_not_accepted");
  await prisma.familyCharge.update({ where: { id: paid.id }, data: { emailedAt: new Date(), messageId: sent.id, nextTryAt: null } });
  return "counts";
}

/** What a charge the store reported is worth. `enforced`: only real money counts where real families are. */
export function judgeCharge(answer: StoreCharge, agreedAt: Date, refunded: boolean, enforced = releaseGatesEnforced()): "counts" | "test" | "free" | "refunded" | "before_notice" {
  if (answer.test && enforced) return "test";
  if (answer.trial || Number(answer.amount) === 0) return "free";
  if (answer.state === "refunded" || refunded) return "refunded";
  return Date.parse(answer.chargedAt) > agreedAt.getTime() ? "counts" : "before_notice";
}

// The email is one legal text in English (`usConsentText.ts`), so what is filled in is English too.
const STORE_NAMES: Record<ChargeSource, string> = { google_play: "Google Play", app_store: "App Store" };
const PERIODS: Record<string, string> = { "com.osratech.family.monthly": "monthly", "com.osratech.family.yearly": "yearly" };

function planWords(productId: string): { plan: string; period: string } {
  const period = PERIODS[productId];
  // An unknown product must not reach a parent as its internal id, nor be guessed.
  if (!period) throw new Unresolved("unknown_product");
  return { plan: "OSRA Family", period };
}

const money = (amount: string, currency: string) => new Intl.NumberFormat("en-US", { style: "currency", currency }).format(Number(amount));
const dayIn = (timeZone: string) => (date: Date) => new Intl.DateTimeFormat("en-US", { dateStyle: "long", timeZone }).format(date);

export async function chargeReadersFromEnv(log: BillingLog = logLine): Promise<ChargeReaders> {
  const readers: ChargeReaders = {};
  const play = await playFromEnv(log).catch(() => null);
  if (play) readers.google_play = (storeRef) => play.readCharge(storeRef);
  const apple = statusReaderFromEnv();
  if (apple) readers.app_store = async (storeRef) => (await apple(storeRef)).charge;
  return readers;
}

/** Right after a parent paid, so they don't wait for the next tick. The claim keeps it from asking the store twice. */
export function settleUsChargesSoon(familyId: string): void {
  void chargeReadersFromEnv()
    .then((readers) => runUsChildCharges(readers, { familyId }))
    .catch((err: unknown) => console.error("[us-child-charges] run failed", (err as Error).name));
}

let timer: NodeJS.Timeout | null = null;
let running = false;

export function startUsChildChargesScheduler(env: NodeJS.ProcessEnv = process.env): void {
  if (env.JOBS_ENABLED === "0" || env.NODE_ENV === "test" || !usConsentStepOn(env) || timer) return;
  const tick = async () => {
    if (running) return;
    running = true;
    try {
      await runUsChildCharges(await chargeReadersFromEnv());
    } catch (err) {
      console.error("[us-child-charges] run failed", (err as Error).name);
    } finally {
      running = false;
    }
  };
  timer = setInterval(() => void tick(), TICK_MS);
  timer.unref();
  void tick();
}

export function stopUsChildChargesScheduler(): void {
  if (timer) clearInterval(timer);
  timer = null;
}
