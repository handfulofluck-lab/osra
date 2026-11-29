package com.familyshield.agent.social

/**
 * #1305 item 4: turns the YouTube app's search field into **one** search per query, not one per keystroke.
 *
 * The field changes on every key, so a text-changed reading is only a draft. A draft becomes a search when the
 * field leaves the screen (the results page replaced it, or the child left YouTube). Codex asked on #1309 for a
 * marker that tells "submitted" from "typed then abandoned"; no such marker is evidenced yet, so an abandoned draft
 * of at least [MIN_QUERY_CHARS] characters is also sent. That is the conservative side for a parental control: a
 * typed "how to buy a vape" that was not submitted still tells the parent something.
 *
 * When the child taps a suggestion instead of pressing search, the field may still hold the typed prefix. The
 * caller passes the texts it can see on the next screen in search/query controls ([onFieldGone] `visible`), and the
 * longest reading that **starts with** the draft wins, so "footb" + tapped "football skills" sends the latter.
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
     * The field is no longer on screen. Returns the query to send, or null (no draft, too short, or the same query
     * was sent within [dedupeWindowMs]).
     */
    fun onFieldGone(nowMs: Long, visible: List<String> = emptyList()): String? {
        val typed = draft ?: return null
        draft = null
        val best = visible
            .asSequence()
            .mapNotNull { SearchQueryPolicy.normalise(it) }
            .filter { it.length > typed.length && it.startsWith(typed, ignoreCase = true) }
            .minByOrNull { it.length }
            ?: typed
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
