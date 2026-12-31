import { randomBytes } from "node:crypto";
import type { Prisma } from "@prisma/client";
import argon2 from "argon2";
import { prisma } from "../db.js";
import { getRedis } from "../redis.js";
import { eraseFamilyData, eraseParentAccount } from "./accountDeletion.js";
import { closeWithoutBirthDate } from "./childProfile.js";
import { defaultRuleSetRow } from "./defaultRules.js";
import { endCommandWaits, expireEndedCommands, lockDeviceLifecycles } from "./deviceCommands.js";
import { shouldWriteEndFallback, writeLockDecision } from "./lockDecision.js";
import { DEVICE_TOKEN_TTL_SECONDS } from "./deviceToken.js";
import { digestHour, digestPeriod, digestsDueAt, localParts } from "./digestSchedule.js";
import { OPEN_RESET_STATES } from "./mfaReset.js";
import { RecordIsBroken, advance, databaseHome, hashOf, lockState, parseFile, requireOwnRecord, writeFile, type RecordFile, type RecordedAct } from "./restoreRecord.js";
import type { RestoreRecordStore } from "./restoreRecordStore.js";
import { TRAINING_CONSENT_PURPOSE, deleteTrainingFeedbackForVote, purgeTrainingFeedbackForParent } from "./trainingFeedback.js";
import { applyRetention, eraseChildData } from "./usageModel.js";

/**
 * After a restore: does again, in order, every act of the record that the backup doesn't know (`restoreRecord.ts`).
 *
 * Then it ends what a backup brings back to life without any act: used links and codes, waiting commands, and messages that
 * were already sent. Every step can run twice, and the database moves on to the newest file only after the last one. Until
 * then the server refuses to start, so an interrupted run is simply repeated. A kind without a step here stops the run.
 */

/** Up to here a loss is named and nothing more. A longer one needs `everybody`. */
export const SHORT_GAP_MS = 2 * 60_000;

/** Context for one replay run: whether the record had a gap, and the acts the run is replaying. */
interface ReplayStepContext {
  gap: boolean;
  acts: readonly RecordedAct[];
}
type Step = (act: RecordedAct, ctx: ReplayStepContext) => Promise<unknown>;
const text = (act: RecordedAct, key: string): string => {
  const value = act.detail[key];
  if (typeof value !== "string") throw new RecordIsBroken(`restore record: act ${act.id} (${act.kind}) has no ${key}`);
  return value;
};

const flag = (act: RecordedAct, key: string): boolean => {
  const value = act.detail[key];
  if (typeof value !== "boolean") throw new RecordIsBroken(`restore record: act ${act.id} (${act.kind}) has no ${key}`);
  return value;
};
const json = (act: RecordedAct, key: string): Prisma.InputJsonObject => {
  const value = act.detail[key];
  if (typeof value !== "object" || value === null || Array.isArray(value)) throw new RecordIsBroken(`restore record: act ${act.id} (${act.kind}) has no ${key}`);
  return value as Prisma.InputJsonObject;
};

/** `to_jsonb` writes a timestamp without a zone; the column holds UTC. */
const time = (act: RecordedAct, key: string): Date => {
  const value = new Date(`${text(act, key).replace(/Z$/, "")}Z`);
  if (Number.isNaN(value.getTime())) throw new RecordIsBroken(`restore record: act ${act.id} (${act.kind}) has no valid ${key}`);
  return value;
};

/** A valid hash of a password nobody knows: every check refuses, and "Forgot password" sets a new one. */
const lockPassword = async (parentId: string) => {
  const passwordHash = await argon2.hash(randomBytes(32).toString("hex"));
  return prisma.parent.updateMany({ where: { id: parentId }, data: { passwordHash, lastSecurityChangeAt: new Date() } });
};

/**
 * The same 24 hours before removing a device, a child or the account as after a reset of the second step (#2397), which
 * asks for a completed reset. The mailbox alone must not open everything at once.
 */
