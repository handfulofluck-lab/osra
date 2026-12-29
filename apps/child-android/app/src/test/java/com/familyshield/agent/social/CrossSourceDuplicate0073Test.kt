package com.familyshield.agent.social

import java.io.File
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * ADR-0073: a message seen in its notification and later in the open chat is checked once. The names are the rows of
 * the ADR. Every row runs for each monitored app and counts how many copies are admitted.
 */
class CrossSourceDuplicate0073Test {

    private class Phone(private val app: String) {
        private var tracker = ScanDedupeTracker()
        private var ids = 0
        var admitted = 0
            private set

        /** N: a copy from a notification. */
        fun n(atMs: Long, contact: String? = "Alex", id: String? = "n-${ids++}") = copy(ScanQueuePolicy.SOURCE_NOTIFICATION, atMs, contact, id)

        /** S: a copy from the open chat. */
        fun s(atMs: Long, contact: String? = "Alex", id: String? = "s-${ids++}", arrivedAfterMs: Long? = null, app: String = this.app) =
            copy(ScanQueuePolicy.SOURCE_SCREEN, atMs, contact, id, arrivedAfterMs, app)

        fun restart() { tracker = ScanDedupeTracker() }

        private fun copy(source: String, atMs: Long, contact: String?, id: String?, arrivedAfterMs: Long? = null, app: String = this.app): Boolean {
            val new = tracker.canEnqueue(app, contact, "send pics", atMs, source, id, arrivedAfterMs = arrivedAfterMs)
            if (new) { tracker.record(app, contact, "send pics", atMs, source, id); admitted++ }
            return new
        }
    }

    private fun row(name: String, admitted: Int, steps: Phone.() -> Unit) = MonitoredApps.APP_KEYS.forEach { app ->
        assertEquals("$name in $app", admitted, Phone(app).apply(steps).admitted)
    }

    private val min = 60_000L

    @Test
    fun `S1b and L1 - a chat opened within 30 minutes is not checked again, later it is`() {
        row("S1b", 1) { n(0); s(21 * min) }
        row("L1 at 30 minutes", 1) { n(0); s(30 * min) }
        row("L1 one millisecond later", 2) { n(0); s(30 * min + 1) }
    }

    @Test
    fun `S1 and P1 - the memory ends with the process`() {
        row("S1", 2) { n(0); restart(); s(min) }
        row("P1", 2) { n(0); s(min, id = "o"); restart(); s(2 * min, id = "o") }
    }

    @Test
    fun `L2 - within one source the limit stays ten minutes`() {
        row("L2 without an id, inside", 1) { s(0, id = null); s(10 * min, id = null) }
        row("L2 without an id", 2) { s(0, id = null); s(10 * min + 1, id = null) }
        row("L2 with an id", 2) { s(0, id = "o"); s(10 * min + 1, id = "o") }
    }

    @Test
    fun `R1 to R4 - each copy stands for one copy of the other source, in both orders`() {
        row("R1", 2) { n(0); s(min); s(min) }
        row("R2", 2) { n(0); n(1); s(min); s(min) }
        row("R3", 2) { s(0); s(0); n(min) }
        row("R4", 2) { s(0); n(min); n(min + 1) }
    }

    @Test
    fun `a redraw of the matched line stays silent`() = row("redraw", 1) { n(0); s(min, id = "o"); s(25 * min, id = "o") }

    // Mutant: add a receipt each time a notification is shown again.
    @Test
    fun `a notification shown again after ten minutes still stands for one line only`() =
        row("shown again", 3) { n(0, id = "n"); n(11 * min, id = "n"); s(12 * min); s(12 * min) }

    @Test
    fun `Z1 to Z4 - a copy without an id uses up its match as well`() {
        row("Z1", 2) { n(0); s(min, id = null); s(2 * min, id = null) }
        row("Z2", 3) { n(0); s(min, id = null); s(2 * min, id = null); s(13 * min, id = null) }
        row("Z3", 2) { n(0); s(min, id = null); s(2 * min, id = "a") }
        row("Z4", 2) { n(0); s(min, id = "a"); s(2 * min, id = null) }
    }

    @Test
    fun `U1 to U4 - only the same known name matches`() {
        row("U1", 2) { n(0, contact = " "); s(min) }
        row("U2", 2) { n(0); s(min, contact = "Sam") }
        row("U3", 2) { n(0); s(min, contact = null) }
        row("both unknown", 2) { n(0, contact = null); s(min, contact = null) }
        row("U4", 3) { n(0); n(0, contact = null); s(min); s(min, contact = "Sam") }
    }

    @Test
    fun `C8a - a clock that went back matches nothing`() = row("C8a", 2) { n(30_000); s(29_999) }

    @Test
    fun `the same words in two apps are two messages`() {
        val p = Phone("whatsapp")
        p.n(0)
        p.s(min, app = "telegram")
        assertEquals(2, p.admitted)
    }

