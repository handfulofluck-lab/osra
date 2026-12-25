package com.familyshield.agent.escape

import android.app.Application
import android.app.NotificationManager
import android.content.Intent
import android.content.res.Configuration
import android.content.res.Resources
import android.graphics.Bitmap
import android.graphics.RectF
import android.os.Bundle
import android.view.accessibility.AccessibilityNodeInfo
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import androidx.test.uiautomator.By
import androidx.test.uiautomator.StaleObjectException
import androidx.test.uiautomator.UiDevice
import androidx.test.uiautomator.UiObject2
import androidx.test.uiautomator.UiScrollable
import androidx.test.uiautomator.UiSelector
import androidx.test.uiautomator.Until
import com.familyshield.agent.R
import com.familyshield.agent.di.WorkerEntryPoint
import com.familyshield.agent.setup.ChildNotice
import com.familyshield.agent.setup.ChildNoticeActivity
import com.familyshield.agent.setup.ChildNoticeReminder
import com.familyshield.agent.setup.ChildNoticeStore
import com.familyshield.agent.setup.PairingActivity
import com.familyshield.agent.setup.SetupCompletionStore
import com.familyshield.agent.sos.SosActivity
import dagger.hilt.android.EntryPointAccessors
import java.io.File
import java.util.Locale
import kotlinx.coroutines.delay
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeoutOrNull
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith

/**
 * #1374 on the emulator: Child home shows the notice once by itself, a teen gets the teen page, reading it to the end
 * records it, and Child home opens it again. The second test reaches every button at 320 dp and double text size in
 * English and Arabic, and saves the frames the UI/UX Bureau signs.
 *
 * Mutants: remove `offerChildNotice()`, the teen flag or the Child home row -> the first test fails.
 */
@RunWith(AndroidJUnit4::class)
class ChildNoticeInstrumentedTest {

    private val instrumentation = InstrumentationRegistry.getInstrumentation()
    private val targetContext = instrumentation.targetContext
    private val app: Application
        get() = targetContext.applicationContext as Application
    private val ownPkg: String
        get() = targetContext.packageName

    private lateinit var device: UiDevice
    private lateinit var server: LocalRulesServer
    private lateinit var entry: WorkerEntryPoint

    @Before
    fun setUp() {
        device = EscapeTestSupport.configureUiDevice(instrumentation)
        EscapeTestSupport.ensureAccessibilityMonitorBound(instrumentation, targetContext)
        EscapeTestSupport.clearLockAndDismiss(targetContext)
        EscapeTestSupport.seedParentCode(targetContext)
        server = LocalRulesServer()
        server.rulesJsonBody = server.rulesJsonBody.replaceFirst("{", "{\"teenNotice\":true,")
        entry = EntryPointAccessors.fromApplication(app, WorkerEntryPoint::class.java)
        runBlocking {
            assertTrue(
                entry.agentSettings().savePairing(
                    baseUrl = server.baseUrl,
                    deviceJwt = "test-jwt-1374",
                    deviceId = TEST_DEVICE_ID,
                    childId = "test-child-1374",
                ),
            )
        }
        SetupCompletionStore.markCompleted(app, TEST_DEVICE_ID)
        assertNotNull("rules load from LocalRulesServer", runBlocking { entry.ruleRepository().refresh() })
        device.pressHome()
        device.waitForIdle()
    }

    @After
    fun tearDown() {
        runCatching { EscapeTestSupport.runShell(instrumentation, "settings put system font_scale 1.0") }
        runCatching { EscapeTestSupport.runShell(instrumentation, "wm density reset") }
        runCatching { EscapeTestSupport.runShell(instrumentation, "cmd uimode night no") }
        runCatching { setAppLocale("") }
        runCatching { EscapeTestSupport.clearParentCodeAndGrace(targetContext) }
        runCatching { runBlocking { entry.agentSettings().clearPairing() } }
        runCatching { server.close() }
        device.pressHome()
        device.wait(Until.gone(By.pkg(ownPkg)), 5_000L)
        device.waitForIdle()
    }