async function startWait(where: { id?: string }): Promise<void> {
  const now = new Date();
  const parents = await prisma.parent.findMany({ where, select: { id: true, familyId: true } });
  await prisma.mfaResetRequest.createMany({
    data: parents.map(({ id, familyId }) => ({ parentId: id, familyId, state: "completed", completedAt: now, outcomeAt: now })),
  });
}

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
  consent_withdrawn: async ({ subjectId, at }, ctx) => {
    const revokedAt = new Date(at);
    // #287: the end of protection ends the waiting commands and writes the "unlocked" decision in one transaction.
    await prisma.$transaction(async (tx) => {
      await lockDeviceLifecycles(tx, subjectId);
      await tx.consentRecord.updateMany({ where: { childId: subjectId, revokedAt: null }, data: { revokedAt } });
      await expireEndedCommands(subjectId, tx);
      // #287 F1: a gap restore wipes every decision afterwards; write none here (and trigger none). #287 F5: the
      // recorded time is a fallback only where the record has no recorded decision at/after this act.
      if (!ctx.gap) await writeEndFallback(tx, subjectId, at, ctx.acts);
    });
    await endCommandWaits(subjectId);
  },
  // #287: the parent's decision (or an end of protection) came after the backup. Only a strictly later server time
  // is taken, so a restored older decision never beats a newer unlock and a restored newer unlock never beats a
  // newer lock — whatever direction the backup and the record disagree in.
  lock_decided: async (act, ctx) => {
    // #287 F1 (Antigravity 8254170552): a gap restore declares pre-gap decisions untrustworthy and wipes every
    // device to unknown; applying them first would trigger fresh lock_decided acts that a later restore replays.
    if (ctx.gap) return;
    const state = text(act, "lockState");
    if (state !== "locked" && state !== "unlocked") return;
    // `lockDecidedAt` is a timestamptz, so `to_jsonb` writes it with its zone (unlike the naive columns `time()`
    // handles): parse it as written.
    const raw = text(act, "lockDecidedAt");
    const decidedAt = new Date(raw);
    if (Number.isNaN(decidedAt.getTime())) throw new RecordIsBroken(`restore record: act ${act.id} (${act.kind}) has no valid lockDecidedAt`);
    await writeLockDecision(prisma, act.subjectId, state, decidedAt);
  },
  // Narrows what is still valid and never gives anything: a consent that was new since the backup is lost.
  consent_narrowed: async (act) => {
    const valid = { childId: act.subjectId, revokedAt: null };
    if (!flag(act, "thirdPartySharing")) await prisma.consentRecord.updateMany({ where: valid, data: { thirdPartySharing: false } });
    if (act.detail.expiresAt === null) return;
    const expiresAt = time(act, "expiresAt");
    await prisma.consentRecord.updateMany({ where: { ...valid, OR: [{ expiresAt: null }, { expiresAt: { gt: expiresAt } }] }, data: { expiresAt } });
  },
  time_zone_changed: async (act) => {
    const { subjectId: id } = act;
    await prisma.family.updateMany({ where: { id }, data: { timezone: text(act, "timezone"), timezoneSource: text(act, "timezoneSource") } });
    await prisma.ruleSet.updateMany({ where: { child: { familyId: id } }, data: { rulesVersion: { increment: 1 } } });
  },
  protection_on_again: ({ subjectId, at }) => prisma.child.updateMany({
    where: { id: subjectId, protectionEndConfirmedAt: { not: null } },
    data: { protectionEndConfirmedAt: null, protectionEndConfirmedBy: null, protectionRestartedAt: new Date(at) },
  }),
  protection_ended: async ({ subjectId, at, detail }, ctx) => {
    const by = typeof detail.protectionEndConfirmedBy === "string" ? detail.protectionEndConfirmedBy : null;
    const endedAt = new Date(at);
    await prisma.$transaction(async (tx) => {
      // #287 (Ahmed 8247984993 point 3): the device lifecycle locks first (the same order as enqueue/pinUnlock), so a
      // Lock cannot be written beside the end; then the child, the rules and the decision.
      await lockDeviceLifecycles(tx, subjectId);
      await tx.child.updateMany({
        where: { id: subjectId, protectionEndConfirmedAt: null },
        data: { protectionEndConfirmedAt: endedAt, protectionEndConfirmedBy: by },
      });
      await tx.ruleSet.updateMany({ where: { childId: subjectId }, data: { rulesVersion: { increment: 1 } } });
      // #287 F1/F5: no decision write during a gap restore (all wiped to unknown afterwards); otherwise the act's
      // time is only a fallback where the record has no recorded decision at or after this act.
      if (!ctx.gap) await writeEndFallback(tx, subjectId, at, ctx.acts);
    });
  },
  previews_off: ({ subjectId, at }) => prisma.family.updateMany({
    where: { id: subjectId, incomingPreviewsEnabled: true },
    data: { incomingPreviewsEnabled: false, incomingPreviewsVersion: { increment: 1 }, incomingPreviewsChangedAt: new Date(at) },
  }),
  password_changed: ({ subjectId }) => lockPassword(subjectId),
  // The new second step is lost with the database and the old one must not count. Without any, the password alone would
  // open the account, so that is locked too: the way in is the parent's mailbox.
  phone_changed: ({ subjectId }) => prisma.parent.updateMany({
    where: { id: subjectId }, data: { phoneNumber: null, phoneVerifiedAt: null, mfaSmsEnabled: false },
  }),
  second_step_changed: async ({ subjectId }) => {
    await prisma.parentMfaRecoveryCode.deleteMany({ where: { parentId: subjectId } });
    await prisma.parent.updateMany({ where: { id: subjectId }, data: { mfaEnabled: false, mfaSecret: null, mfaSmsEnabled: false } });
    await lockPassword(subjectId);
    await startWait({ id: subjectId });
  },
  sessions_ended: async (act) => {
    const version = act.detail.sessionVersion;
    if (typeof version !== "number") throw new RecordIsBroken(`restore record: act ${act.id} has no sessionVersion`);
    await prisma.parent.updateMany({ where: { id: act.subjectId, sessionVersion: { lt: version } }, data: { sessionVersion: version } });
  },
  token_revoked: async (act) => {
    const row = { parentId: text(act, "parentId"), expiresAt: time(act, "expiresAt") };
    await prisma.revokedToken.upsert({ where: { jti: act.subjectId }, create: { jti: act.subjectId, ...row }, update: row });
  },
  push_token_removed: ({ subjectId }) => prisma.parentPushToken.deleteMany({ where: { id: subjectId } }),
  // All codes of this parent: the backup holds the used one as unused, and none of the newer ones.
  recovery_codes_used: ({ subjectId }) => prisma.parentMfaRecoveryCode.deleteMany({ where: { parentId: subjectId } }),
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
  sos_closed: ({ subjectId }) => prisma.alert.updateMany({ where: { id: subjectId }, data: { acknowledged: true } }),
  place_deleted: ({ subjectId }) => prisma.geofence.deleteMany({ where: { id: subjectId } }),
  digest_switched: async (act) => {
    const { subjectId: familyId } = act;
    if (!(await prisma.family.count({ where: { id: familyId } }))) return;
    const switches = { dailyEmail: flag(act, "dailyEmail"), weeklyEmail: flag(act, "weeklyEmail"), pushEnabled: flag(act, "pushEnabled") };
    await prisma.digestPrefs.upsert({ where: { familyId }, create: { familyId, ...switches }, update: switches });
  },
  // Which address it was isn't in the record, so all go, and nobody gets a digest until the owner saves a list.
  digest_recipients_fewer: async ({ subjectId: familyId }) => {
    if (!(await prisma.family.count({ where: { id: familyId } }))) return;
    const none = { emails: [], recipientsUnknown: true };
    await prisma.digestPrefs.upsert({ where: { familyId }, create: { familyId, ...none }, update: none });
    await prisma.digestRecipient.deleteMany({ where: { familyId } });
  },
  alert_levels_changed: (act) => prisma.parent.updateMany({
    where: { id: act.subjectId },
    data: { notificationLevels: json(act, "notificationLevels"), notificationLevelsOnSince: json(act, "notificationLevelsOnSince") },
  }),
  monitoring_changed: async (act) => {
    const { subjectId: childId, detail } = act;
    if (!(await prisma.child.count({ where: { id: childId } }))) return;
    const monitoring = {
      socialMonitoring: json(act, "socialMonitoring"),
      socialMonitoringOrigin: typeof detail.socialMonitoringOrigin === "string" ? detail.socialMonitoringOrigin : null,
      incomingPreviewRevisions: json(act, "incomingPreviewRevisions"),
    };
    await prisma.ruleSet.upsert({
      where: { childId }, create: { ...defaultRuleSetRow(childId), ...monitoring }, update: { ...monitoring, rulesVersion: { increment: 1 } },
    });
  },
};

