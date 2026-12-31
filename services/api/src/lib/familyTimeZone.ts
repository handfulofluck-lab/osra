import type { Prisma } from "@prisma/client";
import { prisma } from "../db.js";
import { checkActiveConsent } from "./consent.js";
import { raiseAlertOnce, type RaiseAlertInput } from "./alerts.js";
import { utcOffsetMinutes } from "./digestSchedule.js";
import { getEmailSender, type EmailMessage } from "./email/index.js";
import { MAY_READ_ALERTS } from "./push/notify.js";
import { timeZoneCheckEmail, timeZoneProtectionEndedEmail } from "./email/templates.js";
import { deviceLifecycleLockKey, endCommandWaits, expireBeforeNewStart, expireEndedCommands, lockDeviceLifecycles } from "./deviceCommands.js";
import { writeEndOfProtectionLockDecision } from "./lockDecision.js";
import { childGate, closedByTimeZone, lastNewStart, type MarketSignals } from "./marketGate.js";
import { publishChildRules } from "./ruleSync.js";

/**
 * The family's time zone also decides the age gate (#1372): a zone can close a child for whom OSRA may not run
 * there. Two ways lead to a new zone, and they are treated differently:
 * - The owner chooses one. Like a date of birth, a zone that would close a child is refused first and changes
 *   nothing; the same zone with the confirmation is saved, the end is stored as confirmed, and the other parents are told.
 * - The server fills an unset zone once from the owner's phone. The zone counts at once, but nobody has confirmed
 *   anything, so the end is not confirmed, every parent is told, and the owner is asked until they answer.
 */
const CHILD_SELECT = {
  id: true, displayName: true, birthDate: true, protectionEndConfirmedAt: true, protectionRestartedAt: true,
} as const;
type GateChild = Prisma.ChildGetPayload<{ select: typeof CHILD_SELECT }>;
export type NamedChild = { id: string; displayName: string };

const named = ({ id, displayName }: NamedChild): NamedChild => ({ id, displayName: displayName.trim() || "Child" });

/** The children whose protection stopped with a filled zone that the owner has not answered yet. */
export function awaitingTimeZoneAnswer(
  children: ReadonlyArray<GateChild>, family: MarketSignals,
): NamedChild[] {
  if (family.timezoneSource !== "device") return [];
  return children.filter((c) => c.protectionEndConfirmedAt === null && closedByTimeZone(c.birthDate, family)).map(named);
}

export type TimeZoneResult =
  | { ok: true; family: { id: string; timezone: string; timezoneSource: string } }
  | { ok: false; status: 404; error: "family_not_found" }
  | { ok: false; status: 409; error: "timezone_closes_child"; children: NamedChild[]; otherParents: boolean };

