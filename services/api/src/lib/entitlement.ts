/**
 * ADR-0041 D1/D2: the billing routes describe a verified store outcome; this module owns its durable
 * family-plan representation. A raw purchase reference is never logged. Rows are found by its hash; an encrypted
 * copy is kept only to ask the store again (#815).
 */
import { createHash, randomBytes } from "node:crypto";
import { Prisma, type FamilyPurchase } from "@prisma/client";
import { prisma } from "../db.js";
import { announceService } from "./pausedDevices.js";
import { endStillAnnounced, resumeService, withoutStore } from "./servicePause.js";
import { decryptSecret, encryptSecret, isEncryptedSecret } from "./secretVault.js";

/** `grant` is an admin-created finite period, not a store purchase. */
export type EntitlementSource = "google_play" | "app_store" | "web" | "grant" | "trial";
/** The family has the plan. */
export type GrantingState = "active" | "grace";
/**
 * The family still owns the subscription but has no plan until the store takes a payment: `pending` (the
 * first payment has not cleared), `on_hold` (a renewal failed and store grace is over) and `paused` (paused
 * in the store). Karim, 23 December 2026: the service pauses until payment works, and nothing is unpaired.
 */
export type SuspendedState = "pending" | "on_hold" | "paused";
/**
 * `superseded`: a plan change replaced this purchase with a new one. `abandoned`: the first payment never
 * cleared, so there was never a plan to end.
 */
export type RevokingState = "expired" | "revoked" | "refunded" | "superseded" | "abandoned";
export type EntitlementState = GrantingState | SuspendedState | RevokingState;

/** A purchase's row as it was read before the store was asked about it. */
export type RowSeen = Pick<FamilyPurchase, "status" | "lastVerifiedAt" | "nextCheckAt">;

interface EntitlementChangeCore {
  familyId: string;
  productId: string;
  /** The store's finite expiry. Null is retained defensively but is never a lifetime plan. */
  expiresAt: string | null;
  autoRenews: boolean;
  /** The raw store reference exists only at this boundary; its SHA-256 is what is persisted. */
  storeRef: string;
  /**
   * The raw reference of the one paid period this change is about, when the store names periods. Apple keeps
   * one `storeRef` for life, through renewals and a later resubscribe, so a refund there is final for its
   * period; without this, a refund is final for the whole purchase (Google issues a new token instead).
   */
  periodRef?: string;
  /** When that period began, by the store's clock. It tells an earlier period from a later one. */
  periodStart?: string;
  /** The earlier of the server's clock and the store's effective time, supplied by the caller. */
  effectiveAt: string;
  cause: string;
  /**
   * Only for an answer to our own question (#815): it counts only while the row is still as it was seen. A notice
   * that arrived meanwhile wins by having changed the row, because its store time can lie before the question.
   * Otherwise `AnswerOvertaken` is thrown.
   * `null`: there was no row.
   */
  ifStill?: RowSeen | null;
}

interface Applying {
  /** The store took its refund of this period back. Forgotten in the same transaction that applies the change. */
  reversesRefund?: true;
  /** The raw reference of the purchase this one replaces (an upgrade, a downgrade, a resubscribe). */
  replacesStoreRef?: string | null;
}
export type EntitlementGrant = EntitlementChangeCore & Applying & {
  source: EntitlementSource;
  state: GrantingState | SuspendedState;
};
export type EntitlementRevocation = EntitlementChangeCore & Applying & { source: EntitlementSource; state: RevokingState };
export type EntitlementChange = EntitlementGrant | EntitlementRevocation;

/** A refund names a purchase, not a family: it can arrive before any family is bound to it. */
export type EntitlementRefund = Omit<EntitlementChangeCore, "familyId"> & {
  source: EntitlementSource;
  /** The refunded period by its SHA-256, when the raw reference is no longer known. */
  periodRefHash?: string;
  /** The refunded period is not the current one: remember the refund, and leave the row alone. */
  rememberOnly?: true;
};