/** Nothing can be done again, because the record doesn't say who or which date. The parents are asked to look at it. */
const LOOK_AGAIN = ["contacts_changed", "mutes_changed", "birth_date_changed"];
for (const kind of LOOK_AGAIN) STEPS[kind] = async () => undefined;
export const REPLAYED_KINDS = Object.keys(STEPS);

/** For each of these kinds the children it is about. `everybody`: the record had a gap, so it can't say. */
function lookAgain(acts: RecordedAct[], everybody: boolean): Prisma.InputJsonObject {
  const children = (kind: string) => [...new Set(acts.filter((a) => a.kind === kind).map((a) => a.subjectId))];
  return { everybody, ...Object.fromEntries(LOOK_AGAIN.map((kind) => [kind, children(kind)])) };
}

export interface ReplayPlan {
  from: number;
  files: Array<{ file: RecordFile; body: string }>;
  /** Not among them: acts the backup itself already holds, because doing one again could undo what came after it. */
  acts: RecordedAct[];
  /** Every act committed before this moment is outside. Null: that was never so. */
  completeTo: Date | null;
  /** From `completeTo` to the loss: an act of this time may be missing, and nothing can show it. */
  uncoveredMs: number;
}

/** Reads every file the database doesn't know and checks that none is missing and that each follows the one before. */
export async function readReplayPlan(store: RestoreRecordStore, lostAt: Date): Promise<ReplayPlan> {
  const state = await prisma.restoreRecordState.findUniqueOrThrow({ where: { id: 1 } });
  requireOwnRecord(state, store);
  const files: ReplayPlan["files"] = [];
  let previous = { file: state.lastFile, hash: state.lastHash };
  for (const number of await store.listAfter(state.lastFile)) {
    if (number !== previous.file + 1) throw new RecordIsBroken(`restore record: file ${previous.file + 1} is missing`);
    const body = await store.get(number);
    const file = parseFile(number, body);
    if (file.previousHash !== previous.hash) throw new RecordIsBroken(`restore record: file ${number} doesn't follow file ${previous.file}`);
    files.push({ file, body: body! });
    previous = { file: number, hash: hashOf(body!) };
  }
  const ignored = (n: number) => files.some(({ file: { ignores } }) => ignores && ignores.from <= n && n <= ignores.to);
  const known = new Set((await prisma.restoreAct.findMany({ select: { id: true } })).map((a) => a.id));
  const acts = files.filter(({ file }) => !ignored(file.file)).flatMap(({ file }) => file.acts).filter((a) => !known.has(a.id));
  const unknown = acts.find((a) => !(a.kind in STEPS));
  if (unknown) throw new RecordIsBroken(`restore record: no step for "${unknown.kind}" (act ${unknown.id})`);
  const newest = files.at(-1);
  if (!newest && state.lastFile === 0) throw new RecordIsBroken("restore record: this database has never written to it");
  const complete = newest ? newest.file.completeTo : state.completeTo;
  const completeTo = complete === null ? null : new Date(complete);
  return { from: state.lastFile, files, acts, completeTo, uncoveredMs: completeTo ? Math.max(0, lostAt.getTime() - completeTo.getTime()) : Infinity };
}

