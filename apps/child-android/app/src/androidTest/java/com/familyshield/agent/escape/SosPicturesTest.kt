package com.familyshield.agent.escape

import android.app.Application
import android.content.Intent
import android.content.res.Configuration
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import androidx.test.uiautomator.By
import androidx.test.uiautomator.UiDevice
import androidx.test.uiautomator.UiObject2
import androidx.test.uiautomator.Until
import com.familyshield.agent.R
import com.familyshield.agent.di.WorkerEntryPoint
import com.familyshield.agent.setup.SetupCompletionStore
import com.familyshield.agent.sos.SosActivity
import dagger.hilt.android.EntryPointAccessors
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import java.util.Locale
import java.util.regex.Pattern

/** Pictures for the UI/UX Bureau (#2056). Never merged: this branch only makes pictures. */
@RunWith(AndroidJUnit4::class)
class SosPicturesTest {
    private val instrumentation = InstrumentationRegistry.getInstrumentation()
    private val context = instrumentation.targetContext
    private val app get() = context.applicationContext as Application
    private val pkg get() = context.packageName
    private lateinit var device: UiDevice

    private fun shell(command: String) = EscapeTestSupport.runShell(instrumentation, command)

    @Test
    fun pictures() {
        device = EscapeTestSupport.configureUiDevice(instrumentation)
        EscapeTestSupport.ensureAccessibilityMonitorBound(instrumentation, context)
        EscapeTestSupport.clearLockAndDismiss(context)
        val server = LocalRulesServer()
        val entry = EntryPointAccessors.fromApplication(app, WorkerEntryPoint::class.java)
        runBlocking {
            assertTrue(entry.agentSettings().savePairing(server.baseUrl, "test-jwt-pics", "test-device-pics", "test-child-pics", "test-hmac"))
        }
        SetupCompletionStore.markCompleted(app, "test-device-pics")
        // A paired phone without rules blocks every window, so load the empty ones first.
        assertNotNull("rules load", runBlocking { entry.ruleRepository().refresh() })
        EscapeTestSupport.clearBlockAndDismiss(instrumentation, context, entry)
        // The slow hosted emulator shows "isn't responding" windows for its own home screen over the page.
        shell("settings put global hide_error_dialogs 1")
        EscapeTestSupport.dismissSystemNotRespondingDialog(device)
        shell("mkdir -p /sdcard/Download/sos")
        for (large in listOf(false, true)) {
            if (large) {
                // 720 px at 360 dpi is 320 dp wide.
                shell("wm size 720x1280")
                shell("wm density 360")
                shell("settings put system font_scale 2.0")
            }
            for (language in listOf("en", "ar")) {
                shell("cmd locale set-app-locales $pkg --user current --locales $language")
                device.waitForIdle()
                val name = "$language-${if (large) "200-percent-320" else "normal"}"
                countdown(language, "$name-countdown", scroll = false)
                if (large) countdown(language, "$name-countdown-scrolled", scroll = true)
                sent(language, name, large)
            }
        }
    }

    private fun word(language: String, id: Int): String {
        val config = Configuration(context.resources.configuration).apply { setLocale(Locale(language)) }
        return context.createConfigurationContext(config).getString(id)
    }

    private fun find(language: String, id: Int, timeoutMs: Long = 8_000L): UiObject2? =
        device.wait(Until.findObject(By.pkg(pkg).text(Pattern.compile(Pattern.quote(word(language, id)), Pattern.CASE_INSENSITIVE))), timeoutMs)

    private fun press(language: String) {
        EscapeTestSupport.awaitActivityResumed(app, SosActivity::class.java) {
            app.startActivity(Intent(app, SosActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
        }
        EscapeTestSupport.dismissSystemNotRespondingDialog(device)
        val button = find(language, R.string.sos_button, 20_000L)
        if (button == null) {
            shot("debug-$language")
            val tree = java.io.ByteArrayOutputStream().also { device.dumpWindowHierarchy(it) }.toString()
            throw AssertionError("$language: no SOS button; focus: ${EscapeTestSupport.focusSummary(instrumentation)}; pkg=$pkg; $tree")
        }
        button.click()
    }

    private fun close(language: String) = EscapeTestSupport.awaitActivityDestroyed(app, SosActivity::class.java) {
        if (!device.hasObject(By.pkg(pkg).text(Pattern.compile(Pattern.quote(word(language, R.string.sos_close)), Pattern.CASE_INSENSITIVE)))) toTheEnd()
        val button = find(language, R.string.sos_close)
        assertNotNull("$language: Close", button)
        button!!.click()
    }

    private fun shot(name: String) = shell("screencap -p /sdcard/Download/sos/$name.png")

    private fun toTheEnd() = device.swipe(device.displayWidth / 2, device.displayHeight * 3 / 4, device.displayWidth / 2, device.displayHeight / 5, 10)

    private fun countdown(language: String, name: String, scroll: Boolean) {
        press(language)
        assertNotNull("$name: the countdown", find(language, R.string.sos_stay_calm))
        if (scroll) toTheEnd()
        shot(name)
        if (!scroll) toTheEnd()
        val cancel = find(language, R.string.sos_cancel, 2_000L)
        assertNotNull("$name: still counting after the picture", cancel)
        cancel!!.click()
        close(language)
    }

    private fun sent(language: String, name: String, large: Boolean) {
        press(language)
        assertNotNull("$name: the sent page", find(language, R.string.sos_sent_title, 20_000L))
        device.waitForIdle()
        shot("$name-sent")
        if (large) {
            toTheEnd()
            assertNotNull("$name: Close can be reached", find(language, R.string.sos_close))
            device.waitForIdle()
            shot("$name-sent-scrolled")
        }
        close(language)
    }
}