export interface EntitlementOutcome {
  /** `refunded`: the store took the money back earlier, so this purchase never grants again. */
  result: "applied" | "unchanged" | "refunded";
  /**
   * What this purchase is after the change, never what the caller asked for: an older or refused change leaves
   * the stored state. An active or grace state here means this very purchase gives the family its plan now.
   */
  state: EntitlementState;
  /** Another paid purchase already covered this family when this one started to. Recorded, never acted on. */
  duplicateOf?: EntitlementSource;
  /** The replaced and the replacing purchase belong to two families. Recorded, never acted on here (#815). */
  replacedAcrossFamilies?: true;
}

/** The purchase already belongs to another family. */
export class PurchaseBoundElsewhere extends Error {
  constructor() {
    super("purchase_already_bound");
    this.name = "PurchaseBoundElsewhere";
  }
}

/** The row has moved on since the store was asked. Nothing was written, and the answer confirms nothing. */
export class AnswerOvertaken extends Error {
  constructor() {
    super("answer_overtaken");
    this.name = "AnswerOvertaken";
  }
}

export interface EntitlementStore {
  grant(change: EntitlementGrant): Promise<EntitlementOutcome>;
  revoke(change: EntitlementRevocation): Promise<EntitlementOutcome>;
  /** Remember the refund for good, and end the plan it paid for. Answers the family, if one is bound. */
  refund(change: EntitlementRefund): Promise<string | null>;
  /** The store took its refund back before any family was known: the next change may grant that period. */
  reverseRefund(source: EntitlementSource, periodRef: string, effectiveAt: string): Promise<void>;
  findFamily(source: EntitlementSource, storeRef: string): Promise<string | null>;
  findFamilyByAccountId(storeAccountId: string): Promise<string | null>;
  storeAccountId(familyId: string): Promise<string>;
}

/** `none`: this family never had a paid plan. `ended`: it had one, so the app says "Resubscribe". */
export type PlanStatus = GrantingState | SuspendedState | "ended" | "none";

export interface EntitlementResponse {
  plan: "family" | null;
  status: PlanStatus;
  /** False once the parent has turned renewal off; the plan then ends at `until`. */
  auto_renews: boolean;
  until: string | null;
  source: EntitlementSource | null;
  manage_on: Exclude<EntitlementSource, "grant" | "trial"> | null;
  /** #2484: when the family's free days end or ended. Missing without a trial, and once a purchase has ended it. */
  trial_until?: string;
}

export type EntitlementWarning = (
  fields: { familyId: string; source?: EntitlementSource; storeRefHash?: string },
  message: string,
) => void;

/** One JSON object per line so CloudWatch can count the stable `event` field. */
export function defaultEntitlementWarning(
  fields: { familyId: string; source?: EntitlementSource; storeRefHash?: string },
  message: string,
): void {
  console.warn(JSON.stringify({ event: message, ...fields }));
}

/**
 * Lost-push backstop for grace: Google's default grace+hold recovery basis is 60 days
 * (https://support.google.com/googleplay/android-developer/answer/12154973) and Apple retries billing for
 * 60 days (https://developer.apple.com/app-store/subscriptions/), plus 7 days for a late push.
 */
export const STORE_MAX_RECOVERY_DAYS = 67;
const DAY_MS = 24 * 60 * 60 * 1000;

export function hashStoreRef(storeRef: string): string {
  return createHash("sha256").update(storeRef, "utf8").digest("hex");
}

type NamesPeriod = { periodRef?: string; periodRefHash?: string };

function periodHash(change: NamesPeriod): string | null {
  return change.periodRefHash ?? (change.periodRef ? hashStoreRef(change.periodRef) : null);
}

function refundKey(change: { source: EntitlementSource; storeRef: string } & NamesPeriod) {
  return { source_storeRefHash: { source: change.source, storeRefHash: periodHash(change) ?? hashStoreRef(change.storeRef) } };
}

/** Apple's longest billing grace period (https://developer.apple.com/help/app-store-connect/manage-subscriptions/enable-billing-grace-period-for-auto-renewable-subscriptions/). */
const APPLE_MAX_GRACE_DAYS = 28;

/**
 * The store reference kept for asking again (#815), or `null` when there is none, it cannot be decrypted, or it is
 * not this row's: a value moved from another row must never decide this family's plan.
 */
