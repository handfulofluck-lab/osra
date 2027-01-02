/**
 * #2024: the server's word on whether a family's protection is paused because a payment failed or its plan ended. This
 * module alone changes it. A pause needs the store's own statement that a subscription is on hold, paused or over, or
 * the end of OSRA's own free trial (#2484). Any other date that passed, an answer that is missing or a store that is down never leads to one.
 */
import type { FamilyPurchase, Prisma, ServicePause } from "@prisma/client";
import { prisma } from "../db.js";
import { TRIAL_DAYS } from "./trial.js";

/** A plan that no store sold: a grant of the team, or the free days (#2484). */
export const WITHOUT_STORE = ["grant", "trial"] as const;
export const withoutStore = (source: string): source is (typeof WITHOUT_STORE)[number] => (WITHOUT_STORE as readonly string[]).includes(source);

type Purchase = Pick<FamilyPurchase, "source" | "status" | "periodStartedAt" | "expiresAt" | "endedAt" | "autoRenews" | "lastVerifiedAt" | "storeRefHash">;

export type PauseReason = "payment" | "store_paused" | "ended";
export interface Hold<T extends Purchase = Purchase> {
  row: T;
  reason: PauseReason;
  /** When the plan ends or ended. Only for `ended`. */
  endsAt: Date | null;
}

/**
 * Whether this purchase keeps the family protected. The store said "paid" or "grace" last, so it does, also past its
 * date: a renewal notice may be lost (#815). An admin grant and the free days have no store behind them, so their own
 * date counts.
 */
function keepsRunning(row: Purchase, now: Date): boolean {
  if (row.status !== "active" && row.status !== "grace") return false;
  return !withoutStore(row.source) || (row.expiresAt !== null && now < row.expiresAt);
}

/** The free days last at least as long as promised. No store confirms a trial's end, so a row that says less is a fault, and nobody is warned or paused for it. */
const plausibleTrial = (row: Purchase): boolean =>
  row.periodStartedAt !== null && row.expiresAt !== null && row.expiresAt.getTime() - row.periodStartedAt.getTime() >= TRIAL_DAYS * 24 * 60 * 60_000;

/** #2484: a trial that no purchase ended. Asked only once nothing protects the family any more, so its days are over. */
const trialRanOut = (row: Purchase): boolean => row.source === "trial" && row.status === "active" && plausibleTrial(row);

/** The first warning about a trial comes this long before its end, the same as in the parents' app. */
export const TRIAL_WARNING_MS = 7 * 24 * 60 * 60_000;

/** Karim's switch. With it off every family is running, whatever a row says. */
export const servicePauseEnabled = (env: NodeJS.ProcessEnv = process.env): boolean => env.PLAN_PAUSE_ENABLED === "true";

type Of = { familyId: string } | { childId: string };

/** [db]: the transaction the caller is in, so the question needs no second connection. */
export async function serviceOf(of: Of, db: Pick<Prisma.TransactionClient, "servicePause"> = prisma): Promise<ServicePause | null> {
  if (!servicePauseEnabled()) return null;
  const where = "familyId" in of ? of : { family: { children: { some: { id: of.childId } } } };
  return (await db.servicePause.findFirst({ where })) ?? null;
}

export const isPaused = async (of: Of, db?: Pick<Prisma.TransactionClient, "servicePause">): Promise<boolean> => (await serviceOf(of, db))?.state === "paused";

/**
 * What the parents' app says about protection. The plan's status is not enough: after a failed payment the devices stay
 * protected until the announced time. A device not seen since `resumed_at` may not be protected again yet.
 */
export async function serviceForParents(familyId: string) {
  const service = await serviceOf({ familyId });
  const paused = service?.state === "paused";
  return {
    service: paused ? ("paused" as const) : ("running" as const),
    pauses_at: (!paused && service?.warnedAt && service.pausesAt?.toISOString()) || null,
    resumed_at: (!paused && service?.lastPausedAt && service.since.toISOString()) || null,
  };
}

const latest = <T>(rows: T[], at: (row: T) => Date): T | undefined => [...rows].sort((a, b) => at(b).getTime() - at(a).getTime())[0];
/** The store said that the plan is over. A plan that was replaced, or never began, is not. */
export const OVER = ["expired", "revoked", "refunded"];
const endOf = (row: Purchase): Date => row.endedAt ?? row.lastVerifiedAt;

