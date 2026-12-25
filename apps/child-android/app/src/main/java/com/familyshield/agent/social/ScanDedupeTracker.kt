package com.familyshield.agent.social

import kotlin.math.abs

/** Bounded occurrence and cross-source dedupe, recorded only after durable queue admission. */
class ScanDedupeTracker {
    private data class Receipt(
        val source: String,
        val occurrenceId: String?,
        val atMs: Long,
        var matchedCrossSourceOccurrenceId: String? = null,
    )

    private val recent = LinkedHashMap<String, MutableList<Receipt>>()

    fun canEnqueue(
        app: String,
        contact: String?,
        text: String,
        nowMs: Long,
        source: String,
        occurrenceId: String?,
        userId: Int = 0,
        scanScope: String = "",
    ): Boolean {
        prune(nowMs)
        val receipts = recent[canonicalHash(app, contact, text, userId, scanScope)].orEmpty()
        if (occurrenceId == null && receipts.any { it.source == source }) return false
        if (occurrenceId != null && receipts.any { it.source == source && it.occurrenceId == occurrenceId }) return false
        if (occurrenceId == null) {
            return receipts.none { it.source != source && abs(nowMs - it.atMs) <= CROSS_SOURCE_DEDUPE_WINDOW_MS }
        }
        // #1453: match cross-source copies 1-to-1 instead of blocking all identical text for 10 minutes.
        // The first screen copy of a line already scanned from a notification consumes that receipt once;
        // subsequent distinct lines with the same text inside an open chat count and upload.
        val crossCandidates = receipts.filter { it.source != source && abs(nowMs - it.atMs) <= CROSS_SOURCE_DEDUPE_WINDOW_MS }
        if (crossCandidates.any { it.matchedCrossSourceOccurrenceId == occurrenceId }) return false
        val unclaimed = crossCandidates.firstOrNull { it.matchedCrossSourceOccurrenceId == null } ?: return true
        unclaimed.matchedCrossSourceOccurrenceId = occurrenceId
        return false
    }

    fun record(
        app: String,
        contact: String?,
        text: String,
        nowMs: Long,
        source: String,
        occurrenceId: String?,
        userId: Int = 0,
        scanScope: String = "",
    ) {
        prune(nowMs)
        val hash = canonicalHash(app, contact, text, userId, scanScope)
        val receipts = recent[hash].orEmpty().toMutableList()
        receipts += Receipt(source, occurrenceId, nowMs)
        recent.remove(hash)
        recent[hash] = receipts
        while (recent.size > MAX_CONTENT_HASHES) {
            val oldest = recent.keys.firstOrNull() ?: break
            recent.remove(oldest)
        }
    }

    fun prune(nowMs: Long) {
        recent.values.forEach { receipts -> receipts.removeAll { nowMs - it.atMs > DEDUPE_WINDOW_MS } }
        recent.entries.removeAll { it.value.isEmpty() }
    }

    /** Clears all in-memory dedupe receipts (consent revocation / unpair / re-pair). */
    fun clear() {
        recent.clear()
    }

    private fun canonicalHash(
        app: String,
        contact: String?,
        text: String,
        userId: Int = 0,
        scanScope: String = "",
    ): String {
        val scopedApp = if (scanScope.isEmpty()) app else "$scanScope\u0000$app"
        return SocialScanQueue.dedupeHash(scopedApp, contact?.trim(), text.trim().replace(Regex("\\s+"), " "), userId)
    }

    companion object {
        const val DEDUPE_WINDOW_MS: Long = SocialScanQueue.DEDUPE_WINDOW_MS
        const val CROSS_SOURCE_DEDUPE_WINDOW_MS: Long = DEDUPE_WINDOW_MS
        private const val MAX_CONTENT_HASHES: Int = 512
    }
}
