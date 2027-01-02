import type { Prisma } from "@prisma/client";
import { prisma } from "../db.js";
import { publishFamilyEvent } from "../realtime/gateway.js";
import { storeAlertOnce } from "./alerts.js";
import { deviceLifecycleLockKey, ENDS, isTakenBack, SCREEN_COMMANDS, SUPERSEDED, TAKEN_BACK, ttlFor } from "./deviceCommands.js";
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
 *
 * #2248: `openMinutes` is the time the parent chose on the phone. Its end is counted here, by the server's clock.
 */
export async function recordPinUnlock(
  device: PinUnlockDevice,
  report: { id: string; waitedMs?: number; openMinutes?: number },
  now: Date = new Date(),
): Promise<{ deduplicated: boolean }> {
  const lastContact = Math.min(device.lastSeen.getTime(), now.getTime());
  const openedAt = report.waitedMs === undefined ? lastContact : now.getTime() - report.waitedMs;
  const shownAt = new Date(Math.max(openedAt, lastContact));
  const opened = new Date(openedAt);
  const name = deviceDisplayName(device, "The phone");
  const chosenEnd = report.openMinutes === undefined ? null : openedAt + report.openMinutes * 60_000;
  // Without `waitedMs` the phone was restarted, and a restart ends the chosen time.
  const openUntil = chosenEnd === null ? null
    : new Date(report.waitedMs === undefined ? Math.min(chosenEnd, now.getTime()) : chosenEnd);

  const endings: WrittenCommand[] = [];

  const stored = await prisma.$transaction(async (tx) => {
    // The same locks in the same order as `enqueueDeviceCommand`, so a Lock sent now is either before or after this.
    await tx.$executeRaw`SELECT pg_advisory_xact_lock(hashtext(${deviceLifecycleLockKey(device.id)}))`;
    await tx.$queryRaw`SELECT id FROM "Child" WHERE id = ${device.childId} FOR UPDATE`;
    // What the PIN ended, read before the alert is written: the alert says until when only if something locks again.
    const ended: string[] = [];
    for (const [ending, type] of Object.entries(ENDS)) {
      const latest = await tx.deviceCommand.findFirst({
        // `expiresAt` only ends the waiting: a Lock the phone confirmed goes on after it. One that ran out unconfirmed
        // never reached the phone, and must not hide the confirmed one before it.
        where: {
          deviceId: device.id,
          type: { in: [type, ending] },
          createdAt: { lt: opened },
          // With a chosen time, an Unlock the phone never fetched ends below. The Lock before it is what the PIN opened.
          ...(openUntil ? { NOT: { type: ending, status: "pending" } } : {}),
          // One that a computer took back was confirmed too.
          OR: [{ status: "acked" }, { expiresAt: { gt: opened } }, { status: "delivered", result: { path: ["reason"], equals: TAKEN_BACK } }],
        },
        orderBy: { createdAt: "desc" },
        select: { type: true },
      });
      if (latest?.type === type) ended.push(type);
    }
    const current = await tx.pinOpening.findUnique({ where: { deviceId: device.id } });
    // A new choice while an earlier time still runs replaces only its end: what that PIN ended is still to come back.
    // An earlier opening without a time brings nothing back, so a time chosen after it doesn't either.
    const runs = current && !current.closedAt && !current.lockedAgainAt && current.openedAt <= opened &&
      (current.openUntil !== null || openUntil === null);
    if (runs) {
      for (const [ending, type] of Object.entries(ENDS)) {
        if (ended.includes(type) || !current.ended.includes(type)) continue;
        // The parent's own later word, such as "internet on", that the phone confirmed.
        const later = await tx.deviceCommand.findFirst({
          where: { deviceId: device.id, type: { in: [type, ending] }, status: "acked", createdAt: { gt: current.openedAt } },
          select: { id: true },
        });
        if (!later) ended.push(type);
      }
    }
    // Without a time, a bedtime alone or nothing leaves nothing for a parent to lock again.
    const counts = openUntil !== null || ended.length > 0;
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
        metadata: {
          type: UNLOCKED_BY_PARENT_PIN,
          unlockedAt: shownAt.toISOString(),
          ...(counts ? { openUntil: openUntil?.toISOString() ?? null } : {}),
        },
        dedupeKey: `pin_unlock:${report.id}`,
      },
      tx,
    );
    const skipped = await tx.deviceCommand.findMany({
      where: { deviceId: device.id, type: { in: Object.values(ENDS) }, status: "delivered", createdAt: { gte: opened }, expiresAt: { gt: now } },
      select: { id: true, result: true },
    });
    for (const { id, result } of skipped) {
      // A computer ran this one after the opening, and has it already.
      if (isTakenBack(result)) continue;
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
      await tx.deviceCommand.updateMany({
        where: { deviceId: device.id, type, status: { in: ["pending", "delivered"] }, createdAt: { lt: opened } },
        data: { status: "expired" },
      });
      if (openUntil) {
        // An Unlock from before the PIN would arrive after the chosen time and open the phone again.
        await tx.deviceCommand.updateMany({
          where: { deviceId: device.id, type: ending, status: { in: ["pending", "delivered"] }, createdAt: { lt: opened } },
          data: { status: "expired", result: { reason: SUPERSEDED } },
        });
      }
      if (!ended.includes(type)) continue;
      // The Parent app reads the state from the newest command of the pair. Already done, so never offered to the phone.
      endings.push(await writeDone(tx, device.id, ending, opened, now, "parent_pin"));
    }
    // The report of an older opening can arrive after that of a newer one, which stays the current one.
    if (current && current.openedAt > opened) return alert;
    // A phone that reports after its time was up is awake already: it needs no push.
    const opening = {
      reportId: report.id, openedAt: opened, openUntil, ended,
      wokenAt: openUntil && openUntil <= now ? now : null, lockedAgainAt: null, closedAt: counts ? null : now,
    };
    await tx.pinOpening.upsert({ where: { deviceId: device.id }, create: { deviceId: device.id, ...opening }, update: opening });
    return alert;
  }, { maxWait: 5000, timeout: 10000 });

  void stored.dispatch().catch(() => undefined);
  announce(device, endings);
  return { deduplicated: stored.deduplicated };
}

