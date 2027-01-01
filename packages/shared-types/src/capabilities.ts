/**
 * ADR-0034 decision 1 (with the 2026-10-26 amendment): the one capability vocabulary a device reports
 * and the server stores.
 *
 * **Computed on the device, never derived on the server.** The agent is the only thing that knows whether
 * the lock screen can show on *this* phone — three paths can do it and the right one depends on grants, on
 * whether the service is bound, and on the OEM. The server repeats the agent's verdict, and decides only
 * one thing itself: which features a **build** cannot do at all (`not_supported`), from a static table in
 * `services/api/src/lib/capabilityTable.ts` (A1). A device that reports `not_supported` outside its table
 * row is shown as `unavailable`.
 */

/** The clients that report. Order is the ADR's; it is not a priority. */
export const CAPABILITY_APPS = ["child-android", "child-ios", "agent-desktop", "agent-macos"] as const;
export type CapabilityApp = (typeof CAPABILITY_APPS)[number];

/**
 * Build flavours. Android has two artefacts (ADR-0016 §4); iOS has three environments, which A7 will read
 * to pick an APNs host later; a desktop build is its own thing.
 */
export const CAPABILITY_FLAVOURS = ["play", "full", "dev", "testflight", "appstore"] as const;
export type CapabilityFlavour = (typeof CAPABILITY_FLAVOURS)[number];

/**
 * The grants a platform asks for, one entry per key the platform actually has.
 *
 * Android's are the wire names of `OnboardingPolicy.Grant`, plus `full_screen_intent` where #368 adds it;
 * iOS's three are A6's (`family_controls`, `location`, `background_refresh`). `USB debugging off` is a
 * grant on the same list and belongs here for the same reason: the parent's setup screen lists it.
 */
export const GRANT_KEYS = [
  "accessibility",
  "usage_access",
  "overlay",
  "device_admin",
  "web_filter",
  "location",
  "private_dns",
  "battery",
  "usb_debugging",
  "notification_listener",
  "full_screen_intent",
  "miui_popup",
  "family_controls",
  "background_refresh",
  "install_updates",
  // Android child: OSRA's own notices can be shown. Not `notification_listener`, which reads other apps' notifications.
  "notifications",
] as const;
export type GrantKey = (typeof GRANT_KEYS)[number];

/** One grant's state. `not_applicable` is for a key the platform has but this build never asks for. */
export const GRANT_STATES = ["granted", "missing", "confirmed_unverified", "not_applicable"] as const;
export type GrantState = (typeof GRANT_STATES)[number];

/**
 * The fixed feature list, in the ADR's order, plus the one key the 2026-11-13 amendment appends for the
 * computer clients: `child_account_admin` (ADR-0041 D5.5).
 *
 * `degraded` means the feature works by a weaker path the agent's own policy still acknowledges as
 * applied — not "it might work". `unavailable` means it cannot work on this phone as things stand, and is
 * a fault. `not_supported` means the build cannot do it at all, and is the server's word (A1), not the
 * device's.
 *
 * `child_account_admin` is the one key a phone never sends. `ready` means the child's own Windows or Mac
 * account is a standard user; `degraded` means it is an administrator, so protection is weak on that
 * computer and the parent app warns; `unavailable` and `not_supported` are for a computer that cannot
 * report the fact. An absent key means "not reported", which is every Android and iOS device — and that
 * absent case is why this is an enum state and not a boolean, which could not tell "not reported" from
 * "reported and fine". Only `agent-desktop` and `agent-macos` may carry it; `parseCapabilities` refuses it
 * from any other app.
 *
 * `reset_pin` (#1108) says the agent can take a new parent PIN from the parent app. It is the one feature a
 * command needs a **positive, fresh** answer for (`resetPinRefusal`): absent is never read as "try it". An
 * Android claim leaves it out, so a first pairing still works against an API that does not know the key.
 */
