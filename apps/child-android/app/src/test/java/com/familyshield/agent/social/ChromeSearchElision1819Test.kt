package com.familyshield.agent.social

import android.util.Log
import android.view.accessibility.AccessibilityEvent
import android.view.accessibility.AccessibilityNodeInfo
import com.familyshield.agent.data.AgentSettings
import com.familyshield.agent.data.ConsentState
import com.familyshield.agent.data.RuleRepository
import com.familyshield.agent.network.ApiService
import com.familyshield.agent.network.dto.SearchEventDto
import java.util.concurrent.CopyOnWriteArrayList
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import kotlinx.coroutines.Dispatchers
import okhttp3.ResponseBody.Companion.toResponseBody
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import org.mockito.Mockito

/**
 * #1819: Chrome 158 / browser address-bar elision & query-in-omnibox search capture tests.
 *
 * Keeps the three Chrome shapes strictly separate in fixtures (Codex review contract):
 * 1. Full results URL (`google.com/search?q=...`) — existing baseline.
 * 2. Host-only Custom Tab / elided address bar (`google.com`, `bing.com`, `scribd.com`, ...).
 * 3. Committed search terms in unfocused omnibox (`weather today`, `vape`) with abandoned/ambiguous controls.
 */
class ChromeSearchElision1819Test {

    private fun buildCapture(
        posted: CopyOnWriteArrayList<SearchEventDto>,
        latch: CountDownLatch = CountDownLatch(1),
        webSearchEnabled: Boolean = true,
        youtubeEnabled: Boolean = true,
        consentPaused: Boolean = false,
    ): SearchCapture {
        val api = java.lang.reflect.Proxy.newProxyInstance(
            ApiService::class.java.classLoader,
            arrayOf(ApiService::class.java),
        ) { _, method, args ->
            if (method.name == "postSearchEvent") {
                posted.add(args[0] as SearchEventDto)
                latch.countDown()
                retrofit2.Response.success(201, """{"flagged":false,"severity":"info"}""".toResponseBody())
            } else {
                throw UnsupportedOperationException("Unexpected ApiService call: ${method.name}")
            }
        } as ApiService
        val settings = Mockito.mock(AgentSettings::class.java)
        val rules = Mockito.mock(RuleRepository::class.java)
        val consent = Mockito.mock(ConsentState::class.java)
        Mockito.`when`(consent.isPaused()).thenReturn(consentPaused)
        Mockito.`when`(rules.socialMonitoringEnabled("web_search")).thenReturn(webSearchEnabled)
        Mockito.`when`(rules.socialMonitoringEnabled("youtube")).thenReturn(youtubeEnabled)
        kotlinx.coroutines.runBlocking {
            Mockito.`when`(settings.isSignAndUploadAllowed()).thenReturn(true)
            Mockito.`when`(settings.childId()).thenReturn("child-1")
            Mockito.`when`(settings.deviceId()).thenReturn("device-1")
        }
        return SearchCapture(api, settings, rules, consent, Dispatchers.Unconfined)
    }

    private fun mockNode(
        pkg: String = "com.android.chrome",
        viewId: String? = null,
        className: String = "android.widget.TextView",
        text: String? = null,
        contentDescription: String? = null,
        hintText: String? = null,
        focused: Boolean = false,
        editable: Boolean = false,
        password: Boolean = false,
        visible: Boolean = true,
        children: List<AccessibilityNodeInfo> = emptyList(),
    ): AccessibilityNodeInfo = Mockito.mock(AccessibilityNodeInfo::class.java).apply {
        Mockito.`when`(packageName).thenReturn(pkg)
        Mockito.`when`(viewIdResourceName).thenReturn(viewId)
        Mockito.`when`(this.className).thenReturn(className)
        Mockito.`when`(this.text).thenReturn(text)
        Mockito.`when`(this.contentDescription).thenReturn(contentDescription)
        Mockito.`when`(this.hintText).thenReturn(hintText)
        Mockito.`when`(isFocused).thenReturn(focused)
        Mockito.`when`(isEditable).thenReturn(editable)
        Mockito.`when`(isPassword).thenReturn(password)
        Mockito.`when`(isVisibleToUser).thenReturn(visible)
        Mockito.`when`(childCount).thenReturn(children.size)
        children.forEachIndexed { index, child -> Mockito.`when`(getChild(index)).thenReturn(child) }
    }

