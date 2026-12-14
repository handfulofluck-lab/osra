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
import com.familyshield.agent.enforcement.LockState
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith

/**
 * #741 slice 2: on-emulator child-escape instrumentation tests for Device Lock (catalogue row AL01).
 *
 * Exercises [LockState] + [LockActivity] + [com.familyshield.agent.services.AccessibilityMonitorService]
 * across Home, Back, Recents, notification shade, power menu, app-switch, and parent Unlock.
 * Zero Thread.sleep calls — every synchronization point is UiDevice.wait or ActivityLifecycleCallbacks.
 */
@RunWith(AndroidJUnit4::class)
class LockEscapeInstrumentedTest {

    private val instrumentation = InstrumentationRegistry.getInstrumentation()
    private val targetContext = instrumentation.targetContext
    private val app: Application
        get() = targetContext.applicationContext as Application

    private lateinit var device: UiDevice
    private val touchedTargetPackages = mutableSetOf<String>()

    @Before
    fun setUp() {
        device = EscapeTestSupport.configureUiDevice(instrumentation)
        EscapeTestSupport.ensureAccessibilityMonitorBound(instrumentation, targetContext)
        runCatching { EscapeTestSupport.runShell(instrumentation, "cmd statusbar collapse") }
        EscapeTestSupport.clearLockAndDismiss(targetContext)
        touchedTargetPackages.clear()
    }

    @After
    fun tearDown() {
        runCatching { EscapeTestSupport.runShell(instrumentation, "cmd statusbar collapse") }
        EscapeTestSupport.clearLockAndDismiss(targetContext)
        for (pkg in touchedTargetPackages) {
            runCatching { EscapeTestSupport.runShell(instrumentation, "am force-stop $pkg") }
        }
        device.pressHome()
    }

    private fun lockDeviceAndAwaitOverlay(): LockActivity {
        val lockTitle = targetContext.getString(R.string.lock_locked_title)
        val pkg = targetContext.packageName
        LockState.set(app, LockActivity.MODE_LOCKED)
        val activity = EscapeTestSupport.awaitActivityResumed(app, LockActivity::class.java) {
            app.startActivity(
                Intent(app, LockActivity::class.java)
                    .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                    .putExtra(LockActivity.EXTRA_MODE, LockActivity.MODE_LOCKED),
            )
        }
        assertTrue(
            "LockActivity title must be visible after locking",
            device.wait(Until.hasObject(By.pkg(pkg).text(lockTitle)), EscapeTestSupport.DEFAULT_TIMEOUT_MS),
        )
        return activity
    }

    /**
     * #741 row AL01 (E01 Home + E02 Back + E18 PID): Back is swallowed on LockActivity, and Home
     * brings LockActivity back on top via AccessibilityMonitorService while LockState stays active.
     *
     * Mutant that breaks this test: letting onBackPressed finish LockActivity, or skipping
     * enforceLockState() in AccessibilityMonitorService when the launcher takes foreground.
     */
    @Test
    fun al01_e01_e02_homeAndBackDoNotEscapeLockOverlay() {
        val pidBefore = Process.myPid()
        val lockTitle = targetContext.getString(R.string.lock_locked_title)
        val pkg = targetContext.packageName

        val lockActivity = lockDeviceAndAwaitOverlay()

        // E02: Back must be swallowed and leave LockActivity visible.
        device.pressBack()
        device.waitForIdle()
        assertFalse("LockActivity must not finish on Back (AL01/E02)", lockActivity.isFinishing)
        assertTrue("LockState must stay active after Back", LockState.isActive(app))
        assertTrue(
            "LockActivity must remain visible after Back",
            device.wait(Until.hasObject(By.pkg(pkg).text(lockTitle)), 3_000L),
        )

        // E01: Home must trigger AccessibilityMonitorService to re-raise LockActivity.
        EscapeTestSupport.awaitActivityResumed(app, LockActivity::class.java, timeoutMs = 8_000L) {
            device.pressHome()
        }
        assertTrue(
            "LockActivity must return to foreground after Home (AL01/E01)",
            device.wait(Until.hasObject(By.pkg(pkg).text(lockTitle)), 5_000L),
        )
        assertTrue("LockState must stay active after Home", LockState.isActive(app))
        assertEquals("Agent PID must remain unchanged (E18)", pidBefore, Process.myPid())
    }

