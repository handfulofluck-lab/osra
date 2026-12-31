import type { Alert, Prisma } from "@prisma/client";
import { prisma } from "../db.js";
import { publishFamilyEvent } from "../realtime/gateway.js";
import { getRedis } from "../redis.js";
import { adminPaused, withoutPausedAdmin } from "./batterySettingOpened.js";
import { lockDeviceWithOwner, type DeviceOwner, type LockedDevice } from "./deviceOwnerLock.js";
import { nextPushDelivery } from "./socialAlertWindow.js";
import {
  isCriticalPrefsBypassAlert,
  isUniqueViolation,
  newAlertDispatch,
  raiseAlertOnce,
  storeAlertOnce,
  type AlertStore,
  type RaiseAlertInput,
  type StoredAlert,
} from "./alerts.js";
import {
  completionDedupeKey,
  grantedAndroidGrants,
  incompleteDedupeKey,
  legacyIncompleteDedupeKey,
  adminSkippedDedupeKey,
  onlySkippedAdminMissing,
  reportedMissingAndroidGrants,
  reportsSkippedAdmin,
  requiredMissingGrants,
  setupIncompleteDue,
  setupNoticeKeys,
  SETUP_WINDOW_MS,
  withoutOwnAlert,
  withoutParentRemovedAdmin,
  type SetupDevice,
} from "./deviceSetup.js";
import { isPaused } from "./servicePause.js";

export interface SetupTransitionDevice extends SetupDevice {
  id: string;
  childId: string;
  model: string;
  child: { familyId: string; displayName: string };
}

export async function completeDeviceSetupIfReady(
  device: SetupTransitionDevice,
  capabilities: unknown,
  now: Date,
): Promise<boolean> {
  if (!device.pairedAt) return false;
  // Only a first completion may end without device admin. A phone that had finished with it on is told about as usual.
  const adminSkipped = !device.setupCompletedAt && onlySkippedAdminMissing(capabilities);
  if (!adminSkipped && requiredMissingGrants(capabilities)?.length !== 0) return false;
  // Migration 0046 marks existing devices complete at pairing; that backfill is not a new alert episode.
  if (device.setupCompletedAt?.getTime() === device.pairedAt.getTime()) return false;
  let claimedCompletion = false;
  if (!device.setupCompletedAt) {
    const claimed = await prisma.device.updateMany({
      where: { id: device.id, setupCompletedAt: null },
      data: { setupCompletedAt: now },
    });
    if ((claimed?.count ?? 0) === 0) return false;
    claimedCompletion = true;
  }
  try {
    const { deduplicated } = await raiseAlertOnce(adminSkipped ? adminSkippedNotice(device, device.pairedAt) : {
      childId: device.childId,
      familyId: device.child.familyId,
      deviceId: device.id,
      severity: "info",
      category: "tamper",
      title: "Phone is protected",
      body: `${device.child.displayName}'s phone is protected.`,
      bodyKey: "alertBodySetupCompleted",
      params: { childName: device.child.displayName },
      metadata: { type: "setup_complete", pairedAt: device.pairedAt.toISOString() },
      dedupeKey: completionDedupeKey(device.id, device.pairedAt),
      childName: device.child.displayName,
    });
    return !deduplicated;
  } catch (err) {
    // Only this attempt's claim may be rolled back. If that rollback also fails, the next all-ready
    // authenticated report retries the same deduped alert instead of exiting on the completed flag.
    if (claimedCompletion) {
      await prisma.device.updateMany({
        where: { id: device.id, setupCompletedAt: now },
        data: { setupCompletedAt: null },
      }).catch(() => undefined);
    }
    throw err;
  }
}

/** Said once: rules, limits and blocking work, but OSRA Kids can be removed from the phone. */
function adminSkippedNotice(device: SetupTransitionDevice, pairedAt: Date): RaiseAlertInput {
  const { familyId, displayName: childName } = device.child;
  return {
    childId: device.childId,
    familyId,
    deviceId: device.id,
    severity: "warning",
    category: "tamper",
    title: "OSRA Kids isn't protected from removal",
    body: `Setup on ${childName}'s phone is finished, but OSRA Kids can be removed from it without the parent PIN. To fix this, restart that phone, open OSRA Kids, tap "Finish setup", enter your parent PIN and allow device admin.`,
    bodyKey: "alertBodyDeviceAdminSkipped",
    params: { childName },
    metadata: { type: "device_admin_skipped", pairedAt: pairedAt.toISOString() },
    dedupeKey: adminSkippedDedupeKey(device.id, pairedAt),
    childName,
  };
}

/**
 * The parent has been told that this pairing goes without device admin, and it was not on since. Only then is it left
 * out of "A permission is missing". Without that notice, or after device admin was on once, it is named like any other.
 */
