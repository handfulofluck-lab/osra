package com.familyshield.agent.social

import android.util.Log
import android.view.accessibility.AccessibilityEvent
import android.view.accessibility.AccessibilityNodeInfo
import com.familyshield.agent.data.AgentSettings
import com.familyshield.agent.data.ConsentState
import com.familyshield.agent.data.RuleRepository
import com.familyshield.agent.network.ApiService
import com.familyshield.agent.network.dto.SearchEventDto
import java.io.File
import java.util.concurrent.CopyOnWriteArrayList
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import kotlinx.coroutines.Dispatchers
import okhttp3.ResponseBody.Companion.toResponseBody
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import org.mockito.ArgumentMatchers.anyString
import org.mockito.Mockito

/**
 * Google-app search capture hardening follow-up after #1866 (`#1793#7678054702 §2`, `7689269492`):
 * - Stop `collectAppSnapshots` DFS at `WebView` nodes (keep the `WebView` node itself, skip its
 *   hundreds of inner DOM children) so `MAX_APP_NODES` (160) is never starved regardless of sibling
 *   order.
 * - Add direct `findAccessibilityNodeInfosByViewId` lookups for known Google-app IDs so input or
 *   SRP controls nested beyond `MAX_APP_DEPTH` (32) still capture cleanly.
 *
 * Fail-first mutants:
 * - M1: Remove the `WebView` recursion stop in `SearchCapture.collectAppSnapshots` ->
 *   `leading WebView with 300 DOM nodes does not starve MAX_APP_NODES before native SRP header` fails.
 * - M2: Remove `findAccessibilityNodeInfosByViewId` lookup for Google-app IDs in `SearchCapture.onAppSearch` ->
 *   `Google-app Dump A and Dump B nested beyond MAX_APP_DEPTH still capture via direct view-id lookup` fails.
 * - M3: Drop the `WebView` node itself instead of keeping it when pruning its children ->
 *   `WebView node itself is retained for titled Google-app WebView direct search` fails.
 * - M4: Regress abandoned Dump A blur, Clear click, Discover placeholder, consent paused, or web_search off ->
 *   `abandoned Dump A blur, Clear click, Discover placeholder, consent paused, and web_search off emit zero` fails.
 */
class GoogleAppHardeningTest {

    private val googlePkg = AppSearchPolicy.GOOGLE_APP_PACKAGE

    private fun buildCapture(
        posted: CopyOnWriteArrayList<SearchEventDto>,
        latch: CountDownLatch = CountDownLatch(1),
        webSearchEnabled: () -> Boolean = { true },
        consentPaused: () -> Boolean = { false },
    ): SearchCapture {
        val api = java.lang.reflect.Proxy.newProxyInstance(
            ApiService::class.java.classLoader,
            arrayOf(ApiService::class.java),
        ) { _, method, args ->
            if (method.name == "postSearchEvent") {
                posted.add(args[0] as SearchEventDto)
                latch.countDown()
                retrofit2.Response.success(201, """{"flagged":true,"severity":"high"}""".toResponseBody())
            } else {
                throw UnsupportedOperationException("Unexpected ApiService call: ${method.name}")
            }
        } as ApiService
        val settings = Mockito.mock(AgentSettings::class.java)
        val rules = Mockito.mock(RuleRepository::class.java)
        val consent = Mockito.mock(ConsentState::class.java)
        Mockito.`when`(consent.isPaused()).thenAnswer { consentPaused() }
        Mockito.`when`(rules.socialMonitoringEnabled("web_search")).thenAnswer { webSearchEnabled() }
        Mockito.`when`(rules.socialMonitoringEnabled("youtube")).thenReturn(true)
        Mockito.`when`(rules.socialMonitoringEnabled("in_app_search")).thenReturn(false)
        kotlinx.coroutines.runBlocking {
            Mockito.`when`(settings.childId()).thenReturn("child-1")
            Mockito.`when`(settings.deviceId()).thenReturn("device-1")
        }
        return SearchCapture(api, settings, rules, consent, Dispatchers.Unconfined)
    }

