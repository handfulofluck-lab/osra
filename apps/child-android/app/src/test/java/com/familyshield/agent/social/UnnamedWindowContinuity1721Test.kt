package com.familyshield.agent.social

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

/**
 * #1721 (repeated unnamed screen reads after transient window-state events):
 * - Named -> unnamed with >= 2 visible lines in the exact same order on the same app + OS window
 *   within a few seconds continues the prior bucket instead of spawning an empty anonymous bucket,
 *   without weakening 1-line named->unnamed fail-closed guards across window-state changes.
 * - Unnamed -> unnamed in the same app + OS window within a few seconds showing the same lines in
 *   the same order continues the first unnamed bucket instead of starting again.
 *
 * Mutants caught by this suite:
 * - Removing `activeViewportByWindow` lookup in `ConversationCapturePolicy.SeenTracker`: both the
 *   6-read Redmi sequence (named->unnamed + unnamed->unnamed) and the unnamed-only repeat test fail.
 * - Dropping `continuesViewport` order/content check: the second-chat tests (different preceding
 *   line or single shared line from a multi-line chat) fail by swallowing another chat's line.
 * - Dropping `userId` or `windowId` scoping: the Dual Apps and second-window isolation tests fail.
 * - Dropping monotonic gap / max-age expiry or `allowWindowLink == false` guard: the expiry and
 *   straddling-read tests fail.
 * - Stamping the prior chat name onto a new line during an unnamed read: the new-line tests fail
 *   (`contact` must remain `null`).
 */
class UnnamedWindowContinuity1721Test {

    private fun header(name: String, windowId: Int = 42) = ConversationCapturePolicy.VisibleNode(
        text = name,
        viewIdResourceName = "com.whatsapp:id/conversation_contact_name",
        className = "android.widget.TextView",
        isEditable = false,
        isFocused = false,
        windowId = windowId,
    )

    private fun outgoingBubble(text: String, rowKey: String, windowId: Int = 42) = listOf(
        ConversationCapturePolicy.VisibleNode(
            text = text,
            viewIdResourceName = "com.whatsapp:id/message_text",
            className = "android.widget.TextView",
            isEditable = false,
            isFocused = false,
            parentViewIdResourceName = "com.whatsapp:id/conversation_row_text",
            conversationRowKey = rowKey,
            windowId = windowId,
        ),
        ConversationCapturePolicy.VisibleNode(
            text = "14:39",
            viewIdResourceName = "com.whatsapp:id/date",
            className = "android.widget.TextView",
            isEditable = false,
            isFocused = false,
            conversationRowKey = rowKey,
            windowId = windowId,
        ),
        ConversationCapturePolicy.VisibleNode(
            text = null,
            viewIdResourceName = "com.whatsapp:id/status",
            className = "android.widget.ImageView",
            isEditable = false,
            isFocused = false,
            conversationRowKey = rowKey,
            windowId = windowId,
        ),
    )

    private fun neutralBubble(text: String, rowKey: String, windowId: Int = 42) = listOf(
        ConversationCapturePolicy.VisibleNode(
            text = text,
            viewIdResourceName = "com.whatsapp:id/message_text",
            className = "android.widget.TextView",
            isEditable = false,
            isFocused = false,
            parentViewIdResourceName = "com.whatsapp:id/conversation_row_text",
            conversationRowKey = rowKey,
            windowId = windowId,
        ),
        ConversationCapturePolicy.VisibleNode(
            text = "14:39",
            viewIdResourceName = "com.whatsapp:id/date",
            className = "android.widget.TextView",
            isEditable = false,
            isFocused = false,
            conversationRowKey = rowKey,
            windowId = windowId,
        ),
    )

