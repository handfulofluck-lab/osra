import type { Alert, Prisma } from "@prisma/client";
import { ALERT_BODY_KEYS, type AlertBodyKey, type AlertBodyParams } from "@familyshield/shared-types";
import { prisma } from "../db.js";
import { publishFamilyEvent } from "../realtime/gateway.js";
import { notifyParentsOfAlert } from "./push/notify.js";
import { dispatchSosOutOfBandChannels, initialSosMetadata } from "./sosDelivery.js";
import { serviceOf } from "./servicePause.js";
import { SUGGESTIVE_SITE_CATEGORY } from "./siteNames.js";

/**
 * The one way an alert is raised (Phase 2a). Every producer — agent-signed `/alerts/internal`,
 * the social scan, content routes, geofence transitions — goes through here so that creating the
 * row, publishing the WebSocket event and pushing to the parents' phones can never drift apart
 * again (the audit found push wired to one of five producers, and that one was a `console.log`).
 */
export interface RaiseAlertInput {
  /** Null for family-level alerts (e.g. #1129 `child_deleted`) that outlive a deleted child row. */
  childId: string | null;
  familyId: string;
  deviceId?: string | null;
  severity: "info" | "warning" | "critical";
  category: string;
  title: string;
  body: string;
  /**
   * The parent app renders this key with params. Unkeyed inputs receive a validated category/type default;
   * an installed parent app that does not know the key renders `body`. The English pair therefore remains
   * the compatibility floor rather than being removed or sent through the push provider.
   */
  bodyKey?: AlertBodyKey;
  params?: AlertBodyParams;
  metadata?: Record<string, unknown>;
  /** Avoids a child-name lookup during dispatch; never serialized into a parent push (#410). */
  childName?: string;
  /**
   * Issue #225: producer-supplied idempotency key. When set, a second alert with the same
   * (deviceId, category, dedupeKey) is not inserted, published or pushed; the existing row is
   * returned with `deduplicated: true`. The DB's partial unique index is the race backstop.
   */
  dedupeKey?: string | null;
  /**
   * Issue #227: the number of attempts this alert aggregates. With a repeated `dedupeKey` and a
   * higher value, the existing row is updated in place (body, metadata, count) and the parent is
   * **not** pushed again; a lower or equal value is a retry and changes nothing. Omitted for the
   * #225 event key, which keeps its duplicate-is-a-no-op rule.
   */
  attemptCount?: number | null;
  /** ADR-0047: server-derived only. Persist for security audit without realtime, push or parent reads. */
  heldDuringSetup?: boolean;
  /**
   * #1139: write and publish the row but do not push. The social window uses it once the (child, app)
   * first-N budget is spent; its summary sweep pushes later.
   */
  skipPush?: boolean;
  /** Runs after a stored alert's dispatch if the push service accepted the push for at least one parent phone. Must not throw. */
  onPushed?: (alert: Alert) => Promise<void>;
  /** Optional acting parent id to exclude from push notifications (e.g. #1129 co-parent notice). */
  excludeParentId?: string;
}

export type KeyedRaiseAlertInput = Omit<RaiseAlertInput, "bodyKey" | "params"> & {
  bodyKey: AlertBodyKey;
  params: AlertBodyParams;
};