    private fun mockNode(
        pkg: String = googlePkg,
        viewId: String? = null,
        className: String = "android.widget.FrameLayout",
        text: String? = null,
        contentDescription: String? = null,
        hintText: String? = null,
        focused: Boolean = false,
        editable: Boolean = false,
        password: Boolean = false,
        visible: Boolean = true,
        multiLine: Boolean = false,
        inputType: Int = 0,
        clickable: Boolean = false,
        children: List<AccessibilityNodeInfo> = emptyList(),
        byViewId: Map<String, List<AccessibilityNodeInfo>> = emptyMap(),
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
        Mockito.`when`(isMultiLine).thenReturn(multiLine)
        Mockito.`when`(this.inputType).thenReturn(inputType)
        Mockito.`when`(isClickable).thenReturn(clickable)
        Mockito.`when`(childCount).thenReturn(children.size)
        children.forEachIndexed { index, child -> Mockito.`when`(getChild(index)).thenReturn(child) }
        Mockito.`when`(findAccessibilityNodeInfosByViewId(anyString())).thenAnswer { inv ->
            val id = inv.getArgument<String>(0)
            byViewId[id] ?: emptyList<AccessibilityNodeInfo>()
        }
    }

    private fun mockEvent(
        pkg: String = googlePkg,
        eventType: Int = AccessibilityEvent.TYPE_WINDOW_CONTENT_CHANGED,
        source: AccessibilityNodeInfo? = null,
    ): AccessibilityEvent = Mockito.mock(AccessibilityEvent::class.java).apply {
        Mockito.`when`(packageName).thenReturn(pkg)
        Mockito.`when`(this.eventType).thenReturn(eventType)
        Mockito.`when`(this.source).thenReturn(source)
    }

    private fun wrapAtDepth(
        levels: Int,
        leaf: AccessibilityNodeInfo,
        rootByViewId: Map<String, List<AccessibilityNodeInfo>> = emptyMap(),
    ): AccessibilityNodeInfo {
        var current = leaf
        for (i in levels downTo 1) {
            current = mockNode(
                className = "android.widget.FrameLayout",
                children = listOf(current),
                byViewId = if (i == 1) rootByViewId else emptyMap(),
            )
        }
        return current
    }

    private fun buildDumpARoot(
        query: String,
        focused: Boolean = true,
        extraDepth: Int = 0,
        enableDirectLookup: Boolean = true,
    ): Pair<AccessibilityNodeInfo, AccessibilityNodeInfo> {
        val searchBox = mockNode(
            viewId = "$googlePkg:id/googleapp_search_box",
            className = "android.widget.EditText",
            text = query,
            focused = focused,
            editable = true,
        )
        val clearBtn = mockNode(
            viewId = "$googlePkg:id/googleapp_search_box_clear_button",
            className = "android.widget.ImageButton",
            contentDescription = "Clear",
            clickable = true,
        )
        val boxContainer = mockNode(children = listOf(searchBox, clearBtn))
        val lookup = if (enableDirectLookup) {
            mapOf("$googlePkg:id/googleapp_search_box" to listOf(searchBox))
        } else {
            emptyMap()
        }
        val root = wrapAtDepth(levels = 16 + extraDepth, leaf = boxContainer, rootByViewId = lookup)
        return root to searchBox
    }

