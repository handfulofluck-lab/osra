import type { Child, Prisma } from "@prisma/client";
import { prisma } from "../db.js";
import { childGate } from "./marketGate.js";
import { publishChildRules } from "./ruleSync.js";

export type ChildProfileUpdate = { displayName?: string; birthYear?: number; avatarUrl?: string | null };
export type ChildProfileResult = { ok: true; child: Child } | { ok: false; status: 403 | 404 | 409; error: string };

/**
 * Save a parent's edit of a child. A new birth year (#1372) is more than a profile field:
 * - It never opens the age gate. While the stored year closes the gate (a US child who may be under 13, or a
 *   child who may be 18), a year that would open it is refused, so an edit cannot skip the block. The mistaken
 *   case goes to support.
 * - It never closes the gate either. A typing mistake must not end rules, Lock, location and SOS, and the consent
 *   check on the route would then refuse the correction as well.
 * - Who changed it, from what and to what is stored in the same transaction.
 * - Every age rule reads the stored year on each request, so nothing else holds an old age on the server. The
 *   phones are told to fetch their rules again.
 */
export async function updateChildProfile(input: {
  childId: string; parentId: string; data: ChildProfileUpdate;
}): Promise<ChildProfileResult> {
  const { childId, parentId, data } = input;
  const outcome = await prisma.$transaction(async (tx: Prisma.TransactionClient) => {
    // Two edits at once are judged one after the other, each against the year the other left.
    await tx.$queryRaw`SELECT "id" FROM "Child" WHERE "id" = ${childId} FOR UPDATE`;
    const before = await tx.child.findUnique({
      where: { id: childId },
      select: { familyId: true, birthYear: true, family: { select: { region: true, timezone: true, timezoneSource: true } } },
    });
    if (!before) return { ok: false as const, status: 404 as const, error: "child_not_found" };
    const yearChanged = data.birthYear !== undefined && data.birthYear !== before.birthYear;
    if (yearChanged) {
      const signals = before.family ?? { region: null, timezone: null, timezoneSource: null };
      if (childGate(before.birthYear, signals) !== null && childGate(data.birthYear, signals) === null) {
        return { ok: false as const, status: 403 as const, error: "birth_year_locked" };
      }
      if (childGate(data.birthYear, signals) !== null) {
        return { ok: false as const, status: 409 as const, error: "birth_year_closes_child" };
      }
      await tx.childBirthYearChange.create({
        data: { familyId: before.familyId, childId, parentId, fromYear: before.birthYear, toYear: data.birthYear! },
      });
      await tx.ruleSet.updateMany({ where: { childId }, data: { rulesVersion: { increment: 1 } } });
    }
    const child = await tx.child.update({ where: { id: childId }, data });
    return { ok: true as const, child, yearChanged };
  });
  if (!outcome.ok) return outcome;
  if (outcome.yearChanged) await publishChildRules(childId, "birth_year_changed");
  return { ok: true, child: outcome.child };
}
