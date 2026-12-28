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
import org.junit.Assert.assertTrue
import org.junit.Test
import org.mockito.ArgumentMatchers.anyString
import org.mockito.Mockito

/**
 * #1856: Curated generic in-app search capture (`Target.GenericInApp` -> `in_app`) behind its own
 * `in_app_search` parent switch, sensitive-category exclusions, and zero-raw-package logging.
 *
 * Mutants:
 * - M1: Gate `Target.GenericInApp` on `web_search` instead of `in_app_search` -> fails legacy-profile
 *   and independent-switch tests.
 * - M2: Allow any `CATEGORY_VIDEO` / `CATEGORY_SOCIAL` app without curated allow-list membership ->
 *   fails unknown-app and sensitive-app zero-emission tests.
 * - M3: Pass raw `pkg` or `foreignPkg` to `logSkipped` on `Target.GenericInApp` -> fails the zero-raw-package
 *   logcat test (`ROOT_FOREIGN`, `ROOT_NULL`, `SWITCH_OFF`, `CONSENT_PAUSED`).
 * - M4: Skip `clearGenericInAppDraft()` when `in_app_search` turns off mid-draft -> fails the mid-draft disable test.
 */
class GenericInAppSearch1856Test {

    private fun buildCapture(
        posted: CopyOnWriteArrayList<SearchEventDto>,
        latch: CountDownLatch = CountDownLatch(1),
        webSearchEnabled: () -> Boolean = { true },
        inAppSearchEnabled: () -> Boolean = { false },
        youtubeEnabled: () -> Boolean = { true },
        consentPaused: () -> Boolean = { false },
        categories: Map<String, Int?> = emptyMap(),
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
        Mockito.`when`(rules.socialMonitoringEnabled("web_search")).thenAnswer { webSearchEnabled() }
        Mockito.`when`(rules.socialMonitoringEnabled(RuleRepository.IN_APP_SEARCH_KEY)).thenAnswer { inAppSearchEnabled() }
        Mockito.`when`(rules.socialMonitoringEnabled("youtube")).thenAnswer { youtubeEnabled() }
        kotlinx.coroutines.runBlocking {
            Mockito.`when`(settings.isSignAndUploadAllowed()).thenReturn(true)
            Mockito.`when`(settings.childId()).thenReturn("child-1")
            Mockito.`when`(settings.deviceId()).thenReturn("device-1")
        }
        return SearchCapture(
            api = api,
            settings = settings,
            rules = rules,
            consent = consent,
            ioDispatcher = Dispatchers.Unconfined,
            packageCategoryResolver = { pkg -> categories[pkg] },
        )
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
        Mockito.`when`(findAccessibilityNodeInfosByViewId(anyString())).thenReturn(emptyList())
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
    fun `RuleRepository single constant governs in_app_search default and explicit opt-in`() {
        assertFalse(RuleRepository.DEFAULT_IN_APP_SEARCH_ENABLED)
        assertEquals(
            RuleRepository.DEFAULT_IN_APP_SEARCH_ENABLED,
            RuleRepository.socialMonitoringEnabled(null, RuleRepository.IN_APP_SEARCH_KEY),
        )
        assertEquals(
            RuleRepository.DEFAULT_IN_APP_SEARCH_ENABLED,
            RuleRepository.socialMonitoringEnabled(mapOf("web_search" to true), RuleRepository.IN_APP_SEARCH_KEY),
        )
        assertTrue(
            RuleRepository.socialMonitoringEnabled(mapOf("in_app_search" to true), RuleRepository.IN_APP_SEARCH_KEY),
        )
        assertFalse(
            RuleRepository.socialMonitoringEnabled(mapOf("in_app_search" to false), RuleRepository.IN_APP_SEARCH_KEY),
        )
        // Named web_search default stays unchanged.
        assertTrue(RuleRepository.socialMonitoringEnabled(emptyMap(), "web_search"))
    }

    @Test
    fun `reviewed data file plus matching safe category gates GenericInApp while unlisted SOCIAL or AUDIO and mismatched categories stay Excluded`() {
        // Reviewed data file must load non-empty and satisfy strict invariants (zero overlap with
        // sensitive exclusions, browsers, YouTube, Google app, or monitored/unsupported social apps).
        val reviewed = AppSearchPolicy.reviewedInAppPackages
        assertTrue("Expected reviewed package data file to load", reviewed.size >= 40)
        for ((pkg, entry) in reviewed) {
            assertEquals(pkg, entry.packageId)
            assertTrue("Reason must be non-empty for $pkg", entry.reason.isNotBlank())
            assertFalse("Reviewed package $pkg must never overlap sensitiveExcludedPackages", pkg in AppSearchPolicy.sensitiveExcludedPackages)
            assertFalse("Reviewed package $pkg must not be a browser", SearchQueryPolicy.isBrowser(pkg))
            assertFalse("Reviewed package $pkg must not be YouTube", SearchQueryPolicy.isYoutubeApp(pkg))
            assertFalse("Reviewed package $pkg must not be YouTube Kids", pkg == AppSearchPolicy.YOUTUBE_KIDS_PACKAGE)
            assertFalse("Reviewed package $pkg must not be Google app", pkg == AppSearchPolicy.GOOGLE_APP_PACKAGE)
            assertEquals(
                "Reviewed package $pkg with matching expectedCategory must classify as GenericInApp",
                AppSearchPolicy.Target.GenericInApp,
                AppSearchPolicy.classifyPackage(pkg, appCategory = entry.expectedCategory),
            )
        }

        // Spot-check reviewed apps across games, video, music, visual, shopping, and education (all 7 launch markets)
        assertEquals(
            AppSearchPolicy.Target.GenericInApp,
            AppSearchPolicy.classifyPackage("com.spotify.music", appCategory = AppSearchPolicy.CATEGORY_AUDIO),
        )
        assertEquals(
            AppSearchPolicy.Target.GenericInApp,
            AppSearchPolicy.classifyPackage("com.netflix.mediaclient", appCategory = AppSearchPolicy.CATEGORY_VIDEO),
        )
        assertEquals(
            AppSearchPolicy.Target.GenericInApp,
            AppSearchPolicy.classifyPackage("com.mojang.minecraftpe", appCategory = AppSearchPolicy.CATEGORY_GAME),
        )
        assertEquals(
            AppSearchPolicy.Target.GenericInApp,
            AppSearchPolicy.classifyPackage("com.pinterest", appCategory = AppSearchPolicy.CATEGORY_IMAGE),
        )
        assertEquals(
            AppSearchPolicy.Target.GenericInApp,
            AppSearchPolicy.classifyPackage("net.mbc.shahid", appCategory = AppSearchPolicy.CATEGORY_VIDEO),
        )
        assertEquals(
            AppSearchPolicy.Target.GenericInApp,
            AppSearchPolicy.classifyPackage("com.shopee.id", appCategory = AppSearchPolicy.CATEGORY_UNDEFINED),
        )
        assertEquals(
            AppSearchPolicy.Target.GenericInApp,
            AppSearchPolicy.classifyPackage("trendyol.com", appCategory = AppSearchPolicy.CATEGORY_UNDEFINED),
        )
        assertEquals(
            AppSearchPolicy.Target.GenericInApp,
            AppSearchPolicy.classifyPackage("com.daraz.android", appCategory = AppSearchPolicy.CATEGORY_UNDEFINED),
        )
        assertEquals(
            AppSearchPolicy.Target.GenericInApp,
            AppSearchPolicy.classifyPackage("org.wikipedia", appCategory = AppSearchPolicy.CATEGORY_UNDEFINED),
        )
        assertEquals(
            AppSearchPolicy.Target.GenericInApp,
            AppSearchPolicy.classifyPackage("com.amazon.mShop.android.shopping", appCategory = AppSearchPolicy.CATEGORY_UNDEFINED),
        )
        assertEquals(
            AppSearchPolicy.Target.GenericInApp,
            AppSearchPolicy.classifyPackage("org.khanacademy.android", appCategory = AppSearchPolicy.CATEGORY_UNDEFINED),
        )
        assertEquals("in_app", AppSearchPolicy.wireEngineFor(AppSearchPolicy.Target.GenericInApp))

        // Unlisted packages — EVEN when declaring SOCIAL, AUDIO (e.g. therapy/meditation), VIDEO, GAME, IMAGE, or NEWS —
        // MUST stay Excluded (Claude 7674387782).
        for ((pkg, cat) in listOf(
            "com.unlisted.therapy.audio" to AppSearchPolicy.CATEGORY_AUDIO,
            "com.unlisted.helpline.community" to AppSearchPolicy.CATEGORY_SOCIAL,
            "com.unlisted.localbank.app" to AppSearchPolicy.CATEGORY_SOCIAL,
            "com.unlisted.videostreamer" to AppSearchPolicy.CATEGORY_VIDEO,
            "com.unlisted.gamehub" to AppSearchPolicy.CATEGORY_GAME,
            "com.unlisted.photoviewer" to AppSearchPolicy.CATEGORY_IMAGE,
            "com.unlisted.newsreader" to AppSearchPolicy.CATEGORY_NEWS,
            "com.unfamiliar.randomapp" to AppSearchPolicy.CATEGORY_UNDEFINED,
            "com.unfamiliar.randomapp" to AppSearchPolicy.CATEGORY_MAPS,
            "com.unfamiliar.randomapp" to AppSearchPolicy.CATEGORY_PRODUCTIVITY,
            "com.unfamiliar.randomapp" to AppSearchPolicy.CATEGORY_ACCESSIBILITY,
            "com.unfamiliar.randomapp" to null,
        )) {
            assertEquals(
                "Unlisted package $pkg (cat=$cat) must stay Excluded",
                AppSearchPolicy.Target.Excluded,
                AppSearchPolicy.classifyPackage(pkg, appCategory = cat),
            )
        }

        // Reviewed package with mismatched, null, or excluded Play category MUST fail closed as Excluded
        for (cat in listOf(
            null,
            AppSearchPolicy.CATEGORY_VIDEO,
            AppSearchPolicy.CATEGORY_UNDEFINED,
            AppSearchPolicy.CATEGORY_MAPS,
            AppSearchPolicy.CATEGORY_PRODUCTIVITY,
            AppSearchPolicy.CATEGORY_ACCESSIBILITY,
        )) {
            assertEquals(
                "com.spotify.music must fail closed when reported category=$cat != AUDIO",
                AppSearchPolicy.Target.Excluded,
                AppSearchPolicy.classifyPackage("com.spotify.music", appCategory = cat),
            )
        }
        assertEquals(
            AppSearchPolicy.Target.Excluded,
            AppSearchPolicy.classifyPackage("org.wikipedia", appCategory = AppSearchPolicy.CATEGORY_MAPS),
        )

        // Sensitive packages (maps, banking, health, helplines, password managers) ALWAYS Excluded even with safe category
        val sensitiveSamples = listOf(
            "com.google.android.apps.maps" to AppSearchPolicy.CATEGORY_MAPS,
            "com.waze" to AppSearchPolicy.CATEGORY_MAPS,
            "com.chase.sig.android" to AppSearchPolicy.CATEGORY_PRODUCTIVITY,
            "com.paypal.android.p2pmobile" to AppSearchPolicy.CATEGORY_SOCIAL,
            "com.enbd.mobilebanking" to AppSearchPolicy.CATEGORY_UNDEFINED,
            "com.google.android.apps.fitness" to AppSearchPolicy.CATEGORY_UNDEFINED,
            "epic.mychart.android" to AppSearchPolicy.CATEGORY_PRODUCTIVITY,
            "org.crisistextline.app" to AppSearchPolicy.CATEGORY_SOCIAL,
            "org.childline.app" to AppSearchPolicy.CATEGORY_SOCIAL,
            "com.calmharm.app" to AppSearchPolicy.CATEGORY_GAME,
            "com.onepassword.android" to AppSearchPolicy.CATEGORY_PRODUCTIVITY,
        )
        for ((pkg, cat) in sensitiveSamples) {
            assertEquals(
                "Sensitive package $pkg must always classify Excluded",
                AppSearchPolicy.Target.Excluded,
                AppSearchPolicy.classifyPackage(pkg, appCategory = cat),
            )
        }

        // Parser strictness: disallowed categories, duplicates, and missing reasons are rejected immediately
        for (badTsv in listOf(
            "com.example.maps\tMAPS\tDisallowed maps category",
            "com.example.prod\tPRODUCTIVITY\tDisallowed productivity category",
            "com.example.a11y\tACCESSIBILITY\tDisallowed accessibility category",
            "com.example.dup\tGAME\tFirst\ncom.example.dup\tGAME\tDuplicate",
            "com.example.noreason\tAUDIO\t   ",
        )) {
            val threw = runCatching { AppSearchPolicy.parseReviewedInAppPackages(badTsv) }.isFailure
            assertTrue("Expected parser to reject invalid TSV: $badTsv", threw)
        }

        // Existing #1851 named sources stay independent and unaffected
        assertEquals(AppSearchPolicy.Target.GoogleApp, AppSearchPolicy.classifyPackage(AppSearchPolicy.GOOGLE_APP_PACKAGE))
        assertTrue(AppSearchPolicy.classifyPackage("com.instagram.android") is AppSearchPolicy.Target.MonitoredApp)
        assertEquals(AppSearchPolicy.Target.Browser, AppSearchPolicy.classifyPackage("com.android.chrome"))
        assertEquals(AppSearchPolicy.Target.YoutubeApp, AppSearchPolicy.classifyPackage("com.google.android.youtube"))
        assertTrue(AppSearchPolicy.classifyPackage("com.roblox.client") is AppSearchPolicy.Target.Unsupported)
    }

    @Test
    fun `legacy profile with web_search=true and in_app_search=false emits 0 for generic app while named sources still emit`() {
        val posted = CopyOnWriteArrayList<SearchEventDto>()
        val latch = CountDownLatch(1)
        val capture = buildCapture(
            posted = posted,
            latch = latch,
            webSearchEnabled = { true },
            inAppSearchEnabled = { false },
            categories = mapOf("com.spotify.music" to AppSearchPolicy.CATEGORY_AUDIO),
        )

        Mockito.mockStatic(Log::class.java).use { mockedLog ->
            mockedLog.`when`<Int> { Log.i(anyString(), anyString()) }.thenReturn(0)
            mockedLog.`when`<Int> { Log.w(anyString(), anyString()) }.thenReturn(0)

            // Generic app search attempt -> must emit 0
            val spDraft = mockNode(
                pkg = "com.spotify.music",
                viewId = "com.spotify.music:id/search_src_text",
                className = "android.widget.EditText",
                text = "dark lyrics",
                focused = true,
                editable = true,
            )
            val spDraftRoot = mockNode(pkg = "com.spotify.music", children = listOf(spDraft))
            capture.onAccessibilityEvent(mockEvent("com.spotify.music", source = spDraft), { spDraftRoot }, nowMs = 1_000L)

            val spEcho = mockNode(
                pkg = "com.spotify.music",
                viewId = "com.spotify.music:id/search_bar_text",
                className = "android.widget.TextView",
                text = "dark lyrics",
                focused = false,
                editable = false,
            )
            val spResultRoot = mockNode(pkg = "com.spotify.music", children = listOf(spEcho))
            capture.onAccessibilityEvent(
                mockEvent("com.spotify.music", AccessibilityEvent.TYPE_WINDOW_STATE_CHANGED),
                { spResultRoot },
                nowMs = 1_500L,
            )
            assertEquals("Generic app must emit 0 when in_app_search is off", 0, posted.size)

            // Named monitored app (Instagram) -> still emits under web_search=true
            val igDraft = mockNode(
                pkg = "com.instagram.android",
                viewId = "com.instagram.android:id/action_bar_search_edit_text",
                className = "android.widget.EditText",
                text = "skate shoes",
                focused = true,
                editable = true,
            )
            val igDraftRoot = mockNode(pkg = "com.instagram.android", children = listOf(igDraft))
            capture.onAccessibilityEvent(mockEvent("com.instagram.android", source = igDraft), { igDraftRoot }, nowMs = 2_000L)

            val igEcho = mockNode(
                pkg = "com.instagram.android",
                viewId = "com.instagram.android:id/search_bar",
                className = "android.widget.TextView",
                text = "skate shoes",
                focused = false,
                editable = false,
            )
            val igResultRoot = mockNode(pkg = "com.instagram.android", children = listOf(igEcho))
            capture.onAccessibilityEvent(
                mockEvent("com.instagram.android", AccessibilityEvent.TYPE_WINDOW_STATE_CHANGED),
                { igResultRoot },
                nowMs = 2_500L,
            )
            assertTrue(latch.await(2, TimeUnit.SECONDS))
            assertEquals(1, posted.size)
            assertEquals("instagram", posted[0].engine)
            assertEquals("skate shoes", posted[0].query)
        }
    }

    @Test
    fun `opted-in generic app emits in_app independently of web_search and stays silent on sensitive apps or password fields`() {
        val posted = CopyOnWriteArrayList<SearchEventDto>()
        val latch = CountDownLatch(1)
        val capture = buildCapture(
            posted = posted,
            latch = latch,
            webSearchEnabled = { false },
            inAppSearchEnabled = { true },
            categories = mapOf(
                "com.spotify.music" to AppSearchPolicy.CATEGORY_AUDIO,
                "com.google.android.apps.maps" to AppSearchPolicy.CATEGORY_MAPS,
                "com.chase.sig.android" to AppSearchPolicy.CATEGORY_PRODUCTIVITY,
                "org.crisistextline.app" to AppSearchPolicy.CATEGORY_SOCIAL,
                "epic.mychart.android" to AppSearchPolicy.CATEGORY_UNDEFINED,
                "com.unlisted.therapy.audio" to AppSearchPolicy.CATEGORY_AUDIO,
                "com.unlisted.helpline.social" to AppSearchPolicy.CATEGORY_SOCIAL,
            ),
        )

        Mockito.mockStatic(Log::class.java).use { mockedLog ->
            mockedLog.`when`<Int> { Log.i(anyString(), anyString()) }.thenReturn(0)
            mockedLog.`when`<Int> { Log.w(anyString(), anyString()) }.thenReturn(0)

            // 1. Sensitive apps (maps, bank, crisis helpline, medical) AND unlisted SOCIAL/AUDIO apps
            //    MUST emit 0 even with in_app_search=true (Claude 7674387782).
            for ((index, pkg) in listOf(
                "com.google.android.apps.maps",
                "com.chase.sig.android",
                "org.crisistextline.app",
                "epic.mychart.android",
                "com.unlisted.therapy.audio",
                "com.unlisted.helpline.social",
            ).withIndex()) {
                val baseMs = 1_000L + index * 2_000L
                val field = mockNode(
                    pkg = pkg,
                    viewId = "$pkg:id/search_src_text",
                    className = "android.widget.EditText",
                    text = "urgent query",
                    focused = true,
                    editable = true,
                )
                capture.onAccessibilityEvent(mockEvent(pkg, source = field), { mockNode(pkg, children = listOf(field)) }, nowMs = baseMs)
                val echo = mockNode(
                    pkg = pkg,
                    viewId = "$pkg:id/search_bar",
                    className = "android.widget.TextView",
                    text = "urgent query",
                    focused = false,
                    editable = false,
                )
                capture.onAccessibilityEvent(
                    mockEvent(pkg, AccessibilityEvent.TYPE_WINDOW_STATE_CHANGED),
                    { mockNode(pkg, children = listOf(echo)) },
                    nowMs = baseMs + 500L,
                )
            }
            assertEquals("Sensitive and unlisted SOCIAL/AUDIO apps must emit 0", 0, posted.size)

            // 2. Password, PIN, multi-line, and chat composer fields in a curated app MUST emit 0
            val excludedFields = listOf(
                mockNode(pkg = "com.spotify.music", viewId = "com.spotify.music:id/search_src_text", className = "android.widget.EditText", text = "s3cr3t", focused = true, editable = true, password = true),
                mockNode(pkg = "com.spotify.music", viewId = "com.spotify.music:id/pin_search", className = "android.widget.EditText", text = "123456", focused = true, editable = true),
                mockNode(pkg = "com.spotify.music", viewId = "com.spotify.music:id/search_src_text", className = "android.widget.EditText", text = "multiline note", focused = true, editable = true, multiLine = true),
                mockNode(pkg = "com.spotify.music", viewId = "com.spotify.music:id/message_composer", className = "android.widget.EditText", text = "hello friend", focused = true, editable = true),
            )
            for ((index, field) in excludedFields.withIndex()) {
                val baseMs = 20_000L + index * 1_000L
                capture.onAccessibilityEvent(
                    mockEvent("com.spotify.music", source = field),
                    { mockNode("com.spotify.music", children = listOf(field)) },
                    nowMs = baseMs,
                )
                val echo = mockNode(
                    pkg = "com.spotify.music",
                    viewId = "com.spotify.music:id/search_bar",
                    className = "android.widget.TextView",
                    text = field.text?.toString(),
                    focused = false,
                    editable = false,
                )
                capture.onAccessibilityEvent(
                    mockEvent("com.spotify.music", AccessibilityEvent.TYPE_WINDOW_STATE_CHANGED),
                    { mockNode("com.spotify.music", children = listOf(echo)) },
                    nowMs = baseMs + 300L,
                )
            }
            assertEquals("Password/PIN/multi-line/composer fields must emit 0", 0, posted.size)

            // 3. Real committed search in curated app emits wire engine "in_app" (even with web_search=false)
            val draftField = mockNode(
                pkg = "com.spotify.music",
                viewId = "com.spotify.music:id/search_src_text",
                className = "android.widget.EditText",
                text = "lofi beats",
                focused = true,
                editable = true,
            )
            capture.onAccessibilityEvent(
                mockEvent("com.spotify.music", source = draftField),
                { mockNode("com.spotify.music", children = listOf(draftField)) },
                nowMs = 30_000L,
            )
            val committedEcho = mockNode(
                pkg = "com.spotify.music",
                viewId = "com.spotify.music:id/search_bar",
                className = "android.widget.TextView",
                text = "lofi beats",
                focused = false,
                editable = false,
            )
            capture.onAccessibilityEvent(
                mockEvent("com.spotify.music", AccessibilityEvent.TYPE_WINDOW_STATE_CHANGED),
                { mockNode("com.spotify.music", children = listOf(committedEcho)) },
                nowMs = 30_400L,
            )
            assertTrue(latch.await(2, TimeUnit.SECONDS))
            assertEquals(1, posted.size)
            assertEquals("in_app", posted[0].engine)
            assertEquals("lofi beats", posted[0].query)
        }
    }

    @Test
    fun `in_app_search turned off during a scan drops the result and forgets its text, web_search untouched`() {
        // #1866 after #1863 (Codex 7686418798): the post-scan check must follow the generic switch. The scan that
        // crossed the switch-off must not post, and it must not leave the committed text in the 60 s dedupe memory:
        // the same search right after re-enable posts. Dropping the post-scan clear (or checking web_search instead)
        // fails the second assertion (deduped) or the first (posted).
        val posted = CopyOnWriteArrayList<SearchEventDto>()
        val latch = CountDownLatch(1)
        var inAppOn = true
        val pkg = "com.spotify.music"
        val capture = buildCapture(
            posted = posted,
            latch = latch,
            webSearchEnabled = { true },
            inAppSearchEnabled = { inAppOn },
            categories = mapOf(pkg to AppSearchPolicy.CATEGORY_AUDIO),
        )

        Mockito.mockStatic(Log::class.java).use { mockedLog ->
            mockedLog.`when`<Int> { Log.i(anyString(), anyString()) }.thenReturn(0)
            mockedLog.`when`<Int> { Log.w(anyString(), anyString()) }.thenReturn(0)

            fun commit(baseMs: Long, flipOffDuringScan: Boolean) {
                val draft = mockNode(
                    pkg = pkg,
                    viewId = "$pkg:id/search_src_text",
                    className = "android.widget.EditText",
                    text = "zzqx mixed",
                    focused = true,
                    editable = true,
                )
                capture.onAccessibilityEvent(mockEvent(pkg, source = draft), { mockNode(pkg, children = listOf(draft)) }, nowMs = baseMs)
                val echo = mockNode(
                    pkg = pkg,
                    viewId = "$pkg:id/search_bar",
                    className = "android.widget.TextView",
                    text = "zzqx mixed",
                    focused = false,
                    editable = false,
                )
                capture.onAccessibilityEvent(
                    mockEvent(pkg, AccessibilityEvent.TYPE_WINDOW_STATE_CHANGED),
                    {
                        if (flipOffDuringScan) inAppOn = false
                        mockNode(pkg, children = listOf(echo))
                    },
                    nowMs = baseMs + 400L,
                )
            }

            commit(1_000L, flipOffDuringScan = true)
            Thread.sleep(50)
            assertEquals("a scan that crossed the in_app_search switch-off must not post", 0, posted.size)

            inAppOn = true
            commit(5_000L, flipOffDuringScan = false)
            assertTrue("the dropped scan must not leave its text in the dedupe memory", latch.await(2, TimeUnit.SECONDS))
            assertEquals(1, posted.size)
            assertEquals("in_app", posted[0].engine)
        }
    }

    @Test
    fun `disabling in_app_search while a generic draft is pending drops the draft and emits 0`() {
        val posted = CopyOnWriteArrayList<SearchEventDto>()
        var inAppOn = true
        val capture = buildCapture(
            posted = posted,
            webSearchEnabled = { true },
            inAppSearchEnabled = { inAppOn },
            categories = mapOf("com.netflix.mediaclient" to AppSearchPolicy.CATEGORY_VIDEO),
        )

        Mockito.mockStatic(Log::class.java).use { mockedLog ->
            mockedLog.`when`<Int> { Log.i(anyString(), anyString()) }.thenReturn(0)
            mockedLog.`when`<Int> { Log.w(anyString(), anyString()) }.thenReturn(0)

            val draftField = mockNode(
                pkg = "com.netflix.mediaclient",
                viewId = "com.netflix.mediaclient:id/search_src_text",
                className = "android.widget.EditText",
                text = "scary movie",
                focused = true,
                editable = true,
            )
            capture.onAccessibilityEvent(
                mockEvent("com.netflix.mediaclient", source = draftField),
                { mockNode("com.netflix.mediaclient", children = listOf(draftField)) },
                nowMs = 1_000L,
            )

            // Parent turns in_app_search OFF before submit
            inAppOn = false
            val submitBtn = mockNode(
                pkg = "com.netflix.mediaclient",
                viewId = "com.netflix.mediaclient:id/search_go_btn",
                className = "android.widget.ImageButton",
                contentDescription = "Search",
                clickable = true,
            )
            capture.onAccessibilityEvent(
                mockEvent("com.netflix.mediaclient", AccessibilityEvent.TYPE_VIEW_CLICKED, source = submitBtn),
                { null },
                nowMs = 1_200L,
            )
            val resultsEcho = mockNode(
                pkg = "com.netflix.mediaclient",
                viewId = "com.netflix.mediaclient:id/search_bar",
                className = "android.widget.TextView",
                text = "scary movie",
                focused = false,
                editable = false,
            )
            capture.onAccessibilityEvent(
                mockEvent("com.netflix.mediaclient", AccessibilityEvent.TYPE_WINDOW_STATE_CHANGED),
                { mockNode("com.netflix.mediaclient", children = listOf(resultsEcho)) },
                nowMs = 1_400L,
            )
            assertEquals("Disabling in_app_search mid-draft must drop draft and emit 0", 0, posted.size)

            // Even if re-enabled later, the dropped draft must NOT resurrect and emit
            inAppOn = true
            capture.onAccessibilityEvent(
                mockEvent("com.netflix.mediaclient", AccessibilityEvent.TYPE_WINDOW_CONTENT_CHANGED),
                { mockNode("com.netflix.mediaclient", children = listOf(resultsEcho)) },
                nowMs = 1_600L,
            )
            assertEquals("Dropped draft must never resurrect on re-enable", 0, posted.size)
        }
    }

    @Test
    fun `generic in-app diagnostics never log raw foreground or foreign package names`() {
        val posted = CopyOnWriteArrayList<SearchEventDto>()
        val loggedLines = CopyOnWriteArrayList<String>()
        var inAppOn = false
        var consentPaused = false
        val pkg = "com.spotify.music"
        val capture = buildCapture(
            posted = posted,
            webSearchEnabled = { true },
            inAppSearchEnabled = { inAppOn },
            consentPaused = { consentPaused },
            categories = mapOf(pkg to AppSearchPolicy.CATEGORY_AUDIO),
        )

        Mockito.mockStatic(Log::class.java).use { mockedLog ->
            mockedLog.`when`<Int> { Log.i(anyString(), anyString()) }.thenAnswer { inv ->
                loggedLines.add(inv.getArgument<String>(1))
                0
            }
            mockedLog.`when`<Int> { Log.w(anyString(), anyString()) }.thenAnswer { inv ->
                loggedLines.add(inv.getArgument<String>(1))
                0
            }

            // 1. SWITCH_OFF diagnostic
            capture.onAccessibilityEvent(mockEvent(pkg), { null }, nowMs = 1_000L)

            // 2. CONSENT_PAUSED diagnostic
            consentPaused = true
            capture.onAccessibilityEvent(mockEvent(pkg), { null }, nowMs = 70_000L)
            consentPaused = false

            // 3. Seed draft, then trigger ROOT_NULL and a foreign root after throttle window
            inAppOn = true
            val field = mockNode(
                pkg = pkg,
                viewId = "$pkg:id/search_src_text",
                className = "android.widget.EditText",
                text = "chill music",
                focused = true,
                editable = true,
            )
            capture.onAccessibilityEvent(mockEvent(pkg, source = field), { mockNode(pkg, children = listOf(field)) }, nowMs = 140_000L)
            capture.onAccessibilityEvent(mockEvent(pkg), { null }, nowMs = 140_500L)
            val foreignRoot = mockNode(pkg = "com.secret.banking.overlay")
            capture.onAccessibilityEvent(mockEvent(pkg), { foreignRoot }, nowMs = 205_000L)

            // 4. NOT_CONFIRMED (osra-security#164): a draft whose field closes on a screen with no echo.
            val field2 = mockNode(
                pkg = pkg,
                viewId = "$pkg:id/search_src_text",
                className = "android.widget.EditText",
                text = "chill music",
                focused = true,
                editable = true,
            )
            capture.onAccessibilityEvent(mockEvent(pkg, source = field2), { mockNode(pkg, children = listOf(field2)) }, nowMs = 300_000L)
            capture.onAccessibilityEvent(
                mockEvent(pkg, AccessibilityEvent.TYPE_WINDOW_STATE_CHANGED),
                { mockNode(pkg, children = emptyList()) },
                nowMs = 300_400L,
            )

            // 5. DEDUPED (osra-security#164): the same committed search twice inside the 60 s window.
            for (baseMs in listOf(400_000L, 410_000L)) {
                val draft = mockNode(
                    pkg = pkg,
                    viewId = "$pkg:id/search_src_text",
                    className = "android.widget.EditText",
                    text = "lofi beats",
                    focused = true,
                    editable = true,
                )
                capture.onAccessibilityEvent(mockEvent(pkg, source = draft), { mockNode(pkg, children = listOf(draft)) }, nowMs = baseMs)
                val echo = mockNode(
                    pkg = pkg,
                    viewId = "$pkg:id/search_bar",
                    className = "android.widget.TextView",
                    text = "lofi beats",
                    focused = false,
                    editable = false,
                )
                capture.onAccessibilityEvent(
                    mockEvent(pkg, AccessibilityEvent.TYPE_WINDOW_STATE_CHANGED),
                    { mockNode(pkg, children = listOf(echo)) },
                    nowMs = baseMs + 400L,
                )
            }

            assertTrue("Expected skip diagnostic lines to be emitted", loggedLines.isNotEmpty())
            for (line in loggedLines) {
                assertFalse("Generic log must never contain raw foreground pkg: $line", line.contains(pkg))
                assertFalse("Generic log must never contain foreign pkg: $line", line.contains("com.secret.banking"))
                assertFalse("Generic log must never contain query text: $line", line.contains("chill music"))
                assertFalse("Generic log must never contain query text: $line", line.contains("lofi beats"))
            }
            assertTrue(
                "Generic skip diagnostics should label pkg=in_app for not_confirmed",
                loggedLines.any { "pkg=in_app" in it && "reason=not_confirmed" in it },
            )
            assertTrue(
                "Generic skip diagnostics should label pkg=in_app for dedupe",
                loggedLines.any { "pkg=in_app" in it && "reason=dedupe" in it },
            )
            assertTrue(
                "Generic skip diagnostics should label pkg=in_app for switch_off",
                loggedLines.any { "pkg=in_app" in it && "reason=switch_off" in it },
            )
            assertTrue(
                "Generic skip diagnostics should label pkg=in_app for consent_paused",
                loggedLines.any { "pkg=in_app" in it && "reason=consent_paused" in it },
            )
            assertTrue(
                "Generic skip diagnostics should label pkg=in_app for root_null",
                loggedLines.any { "pkg=in_app" in it && "reason=root_null" in it },
            )
        }
    }

    @Test
    fun `disabling in_app_search aborts a queued generic upload before retry`() {
        val posted = CopyOnWriteArrayList<SearchEventDto>()
        val loggedLines = CopyOnWriteArrayList<String>()
        var inAppOn = true
        val firstAttemptLatch = CountDownLatch(1)
        val abortedLatch = CountDownLatch(1)

        val api = java.lang.reflect.Proxy.newProxyInstance(
            ApiService::class.java.classLoader,
            arrayOf(ApiService::class.java),
        ) { _, method, args ->
            if (method.name == "postSearchEvent") {
                posted.add(args[0] as SearchEventDto)
                // Flip switch OFF right as attempt 1 returns transient 503 so retry must abort
                inAppOn = false
                firstAttemptLatch.countDown()
                retrofit2.Response.error<okhttp3.ResponseBody>(503, "busy".toResponseBody())
            } else {
                throw UnsupportedOperationException("Unexpected ApiService call: ${method.name}")
            }
        } as ApiService

        val settings = Mockito.mock(AgentSettings::class.java)
        val rules = Mockito.mock(RuleRepository::class.java)
        val consent = Mockito.mock(ConsentState::class.java)
        Mockito.`when`(consent.isPaused()).thenReturn(false)
        Mockito.`when`(rules.socialMonitoringEnabled("web_search")).thenReturn(true)
        Mockito.`when`(rules.socialMonitoringEnabled(RuleRepository.IN_APP_SEARCH_KEY)).thenAnswer { inAppOn }
        Mockito.`when`(rules.socialMonitoringEnabled("youtube")).thenReturn(true)
        kotlinx.coroutines.runBlocking {
            Mockito.`when`(settings.isSignAndUploadAllowed()).thenReturn(true)
            Mockito.`when`(settings.childId()).thenReturn("child-1")
            Mockito.`when`(settings.deviceId()).thenReturn("device-1")
        }

        val capture = SearchCapture(
            api = api,
            settings = settings,
            rules = rules,
            consent = consent,
            ioDispatcher = Dispatchers.Unconfined,
            packageCategoryResolver = { pkg -> if (pkg == "com.spotify.music") AppSearchPolicy.CATEGORY_AUDIO else null },
            retryDelaysMs = longArrayOf(0L, 1L),
        )

        Mockito.mockStatic(Log::class.java).use { mockedLog ->
            mockedLog.`when`<Int> { Log.i(anyString(), anyString()) }.thenAnswer { inv ->
                val msg = inv.getArgument<String>(1)
                loggedLines.add(msg)
                if ("reason=switch_off" in msg && "pkg=upload" in msg) abortedLatch.countDown()
                0
            }
            mockedLog.`when`<Int> { Log.w(anyString(), anyString()) }.thenAnswer { inv ->
                loggedLines.add(inv.getArgument<String>(1))
                0
            }

            val draft = mockNode(
                pkg = "com.spotify.music",
                viewId = "com.spotify.music:id/search_src_text",
                className = "android.widget.EditText",
                text = "study playlist",
                focused = true,
                editable = true,
            )
            capture.onAccessibilityEvent(mockEvent("com.spotify.music", source = draft), { mockNode("com.spotify.music", children = listOf(draft)) }, nowMs = 1_000L)
            val echo = mockNode(
                pkg = "com.spotify.music",
                viewId = "com.spotify.music:id/search_bar",
                className = "android.widget.TextView",
                text = "study playlist",
                focused = false,
                editable = false,
            )
            capture.onAccessibilityEvent(
                mockEvent("com.spotify.music", AccessibilityEvent.TYPE_WINDOW_STATE_CHANGED),
                { mockNode("com.spotify.music", children = listOf(echo)) },
                nowMs = 1_400L,
            )

            assertTrue("Initial attempt must run", firstAttemptLatch.await(3, TimeUnit.SECONDS))
            // delay(1L) resumes on DefaultExecutor, where Log.i is not static-mocked on that thread;
            // wait briefly and assert only 1 HTTP call was ever made (retry aborted before attempt 2).
            Thread.sleep(150L)
            assertEquals("No retry HTTP call may fire after in_app_search is turned off", 1, posted.size)
            assertEquals("in_app", posted[0].engine)
        }
    }
}
