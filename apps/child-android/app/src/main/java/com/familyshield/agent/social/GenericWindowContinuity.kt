package com.familyshield.agent.social

/**
 * #1721 item 1 (narrow active-visit header-loss continuity for the 13 non-WhatsApp monitored apps):
 *
 * Non-WhatsApp open-chat capture uses [SocialHeuristics.extractCandidates] with no per-conversation
 * [ConversationCapturePolicy.SeenTracker] bucket, and [ScanDedupeTracker] keys receipts by
 * `(app, contact, text, userId)`. When a visible chat header briefly drops within one active OS
 * window (e.g. keyboard dismiss or soft-close), the same visible line re-reads with `contact = null`
 * and would otherwise enqueue a duplicate `"Unknown contact"` scan.
 *
 * Safety invariants (matching #1740 / osra-security#144 and lead ruling 7640758120):
 * - **Never put a name on a line without a visible header:** this tracker only suppresses
 *   already-seen `occurrenceId`s during a brief headerless redraw; any genuinely new line still
 *   enqueues with `contact = null` (`contactUncertain = true`).
 * - **Never widen cross-source dedupe:** [ScanDedupeTracker] and [SocialScanQueue] stay unchanged.
 * - **Fail closed on any ambiguity:** links are keyed by `(packageId, appKey, userId, windowId)`,
 *   require `allowWindowLink == true` (uninterrupted stable visit, `generationBefore == generationAfter`),
 *   require matching `windowGeneration`, and expire after a non-refreshing monotonic 5 s bound
 *   measured strictly from the last snapshot that carried a non-blank header.
 */
internal class GenericWindowContinuity(
    private val elapsedRealtimeMs: () -> Long = defaultMonotonicClock(),
) {
    private data class ActiveNamedVisit(
        val appKey: String,
        val packageId: String,
        val userId: Int,
        val normalizedContact: String,
        val windowGeneration: Long,
        val anchoredAtElapsedMs: Long,
        val seenOccurrenceIds: LinkedHashSet<String>,
    )

    private val activeVisits = LinkedHashMap<String, ActiveNamedVisit>()

    /**
     * Filters [occurrences] (pairs of `(occurrenceId, messageText)`) for a single non-WhatsApp
     * open-chat snapshot, returning only the pairs that should be enqueued.
     *
     * - When [contact] is non-blank: returns all [occurrences] unchanged (existing named-read
     *   behaviour is preserved) and, if [allowWindowLink], [windowId], and [windowGeneration] are
     *   all present, records/updates the active named visit for this window.
     * - When [contact] is blank/null: suppresses only `occurrenceId`s already seen in a valid,
     *   unexpired, same-generation active named visit on the exact same window; all other items
     *   (including every genuinely new line) pass through with `contact = null`.
     */
    fun filterOccurrences(
        appKey: String,
        packageId: String,
        userId: Int,
        windowId: Int?,
        contact: String?,
        occurrences: List<Pair<String, String>>,
        windowGeneration: Long?,
        allowWindowLink: Boolean,
    ): List<Pair<String, String>> {
        if (occurrences.isEmpty()) return emptyList()
        val nowElapsed = elapsedRealtimeMs()
        pruneExpired(nowElapsed)

        val normalizedContact = contact?.trim()?.lowercase()?.takeIf { it.isNotEmpty() }
        if (normalizedContact != null) {
            if (allowWindowLink && windowId != null && windowGeneration != null) {
                val key = windowScopeKey(packageId, appKey, userId, windowId)
                val existing = activeVisits[key]
                val sameActiveVisit = existing != null &&
                    existing.normalizedContact == normalizedContact &&
                    existing.windowGeneration == windowGeneration &&
                    withinBridge(nowElapsed, existing.anchoredAtElapsedMs)
                val seen = if (sameActiveVisit) {
                    existing!!.seenOccurrenceIds
                } else {
                    LinkedHashSet()
                }
                for ((occId, _) in occurrences) {
                    seen.add(occId)
                    trimSeen(seen)
                }
                activeVisits.remove(key)
                activeVisits[key] = ActiveNamedVisit(
                    appKey = appKey,
                    packageId = packageId,
                    userId = userId,
                    normalizedContact = normalizedContact,
                    windowGeneration = windowGeneration,
                    anchoredAtElapsedMs = nowElapsed,
                    seenOccurrenceIds = seen,
                )
                while (activeVisits.size > MAX_ACTIVE_WINDOWS) {
                    val oldest = activeVisits.keys.firstOrNull() ?: break
                    activeVisits.remove(oldest)
                }
            }
            return occurrences
        }

        // Headerless snapshot: suppress only already-seen occurrences from an unexpired, same-generation
        // active named visit on the exact same window. Never refresh anchoredAtElapsedMs on headerless reads.
        if (!allowWindowLink || windowId == null || windowGeneration == null) return occurrences
        val key = windowScopeKey(packageId, appKey, userId, windowId)
        val visit = activeVisits[key] ?: return occurrences
        if (visit.windowGeneration != windowGeneration || !withinBridge(nowElapsed, visit.anchoredAtElapsedMs)) {
            activeVisits.remove(key)
            return occurrences
        }
        return occurrences.filterNot { (occId, _) -> occId in visit.seenOccurrenceIds }
    }

    fun invalidateWindowLinks(packageId: String, userId: Int = 0) {
        activeVisits.entries.removeAll { (_, v) -> v.packageId == packageId && v.userId == userId }
    }

    fun forgetApp(appKey: String) {
        activeVisits.entries.removeAll { (_, v) -> v.appKey == appKey }
    }

    fun retainOnly(enabled: (String) -> Boolean) {
        activeVisits.entries.removeAll { (_, v) -> !enabled(v.appKey) }
    }

    fun clear() {
        activeVisits.clear()
    }

    private fun pruneExpired(nowElapsedMs: Long) {
        activeVisits.entries.removeAll { (_, v) -> !withinBridge(nowElapsedMs, v.anchoredAtElapsedMs) }
    }

    private fun withinBridge(nowElapsedMs: Long, anchoredAtElapsedMs: Long): Boolean {
        val elapsed = nowElapsedMs - anchoredAtElapsedMs
        return elapsed in 0L..ACTIVE_WINDOW_LINK_TTL_MS
    }

    private fun trimSeen(seen: LinkedHashSet<String>) {
        while (seen.size > MAX_SEEN_OCCURRENCES_PER_WINDOW) {
            val oldest = seen.firstOrNull() ?: break
            seen.remove(oldest)
        }
    }

    private fun windowScopeKey(packageId: String, appKey: String, userId: Int, windowId: Int): String =
        "$packageId\u0000$appKey\u0000u$userId\u0000w$windowId"

    companion object {
        /** Non-refreshing monotonic active-visit bridge, matching #1740 (`HEADER_LOSS_BRIDGE_MS`). */
        const val ACTIVE_WINDOW_LINK_TTL_MS: Long = 5_000L
        private const val MAX_ACTIVE_WINDOWS: Int = 32
        private const val MAX_SEEN_OCCURRENCES_PER_WINDOW: Int = 128

        private fun defaultMonotonicClock(): () -> Long = {
            runCatching { android.os.SystemClock.elapsedRealtime().takeIf { it > 0L } }.getOrNull()
                ?: (System.nanoTime() / 1_000_000L)
        }
    }
}
