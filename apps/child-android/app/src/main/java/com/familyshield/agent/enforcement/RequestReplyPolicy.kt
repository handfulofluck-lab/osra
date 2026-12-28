package com.familyshield.agent.enforcement

import com.familyshield.agent.network.dto.RequestDecisionDto
import java.time.Instant
import java.util.concurrent.CopyOnWriteArrayList

/**
 * Explicit request state for C-02 (`BlockedAppScreen`) and fallback `BlockScreen`.
 *
 * #1295 (Codex acceptance): [DENIED] is entered ONLY when there is an explicit parent decision
 * (`kept_blocked`) matching the active request — never from a still-blocked rule sync alone.
 *
 * Offline / failed send: [WAITING] is entered ONLY after `POST /v1/alerts/internal` succeeds;
 * any network or server failure enters [FAILED] so the screen says so and stays retryable with no
 * background queue.
 */
enum class AccessRequestUiState {
    IDLE,
    SENDING,
    WAITING,
    FAILED,
    DENIED,
}

/** Explicit live reply outcome for C-03 (`AskParentScreen`, #1295 / Ahmed row B4). */
enum class TimeRequestReplyKind {
    WAITING,
    GRANTED,
    DECLINED,
}

data class TimeRequestReply(
    val kind: TimeRequestReplyKind,
    val grantedMinutes: Int? = null,
)

/**
 * Pure JVM policy deciding when C-02 (`BlockActivity`) and C-03 (`AskParentActivity`) should
 * transition out of "Waiting for a reply" (#1295).
 */
object RequestReplyPolicy {

    /** Tolerance for modest device vs server clock skew when matching timestamped decisions. */
    internal const val CLOCK_SKEW_MS: Long = 5L * 60L * 1000L

    /**
     * Resolves the C-02 app-access request UI state against server-projected explicit decisions.
     *
     * Rules:
     * - If the child is not waiting (`currentState != WAITING`), returns [currentState] unchanged.
     * - If an explicit `kept_blocked` decision carries a `requestId` and [activeRequestId] is set,
     *   ONLY an exact `requestId` match transitions to [AccessRequestUiState.DENIED] (an earlier
     *   denied request for the same app cannot deny a newer request).
     * - If either side lacks a `requestId` (legacy/fallback), requires case-insensitive `packageId`
     *   equality AND `resolvedAt >= requestSentAtMs - CLOCK_SKEW_MS`.
     * - An unrelated rules sync or a still-blocked rule without a matching explicit decision keeps
     *   [AccessRequestUiState.WAITING].
     */
    fun resolveAccessRequestState(
        currentState: AccessRequestUiState,
        activePackageId: String,
        activeRequestId: String?,
        requestSentAtMs: Long,
        decisions: List<RequestDecisionDto>,
    ): AccessRequestUiState {
        if (currentState != AccessRequestUiState.WAITING) return currentState
        val pkg = activePackageId.trim()
        if (pkg.isEmpty() || decisions.isEmpty()) return AccessRequestUiState.WAITING
        val reqId = activeRequestId?.trim()?.takeIf { it.isNotEmpty() }

        val matched = decisions.any { entry ->
            if (!entry.requestType.equals("access", ignoreCase = true)) return@any false
            if (!entry.decision.equals("kept_blocked", ignoreCase = true)) return@any false
            val entryReqId = entry.requestId?.trim()?.takeIf { it.isNotEmpty() }
            if (reqId != null && entryReqId != null) {
                return@any reqId == entryReqId
            }
            val entryPkg = entry.packageId?.trim().orEmpty()
            if (!entryPkg.equals(pkg, ignoreCase = true)) return@any false
            val resolvedMs = parseIsoMs(entry.resolvedAt) ?: return@any false
            resolvedMs >= requestSentAtMs - CLOCK_SKEW_MS
        }
        return if (matched) AccessRequestUiState.DENIED else AccessRequestUiState.WAITING
    }