/** The reasons of the rows of `writeDone`. */
const WRITTEN_HERE: ReadonlySet<string> = new Set(["parent_pin", "pin_time_over", "pin_return_ended"]);

interface WrittenCommand { id: string; type: string; status: string }

/** A command the phone has already done, so it is never offered to it. */
function writeDone(
  tx: Prisma.TransactionClient, deviceId: string, type: string, at: Date, now: Date, reason: string,
): Promise<WrittenCommand> {
  return tx.deviceCommand.create({
    select: { id: true, type: true, status: true },
    data: {
      deviceId,
      type,
      requestedBy: "system",
      status: "acked",
      createdAt: at,
      deliveredAt: now,
      ackedAt: now,
      expiresAt: new Date(at.getTime() + ttlFor(type) * 1000),
      result: { reason },
    },
  });
}

function announce(device: PinUnlockDevice, commands: WrittenCommand[]): void {
  for (const { id: commandId, type, status } of commands) {
    void publishFamilyEvent(device.child.familyId, {
      type: "command_acked",
      payload: { deviceId: device.id, commandId, type, status, childId: device.childId },
    }).catch((err) => {
      const errorKind = err instanceof Error && err.name ? err.name : "Error";
      console.warn(`[commands] command_acked publish failed device=${device.id} commandId=${commandId} errorKind=${errorKind}`);
    });
  }
}

/** A command that still waits was sent right after the newest confirmed one, so nothing fits between the two. */
class NoPlaceYet extends Error {}

/**
 * When a row of `writeDone` belongs to `since`, but before every command that still waits: a confirmed Lock, Pause,
 * Unlock or Resume at the same time or later would stop a waiting one of any of the four (`currentScreenRequest`).
 */
