package com.familyshield.agent.escape

import android.app.Application
import android.content.Intent
import android.os.Process
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import androidx.test.uiautomator.By
import androidx.test.uiautomator.UiDevice
import androidx.test.uiautomator.Until
import com.familyshield.agent.R
import com.familyshield.agent.di.WorkerEntryPoint
import com.familyshield.agent.setup.SetupCompletionStore
import com.familyshield.agent.sos.SosActivity
import dagger.hilt.android.EntryPointAccessors
import kotlinx.coroutines.runBlocking
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import java.util.regex.Pattern

/**
 * #741 slice 3: on-emulator instrumentation tests for Child SOS pocket-dial guard (catalogue row AQ01).
 *
 * Verifies that the SOS countdown cannot skip straight to firing and cancels cleanly with zero
 * alert POSTs. (SOS over active Device Lock is tracked separately as #1852 so this PR stays
 * strictly test-only.) Zero production code changes and zero Thread.sleep calls.
 */
@RunWith(AndroidJUnit4::class)
class SosEscapeInstrumentedTest {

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

        server = LocalRulesServer()
        entry = EntryPointAccessors.fromApplication(app, WorkerEntryPoint::class.java)
        runBlocking {
            val saved = entry.agentSettings().savePairing(
                baseUrl = server.baseUrl,
                deviceJwt = "test-jwt-741-aq01",
                deviceId = TEST_DEVICE_ID,
                childId = TEST_CHILD_ID,
            )
            assertTrue("Synthetic test pairing must persist in AgentSettings", saved)
        }
        SetupCompletionStore.markCompleted(app, TEST_DEVICE_ID)
    }

    @After
    fun tearDown() {
        runCatching {
            app.startActivity(
                Intent(app, SosActivity::class.java)
                    .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                    .putExtra(SosActivity.EXTRA_DISMISS, true),
            )
        }
        runCatching { EscapeTestSupport.clearLockAndDismiss(targetContext) }
        runCatching { runBlocking { entry.agentSettings().clearPairing() } }
        runCatching { server.close() }
        device.pressHome()
        device.wait(Until.gone(By.pkg(targetContext.packageName)), 3_000L)
    }

    /**
     * #741 row AQ01 (pocket-dial guard & cancel): tapping the SOS button starts the cancelable
     * countdown without skipping directly to firing, and tapping Cancel transitions to the
     * cancelled state with zero alert POSTs to the server (checked immediately upon cancellation,
     * without sleeping for an additional countdown duration).
     *
     * Mutant that breaks this test: firing the SOS alert immediately on tap (skipping Counting)
     * or ignoring the Cancel button inside SosStateMachine.
     */
    @Test
    fun aq01_sosCountdownCanBeCanceledAndResistsFastPocketDialTaps() {
        val pidBefore = Process.myPid()
        val ownPkg = targetContext.packageName
        val sosButtonText = targetContext.getString(R.string.sos_button)
        val stayCalmText = targetContext.getString(R.string.sos_stay_calm)
        val cancelText = targetContext.getString(R.string.sos_cancel)
        val cancelledText = targetContext.getString(R.string.sos_cancelled)
        val closeText = targetContext.getString(R.string.sos_close)

        val sosBtnPattern = Pattern.compile(Pattern.quote(sosButtonText), Pattern.CASE_INSENSITIVE)
        val cancelPattern = Pattern.compile(Pattern.quote(cancelText), Pattern.CASE_INSENSITIVE)
        val closePattern = Pattern.compile(Pattern.quote(closeText), Pattern.CASE_INSENSITIVE)

        EscapeTestSupport.awaitActivityResumed(app, SosActivity::class.java) {
            app.startActivity(
                Intent(app, SosActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK),
            )
        }

        val sosBtn = device.wait(Until.findObject(By.pkg(ownPkg).text(sosBtnPattern)), EscapeTestSupport.DEFAULT_TIMEOUT_MS)
        assertNotNull("SOS button must be visible on SosActivity", sosBtn)
        sosBtn.click()

        // Countdown screen must appear (not immediate Alert sent).
        val countingVisible = device.wait(Until.hasObject(By.pkg(ownPkg).text(stayCalmText)), 4_000L)
        assertTrue(
            "SOS must enter cancelable countdown before sending (AQ01; currentPkg=${device.currentPackageName})",
            countingVisible,
        )
        assertEquals("No SOS alert may be posted before countdown completes", 0, server.alertPostCount.get())

        val cancelBtn = device.wait(Until.findObject(By.pkg(ownPkg).text(cancelPattern)), 3_000L)
        assertNotNull("Cancel button must be visible during SOS countdown", cancelBtn)
        cancelBtn.click()

        val cancelledVisible = device.wait(Until.hasObject(By.pkg(ownPkg).text(cancelledText)), 4_000L)
        assertTrue("SOS cancelled confirmation must appear after Cancel (AQ01)", cancelledVisible)
        assertEquals("Canceled SOS must never POST an alert", 0, server.alertPostCount.get())

        EscapeTestSupport.awaitActivityDestroyed(app, SosActivity::class.java) {
            val closeBtn = device.wait(Until.findObject(By.pkg(ownPkg).text(closePattern)), 3_000L)
            assertNotNull("Close button must be visible on SosActivity", closeBtn)
            closeBtn.click()
        }
        assertEquals("Agent PID must remain unchanged (E18)", pidBefore, Process.myPid())
    }

    companion object {
        private const val TEST_DEVICE_ID = "test-device-741-aq01"
        private const val TEST_CHILD_ID = "test-child-741-aq01"
    }
}
