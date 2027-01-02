package com.familyshield.agent.network.dto

/**
 * Moshi models mirroring packages/shared-types RuleSet. Pure Kotlin (no Android classes) so the
 * rule engine and unit tests run on the JVM. Days are encoded 1=Monday .. 7=Sunday (ISO-8601).
 */
data class RuleSetDto(
    val id: String = "",
    /**
     * Issue #475: bumped by the server on every rule write. The agent stores the version it has **saved and
     * applied** and reports it on telemetry, so the parent can say "the phone hasn't picked this up yet".
     * Defaults to 1 for an older server that does not send it — which reads as "version 1", the value every
     * row starts at, rather than as a signal the agent cannot know.
     */
    val rulesVersion: Int = 1,
    /** The family's settings period; goes back with everything collected in it. Null = the server did not say. */
    val consentPeriod: String? = null,
    val childId: String = "",
    val screenTime: ScreenTimeRuleDto = ScreenTimeRuleDto(),
    val webFilter: WebFilterRuleDto = WebFilterRuleDto(),
    val appRules: List<AppRuleDto> = emptyList(),
    val routines: List<RoutineDto> = emptyList(),
    /** Parent-mandated exemptions (Feature #9/#11); beat blocklist, bedtime, school, pause. */
    val alwaysAllowedApps: List<String> = emptyList(),
    /**
     * Feature #2: per-app social-monitoring opt-out keyed by app key (whatsapp, instagram, ...);
     * an absent key means monitoring is ENABLED (default true).
     */
    val socialMonitoring: Map<String, Boolean> = emptyMap(),
    /**
     * Feature #27: parent-curated known contacts (phone numbers, any format). An EMPTY list means
     * unknown-contact alerting is disabled (no alerts raised).
     */
    val contactAllowlist: List<String> = emptyList(),
    /**
     * #830 gating: site names may leave the phone only when this is true. It comes from the server flag,
     * which stays off until the privacy notice and the Play data-safety form are live. An older server
     * does not send the field, and the default is off on purpose.
     */
    val siteNames: Boolean = false,
    val suggestiveSiteAlerts: Boolean = false,
    /** F7 (#1179 / #1192): parents'/guardians' display names for child-facing copy (fallback when empty). */
    val adultNames: List<String> = emptyList(),
    val parentCall: ParentCallDto = ParentCallDto(),
    /** Feature #10 / #1295: server-stored bonus minutes granted today so C-02/C-03 stay synced across restarts. */
    val bonusMinutesToday: Int = 0,
    /** #1295: explicit recent parent replies (kept_blocked / grant / decline) for live C-02/C-03 updates. */
    val recentRequestDecisions: List<RequestDecisionDto> = emptyList(),
    val updatedAt: String = "",
    /** #2024: "running" or "paused" with the family's plan. Null from a server that does not send it. */
    val service: String? = null,
    val serviceVersion: Int? = null,
    /** ADR-0094 §5, only on the phone and never from the server: see [com.familyshield.agent.social.SwitchOffMarks]. */
    val switchOffMarks: Map<String, Long>? = null,
)

data class RequestDecisionDto(
    val requestType: String = "",
    val decision: String = "",
    val packageId: String? = null,
    val requestId: String? = null,
    val minutes: Int? = null,
    val resolvedAt: String = "",
)

data class ParentCallDto(
    val contacts: List<ParentCallContactDto> = emptyList(),
)

data class ParentCallContactDto(
    val displayName: String = "",
    val phoneE164: String = "",
)

/** Screen-time limits; window strings are "HH:mm" local time and may wrap midnight. */
data class ScreenTimeRuleDto(
    val dailyLimitMinutes: Int = 0,
    val weekendLimitMinutes: Int = 0,
    val bedtimeStart: String = "21:00",
    val bedtimeEnd: String = "07:00",
    val schoolHours: SchoolHoursDto = SchoolHoursDto(),
    /**
     * #1202: family's configured school/weekday list (1=Mon..7=Sun) preserved by the API even when
     * `schoolHoursEnabled` is false (which clears `schoolHours.days` to disable the blocking window).
     * When empty (older server or school hours enabled), `RuleEngine.isWeekend` reads `schoolHours.days`
     * and falls back to Saturday/Sunday when neither is populated.
     */
    val schoolDays: List<Int> = emptyList(),
)

/** School-hours window; [days] uses 1=Monday .. 7=Sunday. */
data class SchoolHoursDto(
    val start: String = "08:00",
    val end: String = "15:00",
    val days: List<Int> = emptyList(),
)

/** Web filter configuration (enforced by the desktop/proxy agents; carried for completeness). */
data class WebFilterRuleDto(
    val blockedCategories: List<String> = emptyList(),
    val allowedDomains: List<String> = emptyList(),
    val blockedDomains: List<String> = emptyList(),
    val safeSearchEnforced: Boolean = false,
    /** "strict" | "moderate" | "off" (API default "strict"); enforced by the DNS sinkhole (plan 1.4). */
    val youtubeRestrictedMode: String = "strict",
)

/**
 * Per-app rule. [action] is one of "allow" | "block" | "time_limit".
 * NOTE: [weekendDailyLimitMinutes] is an agent-side extension (shared-types AppRule has no
 * per-app weekend limit yet); when null the weekday [dailyLimitMinutes] applies all week.
 */
data class AppRuleDto(
    val packageId: String = "",
    val appName: String = "",
    val action: String = "allow",
    val dailyLimitMinutes: Int = 0,
    val weekendDailyLimitMinutes: Int? = null,
)

/** A named daily window; [days] uses 1=Monday .. 7=Sunday. */
data class RoutineDto(
    val id: String = "",
    val name: String = "",
    val startTime: String = "",
    val endTime: String = "",
    val days: List<Int> = emptyList(),
    val blockedApps: List<String> = emptyList(),
    val allowedApps: List<String> = emptyList(),
)
