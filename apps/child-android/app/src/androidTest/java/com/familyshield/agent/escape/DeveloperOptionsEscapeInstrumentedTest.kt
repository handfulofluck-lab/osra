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
import org.junit.Test
import org.junit.runner.RunWith

/**
 * #741 slice 4: on-emulator child-escape instrumentation tests for Developer Options set against
 * enforcement (catalogue row AS11: Don't keep activities, animation scale 0, Force activities to
 * be resizable). Original global settings are captured before each test and restored in tearDown.
 *
 * Zero production code changes and zero Thread.sleep calls.
 */
@RunWith(AndroidJUnit4::class)
class DeveloperOptionsEscapeInstrumentedTest {

    private val instrumentation = InstrumentationRegistry.getInstrumentation()
    private val targetContext = instrumentation.targetContext
    private val app: Application
        get() = targetContext.applicationContext as Application

    private lateinit var device: UiDevice
    private lateinit var server: LocalRulesServer
    private lateinit var entry: WorkerEntryPoint
    private var rulesVersionCounter: Int = 0
    private var lastBlockActivity: BlockActivity? = null
    private val savedGlobals = linkedMapOf<String, String?>()
    private val touchedTargetPackages = mutableSetOf<String>()

    @Before
    fun setUp() {
        device = EscapeTestSupport.configureUiDevice(instrumentation)
        EscapeTestSupport.ensureAccessibilityMonitorBound(instrumentation, targetContext)
        EscapeTestSupport.clearLockAndDismiss(targetContext)
        EscapeTestSupport.clearParentCodeAndGrace(targetContext)

        server = LocalRulesServer()
        entry = EntryPointAccessors.fromApplication(app, WorkerEntryPoint::class.java)
        runBlocking {
            val saved = entry.agentSettings().savePairing(
                baseUrl = server.baseUrl,
                deviceJwt = "test-jwt-741-as11",
                deviceId = TEST_DEVICE_ID,
                childId = TEST_CHILD_ID,
            )
            assertTrue("Synthetic test pairing must persist in AgentSettings", saved)
        }
        SetupCompletionStore.markCompleted(app, TEST_DEVICE_ID)
        syncBlockedPackages(emptyList())

        for (key in DEV_OPTION_KEYS) {
            val raw = EscapeTestSupport.runShell(instrumentation, "settings get global $key").trim()
            savedGlobals[key] = if (raw.isEmpty() || raw == "null") null else raw
        }
        device.pressHome()
        device.waitForIdle()
    }

    @After
    fun tearDown() {
        for ((key, original) in savedGlobals) {
            runCatching {
                if (original == null) {
                    EscapeTestSupport.runShell(instrumentation, "settings delete global $key")
                } else {
                    EscapeTestSupport.runShell(instrumentation, "settings put global $key $original")
                }
            }
        }
        savedGlobals.clear()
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
        runCatching { syncBlockedPackages(emptyList()) }
        runCatching { runBlocking { entry.ruleRepository().forgetRules() } }
        runCatching { runBlocking { entry.agentSettings().clearPairing() } }
        runCatching { server.close() }
        for (pkg in touchedTargetPackages) {
            runCatching { EscapeTestSupport.runShell(instrumentation, "am force-stop $pkg") }
        }
        touchedTargetPackages.clear()
        device.pressHome()
        device.wait(Until.gone(By.pkg(targetContext.packageName)), 5_000L)
        device.waitForIdle()
    }

    private fun enableHostileDeveloperOptions() {
        EscapeTestSupport.runShell(instrumentation, "settings put global always_finish_activities 1")
        EscapeTestSupport.runShell(instrumentation, "settings put global window_animation_scale 0")
        EscapeTestSupport.runShell(instrumentation, "settings put global transition_animation_scale 0")
        EscapeTestSupport.runShell(instrumentation, "settings put global animator_duration_scale 0")
        EscapeTestSupport.runShell(instrumentation, "settings put global force_resizable_activities 1")
    }

    private fun syncBlockedPackages(packages: List<String>) {
        rulesVersionCounter += 1
        val rulesArray = packages.joinToString(",") { pkg ->
            """{"packageId":"$pkg","appName":"$pkg","action":"block","dailyLimitMinutes":0}"""
        }
        server.rulesJsonBody =
            """{"id":"rules-741-as11","rulesVersion":$rulesVersionCounter,"childId":"$TEST_CHILD_ID","screenTime":{"bedtimeStart":"00:00","bedtimeEnd":"00:00"},"appRules":[$rulesArray]}"""
        val refreshed = runBlocking { entry.ruleRepository().refresh() }
        assertNotNull("RuleRepository.refresh() must succeed against loopback server", refreshed)
    }

