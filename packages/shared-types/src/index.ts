export type UUID = string;
export type ISODate = string;

export enum Platform {
  ANDROID = "android", IOS = "ios", WINDOWS = "windows",
  MACOS = "macos", CHROMEBOOK = "chromebook",
}

export enum DeviceStatus {
  ONLINE = "online", OFFLINE = "offline", LOCKED = "locked", SOS = "sos",
}

export interface Family { id: UUID; name: string; region: "US"|"EU"|"UK"|"OTHER"; createdAt: ISODate; }
export interface Parent { id: UUID; familyId: UUID; email: string; displayName: string;
  role: "owner"|"co-parent"|"guardian"; mfaEnabled: boolean; }
export interface Child { id: UUID; familyId: UUID; displayName: string;
  /** #1372: `YYYY-MM-DD` when sent, an ISO instant at UTC midnight when read. Parents only. Null: not entered yet. */
  birthDate?: ISODate | null;
  /** The year of `birthDate`, for older apps. */
  birthYear: number;
  avatarUrl?: string; consentRecordId: UUID; }
export interface Device { id: UUID; childId: UUID; platform: Platform; model: string;
  osVersion: string; status: DeviceStatus; batteryPct: number; lastSeen: ISODate; pushToken?: string;
  /** Issue #867: the boot instant the agent last reported; present once a current agent has checked in. */
  lastBootAt?: ISODate;
  /** ADR-0047: server-set when authenticated telemetry completes required Android setup grants. */
  setupCompletedAt?: ISODate; }
export interface RuleSet { id: UUID; childId: UUID; screenTime: ScreenTimeRule;
  webFilter: WebFilterRule; appRules: AppRule[]; routines: Routine[]; updatedAt: ISODate;
  /** F7: device view only. Family adults' display names (owner first, max 4); empty = "your parents". */
  adultNames?: string[];
  /** #2024: device view only. "running" always counts; "paused" only with a version above the last answer that counted, else drop the answer whole: its rules are empty. */
  service?: "running" | "paused"; serviceVersion?: number;
  /** ADR-0037 PR B3: iPhone app groups the parent blocks, by the id the phone reported. */
  appGroupRules?: AppGroupRule[]; }
/** ADR-0037 PR B3: a rule on an iPhone app group (`DeviceSetup.groups`). Only `block` for now; limits are PR C. */
export interface AppGroupRule { groupId: UUID; action: "block"; }
export interface ScreenTimeRule { dailyLimitMinutes: number; weekendLimitMinutes: number;
  bedtimeStart: string; bedtimeEnd: string;
  /** #1172: Bedtime applies only when true. Missing means on (rules saved before the switch existed). */
  bedtimeEnabled?: boolean;
  /** #1172: School-hours blocking applies only when true; the days still split the daily limits. Missing means on. */
  schoolHoursEnabled?: boolean;
  /** #1627: school hours also block an iPhone, only when true. Missing means the parent has not said yes. */
  schoolHoursOnIphone?: boolean;
  schoolHours: { start: string; end: string; days: number[] }; }
export interface WebFilterRule { blockedCategories: string[]; allowedDomains: string[];
  blockedDomains: string[]; safeSearchEnforced: boolean; }
export interface AppRule { packageId: string; appName: string;
  action: "allow"|"block"|"time_limit"; dailyLimitMinutes?: number; }
export interface Routine { id: UUID; name: string; startTime: string; endTime: string;
  days: number[]; blockedApps: string[]; allowedApps: string[];
  /** #1627: on an iPhone, true blocks all apps and websites, false nothing. Missing: the parent was not asked yet. */
  blocksIphone?: boolean; }
export interface LocationPing { deviceId: UUID; lat: number; lng: number;
  accuracyM: number; timestamp: ISODate; }
export interface Geofence { id: UUID; childId: UUID; label: string; lat: number; lng: number;
  radiusM: number; notifyOnEnter: boolean; notifyOnExit: boolean; }
/**
 * The key names a sentence the PARENT APP owns, and the params fill its placeholders. An alert
 * always carries the English `body` as a fallback for an app that does not know the key yet.
 */
