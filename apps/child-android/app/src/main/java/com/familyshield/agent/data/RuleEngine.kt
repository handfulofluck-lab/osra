package com.familyshield.agent.data

import com.familyshield.agent.network.dto.RuleSetDto
import java.time.DayOfWeek
import java.time.LocalDateTime
import java.time.LocalTime
import java.time.ZonedDateTime

/**
 * Pure rule evaluation (no Android classes — runs on the JVM). Applies, in order:
 * always-allowed exemptions, routine windows, per-app rules,
 * default VPN app protection and the category blocklist, the global screen-time limit (plus any
 * bonus minutes granted today), the bedtime window, then the school-hours window.
 * Issue #1183: pause-the-internet is enforced at the network layer (VPN sinkhole) only and does
 * not block offline app launches here.
 * Days are encoded 1=Monday .. 7=Sunday. Window bounds are "HH:mm" local
 * times and may wrap midnight (e.g. bedtime 21:00–07:00).
 */
class RuleEngine {

    /**
     * Returns the [RuleRepository.Decision] for [packageId] at [now] given the minutes already
     * used today per app ([minutesUsedToday], values are whole minutes since local midnight),
     * the merged default-category blocklist ([blocklist], packageId -> blocked category),
     * the pause-internet flag ([pausedInternet], Feature #11) and bonus minutes granted today
     * ([bonusMinutes], Feature #10, added on top of the effective global daily limit).
     * [declaresVpnService] supplies the current installed package classification when a default rule applies.
     */
    fun evaluate(
        ruleSet: RuleSetDto,
        packageId: String,
        now: ZonedDateTime = ZonedDateTime.now(),
        minutesUsedToday: Map<String, Int> = emptyMap(),
        blocklist: Map<String, String> = emptyMap(),
        pausedInternet: Boolean = false,
        bonusMinutes: Int = 0,
        declaresVpnService: () -> Boolean = { false },
        totalMinutesUsedToday: Int? = null,
    ): RuleRepository.Decision = evaluateWithReason(
        ruleSet,
        packageId,
        now,
        minutesUsedToday,
        blocklist,
        pausedInternet,
        bonusMinutes,
        declaresVpnService,
        totalMinutesUsedToday,
    ).decision

