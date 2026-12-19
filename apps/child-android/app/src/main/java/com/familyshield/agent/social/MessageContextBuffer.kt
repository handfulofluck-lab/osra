package com.familyshield.agent.social

/**
 * #1305 item 7 (ADR-0053, Codex #1305 7254047937): bounded, strictly in-memory conversation
 * context buffer implementing Codex's [StagedChatLineSink] contract.
 *
 * Contract invariants:
 * - Zero context leaves the device before the server issues an opaque, device-bound concerning
 *   `contextReceipt` for a previously observed [StagedChatLine.occurrenceId].
 * - [ConversationScope] keys (`pairingGeneration`, `appPackage`, verified chat key or source pseudonym)
 *   stay strictly on-device and are never serialized or sent to the server.
 * - Keeps at most [MAX_BEFORE] (3) previous and [MAX_AFTER] (3) subsequent redacted lines from that
 *   **exact** [ConversationScope]; closes after the 3rd later line or [POST_WINDOW_MS] (10 minutes,
 *   measured on monotonic [StagedChatLine.observedAtElapsedMs]), whichever comes first.
 * - Missing or expired receipt discards silently.
 * - [onScopeInvalidated], [onAppPackageInvalidated], and [onAllInvalidated] drop all buffered
 *   context and pending post-context updates immediately on opt-out, consent withdrawal, or re-pair.
 */