async function adminSkipTold(
  db: AlertStore,
  deviceId: string,
  pairedAt: Date | null | undefined,
  capabilities: unknown,
): Promise<boolean> {
  if (!pairedAt || !reportsSkippedAdmin(capabilities)) return false;
  const notice = await db.alert.findFirst({
    where: { deviceId, category: "tamper", dedupeKey: adminSkippedDedupeKey(deviceId, new Date(pairedAt)) },
    select: { metadata: true },
  });
  return notice !== null && metadataObject(notice.metadata).adminOnAt === undefined;
}

/**
 * Device admin is on: from here on, switching it off is the usual alert, whatever the phone says about a skip.
 * It runs with every report that has device admin on, so a write that failed is made up by the next one. It changes one
 * row at most, and only once.
 */
export async function endAdminSkip(device: SetupTransitionDevice, capabilities: unknown, now: Date): Promise<void> {
  const { id: deviceId, pairedAt } = device;
  if (!pairedAt || !grantedAndroidGrants(capabilities).includes("device_admin")) return;
  await prisma.$executeRaw`
    UPDATE "Alert" SET "metadata" = "metadata" || ${JSON.stringify({ adminOnAt: now.toISOString() })}::jsonb
    WHERE "deviceId" = ${deviceId} AND "category" = 'tamper' AND "dedupeKey" = ${adminSkippedDedupeKey(deviceId, pairedAt)}
      AND "metadata"->>'adminOnAt' IS NULL`;
}

/** What the locked Device row says right now: the completion latch and the server-validated grants. */
export type SetupLockState = LockedDevice;

/** The device a setup writer read before its transaction, and the pairing it read it in. */
export interface SetupLockTarget extends DeviceOwner {
  pairedAt: Date | null | undefined;
}

const SETUP_TX = { maxWait: 5_000, timeout: 20_000 } as const;
const NO_DISPATCH = async () => undefined;

/**
 * Codex (#1230, finding 2): a setup notice must never be written after completion has committed. The
 * eligibility check and the write run in one short transaction holding the Device row with FOR NO KEY UPDATE:
 * the completion claim (an UPDATE of setupCompletedAt) waits for us, and if completion committed first we see
 * it. NO KEY UPDATE, not UPDATE, so the alert insert's foreign-key check (KEY SHARE) on the row is not blocked.
 * osra-security#87: every durable read and write in `fn` uses the `tx` it is given, and anything that
 * publishes or pushes is returned by `fn` and run by the caller after commit.
 *
 * The family and the child are locked before the device (`lockDeviceWithOwner`), so a notice and the deletion of
 * its child take turns. Returns null, with nothing written, when the device, its child or its family is gone or
 * when the device is in another pairing than the caller read. A pairing the caller read as not yet proven
 * (`pairedAt` null) may have been proven since: that is the same pairing, and `fn` gets the time now stored.
 */
export async function withSetupLock<T>(
  target: SetupLockTarget,
  fn: (tx: Prisma.TransactionClient, state: SetupLockState) => Promise<T>,
): Promise<T | null> {
  return prisma.$transaction(async (tx) => {
    const row = await lockDeviceWithOwner(tx, target);
    if (!row) return null;
    const pairedAt = row.pairedAt ?? null;
    if (target.pairedAt && target.pairedAt.getTime() !== pairedAt?.getTime()) return null;
    return fn(tx, {
      setupCompletedAt: row.setupCompletedAt ?? null,
      capabilities: row.capabilities ?? null,
      capabilitiesReportedAt: row.capabilitiesReportedAt ?? null,
      protectionRemovedAt: row.protectionRemovedAt ?? null,
      pairedAt,
    });
  }, SETUP_TX);
}

/** withSetupLock for writers that only act while first setup is still open; null once it is complete. */
export async function withSetupOpen<T>(
  target: SetupLockTarget,
  fn: (tx: Prisma.TransactionClient, state: SetupLockState) => Promise<T>,
): Promise<T | null> {
  return withSetupLock(target, async (tx, state) => (state.setupCompletedAt ? null : fn(tx, state)));
}

/** The pairing's one setup notice, under the shared key or the pre-#1208 server key. */
export async function findSetupNotice(db: AlertStore, deviceId: string, pairedAt: Date | null | undefined) {
  return db.alert.findFirst({
    where: { deviceId, category: "tamper", dedupeKey: { in: setupNoticeKeys(deviceId, pairedAt) } },
  });
}

export interface SetupIncompleteResult {
  due: boolean;
  deduplicated: boolean;
}

