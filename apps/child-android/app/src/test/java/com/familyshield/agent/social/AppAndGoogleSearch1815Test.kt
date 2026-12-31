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
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import org.mockito.ArgumentMatchers.anyString
import org.mockito.Mockito

class AppAndGoogleSearch1815Test {

    private fun buildCapture(
        posted: CopyOnWriteArrayList<SearchEventDto>,
        latch: CountDownLatch = CountDownLatch(1),
        webSearchEnabled: () -> Boolean = { true },
        youtubeEnabled: () -> Boolean = { true },
        consentPaused: () -> Boolean = { false },
        pauseEpoch: () -> Long = { 0L },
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
        Mockito.`when`(consent.isPaused()).thenAnswer { consentPaused() }
        Mockito.`when`(consent.pauseEpoch()).thenAnswer { pauseEpoch() }
        Mockito.`when`(rules.socialMonitoringEnabled("web_search")).thenAnswer { webSearchEnabled() }
        Mockito.`when`(rules.socialMonitoringEnabled("youtube")).thenAnswer { youtubeEnabled() }
        kotlinx.coroutines.runBlocking {
            Mockito.`when`(settings.isSignAndUploadAllowed()).thenReturn(true)
            Mockito.`when`(settings.childId()).thenReturn("child-1")
            Mockito.`when`(settings.deviceId()).thenReturn("device-1")
        }
        return SearchCapture(api, settings, rules, consent, Dispatchers.Unconfined)
    }

    private fun mockNode(
        pkg: String,
        viewId: String? = null,
        className: String = "android.widget.TextView",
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
        pkg: String,
        eventType: Int = AccessibilityEvent.TYPE_WINDOW_CONTENT_CHANGED,
        source: AccessibilityNodeInfo? = null,
    ): AccessibilityEvent = Mockito.mock(AccessibilityEvent::class.java).apply {
        Mockito.`when`(packageName).thenReturn(pkg)
        Mockito.`when`(this.eventType).thenReturn(eventType)
        Mockito.`when`(this.source).thenReturn(source)
    }

    @Test
    fun `google app direct results screen captures committed query as google_app`() {
        Mockito.mockStatic(Log::class.java).use {
            val posted = CopyOnWriteArrayList<SearchEventDto>()
            val latch = CountDownLatch(1)
            val capture = buildCapture(posted, latch)
            val pkg = AppSearchPolicy.GOOGLE_APP_PACKAGE
            val pill = mockNode(
                pkg = pkg,
                viewId = "$pkg:id/googleapp_search_box",
                className = "android.widget.TextView",
                text = "vape",
                focused = false,
            )
            val webView = mockNode(
                pkg = pkg,
                className = "android.webkit.WebView",
                text = "vape - Google Search",
            )
            val root = mockNode(pkg = pkg, className = "android.widget.FrameLayout", children = listOf(pill, webView))

            capture.onAccessibilityEvent(mockEvent(pkg), { root }, nowMs = 10_000L, foregroundPackage = pkg)

            assertTrue("expected Google app direct results capture", latch.await(2, TimeUnit.SECONDS))
            assertEquals(1, posted.size)
            assertEquals("google_app", posted[0].engine)
            assertEquals("vape", posted[0].query)
        }
    }

    /** Wraps [leaf] in [levels] plain FrameLayouts so it sits at depth [levels] below the root. */
    private fun nestedAt(pkg: String, levels: Int, vararg leaves: AccessibilityNodeInfo): AccessibilityNodeInfo {
        var node = mockNode(pkg = pkg, className = "android.widget.FrameLayout", children = leaves.toList())
        repeat(levels - 1) {
            node = mockNode(pkg = pkg, className = "android.widget.FrameLayout", children = listOf(node))
        }
        return node
    }

    @Test
    fun `google app 2026 results page at Redmi depth captures typed search through the native results bar`() {
        // Mirrors the Redmi dumps on osra-security#78 (7677967955): the focused input box sits at depth 17,
        // the results-page query bar at depth 19 and an untitled WebView at depth 22. MAX_APP_DEPTH = 18 cut
        // the results page off and the search was dropped silently (M1: depth back to 18 fails this test).
        Mockito.mockStatic(Log::class.java).use {
            val posted = CopyOnWriteArrayList<SearchEventDto>()
            val latch = CountDownLatch(1)
            val capture = buildCapture(posted, latch)
            val pkg = AppSearchPolicy.GOOGLE_APP_PACKAGE

            val inputBox = mockNode(
                pkg = pkg,
                viewId = "$pkg:id/googleapp_search_box",
                className = "android.widget.EditText",
                text = "zzqx test",
                focused = true,
                editable = true,
            )
            capture.onAccessibilityEvent(
                mockEvent(pkg, source = inputBox),
                { nestedAt(pkg, 17, inputBox) },
                nowMs = 1_000L,
                foregroundPackage = pkg,
            )
            assertEquals("typing alone never posts", 0, posted.size)

            val srpText = mockNode(
                pkg = pkg,
                viewId = "$pkg:id/googleapp_srp_search_box_text",
                className = "android.widget.TextView",
                text = "zzqx test",
            )
            val untitledWebView = mockNode(pkg = pkg, className = "android.webkit.WebView")
            val resultsRoot = mockNode(
                pkg = pkg,
                className = "android.widget.FrameLayout",
                children = listOf(
                    nestedAt(pkg, 18, srpText),
                    nestedAt(pkg, 21, untitledWebView),
                ),
            )
            capture.onAccessibilityEvent(
                mockEvent(pkg, eventType = AccessibilityEvent.TYPE_WINDOW_STATE_CHANGED),
                { resultsRoot },
                nowMs = 2_500L,
                foregroundPackage = pkg,
            )
            assertTrue("expected the Google app results page to commit the search", latch.await(2, TimeUnit.SECONDS))
            assertEquals(1, posted.size)
            assertEquals("google_app", posted[0].engine)
            assertEquals("zzqx test", posted[0].query)
        }
    }

    @Test
    fun `google app results page reached without a draft captures from the native results bar, untitled WebView`() {
        // Widget / Discover path: no typed draft was seen. The WebView carries no title, so only the
        // results-page bar identifies the search (M2: dropping the googleapp_srp_search_box_text rule fails this).
        Mockito.mockStatic(Log::class.java).use {
            val posted = CopyOnWriteArrayList<SearchEventDto>()
            val latch = CountDownLatch(1)
            val capture = buildCapture(posted, latch)
            val pkg = AppSearchPolicy.GOOGLE_APP_PACKAGE
            val srpText = mockNode(
                pkg = pkg,
                viewId = "$pkg:id/googleapp_srp_search_box_text",
                className = "android.widget.TextView",
                text = "zzqx widget",
            )
            val untitledWebView = mockNode(pkg = pkg, className = "android.webkit.WebView")
            capture.onAccessibilityEvent(
                mockEvent(pkg, eventType = AccessibilityEvent.TYPE_WINDOW_STATE_CHANGED),
                { mockNode(pkg = pkg, className = "android.widget.FrameLayout", children = listOf(srpText, untitledWebView)) },
                nowMs = 5_000L,
                foregroundPackage = pkg,
            )
            assertTrue(latch.await(2, TimeUnit.SECONDS))
            assertEquals(1, posted.size)
            assertEquals("google_app", posted[0].engine)
            assertEquals("zzqx widget", posted[0].query)
        }
    }

    private fun srpScreen(pkg: String, query: String): AccessibilityNodeInfo = mockNode(
        pkg = pkg,
        className = "android.widget.FrameLayout",
        children = listOf(
            mockNode(
                pkg = pkg,
                viewId = "$pkg:id/googleapp_srp_search_box_text",
                className = "android.widget.TextView",
                text = query,
            ),
            mockNode(pkg = pkg, className = "android.webkit.WebView"),
        ),
    )

    private fun editingOverResults(pkg: String, typed: String, previous: String): Pair<AccessibilityNodeInfo, AccessibilityNodeInfo> {
        val box = mockNode(
            pkg = pkg,
            viewId = "$pkg:id/googleapp_search_box",
            className = "android.widget.EditText",
            text = typed,
            focused = true,
            editable = true,
        )
        val previousBar = mockNode(
            pkg = pkg,
            viewId = "$pkg:id/googleapp_srp_search_box_text",
            className = "android.widget.TextView",
            text = previous,
        )
        return box to mockNode(pkg = pkg, className = "android.widget.FrameLayout", children = listOf(previousBar, box))
    }

