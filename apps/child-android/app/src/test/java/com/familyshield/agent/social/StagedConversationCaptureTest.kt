package com.familyshield.agent.social

import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

/** Mutants killed: dropping eligibility, scope, occurrence ID, elapsed time, or any invalidation path. */
class StagedConversationCaptureTest {
    private class Sink : StagedChatLineSink {
        val lines = mutableListOf<StagedChatLine>()
        val invalidated = mutableListOf<ConversationScope>()
        override fun onLine(line: StagedChatLine) { lines += line }
        override fun onScopeInvalidated(scope: ConversationScope) { invalidated += scope }
    }

    @Test
    fun `eligible occurrence reaches sink with exact scope occurrence and elapsed time`() {
        val sink = Sink()
        val capture = capture(sink = sink, elapsedRealtime = { 42L })

        capture.onCapture(
            appPackage = "com.whatsapp",
            verifiedChatKey = "verified-chat",
            direction = Direction.OUTBOUND,
            occurrenceId = "occurrence-7",
            redactedText = "redacted line",
        )

        assertEquals(
            listOf(
                StagedChatLine(
                    scope = ConversationScope("pairing-1", "com.whatsapp", "verified-chat"),
                    occurrenceId = "occurrence-7",
                    observedAtElapsedMs = 42L,
                    direction = Direction.OUTBOUND,
                    redactedText = "redacted line",
                ),
            ),
            sink.lines,
        )
    }

    @Test
    fun `ambiguous direction chat key or blank text emits nothing`() {
        val sink = Sink()
        val capture = capture(sink = sink)

        capture.onCapture("com.whatsapp", "verified-chat", null, "occ-1", "redacted")
        capture.onCapture("com.whatsapp", null, Direction.INBOUND, "occ-2", "redacted")
        capture.onCapture("com.whatsapp", "verified-chat", Direction.INBOUND, "occ-3", " ")

        assertTrue(sink.lines.isEmpty())
    }

    @Test
    fun `loss of eligibility invalidates every retained scope`() {
        val sink = Sink()
        var eligible = true
        val capture = capture(sink = sink, eligible = { eligible })
        capture.onCapture("com.whatsapp", "chat-1", Direction.INBOUND, "occ-1", "one")
        capture.onCapture("com.whatsapp.w4b", "chat-2", Direction.OUTBOUND, "occ-2", "two")

        eligible = false
        capture.onCapture("com.whatsapp", "chat-1", Direction.INBOUND, "occ-3", "three")

        assertEquals(2, sink.lines.size)
        assertEquals(sink.lines.map { it.scope }.toSet(), sink.invalidated.toSet())
        assertEquals(2, sink.lines.size)
    }

    @Test
    fun `pairing callback and generation change invalidate old scope`() {
        val sink = Sink()
        var generation = "pairing-1"
        val capture = capture(sink = sink, pairingGeneration = { generation })
        capture.onCapture("com.whatsapp", "chat-1", Direction.INBOUND, "occ-1", "one")

        capture.onPairingChanged()
        assertEquals(listOf(sink.lines.single().scope), sink.invalidated)

        capture.onCapture("com.whatsapp", "chat-1", Direction.INBOUND, "occ-2", "two")
        generation = "pairing-2"
        capture.onCapture("com.whatsapp", "chat-1", Direction.INBOUND, "occ-3", "three")

        assertEquals(2, sink.invalidated.size)
        assertEquals("pairing-1", sink.invalidated[1].pairingGeneration)
        assertEquals("pairing-2", sink.lines.last().scope.pairingGeneration)
    }

    @Test
    fun `retainOnly invalidates only scopes whose app opted out`() {
        val sink = Sink()
        val capture = capture(sink = sink)
        capture.onCapture("com.whatsapp", "chat-1", Direction.INBOUND, "occ-1", "one")
        capture.onCapture("com.whatsapp.w4b", "chat-2", Direction.INBOUND, "occ-2", "two")

        capture.retainOnly { scope -> scope.appPackage == "com.whatsapp.w4b" }
        capture.onCapture("com.whatsapp.w4b", "chat-2", Direction.INBOUND, "occ-4", "four")

        assertEquals(listOf("com.whatsapp"), sink.invalidated.map { it.appPackage })
        assertEquals(
            listOf("com.whatsapp", "com.whatsapp.w4b", "com.whatsapp.w4b"),
            sink.lines.map { it.scope.appPackage },
        )
    }

    @Test
    fun `scope tracking is bounded and evicts the oldest chat`() {
        val sink = Sink()
        val capture = capture(sink = sink)

        repeat(33) { index ->
            capture.onCapture("com.whatsapp", "chat-$index", Direction.INBOUND, "occ-$index", "line")
        }

        assertEquals(33, sink.lines.size)
        assertEquals(
            listOf(ConversationScope("pairing-1", "com.whatsapp", "chat-0")),
            sink.invalidated,
        )
    }

    @Test
    fun `missing pairing generation emits nothing`() {
        val sink = Sink()
        val capture = capture(sink = sink, pairingGeneration = { null })

        capture.onCapture("com.whatsapp", "chat-1", Direction.INBOUND, "occ-1", "line")

        assertTrue(sink.lines.isEmpty())
    }

    private fun capture(
        sink: StagedChatLineSink,
        eligible: () -> Boolean = { true },
        pairingGeneration: () -> String? = { "pairing-1" },
        elapsedRealtime: () -> Long = { 1000L },
    ) = StagedConversationCapture(
        eligible = eligible,
        pairingGeneration = pairingGeneration,
        elapsedRealtime = elapsedRealtime,
    ).apply { setSink(sink) }
}
