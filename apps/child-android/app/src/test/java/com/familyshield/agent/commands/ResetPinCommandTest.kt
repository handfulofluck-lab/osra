package com.familyshield.agent.commands

import com.familyshield.agent.security.ParentPinStore.SetPrehashedResult
import java.io.File
import java.time.Instant
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/** #1108: `reset_pin` reaches the store only when it is identified, dated and still alive, and acks what the store did. */
class ResetPinCommandTest {

    private val issued = "2026-12-23T08:00:00.123Z"
    private val expires = "2026-12-23T08:15:00.123Z"
    private val inTime = Instant.parse("2026-12-23T08:01:00Z")

    private val stored = mutableListOf<Triple<String?, String, Long>>()
    private var notices = 0

    private fun run(
        result: SetPrehashedResult = SetPrehashedResult.STORED,
        data: Map<String, String> = mapOf("pinHash" to "h"),
        id: String? = "c1",
        issuedAt: String? = issued,
        expiresAt: String? = expires,
        now: Instant = inTime,
        notice: () -> Unit = { notices++ },
    ) = ResetPinCommand.apply(data, id, issuedAt, expiresAt, now, { h, i, t -> stored += Triple(h, i, t); result }, notice)

    @Test
    fun `a stored reset is acked ok and the child is told once`() {
        assertEquals(CommandOutcome.Applied(), run())
        assertEquals(listOf(Triple("h", "c1", Instant.parse(issued).toEpochMilli())), stored)
        assertEquals(1, notices)
    }

    @Test
    fun `a repeat of an applied reset is acked ok without a second notice`() {
        assertEquals(CommandOutcome.Applied(), run(SetPrehashedResult.ALREADY_APPLIED))
        assertEquals(0, notices)
    }

    @Test
    fun `a notice that cannot be shown does not turn a changed PIN into a failure`() {
        assertEquals(CommandOutcome.Applied(), run(notice = { throw SecurityException("notifications") }))
    }

    @Test
    fun `what the store refuses is a failed ack with its own reason, and no notice`() {
        val reasons = mapOf(
            SetPrehashedResult.INVALID_SHAPE to "invalid_pin_hash",
            SetPrehashedResult.WRITE_FAILED to "pin_write_failed",
            SetPrehashedResult.OUTDATED to "command_outdated",
        )
        for ((result, reason) in reasons) assertEquals(CommandOutcome.Refused(reason), run(result))
        assertEquals(0, notices)
    }

    @Test
    fun `a missing hash reaches the store as null, which refuses it`() {
        run(SetPrehashedResult.INVALID_SHAPE, data = emptyMap())
        assertEquals(null, stored.single().first)
    }

    @Test
    fun `a command that cannot be identified or dated never reaches the store`() {
        for (outcome in listOf(
            run(id = null), run(id = " "), run(issuedAt = null), run(issuedAt = "yesterday"),
            run(expiresAt = null), run(expiresAt = ""),
        )) assertEquals(CommandOutcome.Refused("invalid_command"), outcome)
        assertTrue(stored.isEmpty())
    }

    @Test
    fun `an expired reset never reaches the store, from the very instant it expires`() {
        val end = Instant.parse(expires)
        assertEquals(CommandOutcome.Refused("command_expired"), run(now = end))
        assertTrue(stored.isEmpty())
        assertEquals(CommandOutcome.Applied(), run(now = end.minusMillis(1)))
    }

    @Test
    fun `both pollers hand over the expiry, and the notice offers no PIN choice`() {
        val base = "app/src/main/java/com/familyshield/agent/"
        val poller = source(base + "commands/CommandPoller.kt")
        assertTrue("CommandPoller", poller.contains("expiresAtIso = command.expiresAt, serverClock = serverClock"))
        assertTrue("CommandPoller", poller.contains("ServerClock.from(response.headers())"))
        assertTrue(
            "ForegroundCommandHost routes foreground polls through CommandPoller",
            source(base + "services/ForegroundCommandHost.kt").contains("commandPoller.pollOnceWithCadence("),
        )
        val dispatcher = source(base + "commands/CommandDispatcher.kt")
        assertTrue(dispatcher.contains("now = serverClock?.now() ?: Instant.now(),\n                store = { hash, id, issuedAtMs ->\n                    parentPin.setPrehashed("))
        val notice = dispatcher.substringAfter("private fun postPinResetNotification()").substringBefore("private fun ")
        assertTrue(notice.contains("R.string.pin_reset_notice"))
        assertFalse("nothing to tap through to: the child phone never resets the PIN itself", notice.contains("PendingIntent"))
    }

    private fun source(relative: String): String {
        var dir: File? = File(System.getProperty("user.dir")).absoluteFile
        while (dir != null) {
            File(dir, relative).takeIf { it.isFile }?.let { return it.readText() }
            dir = dir.parentFile
        }
        throw AssertionError("could not find $relative")
    }
}
