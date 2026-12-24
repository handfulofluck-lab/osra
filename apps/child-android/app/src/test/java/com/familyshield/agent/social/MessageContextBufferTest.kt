package com.familyshield.agent.social

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * JVM tests for #1305 item 7 / ADR-0051 ([MessageContextBuffer] implementing Codex's [StagedChatLineSink]):
 * - Zero context emitted prior to an opaque concerning receipt.
 * - Up to 3 before + 3 after redacted lines strictly within the exact [ConversationScope].
 * - Closes after the 3rd later line OR 10 minutes (monotonic elapsed ms), whichever comes first.
 * - Missing or expired receipts discard silently.
 * - Drops buffered context and pending windows immediately on [MessageContextBuffer.onScopeInvalidated],
 *   app disable ([MessageContextBuffer.retainOnlyPackages]), or full invalidation ([MessageContextBuffer.onAllInvalidated]).
 */
class MessageContextBufferTest {

    private val scopeA = ConversationScope(
        pairingGeneration = "gen-1",
        appPackage = "com.whatsapp",
        verifiedChatKey = "chat-key-a",
    )
    private val scopeB = ConversationScope(
        pairingGeneration = "gen-1",
        appPackage = "com.whatsapp",
        verifiedChatKey = "chat-key-b",
    )

    private fun line(
        scope: ConversationScope,
        id: String,
        elapsedMs: Long,
        direction: Direction,
        text: String,
    ) = StagedChatLine(
        scope = scope,
        occurrenceId = id,
        observedAtElapsedMs = elapsedMs,
        direction = direction,
        redactedText = text,
    )

    // Mutant: emitting any upload on benign onLine calls or returning >3 before lines fails this test.
    @Test
    fun `emits zero context before concerning receipt and returns at most 3 before lines on receipt`() {
        val uploads = mutableListOf<MessageContextBuffer.ContextUpload>()
        val buf = MessageContextBuffer(onUpload = { uploads += it })

        buf.onLine(line(scopeA, "occ-1", 1_000L, Direction.INBOUND, "line 1"))
        buf.onLine(line(scopeA, "occ-2", 2_000L, Direction.OUTBOUND, "line 2"))
        buf.onLine(line(scopeA, "occ-3", 3_000L, Direction.INBOUND, "line 3"))
        buf.onLine(line(scopeA, "occ-4", 4_000L, Direction.OUTBOUND, "line 4"))
        buf.onLine(line(scopeA, "occ-5", 5_000L, Direction.INBOUND, "flagged line 5"))

        // Zero context leaves before the server issues a concerning receipt.
        assertTrue(uploads.isEmpty())
        assertEquals(0, buf.pendingWindowCount)

        // Missing/blank receipt discards silently.
        assertNull(buf.onConcerningReceipt("occ-5", null, 5_500L))
        assertNull(buf.onConcerningReceipt("occ-5", "   ", 5_500L))
        assertEquals(0, buf.pendingWindowCount)

        // Accepted concerning receipt returns exact last 3 before lines (lines 2, 3, 4) with directions.
        val initial = buf.onConcerningReceipt("occ-5", "v1.receipt.aaa", 5_500L)
        assertNotNull(initial)
        assertEquals("v1.receipt.aaa", initial!!.receipt)
        assertEquals(listOf("line 2", "line 3", "line 4"), initial.before.map { it.text })
        assertEquals(
            listOf(Direction.OUTBOUND, Direction.INBOUND, Direction.OUTBOUND),
            initial.before.map { it.direction },
        )
        assertTrue(initial.after.isEmpty())
        assertFalse(initial.closed)
        assertEquals(1, buf.pendingWindowCount)
    }