    @Test
    fun `six-read sequence (notification, named chat, then unnamed reads) admits A once and B once (#1721)`() {
        var nowMs = 1_000_000L
        var monoMs = 10_000L
        val tracker = ConversationCapturePolicy.SeenTracker(clock = { nowMs }, monotonicClock = { monoMs })
        val dedupe = ScanDedupeTracker()

        val msgA = "harmless travel question in chat"
        val msgB = "synthetic operator balance notice"

        // 1. 14:39:06 — Notification delivers A (contact known, marked uncertain).
        assertEquals(true, dedupe.canEnqueue("whatsapp", "Peer One", msgA, nowMs, "notification", null))
        dedupe.record("whatsapp", "Peer One", msgA, nowMs, "notification", null)

        // 2. 14:39:23 — Open chat with known header (gen=1) shows [B, A].
        //    B is new and admitted; A matches the notification receipt and is deduped.
        nowMs += 17_000L
        monoMs += 17_000L
        val namedRead = listOf(header("Peer One")) + outgoingBubble(msgB, "r1") + neutralBubble(msgA, "r2")
        val namedCaptures = tracker.newCaptures("whatsapp", namedRead, windowGeneration = 1L)
        val admittedNamed = namedCaptures.filter { c ->
            val ok = dedupe.canEnqueue(c.appKey, c.contact, c.text, nowMs, "screen", c.occurrenceId)
            if (ok) dedupe.record(c.appKey, c.contact, c.text, nowMs, "screen", c.occurrenceId)
            ok
        }
        assertEquals(listOf(msgB), admittedNamed.map { it.text })

        // 3. +4 s — Window state change (gen=2, invalidateWindowLinks) followed by an unnamed read
        //    of the SAME window showing the SAME lines [B, A] in the SAME order -> must continue
        //    prior bucket (0 duplicate rows).
        tracker.invalidateWindowLinks("com.whatsapp", userId = 0)
        nowMs += 4_000L
        monoMs += 4_000L
        val unnamedRead = outgoingBubble(msgB, "r1") + neutralBubble(msgA, "r2")
        val firstUnnamed = tracker.newCaptures("whatsapp", unnamedRead, windowGeneration = 2L)
        assertEquals("named->unnamed same-window same-order read must not re-emit", emptyList<String>(), firstUnnamed.map { it.text })

        // 4. +4 s — Another window state change (gen=3, invalidateWindowLinks) followed by another
        //    unnamed read of the SAME window and lines [B, A] -> 0 duplicate rows.
        tracker.invalidateWindowLinks("com.whatsapp", userId = 0)
        nowMs += 4_000L
        monoMs += 4_000L
        val secondUnnamed = tracker.newCaptures("whatsapp", unnamedRead, windowGeneration = 3L)
        assertEquals("subsequent unnamed read of identical viewport must not re-emit", emptyList<String>(), secondUnnamed.map { it.text })
    }

    @Test
    fun `two unnamed reads on the same window a few seconds apart continue the first even across generation bumps (#1721)`() {
        var nowMs = 1_500_000L
        var monoMs = 15_000L
        val tracker = ConversationCapturePolicy.SeenTracker(clock = { nowMs }, monotonicClock = { monoMs })

        val read = outgoingBubble("line B", "r1") + neutralBubble("line A", "r2")
        assertEquals(listOf("line B", "line A"), tracker.newCaptures("whatsapp", read, windowGeneration = 2L).map { it.text })

        tracker.invalidateWindowLinks("com.whatsapp", userId = 0)
        nowMs += 4_000L
        monoMs += 4_000L
        assertEquals(emptyList<String>(), tracker.newCaptures("whatsapp", read, windowGeneration = 3L).map { it.text })
    }

    @Test
    fun `genuinely new line appended in second unnamed read is still sent without inventing a contact (#1721)`() {
        var nowMs = 2_000_000L
        var monoMs = 20_000L
        val tracker = ConversationCapturePolicy.SeenTracker(clock = { nowMs }, monotonicClock = { monoMs })

        // Case A: unnamed -> unnamed with new line appended.
        val read1 = outgoingBubble("line B", "r1") + neutralBubble("line A", "r2")
        assertEquals(listOf("line B", "line A"), tracker.newCaptures("whatsapp", read1, windowGeneration = 2L).map { it.text })

        tracker.invalidateWindowLinks("com.whatsapp", userId = 0)
        nowMs += 3_000L
        monoMs += 3_000L
        val read2 = read1 + neutralBubble("brand new line C", "r3")
        val emitted = tracker.newCaptures("whatsapp", read2, windowGeneration = 3L)
        assertEquals(listOf("brand new line C"), emitted.map { it.text })
        assertNull(emitted.single().contact)

        // Case B: named -> unnamed (across window state change) with new line appended.
        val tracker2 = ConversationCapturePolicy.SeenTracker(clock = { nowMs }, monotonicClock = { monoMs })
        val named = listOf(header("Peer One")) + read1
        assertEquals(listOf("line B", "line A"), tracker2.newCaptures("whatsapp", named, windowGeneration = 1L).map { it.text })
        tracker2.invalidateWindowLinks("com.whatsapp", userId = 0)
        nowMs += 3_000L
        monoMs += 3_000L
        val emittedAfterNamed = tracker2.newCaptures("whatsapp", read2, windowGeneration = 2L)
        assertEquals(listOf("brand new line C"), emittedAfterNamed.map { it.text })
        assertNull("unnamed continuation of named viewport must never stamp prior contact name", emittedAfterNamed.single().contact)
    }

