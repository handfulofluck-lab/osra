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
 *  - it does not decide what a search **is** downstream: the server's `POST /v1/content/search-event` stores it as
 *    `search:youtube` and raises the alert (Claude, #1305 item 4, 29 Nov).
 *
 * Kimi-Mac wrote the app-field half (#1309); Claude added the address-bar half when #1305 item 4 moved, because
 * #958 (the other browser route) is parked as `later` and is not in the Monday build.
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

    /** The search field's resource id, from Kimi Code's read-only Flip4 dump on #1309 (29 Nov). */
    const val YOUTUBE_SEARCH_FIELD_ID = "com.google.android.youtube:id/search_edit_text"

    /**
     * Address-bar controls per browser package. Chrome's `url_bar` and Samsung Internet's
     * `location_bar_edit_text` are the two browsers on our test phones (Flip4, Redmi with Chrome).
     * A browser not listed here is simply not read.
     */
    val BROWSER_ADDRESS_BAR_IDS: Map<String, Set<String>> = mapOf(
        "com.android.chrome" to setOf("com.android.chrome:id/url_bar"),
        "com.chrome.beta" to setOf("com.chrome.beta:id/url_bar"),
        "com.sec.android.app.sbrowser" to setOf(
            "com.sec.android.app.sbrowser:id/location_bar_edit_text",
            "com.sec.android.app.sbrowser:id/sbrowser_url_bar",
        ),
    )

    fun isBrowser(packageId: String): Boolean = packageId in BROWSER_ADDRESS_BAR_IDS

    private val youtubeHosts = setOf("youtube.com", "www.youtube.com", "m.youtube.com")

    /**
     * The query in a YouTube results address, or null: `youtube.com/results?search_query=minecraft+tips`, with or
     * without the scheme (Chrome hides it). Only the results page counts, so a half-typed address, a video page or
     * another site's `?q=` is never a search. `music.youtube.com` is not read.
     */
    fun youtubeResultsQuery(address: String?): String? {
        val raw = address?.trim().orEmpty()
        if (raw.isEmpty() || raw.any { it.isWhitespace() }) return null
        val noScheme = raw.substringAfter("://", raw)
        val host = noScheme.substringBefore('/').substringBefore('?').substringBefore('#').lowercase()
        if (host !in youtubeHosts) return null
        val pathAndQuery = noScheme.substring(host.length)
        val path = pathAndQuery.substringBefore('?').substringBefore('#')
        if (path.trimEnd('/') != "/results") return null
        val query = pathAndQuery.substringAfter('?', "").substringBefore('#')
        val value = query.split('&')
            .firstOrNull { it.substringBefore('=') == "search_query" }
            ?.substringAfter('=', "")
            ?: return null
        val decoded = runCatching { java.net.URLDecoder.decode(value, "UTF-8") }.getOrNull() ?: return null
        return normalise(decoded)
    }

    /** The query from a browser's address-bar node, or null when the node is not one we read. */
    fun browserQuery(packageId: String, viewId: String?, text: String?): String? {
        val ids = BROWSER_ADDRESS_BAR_IDS[packageId] ?: return null
        if (viewId == null || viewId !in ids) return null
        return youtubeResultsQuery(text)
    }
}