export const FEATURE_KEYS = [
  "lock_screen",
  "pause_screen",
  "app_blocking",
  "screen_time",
  "web_filter",
  "pause_internet",
  "location",
  "uninstall_guard",
  "notification_scan",
  "call_sms_log",
  "child_account_admin",
  "reset_pin",
] as const;
export type FeatureKey = (typeof FEATURE_KEYS)[number];

export const FEATURE_STATES = ["ready", "degraded", "unavailable", "not_supported"] as const;
export type FeatureState = (typeof FEATURE_STATES)[number];

/** The client block: which build is reporting, in the one shape the version gate reads. */
export interface CapabilityClient {
  app: CapabilityApp;
  /** Semver of the build, e.g. `0.2.0`. */
  version: string;
  /** The integer that orders releases (`versionCode` on Android). */
  build: number;
  flavour: CapabilityFlavour;
}

/**
 * osra-security#6 item 2: the kinds of "other space" a phone can hold besides the child's own user.
 *
 * `clone` is Android's `android.os.usertype.profile.CLONE` (Samsung Dual Messenger, user 95 on the Flip4),
 * `work` is `android.os.usertype.profile.MANAGED`. `secure_folder` is reserved: no capture has shown a
 * set-up Secure Folder's user type yet, so nothing maps to it, and a Knox user is reported as `other`.
 * `other` is any profile whose type the agent cannot name — including every profile below API 35, where a
 * normal app cannot read the type at all.
 */
export const PROFILE_KINDS = ["work", "clone", "secure_folder", "other"] as const;
export type ProfileKind = (typeof PROFILE_KINDS)[number];

/** The most other profiles a report may claim. Android caps users per device well below this. */
export const PROFILES_MAX_OTHERS = 8;

/**
 * Other users and profiles on the phone: **counts and kinds only** — never user ids, names or app lists.
 *
 * `kinds` is a set (no duplicates, at most `others` entries), and is never empty while `others > 0`: a
 * profile whose type is unknown is `other`, so the parent's Phone setup row cannot read as clean.
 */
export interface DeviceProfiles {
  others: number;
  kinds: ProfileKind[];
}

/**
 * ADR-0037 (5.5 PR B): the iPhone's app groups, as the parent may see them. A group is made on the child phone with
 * Apple's picker behind the parent PIN; its apps are opaque tokens that never leave the phone, so the server learns a
 * phone-made id, the label the parent typed, and **counts only**: never app names, bundle ids or tokens.
 */
export const APP_GROUPS_MAX = 20;
export const APP_GROUP_LABEL_MAX = 40;
/** A count no real selection reaches; it bounds a hostile report. */
export const APP_GROUP_COUNT_MAX = 10000;
/** Groups have their own byte cap, outside the report's 4 KB: 20 groups with Arabic labels can pass 4 KB alone. */
export const APP_GROUPS_MAX_BYTES = 8192;

export interface AppGroupReport {
  /** A random UUID made on the phone. */
  id: string;
  /** What the parent typed, cleaned on the phone and again on the server; never logged. */
  label: string;
  apps: number;
  categories: number;
  sites: number;
}

/** Apple's limit for each of the two site lists of the iPhone's web filter. */
export const IPHONE_WEB_FILTER_MAX_SITES = 50;

/**
 * #2288: what this iPhone's web filter can do. It is there only when OSRA Kids uses Apple's own adult filter for the
 * `pornography` category and Screen Time is allowed; no other category is blocked on an iPhone. The parent app reads
 * this and never guesses from the platform. It says what the build can do, not that a site was seen blocked.
 */
export interface IphoneWebFilterReport {
  adultFilter: true;
  /** How many of the parent's blocked sites the phone applies, from the start of the list. */
  maxBlockedSites: number;
  /** The same for the allowed sites. Smaller, because the helplines that stay open share Apple's limit with them. */
  maxAllowedSites: number;
}

/** #1627: how many single apps a parent can keep open on an iPhone during a Lock, bedtime, the daily limit, school hours and routines. */
export const ALWAYS_OPEN_APPS_MAX = 20;