    @Test
    fun childHomeShowsTheNoticeOnceAndReopensIt() {
        ChildNoticeStore.clear(app)
        assertTrue(entry.agentSettings().childNoticeWaiting())
        assertFalse("Chat Check waits", entry.ruleRepository().socialMonitoringEnabled("whatsapp"))
        EscapeTestSupport.awaitActivityResumed(app, ChildNoticeActivity::class.java, timeoutMs = 12_000L) {
            app.startActivity(
                Intent(app, PairingActivity::class.java)
                    .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TASK),
            )
        }
        text(app.getString(R.string.child_notice_next))
        assertFalse("the first page on screen is enough", entry.agentSettings().childNoticeWaiting())
        assertTrue("Chat Check starts", entry.ruleRepository().socialMonitoringEnabled("whatsapp"))
        repeat(TEEN_PAGES - 1) { tap(app.getString(R.string.child_notice_next)) }
        assertNotNull(
            "a teen gets the teen page",
            device.wait(Until.findObject(By.pkg(ownPkg).textStartsWith("As you get older")), TIMEOUT),
        )
        EscapeTestSupport.awaitActivityDestroyed(app, ChildNoticeActivity::class.java) {
            tap(app.getString(R.string.c01_close))
        }
        assertFalse("both parts are recorded as displayed", ChildNoticeStore.isDue(app, teen = true))