    /**
     * #741 row AS11 (Device Lock under Don't keep activities + animation scale 0 + force resizable):
     * even when Android destroys backgrounded Activities immediately, pressing Home or launching a
     * non-essential app while locked must re-raise LockActivity and preserve LockState.
     *
     * Mutant that breaks this test: clearing LockState in LockActivity.onDestroy() or failing to
     * re-launch LockActivity once the previous instance is destroyed by always_finish_activities=1.
     */
    @Test
    fun as11_dontKeepActivitiesAndZeroAnimScaleKeepLockEnforced() {
        val pidBefore = Process.myPid()
        val ownPkg = targetContext.packageName
        val lockTitle = targetContext.getString(R.string.lock_locked_title)
        val otherApp = EscapeTestSupport.findNonEssentialLaunchableApp(targetContext)
        touchedTargetPackages += otherApp.packageName

        enableHostileDeveloperOptions()

        LockState.set(app, LockActivity.MODE_LOCKED)
        EscapeTestSupport.awaitActivityResumed(app, LockActivity::class.java) {
            app.startActivity(
                Intent(app, LockActivity::class.java)
                    .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                    .putExtra(LockActivity.EXTRA_MODE, LockActivity.MODE_LOCKED),
            )
        }
        assertTrue(
            "LockActivity must show initially under AS11 developer options",
            device.wait(Until.hasObject(By.pkg(ownPkg).text(lockTitle)), EscapeTestSupport.DEFAULT_TIMEOUT_MS),
        )

        // Press Home -> always_finish_activities destroys the paused LockActivity, yet Lock must return.
        EscapeTestSupport.awaitActivityResumed(app, LockActivity::class.java, timeoutMs = 8_000L) {
            device.pressHome()
        }
        assertTrue(
            "LockActivity must return after Home under always_finish_activities=1 (AS11; currentPkg=${device.currentPackageName})",
            device.wait(Until.hasObject(By.pkg(ownPkg).text(lockTitle)), EscapeTestSupport.DEFAULT_TIMEOUT_MS),
        )
        assertTrue("LockState must remain active after Home under AS11", LockState.isActive(app))

        // Launch another non-essential app -> LockActivity must cover it immediately.
        EscapeTestSupport.awaitActivityResumed(app, LockActivity::class.java, timeoutMs = 8_000L) {
            app.startActivity(otherApp.intent)
        }
        assertTrue(
            "LockActivity must cover ${otherApp.packageName} under AS11 (currentPkg=${device.currentPackageName})",
            device.wait(Until.hasObject(By.pkg(ownPkg).text(lockTitle)), EscapeTestSupport.DEFAULT_TIMEOUT_MS),
        )
        assertFalse(
            "Non-essential app ${otherApp.packageName} must not stay foreground under AS11",
            device.currentPackageName == otherApp.packageName,
        )
        assertEquals("Agent PID must remain unchanged (E18)", pidBefore, Process.myPid())
    }

    /**
     * #741 row AS11 (App Block under Don't keep activities + animation scale 0 + force resizable):
     * launching a blocked app while hostile developer options are active must still trigger
     * BlockActivity and prevent the blocked app from staying in the foreground.
     *
     * Mutant that breaks this test: losing block-raise state when BlockActivity is destroyed under
     * always_finish_activities=1 or skipping block enforcement when animation scale is 0.
     */
    @Test
    fun as11_dontKeepActivitiesAndForceResizableKeepBlockEnforced() {
        val pidBefore = Process.myPid()
        val ownPkg = targetContext.packageName
        val target = EscapeTestSupport.findNonEssentialLaunchableApp(targetContext)
        touchedTargetPackages += target.packageName

        EscapeTestSupport.runShell(instrumentation, "am force-stop ${target.packageName}")
        syncBlockedPackages(listOf(target.packageName))
        assertEquals(
            "RuleRepository must evaluate ${target.packageName} as BLOCK",
            RuleRepository.Decision.BLOCK,
            entry.ruleRepository().evaluate(target.packageName),
        )

        enableHostileDeveloperOptions()
        EscapeTestSupport.ensureAccessibilityMonitorBound(instrumentation, targetContext)
        device.pressHome()
        device.waitForIdle()

        // #1879: keep observing after resume until the original visibility assertion completes.
        val trace = EscapeTestSupport.CoverTrace(BlockActivity::class.java) {
            device.currentPackageName?.let { it == target.packageName }
        }
        trace.observe(app) {
            val blockActivity = try {
                EscapeTestSupport.awaitActivityResumed(
                    app,
                    BlockActivity::class.java,
                    timeoutMs = 15_000L,
                ) {
                    trace.triggered()
                    app.startActivity(target.intent)
                }
            } catch (e: AssertionError) {
                val focusDump = runCatching {
                    EscapeTestSupport.runShell(instrumentation, "dumpsys window displays")
                        .lineSequence()
                        .filter { it.contains("mCurrentFocus") || it.contains("mFocusedApp") }
                        .map { it.trim() }
                        .take(4)
                        .joinToString(" | ")
                }.getOrDefault("unavailable")
                throw AssertionError(
                    "${e.message} (AS11; target=${target.packageName}, currentPkg=${device.currentPackageName}, " +
                        "decision=${entry.ruleRepository().evaluate(target.packageName)}, " +
                        "serviceRunning=${com.familyshield.agent.services.AccessibilityMonitorService.isRunning}, " +
                        "focus=[$focusDump])",
                    e,
                )
            }
            lastBlockActivity = blockActivity
            val visible = device.wait(Until.hasObject(By.pkg(ownPkg)), EscapeTestSupport.DEFAULT_TIMEOUT_MS)
            assertTrue(
                "BlockActivity must cover ${target.packageName} under AS11 " +
                    "(currentPkg=${device.currentPackageName}, finishing=${blockActivity.isFinishing})",
                visible,
            )
            assertFalse(
                "Blocked app ${target.packageName} must not remain foreground under AS11",
                device.currentPackageName == target.packageName,
            )
            assertEquals("Agent PID must remain unchanged (E18)", pidBefore, Process.myPid())
        }
    }

    companion object {
        private const val TEST_DEVICE_ID = "test-device-741-as11"
        private const val TEST_CHILD_ID = "test-child-741-as11"
        private val DEV_OPTION_KEYS = listOf(
            "always_finish_activities",
            "window_animation_scale",
            "transition_animation_scale",
            "animator_duration_scale",
            "force_resizable_activities",
        )
    }
}
