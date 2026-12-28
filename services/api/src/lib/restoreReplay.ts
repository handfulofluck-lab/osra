import { randomBytes } from "node:crypto";
import argon2 from "argon2";
import { prisma } from "../db.js";
import { getRedis } from "../redis.js";
import { eraseFamilyData, eraseParentAccount } from "./accountDeletion.js";
import { expireEndedCommands } from "./deviceCommands.js";
import { DEVICE_TOKEN_TTL_SECONDS } from "./deviceToken.js";
import { HEARTBEAT_MS, RecordIsBroken, advance, hashOf, lockState, parseFile, type RecordFile, type RecordedAct } from "./restoreRecord.js";
import type { RestoreRecordStore } from "./restoreRecordStore.js";
import { TRAINING_CONSENT_PURPOSE, deleteTrainingFeedbackForVote, purgeTrainingFeedbackForParent } from "./trainingFeedback.js";
import { applyRetention, eraseChildData } from "./usageModel.js";

/**
 * After a restore: does again, in order, every act of the record that the backup doesn't know (`restoreRecord.ts`).
 *
 * Every step can run twice, and the database moves on to the newest file only after the last one. Until then the server
 * refuses to start, so an interrupted run is simply repeated. A kind without a step here stops the run.
 */

type Step = (act: RecordedAct) => Promise<unknown>;
const text = (act: RecordedAct, key: string): string => {
  const value = act.detail[key];
  if (typeof value !== "string") throw new RecordIsBroken(`restore record: act ${act.id} (${act.kind}) has no ${key}`);
  return value;
};

/** A valid hash of a password nobody knows: every check refuses, and "Forgot password" sets a new one. */
const lockPassword = async (parentId: string) => {
  const passwordHash = await argon2.hash(randomBytes(32).toString("hex"));
  return prisma.parent.updateMany({ where: { id: parentId }, data: { passwordHash, lastSecurityChangeAt: new Date() } });
};

