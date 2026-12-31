import { endCommandWaits, expireBeforeNewStart, expireEndedCommands, lockDeviceLifecycles } from "./deviceCommands.js";
import { writeEndOfProtectionLockDecision } from "./lockDecision.js";
import type { Child, Prisma } from "@prisma/client";
import { prisma } from "../db.js";
import { raiseAlertOnce } from "./alerts.js";
import { getEmailSender } from "./email/index.js";
import { MAY_READ_ALERTS } from "./push/notify.js";
import { protectionEndedEmail } from "./email/templates.js";
import { childGate, childGateFor, lastNewStart, releaseGatesEnforced } from "./marketGate.js";
import { publishChildRules } from "./ruleSync.js";

/**
 * The child as a parent's app gets it. Three stored fields are the server's own: who confirmed an end and when, and
 * the last new start, which travels only as `awaitingRestart` per device.
 */
export function childForParent<T extends object>(child: T) {
  const {
    protectionEndConfirmedAt: _endConfirmedAt, protectionEndConfirmedBy: _endConfirmedBy, protectionRestartedAt: _restartedAt, ...rest
  } = child as T & Partial<Pick<Child, "protectionEndConfirmedAt" | "protectionEndConfirmedBy" | "protectionRestartedAt">>;
  return rest;
}

export type ChildProfileUpdate = { displayName?: string; birthDate?: Date; avatarUrl?: string | null };
/** Set when a confirmed date closed the child: the names the notice to the other parents needs. */
export type ProtectionEnded = { familyId: string; childName: string; actorName: string };
export type ChildProfileResult = { ok: true; child: Child } | { ok: false; status: 403 | 404 | 409; error: string; otherParents?: boolean };

/**
 * Save a parent's edit of a child. A new date of birth (#1372) is more than a profile field:
 * - It never opens the age gate. While the stored date closes the gate (a US child under 13, or
 *   a child who has turned 18), a date that would open it is refused, so an edit cannot skip the block. The
 *   mistaken case goes to support. A child added before the date was asked for has none; the first date is
 *   accepted when it falls in the birth year already stored.
 * - It closes the gate only when the family's owner confirms it. A typing mistake must not end rules, Lock,
 *   location and SOS, and the consent check on the route would then refuse the correction as well. But a parent who
 *   says the child really is that age must be believed. So the first try is refused and changes nothing, and the
 *   same date with `confirmEndsProtection` is saved. The other parents are told, because SOS stops too.
 * - Who changed it, from what and to what is stored in the same transaction.
 * - Every age rule reads the stored date on each request, so nothing else holds an old age on the server. The
 *   phones are told to fetch their rules again.
 */
