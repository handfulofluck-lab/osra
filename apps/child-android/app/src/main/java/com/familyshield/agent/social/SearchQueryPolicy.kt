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
        // google.com, google.ae, google.co.uk, google.com.tr, images.google.com … ; www., m., and images. too.
        Engine("google", Regex("^(?:www\\.|m\\.|images\\.)?google\\.(?:[a-z]{2,3}|com?\\.[a-z]{2})$"), setOf("/search"), listOf("q")),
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
        if (!isAcceptedAddressBar(packageId, viewId, allowLookalike)) return null
        return searchResultsQuery(text)
    }

    // MARK: #1819 host-only Custom Tabs & committed omnibox search terms

    /**
     * #1819: an unfocused, non-password editable node inside a `WebView`, with whether accessibility
     * metadata marks it as an explicit search box (never a bare editable field).
     */
    data class InPageField(
        val text: String,
        val hasSearchBoxRole: Boolean = false,
    )

    /**
     * #1819: bounded page-level signals read from a browser window ONLY when the unfocused address bar
     * does not already carry a full search-results URL.
     */
    data class BrowserPageSignals(
        /** Toolbar title (e.g. Chrome Custom Tab `title_bar`) and/or `WebView` node title/content-desc. */
        val pageTitles: List<String> = emptyList(),
        /** Unfocused, non-password in-page fields read inside a `WebView`. */
        val inPageFields: List<InPageField> = emptyList(),
    )

    private val omniboxPlaceholders = setOf(
        "search or type web address",
        "search or type url",
        "search google or type url",
        "search or enter address",
        "search with google or enter address",
        "search or type a web address",
        "search the web",
        "ابحث أو اكتب عنوان ويب",
        "ابحث أو أدخل عنوان ويب",
        "rechercher ou saisir une adresse web",
        "telusuri atau ketik alamat web",
        "cari atau taip alamat web",
        "web adresi arayın veya yazın",
        "ویب پتہ تلاش کریں یا ٹائپ کریں",
    )

    private val bareEngineNames = setOf(
        "google", "google search", "google images", "bing", "duckduckgo", "yahoo", "yandex", "яндекс",
        "brave", "brave search", "ecosia", "startpage", "baidu", "百度", "youtube",
        "new tab", "home", "search",
    )

    private val googleNonSearchProductWords = setOf(
        "maps", "drive", "docs", "sheets", "slides", "forms", "news", "translate",
        "photos", "play", "account", "accounts", "scholar", "mail", "gmail", "calendar",
        "meet", "classroom", "finance", "flights", "shopping", "books", "earth", "keep",
        "privacy", "terms", "support", "help", "store", "cloud", "workspace",
        "travel", "hotels", "patents", "trends", "arts", "culture", "alerts", "groups",
        "tasks", "contacts", "voice", "chat", "fi", "home", "tv", "podcasts", "gemini",
        "bard", "notebooklm", "analytics", "ads", "adsense", "developer", "developers",
        "fonts", "colab", "kaggle",
    )

    private val bingNonSearchProductWords = setOf(
        "maps", "news", "travel", "shop", "shopping", "images", "videos", "translator",
        "translate", "weather", "finance", "sports", "rewards", "wallpaper", "chat", "copilot",
    )

    private val yandexNonSearchProductWords = setOf(
        "maps", "mail", "music", "taxi", "go", "market", "disk", "drive", "translate",
        "weather", "news", "video", "games", "карта", "карты", "почта", "музыка",
        "маркет", "диск", "переводчик", "погода",
    )

    private val ddgNonSearchProductWords = setOf("blog", "help", "privacy", "about", "careers", "news")
    private val ecosiaNonSearchProductWords = setOf("blog", "about", "privacy", "help", "news", "financial", "tree", "trees", "plant", "plants")
    private val startpageNonSearchProductWords = setOf("blog", "about", "privacy", "support", "help")

    private val explicitSearchTokens = setOf(
        "search", "results", "بحث", "نتائج", "recherche", "penelusuran", "carian", "ara", "تلاش", "suche", "buscar", "cerca", "pesquisa", "поиск", "検索", "搜索", "搜尋", "검색",
    )

    /**
     * #1819 (Ahmed R3 review): address-bar ids that can display the webpage's own `<title>` rather
     * than browser-controlled omnibox terms. Excluded from Shape 2 omnibox-terms capture so a
     * webpage cannot spoof a search by matching its `<title>` against an in-page input.
     */
    private val titleShowingBarIds = setOf(
        "org.mozilla.firefox:id/url_bar_title",
    )

    private val wordSplitRegex = Regex("[^\\p{L}\\p{N}]+")

    fun isOmniboxTermsBarId(viewId: String?): Boolean {
        if (viewId == null || viewId in titleShowingBarIds) return false
        val localId = viewId.substringAfter(":id/", viewId).lowercase()
        return !localId.endsWith("_title") && localId != "title"
    }

    private val internalUrlPrefixes = listOf(
        "about:", "chrome:", "edge:", "brave:", "opera:", "vivaldi:", "javascript:", "data:", "content:", "view-source:",
    )

    private val bareHostOrUrlPattern = Regex(
        "^(?:localhost(?::\\d+)?(?:/.*)?|(?:\\d{1,3}\\.){3}\\d{1,3}(?::\\d+)?(?:/.*)?|[a-z0-9](?:[a-z0-9-]*[a-z0-9])?(?:\\.[a-z0-9](?:[a-z0-9-]*[a-z0-9])?)*\\.[a-z]{2,}(?::\\d+)?(?:/.*)?)$",
        RegexOption.IGNORE_CASE,
    )

    private val titleSeparators = listOf(" - ", " – ", " — ", " | ", " at ")

    private val googleResultsSuffixes = setOf(
        "google search",
        "google images",
        "بحث google",
        "صور google",
        "google صور",
        "recherche google",
        "images google",
        "google'da ara",
        "google’da ara",
        "google görseller",
        "penelusuran google",
        "gambar google",
        "carian google",
        "imej google",
        "google تلاش",
        "تلاش google",
        "گوگل تصاویر",
        "google suche",
        "google bilder",
        "buscar con google",
        "google imágenes",
        "cerca con google",
        "google immagini",
        "pesquisa google",
        "google imagens",
        "поиск в google",
        "google 検索",
        "google 画像",
        "google 搜索",
        "google 图片",
        "google 搜尋",
        "google 圖片",
        "google 검색",
        "google 이미지",
    )

    private val yahooResultsSuffixes = setOf(
        "yahoo search results",
        "yahoo search",
        "yahoo uk search results",
        "yahoo india search results",
        "yahoo canada search results",
        "yahoo australia search results",
        "yahoo!検索",
        "نتائج بحث yahoo",
    )

    private val startpageResultsSuffixes = setOf(
        "startpage",
        "startpage search",
        "startpage search results",
    )

    private fun isAcceptedAddressBar(packageId: String, viewId: String?, allowLookalike: Boolean): Boolean {
        val ids = BROWSER_ADDRESS_BAR_IDS[packageId] ?: return false
        if (viewId == null) return false
        return viewId in ids || (allowLookalike && isAddressBarLikeId(viewId))
    }

    /**
     * #1819 Shape 1 helper: returns the search-engine id (`google`, `bing`, …, or `youtube`) when an
     * unfocused address bar shows ONLY a listed search engine's host (or its queryless results path,
     * e.g. `google.com` or `www.google.com/search`). Non-search sites (`scribd.com`) and non-search
     * paths (`google.com/maps`, `m.youtube.com/watch`) always return null.
     */
    fun searchEngineHost(address: String?): String? {
        val raw = address?.trim().orEmpty()
        if (raw.isEmpty() || raw.any { it.isWhitespace() }) return null
        val noScheme = raw.substringAfter("://", raw)
        val hostPart = noScheme.substringBefore('/').substringBefore('?').substringBefore('#')
        val host = hostPart.substringBefore(':').lowercase()
        val afterHost = noScheme.substring(hostPart.length)
        val path = afterHost.substringBefore('?').substringBefore('#').trimEnd('/')
        if (host in youtubeHosts) {
            return if (path.isEmpty() || path == "/results") "youtube" else null
        }
        val engine = engines.firstOrNull { it.host.matches(host) } ?: return null
        val allowedPath = path.isEmpty() || path in engine.paths || "$path/" in engine.paths
        return if (allowedPath) engine.id else null
    }

    /**
     * #1819 Shape 2 helper: true when an unfocused address bar holds plain, non-URL, non-placeholder
     * text that may be committed search terms (e.g. Chrome's query-in-omnibox `weather today`).
     * Still requires results-page corroboration in [omniboxTermsBrowserSearch] before capture.
     */
    fun isOmniboxTermsCandidate(addressBarText: String?, addressBarHint: String? = null): Boolean {
        val raw = addressBarText?.trim().orEmpty()
        if (raw.isEmpty()) return false
        val lower = raw.lowercase()
        if (lower in omniboxPlaceholders || lower in placeholders || lower in bareEngineNames) return false
        if (addressBarHint != null && raw.equals(addressBarHint.trim(), ignoreCase = true)) return false
        if (looksLikeUrlOrHost(raw)) return false
        val normalised = normalise(raw) ?: return false
        return normalised.lowercase() !in bareEngineNames
    }

    private fun looksLikeUrlOrHost(raw: String): Boolean {
        val lower = raw.lowercase()
        if ("://" in lower) return true
        if (internalUrlPrefixes.any { lower.startsWith(it) }) return true
        if (raw.any { it.isWhitespace() }) return false
        return bareHostOrUrlPattern.matches(raw)
    }

    /**
     * #1819: parses a browser page title (`title_bar` or `WebView` title/content-desc) strictly as a
     * known web-search-engine results page title. Never matches bare site names, unrelated articles,
     * or YouTube video titles. When [expectedEngine] is non-null, requires an exact engine match.
     */
    fun resultsTitleSearch(title: String?, expectedEngine: String? = null): BrowserSearch? {
        val raw = title?.trim().orEmpty()
        if (raw.isEmpty()) return null
        if (expectedEngine == "youtube") return null

        // Baidu results use `<query>_百度搜索` (underscore separator, no surrounding spaces).
        if (raw.endsWith("_百度搜索") || raw.endsWith("- 百度搜索") || raw.endsWith(" - 百度搜索")) {
            if (expectedEngine != null && expectedEngine != "baidu") return null
            val queryPart = raw.substringBeforeLast("_百度搜索").substringBeforeLast("- 百度搜索").trim()
            return validSearchQuery(queryPart)?.let { BrowserSearch("baidu", it) }
        }

        // DuckDuckGo results use `<query> at DuckDuckGo`.
        val ddgIdx = raw.lastIndexOf(" at ")
        if (ddgIdx > 0) {
            val suffix = raw.substring(ddgIdx + 4).trim().lowercase()
            if (suffix == "duckduckgo") {
                if (expectedEngine != null && expectedEngine != "duckduckgo") return null
                return validSearchQuery(raw.substring(0, ddgIdx))?.let { BrowserSearch("duckduckgo", it) }
            }
        }

        val split = splitTitleSuffix(raw) ?: return null
        val (queryPart, suffixRaw) = split
        val suffix = suffixRaw.trim().lowercase()
        val matchedEngine = matchResultsSuffixEngine(suffix, expectedEngine) ?: return null
        if (expectedEngine != null && matchedEngine != expectedEngine) return null
        val query = validSearchQuery(queryPart) ?: return null
        return BrowserSearch(matchedEngine, query)
    }

    private fun splitTitleSuffix(raw: String): Pair<String, String>? {
        var bestIdx = -1
        var bestSep = ""
        for (sep in listOf(" - ", " – ", " — ", " | ")) {
            val idx = raw.lastIndexOf(sep)
            if (idx > bestIdx) {
                bestIdx = idx
                bestSep = sep
            }
        }
        if (bestIdx <= 0) return null
        val left = raw.substring(0, bestIdx).trim()
        val right = raw.substring(bestIdx + bestSep.length).trim()
        if (left.isEmpty() || right.isEmpty()) return null
        return left to right
    }

    private fun matchResultsSuffixEngine(suffix: String, expectedEngine: String?): String? = when {
        suffix in googleResultsSuffixes -> "google"
        suffix == "bing" || suffix == "bing search" || suffix == "بحث bing" || suffix == "recherche bing" -> "bing"
        // Bing mobile uses `<query> - Search`; only accept when the host already proved Bing.
        suffix == "search" && expectedEngine == "bing" -> "bing"
        suffix == "duckduckgo" -> "duckduckgo"
        suffix in yahooResultsSuffixes -> "yahoo"
        suffix == "yandex" || suffix == "яндекс" || suffix.startsWith("yandex:") || suffix.startsWith("яндекс:") -> "yandex"
        suffix == "brave search" -> "brave"
        suffix == "ecosia" || suffix == "ecosia - web" -> "ecosia"
        suffix in startpageResultsSuffixes -> "startpage"
        suffix == "百度搜索" -> "baidu"
        else -> null
    }

    private fun inferWebEngineFromBrandSuffix(suffixRaw: String): String? {
        val suffix = suffixRaw.trim().lowercase()
        if (suffix.isEmpty()) return null
        matchResultsSuffixEngine(suffix, expectedEngine = null)?.let { return it }
        val tokens = suffix.split(wordSplitRegex).filter { it.isNotEmpty() }.toSet()
        if (tokens.isEmpty()) return null
        return when {
            "google" in tokens -> {
                if (tokens.any { it in googleNonSearchProductWords }) null
                else if (tokens.size > 1) "google" else null
            }
            "bing" in tokens -> {
                if (tokens.any { it in bingNonSearchProductWords }) null else "bing"
            }
            "duckduckgo" in tokens -> {
                if (tokens.any { it in ddgNonSearchProductWords }) null else "duckduckgo"
            }
            "yahoo" in tokens -> {
                if (tokens.any { it in explicitSearchTokens }) "yahoo" else null
            }
            "yandex" in tokens || "яндекс" in tokens -> {
                if (tokens.any { it in yandexNonSearchProductWords }) null else "yandex"
            }
            "brave" in tokens -> {
                if (tokens.any { it in explicitSearchTokens }) "brave" else null
            }
            "ecosia" in tokens -> {
                if (tokens.any { it in ecosiaNonSearchProductWords }) null else "ecosia"
            }
            "startpage" in tokens -> {
                if (tokens.any { it in startpageNonSearchProductWords }) null else "startpage"
            }
            "baidu" in tokens && tokens.any { it in explicitSearchTokens } -> "baidu"
            else -> null
        }
    }

    private fun validSearchQuery(raw: String?): String? {
        val normalised = normalise(raw) ?: return null
        if (normalised.lowercase() in bareEngineNames) return null
        if (normalised.lowercase() in omniboxPlaceholders) return null
        return normalised
    }

    private fun titleCorroboratesQuery(title: String, redactedQuery: String): String? {
        val trimmed = title.trim()
        if (trimmed.isEmpty()) return null
        val split = splitTitleSuffix(trimmed)
        if (split != null && validSearchQuery(split.first)?.equals(redactedQuery, ignoreCase = true) == true) {
            return split.second
        }
        val atIdx = trimmed.lastIndexOf(" at ")
        if (atIdx > 0) {
            val left = trimmed.substring(0, atIdx)
            val right = trimmed.substring(atIdx + 4).trim()
            if (right.isNotEmpty() && validSearchQuery(left)?.equals(redactedQuery, ignoreCase = true) == true) {
                return right
            }
        }
        val underIdx = trimmed.lastIndexOf('_')
        if (underIdx > 0) {
            val left = trimmed.substring(0, underIdx)
            val right = trimmed.substring(underIdx + 1).trim()
            if (right.isNotEmpty() && validSearchQuery(left)?.equals(redactedQuery, ignoreCase = true) == true) {
                return right
            }
        }
        return null
    }

    private val searchBoxViewIds = setOf(
        "q", "search", "searchbox", "search_box", "search_input", "search_field",
        "search_query", "sb_form_q", "search_form_input", "search_form_input_homepage",
        "kw", "yschsp", "text",
    )

    private val searchBoxRoleMarkers = listOf(
        "search box", "searchbox", "search field", "search query", "search input",
        "مربع البحث", "حقل البحث", "champ de recherche", "kotak penelusuran", "kotak carian", "arama kutusu",
    )

    private val searchBoxLabelMarkers = listOf(
        "search", "بحث", "recherch", "telusur", "cari", "ara", "تلاش",
    )

    /**
     * #1819: true only when an in-page WebView editable node carries an explicit search-box role,
     * search-box id, or search label — never true for a bare editable text field (comment/message/form).
     */
    fun isWebSearchBoxRole(
        viewId: String?,
        roleDescription: String?,
        hint: String?,
        contentDescription: String?,
    ): Boolean {
        val role = roleDescription?.trim()?.lowercase().orEmpty()
        if (role.isNotEmpty() && (role == "search" || searchBoxRoleMarkers.any { it in role })) {
            return true
        }
        val localId = viewId?.substringAfter(":id/", viewId)?.trim()?.lowercase().orEmpty()
        if (localId.isNotEmpty() && (
                localId in searchBoxViewIds ||
                    "searchbox" in localId ||
                    "search_box" in localId ||
                    "search_query" in localId ||
                    "search_input" in localId ||
                    "search-input" in localId
                )
        ) {
            return true
        }
        for (label in listOfNotNull(hint, contentDescription)) {
            val clean = label.trim().lowercase()
            if (clean.isEmpty()) continue
            if (searchBoxLabelMarkers.any { marker ->
                    clean == marker ||
                        clean.startsWith("$marker ") ||
                        clean.endsWith(" $marker") ||
                        " $marker " in clean
                }
            ) {
                return true
            }
        }
        return false
    }

    private fun inferEngineFromOmniboxHint(hint: String?): String? {
        val clean = hint?.trim()?.lowercase().orEmpty()
        if (clean.isEmpty()) return null
        val tokens = clean.split(wordSplitRegex).filter { it.isNotEmpty() }.toSet()
        return when {
            "google" in tokens -> "google"
            "bing" in tokens -> "bing"
            "duckduckgo" in tokens -> "duckduckgo"
            "yahoo" in tokens -> "yahoo"
            "yandex" in tokens || "яндекс" in tokens -> "yandex"
            "brave" in tokens -> "brave"
            "ecosia" in tokens -> "ecosia"
            "startpage" in tokens -> "startpage"
            "baidu" in tokens || "百度" in clean -> "baidu"
            else -> null
        }
    }

    /**
     * #1819 Shape 1: Chrome Custom Tab / elided host-only address bar (`google.com`, `bing.com`, …).
     * Never fires on non-search sites (`scribd.com`) or engine homepages (`"Google"`).
     */
    fun hostOnlyBrowserSearch(
        packageId: String,
        viewId: String?,
        addressBarText: String?,
        signals: BrowserPageSignals,
        allowLookalike: Boolean = false,
    ): BrowserSearch? {
        if (!isAcceptedAddressBar(packageId, viewId, allowLookalike)) return null
        if (searchResultsQuery(addressBarText) != null) return null
        val engine = searchEngineHost(addressBarText) ?: return null

        // 1. Explicit search-results title matching the address bar's search engine.
        if (engine != "youtube") {
            for (title in signals.pageTitles) {
                resultsTitleSearch(title, expectedEngine = engine)?.let { return it }
            }
        }

        // 2. Locale-independent fallback (and YouTube): unfocused in-page search box corroborated by
        //    a page title that starts with the exact query followed by a results separator.
        for (field in signals.inPageFields) {
            val query = validSearchQuery(field.text) ?: continue
            for (title in signals.pageTitles) {
                val suffix = titleCorroboratesQuery(title, query) ?: continue
                if (engine == "youtube") {
                    if (suffix.equals("youtube", ignoreCase = true)) return BrowserSearch("youtube", query)
                } else {
                    if (engine == "google") {
                        val suffixTokens = suffix.lowercase().split(Regex("[^a-z0-9]+")).filter { it.isNotEmpty() }
                        if (suffixTokens.any { it in googleNonSearchProductWords }) continue
                    }
                    return BrowserSearch(engine, query)
                }
            }
        }
        return null
    }

    /**
     * #1819 Shape 2: unfocused omnibox holding committed search terms (`weather today`, `vape`).
     * Corroborated either by:
     * 1. A loaded results-page title matching the exact normalised query & a known web search engine; OR
     * 2. An unfocused in-page search-box field inside the WebView whose normalised text exactly equals
     *    the omnibox terms (when no title is exposed, strictly requires an explicit search-box role —
     *    never a bare editable field).
     */
    fun omniboxTermsBrowserSearch(
        packageId: String,
        viewId: String?,
        addressBarText: String?,
        addressBarHint: String?,
        signals: BrowserPageSignals,
        allowLookalike: Boolean = false,
    ): BrowserSearch? {
        if (!isAcceptedAddressBar(packageId, viewId, allowLookalike)) return null
        if (!isOmniboxTermsBarId(viewId)) return null
        if (searchResultsQuery(addressBarText) != null) return null
        if (!isOmniboxTermsCandidate(addressBarText, addressBarHint)) return null
        val query = validSearchQuery(addressBarText) ?: return null

        var titleEngine: String? = null
        for (title in signals.pageTitles) {
            val parsed = resultsTitleSearch(title, expectedEngine = null)
            if (parsed != null && parsed.query.equals(query, ignoreCase = true)) {
                return BrowserSearch(parsed.engine, query)
            }
            val suffix = titleCorroboratesQuery(title, query)
            if (suffix != null) {
                val engine = inferWebEngineFromBrandSuffix(suffix)
                if (engine != null) return BrowserSearch(engine, query)
            }
            if (titleEngine == null) {
                titleEngine = parsed?.engine ?: splitTitleSuffix(title)?.second?.let(::inferWebEngineFromBrandSuffix)
            }
        }

        // Field fallback (Flip4 Chrome 158, Codex review): whenever no title corroborated this exact
        // query, ALWAYS require an explicit search-box role on the matching in-page WebView field —
        // never accept a generic editable field even if a title carries engine branding.
        for (field in signals.inPageFields) {
            if (!field.hasSearchBoxRole) continue
            val fieldQuery = validSearchQuery(field.text) ?: continue
            if (!fieldQuery.equals(query, ignoreCase = true)) continue
            val engine = titleEngine ?: inferEngineFromOmniboxHint(addressBarHint) ?: "web"
            return BrowserSearch(engine, query)
        }
        return null
    }
}