    private fun buildDumpBRoot(
        query: String,
        webChildCount: Int = 300,
        webViewFirst: Boolean = true,
        extraDepth: Int = 0,
        enableDirectLookup: Boolean = true,
        webViewTitle: String? = null,
    ): Pair<AccessibilityNodeInfo, AccessibilityNodeInfo> {
        val srpBoxText = mockNode(
            viewId = "$googlePkg:id/googleapp_srp_search_box_text",
            className = "android.widget.TextView",
            text = query,
            focused = false,
            editable = false,
        )
        val srpBox = mockNode(
            viewId = "$googlePkg:id/googleapp_srp_search_box",
            className = "android.view.ViewGroup",
            children = listOf(srpBoxText),
        )
        val srpBoxFrag = mockNode(viewId = "$googlePkg:id/googleapp_srp_search_box_fragment", children = listOf(srpBox))
        val searchHeader = mockNode(
            viewId = "$googlePkg:id/googleapp_search_header",
            className = "android.view.ViewGroup",
            children = listOf(srpBoxFrag),
        )
        val headerContainer = mockNode(viewId = "$googlePkg:id/googleapp_header_container", children = listOf(searchHeader))

        val webChildren = List(webChildCount) { idx ->
            mockNode(className = "android.view.View", text = "snippet $idx")
        }
        val webView = mockNode(
            className = "android.webkit.WebView",
            text = webViewTitle,
            contentDescription = null,
            focused = true,
            children = webChildren,
        )
        val webxContainer = mockNode(viewId = "$googlePkg:id/webx_web_container", children = listOf(webView))
        val webxViewport = mockNode(viewId = "$googlePkg:id/webx_web_viewport_root", children = listOf(webxContainer))
        val webxContent = mockNode(viewId = "$googlePkg:id/webx_content_view_root", children = listOf(webxViewport))
        val webxFrag = mockNode(viewId = "$googlePkg:id/webx_web_view_fragment_root", children = listOf(webxContent))
        val srpWebContainer = mockNode(viewId = "$googlePkg:id/googleapp_srp_web_container", children = listOf(webxFrag))
        val swipeRefresh = mockNode(viewId = "$googlePkg:id/googleapp_srp_web_swipe_refresh_view", children = listOf(srpWebContainer))
        val touchInterceptor = mockNode(viewId = "$googlePkg:id/googleapp_srp_touch_interceptor_layout", children = listOf(swipeRefresh))

        val srpChildren = if (webViewFirst) {
            listOf(touchInterceptor, headerContainer)
        } else {
            listOf(headerContainer, touchInterceptor)
        }
        val resultsContainer = mockNode(
            viewId = "$googlePkg:id/googleapp_search_results_container",
            className = "android.view.ViewGroup",
            children = srpChildren,
        )
        val lookup = if (enableDirectLookup) {
            mapOf(
                "$googlePkg:id/googleapp_srp_search_box_text" to listOf(srpBoxText),
                "$googlePkg:id/googleapp_search_results_container" to listOf(resultsContainer),
                "$googlePkg:id/googleapp_srp_web_container" to listOf(srpWebContainer),
            )
        } else {
            emptyMap()
        }
        val root = wrapAtDepth(levels = 14 + extraDepth, leaf = resultsContainer, rootByViewId = lookup)
        return root to srpBoxText
    }

    @Test
    fun `leading WebView with 300 DOM nodes does not starve MAX_APP_NODES before native SRP header`() {
        Mockito.mockStatic(Log::class.java).use {
            val posted = CopyOnWriteArrayList<SearchEventDto>()
            val latch = CountDownLatch(1)
            val capture = buildCapture(posted, latch)

            // Disable direct lookup so ONLY DFS + WebView child pruning can reach googleapp_srp_search_box_text.
            val (dumpBRoot, _) = buildDumpBRoot(
                query = "vape",
                webChildCount = 300,
                webViewFirst = true,
                extraDepth = 0,
                enableDirectLookup = false,
            )
            capture.onAccessibilityEvent(
                event = mockEvent(eventType = AccessibilityEvent.TYPE_WINDOW_CONTENT_CHANGED),
                root = { dumpBRoot },
                nowMs = 1_000L,
                foregroundPackage = googlePkg,
            )
            assertTrue("WebView DOM pruning must leave MAX_APP_NODES budget to reach SRP header", latch.await(2, TimeUnit.SECONDS))
            assertEquals(1, posted.size)
            assertEquals("google_app", posted[0].engine)
            assertEquals("vape", posted[0].query)
        }
    }

    @Test
    fun `Google-app Dump A and Dump B nested beyond MAX_APP_DEPTH still capture via direct view-id lookup`() {
        Mockito.mockStatic(Log::class.java).use {
            val posted = CopyOnWriteArrayList<SearchEventDto>()
            val latch = CountDownLatch(1)
            val capture = buildCapture(posted, latch)

            // extraDepth = 25 pushes googleapp_search_box to depth 42 (> MAX_APP_DEPTH 32)
            // and googleapp_srp_search_box_text to depth 44 (> MAX_APP_DEPTH 32).
            val (deepDumpA, _) = buildDumpARoot(query = "vape", focused = true, extraDepth = 25, enableDirectLookup = true)
            capture.onAccessibilityEvent(
                event = mockEvent(eventType = AccessibilityEvent.TYPE_WINDOW_CONTENT_CHANGED),
                root = { deepDumpA },
                nowMs = 2_000L,
                foregroundPackage = googlePkg,
            )
            assertEquals("Deep Dump A typing must stay silent", 0, posted.size)

            val (deepDumpB, srpText) = buildDumpBRoot(
                query = "vape",
                webChildCount = 20,
                webViewFirst = false,
                extraDepth = 25,
                enableDirectLookup = true,
            )
            capture.onAccessibilityEvent(
                event = mockEvent(eventType = AccessibilityEvent.TYPE_WINDOW_STATE_CHANGED),
                root = { deepDumpB },
                nowMs = 4_000L,
                foregroundPackage = googlePkg,
            )
            assertTrue("Direct view-id lookup must capture SRP nested past MAX_APP_DEPTH", latch.await(2, TimeUnit.SECONDS))
            assertEquals(1, posted.size)
            assertEquals("google_app", posted[0].engine)
            assertEquals("vape", posted[0].query)
            Mockito.verify(srpText, Mockito.atLeastOnce()).recycle()
        }
    }