export async function evaluateDeviceSetupIncomplete(
  device: SetupTransitionDevice,
  now: Date,
): Promise<SetupIncompleteResult> {
  if (!setupIncompleteDue(device, now) || !device.pairedAt) return { due: false, deduplicated: true };
  const missing = requiredMissingGrants(device.capabilities) ?? [];
  const steps = missing.join(", ");
  const title = "Phone setup needs attention";
  const body = `${device.child.displayName}'s phone setup is not complete after 30 minutes${steps ? `: ${steps}` : "."}`;
  const params = { childName: device.child.displayName, count: missing.length, steps };
  const metadata = { type: "setup_incomplete", missing, pairedAt: device.pairedAt.toISOString(), serverReminder: true };
  const dedupeKey = incompleteDedupeKey(device.id);

  // #1208: the phone may already have posted its immediate notice under the same key, or (Codex, finding 1)
  // this pairing was reminded before the upgrade under the old per-episode key. Either row IS the one parent
  // notice: refresh what is still missing in place when it changed, and never page again.
  const legacyKey = legacyIncompleteDedupeKey(device.id, device.pairedAt);
  let outcome: StoredAlert | null;
  try {
    const target = { deviceId: device.id, childId: device.childId, familyId: device.child.familyId, pairedAt: device.pairedAt };
    outcome = await withSetupOpen(target, async (tx): Promise<StoredAlert> => {
      const existing = await findSetupNotice(tx, device.id, device.pairedAt);
      if (existing) {
        const prev = (existing.metadata && typeof existing.metadata === "object" && !Array.isArray(existing.metadata)
          ? existing.metadata
          : {}) as Record<string, unknown>;
        const serverRow = prev.serverReminder === true || existing.dedupeKey === legacyKey;
        const unchanged = serverRow && JSON.stringify(prev.missing ?? null) === JSON.stringify(missing);
        if (unchanged || existing.heldDuringSetup) return { alert: existing, deduplicated: true, dispatch: NO_DISPATCH };
        const updated = await tx.alert.update({
          where: { id: existing.id },
          data: {
            title,
            body,
            metadata: { ...prev, ...metadata, bodyKey: "alertBodySetupIncomplete", bodyParams: params } as Prisma.InputJsonValue,
          },
        });
        return {
          alert: updated,
          deduplicated: true,
          dispatch: async () => {
            await publishFamilyEvent(device.child.familyId, { type: "alert", payload: updated, ts: now.toISOString() });
          },
        };
      }
      return storeAlertOnce({
        childId: device.childId,
        familyId: device.child.familyId,
        deviceId: device.id,
        severity: "warning",
        category: "tamper",
        title,
        body,
        bodyKey: "alertBodySetupIncomplete",
        params,
        metadata,
        dedupeKey,
        childName: device.child.displayName,
      }, tx);
    });
  } catch (err) {
    // The shared key's unique index settled a race we did not see under the lock: that row is the notice.
    if (isUniqueViolation(err)) return { due: true, deduplicated: true };
    throw err;
  }
  // Completion, an unpair or a deletion committed before we could write: no reminder at all.
  if (!outcome) return { due: false, deduplicated: true };
  await outcome.dispatch();
  return { due: true, deduplicated: outcome.deduplicated };
}

export type PhoneSetupNoticeOutcome = StoredAlert & { upgrade: boolean };

/** The notice may be ahead of the telemetry that explains it: the phone should send it again shortly. */
export const AWAIT_REPORT = "await_report" as const;
/** How long a completed pairing's notice waits for a capabilities report before it is treated as stale. */
export const SETUP_NOTICE_REPORT_WAIT_MS = 10 * 60_000;
export const setupNoticeWaitKey = (deviceId: string) => `setup_notice_wait:${deviceId}`;

/** #2167: first setup is still inside its 30 minutes; the server's own check sends the one notice if it stays open. */
export const SETUP_WINDOW_OPEN = "setup_window_open" as const;

/** When this pairing's pending notice was first seen (kept for an hour), or null when Redis cannot say. */
async function noticeFirstSeen(deviceId: string, now: Date): Promise<number | null> {
  try {
    const redis = getRedis();
    const key = setupNoticeWaitKey(deviceId);
    await redis.set(key, String(now.getTime()), "EX", 3600, "NX");
    const ms = Number.parseInt((await redis.get(key)) ?? "", 10);
    return Number.isFinite(ms) ? ms : null;
  } catch {
    return null;
  }
}

async function clearNoticeWait(deviceId: string): Promise<void> {
  try {
    await getRedis().del(setupNoticeWaitKey(deviceId));
  } catch {
    /* the key expires on its own */
  }
}

function metadataObject(raw: unknown): Record<string, unknown> {
  return raw && typeof raw === "object" && !Array.isArray(raw) ? (raw as Record<string, unknown>) : {};
}