/**
 * Works without looking at the record, because nobody knows which of these were used after the backup: links by mail and
 * by message, invitations, pairings, resets and family deletions that were under way. Whoever still needs one asks for a new one.
 */
async function endLinksAndCodes(now: Date): Promise<void> {
  await prisma.accountDeletionToken.deleteMany();
  await prisma.emailVerificationToken.deleteMany();
  await prisma.phoneVerificationChallenge.updateMany({ where: { usedAt: null, invalidatedAt: null }, data: { invalidatedAt: now } });
  await prisma.mfaResetRequest.updateMany({ where: { state: { in: [...OPEN_RESET_STATES] } }, data: { state: "expired", outcomeAt: now, codeHash: null } });
  await prisma.familyInvite.updateMany({ where: { status: "pending" }, data: { status: "revoked" } });
  // #2400: a parent may have stopped the deletion of the family since the backup, and it can't be undone. The parents get
  // the email that it was stopped, and whoever still wants it asks again.
  await prisma.familyDeletionRequest.updateMany({ where: { state: { in: ["waiting", "deleting"] } }, data: { state: "ended", outcomeAt: now } });
  // Who left since is done again above, but the day isn't in the record. So it is now.
  await prisma.family.updateMany({ data: { membersChangedAt: now } });
}

/** A Lock, Unlock, Ring or PIN from before the restore is never sent again. The phone reports what holds, and a parent presses again. */
async function endWaitingCommands(now: Date): Promise<void> {
  const waiting = { status: { in: ["pending", "delivered"] } };
  // As in `expireEndedCommands`: the PIN's hash goes, and one the phone may have taken reads "not confirmed".
  await prisma.deviceCommand.updateMany({ where: { ...waiting, type: "reset_pin" }, data: { expiresAt: now, payload: {} } });
  await prisma.deviceCommand.updateMany({ where: { ...waiting, type: { not: "reset_pin" } }, data: { status: "expired" } });
}

