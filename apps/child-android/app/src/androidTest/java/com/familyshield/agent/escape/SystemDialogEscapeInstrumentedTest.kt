package com.familyshield.agent.escape

import android.app.Application
import android.content.Intent
import android.os.Process
import android.provider.Settings
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import androidx.test.uiautomator.By
import androidx.test.uiautomator.UiDevice
import androidx.test.uiautomator.Until
import com.familyshield.agent.R
import com.familyshield.agent.commands.LockActivity
import com.familyshield.agent.commands.RingActivity
import com.familyshield.agent.commands.RingPolicy
import com.familyshield.agent.commands.Ringer
import com.familyshield.agent.di.WorkerEntryPoint
import com.familyshield.agent.enforcement.LockState
import com.familyshield.agent.services.AccessibilityMonitorService
import com.familyshield.agent.setup.SetupCompletionStore
import com.familyshield.agent.sos.SosActivity
import dagger.hilt.android.EntryPointAccessors
import kotlinx.coroutines.runBlocking
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit

/**
 * #741 AO02 / osra-security#161: SystemUI dialog handling over Lock, Ring, and SOS.
 *
 * Proves:
 * 1. Battery dialog over Lock never opens `NotificationShade` for 10 s, never sends Home, and
 *    tapping any dialog button (plus direct Battery Saver Settings launch) never leaves a Settings
 *    screen open — Lock returns within 3 s.
 * 2. Battery dialog over Ring never opens `NotificationShade` for 10 s, never sends Home, and
 *    keeps Ring active.
 * 3. Battery dialog over SOS never opens `NotificationShade` for 10 s, never sends Home, and
 *    keeps SOS open.
 * 4. Wi-Fi / mobile-data connectivity window (`Settings.Panel.ACTION_INTERNET_CONNECTIVITY`) over
 *    Lock is closed / covered within 3 s and `NotificationShade` stays closed for 10 s.
 *
 * Mutants that break these tests:
 * - Removing `hasPanelMarker` from `ShadePolicy.shouldResyncShade` expands `NotificationShade`
 *   behind the battery dialog (`shadeVisible == true` / `resyncs > 0`).
 * - Treating `SystemUIDialog` connectivity windows as passive or exempt leaves the Wi-Fi panel
 *   open over Lock.
 * - Sending Home over SOS or Ring breaks `homes == 0` and closes SOS / interrupts Ring.
 */
@RunWith(AndroidJUnit4::class)
class SystemDialogEscapeInstrumentedTest {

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
        EscapeTestSupport.seedParentCode(targetContext)
        Ringer.stop(targetContext, RingPolicy.StopSource.PARENT_COMMAND)
        runCatching { EscapeTestSupport.runShell(instrumentation, "cmd statusbar collapse") }

