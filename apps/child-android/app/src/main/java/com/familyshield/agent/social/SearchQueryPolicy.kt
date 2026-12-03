package com.familyshield.agent.social


/**
 * #1436: also recognises a web search (Google, Bing, DuckDuckGo, Yahoo, Yandex, Brave, Ecosia, Startpage, Baidu) from
 * the results address in any listed browser; see [searchResultsQuery] and [BROWSER_ADDRESS_BAR_IDS].
 *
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
     * Address-bar controls per browser package (#1436: every browser the child can use, normal and private tabs).
     *
     * Chrome's `url_bar` and Samsung Internet's `location_bar_edit_text` were read on our test phones (Flip4, Redmi).
     * The others are the controls those browsers ship today: the Chromium family (Edge, Brave, Vivaldi, Kiwi) keeps
     * Chrome's `url_bar`, Firefox uses Mozilla Android Components' `mozac_browser_toolbar_url_view`, Opera uses
     * `url_field`, DuckDuckGo `omnibarTextInput`. They are not yet confirmed on a handset, so [isAddressBarLikeId]
     * is the safety net: when none of a browser's listed ids is on screen, the caller reads a control whose id
     * looks like an address bar instead, so a renamed id degrades to the fallback rather than to silence.
     *
     * Private tabs (Chrome Incognito, Samsung Secret mode, Firefox Private) use the same toolbar. Their screen is
     * marked secure, which stops screenshots, not accessibility, so the address bar stays readable; the device rows
     * in `docs/testing/1436-search-engines-every-browser.md` check this per browser.
     */
    val BROWSER_ADDRESS_BAR_IDS: Map<String, Set<String>> = mapOf(
        "com.android.chrome" to setOf("com.android.chrome:id/url_bar"),
        "com.chrome.beta" to setOf("com.chrome.beta:id/url_bar"),
        "com.chrome.dev" to setOf("com.chrome.dev:id/url_bar"),
        "com.chrome.canary" to setOf("com.chrome.canary:id/url_bar"),
        "com.sec.android.app.sbrowser" to setOf(
            "com.sec.android.app.sbrowser:id/location_bar_edit_text",
            "com.sec.android.app.sbrowser:id/sbrowser_url_bar",
        ),
        "com.sec.android.app.sbrowser.beta" to setOf(
            "com.sec.android.app.sbrowser.beta:id/location_bar_edit_text",
            "com.sec.android.app.sbrowser.beta:id/sbrowser_url_bar",
        ),
        "org.mozilla.firefox" to setOf(
            "org.mozilla.firefox:id/mozac_browser_toolbar_url_view",
            "org.mozilla.firefox:id/url_bar_title",
        ),
        "org.mozilla.firefox_beta" to setOf("org.mozilla.firefox_beta:id/mozac_browser_toolbar_url_view"),
        "org.mozilla.fenix" to setOf("org.mozilla.fenix:id/mozac_browser_toolbar_url_view"),
        "org.mozilla.focus" to setOf(
            "org.mozilla.focus:id/mozac_browser_toolbar_url_view",
            "org.mozilla.focus:id/display_url",
        ),
        "com.microsoft.emmx" to setOf("com.microsoft.emmx:id/url_bar"),
        "com.brave.browser" to setOf("com.brave.browser:id/url_bar"),
        "com.vivaldi.browser" to setOf("com.vivaldi.browser:id/url_bar"),
        "com.kiwibrowser.browser" to setOf("com.kiwibrowser.browser:id/url_bar"),
        "com.opera.browser" to setOf("com.opera.browser:id/url_field"),
        "com.opera.mini.native" to setOf("com.opera.mini.native:id/url_field"),
        "com.opera.gx" to setOf("com.opera.gx:id/url_field"),
        "com.duckduckgo.mobile.android" to setOf("com.duckduckgo.mobile.android:id/omnibarTextInput"),
        "com.mi.globalbrowser" to setOf("com.mi.globalbrowser:id/url"),
        "com.UCMobile.intl" to setOf("com.UCMobile.intl:id/url_bar"),
    )

    /**
     * True for a view id that looks like an address bar (`url_bar`, `url_field`, `location_bar…`, `omnibar…`,
     * `…url_view`, `address_bar`). Used only inside a listed browser, and the text still has to parse as a search
     * results address, so a lookalike id elsewhere in the browser can never produce a search on its own.
     */
    fun isAddressBarLikeId(viewId: String?): Boolean {
        val id = viewId?.substringAfter(":id/", "")?.lowercase().orEmpty()
        if (id.isEmpty()) return false
        return id == "url" || id.startsWith("url_bar") || id.startsWith("url_field") || id.endsWith("url_view") ||
            id.startsWith("location_bar") || id.startsWith("omnibar") || id.startsWith("address_bar") ||
            id == "display_url"
    }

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

    /** A search read from a browser: which engine (`youtube`, `google`, …) and the redacted query. */
    data class BrowserSearch(val engine: String, val query: String)

    /**
     * #1436: the web search engines read from a results address. Each entry is the host test, the results paths and
     * the query parameters, in the order they are tried. Only a results page counts: the engine's home page, an
     * image viewer, a news article on the same host or a half-typed address is never a search.
     */
    private data class Engine(
        val id: String,
        val host: Regex,
        val paths: Set<String>,
        val params: List<String>,
    )

    private val engines = listOf(
        // google.com, google.ae, google.co.uk, google.com.tr … ; www. and m. too.
        Engine("google", Regex("^(?:www\\.|m\\.)?google\\.(?:[a-z]{2,3}|com?\\.[a-z]{2})$"), setOf("/search"), listOf("q")),
        Engine("bing", Regex("^(?:www\\.|m\\.|cn\\.)?bing\\.com$"), setOf("/search"), listOf("q")),
        Engine("duckduckgo", Regex("^(?:www\\.|html\\.|lite\\.|start\\.)?duckduckgo\\.com$"), setOf("", "/", "/html", "/lite"), listOf("q")),
        Engine("yahoo", Regex("^(?:[a-z]{2}\\.)?(?:search\\.yahoo\\.com|search\\.yahoo\\.co\\.jp)$"), setOf("/search", "/mobile/s"), listOf("p", "q")),
        Engine("yandex", Regex("^(?:www\\.)?(?:yandex\\.(?:ru|com|com\\.tr|by|kz|ua|uz|az)|ya\\.ru)$"), setOf("/search", "/search/touch"), listOf("text")),
        Engine("brave", Regex("^search\\.brave\\.com$"), setOf("/search"), listOf("q")),
        Engine("ecosia", Regex("^(?:www\\.)?ecosia\\.org$"), setOf("/search"), listOf("q")),
        Engine("startpage", Regex("^(?:www\\.)?startpage\\.com$"), setOf("/do/search", "/sp/search", "/search", "/do/dsearch"), listOf("query", "q")),
        Engine("baidu", Regex("^(?:www\\.|m\\.)?baidu\\.com$"), setOf("/s"), listOf("wd", "word")),
    )

    /** Search engine ids this policy can return, for the server's engine field and the tests. */
    val WEB_ENGINES: List<String> get() = engines.map { it.id }

    /**
     * The search in a results address, or null. YouTube results keep engine `youtube` (and its own parent switch);
     * a web engine's results page gives that engine's id. The address may come with or without a scheme (Chrome
     * hides it) and is never read while it contains spaces, which means it is the child's own typing.
     */
    fun searchResultsQuery(address: String?): BrowserSearch? {
        youtubeResultsQuery(address)?.let { return BrowserSearch("youtube", it) }
        val raw = address?.trim().orEmpty()
        if (raw.isEmpty() || raw.any { it.isWhitespace() }) return null
        val noScheme = raw.substringAfter("://", raw)
        val host = noScheme.substringBefore('/').substringBefore('?').substringBefore('#').substringBefore(':').lowercase()
        val engine = engines.firstOrNull { it.host.matches(host) } ?: return null
        val afterHost = noScheme.substring(noScheme.substringBefore('/').substringBefore('?').substringBefore('#').length)
        val path = afterHost.substringBefore('?').substringBefore('#')
        if (path !in engine.paths && path.trimEnd('/') !in engine.paths) return null
        val pairs = afterHost.substringAfter('?', "").substringBefore('#').split('&')
        for (param in engine.params) {
            val value = pairs.firstOrNull { it.substringBefore('=') == param }?.substringAfter('=', "") ?: continue
            val decoded = runCatching { java.net.URLDecoder.decode(value, "UTF-8") }.getOrNull() ?: continue
            normalise(decoded)?.let { return BrowserSearch(engine.id, it) }
        }
        return null
    }

    /** The query from a browser's address-bar node, or null when the node is not one we read. YouTube only. */
    fun browserQuery(packageId: String, viewId: String?, text: String?): String? =
        browserSearch(packageId, viewId, text)?.takeIf { it.engine == "youtube" }?.query

    /**
     * The search from a browser's address-bar node, or null. [viewId] must be one of the browser's listed ids, or
     * (when [allowLookalike]: none of the listed ids was on screen) an id that looks like an address bar.
     */
    fun browserSearch(packageId: String, viewId: String?, text: String?, allowLookalike: Boolean = false): BrowserSearch? {
        val ids = BROWSER_ADDRESS_BAR_IDS[packageId] ?: return null
        if (viewId == null) return null
        if (viewId !in ids && !(allowLookalike && isAddressBarLikeId(viewId))) return null
        return searchResultsQuery(text)
    }
}