const ALERT_BODY_REQUIRED_PARAMS = {
  alertBodyDeviceRestarted: ["model", "bootedAt", "gapMinutes", "timeZone"],
  alertBodyDeviceSilent: ["model", "minutes"],
  alertBodyGeofenceEnter: ["label", "radiusM"],
  alertBodyGeofenceExit: ["label", "radiusM"],
  alertBodySearchFlagged: ["engine"],
  alertBodySocialConcern: ["app"],
  // `channel` is deliberately NOT required: YouTubeWatchSchema defaults it to "", so a flagged video with no
  // channel is a real case, and the English body already copes with an empty one. A required param here would
  // mean no alert at all for that video (#718 review).
  alertBodyYouTubeFlagged: [],
  alertBodySetupCompleted: ["childName"],
  alertBodySetupIncomplete: ["childName", "count"],
  alertBodyDataCleared: ["model"],
  alertBodyAppUninstalled: ["childName", "model"],
  alertBodyLockScreenMissing: ["model"],
  alertBodyComputerRemoved: ["model"],
  alertBodyProtectionRemovedForUninstall: [],
  alertBodyProtectionEnded: ["who", "child"],
  alertBodyTimeZoneEnded: ["child"],
  alertBodyConsentWithdrawn: ["who", "childName"],
  alertBodyConsentWithdrawnNoName: ["childName"],
  alertBodyTimeZoneCheck: ["child", "zone"],
  alertBodyProtectionOnAgain: ["child"],
  alertBodyAfterRestoreCheckSettings: ["from", "to", "timeZone", "notifications", "datesOfBirth"],
  alertBodyUnpairedByParentPin: ["childName"],
  alertBodyParentPinSet: ["childName"],
  alertBodyUnlockedByParentPin: ["model"],
  alertBodyChildDeleted: ["who", "child"],
  alertBodyRingChildDismissed: ["ringId", "dismissalCount"],
  alertBodyRingPinStopped: ["ringId"],
  alertBodyRingParentStopped: ["ringId"],
  alertBodyRingTimedOut: ["ringId"],
  alertBodyWebThreat: [],
  alertBodySuggestiveSite: ["childName", "site"],
  alertBodyAppBlocked: [],
  alertBodyScreenTimeExceeded: [],
  alertBodyGeofenceGeneric: [],
  alertBodySos: [],
  alertBodyAiConcern: [],
  alertBodyCyberbullying: [],
  alertBodySelfHarm: [],
  alertBodyGrooming: [],
  alertBodyTamper: [],
  alertBodyAgentUpdated: [],
  alertBodyLocationDisabled: [],
  alertBodyLocationRestored: [],
  alertBodyDeviceReplaced: ["newModel"],
  alertBodyVpnDetected: [],
  alertBodyAccessibilityRestored: [],
  alertBodyBatteryExemptionLost: [],
  alertBodyBatterySettingOpened: [],
  alertBodyNotificationsOff: [],
  alertBodyPreciseLocationOff: ["childName"],
  alertBodyStoppedRepeatedly: ["childName"],
  alertBodyPermissionMissing: ["childName", "steps"],
  alertBodyPhoneBlockedScreen: [],
  alertBodyComputerPartNotStarted: [],
  alertBodyComputerLocked: [],
  alertBodyRestrictionNotSaved: [],
  alertBodyComputerZone: ["newZone", "oldZone"],
  alertBodyPinPaused: [],
  alertBodyUnknownContact: [],
  alertBodyRingGeneric: [],
  alertBodyGeneric: [],
  // #1066 B+E: the server chooses between the named and the NoName line, so `app` is required only on the
  // named pair and the NoName pair carries none. `{child}` is deliberately absent: it is the parent app's
  // family data, not something the child's phone knows.
  alertBodyAppFirstUsed: ["app"],
  alertBodyAppFirstUsedNoName: [],
  alertBodyAppInstalled: ["app"],
  alertBodyInstallNoName: [],
  alertBodyUpdateDeclined: ["childName"],
  alertBodyUpdateOverdue: ["childName"],
  alertBodyUpdateBlocked: ["childName"],
  alertBodyHelplineVisit: ["service"],
  alertBodyHelplineVisitNoName: [],
  alertBodyDevicePinReset: ["who", "device"],
  alertBodyDevicePinResetRefused: ["who", "device"],
} as const satisfies Record<AlertBodyKey, readonly string[]>;

