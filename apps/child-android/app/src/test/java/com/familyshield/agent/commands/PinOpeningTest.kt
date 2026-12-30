package com.familyshield.agent.commands

import android.app.Application
import android.content.Context
import com.familyshield.agent.data.RuleRepository
import com.familyshield.agent.enforcement.BedtimeLockOverrideStore
import com.familyshield.agent.enforcement.LockState
import com.familyshield.agent.enforcement.PinOpenStore
import com.familyshield.agent.enforcement.PinOpenTime.Choice
import com.familyshield.agent.enforcement.PinOpenTime.Stored
import com.familyshield.agent.network.dto.RuleSetDto
import com.familyshield.agent.network.dto.ScreenTimeRuleDto
import java.time.ZoneId
import java.time.ZonedDateTime
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.mockito.Mockito
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment
import org.robolectric.annotation.Config

/** osra#2248: from the parent's tap to the Lock that comes back, with the real stores of the phone. */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [34], application = Application::class)
class PinOpeningTest {

    private val context: Context get() = RuntimeEnvironment.getApplication()
    private val night = "2026-12-28|21:00-07:00"

    private var elapsed = 1_000_000L
    private var boot: Int? = 7
    private var clock: ZonedDateTime = ZonedDateTime.of(2026, 12, 28, 18, 0, 0, 0, ZoneId.of("UTC"))
    private var ruleSet: RuleSetDto? = RuleSetDto(screenTime = ScreenTimeRuleDto(bedtimeStart = "21:00", bedtimeEnd = "07:00"))
    private var internetPaused = false
    private val done = mutableListOf<String>()

    private val rules = Mockito.mock(RuleRepository::class.java).also { mock ->
        Mockito.`when`(mock.cachedRules()).thenAnswer { ruleSet }
        Mockito.`when`(mock.isInternetPaused()).thenAnswer { internetPaused }
    }

    private val phone = object : PinOpening.Phone {
        override fun endLock() {
            // The phone never opens before the choice is on it.
            assertTrue(PinOpenStore.reports(context).any { it.isUnlock })
            LockState.clear(context)
            done += "endLock"
        }
        override fun showLock() { done += "showLock" }
        override fun checkScreens() = Unit
        override fun pauseInternet() { internetPaused = true; done += "pauseInternet" }
        override fun resumeInternet() { internetPaused = false; done += "resumeInternet" }
        override fun reportSoon() { done += "report" }
    }

    /** A new one stands for the app started again: nothing may live in memory only. */
    private fun opening() = PinOpening(context, rules, phone, { elapsed }, { boot }, { clock })

    private fun lock() = LockState.set(context, LockActivity.MODE_LOCKED)
    private val locked get() = LockState.isActive(context)
    private val reports get() = PinOpenStore.reports(context)

    private fun pass(minutes: Long) {
        elapsed += minutes * 60_000L
        clock = clock.plusMinutes(minutes)
    }

    /** Breaks if the timer is never read, runs from another moment, or lives only in memory. */
    @Test
    fun `15 minutes end after 15 minutes, also in an app that started again`() {
        lock()
        assertTrue(opening().open(Choice.MINUTES_15))
        assertFalse(locked)
        assertEquals(15 * 60_000L, opening().remainingMs())
        pass(14)
        opening().lockIfOver()
        assertFalse(locked)
        pass(1)
        opening().lockIfOver()
        assertTrue(locked)
        assertNull(opening().remainingMs())
        assertEquals(1, done.count { it == "showLock" })
        assertEquals(listOf(15, null), reports.map { it.openMinutes })
        assertEquals(listOf(null, true), reports.map { it.locked })
        assertEquals("both reports carry the same id", 1, reports.map { it.id }.distinct().size)
        opening().lockIfOver()
        assertEquals("it is over once", 2, reports.size)
    }

    /** Breaks if the open end stores a time. */
    @Test
    fun `until a parent locks it again has no end`() {
        lock()
        assertTrue(opening().open(Choice.UNTIL_LOCKED))
        pass(3 * 24 * 60)
        boot = 8
        opening().lockIfOver()
        assertFalse(locked)
        assertNull(reports.single().openMinutes)
    }

    /** Breaks if a restart keeps the phone open, or if its report names a time it can't know. */
    @Test
    fun `a restart ends the time`() {
        lock()
        opening().open(Choice.HOUR_1)
        boot = 8
        elapsed = 5_000L
        opening().lockIfOver()
        assertTrue(locked)
        assertEquals(8, reports.last().bootCount)
        assertEquals(true, reports.last().locked)
    }

    /** Breaks if the date counts. */
    @Test
    fun `changing the date changes nothing`() {
        lock()
        opening().open(Choice.MINUTES_15)
        clock = clock.plusYears(1)
        opening().lockIfOver()
        assertFalse(locked)
        clock = clock.minusYears(2)
        elapsed += 15 * 60_000L
        opening().lockIfOver()
        assertTrue(locked)
    }