    @Test
    fun `google app abandoned edit over an earlier results page never re-emits the earlier query`() {
        // #1866 review (Codex 7678352394), M3: the earlier results bar is still on screen while a different
        // query is edited; the edit is abandoned and the same bar returns. Expected: no new event.
        Mockito.mockStatic(Log::class.java).use {
            val posted = CopyOnWriteArrayList<SearchEventDto>()
            val first = CountDownLatch(1)
            val capture = buildCapture(posted, first)
            val pkg = AppSearchPolicy.GOOGLE_APP_PACKAGE
            val stateChange = AccessibilityEvent.TYPE_WINDOW_STATE_CHANGED

            capture.onAccessibilityEvent(mockEvent(pkg, eventType = stateChange), { srpScreen(pkg, "zzqx old") }, nowMs = 1_000L, foregroundPackage = pkg)
            assertTrue(first.await(2, TimeUnit.SECONDS))
            assertEquals(1, posted.size)

            // Past the 60 s dedupe window, so only the new guard can keep this silent.
            val (box, editing) = editingOverResults(pkg, typed = "zzqx new", previous = "zzqx old")
            capture.onAccessibilityEvent(mockEvent(pkg, source = box), { editing }, nowMs = 70_000L, foregroundPackage = pkg)
            capture.onAccessibilityEvent(mockEvent(pkg, eventType = stateChange), { srpScreen(pkg, "zzqx old") }, nowMs = 71_000L, foregroundPackage = pkg)
            assertEquals("unchanged results bar after an abandoned edit must not emit", 1, posted.size)

            // Same for an edit that leaves the text as it was and closes (stale exact echo).
            val (sameBox, sameEditing) = editingOverResults(pkg, typed = "zzqx old", previous = "zzqx old")
            capture.onAccessibilityEvent(mockEvent(pkg, source = sameBox), { sameEditing }, nowMs = 140_000L, foregroundPackage = pkg)
            capture.onAccessibilityEvent(mockEvent(pkg, eventType = stateChange), { srpScreen(pkg, "zzqx old") }, nowMs = 141_000L, foregroundPackage = pkg)
            assertEquals("re-showing the same results without a submit must not emit", 1, posted.size)
        }
    }

    private fun awaitPosted(posted: CopyOnWriteArrayList<SearchEventDto>, count: Int) {
        val deadline = System.currentTimeMillis() + 2_000L
        while (posted.size < count && System.currentTimeMillis() < deadline) Thread.sleep(10)
        assertEquals(count, posted.size)
    }

    @Test
    fun `google app unchanged results page stays silent on later redraws while a new results page still emits`() {
        // #1866 re-review (Codex 7678644102), M6: after an abandoned edit the first return is silent, and a later
        // content redraw of the same unchanged page, past the 60 s dedupe window, must stay silent too (removing
        // the results-page memory in AppSearchTracker fails this). Controls: a genuine new results page reached
        // directly still emits once, and its own later redraws stay silent.
        Mockito.mockStatic(Log::class.java).use {
            val posted = CopyOnWriteArrayList<SearchEventDto>()
            val capture = buildCapture(posted, CountDownLatch(2))
            val pkg = AppSearchPolicy.GOOGLE_APP_PACKAGE
            val stateChange = AccessibilityEvent.TYPE_WINDOW_STATE_CHANGED

            capture.onAccessibilityEvent(mockEvent(pkg, eventType = stateChange), { srpScreen(pkg, "zzqx old") }, nowMs = 1_000L, foregroundPackage = pkg)
            awaitPosted(posted, 1)

            val (box, editing) = editingOverResults(pkg, typed = "zzqx new", previous = "zzqx old")
            capture.onAccessibilityEvent(mockEvent(pkg, source = box), { editing }, nowMs = 70_000L, foregroundPackage = pkg)
            capture.onAccessibilityEvent(mockEvent(pkg, eventType = stateChange), { srpScreen(pkg, "zzqx old") }, nowMs = 71_000L, foregroundPackage = pkg)
            capture.onAccessibilityEvent(mockEvent(pkg), { srpScreen(pkg, "zzqx old") }, nowMs = 73_000L, foregroundPackage = pkg)
            capture.onAccessibilityEvent(mockEvent(pkg), { srpScreen(pkg, "zzqx old") }, nowMs = 140_000L, foregroundPackage = pkg)
            Thread.sleep(50)
            assertEquals("redraws of the unchanged page after an abandoned edit must not emit", 1, posted.size)

            // Control: a genuine new results page reached directly (widget / Discover) emits once.
            capture.onAccessibilityEvent(mockEvent(pkg, eventType = stateChange), { srpScreen(pkg, "zzqx cold") }, nowMs = 150_000L, foregroundPackage = pkg)
            awaitPosted(posted, 2)
            assertEquals("zzqx cold", posted[1].query)
            assertEquals("google_app", posted[1].engine)

            // Its own redraw after the 60 s dedupe window is the same page, not a new search.
            capture.onAccessibilityEvent(mockEvent(pkg), { srpScreen(pkg, "zzqx cold") }, nowMs = 220_000L, foregroundPackage = pkg)
            Thread.sleep(50)
            assertEquals("a redraw of a reported results page must not emit again", 2, posted.size)
        }
    }

    @Test
    fun `consent pause and web_search off drop every remembered search text`() {
        // #1866 (Ahmed 7679133992), M7: pause and switch-off must empty the dedupe keys and the Google results-page
        // memory, not just the draft. Proof: the same page right after resume, inside the 60 s dedupe window and
        // the 30 min page memory, emits again (it could not if either still held the text). Using clearDraft()
        // on either path fails this.
        Mockito.mockStatic(Log::class.java).use {
            val posted = CopyOnWriteArrayList<SearchEventDto>()
            var paused = false
            var webSearch = true
            val capture = buildCapture(posted, CountDownLatch(3), webSearchEnabled = { webSearch }, consentPaused = { paused })
            val pkg = AppSearchPolicy.GOOGLE_APP_PACKAGE
            val stateChange = AccessibilityEvent.TYPE_WINDOW_STATE_CHANGED

            capture.onAccessibilityEvent(mockEvent(pkg, eventType = stateChange), { srpScreen(pkg, "zzqx held") }, nowMs = 1_000L, foregroundPackage = pkg)
            awaitPosted(posted, 1)
            capture.onAccessibilityEvent(mockEvent(pkg), { srpScreen(pkg, "zzqx held") }, nowMs = 3_000L, foregroundPackage = pkg)
            Thread.sleep(50)
            assertEquals("control: the remembered page stays silent while monitoring is on", 1, posted.size)

            paused = true
            capture.onAccessibilityEvent(mockEvent(pkg), { srpScreen(pkg, "zzqx held") }, nowMs = 5_000L, foregroundPackage = pkg)
            paused = false
            capture.onAccessibilityEvent(mockEvent(pkg, eventType = stateChange), { srpScreen(pkg, "zzqx held") }, nowMs = 7_000L, foregroundPackage = pkg)
            awaitPosted(posted, 2)

            webSearch = false
            capture.onAccessibilityEvent(mockEvent(pkg), { srpScreen(pkg, "zzqx held") }, nowMs = 9_000L, foregroundPackage = pkg)
            webSearch = true
            capture.onAccessibilityEvent(mockEvent(pkg, eventType = stateChange), { srpScreen(pkg, "zzqx held") }, nowMs = 11_000L, foregroundPackage = pkg)
            awaitPosted(posted, 3)
            assertTrue(posted.all { it.query == "zzqx held" })
        }
    }

    @Test
    fun `a pause that lands mid-scan drops the result and leaves no search text behind`() {
        // #1866 (Codex osra-security#157 7679225027), M8: consent is withdrawn on another thread after the scan
        // passed its early pause check. The scan must not post, and must not leave the query in the tracker:
        // after resume the same page emits again inside the 60 s dedupe window. Removing the post-scan
        // dropIfMonitoringStopped() call fails the resume assertion (the send-side check alone still blocks the post).
        Mockito.mockStatic(Log::class.java).use {
            val posted = CopyOnWriteArrayList<SearchEventDto>()
            var paused = false
            val capture = buildCapture(posted, CountDownLatch(1), consentPaused = { paused })
            val pkg = AppSearchPolicy.GOOGLE_APP_PACKAGE
            val stateChange = AccessibilityEvent.TYPE_WINDOW_STATE_CHANGED

            capture.onAccessibilityEvent(
                mockEvent(pkg, eventType = stateChange),
                { paused = true; srpScreen(pkg, "zzqx midscan") },
                nowMs = 1_000L,
                foregroundPackage = pkg,
            )
            Thread.sleep(50)
            assertEquals("a scan that crossed a pause must not post", 0, posted.size)

            paused = false
            capture.onAccessibilityEvent(mockEvent(pkg, eventType = stateChange), { srpScreen(pkg, "zzqx midscan") }, nowMs = 3_000L, foregroundPackage = pkg)
            awaitPosted(posted, 1)
            assertEquals("zzqx midscan", posted[0].query)
        }
    }