    private fun browserRoot(
        pkg: String = "com.android.chrome",
        urlBarId: String = "$pkg:id/url_bar",
        urlBarText: String?,
        urlBarFocused: Boolean = false,
        urlBarVisible: Boolean = true,
        urlBarPassword: Boolean = false,
        urlBarHint: String? = null,
        titleBarText: String? = null,
        webViewTitle: String? = null,
        webViewContentDesc: String? = null,
        inPageSearchBoxText: String? = null,
        inPageSearchBoxFocused: Boolean = false,
        inPageSearchBoxPassword: Boolean = false,
        inPageSearchBoxViewId: String? = null,
        inPageSearchBoxHint: String? = "Search",
        inPageSearchBoxContentDesc: String? = null,
        inPageSearchBoxRoleDesc: String? = null,
    ): AccessibilityNodeInfo {
        val urlBar = mockNode(
            pkg = pkg,
            viewId = urlBarId,
            className = "android.widget.EditText",
            text = urlBarText,
            hintText = urlBarHint,
            focused = urlBarFocused,
            editable = true,
            password = urlBarPassword,
            visible = urlBarVisible,
        )
        val titleBar = titleBarText?.let {
            mockNode(pkg = pkg, viewId = "$pkg:id/title_bar", text = it)
        }
        val webChildren = mutableListOf<AccessibilityNodeInfo>()
        if (inPageSearchBoxText != null) {
            val fieldNode = mockNode(
                pkg = pkg,
                viewId = inPageSearchBoxViewId,
                className = "android.widget.EditText",
                text = inPageSearchBoxText,
                contentDescription = inPageSearchBoxContentDesc,
                hintText = inPageSearchBoxHint,
                focused = inPageSearchBoxFocused,
                editable = true,
                password = inPageSearchBoxPassword,
            )
            if (inPageSearchBoxRoleDesc != null) {
                val extrasBundle = Mockito.mock(android.os.Bundle::class.java).apply {
                    Mockito.`when`(getCharSequence("AccessibilityNodeInfo.roleDescription"))
                        .thenReturn(inPageSearchBoxRoleDesc)
                }
                Mockito.`when`(fieldNode.extras).thenReturn(extrasBundle)
            }
            webChildren.add(fieldNode)
        }
        val webView = if (webViewTitle != null || webViewContentDesc != null || webChildren.isNotEmpty()) {
            mockNode(
                pkg = pkg,
                className = "android.webkit.WebView",
                text = webViewTitle,
                contentDescription = webViewContentDesc,
                children = webChildren,
            )
        } else {
            null
        }
        val rootChildren = listOfNotNull(urlBar, titleBar, webView)
        return mockNode(
            pkg = pkg,
            className = "android.widget.FrameLayout",
            children = rootChildren,
        ).apply {
            Mockito.`when`(findAccessibilityNodeInfosByViewId(urlBarId)).thenReturn(listOf(urlBar))
            Mockito.`when`(findAccessibilityNodeInfosByViewId("$pkg:id/title_bar"))
                .thenReturn(listOfNotNull(titleBar))
            Mockito.`when`(findAccessibilityNodeInfosByViewId("$pkg:id/custom_tab_title"))
                .thenReturn(emptyList())
        }
    }

    private fun browserEvent(pkg: String = "com.android.chrome"): AccessibilityEvent =
        Mockito.mock(AccessibilityEvent::class.java).apply {
            Mockito.`when`(packageName).thenReturn(pkg)
            Mockito.`when`(source).thenReturn(null)
        }

    // ---- Fixture Group 0: Full results URL baseline ----

    @Test
    fun `shape 0 - full results URL in Chrome still captures first via browser_listed`() {
        Mockito.mockStatic(Log::class.java).use {
            val posted = CopyOnWriteArrayList<SearchEventDto>()
            val latch = CountDownLatch(1)
            val capture = buildCapture(posted, latch)
            val root = browserRoot(
                urlBarText = "google.com/search?q=weather+tomorrow",
                titleBarText = "unrelated title",
            )
            capture.onAccessibilityEvent(browserEvent(), { root }, nowMs = 5_000L, foregroundPackage = "com.android.chrome")
            assertTrue(latch.await(2, TimeUnit.SECONDS))
            assertEquals(1, posted.size)
            assertEquals("google", posted[0].engine)
            assertEquals("weather tomorrow", posted[0].query)
        }
    }

    // ---- Fixture Group 1: Host-only Custom Tab / elided address bar ----

    @Test
    fun `shape 1 - Chrome Custom Tab with host-only url_bar captures query from Google results title`() {
        // Mutant: require full `?q=` in url_bar -> host-only `google.com` in CustomTabActivity drops the search.
        Mockito.mockStatic(Log::class.java).use {
            val posted = CopyOnWriteArrayList<SearchEventDto>()
            val latch = CountDownLatch(1)
            val capture = buildCapture(posted, latch)
            val root = browserRoot(
                urlBarText = "google.com",
                titleBarText = "vape - Google Search",
            )
            capture.onAccessibilityEvent(browserEvent(), { root }, nowMs = 10_000L, foregroundPackage = "com.android.chrome")
            assertTrue("expected Custom Tab search event to be posted", latch.await(2, TimeUnit.SECONDS))
            assertEquals(1, posted.size)
            assertEquals("google", posted[0].engine)
            assertEquals("vape", posted[0].query)
        }
    }