function localizedSetupNotice(input: RaiseAlertInput, metadata: Record<string, unknown> | undefined): RaiseAlertInput {
  const listed = Array.isArray(metadata?.missing)
    ? metadata.missing.filter((grant): grant is string => typeof grant === "string" && grant.trim().length > 0)
    : [];
  const reported = typeof metadata?.missingGrants === "string"
    ? metadata.missingGrants.split(",").map((grant) => grant.trim()).filter(Boolean)
    : [];
  const missing = listed.length > 0 ? listed : reported;
  const childName = input.childName?.trim() ?? "";
  if (!childName || missing.length === 0) {
    return { ...input, metadata, bodyKey: "alertBodyTamper", params: {} };
  }
  return {
    ...input,
    metadata,
    bodyKey: "alertBodySetupIncomplete",
    params: { childName, count: missing.length, steps: missing.join(", ") },
  };
}

export type PhoneSetupNoticeResult =
  | PhoneSetupNoticeOutcome
  | null
  | typeof AWAIT_REPORT
  | typeof SETUP_WINDOW_OPEN;

/** The Parent app's English names (`grant*` in app_en.arb), for the server's own English text. */
const GRANT_NAME: Readonly<Record<string, string>> = {
  accessibility: "Accessibility service",
  usage_access: "Usage access",
  overlay: "Display over other apps",
  device_admin: "Device admin",
  web_filter: "Web filter",
  location: "Location (allow all the time)",
  private_dns: "Private DNS",
  notification_listener: "Notification access",
  notifications: "OSRA Kids notifications",
};

/**
 * #2167 (Ahmed, 8043026597): after setup was completed the parent must not read a title about setup, nor "after 30
 * minutes". The type is the server's own, because the phone sends the same one before and after the first setup.
 * `missing` is what the server checked, never the phone's list.
 */
function permissionMissingNotice(
  input: RaiseAlertInput,
  metadata: Record<string, unknown> | undefined,
  missing: readonly string[],
): RaiseAlertInput {
  const childName = input.childName?.trim() ?? "";
  const steps = missing.map((grant) => GRANT_NAME[grant] ?? grant.replaceAll("_", " ")).join(", ");
  const whose = childName ? `${childName}'s phone` : "your child's phone";
  return {
    ...input,
    title: "A permission is missing",
    body: `OSRA needs this on ${whose}: ${steps}. Open OSRA Kids on that phone to allow it.`,
    metadata: { ...metadata, type: "permission_missing", missing: [...missing], openMissing: [...missing] },
    ...(childName
      ? { bodyKey: "alertBodyPermissionMissing" as const, params: { childName, steps } }
      : { bodyKey: "alertBodyTamper" as const, params: {} }),
  };
}

/**
 * The permissions the parent has already been told about and that were not given back since. Kept in the notice's own
 * row, written under the Device row lock. A row from before this field falls back to the list it was sent with.
 */
function reportedStillMissing(raw: unknown): string[] {
  const metadata = metadataObject(raw);
  const strings = (value: unknown) =>
    Array.isArray(value) ? value.filter((grant): grant is string => typeof grant === "string") : null;
  return strings(metadata.openMissing) ?? strings(metadata.missing) ??
    (typeof metadata.missingGrants === "string"
      ? metadata.missingGrants.split(",").map((grant) => grant.trim().toLowerCase()).filter(Boolean)
      : []);
}

/** Of `reported`, those the phone does not say it has again. "Not readable" is not "given back". */
function withoutGivenBack(reported: readonly string[], capabilities: unknown): string[] {
  const granted = new Set<string>(grantedAndroidGrants(capabilities));
  return reported.filter((grant) => !granted.has(grant));
}

/** A permission the notice named first, whose alert about the act has not come yet. */
interface AwaitedAct {
  /** When the notice was raised. */
  at: string;
  /** The notice's delivery, so the result of an earlier sending can't count for a later one. */
  delivery: string;
  /** A push of that delivery was accepted. Until then the parent counts as not told. */
  rang?: true;
}

function awaitingAct(raw: unknown): Record<string, AwaitedAct> {
  return metadataObject(metadataObject(raw).awaitingAct) as Record<string, AwaitedAct>;
}

/**
 * #2299: the alerts of this pairing about a permission that was turned off, while the server has not seen it back.
 * `rang` says that the parent was told: a push was accepted. Both marks come from `raisePermissionAct` alone.
 * `restoredAt` closes an alert as well: its writer replaces the whole metadata from an earlier read and could bring a
 * removed `openGrant` back.
 */