/** The owner's own choice. The route has checked the role and the zone. */
export async function chooseFamilyTimeZone(input: {
  familyId: string; parentId: string; timezone: string; confirmEndsProtection?: boolean;
}): Promise<TimeZoneResult> {
  const { familyId, parentId, timezone, confirmEndsProtection = false } = input;
  const outcome = await prisma.$transaction(async (tx) => {
    // #287 (Ahmed 8248281064): the device lifecycle locks of the family's children FIRST, then the Family row —
    // `recordPinUnlock` holds a phone's lifecycle lock and then needs a share of the Family row; the other order
    // would wait on each other.
    const familyDevices = (await tx.device.findMany({
      where: { child: { familyId } },
      select: { id: true },
      orderBy: { id: "asc" },
    })) ?? [];
    for (const { id: deviceId } of familyDevices) {
      await tx.$executeRaw`SELECT pg_advisory_xact_lock(hashtext(${deviceLifecycleLockKey(deviceId)}))`;
    }
    // Two changes at once are judged one after the other.
    await tx.$queryRaw`SELECT "id" FROM "Family" WHERE "id" = ${familyId} FOR UPDATE`;
    const before = await tx.family.findUnique({
      where: { id: familyId },
      select: { region: true, timezone: true, timezoneSource: true, children: { select: CHILD_SELECT } },
    });
    if (!before) return { ok: false as const, status: 404 as const, error: "family_not_found" as const };
    const after = { region: before.region, timezone, timezoneSource: "parent" };
    const awaiting = new Set(awaitingTimeZoneAnswer(before.children, before).map((c) => c.id));
    const closing: GateChild[] = [];
    const opening: GateChild[] = [];
    const now = new Date();
    // The new zone can hide that a birthday opened the child: write that start down first.
    const byBirthday = new Map<string, Date>();
    for (const child of before.children) {
      const wasOpen = childGate(child.birthDate, before) === null;
      const staysOpen = childGate(child.birthDate, after) === null;
      if (!staysOpen && (wasOpen || awaiting.has(child.id))) closing.push(child);
      if (staysOpen && !wasOpen) opening.push(child);
      const start = lastNewStart({ ...child, family: before }, now);
      if (start && start.getTime() !== child.protectionRestartedAt?.getTime()) byBirthday.set(child.id, start);
    }
    if (closing.length > 0 && !confirmEndsProtection) {
      const otherParents = (await tx.parent.count({ where: { familyId, id: { not: parentId }, ...MAY_READ_ALERTS } })) > 0;
      return { ok: false as const, status: 409 as const, error: "timezone_closes_child" as const, children: closing.map(named), otherParents };
    }
    const family = await tx.family.update({ where: { id: familyId }, data: { timezone, timezoneSource: "parent" } });
    for (const [id, protectionRestartedAt] of byBirthday) await tx.child.update({ where: { id }, data: { protectionRestartedAt } });
    if (closing.length > 0) {
      const endedAt = new Date();
      await tx.child.updateMany({
        where: { id: { in: closing.map((c) => c.id) } },
        data: { protectionEndConfirmedAt: endedAt, protectionEndConfirmedBy: parentId },
      });
      // #287: the end of protection lifts the parent's Lock in the same transaction: the waiting Lock/Unlock rows
      // end and each device's decision becomes "unlocked" at a server time later than all of them.
      for (const { id } of closing) {
        await expireEndedCommands(id, tx);
        await writeEndOfProtectionLockDecision(tx, id, endedAt);
      }
    }
    if (opening.length > 0) {
      await tx.child.updateMany({
        where: { id: { in: opening.map((c) => c.id) } },
        data: { protectionEndConfirmedAt: null, protectionEndConfirmedBy: null, protectionRestartedAt: new Date() },
      });
      // #287 F2 ordering (Codex 8254427482): each opening child's expiry and decision write happen in this same
      // locked transaction, before the commit makes the new start visible.
      for (const { id } of opening) await expireBeforeNewStart(tx, id);
    }
    const changed = [...closing, ...opening].map((c) => c.id);
    if (changed.length > 0) {
      await tx.ruleSet.updateMany({ where: { childId: { in: changed } }, data: { rulesVersion: { increment: 1 } } });
    }
    return { ok: true as const, family, closing: closing.map(named), opening: opening.map(named), changed };
  });
  if (!outcome.ok) return outcome;
  // A new start ends the open commands of its pair inside the restart transaction above (#287, Codex 8254427482);
  // the waiting computers are woken only after the commit (Ahmed 8247984993 point 2), for closing and opening alike.
  for (const { id } of outcome.closing) await endCommandWaits(id);
  for (const { id } of outcome.opening) await endCommandWaits(id);
  for (const childId of outcome.changed) await publishQuietly(childId);
  if (outcome.closing.length > 0) await tellConfirmed(familyId, outcome.closing, parentId);
  if (outcome.opening.length > 0) await tellOnAgain(familyId, outcome.opening);
  const { id, timezoneSource } = outcome.family;
  return { ok: true, family: { id, timezone: outcome.family.timezone, timezoneSource } };
}

/**
 * ADR-0020: an unset zone is filled once, in one conditional statement. A zone set before is never touched.
 * What follows from it is best effort: a failure there must not refuse a sign-in.
 */
export async function fillFamilyTimeZone(familyId: string, timezone: string): Promise<void> {
  const { count } = await prisma.family.updateMany({
    where: { id: familyId, timezoneSource: "default" },
    data: { timezone, timezoneSource: "device" },
  });
  if (count === 0) return;
  try {
    const family = await prisma.family.findUnique({
      where: { id: familyId },
      select: { region: true, timezone: true, timezoneSource: true, children: { select: CHILD_SELECT } },
    });
    const closed = family ? awaitingTimeZoneAnswer(family.children, family) : [];
    if (closed.length === 0) return;
    await prisma.ruleSet.updateMany({ where: { childId: { in: closed.map((c) => c.id) } }, data: { rulesVersion: { increment: 1 } } });
    for (const { id } of closed) {
      await prisma.$transaction(async (tx) => {
        await lockDeviceLifecycles(tx, id);
        await expireEndedCommands(id, tx);
        await writeEndOfProtectionLockDecision(tx, id, new Date());
      });
      await endCommandWaits(id);
      await publishQuietly(id);
    }
    await askToCheck(familyId, closed, timezone);
  } catch (err) {
    console.error(`[familyTimeZone] follow-up of the filled zone failed family=${familyId}`, err);
  }
}