    @Test
    fun `shape 1 - host-only policy covers all 9 web search engines and localized Google titles`() {
        val engineRows = listOf(
            Triple("google.com", "vape - Google Search", "google"),
            Triple("www.google.ae", "فيب - بحث Google", "google"),
            Triple("google.fr", "vape - Recherche Google", "google"),
            Triple("google.com.tr", "vape - Google'da Ara", "google"),
            Triple("google.co.id", "vape - Penelusuran Google", "google"),
            Triple("google.com.my", "vape - Carian Google", "google"),
            Triple("google.com.pk", "vape - Google تلاش", "google"),
            Triple("www.bing.com", "vape - Search", "bing"),
            Triple("bing.com", "vape - Bing", "bing"),
            Triple("duckduckgo.com", "vape at DuckDuckGo", "duckduckgo"),
            Triple("search.yahoo.com", "vape - Yahoo Search Results", "yahoo"),
            Triple("yandex.ru", "vape — Яндекс: нашлось 5 тыс. результатов", "yandex"),
            Triple("ya.ru", "vape — Yandex", "yandex"),
            Triple("search.brave.com", "vape - Brave Search", "brave"),
            Triple("www.ecosia.org", "vape - Ecosia", "ecosia"),
            Triple("www.startpage.com", "vape - Startpage Search Results", "startpage"),
            Triple("m.baidu.com", "vape_百度搜索", "baidu"),
        )
        for ((host, title, expectedEngine) in engineRows) {
            val expectedQuery = if (title.startsWith("فيب")) "فيب" else "vape"
            val result = SearchQueryPolicy.hostOnlyBrowserSearch(
                packageId = "com.android.chrome",
                viewId = "com.android.chrome:id/url_bar",
                addressBarText = host,
                signals = SearchQueryPolicy.BrowserPageSignals(pageTitles = listOf(title)),
            )
            assertEquals("$host + $title", SearchQueryPolicy.BrowserSearch(expectedEngine, expectedQuery), result)
        }
    }

    @Test
    fun `shape 1 - Samsung Internet and Firefox elided host-only bars capture via WebView title and corroborated in-page box`() {
        Mockito.mockStatic(Log::class.java).use {
            val posted = CopyOnWriteArrayList<SearchEventDto>()
            val latch = CountDownLatch(2)
            val capture = buildCapture(posted, latch)

            // Samsung Internet with host-only bing.com + WebView results title.
            val sbrowserRoot = browserRoot(
                pkg = "com.sec.android.app.sbrowser",
                urlBarId = "com.sec.android.app.sbrowser:id/location_bar_edit_text",
                urlBarText = "www.bing.com",
                webViewContentDesc = "smoking risks - Search",
            )
            capture.onAccessibilityEvent(
                browserEvent("com.sec.android.app.sbrowser"),
                { sbrowserRoot },
                nowMs = 15_000L,
                foregroundPackage = "com.sec.android.app.sbrowser",
            )

            // Firefox with host-only google.com + custom locale title corroborated by unfocused in-page search box.
            val firefoxRoot = browserRoot(
                pkg = "org.mozilla.firefox",
                urlBarId = "org.mozilla.firefox:id/mozac_browser_toolbar_url_view",
                urlBarText = "google.com",
                webViewTitle = "nicotine pods - Google CustomLocale",
                inPageSearchBoxText = "nicotine pods",
                inPageSearchBoxFocused = false,
            )
            capture.onAccessibilityEvent(
                browserEvent("org.mozilla.firefox"),
                { firefoxRoot },
                nowMs = 16_000L,
                foregroundPackage = "org.mozilla.firefox",
            )

            assertTrue(latch.await(2, TimeUnit.SECONDS))
            assertEquals(2, posted.size)
            assertEquals("bing", posted[0].engine)
            assertEquals("smoking risks", posted[0].query)
            assertEquals("google", posted[1].engine)
            assertEquals("nicotine pods", posted[1].query)
        }
    }

    @Test
    fun `shape 1 - YouTube video watch page is rejected while corroborated YouTube results page respects youtube switch`() {
        // Mutant: parse `<title> - YouTube` without in-page search box corroboration -> every watched video becomes a search.
        assertNull(
            "YouTube video watch title alone must never become a search",
            SearchQueryPolicy.hostOnlyBrowserSearch(
                packageId = "com.android.chrome",
                viewId = "com.android.chrome:id/url_bar",
                addressBarText = "m.youtube.com",
                signals = SearchQueryPolicy.BrowserPageSignals(pageTitles = listOf("Funny Cat Compilation - YouTube")),
            ),
        )
        assertNull(
            "m.youtube.com/watch path must never enter host-only search",
            SearchQueryPolicy.searchEngineHost("m.youtube.com/watch?v=abc123"),
        )
        assertEquals(
            SearchQueryPolicy.BrowserSearch("youtube", "minecraft tips"),
            SearchQueryPolicy.hostOnlyBrowserSearch(
                packageId = "com.android.chrome",
                viewId = "com.android.chrome:id/url_bar",
                addressBarText = "m.youtube.com",
                signals = SearchQueryPolicy.BrowserPageSignals(
                    pageTitles = listOf("minecraft tips - YouTube"),
                    inPageFields = listOf(SearchQueryPolicy.InPageField("minecraft tips", hasSearchBoxRole = true)),
                ),
            ),
        )
    }

