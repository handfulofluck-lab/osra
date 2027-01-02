package com.familyshield.agent.social

import android.util.Log
import android.view.accessibility.AccessibilityEvent
import android.view.accessibility.AccessibilityNodeInfo
import android.view.accessibility.AccessibilityWindowInfo
import com.familyshield.agent.data.AgentSettings
import com.familyshield.agent.data.ConsentState
import com.familyshield.agent.data.RuleRepository
import com.familyshield.agent.network.ApiService
import com.familyshield.agent.network.dto.SearchEventDto
import java.util.concurrent.CopyOnWriteArrayList
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import okhttp3.ResponseBody.Companion.toResponseBody
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import org.mockito.Mockito

/**
 * Pure-JVM cold-start tests for [SearchCapture] and shared [AccessibilityRootHelper] (issue #1580).
 *
 * Reproduces the post-MIUI-clear-all state: brand-new process / fresh [SearchCapture] instance where
 * `rootInActiveWindow` returns null or a foreign window (launcher/IME) while the browser or YouTube
 * window is reachable via the event window fallback.
 *
 * Every test wraps `android.util.Log` with `Mockito.mockStatic` (module has no `returnDefaultValues`)
 * and states the mutant that would break it (AGENTS.md §3).
 */
class SearchCaptureColdStartTest {

    private fun mockDeps(
        posted: CopyOnWriteArrayList<SearchEventDto>,
        latch: CountDownLatch,
    ): SearchCapture {
        val api = java.lang.reflect.Proxy.newProxyInstance(
            ApiService::class.java.classLoader,
            arrayOf(ApiService::class.java),
        ) { _, method, args ->
            if (method.name == "postSearchEvent") {
                val dto = args[0] as SearchEventDto
                posted.add(dto)
                latch.countDown()
                retrofit2.Response.success(201, "{\"flagged\":true}".toResponseBody())
            } else {
                throw UnsupportedOperationException("Unexpected ApiService call: ${method.name}")
            }
        } as ApiService
        val settings = Mockito.mock(AgentSettings::class.java)
        val rules = Mockito.mock(RuleRepository::class.java)
        val consent = Mockito.mock(ConsentState::class.java)

        Mockito.`when`(consent.isPaused()).thenReturn(false)
        Mockito.`when`(rules.socialMonitoringEnabled("youtube")).thenReturn(true)
        Mockito.`when`(rules.socialMonitoringEnabled("web_search")).thenReturn(true)
        kotlinx.coroutines.runBlocking {
            Mockito.`when`(settings.isSignAndUploadAllowed()).thenReturn(true)
            Mockito.`when`(settings.childId()).thenReturn("child-1")
            Mockito.`when`(settings.deviceId()).thenReturn("device-1")
        }
        return SearchCapture(searchesOn(api, settings, rules, consent), rules, consent)
    }

    private fun chromeRootWithUrl(url: String, focused: Boolean = false): AccessibilityNodeInfo {
        val urlBar = Mockito.mock(AccessibilityNodeInfo::class.java).apply {
            Mockito.`when`(packageName).thenReturn("com.android.chrome")
            Mockito.`when`(viewIdResourceName).thenReturn("com.android.chrome:id/url_bar")
            Mockito.`when`(text).thenReturn(url)
            Mockito.`when`(isFocused).thenReturn(focused)
            Mockito.`when`(isVisibleToUser).thenReturn(true)
        }
        return Mockito.mock(AccessibilityNodeInfo::class.java).apply {
            Mockito.`when`(packageName).thenReturn("com.android.chrome")
            Mockito.`when`(findAccessibilityNodeInfosByViewId("com.android.chrome:id/url_bar"))
                .thenReturn(listOf(urlBar))
        }
    }

    private fun foreignRoot(pkg: String): AccessibilityNodeInfo =
        Mockito.mock(AccessibilityNodeInfo::class.java).apply {
            Mockito.`when`(packageName).thenReturn(pkg)
            Mockito.`when`(findAccessibilityNodeInfosByViewId("com.android.chrome:id/url_bar")).thenReturn(emptyList())
            Mockito.`when`(findAccessibilityNodeInfosByViewId(SearchQueryPolicy.YOUTUBE_SEARCH_FIELD_ID)).thenReturn(emptyList())
        }

