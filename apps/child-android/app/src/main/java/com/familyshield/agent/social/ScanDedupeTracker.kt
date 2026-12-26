package com.familyshield.agent.social

/**
 * Bounded occurrence and cross-source dedupe (ADR-0073), recorded only after durable queue admission. In memory only:
 * a process restart empties it, and the next copy is admitted again.
 *
 * Within one source a line is refused for [DEDUPE_WINDOW_MS]. Between the notification and the screen each admitted
 * copy stands for exactly one copy of the other source, for [CROSS_SOURCE_DEDUPE_WINDOW_MS]. In doubt a copy is
 * admitted: a second alert is better than a lost message.
 */
class ScanDedupeTracker {
    /** Which copy of the other source a receipt stands for. A null occurrence alone could not say "claimed, without an id". */
    private sealed interface Claim {
        data class By(val occurrenceId: String) : Claim
        data object WithoutId : Claim
    }

    private data class Receipt(
        val source: String,
        val occurrenceId: String?,
        val atMs: Long,
        var claim: Claim? = null,
    )

    private val recent = LinkedHashMap<String, MutableList<Receipt>>()

    /**
     * [nowMs] is the time of admission for every source, never the time a notification carries. [arrivedAfterMs] is
     * set for a line that joined an open chat after that moment: an older receipt can't be a copy of it.
     */
    fun canEnqueue(
        app: String,
        contact: String?,
        text: String,
        nowMs: Long,
        source: String,
        occurrenceId: String?,
        userId: Int = 0,
        arrivedAfterMs: Long? = null,
    ): Boolean {
        prune(nowMs)
        val receipts = recent[canonicalHash(app, contact, text, userId)].orEmpty()
        if (receipts.any {
                it.source == source && nowMs - it.atMs <= DEDUPE_WINDOW_MS &&
                    (occurrenceId == null || it.occurrenceId == occurrenceId)
            }
        ) return false
        // Two copies without a known sender are not known to be the same message.
        if (contact.isNullOrBlank()) return true
        val otherSource = receipts.filter { it.source != source && nowMs - it.atMs in 0..CROSS_SOURCE_DEDUPE_WINDOW_MS }
        if (occurrenceId != null && otherSource.any { it.claim == Claim.By(occurrenceId) }) return false
        val unclaimed = otherSource.firstOrNull {
            it.claim == null && (arrivedAfterMs == null || it.atMs >= arrivedAfterMs - ARRIVAL_SLACK_MS)
        } ?: return true
        unclaimed.claim = occurrenceId?.let(Claim::By) ?: Claim.WithoutId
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
    ) {
        prune(nowMs)
        val hash = canonicalHash(app, contact, text, userId)
        val receipts = recent[hash].orEmpty().toMutableList()
        // The same notification shown again is one copy, so it can stand for one line only.
        val known = occurrenceId?.let { id -> receipts.indexOfFirst { it.source == source && it.occurrenceId == id } } ?: -1
        if (known >= 0) receipts[known] = receipts[known].copy(atMs = nowMs) else receipts += Receipt(source, occurrenceId, nowMs)
        recent.remove(hash)
        recent[hash] = receipts
        while (recent.size > MAX_CONTENT_HASHES) {
            val oldest = recent.keys.firstOrNull() ?: break
            recent.remove(oldest)
        }
    }

    /** A receipt from the future also goes: the clock was set back, so its age is not known (ADR-0073). */
    fun prune(nowMs: Long) {
        recent.values.forEach { receipts -> receipts.removeAll { nowMs < it.atMs || nowMs - it.atMs > CROSS_SOURCE_DEDUPE_WINDOW_MS } }
        recent.entries.removeAll { it.value.isEmpty() }
    }

    fun clear() {
        recent.clear()
    }

    private fun canonicalHash(app: String, contact: String?, text: String, userId: Int = 0): String =
        SocialScanQueue.dedupeHash(app, contact?.trim(), text.trim().replace(Regex("\\s+"), " "), userId)

    companion object {
        const val DEDUPE_WINDOW_MS: Long = SocialScanQueue.DEDUPE_WINDOW_MS

        /** Karim, 18 December 2026 (#617): 30 minutes, in memory only. Longer needs a new decision. */
        const val CROSS_SOURCE_DEDUPE_WINDOW_MS: Long = 30 * 60_000L

        /** A notification may be handled a little before the chat was last read without its line. */
        const val ARRIVAL_SLACK_MS: Long = 10_000L
        private const val MAX_CONTENT_HASHES: Int = 512
    }
}