    @Test
    fun `shape 1 - host-only negative controls reject non-search hosts, engine homepages, Google Maps, cross-engine mismatch, and password fields`() {
        // Non-search site with deceptive title.
        assertNull(
            SearchQueryPolicy.hostOnlyBrowserSearch(
                "com.android.chrome", "com.android.chrome:id/url_bar", "scribd.com",
                SearchQueryPolicy.BrowserPageSignals(pageTitles = listOf("vape - Google Search")),
            ),
        )
        // Abandoned unfocused draft on Google homepage (title is "Google", not "vape - ...").
        assertNull(
            SearchQueryPolicy.hostOnlyBrowserSearch(
                "com.android.chrome", "com.android.chrome:id/url_bar", "google.com",
                SearchQueryPolicy.BrowserPageSignals(
                    pageTitles = listOf("Google"),
                    inPageFields = listOf(SearchQueryPolicy.InPageField("vape", hasSearchBoxRole = true)),
                ),
            ),
        )
        // Google Maps path & Google Maps title.
        assertNull(SearchQueryPolicy.searchEngineHost("google.com/maps"))
        assertNull(
            SearchQueryPolicy.hostOnlyBrowserSearch(
                "com.android.chrome", "com.android.chrome:id/url_bar", "google.com",
                SearchQueryPolicy.BrowserPageSignals(
                    pageTitles = listOf("Dubai Mall - Google Maps"),
                    inPageFields = listOf(SearchQueryPolicy.InPageField("Dubai Mall", hasSearchBoxRole = true)),
                ),
            ),
        )
        // Cross-engine mismatch: bing.com host with Google Search title.
        assertNull(
            SearchQueryPolicy.hostOnlyBrowserSearch(
                "com.android.chrome", "com.android.chrome:id/url_bar", "bing.com",
                SearchQueryPolicy.BrowserPageSignals(pageTitles = listOf("vape - Google Search")),
            ),
        )
        // Password field inside WebView is never read by SearchCapture.
        Mockito.mockStatic(Log::class.java).use {
            val posted = CopyOnWriteArrayList<SearchEventDto>()
            val capture = buildCapture(posted)
            val passwordRoot = browserRoot(
                urlBarText = "google.com",
                webViewTitle = "secret123 - Google CustomLocale",
                inPageSearchBoxText = "secret123",
                inPageSearchBoxPassword = true,
            )
            capture.onAccessibilityEvent(browserEvent(), { passwordRoot }, nowMs = 18_000L, foregroundPackage = "com.android.chrome")
            assertEquals("password field must never be read as a search", 0, posted.size)
        }
    }

    // ---- Fixture Group 2: Committed search terms in unfocused omnibox ----

    @Test
    fun `shape 2 - Chrome unfocused omnibox with committed search terms captures when WebView results title corroborates`() {
        // Mutant: reject whitespace in url_bar without checking results-page corroboration -> drops Chrome SearchActivity query.
        Mockito.mockStatic(Log::class.java).use {
            val posted = CopyOnWriteArrayList<SearchEventDto>()
            val latch = CountDownLatch(1)
            val capture = buildCapture(posted, latch)
            val root = browserRoot(
                urlBarText = "weather today",
                urlBarFocused = false,
                webViewContentDesc = "weather today - Google Search",
            )
            capture.onAccessibilityEvent(browserEvent(), { root }, nowMs = 20_000L, foregroundPackage = "com.android.chrome")
            assertTrue("expected omnibox-terms search event to be posted", latch.await(2, TimeUnit.SECONDS))
            assertEquals(1, posted.size)
            assertEquals("google", posted[0].engine)
            assertEquals("weather today", posted[0].query)
        }
    }

    @Test
    fun `shape 2 - omnibox terms handle single-word, Arabic, and non-Google results corroboration while rejecting placeholders and non-search pages`() {
        assertEquals(
            SearchQueryPolicy.BrowserSearch("google", "vape"),
            SearchQueryPolicy.omniboxTermsBrowserSearch(
                "com.android.chrome", "com.android.chrome:id/url_bar", "vape", "Search or type web address",
                SearchQueryPolicy.BrowserPageSignals(pageTitles = listOf("vape - Google Search")),
            ),
        )
        assertEquals(
            SearchQueryPolicy.BrowserSearch("google", "فيب"),
            SearchQueryPolicy.omniboxTermsBrowserSearch(
                "com.android.chrome", "com.android.chrome:id/url_bar", "فيب", null,
                SearchQueryPolicy.BrowserPageSignals(pageTitles = listOf("فيب - بحث Google")),
            ),
        )
        assertEquals(
            SearchQueryPolicy.BrowserSearch("duckduckgo", "solar eclipse"),
            SearchQueryPolicy.omniboxTermsBrowserSearch(
                "com.android.chrome", "com.android.chrome:id/url_bar", "solar eclipse", null,
                SearchQueryPolicy.BrowserPageSignals(pageTitles = listOf("solar eclipse at DuckDuckGo")),
            ),
        )
        // Placeholders, Flip4 Chrome hint, hint echo, internal URLs, bare hosts, and Google Maps are rejected.
        assertFalse(SearchQueryPolicy.isOmniboxTermsCandidate("Search or type web address"))
        assertFalse(SearchQueryPolicy.isOmniboxTermsCandidate("Search Google or type URL"))
        assertFalse(SearchQueryPolicy.isOmniboxTermsCandidate("ابحث أو اكتب عنوان ويب"))
        assertFalse(SearchQueryPolicy.isOmniboxTermsCandidate("custom hint", addressBarHint = "custom hint"))
        assertFalse(SearchQueryPolicy.isOmniboxTermsCandidate("chrome://settings"))
        assertFalse(SearchQueryPolicy.isOmniboxTermsCandidate("scribd.com"))
        assertNull(
            SearchQueryPolicy.omniboxTermsBrowserSearch(
                "com.android.chrome", "com.android.chrome:id/url_bar", "dubai mall", null,
                SearchQueryPolicy.BrowserPageSignals(pageTitles = listOf("dubai mall - Google Maps")),
            ),
        )
    }

