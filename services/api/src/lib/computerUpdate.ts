import { z } from "zod";
import type { Alert, Prisma } from "@prisma/client";
import { prisma } from "../db.js";
import { publishFamilyEvent } from "../realtime/gateway.js";
import { storeAlertOnce } from "./alerts.js";
import { computerNameInSentence } from "./deviceDisplayName.js";
import { deviceLifecycleLockKey } from "./deviceCommands.js";

/**
 * #624: while OSRA Kids is replaced on a Windows computer, nothing on it can say that something went wrong. So the
 * computer registers the update here first and doesn't begin without a 204. The version that runs afterwards, the new
 * one or the old one after a failed update, confirms it once its service runs and its web filter answers. When nobody
 * confirms in time, the parents read one alert, and a later confirmation closes it.
 */
export const UPDATE_NOT_CONFIRMED = "update_not_confirmed";

/** From the registered start until the parents are told, by the server's clock. A time until a message, no limit for a family. */
export const UPDATE_CONFIRM_WITHIN_MS = 10 * 60_000;

/** `updateId` is made by the computer, a new one for every try. */
export const UpdateStartSchema = z.object({ updateId: z.string().uuid(), build: z.number().int().min(1).max(1_000_000) }).strict();
export const UpdateConfirmSchema = z.object({ updateId: z.string().uuid() }).strict();

export interface UpdatingDevice { id: string; childId: string; platform: string }

export const lockComputer = (tx: Prisma.TransactionClient, deviceId: string) =>
  tx.$executeRaw`SELECT pg_advisory_xact_lock(hashtext(${deviceLifecycleLockKey(deviceId)}))`;

/**
 * `started` also answers a repeat, whose time still counts from the first one. `ended`: this try was confirmed already,
 * so nobody would notice if it began now; the computer needs a new id.
 */
export async function registerUpdateStart(
  device: UpdatingDevice, update: z.infer<typeof UpdateStartSchema>, now: Date = new Date(),
): Promise<"started" | "ended"> {
  return prisma.$transaction(async (tx) => {
    await lockComputer(tx, device.id);
    const row = (await tx.computerUpdate.findUnique({ where: { deviceId: device.id } })) ?? null;
    if (row?.updateId === update.updateId) return row.confirmedAt ? "ended" : "started";
    // The parents know that this computer hasn't confirmed. The next try doesn't tell them again.
    const alertedAt = row && !row.confirmedAt ? row.alertedAt : null;
    const data = { updateId: update.updateId, build: update.build, startedAt: now, confirmedAt: null, alertedAt };
    await tx.computerUpdate.upsert({ where: { deviceId: device.id }, create: { deviceId: device.id, ...data }, update: data });
    return "started";
  });
}

/** Only the try that counts now is confirmed: the late answer of an earlier one says nothing about it. */
export async function confirmUpdate(
  device: UpdatingDevice & { child: { familyId: string } }, updateId: string, now: Date = new Date(),
): Promise<void> {
  const closed = await prisma.$transaction(async (tx) => {
    await lockComputer(tx, device.id);
    const { count } = await tx.computerUpdate.updateMany({
      where: { deviceId: device.id, updateId, confirmedAt: null }, data: { confirmedAt: now },
    });
    if (count === 0) return [];
    const open = await tx.alert.findMany({
      where: { deviceId: device.id, category: "tamper", acknowledged: false, metadata: { path: ["type"], equals: UPDATE_NOT_CONFIRMED } },
      select: { id: true },
    });
    const alerts: Alert[] = [];
    for (const { id } of open) alerts.push(await tx.alert.update({ where: { id }, data: { acknowledged: true } }));
    return alerts;
  });
  for (const payload of closed) {
    void publishFamilyEvent(device.child.familyId, { type: "alert", payload, ts: now.toISOString() }).catch(() => undefined);
  }
}

/** Tells the parents about one computer, if its update is still not confirmed. True when it did. */
export async function tellUpdateNotConfirmed(deviceId: string, now: Date): Promise<boolean> {
  const stored = await prisma.$transaction(async (tx) => {
    await lockComputer(tx, deviceId);
    // Read again under the lock: it may have been confirmed, or told by another server, since the list was made.
    const row = await tx.computerUpdate.findFirst({
      where: { deviceId, ...overdue(now) },
      include: { device: { include: { child: { select: { familyId: true } } } } },
    });
    if (!row) return null;
    await tx.computerUpdate.update({ where: { deviceId }, data: { alertedAt: now } });
    const computer = computerNameInSentence(row.device);
    return storeAlertOnce({
      childId: row.device.childId,
      familyId: row.device.child.familyId,
      deviceId,
      severity: "critical",
      category: "tamper",
      title: `Update not confirmed on ${computer}`,
      body: `OSRA Kids is being updated on ${computer} and hasn't reported back yet. Until it does, Lock, the web filter ` +
        "and SOS may not work there. If this message stays, restart the computer.",
      bodyKey: "alertBodyUpdateNotConfirmed",
      params: { computer },
      dedupeKey: `${UPDATE_NOT_CONFIRMED}:${row.updateId}`,
      metadata: { type: UPDATE_NOT_CONFIRMED, build: row.build },
    }, tx);
  });
  if (!stored) return false;
  await stored.dispatch();
  return !stored.deduplicated;
}

/** Not confirmed in time, not told yet, on a computer that is still protected. */
export const overdue = (now: Date) => ({
  confirmedAt: null,
  alertedAt: null,
  startedAt: { lte: new Date(now.getTime() - UPDATE_CONFIRM_WITHIN_MS) },
  device: { is: { pairedAt: { not: null }, protectionRemovedAt: null } },
}) satisfies Prisma.ComputerUpdateWhereInput;
