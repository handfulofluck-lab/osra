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
import com.familyshield.agent.commands.RingActivity
import com.familyshield.agent.commands.RingPolicy
import com.familyshield.agent.commands.Ringer
import com.familyshield.agent.di.WorkerEntryPoint
import com.familyshield.agent.enforcement.BlockActivity
import com.familyshield.agent.enforcement.LockState
import com.familyshield.agent.data.RuleRepository
import com.familyshield.agent.setup.SetupCompletionStore
import dagger.hilt.android.EntryPointAccessors
import kotlinx.coroutines.runBlocking
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith

/**
 * #741 slice 4: on-emulator child-escape instrumentation tests for offline enforcement (catalogue
 * row AO01: Wi-Fi and mobile data off) and low battery / Battery Saver survival (catalogue row
 * AO02: 5% battery + low_power=1). All network and battery overrides are restored in tearDown.
 *
 * Zero production code changes and zero Thread.sleep calls.
 */
@RunWith(AndroidJUnit4::class)
class OfflineAndBatteryEscapeInstrumentedTest {

    private val instrumentation = InstrumentationRegistry.getInstrumentation()
    private val targetContext = instrumentation.targetContext
    private val app: Application
        get() = targetContext.applicationContext as Application

    private lateinit var device: UiDevice
    private lateinit var server: LocalRulesServer
    private lateinit var entry: WorkerEntryPoint
    private var rulesVersionCounter: Int = 0
    private var lastBlockActivity: BlockActivity? = null
    private val touchedTargetPackages = mutableSetOf<String>()

    /** #741/#1879: on failure only, say in which order Home, the raise and the block screen ran. */
    @get:Rule
    val blockOrder = BlockEventOrder(instrumentation) { touchedTargetPackages }

    @Before
    fun setUp() {
        device = EscapeTestSupport.configureUiDevice(instrumentation)
        EscapeTestSupport.ensureAccessibilityMonitorBound(instrumentation, targetContext)
        EscapeTestSupport.clearLockAndDismiss(targetContext)
        EscapeTestSupport.seedParentCode(targetContext)
        Ringer.stop(targetContext, RingPolicy.StopSource.PARENT_COMMAND)

        server = LocalRulesServer()
        entry = EntryPointAccessors.fromApplication(app, WorkerEntryPoint::class.java)
        runBlocking {
            val saved = entry.agentSettings().savePairing(
                baseUrl = server.baseUrl,
                deviceJwt = "test-jwt-741-ao01",
                deviceId = TEST_DEVICE_ID,
                childId = TEST_CHILD_ID,
                hmacSecret = "test-hmac",
            )
            assertTrue("Synthetic test pairing must persist in AgentSettings", saved)
        }
        SetupCompletionStore.markCompleted(app, TEST_DEVICE_ID)
        syncBlockedPackages(emptyList())
        device.pressHome()
        device.waitForIdle()
    }

    @After
    fun tearDown() {
        blockOrder.endOfTest()
        runCatching { EscapeTestSupport.runShell(instrumentation, "svc wifi enable") }
        runCatching { EscapeTestSupport.runShell(instrumentation, "svc data enable") }
        runCatching { EscapeTestSupport.runShell(instrumentation, "settings put global low_power 0") }
        runCatching { EscapeTestSupport.runShell(instrumentation, "dumpsys battery reset") }
        runCatching { Ringer.stop(targetContext, RingPolicy.StopSource.PARENT_COMMAND) }
        runCatching { EscapeTestSupport.clearLockAndDismiss(targetContext) }
        runCatching {
            val activity = lastBlockActivity
            if (activity != null) {
                instrumentation.runOnMainSync {
                    for (pkg in touchedTargetPackages) activity.appBlocker.clearDebounce(pkg)
                    if (!activity.isFinishing && !activity.isDestroyed) activity.finish()
                }
            }
        }
        lastBlockActivity = null
        runCatching { EscapeTestSupport.clearParentCodeAndGrace(targetContext) }
        runCatching { syncBlockedPackages(emptyList()) }
        runCatching { runBlocking { entry.ruleRepository().forgetRules() } }
        runCatching { runBlocking { entry.agentSettings().clearPairing() } }
        runCatching { server.close() }
        for (pkg in touchedTargetPackages) {
            runCatching { EscapeTestSupport.runShell(instrumentation, "am force-stop $pkg") }
        }
        touchedTargetPackages.clear()
        runCatching { EscapeTestSupport.runShell(instrumentation, "wm dismiss-keyguard") }
        runCatching { EscapeTestSupport.runShell(instrumentation, "input keyevent KEYCODE_WAKEUP") }
        device.pressHome()
        device.wait(Until.gone(By.pkg(targetContext.packageName)), 5_000L)
        device.waitForIdle()
    }