const DEFAULT_ALERT_BODY_KEYS: Record<string, AlertBodyKey> = {
  web_threat: "alertBodyWebThreat",
  app_blocked: "alertBodyAppBlocked",
  screen_time_exceeded: "alertBodyScreenTimeExceeded",
  geofence: "alertBodyGeofenceGeneric",
  sos: "alertBodySos",
  ai_concern: "alertBodyAiConcern",
  cyberbullying: "alertBodyCyberbullying",
  self_harm: "alertBodySelfHarm",
  grooming: "alertBodyGrooming",
  tamper: "alertBodyTamper",
  vpn_detected: "alertBodyVpnDetected",
  unknown_contact: "alertBodyUnknownContact",
  ring: "alertBodyRingGeneric",
  helpline_visit: "alertBodyHelplineVisitNoName",
};

function defaultAlertBodyFields(input: RaiseAlertInput): { bodyKey: AlertBodyKey; params: AlertBodyParams } {
  const appDefaults = appAlertBodyFields(input.category, input.metadata);
  if (appDefaults.bodyKey) return { bodyKey: appDefaults.bodyKey, params: appDefaults.params ?? {} };
  if (input.category === "tamper") {
    const type = typeof input.metadata?.type === "string" ? input.metadata.type : "";
    if (type === "accessibility_restored") return { bodyKey: "alertBodyAccessibilityRestored", params: {} };
    if (type === "battery_exemption_lost") return { bodyKey: "alertBodyBatteryExemptionLost", params: {} };
    if (type === "notifications_off") return { bodyKey: "alertBodyNotificationsOff", params: {} };
    if (type === "miui_launch_blocked") return { bodyKey: "alertBodyPhoneBlockedScreen", params: {} };
    if (type === "tray_pipe_create_failed") return { bodyKey: "alertBodyComputerPartNotStarted", params: {} };
    if (type === "tray_offline_fallback") return { bodyKey: "alertBodyComputerLocked", params: {} };
    if (type === "restriction_store_write_failed") return { bodyKey: "alertBodyRestrictionNotSaved", params: {} };
    if (type === "parent_pin_count_reset") return { bodyKey: "alertBodyPinPaused", params: {} };
    if (type === "replaced") return { bodyKey: "alertBodyAgentUpdated", params: {} };
    if (type === "location_disabled") return { bodyKey: "alertBodyLocationDisabled", params: {} };
    if (type === "location_restored") return { bodyKey: "alertBodyLocationRestored", params: {} };
    if (type === "protection_removed_for_uninstall") {
      return { bodyKey: "alertBodyProtectionRemovedForUninstall", params: {} };
    }
    if (type === "device_replaced") {
      const replacedModel = typeof input.metadata?.replacedModel === "string" ? input.metadata.replacedModel.trim() : "";
      const newModel = typeof input.metadata?.newModel === "string" ? input.metadata.newModel.trim() : "";
      if (replacedModel && newModel) {
        return { bodyKey: "alertBodyDeviceReplaced", params: { replacedModel, newModel } };
      }
    }
  }
  return { bodyKey: DEFAULT_ALERT_BODY_KEYS[input.category] ?? "alertBodyGeneric", params: {} };
}

/**
 * Never let the localization fields stop an alert. A key or a param that cannot be trusted costs the
 * *key*, not the alert: the row is written with the English `body` and the app falls back exactly as an
 * un-updated app does (#718 review). The one thing that still throws is a programmer error a test catches —
 * params without a key — because that is a caller mistake, not a runtime condition.
 *
 * `bodyKey` and `bodyParams` are **reserved**: a caller's `metadata` is stripped of them before the
 * validated pair is added (Fable's n9, osra-security#16). Without the strip, a caller that passes its own
 * `metadata.bodyKey` keeps it on every path that drops the validated key — so the app would render an
 * untrusted key and params as if they had been validated.
 */
const RESERVED_ALERT_BODY_FIELDS = ["titleKey", "bodyKey", "bodyParams"] as const;

