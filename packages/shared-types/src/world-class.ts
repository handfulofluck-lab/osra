// World-class addendum types (docs/SPEC-ADDENDUM-WORLD-CLASS.md is the binding contract).

export type CommandType =
  | "lock" | "unlock" | "ring" | "stop_ring" | "sos_clear" | "pause" | "resume"
  | "pause_internet" | "resume_internet" | "bonus_time" | "wind_down";

export type AlertCategoryExtended =
  | "web_threat" | "suggestive_site" | "app_blocked" | "screen_time_exceeded" | "geofence" | "sos"
  | "ai_concern" | "cyberbullying" | "self_harm" | "grooming"
  | "social_concern" | "gaming_chat" | "call_sms" | "tamper" | "vpn_detected"
  | "install_request" | "app_first_used" | "unknown_contact" | "bonus_granted" | "wind_down" | "ring"
  | "helpline_visit";

/** Recommended default categories, applied to every new child (Feature #1). */
export const DEFAULT_BLOCKED_CATEGORIES = [
  "pornography", "gambling", "drugs", "violence", "weapons", "hate", "self_harm",
  "dating", "social_media_nsfw", "chat_random", "proxies_vpn", "warez", "ai_chatbots",
] as const;

/**
 * Flip4, 11 Dec (Karim): categories the pack carries that are **not** on by default. A parent turns each on
 * for a child in the web filter; `DEFAULT_BLOCKED_CATEGORIES` and "recommended protection" leave them alone.
 */
export const OPTIONAL_BLOCK_CATEGORIES = ["lgbt"] as const;

/** #1811: coarse helpline topic for audit/tests only — never drives blocking. */
export type HelplineTopic = "crisis" | "abuse" | "disaster" | "support";

/** #1811: alert-only helpline entry. Never blocked; a visit raises a deduped `helpline_visit` alert. */
export interface HelplineEntry {
  id: string;
  name: string;
  topic: HelplineTopic;
  domains: string[];
  paths?: string[];
}

export interface BlocklistPack {
  version: number;
  updatedAt: string;
  categories: Array<{
    category: string;
    domains: string[];
    /**
     * Flip4, 11 Dec: `host/path` prefixes for pages a DNS filter cannot tell apart from the rest of a site
     * (`reddit.com/r/lgbt`). Matched on the browser's address bar by the Android agent; a host matches its
     * subdomains and a path matches whole segments. Optional, so an older client ignores it.
     */
    paths?: string[];
    appsAndroid: string[];
    appsWindows: string[];
  }>;
  /**
   * #1811: alert-only helplines (crisis, abuse/DV, disaster, support) outside the `lgbt` category.
   * Never blocked; clients allow them at Precedence 0 and raise one `helpline_visit` alert per service per day.
   */
  helplines?: HelplineEntry[];
}

export interface SocialConcernEvent {
  app: string;
  contact: string;
  preview: string;
  concernTypes: string[];
  severity: "info" | "warning" | "critical";
  capturedAt: string;
}

export interface ActivityEvent {
  id: string;
  childId: string;
  deviceId?: string;
  ts: string;
  type: "url" | "app_usage" | "social" | "call" | "sms" | "lock_period";
  payload: Record<string, unknown>;
}

export interface DigestPrefs {
  familyId: string;
  dailyEmail: boolean;
  weeklyEmail: boolean;
  pushEnabled: boolean;
  emails: string[];
}

export interface AppInsight {
  packageId: string;
  appName: string;
  ageRating: string;
  /** English words, for Parent apps from before the codes. */
  risks: string[];
  alternatives: string[];
  /** Codes the Parent app has words for in every language; a code it doesn't know shows nothing. */
  riskCodes: string[];
  /** Names of other apps, never translated. */
  alternativeApps: string[];
  alternativeCodes: string[];
}

export interface WellbeingScore {
  childId: string;
  week: string;
  score: number;
  breakdown: Record<string, number>;
}

export interface FamilyInvite {
  id: string;
  familyId: string;
  email: string;
  role: "co-parent" | "guardian";
  permissions: string[];
  status: "pending" | "accepted" | "revoked";
  createdAt: string;
}

export interface LiveActivity {
  childId: string;
  deviceId?: string;
  app: string;
  minutesToday: number;
  ts: string;
}
