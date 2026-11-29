package com.familyshield.agent.social


/**
 * #1305 item 4: recognise a YouTube search and reduce it to the query text, before anything leaves the phone.
 *
 * Pure and JVM-tested, because the accessibility event itself cannot be unit-tested: the caller hands in the four
 * facts the event carries (package, whether the node is an editable field, its text and its hint), and the decision
 * lives here. Redaction reuses [TextRedaction], so a query that contains a phone number or an email is redacted by
 * the same rules as a chat message.
 *
 * **Two paths, because YouTube is reached two ways:** the app's own search field, and `youtube.com/results?…` in a
 * browser. The app path reads a submitted field; the browser path decodes the query from the address bar.
 *
 * What it deliberately does not do:
 *  - it does not read suggestions, only the field's own text, so a half-typed word is not mistaken for a search;
 *  - it does not touch other apps' search fields, even when they look identical;
 *  - it does not decide what a search **is** downstream (event kind, alert) — that is the storage contract Claude
 *    owns on #1305, and this class stays on the phone side of it.
 */
object SearchQueryPolicy {

    /** A query longer than this is not a search a child typed; it is a paste, and it is cut rather than stored whole. */
    const val MAX_QUERY_CHARS = 200

    /** Placeholders the app puts in the field before the child types. Never a query. */
    private val placeholders = setOf("search youtube", "search", "search youtube…", "search youtube...", "بحث")

    /**
     * The YouTube app packages whose fields this reads. Keyed to [MonitoredApps]' "youtube".
     *
     * YouTube **Kids** is deliberately absent: the device evidence that produced the main app's selector
     * (`com.google.android.youtube:id/search_edit_text`, Kimi Code's read-only Flip4 dump) did not cover Kids, and
     * Kids was not installed on that handset. Adding it on a guess is the one thing this policy must not do, so a
     * Kids selector has to be evidenced separately before its package appears here.
     */
    private val youtubePackages = setOf("com.google.android.youtube")

    fun isYoutubeApp(packageId: String): Boolean = packageId in youtubePackages

    /**
     * The query typed into the **YouTube app's** search field, or null.
     *
     * [isEditableField] is the caller's answer to "is this node a text field" (the accessibility event's class is
     * `EditText` or a subclass). A non-field node is never read: the results list repeats the query back, and
     * capturing both would double every search.
     */
    fun appQuery(packageId: String, isEditableField: Boolean, text: String?, hint: String?): String? {
        if (!isYoutubeApp(packageId) || !isEditableField) return null
        val raw = text?.toString()?.trim().orEmpty()
        if (raw.isEmpty()) return null
        if (raw.lowercase() in placeholders) return null
        // The field can echo its own hint as text on some builds; a value equal to the hint is not a query.
        if (hint != null && raw.equals(hint.toString().trim(), ignoreCase = true)) return null
        return normalise(raw)
    }

    /**
     * Redaction, trimming and the length cap, in that order — so the cap never cuts a `[phone]` token in half and
     * leaves half a number behind. A query that is nothing but redaction tokens or punctuation is not a search.
     */
    fun normalise(raw: String?): String? {
        val trimmed = raw?.trim().orEmpty()
        if (trimmed.isEmpty()) return null
        if (trimmed.lowercase() in placeholders) return null
        val redacted = TextRedaction.redact(trimmed).replace(Regex("\\s+"), " ").trim()
        if (redacted.isEmpty()) return null
        if (redacted.none { it.isLetterOrDigit() }) return null
        if (redacted.length <= MAX_QUERY_CHARS) return redacted
        // A cut in the middle of a `[phone]` token would leave half a number behind, which is the one thing the
        // redaction exists to prevent. Drop the partial token rather than keep it.
        val cut = redacted.take(MAX_QUERY_CHARS)
        val open = cut.lastIndexOf('[')
        val close = cut.lastIndexOf(']')
        return (if (open > close) cut.substring(0, open) else cut).trim()
    }
}