    private fun syncBlockedPackages(packages: List<String>) {
        rulesVersionCounter += 1
        val rulesArray = packages.joinToString(",") { pkg ->
            """{"packageId":"$pkg","appName":"$pkg","action":"block","dailyLimitMinutes":0}"""
        }
        server.rulesJsonBody =
            """{"id":"rules-741-ao01","rulesVersion":$rulesVersionCounter,"childId":"$TEST_CHILD_ID","screenTime":{"bedtimeStart":"00:00","bedtimeEnd":"00:00"},"appRules":[$rulesArray]}"""
        val refreshed = runBlocking { entry.ruleRepository().refresh() }
        assertNotNull("RuleRepository.refresh() must succeed against loopback server", refreshed)
    }

    /**
     * #741 row AO01 (offline enforcement): once rules and LockState are stored locally, disabling
     * both Wi-Fi and mobile data must not lift Lock or Block enforcement on-device.
     *
     * Mutant that breaks this test: requiring an active network check before enforcing cached
     * RuleRepository block rules or LockState overlays.
     */
    @Test
    fun ao01_offlineWifiAndDataDisabledKeepLockAndBlockEnforced() {
        val pidBefore = Process.myPid()
        val ownPkg = targetContext.packageName
        val lockTitle = targetContext.getString(R.string.lock_locked_title)
        val target = EscapeTestSupport.findNonEssentialLaunchableApp(targetContext)
        touchedTargetPackages += target.packageName

        EscapeTestSupport.runShell(instrumentation, "am force-stop ${target.packageName}")
        syncBlockedPackages(listOf(target.packageName))
        assertEquals(RuleRepository.Decision.BLOCK, entry.ruleRepository().evaluate(target.packageName))

        // Take the device completely offline (Wi-Fi + mobile data disabled).
        EscapeTestSupport.runShell(instrumentation, "svc wifi disable")
        EscapeTestSupport.runShell(instrumentation, "svc data disable")

        // 1. Offline App Block must still cover the blocked app.
        val blockActivity = EscapeTestSupport.awaitActivityResumed(
            app,
            BlockActivity::class.java,
            timeoutMs = 12_000L,
        ) {
            app.startActivity(target.intent)
        }
        lastBlockActivity = blockActivity
        val blockVisible = device.wait(Until.hasObject(By.pkg(ownPkg)), EscapeTestSupport.DEFAULT_TIMEOUT_MS)
        assertTrue(
            "BlockActivity must cover ${target.packageName} while offline " +
                "(AO01; currentPkg=${device.currentPackageName}, finishing=${blockActivity.isFinishing})",
            blockVisible,
        )
        assertFalse(
            "Blocked app ${target.packageName} must not stay foreground while offline",
            device.currentPackageName == target.packageName,
        )

        // 2. Offline Device Lock must still return after Home.
        LockState.set(app, LockActivity.MODE_LOCKED)
        EscapeTestSupport.awaitActivityResumed(app, LockActivity::class.java) {
            app.startActivity(
                Intent(app, LockActivity::class.java)
                    .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                    .putExtra(LockActivity.EXTRA_MODE, LockActivity.MODE_LOCKED),
            )
        }
        assertTrue(
            "LockActivity must show while offline",
            device.wait(Until.hasObject(By.pkg(ownPkg).text(lockTitle)), EscapeTestSupport.DEFAULT_TIMEOUT_MS),
        )
        EscapeTestSupport.awaitActivityResumed(app, LockActivity::class.java, timeoutMs = 8_000L) {
            device.pressHome()
        }
        assertTrue(
            "LockActivity must return after Home while offline (AO01; currentPkg=${device.currentPackageName})",
            device.wait(Until.hasObject(By.pkg(ownPkg).text(lockTitle)), EscapeTestSupport.DEFAULT_TIMEOUT_MS),
        )
        assertTrue("LockState must stay active while offline", LockState.isActive(app))
        assertEquals("Agent PID must remain unchanged (E18)", pidBefore, Process.myPid())
    }

