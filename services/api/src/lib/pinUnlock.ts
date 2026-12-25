import type { Prisma } from "@prisma/client";
import { prisma } from "../db.js";
import { publishFamilyEvent } from "../realtime/gateway.js";
import { storeAlertOnce } from "./alerts.js";
import { deviceLifecycleLockKey, ENDS, ttlFor } from "./deviceCommands.js";
import { deviceDisplayName } from "./deviceDisplayName.js";

/** Alert `metadata.type`: a phone was opened with the parent PIN. Only this module writes it. */
export const UNLOCKED_BY_PARENT_PIN = "unlocked_by_parent_pin";

/**
 * The parent PIN ends the same on the phone as Unlock, Resume and "internet on" (`ENDS`). Phones only: a computer has
 * no PIN on its closed screen and doesn't send this report, so its `wind_down` is not among them.
 */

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
 *
 * While the server didn't know, the phone took newer Locks and ran none of them. They wait again with all their tries,
 * each at most once per report, so a phone that can't run one isn't asked for ever.
 *
 * #2249: an open Parent app reads the commands again only on a command message, so each ending written here sends the
 * same `command_acked` as the phone's own answer. After the commit, and the phone doesn't wait for it.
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

  const endings: { id: string; type: string; status: string }[] = [];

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
    const skipped = await tx.deviceCommand.findMany({
      where: { deviceId: device.id, type: { in: Object.values(ENDS) }, status: "delivered", createdAt: { gte: opened }, expiresAt: { gt: now } },
      select: { id: true, result: true },
    });
    for (const { id, result } of skipped) {
      // Every report that renewed this command, not only the last: a late copy of an earlier one can still arrive.
      const renewedBy = (result as { pinReports?: string[] } | null)?.pinReports ?? [];
      if (renewedBy.includes(report.id)) continue;
      await tx.deviceCommand.updateMany({
        where: { id, status: "delivered" },
        data: { status: "pending", attempts: 0, deliveredAt: null, result: { pinReports: [...renewedBy, report.id] } },
      });
    }
    if (alert.deduplicated) return alert;

    for (const [ending, type] of Object.entries(ENDS)) {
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
      endings.push(await tx.deviceCommand.create({
        select: { id: true, type: true, status: true },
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
      }));
    }
    return alert;
  }, { maxWait: 5000, timeout: 10000 });

  void stored.dispatch().catch(() => undefined);
  for (const { id: commandId, type, status } of endings) {
    void publishFamilyEvent(device.child.familyId, {
      type: "command_acked",
      payload: { deviceId: device.id, commandId, type, status, childId: device.childId },
    }).catch((err) => {
      const errorKind = err instanceof Error && err.name ? err.name : "Error";
      console.warn(`[commands] command_acked publish failed device=${device.id} commandId=${commandId} errorKind=${errorKind}`);
    });
  }
  return { deduplicated: stored.deduplicated };
}
