package com.familyshield.agent.commands

import com.familyshield.agent.security.ParentPinStore.SetPrehashedResult
import java.time.Instant
import okhttp3.Headers.Companion.headersOf
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

/** #1108: a PIN reset lives 15 minutes by the server's clock, whatever the child's phone thinks the date is. */
class ServerClockTest {
    private val answered = Instant.parse("2026-12-27T08:00:00Z")
    private val answer = headersOf("Date", "Sun, 27 Dec 2026 08:00:00 GMT")

    @Test
    fun `it starts at the answer's date and runs on with the phone's running clock`() {
        val clock = ServerClock.from(answer, elapsedMs = 5_000)!!
        assertEquals(answered, clock.now(elapsedMs = 5_000))
        assertEquals(answered.plusSeconds(90), clock.now(elapsedMs = 95_000))
        assertEquals("never before the answer", answered, clock.now(elapsedMs = 1_000))
    }

    @Test
    fun `an answer without a readable date gives no clock`() {
        assertNull(ServerClock.from(headersOf(), elapsedMs = 0))
        assertNull(ServerClock.from(headersOf("Date", "yesterday"), elapsedMs = 0))
    }

    @Test
    fun `a reset is taken until its last moment by that clock and refused from then on`() {
        val clock = ServerClock.from(answer, elapsedMs = 0)!!
        fun reset(elapsedMs: Long) = ResetPinCommand.apply(
            data = mapOf("pinHash" to "h"),
            commandId = "c1",
            issuedAtIso = "2026-12-27T07:59:00Z",
            expiresAtIso = "2026-12-27T08:14:00Z",
            now = clock.now(elapsedMs),
            store = { _, _, _ -> SetPrehashedResult.STORED },
            onStored = {},
        )
        assertEquals(CommandOutcome.Applied(), reset(14 * 60_000L - 1))
        assertEquals(CommandOutcome.Refused("command_expired"), reset(14 * 60_000L))
    }
}
