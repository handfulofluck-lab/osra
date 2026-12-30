package com.familyshield.agent.enforcement

import com.familyshield.agent.enforcement.PinOpenTime.Choice
import com.familyshield.agent.enforcement.PinOpenTime.Ended
import com.familyshield.agent.enforcement.PinOpenTime.Stored
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** osra#2248: how long a phone stays open after the parent PIN, and what comes back. Each row names what breaks it. */
class PinOpenTimeTest {

    private val minute = 60_000L
    private val start = 5_000_000L
    private val boot = 41
    private val night = "2026-12-25|21:00-07:00"
    private val all = Ended(lock = true, internetPause = true, bedtimeWindow = night)
    private val nothing = Ended(lock = false, internetPause = false, bedtimeWindow = null)

    private fun running(choice: Choice = Choice.MINUTES_15, ended: Ended = all, bootCount: Int? = boot) =
        Stored.Running(PinOpenTime.opening(choice, "id-1", ended, start, bootCount)!!)

    /** Breaks if "until a parent locks it again" moves up: Ahmed wants it last. */
    @Test
    fun `three choices in the order of the buttons`() {
        assertEquals(listOf(15, 60, null), Choice.values().map { it.minutes })
        assertNull(PinOpenTime.opening(Choice.UNTIL_LOCKED, "id-1", all, start, boot))
    }

    /** Breaks if the minutes are counted wrong or the end itself still counts as open. */
    @Test
    fun `open until the last millisecond, then over`() {
        for ((choice, minutes) in listOf(Choice.MINUTES_15 to 15, Choice.HOUR_1 to 60)) {
            val end = start + minutes * minute
            assertFalse(PinOpenTime.isOver(running(choice), start, boot))
            assertFalse(PinOpenTime.isOver(running(choice), end - 1, boot))
            assertEquals(1L, PinOpenTime.remainingMs(running(choice).opening, end - 1, boot))
            assertTrue(PinOpenTime.isOver(running(choice), end, boot))
            assertTrue(PinOpenTime.isOver(running(choice), end + 600 * minute, boot))
        }
    }

    /** Breaks if only the clock is compared: some time after a restart it is higher than the stored value again. */
    @Test
    fun `a restart ends the time`() {
        assertTrue(PinOpenTime.isOver(running(), start + minute, boot + 1))
        assertTrue(PinOpenTime.isOver(running(), 1_000L, boot + 1))
    }

    /** Breaks if a clock that ran backwards, or a boot nobody can tell, counts as time left. */
    @Test
    fun `a clock that cannot be trusted ends the time`() {
        assertTrue(PinOpenTime.isOver(running(), start - 1, boot))
        assertTrue(PinOpenTime.isOver(running(), start + minute, null))
        assertTrue(PinOpenTime.isOver(running(bootCount = null), start + minute, null))
        assertTrue(PinOpenTime.isOver(running(bootCount = null), start + minute, boot))
    }

    /** Breaks if a damaged record is read as "no record": the phone would stay open for good. */
    @Test
    fun `a record that cannot be read locks`() {
        val good = PinOpenTime.encode(running().opening)
        val damaged = listOf(
            "", "1", "locked", good.dropLast(night.length + 1), good.replaceFirst("1|", "2|"),
            good.replace("|15|", "|45|"), good.replace("|15|", "||"), good.replace("$start", "x"),
            good.replace("$start", "-$start"), good.replace("|1|1|", "|1|?|"), good.replace("id-1", ""),
        )
        for (raw in damaged) {
            assertEquals(raw, Stored.Unreadable, PinOpenTime.decode(raw))
            assertTrue(raw, PinOpenTime.isOver(PinOpenTime.decode(raw), start, boot))
        }
        assertTrue(PinOpenTime.comesBack(Stored.Unreadable, null).lock)
    }

    /** Breaks if a phone that nobody opened with the PIN is locked. */
    @Test
    fun `no record, nothing happens`() {
        assertEquals(Stored.Nothing, PinOpenTime.decode(null))
        assertFalse(PinOpenTime.isOver(Stored.Nothing, start, null))
        assertEquals(nothing, PinOpenTime.comesBack(Stored.Nothing, night))
    }