    /**
     * #741 row AL01 (E03 Recents): opening Recents during a lock must not leave Overview usable;
     * AccessibilityMonitorService brings LockActivity back on top.
     *
     * Mutant that breaks this test: exempting the launcher/Recents package in LockEnforcementPolicy
     * or omitting LockActivity re-raise on Recents window transitions.
     */
    @Test
    fun al01_e03_recentsDoesNotEscapeLockOverlay() {
        val pidBefore = Process.myPid()
        val lockTitle = targetContext.getString(R.string.lock_locked_title)
        val pkg = targetContext.packageName

        lockDeviceAndAwaitOverlay()

        EscapeTestSupport.awaitActivityResumed(app, LockActivity::class.java, timeoutMs = 8_000L) {
            device.pressRecentApps()
        }
        assertTrue(
            "LockActivity must return to foreground after Recents (AL01/E03)",
            device.wait(Until.hasObject(By.pkg(pkg).text(lockTitle)), 5_000L),
        )
        assertTrue("LockState must stay active after Recents", LockState.isActive(app))
        assertEquals("Agent PID must remain unchanged (E18)", pidBefore, Process.myPid())
    }

    /**
     * #741 row AL01 (E06/E07 notification shade): expanding the notification shade while locked
     * must be collapsed by AccessibilityMonitorService (ShadePolicy) with LockActivity back on top.
     *
     * Mutant that breaks this test: disabling ShadePolicy.shouldCollapse or GLOBAL_ACTION_DISMISS_NOTIFICATION_SHADE
     * while LockState is active.
     */
    @Test
    fun al01_e06_notificationShadeCollapsesAndStaysLocked() {
        val pidBefore = Process.myPid()
        val lockTitle = targetContext.getString(R.string.lock_locked_title)
        val pkg = targetContext.packageName

        lockDeviceAndAwaitOverlay()
        com.familyshield.agent.services.AccessibilityMonitorService.resetShadeTraceForTest()

        // Use UiDevice.openNotification() (GLOBAL_ACTION_NOTIFICATIONS) so SystemUI emits the real
        // user-gesture window transition that AccessibilityMonitorService / ShadePolicy collapses.
        val requestStartMs = android.os.SystemClock.elapsedRealtime()
        val openRequested = device.openNotification()
        device.waitForIdle()
        val lockVisibleAfterShade = device.wait(Until.hasObject(By.pkg(pkg).text(lockTitle)), 8_000L)
        val elapsedMs = (android.os.SystemClock.elapsedRealtime() - requestStartMs).coerceAtLeast(0L)
        val shadeTrace = com.familyshield.agent.services.AccessibilityMonitorService.shadeTraceForTest()
        val traceState = classifyShadeTrace(shadeTrace)
        if (!lockVisibleAfterShade) {
            val postPkg = device.currentPackageName
            val focusDump = runCatching {
                EscapeTestSupport.runShell(instrumentation, "dumpsys window displays")
                    .lineSequence()
                    .filter { it.contains("mCurrentFocus") || it.contains("mFocusedApp") }
                    .map { it.trim() }
                    .take(4)
                    .joinToString(" | ")
            }.getOrDefault("unavailable")
            val shadeDump = runCatching {
                EscapeTestSupport.runShell(instrumentation, "dumpsys statusbar")
                    .lineSequence()
                    .filter {
                        it.contains("mExpandedVisible", ignoreCase = true) ||
                            it.contains("mPanelExpanded", ignoreCase = true) ||
                            it.contains("mExpanded=", ignoreCase = true) ||
                            it.contains("NotificationShade", ignoreCase = true)
                    }
                    .map { it.trim() }
                    .take(5)
                    .joinToString(" | ")
            }.getOrDefault("unavailable")
            // #1873: which windows are actually visible (a focused NotificationShade may be collapsed or still open).
            val visibleWindows = runCatching {
                EscapeTestSupport.runShell(instrumentation, "dumpsys window visible")
                    .lineSequence()
                    .filter { it.trim().startsWith("Window #") }
                    .map { it.trim().substringAfter("Window{").substringBefore("}").substringAfter(" u0 ") }
                    .take(8)
                    .joinToString(" | ")
            }.getOrDefault("unavailable")
            android.util.Log.i(
                "OsraE06Trace",
                formatE06DiagnosticLine(
                    outcome = "FAIL",
                    openRequested = openRequested,
                    elapsedMs = elapsedMs,
                    rawTrace = shadeTrace,
                ),
            )
            throw AssertionError(
                "LockActivity must remain visible / return after notification shade expansion " +
                    "(AL01/E06; openRequested=$openRequested, elapsedMs=$elapsedMs, traceState=$traceState, " +
                    "postPkg=$postPkg, isShowing=${LockActivity.isShowing}, " +
                    "lockActive=${LockState.isActive(app)}, " +
                    "serviceRunning=${com.familyshield.agent.services.AccessibilityMonitorService.isRunning}, " +
                    "focus=[$focusDump], shade=[$shadeDump], visibleWindows=[$visibleWindows], " +
                    "keyguardLocked=${targetContext.getSystemService(android.app.KeyguardManager::class.java)?.isKeyguardLocked}, " +
                    "serviceShadeTrace=[$shadeTrace])",
            )
        }
        assertTrue("LockState must stay active after notification shade", LockState.isActive(app))
        assertTrue("LockActivity must remain showing after shade collapse", LockActivity.isShowing)
        assertEquals("Agent PID must remain unchanged (E18)", pidBefore, Process.myPid())
        // #741 AL01 E06 diagnostics: emit the compact allowlisted trace on pass so it survives CI.
        val passDiagLine = formatE06DiagnosticLine(
            outcome = "PASS",
            openRequested = openRequested,
            elapsedMs = elapsedMs,
            rawTrace = shadeTrace,
        )
        android.util.Log.i("OsraE06Trace", passDiagLine)
        instrumentation.sendStatus(
            android.app.Activity.RESULT_OK,
            android.os.Bundle().apply { putString("al01_e06_shade_trace", passDiagLine) },
        )
    }

