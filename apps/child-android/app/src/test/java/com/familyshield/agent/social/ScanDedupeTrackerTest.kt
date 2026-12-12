package com.familyshield.agent.social

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class ScanDedupeTrackerTest {
    private fun admit(
        tracker: ScanDedupeTracker,
        nowMs: Long,
        source: String,
        occurrenceId: String?,
        text: String = "ok",
    ) {
        assertTrue(tracker.canEnqueue("whatsapp", "Alex", text, nowMs, source, occurrenceId))
        tracker.record("whatsapp", "Alex", text, nowMs, source, occurrenceId)
    }

    @Test
    fun `same occurrence from one source is deduplicated`() {
        val tracker = ScanDedupeTracker()
        admit(tracker, 1_000L, "notification", "n-1")

        assertFalse(tracker.canEnqueue("whatsapp", "Alex", "ok", 1_100L, "notification", "n-1"))
    }

    @Test
    fun `genuinely new occurrence of identical text is not swallowed`() {
        val tracker = ScanDedupeTracker()
        admit(tracker, 1_000L, "notification", "n-1")

        admit(tracker, 2_000L, "notification", "n-2")
    }

    @Test
    fun `screen and notification copies of one line are deduplicated across sources`() {
        val tracker = ScanDedupeTracker()
        admit(tracker, 10_000L, "notification", "n-1", text = "same line")

        assertFalse(tracker.canEnqueue("whatsapp", "Alex", "same line", 10_500L, "screen", "s-1"))
    }

    @Test
    fun `cross source comparison normalizes whitespace`() {
        val tracker = ScanDedupeTracker()
        admit(tracker, 10_000L, "notification", "n-1", text = "same  line")

        assertFalse(tracker.canEnqueue("whatsapp", "Alex", "same\nline", 10_500L, "screen", "s-1"))
    }

    @Test
    fun `old screen history does not rescan a line already sent by notification`() {
        val tracker = ScanDedupeTracker()
        admit(tracker, 1_000L, "notification", "n-1", text = "old line")

        assertFalse(tracker.canEnqueue("whatsapp", "Alex", "old line", 61_000L, "screen", "s-1"))
    }

    @Test
    fun `identical notification lines one minute apart both scan`() {
        val tracker = ScanDedupeTracker()
        admit(tracker, 1_000L, "notification", "n-1", text = "repeat")

        admit(tracker, 61_000L, "notification", "n-2", text = "repeat")
    }

    @Test
    fun `same text outside the cross source window can be a new line`() {
        val tracker = ScanDedupeTracker()
        admit(tracker, 10_000L, "notification", "n-1", text = "same line")

        admit(
            tracker,
            10_000L + ScanDedupeTracker.CROSS_SOURCE_DEDUPE_WINDOW_MS + 1L,
            "screen",
            "s-2",
            text = "same line",
        )
    }

    @Test
    fun `failed queue admission leaves the occurrence retryable`() {
        val tracker = ScanDedupeTracker()

        assertTrue(tracker.canEnqueue("whatsapp", "Alex", "ok", 1_000L, "notification", "n-1"))
        assertTrue(tracker.canEnqueue("whatsapp", "Alex", "ok", 1_100L, "notification", "n-1"))
    }

    @Test
    fun `callers without stable occurrence ids keep the old same source cooldown`() {
        val tracker = ScanDedupeTracker()
        admit(tracker, 1_000L, "screen", null)

        assertFalse(tracker.canEnqueue("whatsapp", "Alex", "ok", 2_000L, "screen", null))
    }

    @Test
    fun `expired occurrence state is pruned`() {
        val tracker = ScanDedupeTracker()
        admit(tracker, 1_000L, "notification", "n-1")

        admit(tracker, 1_000L + ScanDedupeTracker.DEDUPE_WINDOW_MS + 1L, "notification", "n-1")
    }

    @Test
    fun `open-chat repeat lines after a notification echo count and upload across all monitored apps while re-posted notification stays dropped (#1453)`() {
        // Mutant: keeping global 10-min cross-source block drops s-2 and s-3 inside an open chat.
        for (appKey in MonitoredApps.APP_KEYS) {
            val tracker = ScanDedupeTracker()
            assertTrue(appKey, tracker.canEnqueue(appKey, "Alex", "send pics", 1_000L, ScanQueuePolicy.SOURCE_NOTIFICATION, "n-1"))
            tracker.record(appKey, "Alex", "send pics", 1_000L, ScanQueuePolicy.SOURCE_NOTIFICATION, "n-1")

            // Exact same notification re-posted within 10 minutes stays dropped.
            assertFalse(appKey, tracker.canEnqueue(appKey, "Alex", "send pics", 5_000L, ScanQueuePolicy.SOURCE_NOTIFICATION, "n-1"))

            // First screen read of that existing notification line is dropped once as cross-source echo.
            assertFalse(appKey, tracker.canEnqueue(appKey, "Alex", "send pics", 10_000L, ScanQueuePolicy.SOURCE_SCREEN, "s-1"))
            // Re-checking the same echoed screen occurrence still stays dropped.
            assertFalse(appKey, tracker.canEnqueue(appKey, "Alex", "send pics", 11_000L, ScanQueuePolicy.SOURCE_SCREEN, "s-1"))

            // New repeat lines sent inside the open chat count and upload immediately.
            assertTrue(appKey, tracker.canEnqueue(appKey, "Alex", "send pics", 20_000L, ScanQueuePolicy.SOURCE_SCREEN, "s-2"))
            tracker.record(appKey, "Alex", "send pics", 20_000L, ScanQueuePolicy.SOURCE_SCREEN, "s-2")
            assertTrue(appKey, tracker.canEnqueue(appKey, "Alex", "send pics", 30_000L, ScanQueuePolicy.SOURCE_SCREEN, "s-3"))
            tracker.record(appKey, "Alex", "send pics", 30_000L, ScanQueuePolicy.SOURCE_SCREEN, "s-3")

            // Re-posting the original notification still remains dropped inside the 10-minute window.
            assertFalse(appKey, tracker.canEnqueue(appKey, "Alex", "send pics", 60_000L, ScanQueuePolicy.SOURCE_NOTIFICATION, "n-1"))
        }
    }

    @Test
    fun `all 14 monitored apps dedupe uncertain cross-source copies, allow better-contact upgrade once, keep unknown-only messages, and isolate distinct named chats (#1721)`() {
        // Mutant (#1721): hashing contact into the lookup key causes screen-named + notification-null
        // (and same-source contact-fluctuation on non-WhatsApp) to admit duplicate cards across all 14 apps.
        assertEquals(14, MonitoredApps.APP_KEYS.size)
        for (appKey in MonitoredApps.APP_KEYS) {
            // 1. Named certain open-chat (sent or received) followed by uncertain/null notification -> dropped locally (1 card).
            val t1 = ScanDedupeTracker()
            assertTrue(appKey, t1.canEnqueue(appKey, "Alex", "hurtful line", 1_000L, ScanQueuePolicy.SOURCE_SCREEN, "s-1", contactUncertain = false))
            t1.record(appKey, "Alex", "hurtful line", 1_000L, ScanQueuePolicy.SOURCE_SCREEN, "s-1", contactUncertain = false)
            assertFalse(appKey, t1.canEnqueue(appKey, null, "hurtful line", 8_000L, ScanQueuePolicy.SOURCE_NOTIFICATION, "n-1", contactUncertain = true))
            assertFalse(appKey, t1.canEnqueue(appKey, "Group: Alex", "hurtful line", 9_000L, ScanQueuePolicy.SOURCE_NOTIFICATION, "n-1", contactUncertain = true))

            // 2. Uncertain/null notification first -> named certain screen second admits ONE upgrade so API keeps best contact & context;
            //    a subsequent genuine repeat notification is still admitted because the 1-to-1 pair was consumed on both sides.
            val t2 = ScanDedupeTracker()
            assertTrue(appKey, t2.canEnqueue(appKey, null, "hurtful line", 1_000L, ScanQueuePolicy.SOURCE_NOTIFICATION, "n-1", contactUncertain = true))
            t2.record(appKey, null, "hurtful line", 1_000L, ScanQueuePolicy.SOURCE_NOTIFICATION, "n-1", contactUncertain = true)
            assertTrue(appKey, t2.canEnqueue(appKey, "Alex", "hurtful line", 5_000L, ScanQueuePolicy.SOURCE_SCREEN, "s-1", contactUncertain = false))
            t2.record(appKey, "Alex", "hurtful line", 5_000L, ScanQueuePolicy.SOURCE_SCREEN, "s-1", contactUncertain = false)
            // Re-checking the same screen occurrence stays dropped.
            assertFalse(appKey, t2.canEnqueue(appKey, "Alex", "hurtful line", 6_000L, ScanQueuePolicy.SOURCE_SCREEN, "s-1", contactUncertain = false))
            // A genuinely new repeat notification later still admits (1-to-1 pairing was finalized).
            assertTrue(appKey, t2.canEnqueue(appKey, "Alex", "hurtful line", 20_000L, ScanQueuePolicy.SOURCE_NOTIFICATION, "n-2", contactUncertain = true))

            // 3. Same-source non-WhatsApp screen capture whose header drops to null on redraw (same occurrenceId) -> dropped.
            val t3 = ScanDedupeTracker()
            val screenOcc = "$appKey:screen:sig:0"
            assertTrue(appKey, t3.canEnqueue(appKey, "Alex", "hurtful line", 1_000L, ScanQueuePolicy.SOURCE_SCREEN, screenOcc, contactUncertain = true))
            t3.record(appKey, "Alex", "hurtful line", 1_000L, ScanQueuePolicy.SOURCE_SCREEN, screenOcc, contactUncertain = true)
            assertFalse(appKey, t3.canEnqueue(appKey, null, "hurtful line", 8_000L, ScanQueuePolicy.SOURCE_SCREEN, screenOcc, contactUncertain = true))

            // 4. Genuinely unknown-contact message with no named twin is NEVER dropped (Rule 1).
            val t4 = ScanDedupeTracker()
            assertTrue(appKey, t4.canEnqueue(appKey, null, "only unknown line", 1_000L, ScanQueuePolicy.SOURCE_NOTIFICATION, "n-only", contactUncertain = true))

            // 5. Two distinct named certain chats saying the exact same words are NEVER collapsed (Rule 2).
            val t5 = ScanDedupeTracker()
            assertTrue(appKey, t5.canEnqueue(appKey, "Alex", "same words", 1_000L, ScanQueuePolicy.SOURCE_SCREEN, "s-alex", contactUncertain = false))
            t5.record(appKey, "Alex", "same words", 1_000L, ScanQueuePolicy.SOURCE_SCREEN, "s-alex", contactUncertain = false)
            assertTrue(appKey, t5.canEnqueue(appKey, "Sam", "same words", 2_000L, ScanQueuePolicy.SOURCE_NOTIFICATION, "n-sam", contactUncertain = false))

            // 6. Dual Apps second copy (userId=999) never collides with primary copy (userId=0).
            val t6 = ScanDedupeTracker()
            assertTrue(appKey, t6.canEnqueue(appKey, "Alex", "dual copy line", 1_000L, ScanQueuePolicy.SOURCE_SCREEN, "s-0", userId = 0, contactUncertain = false))
            t6.record(appKey, "Alex", "dual copy line", 1_000L, ScanQueuePolicy.SOURCE_SCREEN, "s-0", userId = 0, contactUncertain = false)
            assertTrue(appKey, t6.canEnqueue(appKey, null, "dual copy line", 2_000L, ScanQueuePolicy.SOURCE_NOTIFICATION, "n-999", userId = 999, contactUncertain = true))
        }
    }
}