/** What was due before the loss was sent then. What was due later still goes out. */
async function markSentMessages(lostAt: Date): Promise<void> {
  const lost = lostAt.toISOString();
  await prisma.$executeRaw`
    UPDATE "Alert" SET "metadata" = "metadata" || jsonb_build_object('summaryPending', false, 'waitingSourceEventIds', '[]'::jsonb, 'pushedCount', "metadata" -> 'flaggedCount')
    WHERE "metadata" @> '{"summaryPending": true}' AND "metadata" ->> 'windowEndsAt' <= ${lost}`;
  await prisma.$executeRaw`
    UPDATE "Alert" SET "metadata" = jsonb_set("metadata", '{blockGroup}',
      (("metadata" -> 'blockGroup') - 'summaryDueAt') || jsonb_build_object('summaryPending', false, 'pushedCount', "attemptCount"))
    WHERE "metadata" @> '{"blockGroup": {"summaryPending": true}}' AND "metadata" #>> '{blockGroup,summaryDueAt}' <= ${lost}`;
  const prefs = await prisma.digestPrefs.findMany({ where: { OR: [{ dailyEmail: true }, { weeklyEmail: true }] }, select: { familyId: true } });
  const families = await prisma.family.findMany({ where: { id: { in: prefs.map((p) => p.familyId) } }, select: { id: true, timezone: true } });
  await prisma.digestSend.createMany({
    data: families.flatMap(({ id, timezone }) => digestsDueAt(lostAt, timezone || "UTC", digestHour())
      .map((kind) => ({ familyId: id, kind, period: digestPeriod(kind, localParts(lostAt, timezone || "UTC")) }))),
    skipDuplicates: true,
  });
}

/**
 * A plan that the store ended or refunded after the backup runs again, and a store doesn't repeat a notice we confirmed. So every
 * running plan is due now, also a yearly one and one that doesn't renew. The hourly re-check (#815) asks, once it is switched on.
 */
async function askStoresAgain(now: Date): Promise<void> {
  await prisma.familyPurchase.updateMany({
    where: { source: { in: ["google_play", "app_store"] }, status: { in: ["active", "grace", "on_hold", "paused"] } },
    data: { nextCheckAt: now },
  });
}

/** When more than two minutes are uncovered, nobody knows who changed what in them. Every parent sets a new password by mail. */
async function lockEverybody(): Promise<void> {
  const passwordHash = await argon2.hash(randomBytes(32).toString("hex"));
  await prisma.parent.updateMany({ data: { passwordHash, lastSecurityChangeAt: new Date(), sessionVersion: { increment: 1 } } });
}

