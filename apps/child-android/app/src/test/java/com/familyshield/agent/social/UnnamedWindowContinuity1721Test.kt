package com.familyshield.agent.social

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

/**
 * #1721 (unnamed screen continuity across transient window-state events — fail-open phone rule):
 * - Across a window-state change (`invalidateWindowLinks` / bumped `windowGeneration`), an unnamed
 *   read continues the prior same-window viewport ONLY when >= 2 ordered lines overlap AND the new
 *   viewport adds lines or scrolls forward (`current != previous`), emitting only the newly arrived
 *   line(s) with `contact == null` and never polluting a named chat's history.
 * - One-line screens never continue across a window-state change, and completely equal screens
 *   (`current == previous`) count as new on the phone (both named->unnamed and unnamed->unnamed),
 *   so another chat showing the same 1-line or 2-line text is never swallowed.
 *
 * Mutants caught by this suite:
 * - Removing `activeViewportByWindow` lookup: the 2-line-overlap + new-line append and scrolled
 *   continuation tests (WhatsApp and Telegram) fail by re-emitting already-seen lines.
 * - Allowing 1-line or exact-equal (`current == previous`) continuation across window-state changes:
 *   Repro A (1-line identical) and Repro B (2-line identical) for both unnamed->unnamed and
 *   named->unnamed fail by swallowing a message from another chat.
 * - Writing unnamed new lines back into a named chat's bucket instead of forking to an anonymous
 *   bucket: the named-chat non-pollution test fails (swallows the same line when it later arrives
 *   in the named chat).
 * - Dropping `userId` or `windowId` scoping: Dual Apps and distinct-window isolation tests fail.
 * - Dropping monotonic 10 s gap, 30 s max-age expiry, or `allowWindowLink == false` guard: expiry
 *   and straddling-read tests fail.
 * - Stamping the prior chat name onto a new line during an unnamed read: new-line tests fail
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
    fun `repro A and B (1-line and 2-line equal screens across window change) are sent for both unnamed and named chats (#1721)`() {
        var nowMs = 1_000_000L
        var monoMs = 10_000L

        // Repro A (unnamed -> unnamed, 1-line equal screen across window change): MUST be sent.
        val tUnnamed1 = ConversationCapturePolicy.SeenTracker(clock = { nowMs }, monotonicClock = { monoMs })
        assertEquals(
            listOf("send me the code"),
            tUnnamed1.newCaptures("whatsapp", neutralBubble("send me the code", "x1"), windowGeneration = 5L).map { it.text },
        )
        tUnnamed1.invalidateWindowLinks("com.whatsapp", userId = 0)
        nowMs += 2_000L
        monoMs += 2_000L
        assertEquals(
            listOf("send me the code"),
            tUnnamed1.newCaptures("whatsapp", neutralBubble("send me the code", "y1"), windowGeneration = 6L).map { it.text },
        )

        // Repro B (unnamed -> unnamed, 2-line equal screen across window change): MUST be sent.
        val tUnnamed2 = ConversationCapturePolicy.SeenTracker(clock = { nowMs }, monotonicClock = { monoMs })
        val twoLinesX = outgoingBubble("send me the code", "x1") + neutralBubble("quick please", "x2")
        val twoLinesY = outgoingBubble("send me the code", "y1") + neutralBubble("quick please", "y2")
        assertEquals(listOf("send me the code", "quick please"), tUnnamed2.newCaptures("whatsapp", twoLinesX, windowGeneration = 5L).map { it.text })
        tUnnamed2.invalidateWindowLinks("com.whatsapp", userId = 0)
        nowMs += 2_000L
        monoMs += 2_000L
        assertEquals(listOf("send me the code", "quick please"), tUnnamed2.newCaptures("whatsapp", twoLinesY, windowGeneration = 6L).map { it.text })

        // Repro A (named -> unnamed, 1-line equal screen across window change): MUST be sent.
        val tNamed1 = ConversationCapturePolicy.SeenTracker(clock = { nowMs }, monotonicClock = { monoMs })
        val namedOne = listOf(header("Peer One")) + neutralBubble("send me the code", "r1")
        assertEquals(listOf("send me the code"), tNamed1.newCaptures("whatsapp", namedOne, windowGeneration = 1L).map { it.text })
        tNamed1.invalidateWindowLinks("com.whatsapp", userId = 0)
        nowMs += 2_000L
        monoMs += 2_000L
        assertEquals(
            listOf("send me the code"),
            tNamed1.newCaptures("whatsapp", neutralBubble("send me the code", "r1"), windowGeneration = 2L).map { it.text },
        )

        // Repro B (named -> unnamed, 2-line equal screen across window change): MUST be sent.
        val tNamed2 = ConversationCapturePolicy.SeenTracker(clock = { nowMs }, monotonicClock = { monoMs })
        val namedTwo = listOf(header("Peer One")) + twoLinesX
        assertEquals(listOf("send me the code", "quick please"), tNamed2.newCaptures("whatsapp", namedTwo, windowGeneration = 1L).map { it.text })
        tNamed2.invalidateWindowLinks("com.whatsapp", userId = 0)
        nowMs += 2_000L
        monoMs += 2_000L
        assertEquals(
            listOf("send me the code", "quick please"),
            tNamed2.newCaptures("whatsapp", twoLinesY, windowGeneration = 2L).map { it.text },
        )
    }

    @Test
    fun `two-line overlap with a new appended or scrolled line emits only the new line without inventing a contact (#1721)`() {
        var nowMs = 2_000_000L
        var monoMs = 20_000L

        // Case A: unnamed -> unnamed with 2 overlapping lines and 1 new line appended.
        val tracker = ConversationCapturePolicy.SeenTracker(clock = { nowMs }, monotonicClock = { monoMs })
        val read1 = outgoingBubble("line B", "r1") + neutralBubble("line A", "r2")
        assertEquals(listOf("line B", "line A"), tracker.newCaptures("whatsapp", read1, windowGeneration = 2L).map { it.text })

        tracker.invalidateWindowLinks("com.whatsapp", userId = 0)
        nowMs += 3_000L
        monoMs += 3_000L
        val read2 = read1 + neutralBubble("brand new line C", "r3")
        val emitted = tracker.newCaptures("whatsapp", read2, windowGeneration = 3L)
        assertEquals(listOf("brand new line C"), emitted.map { it.text })
        assertNull(emitted.single().contact)

        // Case B: scrolled forward (2 overlapping suffix/prefix lines [line A, brand new line C] + line D).
        tracker.invalidateWindowLinks("com.whatsapp", userId = 0)
        nowMs += 3_000L
        monoMs += 3_000L
        val read3 = neutralBubble("line A", "r2") + neutralBubble("brand new line C", "r3") + neutralBubble("scrolled line D", "r4")
        val emittedScrolled = tracker.newCaptures("whatsapp", read3, windowGeneration = 4L)
        assertEquals(listOf("scrolled line D"), emittedScrolled.map { it.text })
        assertNull(emittedScrolled.single().contact)

        // Case C: named -> unnamed (across window state change) with 2 overlapping lines and 1 new line appended.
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
    fun `unnamed read sharing two lines with a named chat does not pollute that named chat history (#1721)`() {
        var nowMs = 3_000_000L
        var monoMs = 30_000L
        val tracker = ConversationCapturePolicy.SeenTracker(clock = { nowMs }, monotonicClock = { monoMs })

        val sharedPrefix = outgoingBubble("line B", "r1", windowId = 42) + neutralBubble("line A", "r2", windowId = 42)
        val namedChat1 = listOf(header("Peer One", windowId = 42)) + sharedPrefix
        assertEquals(listOf("line B", "line A"), tracker.newCaptures("whatsapp", namedChat1, windowGeneration = 1L).map { it.text })

        // Unnamed read of a second chat sharing [line B, line A] and adding line C emits C with contact=null,
        // and forks into an anonymous bucket without writing C into Peer One's named history.
        tracker.invalidateWindowLinks("com.whatsapp", userId = 0)
        nowMs += 3_000L
        monoMs += 3_000L
        val unnamedWithC = sharedPrefix + neutralBubble("line C", "r3", windowId = 42)
        val emittedUnnamed = tracker.newCaptures("whatsapp", unnamedWithC, windowGeneration = 2L)
        assertEquals(listOf("line C"), emittedUnnamed.map { it.text })
        assertNull(emittedUnnamed.single().contact)

        // When line C genuinely arrives later in named Peer One, it MUST be emitted (never swallowed).
        nowMs += 2_000L
        monoMs += 2_000L
        val namedChat1WithC = listOf(header("Peer One", windowId = 42)) + unnamedWithC
        val emittedNamed = tracker.newCaptures("whatsapp", namedChat1WithC, windowGeneration = 3L)
        assertEquals(listOf("line C"), emittedNamed.map { it.text })
        assertEquals("Peer One", emittedNamed.single().contact)
    }

    @Test
    fun `same text from a second chat, different window, or Dual Apps profile is still sent (#1721)`() {
        var nowMs = 4_000_000L
        var monoMs = 40_000L
        val tracker = ConversationCapturePolicy.SeenTracker(clock = { nowMs }, monotonicClock = { monoMs })

        val unnamedChat1 = outgoingBubble("line B", "r1", windowId = 42) + neutralBubble("same line A", "r2", windowId = 42)
        assertEquals(2, tracker.newCaptures("whatsapp", unnamedChat1, windowGeneration = 2L).size)

        // Different preceding context on the same window: MUST emit all lines.
        tracker.invalidateWindowLinks("com.whatsapp", userId = 0)
        nowMs += 2_000L
        monoMs += 2_000L
        val unnamedChat2DifferentContext = neutralBubble("different line X", "r1", windowId = 42) + neutralBubble("same line A", "r2", windowId = 42)
        assertEquals(
            listOf("different line X", "same line A"),
            tracker.newCaptures("whatsapp", unnamedChat2DifferentContext, windowGeneration = 3L).map { it.text },
        )

        // Single shared line alone: MUST emit.
        nowMs += 1_000L
        monoMs += 1_000L
        assertEquals(2, tracker.newCaptures("whatsapp", unnamedChat1, windowGeneration = 4L).size)
        tracker.invalidateWindowLinks("com.whatsapp", userId = 0)
        nowMs += 2_000L
        monoMs += 2_000L
        assertEquals(
            listOf("same line A"),
            tracker.newCaptures("whatsapp", neutralBubble("same line A", "r2", windowId = 42), windowGeneration = 5L).map { it.text },
        )

        // Dual Apps (userId=999) and distinct windowId=43 with appended line: BOTH MUST emit all lines (no cross-profile/window link).
        val trackerIso = ConversationCapturePolicy.SeenTracker(clock = { nowMs }, monotonicClock = { monoMs })
        assertEquals(2, trackerIso.newCaptures("whatsapp", unnamedChat1, userId = 0, windowGeneration = 7L).size)
        val extendedPrimary = unnamedChat1 + neutralBubble("line C", "r3", windowId = 42)
        nowMs += 1_000L
        monoMs += 1_000L
        assertEquals(
            listOf("line B", "same line A", "line C"),
            trackerIso.newCaptures("whatsapp", extendedPrimary, userId = 999, windowGeneration = 8L).map { it.text },
        )
        val otherWindowExtended = outgoingBubble("line B", "r1", windowId = 43) + neutralBubble("same line A", "r2", windowId = 43) + neutralBubble("line C", "r3", windowId = 43)
        assertEquals(
            listOf("line B", "same line A", "line C"),
            trackerIso.newCaptures("whatsapp", otherWindowExtended, userId = 0, windowGeneration = 8L).map { it.text },
        )
    }

    @Test
    fun `unnamed continuity expires on monotonic 10 s gap and 30 s max age and blocks straddling reads (#1721)`() {
        var wallMs = 5_000_000L
        var monoMs = 50_000L
        val tracker = ConversationCapturePolicy.SeenTracker(clock = { wallMs }, monotonicClock = { monoMs })

        val read1 = outgoingBubble("line B", "r1", windowId = 42) + neutralBubble("line A", "r2", windowId = 42)
        val read2 = read1 + neutralBubble("line C", "r3", windowId = 42)
        assertEquals(2, tracker.newCaptures("whatsapp", read1, windowGeneration = 1L).size)

        // Straddling read (allowWindowLink = false) must not consume or retain continuity.
        monoMs += 1_000L
        wallMs += 1_000L
        assertEquals(3, tracker.newCaptures("whatsapp", read2, windowGeneration = 2L, allowWindowLink = false).size)

        // Fresh anchor, then wall clock rolls back while monotonic gap exceeds 10 s -> must expire and emit all 3.
        val trackerGap = ConversationCapturePolicy.SeenTracker(clock = { wallMs }, monotonicClock = { monoMs })
        assertEquals(2, trackerGap.newCaptures("whatsapp", read1, windowGeneration = 3L).size)
        monoMs += 10_001L
        wallMs -= 60_000L
        assertEquals(3, trackerGap.newCaptures("whatsapp", read2, windowGeneration = 4L).size)

        // Chained additions every 5 s stay within 10 s gap, but once monotonic max age (30 s) passes -> fails closed and emits all visible lines.
        val trackerAge = ConversationCapturePolicy.SeenTracker(clock = { wallMs }, monotonicClock = { monoMs })
        monoMs = 100_000L
        var chain = listOf(outgoingBubble("m0", "r0"), neutralBubble("m1", "r1")).flatten()
        assertEquals(2, trackerAge.newCaptures("whatsapp", chain, windowGeneration = 1L).size)
        for (step in 2..7) {
            monoMs += 5_000L
            chain = chain + neutralBubble("m$step", "r$step")
            val out = trackerAge.newCaptures("whatsapp", chain, windowGeneration = step.toLong())
            assertEquals("step=$step within 30 s max age emits only new line", listOf("m$step"), out.map { it.text })
        }
        // At +35 s total (> 30 s max age) -> fails closed and emits the full visible viewport.
        monoMs += 5_000L
        chain = chain + neutralBubble("m8", "r8")
        val afterMaxAge = trackerAge.newCaptures("whatsapp", chain, windowGeneration = 8L)
        assertEquals(9, afterMaxAge.size)
    }

    @Test
    fun `other monitored apps via GenericWindowContinuity follow the same fail-open and non-pollution rules (#1721)`() {
        var monoMs = 60_000L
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

        // Completely equal 2-line unnamed read across window change counts as new (fail-open).
        continuity.invalidateWindowLinks("org.telegram.messenger", userId = 0)
        monoMs += 3_000L
        assertEquals(
            listOf("msg B", "msg A"),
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

        // Two-line overlap with a new line emits only the new line with contact=null.
        continuity.invalidateWindowLinks("org.telegram.messenger", userId = 0)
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

        // Named Telegram Peer later receiving msg C still emits msg C (named history unpolluted).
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

    @Test
    fun `same-generation 5 s bridge preserves main behavior when header blinks and returns (#1721)`() {
        // Mutant: setting borrowedNamedBucket = true inside `withinBridge` forks to an anonymous
        // bucket and drops activeNamedByWindow, causing the returning named read to emit line C twice.
        var nowMs = 7_000_000L
        var monoMs = 70_000L
        val tracker = ConversationCapturePolicy.SeenTracker(clock = { nowMs }, monotonicClock = { monoMs })

        val base = outgoingBubble("line B", "r1", windowId = 42) + neutralBubble("line A", "r2", windowId = 42)
        val namedBase = listOf(header("Peer One", windowId = 42)) + base
        assertEquals(listOf("line B", "line A"), tracker.newCaptures("whatsapp", namedBase, windowGeneration = 1L).map { it.text })

        // Header disappears for 2 s with NO window-state change (same generation=1) and a new line arrives:
        // emitted once with contact=null and recorded in the same named chat bucket (same as main).
        nowMs += 2_000L
        monoMs += 2_000L
        val withNewLine = base + neutralBubble("line C", "r3", windowId = 42)
        val duringBlink = tracker.newCaptures("whatsapp", withNewLine, windowGeneration = 1L)
        assertEquals(listOf("line C"), duringBlink.map { it.text })
        assertNull(duringBlink.single().contact)

        // Header returns 1 s later on the same open chat: line C was already sent once, so nothing is re-sent.
        nowMs += 1_000L
        monoMs += 1_000L
        val namedReturn = listOf(header("Peer One", windowId = 42)) + withNewLine
        assertEquals(emptyList<String>(), tracker.newCaptures("whatsapp", namedReturn, windowGeneration = 1L).map { it.text })
    }
}