    @Test
    fun `WebView node itself is retained for titled Google-app WebView direct search`() {
        Mockito.mockStatic(Log::class.java).use {
            val posted = CopyOnWriteArrayList<SearchEventDto>()
            val latch = CountDownLatch(1)
            val capture = buildCapture(posted, latch)

            val webChildren = List(250) { idx -> mockNode(className = "android.view.View", text = "dom $idx") }
            val titledWebView = mockNode(
                className = "android.webkit.WebView",
                text = "vape pen - Google Search",
                children = webChildren,
            )
            val root = wrapAtDepth(levels = 6, leaf = titledWebView)
            capture.onAccessibilityEvent(
                event = mockEvent(eventType = AccessibilityEvent.TYPE_WINDOW_CONTENT_CHANGED),
                root = { root },
                nowMs = 6_000L,
                foregroundPackage = googlePkg,
            )
            assertTrue("Keeping WebView node itself must preserve titled Google-app direct search", latch.await(2, TimeUnit.SECONDS))
            assertEquals(1, posted.size)
            assertEquals("google_app", posted[0].engine)
            assertEquals("vape pen", posted[0].query)
        }
    }

    @Test
    fun `abandoned Dump A blur, Clear click, Discover placeholder, consent paused, and web_search off emit zero`() {
        Mockito.mockStatic(Log::class.java).use {
            val posted = CopyOnWriteArrayList<SearchEventDto>()
            var paused = false
            var webSearchOn = true
            val capture = buildCapture(
                posted = posted,
                webSearchEnabled = { webSearchOn },
                consentPaused = { paused },
            )

            // 1. Abandoned Dump A blur (unfocused EditText with unchanged text, no SRP) -> 0 uploads.
            val (dumpAFocused, focusedBox) = buildDumpARoot(query = "vape", focused = true)
            capture.onAccessibilityEvent(mockEvent(source = focusedBox), root = { dumpAFocused }, nowMs = 1_000L, foregroundPackage = googlePkg)
            val (dumpABlurred, blurredBox) = buildDumpARoot(query = "vape", focused = false)
            capture.onAccessibilityEvent(mockEvent(source = blurredBox), root = { dumpABlurred }, nowMs = 2_000L, foregroundPackage = googlePkg)
            assertEquals("Abandoned Dump A blur must emit 0", 0, posted.size)

            // 2. Clear button click cancels active draft -> 0 uploads.
            val clearBtn = mockNode(
                viewId = "$googlePkg:id/googleapp_search_box_clear_button",
                className = "android.widget.ImageButton",
                contentDescription = "Clear",
                clickable = true,
            )
            capture.onAccessibilityEvent(mockEvent(source = focusedBox), root = { dumpAFocused }, nowMs = 3_000L, foregroundPackage = googlePkg)
            capture.onViewClicked(mockEvent(eventType = AccessibilityEvent.TYPE_VIEW_CLICKED, source = clearBtn), nowMs = 3_500L, foregroundPackage = googlePkg)
            assertEquals(0, posted.size)

            // 3. Discover placeholder "Search" -> 0 uploads.
            val (discoverRoot, _) = buildDumpBRoot(query = "Search", webChildCount = 5)
            capture.onAccessibilityEvent(mockEvent(), root = { discoverRoot }, nowMs = 4_000L, foregroundPackage = googlePkg)
            assertEquals(0, posted.size)

            // 4. Consent paused -> 0 uploads.
            paused = true
            val (dumpBRoot, _) = buildDumpBRoot(query = "vape", webChildCount = 5)
            capture.onAccessibilityEvent(mockEvent(), root = { dumpBRoot }, nowMs = 5_000L, foregroundPackage = googlePkg)
            assertEquals(0, posted.size)

            // 5. web_search off -> 0 uploads.
            paused = false
            webSearchOn = false
            capture.onAccessibilityEvent(mockEvent(), root = { dumpBRoot }, nowMs = 6_000L, foregroundPackage = googlePkg)
            assertEquals(0, posted.size)
        }
    }

