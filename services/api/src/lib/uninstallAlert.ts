import { createHash } from "node:crypto";
import { raiseAlertOnce, storeAlertOnce, type AlertStore, type KeyedRaiseAlertInput } from "./alerts.js";

/**
 * #1305 Item 23 (Batch B4): critical tamper alert raised when OSRA can no longer reach a child's
 * device via push (`UNREGISTERED` / APNs `410`) or after device-admin removal followed by silence.
 *
 * Copy names the observed state honestly (Codex 7315246535): push token unregistration or silence
 * after admin removal can result from uninstall, app data clear/reset, token expiry, or protection
 * removal, so the copy does not claim an unproven definitive uninstall while still warning every
 * parent promptly (bypassing routine `DigestPrefs.pushEnabled === false` mute, never held during
 * setup, carrying `metadata.type = "app_uninstalled"` and `bodyKey = "alertBodyAppUninstalled"`).
 */
export const UNINSTALL_ALERT_TYPE = "app_uninstalled" as const;

export type UninstallDetectionSignal =
  | "push_unregistered"
  | "admin_removed_then_silent"
  | "agent_reported";

/** Short opaque SHA-256 prefix of a push token so dedupe keys never persist or log raw tokens. */
export function tokenFingerprint(token: string): string {
  return createHash("sha256").update(token).digest("hex").slice(0, 16);
}

export function uninstallDedupeKey(deviceId: string, discriminator: string): string {
  return `${UNINSTALL_ALERT_TYPE}:${deviceId}:${discriminator}`;
}

export function isAppUninstalledAlert(
  alert: { category?: string | null; metadata?: unknown } | null | undefined,
): boolean {
  if (!alert || alert.category !== "tamper") return false;
  const meta = alert.metadata;
  if (typeof meta !== "object" || meta === null || Array.isArray(meta)) return false;
  return (meta as Record<string, unknown>).type === UNINSTALL_ALERT_TYPE;
}

export interface RaiseUninstallAlertInput {
  deviceId: string;
  childId: string;
  familyId: string;
  childName: string;
  model: string;
  signal: UninstallDetectionSignal;
  discriminator: string;
}

export function buildAppUninstalledAlertInput(input: RaiseUninstallAlertInput): KeyedRaiseAlertInput {
  const childName = input.childName.trim() || "your child";
  const model = input.model.trim() || "device";
  return {
    childId: input.childId,
    familyId: input.familyId,
    deviceId: input.deviceId,
    severity: "critical",
    category: "tamper",
    title: "OSRA can no longer reach device",
    body: `OSRA can no longer reach ${childName}'s ${model}. Protection may have been removed, or the app may have been reset or uninstalled. Check the device.`,
    bodyKey: "alertBodyAppUninstalled",
    params: { childName, model },
    metadata: {
      type: UNINSTALL_ALERT_TYPE,
      signal: input.signal,
      model,
    },
    childName,
    dedupeKey: uninstallDedupeKey(input.deviceId, input.discriminator),
    heldDuringSetup: false,
  };
}

/**
 * Atomic transactional write path for callers (such as `notifyDeviceWake`) that must clear a push
 * token and record the critical alert together so a transient insert failure rolls back the token
 * clear and retains a durable retry path (Codex 7315246535).
 */
export async function storeAppUninstalledAlert(input: RaiseUninstallAlertInput, db: AlertStore) {
  return storeAlertOnce(buildAppUninstalledAlertInput(input), db);
}

export async function raiseAppUninstalledAlert(input: RaiseUninstallAlertInput) {
  return raiseAlertOnce(buildAppUninstalledAlertInput(input));
}