    /**
     * Issue #473: the same walk, answering both questions — the decision **and** the window that fired.
     *
     * `evaluate` is its one-line wrapper, so the order has one home and the reason cannot be computed by a
     * second pass (which is what named a window for a pause and for a blocklisted app in the first
     * version).
     */
    fun evaluateWithReason(
        ruleSet: RuleSetDto,
        packageId: String,
        now: ZonedDateTime = ZonedDateTime.now(),
        minutesUsedToday: Map<String, Int> = emptyMap(),
        blocklist: Map<String, String> = emptyMap(),
        pausedInternet: Boolean = false,
        bonusMinutes: Int = 0,
        declaresVpnService: () -> Boolean = { false },
        totalMinutesUsedToday: Int? = null,
    ): Verdict {
        val local = now.toLocalDateTime()
        val time = local.toLocalTime()
        val day = local.dayOfWeek.value

        // 0. Always-allowed apps (Feature #9/#11): parent-mandated exemptions win over
        // routines, per-app rules, the blocklist, the global limit, bedtime and school.
        if (packageId in ruleSet.alwaysAllowedApps) return Verdict(RuleRepository.Decision.ALLOW)

        // Issue #1183: pause-the-internet is network-only (FilterVpnService MODE_SINKHOLE_ALL), so
        // `pausedInternet` deliberately does not block app launches here — offline apps stay open
        // while normal routine, per-app, blocklist, limit, bedtime and school rules still apply.
        @Suppress("UNUSED_EXPRESSION")
        pausedInternet

        // 2. Routine windows: blockedApps / allowedApps restricted by day-of-week + time.
        // Issue #473: the loop lives in [routineWindow] so the reason it returns and the decision it
        // makes cannot drift apart.
        routineWindow(ruleSet, packageId, local)?.let { return Verdict(RuleRepository.Decision.BLOCK, it) }

        // 2. App-level rules.
        // Issue #1444: an explicit per-app "allow" (including apps approved from a child access
        // request) overrides ONLY step 3 (default category blocklist + VPN protection). Bedtime,
        // school hours, global daily limit, routines, and Pause still apply as disclosed to the
        // parent; only step 0 `alwaysAllowedApps` bypasses global schedules and limits.
        val appRule = ruleSet.appRules.firstOrNull { it.packageId == packageId }
        val explicitlyAllowed = appRule?.action == "allow"
        if (appRule != null) {
            when (appRule.action) {
                "allow" -> Unit
                "block" -> return Verdict(RuleRepository.Decision.BLOCK) // the app's own reason, not a window
                "time_limit" -> {
                    val limit = effectiveAppLimitMinutes(appRule, ruleSet.screenTime, local)
                    val used = minutesUsedToday[packageId] ?: 0
                    if (limit > 0 && used >= limit) return Verdict(RuleRepository.Decision.TIME_LIMIT_REACHED)
                }
            }
        }

        // 3. Apply the category blocklist and VPN app protection after explicit parent allowances.
        // These defaults take precedence over the global time limit, bedtime and school hours.
        if (!explicitlyAllowed && (blocklist.containsKey(packageId) || declaresVpnService())) {
            return Verdict(RuleRepository.Decision.BLOCK)
        }

        // 4. Global screen-time limit (weekday vs weekend) plus today-only bonus minutes
        // (Feature #10, #1577): <= 0 or >= 1440 means "No limit" for today while leaving
        // bedtime, school hours, routines and the other half of the week independent.
        val limit = effectiveDailyLimitMinutes(ruleSet.screenTime, local, bonusMinutes)
        if (limit != null) {
            val countableMinutes = totalMinutesUsedToday
                ?: com.familyshield.agent.enforcement.EssentialPackages.sumDailyBudgetMinutes(minutesUsedToday)
            if (countableMinutes >= limit) return Verdict(RuleRepository.Decision.TIME_LIMIT_REACHED)
        }

        // 5-6. Bedtime (every day), then school hours (their configured days). Issue #473: both live in
        // [screenTimeWindow], which returns the window so the block screen can name it.
        screenTimeWindow(ruleSet, local)?.let { return Verdict(RuleRepository.Decision.BLOCK, it) }

        return Verdict(RuleRepository.Decision.ALLOW)
    }

    /**
     * Issue #473: the routine window holding [packageId] at [local], or null.
     *
     * The precedence inside one routine is the one `evaluate` has always used: an explicit allow-list
     * membership wins over `blockedApps`, a `blockedApps` entry blocks, and a routine that has an
     * allow-list at all blocks everything it does not name. Extracted rather than copied: `evaluate`
     * calls this, so the decision and the reason cannot disagree.
     */
    private fun routineWindow(ruleSet: RuleSetDto, packageId: String, local: LocalDateTime): WindowReason? {
        val day = local.dayOfWeek.value
        val time = local.toLocalTime()
        for (routine in ruleSet.routines) {
            if (day !in routine.days) continue
            if (!inWindow(time, routine.startTime, routine.endTime)) continue
            if (packageId in routine.allowedApps) continue
            if (packageId in routine.blockedApps) {
                return WindowReason(WindowKind.ROUTINE, routine.name, routine.endTime)
            }
            if (routine.allowedApps.isNotEmpty()) {
                return WindowReason(WindowKind.ROUTINE, routine.name, routine.endTime)
            }
        }
        return null
    }

