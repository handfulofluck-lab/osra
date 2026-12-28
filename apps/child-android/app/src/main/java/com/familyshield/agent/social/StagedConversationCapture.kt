package com.familyshield.agent.social

internal class StagedConversationCapture(
    private val eligible: () -> Boolean,
    private val pairingGeneration: () -> String?,
    private val elapsedRealtime: () -> Long,
) {
    private var sink: StagedChatLineSink? = null
    private var activePairingGeneration: String? = null
    private val scopes = linkedSetOf<ConversationScope>()

    @Synchronized
    fun setSink(sink: StagedChatLineSink) {
        if (this.sink === sink) return
        invalidateAllLocked()
        this.sink = sink
    }

    @Synchronized
    fun onCapture(
        appPackage: String,
        verifiedChatKey: String?,
        direction: Direction?,
        occurrenceId: String,
        redactedText: String,
        profileUserId: Int = 0,
    ) {
        if (!eligible()) {
            invalidateAllLocked()
            return
        }
        val generation = pairingGeneration()?.takeUnless { it.isNullOrBlank() } ?: run {
            invalidateAllLocked()
            return
        }
        if (activePairingGeneration != null && activePairingGeneration != generation) {
            invalidateAllLocked()
        }
        activePairingGeneration = generation
        if (verifiedChatKey.isNullOrBlank() || direction == null || redactedText.isBlank()) return

        val scope = ConversationScope(generation, appPackage, verifiedChatKey, profileUserId)
        val currentSink = sink ?: return
        if (scope !in scopes && scopes.size >= MAX_SCOPES) {
            invalidateLocked(scopes.first())
        }
        scopes += scope
        val line = StagedChatLine(
            scope = scope,
            occurrenceId = occurrenceId,
            observedAtElapsedMs = elapsedRealtime(),
            direction = direction,
            redactedText = redactedText,
        )
        runCatching { currentSink.onLine(line) }
    }

    @Synchronized
    fun onPairingChanged() = invalidateAllLocked()

    @Synchronized
    fun invalidateAll() = invalidateAllLocked()

    @Synchronized
    fun retainOnly(keep: (ConversationScope) -> Boolean) {
        scopes.filterNot(keep).forEach(::invalidateLocked)
    }

    private fun invalidateAllLocked() {
        scopes.toList().forEach(::invalidateLocked)
        activePairingGeneration = null
    }

    private fun invalidateLocked(scope: ConversationScope) {
        scopes -= scope
        sink?.let { runCatching { it.onScopeInvalidated(scope) } }
    }

    private companion object {
        const val MAX_SCOPES = 32
    }
}