export const ALERT_BODY_KEYS = [
  "alertBodyDeviceRestarted",
  "alertBodyDeviceSilent",
  "alertBodyGeofenceEnter",
  "alertBodyGeofenceExit",
  "alertBodySearchFlagged",
  "alertBodySocialConcern",
  "alertBodyYouTubeFlagged",
  "alertBodySetupCompleted",
  "alertBodySetupIncomplete",
  "alertBodyDataCleared",
  "alertBodyAppUninstalled",
  // #628: a computer could not put up the lock screen for a Lock or a bedtime.
  "alertBodyLockScreenMissing",
  // The same when it arrives late: with the time, or without one that is certain.
  "alertBodyLockScreenMissingAt",
  "alertBodyLockScreenWasMissing",
  "alertBodyProtectionRemovedForUninstall",
  // #1372: the owner confirmed a date of birth that ends OSRA for a child.
  "alertBodyProtectionEnded",
  // #1372: the family's time zone ends OSRA for a child.
  "alertBodyTimeZoneEnded",
  // A parent withdrew the consent for a child.
  "alertBodyConsentWithdrawn",
  "alertBodyConsentWithdrawnNoName",
  // The server filled the zone and nobody has confirmed it. The app shows the owner the question instead.
  "alertBodyTimeZoneCheck",
  // The owner put the zone right, and protection started again without a new pairing.
  "alertBodyProtectionOnAgain",
  // Once per family after a restore from a backup: what to look at. The app adds a button to the settings.
  "alertBodyAfterRestoreCheckSettings",
  "alertBodyUnpairedByParentPin",
  "alertBodyParentPinSet",
  "alertBodyUnlockedByParentPin",
  "alertBodyChildDeleted",
  "alertBodyRingChildDismissed",
  "alertBodyRingPinStopped",
  "alertBodyRingParentStopped",
  "alertBodyRingTimedOut",
  "alertBodyWebThreat",
  "alertBodySuggestiveSite",
  "alertBodyAppBlocked",
  "alertBodyScreenTimeExceeded",
  "alertBodyGeofenceGeneric",
  "alertBodySos",
  "alertBodyAiConcern",
  "alertBodyCyberbullying",
  "alertBodySelfHarm",
  "alertBodyGrooming",
  "alertBodyTamper",
  "alertBodyAgentUpdated",
  "alertBodyLocationDisabled",
  "alertBodyLocationRestored",
  "alertBodyDeviceReplaced",
  "alertBodyVpnDetected",
  "alertBodyAccessibilityRestored",
  "alertBodyBatteryExemptionLost",
  // ADR-0098: the parent PIN opened OSRA's battery setting on a phone where Android greyed it out.
  "alertBodyBatterySettingOpened",
  "alertBodyNotificationsOff",
  "alertBodyPreciseLocationOff",
  "alertBodyPermissionMissing",
  "alertBodyPhoneBlockedScreen",
  "alertBodyComputerPartNotStarted",
  "alertBodyComputerLocked",
  "alertBodyRestrictionNotSaved",
  "alertBodyComputerZone",
  "alertBodyPinPaused",
  "alertBodyUnknownContact",
  "alertBodyRingGeneric",
  "alertBodyGeneric",
  // #1066 B+E: the two app alerts. The server picks the named or the NoName line from the label it has,
  // so the Parent only needs to render the key it was given.
  "alertBodyAppFirstUsed",
  "alertBodyAppFirstUsedNoName",
  "alertBodyAppInstalled",
  "alertBodyInstallNoName",
  "alertBodyUpdateDeclined",
  "alertBodyUpdateOverdue",
  "alertBodyUpdateBlocked",
  // #1811: alert-only helpline visit (stays open, never blocked).
  "alertBodyHelplineVisit",
  "alertBodyHelplineVisitNoName",
  // #1108: a parent sent a new PIN to a child's phone, or was refused because their own account just changed.
  "alertBodyDevicePinReset",
  "alertBodyDevicePinResetRefused",
] as const;
export type AlertBodyKey = typeof ALERT_BODY_KEYS[number];
export type AlertBodyParams = Record<string, string | number | boolean>;

export interface Alert { id: UUID; childId: UUID; deviceId?: UUID;
  severity: "info"|"warning"|"critical";
  category: "web_threat"|"suggestive_site"|"app_blocked"|"screen_time_exceeded"|"geofence"|"sos"|
            "ai_concern"|"cyberbullying"|"self_harm"|"grooming"|"device_restarted";
  title: string; body: string; metadata: Record<string, unknown>;
  createdAt: ISODate; acknowledged: boolean; }
export interface ConsentRecord { id: UUID; childId: UUID; parentId: UUID;
  method: "sms_plus"|"kba"|"face_match"|"credit_card"|"checkbox_attestation"; jurisdiction: string;
  grantedAt: ISODate; expiresAt?: ISODate; revokedAt?: ISODate; thirdPartySharing: boolean;
  /** The age group on the day of consent. Null on records made before it was recorded. */
  ageGroup?: "under_13"|"13_to_17"|null; }

export * from "./world-class.js";

export * from "./capabilities.js";