export function openStoreRef(row: Pick<FamilyPurchase, "storeRefEnc" | "storeRefHash">): string | null {
  if (!isEncryptedSecret(row.storeRefEnc)) return null;
  const ref = decryptSecret(row.storeRefEnc);
  return ref !== "" && hashStoreRef(ref) === row.storeRefHash ? ref : null;
}

type PeriodOf = Pick<EntitlementChangeCore, "periodRef" | "periodStart" | "expiresAt"> & NamesPeriod;
type PeriodOrder = "same" | "older" | "newer" | "unknown";

/**
 * Which paid period a change is about, next to the one the row stands for. Never judged by `expiresAt` when the
 * row knows its period: in grace that date is later than the paid end.
 */
function periodOrder(change: PeriodOf, row: FamilyPurchase): PeriodOrder {
  const period = periodHash(change);
  if (!period) return "unknown";
  if (row.periodRefHash === period) return "same";
  // Play never says when a period began, and its answer is always about now, so the clocks decide.
  if (row.source === "google_play") return "unknown";
  if (row.periodStartedAt && change.periodStart) {
    const gap = Date.parse(change.periodStart) - row.periodStartedAt.getTime();
    return gap === 0 ? "unknown" : gap < 0 ? "older" : "newer";
  }
  // A row from before periods were stored. Grace is shorter than any paid period, so only a change whose paid
  // end lies before the longest grace is surely about an earlier period.
  if (!row.expiresAt || !change.expiresAt) return "unknown";
  const graceMs = row.status === "grace" ? APPLE_MAX_GRACE_DAYS * DAY_MS : 0;
  return Date.parse(change.expiresAt) < row.expiresAt.getTime() - graceMs ? "older" : "unknown";
}

function periodData(change: PeriodOf) {
  const period = periodHash(change);
  if (!period) return {};
  return {
    periodRefHash: period,
    periodStartedAt: change.periodStart ? new Date(change.periodStart) : null,
  };
}

/** What the store said about a period apart from any refund of it. Kept in the row while a refund holds the plan off. */
interface Held {
  state: EntitlementState;
  productId: string;
  expiresAt: string | null;
  autoRenews: boolean;
  effectiveAt: string;
  cause: string;
}

const heldFrom = ({ state, productId, expiresAt, autoRenews, effectiveAt, cause }: Held): Prisma.InputJsonObject =>
  ({ state, productId, expiresAt, autoRenews, effectiveAt, cause });

/** The row's own words about its period, or what it already holds when a refund has overwritten them. */
function heldBy(row: FamilyPurchase): Held | null {
  if (row.status === "refunded") {
    const held = row.heldCoverage as unknown as Held | null;
    return held?.state ? held : null;
  }
  return {
    state: row.status as EntitlementState, productId: row.productId, expiresAt: row.expiresAt?.toISOString() ?? null,
    autoRenews: row.autoRenews, effectiveAt: row.lastVerifiedAt.toISOString(), cause: row.cause,
  };
}

const newer = (a: Held, b: Held | null): boolean => !b || Date.parse(a.effectiveAt) > Date.parse(b.effectiveAt);

/** Record a refund or its reversal, unless the store has said something newer. Answers whether it stands. */
async function decideRefund(
  tx: Prisma.TransactionClient,
  change: { source: EntitlementSource; storeRef: string } & NamesPeriod,
  reversed: boolean,
  decidedAt: Date,
): Promise<boolean> {
  const where = refundKey(change);
  const known = await tx.refundedPurchase.findUnique({ where });
  if (known?.decidedAt && known.decidedAt > decidedAt) return known.reversed === reversed;
  await tx.refundedPurchase.upsert({
    where,
    create: { ...where.source_storeRefHash, reversed, decidedAt },
    update: { reversed, decidedAt },
  });
  return true;
}

/** Whether a notice changed the row after the store was asked about it. */
const overtaken = (seen: RowSeen | null | undefined, row: RowSeen | null): boolean =>
  seen !== undefined && (row?.status !== seen?.status || row?.lastVerifiedAt.getTime() !== seen?.lastVerifiedAt.getTime() ||
    row?.nextCheckAt?.getTime() !== seen?.nextCheckAt?.getTime());

