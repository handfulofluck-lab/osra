package com.familyshield.agent.social

internal data class CaptureConversationState(
    val key: String,
    val signatures: LinkedHashSet<String>,
    val nextOccurrenceId: Long,
    val touchedAtMs: Long,
    val lastVisible: List<String>,
    val history: List<String?>,
    val tailItemCount: Int?,
)

internal interface ConversationCaptureStateStore {
    fun load(): List<CaptureConversationState>
    fun save(states: List<CaptureConversationState>)
    fun clear()
    fun invalidate(appKey: String)
}

internal object ConversationCaptureRetention {
    const val TTL_MS: Long = 7L * 24L * 60L * 60L * 1000L
    const val MAX_HISTORY_PER_CONVERSATION = 200
    const val MAX_GLOBAL_HISTORY = 5000
    const val MAX_CONVERSATIONS = 32
    private const val MAX_SIGNATURES = 128
    private const val MAX_VISIBLE = 20

    fun prune(states: List<CaptureConversationState>, nowMs: Long): List<CaptureConversationState> {
        val retained = states.mapNotNull { state ->
            if (state.touchedAtMs < nowMs - TTL_MS) return@mapNotNull null
            state.copy(
                signatures = LinkedHashSet(state.signatures.toList().takeLast(MAX_SIGNATURES)),
                lastVisible = state.lastVisible.takeLast(MAX_VISIBLE),
                history = state.history.takeLast(MAX_HISTORY_PER_CONVERSATION),
            )
        }.toMutableList()
        while (retained.size > MAX_CONVERSATIONS) retained.removeAt(0)
        var historyCount = retained.sumOf { it.history.size }
        while (historyCount > MAX_GLOBAL_HISTORY && retained.isNotEmpty()) {
            historyCount -= retained.removeAt(0).history.size
        }
        return retained
    }
}
