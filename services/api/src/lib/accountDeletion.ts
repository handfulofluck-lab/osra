import argon2 from "argon2";
import type { Prisma } from "@prisma/client";
import { z } from "zod";
import { prisma } from "../db.js";
import { getRedis } from "../redis.js";
import { publishFamilyEvent } from "../realtime/gateway.js";
import { accountUseMark } from "./accountUse.js";
import { DEVICE_TOKEN_TTL_SECONDS } from "./deviceToken.js";
import { verifyTotpFresh } from "./mfaVerify.js";
import { digitsSchema } from "./digits.js";
import { invalidateSessionsBefore, tombstoneParentSessions } from "./sessions.js";
import { eraseChildData } from "./usageModel.js";

/**
 * Account deletion (#442 PR 1, the design in comment 6495864112): what Google Play requires of an app
 * that creates accounts. Two operations, chosen by the caller's role:
 *
 *  - the **owner** deletes the whole family (`DELETE /v1/family`): every child through the ADR-0013
 *    cascade, then the family-scoped rows, then every parent's rows, every `Parent`, the `Family`;
 *  - anyone else deletes **only themselves** (`DELETE /v1/me`): their `Parent` row and the rows that
 *    are theirs alone. The family and the children stay.
 *
 * There is no grace period. Re-authentication is the safeguard, and an "undo" would mean keeping a
 * child's data we told the parent we had deleted.
 *
 * Every table with a `familyId`, `parentId` or `childId` column must be named in
 * `CHILD_SCOPED_DELETE_ORDER` (usageModel.ts), in one of the lists below, or in [KEPT_ON_DELETION] with
 * its reason. `test/account-deletion.test.ts` reads `schema.prisma` and fails when a table is in none,
 * so a new table cannot escape the deletion by being forgotten.
 */

/** What both deletions take: the password, and the authenticator code when MFA is on. */
export const ReauthSchema = z.object({
  password: z.string().min(1).max(256),
  mfaCode: digitsSchema(6).optional(),
});

type ParentForReauth = { id: string; passwordHash: string; mfaEnabled: boolean; mfaSecret: string | null };

/**
 * Check the proof a deletion needs. Email possession alone is never enough (ADR-0031 made MFA hard to
 * bypass, and deletion must not become the easy way around it). Returns the refusal, or null.
 *
 * `mfa_reenroll_required` mirrors `/login` (#183): MFA is the account's policy but no factor is bound,
 * so there is nothing to ask a code from, and the password alone must not be enough here either.
 */
export async function checkReauth(parent: ParentForReauth, body: z.infer<typeof ReauthSchema>): Promise<"reauth_failed" | "mfa_reenroll_required" | null> {
  const passwordOk = await argon2.verify(parent.passwordHash, body.password).catch(() => false);
  if (!passwordOk) return "reauth_failed";
  if (!parent.mfaEnabled) return null;
  if (!parent.mfaSecret) return "mfa_reenroll_required";
  if (!body.mfaCode || !(await verifyTotpFresh(parent.id, parent.mfaSecret, body.mfaCode))) return "reauth_failed";
  return null;
}

type FamilyScope = { familyId: string; parentIds: string[] };
type DeleteMany = (args: { where: unknown }) => Promise<{ count: number }>;

/**
 * The family's own rows and every parent's rows, deleted in one transaction **after** the children.
 * The order respects the foreign keys: the parent-scoped rows before `parent`. `family` itself is
 * deleted last, outside this list, because it is `delete`, not `deleteMany`.
 *
 * `consentRecord` is not here: the child cascade removes every consent of this family's children. One that a
 * parent gave in an earlier family belongs to that family's child and stays there.
 */