    /** Issue #473: bedtime (every day), then school hours (their configured days). */
    private fun screenTimeWindow(ruleSet: RuleSetDto, local: LocalDateTime): WindowReason? {
        val screenTime = ruleSet.screenTime
        val time = local.toLocalTime()
        val day = local.dayOfWeek.value
        if (inWindow(time, screenTime.bedtimeStart, screenTime.bedtimeEnd)) {
            return WindowReason(WindowKind.BEDTIME, null, screenTime.bedtimeEnd)
        }
        if (day in screenTime.schoolHours.days &&
            inWindow(time, screenTime.schoolHours.start, screenTime.schoolHours.end)
        ) {
            return WindowReason(WindowKind.SCHOOL, null, screenTime.schoolHours.end)
        }
        return null
    }

    /** Returns true when [time] falls in [[start], [end]); windows wrapping midnight are supported. */
    fun inWindow(time: LocalTime, start: String, end: String): Boolean {
        val s = parseHhMm(start) ?: return false
        val e = parseHhMm(end) ?: return false
        return if (!s.isAfter(e)) {
            !time.isBefore(s) && time.isBefore(e)
        } else {
            !time.isBefore(s) || time.isBefore(e)
        }
    }

    private fun parseHhMm(value: String): LocalTime? =
        runCatching { LocalTime.parse(value.trim()) }.getOrNull()

    companion object {
        /** #1577: 24 hours (1440 min) stored as "No limit" so weekday and weekend toggles stay independent. */
        const val NO_DAILY_LIMIT_MINUTES: Int = 1440

        /**
         * #1202: whether [local] is a weekend day for daily and per-app screen-time limits.
         *
         * Matches the parent editor (`screen_time_today.dart` `activeLimitKindFor`): any day NOT in the
         * family's synced school days (`screenTime.schoolDays`, falling back to `screenTime.schoolHours.days`)
         * is a weekend day. When no valid ISO weekdays (1..7) are synced, falls back to Saturday/Sunday.
         */
        fun isWeekend(
            screenTime: com.familyshield.agent.network.dto.ScreenTimeRuleDto,
            local: LocalDateTime,
        ): Boolean {
            val configured = screenTime.schoolDays
                .filter { it in 1..7 }
                .ifEmpty { screenTime.schoolHours.days.filter { it in 1..7 } }
            return if (configured.isEmpty()) {
                local.dayOfWeek == DayOfWeek.SATURDAY || local.dayOfWeek == DayOfWeek.SUNDAY
            } else {
                local.dayOfWeek.value !in configured
            }
        }

        /** #1202: canonical per-app daily limit for [local] using the family's synced weekend days. */
        fun effectiveAppLimitMinutes(
            appRule: com.familyshield.agent.network.dto.AppRuleDto,
            screenTime: com.familyshield.agent.network.dto.ScreenTimeRuleDto,
            local: LocalDateTime,
        ): Int = if (isWeekend(screenTime, local) && appRule.weekendDailyLimitMinutes != null) {
            appRule.weekendDailyLimitMinutes
        } else {
            appRule.dailyLimitMinutes
        }

        /**
         * Canonical finite daily screen-time limit for [local] (base weekday/weekend + today's bonus),
         * or `null` when today has no daily limit (`dailyLimitMinutes <= 0`, base `>= 1440`, or
         * base + bonus `>= 1440` such as a "Rest of today" grant).
         */
        fun effectiveDailyLimitMinutes(
            screenTime: com.familyshield.agent.network.dto.ScreenTimeRuleDto,
            local: LocalDateTime,
            bonusMinutes: Int = 0,
        ): Int? {
            if (screenTime.dailyLimitMinutes <= 0) return null
            val weekend = isWeekend(screenTime, local)
            val base = if (weekend && screenTime.weekendLimitMinutes > 0) {
                screenTime.weekendLimitMinutes
            } else {
                screenTime.dailyLimitMinutes
            }
            if (base >= NO_DAILY_LIMIT_MINUTES) return null
            val effective = base + bonusMinutes.coerceAtLeast(0)
            return effective.takeIf { it < NO_DAILY_LIMIT_MINUTES }
        }
    }
}
