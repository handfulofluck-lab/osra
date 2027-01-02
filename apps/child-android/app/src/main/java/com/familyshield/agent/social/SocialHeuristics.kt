package com.familyshield.agent.social

/**
 * Pure heuristics for the accessibility social capture (Feature #2/#17): picking the likely
 * contact and message candidate out of the visible text nodes, plus the debounce keying that
 * rate-limits tree walks per app. NOTE: simplest heuristics — the message is the LONGEST text
 * node, the contact is the FIRST short single-line node that is not the message body (on a
 * WhatsApp-style chat screen the toolbar title/contact name precedes message bubbles).
 */
object SocialHeuristics {

    /** Max length of a node still considered a contact/title candidate. */
    const val MAX_CONTACT_LENGTH: Int = 32

    /** Default per-package capture debounce window (AccessibilityMonitorService spec). */
    const val DEBOUNCE_WINDOW_MS: Long = 1500L

    /** Map key used to remember the last capture time per app. */
    fun debounceKey(appKey: String): String = appKey

    /** True when a capture for [debounceKey] is due: never captured, or [windowMs] have passed. */
    fun shouldCapture(lastEventAtMs: Long?, nowMs: Long, windowMs: Long = DEBOUNCE_WINDOW_MS): Boolean =
        lastEventAtMs == null || nowMs - lastEventAtMs >= windowMs

    /**
     * Returns (contact, message) from the visible [texts] in document order. The message is the
     * longest non-blank node; the contact is the first node of 2..[MAX_CONTACT_LENGTH] chars,
     * single line, different from the message. Either side can be null.
     */
    fun extractContactAndMessage(texts: List<String>): Pair<String?, String?> {
        val cleaned = texts.map { it.trim() }.filter { it.isNotEmpty() }
        if (cleaned.isEmpty()) return null to null
        val message = cleaned.maxByOrNull { it.length }
        val contact = cleaned.firstOrNull {
            it != message && it.length in 2..MAX_CONTACT_LENGTH && !it.contains('\n')
        }
        return contact to message
    }

    /**
     * #958: returns `(contact, messages)` for the non-WhatsApp screen path. Keeps
     * [extractContactAndMessage]'s longest node first, and also adds the newest non-noise node when
     * it differs, so a long older bubble can no longer shadow a short harmful reply in the same chat.
     * [draftTexts] (the compose box) are never picked as the newest candidate: an unsent draft is
     * not a message.
     */
    fun extractCandidates(texts: List<String>, draftTexts: Collection<String> = emptyList()): Pair<String?, List<String>> {
        val contact = extractContactAndMessage(withoutDrafts(texts, draftTexts)).first
        return contact to pickMessages(texts, draftTexts, notAMessage = contact)
    }

    /**
     * #2549: the longest and the newest text as [extractCandidates] picks them, with the name of the chat decided
     * elsewhere ([ChatNamePolicy]). [notAMessage] is left out of the newest.
     */
    fun pickMessages(texts: List<String>, draftTexts: Collection<String>, notAMessage: String?): List<String> {
        val cleaned = withoutDrafts(texts, draftTexts)
        if (cleaned.isEmpty()) return emptyList()
        val longest = extractContactAndMessage(cleaned).second
        val result = ArrayList<String>(2)
        if (!longest.isNullOrBlank() && !isUiNoise(longest)) result.add(longest)
        val newest = cleaned.lastOrNull { it != notAMessage && it != longest && mayBeNewest(it) }
        if (newest != null) result.add(newest)
        return result.flatMap(ScanQueuePolicy::textLines)
    }

    /** The texts of the page that can be a message, in its order. */
    fun possibleLines(texts: List<String>, draftTexts: Collection<String>): List<String> =
        withoutDrafts(texts, draftTexts).filter(::mayBeNewest)

    private fun mayBeNewest(text: String): Boolean = text.length >= MIN_NEWEST_CANDIDATE_CHARS && !isUiNoise(text)

    /**
     * osra-security#116: the compose box is left out before the name, the longest or the newest text is chosen, so an
     * unsent draft never reaches the scan queue via any branch.
     */
    private fun withoutDrafts(texts: List<String>, draftTexts: Collection<String>): List<String> {
        val drafts = draftTexts.map { it.trim() }.filter { it.isNotEmpty() }.toSet()
        return texts.map { it.trim() }.filter { it.isNotEmpty() && it !in drafts }
    }

    /**
     * #2547 (lead 8185686969): leave a page out only when something on it says that it is not a
     * chat. A page with a text field and no message list at all is a form (phone number, code,
     * email, name, password) — nothing from it is kept. A chat has both, the field and the list,
     * also with one single message. When the list cannot be read, its presence is doubtful, or the
     * walk could not see the whole page ([pageFullyRead] false), the page counts as a chat and is read.
     */
    fun isFormPage(hasTextField: Boolean, hasMessageList: Boolean, pageFullyRead: Boolean = true): Boolean =
        formPageFilterEnabled && pageFullyRead && hasTextField && !hasMessageList

    /** The list classes Android exposes even while an adapter update hides collection metadata. */
    internal fun isMessageListClass(className: String): Boolean =
        className.substringAfterLast('.') in MESSAGE_LIST_CLASS_NAMES

    /**
     * Test-only switch for the #2547 rows: with the check off, only the form rows may go red.
     * Production code never writes it.
     */
    @Volatile
    internal var formPageFilterEnabled: Boolean = true

    /** True when [node] looks like UI chrome or a timestamp rather than message content. */
    internal fun isUiNoise(node: String): Boolean {
        val lower = node.lowercase()
        return lower in UI_CHROME_LABELS || TIME_STAMP_RE.matches(lower)
    }

    private const val MIN_NEWEST_CANDIDATE_CHARS = 3
    private val MESSAGE_LIST_CLASS_NAMES = setOf("RecyclerView", "ListView", "GridView")
    private val TIME_STAMP_RE = Regex("^\\d{1,2}:\\d{2}(\\s*[ap]m)?$")
    private val UI_CHROME_LABELS = setOf(
        "typing...", "typing…", "online", "today", "yesterday", "type a message", "message",
        "search", "delivered", "read", "sent", "unread",
    )
}
