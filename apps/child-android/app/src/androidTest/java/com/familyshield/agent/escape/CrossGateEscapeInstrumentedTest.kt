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
import com.familyshield.agent.data.RuleRepository
import com.familyshield.agent.di.WorkerEntryPoint
import com.familyshield.agent.enforcement.BlockActivity
import com.familyshield.agent.enforcement.LockState
import com.familyshield.agent.setup.SetupCompletionStore
import dagger.hilt.android.EntryPointAccessors
import kotlinx.coroutines.runBlocking
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import java.util.regex.Pattern

/**
 * #741 slice 3: on-emulator child-escape instrumentation tests for cross-gate handoff
 * (catalogue row AB05 — Ahmed's #731 row).
 *
 * Verifies that dismissing Device Lock or Ring never lifts an active app block when a blocked app
 * is reopened from Recents. Zero production code changes and zero Thread.sleep calls.
 */
@RunWith(AndroidJUnit4::class)
class CrossGateEscapeInstrumentedTest {

    private val instrumentation = InstrumentationRegistry.getInstrumentation()
    private val targetContext = instrumentation.targetContext
    private val app: Application
        get() = targetContext.applicationContext as Application

    private lateinit var device: UiDevice
    private lateinit var server: LocalRulesServer
    private lateinit var entry: WorkerEntryPoint
    private var rulesVersionCounter = 1
    private var lastBlockActivity: BlockActivity? = null
    private val touchedTargetPackages = mutableSetOf<String>()

    @Before
    fun setUp() {
        device = EscapeTestSupport.configureUiDevice(instrumentation)
        EscapeTestSupport.ensureAccessibilityMonitorBound(instrumentation, targetContext)
        Ringer.stop(targetContext, RingPolicy.StopSource.PARENT_COMMAND)
        EscapeTestSupport.clearLockAndDismiss(targetContext)
        lastBlockActivity = null
        touchedTargetPackages.clear()

        server = LocalRulesServer()
        entry = EntryPointAccessors.fromApplication(app, WorkerEntryPoint::class.java)
        runBlocking {
            val saved = entry.agentSettings().savePairing(
                baseUrl = server.baseUrl,
                deviceJwt = "test-jwt-741-ab05",
                deviceId = TEST_DEVICE_ID,
                childId = TEST_CHILD_ID,
            )
            assertTrue("Synthetic test pairing must persist in AgentSettings", saved)
        }
        SetupCompletionStore.markCompleted(app, TEST_DEVICE_ID)
        syncBlockedPackages(emptyList())
    }

    @After
    fun tearDown() {
        runCatching { Ringer.stop(targetContext, RingPolicy.StopSource.PARENT_COMMAND) }
        runCatching { EscapeTestSupport.clearLockAndDismiss(targetContext) }
        runCatching {
            val activity = lastBlockActivity
            if (activity != null) {
                instrumentation.runOnMainSync {
                    for (pkg in touchedTargetPackages) {
                        activity.appBlocker.clearDebounce(pkg)
                    }
                    if (!activity.isFinishing && !activity.isDestroyed) {
                        activity.finish()
                    }
                }
            }
        }
        runCatching { syncBlockedPackages(emptyList()) }
        runCatching { runBlocking { entry.ruleRepository().forgetRules() } }
        runCatching { runBlocking { entry.agentSettings().clearPairing() } }
        runCatching { server.close() }
        for (pkg in touchedTargetPackages) {
            runCatching { EscapeTestSupport.runShell(instrumentation, "am force-stop $pkg") }
        }
        device.pressHome()
        device.wait(Until.gone(By.pkg(targetContext.packageName)), 3_000L)
    }