        val row = text(app.getString(R.string.child_notice_title))
        EscapeTestSupport.awaitActivityResumed(app, ChildNoticeActivity::class.java) { row.click() }
        assertNotNull(
            "Child home opens it again from the first page",
            device.wait(Until.findObject(By.pkg(ownPkg).textStartsWith("OSRA is a family safety tool.")), TIMEOUT),
        )
    }

    @Test
    fun theNotificationAfterAnUpdateOpensTheNotice() {
        ChildNoticeStore.clear(app)
        EscapeTestSupport.runShell(instrumentation, "pm grant $ownPkg android.permission.POST_NOTIFICATIONS")
        val manager = app.getSystemService(NotificationManager::class.java)
        ChildNoticeReminder.showIfWaiting(app, teen = false)
        val posted = waitFor { manager.activeNotifications.firstOrNull { it.id == ChildNoticeReminder.NOTIFICATION_ID } }
        assertNotNull("the notification is shown", posted)
        EscapeTestSupport.awaitActivityResumed(app, ChildNoticeActivity::class.java) {
            posted!!.notification.contentIntent.send()
        }
        text(app.getString(R.string.child_notice_next))
        assertFalse(entry.agentSettings().childNoticeWaiting())
        assertNotNull(
            "it goes away once the notice is open",
            waitFor { true.takeIf { manager.activeNotifications.none { it.id == ChildNoticeReminder.NOTIFICATION_ID } } },
        )
        ChildNoticeReminder.showIfWaiting(app, teen = false)
        assertTrue("and never comes back", manager.activeNotifications.none { it.id == ChildNoticeReminder.NOTIFICATION_ID })
    }

    @Test
    fun anSosIsSentWhileTheNoticeWaits() {
        ChildNoticeStore.clear(app)
        EscapeTestSupport.awaitActivityResumed(app, SosActivity::class.java) {
            app.startActivity(Intent(app, SosActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
        }
        text(app.getString(R.string.sos_button)).click()
        val sent = waitFor(timeoutMs = 20_000L) { server.alertBodies.firstOrNull { "\"category\":\"sos\"" in it } }
        runCatching {
            app.startActivity(
                Intent(app, SosActivity::class.java)
                    .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                    .putExtra(SosActivity.EXTRA_DISMISS, true),
            )
        }
        assertNotNull("the SOS reaches the server", sent)
        assertTrue("and the notice is still waiting", entry.agentSettings().childNoticeWaiting())
    }

    private fun <T : Any> waitFor(timeoutMs: Long = TIMEOUT, read: () -> T?): T? = runBlocking {
        withTimeoutOrNull(timeoutMs) {
            var value = read()
            while (value == null) {
                delay(100)
                value = read()
            }
            value
        }
    }

    @Test
    fun everyPageIsReachableOnASmallScreenAtDoubleTextSize() {
        // 1080 px at 540 dpi is 320 dp wide.
        EscapeTestSupport.runShell(instrumentation, "wm density 540")
        EscapeTestSupport.runShell(instrumentation, "settings put system font_scale 2.0")
        // French is the longest translation, Arabic and Urdu run right to left.
        for (tag in listOf("en", "ar", "fr", "ur")) {
            setAppLocale(tag)
            val activity = EscapeTestSupport.awaitActivityResumed(app, ChildNoticeActivity::class.java) {
                app.startActivity(
                    ChildNoticeActivity.intent(app, teen = true)
                        .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TASK),
                )
            }
            val words = pages(activity.resources, teen = true)
            for (page in 1..TEEN_PAGES) {
                savePage("child-notice-$tag-page$page-320-200", words[page - 1].first())
                val label = if (page == TEEN_PAGES) R.string.c01_close else R.string.child_notice_next
                text(activity.getString(label))
                if (page < TEEN_PAGES) {
                    tap(activity.getString(label))
                } else {
                    EscapeTestSupport.awaitActivityDestroyed(app, ChildNoticeActivity::class.java) { tap(activity.getString(label)) }
                }
            }
        }
    }

    /** Mutant: draw the paragraph without `addressOnItsOwnLine`, and the address breaks after "co" in Urdu. */
    @Test
    fun theEmailAddressStandsOnOneLineInEveryLanguage() {
        EscapeTestSupport.runShell(instrumentation, "wm density 540")
        EscapeTestSupport.runShell(instrumentation, "settings put system font_scale 2.0")
        for (tag in listOf("en", "ar", "fr", "tr", "ur", "id", "ms")) {
            setAppLocale(tag)
            val activity = EscapeTestSupport.awaitActivityResumed(app, ChildNoticeActivity::class.java) {
                app.startActivity(
                    ChildNoticeActivity.intent(app, teen = false)
                        .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TASK),
                )
            }
            val words = pages(activity.resources, teen = false)
            val page = words.indexOfFirst { paragraphs -> paragraphs.any { ADDRESS in it } }
            repeat(page) { tap(activity.getString(R.string.child_notice_next)) }
            startsWith(words[page].first())
            val scroll = UiScrollable(UiSelector().scrollable(true))
            var letters = addressLetters()
            for (step in 0 until MAX_FRAMES) {
                if (letters.isNotEmpty() && letters.none { it == null }) break
                runCatching { scroll.scrollForward(SCROLL_STEPS) }
                device.waitForIdle()
                letters = addressLetters()
            }
            // The scroll may stop with the address half under the top edge. Pull it down, so the picture shows all of it.
            val area = scroll.visibleBounds
            if (letters.filterNotNull().any { it.top < area.top + area.height() / 10 }) {
                device.swipe(area.centerX(), area.centerY(), area.centerX(), area.centerY() + area.height() / 5, SCROLL_STEPS)
                device.waitForIdle()
                letters = addressLetters()
            }
            saveFrame("child-notice-$tag-address-320-200")
            assertEquals("$tag: every letter of the address is on screen", ADDRESS.length, letters.filterNotNull().size)
            val placed = letters.filterNotNull()
            assertEquals("$tag: the address is on one line", 1, placed.map { it.top }.distinct().size)
            assertEquals("$tag: it runs left to right", placed.sortedBy { it.left }, placed)
        }
    }

    /** Where each letter of the address is drawn, with null for a letter that is not on screen. */
    @Suppress("DEPRECATION")
    private fun addressLetters(): List<RectF?> {
        fun find(node: AccessibilityNodeInfo?): AccessibilityNodeInfo? {
            if (node == null) return null
            if (node.text?.contains(ADDRESS) == true) return node
            return (0 until node.childCount).firstNotNullOfOrNull { find(node.getChild(it)) }
        }
        val node = find(instrumentation.uiAutomation.rootInActiveWindow) ?: return emptyList()
        val key = AccessibilityNodeInfo.EXTRA_DATA_TEXT_CHARACTER_LOCATION_KEY
        val range = Bundle().apply {
            putInt(AccessibilityNodeInfo.EXTRA_DATA_TEXT_CHARACTER_LOCATION_ARG_START_INDEX, node.text.indexOf(ADDRESS))
            putInt(AccessibilityNodeInfo.EXTRA_DATA_TEXT_CHARACTER_LOCATION_ARG_LENGTH, ADDRESS.length)
        }
        if (!node.refreshWithExtraData(key, range)) return emptyList()
        return node.extras.getParcelableArray(key)?.map { it as RectF? }.orEmpty()
    }

    /** Mutants: leave out the draft line, the button, or the way back; jump to another page on the change. */
    @Test
    fun aTranslationSaysThatItIsADraftAndEnglishIsOneTapAway() {
        val english = pages(app.createConfigurationContext(Configuration().apply { setLocale(Locale.ENGLISH) }).resources, teen = false)
        for (tag in listOf("ar", "fr", "tr", "ur", "id", "ms")) {
            setAppLocale(tag)
            val activity = EscapeTestSupport.awaitActivityResumed(app, ChildNoticeActivity::class.java) {
                app.startActivity(
                    ChildNoticeActivity.intent(app, teen = false)
                        .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TASK),
                )
            }
            val translated = pages(activity.resources, teen = false)
            assertNotEquals(tag, english[1].first(), translated[1].first())
            val draft = activity.getString(R.string.child_notice_draft)
            text(draft)
            tap(activity.getString(R.string.child_notice_next))
            startsWith(translated[1].first())
            text(draft)
            saveFrame("child-notice-$tag-page2-draft")
            tap("English")
            startsWith(english[1].first())
            assertFalse("$tag: English is the approved text", device.hasObject(By.pkg(ownPkg).text(draft)))
            val locale = Locale.forLanguageTag(tag)
            tap(locale.getDisplayLanguage(locale))
            startsWith(translated[1].first())
        }
    }

    /** Mutant: drop the bar colours, and dark icons stand on a black bar. */
    @Test
    fun theStatusBarTakesThePageColourOnALightPage() {
        EscapeTestSupport.awaitActivityResumed(app, ChildNoticeActivity::class.java) {
            app.startActivity(
                ChildNoticeActivity.intent(app, teen = false)
                    .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TASK),
            )
        }
        text(app.getString(R.string.child_notice_next))
        device.waitForIdle()
        val shot = checkNotNull(instrumentation.uiAutomation.takeScreenshot()).copy(Bitmap.Config.ARGB_8888, false)
        saveFrame("child-notice-en-page1-light", shot)
        // The left edge holds no icon and no word.
        assertEquals(Integer.toHexString(shot.getPixel(2, shot.height / 2)), Integer.toHexString(shot.getPixel(2, 2)))
    }

    @Test
    fun darkFrame() {
        EscapeTestSupport.runShell(instrumentation, "cmd uimode night yes")
        EscapeTestSupport.awaitActivityResumed(app, ChildNoticeActivity::class.java) {
            app.startActivity(
                ChildNoticeActivity.intent(app, teen = false)
                    .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TASK),
            )
        }
        text(app.getString(R.string.child_notice_next))
        saveFrame("child-notice-en-page1-dark")
    }

    private fun pages(from: Resources, teen: Boolean): List<List<String>> {
        fun raw(id: Int) = from.openRawResource(id).bufferedReader().use { it.readText() }
        return ChildNotice.pages(raw(R.raw.child_notice), raw(R.raw.child_notice_teen), teen)
    }

    private fun startsWith(words: String) {
        val start = words.take(24)
        assertNotNull("'$start' is on screen", device.wait(Until.findObject(By.pkg(ownPkg).textStartsWith(start)), TIMEOUT))
    }

    /** Saves a page from its top to its end, one frame for each screen of it: `-a`, `-b` and so on. */
    private fun savePage(name: String, firstWords: String) {
        // A resumed activity can still be blank, so the first frame waits for the page's own words.
        startsWith(firstWords)
        val page = UiScrollable(UiSelector().scrollable(true))
        runCatching { page.scrollToBeginning(MAX_FRAMES) }
        var last: Bitmap? = null
        for (part in 0 until MAX_FRAMES) {
            device.waitForIdle()
            val shot = instrumentation.uiAutomation.takeScreenshot() ?: return
            if (last?.sameAs(shot) == true) return
            saveFrame("$name-${'a' + part}", shot)
            last = shot
            if (runCatching { page.scrollForward(SCROLL_STEPS) }.isFailure) return
        }
    }

    private fun saveFrame(name: String, shot: Bitmap? = instrumentation.uiAutomation.takeScreenshot()) {
        val directory = InstrumentationRegistry.getArguments().getString("additionalTestOutputDir") ?: return
        if (shot == null) return
        File(directory, "$name.png").outputStream().use { shot.compress(Bitmap.CompressFormat.PNG, 100, it) }
    }

    /** Taps [text]. A page change replaces the button between finding and tapping it, so a stale one is found again. */
    private fun tap(text: String) {
        repeat(3) {
            try {
                text(text).click()
                device.waitForIdle()
                return
            } catch (_: StaleObjectException) {
                device.waitForIdle()
            }
        }
        text(text).click()
    }

    /** Finds [text], scrolling to it when it is below the fold. */
    private fun text(text: String): UiObject2 {
        val selector = By.pkg(ownPkg).text(text)
        device.wait(Until.findObject(selector), 2_000L)?.let { return it }
        runCatching { UiScrollable(UiSelector().scrollable(true)).scrollIntoView(UiSelector().text(text)) }
        val found = device.wait(Until.findObject(selector), TIMEOUT)
        assertNotNull("'$text' can be reached (focus: ${EscapeTestSupport.focusSummary(instrumentation)})", found)
        return found!!
    }

    private fun setAppLocale(tag: String) {
        val value = tag.ifEmpty { "\"\"" }
        EscapeTestSupport.runShell(instrumentation, "cmd locale set-app-locales $ownPkg --user current --locales $value")
    }

    private companion object {
        const val TEST_DEVICE_ID = "test-device-1374"
        const val ADDRESS = "support@osratech.com"
        const val TEEN_PAGES = 6
        const val MAX_FRAMES = 12

        /** Slow enough that the page stops where the finger stops, so no line is skipped between two frames. */
        const val SCROLL_STEPS = 60
        val TIMEOUT = EscapeTestSupport.DEFAULT_TIMEOUT_MS
    }
}
