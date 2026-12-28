package com.familyshield.agent.enforcement

/**
 * Pure JVM send-state tracker for block-screen parent requests ([BlockActivity]).
 *
 * Invariants:
 * - [AccessRequestUiState.WAITING] ("Request sent to your parent") is entered ONLY after
 *   [onSendSuccess] confirms the HTTP call succeeded.
 * - Any failure calls [onSendFailure] -> [AccessRequestUiState.FAILED], leaving the request
 *   retryable by the child with no background queue.
 * - A monotonic [generation] token ensures a slow in-flight completion for an earlier blocked app
 *   or reason cannot overwrite the state after [onBlockChanged] (`singleTask` `onNewIntent` reuse).
 * - Taps while [AccessRequestUiState.SENDING], [AccessRequestUiState.WAITING], or
 *   [AccessRequestUiState.DENIED] are ignored by [beginSend] so double-taps cannot fire duplicate
 *   requests.
 */
internal class BlockRequestSendTracker {
    var state: AccessRequestUiState = AccessRequestUiState.IDLE
        private set

    var activeRequestId: String? = null
        private set

    var activeRequestSentAtMs: Long = 0L
        private set

    private var generation: Long = 0L

    /** Starts a send from [AccessRequestUiState.IDLE] or [AccessRequestUiState.FAILED]; returns null if busy or already sent. */
    fun beginSend(): Long? {
        if (state != AccessRequestUiState.IDLE && state != AccessRequestUiState.FAILED) {
            return null
        }
        generation += 1L
        state = AccessRequestUiState.SENDING
        activeRequestId = null
        activeRequestSentAtMs = 0L
        return generation
    }

    /** Confirms the request for [token] succeeded; ignores stale completions. */
    fun onSendSuccess(token: Long, requestId: String?, sentAtMs: Long): Boolean {
        if (token != generation || state != AccessRequestUiState.SENDING) return false
        state = AccessRequestUiState.WAITING
        activeRequestId = requestId
        activeRequestSentAtMs = sentAtMs
        return true
    }

    /** Records that the request for [token] failed; never enters WAITING and ignores stale completions. */
    fun onSendFailure(token: Long): Boolean {
        if (token != generation || state != AccessRequestUiState.SENDING) return false
        state = AccessRequestUiState.FAILED
        activeRequestId = null
        activeRequestSentAtMs = 0L
        return true
    }

    /** Invalidates any in-flight request and resets UI state when the block switches to another app or reason. */
    fun onBlockChanged() {
        generation += 1L
        state = AccessRequestUiState.IDLE
        activeRequestId = null
        activeRequestSentAtMs = 0L
    }

    /** Applies an explicit parent decision resolved by [RequestReplyPolicy.resolveAccessRequestState]. */
    fun onDecisionResolved(nextState: AccessRequestUiState): Boolean {
        if (state != AccessRequestUiState.WAITING || nextState == state) return false
        state = nextState
        return true
    }
}
