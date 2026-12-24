package com.familyshield.agent.social

/** Device-local identity of an eligible chat within one active staging pairing. */
internal data class ConversationScope(
    val pairingGeneration: String,
    val appPackage: String,
    /** A verified chat key or a device-only pseudonym for an uncertain source. */
    val verifiedChatKey: String,
    /** #1642: Android user profile id (`0` = primary, `> 0` = Dual Messenger / Dual Apps clone). */
    val profileUserId: Int = 0,
)

enum class Direction { INBOUND, OUTBOUND, UNKNOWN }

/** A newly admitted redacted row; direction is UNKNOWN when its source cannot verify it. */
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