    @Test
    fun `shape 2 - title-free WebView accepts matching in-page search-box role and rejects bare editable or non-matching fields`() {
        // Mutant: allow bare editable field without search-box role -> ordinary form field matching omnibox text fires false search.
        // Mutant: ignore title-free in-page search box -> Flip4 Chrome 158 WebView with empty title drops SearchActivity queries.
        Mockito.mockStatic(Log::class.java).use {
            val posted = CopyOnWriteArrayList<SearchEventDto>()
            val latch = CountDownLatch(2)
            val capture = buildCapture(posted, latch)

            // 1. Positive (Flip4 Chrome shape): title-free WebView + matching unfocused search box (roleDescription="search box") + Google omnibox hint.
            val googleSearchBoxRoot = browserRoot(
                urlBarText = "vape shops near me",
                urlBarHint = "Search Google or type URL",
                webViewTitle = null,
                webViewContentDesc = null,
                inPageSearchBoxText = "vape shops near me",
                inPageSearchBoxHint = null,
                inPageSearchBoxRoleDesc = "search box",
            )
            capture.onAccessibilityEvent(browserEvent(), { googleSearchBoxRoot }, nowMs = 21_000L, foregroundPackage = "com.android.chrome")

            // 2. Positive without engine hint: falls back to canonical `web` engine key when role=searchbox matches.
            val genericSearchBoxRoot = browserRoot(
                urlBarText = "solar panel kit",
                urlBarHint = "Search or type web address",
                webViewTitle = null,
                webViewContentDesc = null,
                inPageSearchBoxText = "solar panel kit",
                inPageSearchBoxViewId = "q",
                inPageSearchBoxHint = null,
            )
            capture.onAccessibilityEvent(browserEvent(), { genericSearchBoxRoot }, nowMs = 22_000L, foregroundPackage = "com.android.chrome")

            // 3. Negative: bare editable field (comment box, NO search-box role) matching omnibox text -> REJECTED.
            val bareEditableRoot = browserRoot(
                urlBarText = "hello world",
                urlBarHint = "Search Google or type URL",
                webViewTitle = null,
                webViewContentDesc = null,
                inPageSearchBoxText = "hello world",
                inPageSearchBoxViewId = null,
                inPageSearchBoxHint = "Write a comment",
                inPageSearchBoxContentDesc = null,
                inPageSearchBoxRoleDesc = null,
            )
            capture.onAccessibilityEvent(browserEvent(), { bareEditableRoot }, nowMs = 23_000L, foregroundPackage = "com.android.chrome")

            // 4. Negative: search-box role present, but text does NOT match omnibox terms -> REJECTED.
            val nonMatchingRoot = browserRoot(
                urlBarText = "vape",
                urlBarHint = "Search Google or type URL",
                webViewTitle = null,
                webViewContentDesc = null,
                inPageSearchBoxText = "weather today",
                inPageSearchBoxHint = "Search",
                inPageSearchBoxRoleDesc = "search box",
            )
            capture.onAccessibilityEvent(browserEvent(), { nonMatchingRoot }, nowMs = 24_000L, foregroundPackage = "com.android.chrome")

            // 5. Negative (Codex review): engine-branded title that does NOT corroborate this query +
            //    matching generic editable field (NO search-box role) -> REJECTED.
            val engineTitleGenericFieldRoot = browserRoot(
                urlBarText = "draft note",
                urlBarHint = "Search Google or type URL",
                webViewContentDesc = "older query - Google Search",
                inPageSearchBoxText = "draft note",
                inPageSearchBoxViewId = null,
                inPageSearchBoxHint = "Write a comment",
                inPageSearchBoxContentDesc = null,
                inPageSearchBoxRoleDesc = null,
            )
            capture.onAccessibilityEvent(browserEvent(), { engineTitleGenericFieldRoot }, nowMs = 24_800L, foregroundPackage = "com.android.chrome")

            assertTrue("expected both valid title-free search-box queries to post", latch.await(2, TimeUnit.SECONDS))
            assertEquals(2, posted.size)
            assertEquals("google", posted[0].engine)
            assertEquals("vape shops near me", posted[0].query)
            assertEquals("web", posted[1].engine)
            assertEquals("solar panel kit", posted[1].query)

            // 6. Positive (Codex review): engine-branded title supplies the engine when a REAL search-box field matches.
            assertEquals(
                SearchQueryPolicy.BrowserSearch("bing", "climate data"),
                SearchQueryPolicy.omniboxTermsBrowserSearch(
                    packageId = "com.android.chrome",
                    viewId = "com.android.chrome:id/url_bar",
                    addressBarText = "climate data",
                    addressBarHint = "Search or type web address",
                    signals = SearchQueryPolicy.BrowserPageSignals(
                        pageTitles = listOf("Bing Results - Bing"),
                        inPageFields = listOf(SearchQueryPolicy.InPageField("climate data", hasSearchBoxRole = true)),
                    ),
                ),
            )
        }
    }