    @Test
    fun `a withdrawal and re-grant inside one scan drops the result and leaves no search text`() {
        // #1866 (Codex osra-security#157 7679304331), M9: consent is withdrawn and granted again while the scan
        // runs, so the final pause flag is false but the pause epoch moved. The scan must not post or keep the
        // query: the same page emits on the next event inside the 60 s dedupe window. Dropping the epoch
        // comparison from dropIfMonitoringStopped() fails the resume assertion; dropping it from send() as well
        // also fails the first.
        Mockito.mockStatic(Log::class.java).use {
            val posted = CopyOnWriteArrayList<SearchEventDto>()
            var epoch = 4L
            val capture = buildCapture(posted, CountDownLatch(1), pauseEpoch = { epoch })
            val pkg = AppSearchPolicy.GOOGLE_APP_PACKAGE
            val stateChange = AccessibilityEvent.TYPE_WINDOW_STATE_CHANGED

            capture.onAccessibilityEvent(
                mockEvent(pkg, eventType = stateChange),
                { epoch += 1; srpScreen(pkg, "zzqx epoch") },
                nowMs = 1_000L,
                foregroundPackage = pkg,
            )
            Thread.sleep(50)
            assertEquals("a scan that crossed a withdrawal must not post", 0, posted.size)

            capture.onAccessibilityEvent(mockEvent(pkg, eventType = stateChange), { srpScreen(pkg, "zzqx epoch") }, nowMs = 3_000L, foregroundPackage = pkg)
            awaitPosted(posted, 1)
            assertEquals("zzqx epoch", posted[0].query)
        }
    }

    @Test
    fun `each search switch drops only its own remembered texts, and pause drops all`() {
        // #1866 folded onto #1863: web_search off forgets web texts (and the Google results memory) but keeps
        // generic in-app texts, in_app_search off forgets only generic in-app texts, and pause forgets everything.
        // Dropping a clear makes the matching accept() return false (the text was still remembered).
        val tracker = AppSearchTracker()
        val inApp = "${AppSearchPolicy.IN_APP_ENGINE}:com.example.app"
        assertTrue(tracker.accept("google", "zzqx web", 1_000L))
        assertTrue(tracker.accept(inApp, "zzqx inapp", 1_000L))

        tracker.clearWebSearchDraft()
        assertTrue("web text forgotten", tracker.accept("google", "zzqx web", 2_000L))
        assertFalse("in-app text kept", tracker.accept(inApp, "zzqx inapp", 2_000L))

        tracker.clearGenericInAppDraft()
        assertTrue("in-app text forgotten", tracker.accept(inApp, "zzqx inapp", 3_000L))
        assertFalse("web text kept", tracker.accept("google", "zzqx web", 3_000L))

        tracker.clearAll()
        assertTrue(tracker.accept("google", "zzqx web", 4_000L))
        assertTrue(tracker.accept(inApp, "zzqx inapp", 4_000L))
    }

    @Test
    fun `every AppSearchTracker entry point is serialized against the consent listener reset`() {
        // #1866 (Codex 7679225027): clearAll() runs on the thread that withdrew consent while the accessibility
        // thread may be inside onScreenObserved, so each public call holds the tracker's monitor.
        val names = setOf(
            "consumeDeduped", "hasDraft", "hasDraftFor", "activeDraftQueryFor", "activeDraftViewIdFor",
            "activeDraftEngineFor", "clearDraft", "clearAll", "clearWebSearchDraft", "clearGenericInAppDraft",
            "onPackageChanged", "onClickSignal", "onScreenObserved", "accept",
        )
        val methods = AppSearchTracker::class.java.declaredMethods.filter { it.name in names }
        assertEquals(names, methods.map { it.name }.toSet())
        methods.forEach {
            assertTrue("${it.name} must be @Synchronized", java.lang.reflect.Modifier.isSynchronized(it.modifiers))
        }
    }

    @Test
    fun `google app edit over an earlier results page captures when the results bar changes to the submitted query`() {
        Mockito.mockStatic(Log::class.java).use {
            val posted = CopyOnWriteArrayList<SearchEventDto>()
            val latch = CountDownLatch(2)
            val capture = buildCapture(posted, latch)
            val pkg = AppSearchPolicy.GOOGLE_APP_PACKAGE
            val stateChange = AccessibilityEvent.TYPE_WINDOW_STATE_CHANGED

            capture.onAccessibilityEvent(mockEvent(pkg, eventType = stateChange), { srpScreen(pkg, "zzqx old") }, nowMs = 1_000L, foregroundPackage = pkg)
            val (box, editing) = editingOverResults(pkg, typed = "zzqx new", previous = "zzqx old")
            capture.onAccessibilityEvent(mockEvent(pkg, source = box), { editing }, nowMs = 70_000L, foregroundPackage = pkg)
            capture.onAccessibilityEvent(mockEvent(pkg, eventType = stateChange), { srpScreen(pkg, "zzqx new") }, nowMs = 71_000L, foregroundPackage = pkg)

            assertTrue(latch.await(2, TimeUnit.SECONDS))
            assertEquals(2, posted.size)
            assertEquals("zzqx new", posted[1].query)
            assertEquals("google_app", posted[1].engine)
        }
    }

    @Test
    fun `google app search confirmed but deduplicated is reported as dedupe, not as a missed confirmation`() {
        // #1866 review: after Chrome already uploaded the query, the Google app confirmation is dropped by the
        // shared 60 s dedupe. The tracker must say so, so SearchCapture logs `dedupe` and not `not_confirmed` (M4).
        val pkg = AppSearchPolicy.GOOGLE_APP_PACKAGE
        val tracker = AppSearchTracker()
        assertTrue(tracker.accept("google", "zzqx", 500L))

        val typing = AppSearchPolicy.observeScreen(
            target = AppSearchPolicy.Target.GoogleApp,
            nodes = listOf(
                AppSearchPolicy.NodeSnapshot(
                    viewId = "$pkg:id/googleapp_search_box",
                    className = "android.widget.EditText",
                    text = "zzqx",
                    isEditable = true,
                    isFocused = true,
                ),
            ),
            activeDraftViewId = null,
        )
        assertNull(tracker.onScreenObserved(pkg, AppSearchPolicy.Target.GoogleApp, typing, isWindowStateChanged = false, nowMs = 1_000L))
        assertFalse(tracker.consumeDeduped())

        val results = AppSearchPolicy.observeScreen(
            target = AppSearchPolicy.Target.GoogleApp,
            nodes = listOf(
                AppSearchPolicy.NodeSnapshot(
                    viewId = "$pkg:id/googleapp_srp_search_box_text",
                    className = "android.widget.TextView",
                    text = "zzqx",
                ),
                AppSearchPolicy.NodeSnapshot(className = "android.webkit.WebView"),
            ),
            activeDraftViewId = tracker.activeDraftViewIdFor(pkg),
        )
        assertNull(tracker.onScreenObserved(pkg, AppSearchPolicy.Target.GoogleApp, results, isWindowStateChanged = true, nowMs = 2_000L))
        assertTrue("confirmed-but-deduplicated must be reported", tracker.consumeDeduped())
        assertFalse("the flag is read once", tracker.consumeDeduped())
        assertFalse(tracker.hasDraftFor(pkg))
    }

    @Test
    fun `google app results bar rule ignores placeholders, editable boxes and other ids`() {
        val pkg = AppSearchPolicy.GOOGLE_APP_PACKAGE
        fun direct(vararg nodes: AppSearchPolicy.NodeSnapshot) = AppSearchPolicy.googleAppDirectSearch(nodes.toList())
        assertEquals(
            "zzqx",
            direct(AppSearchPolicy.NodeSnapshot(viewId = "$pkg:id/googleapp_srp_search_box_text", className = "android.widget.TextView", text = "zzqx")),
        )
        // Placeholder text on an empty bar.
        assertNull(direct(AppSearchPolicy.NodeSnapshot(viewId = "$pkg:id/googleapp_srp_search_box_text", className = "android.widget.TextView", text = "Search")))
        // An editable box is the input screen, never a results page.
        assertNull(
            direct(
                AppSearchPolicy.NodeSnapshot(
                    viewId = "$pkg:id/googleapp_srp_search_box_text",
                    className = "android.widget.EditText",
                    text = "zzqx",
                    isEditable = true,
                ),
            ),
        )
        // The Discover pill and suggestion rows are not the results bar.
        assertNull(direct(AppSearchPolicy.NodeSnapshot(viewId = "$pkg:id/googleapp_search_box", className = "android.widget.TextView", text = "zzqx")))
        assertNull(direct(AppSearchPolicy.NodeSnapshot(viewId = "android:id/text1", className = "android.widget.TextView", text = "zzqx")))
        // Hidden nodes never count.
        assertNull(
            direct(
                AppSearchPolicy.NodeSnapshot(
                    viewId = "$pkg:id/googleapp_srp_search_box_text",
                    className = "android.widget.TextView",
                    text = "zzqx",
                    isVisibleToUser = false,
                ),
            ),
        )
    }

    @Test
    fun `google app discover homepage without loaded results WebView stays silent`() {
        Mockito.mockStatic(Log::class.java).use {
            val posted = CopyOnWriteArrayList<SearchEventDto>()
            val capture = buildCapture(posted)
            val pkg = AppSearchPolicy.GOOGLE_APP_PACKAGE
            val pill = mockNode(
                pkg = pkg,
                viewId = "$pkg:id/googleapp_search_box",
                className = "android.widget.TextView",
                text = "Search",
                focused = false,
            )
            val headline = mockNode(
                pkg = pkg,
                className = "android.widget.TextView",
                text = "Breaking news headline",
            )
            val root = mockNode(pkg = pkg, className = "android.widget.FrameLayout", children = listOf(pill, headline))

            capture.onAccessibilityEvent(mockEvent(pkg), { root }, nowMs = 10_000L, foregroundPackage = pkg)
            assertEquals(0, posted.size)
        }
    }

