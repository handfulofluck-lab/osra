package com.familyshield.agent.escape

import android.app.Application
import android.content.Context
import android.content.Intent
import android.content.res.Configuration
import android.graphics.Bitmap
import android.graphics.Color
import android.view.View
import android.widget.Button
import android.widget.EditText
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
import com.familyshield.agent.data.RuleRepository
import com.familyshield.agent.di.WorkerEntryPoint
import com.familyshield.agent.security.TamperGuardActivity
import com.familyshield.agent.setup.AppInfoSharing
import com.familyshield.agent.setup.DisclosureActivity
import com.familyshield.agent.setup.DisclosureTopic
import com.familyshield.agent.setup.PairingActivity
import com.familyshield.agent.setup.SetupCompletionStore
import dagger.hilt.android.EntryPointAccessors
import java.util.Locale
import kotlinx.coroutines.runBlocking
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith

/**
 * #442, ADR-0021 decision 6, on the emulator: "Open accessibility settings" shows the disclosure, Not now returns to
 * parent settings without opening Android's settings, Agree opens them, and the screen shows again the next time.
 * The second test reads every disclosure in all seven languages at double text size. The third checks that at
 * normal size the line that says who may agree is in view together with the button, without scrolling.
 *
 * Mutants: let Not now return RESULT_OK, or open the settings from the button directly -> the first test fails.
 * Take the buttons out of the scrolling column at large text -> the second test cannot reach them on a small screen.
 * Move the line for parents back into the text -> the third test does not see it on the long Accessibility screen.
 */