    @Test
    fun `security R3 - rejects substring engine spoofs, Google Travel, and title-showing Firefox url_bar_title in shape 2`() {
        // Mutant (Ahmed R3 #1): substring checks (`"bing" in suffix`, `"brave" in suffix`, `"yahoo" in suffix`) let
        // arbitrary websites forge parent search alerts via titles like "X - Rock Climbing Club", "X - Braveheart", "X - Yahoo Finance".
        for (spoofTitle in listOf(
            "vape - Rock Climbing Club",
            "vape - Braveheart",
            "vape - Yahoo Finance",
            "vape - Google Travel",
            "vape - Bing Maps",
            "vape - Yandex Music",
            "vape - DuckDuckGo Privacy",
            "vape - 百度搜索帮助",
        )) {
            assertNull(
                "spoofed brand suffix must never match omnibox terms: $spoofTitle",
                SearchQueryPolicy.omniboxTermsBrowserSearch(
                    packageId = "com.android.chrome",
                    viewId = "com.android.chrome:id/url_bar",
                    addressBarText = "vape",
                    addressBarHint = null,
                    signals = SearchQueryPolicy.BrowserPageSignals(pageTitles = listOf(spoofTitle)),
                ),
            )
        }
        // Exact Baidu suffix and explicit English Baidu search tokens remain accepted.
        for (validBaiduTitle in listOf("vape_百度搜索", "vape - 百度搜索", "vape - Baidu Search")) {
            assertEquals(
                SearchQueryPolicy.BrowserSearch("baidu", "vape"),
                SearchQueryPolicy.omniboxTermsBrowserSearch(
                    packageId = "com.android.chrome",
                    viewId = "com.android.chrome:id/url_bar",
                    addressBarText = "vape",
                    addressBarHint = null,
                    signals = SearchQueryPolicy.BrowserPageSignals(pageTitles = listOf(validBaiduTitle)),
                ),
            )
        }
        // Ahmed R3 #4: Google Travel on host-only google.com + matching search field is rejected.
        assertNull(
            SearchQueryPolicy.hostOnlyBrowserSearch(
                packageId = "com.android.chrome",
                viewId = "com.android.chrome:id/url_bar",
                addressBarText = "google.com",
                signals = SearchQueryPolicy.BrowserPageSignals(
                    pageTitles = listOf("paris hotels - Google Travel"),
                    inPageFields = listOf(SearchQueryPolicy.InPageField("paris hotels", hasSearchBoxRole = true)),
                ),
            ),
        )

        // Mutant (Ahmed R3 #2): allowing Firefox `url_bar_title` into Shape 2 lets any website match its own `<title>`
        // against an in-page `<input aria-label="Search">` and fabricate a parent alert with engine=web.
        assertFalse(SearchQueryPolicy.isOmniboxTermsBarId("org.mozilla.firefox:id/url_bar_title"))
        Mockito.mockStatic(Log::class.java).use {
            val posted = CopyOnWriteArrayList<SearchEventDto>()
            val capture = buildCapture(posted)
            val spoofedFirefoxRoot = browserRoot(
                pkg = "org.mozilla.firefox",
                urlBarId = "org.mozilla.firefox:id/url_bar_title",
                urlBarText = "spoofed webpage text",
                inPageSearchBoxText = "spoofed webpage text",
                inPageSearchBoxHint = null,
                inPageSearchBoxContentDesc = "Search",
            )
            capture.onAccessibilityEvent(
                browserEvent("org.mozilla.firefox"),
                { spoofedFirefoxRoot },
                nowMs = 28_000L,
                foregroundPackage = "org.mozilla.firefox",
            )
            assertEquals("title-showing Firefox url_bar_title must never trigger Shape 2", 0, posted.size)
        }
        // Full URL on Firefox url_bar_title remains supported (requires listed search-engine host + ?q=).
        assertEquals(
            SearchQueryPolicy.BrowserSearch("google", "vape"),
            SearchQueryPolicy.browserSearch("org.mozilla.firefox", "org.mozilla.firefox:id/url_bar_title", "google.com/search?q=vape"),
        )
    }