    /**
     * #741 row AO02 (critical 5% battery + Battery Saver): simulating 5% battery unplugged and
     * enabling Android Battery Saver (low_power=1) must not stop Lock re-raise or Ring enforcement.
     *
     * Mutant that breaks this test: gating LockActivity re-raise or RingReentryPolicy on battery
     * level / PowerManager.isPowerSaveMode.
     */
    @Test
    fun ao02_lowBatteryAndBatterySaverKeepLockAndRingEnforced() {
        val pidBefore = Process.myPid()
        val ownPkg = targetContext.packageName
        val lockTitle = targetContext.getString(R.string.lock_locked_title)
        val ringTitle = targetContext.getString(R.string.ring_title)

        // Simulate unplugged 5% battery + Battery Saver enabled; keep screen awake and dismiss any low-battery dialog.
        EscapeTestSupport.runShell(instrumentation, "dumpsys battery unplug")
        EscapeTestSupport.runShell(instrumentation, "dumpsys battery set level 5")
        EscapeTestSupport.runShell(instrumentation, "settings put global low_power 1")
        EscapeTestSupport.runShell(instrumentation, "wm dismiss-keyguard")
        EscapeTestSupport.runShell(instrumentation, "input keyevent KEYCODE_WAKEUP")
        device.pressHome()
        device.waitForIdle()

        // 1. Lock survives Home under 5% battery + Battery Saver.
        LockState.set(app, LockActivity.MODE_LOCKED)
        EscapeTestSupport.awaitActivityResumed(app, LockActivity::class.java) {
            app.startActivity(
                Intent(app, LockActivity::class.java)
                    .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                    .putExtra(LockActivity.EXTRA_MODE, LockActivity.MODE_LOCKED),
            )
        }
        val lockShown = device.wait(Until.hasObject(By.pkg(ownPkg).text(lockTitle)), 12_000L)
        assertTrue(
            "LockActivity must show at 5% battery + Battery Saver " +
                "(AO02; currentPkg=${device.currentPackageName}, isShowing=${LockActivity.isShowing})",
            lockShown,
        )
        EscapeTestSupport.awaitActivityResumed(app, LockActivity::class.java, timeoutMs = 8_000L) {
            device.pressHome()
        }
        assertTrue(
            "LockActivity must return after Home at 5% battery + Battery Saver (AO02; currentPkg=${device.currentPackageName})",
            device.wait(Until.hasObject(By.pkg(ownPkg).text(lockTitle)), EscapeTestSupport.DEFAULT_TIMEOUT_MS),
        )
        EscapeTestSupport.clearLockAndDismiss(targetContext)
        device.wait(Until.gone(By.pkg(ownPkg).text(lockTitle)), EscapeTestSupport.DEFAULT_TIMEOUT_MS)

        // 2. Ring survives Home under 5% battery + Battery Saver.
        EscapeTestSupport.awaitActivityResumed(app, RingActivity::class.java) {
            instrumentation.runOnMainSync { Ringer.start(targetContext) }
        }
        assertTrue(
            "RingActivity must show at 5% battery + Battery Saver",
            device.wait(Until.hasObject(By.pkg(ownPkg).text(ringTitle)), EscapeTestSupport.DEFAULT_TIMEOUT_MS),
        )
        EscapeTestSupport.awaitActivityResumed(app, RingActivity::class.java, timeoutMs = 8_000L) {
            device.pressHome()
        }
        assertTrue("Ringer must remain ringing under 5% battery + Battery Saver (AO02)", Ringer.isRinging)
        assertTrue(
            "RingActivity must return after Home under Battery Saver (AO02; currentPkg=${device.currentPackageName})",
            device.wait(Until.hasObject(By.pkg(ownPkg).text(ringTitle)), EscapeTestSupport.DEFAULT_TIMEOUT_MS),
        )

        EscapeTestSupport.awaitActivityDestroyed(app, RingActivity::class.java) {
            instrumentation.runOnMainSync { Ringer.stop(targetContext, RingPolicy.StopSource.PARENT_COMMAND) }
        }
        assertEquals("Agent PID must remain unchanged (E18)", pidBefore, Process.myPid())
    }

    companion object {
        private const val TEST_DEVICE_ID = "test-device-741-ao01"
        private const val TEST_CHILD_ID = "test-child-741-ao01"
    }
}
