package com.familyshield.agent.sos

import java.io.File
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * "Cancel" does nothing in the first second (#2599). Then the countdown goes on, and Lock and our other pages have to
 * keep away from it as before, also while SOS is covered or dark.
 */
class SosCancelTooEarlyTest {
    private val machine = SosStateMachine()
    private val opening = SosOpening()

    private fun tapped(atMs: Long) {
        opening.asked(atMs)
        machine.restart(atMs)
        opening.counting(atMs)
    }

    /** Mutant: end the protection on every tap. */
    @Test
    fun `a tap in the first second changes nothing`() {
        tapped(1_000L)
        opening.leftInTheDark()
        opening.cancelTapped(machine.cancel(1_900L))
        assertTrue(machine.state is SosStateMachine.State.Counting)
        assertTrue(opening.isCounting(1_900L))
        assertTrue(opening.holdsForCountdown(5_900L))
        assertTrue(opening.isOpening(1_900L))
        assertTrue("SOS still comes back after the dark", opening.comesBackWithinMs(2_000L) > 0L)
        assertEquals("and is opened again when Android removed it", SosOpening.Next.OPEN, opening.next(3_000L, visible = false, busy = false))
        assertEquals("the alert still goes out", SosStateMachine.State.Fired, machine.tick(6_000L))
    }

    /** Mutant: never end it. */
    @Test
    fun `a tap after it ends the countdown and what protects it`() {
        tapped(1_000L)
        opening.leftInTheDark()
        opening.cancelTapped(machine.cancel(2_000L))
        assertEquals(SosStateMachine.State.Cancelled, machine.state)
        assertFalse(opening.isCounting(2_000L))
        assertFalse(opening.holdsForCountdown(2_000L))
        assertFalse(opening.isOpening(2_000L))
        assertEquals(0L, opening.comesBackWithinMs(2_000L))
        assertEquals(SosOpening.Next.DONE, opening.next(3_000L, visible = false, busy = false))
    }

    /** Mutant: the button ends the protection by itself, or hands on something else than the answer to the tap. */
    @Test
    fun `the button hands on what the countdown made of the tap`() {
        val screen = listOf("src/main/java", "app/src/main/java")
            .map { File(it, "com/familyshield/agent/sos/SosActivity.kt") }.first { it.exists() }.readText()
        val button = screen.substringAfter("R.string.sos_cancel,").substringBefore("},")
        val tap = button.indexOf("state = machine.cancel(")
        assertTrue(tap >= 0 && button.indexOf("SosActivity.noteCancelTapped(state)") > tap)
        assertFalse(button.contains("closed()"))
        assertTrue(screen.contains("fun noteCancelTapped(state: SosStateMachine.State) = opening.cancelTapped(state)"))
    }

    /** Mutant: tap in a phone test as soon as the countdown shows -> the alert goes out, and the row measures that. */
    @Test
    fun `every phone test waits until Cancel works before it taps it`() {
        val rows = listOf("src/androidTest/java", "app/src/androidTest/java")
            .map { File(it, "com/familyshield/agent/escape") }.first { it.exists() }
        val taps = rows.walk().filter { it.extension == "kt" }.flatMap { file ->
            val lines = file.readLines()
            lines.indices.filter { "tap(R.string.sos_cancel)" in lines[it] }.map { "${file.name}:${it + 1}" to lines[it - 1].trim() }
        }.toList()
        assertTrue("the taps are found", taps.size >= 4)
        for ((place, before) in taps) assertEquals(place, "EscapeTestSupport.awaitSosCancelWorks(device)", before)
    }
}