    @Test
    fun `google app draft submitted then handed off to Chrome Custom Tab within 60s dedupes to one search`() {
        Mockito.mockStatic(Log::class.java).use {
            val posted = CopyOnWriteArrayList<SearchEventDto>()
            val latch = CountDownLatch(1)
            val capture = buildCapture(posted, latch)
            val googlePkg = AppSearchPolicy.GOOGLE_APP_PACKAGE
            val chromePkg = "com.android.chrome"

            // Step 0: home-screen launcher is excluded (widget tap transitions to Google app SearchActivity).
            assertEquals(AppSearchPolicy.Target.Excluded, AppSearchPolicy.classifyPackage("com.sec.android.app.launcher"))

            // Step 1: typing in Google app search box (draft only -> 0 posted).
            val focusedBox = mockNode(
                pkg = googlePkg,
                viewId = "$googlePkg:id/search_box",
                className = "android.widget.EditText",
                text = "vape pen",
                hintText = "Search",
                focused = true,
                editable = true,
            )
            capture.onAccessibilityEvent(
                mockEvent(googlePkg, source = focusedBox),
                { mockNode(googlePkg, children = listOf(focusedBox)) },
                nowMs = 1_000L,
                foregroundPackage = googlePkg,
            )
            assertEquals(0, posted.size)

            // Step 2: submit in Google app -> results WebView -> emits google_app once.
            val resultsPill = mockNode(
                pkg = googlePkg,
                viewId = "$googlePkg:id/googleapp_search_box",
                className = "android.widget.TextView",
                text = "vape pen",
                focused = false,
            )
            val webView = mockNode(
                pkg = googlePkg,
                className = "android.webkit.WebView",
                text = "vape pen - Google Search",
            )
            capture.onAccessibilityEvent(
                mockEvent(googlePkg, eventType = AccessibilityEvent.TYPE_WINDOW_STATE_CHANGED),
                { mockNode(googlePkg, children = listOf(resultsPill, webView)) },
                nowMs = 2_000L,
                foregroundPackage = googlePkg,
            )
            assertTrue(latch.await(2, TimeUnit.SECONDS))
            assertEquals(1, posted.size)
            assertEquals("google_app", posted[0].engine)
            assertEquals("vape pen", posted[0].query)

            // Step 3: handoff to Chrome Custom Tab 3 seconds later with same query -> deduped across google surfaces!
            val urlBar = mockNode(
                pkg = chromePkg,
                viewId = "$chromePkg:id/url_bar",
                className = "android.widget.EditText",
                text = "https://www.google.com/search?q=vape+pen",
                focused = false,
            )
            val chromeRoot = mockNode(
                pkg = chromePkg,
                byViewId = mapOf("$chromePkg:id/url_bar" to listOf(urlBar)),
            )
            capture.onAccessibilityEvent(
                mockEvent(chromePkg, eventType = AccessibilityEvent.TYPE_WINDOW_STATE_CHANGED),
                { chromeRoot },
                nowMs = 5_000L,
                foregroundPackage = chromePkg,
            )
            assertEquals("Chrome handoff within 60s must dedupe against Google app", 1, posted.size)

            // Step 4: after 61 seconds, a fresh Google app search for the same query is accepted again.
            capture.onAccessibilityEvent(
                mockEvent(googlePkg, eventType = AccessibilityEvent.TYPE_WINDOW_STATE_CHANGED),
                { mockNode(googlePkg, children = listOf(resultsPill, webView)) },
                nowMs = 66_000L,
                foregroundPackage = googlePkg,
            )
            assertEquals(2, posted.size)
            assertEquals("google_app", posted[1].engine)
        }
    }

    @Test
    fun `google images host URL and elided Custom Tab parse as google search while homepage stays null`() {
        val parsedHost = SearchQueryPolicy.searchResultsQuery("https://images.google.com/search?q=vape+pen&udm=2")
        assertNotNull("images.google.com/search?q=... should parse as google", parsedHost)
        assertEquals("google", parsedHost!!.engine)
        assertEquals("vape pen", parsedHost.query)

        val parsedTbm = SearchQueryPolicy.searchResultsQuery("https://www.google.com/search?q=vape+pen&tbm=isch")
        assertNotNull(parsedTbm)
        assertEquals("google", parsedTbm!!.engine)
        assertEquals("vape pen", parsedTbm.query)

        assertNull("images.google.com homepage must not parse as a search", SearchQueryPolicy.searchResultsQuery("https://images.google.com/"))

        val elidedEn = SearchQueryPolicy.hostOnlyBrowserSearch(
            packageId = "com.android.chrome",
            viewId = "com.android.chrome:id/url_bar",
            addressBarText = "images.google.com",
            signals = SearchQueryPolicy.BrowserPageSignals(pageTitles = listOf("vape pen - Google Images")),
        )
        assertNotNull(elidedEn)
        assertEquals("google", elidedEn!!.engine)
        assertEquals("vape pen", elidedEn.query)

        val elidedAr = SearchQueryPolicy.hostOnlyBrowserSearch(
            packageId = "com.android.chrome",
            viewId = "com.android.chrome:id/url_bar",
            addressBarText = "images.google.ae",
            signals = SearchQueryPolicy.BrowserPageSignals(pageTitles = listOf("فيب - صور Google")),
        )
        assertNotNull(elidedAr)
        assertEquals("google", elidedAr!!.engine)
        assertEquals("فيب", elidedAr.query)

        assertNull(
            "bare Google Images title must stay silent",
            SearchQueryPolicy.resultsTitleSearch("Google Images", expectedEngine = "google"),
        )
    }

    @Test
    fun `instagram committed search captures as instagram`() {
        Mockito.mockStatic(Log::class.java).use {
            val posted = CopyOnWriteArrayList<SearchEventDto>()
            val latch = CountDownLatch(1)
            val capture = buildCapture(posted, latch)
            val pkg = "com.instagram.android"

            val focusedField = mockNode(
                pkg = pkg,
                viewId = "$pkg:id/action_bar_search_edit_text",
                className = "android.widget.EditText",
                text = "smoking",
                hintText = "Search",
                focused = true,
                editable = true,
            )
            val typingRoot = mockNode(pkg = pkg, className = "android.widget.FrameLayout", children = listOf(focusedField))
            capture.onAccessibilityEvent(mockEvent(pkg, source = focusedField), { typingRoot }, nowMs = 1_000L, foregroundPackage = pkg)
            assertEquals(0, posted.size)

            val unfocusedBar = mockNode(
                pkg = pkg,
                viewId = "$pkg:id/action_bar_search_edit_text",
                className = "android.widget.TextView",
                text = "smoking",
                hintText = "Search",
                focused = false,
                editable = false,
            )
            val tabs = mockNode(pkg = pkg, className = "com.google.android.material.tabs.TabLayout")
            val resultsRoot = mockNode(pkg = pkg, className = "android.widget.FrameLayout", children = listOf(unfocusedBar, tabs))
            capture.onAccessibilityEvent(
                mockEvent(pkg, eventType = AccessibilityEvent.TYPE_WINDOW_STATE_CHANGED),
                { resultsRoot },
                nowMs = 2_000L,
                foregroundPackage = pkg,
            )

            assertTrue("expected Instagram search capture", latch.await(2, TimeUnit.SECONDS))
            assertEquals(1, posted.size)
            assertEquals("instagram", posted[0].engine)
            assertEquals("smoking", posted[0].query)
        }
    }