    /**
     * Resolves the C-03 screen-time request reply state (#1295 / Ahmed row B4).
     *
     * Returns null when no request is waiting. Returns [TimeRequestReplyKind.GRANTED] on an
     * immediate `bonus_time` delivery, an observed increase in `bonusMinutesToday` above
     * [baselineBonusMinutes], or a matching server `grant` decision; returns
     * [TimeRequestReplyKind.DECLINED] ONLY on an explicit server `decline` decision resolved
     * at or after `pendingSentAtMs - CLOCK_SKEW_MS`; otherwise stays [TimeRequestReplyKind.WAITING].
     */
    fun resolveTimeRequestReply(
        isWaiting: Boolean,
        pendingSentAtMs: Long,
        baselineBonusMinutes: Int,
        currentBonusMinutes: Int,
        decisions: List<RequestDecisionDto>,
        liveGrantedMinutes: Int? = null,
        excludedDecisionKeys: Set<String> = emptySet(),
        activeRequestId: String? = null,
    ): TimeRequestReply? {
        if (!isWaiting) return null
        if (liveGrantedMinutes != null && liveGrantedMinutes > 0) {
            return TimeRequestReply(TimeRequestReplyKind.GRANTED, grantedMinutes = liveGrantedMinutes)
        }
        if (currentBonusMinutes > baselineBonusMinutes) {
            return TimeRequestReply(
                TimeRequestReplyKind.GRANTED,
                grantedMinutes = currentBonusMinutes - baselineBonusMinutes,
            )
        }
        for (entry in decisions) {
            if (!entry.requestType.equals("time", ignoreCase = true)) continue
            // #1486 review (Codex): a reply already visible before this request was sent answers an
            // earlier request, even when its timestamp falls inside the clock-skew window.
            if (decisionKey(entry) in excludedDecisionKeys) continue
            // #1486 review (Codex): when this request carries an id, only a decision with the same id answers it.
            // A decision with another id, or with none (an older request), belongs to a different request even
            // if it was first synchronized after this one was sent.
            val reqId = activeRequestId?.trim()?.takeIf { it.isNotEmpty() }
            if (reqId != null && entry.requestId?.trim() != reqId) continue
            val resolvedMs = parseIsoMs(entry.resolvedAt) ?: continue
            if (resolvedMs < pendingSentAtMs - CLOCK_SKEW_MS) continue
            if (entry.decision.equals("grant", ignoreCase = true)) {
                val mins = entry.minutes?.takeIf { it > 0 }
                return TimeRequestReply(TimeRequestReplyKind.GRANTED, grantedMinutes = mins)
            }
            if (entry.decision.equals("decline", ignoreCase = true)) {
                return TimeRequestReply(TimeRequestReplyKind.DECLINED)
            }
        }
        return TimeRequestReply(TimeRequestReplyKind.WAITING)
    }

    /**
     * Stable identity of a projected decision, used to remember which time replies were already
     * visible when a C-03 request was sent (#1486 review: successive requests).
     */
    fun decisionKey(entry: RequestDecisionDto): String =
        listOf(
            entry.requestType.trim().lowercase(),
            entry.decision.trim().lowercase(),
            entry.requestId?.trim().orEmpty(),
            entry.minutes?.toString().orEmpty(),
            entry.resolvedAt.trim(),
        ).joinToString("|")

    /** Keys of the time-request replies visible in [decisions] (the pre-send snapshot). */
    fun timeDecisionKeys(decisions: List<RequestDecisionDto>): Set<String> =
        decisions.asSequence()
            .filter { it.requestType.equals("time", ignoreCase = true) }
            .map { decisionKey(it) }
            .toSet()

    private fun parseIsoMs(iso: String): Long? =
        iso.trim().takeIf { it.isNotEmpty() }?.let { raw ->
            runCatching { Instant.parse(raw).toEpochMilli() }.getOrNull()
        }
}

/**
 * In-process live wake from [com.familyshield.agent.commands.CommandDispatcher] when `bonus_time`
 * lands so an open C-03 screen clears "Waiting for a reply" immediately without waiting on HTTP.
 */
object RequestDecisionNotifier {
    private val timeGrantListeners = CopyOnWriteArrayList<(Int) -> Unit>()

    fun addTimeGrantListener(listener: (Int) -> Unit) {
        timeGrantListeners += listener
    }

    fun removeTimeGrantListener(listener: (Int) -> Unit) {
        timeGrantListeners -= listener
    }

    fun notifyTimeGranted(minutes: Int) {
        if (minutes <= 0) return
        timeGrantListeners.forEach { runCatching { it(minutes) } }
    }
}