    @Test
    fun `same text from a second chat, different window, or Dual Apps profile is still sent (#1721)`() {
        var nowMs = 3_000_000L
        var monoMs = 30_000L
        val tracker = ConversationCapturePolicy.SeenTracker(clock = { nowMs }, monotonicClock = { monoMs })

        val unnamedChat1 = outgoingBubble("line B", "r1", windowId = 42) + neutralBubble("same line A", "r2", windowId = 42)
        assertEquals(2, tracker.newCaptures("whatsapp", unnamedChat1, windowGeneration = 2L).size)

        // Same text inside a different unnamed chat on the same window (different preceding context): MUST emit.
        tracker.invalidateWindowLinks("com.whatsapp", userId = 0)
        nowMs += 2_000L
        monoMs += 2_000L
        val unnamedChat2DifferentContext = neutralBubble("different line X", "r1", windowId = 42) + neutralBubble("same line A", "r2", windowId = 42)
        assertEquals(
            listOf("different line X", "same line A"),
            tracker.newCaptures("whatsapp", unnamedChat2DifferentContext, windowGeneration = 3L).map { it.text },
        )

        // Re-anchor unnamed chat 1, then check single shared line alone (could be another 1-line chat): MUST emit.
        nowMs += 1_000L
        monoMs += 1_000L
        assertEquals(2, tracker.newCaptures("whatsapp", unnamedChat1, windowGeneration = 4L).size)
        tracker.invalidateWindowLinks("com.whatsapp", userId = 0)
        nowMs += 2_000L
        monoMs += 2_000L
        val singleSharedLine = neutralBubble("same line A", "r2", windowId = 42)
        assertEquals(listOf("same line A"), tracker.newCaptures("whatsapp", singleSharedLine, windowGeneration = 5L).map { it.text })

        // Re-anchor unnamed chat 1, then check a named second chat on the same window: MUST emit.
        nowMs += 1_000L
        monoMs += 1_000L
        assertEquals(2, tracker.newCaptures("whatsapp", unnamedChat1, windowGeneration = 6L).size)
        val namedSecondChat = listOf(header("Second Peer", windowId = 42)) + unnamedChat1
        assertEquals(listOf("line B", "same line A"), tracker.newCaptures("whatsapp", namedSecondChat, windowGeneration = 6L).map { it.text })

        // Fresh unnamed chat on primary profile window 42; Dual Apps (userId=999) and distinct windowId=43 BOTH MUST emit.
        val trackerIso = ConversationCapturePolicy.SeenTracker(clock = { nowMs }, monotonicClock = { monoMs })
        assertEquals(2, trackerIso.newCaptures("whatsapp", unnamedChat1, userId = 0, windowGeneration = 7L).size)
        nowMs += 1_000L
        monoMs += 1_000L
        assertEquals(
            listOf("line B", "same line A"),
            trackerIso.newCaptures("whatsapp", unnamedChat1, userId = 999, windowGeneration = 7L).map { it.text },
        )
        val otherWindow = outgoingBubble("line B", "r1", windowId = 43) + neutralBubble("same line A", "r2", windowId = 43)
        assertEquals(
            listOf("line B", "same line A"),
            trackerIso.newCaptures("whatsapp", otherWindow, userId = 0, windowGeneration = 7L).map { it.text },
        )
    }

    @Test
    fun `unnamed continuity expires on monotonic gap and max age and blocks straddling reads (#1721)`() {
        var wallMs = 4_000_000L
        var monoMs = 40_000L
        val tracker = ConversationCapturePolicy.SeenTracker(clock = { wallMs }, monotonicClock = { monoMs })

        val read = outgoingBubble("line B", "r1", windowId = 42) + neutralBubble("line A", "r2", windowId = 42)
        assertEquals(2, tracker.newCaptures("whatsapp", read, windowGeneration = 1L).size)

        // Straddling read (allowWindowLink = false) must not consume the continuity link.
        monoMs += 1_000L
        wallMs += 1_000L
        assertEquals(2, tracker.newCaptures("whatsapp", read, windowGeneration = 2L, allowWindowLink = false).size)

        // Fresh anchor, then wall clock rolls back while monotonic gap exceeds 10 s -> must expire and emit.
        monoMs += 1_000L
        wallMs += 1_000L
        assertEquals(2, tracker.newCaptures("whatsapp", read, windowGeneration = 3L).size)
        monoMs += 10_001L
        wallMs -= 60_000L
        assertEquals(2, tracker.newCaptures("whatsapp", read, windowGeneration = 4L).size)

        // Repeated 5 s redraws stay within the 10 s gap, but once monotonic max age (30 s) passes -> must fail closed and emit.
        val trackerAge = ConversationCapturePolicy.SeenTracker(clock = { wallMs }, monotonicClock = { monoMs })
        monoMs = 100_000L
        assertEquals(2, trackerAge.newCaptures("whatsapp", read, windowGeneration = 1L).size)
        for (gen in 2L..7L) {
            monoMs += 5_000L
            assertEquals("gen=$gen within 30 s max age", 0, trackerAge.newCaptures("whatsapp", read, windowGeneration = gen).size)
        }
        // At +35 s total (> 30 s max age, even though only +5 s since last read) -> expires and emits.
        monoMs += 5_000L
        assertEquals(2, trackerAge.newCaptures("whatsapp", read, windowGeneration = 8L).size)
    }
}
