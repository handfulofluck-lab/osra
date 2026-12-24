package com.familyshield.agent.data

import com.familyshield.agent.enforcement.BlockCause
import com.familyshield.agent.enforcement.BlockExplainPolicy
import com.familyshield.agent.network.dto.AppRuleDto
import com.familyshield.agent.network.dto.RuleSetDto
import com.familyshield.agent.network.dto.SchoolHoursDto
import com.familyshield.agent.network.dto.ScreenTimeRuleDto
import java.time.ZoneOffset
import java.time.ZonedDateTime
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * #1202: Android child weekend days come from the family's synced school days (matching the parent
 * app's `activeLimitKindFor(now, st.schoolDays)`), for both the global daily limit and per-app
 * limits (`RuleEngine` + `BlockExplainPolicy`), with Sat/Sun as the fallback when no days are synced.
 *
 * Mutants:
 * - Hard-code `SATURDAY || SUNDAY` in `RuleEngine.isWeekend`: `sunThuFamilyUsesFridayAndSaturdayAsWeekendForDailyAndPerAppLimits` fails on Friday and Sunday.
 * - Ignore `screenTime.schoolDays` when `schoolHours.days` is cleared (`schoolHoursEnabled == false`): `sunThuFamilyWithSchoolHoursOffStillAppliesFridaySaturdayWeekendWithoutSchoolBlock` fails.
 * - Drop the empty-days fallback: `emptySyncedSchoolDaysFallBackToSaturdayAndSunday` fails on Sat/Sun.
 * - Keep a stale hard-coded `isWeekend` in `BlockExplainPolicy`: `blockExplainPolicyUsesSyncedWeekendDaysForPerAppAndDailyLimits` fails on Friday and Sunday.
 */
class WeekendDays1202Test {

    private val engine = RuleEngine()
    private val pkg = "com.example.game"

    // 2026-12-07 is Monday .. 2026-12-13 is Sunday (all at 18:00 local, outside 08:00-15:00 school & 21:00-07:00 bedtime).
    private fun dayAt(isoDay: Int, hour: Int = 18): ZonedDateTime =
        ZonedDateTime.of(2026, 12, 6 + isoDay, hour, 0, 0, 0, ZoneOffset.UTC)

    private fun ruleSet(
        schoolHourDays: List<Int>,
        schoolDays: List<Int> = emptyList(),
        dailyLimit: Int = 60,
        weekendLimit: Int = 180,
        appWeekdayLimit: Int = 30,
        appWeekendLimit: Int = 90,
    ): RuleSetDto = RuleSetDto(
        screenTime = ScreenTimeRuleDto(
            dailyLimitMinutes = dailyLimit,
            weekendLimitMinutes = weekendLimit,
            bedtimeStart = "21:00",
            bedtimeEnd = "07:00",
            schoolHours = SchoolHoursDto(start = "08:00", end = "15:00", days = schoolHourDays),
            schoolDays = schoolDays,
        ),
        appRules = listOf(
            AppRuleDto(
                packageId = pkg,
                appName = "Game",
                action = "time_limit",
                dailyLimitMinutes = appWeekdayLimit,
                weekendDailyLimitMinutes = appWeekendLimit,
            ),
        ),
    )