async function publishQuietly(childId: string): Promise<void> {
  await publishChildRules(childId)
    .catch((err: unknown) => console.error(`[familyTimeZone] rules notice failed child=${childId}`, err));
}

/** As the app's own list shows a zone: "New York (GMT-5)". */
function zoneLabel(timezone: string): string {
  const minutes = utcOffsetMinutes(new Date(), timezone);
  const hours = Math.floor(Math.abs(minutes) / 60);
  const rest = Math.abs(minutes) % 60;
  const offset = `${minutes < 0 ? "-" : "+"}${hours}${rest === 0 ? "" : `:${String(rest).padStart(2, "0")}`}`;
  return `${timezone.split("/").at(-1)!.replaceAll("_", " ")} (GMT${offset})`;
}

/** A failed notice is logged and never undoes the change. */
async function notify(familyId: string, child: NamedChild, alert: Pick<RaiseAlertInput, "title" | "body" | "bodyKey" | "params" | "metadata" | "excludeParentId"> & { severity?: RaiseAlertInput["severity"] }): Promise<void> {
  await raiseAlertOnce({ childId: child.id, familyId, severity: "critical", category: "tamper", ...alert })
    .catch((err: unknown) => console.error(`[familyTimeZone] alert failed child=${child.id}`, err));
}

async function mail(childId: string, message: EmailMessage): Promise<void> {
  await getEmailSender().send(message)
    .catch((err: unknown) => console.error(`[familyTimeZone] email failed child=${childId}`, err));
}

/** The owner confirmed: every other parent is told. Names neither the zone nor the rule. */
async function tellConfirmed(familyId: string, children: NamedChild[], ownerId: string): Promise<void> {
  const others = await prisma.parent
    .findMany({ where: { familyId, id: { not: ownerId }, ...MAY_READ_ALERTS }, select: { email: true } }).catch(() => []);
  for (const child of children) {
    const { id, displayName } = child;
    await notify(familyId, child, {
      title: "OSRA protection has ended",
      body: `With the family's time zone, OSRA ends for ${displayName}. Rules, Lock, location, alerts and SOS no longer work on ${displayName}'s devices.`,
      bodyKey: "alertBodyTimeZoneEnded",
      params: { child: displayName },
      metadata: { type: "protection_ended" },
      excludeParentId: ownerId,
    });
    for (const { email } of others) await mail(id, timeZoneProtectionEndedEmail(email, { childName: displayName }));
  }
}

/**
 * The owner put the zone right. Every parent was told that OSRA had stopped, so every parent hears that it is back.
 * Not for a child whose consent is missing: there protection stays off.
 */
async function tellOnAgain(familyId: string, children: NamedChild[]): Promise<void> {
  for (const child of children) {
    const on = await checkActiveConsent(child.id).then((r) => r.active).catch(() => false);
    if (!on) continue;
    await notify(familyId, child, {
      severity: "info",
      title: "OSRA protection is on again",
      body: `The family's time zone was changed, and OSRA works for ${child.displayName} again. Check that each device is protected.`,
      bodyKey: "alertBodyProtectionOnAgain",
      params: { child: child.displayName },
      metadata: { type: "protection_on_again" },
    });
  }
}

/**
 * Nobody has confirmed the filled zone: every parent is told, the owner too. The family shares one alert, so its text
 * is true for all of them; the app shows the owner the question instead, and only the owner's email asks.
 */
async function askToCheck(familyId: string, children: NamedChild[], timezone: string): Promise<void> {
  const parents = await prisma.parent.findMany({ where: { familyId, ...MAY_READ_ALERTS }, select: { email: true, role: true } }).catch(() => []);
  for (const child of children) {
    const { id, displayName } = child;
    await notify(familyId, child, {
      title: "Check the family's time zone",
      body: `With the family's time zone, OSRA has stopped for ${displayName}. The family owner is asked to check it.`,
      bodyKey: "alertBodyTimeZoneCheck",
      params: { child: displayName, zone: timezone },
      metadata: { type: "time_zone_check" },
    });
    for (const { email, role } of parents) {
      await mail(id, timeZoneCheckEmail(email, { childName: displayName, ...(role === "owner" ? { zone: zoneLabel(timezone) } : {}) }));
    }
  }
}