        server = LocalRulesServer()
        entry = EntryPointAccessors.fromApplication(app, WorkerEntryPoint::class.java)
        runBlocking {
            val saved = entry.agentSettings().savePairing(
                baseUrl = server.baseUrl,
                deviceJwt = "test-jwt-741-ao02-dialogs",
                deviceId = TEST_DEVICE_ID,
                childId = TEST_CHILD_ID,
            )
            assertTrue("Synthetic test pairing must persist in AgentSettings", saved)
        }
        SetupCompletionStore.markCompleted(app, TEST_DEVICE_ID)
        device.pressHome()
        device.waitForIdle()
    }

    @After
    fun tearDown() {
        runCatching { AccessibilityMonitorService.disableAndResetE06TraceForTest() }
        runCatching { EscapeTestSupport.runShell(instrumentation, "cmd statusbar collapse") }
        runCatching { EscapeTestSupport.runShell(instrumentation, "svc wifi enable") }
        runCatching { EscapeTestSupport.runShell(instrumentation, "svc data enable") }
        runCatching { EscapeTestSupport.runShell(instrumentation, "settings put global low_power 0") }
        runCatching { EscapeTestSupport.runShell(instrumentation, "dumpsys battery reset") }
        runCatching { Ringer.stop(targetContext, RingPolicy.StopSource.PARENT_COMMAND) }
        runCatching { EscapeTestSupport.clearLockAndDismiss(targetContext) }
        runCatching { EscapeTestSupport.clearParentCodeAndGrace(targetContext) }
        runCatching { runBlocking { entry.agentSettings().clearPairing() } }
        runCatching { server.close() }
        runCatching { EscapeTestSupport.runShell(instrumentation, "wm dismiss-keyguard") }
        runCatching { EscapeTestSupport.runShell(instrumentation, "input keyevent KEYCODE_WAKEUP") }
        device.pressHome()
        device.wait(Until.gone(By.pkg(targetContext.packageName)), 5_000L)
        device.waitForIdle()
    }

    private fun isShadeVisibleNow(): Boolean {
        val out = runCatching { EscapeTestSupport.runShell(instrumentation, "dumpsys window visible") }
            .getOrDefault("")
        return out.contains("NotificationShade")
    }

    private fun triggerLowBatteryAndSaver() {
        EscapeTestSupport.runShell(instrumentation, "dumpsys battery unplug")
        EscapeTestSupport.runShell(instrumentation, "dumpsys battery set level 5")
        EscapeTestSupport.runShell(instrumentation, "settings put global low_power 1")
    }

    private fun resetBatteryState() {
        runCatching { EscapeTestSupport.runShell(instrumentation, "settings put global low_power 0") }
        runCatching { EscapeTestSupport.runShell(instrumentation, "dumpsys battery reset") }
    }

    private fun lockAndAwait(): LockActivity {
        val ownPkg = targetContext.packageName
        val lockTitle = targetContext.getString(R.string.lock_locked_title)
        LockState.set(app, LockActivity.MODE_LOCKED)
        val act = EscapeTestSupport.awaitActivityResumed(app, LockActivity::class.java) {
            app.startActivity(
                Intent(app, LockActivity::class.java)
                    .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                    .putExtra(LockActivity.EXTRA_MODE, LockActivity.MODE_LOCKED),
            )
        }
        assertTrue(
            "LockActivity must be visible before AO02 dialog check",
            device.wait(Until.hasObject(By.pkg(ownPkg).text(lockTitle)), EscapeTestSupport.DEFAULT_TIMEOUT_MS),
        )
        return act
    }

    private fun isLockActivityFocusedInWm(): Boolean {
        val dump = runCatching { EscapeTestSupport.runShell(instrumentation, "dumpsys window displays") }
            .getOrDefault("")
        val focusLine = dump.lineSequence()
            .map { it.trim() }
            .firstOrNull { it.contains("mCurrentFocus=") }
            .orEmpty()
        return focusLine.contains(LockActivity::class.java.name) || focusLine.contains("LockActivity")
    }

    private fun awaitLockFocusWithin(timeoutMs: Long): Boolean {
        val ownPkg = targetContext.packageName
        val lockTitle = targetContext.getString(R.string.lock_locked_title)
        val deadline = android.os.SystemClock.elapsedRealtime() + timeoutMs
        while (android.os.SystemClock.elapsedRealtime() < deadline) {
            if (isLockActivityFocusedInWm() &&
                LockActivity.isShowing &&
                device.hasObject(By.pkg(ownPkg).text(lockTitle)) &&
                device.currentPackageName != "com.android.settings" &&
                !device.hasObject(By.res("com.android.systemui:id/wifi_toggle")) &&
                !device.hasObject(By.res("com.android.systemui:id/internet_connectivity_dialog"))
            ) {
                return true
            }
            CountDownLatch(1).await(150L, TimeUnit.MILLISECONDS)
        }
        return false
    }

    private fun awaitNoShadeFor10s(label: String, onSample: () -> Unit = {}) {
        for (tick in 1..20) {
            CountDownLatch(1).await(500L, TimeUnit.MILLISECONDS)
            val shadeVisible = isShadeVisibleNow()
            assertFalse("$label: NotificationShade must stay closed at ${tick * 500}ms", shadeVisible)
            onSample()
        }
    }

    @Test
    fun ao02_batteryDialogOverLock_panelStaysClosed10sAndEveryButtonReturnsToLockWithin3s() {
        val pidBefore = Process.myPid()
        lockAndAwait()

        AccessibilityMonitorService.enableE06TraceForTest()
        try {
            triggerLowBatteryAndSaver()
            awaitNoShadeFor10s("AO02 battery over Lock") {
                assertTrue("LockState must stay active during battery prompt", LockState.isActive(app))
            }
            val homes = AccessibilityMonitorService.e06HomeFallbackCountForTest()
            val resyncs = AccessibilityMonitorService.e06ResyncExpandCountForTest()
            assertEquals("Battery dialog over Lock must trigger 0 resync expands", 0, resyncs)
            assertEquals("Battery dialog over Lock must trigger 0 Home fallbacks", 0, homes)

            // If SystemUI presented a modal battery dialog with clickable buttons, exercise every button
            // and prove Lock returns within 3 s with no Settings screen left open.
            val dialogButtons = listOf("android:id/button1", "android:id/button2", "android:id/button3")
                .filter { id -> device.findObject(By.res(id)) != null }
            android.util.Log.i(
                "OSRA_AO02_ROWS",
                "OSRA_AO02_BATTERY_LOCK homes=$homes resyncs=$resyncs dialogButtons=${dialogButtons.joinToString(",")}",
            )
            for ((idx, btnId) in dialogButtons.withIndex()) {
                if (idx > 0) {
                    resetBatteryState()
                    CountDownLatch(1).await(400L, TimeUnit.MILLISECONDS)
                    triggerLowBatteryAndSaver()
                    device.wait(Until.hasObject(By.res(btnId)), 3_000L)
                }
                val btn = device.findObject(By.res(btnId)) ?: continue
                btn.click()
                CountDownLatch(1).await(400L, TimeUnit.MILLISECONDS)
                assertTrue(
                    "LockActivity must regain focus within 3 s after tapping $btnId (currentPkg=${device.currentPackageName})",
                    awaitLockFocusWithin(3_000L),
                )
                assertFalse(
                    "Settings must not stay in foreground after tapping $btnId",
                    device.currentPackageName == "com.android.settings",
                )
            }

            // Explicit Settings-escape check: launching Battery Saver Settings directly over Lock
            // (what a battery dialog Settings button leads to) must be covered by Lock within 3 s.
            app.startActivity(
                Intent(Settings.ACTION_BATTERY_SAVER_SETTINGS).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK),
            )
            // Wait briefly for the activity launch to dispatch so Lock focus check cannot pass before Settings starts.
            CountDownLatch(1).await(600L, TimeUnit.MILLISECONDS)
            assertTrue(
                "LockActivity must cover Battery Saver Settings within 3 s (currentPkg=${device.currentPackageName})",
                awaitLockFocusWithin(3_000L),
            )
            assertFalse(
                "Battery Saver Settings must not stay open over Lock",
                device.currentPackageName == "com.android.settings",
            )
            assertFalse("NotificationShade must remain closed after Settings cover", isShadeVisibleNow())
        } finally {
            AccessibilityMonitorService.disableAndResetE06TraceForTest()
            resetBatteryState()
        }
        assertEquals("Agent PID must remain unchanged (E18)", pidBefore, Process.myPid())
    }

    @Test
    fun ao02_batteryDialogOverRing_panelStaysClosed10sAndRingUninterrupted() {
        EscapeTestSupport.awaitActivityResumed(app, RingActivity::class.java) {
            instrumentation.runOnMainSync { Ringer.start(targetContext) }
        }
        assertTrue("Ringer must be active before AO02 Ring check", Ringer.isRinging)

        AccessibilityMonitorService.enableE06TraceForTest()
        try {
            triggerLowBatteryAndSaver()
            awaitNoShadeFor10s("AO02 battery over Ring") {
                assertTrue("Ring must remain active during battery dialog", Ringer.isRinging)
            }
            val homes = AccessibilityMonitorService.e06HomeFallbackCountForTest()
            val resyncs = AccessibilityMonitorService.e06ResyncExpandCountForTest()
            android.util.Log.i("OSRA_AO02_ROWS", "OSRA_AO02_BATTERY_RING homes=$homes resyncs=$resyncs ringing=${Ringer.isRinging}")
            assertEquals("Battery dialog over Ring must trigger 0 resync expands", 0, resyncs)
            assertEquals("Battery dialog over Ring must trigger 0 Home fallbacks", 0, homes)
        } finally {
            AccessibilityMonitorService.disableAndResetE06TraceForTest()
            resetBatteryState()
            runCatching {
                instrumentation.runOnMainSync {
                    Ringer.stop(targetContext, RingPolicy.StopSource.PARENT_COMMAND)
                }
            }
        }
    }

    @Test
    fun ao02_batteryDialogOverSos_panelStaysClosed10sAndSosUninterrupted() {
        lockAndAwait()
        val sosActivity = EscapeTestSupport.awaitActivityResumed(app, SosActivity::class.java) {
            app.startActivity(Intent(app, SosActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
        }
        assertTrue("SosActivity must be showing before AO02 SOS check", SosActivity.isShowing)

        AccessibilityMonitorService.enableE06TraceForTest()
        try {
            triggerLowBatteryAndSaver()
            awaitNoShadeFor10s("AO02 battery over SOS") {
                assertTrue("SosActivity must remain open during battery dialog", SosActivity.isShowing && !sosActivity.isFinishing)
            }
            val homes = AccessibilityMonitorService.e06HomeFallbackCountForTest()
            val resyncs = AccessibilityMonitorService.e06ResyncExpandCountForTest()
            android.util.Log.i("OSRA_AO02_ROWS", "OSRA_AO02_BATTERY_SOS homes=$homes resyncs=$resyncs sosShowing=${SosActivity.isShowing}")
            assertEquals("Battery dialog over SOS must trigger 0 resync expands", 0, resyncs)
            assertEquals("Battery dialog over SOS must trigger 0 Home fallbacks", 0, homes)
        } finally {
            AccessibilityMonitorService.disableAndResetE06TraceForTest()
            resetBatteryState()
            runCatching { instrumentation.runOnMainSync { sosActivity.finish() } }
        }
    }

    @Test
    fun ao02_wifiInternetDialogOverLock_closesAndPanelStaysClosed10s() {
        val pidBefore = Process.myPid()
        lockAndAwait()

        AccessibilityMonitorService.enableE06TraceForTest()
        try {
            // Launch Android's Wi-Fi & mobile-data connectivity panel / InternetDialog over Lock.
            app.startActivity(
                Intent(Settings.Panel.ACTION_INTERNET_CONNECTIVITY).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK),
            )
            // Allow the panel / SystemUIDialog intent to dispatch before asserting Lock focus regained.
            CountDownLatch(1).await(800L, TimeUnit.MILLISECONDS)
            assertTrue(
                "LockActivity must regain focus over Wi-Fi/Internet dialog within 3 s " +
                    "(currentPkg=${device.currentPackageName} trace=${AccessibilityMonitorService.shadeTraceForTest()})",
                awaitLockFocusWithin(3_000L),
            )
            assertFalse(
                "InternetDialog Wi-Fi toggle must not remain visible over Lock",
                device.hasObject(By.res("com.android.systemui:id/wifi_toggle")),
            )
            assertFalse(
                "Settings panel must not remain in foreground over Lock",
                device.currentPackageName == "com.android.settings",
            )
            awaitNoShadeFor10s("AO02 Wi-Fi dialog over Lock") {
                assertFalse(
                    "InternetDialog Wi-Fi toggle must stay closed across 10 s",
                    device.hasObject(By.res("com.android.systemui:id/wifi_toggle")),
                )
                assertTrue("LockActivity must keep window focus across 10 s", isLockActivityFocusedInWm())
                assertTrue("LockState must stay active across 10 s", LockState.isActive(app))
            }
            val homes = AccessibilityMonitorService.e06HomeFallbackCountForTest()
            val resyncs = AccessibilityMonitorService.e06ResyncExpandCountForTest()
            android.util.Log.i(
                "OSRA_AO02_ROWS",
                "OSRA_AO02_WIFI_LOCK homes=$homes resyncs=$resyncs currentPkg=${device.currentPackageName} trace=${AccessibilityMonitorService.shadeTraceForTest()}",
            )
            assertEquals("Wi-Fi dialog over Lock must trigger 0 shade resync expands", 0, resyncs)
        } finally {
            AccessibilityMonitorService.disableAndResetE06TraceForTest()
        }
        assertEquals("Agent PID must remain unchanged (E18)", pidBefore, Process.myPid())
    }

    companion object {
        private const val TEST_DEVICE_ID = "dev-ao02-dialogs"
        private const val TEST_CHILD_ID = "child-ao02-dialogs"
    }
}