    @Test
    fun sunThuFamilyUsesFridayAndSaturdayAsWeekendForDailyAndPerAppLimits() {
        val sunThu = listOf(7, 1, 2, 3, 4)
        val rs = ruleSet(schoolHourDays = sunThu)

        // Friday (5) and Saturday (6) are weekend: daily=180, app=90.
        for (weekendDay in listOf(5, 6)) {
            val now = dayAt(weekendDay)
            assertTrue("day $weekendDay is weekend for Sun-Thu family", RuleEngine.isWeekend(rs.screenTime, now.toLocalDateTime()))
            assertEquals(180, RuleEngine.effectiveDailyLimitMinutes(rs.screenTime, now.toLocalDateTime()))
            assertEquals(90, RuleEngine.effectiveAppLimitMinutes(rs.appRules.single(), rs.screenTime, now.toLocalDateTime()))
            // 70 min total + 45 min in app: would block on weekday (60 / 30) but allowed on weekend (180 / 90).
            assertEquals(
                RuleRepository.Decision.ALLOW,
                engine.evaluate(rs, pkg, now = now, minutesUsedToday = mapOf(pkg to 45), totalMinutesUsedToday = 70),
            )
            // 90 min in app hits weekend per-app limit.
            assertEquals(
                RuleRepository.Decision.TIME_LIMIT_REACHED,
                engine.evaluate(rs, pkg, now = now, minutesUsedToday = mapOf(pkg to 90), totalMinutesUsedToday = 90),
            )
        }

        // Sunday (7) and Monday..Thursday (1..4) are school days: daily=60, app=30.
        for (weekday in sunThu) {
            val now = dayAt(weekday)
            assertFalse("day $weekday is weekday for Sun-Thu family", RuleEngine.isWeekend(rs.screenTime, now.toLocalDateTime()))
            assertEquals(60, RuleEngine.effectiveDailyLimitMinutes(rs.screenTime, now.toLocalDateTime()))
            assertEquals(30, RuleEngine.effectiveAppLimitMinutes(rs.appRules.single(), rs.screenTime, now.toLocalDateTime()))
            // 30 min in app blocks on Sunday (weekday for Gulf family).
            assertEquals(
                RuleRepository.Decision.TIME_LIMIT_REACHED,
                engine.evaluate(rs, pkg, now = now, minutesUsedToday = mapOf(pkg to 30), totalMinutesUsedToday = 30),
            )
            // 60 min total across other apps hits weekday daily limit on Sunday.
            assertEquals(
                RuleRepository.Decision.TIME_LIMIT_REACHED,
                engine.evaluate(rs, "com.example.other", now = now, minutesUsedToday = mapOf("com.example.other" to 60), totalMinutesUsedToday = 60),
            )
        }
    }

    @Test
    fun monFriFamilyUsesSaturdayAndSundayAsWeekendForDailyAndPerAppLimits() {
        val monFri = listOf(1, 2, 3, 4, 5)
        val rs = ruleSet(schoolHourDays = monFri)

        for (weekendDay in listOf(6, 7)) {
            val now = dayAt(weekendDay)
            assertTrue(RuleEngine.isWeekend(rs.screenTime, now.toLocalDateTime()))
            assertEquals(180, RuleEngine.effectiveDailyLimitMinutes(rs.screenTime, now.toLocalDateTime()))
            assertEquals(90, RuleEngine.effectiveAppLimitMinutes(rs.appRules.single(), rs.screenTime, now.toLocalDateTime()))
        }
        for (weekday in monFri) {
            val now = dayAt(weekday)
            assertFalse(RuleEngine.isWeekend(rs.screenTime, now.toLocalDateTime()))
            assertEquals(60, RuleEngine.effectiveDailyLimitMinutes(rs.screenTime, now.toLocalDateTime()))
            assertEquals(30, RuleEngine.effectiveAppLimitMinutes(rs.appRules.single(), rs.screenTime, now.toLocalDateTime()))
        }
    }

    @Test
    fun emptySyncedSchoolDaysFallBackToSaturdayAndSunday() {
        val rs = ruleSet(schoolHourDays = emptyList(), schoolDays = emptyList())
        for (day in 1..5) {
            assertFalse("day $day falls back to weekday", RuleEngine.isWeekend(rs.screenTime, dayAt(day).toLocalDateTime()))
            assertEquals(60, RuleEngine.effectiveDailyLimitMinutes(rs.screenTime, dayAt(day).toLocalDateTime()))
            assertEquals(30, RuleEngine.effectiveAppLimitMinutes(rs.appRules.single(), rs.screenTime, dayAt(day).toLocalDateTime()))
        }
        for (day in listOf(6, 7)) {
            assertTrue("day $day falls back to weekend", RuleEngine.isWeekend(rs.screenTime, dayAt(day).toLocalDateTime()))
            assertEquals(180, RuleEngine.effectiveDailyLimitMinutes(rs.screenTime, dayAt(day).toLocalDateTime()))
            assertEquals(90, RuleEngine.effectiveAppLimitMinutes(rs.appRules.single(), rs.screenTime, dayAt(day).toLocalDateTime()))
        }

        // Out-of-range values alone also safely fall back to Sat/Sun instead of marking every day weekend.
        val invalid = ruleSet(schoolHourDays = listOf(0, 8), schoolDays = listOf(-1, 99))
        assertFalse(RuleEngine.isWeekend(invalid.screenTime, dayAt(1).toLocalDateTime()))
        assertTrue(RuleEngine.isWeekend(invalid.screenTime, dayAt(6).toLocalDateTime()))

        // Explicit schoolDays with only invalid entries falls back to valid legacy schoolHours.days
        // (matching iOS #1699 shared fallback contract).
        val invalidExplicitValidLegacy = ruleSet(schoolHourDays = listOf(7, 1, 2, 3, 4), schoolDays = listOf(0, 8))
        assertTrue("Friday is weekend via legacy Sun-Thu days", RuleEngine.isWeekend(invalidExplicitValidLegacy.screenTime, dayAt(5).toLocalDateTime()))
        assertFalse("Sunday is weekday via legacy Sun-Thu days", RuleEngine.isWeekend(invalidExplicitValidLegacy.screenTime, dayAt(7).toLocalDateTime()))
    }