    @Test
    fun `all 14 MonitoredApps keys are explicitly classified and roblox plus facebook_lite fail closed`() {
        val samplePackagesByKey = mapOf(
            "youtube" to "com.google.android.youtube",
            "whatsapp" to "com.whatsapp",
            "instagram" to "com.instagram.android",
            "tiktok" to "com.zhiliaoapp.musically",
            "snapchat" to "com.snapchat.android",
            "twitter" to "com.twitter.android",
            "discord" to "com.discord",
            "line" to "jp.naver.line.android",
            "telegram" to "org.telegram.messenger",
            "reddit" to "com.reddit.frontpage",
            "messenger" to "com.facebook.orca",
            "facebook" to "com.facebook.katana",
            "roblox" to "com.roblox.client",
            "facebook_lite" to "com.facebook.lite",
        )
        assertEquals(MonitoredApps.APP_KEYS, samplePackagesByKey.keys)

        assertEquals(AppSearchPolicy.Target.YoutubeApp, AppSearchPolicy.classifyPackage("com.google.android.youtube"))
        assertEquals(AppSearchPolicy.Target.Unsupported("roblox"), AppSearchPolicy.classifyPackage("com.roblox.client"))
        assertEquals(AppSearchPolicy.Target.Unsupported("facebook_lite"), AppSearchPolicy.classifyPackage("com.facebook.lite"))

        val supportedNonYoutube = samplePackagesByKey.filterKeys { it !in setOf("youtube", "roblox", "facebook_lite") }
        assertEquals(11, supportedNonYoutube.size)

        Mockito.mockStatic(Log::class.java).use {
            // Unsupported apps (Roblox, Facebook Lite) never emit even with a search-looking EditText.
            for (unsupportedPkg in listOf("com.roblox.client", "com.facebook.lite")) {
                val posted = CopyOnWriteArrayList<SearchEventDto>()
                val capture = buildCapture(posted)
                val field = mockNode(
                    pkg = unsupportedPkg,
                    viewId = "$unsupportedPkg:id/search_input",
                    className = "android.widget.EditText",
                    text = "free robux",
                    hintText = "Search",
                    focused = true,
                    editable = true,
                )
                capture.onAccessibilityEvent(mockEvent(unsupportedPkg, source = field), { mockNode(unsupportedPkg, children = listOf(field)) }, nowMs = 1_000L, foregroundPackage = unsupportedPkg)
                val submitBtn = mockNode(pkg = unsupportedPkg, viewId = "$unsupportedPkg:id/search_go_btn", contentDescription = "Search", clickable = true)
                capture.onAccessibilityEvent(mockEvent(unsupportedPkg, eventType = AccessibilityEvent.TYPE_VIEW_CLICKED, source = submitBtn), { null }, nowMs = 1_500L, foregroundPackage = unsupportedPkg)
                val resultsBar = mockNode(pkg = unsupportedPkg, viewId = "$unsupportedPkg:id/search_input", className = "android.widget.TextView", text = "free robux", focused = false)
                capture.onAccessibilityEvent(mockEvent(unsupportedPkg, eventType = AccessibilityEvent.TYPE_WINDOW_STATE_CHANGED), { mockNode(unsupportedPkg, children = listOf(resultsBar)) }, nowMs = 2_000L, foregroundPackage = unsupportedPkg)
                assertEquals("$unsupportedPkg must fail closed as unsupported", 0, posted.size)
            }

            // All 11 non-YouTube supported monitored apps capture committed searches under their exact engine key.
            for ((expectedKey, pkg) in supportedNonYoutube) {
                val target = AppSearchPolicy.classifyPackage(pkg)
                assertTrue("$pkg should classify as MonitoredApp", target is AppSearchPolicy.Target.MonitoredApp)
                assertEquals(expectedKey, (target as AppSearchPolicy.Target.MonitoredApp).config.engine)

                val posted = CopyOnWriteArrayList<SearchEventDto>()
                val latch = CountDownLatch(1)
                val capture = buildCapture(posted, latch)

                val searchField = mockNode(
                    pkg = pkg,
                    viewId = "$pkg:id/search_input",
                    className = "android.widget.EditText",
                    text = "study tips",
                    hintText = "Search",
                    focused = true,
                    editable = true,
                )
                capture.onAccessibilityEvent(mockEvent(pkg, source = searchField), { mockNode(pkg, children = listOf(searchField)) }, nowMs = 1_000L, foregroundPackage = pkg)
                assertEquals(0, posted.size)

                // Explicit suggestion tap (works on both conservative chat apps and standard apps).
                val suggestion = mockNode(
                    pkg = pkg,
                    className = "android.widget.TextView",
                    text = "study tips math",
                    clickable = true,
                )
                capture.onAccessibilityEvent(
                    mockEvent(pkg, eventType = AccessibilityEvent.TYPE_VIEW_CLICKED, source = suggestion),
                    { null },
                    nowMs = 1_500L,
                    foregroundPackage = pkg,
                )
                val resultsText = mockNode(
                    pkg = pkg,
                    viewId = "$pkg:id/search_input",
                    className = "android.widget.TextView",
                    text = "study tips math",
                    focused = false,
                )
                capture.onAccessibilityEvent(
                    mockEvent(pkg, eventType = AccessibilityEvent.TYPE_WINDOW_STATE_CHANGED),
                    { mockNode(pkg, children = listOf(resultsText)) },
                    nowMs = 2_000L,
                    foregroundPackage = pkg,
                )
                assertTrue("expected capture for $expectedKey", latch.await(2, TimeUnit.SECONDS))
                assertEquals(1, posted.size)
                assertEquals(expectedKey, posted[0].engine)
                assertEquals("study tips math", posted[0].query)
            }
        }
    }

    @Test
    fun `codex case 1 - abandoned search with unchanged unfocused echo stays silent while genuine submit captures`() {
        Mockito.mockStatic(Log::class.java).use {
            for (pair in listOf(
                "com.instagram.android" to "instagram",
                "com.reddit.frontpage" to "reddit",
            )) {
                val (pkg, expectedEngine) = pair
                val posted = CopyOnWriteArrayList<SearchEventDto>()
                val capture = buildCapture(posted)

                // User types a draft in the search EditText.
                val focusedEdit = mockNode(
                    pkg = pkg,
                    viewId = "$pkg:id/search_edit_text",
                    className = "android.widget.EditText",
                    text = "vape pen",
                    hintText = "Search",
                    focused = true,
                    editable = true,
                )
                capture.onAccessibilityEvent(
                    mockEvent(pkg, source = focusedEdit),
                    { mockNode(pkg, children = listOf(focusedEdit)) },
                    nowMs = 1_000L,
                    foregroundPackage = pkg,
                )
                assertEquals(0, posted.size)

                // User dismisses keyboard / taps outside: exact same EditText stays visible with isFocused=false
                // and unchanged text, with NO submit click and NO results container/tabs/WebView.
                val unfocusedSameEdit = mockNode(
                    pkg = pkg,
                    viewId = "$pkg:id/search_edit_text",
                    className = "android.widget.EditText",
                    text = "vape pen",
                    hintText = "Search",
                    focused = false,
                    editable = true,
                )
                capture.onAccessibilityEvent(
                    mockEvent(pkg, eventType = AccessibilityEvent.TYPE_WINDOW_CONTENT_CHANGED),
                    { mockNode(pkg, children = listOf(unfocusedSameEdit)) },
                    nowMs = 2_000L,
                    foregroundPackage = pkg,
                )
                capture.onAccessibilityEvent(
                    mockEvent(pkg, eventType = AccessibilityEvent.TYPE_WINDOW_STATE_CHANGED),
                    { mockNode(pkg, children = listOf(unfocusedSameEdit)) },
                    nowMs = 2_500L,
                    foregroundPackage = pkg,
                )
                assertEquals("abandoned blur with unchanged echo in $pkg must NOT emit", 0, posted.size)

                // Now the user genuinely submits the exact same text with an explicit submit button click.
                capture.onAccessibilityEvent(
                    mockEvent(pkg, source = focusedEdit),
                    { mockNode(pkg, children = listOf(focusedEdit)) },
                    nowMs = 4_000L,
                    foregroundPackage = pkg,
                )
                val submitBtn = mockNode(
                    pkg = pkg,
                    viewId = "$pkg:id/search_go_btn",
                    className = "android.widget.ImageButton",
                    contentDescription = "Search",
                    clickable = true,
                )
                capture.onAccessibilityEvent(
                    mockEvent(pkg, eventType = AccessibilityEvent.TYPE_VIEW_CLICKED, source = submitBtn),
                    { null },
                    nowMs = 4_300L,
                    foregroundPackage = pkg,
                )
                capture.onAccessibilityEvent(
                    mockEvent(pkg, eventType = AccessibilityEvent.TYPE_WINDOW_CONTENT_CHANGED),
                    { mockNode(pkg, children = listOf(unfocusedSameEdit)) },
                    nowMs = 4_600L,
                    foregroundPackage = pkg,
                )
                assertEquals("genuine submit with same text in $pkg must capture once", 1, posted.size)
                assertEquals(expectedEngine, posted[0].engine)
                assertEquals("vape pen", posted[0].query)
            }
        }
    }

    @Test
    fun `strict allow-list excludes generic third-party, maps, banking, health, and crisis apps`() {
        Mockito.mockStatic(Log::class.java).use {
            val excludedThirdParty = listOf(
                "com.google.android.apps.maps",
                "com.waze",
                "com.chase.sig.android",
                "com.revolut.revolut",
                "com.myfitnesspal.android",
                "com.webmd.android",
                "org.crisistextline.app",
                "com.amazon.mShop.android.shopping",
                "com.pinterest",
                "com.example.shop",
            )
            for (pkg in excludedThirdParty) {
                val target = AppSearchPolicy.classifyPackage(pkg)
                assertEquals("$pkg must fail closed as Excluded", AppSearchPolicy.Target.Excluded, target)
                assertNull("$pkg must have no wire engine", AppSearchPolicy.wireEngineFor(target))
                assertNull("$pkg must have no dedupe scope", AppSearchPolicy.dedupeScopeFor(target, pkg))

                val posted = CopyOnWriteArrayList<SearchEventDto>()
                val capture = buildCapture(posted)
                val field = mockNode(
                    pkg = pkg,
                    viewId = "$pkg:id/search_edit_text",
                    className = "android.widget.EditText",
                    text = "sensitive query",
                    hintText = "Search",
                    focused = true,
                    editable = true,
                )
                capture.onAccessibilityEvent(
                    mockEvent(pkg, source = field),
                    { mockNode(pkg, children = listOf(field)) },
                    nowMs = 1_000L,
                    foregroundPackage = pkg,
                )
                val submitBtn = mockNode(
                    pkg = pkg,
                    viewId = "$pkg:id/search_go_btn",
                    className = "android.widget.ImageButton",
                    contentDescription = "Search",
                    clickable = true,
                )
                capture.onAccessibilityEvent(
                    mockEvent(pkg, eventType = AccessibilityEvent.TYPE_VIEW_CLICKED, source = submitBtn),
                    { null },
                    nowMs = 1_300L,
                    foregroundPackage = pkg,
                )
                val resultsBar = mockNode(
                    pkg = pkg,
                    viewId = "$pkg:id/search_bar_text",
                    className = "android.widget.TextView",
                    text = "sensitive query",
                    focused = false,
                )
                capture.onAccessibilityEvent(
                    mockEvent(pkg, eventType = AccessibilityEvent.TYPE_WINDOW_STATE_CHANGED),
                    { mockNode(pkg, children = listOf(resultsBar)) },
                    nowMs = 1_600L,
                    foregroundPackage = pkg,
                )
                assertEquals("unlisted third-party app $pkg must emit 0 events", 0, posted.size)
            }
        }
    }