    // Mutant: ignore arrivedAfterMs. The earlier message was never on the screen, so its copy is still unclaimed.
    @Test
    fun `new words like an older notification are checked when they arrive in the open chat`() {
        row("arrived in the open chat", 2) { n(0); s(20 * min, arrivedAfterMs = 19 * min) }
        row("its own notification came with it", 1) { n(20 * min - 3_000); s(20 * min, arrivedAfterMs = 20 * min - 1_000) }
        row("edge of the allowance", 1) { n(10 * min - ScanDedupeTracker.ARRIVAL_SLACK_MS); s(20 * min, arrivedAfterMs = 10 * min) }
        row("just outside it", 2) { n(10 * min - ScanDedupeTracker.ARRIVAL_SLACK_MS - 1); s(20 * min, arrivedAfterMs = 10 * min) }
    }

    @Test
    fun `the open chat says since when a line can have arrived, for appended lines only`() {
        var now = 1_000L
        val chat = ConversationCapturePolicy.SeenTracker(clock = { now })
        fun read(vararg lines: Pair<Int, String>, count: Int) = chat.newCaptures(
            "whatsapp",
            ConversationCapturePolicy.Conversation(
                contact = "Alex", messages = lines.map { it.second }, directions = lines.map { Direction.INBOUND },
                listItemCount = count, itemIndexes = lines.map { it.first },
            ),
        ).map { it.text to it.arrivedAfterMs }

        assertEquals("first look at the chat", listOf("old" to null, "ok" to null), read(0 to "old", 1 to "ok", count = 2))
        now = 5_000L
        assertEquals(listOf("new" to 1_000L), read(0 to "old", 1 to "ok", 2 to "new", count = 3))
        now = 9_000L
        assertEquals("a repeated text at the end", listOf("ok" to 5_000L), read(3 to "ok", count = 4))

        chat.newCaptures(
            "whatsapp",
            ConversationCapturePolicy.Conversation(
                contact = "Sam", messages = listOf("c", "d"), directions = List(2) { Direction.INBOUND },
                listItemCount = 4, itemIndexes = listOf(2, 3),
            ),
        )
        val scrolledUp = chat.newCaptures(
            "whatsapp",
            ConversationCapturePolicy.Conversation(
                contact = "Sam", messages = listOf("a", "b", "c"), directions = List(3) { Direction.INBOUND },
                listItemCount = 4, itemIndexes = listOf(0, 1, 2),
            ),
        )
        assertTrue("the older lines are captured", scrolledUp.map { it.text }.containsAll(listOf("a", "b")))
        assertEquals("no line of an older page says it has just arrived", setOf(null), scrolledUp.map { it.arrivedAfterMs }.toSet())
    }

    /** ADR-0096. Mutants: always 0; always the last visit; a line without a known count counts as read before. */
    @Test
    fun `the open chat says when it may have read a line before, and how old the line can be at most`() {
        var now = 1_000L
        val chat = ConversationCapturePolicy.SeenTracker(clock = { now })
        fun read(vararg lines: Pair<Int, String>, count: Int?) = chat.newCaptures(
            "whatsapp",
            ConversationCapturePolicy.Conversation(
                contact = "Alex", messages = lines.map { it.second }, directions = lines.map { Direction.INBOUND },
                listItemCount = count, itemIndexes = if (count == null) emptyList() else lines.map { it.first },
            ),
        ).map { it.text to it.maybeReadSince }

        assertEquals("a chat not read before", listOf("old" to 0L, "ok" to 0L), read(0 to "old", 1 to "ok", count = 2))
        now = 5_000L
        assertEquals("not older than the last look", listOf("new" to 1_000L), read(0 to "old", 1 to "ok", 2 to "new", count = 3))
        now = 9_000L
        assertEquals("the same words in the chat that stays open", listOf("ok" to 5_000L), read(3 to "ok", count = 4))
        now = 12_000L
        assertEquals("lines that can't be counted have no mark", listOf("later" to null), read(4 to "later", count = null))
        now = 15_000L
        assertEquals("nor has the next one, the last count is gone", listOf("last" to null), read(5 to "last", count = 6))
    }

    /** The readers hand the two times on. Both classes need a running phone, so this reads the source. */
    @Test
    fun `the notification reader uses the phone's clock and the chat reader hands on the arrival`() {
        fun source(path: String) = listOf("src/$path", "app/src/$path").map(::File).first { it.exists() }.readText()
        assertTrue(
            source("full/java/com/familyshield/agent/services/NotificationCaptureService.kt")
                .substringAfter("queue.enqueue(").substringBefore("\n            )").contains("admittedAtMs = System.currentTimeMillis()"),
        )
        assertTrue(
            source("full/java/com/familyshield/agent/services/NotificationCaptureService.kt")
                .substringAfter("queue.enqueue(").substringBefore("\n            )").contains("writtenAtMs = capture.writtenAtMs"),
        )
        assertTrue(source("main/java/com/familyshield/agent/social/SocialCapture.kt").contains("arrivedAfterMs = assessed.arrivedAfterMs"))
        assertTrue(source("main/java/com/familyshield/agent/social/SocialCapture.kt").contains("maybeReadSince = assessed.maybeReadSince"))
    }
}