    private fun eventWithWindowRoot(
        eventPkg: String,
        windowRoot: AccessibilityNodeInfo?,
        sourceNode: AccessibilityNodeInfo? = null,
    ): AccessibilityEvent {
        val window = windowRoot?.let { root ->
            Mockito.mock(AccessibilityWindowInfo::class.java).apply {
                Mockito.`when`(this.root).thenReturn(root)
            }
        }
        val source = sourceNode ?: window?.let { w ->
            Mockito.mock(AccessibilityNodeInfo::class.java).apply {
                Mockito.`when`(this.window).thenReturn(w)
            }
        }
        if (sourceNode != null && window != null) {
            Mockito.`when`(sourceNode.window).thenReturn(window)
        }
        return Mockito.mock(AccessibilityEvent::class.java).apply {
            Mockito.`when`(packageName).thenReturn(eventPkg)
            Mockito.`when`(this.source).thenReturn(source)
        }
    }

    @Test
    fun `a search sent again keeps the settings period it was typed in`() {
        // Mutant: read the period inside the send, and a search from before a withdrawal names the period after it.
        Mockito.mockStatic(Log::class.java).use {
            var period = "p1"
            val sent = CopyOnWriteArrayList<String?>()
            val latch = CountDownLatch(2)
            val api = java.lang.reflect.Proxy.newProxyInstance(
                ApiService::class.java.classLoader,
                arrayOf(ApiService::class.java),
            ) { _, _, args ->
                sent += (args[0] as SearchEventDto).consentPeriod
                period = "p2"
                latch.countDown()
                if (sent.size == 1) retrofit2.Response.error<Any>(503, "".toResponseBody()) else retrofit2.Response.success(201, "{}".toResponseBody())
            } as ApiService
            val settings = Mockito.mock(AgentSettings::class.java) { call ->
                when (call.method.name) {
                    "isSignAndUploadAllowed" -> true
                    "childId", "deviceId" -> "id"
                    else -> Mockito.RETURNS_DEFAULTS.answer(call)
                }
            }
            val rules = Mockito.mock(RuleRepository::class.java)
            Mockito.`when`(rules.socialMonitoringEnabled("web_search")).thenReturn(true)
            val consent = Mockito.mock(ConsentState::class.java)
            val searches = searchesOn(api, settings, rules, consent, period = { period })
            SearchCapture(searches, rules, consent).onAccessibilityEvent(
                event = eventWithWindowRoot("com.android.chrome", null),
                root = { chromeRootWithUrl("https://www.google.com/search?q=one+search") },
                nowMs = 10_000L,
                foregroundPackage = "com.android.chrome",
            )
            kotlinx.coroutines.runBlocking { searches.flush() }
            assertTrue(latch.await(5, TimeUnit.SECONDS))
            assertEquals(listOf("p1", "p1"), sent)
        }
    }

    @Test
    fun `fresh cold-start SearchCapture falls back from foreign active root to Chrome event window and posts once`() {
        // Mutant: read only rootInActiveWindow without AccessibilityRootHelper fallback or dispatch on event.packageName
        // instead of foregroundPackage -> launcher active root returns no url_bar and zero search events are posted.
        Mockito.mockStatic(Log::class.java).use {
            val posted = CopyOnWriteArrayList<SearchEventDto>()
            val latch = CountDownLatch(1)
            val capture = mockDeps(posted, latch)

            val launcherRoot = foreignRoot("com.miui.home")
            val chromeRoot = chromeRootWithUrl("https://www.google.com/search?q=cold+start+verify")
            val event = eventWithWindowRoot(eventPkg = "android", windowRoot = chromeRoot)

            capture.onAccessibilityEvent(
                event = event,
                root = { launcherRoot },
                nowMs = 10_000L,
                foregroundPackage = "com.android.chrome",
            )

            assertTrue("expected postSearchEvent to complete", latch.await(2, TimeUnit.SECONDS))
            assertEquals(1, posted.size)
            assertEquals("google", posted[0].engine)
            assertEquals("cold start verify", posted[0].query)
            assertEquals("child-1", posted[0].childId)
            assertEquals("device-1", posted[0].deviceId)
            Mockito.verify(launcherRoot).recycle()
            Mockito.verify(chromeRoot).recycle()
        }
    }