/** An alert that rings even when the family switched notifications off. */
export function isCriticalPrefsBypassAlert(alert: Pick<Alert, "category" | "metadata"> | null | undefined): boolean {
  if (!alert) return false;
  // #1108 (P7): the notice to every parent is what catches a misused parent phone, so whoever holds that
  // phone cannot switch it off for the family first.
  if (alert.category === "sos" || alert.category === "device_pin_reset") return true;
  if (alert.category !== "tamper") return false;
  const meta = alert.metadata;
  if (typeof meta !== "object" || meta === null || Array.isArray(meta)) return false;
  const record = meta as Record<string, unknown>;
  return (
    record.type === "app_uninstalled" ||
    record.type === "unpaired_by_parent_pin" ||
    record.type === "computer_removed" ||
    record.type === "parent_pin_set" ||
    record.type === "battery_setting_opened" ||
    record.type === "protection_ended" ||
    record.type === "consent_withdrawn" ||
    record.type === "time_zone_check" ||
    record.type === "protection_on_again" ||
    record.type === "unlocked_by_parent_pin" ||
    record.accessibilityState === "enabled_but_not_bound"
  );
}

function withoutReservedAlertBodyFields(
  metadata: Record<string, unknown> | undefined,
): Record<string, unknown> | undefined {
  if (metadata === undefined) return undefined;
  const out: Record<string, unknown> = {};
  for (const [name, value] of Object.entries(metadata)) {
    if (!(RESERVED_ALERT_BODY_FIELDS as readonly string[]).includes(name)) out[name] = value;
  }
  return out;
}

function metadataWithAlertBody(input: RaiseAlertInput): Record<string, unknown> | undefined {
  if (input.bodyKey === undefined && input.params !== undefined) throw new Error("Alert body params require a bodyKey");
  // ringAlertFields deliberately refuses localization when a server-checked state has a wrong/missing
  // dedupe key. A generic default must not turn that fail-safe English-only path back into a keyed row.
  if (input.bodyKey === undefined && input.category === "ring" && typeof input.metadata?.state === "string") {
    return withoutReservedAlertBodyFields(input.metadata);
  }
  const defaults = input.bodyKey === undefined ? defaultAlertBodyFields(input) : undefined;
  const bodyKey = input.bodyKey ?? defaults!.bodyKey;
  if (!(ALERT_BODY_KEYS as readonly string[]).includes(bodyKey)) {
    console.warn(`[alerts] unknown bodyKey "${bodyKey}"; raising the alert with the English body only`);
    return withoutReservedAlertBodyFields(input.metadata);
  }
  const params = input.params ?? defaults?.params ?? {};
  for (const name of ALERT_BODY_REQUIRED_PARAMS[bodyKey]) {
    const value = params[name];
    if (value === undefined || value === null || value === "") {
      console.warn(`[alerts] empty body param "${name}" for ${bodyKey}; raising the alert with the English body only`);
      return withoutReservedAlertBodyFields(input.metadata);
    }
  }
  return {
    ...withoutReservedAlertBodyFields(input.metadata),
    ...(input.category === SUGGESTIVE_SITE_CATEGORY ? { titleKey: "alertTitleSuggestiveSite" } : {}),
    bodyKey,
    bodyParams: params,
  };
}

/** Alerts about the state of a device's protection. While it is paused they would report what the parents were told. */
const HELD_WHILE_PAUSED = new Set(["tamper", "device_restarted", "update_declined"]);

/**
 * What a pause does with each `tamper` notice. A test asks for a choice for every type.
 * - shown: it happens once, so nobody would ever hear of it, or it is about more than the paused protection.
 * - kept: stored without being shown, because the uninstall check looks for it. The missing permission is said after the pause.
 * - again: a state that is reported again after the pause.
 * - moot: about a lock, limit or filter that is off, or good news about one. Nothing is left to say afterwards.
 * - lost: sent once by today's phones and not again after the pause. The phone's part of #2024 has to keep it.
 */
