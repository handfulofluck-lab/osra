import { createHmac, timingSafeEqual } from "node:crypto";
import type { Prisma } from "@prisma/client";
import { prisma } from "../db.js";
import { lastNewStartFor } from "./marketGate.js";

/**
 * Uploads carry a reference to the family's settings period: the unbroken time in which the child's consent record,
 * or records that follow each other without a gap, has been valid. A renewal keeps the reference. A new record after
 * a withdrawal, an expiry or a change of the family's region starts a new one. So does the end of a pause: the age
 * and time zone rules can close a child whose consent stays valid, and open it again.
 *
 * The phone gets the reference with its rules, keeps it beside what it collects, and sends it back. An item from
 * another period is refused with [CONSENT_PERIOD_ENDED]: final, so the phone deletes the item and does not retry it.
 *
 * Limits. An item without a reference is judged by its own time, and a phone's clock can be wrong in both
 * directions, so only the reference is exact. An item with neither is accepted as before. The reference depends on
 * the server's secret: a new secret gives every phone a new reference.
 */
export const CONSENT_PERIOD_ENDED = "consent_period_ended";

/** Upper bound for the reference an upload may carry; ours is 43 characters. */
export const CONSENT_PERIOD_MAX_CHARS = 128;

export interface ConsentPeriod {
  /** Opaque, different for every child and period. */
  reference: string;
  startedAt: Date;
  /** False for a child's first period: then nothing can come from an earlier one, whatever the phone's clock says. */
  hasEarlier: boolean;
}

interface PeriodRecord {
  id: string;
  jurisdiction: string;
  grantedAt: Date;
  expiresAt: Date | null;
  revokedAt: Date | null;
}

function periodKey(env: NodeJS.ProcessEnv = process.env): Buffer {
  const secret = env.VAULT_KEY || env.INTERNAL_HMAC_SECRET;
  if (secret) return createHmac("sha256", secret).update("osra:consent-period:v1").digest();
  if (env.NODE_ENV === "production") throw new Error("VAULT_KEY or INTERNAL_HMAC_SECRET is required in production");
  return Buffer.from("dev-consent-period-key", "utf8");
}

/**
 * The period of the consent that is valid at `now`, or null when none is.
 *
 * Every grant and every expiry is a moment at which the valid record can change: at each one it is the newest that
 * has not run out, as in checkConsentRecord. A period starts where a record becomes valid after none was, or after
 * one of another region, so a family that moves away and back gets a new period, also when the old record never ran
 * out.
 *
 * A withdrawal stamps every record that is open at that moment, so a stamped record always belongs to an earlier
 * period and is never joined to the current one. That needs no comparison of times written by two servers.
 *
 * `newStart` is when protection last started again, from [lastNewStartFor]. One from before the consent says nothing new:
 * the phone got no reference in between, because its reads are refused while the child is closed.
 */
export function currentConsentPeriod(
  childId: string,
  records: readonly PeriodRecord[],
  newStart: Date | null,
  now = new Date(),
): ConsentPeriod | null {
  const open = records
    .filter((r) => r.revokedAt === null)
    // Newest first. Records of the same moment: the higher ID, so the order of the rows never decides.
    .sort((a, b) => b.grantedAt.getTime() - a.grantedAt.getTime() || (a.id < b.id ? 1 : -1));
  // A grant written by a server whose clock is ahead counts already, as in checkConsentRecord.
  const moments = [
    ...open.map((r) => r.grantedAt.getTime()),
    ...open.flatMap((r) => (r.expiresAt && r.expiresAt <= now ? [r.expiresAt.getTime()] : [])),
  ].sort((a, b) => a - b);

  let start: number | null = null;
  let region: string | null = null;
  for (const at of moments) {
    const valid = open.find((r) => r.grantedAt.getTime() <= at && (r.expiresAt === null || r.expiresAt.getTime() > at));
    if (!valid) start = null;
    else if (start === null || valid.jurisdiction !== region) start = at;
    region = valid?.jurisdiction ?? null;
  }
  if (start === null) return null;

  // No record ID: a second record of the same moment would change it. The last withdrawal separates two periods that
  // carry the same start.
  const lastWithdrawal = Math.max(0, ...records.map((r) => r.revokedAt?.getTime() ?? 0));
  // Only after a pause: every other family keeps the reference their phone already has when this server is updated.
  const pausedUntil = newStart && newStart.getTime() > start ? [newStart.getTime()] : [];
  const startedAt = new Date(Math.max(start, ...pausedUntil));
  return {
    reference: createHmac("sha256", periodKey())
      .update(JSON.stringify(["period", childId, start, lastWithdrawal, ...pausedUntil]))
      .digest("base64url"),
    startedAt,
    hasEarlier: records.some((r) => r.grantedAt < startedAt),
  };
}

export async function loadConsentPeriod(
  childId: string,
  db: Pick<Prisma.TransactionClient, "child" | "consentRecord"> = prisma,
  now: Date = new Date(),
): Promise<ConsentPeriod | null> {
  const [records, newStart] = await Promise.all([
    db.consentRecord.findMany({
      where: { childId },
      select: { id: true, jurisdiction: true, grantedAt: true, expiresAt: true, revokedAt: true },
    }),
    lastNewStartFor(childId, db, now),
  ]);
  return currentConsentPeriod(childId, records, newStart, now);
}

/**
 * Whether an upload item belongs to an earlier period. A reference decides alone. Without one, the item's own time
 * decides, and only when there was an earlier period. No current period: the item cannot belong to one.
 */
export function fromEndedPeriod(
  period: ConsentPeriod | null,
  item: { reference?: string | null; capturedAt?: string | Date | null },
): boolean {
  if (!period) return true;
  if (item.reference) {
    const [a, b] = [Buffer.from(period.reference), Buffer.from(item.reference)];
    return a.length !== b.length || !timingSafeEqual(a, b);
  }
  if (!item.capturedAt || !period.hasEarlier) return false;
  return new Date(item.capturedAt).getTime() < period.startedAt.getTime();
}

/** [fromEndedPeriod] for an upload of one item. An item with neither a reference nor a time needs no lookup. */
export async function isFromEndedPeriod(
  childId: string,
  item: { reference?: string | null; capturedAt?: string | Date | null },
): Promise<boolean> {
  if (!item.reference && !item.capturedAt) return false;
  return fromEndedPeriod(await loadConsentPeriod(childId), item);
}

/** How far behind the period's start a capture must be: longer than a phone waits for one answer. */
export const CAPTURE_MARGIN_MS = 2 * 60_000;

/**
 * Whether something with an earlier reference was still captured in the present period. A phone that missed both the
 * end of a period and the start of the next one keeps sending the old reference until it reads its rules.
 *
 * `capturedAgoMs` comes from the phone's running clock, so a wrong date changes nothing. It is measured before the
 * request travels, which makes a capture look later than it was: hence [CAPTURE_MARGIN_MS]. Anything but a whole
 * number of milliseconds from zero up says nothing, and the reference decides.
 *
 * Accepted limits: a capture in the first two minutes of a period, one followed by a restart of the phone, and an app
 * the phone found only later can be refused although they belong here.
 */
export function capturedInPresentPeriod(period: ConsentPeriod | null, capturedAgoMs: unknown, arrivedAt: Date): boolean {
  if (!period || typeof capturedAgoMs !== "number" || !Number.isSafeInteger(capturedAgoMs) || capturedAgoMs < 0) return false;
  return arrivedAt.getTime() - capturedAgoMs - period.startedAt.getTime() >= CAPTURE_MARGIN_MS;
}