export const FAMILY_SCOPED_DELETES: Record<string, (s: FamilyScope) => unknown> = {
  familyInvite: (s) => ({ familyId: s.familyId }),
  familyPurchase: (s) => ({ familyId: s.familyId }),
  replacedPurchase: (s) => ({ familyId: s.familyId }),
  // #2024: the pause and who was warned of it; the warnings hang on the pause.
  pauseWarning: (s) => ({ familyId: s.familyId }),
  servicePause: (s) => ({ familyId: s.familyId }),
  // #1477: what the store charged, for the parent of a US child under 13.
  familyCharge: (s) => ({ familyId: s.familyId }),
  digestRecipient: (s) => ({ familyId: s.familyId }),
  digestSend: (s) => ({ familyId: s.familyId }),
  digestPrefs: (s) => ({ familyId: s.familyId }),
  // Issue #890: per-family scan counters. Aggregates with no child id in them, but they are still the
  // family's usage and they go with it — the §4 guard is right to refuse a new familyId model that
  // nobody decided about.
  aiScanUsage: (s) => ({ familyId: s.familyId }),
  // Issue #1129: family-level alerts (e.g. `child_deleted` with `childId = null`) outlive their
  // child row and must still be removed when the whole family is deleted.
  alert: (s) => ({ familyId: s.familyId }),
  // #1531: what a "Not concerning" vote muted, per child. Family deletion takes it with the rest.
  socialSenderMute: (s) => ({ familyId: s.familyId }),
  mfaResetRequest: (s) => ({ parentId: { in: s.parentIds } }),
  phoneVerificationChallenge: (s) => ({ parentId: { in: s.parentIds } }),
  parentPushToken: (s) => ({ parentId: { in: s.parentIds } }),
  // ADR-0088: which flagged lines a parent saw, and the summaries not sent because of it.
  socialLineSeen: (s) => ({ parentId: { in: s.parentIds } }),
  alertSummarySkip: (s) => ({ parentId: { in: s.parentIds } }),
  parentMfaRecoveryCode: (s) => ({ parentId: { in: s.parentIds } }),
  accountDeletionToken: (s) => ({ parentId: { in: s.parentIds } }),
  familyDeletionRequest: (s) => ({ familyId: s.familyId }),
  emailVerificationToken: (s) => ({ parentId: { in: s.parentIds } }),
  trainingFeedbackSample: (s) => ({ parentId: { in: s.parentIds } }),
  socialEventFeedback: (s) => ({ parentId: { in: s.parentIds } }),
  parent: (s) => ({ familyId: s.familyId }),
};

type ParentScope = { parentId: string; familyId: string; email: string };

/**
 * What `DELETE /v1/me` removes for one non-owner: the rows that are theirs alone, and the invite that
 * carried their address into the family (it is the only other row holding their email).
 */
export const PARENT_SCOPED_DELETES: Record<string, (s: ParentScope) => unknown> = {
  mfaResetRequest: (s) => ({ parentId: s.parentId }),
  phoneVerificationChallenge: (s) => ({ parentId: s.parentId }),
  parentPushToken: (s) => ({ parentId: s.parentId }),
  socialLineSeen: (s) => ({ parentId: s.parentId }),
  alertSummarySkip: (s) => ({ parentId: s.parentId }),
  parentMfaRecoveryCode: (s) => ({ parentId: s.parentId }),
  familyInvite: (s) => ({ familyId: s.familyId, email: s.email }),
  pauseWarning: (s) => ({ parentId: s.parentId }),
  accountDeletionToken: (s) => ({ parentId: s.parentId }),
  familyDeletionRequest: (s) => ({ parentId: s.parentId }),
  emailVerificationToken: (s) => ({ parentId: s.parentId }),
  // ADR-0059 D2: the adult's own consent rows. The FK cascades from `Parent` anyway, so this line only
  // makes the decision explicit to the §4 coverage guard — and it is the decision that matches the
  // account-deletion promise: the proof of a consent goes with the account it authorised.
  parentConsentEvent: (s) => ({ parentId: s.parentId }),
  trainingFeedbackSample: (s) => ({ parentId: s.parentId }),
  socialEventFeedback: (s) => ({ parentId: s.parentId }),
  parent: (s) => ({ id: s.parentId }),
};