/**
 * Redis may be older or newer than the database. Session versions and live devices are read again from the database, open
 * links and pairings end, and an SOS that is still open may be repeated from the number the database knows.
 */
const REDIS_KEYS = [
  "auth:session-version:*", "device:live:*",
  "reset:*", "mfa:reset:confirm:*", "mfa:recovery:*", "invite:*", "pair:*", "pairclaim:*", "ws:ticket:*",
  "jobs:sos-reminder:*",
];
async function forgetInRedis(): Promise<void> {
  const redis = getRedis();
  for (const pattern of REDIS_KEYS) {
    let cursor = "0";
    do {
      const [next, keys] = await redis.scan(cursor, "MATCH", pattern, "COUNT", 500);
      if (keys.length > 0) await redis.del(...keys);
      cursor = next;
    } while (cursor !== "0");
  }
}

export interface ReplayOptions {
  lostAt: Date;
  restoreId: string;
  /** The number of acts that a person read in `check` and agreed to. */
  acts: number;
  /** Needed when more than `SHORT_GAP_MS` is uncovered: all passwords and sessions end. */
  everybody?: boolean;
  /** With `everybody`: every parent also waits 24 hours before removing a device, a child or the account. */
  waitForEverybody?: boolean;
  log?: (line: string) => void;
  env?: NodeJS.ProcessEnv;
}

/**
 * Only after the last act, because a time zone that changed later in the record can open or close a child too. And only the
 * children of this record: an older mark stays on a child whom a birthday has opened since, and that child is protected.
 */
async function keepEndedClosed(acts: readonly RecordedAct[]): Promise<void> {
  const id = { in: [...new Set(acts.filter((act) => act.kind === "protection_ended").map((act) => act.subjectId))] };
  const ended = await prisma.child.findMany({ where: { id, protectionEndConfirmedAt: { not: null } }, select: { id: true } });
  for (const { id } of ended) {
    await closeWithoutBirthDate(id);
    // A plain call writes the rows and then wakes the waiting computers itself (Codex 8249668239: no second wake).
    await expireEndedCommands(id);
  }
}

/**
 * #287 F5 (Antigravity 8254170552): the live end path records its own `lock_decided` act with the API clock. Only
 * where the record has none for a device at or after this act (a legacy end) does the replay write the act's own
 * time — so a DB clock ahead of the API clock can never drop a later recorded parent Lock.
 */
async function writeEndFallback(
  tx: Prisma.TransactionClient,
  childId: string,
  atIso: string,
  acts: readonly RecordedAct[],
): Promise<void> {
  const devices = (await tx.device.findMany({ where: { childId }, select: { id: true } })) ?? [];
  for (const { id } of devices) {
    if (!shouldWriteEndFallback(acts, id, atIso)) continue;
    await writeLockDecision(tx, id, "unlocked", new Date(atIso));
  }
}

