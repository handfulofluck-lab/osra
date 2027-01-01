package com.familyshield.agent.escape

import android.app.Application
import android.content.Intent
import android.os.SystemClock
import android.provider.Settings
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import androidx.test.uiautomator.By
import androidx.test.uiautomator.UiDevice
import androidx.test.uiautomator.Until
import com.familyshield.agent.R
import com.familyshield.agent.di.WorkerEntryPoint
import com.familyshield.agent.location.LocationOffBlockActivity
import com.familyshield.agent.location.LocationOffState
import com.familyshield.agent.location.LocationPageOpening
import com.familyshield.agent.setup.SetupCompletionStore
import dagger.hilt.android.EntryPointAccessors
import java.util.regex.Pattern
import kotlinx.coroutines.runBlocking
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith

/**
 * #1438: with Location off, our button "Open location settings" leads to that page and it stays in front. On a Samsung A33
 * our own page covered it again after 87 ms. Every other page of Settings is still covered.
 *
 * Mutants that break this test: no time for the page to open; the time never ends.
 */
@RunWith(AndroidJUnit4::class)
class LocationPageOpensInstrumentedTest {

    private val instrumentation = InstrumentationRegistry.getInstrumentation()
    private val targetContext = instrumentation.targetContext
    private val app: Application
        get() = targetContext.applicationContext as Application

    private lateinit var device: UiDevice
    private lateinit var server: LocalRulesServer
    private lateinit var entry: WorkerEntryPoint

    @Before
    fun setUp() {
        device = EscapeTestSupport.configureUiDevice(instrumentation)
        EscapeTestSupport.ensureAccessibilityMonitorBound(instrumentation, targetContext)
        EscapeTestSupport.clearLockAndDismiss(targetContext)
        LocationOffState.clear(app)

        server = LocalRulesServer()
        entry = EntryPointAccessors.fromApplication(app, WorkerEntryPoint::class.java)
        runBlocking {
            val saved = entry.agentSettings().savePairing(
                baseUrl = server.baseUrl,
                deviceJwt = "test-jwt-location-page",
                deviceId = TEST_DEVICE_ID,
                childId = "test-child-location-page",
                hmacSecret = "test-hmac",
            )
            assertTrue("Synthetic test pairing must persist in AgentSettings", saved)
            assertNotNull("The empty rules must load", entry.ruleRepository().refresh())
        }
        SetupCompletionStore.markCompleted(app, TEST_DEVICE_ID)
        EscapeTestSupport.clearBlockAndDismiss(instrumentation, targetContext, entry)
    }

    @After
    fun tearDown() {
        LocationPageOpening.cancel()
        runCatching { setLocation(on = true) }
        runCatching { LocationOffState.clear(app) }
        runCatching { EscapeTestSupport.runShell(instrumentation, "am force-stop $SETTINGS") }
        runCatching { runBlocking { entry.agentSettings().clearPairing() } }
        runCatching { server.close() }
        device.pressHome()
        device.wait(Until.gone(By.pkg(targetContext.packageName)), 3_000L)
    }

    @Test
    fun ourButtonOpensTheLocationPageAndNoOtherPageOfSettings() {
        // The page that Settings showed last is another one, as on a phone on which the child looked around first.
        // Their first start on a phone that has just been switched on is slow.
        setLocation(on = true)
        startSettings(Settings.ACTION_SETTINGS)
        must("Settings must open while Location is on", device.wait(Until.hasObject(By.pkg(SETTINGS)), 30_000L) == true)
        EscapeTestSupport.awaitActivityResumed(app, LocationOffBlockActivity::class.java) { setLocation(on = false) }

        // Twice: the second time Settings already know the page.
        repeat(2) { round ->
            val button = By.pkg(targetContext.packageName)
                .text(Pattern.compile(Pattern.quote(targetContext.getString(R.string.location_off_open_settings)), Pattern.CASE_INSENSITIVE))
            val clickReturned = checkNotNull(
                device.wait(Until.findObject(button), EscapeTestSupport.DEFAULT_TIMEOUT_MS),
            ) { "No button; ${front()}" }.click()
            val openingRemainingAfterClickMs = LocationPageOpening.remainingMs(SystemClock.uptimeMillis())
            must(
                "Round $round: button click returned $clickReturned; openingRemainingAfterClickMs=$openingRemainingAfterClickMs",
                clickReturned,
            )
            // Wait for Android's actual page, not for a fixed number of seconds. A slow start is not a crash.
            must(
                "Round $round: the Location page is in front; openingRemainingAfterClickMs=$openingRemainingAfterClickMs",
                waitFor(timeoutMs = 30_000L) { "LocationSettingsActivity" in focus() },
            )
            // Once it is there, our page must not return over it during the rest of the opening window.
            val until = SystemClock.elapsedRealtime() + LocationPageOpening.LOAD_MS + 2_000L
            while (SystemClock.elapsedRealtime() < until) {
                must("Round $round: our page covers the Location settings", !LocationOffBlockActivity.isShowing)
                SystemClock.sleep(50L)
            }

            // From there, the main page of Settings is closed as before.
            EscapeTestSupport.awaitActivityResumed(app, LocationOffBlockActivity::class.java) { startSettings(Settings.ACTION_SETTINGS) }
        }
        EscapeTestSupport.awaitActivityDestroyed(app, LocationOffBlockActivity::class.java) { setLocation(on = true) }
    }

    /** Looks at the phone only when it failed, so that the look doesn't take the time that is measured. */
    private fun must(what: String, holds: Boolean) {
        if (!holds) throw AssertionError("$what; ${front()}")
    }

    private fun focus() = EscapeTestSupport.focusSummary(instrumentation)

    /** What is in front, which rules showed the block, and whether Android started the requested page. */
    private fun front(): String {
        val rows = EscapeTestSupport.runShell(
            instrumentation,
            "logcat -d -v time -s AccessibilityMonitor:I LocationOffController:I LocationPageOpening:I ActivityTaskManager:I ActivityManager:I",
        ).lineSequence().filter {
            "#1438" in it || "LOCATION_SOURCE_SETTINGS" in it || "LocationSettingsActivity" in it || "named_after_ms=" in it
        }.toList().takeLast(12)
        return "${focus()}; ${rows.joinToString(" | ")}"
    }

    private fun waitFor(timeoutMs: Long = EscapeTestSupport.DEFAULT_TIMEOUT_MS, condition: () -> Boolean): Boolean {
        val until = SystemClock.elapsedRealtime() + timeoutMs
        while (!condition()) {
            if (SystemClock.elapsedRealtime() > until) return false
            SystemClock.sleep(50L)
        }
        return true
    }

    private fun startSettings(action: String) {
        EscapeTestSupport.runShell(instrumentation, "am start -a $action -f ${Integer.toHexString(Intent.FLAG_ACTIVITY_NEW_TASK).let { "0x$it" }}")
    }

    private fun setLocation(on: Boolean) {
        EscapeTestSupport.runShell(instrumentation, "cmd location set-location-enabled $on --user 0")
        val until = SystemClock.elapsedRealtime() + 5_000L
        while (LocationOffState.isSystemLocationEnabled(app) != on && SystemClock.elapsedRealtime() < until) SystemClock.sleep(100L)
        assertEquals("The emulator's Location switch", on, LocationOffState.isSystemLocationEnabled(app))
    }

    private companion object {
        const val SETTINGS = "com.android.settings"
        const val TEST_DEVICE_ID = "test-device-location-page"
    }
}