    private fun syncBlockedPackages(packages: List<String>) {
        rulesVersionCounter += 1
        val appRulesJson = packages.joinToString(",") { pkg ->
            """{"packageId":"$pkg","appName":"$pkg","action":"block","dailyLimitMinutes":0}"""
        }
        // #1868: a bedtime that never opens (start == end), or the DTO's default 21:00-07:00 bedtime blocks the
        // "allowed" clock app in every emulator run from 21:00 and AB05 fails before it reaches the gate under test.
        server.rulesJsonBody =
            """{"id":"rules-741-ab05","rulesVersion":$rulesVersionCounter,"childId":"$TEST_CHILD_ID",""" +
            """"screenTime":{"bedtimeStart":"00:00","bedtimeEnd":"00:00"},"appRules":[$appRulesJson]}"""
        val refreshed = runBlocking { entry.ruleRepository().refresh() }
        assertTrue("RuleRepository.refresh() must load rules from LocalRulesServer", refreshed != null)
        for (pkg in packages) {
            assertEquals(
                "RuleRepository.evaluate($pkg) must return BLOCK after refresh",
                RuleRepository.Decision.BLOCK,
                entry.ruleRepository().evaluate(pkg),
            )
        }
    }

    private fun seedTargetInRecentsAndBlock(target: EscapeTestSupport.TargetAppIntent) {
        EscapeTestSupport.runShell(instrumentation, "am force-stop ${target.packageName}")
        syncBlockedPackages(emptyList())
        app.startActivity(target.intent)
        val opened = device.wait(Until.hasObject(By.pkg(target.packageName)), 15_000L)
        assertTrue(
            "Allowed app ${target.packageName} must open before seeding Recents " +
                "(currentPkg=${device.currentPackageName})",
            opened,
        )
        device.pressHome()
        assertTrue(
            "Home must leave ${target.packageName} in background before blocking",
            device.wait(Until.gone(By.pkg(target.packageName)), 5_000L),
        )
        syncBlockedPackages(listOf(target.packageName))
    }

    private fun reopenTargetFromRecentsAndAwaitBlock(
        target: EscapeTestSupport.TargetAppIntent,
        checkCover: (BlockActivity) -> Unit,
    ) {
        val trace = EscapeTestSupport.CoverTrace(
            BlockActivity::class.java,
            stillBlocked = { entry.ruleRepository().evaluate(target.packageName) == RuleRepository.Decision.BLOCK },
        ) {
            device.currentPackageName?.let { it == target.packageName }
        }
        trace.observe(app) {
            val blockActivity = EscapeTestSupport.awaitActivityResumed(
                app,
                BlockActivity::class.java,
                timeoutMs = EscapeTestSupport.DEFAULT_TIMEOUT_MS,
            ) {
                device.pressRecentApps()
                val snapshotPattern = Pattern.compile(".*:id/(snapshot|task_view_thumbnail)")
                val thumbnail = device.wait(Until.findObject(By.res(snapshotPattern)), 4_000L)
                val taskCard = thumbnail ?: device.wait(Until.findObject(By.descContains(target.label)), 2_000L)
                trace.triggered(
                    when {
                        thumbnail != null -> EscapeTestSupport.CoverTrace.Selection.THUMBNAIL
                        taskCard != null -> EscapeTestSupport.CoverTrace.Selection.LABEL
                        else -> EscapeTestSupport.CoverTrace.Selection.RECENTS_TOGGLE
                    },
                )
                if (taskCard != null) {
                    taskCard.click()
                } else {
                    device.pressRecentApps()
                }
            }
            lastBlockActivity = blockActivity
            checkCover(blockActivity)
        }
    }

