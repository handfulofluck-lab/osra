import type { GrantKey } from "@familyshield/shared-types";
import { CapabilitiesSchema, type Capabilities } from "./capabilities.js";

export const SETUP_WINDOW_MS = 30 * 60_000;

export const ANDROID_REQUIRED_GRANTS = [
  "accessibility",
  "usage_access",
  "overlay",
  "device_admin",
  "web_filter",
  "location",
  "private_dns",
  "battery",
] as const satisfies readonly GrantKey[];

/**
 * osra-security#82 (26 Nov): the Full build asks for notification access as a required grant (#1208), so the
 * server waits for it too, or the phone and the server disagree about when protection starts. Play has no
 * notification listener at all and keeps its eight. The flavour comes from the capabilities contract.
 * A pairing that already completed keeps its completion: nothing here re-opens it (completion is only ever
 * set, never cleared, by a report).
 */
export const ANDROID_FULL_REQUIRED_GRANTS = [
  ...ANDROID_REQUIRED_GRANTS,
  "notification_listener",
] as const satisfies readonly GrantKey[];

/**
 * `notifications` (OSRA's own notice can be shown) is required only of a phone that reports it. Child builds from
 * before the key never send it, and they must still be able to finish setup.
 *
 * `battery` is required on every Android phone (ADR-0098), except on one that reports `not_applicable`: its settings
 * have no such switch.
 */
export function requiredGrantsFor(capabilities: Pick<Capabilities, "client" | "grants">): readonly GrantKey[] {
  const base: readonly GrantKey[] =
    capabilities.client.flavour === "full" ? ANDROID_FULL_REQUIRED_GRANTS : ANDROID_REQUIRED_GRANTS;
  const required = capabilities.grants.battery === "not_applicable" ? base.filter((grant) => grant !== "battery") : base;
  return capabilities.grants.notifications === undefined ? required : [...required, "notifications"];
}

const TAMPER_GRANT: Readonly<Record<string, GrantKey>> = {
  accessibility_off: "accessibility",
  accessibility: "accessibility",
  device_admin_removed: "device_admin",
  content_filter_disconnected: "web_filter",
  overlay_revoked: "overlay",
  usage_access_off: "usage_access",
  notification_listener_off: "notification_listener",
  notifications_off: "notifications",
  location_disabled: "location",
};

/**
 * #2299: the required permission an alert of this type says went off, as the phone's reports name it. Null when the
 * two are not the same thing: `location_disabled` is the phone's Location switch, while the `location` permission can
 * still be there.
 */
export function permissionTurnedOff(category: string, type: unknown): GrantKey | null {
  if (category !== "tamper" || typeof type !== "string" || type === "location_disabled") return null;
  if (type === "private_dns_bypass") return "private_dns";
  return Object.hasOwn(TAMPER_GRANT, type) ? TAMPER_GRANT[type]! : null;
}

export interface SetupDevice {
  pairedAt: Date | null;
  setupCompletedAt: Date | null;
  capabilities: unknown;
  platform?: string;
  /** #1419: set by the authenticated protection-removed route; suppresses the incomplete alert until re-pair or admin restore. */
  protectionRemovedAt?: Date | null;
}

function parsedCapabilities(raw: unknown): Capabilities | null {
  const parsed = CapabilitiesSchema.safeParse(raw);
  return parsed.success ? parsed.data : null;
}

export function requiredMissingGrants(raw: unknown): GrantKey[] | null {
  const capabilities = parsedCapabilities(raw);
  if (!capabilities || capabilities.client.app !== "child-android") return null;
  return requiredGrantsFor(capabilities).filter((grant) => capabilities.grants[grant] !== "granted");
}

/**
 * True when device admin is all that is missing and the phone says a parent went on without it. The phone may say so
 * only when Android itself refused to turn it on and it was never on in this pairing. Nothing else can be left out.
 */
export function onlySkippedAdminMissing(raw: unknown): boolean {
  const missing = requiredMissingGrants(raw);
  return reportsSkippedAdmin(raw) && missing?.length === 1 && missing[0] === "device_admin";
}

/** The phone says so, and device admin really is off in the same report. */
export function reportsSkippedAdmin(raw: unknown): boolean {
  const capabilities = parsedCapabilities(raw);
  return capabilities?.deviceAdminSkipped === true && capabilities.grants.device_admin === "missing";
}

export function reportedMissingAndroidGrants(raw: unknown): GrantKey[] {
  const capabilities = parsedCapabilities(raw);
  if (!capabilities || capabilities.client.app !== "child-android") return [];
  return requiredGrantsFor(capabilities).filter((grant) => capabilities.grants[grant] === "missing");
}

/** The grants the phone says it has. A grant it could not read is in neither this list nor the missing one. */
export function grantedAndroidGrants(raw: unknown): GrantKey[] {
  const capabilities = parsedCapabilities(raw);
  if (!capabilities || capabilities.client.app !== "child-android") return [];
  return requiredGrantsFor(capabilities).filter((grant) => capabilities.grants[grant] === "granted");
}