type Coverage = "covers" | "ended" | "missing_expiry" | "recovery_ceiling";

/** Whether one purchase gives its family the plan at `now`. The one rule for reading, answering and acknowledging. */
function coverage(row: { status: string; expiresAt: Date | null }, now: Date): Coverage {
  if (!isGranting(row.status as EntitlementState)) return "ended";
  if (!row.expiresAt) return "missing_expiry";
  if (row.status !== "grace") return now < row.expiresAt ? "covers" : "ended";
  return now.getTime() < row.expiresAt.getTime() + STORE_MAX_RECOVERY_DAYS * DAY_MS ? "covers" : "recovery_ceiling";
}

/**
 * Whether the store may still take money for this purchase, or the paid time isn't over: also after a cancellation, and
 * also while a payment is open, on hold or paused. A plan OSRA gave itself is never paid for.
 */
export function paidPlanRuns(row: { source: string; status: string; expiresAt: Date | null }, now = new Date()): boolean {
  if (withoutStore(row.source)) return false;
  return isSuspended(row.status as EntitlementState) || ["covers", "missing_expiry"].includes(coverage(row, now));
}

/** The state to report for a stored purchase: one stored as on, but without cover now, has ended. */
function reportedState(row: { status: string; expiresAt: Date | null }): EntitlementState {
  const status = row.status as EntitlementState;
  return isGranting(status) && coverage(row, new Date()) !== "covers" ? "expired" : status;
}

const CONFLICT_ATTEMPTS = 6;
const CONFLICT_DELAY_MS = 20;

/**
 * Serializable, and run again from the start when Postgres refused it: a unique race or a write conflict means
 * another delivery got there first. Two writers that retry at once collide again, so each waits a random time
 * from a window that doubles. After the last attempt the error goes to the caller, which answers 503, and the
 * store or the app sends it again.
 */
export async function serializable<T>(work: (tx: Prisma.TransactionClient) => Promise<T>): Promise<T> {
  for (let attempt = 1; ; attempt++) {
    try {
      return await prisma.$transaction(work, { isolationLevel: "Serializable" });
    } catch (error) {
      const code = (error as { code?: unknown }).code;
      if (attempt >= CONFLICT_ATTEMPTS || (code !== "P2002" && code !== "P2034")) throw error;
      await new Promise((resolve) => setTimeout(resolve, Math.random() * CONFLICT_DELAY_MS * 2 ** attempt));
    }
  }
}

/** When the plan this change ends actually ended: never later than its own natural end. */
function endOf(change: { state: EntitlementState }, existing: FamilyPurchase | null, expiresAt: Date | null, effectiveAt: Date): Date | null {
  // A plan that is on, or was never on, has no end.
  if (isGranting(change.state) || change.state === "pending" || change.state === "abandoned") return null;
  if (existing && !isGranting(existing.status as EntitlementState) && existing.endedAt) return existing.endedAt;
  const recoveryDays = existing?.status === "grace" ? STORE_MAX_RECOVERY_DAYS : 0;
  const naturalEnd = expiresAt ? new Date(expiresAt.getTime() + recoveryDays * DAY_MS) : null;
  return naturalEnd && naturalEnd < effectiveAt ? naturalEnd : effectiveAt;
}

class PrismaEntitlementStore implements EntitlementStore {
  grant(change: EntitlementGrant): Promise<EntitlementOutcome> {
    return this.apply(change);
  }

  revoke(change: EntitlementRevocation): Promise<EntitlementOutcome> {
    return this.apply(change);
  }