/** #1627: that choice as the iPhone reports it. The apps are opaque tokens that never leave the phone, so it is a count. */
export interface AlwaysOpenReport {
  apps: number;
  /** A random UUID the phone makes with every saved choice, so the server sees a change that keeps the count. */
  revision: string;
}

/** ADR-0034 decision 1: the whole report. */
export interface DeviceCapabilitiesV1 {
  client: CapabilityClient;
  grants: Partial<Record<GrantKey, GrantState>>;
  features: Partial<Record<FeatureKey, FeatureState>>;
  /**
   * osra-security#6 item 2, optional on the wire: a report without it leaves the stored value alone, the
   * same rule decision 2 sets for the whole report, so an agent that cannot read profiles never erases what
   * one that could said.
   */
  profiles?: DeviceProfiles;
  /** ADR-0037, `child-ios` only and optional: a report without it keeps the stored groups. */
  groups?: AppGroupReport[];
  /** #2288, `child-ios` only. Not carried over: a report without it says that this phone can't do it (any more). */
  webFilter?: IphoneWebFilterReport;
  /** #1627, `child-ios` only and optional: a report without it keeps the stored one. */
  alwaysOpen?: AlwaysOpenReport;
  /**
   * #2100, `child-ios` only: whether "Precise Location" is on for OSRA Kids. Sent only while location is allowed.
   * Not a grant: a family may choose the rough location on purpose, so it must not stand on the "what to fix" list.
   * Not carried over: a report without it says nothing about it.
   */
  preciseLocation?: boolean;
  /**
   * ADR-0039 D1, `child-android` only: whether another OSRA Kids edition is installed on the same phone.
   * Not carried over: a report without it (older build or read failure) says nothing about it.
   */
  duplicateAgent?: boolean;
  /** Windows: the interactive tray supplied this report; it is not a service attestation. */
  source?: "tray";
  /**
   * Windows only: whether a parent has chosen the child's Windows account on this computer. Yes or no, never the
   * account's name or its Windows ID. An older build omits it, and the parent then sees nothing new.
   */
  childAccountNamed?: boolean;
  /** ADR-0039: a verified manifest expired or was superseded. Full Android only. */
  updateStatus?: "update_stale";
  /** #1646: verified Child Full update waiting for install on the child's phone. Full Android only. */
  pendingUpdate?: PendingUpdateReport;
  /** ADR-0060 (#1683): the self-updater's last check. Full Android, the Mac (#628) and Windows (#626). */
  update?: SelfUpdateReport;
}

/** ADR-0057 channel names as the phone used them: `production`, or staging's `stable` / `test`. */
export const UPDATE_CHANNELS = ["production", "stable", "test"] as const;
export type UpdateChannel = (typeof UPDATE_CHANNELS)[number];

/**
 * ADR-0060 (#1683): the outcome of the self-updater's last check, one meaning each (agreed with K31-Mac on #1683):
 * `up_to_date` (verified manifest, nothing newer), `downloaded` (APK staged, verified, installer session committed,
 * not yet installed), `prompted` (the system install prompt was shown), `installed` (sent after the update, from the
 * new build), `failed` (with a `failureCode`), `waiting_for_restart` (Windows only, #626 follow-up 3: msiexec answered
 * 3010, so the update waits for a restart of Windows; `build` is the build it waits for and is required).
 */
export const UPDATE_RESULTS = ["up_to_date", "downloaded", "prompted", "installed", "failed", "waiting_for_restart"] as const;
export type UpdateResult = (typeof UPDATE_RESULTS)[number];

