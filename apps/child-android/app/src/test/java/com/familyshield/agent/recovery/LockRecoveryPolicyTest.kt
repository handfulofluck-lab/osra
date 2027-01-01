package com.familyshield.agent.recovery

import com.familyshield.agent.enforcement.CallAudioMode
import com.familyshield.agent.enforcement.IncomingRingWindow
import com.familyshield.agent.recovery.LockRecoveryPolicy.Action
import com.familyshield.agent.sos.SosOpening
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/** Background recovery uses the same exceptions for Lock as the accessibility service. Each row fails without its rule. */
class LockRecoveryPolicyTest {

    private val locked = LockRecoveryPolicy.State(
        lockActive = true,
        lockShowing = false,
        sosOpen = false,
        serviceRunning = false,
        pinShowing = false,
        ringing = false,
        callRunning = false,
        sinceEmergencyDialerMs = null,
    )

    private fun decide(state: LockRecoveryPolicy.State) = LockRecoveryPolicy.decide(state)

    @Test
    fun `a lock with nothing in the way is started`() = assertEquals(Action.START, decide(locked))

    @Test
    fun `no lock in force starts nothing`() = assertEquals(Action.NOTHING, decide(locked.copy(lockActive = false)))

    @Test
    fun `Lock on screen is left alone, with the service and without it`() {
        assertEquals(Action.NOTHING, decide(locked.copy(lockShowing = true)))
        assertEquals(Action.NOTHING, decide(locked.copy(lockShowing = true, serviceRunning = true)))
    }

    @Test
    fun `SOS comes before the service is asked`() {
        assertEquals(Action.WAIT, decide(locked.copy(sosOpen = true)))
        assertEquals(Action.WAIT, decide(locked.copy(sosOpen = true, serviceRunning = true)))
    }

    @Test
    fun `the running service decides everything else`() {
        assertEquals(Action.ASK_SERVICE, decide(locked.copy(serviceRunning = true)))
        assertEquals(Action.ASK_SERVICE, decide(locked.copy(serviceRunning = true, callRunning = true)))
    }

    @Test
    fun `without the service the PIN screen, a ring and a call hold Lock back`() {
        assertEquals(Action.WAIT, decide(locked.copy(pinShowing = true)))
        assertEquals(Action.WAIT, decide(locked.copy(ringing = true)))
        assertEquals(Action.WAIT, decide(locked.copy(callRunning = true)))
    }

    @Test
    fun `a ring counts only when a real call is known to own it`() {
        // Mutant: counting every ring tone mode would let any app that sets it keep Lock away.
        fun ringOwnedBy(known: Boolean) = locked.copy(
            ringing = IncomingRingWindow.isRinging(CallAudioMode.RINGTONE, nowMs = 1_000L, ringUntilMs = 0L, trustedRingOwner = known),
        )
        assertEquals(Action.WAIT, decide(ringOwnedBy(known = true)))
        assertEquals(Action.START, decide(ringOwnedBy(known = false)))
    }

    @Test
    fun `a call that becomes active holds Lock back, whoever owned the ring`() {
        // Mutant: deciding once at the ring, or a time limit on the wait, would put Lock over the running call.
        for (ringing in listOf(true, false)) {
            assertEquals(Action.WAIT, decide(locked.copy(ringing = ringing, callRunning = true)))
        }
        assertEquals("the call has ended", Action.START, decide(locked))
    }

    @Test
    fun `the emergency dialer holds Lock back for five minutes, a call for as long as it runs`() {
        val limit = 5L * 60L * 1000L
        assertEquals(Action.WAIT, decide(locked.copy(sinceEmergencyDialerMs = 0)))
        assertEquals(Action.WAIT, decide(locked.copy(sinceEmergencyDialerMs = limit - 1)))
        assertEquals(Action.START, decide(locked.copy(sinceEmergencyDialerMs = limit)))
        assertEquals(Action.WAIT, decide(locked.copy(sinceEmergencyDialerMs = limit * 3, callRunning = true)))
    }

    @Test
    fun `a Lock command waits for SOS, the emergency dialer and a call, also with the service running`() {
        // Mutant: asking the service first would put Lock over SOS, because the command does not go through its rules.
        for (running in listOf(false, true)) {
            val state = locked.copy(serviceRunning = running)
            assertFalse(LockRecoveryPolicy.holdsCommand(state))
            assertTrue(LockRecoveryPolicy.holdsCommand(state.copy(sosOpen = true)))
            assertTrue(LockRecoveryPolicy.holdsCommand(state.copy(callRunning = true)))
            assertTrue(LockRecoveryPolicy.holdsCommand(state.copy(dialerOpening = true)))
            assertTrue(LockRecoveryPolicy.holdsCommand(state.copy(sinceEmergencyDialerMs = 0)))
            assertFalse(LockRecoveryPolicy.holdsCommand(state.copy(sinceEmergencyDialerMs = 5L * 60L * 1000L)))
        }
    }

    @Test
    fun `a Lock command does not wait for the PIN screen or a ring`() {
        assertFalse(LockRecoveryPolicy.holdsCommand(locked.copy(pinShowing = true)))
        assertFalse(LockRecoveryPolicy.holdsCommand(locked.copy(ringing = true)))
    }

    @Test
    fun `a lock held back is looked at again within 30 seconds`() = assertTrue(LockRecoveryPolicy.RECHECK_MS <= 30_000L)

    @Test
    fun `SOS counts from the tap, and an SOS that never opens lets go`() {
        val sos = SosOpening()
        assertFalse(sos.isOpening(1_000))
        sos.asked(1_000)
        assertTrue(sos.isOpening(1_000))
        assertTrue(sos.isOpening(10_999))
        assertFalse(sos.isOpening(11_000))
        sos.asked(20_000)
        sos.started()
        assertFalse("the screen itself reports from here", sos.isOpening(20_001))
    }

    @Test
    fun `a countdown counts while its screen is covered, until SOS is closed or the time is up`() {
        val sos = SosOpening()
        sos.counting(1_000)
        sos.started()
        assertTrue(sos.isCounting(6_000))
        assertFalse(sos.isCounting(31_000))
        sos.counting(40_000)
        sos.closed()
        assertFalse(sos.isCounting(40_001))
    }
}
