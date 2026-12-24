import type { Prisma } from "@prisma/client";
import { prisma } from "../db.js";
import { storeAlertOnce } from "./alerts.js";
import { deviceLifecycleLockKey, ttlFor } from "./deviceCommands.js";
import { deviceDisplayName } from "./deviceDisplayName.js";

/** Alert `metadata.type`: a phone was opened with the parent PIN. Only this module writes it. */
export const UNLOCKED_BY_PARENT_PIN = "unlocked_by_parent_pin";

/**
 * What the parent PIN ends on the phone, and the command that ends the same thing from the Parent app. Phones only: a
 * computer has no PIN on its closed screen and doesn't send this report, so its `wind_down` is not in the list.
 */
const ENDED_BY_PIN: [string, string][] = [
  ["lock", "unlock"],
  ["pause", "resume"],
  ["pause_internet", "resume_internet"],
];

export interface PinUnlockDevice {
  id: string;
  childId: string;
  model?: string | null;
  displayName?: string | null;
  lastSeen: Date;
  child: { familyId: string };
}

/**
 * #2024: the phone was opened with the parent PIN, perhaps hours ago and without internet. An older Lock, Pause or
 * paused internet that still waits must not close it again, a newer one must; and the parents get a push.
 *
 * `waitedMs` is measured with the phone's running clock, so its date plays no part. Without it (the phone restarted in
 * between) the unlock counts as made at the last contact: a Lock that survives is better than one that gets lost.
 *
 * The time parents read is never before the last contact, whatever the phone says. The commands are compared with the
 * phone's own time: an SOS or a position can reach the server before this report and move the last contact past a Lock
 * the parent sent after the unlock. Claiming too long a wait only leaves more Locks in force.
 *
 * Each id counts once: a repeat after a lost answer must not end a Lock sent since.
 */
export async function recordPinUnlock(
  device: PinUnlockDevice,
  report: { id: string; waitedMs?: number },
  now: Date = new Date(),
): Promise<{ deduplicated: boolean }> {
  const lastContact = Math.min(device.lastSeen.getTime(), now.getTime());
  const openedAt = report.waitedMs === undefined ? lastContact : now.getTime() - report.waitedMs;
  const shownAt = new Date(Math.max(openedAt, lastContact));
  const opened = new Date(openedAt);
  const name = deviceDisplayName(device, "The phone");

  const stored = await prisma.$transaction(async (tx) => {
    // The same locks in the same order as `enqueueDeviceCommand`, so a Lock sent now is either before or after this.
    await tx.$executeRaw`SELECT pg_advisory_xact_lock(hashtext(${deviceLifecycleLockKey(device.id)}))`;
    await tx.$queryRaw`SELECT id FROM "Child" WHERE id = ${device.childId} FOR UPDATE`;
    const alert = await storeAlertOnce(
      {
        childId: device.childId,
        familyId: device.child.familyId,
        deviceId: device.id,
        severity: "warning",
        category: "tamper",
        title: "Unlocked with the parent PIN",
        body: `${name} was unlocked with the parent PIN. If no parent did this, change the PIN.`,
        bodyKey: "alertBodyUnlockedByParentPin",
        params: { model: name },
        metadata: { type: UNLOCKED_BY_PARENT_PIN, unlockedAt: shownAt.toISOString() },
        dedupeKey: `pin_unlock:${report.id}`,
      },
      tx,
    );
    if (alert.deduplicated) return alert;

    for (const [type, ending] of ENDED_BY_PIN) {
      const latest = await tx.deviceCommand.findFirst({
        // `expiresAt` only ends the waiting: a Lock the phone confirmed goes on after it. One that ran out unconfirmed
        // never reached the phone, and must not hide the confirmed one before it.
        where: {
          deviceId: device.id,
          type: { in: [type, ending] },
          createdAt: { lt: opened },
          OR: [{ status: "acked" }, { expiresAt: { gt: opened } }],
        },
        orderBy: { createdAt: "desc" },
        select: { type: true },
      });
      await tx.deviceCommand.updateMany({
        where: { deviceId: device.id, type, status: { in: ["pending", "delivered"] }, createdAt: { lt: opened } },
        data: { status: "expired" },
      });
      if (latest?.type !== type) continue;
      // The Parent app reads the state from the newest command of the pair. Already done, so never offered to the phone.
      await tx.deviceCommand.create({
        data: {
          deviceId: device.id,
          type: ending,
          requestedBy: "system",
          status: "acked",
          createdAt: opened,
          deliveredAt: now,
          ackedAt: now,
          expiresAt: new Date(openedAt + ttlFor(ending) * 1000),
          result: { reason: "parent_pin" } as Prisma.InputJsonValue,
        },
      });
    }
    return alert;
  }, { maxWait: 5000, timeout: 10000 });

  void stored.dispatch().catch(() => undefined);
  return { deduplicated: stored.deduplicated };
}
