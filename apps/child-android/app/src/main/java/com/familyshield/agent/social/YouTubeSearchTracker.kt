package com.familyshield.agent.social

/**
 * #1305 item 4: turns the YouTube app's search field into **one** search per query, not one per keystroke.
 *
 * The field changes on every key, so a text-changed reading is only a draft. A draft becomes a search only when it
 * was **submitted** (Codex on osra#1331: the acceptance is "what the child searched for"): the field left the
 * screen and the next YouTube screen shows a search/query control that echoes the draft, which is what the
 * results page's search bar does. A draft that is abandoned (the child pressed back, cleared it, or left YouTube)
 * is dropped and never leaves the phone.
 *
 * When the child taps a suggestion instead of pressing search, the field may still hold the typed prefix. The
 * caller passes the texts it can see on the next screen in search/query controls ([onFieldGone] `visible`), and the
 * shortest reading that equals or **starts with** the draft wins, so "footb" + tapped "football skills" sends the
 * latter.
 *
 * Pure and clock-injected, so the JVM rows pin every rule. Not thread-safe; the accessibility thread owns it.
 */
class YouTubeSearchTracker(
    private val dedupeWindowMs: Long = DEDUPE_WINDOW_MS,
) {
    private var draft: String? = null
    private val recent = LinkedHashMap<String, Long>()

    /** True while a draft is waiting, so the caller only looks for the field when it matters. */
    fun hasDraft(): Boolean = draft != null

    /** The field's current reading, already normalised by [SearchQueryPolicy]; null means empty or placeholder. */
    fun onFieldText(query: String?) {
        draft = query
    }

    /**
     * The field is no longer on screen. Returns the query to send, or null (no draft, not submitted because nothing
     * on the next screen echoes it, too short, or the same query was sent within [dedupeWindowMs]).
     */
    fun onFieldGone(nowMs: Long, visible: List<String> = emptyList()): String? {
        val typed = draft ?: return null
        draft = null
        val echoes = visible
            .mapNotNull { SearchQueryPolicy.normalise(it) }
            .filter { it.startsWith(typed, ignoreCase = true) }
        if (echoes.isEmpty()) return null
        // The bar repeating the draft keeps the child's own text (and case); only a longer, tapped suggestion
        // replaces it with the expanded query.
        val best = if (echoes.any { it.length == typed.length }) typed else echoes.minBy { it.length }
        if (best.length < MIN_QUERY_CHARS) return null
        return if (accept(best, nowMs)) best else null
    }

    /**
     * A query read from somewhere already final (a browser's results address). Returns true when it should be
     * sent, false when the same query went out within [dedupeWindowMs] (the address bar repaints often).
     */
    fun accept(query: String, nowMs: Long): Boolean {
        val key = query.lowercase()
        recent.entries.removeAll { nowMs - it.value >= dedupeWindowMs || nowMs < it.value }
        if (recent.containsKey(key)) return false
        recent[key] = nowMs
        while (recent.size > MAX_RECENT) recent.remove(recent.keys.first())
        return true
    }

    /** Consent paused or monitoring switched off: nothing typed so far may leave later. */
    fun clear() {
        draft = null
    }

    companion object {
        const val DEDUPE_WINDOW_MS: Long = 10 * 60_000L
        const val MIN_QUERY_CHARS: Int = 2
        private const val MAX_RECENT = 64
    }
}
