package com.familyshield.agent

import com.familyshield.agent.sos.SosStateMachine
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

/** Pure-JVM tests for the Feature #14 SOS countdown state machine (elapsed-ms driven). */
class SosStateMachineTest {

    private val countdownMs = 5_000L

    @Test
    fun `starts idle`() {
        assertTrue(SosStateMachine(countdownMs).state is SosStateMachine.State.Idle)
    }

    @Test
    fun `start begins counting with full remaining`() {
        val machine = SosStateMachine(countdownMs)
        val state = machine.start(nowMs = 100L)
        assertEquals(SosStateMachine.State.Counting(startedAtMs = 100L, remainingMs = countdownMs), state)
    }

    @Test
    fun `tick before deadline stays counting with reduced remaining`() {
        val machine = SosStateMachine(countdownMs)
        machine.start(nowMs = 100L)
        val state = machine.tick(nowMs = 100L + 2_000L)
        assertEquals(SosStateMachine.State.Counting(startedAtMs = 100L, remainingMs = 3_000L), state)
    }

    @Test
    fun `tick at deadline fires`() {
        val machine = SosStateMachine(countdownMs)
        machine.start(nowMs = 100L)
        val state = machine.tick(nowMs = 100L + countdownMs)
        assertTrue(state is SosStateMachine.State.Fired)
    }

    @Test
    fun `tick past deadline fires and stays fired`() {
        val machine = SosStateMachine(countdownMs)
        machine.start(nowMs = 100L)
        machine.tick(nowMs = 100L + countdownMs + 60_000L)
        assertTrue(machine.tick(nowMs = 100L + countdownMs + 120_000L) is SosStateMachine.State.Fired)
    }

    @Test
    fun `cancel during counting moves to cancelled`() {
        val machine = SosStateMachine(countdownMs)
        machine.start(nowMs = 100L)
        machine.tick(nowMs = 1_100L)
        val state = machine.cancel(nowMs = 1_100L)
        assertTrue(state is SosStateMachine.State.Cancelled)
    }

    @Test
    fun `cancelled countdown can be re-armed`() {
        val machine = SosStateMachine(countdownMs)
        machine.start(nowMs = 100L)
        machine.cancel(nowMs = 2_000L)
        val state = machine.start(nowMs = 2_100L)
        assertEquals(SosStateMachine.State.Counting(startedAtMs = 2_100L, remainingMs = countdownMs), state)
    }

    /** Ahmed on #2599: the second of two quick taps on SOS can land on "Cancel". Mutant: cancel at any time. */
    @Test
    fun `cancel does nothing in the first second and works after it`() {
        val machine = SosStateMachine(countdownMs)
        machine.start(nowMs = 100L)
        assertTrue("0.9 s", machine.cancel(nowMs = 1_000L) is SosStateMachine.State.Counting)
        assertTrue("the SOS still goes out", machine.tick(nowMs = 100L + countdownMs) is SosStateMachine.State.Fired)

        machine.restart(nowMs = 8_000L)
        assertTrue("a new countdown waits again", machine.cancel(nowMs = 8_900L) is SosStateMachine.State.Counting)
        assertTrue("1.1 s", machine.cancel(nowMs = 9_100L) is SosStateMachine.State.Cancelled)
        assertTrue("nothing goes out", machine.tick(nowMs = 8_000L + countdownMs) is SosStateMachine.State.Cancelled)
    }

    @Test
    fun `cancel while idle is a no-op`() {
        val machine = SosStateMachine(countdownMs)
        assertTrue(machine.cancel(nowMs = 9_999L) is SosStateMachine.State.Idle)
    }

    @Test
    fun `tick while idle is a no-op`() {
        val machine = SosStateMachine(countdownMs)
        assertTrue(machine.tick(nowMs = 999L) is SosStateMachine.State.Idle)
    }

    @Test
    fun `start while counting is a no-op keeping original start`() {
        val machine = SosStateMachine(countdownMs)
        machine.start(nowMs = 100L)
        val state = machine.start(nowMs = 999L)
        assertEquals(SosStateMachine.State.Counting(startedAtMs = 100L, remainingMs = countdownMs), state)
    }

    @Test
    fun `start after fired is a no-op`() {
        val machine = SosStateMachine(countdownMs)
        machine.start(nowMs = 100L)
        machine.tick(nowMs = 100L + countdownMs)
        assertTrue(machine.start(nowMs = 999L) is SosStateMachine.State.Fired)
    }

    @Test
    fun `reset returns to idle and allows a new countdown`() {
        val machine = SosStateMachine(countdownMs)
        machine.start(nowMs = 100L)
        machine.tick(nowMs = 100L + countdownMs)
        assertTrue(machine.reset() is SosStateMachine.State.Idle)
        val state = machine.start(nowMs = 500L)
        assertEquals(SosStateMachine.State.Counting(startedAtMs = 500L, remainingMs = countdownMs), state)
    }

    @Test
    fun `new SOS intent restarts a completed countdown`() {
        val machine = SosStateMachine(countdownMs)
        machine.start(100L)
        machine.tick(100L + countdownMs)
        assertEquals(SosStateMachine.State.Counting(8_000L, countdownMs), machine.restart(8_000L))
        assertTrue(machine.tick(8_000L + countdownMs - 1) is SosStateMachine.State.Counting)
        assertTrue(machine.tick(8_000L + countdownMs) is SosStateMachine.State.Fired)
    }

    @Test
    fun `remaining never goes negative before firing`() {
        val machine = SosStateMachine(countdownMs)
        machine.start(nowMs = 0L)
        val state = machine.tick(nowMs = countdownMs - 1)
        assertEquals(1L, (state as SosStateMachine.State.Counting).remainingMs)
    }

    @Test
    fun `the number the child reads goes from 5 to 1, never 0`() {
        fun shown(remainingMs: Long) = SosStateMachine.State.Counting(0L, remainingMs).secondsLeft
        assertEquals(listOf(5L, 5L, 4L, 1L, 1L), listOf(5_000L, 4_001L, 4_000L, 1_000L, 1L).map(::shown))
    }
}