async function openPermissionActs(
  db: AlertStore,
  deviceId: string,
  pairedAt: Date | null | undefined,
): Promise<{ id: string; grant: string; rang: boolean }[]> {
  const rows = await db.alert.findMany({
    where: {
      deviceId,
      category: "tamper",
      // The index on (deviceId, category, dedupeKey) holds only rows with a key. The phone's acts carry one; an act
      // without a key silences nothing.
      dedupeKey: { not: null },
      heldDuringSetup: false,
      ...(pairedAt ? { createdAt: { gte: pairedAt } } : {}),
      metadata: { path: ["openGrant"], string_starts_with: "" },
    },
    select: { id: true, metadata: true },
  });
  return rows.flatMap(({ id, metadata }) => {
    const { openGrant, openGrantRang, restoredAt } = metadataObject(metadata);
    return typeof openGrant === "string" && !restoredAt ? [{ id, grant: openGrant, rang: openGrantRang === true }] : [];
  });
}

/** Closes the acts whose permission the phone has again. Returns those still open. */
async function closeGivenBackActs(
  tx: Prisma.TransactionClient,
  deviceId: string,
  pairedAt: Date | null,
  capabilities: unknown,
): Promise<{ grant: string; rang: boolean }[]> {
  const acts = await openPermissionActs(tx, deviceId, pairedAt);
  const open = withoutGivenBack(acts.map(({ grant }) => grant), capabilities);
  const back = acts.filter(({ grant }) => !open.includes(grant)).map(({ id }) => id);
  // One key out in one statement, so a `restoredAt` written at the same moment stays.
  if (back.length) await tx.$executeRaw`UPDATE "Alert" SET "metadata" = "metadata" - 'openGrant' WHERE "id" = ANY(${back})`;
  return acts.filter(({ grant }) => open.includes(grant));
}

/** M5: after setup, an authenticated capability report can be the only signal that protection lost a grant. */
export async function alertMissingPermissionsFromReport(
  device: SetupTransitionDevice,
  capabilities: unknown,
  now: Date,
): Promise<void> {
  // #1419 (Ahmed finding 1): after a PIN removal, Device Admin is missing on purpose. If it is the only
  // missing grant, there is nothing to tell a parent who asked for protection to be off.
  if (!device.setupCompletedAt || !device.child?.familyId) return;
  const adminSkipped = await adminSkipTold(prisma, device.id, device.pairedAt, capabilities);
  const missing = (await withoutPausedAdmin(device.id, withoutParentRemovedAdmin(
    withoutOwnAlert(reportedMissingAndroidGrants(capabilities)),
    device.protectionRemovedAt,
  ))).filter((grant) => !(adminSkipped && grant === "device_admin"));
  // #2024: said again by the first report after the pause.
  if (await isPaused({ familyId: device.child.familyId })) return;
  if (!missing.length) {
    // Nothing is missing: only a notice or an act that still lists a permission the phone has again needs the lock.
    // This runs on every report, so a write that failed is made up by the next one.
    const notice = await findSetupNotice(prisma, device.id, device.pairedAt);
    const acts = await openPermissionActs(prisma, device.id, device.pairedAt);
    const reported = [...(notice ? reportedStillMissing(notice.metadata) : []), ...acts.map(({ grant }) => grant)];
    if (withoutGivenBack(reported, capabilities).length === reported.length) return;
  }
  // Only the family, the device and the child's name count here: `permissionMissingNotice` sets type, title and text.
  await raisePhoneSetupNotice(device.id, device.pairedAt, {
    childId: device.childId,
    familyId: device.child.familyId,
    deviceId: device.id,
    severity: "warning",
    category: "tamper",
    title: "A permission is missing",
    body: "Some required permissions are missing on this device.",
    metadata: { type: "setup_incomplete_permissions" },
    childName: device.child.displayName,
  }, now, "capability-report");
}

/** Takes the permissions the phone has again off the notice's open list, silently. Returns the list as it is now. */
async function recordGivenBack(
  tx: Prisma.TransactionClient,
  notice: { id: string; metadata: unknown },
  capabilities: unknown,
): Promise<string[]> {
  const reported = reportedStillMissing(notice.metadata);
  const open = withoutGivenBack(reported, capabilities);
  if (open.length === reported.length) return open;
  await tx.alert.update({
    where: { id: notice.id },
    data: { metadata: { ...metadataObject(notice.metadata), openMissing: open } as Prisma.InputJsonValue },
  });
  return open;
}

