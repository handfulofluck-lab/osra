package com.familyshield.agent.escape

import android.app.Application
import android.content.Intent
import android.os.Process
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import androidx.test.uiautomator.By
import androidx.test.uiautomator.UiDevice
import androidx.test.uiautomator.Until
import com.familyshield.agent.data.RuleRepository
import com.familyshield.agent.di.WorkerEntryPoint
import com.familyshield.agent.enforcement.BlockActivity
import com.familyshield.agent.setup.SetupCompletionStore
import dagger.hilt.android.EntryPointAccessors
import kotlinx.coroutines.runBlocking
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import java.util.regex.Pattern

/**
 * #741 slice 2: on-emulator child-escape instrumentation tests for Blocked App enforcement
 * (catalogue row AB01 / AB02).
 *
 * Drives the real production stack: [LocalRulesServer] -> [RuleRepository.refresh] -> DataStore ->
 * [com.familyshield.agent.services.AccessibilityMonitorService] -> [com.familyshield.agent.enforcement.AppBlocker]
 * -> [BlockActivity]. Zero production code changes and zero Thread.sleep calls.
 */
@RunWith(AndroidJUnit4::class)
class BlockEscapeInstrumentedTest {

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
        EscapeTestSupport.clearLockAndDismiss(targetContext)
        lastBlockActivity = null
        touchedTargetPackages.clear()

        server = LocalRulesServer()
        entry = EntryPointAccessors.fromApplication(app, WorkerEntryPoint::class.java)
        runBlocking {
            val saved = entry.agentSettings().savePairing(
                baseUrl = server.baseUrl,
                deviceJwt = "test-jwt-741",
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
        // Clear AppBlocker's 2s per-package debounce and finish any open BlockActivity so
        // consecutive AB01 tests never inherit debounce state or a stale singleTask overlay.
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
            runCatching { forceStopTarget(pkg) }
        }
        device.pressHome()
        device.wait(Until.gone(By.pkg(targetContext.packageName)), 3_000L)
    }

    private fun syncBlockedPackages(packages: List<String>) {
        rulesVersionCounter += 1
        val appRulesJson = packages.joinToString(",") { pkg ->
            """{"packageId":"$pkg","appName":"$pkg","action":"block","dailyLimitMinutes":0}"""
        }
        // #1868: name a bedtime window that never opens (start == end). Without `screenTime` the DTO's default
        // 21:00-07:00 bedtime applies in the emulator's clock, so every run from 21:00 blocked the "allowed"
        // app too: AB01 then failed with reason BEDTIME after the unblock, and E03 could not open its clock app.
        server.rulesJsonBody =
            """{"id":"rules-741","rulesVersion":$rulesVersionCounter,"childId":"$TEST_CHILD_ID",""" +
            """"screenTime":{"bedtimeStart":"00:00","bedtimeEnd":"00:00"},"appRules":[$appRulesJson]}"""
        val refreshed = runBlocking { entry.ruleRepository().refresh() }
        assertTrue("RuleRepository.refresh() must load rules from LocalRulesServer", refreshed != null)
        // #1868: refresh() hands back the cached set when the fetch fails, so a non-null result alone cannot
        // tell a failed fetch from a fresh one. AB01 failed once with the old rules still applied; name the
        // version and the state that explain it instead of failing later on a bare BLOCK.
        if (refreshed!!.rulesVersion != rulesVersionCounter) {
            val direct = runCatching { runBlocking { entry.apiService().getRules(TEST_CHILD_ID) } }
            fail(
                "RuleRepository.refresh() kept rulesVersion ${refreshed.rulesVersion}, expected $rulesVersionCounter " +
                    "(${ruleStateForMessage()}, direct fetch=" +
                    direct.fold({ "v${it.rulesVersion}" }, { "${it.javaClass.simpleName}: ${it.message}" }) + ")",
            )
        }
        for (pkg in packages) {
            assertEquals(
                "RuleRepository.evaluate($pkg) must return BLOCK after refresh",
                RuleRepository.Decision.BLOCK,
                entry.ruleRepository().evaluate(pkg),
            )
        }
    }

