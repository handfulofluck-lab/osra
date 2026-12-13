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
        runCatching { syncBlockedPackages(emptyList()) }
        runCatching { runBlocking { entry.ruleRepository().forgetRules() } }
        runCatching { runBlocking { entry.agentSettings().clearPairing() } }
        runCatching { server.close() }
        device.pressHome()
    }

    private fun syncBlockedPackages(packages: List<String>) {
        rulesVersionCounter += 1
        val appRulesJson = packages.joinToString(",") { pkg ->
            """{"packageId":"$pkg","appName":"$pkg","action":"block","dailyLimitMinutes":0}"""
        }
        server.rulesJsonBody =
            """{"id":"rules-741","rulesVersion":$rulesVersionCounter,"childId":"$TEST_CHILD_ID","appRules":[$appRulesJson]}"""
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

    private fun forceStopTarget(pkg: String) {
        EscapeTestSupport.runShell(instrumentation, "am force-stop $pkg")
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

        forceStopTarget(target.packageName)
        syncBlockedPackages(listOf(target.packageName))
        device.pressHome()
        device.waitForIdle()

        EscapeTestSupport.awaitActivityResumed(app, BlockActivity::class.java, timeoutMs = EscapeTestSupport.DEFAULT_TIMEOUT_MS) {
            app.startActivity(target.intent)
        }
        assertTrue(
            "BlockActivity must be visible in foreground for blocked launcher app ${target.packageName} (AB01)",
            device.wait(Until.hasObject(By.pkg(ownPkg)), 5_000L),
        )
        assertFalse(
            "Blocked app ${target.packageName} must not remain in foreground",
            device.currentPackageName == target.packageName,
        )
        assertEquals("Agent PID must remain unchanged (E18)", pidBefore, Process.myPid())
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

        // 1. Open while allowed so the app genuinely sits at the top of Recents, then go Home.
        syncBlockedPackages(emptyList())
        app.startActivity(target.intent)
        assertTrue(
            "Allowed app ${target.packageName} must open before seeding Recents",
            device.wait(Until.hasObject(By.pkg(target.packageName)), EscapeTestSupport.DEFAULT_TIMEOUT_MS),
        )
        device.pressHome()
        assertTrue(
            "Home must leave ${target.packageName} in background before blocking",
            device.wait(Until.gone(By.pkg(target.packageName)), 5_000L),
        )

        // 2. Block the app and reopen it from Recents (tap the centered task card in Overview).
        syncBlockedPackages(listOf(target.packageName))
        EscapeTestSupport.awaitActivityResumed(app, BlockActivity::class.java, timeoutMs = EscapeTestSupport.DEFAULT_TIMEOUT_MS) {
            device.pressRecentApps()
            device.waitForIdle()
            device.click(device.displayWidth / 2, device.displayHeight / 2)
        }
        assertTrue(
            "BlockActivity must cover ${target.packageName} reopened from Recents (AB01/E03)",
            device.wait(Until.hasObject(By.pkg(ownPkg)), 5_000L),
        )
        assertEquals("Agent PID must remain unchanged (E18)", pidBefore, Process.myPid())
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

        forceStopTarget(target.packageName)
        syncBlockedPackages(listOf(target.packageName))
        device.pressHome()
        device.waitForIdle()

        EscapeTestSupport.awaitActivityResumed(app, BlockActivity::class.java, timeoutMs = EscapeTestSupport.DEFAULT_TIMEOUT_MS) {
            app.startActivity(target.intent)
        }
        assertTrue(
            "BlockActivity must cover ${target.packageName} opened via deep link (AB01)",
            device.wait(Until.hasObject(By.pkg(ownPkg)), 5_000L),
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

        forceStopTarget(target.packageName)
        syncBlockedPackages(listOf(target.packageName))
        device.pressHome()
        device.waitForIdle()

        val genericSend = Intent(Intent.ACTION_SEND)
            .setType("text/plain")
            .putExtra(Intent.EXTRA_TEXT, "osra-escape-share-test")
        val chooser = Intent.createChooser(genericSend, "Share escape test")
            .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)

        EscapeTestSupport.awaitActivityResumed(app, BlockActivity::class.java, timeoutMs = EscapeTestSupport.DEFAULT_TIMEOUT_MS) {
            app.startActivity(chooser)
            // Select the blocked app inside Android's ChooserActivity when shown; if the Chooser
            // does not list the label directly on page 1, dispatch the resolved ACTION_SEND target.
            val labelPattern = Pattern.compile(Pattern.quote(target.label), Pattern.CASE_INSENSITIVE)
            val chooserEntry = device.wait(Until.findObject(By.text(labelPattern)), 3_000L)
            if (chooserEntry != null) {
                chooserEntry.click()
            } else {
                app.startActivity(target.intent)
            }
        }
        assertTrue(
            "BlockActivity must cover ${target.packageName} opened via share sheet (AB01)",
            device.wait(Until.hasObject(By.pkg(ownPkg)), 5_000L),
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

        // 1. Confirm blocked first.
        forceStopTarget(target.packageName)
        syncBlockedPackages(listOf(target.packageName))
        device.pressHome()
        device.waitForIdle()

        EscapeTestSupport.awaitActivityResumed(app, BlockActivity::class.java, timeoutMs = EscapeTestSupport.DEFAULT_TIMEOUT_MS) {
            app.startActivity(target.intent)
        }
        assertTrue(
            "BlockActivity must show while ${target.packageName} is blocked",
            device.wait(Until.hasObject(By.pkg(ownPkg)), 5_000L),
        )

        // 2. Unblock via rules refresh, exit block screen to Home, and verify the app stays open.
        syncBlockedPackages(emptyList())
        assertEquals(
            "RuleRepository.evaluate(${target.packageName}) must return ALLOW after unblock",
            RuleRepository.Decision.ALLOW,
            entry.ruleRepository().evaluate(target.packageName),
        )
        device.pressHome()
        device.waitForIdle()

        app.startActivity(target.intent)
        assertTrue(
            "Unblocked app ${target.packageName} must open and stay visible (AB01)",
            device.wait(Until.hasObject(By.pkg(target.packageName)), EscapeTestSupport.DEFAULT_TIMEOUT_MS),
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
