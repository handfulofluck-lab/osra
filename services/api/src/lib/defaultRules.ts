import { DEFAULT_BLOCKED_CATEGORIES } from "@familyshield/shared-types";

/**
 * #1856: Single fallback constant for curated generic in-app search capture (`in_app_search`) when
 * the key is absent on a legacy/existing profile. Kept `false` so existing children never opt in silently.
 */
export const DEFAULT_IN_APP_SEARCH_ENABLED = false;

/**
 * #1856 / #617 (Karim decision, 14 Dec 2026): Newly created child profiles explicitly persist
 * `socialMonitoring.in_app_search = true` at creation time (`POST /v1/family/children`), while
 * existing profiles and profiles missing the key stay on [DEFAULT_IN_APP_SEARCH_ENABLED] (`false`).
 */
export const NEW_CHILD_IN_APP_SEARCH_ENABLED = true;

/**
 * Default ruleset applied to every new child (Feature #1); categories come from shared-types.
 *
 * #1172: no routine runs until a parent turns it on. Bedtime and School hours are both saved off; their times
 * stay as the suggestion the switch turns on. The school days stay Mon-Fri, because the parent app's limits
 * editor reads them to say which daily limit covers which days (#1552), the same weekday/weekend split the
 * agents apply.
 */
export const DEFAULT_RULESET = {
  screenTime: {
    dailyLimitMinutes: 180,
    weekendLimitMinutes: 300,
    bedtimeStart: "21:00",
    bedtimeEnd: "07:00",
    bedtimeEnabled: false,
    schoolHoursEnabled: false,
    schoolHoursOnIphone: false,
    schoolHours: { start: "08:00", end: "15:00", days: [1, 2, 3, 4, 5] },
  },
  webFilter: {
    blockedCategories: [...DEFAULT_BLOCKED_CATEGORIES],
    allowedDomains: [],
    blockedDomains: [],
    safeSearchEnforced: true,
    youtubeRestrictedMode: "strict",
  },
  appRules: [],
  routines: [],
  appGroupRules: [] as { groupId: string; action: "block" }[],
  alwaysAllowedApps: [],
  bonusMinutesToday: 0,
  socialMonitoring: {
    whatsapp: true,
    instagram: true,
    tiktok: true,
    snapchat: true,
    twitter: true,
    discord: true,
    roblox: true,
    line: true,
    youtube: true,
    telegram: true,
    reddit: true,
    messenger: true,
    sms: true,
    in_app_search: DEFAULT_IN_APP_SEARCH_ENABLED,
  } as Record<string, boolean>,
  // ADR-0076 (#1981): no preview switch is on for a child until a parent turns it on.
  incomingPreviews: {} as Record<string, boolean>,
  contactAllowlist: [] as string[],
};

/** Flat Prisma RuleSet row carrying the default ruleset for an existing child without a row. */
export function defaultRuleSetRow(childId: string) {
  return {
    childId,
    dailyLimitMinutes: DEFAULT_RULESET.screenTime.dailyLimitMinutes,
    weekendLimitMinutes: DEFAULT_RULESET.screenTime.weekendLimitMinutes,
    bedtimeStart: DEFAULT_RULESET.screenTime.bedtimeStart,
    bedtimeEnd: DEFAULT_RULESET.screenTime.bedtimeEnd,
    bedtimeEnabled: DEFAULT_RULESET.screenTime.bedtimeEnabled,
    schoolHoursEnabled: DEFAULT_RULESET.screenTime.schoolHoursEnabled,
    schoolHoursOnIphone: DEFAULT_RULESET.screenTime.schoolHoursOnIphone,
    schoolHoursStart: DEFAULT_RULESET.screenTime.schoolHours.start,
    schoolHoursEnd: DEFAULT_RULESET.screenTime.schoolHours.end,
    schoolDays: DEFAULT_RULESET.screenTime.schoolHours.days,
    blockedCategories: DEFAULT_RULESET.webFilter.blockedCategories,
    allowedDomains: DEFAULT_RULESET.webFilter.allowedDomains,
    blockedDomains: DEFAULT_RULESET.webFilter.blockedDomains,
    safeSearchEnforced: DEFAULT_RULESET.webFilter.safeSearchEnforced,
    youtubeRestrictedMode: DEFAULT_RULESET.webFilter.youtubeRestrictedMode,
    appRules: DEFAULT_RULESET.appRules,
    routines: DEFAULT_RULESET.routines,
    appGroupRules: DEFAULT_RULESET.appGroupRules,
    alwaysAllowedApps: DEFAULT_RULESET.alwaysAllowedApps,
    bonusMinutesToday: DEFAULT_RULESET.bonusMinutesToday,
    socialMonitoring: { ...DEFAULT_RULESET.socialMonitoring },
    socialMonitoringOrigin: "seeded" as const,
    contactAllowlist: DEFAULT_RULESET.contactAllowlist,
  };
}

/**
 * Flat Prisma RuleSet row seeded at child creation (`POST /v1/family/children`).
 * Sets `in_app_search: NEW_CHILD_IN_APP_SEARCH_ENABLED` (`true`, #617 Karim 14 Dec decision)
 * without changing existing children or lazy upserts (`defaultRuleSetRow`).
 */
export function newChildRuleSetRow(childId: string) {
  const base = defaultRuleSetRow(childId);
  return {
    ...base,
    socialMonitoring: {
      ...base.socialMonitoring,
      in_app_search: NEW_CHILD_IN_APP_SEARCH_ENABLED,
    },
  };
}