  private async apply(incoming: EntitlementChange): Promise<EntitlementOutcome> {
    const storeRefHash = hashStoreRef(incoming.storeRef);
    const where = { source_storeRefHash: { source: incoming.source, storeRefHash } };
    let across = false;
    let resumed = false;
    const outcome = await serializable<EntitlementOutcome>(async (tx) => {
      across = resumed = false;
      let change = incoming;
      let effectiveAt = new Date(incoming.effectiveAt);
      const existing = await tx.familyPurchase.findUnique({ where });
      if (existing && existing.familyId !== change.familyId) throw new PurchaseBoundElsewhere();
      if (overtaken(change.ifStill, existing)) throw new AnswerOvertaken();
      if (change.replacesStoreRef) {
        across = await this.retire(tx, change, hashStoreRef(change.replacesStoreRef), effectiveAt);
      }
      if (change.reversesRefund) await decideRefund(tx, change, true, effectiveAt);
      if (!existing && change.source === "google_play" && change.periodRef) {
        // Refunded before any family had it, and the notice named no order: it was the first order we hear of.
        const whole = await tx.refundedPurchase.findUnique({ where: refundKey({ source: change.source, storeRef: change.storeRef }) });
        if (whole && !whole.reversed) await decideRefund(tx, change, false, whole.decidedAt ?? effectiveAt);
      }
      const order = existing ? periodOrder(change, existing) : "newer";
      // A refund is final for what it refunded until the store reverses it, whatever the clocks say.
      const refund = await tx.refundedPurchase.findUnique({ where: refundKey(change) });
      const refunded = !!refund && !refund.reversed;
      if (!change.periodRef && !isRevoking(change.state) && (refunded || existing?.status === "refunded")) {
        return { result: "refunded", state: "refunded" };
      }
      const refused = refunded && !!change.periodRef && order !== "older";
      // The refund is undone: the plan is what the store last said about the period, in whatever order we heard it.
      const restoring = refund?.reversed === true && order === "same" && existing?.status === "refunded";
      const held = existing && order !== "newer" ? heldBy(existing) : null;
      if (refused && existing?.status === "refunded" && order !== "newer" && !newer(change, held)) {
        return { result: "refunded", state: "refunded" };
      }
      if (restoring && held && !newer(change, held)) {
        change = { ...change, ...held } as EntitlementChange;
        effectiveAt = new Date(held.effectiveAt);
      }
      if (!isRevoking(change.state)) {
        // Replaced by a newer purchase: nothing said later about this one brings it back, whatever its row says.
        const replacedBy = { source: change.source, storeRefHash, familyId: change.familyId };
        if (await tx.replacedPurchase.findUnique({ where: { source_storeRefHash_familyId: replacedBy } })) {
          return { result: "unchanged", state: "superseded" };
        }
      }
      // Each period has its own clock. A late message about the next period still counts, and nothing said about
      // an earlier one changes what the family has paid for since.
      const known = !!existing && order !== "newer" && !restoring && !refused && existing.lastVerifiedAt >= effectiveAt;
      if (existing && (order === "older" || known)) return { result: "unchanged", state: reportedState(existing) };
      const state: EntitlementState = refused
        ? "refunded"
        : existing?.status === "pending" && isRevoking(change.state) ? "abandoned" : change.state;
      // An undated revocation must not erase the expiry the store previously reported.
      const expiresAt = change.expiresAt === null ? existing?.expiresAt ?? null : new Date(change.expiresAt);
      const data = {
        familyId: change.familyId,
        source: change.source,
        productId: change.productId,
        storeRefHash,
        status: state,
        expiresAt,
        autoRenews: change.autoRenews,
        lastVerifiedAt: effectiveAt,
        endedAt: endOf({ state }, order === "newer" ? null : existing, expiresAt, effectiveAt),
        cause: change.cause,
        // Only for a store the server can ask (#815). A value that no longer opens is written anew.
        ...((change.source === "google_play" || change.source === "app_store") && !(existing && openStoreRef(existing))
          ? { storeRefEnc: encryptSecret(change.storeRef) }
          : {}),
        ...periodData(change),
        // An answer that only repeats what we knew restarts nothing, or the asking would never stop (#815).
        ...(change.cause === "recheck" && existing?.status === state && existing.expiresAt?.getTime() === expiresAt?.getTime()
          ? {}
          : { storeNewsAt: effectiveAt, nextCheckAt: null }),
        // While the refund stands the row only remembers what else the store said.
        heldCoverage: refused ? heldFrom(change) : Prisma.DbNull,
      };
      if (existing) await tx.familyPurchase.update({ where, data });
      else {
        await tx.familyPurchase.create({ data });
        const elsewhere = await tx.replacedPurchase.findFirst({
          where: { source: change.source, storeRefHash, familyId: { not: change.familyId } },
        });
        across ||= elsewhere !== null;
      }
      if (refused) return { result: "refunded", state };
      const applied = { result: "applied" as const, state: reportedState(data) };
      if (!isGranting(state)) return applied;
      // The free days that are left end with a purchase (Karim, 28 December 2026, #617), not with a late notice about one
      // whose last day has passed: that one gives the family nothing.
      if (!withoutStore(change.source) && isGranting(applied.state)) {
        await tx.familyPurchase.updateMany({
          where: { familyId: change.familyId, source: "trial", status: { in: ["active"] }, expiresAt: { gt: effectiveAt } },
          data: { status: "superseded", endedAt: effectiveAt, cause: "replaced" },
        });
      }
      // #2024: a payment ends a pause at once, in the same step, so the two can never disagree.
      const repeatsEnd = state === "active" && !change.autoRenews && existing?.status === "active" && !existing.autoRenews &&
        existing.expiresAt?.getTime() === expiresAt?.getTime() && (await endStillAnnounced(tx, change.familyId, storeRefHash));
      resumed = !repeatsEnd && (await resumeService(tx, change.familyId, new Date()));
      if (existing && isGranting(existing.status as EntitlementState)) return applied;
      // An admin grant and a trial charged nobody, so they are never the other half of a double payment.
      const other = await tx.familyPurchase.findFirst({
        where: {
          familyId: change.familyId,
          source: { notIn: ["grant", "trial"] },
          status: { in: ["active", "grace"] },
          expiresAt: { gt: effectiveAt },
          NOT: { source: change.source, storeRefHash },
        },
      });
      return other && !withoutStore(change.source)
        ? { ...applied, duplicateOf: other.source as EntitlementSource }
        : applied;
    });
    if (resumed) await announceService(incoming.familyId);
    return across ? { ...outcome, replacedAcrossFamilies: true } : outcome;
  }