/** `UpdateRefusal` names lower-cased, plus the download/install failures. Anything else is sent and stored as `other`. */
export const UPDATE_FAILURE_CODES = [
  "bad_signature",
  "bad_manifest",
  "stale_manifest",
  "wrong_package",
  "wrong_signer",
  "version_mismatch",
  "bad_url",
  "bad_hash",
  "unsupported_sdk",
  "network",
  "download",
  "storage",
  "install_session",
  "install_denied",
  // The Mac's own (#628, ADR-0041's amendment of 2026-12-25), also used by Windows (#626).
  "expired_manifest",
  "wrong_platform",
  "no_team",
  "not_notarised",
  "gatekeeper_off",
  "wrong_contents",
  "installer_failed",
  // Windows below the installer's own limit (#2287, #626): asked again at every check, uses no try. The only code
  // a parent is told about.
  "windows_too_old",
  "not_started",
  "interrupted",
  "other",
] as const;
export type UpdateFailureCode = (typeof UPDATE_FAILURE_CODES)[number];

export interface SelfUpdateReport {
  channel: UpdateChannel;
  /** ISO-8601; a value more than 10 minutes ahead of the server is stored as the server's time. */
  lastCheckAt: string;
  lastResult: UpdateResult;
  /** Present only when `lastResult` is `failed`. */
  failureCode?: UpdateFailureCode | null;
  /** #628, #626: the build the result is about, when a verified manifest named one. Not the build that runs. */
  build?: number;
}

/** #1646: current vs ready build codes for a waiting Child Full over-the-air update. */
export interface PendingUpdateReport {
  /** Installed build number (`versionCode`). */
  currentBuild: number;
  /** Verified ready build number (`versionCode`). */
  readyBuild: number;
  /** ISO-8601 instant when this pending update was first observed, when known. */
  detectedAt?: string;
}

/** The largest serialized report the server accepts (A2). */
export const CAPABILITIES_MAX_BYTES = 4096;

/**
 * What is still open about the child's account on a computer: `not_named` while no account is chosen, `no_answer` when
 * one is chosen and the computer has gone on reporting for more than a day without being able to check it.
 */
export const CHILD_ACCOUNT_STEPS = ["not_named", "no_answer"] as const;
export type ChildAccountStep = (typeof CHILD_ACCOUNT_STEPS)[number];

/**
 * What `GET /v1/devices` and `GET /v1/devices/:id` add for the parent's "Phone setup" screen (decision 3).
 *
 * [stale] is the server's judgement, not the device's: a report older than one telemetry period plus its
 * flex (20 minutes, A4) is shown with its age and is **never** used to refuse a command.
 */
export interface DeviceSetup {
  reportedAt: string | null;
  stale: boolean;
  features: Partial<Record<FeatureKey, FeatureState>>;
  /** Generic missing permissions; desktop account-administrator state uses ADR-0041 D5's warning instead. */
  missing: GrantKey[];
  /** Issue #1236: grants confirmed by the parent when the OS refused to report state (e.g. Xiaomi `miui_popup`). */
  confirmedUnverified?: GrantKey[];
  /** osra-security#6 item 2: the last reported other spaces, or null when no report has carried them. */
  profiles: DeviceProfiles | null;
  /** ADR-0037: the iPhone's app groups as last reported, or null when no report has carried them. */
  groups: AppGroupReport[] | null;
  /** #2288: absent unless the last report of an iPhone carried it. */
  webFilter?: IphoneWebFilterReport;
  /** #1627: absent until the iPhone has reported a choice. [changedAt] is the server's time, never the phone's. */
  alwaysOpen?: { apps: number; changedAt: string | null };
  /** #2100: absent unless the last report of an iPhone carried it. False: the phone shares only a rough location. */
  preciseLocation?: boolean;
  /** ADR-0039 D1: absent unless the last report of an Android child phone carried it. True: a second OSRA Kids app is installed. */
  duplicateAgent?: boolean;
  /** `windows_too_old` is the server's reading of a Windows report's `update` (#2287); the device never sends it here. */
  updateStatus?: DeviceCapabilitiesV1["updateStatus"] | "windows_too_old";
  pendingUpdate?: PendingUpdateReport;
  /** When OSRA's own notifications went off, by the phone's clock. Present only while `notifications` is missing. */
  notificationsOffSince?: string;
  /** Windows only, and present only while something is open. The day is counted on the server's clock. */
  childAccount?: ChildAccountStep;
}