    @Test
    fun `null root does not spend the 750 ms browser throttle slot`() {
        // Mutant: update `lastBrowserReadAt = nowMs` before checking `root() != null` -> the second event 100 ms later
        // is throttled and drops the search.
        Mockito.mockStatic(Log::class.java).use {
            val posted = CopyOnWriteArrayList<SearchEventDto>()
            val latch = CountDownLatch(1)
            val capture = mockDeps(posted, latch)

            val emptyEvent = eventWithWindowRoot(eventPkg = "com.android.chrome", windowRoot = null)
            capture.onAccessibilityEvent(
                event = emptyEvent,
                root = { null },
                nowMs = 20_000L,
                foregroundPackage = "com.android.chrome",
            )
            assertEquals(0, posted.size)

            // 100 ms later (< 750 ms): Chrome root is ready and must NOT be throttled by the earlier null root.
            val chromeRoot = chromeRootWithUrl("https://www.google.com/search?q=after+null+root")
            val readyEvent = eventWithWindowRoot(eventPkg = "com.android.chrome", windowRoot = chromeRoot)
            capture.onAccessibilityEvent(
                event = readyEvent,
                root = { chromeRoot },
                nowMs = 20_100L,
                foregroundPackage = "com.android.chrome",
            )

            assertTrue("expected postSearchEvent inside 750 ms after null root", latch.await(2, TimeUnit.SECONDS))
            assertEquals(1, posted.size)
            assertEquals("google", posted[0].engine)
            assertEquals("after null root", posted[0].query)
        }
    }

    @Test
    fun `foreign root does not spend the 750 ms browser throttle slot`() {
        // Mutant: update `lastBrowserReadAt = nowMs` before checking `root.packageName == pkg` -> IME/SystemUI window
        // consumes the throttle slot and drops the immediately following Chrome results read.
        Mockito.mockStatic(Log::class.java).use {
            val posted = CopyOnWriteArrayList<SearchEventDto>()
            val latch = CountDownLatch(1)
            val capture = mockDeps(posted, latch)

            val imeRoot = foreignRoot("com.google.android.inputmethod.latin")
            val imeEvent = eventWithWindowRoot(eventPkg = "com.android.chrome", windowRoot = null)
            capture.onAccessibilityEvent(
                event = imeEvent,
                root = { imeRoot },
                nowMs = 30_000L,
                foregroundPackage = "com.android.chrome",
            )
            assertEquals(0, posted.size)

            val chromeRoot = chromeRootWithUrl("https://www.google.com/search?q=after+foreign+root")
            val readyEvent = eventWithWindowRoot(eventPkg = "com.android.chrome", windowRoot = chromeRoot)
            capture.onAccessibilityEvent(
                event = readyEvent,
                root = { chromeRoot },
                nowMs = 30_150L,
                foregroundPackage = "com.android.chrome",
            )

            assertTrue("expected postSearchEvent inside 750 ms after foreign root", latch.await(2, TimeUnit.SECONDS))
            assertEquals(1, posted.size)
            assertEquals("after foreign root", posted[0].query)
        }
    }

    @Test
    fun `fresh cold-start YouTube search submit uses the same shared root fallback when active root is foreign`() {
        // Mutant: use AccessibilityRootHelper only in onBrowser and leave onYoutube reading raw rootInActiveWindow ->
        // foreign active root drops the submitted YouTube search.
        Mockito.mockStatic(Log::class.java).use {
            val posted = CopyOnWriteArrayList<SearchEventDto>()
            val latch = CountDownLatch(1)
            val capture = mockDeps(posted, latch)

            // Step 1: child types a query in the YouTube search field.
            val editField = Mockito.mock(AccessibilityNodeInfo::class.java).apply {
                Mockito.`when`(packageName).thenReturn("com.google.android.youtube")
                Mockito.`when`(viewIdResourceName).thenReturn(SearchQueryPolicy.YOUTUBE_SEARCH_FIELD_ID)
                Mockito.`when`(isEditable).thenReturn(true)
                Mockito.`when`(isFocused).thenReturn(true)
                Mockito.`when`(isVisibleToUser).thenReturn(true)
                Mockito.`when`(text).thenReturn("minecraft redstone")
            }
            val typingEvent = eventWithWindowRoot(
                eventPkg = "com.google.android.youtube",
                windowRoot = null,
                sourceNode = editField,
            )
            capture.onAccessibilityEvent(
                event = typingEvent,
                root = { null },
                nowMs = 40_000L,
                foregroundPackage = "com.google.android.youtube",
            )
            assertEquals(0, posted.size)

            // Step 2: search submitted (field gone), active root is foreign launcher, event window is YouTube results.
            val launcherRoot = foreignRoot("com.miui.home")
            val resultsQueryLabel = Mockito.mock(AccessibilityNodeInfo::class.java).apply {
                Mockito.`when`(packageName).thenReturn("com.google.android.youtube")
                Mockito.`when`(viewIdResourceName).thenReturn("com.google.android.youtube:id/search_query")
                Mockito.`when`(isVisibleToUser).thenReturn(true)
                Mockito.`when`(text).thenReturn("minecraft redstone")
                Mockito.`when`(childCount).thenReturn(0)
            }
            val ytResultsRoot = Mockito.mock(AccessibilityNodeInfo::class.java).apply {
                Mockito.`when`(packageName).thenReturn("com.google.android.youtube")
                Mockito.`when`(findAccessibilityNodeInfosByViewId(SearchQueryPolicy.YOUTUBE_SEARCH_FIELD_ID))
                    .thenReturn(emptyList())
                Mockito.`when`(childCount).thenReturn(1)
                Mockito.`when`(getChild(0)).thenReturn(resultsQueryLabel)
            }
            val submitEvent = eventWithWindowRoot(
                eventPkg = "com.google.android.youtube",
                windowRoot = ytResultsRoot,
            )

            capture.onAccessibilityEvent(
                event = submitEvent,
                root = { launcherRoot },
                nowMs = 40_200L,
                foregroundPackage = "com.google.android.youtube",
            )

            assertTrue("expected YouTube postSearchEvent via shared fallback", latch.await(2, TimeUnit.SECONDS))
            assertEquals(1, posted.size)
            assertEquals("youtube", posted[0].engine)
            assertEquals("minecraft redstone", posted[0].query)
        }
    }