    @Test
    fun `hard exclusions block password fields, chat composers, multiline boxes, and excluded system packages`() {
        val excludedPackages = listOf(
            "com.familyshield.agent",
            "com.familyshield.agent.debug",
            "android",
            "com.android.settings",
            "com.android.systemui",
            "com.google.android.gms",
            "com.google.android.inputmethod.latin",
            "com.sec.android.app.launcher",
            "com.miui.home",
            "com.google.android.apps.nexuslauncher",
            "com.google.android.dialer",
            "com.google.android.contacts",
            "com.google.android.apps.messaging",
            "com.google.android.gm",
            "com.x8bit.bitwarden",
            "com.agilebits.onepassword",
            "com.google.android.packageinstaller",
            "com.google.android.apps.youtube.kids",
        )
        for (pkg in excludedPackages) {
            assertEquals("$pkg must be excluded", AppSearchPolicy.Target.Excluded, AppSearchPolicy.classifyPackage(pkg))
        }

        val target = AppSearchPolicy.classifyPackage("com.instagram.android")
        // Password flag
        assertFalse(
            AppSearchPolicy.isSearchInputField(
                AppSearchPolicy.NodeSnapshot(viewId = "app:id/search_input", isEditable = true, isPassword = true, hintText = "Search"),
                target,
            ),
        )
        // Password inputType (TYPE_CLASS_TEXT | TYPE_TEXT_VARIATION_PASSWORD = 0x81)
        assertFalse(
            AppSearchPolicy.isSearchInputField(
                AppSearchPolicy.NodeSnapshot(viewId = "app:id/search_input", isEditable = true, inputType = 0x81, hintText = "Search"),
                target,
            ),
        )
        // Multi-line composer
        assertFalse(
            AppSearchPolicy.isSearchInputField(
                AppSearchPolicy.NodeSnapshot(viewId = "app:id/search_input", isEditable = true, isMultiLine = true, hintText = "Search"),
                target,
            ),
        )
        // Chat composer in WhatsApp
        val whatsapp = AppSearchPolicy.classifyPackage("com.whatsapp")
        assertFalse(
            AppSearchPolicy.isSearchInputField(
                AppSearchPolicy.NodeSnapshot(viewId = "com.whatsapp:id/entry", isEditable = true, hintText = "Message"),
                whatsapp,
            ),
        )
        // Bare EditText without search signal
        assertFalse(
            AppSearchPolicy.isSearchInputField(
                AppSearchPolicy.NodeSnapshot(viewId = "com.example.shop:id/coupon_code", isEditable = true, hintText = "Promo code"),
                target,
            ),
        )
    }

    @Test
    fun `redaction, web_search opt-out, consent pause, and zero-leak logcat hold for monitored app search`() {
        val logLines = CopyOnWriteArrayList<String>()
        Mockito.mockStatic(Log::class.java).use { mockedLog ->
            mockedLog.`when`<Int> { Log.i(anyString(), anyString()) }.thenAnswer { inv ->
                logLines.add(inv.getArgument<String>(1))
                0
            }
            mockedLog.`when`<Int> { Log.w(anyString(), anyString()) }.thenAnswer { inv ->
                logLines.add(inv.getArgument<String>(1))
                0
            }

            var webSearchOn = true
            var paused = false
            val posted = CopyOnWriteArrayList<SearchEventDto>()
            val capture = buildCapture(
                posted = posted,
                webSearchEnabled = { webSearchOn },
                consentPaused = { paused },
            )
            val pkg = "com.instagram.android"
            val rawQuery = "call +971501234567 canary-1815-secret"

            // 1. Redaction + zero-leak logcat on committed monitored-app search.
            val field = mockNode(
                pkg = pkg,
                viewId = "$pkg:id/search_edit_text",
                className = "android.widget.EditText",
                text = rawQuery,
                hintText = "Search",
                focused = true,
                editable = true,
            )
            capture.onAccessibilityEvent(mockEvent(pkg, source = field), { mockNode(pkg, children = listOf(field)) }, nowMs = 1_000L, foregroundPackage = pkg)
            val resultsBar = mockNode(
                pkg = pkg,
                viewId = "$pkg:id/search_bar_text",
                className = "android.widget.TextView",
                text = rawQuery,
                focused = false,
            )
            capture.onAccessibilityEvent(
                mockEvent(pkg, eventType = AccessibilityEvent.TYPE_WINDOW_STATE_CHANGED),
                { mockNode(pkg, children = listOf(resultsBar)) },
                nowMs = 2_000L,
                foregroundPackage = pkg,
            )
            assertEquals(1, posted.size)
            assertEquals("instagram", posted[0].engine)
            assertFalse("phone number must be redacted before upload", posted[0].query.contains("971501234567"))
            assertTrue("expected redaction token", posted[0].query.contains("[phone]"))

            assertTrue("expected diagnostic log lines", logLines.isNotEmpty())
            for (line in logLines) {
                assertFalse("raw query must never appear in logcat: $line", line.contains("canary-1815-secret"))
            }

            // 2. web_search=false blocks capture and drops any active draft.
            webSearchOn = false
            val field2 = mockNode(
                pkg = pkg,
                viewId = "$pkg:id/search_edit_text",
                className = "android.widget.EditText",
                text = "blocked query",
                hintText = "Search",
                focused = true,
                editable = true,
            )
            capture.onAccessibilityEvent(mockEvent(pkg, source = field2), { mockNode(pkg, children = listOf(field2)) }, nowMs = 5_000L, foregroundPackage = pkg)
            val results2 = mockNode(pkg = pkg, viewId = "$pkg:id/search_bar_text", className = "android.widget.TextView", text = "blocked query", focused = false)
            capture.onAccessibilityEvent(mockEvent(pkg, eventType = AccessibilityEvent.TYPE_WINDOW_STATE_CHANGED), { mockNode(pkg, children = listOf(results2)) }, nowMs = 6_000L, foregroundPackage = pkg)
            assertEquals("web_search=false must block monitored app capture", 1, posted.size)

            // 3. Consent paused clears an active draft so resuming never sends the abandoned draft.
            webSearchOn = true
            capture.onAccessibilityEvent(mockEvent(pkg, source = field2), { mockNode(pkg, children = listOf(field2)) }, nowMs = 8_000L, foregroundPackage = pkg)
            paused = true
            capture.onAccessibilityEvent(mockEvent(pkg), { mockNode(pkg, children = listOf(results2)) }, nowMs = 9_000L, foregroundPackage = pkg)
            paused = false
            capture.onAccessibilityEvent(mockEvent(pkg, eventType = AccessibilityEvent.TYPE_WINDOW_STATE_CHANGED), { mockNode(pkg, children = listOf(results2)) }, nowMs = 10_000L, foregroundPackage = pkg)
            assertEquals("draft cleared during consent pause must never send after resume", 1, posted.size)
        }
    }