export async function replayRestoreRecord(store: RestoreRecordStore, opts: ReplayOptions): Promise<ReplayPlan> {
  const log = opts.log ?? (() => undefined);
  const plan = await readReplayPlan(store, opts.lostAt);
  if (plan.acts.length !== opts.acts) throw new Error(`restore replay: ${plan.acts.length} acts are waiting, not ${opts.acts}. Read "check" again`);
  if (plan.uncoveredMs > SHORT_GAP_MS && !opts.everybody) {
    throw new RecordIsBroken(`restore record: ${plan.completeTo ? `it is complete only up to ${plan.completeTo.toISOString()}, ${Math.round(plan.uncoveredMs / 1000)} seconds before the loss` : "it was never complete"}. Look for the missing files. If there are none, every parent needs a new password: --everybody`);
  }
  const stepContext: ReplayStepContext = { gap: plan.uncoveredMs > SHORT_GAP_MS, acts: plan.acts };
  for (const [i, act] of plan.acts.entries()) {
    try {
      await STEPS[act.kind](act, stepContext);
    } catch (err) {
      throw new Error(`restore replay stopped at act ${act.id} (${act.kind})`, { cause: err });
    }
    if ((i + 1) % 500 === 0) log(`${i + 1} of ${plan.acts.length} acts done again`);
  }
  await keepEndedClosed(plan.acts);
  // #287: the record has a gap, so a decision from the backup can't be trusted: doubt means unknown. The poll
  // leaves the field out until a fresh Lock/Unlock (or end of protection) writes a newer decision.
  if (plan.uncoveredMs > SHORT_GAP_MS) {
    await prisma.device.updateMany({ data: { lockState: null, lockDecidedAt: null } });
  }
  const now = new Date();
  await endLinksAndCodes(now);
  await endWaitingCommands(now);
  await markSentMessages(opts.lostAt);
  await askStoresAgain(now);
  if (opts.everybody) await lockEverybody();
  if (opts.everybody && opts.waitForEverybody) await startWait({});
  // The backup also brought back what had become too old since.
  await applyRetention();
  await forgetInRedis();
  await prisma.$transaction(async (tx) => {
    const state = await lockState(tx);
    if (state.lastFile !== plan.from) throw new Error("restore replay: another run has finished meanwhile");
    for (const { file, body } of plan.files) await advance(tx, file, body);
    await tx.restoreRecordState.update({
      where: { id: 1 },
      data: { restoreId: opts.restoreId, bucket: store.name, home: databaseHome(opts.env), lostAt: opts.lostAt, openedAt: null, aliveAt: null, lookAgain: lookAgain(plan.acts, opts.everybody ?? false) },
    });
  }, { timeout: 120_000 });
  return plan;
}

/**
 * For a record whose files are all gone, such as after a server stood still for longer than they are kept. Only by hand,
 * and never after a restore: what was in the lost files is not done again.
 */
export async function beginNewRecord(store: RestoreRecordStore, restoreId: string): Promise<void> {
  if ((await store.listAfter(0)).length > 0) throw new RecordIsBroken("restore record: files are still there, so no new record is begun");
  await prisma.restoreRecordState.update({ where: { id: 1 }, data: { bucket: store.name, home: "", aliveAt: null, lastFile: 0, lastHash: "", sealedAt: null, completeTo: null, restoreId } });
}

/** The live database got another address without any restore. Only by hand. */
export async function acceptNewHome(env?: NodeJS.ProcessEnv): Promise<void> {
  await prisma.restoreRecordState.update({ where: { id: 1 }, data: { home: databaseHome(env) } });
}

/**
 * A copy of the live database wrote files into the live record by mistake, and the live servers closed. This writes one
 * more file that says so. The live servers can start again, and no replay ever does the copy's acts. Only by hand, on the
 * LIVE database, after the copy is off.
 */
export async function ignoreForeignFiles(store: RestoreRecordStore, from: number, to: number): Promise<void> {
  await prisma.$transaction(async (tx) => {
    const state = await lockState(tx);
    requireOwnRecord(state, store);
    const outside = await store.listAfter(state.lastFile);
    const last = outside.at(-1);
    if (state.lastFile + 1 !== from || last === undefined || last < to) {
      throw new Error(`restore record: the files this database doesn't know are ${outside[0] ?? "none"} to ${last ?? "none"}`);
    }
    let known = state;
    for (const number of outside) {
      const body = await store.get(number);
      const file = parseFile(number, body);
      if (file.previousHash !== known.lastHash) throw new RecordIsBroken(`restore record: file ${number} doesn't follow the one before`);
      // The last one may be this command's own, from a run whose answer got lost.
      const own = file.writer === state.home;
      if (own ? !(number === to + 1 && file.ignores?.from === from && file.ignores.to === to) : number > to) {
        throw new Error(`restore record: file ${number} was written by ${own ? "this database itself, so this is a restore and needs the replay" : "the other database too"}`);
      }
      known = { ...known, lastFile: number, lastHash: hashOf(body!) };
      if (own) return advance(tx, file, body!);
    }
    if ((await writeFile(tx, store, known, new Date(), [], { ignores: { from, to } })) === "exists") {
      throw new Error("restore record: another file came meanwhile. Is the copy really off?");
    }
  }, { timeout: 60_000 });
}
