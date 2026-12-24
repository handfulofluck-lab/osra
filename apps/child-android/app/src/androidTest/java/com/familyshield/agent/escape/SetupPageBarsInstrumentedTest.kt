package com.familyshield.agent.escape

import android.app.Application
import android.content.Intent
import android.graphics.Bitmap
import android.graphics.Color
import android.widget.Button
import android.widget.EditText
import androidx.compose.ui.graphics.toArgb
import androidx.core.view.WindowCompat
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import androidx.test.uiautomator.By
import androidx.test.uiautomator.UiDevice
import androidx.test.uiautomator.UiScrollable
import androidx.test.uiautomator.UiSelector
import androidx.test.uiautomator.Until
import com.familyshield.agent.R
import com.familyshield.agent.di.WorkerEntryPoint
import com.familyshield.agent.security.TamperGuardActivity
import com.familyshield.agent.setup.PairingActivity
import com.familyshield.agent.setup.SetupCompletionStore
import com.familyshield.agent.ui.theme.OsraTheme
import dagger.hilt.android.EntryPointAccessors
import kotlinx.coroutines.runBlocking
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith

/**
 * #442: the setup and child home pages share one activity, whose status and navigation bars were grey and black on
 * a light page. This opens both kinds of page it draws, child home (Compose) and parent settings (plain views, light
 * even in dark mode), with the phone in light and in dark mode.
 *
 * On child home the bottom bar continues the tab bar above it, so it has that colour instead (UI/UX Bureau, #2063).
 *
 * Mutant: drop a bar colour in `PairingActivity.paintBars`, pass the wrong `light`, or drop `tabBar = true` -> this fails.
 */
@RunWith(AndroidJUnit4::class)
class SetupPageBarsInstrumentedTest {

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
                    deviceJwt = "test-jwt-442-bars",
                    deviceId = TEST_DEVICE_ID,
                    childId = "test-child-442-bars",
                ),
            )
        }
        SetupCompletionStore.markCompleted(app, TEST_DEVICE_ID)
    }

    @After
    fun tearDown() {
        runCatching { EscapeTestSupport.runShell(instrumentation, "cmd uimode night no") }
        runCatching { EscapeTestSupport.clearParentCodeAndGrace(targetContext) }
        runCatching { runBlocking { entry.agentSettings().clearPairing() } }
        runCatching { server.close() }
        device.pressHome()
        device.wait(Until.gone(By.pkg(ownPkg)), 5_000L)
        device.waitForIdle()
    }

    @Test
    fun lightMode() = barsTakeThePageColour(night = false)

    @Test
    fun darkMode() = barsTakeThePageColour(night = true)

    /** Throwaway (verify/2063-bars-pictures, never merged): the first setup page, not paired, in both modes. */
    @Test
    fun setupPagePictures() {
        runBlocking { entry.agentSettings().clearPairing() }
        EscapeTestSupport.runShell(instrumentation, "settings put global hide_error_dialogs 1")
        EscapeTestSupport.runShell(instrumentation, "am broadcast -a android.intent.action.CLOSE_SYSTEM_DIALOGS")
        try {
            for (night in listOf(false, true)) for (tag in listOf("en", "ar")) {
                EscapeTestSupport.runShell(instrumentation, "cmd uimode night ${if (night) "yes" else "no"}")
                EscapeTestSupport.runShell(instrumentation, "cmd locale set-app-locales $ownPkg --user current --locales $tag")
                repeat(2) {
                    app.startActivity(
                        Intent(app, PairingActivity::class.java)
                            .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TASK),
                    )
                    Thread.sleep(4_000)
                }
                picture("setup-$tag-${if (night) "dark" else "light"}")
            }
        } finally {
            EscapeTestSupport.runShell(instrumentation, "cmd locale set-app-locales $ownPkg --user current --locales \"\"")
        }
    }

    private fun picture(name: String) {
        EscapeTestSupport.runShell(instrumentation, "mkdir -p /sdcard/Download/shots")
        EscapeTestSupport.runShell(instrumentation, "screencap -p /sdcard/Download/shots/$name.png")
    }

    private fun barsTakeThePageColour(night: Boolean) {
        EscapeTestSupport.runShell(instrumentation, "settings put global hide_error_dialogs 1")
        EscapeTestSupport.runShell(instrumentation, "cmd uimode night ${if (night) "yes" else "no"}")
        device.pressHome()
        device.waitForIdle()
        val pairing = EscapeTestSupport.awaitActivityResumed(app, PairingActivity::class.java, timeoutMs = 12_000L) {
            app.startActivity(
                Intent(app, PairingActivity::class.java)
                    .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TASK),
            )
        }
        val parentSettings = targetContext.getString(R.string.c01_parent_settings)
        reach(parentSettings)
        picture("home-${if (night) "dark" else "light"}")
        checkBars("child home", pairing, light = !night, bottom = OsraTheme.paletteFor(night).card.toArgb())

        val guard = EscapeTestSupport.awaitActivityResumed(app, TamperGuardActivity::class.java) { reach(parentSettings).click() }
        EscapeTestSupport.awaitActivityDestroyed(app, TamperGuardActivity::class.java) {
            instrumentation.runOnMainSync {
                val views = guard.window.decorView
                EscapeTestSupport.findViews(views, EditText::class.java).single().setText(EscapeTestSupport.validTestCode())
                EscapeTestSupport.findViews(views, Button::class.java)
                    .first { it.text.toString() == targetContext.getString(R.string.pin_gate_continue) }.performClick()
            }
        }
        Thread.sleep(3_000)
        picture("settings-before-${if (night) "dark" else "light"}")
        reach(targetContext.getString(R.string.status_paired_title))
        picture("settings-${if (night) "dark" else "light"}")
        checkBars("parent settings", pairing, light = true)
    }

    private fun checkBars(page: String, activity: PairingActivity, light: Boolean, bottom: Int? = null) {
        device.waitForIdle()
        val shot = checkNotNull(instrumentation.uiAutomation.takeScreenshot()).copy(Bitmap.Config.ARGB_8888, false)
        // The left edge holds no icon and no word.
        val middle = shot.getPixel(2, shot.height / 2)
        assertEquals("$page: a light page", light, Color.luminance(middle) > 0.5f)
        assertEquals("$page: status bar", Integer.toHexString(middle), Integer.toHexString(shot.getPixel(2, 2)))
        assertEquals("$page: navigation bar", Integer.toHexString(bottom ?: middle), Integer.toHexString(shot.getPixel(2, shot.height - 3)))
        var darkIcons = false
        instrumentation.runOnMainSync {
            darkIcons = WindowCompat.getInsetsController(activity.window, activity.window.decorView).isAppearanceLightStatusBars
        }
        assertEquals("$page: dark icons on a light bar only", light, darkIcons)
    }

    private fun reach(text: String) = By.pkg(ownPkg).text(text).let { selector ->
        device.wait(Until.findObject(selector), 3_000L) ?: run {
            runCatching { UiScrollable(UiSelector().scrollable(true)).scrollIntoView(UiSelector().text(text)) }
            val found = device.wait(Until.findObject(selector), EscapeTestSupport.DEFAULT_TIMEOUT_MS)
            assertNotNull("'$text' can be reached (focus: ${EscapeTestSupport.focusSummary(instrumentation)})", found)
            found!!
        }
    }

    private companion object {
        const val TEST_DEVICE_ID = "test-device-442-bars"
    }
}