/**
 * #1208 + Codex (osra-security#82): the phone's own setup notice, decided under the Device row lock.
 * - First setup still open: the pairing's one notice (shared or pre-#1208 key) dedupes it. Otherwise, inside the
 *   30-minute window it is SETUP_WINDOW_OPEN and nothing is written (#2167): the parent is in the middle of the
 *   setup, and `evaluateDeviceSetupIncomplete` sends the one notice when the window ends. That check needs no
 *   further report from the phone. After the window, a notice that comes before the check is stored.
 * - Setup complete and the server-validated grants show a required grant missing (an app upgrade added one):
 *   a real notice. It is stored under the shared key, pushed once, and the completion latch is left set. A row
 *   from the first-setup episode (written before completion) is re-raised in place, because the unique key
 *   allows one row; a row written after completion is this episode already: it is raised
 *   again only for a permission that is new to the parent (`openMissing`), else it dedupes. Either way the upgrade
 *   carries its own server-issued delivery identity (pushDeliveryId/Seq), so a parent phone that already showed
 *   the first notice shows the upgrade once, and a duplicate wake for it stays quiet (Codex, 7204850059 point 2).
 * - Setup complete and every required grant granted (Codex, 7204850059 point 1): the phone can enqueue the notice
 *   from its live grant check before the telemetry that reports the missing grant is stored. Until a capabilities
 *   report arrives after the notice was first seen, the answer is AWAIT_REPORT (retryable), not a terminal drop.
 *   A report after that time showing every grant, or no report within SETUP_NOTICE_REPORT_WAIT_MS, makes it a
 *   stale first-setup retry: null, nothing written. Without Redis the old terminal drop applies.
 * Side effects run after commit (osra-security#87).
 */