    @Test
    fun sunThuFamilyWithSchoolHoursOffStillAppliesFridaySaturdayWeekendWithoutSchoolBlock() {
        // API agentSchoolHours clears schoolHours.days to [] when schoolHoursEnabled == false,
        // while preserving schoolDays = [7, 1, 2, 3, 4].
        val rs = ruleSet(schoolHourDays = emptyList(), schoolDays = listOf(7, 1, 2, 3, 4))

        // Sunday at 10:00 (inside 08:00-15:00): NOT blocked by school hours, AND uses weekday limit (60).
        val sundayMorning = dayAt(isoDay = 7, hour = 10)
        assertEquals(60, RuleEngine.effectiveDailyLimitMinutes(rs.screenTime, sundayMorning.toLocalDateTime()))
        assertEquals(
            RuleRepository.Decision.ALLOW,
            engine.evaluate(rs, "com.example.other", now = sundayMorning, minutesUsedToday = emptyMap(), totalMinutesUsedToday = 10),
        )
        assertEquals(
            RuleRepository.Decision.TIME_LIMIT_REACHED,
            engine.evaluate(rs, "com.example.other", now = sundayMorning, minutesUsedToday = mapOf("com.example.other" to 60), totalMinutesUsedToday = 60),
        )

        // Friday at 18:00: uses weekend limit (180 / app 90).
        val friday = dayAt(isoDay = 5, hour = 18)
        assertEquals(180, RuleEngine.effectiveDailyLimitMinutes(rs.screenTime, friday.toLocalDateTime()))
        assertEquals(90, RuleEngine.effectiveAppLimitMinutes(rs.appRules.single(), rs.screenTime, friday.toLocalDateTime()))
    }

    @Test
    fun blockExplainPolicyUsesSyncedWeekendDaysForPerAppAndDailyLimits() {
        val rs = ruleSet(schoolHourDays = listOf(7, 1, 2, 3, 4))

        // Sunday is a school day for Sun-Thu: 30 min triggers APP_LIMIT with limitMinutes = 30.
        val sundayExplain = BlockExplainPolicy.explain(
            ruleSet = rs,
            packageId = pkg,
            now = dayAt(isoDay = 7),
            minutesUsedToday = mapOf(pkg to 30),
            blocklist = emptyMap(),
            pausedInternet = false,
            bonusMinutes = 0,
            fallbackReason = "time_limit",
            fallbackWindow = null,
            declaresVpnService = false,
            totalMinutesOverride = 30,
        )
        assertEquals(BlockCause.APP_LIMIT, sundayExplain.cause)
        assertEquals(30, sundayExplain.limitMinutes)

        // Friday is a weekend day for Sun-Thu: 90 min triggers APP_LIMIT with limitMinutes = 90.
        val fridayExplain = BlockExplainPolicy.explain(
            ruleSet = rs,
            packageId = pkg,
            now = dayAt(isoDay = 5),
            minutesUsedToday = mapOf(pkg to 90),
            blocklist = emptyMap(),
            pausedInternet = false,
            bonusMinutes = 0,
            fallbackReason = "time_limit",
            fallbackWindow = null,
            declaresVpnService = false,
            totalMinutesOverride = 90,
        )
        assertEquals(BlockCause.APP_LIMIT, fridayExplain.cause)
        assertEquals(90, fridayExplain.limitMinutes)
    }
}