const STEPS: Record<string, Step> = {
  family_deleted: async ({ subjectId }) => {
    if (await prisma.family.count({ where: { id: subjectId } })) await eraseFamilyData(subjectId);
  },
  child_deleted: async ({ subjectId }) => {
    if (await prisma.child.count({ where: { id: subjectId } })) await eraseChildData(subjectId, DEVICE_TOKEN_TTL_SECONDS);
  },
  parent_deleted: async ({ subjectId }) => {
    const parent = await prisma.parent.findUnique({ where: { id: subjectId }, select: { id: true, familyId: true, email: true } });
    if (parent) await eraseParentAccount(parent);
  },
  // A parent who accepted another family's invitation. Before `family_deleted` of the old family, or that would erase them.
  family_left: async (act) => {
    const parent = await prisma.parent.findUnique({ where: { id: act.subjectId }, select: { familyId: true, family: { select: { region: true, timezone: true } } } });
    const familyId = text(act, "familyId");
    if (!parent || parent.familyId === familyId) return;
    const known = await prisma.family.count({ where: { id: familyId } });
    // A family newer than the backup is lost. The parent must still not return to the one they left: they get an empty one.
    if (!known) await prisma.family.create({ data: { id: familyId, name: "Family", ...parent.family } });
    const { role, permissions } = act.detail;
    await prisma.parent.update({
      where: { id: act.subjectId },
      data: { familyId, ...(known ? { role: String(role), permissions: Array.isArray(permissions) ? permissions.map(String) : [] } : { role: "owner", permissions: [] }) },
    });
  },
  // Without its row the device's key is refused.
  device_removed: ({ subjectId }) => prisma.device.deleteMany({ where: { id: subjectId } }),
  consent_withdrawn: async ({ subjectId, at }) => {
    await prisma.consentRecord.updateMany({ where: { childId: subjectId, revokedAt: null }, data: { revokedAt: new Date(at) } });
    await expireEndedCommands(subjectId);
  },
  // An adult child: the birth date that ended it may be lost, the parent's word isn't.
  protection_ended: async ({ subjectId, at, detail }) => {
    const by = typeof detail.protectionEndConfirmedBy === "string" ? detail.protectionEndConfirmedBy : null;
    await prisma.child.updateMany({
      where: { id: subjectId, protectionEndConfirmedAt: null },
      data: { protectionEndConfirmedAt: new Date(at), protectionEndConfirmedBy: by },
    });
    await prisma.ruleSet.updateMany({ where: { childId: subjectId }, data: { rulesVersion: { increment: 1 } } });
    await expireEndedCommands(subjectId);
  },
  previews_off: ({ subjectId, at }) => prisma.family.updateMany({
    where: { id: subjectId, incomingPreviewsEnabled: true },
    data: { incomingPreviewsEnabled: false, incomingPreviewsVersion: { increment: 1 }, incomingPreviewsChangedAt: new Date(at) },
  }),
  password_changed: ({ subjectId }) => lockPassword(subjectId),
  // The new second step is lost with the database and the old one must not count. Without any, the password alone would
  // open the account, so that is locked too: the way in is the parent's mailbox.
  second_step_changed: async ({ subjectId }) => {
    await prisma.parentMfaRecoveryCode.deleteMany({ where: { parentId: subjectId } });
    await prisma.parent.updateMany({ where: { id: subjectId }, data: { mfaEnabled: false, mfaSecret: null, mfaSmsEnabled: false } });
    await lockPassword(subjectId);
  },
  sessions_ended: async (act) => {
    const version = act.detail.sessionVersion;
    if (typeof version !== "number") throw new RecordIsBroken(`restore record: act ${act.id} has no sessionVersion`);
    await prisma.parent.updateMany({ where: { id: act.subjectId, sessionVersion: { lt: version } }, data: { sessionVersion: version } });
  },
  token_revoked: async (act) => {
    // `to_jsonb` writes a timestamp without a zone; the column holds UTC.
    const expiresAt = new Date(`${text(act, "expiresAt").replace(/Z$/, "")}Z`);
    if (Number.isNaN(expiresAt.getTime())) throw new RecordIsBroken(`restore record: act ${act.id} has no valid expiresAt`);
    const row = { parentId: text(act, "parentId"), expiresAt };
    await prisma.revokedToken.upsert({ where: { jti: act.subjectId }, create: { jti: act.subjectId, ...row }, update: row });
  },
  push_token_removed: ({ subjectId }) => prisma.parentPushToken.deleteMany({ where: { id: subjectId } }),
  recovery_code_spent: ({ subjectId }) => prisma.parentMfaRecoveryCode.deleteMany({ where: { id: subjectId } }),
  mfa_reset_closed: ({ subjectId, at }) => prisma.mfaResetRequest.updateMany({
    where: { id: subjectId, outcomeAt: null }, data: { state: "expired", outcomeAt: new Date(at) },
  }),
  invite_closed: ({ subjectId }) => prisma.familyInvite.updateMany({ where: { id: subjectId, status: "pending" }, data: { status: "revoked" } }),
  parent_consent_withdrawn: async (act) => {
    const parentId = act.subjectId;
    const purpose = text(act, "purpose");
    await prisma.$transaction(async (tx) => {
      const newest = await tx.parentConsentEvent.findFirst({ where: { parentId, purpose }, orderBy: { createdAt: "desc" } });
      if (newest?.action === "granted") {
        const { textVersion, documentVersion, locale, textHash } = newest;
        await tx.parentConsentEvent.create({
          data: { parentId, purpose, action: "withdrawn", textVersion, documentVersion, locale, textHash, surface: "restore", createdAt: new Date(act.at) },
        });
      }
      if (purpose === TRAINING_CONSENT_PURPOSE) await purgeTrainingFeedbackForParent(parentId, tx);
    });
  },
  vote_withdrawn: async (act) => {
    const parentId = text(act, "parentId");
    await prisma.socialEventFeedback.deleteMany({ where: { socialEventId: act.subjectId, parentId } });
    await deleteTrainingFeedbackForVote(act.subjectId, parentId);
  },
  help_message_deleted: ({ subjectId }) => prisma.helpRequest.deleteMany({ where: { id: subjectId } }),
  place_deleted: ({ subjectId }) => prisma.geofence.deleteMany({ where: { id: subjectId } }),
  digest_less: async ({ subjectId, detail }) => {
    if (!(await prisma.family.count({ where: { id: subjectId } }))) return;
    const less = { ...(detail.dailyEmail === false ? { dailyEmail: false } : {}), ...(detail.weeklyEmail === false ? { weeklyEmail: false } : {}) };
    await prisma.digestPrefs.upsert({ where: { familyId: subjectId }, create: { familyId: subjectId, ...less }, update: less });
  },
  // Which address it was isn't in the record, so all go. The parent adds the others again.
  digest_address_removed: async ({ subjectId }) => {
    await prisma.digestPrefs.updateMany({ where: { familyId: subjectId }, data: { emails: [] } });
    await prisma.digestRecipient.deleteMany({ where: { familyId: subjectId } });
  },
};
export const REPLAYED_KINDS = Object.keys(STEPS);