    /** Breaks if a damaged record leaves the phone open. */
    @Test
    fun `a record that can't be read locks the phone`() {
        context.getSharedPreferences("osra_pin_open", Context.MODE_PRIVATE).edit().putString("opening", "?").commit()
        opening().lockIfOver()
        assertTrue(locked)
        assertEquals(Stored.Nothing, PinOpenStore.stored(context))
        assertTrue("without an id there is nothing to report", reports.isEmpty())
    }

    /** Breaks if bedtime stays off for the night, or if the phone locks by hand for a bedtime. */
    @Test
    fun `bedtime comes back while its night still runs`() {
        clock = clock.withHour(22)
        opening().open(Choice.MINUTES_15)
        assertEquals(night, BedtimeLockOverrideStore.suppressedWindowId(context))
        pass(15)
        opening().lockIfOver()
        assertNull(BedtimeLockOverrideStore.suppressedWindowId(context))
        assertFalse("bedtime locks by its own rule", locked)
        assertEquals(true, reports.last().locked)
    }

    /** Breaks if parents read "locked again" about a phone that stays open in the morning. */
    @Test
    fun `a bedtime that is over does not come back`() {
        clock = clock.plusDays(1).withHour(6).withMinute(50)
        opening().open(Choice.MINUTES_15)
        pass(15)
        opening().lockIfOver()
        assertFalse(locked)
        assertEquals(false, reports.last().locked)
    }

    /** Breaks if a restart before the rules are read leaves the rest of the night without bedtime. */
    @Test
    fun `bedtime also comes back while the rules are not read yet`() {
        clock = clock.withHour(22)
        opening().open(Choice.HOUR_1)
        ruleSet = null
        boot = 8
        opening().lockIfOver()
        assertNull(BedtimeLockOverrideStore.suppressedWindowId(context))
        assertEquals(true, reports.last().locked)
    }

    /** Breaks if paused internet is forgotten on either side. */
    @Test
    fun `paused internet ends and comes back`() {
        lock()
        internetPaused = true
        opening().open(Choice.MINUTES_15)
        assertFalse(internetPaused)
        pass(15)
        opening().lockIfOver()
        assertTrue(internetPaused && locked)
    }

    /** Breaks if the old Lock comes back over a parent's Unlock, or if the server hears of an end that never came. */
    @Test
    fun `a parent's unlock keeps the phone open`() {
        lock()
        opening().open(Choice.MINUTES_15)
        opening().onCommand("unlock")
        pass(60)
        opening().lockIfOver()
        assertFalse(locked)
        assertEquals(1, reports.size)
    }

    /** Breaks if the time runs on under a new Lock, or if tonight's bedtime stays off after it. */
    @Test
    fun `a parent's lock ends the time and brings bedtime back`() {
        clock = clock.withHour(22)
        opening().open(Choice.HOUR_1)
        opening().onCommand("lock")
        lock()
        assertNull(opening().remainingMs())
        assertNull(BedtimeLockOverrideStore.suppressedWindowId(context))
        assertEquals(1, reports.size)
    }

    /** Breaks if bedtime starts during the time, a parent enters the PIN again, and the first Lock is lost. */
    @Test
    fun `a second choice keeps what the first one ended`() {
        clock = clock.withHour(20).withMinute(55)
        lock()
        opening().open(Choice.HOUR_1)
        pass(10) // 21:05, bedtime has locked the phone
        opening().open(Choice.MINUTES_15)
        assertEquals(night, BedtimeLockOverrideStore.suppressedWindowId(context))
        pass(14)
        opening().lockIfOver()
        assertFalse(locked)
        pass(1)
        opening().lockIfOver()
        assertTrue(locked)
        assertNull(BedtimeLockOverrideStore.suppressedWindowId(context))
    }

    /** Breaks if an ended protection locks the phone again. */
    @Test
    fun `nothing comes back after protection ended`() {
        lock()
        opening().open(Choice.MINUTES_15)
        opening().forget()
        pass(60)
        opening().lockIfOver()
        assertFalse(locked)
        assertEquals("the parents still hear of the PIN", 1, reports.size)
    }

    /** Breaks if the Parent app goes on saying "open until" after a wind-down has locked the phone. */
    @Test
    fun `a wind-down ends the time early and says so`() {
        lock()
        opening().open(Choice.HOUR_1)
        opening().lockIfOver(early = true)
        assertTrue(locked)
        assertEquals(true, reports.last().locked)
        done.clear()
        opening().lockIfOver(early = true)
        assertTrue("without a time there is nothing to end", done.isEmpty())
    }
}