internal class MessageContextBuffer(
    private val maxBefore: Int = MAX_BEFORE,
    private val maxAfter: Int = MAX_AFTER,
    private val postWindowMs: Long = POST_WINDOW_MS,
    private val maxScopes: Int = MAX_SCOPES,
    private val maxTrackedOccurrences: Int = MAX_TRACKED_OCCURRENCES,
    private val scopeTtlMs: Long = SCOPE_TTL_MS,
    private val onUpload: (ContextUpload) -> Unit = {},
) : StagedChatLineSink {

    data class ContextLine(
        val text: String,
        val direction: Direction,
    )

    data class ContextUpload(
        val receipt: String,
        val before: List<ContextLine>,
        val after: List<ContextLine>,
        val closed: Boolean,
        /** Originating pairing generation from [ConversationScope]; stays on-device for transport scope revalidation. */
        val pairingGeneration: String = "",
    )

    private data class BufferedEntry(
        val occurrenceId: String,
        val observedAtElapsedMs: Long,
        val line: ContextLine,
    )

    private data class ScopeHistory(
        val entries: ArrayDeque<BufferedEntry> = ArrayDeque(),
        var touchedAtElapsedMs: Long,
    )

    private data class OccurrenceRecord(
        val scope: ConversationScope,
        val occurrenceId: String,
        val observedAtElapsedMs: Long,
        val before: List<ContextLine>,
    )

    private data class OccurrenceKey(val scope: ConversationScope, val occurrenceId: String)

    private data class PendingPostWindow(
        val receipt: String,
        val scope: ConversationScope,
        val occurrenceId: String,
        val expiresAtElapsedMs: Long,
        val collected: MutableList<ContextLine> = mutableListOf(),
        var lastFlushedCount: Int = 0,
    )

    private val histories = LinkedHashMap<ConversationScope, ScopeHistory>()
    private val occurrences = LinkedHashMap<OccurrenceKey, OccurrenceRecord>()
    private val pendingWindows = LinkedHashMap<String, PendingPostWindow>()

    val trackedScopeCount: Int get() = histories.size
    val trackedOccurrenceCount: Int get() = occurrences.size
    val pendingWindowCount: Int get() = pendingWindows.size

    /** [StagedChatLineSink] entry point called once per new eligible visible occurrence by Item 6. */
    override fun onLine(line: StagedChatLine) {
        for (upload in recordLine(line)) {
            onUpload(upload)
        }
    }

    /** Pure recording path returning any post-context uploads triggered by [line]. */
    fun recordLine(line: StagedChatLine): List<ContextUpload> {
        val cleanText = sanitizeText(line.redactedText) ?: return emptyList()
        if (line.occurrenceId.isBlank()) return emptyList()
        val now = line.observedAtElapsedMs
        pruneStale(now)

        val scope = line.scope
        val contextLine = ContextLine(text = cleanText, direction = line.direction)
        val existingHistory = histories[scope]
        val beforeSnapshot = existingHistory?.entries?.map { it.line }?.takeLast(maxBefore) ?: emptyList()

        // Composite storage prevents one scope replacing another's same-named occurrence.
        val occurrenceKey = OccurrenceKey(scope, line.occurrenceId)
        occurrences.remove(occurrenceKey)
        occurrences[occurrenceKey] = OccurrenceRecord(
            scope = scope,
            occurrenceId = line.occurrenceId,
            observedAtElapsedMs = now,
            before = beforeSnapshot,
        )
        while (occurrences.size > maxTrackedOccurrences) {
            val oldest = occurrences.keys.firstOrNull() ?: break
            occurrences.remove(oldest)
        }

        // Feed into any open pending post-context windows for this EXACT ConversationScope.
        val uploads = mutableListOf<ContextUpload>()
        val toRemove = mutableListOf<String>()
        for ((receipt, window) in pendingWindows) {
            if (now >= window.expiresAtElapsedMs) {
                toRemove += receipt
                if (window.collected.size > window.lastFlushedCount) {
                    window.lastFlushedCount = window.collected.size
                    uploads += ContextUpload(
                        receipt = window.receipt,
                        before = emptyList(),
                        after = window.collected.toList(),
                        closed = true,
                        pairingGeneration = window.scope.pairingGeneration,
                    )
                }
                continue
            }
            if (window.scope != scope) continue
            if (line.occurrenceId == window.occurrenceId) continue
            if (window.collected.size >= maxAfter) {
                toRemove += receipt
                continue
            }
            window.collected += contextLine
            val closed = window.collected.size >= maxAfter
            window.lastFlushedCount = window.collected.size
            uploads += ContextUpload(
                receipt = window.receipt,
                before = emptyList(),
                after = window.collected.toList(),
                closed = closed,
                pairingGeneration = window.scope.pairingGeneration,
            )
            if (closed) toRemove += receipt
        }
        for (id in toRemove) pendingWindows.remove(id)

        // Append to bounded per-scope rolling history (kept strictly in memory).
        val history = existingHistory ?: ScopeHistory(touchedAtElapsedMs = now)
        history.entries.addLast(BufferedEntry(line.occurrenceId, now, contextLine))
        while (history.entries.size > MAX_HISTORY_PER_SCOPE) {
            history.entries.removeFirst()
        }
        history.touchedAtElapsedMs = now
        histories.remove(scope)
        histories[scope] = history
        while (histories.size > maxScopes) {
            val oldest = histories.keys.firstOrNull() ?: break
            evictScope(oldest)
        }

        return uploads
    }

    /**
     * Triggered ONLY when the server accepts a **concerning** verdict and returns an opaque,
     * device-bound [receipt] for [occurrenceId]. Missing, unknown, invalidated, or expired
     * receipts discard silently and return null.
     */
    fun onConcerningReceipt(
        occurrenceId: String?,
        receipt: String?,
        nowElapsedMs: Long,
    ): ContextUpload? {
        if (occurrenceId.isNullOrBlank() || receipt.isNullOrBlank()) return null
        pruneStale(nowElapsedMs)
        val matches = occurrences.entries.filter { it.key.occurrenceId == occurrenceId }
        if (matches.size != 1) return null
        val entry = matches.single()
        val record = entry.value
        val expiresAt = record.observedAtElapsedMs + postWindowMs
        if (nowElapsedMs >= expiresAt) {
            occurrences.remove(entry.key)
            return null
        }

        // Sweep any lines already observed in this exact scope AFTER the flagged occurrence
        // while the scan batch was in flight.
        val after = mutableListOf<ContextLine>()
        val history = histories[record.scope]
        if (history != null) {
            var seenFlagged = false
            for (entry in history.entries) {
                if (!seenFlagged) {
                    if (entry.occurrenceId == occurrenceId) {
                        seenFlagged = true
                    } else if (entry.observedAtElapsedMs > record.observedAtElapsedMs) {
                        seenFlagged = true
                        after += entry.line
                    }
                } else {
                    after += entry.line
                }
                if (after.size >= maxAfter) break
            }
        }

        val closed = after.size >= maxAfter
        if (!closed) {
            val window = PendingPostWindow(
                receipt = receipt,
                scope = record.scope,
                occurrenceId = occurrenceId,
                expiresAtElapsedMs = expiresAt,
                collected = after.toMutableList(),
                lastFlushedCount = after.size,
            )
            pendingWindows[receipt] = window
        }

        if (record.before.isEmpty() && after.isEmpty()) return null
        return ContextUpload(
            receipt = receipt,
            before = record.before,
            after = after.toList(),
            closed = closed,
            pairingGeneration = record.scope.pairingGeneration,
        )
    }

    /** Closes pending windows whose 10-minute deadline has elapsed, returning any un-flushed tail. */
    fun drainExpired(nowElapsedMs: Long): List<ContextUpload> {
        val uploads = mutableListOf<ContextUpload>()
        val expired = mutableListOf<String>()
        for ((receipt, window) in pendingWindows) {
            if (nowElapsedMs >= window.expiresAtElapsedMs) {
                expired += receipt
                if (window.collected.size > window.lastFlushedCount) {
                    window.lastFlushedCount = window.collected.size
                    uploads += ContextUpload(
                        receipt = window.receipt,
                        before = emptyList(),
                        after = window.collected.toList(),
                        closed = true,
                        pairingGeneration = window.scope.pairingGeneration,
                    )
                }
            }
        }
        for (id in expired) pendingWindows.remove(id)
        pruneStale(nowElapsedMs)
        return uploads
    }

    /** Remaining delay (ms) until the earliest open post-context window expires, or null if none. */
    fun nextExpiryDelayMs(nowElapsedMs: Long): Long? {
        val earliest = pendingWindows.values.minOfOrNull { it.expiresAtElapsedMs } ?: return null
        return (earliest - nowElapsedMs).coerceAtLeast(0L)
    }

    /** [StagedChatLineSink]: drops buffered context and pending updates for one scope immediately. */
    override fun onScopeInvalidated(scope: ConversationScope) {
        evictScope(scope)
    }

    /** Drops all scopes whose `appPackage` fails [keepPackage] (e.g. app disabled in rules). */
    fun retainOnlyPackages(keepPackage: (String) -> Boolean) {
        val dropScopes = histories.keys.filter { !keepPackage(it.appPackage) }
        for (scope in dropScopes) evictScope(scope)
        occurrences.entries.removeAll { !keepPackage(it.value.scope.appPackage) }
        pendingWindows.entries.removeAll { !keepPackage(it.value.scope.appPackage) }
    }

    /** Drops every scope, occurrence snapshot, and open post-context window (consent withdrawal / re-pair). */
    fun onAllInvalidated() {
        histories.clear()
        occurrences.clear()
        pendingWindows.clear()
    }

    private fun evictScope(scope: ConversationScope) {
        histories.remove(scope)
        occurrences.entries.removeAll { it.value.scope == scope }
        pendingWindows.entries.removeAll { it.value.scope == scope }
    }

    private fun pruneStale(nowElapsedMs: Long) {
        val scopeCutoff = nowElapsedMs - scopeTtlMs
        val expiredScopes = histories.entries.filter { it.value.touchedAtElapsedMs < scopeCutoff }.map { it.key }
        for (scope in expiredScopes) histories.remove(scope)
        val occCutoff = nowElapsedMs - postWindowMs
        occurrences.entries.removeAll { it.value.observedAtElapsedMs < occCutoff }
    }

    private fun sanitizeText(text: String): String? {
        val trimmed = text.trim()
        if (trimmed.isEmpty()) return null
        return if (trimmed.length <= LINE_MAX_CHARS) trimmed else trimmed.substring(0, LINE_MAX_CHARS)
    }

    companion object {
        const val MAX_BEFORE: Int = 3
        const val MAX_AFTER: Int = 3
        const val POST_WINDOW_MS: Long = 10 * 60 * 1000L
        const val MAX_SCOPES: Int = 32
        const val MAX_TRACKED_OCCURRENCES: Int = 128
        const val MAX_HISTORY_PER_SCOPE: Int = MAX_TRACKED_OCCURRENCES + MAX_AFTER
        const val SCOPE_TTL_MS: Long = 30 * 60 * 1000L
        const val LINE_MAX_CHARS: Int = 240
    }
}