export interface ReplayPlan {
  from: number;
  files: Array<{ file: RecordFile; body: string }>;
  /** Acts the backup itself already holds are not among them: doing one again could undo what came after it. */
  acts: RecordedAct[];
  /** The record is known to be complete up to here. */
  sealedAt: Date;
  /** From `sealedAt` to the loss: an act of this time may be missing, and nothing can show it. */
  uncoveredMs: number;
}

/**
 * Reads every file the database doesn't know and checks that none is missing, that each follows the one before, and that
 * the record reaches the moment when the lost database last worked.
 */
export async function readReplayPlan(store: RestoreRecordStore, lostAt: Date): Promise<ReplayPlan> {
  const state = await prisma.restoreRecordState.findUniqueOrThrow({ where: { id: 1 } });
  const files: ReplayPlan["files"] = [];
  let previous = { file: state.lastFile, hash: state.lastHash };
  for (const number of await store.listAfter(state.lastFile)) {
    if (number !== previous.file + 1) throw new RecordIsBroken(`restore record: file ${previous.file + 1} is missing`);
    const body = await store.get(number);
    const file = parseFile(number, body);
    if (file.previousHash !== previous.hash) throw new RecordIsBroken(`restore record: file ${number} doesn't follow file ${previous.file}`);
    const unknown = file.acts.find((a) => !(a.kind in STEPS));
    if (unknown) throw new RecordIsBroken(`restore record: no step for "${unknown.kind}" in file ${number}`);
    files.push({ file, body: body! });
    previous = { file: number, hash: hashOf(body!) };
  }
  const newest = files.at(-1);
  const sealedAt = newest ? new Date(newest.file.sealedAt) : state.sealedAt;
  // One heartbeat, and a minute for a slow copy.
  if (!sealedAt || lostAt.getTime() - sealedAt.getTime() > HEARTBEAT_MS + 60_000) {
    throw new RecordIsBroken(`restore record: it ends at ${sealedAt?.toISOString() ?? "nothing"}, before ${lostAt.toISOString()}`);
  }
  const known = new Set((await prisma.restoreAct.findMany({ select: { id: true } })).map((a) => a.id));
  const acts = files.flatMap((f) => f.file.acts).filter((a) => !known.has(a.id));
  return { from: state.lastFile, files, acts, sealedAt, uncoveredMs: Math.max(0, lostAt.getTime() - sealedAt.getTime()) };
}

/**
 * For a record whose files are all gone, such as after a server stood still for longer than they are kept. Only by hand,
 * and never after a restore: what was in the lost files is not done again.
 */
export async function beginNewRecord(store: RestoreRecordStore, restoreId: string): Promise<void> {
  if ((await store.listAfter(0)).length > 0) throw new RecordIsBroken("restore record: files are still there, so no new record is begun");
  await prisma.restoreRecordState.update({ where: { id: 1 }, data: { lastFile: 0, lastHash: "", sealedAt: null, restoreId } });
}

/** The caches could still hold what was true before: an old session version, or "live" for a removed device. */
async function forgetCachedAccess(): Promise<void> {
  const redis = getRedis();
  for (const pattern of ["auth:session-version:*", "device:live:*"]) {
    let cursor = "0";
    do {
      const [next, keys] = await redis.scan(cursor, "MATCH", pattern, "COUNT", 500);
      if (keys.length > 0) await redis.del(...keys);
      cursor = next;
    } while (cursor !== "0");
  }
}

export async function replayRestoreRecord(
  store: RestoreRecordStore,
  opts: { lostAt: Date; restoreId: string; log?: (line: string) => void },
): Promise<ReplayPlan> {
  const log = opts.log ?? (() => undefined);
  const plan = await readReplayPlan(store, opts.lostAt);
  for (const [i, act] of plan.acts.entries()) {
    try {
      await STEPS[act.kind](act);
    } catch (err) {
      throw new Error(`restore replay stopped at act ${act.id} (${act.kind})`, { cause: err });
    }
    if ((i + 1) % 500 === 0) log(`${i + 1} of ${plan.acts.length} acts done again`);
  }
  // The backup also brought back what had become too old since.
  await applyRetention();
  await forgetCachedAccess();
  await prisma.$transaction(async (tx) => {
    const state = await lockState(tx);
    if (state.lastFile !== plan.from) throw new Error("restore replay: another run has finished meanwhile");
    for (const { file, body } of plan.files) await advance(tx, file, body);
    await tx.restoreRecordState.update({ where: { id: 1 }, data: { restoreId: opts.restoreId } });
  }, { timeout: 120_000 });
  return plan;
}