    @Test
    fun `non-Google monitored app containing a WebView keeps unchanged traversal while ignoring ordinary page content`() {
        Mockito.mockStatic(Log::class.java).use {
            val posted = CopyOnWriteArrayList<SearchEventDto>()
            val latch = CountDownLatch(1)
            val capture = buildCapture(posted, latch)
            val redditPkg = "com.reddit.frontpage"

            // 1. No-emission control: ordinary WebView page content inside a non-Google app emits 0.
            val articleBody = mockNode(
                pkg = redditPkg,
                className = "android.widget.TextView",
                text = "vape safety news headline inside article",
                focused = false,
                editable = false,
            )
            val articleWebView = mockNode(
                pkg = redditPkg,
                className = "android.webkit.WebView",
                children = listOf(articleBody),
            )
            val articleRoot = mockNode(pkg = redditPkg, children = listOf(articleWebView))
            capture.onAccessibilityEvent(
                event = mockEvent(pkg = redditPkg),
                root = { articleRoot },
                nowMs = 1_000L,
                foregroundPackage = redditPkg,
            )
            assertEquals("Ordinary WebView page content in non-Google app must emit 0", 0, posted.size)

            // 2. Non-Google app search box living inside a WebView is STILL traversed (pruning is Google-only).
            val searchField = mockNode(
                pkg = redditPkg,
                viewId = "$redditPkg:id/search_input",
                className = "android.widget.EditText",
                text = "vape",
                hintText = "Search",
                focused = true,
                editable = true,
            )
            val searchWebView = mockNode(
                pkg = redditPkg,
                className = "android.webkit.WebView",
                children = listOf(searchField),
            )
            val typingRoot = mockNode(pkg = redditPkg, children = listOf(searchWebView))
            capture.onAccessibilityEvent(
                event = mockEvent(pkg = redditPkg),
                root = { typingRoot },
                nowMs = 2_000L,
                foregroundPackage = redditPkg,
            )
            assertEquals("Focused WebView search draft must not emit yet", 0, posted.size)

            val resultsEcho = mockNode(
                pkg = redditPkg,
                viewId = "$redditPkg:id/search_view",
                className = "android.widget.TextView",
                text = "vape",
                focused = false,
                editable = false,
            )
            val resultsWebView = mockNode(
                pkg = redditPkg,
                className = "android.webkit.WebView",
                children = listOf(resultsEcho),
            )
            val resultsRoot = mockNode(pkg = redditPkg, children = listOf(resultsWebView))
            capture.onAccessibilityEvent(
                event = mockEvent(pkg = redditPkg, eventType = AccessibilityEvent.TYPE_WINDOW_STATE_CHANGED),
                root = { resultsRoot },
                nowMs = 3_000L,
                foregroundPackage = redditPkg,
            )
            assertTrue(
                "Non-Google app WebView search transition must remain unchanged",
                latch.await(2, TimeUnit.SECONDS),
            )
            assertEquals(1, posted.size)
            assertEquals("reddit", posted[0].engine)
            assertEquals("vape", posted[0].query)
        }
    }

