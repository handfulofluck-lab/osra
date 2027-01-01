import type { ConsentRecord } from "@prisma/client";
import type { AgeGroup } from "./childAge.js";
import { checkActiveConsent } from "./consent.js";
import { prisma } from "../db.js";
import { endCommandWaits, expireBeforeNewStart, lockDeviceLifecycles } from "./deviceCommands.js";

/** What the consent route hands over after its checks: the region matched and the age group is already worked out. */
export interface ConsentGrant {
  childId: string;
  parentId: string;
  method: string;
  jurisdiction: string;
  thirdPartySharing: boolean;
  expiresAt: Date | null;
  ageGroup: AgeGroup | null;
}

export interface RegrantResult {
  consent: ConsentRecord;
  restarted: boolean;
}

/**
 * #287 F2 (Codex 8254608882): giving consent again is one locked transaction together with the restart it can
 * cause. Two grants that overlap both used to read "not active" outside the locks, and the delayed one could then
 * expire and clear a parent's new Lock after the first had already started protection again. Now the wait, the
 * recheck, the expiry and the record share one transaction: the device lifecycle locks first, then the Child row,
 * the same order as withdrawal. A failed insert leaves neither a restart nor a cleared decision behind, and the
 * waiting computers are woken only after the commit.
 */
export async function regrantConsent(grant: ConsentGrant): Promise<RegrantResult> {
  const outcome = await prisma.$transaction(async (tx) => {
    await lockDeviceLifecycles(tx, grant.childId);
    await tx.$queryRaw`SELECT "id" FROM "Child" WHERE "id" = ${grant.childId} FOR UPDATE`;
    const active = (await checkActiveConsent(grant.childId, undefined, tx)).active;
    let restarted = false;
    if (!active) {
      const now = new Date();
      // A new start never brings an old command back: the old period's waiting rows end and each device's
      // Lock decision is cleared in this transaction, before the new start becomes visible.
      await expireBeforeNewStart(tx, grant.childId, now);
      await tx.child.update({ where: { id: grant.childId }, data: { protectionRestartedAt: now } });
      restarted = true;
    }
    const consent = await tx.consentRecord.create({
      data: {
        childId: grant.childId,
        parentId: grant.parentId,
        method: grant.method,
        jurisdiction: grant.jurisdiction,
        thirdPartySharing: grant.thirdPartySharing,
        expiresAt: grant.expiresAt,
        ageGroup: grant.ageGroup,
      },
    });
    return { consent, restarted };
  });
  // The waiting computers are woken only after the commit.
  if (outcome.restarted) await endCommandWaits(grant.childId);
  return outcome;
}