export function shouldHoldTamperDuringSetup(
  device: SetupDevice,
  category: string,
  type: string | null,
  now: Date,
): boolean {
  if (category !== "tamper" || !type || device.setupCompletedAt || !device.pairedAt) return false;
  if (now.getTime() - device.pairedAt.getTime() >= SETUP_WINDOW_MS) return false;
  const grant = TAMPER_GRANT[type];
  if (!grant) return false;
  const capabilities = parsedCapabilities(device.capabilities);
  return capabilities?.client.app === "child-android" && capabilities.grants[grant] === "missing";
}

/**
 * #1647: protectionRemovedReason recorded when the child phone clears its own pairing via parent PIN
 * (Re-pair). Unlike `parent_pin` (Device Admin removed for uninstall), Device Admin remains granted
 * on Android during Re-pair, so an in-flight `adminGranted` telemetry upload must not clear this
 * disconnect marker during the handoff window. After `UNPAIRED_BY_PARENT_PIN_STICKY_MS` (60 s — well
 * above the child's 3.5 s pre-clear POST timeout), an authenticated `adminGranted` telemetry upload
 * proves the pairing was never cleared (e.g., Activity destroyed before `clearPairing()`) and allows
 * `#1419` recovery so the phone never stays permanently stuck offline.
 */
export const PROTECTION_REMOVED_REASON_UNPAIRED_BY_PARENT_PIN = "unpaired_by_parent_pin";
export const UNPAIRED_BY_PARENT_PIN_STICKY_MS = 60_000;

/**
 * #1419 / #1647: the parent's device list must not call a phone "online" while its protection was
 * removed with the PIN and Device Admin is still gone — or during the bounded 60 s handoff window
 * after an explicit parent-PIN disconnect (`unpaired_by_parent_pin`), even if an in-flight telemetry
 * report still sees Device Admin granted. One pure rule, shared with the telemetry writer.
 */
export function protectionOffAt(
  protectionRemovedAt: Date | null | undefined,
  adminGranted: boolean,
  protectionRemovedReason?: string | null,
  now: Date = new Date(),
): boolean {
  if (protectionRemovedAt == null) return false;
  if (
    protectionRemovedReason === PROTECTION_REMOVED_REASON_UNPAIRED_BY_PARENT_PIN &&
    now.getTime() - protectionRemovedAt.getTime() < UNPAIRED_BY_PARENT_PIN_STICKY_MS
  ) {
    return true;
  }
  return !adminGranted;
}

/**
 * #1419: an authorised PIN removal explains exactly one missing required grant — Device Admin. Every other
 * missing grant is still the phone's own problem, so only `device_admin` is excused.
 */
export function withoutParentRemovedAdmin(
  missing: string[],
  protectionRemovedAt: Date | null | undefined,
): string[] {
  return protectionRemovedAt ? missing.filter((grant) => grant !== "device_admin") : missing;
}

/**
 * ADR-0098: after setup, a lost battery setting has its own notice on the phone and its own alert
 * (`battery_exemption_lost`), so the "A permission is missing" notice leaves it out.
 */
export function withoutOwnAlert(missing: GrantKey[]): GrantKey[] {
  return missing.filter((grant) => grant !== "battery");
}

export function setupIncompleteDue(device: SetupDevice, now: Date): boolean {
  if (device.setupCompletedAt || !device.pairedAt) return false;
  // #1419: a PIN-authorised removal leaves the required grants missing on purpose. Any record on this row
  // suppresses the reminder; re-pairing does not need a `pairedAt` comparison because a phone that unpairs
  // and pairs again gets a NEW Device row (unpair deletes the old one), and telemetry reporting Device Admin
  // granted again clears the record. Both ends are covered without trusting the phone's clock.
  if (device.protectionRemovedAt) return false;
  if (now.getTime() - device.pairedAt.getTime() < SETUP_WINDOW_MS) return false;
  const capabilities = parsedCapabilities(device.capabilities);
  return capabilities?.client.app === "child-android" || (!capabilities && device.platform === "android");
}

function episode(pairedAt: Date): string {
  return pairedAt.toISOString();
}

export function completionDedupeKey(deviceId: string, pairedAt: Date): string {
  return `setup_complete|${deviceId}|${episode(pairedAt)}`;
}

/** One notice per pairing that the setup ended without device admin. */
export function adminSkippedDedupeKey(deviceId: string, pairedAt: Date): string {
  return `device_admin_skipped|${deviceId}|${episode(pairedAt)}`;
}

/**
 * #1208: ONE key per pairing, shared by the phone's immediate setup notice and the server's 30-minute
 * reminder, so the two upsert a single parent row instead of paging twice. A device row is one pairing.
 */
export function incompleteDedupeKey(deviceId: string): string {
  return `setup_incomplete:${deviceId}`;
}

/**
 * The key the server reminder used before #1208 (one per setup episode). A pairing that was already
 * reminded under it keeps that row as its one notice after the upgrade: nothing re-pages it (Codex, #1230).
 */
export function legacyIncompleteDedupeKey(deviceId: string, pairedAt: Date): string {
  return `setup_incomplete|${deviceId}|${episode(pairedAt)}`;
}

/** Both keys a pairing's one setup notice may live under, the shared one first. */
export function setupNoticeKeys(deviceId: string, pairedAt: Date | null | undefined): string[] {
  return pairedAt
    ? [incompleteDedupeKey(deviceId), legacyIncompleteDedupeKey(deviceId, pairedAt)]
    : [incompleteDedupeKey(deviceId)];
}