async function placeFor(tx: Prisma.TransactionClient, deviceId: string, type: string, since: number, after: Date, now: Date): Promise<Date> {
  const group = SCREEN_COMMANDS.has(type) ? [...SCREEN_COMMANDS] : Object.entries(ENDS).find((pair) => pair.includes(type))!;
  const waiting = await tx.deviceCommand.findFirst({
    where: { deviceId, type: { in: group }, status: { in: ["pending", "delivered"] }, createdAt: { gt: after }, expiresAt: { gt: now } },
    orderBy: { createdAt: "asc" },
    select: { createdAt: true },
  });
  const at = Math.min(Math.max(since, after.getTime() + 1), waiting ? waiting.createdAt.getTime() - 1 : Infinity);
  if (at <= after.getTime()) throw new NoPlaceYet();
  return new Date(at);
}

/** False when there is no place yet: nothing was written, and the phone sends the report again at its next contact. */
async function unlessNoPlace(work: Promise<void>): Promise<boolean> {
  try {
    await work;
    return true;
  } catch (error) {
    if (error instanceof NoPlaceYet) return false;
    throw error;
  }
}

function announceOpening(device: PinUnlockDevice): void {
  void publishFamilyEvent(device.child.familyId, {
    type: "pin_opening_changed", payload: { deviceId: device.id, childId: device.childId },
  }).catch((err) => console.warn(`[commands] pin_opening_changed publish failed device=${device.id} errorKind=${err instanceof Error ? err.name : "Error"}`));
}

/**
 * #2248: the time chosen with the PIN is over. `locked`: what the PIN ended is on again. Otherwise nothing was left to
 * come back, for instance because the Lock's own 24 hours were over.
 *
 * It counts only for the opening the server knows as the current one: a parent's later Lock or Unlock that the phone
 * confirmed has closed it, and a late report must not undo that.
 *
 * `waitedMs` as in `recordPinUnlock`; the time is never before the opening. `screen` and `internet`: which of the two came
 * back. Without them (a build before they existed) `locked` counts for everything that the PIN had ended.
 */
export function recordPinRelock(
  device: PinUnlockDevice,
  report: { id: string; waitedMs?: number; locked: boolean; screen?: boolean; internet?: boolean },
  now: Date = new Date(),
): Promise<boolean> {
  return unlessNoPlace(pinRelock(device, report, now));
}

async function pinRelock(
  device: PinUnlockDevice,
  report: Parameters<typeof recordPinRelock>[1],
  now: Date,
): Promise<void> {
  const reportedAt = report.waitedMs === undefined
    ? Math.min(device.lastSeen.getTime(), now.getTime())
    : now.getTime() - report.waitedMs;

  const written = await prisma.$transaction(async (tx) => {
    await tx.$executeRaw`SELECT pg_advisory_xact_lock(hashtext(${deviceLifecycleLockKey(device.id)}))`;
    await tx.$queryRaw`SELECT id FROM "Child" WHERE id = ${device.childId} FOR UPDATE`;
    const opening = await tx.pinOpening.findUnique({ where: { deviceId: device.id } });
    if (!opening || opening.reportId !== report.id || opening.lockedAgainAt || opening.closedAt) return null;
    const lockedAgainAt = new Date(Math.max(reportedAt, opening.openedAt.getTime() + 1));
    if (report.locked && report.screen !== false && opening.ended.some((type) => type !== "pause_internet")) {
      await tx.pinOpening.update({ where: { deviceId: device.id }, data: { lockedAgainAt } });
    } else {
      // A bedtime or a paused internet has a line of its own in the Parent app; "locked again" would outlive it.
      await tx.pinOpening.update({ where: { deviceId: device.id }, data: { closedAt: now } });
    }
    if (!report.locked) return [];

    const commands: WrittenCommand[] = [];
    for (const type of opening.ended) {
      if ((type === "pause_internet" ? report.internet : report.screen) === false) continue;
      const ending = Object.keys(ENDS).find((key) => ENDS[key] === type)!;
      const pair = { deviceId: device.id, type: { in: [type, ending] } };
      const latest = await tx.deviceCommand.findFirst({
        where: { ...pair, status: "acked" }, orderBy: { createdAt: "desc" }, select: { createdAt: true },
      });
      // The parent's own later word was confirmed, such as "internet on".
      if (latest && latest.createdAt > opening.openedAt) continue;
      // One that still waits stays the newest: once the phone confirms it, the Parent app must read it as the state.
      const at = await placeFor(tx, device.id, type, lockedAgainAt.getTime(), opening.openedAt, now);
      commands.push(await writeDone(tx, device.id, type, at, now, "pin_time_over"));
    }
    return commands;
  }, { maxWait: 5000, timeout: 10000 });

  if (!written) return;
  announce(device, written);
  // A bedtime alone has no command, so an open Parent app needs a message of its own to read the phone again.
  announceOpening(device);
}

