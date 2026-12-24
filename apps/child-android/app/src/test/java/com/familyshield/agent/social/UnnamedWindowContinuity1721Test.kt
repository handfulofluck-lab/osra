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
 *   6-read sequence (named->unnamed + unnamed->unnamed) and the unnamed-only repeat test fail.
 * - Dropping `continuesViewport` order/content check: the second-chat tests (different preceding
 *   line or single shared line from a multi-line chat) fail by swallowing another chat's line.
 * - Dropping the >= 2-line guard on unnamed->unnamed continuations: the 1-line unnamed second-chat
 *   test (Kimi-Mac Repro A) fails by swallowing a single-line message from another chat.
 * - Writing unnamed new lines back into a named chat's bucket instead of forking to an anonymous
 *   bucket: the named-chat non-pollution test fails (swallows the same line when it later arrives
 *   in the named chat).
 * - Applying the 30 s max-age cap to unchanged open-chat redraws, or dropping the 30 s cap on
 *   changed/appended viewports: the open-chat continuity and 30 s growth-expiry test fails.
 * - Dropping `userId` or `windowId` scoping: the Dual Apps and second-window isolation tests fail.
 * - Dropping monotonic gap expiry or `allowWindowLink == false` guard: the expiry and straddling-
 *   read tests fail.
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

        // Repeated 5 s redraws of an UNCHANGED open chat stay deduplicated past 30 s while gap <= 10 s.
        val trackerAge = ConversationCapturePolicy.SeenTracker(clock = { wallMs }, monotonicClock = { monoMs })
        monoMs = 100_000L
        assertEquals(2, trackerAge.newCaptures("whatsapp", read, windowGeneration = 1L).size)
        for (gen in 2L..9L) {
            monoMs += 5_000L
            assertEquals("gen=$gen unchanged open chat stays deduped past 30 s", 0, trackerAge.newCaptures("whatsapp", read, windowGeneration = gen).size)
        }
        // At +45 s total (> 30 s max age), a CHANGED/appended viewport hits the 30 s growth cap and fails closed.
        monoMs += 5_000L
        val extended = read + neutralBubble("new line after 30s", "r3", windowId = 42)
        assertEquals(
            listOf("line B", "line A", "new line after 30s"),
            trackerAge.newCaptures("whatsapp", extended, windowGeneration = 10L).map { it.text },
        )
    }

    @Test
    fun `unnamed read sharing two lines with a named chat does not pollute that named chat history (#1721)`() {
        var nowMs = 5_000_000L
        var monoMs = 50_000L
        val tracker = ConversationCapturePolicy.SeenTracker(clock = { nowMs }, monotonicClock = { monoMs })

        val sharedPrefix = outgoingBubble("line B", "r1", windowId = 42) + neutralBubble("line A", "r2", windowId = 42)
        val namedChat1 = listOf(header("Peer One", windowId = 42)) + sharedPrefix
        assertEquals(listOf("line B", "line A"), tracker.newCaptures("whatsapp", namedChat1, windowGeneration = 1L).map { it.text })

        // Unnamed read of a second chat that happens to share [line B, line A] and adds line C:
        // line C is emitted with contact=null, and must fork into an anonymous bucket rather than
        // writing line C into Peer One's named history.
        tracker.invalidateWindowLinks("com.whatsapp", userId = 0)
        nowMs += 3_000L
        monoMs += 3_000L
        val unnamedWithC = sharedPrefix + neutralBubble("line C", "r3", windowId = 42)
        val emittedUnnamed = tracker.newCaptures("whatsapp", unnamedWithC, windowGeneration = 2L)
        assertEquals(listOf("line C"), emittedUnnamed.map { it.text })
        assertNull(emittedUnnamed.single().contact)

        // Immediate repeat of that same unnamed viewport [B, A, C] stays deduped via the forked anonymous bucket.
        nowMs += 2_000L
        monoMs += 2_000L
        assertEquals(emptyList<String>(), tracker.newCaptures("whatsapp", unnamedWithC, windowGeneration = 3L).map { it.text })

        // When line C genuinely arrives later in named Peer One, it MUST be emitted (never swallowed).
        nowMs += 2_000L
        monoMs += 2_000L
        val namedChat1WithC = listOf(header("Peer One", windowId = 42)) + unnamedWithC
        val emittedNamed = tracker.newCaptures("whatsapp", namedChat1WithC, windowGeneration = 4L)
        assertEquals(listOf("line C"), emittedNamed.map { it.text })
        assertEquals("Peer One", emittedNamed.single().contact)
    }

    @Test
    fun `single-line named chat fails closed across window-state change (known limit) and other monitored apps share continuity (#1721)`() {
        var monoMs = 60_000L

        // Known limit (named->unnamed): a 1-line named chat across invalidateWindowLinks fails
        // closed (emits) so 1-line unnamed chats with the same text cannot be swallowed.
        val oneLineTracker = ConversationCapturePolicy.SeenTracker(clock = { monoMs }, monotonicClock = { monoMs })
        val oneLineNamed = listOf(header("Peer One", windowId = 42)) + neutralBubble("single line", "r1", windowId = 42)
        assertEquals(listOf("single line"), oneLineTracker.newCaptures("whatsapp", oneLineNamed, windowGeneration = 1L).map { it.text })
        oneLineTracker.invalidateWindowLinks("com.whatsapp", userId = 0)
        monoMs += 3_000L
        val oneLineUnnamed = neutralBubble("single line", "r1", windowId = 42)
        assertEquals(listOf("single line"), oneLineTracker.newCaptures("whatsapp", oneLineUnnamed, windowGeneration = 2L).map { it.text })

        // Repro A (unnamed->unnamed): a 1-line unnamed viewport across invalidateWindowLinks +
        // bumped windowGeneration MUST also fail closed and emit (another 1-line chat cannot be swallowed).
        val oneLineUnnamedTracker = ConversationCapturePolicy.SeenTracker(clock = { monoMs }, monotonicClock = { monoMs })
        val chatX = neutralBubble("send me the code", "x1", windowId = 42)
        assertEquals(listOf("send me the code"), oneLineUnnamedTracker.newCaptures("whatsapp", chatX, windowGeneration = 5L).map { it.text })
        oneLineUnnamedTracker.invalidateWindowLinks("com.whatsapp", userId = 0)
        monoMs += 2_000L
        val chatY = neutralBubble("send me the code", "y1", windowId = 42)
        assertEquals(listOf("send me the code"), oneLineUnnamedTracker.newCaptures("whatsapp", chatY, windowGeneration = 6L).map { it.text })

        // Non-WhatsApp monitored app via GenericWindowContinuity (Telegram): shares the same
        // SeenTracker viewport continuity and named-bucket non-pollution guarantee.
        val continuity = GenericWindowContinuity(elapsedRealtimeMs = { monoMs })
        val firstNamed = continuity.newCaptures(
            appKey = "telegram",
            packageId = "org.telegram.messenger",
            userId = 0,
            windowId = 77,
            contact = "Telegram Peer",
            messages = listOf("msg B", "msg A"),
            windowGeneration = 1L,
            allowWindowLink = true,
        )
        assertEquals(listOf("msg B", "msg A"), firstNamed.map { it.text })

        continuity.invalidateWindowLinks("org.telegram.messenger", userId = 0)
        monoMs += 4_000L
        assertEquals(
            emptyList<String>(),
            continuity.newCaptures(
                appKey = "telegram",
                packageId = "org.telegram.messenger",
                userId = 0,
                windowId = 77,
                contact = null,
                messages = listOf("msg B", "msg A"),
                windowGeneration = 2L,
                allowWindowLink = true,
            ).map { it.text },
        )

        // New line in unnamed Telegram read emits with contact=null and does not pollute named Telegram Peer.
        monoMs += 3_000L
        val unnamedNew = continuity.newCaptures(
            appKey = "telegram",
            packageId = "org.telegram.messenger",
            userId = 0,
            windowId = 77,
            contact = null,
            messages = listOf("msg B", "msg A", "msg C"),
            windowGeneration = 3L,
            allowWindowLink = true,
        )
        assertEquals(listOf("msg C"), unnamedNew.map { it.text })
        assertNull(unnamedNew.single().contact)

        monoMs += 2_000L
        val namedNew = continuity.newCaptures(
            appKey = "telegram",
            packageId = "org.telegram.messenger",
            userId = 0,
            windowId = 77,
            contact = "Telegram Peer",
            messages = listOf("msg B", "msg A", "msg C"),
            windowGeneration = 4L,
            allowWindowLink = true,
        )
        assertEquals(listOf("msg C"), namedNew.map { it.text })
        assertEquals("Telegram Peer", namedNew.single().contact)
    }
}