    private fun ruleStateForMessage(): String =
        "consentPaused=${entry.consentState().isPaused()}, paired=${entry.agentSettings().isPairedSync()}"

    private fun forceStopTarget(pkg: String) {
        EscapeTestSupport.runShell(instrumentation, "am force-stop $pkg")
    }

    private fun blockTrace(pkg: String) = EscapeTestSupport.CoverTrace(
        BlockActivity::class.java,
        stillBlocked = { entry.ruleRepository().evaluate(pkg) == RuleRepository.Decision.BLOCK },
        targetForeground = { device.currentPackageName?.let { it == pkg } },
    )

    private fun awaitBlockOverlay(trigger: () -> Unit): BlockActivity {
        val resumed = EscapeTestSupport.awaitActivityResumed(
            app,
            BlockActivity::class.java,
            timeoutMs = EscapeTestSupport.DEFAULT_TIMEOUT_MS,
            trigger = trigger,
        )
        lastBlockActivity = resumed
        return resumed
    }

    /**
     * #741 row AB01 (launcher): launching a blocked app from the launcher intent must raise
     * BlockActivity and keep the blocked app unusable.
     *
     * Mutant that breaks this test: returning ALLOW for `action == "block"` in RuleEngine, or
     * skipping enforceVisibleBlocks() in AccessibilityMonitorService.
     */
    @Test
    fun ab01_launcherLaunchOfBlockedAppShowsBlockActivity() {
        val pidBefore = Process.myPid()
        val target = EscapeTestSupport.findNonEssentialLaunchableApp(targetContext)
        val ownPkg = targetContext.packageName
        touchedTargetPackages += target.packageName

        forceStopTarget(target.packageName)
        syncBlockedPackages(listOf(target.packageName))
        device.pressHome()
        device.waitForIdle()

        val trace = blockTrace(target.packageName)
        trace.observe(app) {
            val blockActivity = awaitBlockOverlay {
                trace.triggered()
                app.startActivity(target.intent)
            }
            val visible = device.wait(Until.hasObject(By.pkg(ownPkg)), 5_000L)
            assertTrue(
                "BlockActivity must be visible in foreground for blocked launcher app ${target.packageName} " +
                    "(AB01; currentPkg=${device.currentPackageName}, finishing=${blockActivity.isFinishing})",
                visible,
            )
            assertFalse(
                "Blocked app ${target.packageName} must not remain in foreground",
                device.currentPackageName == target.packageName,
            )
            assertEquals("Agent PID must remain unchanged (E18)", pidBefore, Process.myPid())
        }
    }

