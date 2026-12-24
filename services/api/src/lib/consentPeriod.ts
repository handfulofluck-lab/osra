import { createHmac, timingSafeEqual } from "node:crypto";
import type { Prisma } from "@prisma/client";
import { prisma } from "../db.js";

/**
 * Uploads carry a reference to the family's settings period: the unbroken time in which the child's consent record,
 * or records that follow each other without a gap, has been valid. A renewal keeps the reference. A new record after
 * a withdrawal, an expiry or a change of the family's region starts a new one.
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
 * A withdrawal stamps every record that is open at that moment, so a stamped record always belongs to an earlier
 * period and is never joined to the current one. That needs no comparison of times written by two servers.
 */
export function currentConsentPeriod(childId: string, records: readonly PeriodRecord[], now = new Date()): ConsentPeriod | null {
  const open = records
    .filter((r) => r.revokedAt === null)
    .sort((a, b) => b.grantedAt.getTime() - a.grantedAt.getTime());
  const active = open.find((r) => r.expiresAt === null || r.expiresAt > now);
  if (!active) return null;
  let first = active;
  for (const r of open) {
    if (r.jurisdiction !== active.jurisdiction || r.grantedAt >= first.grantedAt) continue;
    if (r.expiresAt === null || r.expiresAt >= first.grantedAt) first = r;
  }
  return {
    reference: createHmac("sha256", periodKey()).update(JSON.stringify(["period", childId, first.id])).digest("base64url"),
    startedAt: first.grantedAt,
    hasEarlier: records.some((r) => r.grantedAt < first.grantedAt),
  };
}

export async function loadConsentPeriod(
  childId: string,
  db: Pick<Prisma.TransactionClient, "consentRecord"> = prisma,
): Promise<ConsentPeriod | null> {
  const records = await db.consentRecord.findMany({
    where: { childId },
    select: { id: true, jurisdiction: true, grantedAt: true, expiresAt: true, revokedAt: true },
  });
  return currentConsentPeriod(childId, records);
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
