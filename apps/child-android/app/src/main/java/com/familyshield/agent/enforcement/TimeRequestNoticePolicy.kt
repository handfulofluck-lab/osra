package com.familyshield.agent.enforcement

import com.familyshield.agent.network.dto.RequestDecisionDto
import java.time.Instant

/**
 * A child-initiated "more time" request tracked independently of UI spinner state so a matched
 * parent answer still produces one child notification even if [com.familyshield.agent.commands.CommandDispatcher]
 * already cleared the waiting card before [com.familyshield.agent.data.RuleRepository.refresh] finishes (#1710).
 */
data class TrackedTimeRequest(
    val requestId: String? = null,
    val sentAtMs: Long,
    val seenDecisionKeys: Set<String> = emptySet(),
)

/** One de-duplicated child notification to display for a matched parent answer (#1710). */
data class TimeRequestNotice(
    val decisionKey: String,
    val kind: TimeRequestReplyKind,
    val grantedMinutes: Int? = null,
    val matchedRequestId: String? = null,
    val resolvedAtMs: Long,
)

/** Pure output of [TimeRequestNoticePolicy.selectNewNotices]: notices to post plus next persisted state. */
data class TimeRequestNoticePlan(
    val notices: List<TimeRequestNotice>,
    val announcedKeys: Set<String>,
    val remainingRequests: List<TrackedTimeRequest>,
)

/**
 * Pure JVM policy routing server-projected time-request decisions (`recentRequestDecisions` from
 * `ruleSync.ts`) to a de-duplicated child notice whenever [com.familyshield.agent.ui.request.AskParentActivity]
 * is not in front (#1710).
 *
 * Guarantees:
 * - No notice is posted while `AskParentActivity` is visible (the screen already shows the reply live).
 * - Each server decision is announced at most once (`decisionKey` persisted in [announcedKeys]).
 * - Only decisions matching a child-sent request (`TrackedTimeRequest`) emit a notice; historical
 *   decisions already present at send time or proactive parent bonus grants produce no false notice.
 * - Matches `requestId` strictly when the tracked request carries one (matching #1486), and falls
 *   back to `resolvedAt >= sentAtMs - CLOCK_SKEW_MS` only for legacy requests without a `requestId`.
 */
object TimeRequestNoticePolicy {

    /** Matches server `REQUEST_DECISION_WINDOW_MS` (2 hours in `services/api/src/lib/ruleSync.ts`). */
    const val TRACKING_WINDOW_MS: Long = 2L * 60L * 60L * 1000L

    /** Cap on persisted announced decision keys to keep SharedPreferences bounded. */
    const val MAX_ANNOUNCED_KEYS: Int = 50

    /** Dedicated notification ID range (7600..8623), disjoint from existing agent IDs. */
    internal const val NOTIFICATION_ID_BASE: Int = 7600
    internal const val NOTIFICATION_ID_SPAN: Int = 1024

    fun notificationIdFor(decisionKey: String): Int =
        NOTIFICATION_ID_BASE + ((decisionKey.hashCode() and 0x7fffffff) % NOTIFICATION_ID_SPAN)

    /**
     * Returns the projected server decision keys that genuinely match the pending child request
     * and the reply kind actually shown in foreground. A live `bonus_time` grant shown as
     * [TimeRequestReplyKind.GRANTED] returns an empty set when only a `"decline"` decision exists,
     * so a never-shown decline is never consumed and still surfaces as a notice (#1710, Codex review).
     */
    fun matchingDecisionKeys(
        decisions: List<RequestDecisionDto>,
        activeRequestId: String?,
        pendingSentAtMs: Long,
        excludedDecisionKeys: Set<String> = emptySet(),
        shownKind: TimeRequestReplyKind? = null,
    ): Set<String> {
        val normalizedReqId = activeRequestId?.trim()?.takeIf { it.isNotEmpty() }
        val matched = LinkedHashSet<String>()
        for (entry in decisions) {
            if (!entry.requestType.equals("time", ignoreCase = true)) continue
            val entryKind = when {
                entry.decision.equals("grant", ignoreCase = true) && (entry.minutes ?: 0) > 0 ->
                    TimeRequestReplyKind.GRANTED
                entry.decision.equals("decline", ignoreCase = true) ->
                    TimeRequestReplyKind.DECLINED
                else -> continue
            }
            if (shownKind != null && entryKind != shownKind) continue
            val resolvedMs = parseIsoMs(entry.resolvedAt) ?: continue
            if (resolvedMs < pendingSentAtMs - RequestReplyPolicy.CLOCK_SKEW_MS) continue
            val key = RequestReplyPolicy.decisionKey(entry)
            if (key in excludedDecisionKeys) continue
            val entryReqId = entry.requestId?.trim()?.takeIf { it.isNotEmpty() }
            val matches = if (normalizedReqId != null) {
                entryReqId == normalizedReqId
            } else {
                true
            }
            if (matches) matched.add(key)
        }
        return matched
    }