    @Test
    fun `abandoned blur with pre-existing browse tabs or WebView stays silent while query-correlated results capture`() {
        Mockito.mockStatic(Log::class.java).use {
            // Case A: pre-existing TabLayout present both while typing and after blur -> 0 uploads.
            run {
                val posted = CopyOnWriteArrayList<SearchEventDto>()
                val capture = buildCapture(posted)
                val pkg = "com.instagram.android"
                val preExistingTabs = mockNode(pkg = pkg, className = "com.google.android.material.tabs.TabLayout")
                val focusedEdit = mockNode(
                    pkg = pkg,
                    viewId = "$pkg:id/search_edit_text",
                    className = "android.widget.EditText",
                    text = "abandoned draft",
                    hintText = "Search",
                    focused = true,
                    editable = true,
                )
                capture.onAccessibilityEvent(
                    mockEvent(pkg, source = focusedEdit),
                    { mockNode(pkg, children = listOf(focusedEdit, preExistingTabs)) },
                    nowMs = 1_000L,
                    foregroundPackage = pkg,
                )
                val unfocusedEdit = mockNode(
                    pkg = pkg,
                    viewId = "$pkg:id/search_edit_text",
                    className = "android.widget.EditText",
                    text = "abandoned draft",
                    hintText = "Search",
                    focused = false,
                    editable = true,
                )
                capture.onAccessibilityEvent(
                    mockEvent(pkg, eventType = AccessibilityEvent.TYPE_WINDOW_CONTENT_CHANGED),
                    { mockNode(pkg, children = listOf(unfocusedEdit, preExistingTabs)) },
                    nowMs = 2_000L,
                    foregroundPackage = pkg,
                )
                capture.onAccessibilityEvent(
                    mockEvent(pkg, eventType = AccessibilityEvent.TYPE_WINDOW_STATE_CHANGED),
                    { mockNode(pkg, children = listOf(unfocusedEdit, preExistingTabs)) },
                    nowMs = 2_500L,
                    foregroundPackage = pkg,
                )
                assertEquals("pre-existing TabLayout on blur must NOT emit abandoned draft", 0, posted.size)
            }

            // Case B: pre-existing WebView present both while typing and after blur -> 0 uploads.
            run {
                val posted = CopyOnWriteArrayList<SearchEventDto>()
                val capture = buildCapture(posted)
                val pkg = "com.reddit.frontpage"
                val browseWebView = mockNode(
                    pkg = pkg,
                    className = "android.webkit.WebView",
                    text = "Home Feed",
                )
                val focusedEdit = mockNode(
                    pkg = pkg,
                    viewId = "$pkg:id/search_edit_text",
                    className = "android.widget.EditText",
                    text = "abandoned webview draft",
                    hintText = "Search",
                    focused = true,
                    editable = true,
                )
                capture.onAccessibilityEvent(
                    mockEvent(pkg, source = focusedEdit),
                    { mockNode(pkg, children = listOf(focusedEdit, browseWebView)) },
                    nowMs = 1_000L,
                    foregroundPackage = pkg,
                )
                val unfocusedEdit = mockNode(
                    pkg = pkg,
                    viewId = "$pkg:id/search_edit_text",
                    className = "android.widget.EditText",
                    text = "abandoned webview draft",
                    hintText = "Search",
                    focused = false,
                    editable = true,
                )
                capture.onAccessibilityEvent(
                    mockEvent(pkg, eventType = AccessibilityEvent.TYPE_WINDOW_CONTENT_CHANGED),
                    { mockNode(pkg, children = listOf(unfocusedEdit, browseWebView)) },
                    nowMs = 2_000L,
                    foregroundPackage = pkg,
                )
                assertEquals("pre-existing unrelated WebView on blur must NOT emit abandoned draft", 0, posted.size)

                // Positive control: genuine query-correlated results WebView after submit captures once.
                capture.onAccessibilityEvent(
                    mockEvent(pkg, source = focusedEdit),
                    { mockNode(pkg, children = listOf(focusedEdit, browseWebView)) },
                    nowMs = 4_000L,
                    foregroundPackage = pkg,
                )
                val resultsWebView = mockNode(
                    pkg = pkg,
                    className = "android.webkit.WebView",
                    text = "Search results for abandoned webview draft",
                )
                capture.onAccessibilityEvent(
                    mockEvent(pkg, eventType = AccessibilityEvent.TYPE_WINDOW_CONTENT_CHANGED),
                    { mockNode(pkg, children = listOf(unfocusedEdit, resultsWebView)) },
                    nowMs = 4_500L,
                    foregroundPackage = pkg,
                )
                assertEquals("query-correlated results WebView must capture once", 1, posted.size)
                assertEquals("reddit", posted[0].engine)
                assertEquals("abandoned webview draft", posted[0].query)
            }
        }
    }

    @Test
    fun `submit click survives identical focused redraw but clears on text change, field change, or original expiry`() {
        val pkg = "com.instagram.android"
        val target = AppSearchPolicy.classifyPackage(pkg)
        val fieldId = "$pkg:id/search_edit_text"

        fun focusedObs(text: String, viewId: String = fieldId) = AppSearchPolicy.observeScreen(
            target = target,
            nodes = listOf(
                AppSearchPolicy.NodeSnapshot(
                    viewId = viewId,
                    className = "android.widget.EditText",
                    text = text,
                    hintText = "Search",
                    isEditable = true,
                    isFocused = true,
                ),
            ),
            activeDraftViewId = viewId,
        )

        fun blurObs(text: String, viewId: String = fieldId) = AppSearchPolicy.observeScreen(
            target = target,
            nodes = listOf(
                AppSearchPolicy.NodeSnapshot(
                    viewId = viewId,
                    className = "android.widget.EditText",
                    text = text,
                    hintText = "Search",
                    isEditable = true,
                    isFocused = false,
                ),
            ),
            activeDraftViewId = viewId,
        )

        // Trace 1: submit -> blur emits one event.
        run {
            val tracker = AppSearchTracker()
            assertNull(tracker.onScreenObserved(pkg, target, focusedObs("vape pen"), false, nowMs = 1_000L))
            tracker.onClickSignal(pkg, AppSearchPolicy.ClickSignal.Submit, nowMs = 1_200L)
            val captured = tracker.onScreenObserved(pkg, target, blurObs("vape pen"), false, nowMs = 1_400L)
            assertNotNull("submit then blur must emit", captured)
            assertEquals("vape pen", captured!!.query)
        }

        // Trace 2: submit -> identical focused redraw (same field + same text) -> blur emits one event.
        run {
            val tracker = AppSearchTracker()
            assertNull(tracker.onScreenObserved(pkg, target, focusedObs("vape pen"), false, nowMs = 1_000L))
            tracker.onClickSignal(pkg, AppSearchPolicy.ClickSignal.Submit, nowMs = 1_200L)
            assertNull(tracker.onScreenObserved(pkg, target, focusedObs("vape pen"), false, nowMs = 1_400L))
            val captured = tracker.onScreenObserved(pkg, target, blurObs("vape pen"), false, nowMs = 1_600L)
            assertNotNull("submit -> identical focused redraw -> blur must still emit", captured)
            assertEquals("vape pen", captured!!.query)
        }

        // Trace 3: original click expiry is preserved across identical redraws (never extended).
        run {
            val tracker = AppSearchTracker()
            assertNull(tracker.onScreenObserved(pkg, target, focusedObs("vape pen"), false, nowMs = 1_000L))
            tracker.onClickSignal(pkg, AppSearchPolicy.ClickSignal.Submit, nowMs = 1_200L)
            assertNull(tracker.onScreenObserved(pkg, target, focusedObs("vape pen"), false, nowMs = 3_500L))
            val captured = tracker.onScreenObserved(pkg, target, blurObs("vape pen"), false, nowMs = 4_300L)
            assertNull("expired submit click must not survive past original TTL", captured)
        }

        // Trace 4: changed-text negative control clears pending click -> blur emits zero.
        run {
            val tracker = AppSearchTracker()
            assertNull(tracker.onScreenObserved(pkg, target, focusedObs("vape pen"), false, nowMs = 1_000L))
            tracker.onClickSignal(pkg, AppSearchPolicy.ClickSignal.Submit, nowMs = 1_200L)
            assertNull(tracker.onScreenObserved(pkg, target, focusedObs("vape juice"), false, nowMs = 1_400L))
            val captured = tracker.onScreenObserved(pkg, target, blurObs("vape juice"), false, nowMs = 1_600L)
            assertNull("changed text must clear prior submit click", captured)
        }

        // Trace 5: changed-field negative control clears pending click -> blur emits zero.
        run {
            val tracker = AppSearchTracker()
            val otherFieldId = "$pkg:id/secondary_search_input"
            assertNull(tracker.onScreenObserved(pkg, target, focusedObs("vape pen", fieldId), false, nowMs = 1_000L))
            tracker.onClickSignal(pkg, AppSearchPolicy.ClickSignal.Submit, nowMs = 1_200L)
            assertNull(tracker.onScreenObserved(pkg, target, focusedObs("vape pen", otherFieldId), false, nowMs = 1_400L))
            val captured = tracker.onScreenObserved(pkg, target, blurObs("vape pen", otherFieldId), false, nowMs = 1_600L)
            assertNull("changed field viewId must clear prior submit click", captured)
        }
    }