    @Test
    fun `saturated tree plus duplicate and over-cap direct lookup matches stays bounded and recycles every handle`() {
        Mockito.mockStatic(Log::class.java).use {
            val posted = CopyOnWriteArrayList<SearchEventDto>()
            val latch = CountDownLatch(1)
            val capture = buildCapture(posted, latch)

            // Build a 170-node tree saturating MAX_APP_NODES = 160 before reaching any SRP node.
            val fillerNodes = List(170) { idx ->
                mockNode(className = "android.view.View", text = "filler $idx")
            }

            // First lookup ID (googleapp_search_box) returns 10 identical visible duplicates + 5 invisible handles
            // + 10 distinct non-search visible nodes -> adds at most 11 unique snapshots (leaving room within 16).
            val duplicateBoxes = List(10) {
                mockNode(
                    viewId = "$googlePkg:id/googleapp_search_box",
                    className = "android.widget.FrameLayout",
                    text = null,
                    visible = true,
                )
            }
            val invisibleHandles = List(5) {
                mockNode(
                    viewId = "$googlePkg:id/googleapp_search_box",
                    className = "android.widget.EditText",
                    text = "ignored",
                    visible = false,
                )
            }
            val distinctNoise = List(10) { idx ->
                mockNode(
                    viewId = "$googlePkg:id/googleapp_search_box",
                    className = "android.view.View",
                    text = "noise-$idx",
                    visible = true,
                )
            }

            // Second lookup ID (googleapp_srp_search_box_text) returns the real SRP query plus 20 over-cap nodes.
            val srpBoxText = mockNode(
                viewId = "$googlePkg:id/googleapp_srp_search_box_text",
                className = "android.widget.TextView",
                text = "vape",
                focused = false,
                editable = false,
            )
            val overCapNodes = List(20) { idx ->
                mockNode(
                    viewId = "$googlePkg:id/googleapp_srp_search_box_text",
                    className = "android.view.View",
                    text = "extra-$idx",
                    visible = true,
                )
            }

            val allReturnedHandles = duplicateBoxes + invisibleHandles + distinctNoise + listOf(srpBoxText) + overCapNodes
            val root = mockNode(
                children = fillerNodes,
                byViewId = mapOf(
                    "$googlePkg:id/googleapp_search_box" to (duplicateBoxes + invisibleHandles + distinctNoise),
                    "$googlePkg:id/googleapp_srp_search_box_text" to (listOf(srpBoxText) + overCapNodes),
                ),
            )

            capture.onAccessibilityEvent(
                event = mockEvent(eventType = AccessibilityEvent.TYPE_WINDOW_CONTENT_CHANGED),
                root = { root },
                nowMs = 8_000L,
                foregroundPackage = googlePkg,
            )
            assertTrue("Real SRP header must still be captured under saturated tree + duplicate noise", latch.await(2, TimeUnit.SECONDS))
            assertEquals(1, posted.size)
            assertEquals("google_app", posted[0].engine)
            assertEquals("vape", posted[0].query)

            // Every single returned handle — including duplicates, invisible nodes, and nodes past
            // MAX_GOOGLE_DIRECT_SNAPSHOTS (16) — must be recycled cleanly.
            for ((idx, handle) in allReturnedHandles.withIndex()) {
                Mockito.verify(handle, Mockito.atLeastOnce()).recycle()
                if (idx == allReturnedHandles.lastIndex) {
                    // The last over-cap node was skipped without reading its text/snapshot.
                    Mockito.verify(handle, Mockito.never()).text
                }
            }
        }
    }

    @Test
    fun `SearchCapture keeps MAX_APP_NODES at 160, prunes WebView DOM for GoogleApp only, and bounds direct lookups`() {
        val src = sourceFile("app/src/main/java/com/familyshield/agent/social/SearchCapture.kt")
        assertTrue("MAX_APP_NODES stays 160", src.contains("const val MAX_APP_NODES = 160"))
        assertTrue("MAX_GOOGLE_DIRECT_SNAPSHOTS bounds direct lookup snapshots", src.contains("const val MAX_GOOGLE_DIRECT_SNAPSHOTS = 16"))
        val collectFn = src.substringAfter("private fun collectAppSnapshots(").substringBefore("private fun appendGoogleAppDirectMatches(")
        assertTrue("collectAppSnapshots gates WebView pruning on pruneWebViewChildren", collectFn.contains("if (pruneWebViewChildren)") && collectFn.contains("android.webkit.WebView"))
        assertTrue(
            "onAppSearch supplements GoogleApp snapshots with direct findAccessibilityNodeInfosByViewId lookups",
            src.contains("appendGoogleAppDirectMatches(") && src.contains("findAccessibilityNodeInfosByViewId("),
        )
    }

    private fun sourceFile(relativePath: String): String =
        listOf(File(relativePath), File("../$relativePath")).first(File::isFile).readText()
}
