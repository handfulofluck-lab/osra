import { createHash } from "node:crypto";
import { raiseAlertOnce } from "./alerts.js";

/**
 * #1305 Item 23 (Batch B3): explicit alert stating that OSRA was uninstalled from a child's device.
 *
 * Distinct from the 30-minute `device_silent` guess: carries `metadata.type = "app_uninstalled"`,
 * `bodyKey = "alertBodyAppUninstalled"` (`{ childName, model }`), is never held during setup, and
 * bypasses routine `DigestPrefs.pushEnabled === false` mute so every eligible parent in the family
 * is paged as soon as the uninstall is detected.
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

export async function raiseAppUninstalledAlert(input: RaiseUninstallAlertInput) {
  const childName = input.childName.trim() || "your child";
  const model = input.model.trim() || "device";
  return raiseAlertOnce({
    childId: input.childId,
    familyId: input.familyId,
    deviceId: input.deviceId,
    severity: "critical",
    category: "tamper",
    title: "OSRA was uninstalled",
    body: `OSRA was uninstalled from ${childName}'s ${model}.`,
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
  });
}