export const TAMPER_WHILE_PAUSED: Readonly<Record<string, "shown" | "kept" | "again" | "moot" | "lost">> = {
  unpaired_by_parent_pin: "shown",
  computer_removed: "shown",
  parent_pin_set: "shown",
  unlocked_by_parent_pin: "shown",
  protection_ended: "shown",
  protection_on_again: "shown",
  consent_withdrawn: "shown",
  time_zone_check: "shown",
  computer_zone_changed: "shown",
  app_uninstalled: "shown",
  protection_removed_for_uninstall: "shown",
  device_replaced: "shown",
  agent_data_cleared: "shown",
  battery_setting_opened: "shown",
  // Wrong PINs were tried. With the right one a child could disconnect the phone.
  parent_pin_locked: "shown",
  parent_pin_count_reset: "shown",
  // Without these three an SOS may not go out, or give only a rough place.
  battery_exemption_lost: "shown",
  tray_pipe_create_failed: "shown",
  precise_location_off: "shown",
  // The phone says it once and doesn't send it again after the pause.
  protection_stopped_repeatedly: "shown",

  device_admin_removed: "kept",

  // The silence check waits for the end of the pause.
  device_silent: "again",
  permission_missing: "again",
  setup_incomplete: "again",
  setup_incomplete_permissions: "again",
  // The server reads these permissions from every report and names a missing one itself.
  accessibility: "again",
  accessibility_off: "again",
  overlay_revoked: "again",
  usage_access_off: "again",
  notification_listener_off: "again",
  notifications_off: "again",
  content_filter_disconnected: "again",
  private_dns_bypass: "again",
  // The computer looks every hour.
  proxy_failed: "again",
  proxy_disabled: "again",

  setup_complete: "moot",
  accessibility_restored: "moot",
  location_restored: "moot",
  replaced: "moot",
  block_bypass: "moot",
  miui_launch_blocked: "moot",
  protection_screen_opened: "moot",
  lock_screen_missing: "moot",
  lock_page_disturbed: "moot",
  tray_offline_fallback: "moot",
  restriction_store_write_failed: "moot",

  location_disabled: "lost",
};

const whilePaused = (type: unknown) =>
  typeof type === "string" && Object.hasOwn(TAMPER_WHILE_PAUSED, type) ? TAMPER_WHILE_PAUSED[type] : undefined;

/** A device's own `tamper` notice that is taken during a pause. The others are dropped. */
export const takenWhilePaused = (type: unknown): boolean => ["shown", "kept"].includes(whilePaused(type) ?? "");

/** #2024: such an alert is kept, not shown, during a pause. Its own key leaves room for a real one afterwards. */
async function heldWhilePaused<T extends RaiseAlertInput>(input: T, db?: AlertStore): Promise<T> {
  if (input.heldDuringSetup || !HELD_WHILE_PAUSED.has(input.category) || whilePaused(input.metadata?.type) === "shown") return input;
  const service = await serviceOf({ familyId: input.familyId }, db);
  if (service?.state !== "paused") return input;
  return { ...input, heldDuringSetup: true, ...(input.dedupeKey ? { dedupeKey: `paused|${service.version}|${input.dedupeKey}` } : {}) };
}

/** A unique-constraint violation from Prisma (`P2002`), without importing the client's error class. */
function isUniqueViolation(e: unknown): boolean {
  return typeof e === "object" && e !== null && (e as { code?: string }).code === "P2002";
}

function findDuplicate(input: RaiseAlertInput & { dedupeKey: string }) {
  return prisma.alert.findFirst({
    where: {
      deviceId: input.deviceId ?? null,
      category: input.category,
      dedupeKey: input.dedupeKey,
    },
  });
}

/**
 * Issue #227: a repeat of an aggregate window key carries a higher count. Update the row in place
 * and publish the updated row (an open parent list refreshes); do **not** push — this is the same
 * alert, not a new page. A lower or equal count is a lost-response retry and is ignored, so an
 * out-of-order POST can never lower the visible count.
 */