    /**
     * Consumes a tracked request as handled in foreground ONLY when tied to at least one matching
     * server-projected decision key. When [matchedDecisionKeys] has no valid key (e.g., a live
     * `bonus_time` from standalone Add time or a bonus arriving before rules refresh), the tracked
     * request is preserved unchanged so a later decline or post-exit refresh still surfaces once.
     */
    fun applyForegroundHandled(
        trackedRequests: List<TrackedTimeRequest>,
        announcedKeys: Set<String>,
        requestId: String?,
        matchedDecisionKeys: Collection<String>,
    ): Pair<List<TrackedTimeRequest>, Set<String>> {
        val validKeys = matchedDecisionKeys.map { it.trim() }.filter { it.isNotEmpty() }
        if (validKeys.isEmpty()) {
            return trackedRequests to announcedKeys
        }
        val normalizedId = requestId?.trim()?.takeIf { it.isNotEmpty() }
        val remaining = trackedRequests.filterNot { req ->
            if (normalizedId != null) req.requestId == normalizedId else req.requestId == null
        }
        val updatedAnnounced = LinkedHashSet(announcedKeys)
        updatedAnnounced.addAll(validKeys)
        return remaining to trimAnnounced(updatedAnnounced)
    }

    fun selectNewNotices(
        decisions: List<RequestDecisionDto>,
        trackedRequests: List<TrackedTimeRequest>,
        announcedKeys: Set<String>,
        askParentInForeground: Boolean,
        nowMs: Long,
    ): TimeRequestNoticePlan {
        val activeRequests = trackedRequests
            .filter { it.sentAtMs > 0L && (nowMs - it.sentAtMs) <= TRACKING_WINDOW_MS }
            .toMutableList()
        val updatedAnnounced = LinkedHashSet(announcedKeys)

        if (askParentInForeground || activeRequests.isEmpty() || decisions.isEmpty()) {
            return TimeRequestNoticePlan(
                notices = emptyList(),
                announcedKeys = trimAnnounced(updatedAnnounced),
                remainingRequests = activeRequests,
            )
        }

        val candidates = decisions.mapNotNull { entry ->
            if (!entry.requestType.equals("time", ignoreCase = true)) return@mapNotNull null
            val resolvedMs = parseIsoMs(entry.resolvedAt) ?: return@mapNotNull null
            val kind: TimeRequestReplyKind
            val grantedMins: Int?
            when {
                entry.decision.equals("grant", ignoreCase = true) -> {
                    val mins = entry.minutes?.takeIf { it > 0 } ?: return@mapNotNull null
                    kind = TimeRequestReplyKind.GRANTED
                    grantedMins = mins
                }
                entry.decision.equals("decline", ignoreCase = true) -> {
                    kind = TimeRequestReplyKind.DECLINED
                    grantedMins = null
                }
                else -> return@mapNotNull null
            }
            CandidateDecision(
                entry = entry,
                key = RequestReplyPolicy.decisionKey(entry),
                kind = kind,
                grantedMinutes = grantedMins,
                resolvedAtMs = resolvedMs,
                entryRequestId = entry.requestId?.trim()?.takeIf { it.isNotEmpty() },
            )
        }.sortedBy { it.resolvedAtMs }

        val notices = mutableListOf<TimeRequestNotice>()
        for (candidate in candidates) {
            if (candidate.key in updatedAnnounced) continue
            val matchIndex = findMatchingRequestIndex(activeRequests, candidate)
            if (matchIndex < 0) continue
            val matched = activeRequests.removeAt(matchIndex)
            updatedAnnounced.add(candidate.key)
            notices.add(
                TimeRequestNotice(
                    decisionKey = candidate.key,
                    kind = candidate.kind,
                    grantedMinutes = candidate.grantedMinutes,
                    matchedRequestId = matched.requestId,
                    resolvedAtMs = candidate.resolvedAtMs,
                ),
            )
        }

        return TimeRequestNoticePlan(
            notices = notices,
            announcedKeys = trimAnnounced(updatedAnnounced),
            remainingRequests = activeRequests,
        )
    }

    private data class CandidateDecision(
        val entry: RequestDecisionDto,
        val key: String,
        val kind: TimeRequestReplyKind,
        val grantedMinutes: Int?,
        val resolvedAtMs: Long,
        val entryRequestId: String?,
    )

    private fun findMatchingRequestIndex(
        requests: List<TrackedTimeRequest>,
        candidate: CandidateDecision,
    ): Int {
        // Prefer exact requestId match first when the decision carries one.
        if (candidate.entryRequestId != null) {
            val exactIdx = requests.indexOfFirst { req ->
                val reqId = req.requestId?.trim()?.takeIf { it.isNotEmpty() }
                reqId != null &&
                    reqId == candidate.entryRequestId &&
                    candidate.key !in req.seenDecisionKeys &&
                    candidate.resolvedAtMs >= req.sentAtMs - RequestReplyPolicy.CLOCK_SKEW_MS
            }
            if (exactIdx >= 0) return exactIdx
        }
        // Fallback for legacy requests sent without a requestId.
        return requests.indexOfFirst { req ->
            val reqId = req.requestId?.trim()?.takeIf { it.isNotEmpty() }
            reqId == null &&
                candidate.key !in req.seenDecisionKeys &&
                candidate.resolvedAtMs >= req.sentAtMs - RequestReplyPolicy.CLOCK_SKEW_MS
        }
    }

    private fun trimAnnounced(keys: LinkedHashSet<String>): Set<String> {
        if (keys.size <= MAX_ANNOUNCED_KEYS) return keys.toSet()
        return keys.toList().takeLast(MAX_ANNOUNCED_KEYS).toSet()
    }

    private fun parseIsoMs(iso: String): Long? =
        iso.trim().takeIf { it.isNotEmpty() }?.let { raw ->
            runCatching { Instant.parse(raw).toEpochMilli() }.getOrNull()
        }
}