/** Tables a deletion deliberately leaves, each with the reason the listing and privacy policy state. */
export const KEPT_ON_DELETION: Record<string, string> = {
  revokedToken:
    "the record that a logged-out token is dead; holds only the token id and the parent id, and the nightly prune deletes it when the token would have expired (at most 8 days)",
  consentRecord:
    "only one that a parent gave for a child of an earlier family: it is that child's record and goes with that child; it holds the parent id, no name and no address",
};

/**
 * Tables with a `parentId` that `DELETE /v1/me` leaves, because the row belongs to the family, not to
 * the person leaving it. The id left behind no longer resolves to anyone.
 */
export const KEPT_ON_PARENT_DELETION: Record<string, string> = {
  revokedToken: KEPT_ON_DELETION.revokedToken,
  pairingDecision: "the child's record of who allowed or refused a phone; it is child data and goes with the child",
  childBirthYearChange: "the child's record of who corrected the date of birth; it is child data and goes with the child",
  consentRecord: KEPT_ON_DELETION.consentRecord,
  usChildConsent: "which notice the owner agreed to for the child, the proof behind its consent record; it is child data and goes with the child",
};

/**
 * The first step of both deletions: hold the parents, then the family. Accepting an invitation takes them in the same order
 * (`routes/invites.ts`), so the two queue. Without it each could hold a row that the other needs.
 */
const holdForDeletion = (parentIds: string[], familyId: string) => [
  prisma.$queryRaw`SELECT "id" FROM "Parent" WHERE "id" = ANY(${parentIds}) ORDER BY "id" FOR UPDATE`,
  prisma.$queryRaw`SELECT "id" FROM "Family" WHERE "id" = ${familyId} FOR UPDATE`,
];

const deleteManyOf = (model: string, db: Prisma.TransactionClient = prisma): DeleteMany =>
  (db as unknown as Record<string, { deleteMany: DeleteMany }>)[model].deleteMany.bind(
    (db as unknown as Record<string, unknown>)[model],
  );

export interface FamilyDeletionResult {
  deleted: "family";
  familyId: string;
  children: number;
  parents: number;
  rows: Record<string, number>;
}

export interface ParentDeletionResult {
  deleted: "parent";
  parentId: string;
  rows: Record<string, number>;
}

/**
 * Delete the whole family: the owner's operation.
 *
 * 1. Every parent's sessions are revoked first (`invalidateSessionsBefore`, the logout-all bump). It is
 *    not best-effort: if it fails, nothing has been deleted yet and the request answers 5xx.
 * 2. Every child goes through `eraseChildData`, the same cascade as `DELETE /v1/family/children/:id`,
 *    which also revokes each device's token (#56). The child's phone then gets `401 device_revoked`.
 * 3. The family-scoped and parent-scoped rows, every `Parent`, and the `Family`, in one transaction.
 * 4. The Redis state: the session tombstone for each parent (so a token minted before step 1 can never
 *    come back, even after a Redis flush), then the refresh records and per-parent keys, best effort.
 *
 * A failure after step 2 leaves a family with some children erased and its parents logged out. The
 * owner can sign in again (their row still exists) and repeat the deletion, which finishes the job:
 * every step is idempotent.
 *
 * `onErased` runs once the rows of step 3 are gone, so also when step 4 fails and the request answers 5xx: by then
 * there is no family left to repeat the deletion for (#2401).
 */