    @Test
    fun `elided_probe diagnostic is throttled per shape and counts across 750ms reads`() {
        // Mutant (Claude pairing / Ahmed #3): log elided_probe unconditionally -> 80 lines/min while resting on a results page.
        val logged = mutableListOf<String>()
        Mockito.mockStatic(Log::class.java).use { mockedLog ->
            mockedLog.`when`<Int> { Log.i(Mockito.anyString(), Mockito.anyString()) }.thenAnswer { inv ->
                logged.add(inv.getArgument(1))
                0
            }
            val posted = CopyOnWriteArrayList<SearchEventDto>()
            val capture = buildCapture(posted)
            val root = browserRoot(urlBarText = "google.com", titleBarText = "Google")
            capture.onAccessibilityEvent(browserEvent(), { root }, nowMs = 80_000L, foregroundPackage = "com.android.chrome")
            capture.onAccessibilityEvent(browserEvent(), { root }, nowMs = 81_000L, foregroundPackage = "com.android.chrome")
            capture.onAccessibilityEvent(browserEvent(), { root }, nowMs = 82_000L, foregroundPackage = "com.android.chrome")

            val probes = logged.filter { it.startsWith("search_stage=elided_probe ") }
            assertEquals("repeated identical host_only elided_probe inside 60s must log once", 1, probes.size)
            assertEquals("search_stage=elided_probe pkg=com.android.chrome titles=1 fields=0 shape=host_only", probes.single())

            // Changing counts (e.g. WebView field appears) logs immediately under its own key.
            val rootWithField = browserRoot(
                urlBarText = "google.com",
                titleBarText = "Google",
                inPageSearchBoxText = "draft",
            )
            capture.onAccessibilityEvent(browserEvent(), { rootWithField }, nowMs = 83_000L, foregroundPackage = "com.android.chrome")
            val updatedProbes = logged.filter { it.startsWith("search_stage=elided_probe ") }
            assertEquals(2, updatedProbes.size)
            assertEquals("search_stage=elided_probe pkg=com.android.chrome titles=1 fields=1 shape=host_only", updatedProbes[1])
        }
    }

    @Test
    fun `negative controls - hidden or password-flagged listed address bar is never read`() {
        // Mutant (Codex review): omit isVisibleToUser / !isPassword guard in listed-bar loop -> hidden or password bar leaks into fallback or onAddressRead.
        Mockito.mockStatic(Log::class.java).use {
            val posted = CopyOnWriteArrayList<SearchEventDto>()
            val capture = buildCapture(posted)
            val seenAddresses = mutableListOf<String?>()
            capture.onAddressRead = { _, address ->
                seenAddresses.add(address)
                false
            }

            val hiddenBarRoot = browserRoot(
                urlBarText = "google.com",
                urlBarVisible = false,
                titleBarText = "vape - Google Search",
            )
            capture.onAccessibilityEvent(browserEvent(), { hiddenBarRoot }, nowMs = 25_000L, foregroundPackage = "com.android.chrome")

            val passwordBarRoot = browserRoot(
                urlBarText = "secret query",
                urlBarPassword = true,
                webViewContentDesc = "secret query - Google Search",
            )
            capture.onAccessibilityEvent(browserEvent(), { passwordBarRoot }, nowMs = 26_000L, foregroundPackage = "com.android.chrome")

            assertEquals("hidden/password listed bar text must never reach onAddressRead", emptyList<String?>(), seenAddresses)
            assertEquals("hidden/password listed bar must never produce a search", 0, posted.size)
        }
    }

    @Test
    fun `negative controls - host-only non-search site and abandoned omnibox drafts never produce a search`() {
        // Mutant: trust page title without matching search-engine host, or trust unfocused omnibox terms without results corroboration.
        Mockito.mockStatic(Log::class.java).use {
            val posted = CopyOnWriteArrayList<SearchEventDto>()
            val capture = buildCapture(posted)

            // 1. Custom Tab on scribd.com even with a deceptive title mentioning Google Search.
            val scribdRoot = browserRoot(
                urlBarText = "scribd.com",
                titleBarText = "vape - Google Search",
            )
            capture.onAccessibilityEvent(browserEvent(), { scribdRoot }, nowMs = 30_000L, foregroundPackage = "com.android.chrome")

            // 2. Abandoned unfocused draft in omnibox on New Tab Page (no results WebView title).
            val ntpDraftRoot = browserRoot(
                urlBarText = "vape",
                urlBarFocused = false,
                webViewContentDesc = "New tab",
            )
            capture.onAccessibilityEvent(browserEvent(), { ntpDraftRoot }, nowMs = 31_000L, foregroundPackage = "com.android.chrome")

            // 3. Uncommitted draft in omnibox sitting over a DIFFERENT previous Google results page.
            val mismatchedDraftRoot = browserRoot(
                urlBarText = "vape",
                urlBarFocused = false,
                webViewContentDesc = "weather today - Google Search",
            )
            capture.onAccessibilityEvent(browserEvent(), { mismatchedDraftRoot }, nowMs = 32_000L, foregroundPackage = "com.android.chrome")

            // 4. Focused omnibox while typing.
            val focusedRoot = browserRoot(
                urlBarText = "vape",
                urlBarFocused = true,
                webViewContentDesc = "vape - Google Search",
            )
            capture.onAccessibilityEvent(browserEvent(), { focusedRoot }, nowMs = 33_000L, foregroundPackage = "com.android.chrome")

            assertEquals("none of the negative controls may post a search", 0, posted.size)
            assertFalse(posted.any { it.query == "vape" })
        }
    }

    // ---- Fixture Group 3: Privacy, redaction, gating, dedupe, and #1817 onAddressRead separation ----