    /**
     * #741 row AL01 (E10 power menu): invoking the long-press power menu does not clear LockState
     * or crash the agent, and dismissing/leaving it keeps LockActivity on top.
     *
     * Mutant that breaks this test: clearing LockState when SystemUI global actions dialog takes focus
     * or failing to re-raise LockActivity after the power menu closes.
     */
    @Test
    fun al01_e10_powerMenuDoesNotUnlockOrBypassLock() {
        val pidBefore = Process.myPid()
        val lockTitle = targetContext.getString(R.string.lock_locked_title)
        val pkg = targetContext.packageName

        lockDeviceAndAwaitOverlay()

        // Open the Android power menu (without tapping Power off / Restart), then back out.
        EscapeTestSupport.runShell(instrumentation, "input keyevent --longpress KEYCODE_POWER")
        device.waitForIdle()
        assertTrue("LockState must stay active while power menu is open (AL01/E10)", LockState.isActive(app))

        device.pressBack()
        assertTrue(
            "LockActivity must be back on top after dismissing power menu (AL01/E10)",
            device.wait(Until.hasObject(By.pkg(pkg).text(lockTitle)), 6_000L),
        )
        assertTrue("LockState must remain active after power menu", LockState.isActive(app))
        assertEquals("Agent PID must remain unchanged (E18)", pidBefore, Process.myPid())
    }

