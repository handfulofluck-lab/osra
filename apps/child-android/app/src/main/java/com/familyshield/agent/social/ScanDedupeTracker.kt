package com.familyshield.agent.social

import kotlin.math.abs

/** Bounded occurrence and cross-source dedupe, recorded only after durable queue admission. */
class ScanDedupeTracker {
    private data class Receipt(
        val source: String,
        val contactNormalized: String,
        val contactUncertain: Boolean,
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
        contactUncertain: Boolean = false,
    ): Boolean {
        prune(nowMs)
        val normalizedContact = normalizeContact(contact)
        val receipts = recent[appTextHash(app, text, userId)].orEmpty()
        if (occurrenceId == null) {
            if (receipts.any { it.source == source && it.contactNormalized == normalizedContact }) return false
        } else {
            // Same source + exact occurrenceId is always a redraw/retry, even if transient header
            // text changed or disappeared between captures (#1721).
            if (receipts.any { it.source == source && it.occurrenceId == occurrenceId }) return false
        }

        // #1453 / #1721: match cross-source copies 1-to-1 within CROSS_SOURCE_DEDUPE_WINDOW_MS.
        // Matches when both sides carry the same contact OR when either side has an uncertain or
        // missing contact; never matches two distinct named certain contacts (different chats).
        val crossCandidates = receipts.filter { r ->
            r.source != source &&
                abs(nowMs - r.atMs) <= CROSS_SOURCE_DEDUPE_WINDOW_MS &&
                contactsCompatibleForCrossSource(
                    existingContact = r.contactNormalized,
                    existingUncertain = r.contactUncertain,
                    incomingContact = normalizedContact,
                    incomingUncertain = contactUncertain,
                )
        }
        if (occurrenceId == null) {
            return crossCandidates.none { existing ->
                !isBetterNamedUpgrade(
                    existingContact = existing.contactNormalized,
                    existingUncertain = existing.contactUncertain,
                    incomingContact = normalizedContact,
                    incomingUncertain = contactUncertain,
                )
            }
        }
        if (crossCandidates.any { it.matchedCrossSourceOccurrenceId == occurrenceId }) return false
        val unclaimed = crossCandidates.firstOrNull { it.matchedCrossSourceOccurrenceId == null } ?: return true
        // #1721: if the earlier capture was uncertain/unknown-contact (e.g. notification) and this
        // incoming capture carries a better named contact (e.g. open-chat screen), admit this one
        // upgrade so the server coalesces it onto the existing event with the real contact and
        // attaches context. Pairing is finalized in record() once Room admission succeeds.
        if (isBetterNamedUpgrade(
                existingContact = unclaimed.contactNormalized,
                existingUncertain = unclaimed.contactUncertain,
                incomingContact = normalizedContact,
                incomingUncertain = contactUncertain,
            )
        ) {
            return true
        }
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
        contactUncertain: Boolean = false,
    ) {
        prune(nowMs)
        val normalizedContact = normalizeContact(contact)
        val hash = appTextHash(app, text, userId)
        val receipts = recent[hash].orEmpty().toMutableList()
        val newReceipt = Receipt(
            source = source,
            contactNormalized = normalizedContact,
            contactUncertain = contactUncertain,
            occurrenceId = occurrenceId,
            atMs = nowMs,
        )
        // Finalize 1-to-1 pairing when this recorded scan is a better-contact upgrade of an earlier
        // uncertain cross-source capture so neither side can falsely consume a future repeat line.
        val upgradedFrom = receipts.firstOrNull { prior ->
            prior.source != source &&
                prior.matchedCrossSourceOccurrenceId == null &&
                abs(nowMs - prior.atMs) <= CROSS_SOURCE_DEDUPE_WINDOW_MS &&
                contactsCompatibleForCrossSource(
                    existingContact = prior.contactNormalized,
                    existingUncertain = prior.contactUncertain,
                    incomingContact = normalizedContact,
                    incomingUncertain = contactUncertain,
                ) &&
                isBetterNamedUpgrade(
                    existingContact = prior.contactNormalized,
                    existingUncertain = prior.contactUncertain,
                    incomingContact = normalizedContact,
                    incomingUncertain = contactUncertain,
                )
        }
        if (upgradedFrom != null) {
            upgradedFrom.matchedCrossSourceOccurrenceId = occurrenceId ?: PAIR_SENTINEL
            newReceipt.matchedCrossSourceOccurrenceId = upgradedFrom.occurrenceId ?: PAIR_SENTINEL
        }
        receipts += newReceipt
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

    private fun normalizeContact(contact: String?): String = contact?.trim()?.lowercase().orEmpty()

    private fun contactsCompatibleForCrossSource(
        existingContact: String,
        existingUncertain: Boolean,
        incomingContact: String,
        incomingUncertain: Boolean,
    ): Boolean {
        if (existingContact == incomingContact) return true
        val existingWeak = existingContact.isEmpty() || existingUncertain
        val incomingWeak = incomingContact.isEmpty() || incomingUncertain
        return existingWeak || incomingWeak
    }

    private fun isBetterNamedUpgrade(
        existingContact: String,
        existingUncertain: Boolean,
        incomingContact: String,
        incomingUncertain: Boolean,
    ): Boolean {
        if (incomingContact.isNotEmpty() && !incomingUncertain && (existingContact.isEmpty() || existingUncertain)) {
            return true
        }
        if (existingContact.isEmpty() && incomingContact.isNotEmpty()) {
            return true
        }
        return false
    }

    private fun appTextHash(app: String, text: String, userId: Int = 0): String =
        SocialScanQueue.dedupeHash(app, null, text.trim().replace(Regex("\\s+"), " "), userId)

    companion object {
        const val DEDUPE_WINDOW_MS: Long = SocialScanQueue.DEDUPE_WINDOW_MS
        const val CROSS_SOURCE_DEDUPE_WINDOW_MS: Long = DEDUPE_WINDOW_MS
        private const val MAX_CONTENT_HASHES: Int = 512
        private const val PAIR_SENTINEL: String = "<paired>"
    }
}
