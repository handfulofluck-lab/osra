package com.familyshield.agent.social

/** Device-local identity of an eligible chat within one active staging pairing. */
internal data class ConversationScope(
    val pairingGeneration: String,
    val appPackage: String,
    val verifiedChatKey: String,
)

internal enum class Direction { INBOUND, OUTBOUND }

/** A new eligible visible row, emitted only after opt-in, direction verification and redaction. */
internal data class StagedChatLine(
    val scope: ConversationScope,
    val occurrenceId: String,
    val observedAtElapsedMs: Long,
    val direction: Direction,
    val redactedText: String,
)

/** In-memory handoff from staged capture to the bounded context buffer. */
internal interface StagedChatLineSink {
    fun onLine(line: StagedChatLine)

    /** Drops buffered context and pending updates on opt-out, withdrawal or re-pair. */
    fun onScopeInvalidated(scope: ConversationScope)
}