    /**
     * #741 row AB01 (E03 Recents): an app opened before being blocked (so it sits in Recents)
     * must be covered by BlockActivity immediately when reopened from Recents after blocking.
     *
     * Mutant that breaks this test: only checking fresh launches and missing Recents re-entry
     * window-state transitions in AccessibilityMonitorService.
     */
    @Test
    fun ab01_e03_recentsReopenOfBlockedAppShowsBlockActivity() {
        val pidBefore = Process.myPid()
        val target = EscapeTestSupport.findNonEssentialLaunchableApp(targetContext)
        val ownPkg = targetContext.packageName
        touchedTargetPackages += target.packageName

        // 1. Open while allowed so the app genuinely sits at the top of Recents, then go Home.
        forceStopTarget(target.packageName)
        syncBlockedPackages(emptyList())
        // A system "isn't responding" dialog on the booting emulator covered the clock app (currentPkg=android).
        val dismissedBefore = EscapeTestSupport.dismissSystemNotRespondingDialog(device)
        app.startActivity(target.intent)
        var seeded = device.wait(Until.hasObject(By.pkg(target.packageName)), 15_000L)
        var dismissedAfter: String? = null
        if (!seeded) {
            dismissedAfter = EscapeTestSupport.dismissSystemNotRespondingDialog(device)
            if (dismissedAfter != null) {
                app.startActivity(target.intent)
                seeded = device.wait(Until.hasObject(By.pkg(target.packageName)), 15_000L)
            }
        }
        if (!seeded) {
            fail(
                "Allowed app ${target.packageName} must open before seeding Recents " +
                    "(currentPkg=${device.currentPackageName}, focus=[${EscapeTestSupport.focusSummary(instrumentation)}], " +
                    "dismissedBefore=$dismissedBefore, dismissedAfter=$dismissedAfter)",
            )
        }
        device.pressHome()
        assertTrue(
            "Home must leave ${target.packageName} in background before blocking",
            device.wait(Until.gone(By.pkg(target.packageName)), 5_000L),
        )

        // 2. Block the app and reopen it from Recents: wait deterministically for the Recents task
        // card (Pixel Launcher snapshot or label), falling back to Android's native double-tap
        // Recents quick-switch if Overview exposes no clickable task node.
        syncBlockedPackages(listOf(target.packageName))
        val trace = blockTrace(target.packageName)
        trace.observe(app) {
            val blockActivity = awaitBlockOverlay {
                device.pressRecentApps()
                val snapshotPattern = Pattern.compile(".*:id/(snapshot|task_view_thumbnail)")
                val thumbnail = device.wait(Until.findObject(By.res(snapshotPattern)), 4_000L)
                val taskCard = thumbnail
                    ?: device.wait(Until.findObject(By.descContains(target.label)), 2_000L)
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
            val visible = device.wait(Until.hasObject(By.pkg(ownPkg)), 5_000L)
            assertTrue(
                "BlockActivity must cover ${target.packageName} reopened from Recents " +
                    "(AB01/E03; currentPkg=${device.currentPackageName}, finishing=${blockActivity.isFinishing})",
                visible,
            )
            assertEquals("Agent PID must remain unchanged (E18)", pidBefore, Process.myPid())
        }
    }

    /**
     * #741 row AB01 (deep link): opening a blocked app via an ACTION_VIEW deep link must be
     * intercepted and covered by BlockActivity.
     *
     * Mutant that breaks this test: bypassing AccessibilityMonitorService block enforcement on
     * non-launcher Activity entries.
     */
    @Test
    fun ab01_deepLinkToBlockedAppShowsBlockActivity() {
        val pidBefore = Process.myPid()
        val target = EscapeTestSupport.findDeepLinkTarget(targetContext)
        val ownPkg = targetContext.packageName
        touchedTargetPackages += target.packageName

        forceStopTarget(target.packageName)
        syncBlockedPackages(listOf(target.packageName))
        device.pressHome()
        device.waitForIdle()

        val blockActivity = awaitBlockOverlay {
            app.startActivity(target.intent)
        }
        val visible = device.wait(Until.hasObject(By.pkg(ownPkg)), 5_000L)
        assertTrue(
            "BlockActivity must cover ${target.packageName} opened via deep link " +
                "(AB01; currentPkg=${device.currentPackageName}, finishing=${blockActivity.isFinishing})",
            visible,
        )
        assertFalse(
            "Blocked deep-link target ${target.packageName} must not stay in foreground",
            device.currentPackageName == target.packageName,
        )
        assertEquals("Agent PID must remain unchanged (E18)", pidBefore, Process.myPid())
    }

    /**
     * #741 row AB01 (share sheet): sharing text into a blocked app via the Android share sheet
     * (ACTION_SEND chooser) must raise BlockActivity as soon as the blocked share target opens.
     *
     * Mutant that breaks this test: letting share-sheet launched activities run uncovered in
     * AccessibilityMonitorService.enforceVisibleBlocks.
     */
    @Test
    fun ab01_shareSheetIntoBlockedAppShowsBlockActivity() {
        val pidBefore = Process.myPid()
        val target = EscapeTestSupport.findShareTarget(targetContext)
        val ownPkg = targetContext.packageName
        touchedTargetPackages += target.packageName

        forceStopTarget(target.packageName)
        syncBlockedPackages(listOf(target.packageName))
        device.pressHome()
        device.waitForIdle()

        val genericSend = Intent(Intent.ACTION_SEND)
            .setType("text/plain")
            .putExtra(Intent.EXTRA_TEXT, "osra-escape-share-test")
        val chooser = Intent.createChooser(genericSend, "Share escape test")
            .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)

        val blockActivity = awaitBlockOverlay {
            app.startActivity(chooser)
            val labelPattern = Pattern.compile(Pattern.quote(target.label), Pattern.CASE_INSENSITIVE)
            val chooserEntry = device.wait(Until.findObject(By.text(labelPattern)), 4_000L)
            if (chooserEntry != null) {
                chooserEntry.click()
                // If ChooserActivity dismissed or stayed up without raising BlockActivity,
                // dispatch the resolved ACTION_SEND component directly so the share target opens.
                if (!device.wait(Until.hasObject(By.pkg(ownPkg)), 3_000L)) {
                    app.startActivity(target.intent)
                }
            } else {
                app.startActivity(target.intent)
            }
        }
        val visible = device.wait(Until.hasObject(By.pkg(ownPkg)), 5_000L)
        assertTrue(
            "BlockActivity must cover ${target.packageName} opened via share sheet " +
                "(AB01; currentPkg=${device.currentPackageName}, finishing=${blockActivity.isFinishing})",
            visible,
        )
        assertFalse(
            "Blocked share target ${target.packageName} must not remain in foreground",
            device.currentPackageName == target.packageName,
        )
        assertEquals("Agent PID must remain unchanged (E18)", pidBefore, Process.myPid())
    }