async function applyAttemptCount(existing: Alert, input: RaiseAlertInput): Promise<Alert> {
  // No aggregate count -> the #225 rule: a duplicate key is a no-op, not an update.
  if (input.attemptCount == null) return existing;
  if (input.attemptCount <= (existing.attemptCount ?? 1)) return existing;
  // The `lt` condition makes the comparison atomic: two aggregate POSTs that race cannot let the
  // lower count overwrite the higher one.
  const { count } = await prisma.alert.updateMany({
    where: { id: existing.id, attemptCount: { lt: input.attemptCount } },
    data: {
      body: input.body,
      metadata: (input.metadata ?? existing.metadata ?? {}) as Prisma.InputJsonValue,
      attemptCount: input.attemptCount,
      lastActivityAt: new Date(),
      // Issue #227 D2 (Claude's review): a parent who acknowledged "2 attempts" and then sees no
      // badge never learns the child kept trying. A higher count marks the row unread again, so the
      // badge and the list show it; it still never pushes (ADR-0029).
      acknowledged: false,
    },
  });
  if (count === 0) return existing;
  const alert = await prisma.alert.findUnique({ where: { id: existing.id } });
  if (!alert) return existing;
  if (!alert.heldDuringSetup) {
    await publishFamilyEvent(input.familyId, { type: "alert", payload: alert, ts: new Date().toISOString() });
  }
  return alert;
}

/**
 * Raises an alert and says whether it was new. A duplicate key either returns the row that already
 * exists (#225) or applies a higher aggregate count to it (#227); neither pushes again — the parent
 * has already been paged for this alert. Only a higher count publishes, so an open parent list can
 * refresh.
 */
export async function raiseAlertOnce(
  raised: RaiseAlertInput,
): Promise<{ alert: Alert; deduplicated: boolean }> {
  const input = await heldWhilePaused(raised);
  const baseMetadata = metadataWithAlertBody(input);
  const metadata =
    input.category === "sos" && !input.heldDuringSetup ? initialSosMetadata(baseMetadata) : baseMetadata;
  const normalizedInput = { ...input, metadata };
  const dedupeKey = normalizedInput.dedupeKey ?? null;

  if (dedupeKey) {
    const existing = await findDuplicate({ ...normalizedInput, dedupeKey });
    if (existing) return { alert: await applyAttemptCount(existing, normalizedInput), deduplicated: true };
  }

  let alert;
  try {
    alert = await prisma.alert.create({
      data: {
        childId: normalizedInput.childId,
        familyId: normalizedInput.familyId,
        deviceId: normalizedInput.deviceId ?? undefined,
        severity: normalizedInput.severity,
        category: normalizedInput.category,
        title: normalizedInput.title,
        body: normalizedInput.body,
        metadata: (normalizedInput.metadata ?? {}) as Prisma.InputJsonValue,
        dedupeKey: dedupeKey ?? undefined,
        attemptCount: normalizedInput.attemptCount ?? 1,
        heldDuringSetup: normalizedInput.heldDuringSetup ?? false,
      },
    });
  } catch (e) {
    // Two workers can pass the check above together; the partial unique index settles it.
    if (!dedupeKey || !isUniqueViolation(e)) throw e;
    const existing = await findDuplicate({ ...normalizedInput, dedupeKey });
    if (existing) return { alert: await applyAttemptCount(existing, normalizedInput), deduplicated: true };
    throw e;
  }

  if (alert?.heldDuringSetup) return { alert, deduplicated: false };

  await publishFamilyEvent(normalizedInput.familyId, { type: "alert", payload: alert, ts: new Date().toISOString() });
  if (normalizedInput.skipPush) return { alert, deduplicated: false };

  let childName = normalizedInput.childName;
  if (!childName && normalizedInput.childId) {
    const child = await prisma.child.findUnique({ where: { id: normalizedInput.childId }, select: { displayName: true } });
    childName = child?.displayName;
  }
  const isSos = alert?.category === "sos";
  const bypassPrefs = isCriticalPrefsBypassAlert(alert);
  const notifyOpts =
    bypassPrefs || normalizedInput.excludeParentId
      ? {
          ...(bypassPrefs ? { bypassPrefs: true } : {}),
          ...(normalizedInput.excludeParentId ? { excludeParentId: normalizedInput.excludeParentId } : {}),
        }
      : undefined;
  // Fire-and-forget by contract: notifyParentsOfAlert & dispatchSosOutOfBandChannels never throw
  // and must not delay the agent's 201. Awaited here so tests can observe both deterministically.
  await notifyParentsOfAlert(normalizedInput.familyId, alert, childName, notifyOpts);
  if (isSos) {
    await dispatchSosOutOfBandChannels(normalizedInput.familyId, alert, childName);
  }
  return { alert, deduplicated: false };
}

