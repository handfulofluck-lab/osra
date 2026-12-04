package com.familyshield.agent.social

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
}