    @Test
    fun `cold-start YouTube search seeds draft from resolved root when event source is null`() {
        // Mutant: return early on `!tracker.hasDraft()` before checking resolved root -> null event.source after
        // rebind never seeds the draft and drops the YouTube search silently.
        Mockito.mockStatic(Log::class.java).use {
            val posted = CopyOnWriteArrayList<SearchEventDto>()
            val latch = CountDownLatch(1)
            val capture = mockDeps(posted, latch)

            // Step 1: event.source is null, but the resolved YouTube root contains the focused search field.
            val editField = Mockito.mock(AccessibilityNodeInfo::class.java).apply {
                Mockito.`when`(packageName).thenReturn("com.google.android.youtube")
                Mockito.`when`(viewIdResourceName).thenReturn(SearchQueryPolicy.YOUTUBE_SEARCH_FIELD_ID)
                Mockito.`when`(isEditable).thenReturn(true)
                Mockito.`when`(isFocused).thenReturn(true)
                Mockito.`when`(isVisibleToUser).thenReturn(true)
                Mockito.`when`(text).thenReturn("science fair volcano")
            }
            val ytTypingRoot = Mockito.mock(AccessibilityNodeInfo::class.java).apply {
                Mockito.`when`(packageName).thenReturn("com.google.android.youtube")
                Mockito.`when`(findAccessibilityNodeInfosByViewId(SearchQueryPolicy.YOUTUBE_SEARCH_FIELD_ID))
                    .thenReturn(listOf(editField))
            }
            val nullSourceTypingEvent = eventWithWindowRoot(
                eventPkg = "com.google.android.youtube",
                windowRoot = null,
                sourceNode = null,
            )
            capture.onAccessibilityEvent(
                event = nullSourceTypingEvent,
                root = { ytTypingRoot },
                nowMs = 50_000L,
                foregroundPackage = "com.google.android.youtube",
            )
            assertEquals(0, posted.size)

            // Step 2: field closes and results label matches the seeded draft.
            val resultsQueryLabel = Mockito.mock(AccessibilityNodeInfo::class.java).apply {
                Mockito.`when`(packageName).thenReturn("com.google.android.youtube")
                Mockito.`when`(viewIdResourceName).thenReturn("com.google.android.youtube:id/search_query")
                Mockito.`when`(isVisibleToUser).thenReturn(true)
                Mockito.`when`(text).thenReturn("science fair volcano")
                Mockito.`when`(childCount).thenReturn(0)
            }
            val ytResultsRoot = Mockito.mock(AccessibilityNodeInfo::class.java).apply {
                Mockito.`when`(packageName).thenReturn("com.google.android.youtube")
                Mockito.`when`(findAccessibilityNodeInfosByViewId(SearchQueryPolicy.YOUTUBE_SEARCH_FIELD_ID))
                    .thenReturn(emptyList())
                Mockito.`when`(childCount).thenReturn(1)
                Mockito.`when`(getChild(0)).thenReturn(resultsQueryLabel)
            }
            val submitEvent = eventWithWindowRoot(
                eventPkg = "com.google.android.youtube",
                windowRoot = null,
                sourceNode = null,
            )
            capture.onAccessibilityEvent(
                event = submitEvent,
                root = { ytResultsRoot },
                nowMs = 50_200L,
                foregroundPackage = "com.google.android.youtube",
            )

            assertTrue("expected YouTube postSearchEvent seeded from resolved root", latch.await(2, TimeUnit.SECONDS))
            assertEquals(1, posted.size)
            assertEquals("youtube", posted[0].engine)
            assertEquals("science fair volcano", posted[0].query)
        }
    }
}