/**
 * What the PIN's time brought back can change once more without a command: the phone lifts a Lock whose end iOS no longer
 * knows, a shield reaches its own end, and a paused internet stays on when an Unlock arrives before the whole return was
 * reported. `screen` and `internet` say what is on now; a missing one says nothing.
 *
 * It counts also after a parent's command has closed the opening, but never against a later word of a parent that the
 * phone confirmed, and only for what this PIN had ended. A repeat finds the state it would write and writes nothing.
 */
export function recordPinState(
  device: PinUnlockDevice,
  report: { id: string; waitedMs?: number; screen?: boolean; internet?: boolean },
  now: Date = new Date(),
): Promise<boolean> {
  return unlessNoPlace(pinState(device, report, now));
}

async function pinState(
  device: PinUnlockDevice,
  report: Parameters<typeof recordPinState>[1],
  now: Date,
): Promise<void> {
  const reportedAt = report.waitedMs === undefined
    ? Math.min(device.lastSeen.getTime(), now.getTime())
    : now.getTime() - report.waitedMs;

  const written = await prisma.$transaction(async (tx) => {
    await tx.$executeRaw`SELECT pg_advisory_xact_lock(hashtext(${deviceLifecycleLockKey(device.id)}))`;
    await tx.$queryRaw`SELECT id FROM "Child" WHERE id = ${device.childId} FOR UPDATE`;
    const opening = await tx.pinOpening.findUnique({ where: { deviceId: device.id } });
    if (!opening || opening.reportId !== report.id) return null;
    const since = Math.max(reportedAt, opening.openedAt.getTime() + 1);
    // Without the phone's clock it can have happened at any time since the opening, so each later word of a parent counts.
    const earliest = report.waitedMs === undefined ? opening.openedAt : new Date(since);

    const commands: WrittenCommand[] = [];
    for (const type of opening.ended) {
      const isInternet = type === "pause_internet";
      const isOn = isInternet ? report.internet : report.screen;
      if (isOn === undefined) continue;
      const ending = Object.keys(ENDS).find((key) => ENDS[key] === type)!;
      const pair = { deviceId: device.id, type: { in: [type, ending] } };
      // Lock and Pause are one shield on the phone, so a parent's word about either counts for both.
      const confirmed = await tx.deviceCommand.findMany({
        where: {
          deviceId: device.id, type: { in: isInternet ? [type, ending] : [...SCREEN_COMMANDS] },
          status: "acked", ackedAt: { gte: earliest },
        },
        select: { result: true },
      });
      // The rows written here carry the time of their report, which says nothing about the order on the phone.
      const later = confirmed.some(({ result }) => !WRITTEN_HERE.has((result as { reason?: string } | null)?.reason ?? ""));
      if (later) continue;
      const latest = await tx.deviceCommand.findFirst({
        where: { ...pair, status: "acked" }, orderBy: { createdAt: "desc" }, select: { type: true, createdAt: true, result: true },
      });
      const wanted = isOn ? type : ending;
      if (!latest || latest.type === wanted) continue;
      // What ended never comes back in the same opening: this is a late copy of an earlier report.
      if (isOn && (latest.result as { reason?: string } | null)?.reason === "pin_return_ended") continue;
      const at = await placeFor(tx, device.id, wanted, since, latest.createdAt, now);
      commands.push(await writeDone(tx, device.id, wanted, at, now, isOn ? "pin_time_over" : "pin_return_ended"));
    }
    // "Locked again at" would outlive the Lock.
    const isOver = report.screen === false && opening.lockedAgainAt !== null && opening.closedAt === null;
    if (isOver) await tx.pinOpening.update({ where: { deviceId: device.id }, data: { closedAt: now } });
    return { commands, isOver };
  }, { maxWait: 5000, timeout: 10000 });

  if (!written) return;
  announce(device, written.commands);
  if (written.isOver) announceOpening(device);
}