export async function raisePhoneSetupNotice(
  deviceId: string,
  pairedAt: Date | null | undefined,
  input: RaiseAlertInput,
  now: Date = new Date(),
  source: "phone-notice" | "capability-report" = "phone-notice",
): Promise<PhoneSetupNoticeResult> {
  let outcome: PhoneSetupNoticeResult;
  let clearWait = false;
  // The pairing the notice belongs to, as the locked row has it: `pairedAt` may have been read before it was set.
  let noticePairedAt = pairedAt;
  const nowIso = now.toISOString();
  try {
    if (!input.childId) return null;
    // ADR-0098: read before the transaction, so no lock is held while Redis answers.
    const adminOffWithPin = await adminPaused(deviceId);
    const target = { deviceId, childId: input.childId, familyId: input.familyId, pairedAt };
    outcome = await withSetupLock(target, async (tx, state): Promise<PhoneSetupNoticeResult> => {
      noticePairedAt = state.pairedAt;
      if (!state.setupCompletedAt) {
        if (source === "capability-report") return null;
        // #1419 (Ahmed finding 1): a parent who removed protection with the PIN asked for protection to be
        // off; the pairing's setup-incomplete notice would be the same false alarm one layer down. Suppress
        // it while the record stands. A re-pair is a new row, and Device Admin granted again clears it.
        if (state.protectionRemovedAt) return null;
        const existing = await findSetupNotice(tx, deviceId, state.pairedAt);
        if (existing) return { alert: existing, deduplicated: true, dispatch: NO_DISPATCH, upgrade: false };
        // The locked row's pairing time, never the phone's clock: the phone cannot make this wait longer.
        if (state.pairedAt && now.getTime() - new Date(state.pairedAt).getTime() < SETUP_WINDOW_MS) return SETUP_WINDOW_OPEN;
        return { ...(await storeAlertOnce(localizedSetupNotice(input, input.metadata), tx)), upgrade: false };
      }
      // #1419 (Ahmed finding 1): an authorised PIN removal excuses the missing Device Admin grant, which is
      // the only grant it explains. Other missing grants still make this a real notice.
      const reportedMissing = source === "capability-report"
        ? reportedMissingAndroidGrants(state.capabilities)
        : null;
      const adminExcused = adminOffWithPin || await adminSkipTold(tx, deviceId, state.pairedAt, state.capabilities);
      const missing = withoutParentRemovedAdmin(
        withoutOwnAlert(reportedMissing ?? requiredMissingGrants(state.capabilities) ?? []),
        state.protectionRemovedAt,
      ).filter((grant) => !(adminExcused && grant === "device_admin"));
      if (missing.length === 0) {
        if (source === "capability-report") {
          const notice = await findSetupNotice(tx, deviceId, state.pairedAt);
          if (notice) await recordGivenBack(tx, notice, state.capabilities);
          await closeGivenBackActs(tx, deviceId, state.pairedAt, state.capabilities);
          return null;
        }
        const firstSeen = await noticeFirstSeen(deviceId, now);
        const reportedAt = state.capabilitiesReportedAt ? new Date(state.capabilitiesReportedAt).getTime() : null;
        if (firstSeen !== null && (reportedAt === null || reportedAt < firstSeen) &&
            now.getTime() - firstSeen < SETUP_NOTICE_REPORT_WAIT_MS) {
          return AWAIT_REPORT;
        }
        clearWait = true;
        return null;
      }
      clearWait = true;
      const sharedKey = incompleteDedupeKey(deviceId);
      const noticeMetadata = reportedMissing
        ? { ...input.metadata, missingGrants: missing.join(", ") }
        : input.metadata;
      const notice = permissionMissingNotice(input, noticeMetadata, missing);
      // Codex (osra-security#82, 7205450617 point 2): the pairing's one notice may still live under the pre-#1208
      // per-episode key. Look it up by both keys, so a legacy row is re-raised in place (same id, same key) instead
      // of a second row being stored under the shared key.
      const existing = await findSetupNotice(tx, deviceId, state.pairedAt);
      const thisEpisode = existing !== null &&
        new Date(existing.createdAt).getTime() >= new Date(state.setupCompletedAt).getTime();
      // It speaks again only for a permission the parent has not been told about, or one that was given back since; the
      // same ones staying missing repeat nothing. #2299: the alert about the act itself counts as told once a push of it was accepted.
      const open = thisEpisode ? await recordGivenBack(tx, existing, state.capabilities) : [];
      const acts = await closeGivenBackActs(tx, deviceId, state.pairedAt, state.capabilities);
      const unheard = missing.filter((grant) => !open.includes(grant) && !acts.some((act) => act.rang && act.grant === grant));
      if (unheard.length === 0) {
        return thisEpisode ? { alert: existing, deduplicated: true, dispatch: NO_DISPATCH, upgrade: true } : null;
      }
      const stillAwaited = thisEpisode
        ? Object.entries(awaitingAct(existing.metadata)).filter(([grant]) => open.includes(grant))
        : [];
      const push = nextPushDelivery(existing ? metadataObject(existing.metadata) : null, nowIso);
      // An act that is stored already, but was not heard, has come: the notice waits for no other one.
      const awaited = unheard
        .filter((grant) => !acts.some((act) => act.grant === grant))
        .map((grant): [string, AwaitedAct] => [grant, { at: nowIso, delivery: push.pushDeliveryId }]);
      const localizedInput: RaiseAlertInput = {
        ...notice,
        metadata: { ...notice.metadata, awaitingAct: Object.fromEntries([...stillAwaited, ...awaited]) },
        onPushed: (sent) => recordNoticeRang({ ...target, pairedAt: state.pairedAt }, sent),
      };
      if (existing) {
        const reraised = await tx.alert.update({
          where: { id: existing.id },
          data: {
            severity: localizedInput.severity,
            title: localizedInput.title,
            body: localizedInput.body,
            metadata: {
              ...localizedInput.metadata,
              bodyKey: localizedInput.bodyKey,
              bodyParams: localizedInput.params,
              ...push,
            } as Prisma.InputJsonValue,
            acknowledged: false,
            heldDuringSetup: false,
            createdAt: now,
            // The list and the bell go by this time. Left at the first notice, a problem that came back stayed
            // down the list under its old date and the bell did not ring for it (#1973).
            lastActivityAt: now,
          },
        });
        return { alert: reraised, deduplicated: false, dispatch: newAlertDispatch(localizedInput, reraised), upgrade: true };
      }
      const stored = await storeAlertOnce({
        ...localizedInput,
        dedupeKey: sharedKey,
        heldDuringSetup: false,
        metadata: { ...localizedInput.metadata, ...push },
      }, tx);
      return { ...stored, upgrade: true };
    });
  } catch (err) {
    if (!isUniqueViolation(err)) throw err;
    // Another request stored this pairing's notice between our read and write; it is the one notice.
    const existing = await findSetupNotice(prisma, deviceId, noticePairedAt);
    if (!existing) throw err;
    return { alert: existing, deduplicated: true, dispatch: NO_DISPATCH, upgrade: false };
  }
  if (clearWait) await clearNoticeWait(deviceId);
  if (outcome && typeof outcome !== "string") await outcome.dispatch();
  return outcome;
}

/**
 * #2299: a push of this delivery of the notice was accepted, so it may silence the acts it still waits for. Written after
 * the sending, under the lock and from the row as it is now. If this fails, the act rings.
 */
async function recordNoticeRang(target: SetupLockTarget, sent: Alert): Promise<void> {
  const delivery = metadataObject(sent.metadata).pushDeliveryId;
  await withSetupLock(target, async (tx) => {
    const notice = await tx.alert.findUnique({ where: { id: sent.id } });
    const awaited = Object.entries(awaitingAct(notice?.metadata));
    if (!notice || !awaited.some(([, act]) => act.delivery === delivery)) return;
    const now = awaited.map(([grant, act]) => [grant, act.delivery === delivery ? { ...act, rang: true } : act]);
    await tx.alert.update({
      where: { id: notice.id },
      data: { metadata: { ...metadataObject(notice.metadata), awaitingAct: Object.fromEntries(now) } as Prisma.InputJsonValue },
    });
  }).catch(warnUnrecorded);
}