@RunWith(AndroidJUnit4::class)
class DisclosureInstrumentedTest {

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
        entry = EntryPointAccessors.fromApplication(app, WorkerEntryPoint::class.java)
        runBlocking {
            assertTrue(
                entry.agentSettings().savePairing(
                    baseUrl = server.baseUrl,
                    deviceJwt = "test-jwt-442",
                    deviceId = TEST_DEVICE_ID,
                    childId = "test-child-442",
                    hmacSecret = "test-hmac",
                ),
            )
        }
        SetupCompletionStore.markCompleted(app, TEST_DEVICE_ID)
        // A paired phone with no rules blocks every app that is not essential, Android's settings included, and that
        // block screen then stays behind these screens. This rule set blocks nothing.
        assertNotNull("rules load from LocalRulesServer", runBlocking { entry.ruleRepository().refresh() })
        assertNotEquals("no block rule left over", RuleRepository.Decision.BLOCK, entry.ruleRepository().evaluate(SETTINGS_PKG))
        device.pressHome()
        device.waitForIdle()
    }

    @After
    fun tearDown() {
        runCatching { EscapeTestSupport.runShell(instrumentation, "settings put system font_scale 1.0") }
        runCatching { setAppLocale("") }
        runCatching { EscapeTestSupport.clearParentCodeAndGrace(targetContext) }
        runCatching { runBlocking { entry.agentSettings().clearPairing() } }
        runCatching { server.close() }
        device.pressHome()
        device.wait(Until.gone(By.pkg(ownPkg)), 5_000L)
        device.waitForIdle()
    }

    @Test
    fun accessibilityOpensOnlyAfterAgree() {
        val statusTitle = targetContext.getString(R.string.status_paired_title)
        val pairing = openParentSettings(statusTitle)

        openDisclosure(pairing)
        EscapeTestSupport.awaitActivityDestroyed(app, DisclosureActivity::class.java) {
            tap(targetContext.getString(R.string.disclosure_not_now))
        }
        assertTrue(
            "Not now returns to parent settings (focus: ${EscapeTestSupport.focusSummary(instrumentation)})",
            device.wait(Until.hasObject(By.pkg(ownPkg).text(statusTitle)), EscapeTestSupport.DEFAULT_TIMEOUT_MS),
        )
        assertTrue("Not now never opens Android's settings", !device.hasObject(By.pkg(SETTINGS_PKG)))

        openDisclosure(pairing)
        tap(targetContext.getString(R.string.disclosure_agree))
        assertTrue(
            "Agree opens Android's settings (focus: ${EscapeTestSupport.focusSummary(instrumentation)})",
            device.wait(Until.hasObject(By.pkg(SETTINGS_PKG)), EscapeTestSupport.DEFAULT_TIMEOUT_MS),
        )
    }

    @Test
    fun everyLanguageIsReadableAtDoubleTextSize() {
        EscapeTestSupport.runShell(instrumentation, "settings put system font_scale 2.0")
        for (tag in listOf("en", "ar", "tr", "ur", "id", "ms", "fr")) {
            setAppLocale(tag)
            val words = localized(tag)
            for (topic in DisclosureTopic.values()) {
                val where = "$tag ${topic.name}"
                val activity = EscapeTestSupport.awaitActivityResumed(app, DisclosureActivity::class.java) {
                    app.startActivity(
                        Intent(app, DisclosureActivity::class.java)
                            .putExtra(DisclosureActivity.EXTRA_TOPIC, topic.name)
                            .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TASK),
                    )
                }
                val titleShown = device.wait(
                    Until.hasObject(By.pkg(ownPkg).text(words.getString(topic.titleRes))),
                    EscapeTestSupport.DEFAULT_TIMEOUT_MS,
                )
                assertTrue("$where: title (focus: ${EscapeTestSupport.focusSummary(instrumentation)})", titleShown)
                assertEquals("$where: text size", 2.0f, activity.resources.configuration.fontScale, 0.01f)
                assertEquals(
                    "$where: direction",
                    if (tag == "ar" || tag == "ur") View.LAYOUT_DIRECTION_RTL else View.LAYOUT_DIRECTION_LTR,
                    activity.resources.configuration.layoutDirection,
                )
                button(words.getString(R.string.disclosure_agree))
                val notNow = button(words.getString(R.string.disclosure_not_now))
                EscapeTestSupport.awaitActivityDestroyed(app, DisclosureActivity::class.java) { notNow.click() }
            }
        }
    }

    @Test
    fun whoMayAgreeIsInViewWithTheButton() {
        for (topic in DisclosureTopic.values()) {
            EscapeTestSupport.awaitActivityResumed(app, DisclosureActivity::class.java) {
                app.startActivity(
                    Intent(app, DisclosureActivity::class.java)
                        .putExtra(DisclosureActivity.EXTRA_TOPIC, topic.name)
                        .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TASK),
                )
            }
            val line = shownNow(topic, R.string.disclosure_who_agrees)
            val agree = shownNow(topic, R.string.disclosure_agree)
            val notNow = shownNow(topic, R.string.disclosure_not_now)
            assertTrue("${topic.name}: the line is above Agree", line.visibleBounds.bottom <= agree.visibleBounds.top)
            assertTrue("${topic.name}: Agree is above Not now", agree.visibleBounds.bottom <= notNow.visibleBounds.top)
            EscapeTestSupport.awaitActivityDestroyed(app, DisclosureActivity::class.java) { notNow.click() }
        }
    }

    /** Mutant: drop the bar colours in the activity, and dark icons stand on a black bar (up to Android 14). */
    @Test
    fun theStatusBarTakesThePageColourOnALightPage() {
        for (topic in DisclosureTopic.values()) {
            EscapeTestSupport.awaitActivityResumed(app, DisclosureActivity::class.java) {
                app.startActivity(
                    Intent(app, DisclosureActivity::class.java)
                        .putExtra(DisclosureActivity.EXTRA_TOPIC, topic.name)
                        .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TASK),
                )
            }
            shownNow(topic, R.string.disclosure_not_now)
            device.waitForIdle()
            val shot = checkNotNull(instrumentation.uiAutomation.takeScreenshot()).copy(Bitmap.Config.ARGB_8888, false)
            val page = shot.getPixel(2, shot.height / 2)
            assertTrue("${topic.name}: the page is light", Color.luminance(page) > 0.5f)
            // The left edge holds no icon and no word.
            assertEquals("${topic.name}: status bar", Integer.toHexString(page), Integer.toHexString(shot.getPixel(2, 2)))
            // Looked up again: the object from before the screenshot can be stale by now.
            EscapeTestSupport.awaitActivityDestroyed(app, DisclosureActivity::class.java) {
                shownNow(topic, R.string.disclosure_not_now).click()
            }
        }
    }

    /**
     * A phone that was paired before this build: the question never comes by itself, and "Finish setup" leads to the
     * parent PIN first. Mutants: ask on resume, or open it from `onFinishSetup` outside `requirePin`, and this fails;
     * drop `askAgainFromList` and the list does not open after Not now.
     */
    @Test
    fun aPairedPhoneAsksAboutAppInformationOnlyBehindTheParentPin() {
        AppInfoSharing.clear(app)
        val guard = openFinishSetupGuard()
        assertTrue(
            "no question without the PIN",
            !device.wait(Until.hasObject(By.pkg(ownPkg).text(targetContext.getString(R.string.disclosure_agree))), 3_000L),
        )
        assertEquals(AppInfoSharing.Choice.UNDECIDED, AppInfoSharing.choice(app))
        assertTrue("nothing is shared before an answer", !AppInfoSharing.isShared(app))

        EscapeTestSupport.awaitActivityResumed(app, DisclosureActivity::class.java, timeoutMs = 12_000L) { enterPin(guard) }
        shownNow(DisclosureTopic.APP_INFO, R.string.disclosure_app_info_title)
        EscapeTestSupport.awaitActivityDestroyed(app, DisclosureActivity::class.java) {
            button(targetContext.getString(R.string.disclosure_not_now)).click()
        }
        assertEquals(AppInfoSharing.Choice.DECLINED, AppInfoSharing.choice(app))
        assertTrue("nothing is shared after Not now", !AppInfoSharing.isShared(app))

        // Later, "Finish setup" opens the list behind the PIN, and its Usage access row asks again.
        device.pressHome()
        device.wait(Until.gone(By.pkg(ownPkg)), 5_000L)
        enterPin(openFinishSetupGuard())
        EscapeTestSupport.awaitActivityResumed(app, DisclosureActivity::class.java, timeoutMs = 12_000L) {
            tap(targetContext.getString(R.string.c05_grant_usage_button))
        }
        shownNow(DisclosureTopic.APP_INFO, R.string.disclosure_app_info_title)
    }

    /** Mutant: drop `AppInfoSharing.agree` from the agreed branch and this fails. */
    @Test
    fun agreeBehindTheParentPinSharesAppInformation() {
        AppInfoSharing.clear(app)
        val guard = openFinishSetupGuard()
        EscapeTestSupport.awaitActivityResumed(app, DisclosureActivity::class.java, timeoutMs = 12_000L) { enterPin(guard) }
        EscapeTestSupport.awaitActivityDestroyed(app, DisclosureActivity::class.java) {
            button(targetContext.getString(R.string.disclosure_agree)).click()
        }
        val until = android.os.SystemClock.uptimeMillis() + 5_000L
        while (!AppInfoSharing.isShared(app) && android.os.SystemClock.uptimeMillis() < until) Thread.sleep(100)
        assertTrue("Agree behind the PIN shares", AppInfoSharing.isShared(app))
        device.pressHome() // Agree opens Android's usage access page
    }

    private fun openFinishSetupGuard(): TamperGuardActivity {
        EscapeTestSupport.awaitActivityResumed(app, PairingActivity::class.java, timeoutMs = 12_000L) {
            app.startActivity(
                Intent(app, PairingActivity::class.java)
                    .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TASK),
            )
        }
        return EscapeTestSupport.awaitActivityResumed(app, TamperGuardActivity::class.java) {
            tap(targetContext.getString(R.string.c01_finish_setup_title))
        }
    }

    private fun enterPin(guard: TamperGuardActivity) {
        val continueText = targetContext.getString(R.string.pin_gate_continue)
        EscapeTestSupport.awaitActivityDestroyed(app, TamperGuardActivity::class.java) {
            instrumentation.runOnMainSync {
                val root = guard.window.decorView
                EscapeTestSupport.findViews(root, EditText::class.java).single().setText(EscapeTestSupport.validTestCode())
                EscapeTestSupport.findViews(root, Button::class.java).first { it.text.toString() == continueText }.performClick()
            }
        }
    }

    /** On the screen without any scrolling. */
    private fun shownNow(topic: DisclosureTopic, id: Int): UiObject2 {
        val text = targetContext.getString(id)
        val found = device.wait(Until.findObject(By.pkg(ownPkg).text(text)), EscapeTestSupport.DEFAULT_TIMEOUT_MS)
        assertNotNull("${topic.name}: '$text' is in view", found)
        return found!!
    }

    private fun openParentSettings(statusTitle: String): PairingActivity {
        val pairing = EscapeTestSupport.awaitActivityResumed(app, PairingActivity::class.java, timeoutMs = 12_000L) {
            app.startActivity(
                Intent(app, PairingActivity::class.java)
                    .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TASK),
            )
        }
        val guard = EscapeTestSupport.awaitActivityResumed(app, TamperGuardActivity::class.java) {
            tap(targetContext.getString(R.string.c01_parent_settings))
        }
        enterPin(guard)
        assertTrue(
            "parent settings opens after the PIN",
            device.wait(Until.hasObject(By.pkg(ownPkg).text(statusTitle)), EscapeTestSupport.DEFAULT_TIMEOUT_MS),
        )
        return pairing
    }

    private fun openDisclosure(pairing: PairingActivity) {
        val label = targetContext.getString(R.string.status_open_accessibility)
        EscapeTestSupport.awaitActivityResumed(app, DisclosureActivity::class.java) {
            instrumentation.runOnMainSync {
                val open = EscapeTestSupport.findViews(pairing.window.decorView, Button::class.java)
                    .firstOrNull { it.text.toString() == label }
                assertNotNull("parent settings has '$label'", open)
                open!!.performClick()
            }
        }
    }

    /** Finds [text], scrolling to it when it is below the fold. */
    private fun button(text: String): UiObject2 {
        val selector = By.pkg(ownPkg).text(text)
        device.wait(Until.findObject(selector), 2_000L)?.let { return it }
        runCatching { UiScrollable(UiSelector().scrollable(true)).scrollIntoView(UiSelector().text(text)) }
        val found = device.wait(Until.findObject(selector), EscapeTestSupport.DEFAULT_TIMEOUT_MS)
        assertNotNull("'$text' can be reached (focus: ${EscapeTestSupport.focusSummary(instrumentation)})", found)
        return found!!
    }

    /**
     * Taps [text] once. The screen may be drawn again between finding and tapping, as Child Home is after it resumes;
     * the object is stale then and nothing was tapped, so it is looked up again. Any other failure stays a failure.
     */
    private fun tap(text: String) {
        repeat(TAP_LOOKUPS - 1) {
            try {
                return button(text).click()
            } catch (_: StaleObjectException) {
                device.waitForIdle()
            }
        }
        button(text).click()
    }

    private fun setAppLocale(tag: String) {
        val value = tag.ifEmpty { "\"\"" }
        EscapeTestSupport.runShell(instrumentation, "cmd locale set-app-locales $ownPkg --user current --locales $value")
    }

    private fun localized(tag: String): Context = targetContext.createConfigurationContext(
        Configuration(targetContext.resources.configuration).apply { setLocale(Locale.forLanguageTag(tag)) },
    )

    private companion object {
        const val TEST_DEVICE_ID = "test-device-442"
        const val SETTINGS_PKG = "com.android.settings"
        const val TAP_LOOKUPS = 3
    }
}
