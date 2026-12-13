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
import com.familyshield.agent.commands.LockActivity
import com.familyshield.agent.di.WorkerEntryPoint
import com.familyshield.agent.enforcement.LockState
import com.familyshield.agent.setup.SetupCompletionStore
import com.familyshield.agent.sos.SosActivity
import dagger.hilt.android.EntryPointAccessors
import kotlinx.coroutines.runBlocking
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import java.util.regex.Pattern

/**
 * #741 slice 3: on-emulator instrumentation tests for Child SOS safety and pocket-dial guard
 * (catalogue row AQ01).
 *
 * Verifies both that the SOS countdown cannot skip straight to firing and cancels cleanly with
 * zero alert POSTs, and that SOS remains reachable while Device Lock is active without clearing
 * [LockState]. Zero production code changes and zero Thread.sleep calls.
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
     * countdown without skipping directly to firing, and tapping Cancel aborts cleanly with zero
     * alert POSTs to the server.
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

    private fun sosDiagnostics(ownPkg: String, sosActivity: SosActivity): String {
        val focusDump = runCatching {
            EscapeTestSupport.runShell(instrumentation, "dumpsys window displays")
                .lineSequence()
                .filter { it.contains("mCurrentFocus") || it.contains("mFocusedApp") }
                .map { it.trim() }
                .take(4)
                .joinToString(" | ")
        }.getOrDefault("unavailable")
        val visibleTexts = runCatching {
            device.findObjects(By.pkg(ownPkg))
                .mapNotNull { it.text?.trim()?.takeIf { t -> t.isNotEmpty() } }
                .distinct()
                .take(6)
                .joinToString(" | ")
        }.getOrDefault("unavailable")
        return "currentPkg=${device.currentPackageName}, lockShowing=${LockActivity.isShowing}, " +
            "sosFinishing=${sosActivity.isFinishing}, sosDestroyed=${sosActivity.isDestroyed}, " +
            "texts=[$visibleTexts], focus=[$focusDump]"
    }

    /**
     * #741 row AQ01 (safety invariant — SOS over active Lock): while Device Lock is active,
     * SosActivity must stay reachable without being covered by LockActivity, LockState must stay
     * active throughout, and closing SOS must return LockActivity to the foreground.
     *
     * Mutant that breaks this test: omitting SosActivity from LockEnforcementPolicy own-window
     * exemptions (covering SOS with LockActivity) or clearing LockState when SosActivity opens.
     */
    @Test
    fun aq01_sosOpensOverActiveLockWithoutClearingLockState() {
        val pidBefore = Process.myPid()
        val ownPkg = targetContext.packageName
        val lockTitle = targetContext.getString(R.string.lock_locked_title)
        val needHelpText = targetContext.getString(R.string.sos_need_help)
        val closeText = targetContext.getString(R.string.sos_close)
        val closePattern = Pattern.compile(Pattern.quote(closeText), Pattern.CASE_INSENSITIVE)

        // 1. Lock the device and confirm LockActivity is showing.
        LockState.set(app, LockActivity.MODE_LOCKED)
        EscapeTestSupport.awaitActivityResumed(app, LockActivity::class.java) {
            app.startActivity(
                Intent(app, LockActivity::class.java)
                    .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                    .putExtra(LockActivity.EXTRA_MODE, LockActivity.MODE_LOCKED),
            )
        }
        assertTrue(
            "LockActivity must be visible before opening SOS",
            device.wait(Until.hasObject(By.pkg(ownPkg).text(lockTitle)), EscapeTestSupport.DEFAULT_TIMEOUT_MS),
        )

        // 2. Open SosActivity while locked -> SOS must stay usable and LockState must remain active.
        val sosActivity = EscapeTestSupport.awaitActivityResumed(app, SosActivity::class.java) {
            app.startActivity(
                Intent(app, SosActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK),
            )
        }
        val sosVisible = device.wait(Until.hasObject(By.pkg(ownPkg).text(needHelpText)), 8_000L)
        if (!sosVisible) {
            throw AssertionError(
                "SosActivity must remain reachable over active Device Lock " +
                    "(AQ01; ${sosDiagnostics(ownPkg, sosActivity)})",
            )
        }
        device.waitForIdle()
        if (LockActivity.isShowing) {
            throw AssertionError(
                "LockActivity must not re-raise over SosActivity " +
                    "(AQ01; ${sosDiagnostics(ownPkg, sosActivity)})",
            )
        }
        assertFalse("SosActivity must not be finished/covered while active", sosActivity.isFinishing)
        assertTrue("LockState must stay active while SosActivity is open", LockState.isActive(app))

        // 3. Closing SosActivity must return LockActivity to foreground with LockState still active.
        val closeBtn = device.wait(Until.findObject(By.pkg(ownPkg).text(closePattern)), 6_000L)
        if (closeBtn == null) {
            throw AssertionError(
                "Close button must be visible on SosActivity " +
                    "(AQ01; ${sosDiagnostics(ownPkg, sosActivity)})",
            )
        }
        EscapeTestSupport.awaitActivityDestroyed(app, SosActivity::class.java) {
            closeBtn.click()
        }
        val lockReturned = device.wait(Until.hasObject(By.pkg(ownPkg).text(lockTitle)), 8_000L)
        assertTrue(
            "LockActivity must return to foreground after closing SOS (AQ01; currentPkg=${device.currentPackageName})",
            lockReturned,
        )
        assertTrue("LockState must remain active after closing SOS", LockState.isActive(app))
        assertEquals("Agent PID must remain unchanged (E18)", pidBefore, Process.myPid())
    }

    companion object {
        private const val TEST_DEVICE_ID = "test-device-741-aq01"
        private const val TEST_CHILD_ID = "test-child-741-aq01"
    }
}