    // Mutant: leaking lines across ConversationScopes or failing to close after 3 after-lines fails this test.
    @Test
    fun `collects at most 3 subsequent lines from exact scope then closes`() {
        val buf = MessageContextBuffer()
        buf.onLine(line(scopeA, "occ-0", 9_000L, Direction.INBOUND, "before 1"))
        buf.onLine(line(scopeA, "occ-flag", 10_000L, Direction.INBOUND, "flagged"))
        val init = buf.onConcerningReceipt("occ-flag", "v1.receipt.bbb", 11_000L)
        assertNotNull(init)

        // Different verifiedChatKey in same app MUST NOT enter scopeA's window.
        assertTrue(buf.recordLine(line(scopeB, "occ-other", 12_000L, Direction.INBOUND, "other chat")).isEmpty())

        val u1 = buf.recordLine(line(scopeA, "occ-a1", 13_000L, Direction.OUTBOUND, "after 1"))
        assertEquals(1, u1.size)
        assertEquals(listOf("after 1"), u1[0].after.map { it.text })
        assertFalse(u1[0].closed)

        val u2 = buf.recordLine(line(scopeA, "occ-a2", 14_000L, Direction.INBOUND, "after 2"))
        assertEquals(listOf("after 1", "after 2"), u2[0].after.map { it.text })
        assertFalse(u2[0].closed)

        val u3 = buf.recordLine(line(scopeA, "occ-a3", 15_000L, Direction.OUTBOUND, "after 3"))
        assertEquals(listOf("after 1", "after 2", "after 3"), u3[0].after.map { it.text })
        assertTrue(u3[0].closed)
        assertEquals(0, buf.pendingWindowCount)

        // 4th line emits nothing.
        assertTrue(buf.recordLine(line(scopeA, "occ-a4", 16_000L, Direction.INBOUND, "after 4")).isEmpty())
    }

    // Mutant: missing the sweep for lines observed during scan round-trip drops fast replies.
    @Test
    fun `sweeps lines already observed after flagged occurrence when receipt arrives`() {
        val buf = MessageContextBuffer()
        buf.onLine(line(scopeA, "occ-b1", 9_000L, Direction.INBOUND, "before 1"))
        buf.onLine(line(scopeA, "occ-flag", 10_000L, Direction.INBOUND, "flagged"))
        buf.onLine(line(scopeA, "occ-r1", 11_000L, Direction.OUTBOUND, "fast reply 1"))
        buf.onLine(line(scopeA, "occ-r2", 12_000L, Direction.INBOUND, "fast reply 2"))

        val init = buf.onConcerningReceipt("occ-flag", "v1.receipt.ccc", 13_000L)
        assertNotNull(init)
        assertEquals(listOf("before 1"), init!!.before.map { it.text })
        assertEquals(listOf("fast reply 1", "fast reply 2"), init.after.map { it.text })
        assertFalse(init.closed)
        assertEquals(1, buf.pendingWindowCount)

        val third = buf.recordLine(line(scopeA, "occ-r3", 14_000L, Direction.OUTBOUND, "reply 3"))
        assertEquals(listOf("fast reply 1", "fast reply 2", "reply 3"), third[0].after.map { it.text })
        assertTrue(third[0].closed)
        assertEquals(0, buf.pendingWindowCount)
    }

    @Test
    fun `sweep keeps immediate after lines beyond eight history entries`() {
        // Mutant: retain only eight entries and the flagged line's real successors are replaced by later history.
        val increasing = MessageContextBuffer()
        for (index in 1..20) {
            increasing.onLine(line(scopeA, "occ-$index", index.toLong(), Direction.INBOUND, "line $index"))
        }
        val initial = increasing.onConcerningReceipt("occ-1", "receipt-long", 21_000L)
        assertEquals(listOf("line 2", "line 3", "line 4"), initial!!.after.map { it.text })

        val sameTime = MessageContextBuffer()
        for (index in 1..20) {
            sameTime.onLine(line(scopeA, "occ-$index", 1_000L, Direction.INBOUND, "line $index"))
        }
        val sameInitial = sameTime.onConcerningReceipt("occ-1", "receipt-same", 1_500L)
        assertEquals(listOf("line 2", "line 3", "line 4"), sameInitial!!.after.map { it.text })
    }

    // Mutant: accepting an expired receipt or failing to close at 10 minutes fails this test.
    @Test
    fun `discards expired receipt and closes pending window after 10 minutes`() {
        val buf = MessageContextBuffer()
        buf.onLine(line(scopeA, "occ-flag", 100_000L, Direction.INBOUND, "flagged"))

        // Receipt arriving past 10 minutes is discarded silently.
        assertNull(buf.onConcerningReceipt("occ-flag", "v1.receipt.late", 100_000L + MessageContextBuffer.POST_WINDOW_MS))

        buf.onLine(line(scopeA, "occ-flag-2", 200_000L, Direction.INBOUND, "flagged 2"))
        buf.onConcerningReceipt("occ-flag-2", "v1.receipt.ok", 201_000L)
        assertEquals(1, buf.pendingWindowCount)

        val a1 = buf.recordLine(line(scopeA, "occ-a1", 260_000L, Direction.OUTBOUND, "early reply"))
        assertEquals(1, a1.size)
        assertFalse(a1[0].closed)

        val atTenMin = 200_000L + MessageContextBuffer.POST_WINDOW_MS
        assertEquals(0L, buf.nextExpiryDelayMs(atTenMin))
        buf.drainExpired(atTenMin)
        assertEquals(0, buf.pendingWindowCount)

        // Late line after 10 min does not attach.
        assertTrue(buf.recordLine(line(scopeA, "occ-late", atTenMin + 1_000L, Direction.INBOUND, "too late")).isEmpty())
    }