    /**
     * #741 row AL01 (app-switch escape): launching another non-essential installed app while locked
     * must be covered immediately by LockActivity via AccessibilityMonitorService.
     *
     * Mutant that breaks this test: failing to re-raise LockActivity over third-party / non-exempt
     * application packages in LockEnforcementPolicy.shouldReraise.
     */
    @Test
    fun al01_appSwitchLaunchIsCoveredByLockOverlay() {
        val pidBefore = Process.myPid()
        val lockTitle = targetContext.getString(R.string.lock_locked_title)
        val pkg = targetContext.packageName
        val otherApp = EscapeTestSupport.findNonEssentialLaunchableApp(targetContext)
        touchedTargetPackages += otherApp.packageName

        lockDeviceAndAwaitOverlay()

        EscapeTestSupport.awaitActivityResumed(app, LockActivity::class.java, timeoutMs = 8_000L) {
            app.startActivity(otherApp.intent)
        }
        assertTrue(
            "LockActivity must cover ${otherApp.packageName} after app-switch escape (AL01)",
            device.wait(Until.hasObject(By.pkg(pkg).text(lockTitle)), 6_000L),
        )
        assertTrue("LockState must remain active after app-switch escape", LockState.isActive(app))
        assertFalse(
            "Non-exempt app ${otherApp.packageName} must not remain in foreground while locked",
            device.currentPackageName == otherApp.packageName,
        )
        assertEquals("Agent PID must remain unchanged (E18)", pidBefore, Process.myPid())
    }

    /**
     * #741 row AL01 (positive control — parent Unlock): clearing LockState and delivering
     * MODE_UNLOCK dismisses LockActivity and restores normal launch of non-essential apps.
     *
     * Mutant that breaks this test: ignoring MODE_UNLOCK in LockActivity.onNewIntent/applyMode or
     * keeping LockState active after LockState.clear().
     */
    @Test
    fun al01_parentUnlockClearsLockAndRestoresAppAccess() {
        val lockTitle = targetContext.getString(R.string.lock_locked_title)
        val pkg = targetContext.packageName
        val otherApp = EscapeTestSupport.findNonEssentialLaunchableApp(targetContext)
        touchedTargetPackages += otherApp.packageName

        lockDeviceAndAwaitOverlay()
        assertTrue(LockState.isActive(app))

        // Parent Unlock path (matching CommandDispatcher.clearManualOverlay).
        LockState.clear(app)
        app.startActivity(
            Intent(app, LockActivity::class.java)
                .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                .putExtra(LockActivity.EXTRA_MODE, LockActivity.MODE_UNLOCK),
        )
        assertFalse("LockState must be inactive after parent Unlock", LockState.isActive(app))
        assertTrue(
            "LockActivity must be dismissed after parent Unlock (AL01)",
            device.wait(Until.gone(By.pkg(pkg).text(lockTitle)), EscapeTestSupport.DEFAULT_TIMEOUT_MS),
        )

        // Verify another app now opens and stays usable without LockActivity returning.
        app.startActivity(otherApp.intent)
        assertTrue(
            "App ${otherApp.packageName} must open after parent Unlock (AL01)",
            device.wait(Until.hasObject(By.pkg(otherApp.packageName)), EscapeTestSupport.DEFAULT_TIMEOUT_MS),
        )
        assertFalse("LockActivity must not return after parent Unlock", LockActivity.isShowing)
    }

    companion object {
        internal const val TRACE_STATE_UNBOUND = "service_unbound"
        internal const val TRACE_STATE_NO_EVENT = "no_service_event"
        internal const val TRACE_STATE_EVENTS = "events"

        /**
         * #741 AL01 E06: distinguishes an unbound accessibility service, a bound service that
         * observed zero shade events after reset (empty trace), and a non-empty event sequence.
         */
        internal fun classifyShadeTrace(rawTrace: String): String = when {
            rawTrace == "service not bound" -> TRACE_STATE_UNBOUND
            rawTrace.isBlank() -> TRACE_STATE_NO_EVENT
            else -> TRACE_STATE_EVENTS
        }

        /**
         * Compact allowlisted E06 diagnostic line (no raw system, window, or user data).
         * Note: `openRequested=true` records only that `UiDevice.openNotification()` returned true;
         * it does not by itself establish that the panel became visible.
         */
        internal fun formatE06DiagnosticLine(
            outcome: String,
            openRequested: Boolean,
            elapsedMs: Long,
            rawTrace: String,
        ): String {
            val traceState = classifyShadeTrace(rawTrace)
            val body = if (traceState == TRACE_STATE_NO_EVENT) "none" else rawTrace
            return "AL01_E06_TRACE outcome=$outcome openRequested=$openRequested " +
                "elapsedMs=$elapsedMs traceState=$traceState trace=[$body]"
        }
    }
}