export async function updateChildProfile(input: {
  childId: string; parentId: string; data: ChildProfileUpdate; confirmEndsProtection?: boolean;
}): Promise<ChildProfileResult> {
  const { childId, parentId, data, confirmEndsProtection = false } = input;
  const outcome = await prisma.$transaction(async (tx: Prisma.TransactionClient) => {
    // #287 (Ahmed 8247984993 point 3): the device lifecycle locks first (the same order as enqueueDeviceCommand and
    // recordPinUnlock), then the child row, so a Lock cannot be written beside a protection end.
    await lockDeviceLifecycles(tx, childId);
    // Two edits at once are judged one after the other, each against the date the other left.
    await tx.$queryRaw`SELECT "id" FROM "Child" WHERE "id" = ${childId} FOR UPDATE`;
    const before = await tx.child.findUnique({
      where: { id: childId },
      select: { familyId: true, displayName: true, birthYear: true, birthDate: true, protectionRestartedAt: true, family: { select: { region: true, timezone: true, timezoneSource: true } } },
    });
    if (!before) return { ok: false as const, status: 404 as const, error: "child_not_found" };
    const newDate = data.birthDate;
    let ended: ProtectionEnded | null = null;
    let opened = false;
    const dateChanged = newDate !== undefined && newDate.getTime() !== before.birthDate?.getTime();
    if (dateChanged) {
      const signals = before.family ?? { region: null, timezone: null, timezoneSource: null };
      const completesYear = before.birthDate === null && newDate.getUTCFullYear() === before.birthYear;
      if (!completesYear && childGate(before.birthDate, signals) !== null && childGate(newDate, signals) === null) {
        return { ok: false as const, status: 403 as const, error: "birth_date_locked" };
      }
      if (childGate(newDate, signals) !== null) {
        if (!confirmEndsProtection) {
          const otherParents = (await tx.parent.count({ where: { familyId: before.familyId, id: { not: parentId }, ...MAY_READ_ALERTS } })) > 0;
          return { ok: false as const, status: 409 as const, error: "birth_date_closes_child", otherParents };
        }
        const parent = await tx.parent.findUnique({ where: { id: parentId }, select: { role: true, displayName: true, email: true } });
        if (parent?.role !== "owner") return { ok: false as const, status: 403 as const, error: "owner_role_required" };
        ended = {
          familyId: before.familyId,
          childName: before.displayName.trim() || "Child",
          actorName: (parent.displayName ?? "").trim() || parent.email,
        };
      }
      // The missing date was the only reason: protection starts now.
      opened = childGate(before.birthDate, signals) !== null && childGate(newDate, signals) === null;
      await tx.childBirthYearChange.create({
        data: {
          familyId: before.familyId, childId, parentId,
          fromYear: before.birthYear, toYear: newDate.getUTCFullYear(), fromDate: before.birthDate, toDate: newDate,
        },
      });
      await tx.ruleSet.updateMany({ where: { childId }, data: { rulesVersion: { increment: 1 } } });
    }
    const endedAt = ended ? new Date() : null;
    const child = await tx.child.update({
      where: { id: childId },
      data: newDate === undefined ? data : {
        ...data,
        birthYear: newDate.getUTCFullYear(),
        // Who confirmed the end and when, in the same transaction. An edit that leaves the child open clears it.
        ...(dateChanged
          ? { protectionEndConfirmedAt: endedAt, protectionEndConfirmedBy: ended ? parentId : null }
          : {}),
        // The new date can hide that a birthday opened the child: that start is written down here.
        ...(dateChanged ? { protectionRestartedAt: opened ? new Date() : lastNewStart(before) } : {}),
      },
    });
    // #287: the end of protection ends the waiting Lock/Unlock rows and writes the "unlocked" decision for each
    // device in the same transaction (a server time later than all of them).
    if (ended && endedAt) {
      await expireEndedCommands(childId, tx);
      await writeEndOfProtectionLockDecision(tx, childId, endedAt);
    }
    // #287 F2 ordering (Codex 8254427482): the new start's expiry and decision write happen in this same locked
    // transaction, so a Lock accepted right after the commit cannot be erased by a later second transaction.
    if (opened) await expireBeforeNewStart(tx, childId);
    return { ok: true as const, child, dateChanged, ended, opened };
  });
  if (!outcome.ok) return outcome;
  // The waiting computers are woken only after the commit (Ahmed 8247984993 point 2).
  if (outcome.ended) await endCommandWaits(childId);
  if (outcome.opened) await endCommandWaits(childId);
  if (outcome.dateChanged) await publishChildRules(childId);
  if (outcome.ended) await tellOtherParents(childId, parentId, outcome.ended);
  return { ok: true, child: outcome.child };
}

/** The change is already stored, so a failed notice is logged and never undoes it. It says neither the date nor the rule. */
async function tellOtherParents(childId: string, parentId: string, ended: ProtectionEnded): Promise<void> {
  const { familyId, childName, actorName } = ended;
  await raiseAlertOnce({
    childId,
    familyId,
    severity: "critical",
    category: "tamper",
    title: "OSRA protection has ended",
    body: `${actorName} confirmed a date of birth that ends OSRA for ${childName}. Rules, Lock, location, alerts and SOS no longer work on ${childName}'s devices.`,
    bodyKey: "alertBodyProtectionEnded",
    params: { who: actorName, child: childName },
    metadata: { type: "protection_ended" },
    excludeParentId: parentId,
  }).catch((err: unknown) => console.error(`[childProfile] protection_ended alert failed child=${childId}`, err));
  // A push can get lost, so each of them gets an email with the same words. It names neither the date nor the reason.
  const others = await prisma.parent
    .findMany({ where: { familyId, id: { not: parentId }, ...MAY_READ_ALERTS }, select: { email: true } })
    .catch(() => []);
  for (const { email } of others) {
    await getEmailSender().send(protectionEndedEmail(email, { childName, actorName }))
      .catch((err: unknown) => console.error(`[childProfile] protection_ended email failed child=${childId}`, err));
  }
}

/**
 * After a restore, for a child whose protection a parent had ended. The date of birth or the time zone closes a child, the
 * parent's word alone doesn't. The new date is lost with the database, so when the old one would open the child again, it
 * goes: without a date a child is closed, and the owner enters it again.
 */
export async function closeWithoutBirthDate(childId: string): Promise<void> {
  if (!releaseGatesEnforced() || (await childGateFor(childId)) !== null) return;
  await prisma.child.updateMany({ where: { id: childId }, data: { birthDate: null } });
}