/** The alert table on either the shared client or an interactive transaction's client. */
export type AlertStore = Pick<Prisma.TransactionClient, "alert" | "servicePause">;

export interface StoredAlert {
  alert: Alert;
  deduplicated: boolean;
  /** Publish and push for a new row. The caller runs it only after its transaction has committed. */
  dispatch: () => Promise<void>;
}

const NOTHING_TO_DISPATCH = async () => undefined;

/** Publish + push for a newly written row, with the same rules as raiseAlertOnce. */
export function newAlertDispatch(input: RaiseAlertInput, alert: Alert): () => Promise<void> {
  if (alert.heldDuringSetup) return NOTHING_TO_DISPATCH;
  return async () => {
    await publishFamilyEvent(input.familyId, { type: "alert", payload: alert, ts: new Date().toISOString() });
    if (input.skipPush) return;
    let childName = input.childName;
    if (!childName && input.childId) {
      const child = await prisma.child.findUnique({ where: { id: input.childId }, select: { displayName: true } });
      childName = child?.displayName;
    }
    const isSos = alert.category === "sos";
    const bypassPrefs = isCriticalPrefsBypassAlert(alert);
    const notifyOpts =
      bypassPrefs || input.excludeParentId
        ? {
            ...(bypassPrefs ? { bypassPrefs: true } : {}),
            ...(input.excludeParentId ? { excludeParentId: input.excludeParentId } : {}),
          }
        : undefined;
    const outcome = await notifyParentsOfAlert(input.familyId, alert, childName, notifyOpts);
    if (isSos) {
      await dispatchSosOutOfBandChannels(input.familyId, alert, childName);
    }
    if (outcome?.delivered > 0) await input.onPushed?.(alert);
  };
}

/**
 * osra-security#87: the durable half of raiseAlertOnce, on the client the caller passes (a transaction's
 * client when the write must commit or roll back with a lock). Side effects are returned, not run, so a
 * rolled-back write can never have published or paged. Idempotency is the dedupe key: a duplicate returns
 * the existing row with nothing to dispatch. A unique violation is rethrown (inside a Postgres transaction
 * it aborts the transaction); callers that hold the row lock never race on their own key. Aggregate counts
 * (#227) are not supported here.
 */
export async function storeAlertOnce(raised: RaiseAlertInput, db: AlertStore): Promise<StoredAlert> {
  const input = await heldWhilePaused(raised, db);
  if (input.attemptCount != null) throw new Error("storeAlertOnce does not apply aggregate counts");
  const baseMetadata = metadataWithAlertBody(input);
  const metadata =
    input.category === "sos" && !input.heldDuringSetup ? initialSosMetadata(baseMetadata) : baseMetadata;
  const normalizedInput = { ...input, metadata };
  const dedupeKey = normalizedInput.dedupeKey ?? null;
  if (dedupeKey) {
    const existing = await db.alert.findFirst({
      where: { deviceId: normalizedInput.deviceId ?? null, category: normalizedInput.category, dedupeKey },
    });
    if (existing) return { alert: existing, deduplicated: true, dispatch: NOTHING_TO_DISPATCH };
  }
  const alert = await db.alert.create({
    data: {
      childId: normalizedInput.childId,
      familyId: normalizedInput.familyId,
      deviceId: normalizedInput.deviceId ?? undefined,
      severity: normalizedInput.severity,
      category: normalizedInput.category,
      title: normalizedInput.title,
      body: normalizedInput.body,
      metadata: (normalizedInput.metadata ?? {}) as Prisma.InputJsonValue,
      dedupeKey: dedupeKey ?? undefined,
      attemptCount: 1,
      heldDuringSetup: normalizedInput.heldDuringSetup ?? false,
    },
  });
  return { alert, deduplicated: false, dispatch: newAlertDispatch(normalizedInput, alert) };
}