    /** Breaks if a field is lost on the way, first of all the `|` inside the bedtime id. */
    @Test
    fun `what is stored is read back the same`() {
        for (ended in listOf(all, nothing, all.copy(lock = false), all.copy(internetPause = false), all.copy(bedtimeWindow = null))) {
            for (count in listOf(boot, null)) {
                val stored = running(Choice.HOUR_1, ended, count)
                assertEquals(stored, PinOpenTime.decode(PinOpenTime.encode(stored.opening)))
            }
        }
    }

    /** Breaks if something comes back that the PIN did not end, or if a bedtime that is over does. */
    @Test
    fun `what the PIN ended comes back if it still applies`() {
        assertEquals(all, PinOpenTime.comesBack(running(), night))
        assertEquals(all.copy(bedtimeWindow = null), PinOpenTime.comesBack(running(), null))
        assertEquals(all.copy(bedtimeWindow = null), PinOpenTime.comesBack(running(), "2026-12-25|22:00-07:00"))
        val lockOnly = Ended(lock = true, internetPause = false, bedtimeWindow = null)
        assertEquals(lockOnly, PinOpenTime.comesBack(running(ended = lockOnly), night))
    }

    /** Breaks if the server hears "locked" for a phone that stays open, or the other way round. */
    @Test
    fun `the report says whether anything came back`() {
        val bedtimeOnly = running(ended = nothing.copy(bedtimeWindow = night))
        assertTrue(PinOpenTime.isAnythingBack(PinOpenTime.comesBack(bedtimeOnly, night)))
        assertFalse(PinOpenTime.isAnythingBack(PinOpenTime.comesBack(bedtimeOnly, null)))
    }

    /** Breaks if the old Lock comes back after a parent opened the phone for good. */
    @Test
    fun `unlock and resume end the time and keep the phone open`() {
        for (type in listOf("unlock", "resume")) {
            assertEquals(PinOpenTime.AfterCommand(Stored.Nothing, null), PinOpenTime.afterCommand(type, running()))
        }
    }

    /** Breaks if a later Unlock leads into a night without bedtime, or if the old time runs on under the new Lock. */
    @Test
    fun `a new lock ends the time and brings bedtime back`() {
        assertEquals(PinOpenTime.AfterCommand(Stored.Nothing, night), PinOpenTime.afterCommand("lock", running()))
        assertEquals(PinOpenTime.AfterCommand(Stored.Nothing, null), PinOpenTime.afterCommand("lock", Stored.Nothing))
        assertEquals(PinOpenTime.AfterCommand(Stored.Nothing, null), PinOpenTime.afterCommand("lock", Stored.Unreadable))
    }

    /** Breaks if an internet command stops the time, or if the old pause comes back over the parent's newer word. */
    @Test
    fun `the internet commands decide only about the internet`() {
        for (type in listOf("pause_internet", "resume_internet")) {
            val after = PinOpenTime.afterCommand(type, running())
            assertEquals(running(ended = all.copy(internetPause = false)), after.stored)
            assertEquals(Stored.Unreadable, PinOpenTime.afterCommand(type, Stored.Unreadable).stored)
        }
    }

    /** Breaks if ringing or finding the phone changes how long it stays open. */
    @Test
    fun `other commands leave the time alone`() {
        for (type in listOf("ring", "stop_ring", "locate_now", "rules_updated", "sos_clear", "bonus_time", "wind_down", "")) {
            assertEquals(type, PinOpenTime.AfterCommand(running(), null), PinOpenTime.afterCommand(type, running()))
        }
    }

    /** Breaks if a restart is reported as "just now": the server would let newer commands of the parent expire. */
    @Test
    fun `a report says how long ago, or nothing after a restart`() {
        assertEquals(90_000L, PinOpenTime.passedMs(start, boot, start + 90_000L, boot))
        assertEquals(0L, PinOpenTime.passedMs(start, boot, start, boot))
        assertNull(PinOpenTime.passedMs(start, boot, start + 90_000L, boot + 1))
        assertNull(PinOpenTime.passedMs(start, boot, start - 1, boot))
        assertNull(PinOpenTime.passedMs(start, null, start + 1, null))
    }
}