/** The same for an act. One statement, and only while the act is open: a permission given back meanwhile stays closed. */
async function recordActRang(sent: Alert): Promise<void> {
  await prisma.$executeRaw`
    UPDATE "Alert" SET "metadata" = "metadata" || '{"openGrantRang": true}'::jsonb
    WHERE "id" = ${sent.id} AND "metadata" ->> 'openGrant' IS NOT NULL`.catch(warnUnrecorded);
}

function warnUnrecorded(err: unknown): void {
  console.warn("[setup] the result of a push was not recorded", err instanceof Error ? err.name : "error");
}

/**
 * #2299: how long after the notice about a missing permission the alert about the act still belongs to it. The phone
 * sends the act at once and tries again after 1, 3, 6, 10, 15, 21 and 28 minutes. An act that comes later rings.
 */
export const ACT_AFTER_NOTICE_MS = 30 * 60_000;

/**
 * #2299: stores the alert about one permission that was turned off on the phone, under the Device row lock that also
 * orders the notice about missing permissions. One act is one notification:
 * - The act first: it rings, and `openGrant` keeps the notice quiet about this permission until the phone has it again.
 * - The notice first: the act is stored and shown in the list without a push. A notice covers the first act of each
 *   permission, so a second act rings. An alert that rings for families with notifications off always rings, because
 *   the notice did not reach them.
 * The first one silences the other only after a push of it was accepted. Nothing sent, or a server that stopped in
 * between, counts as not told, and the other one rings.
 * Before the setup is complete nothing changes. If the lock can't be had, the alert goes out as it always did: a second
 * notification is better than none.
 */
export async function raisePermissionAct(
  device: { id: string; pairedAt: Date | null | undefined },
  grant: string,
  input: RaiseAlertInput,
  now: Date = new Date(),
): Promise<{ alert: Alert; deduplicated: boolean }> {
  let stored: StoredAlert | null = null;
  if (input.childId) {
    const target = { deviceId: device.id, childId: input.childId, familyId: input.familyId, pairedAt: device.pairedAt };
    stored = await withSetupLock(target, async (tx, state): Promise<StoredAlert> => {
      if (!state.setupCompletedAt) return storeAlertOnce(input, tx);
      const notice = await findSetupNotice(tx, device.id, state.pairedAt);
      const awaited = awaitingAct(notice?.metadata);
      const awaitedAct = awaited[grant];
      const isAwaited = notice !== null && awaitedAct !== undefined &&
        now.getTime() - Date.parse(awaitedAct.at) < ACT_AFTER_NOTICE_MS &&
        reportedStillMissing(notice.metadata).includes(grant);
      const told = isAwaited && awaitedAct.rang === true &&
        !isCriticalPrefsBypassAlert({ category: input.category, metadata: (input.metadata ?? {}) as Prisma.JsonObject });
      const act = await storeAlertOnce(
        {
          ...input,
          // Sequence 0 tells the Parent app that this row was never pushed. Without it, the next push for any other alert
          // would show it as a notification.
          metadata: { ...input.metadata, openGrant: grant, ...(told ? { pushDeliverySeq: 0 } : {}) },
          skipPush: told,
          onPushed: recordActRang,
        },
        tx,
      );
      if (isAwaited && !act.deduplicated) {
        const { [grant]: _heard, ...rest } = awaited;
        await tx.alert.update({
          where: { id: notice.id },
          data: { metadata: { ...metadataObject(notice.metadata), awaitingAct: rest } as unknown as Prisma.InputJsonValue },
        });
      }
      return act;
    }).catch((err: unknown) => {
      console.warn("[setup] permission alert stored without the device lock", err instanceof Error ? err.name : "error");
      return null;
    });
  }
  if (!stored) return raiseAlertOnce(input);
  await stored.dispatch();
  return { alert: stored.alert, deduplicated: stored.deduplicated };
}

export interface SetupRun {
  checked: number;
  alerted: string[];
}

export async function runDeviceSetupCheck(now: Date = new Date()): Promise<SetupRun> {
  const cutoff = new Date(now.getTime() - SETUP_WINDOW_MS);
  const devices = await prisma.device.findMany({
    where: { pairedAt: { not: null, lte: cutoff }, setupCompletedAt: null },
    select: {
      id: true,
      childId: true,
      platform: true,
      model: true,
      pairedAt: true,
      setupCompletedAt: true,
      capabilities: true,
      // #1419 (Ahmed finding 2): without this the sweep reads `undefined` and the suppression never applies.
      protectionRemovedAt: true,
      child: { select: { familyId: true, displayName: true } },
    },
  });
  const alerted: string[] = [];
  for (const device of devices) {
    const result = await evaluateDeviceSetupIncomplete(device, now);
    if (result.due && !result.deduplicated) alerted.push(device.id);
  }
  return { checked: devices.length, alerted };
}