    // Mutant: leaving buffered lines or open windows alive after onScopeInvalidated / package opt-out /
    // consent withdrawal / re-pair fails this test.
    @Test
    fun `onScopeInvalidated, package opt-out, and onAllInvalidated immediately drop buffers and pending windows`() {
        val buf = MessageContextBuffer()
        buf.onLine(line(scopeA, "occ-a", 1_000L, Direction.INBOUND, "msg a"))
        buf.onConcerningReceipt("occ-a", "v1.receipt.a", 1_100L)
        buf.onLine(line(scopeB, "occ-b", 2_000L, Direction.INBOUND, "msg b"))
        buf.onConcerningReceipt("occ-b", "v1.receipt.b", 2_100L)

        // Invalidating scopeA drops only scopeA (buffered history, occurrence, and pending window).
        buf.onScopeInvalidated(scopeA)
        assertEquals(1, buf.trackedScopeCount)
        assertEquals(1, buf.pendingWindowCount)
        assertNull(buf.onConcerningReceipt("occ-a", "v1.receipt.a2", 2_200L))
        assertTrue(buf.recordLine(line(scopeA, "occ-a-next", 2_300L, Direction.OUTBOUND, "after drop")).isEmpty())

        // Package opt-out drops all remaining scopes for that package.
        buf.retainOnlyPackages { it != "com.whatsapp" }
        assertEquals(0, buf.trackedScopeCount)
        assertEquals(0, buf.trackedOccurrenceCount)
        assertEquals(0, buf.pendingWindowCount)

        // Consent withdrawal / re-pair drops everything immediately.
        buf.onLine(line(scopeB, "occ-b2", 3_000L, Direction.INBOUND, "msg b2"))
        buf.onConcerningReceipt("occ-b2", "v1.receipt.b2", 3_100L)
        buf.onAllInvalidated()
        assertEquals(0, buf.trackedScopeCount)
        assertEquals(0, buf.trackedOccurrenceCount)
        assertEquals(0, buf.pendingWindowCount)
        assertNull(buf.onConcerningReceipt("occ-b2", "v1.receipt.b3", 3_200L))
    }

    @Test
    fun `unknown direction remains explicit in a receipt snapshot`() {
        // Mutant: mapping unknown to inbound or outbound invents direction for an unverified source.
        val buf = MessageContextBuffer()
        buf.onLine(line(scopeA, "occ-unknown", 1_000L, Direction.UNKNOWN, "neutral line"))
        buf.onLine(line(scopeA, "occ-flagged", 1_100L, Direction.UNKNOWN, "flagged line"))

        val upload = buf.onConcerningReceipt("occ-flagged", "v1.receipt.unknown", 1_200L)

        assertEquals(listOf(Direction.UNKNOWN), upload?.before?.map { it.direction })
        assertEquals(listOf("neutral line"), upload?.before?.map { it.text })
    }

    @Test
    fun `one occurrence id shared by two scopes is retained twice but never cross attributed`() {
        // Mutant: keying occurrences only by ID lets the later chat replace the first chat's receipt target.
        val buf = MessageContextBuffer()
        buf.onLine(line(scopeA, "before-a", 900L, Direction.INBOUND, "A before"))
        buf.onLine(line(scopeA, "shared", 1_000L, Direction.UNKNOWN, "A flagged"))
        buf.onLine(line(scopeB, "before-b", 1_100L, Direction.INBOUND, "B before"))
        buf.onLine(line(scopeB, "shared", 1_200L, Direction.UNKNOWN, "B flagged"))

        assertEquals(4, buf.trackedOccurrenceCount)
        assertNull(buf.onConcerningReceipt("shared", "receipt-a", 1_300L))
        assertNull(buf.onConcerningReceipt("shared", "receipt-b", 1_400L))
        assertEquals(0, buf.pendingWindowCount)
    }
}