  /**
   * Remember for good that a paid purchase replaced this one, and end its row if there is one. The record is
   * apart from the row because the row may not exist yet, and because a later expiry overwrites its status.
   * Answers whether this is news and the replaced purchase belongs to another family, whose row is left alone.
   */
  private async retire(tx: Prisma.TransactionClient, by: EntitlementChange, storeRefHash: string, effectiveAt: Date): Promise<boolean> {
    // A replacement that was never paid replaced nothing. One we first hear of after it ended was paid, and did.
    if (by.state === "pending" || by.state === "abandoned") return false;
    const replaced = { source: by.source, storeRefHash, familyId: by.familyId };
    const where = { source_storeRefHash_familyId: replaced };
    const known = await tx.replacedPurchase.findUnique({ where });
    await tx.replacedPurchase.upsert({ where, create: replaced, update: {} });
    await tx.familyPurchase.updateMany({
      where: { ...replaced, status: { in: ["active", "grace", "on_hold", "paused"] } },
      data: { status: "superseded", autoRenews: false, endedAt: effectiveAt, cause: "replaced" },
    });
    if (known) return false;
    const rowKey = { source_storeRefHash: { source: by.source, storeRefHash } };
    const row = await tx.familyPurchase.findUnique({ where: rowKey });
    if (!row || row.familyId === by.familyId) return false;
    // Never ended on another family's word. The store is asked about it instead (#815).
    await tx.familyPurchase.update({ where: rowKey, data: { nextCheckAt: effectiveAt, storeNewsAt: effectiveAt } });
    return true;
  }

