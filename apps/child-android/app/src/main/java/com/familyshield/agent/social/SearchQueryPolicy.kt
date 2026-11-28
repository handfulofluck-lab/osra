package com.familyshield.agent.social

import java.net.URI
import java.net.URLDecoder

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

    /** The YouTube app packages whose fields this reads. Keyed to [MonitoredApps]' "youtube". */
    private val youtubePackages = setOf("com.google.android.youtube", "com.google.android.apps.youtube.kids")

    /** Browsers whose address bar is read. A browser not on this list is not guessed at. */
    val browsers: Set<String> = setOf(
        "com.android.chrome",
        "com.chrome.beta",
        "org.mozilla.firefox",
        "com.sec.android.app.sbrowser",
        "com.microsoft.emmx",
        "com.brave.browser",
        "com.opera.browser",
        "com.opera.gx",
        "com.duckduckgo.mobile.android",
        "com.vivaldi.browser",
    )

    fun isBrowser(packageId: String): Boolean = packageId in browsers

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
     * The query in a **browser's** YouTube results URL, or null.
     *
     * Reads the address bar only (`search_query` on `/results` or `/search`); a watch page, a channel page or any
     * other host yields nothing. Percent-decoding is done once, and `+` is read as a space the way the site writes it.
     */
    fun browserQuery(packageId: String, url: String?): String? {
        if (!isBrowser(packageId)) return null
        val raw = url?.trim().orEmpty()
        if (raw.isEmpty()) return null
        val uri = runCatching { URI(raw) }.getOrNull() ?: return null
        val host = uri.host?.lowercase() ?: return null
        if (!(host == "youtube.com" || host.endsWith(".youtube.com"))) return null
        val path = uri.path.orEmpty()
        if (path != "/results" && path != "/search") return null
        val param = uri.rawQuery.orEmpty()
            .split('&')
            .firstOrNull { it.startsWith("search_query=") }
            ?.removePrefix("search_query=")
            ?: return null
        val decoded = runCatching { URLDecoder.decode(param.replace("+", "%20"), "UTF-8") }.getOrNull() ?: return null
        return normalise(decoded)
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
