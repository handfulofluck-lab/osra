package com.familyshield.agent.comms

import android.provider.CallLog
import org.junit.Assert.assertEquals
import org.junit.Test

/** #863: the list of calls tells a parent who called whom. Mutant: swap two directions. */
class CallDirectionTest {
    @Test
    fun `a call keeps the direction the phone wrote down`() {
        assertEquals("outgoing", CommsLogger.callDirection(CallLog.Calls.OUTGOING_TYPE))
        assertEquals("incoming", CommsLogger.callDirection(CallLog.Calls.INCOMING_TYPE))
        assertEquals("missed", CommsLogger.callDirection(CallLog.Calls.MISSED_TYPE))
    }

    @Test
    fun `a rejected or unknown kind is never shown as an answered one`() {
        for (type in listOf(CallLog.Calls.REJECTED_TYPE, CallLog.Calls.BLOCKED_TYPE, CallLog.Calls.VOICEMAIL_TYPE, 0, 99)) {
            assertEquals("type $type", "other", CommsLogger.callDirection(type))
        }
    }
}