  refund(change: EntitlementRefund): Promise<string | null> {
    const effectiveAt = new Date(change.effectiveAt);
    const storeRefHash = hashStoreRef(change.storeRef);
    const where = { source_storeRefHash: { source: change.source, storeRefHash } };
    // One transaction for the memory and the row: a verify running at the same moment either sees the
    // refund or conflicts with it, so it cannot bind the purchase in between.
    return serializable(async (tx) => {
      const existing = await tx.familyPurchase.findUnique({ where });
      if (overtaken(change.ifStill, existing)) throw new AnswerOvertaken();
      // Without a named period it is a refund of the one the row stands for.
      if (!periodHash(change) && existing?.periodRefHash) change = { ...change, periodRefHash: existing.periodRefHash };
      const stands = await decideRefund(tx, change, false, effectiveAt);
      if (!existing) return null;
      if (change.rememberOnly) return existing.familyId;
      const order = periodOrder(change, existing);
      // Reversed since, or an earlier month was refunded and a later one is paid: what the family paid for stays.
      if (!stands || order === "older") return existing.familyId;
      // A later period than the row knows was paid and refunded. The row moves to it, as if its renewal had come
      // first, so the order of the two notices does not matter.
      const later: Partial<Pick<FamilyPurchase, "productId" | "expiresAt">> = order === "newer" ? {
        productId: change.productId,
        expiresAt: change.expiresAt ? new Date(change.expiresAt) : existing.expiresAt,
      } : {};
      // Only what the store said about the refunded period itself: nothing about another one may come back with it.
      const held = order === "same" ? heldBy(existing) : null;
      if (existing.status !== "refunded" || order === "newer") {
        await tx.familyPurchase.update({
          where,
          data: {
            status: "refunded",
            autoRenews: false,
            ...later,
            ...(order === "same" ? {} : periodData(change)),
            heldCoverage: held ? heldFrom(held) : Prisma.DbNull,
            endedAt: endOf({ state: "refunded" }, order === "newer" ? null : existing, later.expiresAt ?? existing.expiresAt, effectiveAt),
            // The order of the clocks does not matter to a refund, but a period's clock never runs back.
            lastVerifiedAt: order !== "newer" && existing.lastVerifiedAt > effectiveAt ? existing.lastVerifiedAt : effectiveAt,
            cause: change.cause,
          },
        });
      }
      return existing.familyId;
    });
  }

  async reverseRefund(source: EntitlementSource, periodRef: string, effectiveAt: string): Promise<void> {
    await serializable((tx) => decideRefund(tx, { source, storeRef: periodRef }, true, new Date(effectiveAt)));
  }

  async findFamilyByAccountId(storeAccountId: string): Promise<string | null> {
    const row = await prisma.family.findUnique({ where: { storeAccountId }, select: { id: true } });
    return row?.id ?? null;
  }

  async findFamily(source: EntitlementSource, storeRef: string): Promise<string | null> {
    const row = await prisma.familyPurchase.findUnique({
      where: { source_storeRefHash: { source, storeRefHash: hashStoreRef(storeRef) } },
      select: { familyId: true },
    });
    return row?.familyId ?? null;
  }

  async storeAccountId(familyId: string): Promise<string> {
    const existing = await prisma.family.findUnique({ where: { id: familyId }, select: { storeAccountId: true } });
    if (existing?.storeAccountId) return existing.storeAccountId;
    const created = randomBytes(16).toString("hex");
    // Another concurrent request may win. Re-read the winner rather than returning an id we did not store.
    await prisma.family.updateMany({ where: { id: familyId, storeAccountId: null }, data: { storeAccountId: created } });
    const stored = await prisma.family.findUnique({ where: { id: familyId }, select: { storeAccountId: true } });
    if (!stored?.storeAccountId) throw new Error("family_not_found");
    return stored.storeAccountId;
  }
}

let store: EntitlementStore = new PrismaEntitlementStore();

/** A test can inject the B2 fake. Null restores the production Prisma store, not shared process memory. */
export function setEntitlementStore(next: EntitlementStore | null): void {
  store = next ?? new PrismaEntitlementStore();
}

export async function grantEntitlement(change: EntitlementGrant): Promise<EntitlementOutcome> {
  return store.grant(change);
}

export async function revokeEntitlement(change: EntitlementRevocation): Promise<EntitlementOutcome> {
  return store.revoke(change);
}

export async function refundEntitlement(change: EntitlementRefund): Promise<string | null> {
  return store.refund(change);
}

export async function reverseRefund(source: EntitlementSource, periodRef: string, effectiveAt: string): Promise<void> {
  await store.reverseRefund(source, periodRef, effectiveAt);
}

