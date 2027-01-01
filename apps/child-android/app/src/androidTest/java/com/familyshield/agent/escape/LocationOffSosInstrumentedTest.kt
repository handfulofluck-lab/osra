package com.familyshield.agent.escape

import android.app.Application
import android.content.Intent
import android.os.SystemClock
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import androidx.test.uiautomator.By
import androidx.test.uiautomator.UiDevice
import androidx.test.uiautomator.UiObject2
import androidx.test.uiautomator.Until
import com.familyshield.agent.R
import com.familyshield.agent.di.WorkerEntryPoint
import com.familyshield.agent.location.LocationOffBlockActivity
import com.familyshield.agent.location.LocationOffState
import com.familyshield.agent.setup.SetupCompletionStore
import com.familyshield.agent.sos.SosActivity
import dagger.hilt.android.EntryPointAccessors
import java.util.concurrent.TimeUnit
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
 * #2030: with Location switched off the whole phone is blocked by one page. A child in danger can send an SOS from
 * there, the block does not cover the SOS page, and closing SOS leads back to the block.
 *
 * Mutants that break this test: no SOS button on the page; the block raised over SOS; SOS closed to the home screen.
 */
@RunWith(AndroidJUnit4::class)
class LocationOffSosInstrumentedTest {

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
        LocationOffState.clear(app)

        server = LocalRulesServer()
        entry = EntryPointAccessors.fromApplication(app, WorkerEntryPoint::class.java)
        runBlocking {
            val saved = entry.agentSettings().savePairing(
                baseUrl = server.baseUrl,
                deviceJwt = "test-jwt-location-off",
                deviceId = TEST_DEVICE_ID,
                childId = "test-child-location-off",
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
        runCatching { setLocation(on = true) }
        runCatching { LocationOffState.clear(app) }
        runCatching {
            app.startActivity(
                Intent(app, SosActivity::class.java)
                    .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                    .putExtra(SosActivity.EXTRA_DISMISS, true),
            )
        }
        runCatching { runBlocking { entry.agentSettings().clearPairing() } }
        runCatching { server.close() }
        device.pressHome()
        device.wait(Until.gone(By.pkg(ownPkg)), 3_000L)
    }

    @Test
    fun sosWorksWhileLocationIsOffAndLeadsBackToTheBlock() {
        EscapeTestSupport.awaitActivityResumed(app, LocationOffBlockActivity::class.java) { setLocation(on = false) }

        val emergency = scrollTo(R.string.lock_emergency_call).visibleBounds.top
        assertTrue("Emergency call stays above SOS", emergency < scrollTo(R.string.c02_send_sos_row).visibleBounds.top)

        // The countdown runs to its end over the block, and the SOS reaches the server.
        openSos()
        val pressedAtMs = SystemClock.elapsedRealtime()
        find(R.string.sos_button).click()
        find(R.string.sos_stay_calm)
        val sos = server.sosPosts.poll(20, TimeUnit.SECONDS)
        assertNotNull("The SOS must reach the server while Location is off", sos)
        assertTrue("Not before the countdown ends", sos!!.receivedAtMs - pressedAtMs >= 5_000L)
        find(R.string.sos_sent_title)
        assertTrue("The SOS page is not covered by the block", SosActivity.isShowing)
        EscapeTestSupport.awaitActivityResumed(app, LocationOffBlockActivity::class.java) {
            find(R.string.sos_close).click()
        }
        find(R.string.location_off_block_title)

        // Back leads to the same place, and nothing was sent a second time.
        openSos()
        find(R.string.sos_button)
        EscapeTestSupport.awaitActivityResumed(app, LocationOffBlockActivity::class.java) { device.pressBack() }
        find(R.string.location_off_block_title)
        val first = keyOf(sos)
        generateSequence { server.sosPosts.poll() }.forEach { assertEquals("One press is one SOS", first, keyOf(it)) }

        EscapeTestSupport.awaitActivityDestroyed(app, LocationOffBlockActivity::class.java) { setLocation(on = true) }
    }

    private fun openSos() = EscapeTestSupport.awaitActivityResumed(app, SosActivity::class.java) {
        scrollTo(R.string.c02_send_sos_row).click()
    }

    private fun setLocation(on: Boolean) {
        EscapeTestSupport.runShell(instrumentation, "cmd location set-location-enabled $on --user 0")
        val until = SystemClock.elapsedRealtime() + 5_000L
        while (LocationOffState.isSystemLocationEnabled(app) != on && SystemClock.elapsedRealtime() < until) SystemClock.sleep(100L)
        assertEquals("The emulator's Location switch", on, LocationOffState.isSystemLocationEnabled(app))
    }

    private fun selector(id: Int) =
        By.pkg(ownPkg).text(Pattern.compile(Pattern.quote(targetContext.getString(id)), Pattern.CASE_INSENSITIVE))

    private fun find(id: Int): UiObject2 = checkNotNull(
        device.wait(Until.findObject(selector(id)), EscapeTestSupport.DEFAULT_TIMEOUT_MS),
    ) { "Not on the page: ${targetContext.getString(id)}; ${EscapeTestSupport.focusSummary(instrumentation)}" }

    /** The page scrolls on a small screen. */
    private fun scrollTo(id: Int): UiObject2 {
        find(R.string.location_off_block_title)
        if (!device.hasObject(selector(id))) {
            device.swipe(device.displayWidth / 2, device.displayHeight * 3 / 4, device.displayWidth / 2, device.displayHeight / 4, 20)
        }
        return find(id)
    }

    private fun keyOf(post: LocalRulesServer.SosPost): String =
        checkNotNull(Regex("\"dedupeKey\":\"([^\"]+)\"").find(post.body)) { "SOS without a dedupe key" }.groupValues[1]

    private companion object {
        const val TEST_DEVICE_ID = "test-device-location-off"
    }
}
