package com.familyshield.agent.escape

import android.app.Application
import android.os.Process
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import androidx.test.uiautomator.By
import androidx.test.uiautomator.UiDevice
import androidx.test.uiautomator.Until
import com.familyshield.agent.R
import com.familyshield.agent.commands.LockActivity
import com.familyshield.agent.di.WorkerEntryPoint
import com.familyshield.agent.enforcement.BedtimeLockOverrideStore
import com.familyshield.agent.enforcement.BedtimeLockPolicy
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
import java.time.LocalTime
import java.time.ZonedDateTime
import java.time.format.DateTimeFormatter

/**
 * #741 slice 3: on-emulator child-escape instrumentation tests for scheduled Bedtime lock
 * enforcement (catalogue row AT01).
 *
 * Drives the real production stack: [LocalRulesServer] -> [com.familyshield.agent.data.RuleRepository.refresh]
 * -> `rulesChanged` -> [com.familyshield.agent.services.AccessibilityMonitorService.syncBedtimeLock]
 * -> [LockActivity] (`MODE_BEDTIME` / `MODE_DISMISS`). Zero production code changes and zero
 * Thread.sleep calls.
 */
@RunWith(AndroidJUnit4::class)
class BedtimeEscapeInstrumentedTest {

    private val instrumentation = InstrumentationRegistry.getInstrumentation()
    private val targetContext = instrumentation.targetContext
    private val app: Application
        get() = targetContext.applicationContext as Application

    private lateinit var device: UiDevice
    private lateinit var server: LocalRulesServer
    private lateinit var entry: WorkerEntryPoint
    private var rulesVersionCounter = 1
    private val touchedTargetPackages = mutableSetOf<String>()

    @Before
    fun setUp() {
        device = EscapeTestSupport.configureUiDevice(instrumentation)
        EscapeTestSupport.ensureAccessibilityMonitorBound(instrumentation, targetContext)
        EscapeTestSupport.clearLockAndDismiss(targetContext)
        // #1374: every row here must hold on a phone whose child has not seen the notice yet.
        com.familyshield.agent.setup.ChildNoticeStore.clear(app)
        BedtimeLockOverrideStore.clear(app)
        touchedTargetPackages.clear()

        server = LocalRulesServer()
        entry = EntryPointAccessors.fromApplication(app, WorkerEntryPoint::class.java)
        runBlocking {
            val saved = entry.agentSettings().savePairing(
                baseUrl = server.baseUrl,
                deviceJwt = "test-jwt-741-at01",
                deviceId = TEST_DEVICE_ID,
                childId = TEST_CHILD_ID,
                hmacSecret = "test-hmac",
            )
            assertTrue("Synthetic test pairing must persist in AgentSettings", saved)
        }
        SetupCompletionStore.markCompleted(app, TEST_DEVICE_ID)
        syncBedtimeWindow(start = "00:00", end = "00:00")
        device.pressHome()
        device.waitForIdle()
    }

    @After
    fun tearDown() {
        runCatching { BedtimeLockOverrideStore.clear(app) }
        runCatching { syncBedtimeWindow(start = "00:00", end = "00:00") }
        runCatching { EscapeTestSupport.clearLockAndDismiss(targetContext) }
        runCatching { runBlocking { entry.ruleRepository().forgetRules() } }
        runCatching { runBlocking { entry.agentSettings().clearPairing() } }
        runCatching { server.close() }
        for (pkg in touchedTargetPackages) {
            runCatching { EscapeTestSupport.runShell(instrumentation, "am force-stop $pkg") }
        }
        device.pressHome()
        device.wait(Until.gone(By.pkg(targetContext.packageName)), 3_000L)
    }

    private fun syncBedtimeWindow(start: String, end: String) {
        rulesVersionCounter += 1
        server.rulesJsonBody =
            """{"id":"rules-741-at01","rulesVersion":$rulesVersionCounter,"childId":"$TEST_CHILD_ID","appRules":[],"screenTime":{"dailyLimitMinutes":0,"weekendLimitMinutes":0,"bedtimeStart":"$start","bedtimeEnd":"$end"}}"""
        val refreshed = runBlocking { entry.ruleRepository().refresh() }
        assertTrue("RuleRepository.refresh() must load bedtime rules from LocalRulesServer", refreshed != null)
    }

    private fun activeWindowBounds(): Pair<String, String> {
        val now = LocalTime.now()
        val fmt = DateTimeFormatter.ofPattern("HH:mm")
        return now.minusHours(2).format(fmt) to now.plusHours(2).format(fmt)
    }