    @Test
    fun `static catalog WebView containing draft substring and unrelated newly visible TabLayout stay silent on blur`() {
        Mockito.mockStatic(Log::class.java).use {
            // Case 1: static catalog WebView whose accessibility description contains the draft phrase
            // ("Shop winter coats and accessories" vs "winter coats") before & after blur -> 0 uploads.
            run {
                val posted = CopyOnWriteArrayList<SearchEventDto>()
                val capture = buildCapture(posted)
                val pkg = "com.reddit.frontpage"
                val catalogPanel = mockNode(
                    pkg = pkg,
                    className = "android.webkit.WebView",
                    contentDescription = "Shop winter coats and accessories",
                )
                val focusedEdit = mockNode(
                    pkg = pkg,
                    viewId = "$pkg:id/search_edit_text",
                    className = "android.widget.EditText",
                    text = "winter coats",
                    hintText = "Search",
                    focused = true,
                    editable = true,
                )
                capture.onAccessibilityEvent(
                    mockEvent(pkg, source = focusedEdit),
                    { mockNode(pkg, children = listOf(focusedEdit, catalogPanel)) },
                    nowMs = 1_000L,
                    foregroundPackage = pkg,
                )
                val unfocusedEdit = mockNode(
                    pkg = pkg,
                    viewId = "$pkg:id/search_edit_text",
                    className = "android.widget.EditText",
                    text = "winter coats",
                    hintText = "Search",
                    focused = false,
                    editable = true,
                )
                capture.onAccessibilityEvent(
                    mockEvent(pkg, eventType = AccessibilityEvent.TYPE_WINDOW_CONTENT_CHANGED),
                    { mockNode(pkg, children = listOf(unfocusedEdit, catalogPanel)) },
                    nowMs = 2_000L,
                    foregroundPackage = pkg,
                )
                capture.onAccessibilityEvent(
                    mockEvent(pkg, eventType = AccessibilityEvent.TYPE_WINDOW_STATE_CHANGED),
                    { mockNode(pkg, children = listOf(unfocusedEdit, catalogPanel)) },
                    nowMs = 2_500L,
                    foregroundPackage = pkg,
                )
                assertEquals("static catalog WebView with draft substring must NOT emit on blur", 0, posted.size)

                // Positive control: genuine newly visible results title format matching exact normalized draft captures once.
                capture.onAccessibilityEvent(
                    mockEvent(pkg, source = focusedEdit),
                    { mockNode(pkg, children = listOf(focusedEdit, catalogPanel)) },
                    nowMs = 4_000L,
                    foregroundPackage = pkg,
                )
                val resultsPanel = mockNode(
                    pkg = pkg,
                    className = "android.webkit.WebView",
                    contentDescription = "Search results for winter coats",
                )
                capture.onAccessibilityEvent(
                    mockEvent(pkg, eventType = AccessibilityEvent.TYPE_WINDOW_STATE_CHANGED),
                    { mockNode(pkg, children = listOf(unfocusedEdit, resultsPanel)) },
                    nowMs = 4_500L,
                    foregroundPackage = pkg,
                )
                assertEquals("new recognized results title for exact query must capture once", 1, posted.size)
                assertEquals("reddit", posted[0].engine)
                assertEquals("winter coats", posted[0].query)
            }

            // Case 2: unrelated newly visible TabLayout appearing on blur without any submit click or query result -> 0 uploads.
            run {
                val posted = CopyOnWriteArrayList<SearchEventDto>()
                val capture = buildCapture(posted)
                val pkg = "com.facebook.katana"
                val focusedEdit = mockNode(
                    pkg = pkg,
                    viewId = "$pkg:id/search_edit_text",
                    className = "android.widget.EditText",
                    text = "winter coats",
                    hintText = "Search",
                    focused = true,
                    editable = true,
                )
                capture.onAccessibilityEvent(
                    mockEvent(pkg, source = focusedEdit),
                    { mockNode(pkg, children = listOf(focusedEdit)) },
                    nowMs = 1_000L,
                    foregroundPackage = pkg,
                )
                val unfocusedEdit = mockNode(
                    pkg = pkg,
                    viewId = "$pkg:id/search_edit_text",
                    className = "android.widget.EditText",
                    text = "winter coats",
                    hintText = "Search",
                    focused = false,
                    editable = true,
                )
                val newlyVisibleBrowseTabs = mockNode(
                    pkg = pkg,
                    className = "com.google.android.material.tabs.TabLayout",
                    contentDescription = "Home",
                )
                capture.onAccessibilityEvent(
                    mockEvent(pkg, eventType = AccessibilityEvent.TYPE_WINDOW_STATE_CHANGED),
                    { mockNode(pkg, children = listOf(unfocusedEdit, newlyVisibleBrowseTabs)) },
                    nowMs = 2_000L,
                    foregroundPackage = pkg,
                )
                assertEquals("unrelated newly visible TabLayout without query result must NOT emit on blur", 0, posted.size)
            }
        }
    }

    @Test
    fun `google editable draft with unrelated WebView and generic pre-existing suggestion preview stay silent on blur`() {
        Mockito.mockStatic(Log::class.java).use {
            // Case 1: Google app editable search field + pre-existing unrelated WebView unchanged before & after blur -> 0 uploads.
            run {
                val posted = CopyOnWriteArrayList<SearchEventDto>()
                val capture = buildCapture(posted)
                val pkg = AppSearchPolicy.GOOGLE_APP_PACKAGE
                val unrelatedWebView = mockNode(
                    pkg = pkg,
                    className = "android.webkit.WebView",
                    text = "Discover News",
                )
                val focusedBox = mockNode(
                    pkg = pkg,
                    viewId = "$pkg:id/search_box",
                    className = "android.widget.EditText",
                    text = "winter coats",
                    hintText = "Search",
                    focused = true,
                    editable = true,
                )
                capture.onAccessibilityEvent(
                    mockEvent(pkg, source = focusedBox),
                    { mockNode(pkg, children = listOf(focusedBox, unrelatedWebView)) },
                    nowMs = 1_000L,
                    foregroundPackage = pkg,
                )
                val unfocusedBox = mockNode(
                    pkg = pkg,
                    viewId = "$pkg:id/search_box",
                    className = "android.widget.EditText",
                    text = "winter coats",
                    hintText = "Search",
                    focused = false,
                    editable = true,
                )
                capture.onAccessibilityEvent(
                    mockEvent(pkg, eventType = AccessibilityEvent.TYPE_WINDOW_CONTENT_CHANGED),
                    { mockNode(pkg, children = listOf(unfocusedBox, unrelatedWebView)) },
                    nowMs = 2_000L,
                    foregroundPackage = pkg,
                )
                capture.onAccessibilityEvent(
                    mockEvent(pkg, eventType = AccessibilityEvent.TYPE_WINDOW_STATE_CHANGED),
                    { mockNode(pkg, children = listOf(unfocusedBox, unrelatedWebView)) },
                    nowMs = 2_500L,
                    foregroundPackage = pkg,
                )
                assertEquals("Google editable draft + unrelated WebView must NOT emit on blur", 0, posted.size)
            }

            // Case 2: monitored app showing a suggestion preview while typing; blurring without click/results -> 0 uploads.
            run {
                val posted = CopyOnWriteArrayList<SearchEventDto>()
                val capture = buildCapture(posted)
                val pkg = "com.instagram.android"
                val focusedEdit = mockNode(
                    pkg = pkg,
                    viewId = "$pkg:id/search_edit_text",
                    className = "android.widget.EditText",
                    text = "winter coats",
                    hintText = "Search",
                    focused = true,
                    editable = true,
                )
                val suggestionPreview = mockNode(
                    pkg = pkg,
                    viewId = "$pkg:id/search_suggestion_preview",
                    className = "android.widget.TextView",
                    text = "winter coats sale",
                    focused = false,
                    editable = false,
                )
                capture.onAccessibilityEvent(
                    mockEvent(pkg, source = focusedEdit),
                    { mockNode(pkg, children = listOf(focusedEdit, suggestionPreview)) },
                    nowMs = 1_000L,
                    foregroundPackage = pkg,
                )
                val unfocusedEdit = mockNode(
                    pkg = pkg,
                    viewId = "$pkg:id/search_edit_text",
                    className = "android.widget.EditText",
                    text = "winter coats",
                    hintText = "Search",
                    focused = false,
                    editable = true,
                )
                capture.onAccessibilityEvent(
                    mockEvent(pkg, eventType = AccessibilityEvent.TYPE_WINDOW_CONTENT_CHANGED),
                    { mockNode(pkg, children = listOf(unfocusedEdit, suggestionPreview)) },
                    nowMs = 2_000L,
                    foregroundPackage = pkg,
                )
                assertEquals("unchanged pre-existing suggestion preview must NOT emit on blur", 0, posted.size)

                // Positive control: explicit click on that suggestion then blur captures the selected suggestion once.
                capture.onAccessibilityEvent(
                    mockEvent(pkg, source = focusedEdit),
                    { mockNode(pkg, children = listOf(focusedEdit, suggestionPreview)) },
                    nowMs = 4_000L,
                    foregroundPackage = pkg,
                )
                capture.onAccessibilityEvent(
                    mockEvent(pkg, eventType = AccessibilityEvent.TYPE_VIEW_CLICKED, source = suggestionPreview),
                    { null },
                    nowMs = 4_200L,
                    foregroundPackage = pkg,
                )
                capture.onAccessibilityEvent(
                    mockEvent(pkg, eventType = AccessibilityEvent.TYPE_WINDOW_CONTENT_CHANGED),
                    { mockNode(pkg, children = listOf(unfocusedEdit, suggestionPreview)) },
                    nowMs = 4_500L,
                    foregroundPackage = pkg,
                )
                assertEquals("explicit suggestion click must capture selected suggestion once", 1, posted.size)
                assertEquals("instagram", posted[0].engine)
                assertEquals("winter coats sale", posted[0].query)
            }
        }
    }
}
