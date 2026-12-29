package com.familyshield.agent.enforcement

/** Token + request UUID assigned to one app-access request send attempt. */
internal data class AccessSendAttempt(
    val token: Long,
    val requestId: String,
)

/**
 * Pure JVM send-state tracker for block-screen parent requests ([BlockActivity]).
 *
 * Invariants:
 * - [AccessRequestUiState.WAITING] ("Request sent to your parent") is entered ONLY after
 *   [onSendSuccess] confirms the HTTP call succeeded.
 * - Any failure calls [onSendFailure] -> [AccessRequestUiState.FAILED], leaving the request
 *   retryable by the child with no background queue.
 * - For app-access requests ([beginAccessSend]), retrying from [AccessRequestUiState.FAILED] for
 *   the exact same child/enrollment and blocked app reuses the pending request UUID so if the
 *   server saved the first POST and only its reply was lost, retrying maps to the same parent
 *   question and push instead of creating a duplicate. The pending UUID is discarded on any new
 *   block ([onBlockChanged]), different child/enrollment or app, or completed decision.
 * - A monotonic [generation] token ensures a slow in-flight completion for an earlier blocked app
 *   or reason cannot overwrite the state after [onBlockChanged] (`singleTask` `onNewIntent` reuse).
 * - Taps while [AccessRequestUiState.SENDING], [AccessRequestUiState.WAITING], or
 *   [AccessRequestUiState.DENIED] are ignored so double-taps cannot fire duplicate requests.
 */
internal class BlockRequestSendTracker {
    var state: AccessRequestUiState = AccessRequestUiState.IDLE
        private set

    var activeRequestId: String? = null
        private set

    var activeRequestSentAtMs: Long = 0L
        private set

    private var generation: Long = 0L
    private var pendingAccessScopeKey: String? = null
    private var pendingAccessRequestId: String? = null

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

    /**
     * Starts an app-access send for [enrollmentKey] and [packageId], reusing the pending UUID on
     * retry after [AccessRequestUiState.FAILED] for the same enrollment + app, and generating a
     * fresh UUID via [newRequestId] otherwise.
     */
    fun beginAccessSend(
        enrollmentKey: String?,
        packageId: String,
        newRequestId: () -> String,
    ): AccessSendAttempt? {
        val scopeKey = accessScopeKey(enrollmentKey, packageId)
        val reuseId = if (
            state == AccessRequestUiState.FAILED &&
            pendingAccessRequestId != null &&
            pendingAccessScopeKey == scopeKey
        ) {
            pendingAccessRequestId
        } else {
            null
        }
        val token = beginSend() ?: return null
        val requestId = reuseId ?: newRequestId().also {
            pendingAccessScopeKey = scopeKey
            pendingAccessRequestId = it
        }
        return AccessSendAttempt(token = token, requestId = requestId)
    }

    /** Confirms the request for [token] succeeded; ignores stale completions and clears retry UUID. */
    fun onSendSuccess(token: Long, requestId: String?, sentAtMs: Long): Boolean {
        if (token != generation || state != AccessRequestUiState.SENDING) return false
        state = AccessRequestUiState.WAITING
        activeRequestId = requestId
        activeRequestSentAtMs = sentAtMs
        pendingAccessScopeKey = null
        pendingAccessRequestId = null
        return true
    }

    /** Records that the request for [token] failed; preserves pending retry UUID and never enters WAITING. */
    fun onSendFailure(token: Long): Boolean {
        if (token != generation || state != AccessRequestUiState.SENDING) return false
        state = AccessRequestUiState.FAILED
        activeRequestId = null
        activeRequestSentAtMs = 0L
        return true
    }

    /** Invalidates any in-flight request, clears pending retry UUID, and resets UI state when the block switches. */
    fun onBlockChanged() {
        generation += 1L
        state = AccessRequestUiState.IDLE
        activeRequestId = null
        activeRequestSentAtMs = 0L
        pendingAccessScopeKey = null
        pendingAccessRequestId = null
    }

    /** Applies an explicit parent decision resolved by [RequestReplyPolicy.resolveAccessRequestState]. */
    fun onDecisionResolved(nextState: AccessRequestUiState): Boolean {
        if (state != AccessRequestUiState.WAITING || nextState == state) return false
        state = nextState
        pendingAccessScopeKey = null
        pendingAccessRequestId = null
        return true
    }

    private fun accessScopeKey(enrollmentKey: String?, packageId: String): String =
        "${enrollmentKey.orEmpty().trim()}|${packageId.trim().lowercase()}"
}