    /**
     * #741 row AT01 (bedtime start + escape): when a synced bedtime window becomes active while a
     * non-essential app is open, AccessibilityMonitorService raises LockActivity (MODE_BEDTIME)
     * immediately and keeps it on top against Home escape attempts.
     *
     * Mutant that breaks this test: omitting syncBedtimeLock() in the rulesChanged listener, or
     * failing to treat BedtimeLockPolicy.MODE_BEDTIME as a locking mode in LockEnforcementPolicy.
     */
    @Test
    fun at01_activeBedtimeWindowCoversOpenAppAndBlocksEscape() {
        val pidBefore = Process.myPid()
        val ownPkg = targetContext.packageName
        val bedtimeTitle = targetContext.getString(R.string.c02_reason_bedtime)
        val target = EscapeTestSupport.findNonEssentialLaunchableApp(targetContext)
        touchedTargetPackages += target.packageName

        // 1. Open a non-essential app while outside bedtime.
        EscapeTestSupport.runShell(instrumentation, "am force-stop ${target.packageName}")
        app.startActivity(target.intent)
        val opened = device.wait(Until.hasObject(By.pkg(target.packageName)), 15_000L)
        assertTrue(
            "App ${target.packageName} must open before bedtime starts (currentPkg=${device.currentPackageName})",
            opened,
        )

        // 2. Sync an active bedtime window -> LockActivity (MODE_BEDTIME) must cover the open app.
        val (start, end) = activeWindowBounds()
        EscapeTestSupport.awaitActivityResumed(app, LockActivity::class.java, timeoutMs = 12_000L) {
            syncBedtimeWindow(start, end)
        }
        assertTrue(
            "BedtimeLockPolicy must evaluate window as active",
            BedtimeLockPolicy.activeWindowId(entry.ruleRepository().cachedRules(), ZonedDateTime.now()) != null,
        )
        val visible = device.wait(Until.hasObject(By.pkg(ownPkg).text(bedtimeTitle)), 12_000L)
        assertTrue(
            "LockActivity must display Bedtime title over ${target.packageName} " +
                "(AT01; currentPkg=${device.currentPackageName}, isShowing=${LockActivity.isShowing})",
            visible,
        )

        // 3. Home and app-switch during bedtime must re-raise LockActivity.
        EscapeTestSupport.awaitActivityResumed(app, LockActivity::class.java, timeoutMs = 8_000L) {
            device.pressHome()
        }
        val visibleAfterHome = device.wait(Until.hasObject(By.pkg(ownPkg).text(bedtimeTitle)), 5_000L)
        assertTrue(
            "Bedtime LockActivity must return after Home (AT01/E01; currentPkg=${device.currentPackageName})",
            visibleAfterHome,
        )
        assertEquals("Agent PID must remain unchanged (E18)", pidBefore, Process.myPid())
    }

    /**
     * #741 row AT01 (positive control — bedtime ending): when bedtime is disabled/ended via rule
     * refresh, syncBedtimeLock dismisses LockActivity (MODE_DISMISS) and restores app access.
     *
     * Mutant that breaks this test: leaving LockActivity stuck on screen after bedtime ends or
     * ignoring MODE_DISMISS in LockActivity.
     */
    @Test
    fun at01_bedtimeEndingDismissesLockAndRestoresApps() {
        val ownPkg = targetContext.packageName
        val bedtimeTitle = targetContext.getString(R.string.c02_reason_bedtime)
        val target = EscapeTestSupport.findNonEssentialLaunchableApp(targetContext)
        touchedTargetPackages += target.packageName

        // 1. Activate bedtime and confirm LockActivity is showing.
        val (start, end) = activeWindowBounds()
        EscapeTestSupport.awaitActivityResumed(app, LockActivity::class.java, timeoutMs = 12_000L) {
            syncBedtimeWindow(start, end)
        }
        val visibleBeforeEnd = device.wait(Until.hasObject(By.pkg(ownPkg).text(bedtimeTitle)), 12_000L)
        assertTrue(
            "Bedtime LockActivity must be visible before ending bedtime " +
                "(AT01; currentPkg=${device.currentPackageName}, isShowing=${LockActivity.isShowing})",
            visibleBeforeEnd,
        )

        // 2. End bedtime via rules refresh -> LockActivity must dismiss cleanly.
        assertFalse("Manual LockState must remain inactive during pure bedtime", LockState.isActive(app))
        EscapeTestSupport.awaitActivityDestroyed(app, LockActivity::class.java, timeoutMs = 10_000L) {
            syncBedtimeWindow(start = "00:00", end = "00:00")
        }
        assertTrue(
            "Bedtime LockActivity must be gone after bedtime ends (AT01)",
            device.wait(Until.gone(By.pkg(ownPkg).text(bedtimeTitle)), 5_000L),
        )

        // 3. Non-essential app must now open and stay usable.
        EscapeTestSupport.runShell(instrumentation, "am force-stop ${target.packageName}")
        app.startActivity(target.intent)
        val reopened = device.wait(Until.hasObject(By.pkg(target.packageName)), 15_000L)
        assertTrue(
            "App ${target.packageName} must open after bedtime ends (AT01; currentPkg=${device.currentPackageName})",
            reopened,
        )
        assertFalse("LockActivity must not return after bedtime ends", LockActivity.isShowing)
    }

    companion object {
        private const val TEST_DEVICE_ID = "test-device-741-at01"
        private const val TEST_CHILD_ID = "test-child-741-at01"
    }
}