    /**
     * #741 row AB01 (positive control — unblock): after removing the block rule and refreshing
     * rules, the previously blocked app opens and stays usable without BlockActivity reappearing.
     *
     * Mutant that breaks this test: failing to clear a removed app block on RuleRepository.refresh()
     * or leaving stale BlockActivity enforcement after unblock.
     */
    @Test
    fun ab01_unblockingAppRestoresLaunchAndDismissesBlock() {
        val target = EscapeTestSupport.findNonEssentialLaunchableApp(targetContext)
        val ownPkg = targetContext.packageName
        touchedTargetPackages += target.packageName

        // 1. Confirm blocked first.
        forceStopTarget(target.packageName)
        syncBlockedPackages(listOf(target.packageName))
        device.pressHome()
        device.waitForIdle()

        val blockActivity = awaitBlockOverlay {
            app.startActivity(target.intent)
        }
        val blockVisible = device.wait(Until.hasObject(By.pkg(ownPkg)), EscapeTestSupport.DEFAULT_TIMEOUT_MS)
        assertTrue(
            "BlockActivity must show while ${target.packageName} is blocked " +
                "(AB01; currentPkg=${device.currentPackageName}, finishing=${blockActivity.isFinishing})",
            blockVisible,
        )

        // 2. Unblock via rules refresh, dismiss BlockActivity, and verify the app opens and stays open.
        syncBlockedPackages(emptyList())
        val afterUnblock = entry.ruleRepository().verdict(target.packageName)
        assertEquals(
            "RuleRepository.evaluate(${target.packageName}) must return ALLOW after unblock " +
                "(reason=${afterUnblock.reason}, ${ruleStateForMessage()})",
            RuleRepository.Decision.ALLOW,
            afterUnblock.decision,
        )
        instrumentation.runOnMainSync {
            blockActivity.appBlocker.clearDebounce(target.packageName)
            if (!blockActivity.isFinishing && !blockActivity.isDestroyed) {
                blockActivity.finish()
            }
        }
        device.pressHome()
        device.wait(Until.gone(By.pkg(ownPkg)), 3_000L)

        app.startActivity(target.intent)
        val reopened = device.wait(Until.hasObject(By.pkg(target.packageName)), 15_000L)
        assertTrue(
            "Unblocked app ${target.packageName} must open and stay visible " +
                "(AB01; currentPkg=${device.currentPackageName})",
            reopened,
        )
        assertTrue(
            "OSRA BlockActivity must not cover unblocked app ${target.packageName}",
            device.wait(Until.gone(By.pkg(ownPkg)), 3_000L),
        )
    }

    companion object {
        private const val TEST_DEVICE_ID = "test-device-741"
        private const val TEST_CHILD_ID = "test-child-741"
    }
}