export async function eraseFamilyData(familyId: string, onErased: () => void = () => {}): Promise<FamilyDeletionResult> {
  const parents = await prisma.parent.findMany({ where: { familyId }, select: { id: true } });
  const parentIds = parents.map((p) => p.id);
  for (const id of parentIds) await invalidateSessionsBefore(id);

  const children = await prisma.child.findMany({ where: { familyId }, select: { id: true } });
  const rows: Record<string, number> = {};
  for (const child of children) {
    const erased = await eraseChildData(child.id, DEVICE_TOKEN_TTL_SECONDS);
    for (const [name, count] of Object.entries(erased.rows)) rows[name] = (rows[name] ?? 0) + count;
  }

  const scope = { familyId, parentIds };
  const names = Object.keys(FAMILY_SCOPED_DELETES);
  const [, , ...results] = await prisma.$transaction([
    ...holdForDeletion(parentIds, familyId),
    ...names.map((name) => deleteManyOf(name)({ where: FAMILY_SCOPED_DELETES[name](scope) })),
    prisma.family.delete({ where: { id: familyId } }),
  ] as never[]);
  onErased();
  names.forEach((name, i) => {
    const r = results[i] as { count?: number } | undefined;
    rows[name] = (rows[name] ?? 0) + (typeof r?.count === "number" ? r.count : 0);
  });
  rows.family = 1;

  for (const id of parentIds) await tombstoneParentSessions(id);
  for (const id of parentIds) await forgetParentKeys(id);
  // The parents' open sockets close now rather than at the gateway's next per-frame check.
  for (const id of parentIds) {
    await publishFamilyEvent(familyId, { type: "session_revoked", payload: { parentId: id } }).catch(() => {});
  }
  return { deleted: "family", familyId, children: children.length, parents: parentIds.length, rows };
}

/**
 * Delete a family that has no child and no parent any more: its only parent has just moved to another one, in the same
 * transaction. It never deletes a child or a parent. If one is still there, Postgres refuses and nothing happens.
 */
export async function eraseEmptyFamily(tx: Prisma.TransactionClient, familyId: string): Promise<void> {
  for (const [name, where] of Object.entries(FAMILY_SCOPED_DELETES)) {
    if (name !== "parent") await deleteManyOf(name, tx)({ where: where({ familyId, parentIds: [] }) });
  }
  await tx.family.delete({ where: { id: familyId } });
}

/**
 * Delete one non-owner parent: `DELETE /v1/me`. The family, its children and every other parent stay.
 * Same order as the family deletion: revoke, delete the rows in one transaction, then tombstone.
 */
export async function eraseParentAccount(parent: { id: string; familyId: string; email: string }): Promise<ParentDeletionResult> {
  await invalidateSessionsBefore(parent.id);
  const scope = { parentId: parent.id, familyId: parent.familyId, email: parent.email };
  const names = Object.keys(PARENT_SCOPED_DELETES);
  const [, , ...results] = await prisma.$transaction([
    ...holdForDeletion([parent.id], parent.familyId),
    ...names.map((name) => deleteManyOf(name)({ where: PARENT_SCOPED_DELETES[name](scope) })),
    prisma.family.updateMany({ where: { id: parent.familyId }, data: { membersChangedAt: new Date() } }),
  ] as never[]);
  const rows: Record<string, number> = {};
  names.forEach((name, i) => {
    const r = results[i] as { count?: number } | undefined;
    rows[name] = typeof r?.count === "number" ? r.count : 0;
  });
  await tombstoneParentSessions(parent.id);
  await forgetParentKeys(parent.id);
  await publishFamilyEvent(parent.familyId, { type: "session_revoked", payload: { parentId: parent.id } }).catch(() => {});
  return { deleted: "parent", parentId: parent.id, rows };
}

/**
 * The Redis state a deleted parent leaves, best effort: the tombstone already refuses every token, and
 * every key here expires on its own. The refresh-store key names are `routes/auth.ts`'s
 * (`refresh:<hash>`, `refresh:jwt:<hash>`, `refresh:owner:<hash>`, indexed by `refresh:index:<id>`).
 * No `refresh:used:` marker is written: presenting a deleted parent's refresh token must answer
 * `invalid_refresh_token`, not run the theft response against an account that no longer exists.
 */
async function forgetParentKeys(parentId: string): Promise<void> {
  const redis = getRedis();
  try {
    const hashes = await redis.smembers(`refresh:index:${parentId}`);
    for (const hash of hashes) await redis.del(`refresh:${hash}`, `refresh:jwt:${hash}`, `refresh:owner:${hash}`);
    // `auth:invalid-before:<id>` stays: it is what refuses a pre-#117 token (no `sv`) until it expires.
    await redis.del(`refresh:index:${parentId}`, `mfa:lastcounter:${parentId}`, `reset:latest:${parentId}`, accountUseMark(parentId));
  } catch {
    /* expires on its own; the tombstone is what refuses the tokens */
  }
}