export { isUniqueViolation };

/** Backwards-compatible wrapper for producers that do not use a dedupe key. */
export async function raiseAlert(input: KeyedRaiseAlertInput) {
  return (await raiseAlertOnce(input)).alert;
}


const RING_BODY_KEYS: Record<string, AlertBodyKey> = {
  child_dismissed: "alertBodyRingChildDismissed",
  pin_stopped: "alertBodyRingPinStopped",
  parent_stopped: "alertBodyRingParentStopped",
  timed_out: "alertBodyRingTimedOut",
};

export function ringAlertFields(category: string, metadata: Record<string, unknown> | undefined,
                                dedupeKey: string | undefined): { bodyKey?: AlertBodyKey; params?: AlertBodyParams } {
  if (category !== "ring") return {};
  const state = typeof metadata?.state === "string" ? metadata.state : "";
  const ringId = typeof metadata?.ringId === "string" ? metadata.ringId.toLowerCase() : "";
  const bodyKey = RING_BODY_KEYS[state];
  if (!bodyKey || !ringId) return {};
  const params: AlertBodyParams = { ringId };
  const canonicalDedupe = dedupeKey?.toLowerCase();
  if (state === "child_dismissed") {
    const prefix = `ring:${ringId}:child_dismissed:`;
    const rawCount = canonicalDedupe?.startsWith(prefix) ? canonicalDedupe.slice(prefix.length) : "";
    if (!/^[1-9][0-9]{0,3}$/.test(rawCount)) return {};
    params.dismissalCount = Number(rawCount);
  } else if (canonicalDedupe !== `ring:${ringId}:${state}`) {
    return {};
  }
  if (state === "timed_out" && metadata?.afterRestart === true) params.afterRestart = true;
  return { bodyKey, params };
}

/**
 * #1066 B+E: the app label the Parent may show, or `""` when there is none worth showing.
 *
 * The Bureau's rule (`#1066`, 10 Dec) is that `{app}` is the app's **label** and the NoName sentence is used
 * when it is missing, *"never the package id"*. Neon's verification (`adcfca98`) found the reason this needs a
 * server-side guard as well as an agent one: `PackageManager.getApplicationLabel` returns the package id for an
 * APK with no `android:label`, and older agents fall back to it on any lookup error. So an `appName` equal to
 * the package id is treated as absent here, once, for every producer and every agent version.
 */
export function appLabelFromMetadata(metadata: Record<string, unknown> | undefined): string {
  const raw = metadata?.appName;
  const label = typeof raw === "string" ? raw.trim() : "";
  const packageId = typeof metadata?.packageId === "string" ? metadata.packageId.trim() : "";
  if (label === "" || label.toLowerCase() === packageId.toLowerCase()) return "";
  return label;
}

/**
 * The localized body the server owns for the two app alerts (#1066 parts A/B/E).
 *
 * The keys cannot come from the phone: `raiseAlert` strips a caller-supplied `bodyKey`/`bodyParams` on purpose
 * (Fable's n9), so an agent that set them would have them removed and the row would render the agent's English.
 * The server knows the label and the package id, which is exactly what the choice between the named and the
 * NoName sentence needs — so it makes it here, and the Parent only renders what it was given.
 */
export function appAlertBodyFields(
  category: string,
  metadata: Record<string, unknown> | undefined,
): { bodyKey?: AlertBodyKey; params?: AlertBodyParams } {
  if (category !== "app_first_used" && category !== "install_request") return {};
  const app = appLabelFromMetadata(metadata);
  if (category === "app_first_used") {
    return app === ""
      ? { bodyKey: "alertBodyAppFirstUsedNoName", params: {} }
      : { bodyKey: "alertBodyAppFirstUsed", params: { app } };
  }
  return app === ""
    ? { bodyKey: "alertBodyInstallNoName", params: {} }
    : { bodyKey: "alertBodyAppInstalled", params: { app } };
}