/** The purchase that a pause would rest on, or null when the family stays protected. */
export function holdOf<T extends Purchase>(rows: T[], now: Date): Hold<T> | null {
  if (rows.some((row) => keepsRunning(row, now))) return null;
  const bought = rows.filter((row) => row.source !== "grant");
  // One that a payment can still save comes first: the parent has to repair it, not buy a second one.
  const held = latest(bought.filter((row) => row.status === "on_hold" || row.status === "paused"), (row) => row.lastVerifiedAt);
  if (held) return { row: held, reason: held.status === "paused" ? "store_paused" : "payment", endsAt: null };
  const end = (row: T): Date => (trialRanOut(row) ? row.expiresAt! : endOf(row));
  const over = latest(bought.filter((row) => OVER.includes(row.status) || trialRanOut(row)), end);
  return over ? { row: over, reason: "ended", endsAt: end(over) } : null;
}

/** A plan that is still on and that the store will not renew, when nothing else keeps the family protected after it. */
export function endingOf<T extends Purchase>(rows: T[], now: Date): Hold<T> | null {
  const keepers = rows.filter((row) => keepsRunning(row, now));
  if (keepers.some((row) => row.source === "grant" || row.status !== "active" || row.autoRenews || !row.expiresAt)) return null;
  const last = latest(keepers, (row) => row.expiresAt!);
  // Every trial ends, so saying it on the first day would warn nobody.
  if (!last || (last.source === "trial" && (!plausibleTrial(last) || last.expiresAt!.getTime() - now.getTime() > TRIAL_WARNING_MS))) return null;
  return { row: last, reason: "ended", endsAt: last.expiresAt };
}

const NO_PLAN = { pausesAt: null, warnedAt: null, source: null, storeRefHash: null, reason: null, reminded: false };

/** The store only repeats that this plan ends: what was announced for its end stands. */
export async function endStillAnnounced(tx: Prisma.TransactionClient, familyId: string, storeRefHash: string): Promise<boolean> {
  return (await tx.servicePause.count({ where: { familyId, state: "running", reason: "ended", storeRefHash, pausesAt: { not: null } } })) === 1;
}

/** Protection starts again, or an announced pause is off. `false` when there was nothing to end. */
export async function resumeService(tx: Prisma.TransactionClient, familyId: string, now: Date, excusedRef: string | null = null): Promise<boolean> {
  const row = await tx.servicePause.findUnique({ where: { familyId } });
  if (!row) return false;
  await tx.pauseWarning.deleteMany({ where: { familyId } });
  const paused = row.state === "paused";
  await tx.servicePause.update({
    where: { familyId },
    data: { ...NO_PLAN, excusedRef, ...(paused ? { state: "running", version: { increment: 1 }, since: now } : {}) },
  });
  return paused || row.pausesAt !== null;
}

/** Announce a pause, or move it. Every parent is warned anew. `reminded: false` means that one more warning follows. */
export async function planPause(tx: Prisma.TransactionClient, familyId: string, { row, reason }: Hold, pausesAt: Date, reminded: boolean, now: Date): Promise<ServicePause> {
  const plan = { pausesAt, warnedAt: null, source: row.source, storeRefHash: row.storeRefHash, reason, reminded };
  await tx.pauseWarning.deleteMany({ where: { familyId } });
  return tx.servicePause.upsert({ where: { familyId }, create: { familyId, since: now, ...plan }, update: plan });
}

/** Begin the announced pause, unless a payment, a new announcement or another server got there first. */
export async function beginPause(tx: Prisma.TransactionClient, announced: ServicePause, now: Date): Promise<boolean> {
  const rows = await tx.familyPurchase.findMany({ where: { familyId: announced.familyId } });
  const hold = holdOf(rows, now);
  // Another reason needs its own words first.
  if (!hold || hold.row.storeRefHash !== announced.storeRefHash || hold.reason !== announced.reason) return false;
  const { count } = await tx.servicePause.updateMany({
    where: { familyId: announced.familyId, state: "running", version: announced.version, pausesAt: announced.pausesAt, warnedAt: { not: null } },
    data: { state: "paused", version: { increment: 1 }, since: now, lastPausedAt: now, pausesAt: null },
  });
  return count === 1;
}