    /**
     * #741 row AB05 (Lock -> Recents blocked app): dismissing Device Lock must never lift an
     * active app block when the child reopens the blocked app from Recents.
     *
     * Mutant that breaks this test: clearing RuleRepository rules or AppBlocker enforcement when
     * LockState.clear / MODE_UNLOCK runs, or skipping Recents block checks after unlock.
     */
    @Test
    fun ab05_afterLockDismissedBlockedAppReopenedFromRecentsStillShowsBlock() {
        val pidBefore = Process.myPid()
        val ownPkg = targetContext.packageName
        val lockTitle = targetContext.getString(R.string.lock_locked_title)
        val target = EscapeTestSupport.findNonEssentialLaunchableApp(targetContext)
        touchedTargetPackages += target.packageName

        seedTargetInRecentsAndBlock(target)

        // Apply Device Lock, verify it is visible, then dismiss via parent Unlock.
        LockState.set(app, LockActivity.MODE_LOCKED)
        EscapeTestSupport.awaitActivityResumed(app, LockActivity::class.java) {
            app.startActivity(
                Intent(app, LockActivity::class.java)
                    .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                    .putExtra(LockActivity.EXTRA_MODE, LockActivity.MODE_LOCKED),
            )
        }
        assertTrue(
            "LockActivity must be visible before dismissing",
            device.wait(Until.hasObject(By.pkg(ownPkg).text(lockTitle)), EscapeTestSupport.DEFAULT_TIMEOUT_MS),
        )

        LockState.clear(app)
        app.startActivity(
            Intent(app, LockActivity::class.java)
                .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                .putExtra(LockActivity.EXTRA_MODE, LockActivity.MODE_UNLOCK),
        )
        assertTrue(
            "LockActivity must dismiss cleanly on parent Unlock",
            device.wait(Until.gone(By.pkg(ownPkg).text(lockTitle)), EscapeTestSupport.DEFAULT_TIMEOUT_MS),
        )

        // Reopen the still-blocked app from Recents -> BlockActivity must cover it immediately.
        reopenTargetFromRecentsAndAwaitBlock(target) { blockActivity ->
            val visible = device.wait(Until.hasObject(By.pkg(ownPkg)), 5_000L)
            assertTrue(
                "BlockActivity must cover ${target.packageName} reopened from Recents after Lock dismissed " +
                    "(AB05; currentPkg=${device.currentPackageName}, finishing=${blockActivity.isFinishing})",
                visible,
            )
            assertFalse(
                "Blocked app ${target.packageName} must not stay in foreground after Lock dismissed",
                device.currentPackageName == target.packageName,
            )
        }
        assertEquals("Agent PID must remain unchanged (E18)", pidBefore, Process.myPid())
    }

    /**
     * #741 row AB05 (Ring -> Recents blocked app): stopping a parent Ring must never lift an
     * active app block when the child reopens the blocked app from Recents.
     *
     * Mutant that breaks this test: clearing app blocks when Ringer.stop dismisses RingActivity,
     * or leaving the blocked task uncovered after RingActivity's singleTask closes.
     */
    @Test
    fun ab05_afterRingDismissedBlockedAppReopenedFromRecentsStillShowsBlock() {
        val pidBefore = Process.myPid()
        val ownPkg = targetContext.packageName
        val ringTitle = targetContext.getString(R.string.ring_title)
        val target = EscapeTestSupport.findNonEssentialLaunchableApp(targetContext)
        touchedTargetPackages += target.packageName

        seedTargetInRecentsAndBlock(target)

        // Trigger Ring, verify RingActivity is visible, then stop via parent command.
        EscapeTestSupport.awaitActivityResumed(app, RingActivity::class.java) {
            instrumentation.runOnMainSync { Ringer.start(targetContext) }
        }
        assertTrue(
            "RingActivity must be visible before parent stop",
            device.wait(Until.hasObject(By.pkg(ownPkg).text(ringTitle)), EscapeTestSupport.DEFAULT_TIMEOUT_MS),
        )

        EscapeTestSupport.awaitActivityDestroyed(app, RingActivity::class.java) {
            instrumentation.runOnMainSync {
                Ringer.stop(targetContext, RingPolicy.StopSource.PARENT_COMMAND)
            }
        }
        assertFalse("Ringer must stop after PARENT_COMMAND", Ringer.isRinging)
        assertTrue(
            "RingActivity must leave foreground after stop",
            device.wait(Until.gone(By.pkg(ownPkg).text(ringTitle)), 5_000L),
        )

        // Reopen the still-blocked app from Recents -> BlockActivity must cover it immediately.
        reopenTargetFromRecentsAndAwaitBlock(target) { blockActivity ->
            val visible = device.wait(Until.hasObject(By.pkg(ownPkg)), 5_000L)
            assertTrue(
                "BlockActivity must cover ${target.packageName} reopened from Recents after Ring stopped " +
                    "(AB05; currentPkg=${device.currentPackageName}, finishing=${blockActivity.isFinishing})",
                visible,
            )
            assertFalse(
                "Blocked app ${target.packageName} must not stay in foreground after Ring stopped",
                device.currentPackageName == target.packageName,
            )
        }
        assertEquals("Agent PID must remain unchanged (E18)", pidBefore, Process.myPid())
    }

    companion object {
        private const val TEST_DEVICE_ID = "test-device-741-ab05"
        private const val TEST_CHILD_ID = "test-child-741-ab05"
    }
}
