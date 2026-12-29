package com.familyshield.agent.data

import android.app.Application
import android.content.Context
import kotlin.random.Random
import org.junit.Assert.assertEquals
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment
import org.robolectric.annotation.Config

/** ADR-0094 §3: the time that passed is what counts, whatever the date and the phone's start counter say. */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [34], application = Application::class)
class WaitingClockTest {
    private inner class Phone(var elapsed: Long = 60_000L, var boot: Int = 7, var readable: Boolean = true) {
        private val store = RuntimeEnvironment.getApplication().getSharedPreferences("clock_test", Context.MODE_PRIVATE).also { it.edit().clear().commit() }
        var date = 1_798_000_000_000L
        var passed = 0L
        var clock = newClock()
        private val first = clock.now()
        val age get() = clock.now() - first

        private fun newClock() = WaitingClock(store, { elapsed }, { boot.takeIf { readable } }, { date })

        fun passes(ms: Long) {
            elapsed += ms
            date += ms
            passed += ms
        }

        /** Off for [offMs], and the app reads the clock for the first time [firstReadAfter] after the start. */
        fun restart(offMs: Long, firstReadAfter: Long) {
            boot += 1
            elapsed = firstReadAfter
            date += offMs + firstReadAfter
            passed += offMs + firstReadAfter
            killApp()
        }

        fun killApp() { clock = newClock() }

        fun moveDate(ms: Long, told: Boolean = true) {
            date += ms
            if (told) clock.onDateChanged()
        }
    }

    @Test
    fun `a restart whose first reading comes after the old running time, with every kind of counter`() {
        // Codex on osra#2348: 60 s running, then seven days, first reading 90 s after the start.
        for ((before, after) in listOf(true to true, true to false, false to true, false to false)) {
            val phone = Phone(readable = before)
            phone.readable = after
            phone.restart(offMs = WaitingData.MAX_AGE_MS - 90_000, firstReadAfter = 90_000)
            assertEquals("$before to $after", WaitingData.MAX_AGE_MS, phone.age)
        }
    }

    @Test
    fun `an unreadable counter and another date make nothing older while the app runs`() {
        for (told in listOf(true, false)) for (days in listOf(30, -30)) {
            val phone = Phone()
            phone.readable = false
            phone.passes(HOUR)
            phone.moveDate(days * DAY, told)
            assertEquals("$days $told", HOUR, phone.age)
        }
    }

    @Test
    fun `seven, unreadable, eight counts the time off once`() {
        for (killed in listOf(true, false)) {
            val phone = Phone()
            phone.readable = false
            phone.restart(offMs = 3 * DAY, firstReadAfter = 90_000)
            assertEquals(3 * DAY + 90_000, phone.age)
            phone.passes(HOUR)
            if (killed) phone.killApp()
            phone.readable = true
            assertEquals("app killed: $killed", phone.passed, phone.age)
            phone.killApp()
            assertEquals(phone.passed, phone.age)
        }
    }

    @Test
    fun `the readable counter finds a restart that the date hid`() {
        // The battery was empty and the date came back too early, so the unreadable counter looked like the same start.
        val phone = Phone()
        phone.readable = false
        phone.restart(offMs = 3 * DAY, firstReadAfter = 90_000)
        phone.date -= 3 * DAY + HOUR
        assertEquals(30_000, phone.age)
        phone.moveDate(3 * DAY + HOUR)
        phone.readable = true
        phone.passes(HOUR)
        assertEquals("since the start at least", 90_000 + HOUR, phone.age)
    }

    @Test
    fun `a date changed with an unreadable counter is no time off when the counter is back`() {
        val phone = Phone()
        phone.readable = false
        phone.passes(HOUR)
        phone.moveDate(30 * DAY)
        phone.restart(offMs = 2 * DAY, firstReadAfter = 2 * HOUR)
        phone.readable = true
        assertEquals(phone.passed, phone.age)
    }

    @Test
    fun `a date changed by exactly one second is stored when the phone tells it`() {
        for (moved in listOf(1_000L, -1_000L, 1L)) {
            val phone = Phone()
            phone.passes(HOUR)
            phone.clock.now()
            phone.moveDate(moved)
            phone.restart(offMs = WaitingData.MAX_AGE_MS - HOUR - 11_000, firstReadAfter = 10_000)
            assertEquals("$moved", WaitingData.MAX_AGE_MS - 1_000, phone.age)
        }
    }

    @Test
    fun `force-stopped and eight days ahead, with a readable counter nothing gets older`() {
        val phone = Phone()
        phone.passes(HOUR)
        phone.moveDate(8 * DAY, told = false)
        phone.killApp()
        assertEquals(HOUR, phone.age)
    }

    @Test
    fun `force-stopped and eight days ahead, without a counter it counts as a restart`() {
        // Decided by Ahmed and the lead: rather too old too early than longer on the phone than families are told.
        for (before in listOf(true, false)) {
            val phone = Phone(readable = before)
            phone.readable = false
            phone.passes(HOUR)
            phone.moveDate(8 * DAY, told = false)
            phone.killApp()
            assertEquals(HOUR + 8 * DAY, phone.age)
        }
    }

    @Test
    fun `whatever happens in whatever order, the clock shows the time that passed`() {
        val random = Random(2348)
        repeat(3_000) { run ->
            val phone = Phone(elapsed = random.nextLong(1_000, DAY), readable = random.nextBoolean())
            val story = StringBuilder()
            repeat(12) {
                phone.readable = random.nextInt(3) > 0
                when (random.nextInt(5)) {
                    0 -> random.nextLong(1, 2 * DAY).let { phone.passes(it); story.append(" passes $it") }
                    1 -> { phone.clock.now(); phone.killApp(); story.append(" killed") }
                    2 -> {
                        // As on a real phone, the app reads the clock at least every few minutes before it goes off.
                        phone.clock.now()
                        val off = random.nextLong(1, 3 * DAY)
                        val read = random.nextLong(1, 2 * HOUR)
                        phone.restart(off, read)
                        story.append(" off $off read after $read")
                    }
                    else -> random.nextLong(-40 * DAY, 40 * DAY).let { phone.clock.now(); phone.moveDate(it); story.append(" date $it") }
                }
                story.append(if (phone.readable) "" else "?")
                assertEquals("run $run:$story", phone.passed, phone.age)
            }
        }
    }

    private companion object {
        const val HOUR = 3_600_000L
        const val DAY = 24 * HOUR
    }
}