    @Test
    fun `redaction, cross-shape dedupe, gating, and onAddressRead separation hold across shapes 1 and 2`() {
        // Phone numbers are redacted before leaving SearchQueryPolicy in both shapes.
        assertEquals(
            SearchQueryPolicy.BrowserSearch("google", "call [phone] now"),
            SearchQueryPolicy.hostOnlyBrowserSearch(
                "com.android.chrome", "com.android.chrome:id/url_bar", "google.com",
                SearchQueryPolicy.BrowserPageSignals(pageTitles = listOf("call 0501234567 now - Google Search")),
            ),
        )
        assertEquals(
            SearchQueryPolicy.BrowserSearch("google", "call [phone] now"),
            SearchQueryPolicy.omniboxTermsBrowserSearch(
                "com.android.chrome", "com.android.chrome:id/url_bar", "call 0501234567 now", null,
                SearchQueryPolicy.BrowserPageSignals(pageTitles = listOf("call 0501234567 now - Google Search")),
            ),
        )

        Mockito.mockStatic(Log::class.java).use {
            // 1. onAddressRead receives ONLY the raw address-bar text (never extracted search terms),
            //    and returning true (blocked page) stops search capture immediately.
            val blockedPosted = CopyOnWriteArrayList<SearchEventDto>()
            val blockedCapture = buildCapture(blockedPosted)
            val seenAddresses = mutableListOf<String?>()
            blockedCapture.onAddressRead = { _, address ->
                seenAddresses.add(address)
                true
            }
            val customTabRoot = browserRoot(urlBarText = "google.com", titleBarText = "vape - Google Search")
            blockedCapture.onAccessibilityEvent(browserEvent(), { customTabRoot }, nowMs = 40_000L, foregroundPackage = "com.android.chrome")
            assertEquals(listOf("google.com"), seenAddresses)
            assertEquals(0, blockedPosted.size)

            // 2. Cross-shape dedupe: Custom Tab capture followed by full-URL capture of the same query sends once.
            val dedupePosted = CopyOnWriteArrayList<SearchEventDto>()
            val dedupeLatch = CountDownLatch(1)
            val dedupeCapture = buildCapture(dedupePosted, dedupeLatch)
            dedupeCapture.onAccessibilityEvent(browserEvent(), { customTabRoot }, nowMs = 50_000L, foregroundPackage = "com.android.chrome")
            assertTrue(dedupeLatch.await(2, TimeUnit.SECONDS))
            val fullUrlRoot = browserRoot(urlBarText = "google.com/search?q=vape")
            dedupeCapture.onAccessibilityEvent(browserEvent(), { fullUrlRoot }, nowMs = 51_000L, foregroundPackage = "com.android.chrome")
            assertEquals("same query across Custom Tab and full URL must dedupe to one upload", 1, dedupePosted.size)

            // 3. web_search switch OFF suppresses Shape 1 and Shape 2.
            val switchOffPosted = CopyOnWriteArrayList<SearchEventDto>()
            val switchOffCapture = buildCapture(switchOffPosted, webSearchEnabled = false)
            switchOffCapture.onAccessibilityEvent(browserEvent(), { customTabRoot }, nowMs = 60_000L, foregroundPackage = "com.android.chrome")
            val omniboxRoot = browserRoot(urlBarText = "weather today", webViewContentDesc = "weather today - Google Search")
            switchOffCapture.onAccessibilityEvent(browserEvent(), { omniboxRoot }, nowMs = 61_000L, foregroundPackage = "com.android.chrome")
            assertEquals(0, switchOffPosted.size)

            // 4. Consent paused suppresses Shape 1 and Shape 2.
            val pausedPosted = CopyOnWriteArrayList<SearchEventDto>()
            val pausedCapture = buildCapture(pausedPosted, consentPaused = true)
            pausedCapture.onAccessibilityEvent(browserEvent(), { customTabRoot }, nowMs = 70_000L, foregroundPackage = "com.android.chrome")
            pausedCapture.onAccessibilityEvent(browserEvent(), { omniboxRoot }, nowMs = 71_000L, foregroundPackage = "com.android.chrome")
            assertEquals(0, pausedPosted.size)
        }

        // 5. Diagnostic wire labels for the new sources and elided probe stay strictly query-free.
        assertEquals(
            "search_stage=captured engine=google source=browser_host_only tier=active",
            SearchCaptureDiagPolicy.formatCaptured("google", SearchCaptureDiagPolicy.CaptureSource.BROWSER_HOST_ONLY, "active"),
        )
        assertEquals(
            "search_stage=captured engine=google source=browser_omnibox_terms tier=active",
            SearchCaptureDiagPolicy.formatCaptured("google", SearchCaptureDiagPolicy.CaptureSource.BROWSER_OMNIBOX_TERMS, "active"),
        )
        assertEquals(
            "search_stage=elided_probe pkg=com.android.chrome titles=1 fields=0 shape=host_only",
            SearchCaptureDiagPolicy.formatElidedProbe("com.android.chrome", SearchCaptureDiagPolicy.ElidedShape.HOST_ONLY, 1, 0),
        )
        assertEquals(
            "search_stage=elided_probe pkg=com.android.chrome titles=0 fields=2 shape=omnibox",
            SearchCaptureDiagPolicy.formatElidedProbe("com.android.chrome", SearchCaptureDiagPolicy.ElidedShape.OMNIBOX, 0, 2),
        )
        assertEquals(
            "search_stage=elided_probe pkg=com.android.chrome titles=0 fields=0 shape=none",
            SearchCaptureDiagPolicy.formatElidedProbe("com.android.chrome", SearchCaptureDiagPolicy.ElidedShape.NONE, 0, 0),
        )
    }
}