/** The row as it is now, to be handed back as `ifStill` with the store's answer. */
export async function seenRow(source: EntitlementSource, storeRefHash: string): Promise<RowSeen | null> {
  const row = await prisma.familyPurchase.findUnique({ where: { source_storeRefHash: { source, storeRefHash } } });
  return row ? { status: row.status, lastVerifiedAt: row.lastVerifiedAt, nextCheckAt: row.nextCheckAt } : null;
}

/**
 * Remember a refund of a purchase no family has. Answers false, and does nothing, when a family has it by now:
 * then the store has to be asked. One transaction, so a purchase cannot be bound in between.
 */
export async function rememberUnboundRefund(source: EntitlementSource, storeRefHash: string, periodRefHash: string, at: Date): Promise<boolean> {
  return serializable(async (tx) => {
    if (await tx.familyPurchase.findUnique({ where: { source_storeRefHash: { source, storeRefHash } } })) return false;
    await decideRefund(tx, { source, storeRef: "", periodRefHash }, false, at);
    return true;
  });
}

/** The family whose opaque store account id a purchase carries, for a purchase we have no row for yet. */
export async function findFamilyByStoreAccountId(storeAccountId: string): Promise<string | null> {
  return store.findFamilyByAccountId(storeAccountId);
}

export async function findFamilyForPurchase(source: EntitlementSource, storeRef: string): Promise<string | null> {
  return store.findFamily(source, storeRef);
}

export async function storeAccountIdFor(familyId: string): Promise<string> {
  return store.storeAccountId(familyId);
}

/** Only the server computes this. Grace follows the store only until the lost-push ceiling. */
export async function entitlement(
  familyId: string,
  now = new Date(),
  warn: EntitlementWarning = defaultEntitlementWarning,
): Promise<EntitlementResponse> {
  const rows = await prisma.familyPurchase.findMany({ where: { familyId } });
  const eligible = rows.filter((row) => {
    const cover = coverage(row, now);
    if (cover === "missing_expiry") warn({ familyId }, "family_plan_missing_expiry");
    if (cover === "recovery_ceiling") {
      warn(
        { familyId, source: row.source as EntitlementSource, storeRefHash: row.storeRefHash },
        "family_plan_recovery_ceiling",
      );
    }
    return cover === "covers";
  });
  eligible.sort((a, b) =>
    b.expiresAt!.getTime() - a.expiresAt!.getTime() || b.lastVerifiedAt.getTime() - a.lastVerifiedAt.getTime(),
  );
  const best = eligible[0];
  const trial = rows.find((row) => row.source === "trial" && row.status === "active" && row.expiresAt);
  const trialUntil = trial ? { trial_until: trial.expiresAt!.toISOString() } : {};
  if (best) {
    const source = best.source as EntitlementSource;
    return {
      plan: "family",
      status: best.status as GrantingState,
      until: best.expiresAt!.toISOString(),
      auto_renews: best.autoRenews,
      source,
      manage_on: withoutStore(source) ? null : source,
      ...trialUntil,
    };
  }
  // No plan, but the family can fix a payment or resume in the store: say which store, so the app can send
  // the owner there instead of offering a second purchase.
  const suspended = rows
    .filter((row) => isSuspended(row.status as EntitlementState))
    .sort((a, b) => b.lastVerifiedAt.getTime() - a.lastVerifiedAt.getTime())[0];
  if (suspended) {
    const source = suspended.source as EntitlementSource;
    return {
      plan: null,
      status: suspended.status as SuspendedState,
      until: null,
      auto_renews: suspended.autoRenews,
      source,
      manage_on: withoutStore(source) ? null : source,
      ...trialUntil,
    };
  }
  const paidBefore = rows.some((row) => !withoutStore(row.source) && row.status !== "abandoned");
  return { plan: null, status: paidBefore ? "ended" : "none", until: null, auto_renews: false, source: null, manage_on: null, ...trialUntil };
}

export function isGranting(state: EntitlementState): state is GrantingState {
  return state === "active" || state === "grace";
}

export function isSuspended(state: EntitlementState): state is SuspendedState {
  return state === "pending" || state === "on_hold" || state === "paused";
}

export function isRevoking(state: EntitlementState): state is RevokingState {
  return !isGranting(state) && !isSuspended(state);
}
