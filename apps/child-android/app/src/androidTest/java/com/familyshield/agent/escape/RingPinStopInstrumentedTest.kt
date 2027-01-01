package com.familyshield.agent.escape

import android.app.Activity
import android.app.Application
import android.content.Intent
import android.net.Uri
import android.os.Bundle
import android.provider.Settings
import android.widget.Button
import android.widget.EditText
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import androidx.test.runner.lifecycle.ActivityLifecycleMonitorRegistry
import androidx.test.runner.lifecycle.Stage
import androidx.test.uiautomator.By
import androidx.test.uiautomator.Direction
import androidx.test.uiautomator.StaleObjectException
import androidx.test.uiautomator.UiDevice
import androidx.test.uiautomator.UiObject2
import androidx.test.uiautomator.UiScrollable
import androidx.test.uiautomator.UiSelector
import androidx.test.uiautomator.Until
import com.familyshield.agent.R
import com.familyshield.agent.commands.RingActivity
import com.familyshield.agent.commands.RingPolicy
import com.familyshield.agent.commands.Ringer
import com.familyshield.agent.di.WorkerEntryPoint
import com.familyshield.agent.security.TamperGuardActivity
import com.familyshield.agent.security.TamperGuardRingActivity
import com.familyshield.agent.security.TamperState
import com.familyshield.agent.setup.PairingActivity
import com.familyshield.agent.setup.SetupCompletionStore
import dagger.hilt.android.EntryPointAccessors
import kotlinx.coroutines.runBlocking
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.regex.Pattern

/**
 * Verifies that entering the parent PIN from [RingActivity]'s Stop button always stops the ring,
 * even when an earlier [TamperGuardActivity] (for example, opened from Parent settings) is already
 * open lower in the app's task, and that Settings behaviour afterwards matches a standalone ring.
 *
 * Mutants:
 * - Reusing [TamperGuardActivity] from [RingActivity] so an older in-task PIN page absorbs Stop
 *   -> [rightPinOnRingStopsAlarmWhenParentSettingsPinPageWasOpen] fails (alarm keeps ringing).
 * - Accepting an invalid PIN or granting Settings grace on a wrong PIN
 *   -> [wrongPinOnRingKeepsAlarmWhenParentSettingsPinPageWasOpen] fails.
 * - Breaking the standalone ring Stop flow
 *   -> [rightPinOnRingStopsAlarmWithoutOlderPinPage] fails.
 * - Changing Settings grace behaviour after stopping a ring (more open or less open than today)
 *   -> [settingsAfterRingPinMatchTodayNoMoreNoLess] fails.
 */
@RunWith(AndroidJUnit4::class)
class RingPinStopInstrumentedTest {

    private val instrumentation = InstrumentationRegistry.getInstrumentation()
    private val targetContext = instrumentation.targetContext
    private val app: Application
        get() = targetContext.applicationContext as Application
    private val pkg get() = targetContext.packageName
    private val ringTitle get() = targetContext.getString(R.string.ring_title)
    private val pinTitle get() = targetContext.getString(R.string.pin_gate_title)
    private val statusPairedTitle get() = targetContext.getString(R.string.status_paired_title)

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

        server = LocalRulesServer()
        entry = EntryPointAccessors.fromApplication(app, WorkerEntryPoint::class.java)
        EscapeTestSupport.clearBlockAndDismiss(instrumentation, targetContext, entry)
        runBlocking {
            val saved = entry.agentSettings().savePairing(
                baseUrl = server.baseUrl,
                deviceJwt = "test-jwt-ring-pin-stop",
                deviceId = TEST_DEVICE_ID,
                childId = TEST_CHILD_ID,
                hmacSecret = "test-hmac",
            )
            assertTrue("Synthetic test pairing must persist in AgentSettings", saved)
        }
        SetupCompletionStore.markCompleted(app, TEST_DEVICE_ID)
        SetupCompletionStore.markFinalPageFinished(app, TEST_DEVICE_ID)
        // #2453: earlier tests (e.g. ProtectionEndInstrumentedTest) clear cachedRules, leaving paired
        // fail-closed active; load allow-all rules from LocalRulesServer so BlockActivity never intercepts.
        assertNotNull(
            "rules load from LocalRulesServer before ring PIN stop row",
            runBlocking { entry.ruleRepository().refresh() },
        )
        EscapeTestSupport.clearBlockAndDismiss(instrumentation, targetContext, entry)
        EscapeTestSupport.runShell(instrumentation, "am force-stop com.android.settings")
        device.pressHome()
        device.waitForIdle()
    }

    @After
    fun tearDown() {
        runCatching { Ringer.stop(targetContext, RingPolicy.StopSource.PARENT_COMMAND) }
        finishAllOwnActivities()
        runCatching { EscapeTestSupport.clearLockAndDismiss(targetContext) }
        runCatching { EscapeTestSupport.clearBlockAndDismiss(instrumentation, targetContext, entry) }
        runCatching { EscapeTestSupport.clearParentCodeAndGrace(targetContext) }
        runCatching { runBlocking { entry.agentSettings().clearPairing() } }
        runCatching { server.close() }
        runCatching { EscapeTestSupport.runShell(instrumentation, "am force-stop com.android.settings") }
        device.pressHome()
        device.wait(Until.gone(By.pkg(pkg)), 5_000L)
        device.waitForIdle()
    }

    private fun finishAllOwnActivities() {
        val stages = listOf(
            Stage.PRE_ON_CREATE,
            Stage.CREATED,
            Stage.STARTED,
            Stage.RESUMED,
            Stage.PAUSED,
            Stage.STOPPED,
        )
        runCatching {
            instrumentation.runOnMainSync {
                val monitor = ActivityLifecycleMonitorRegistry.getInstance()
                val activities = stages
                    .flatMap { stage -> monitor.getActivitiesInStage(stage) }
                    .distinct()
                for (activity in activities) {
                    if (!activity.isFinishing && !activity.isDestroyed) {
                        runCatching { activity.finish() }
                    }
                }
            }
        }
    }

    private fun isInGrace(): Boolean =
        TamperState.graceUntil(targetContext) > System.currentTimeMillis()

    private fun ownAppInfoIntent(): Intent =
        Intent(
            Settings.ACTION_APPLICATION_DETAILS_SETTINGS,
            Uri.fromParts("package", pkg, null),
        ).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TASK)

    private data class ChildHomeSearchResult(
        val target: UiObject2?,
        val scrolledListSummary: String,
    )

    private fun resumedOwnActivities(): String = runCatching {
        var names = emptyList<String>()
        instrumentation.runOnMainSync {
            names = ActivityLifecycleMonitorRegistry.getInstance()
                .getActivitiesInStage(Stage.RESUMED)
                .map { it.javaClass.simpleName }
        }
        if (names.isEmpty()) "none" else names.joinToString(",")
    }.getOrDefault("unavailable")

    /** Visible UI text labels inside OSRA's own package only (never other apps, never numeric PIN strings). */
    private fun visibleOwnTexts(): String = runCatching {
        val texts = device.findObjects(By.pkg(pkg))
            .mapNotNull { obj -> runCatching { obj.text }.getOrNull()?.trim() }
            .filter { it.isNotEmpty() && !it.matches(Regex("^\\d{4,8}$")) }
            .distinct()
            .take(25)
        if (texts.isEmpty()) "none" else texts.joinToString(" | ")
    }.getOrDefault("unavailable")

    private fun describeScrollable(node: UiObject2): String = runCatching {
        val cls = node.className?.substringAfterLast('.') ?: "unknown"
        val res = node.resourceName?.substringAfterLast('/') ?: "-"
        "$cls($res)${node.visibleBounds.toShortString()}"
    }.getOrDefault("stale")

    private fun findOnChildHome(text: String): ChildHomeSearchResult {
        val deadline = android.os.SystemClock.elapsedRealtime() + EscapeTestSupport.DEFAULT_TIMEOUT_MS
        var lastScrollSummary = "none"
        while (android.os.SystemClock.elapsedRealtime() < deadline) {
            EscapeTestSupport.dismissSystemNotRespondingDialog(device)
            device.findObject(By.pkg(pkg).text(text))?.let {
                return ChildHomeSearchResult(it, lastScrollSummary)
            }
            val scrollables = runCatching { device.findObjects(By.pkg(pkg).scrollable(true)) }.getOrDefault(emptyList())
            if (scrollables.isNotEmpty()) {
                val descriptions = scrollables.map(::describeScrollable)
                var upSteps = 0
                var downSteps = 0
                try {
                    val primary = scrollables.first()
                    for (step in 1..4) {
                        val moved = primary.scroll(Direction.UP, 0.9f)
                        upSteps++
                        device.findObject(By.pkg(pkg).text(text))?.let {
                            return ChildHomeSearchResult(it, "count=${scrollables.size} [${descriptions.joinToString("; ")}] up=$upSteps down=$downSteps")
                        }
                        if (!moved) break
                    }
                    for (step in 1..8) {
                        val moved = primary.scroll(Direction.DOWN, 0.85f)
                        downSteps++
                        device.findObject(By.pkg(pkg).text(text))?.let {
                            return ChildHomeSearchResult(it, "count=${scrollables.size} [${descriptions.joinToString("; ")}] up=$upSteps down=$downSteps")
                        }
                        if (!moved) break
                    }
                    lastScrollSummary = "count=${scrollables.size} [${descriptions.joinToString("; ")}] up=$upSteps down=$downSteps"
                } catch (_: StaleObjectException) {
                    lastScrollSummary = "count=${scrollables.size} [${descriptions.joinToString("; ")}] stale-mid-scroll"
                }
                if (device.findObject(By.pkg(pkg).text(text)) == null) {
                    runCatching {
                        UiScrollable(UiSelector().packageName(pkg).scrollable(true))
                            .scrollIntoView(UiSelector().text(text))
                    }
                }
            } else {
                lastScrollSummary = "count=0 (no scrollable in $pkg)"
            }
            device.wait(Until.findObject(By.pkg(pkg).text(text)), 1_000L)?.let {
                return ChildHomeSearchResult(it, lastScrollSummary)
            }
        }
        return ChildHomeSearchResult(device.findObject(By.pkg(pkg).text(text)), lastScrollSummary)
    }

    /** Opens PairingActivity (Child Home) and taps Parent settings so TamperGuardActivity sits open in the app's task. */
    private fun openParentSettingsPinPage(): TamperGuardActivity {
        val parentSettingsText = targetContext.getString(R.string.c01_parent_settings)
        EscapeTestSupport.dismissSystemNotRespondingDialog(device)
        EscapeTestSupport.awaitActivityResumed(app, PairingActivity::class.java, timeoutMs = 12_000L) {
            app.startActivity(
                Intent(app, PairingActivity::class.java)
                    .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TASK),
            )
        }
        device.wait(Until.hasObject(By.pkg(pkg)), EscapeTestSupport.DEFAULT_TIMEOUT_MS)
        val search = findOnChildHome(parentSettingsText)
        assertNotNull(
            "Paired Child Home must show Parent settings (" +
                "currentPkg=${device.currentPackageName}, " +
                "front=${EscapeTestSupport.frontWindowKind(instrumentation)}, " +
                "focus=${EscapeTestSupport.focusSummary(instrumentation)}, " +
                "resumed=${resumedOwnActivities()}, " +
                "scrolled=${search.scrolledListSummary}, " +
                "texts=${visibleOwnTexts()})",
            search.target,
        )
        val guard = EscapeTestSupport.awaitActivityResumed(app, TamperGuardActivity::class.java) {
            try {
                search.target!!.click()
            } catch (_: StaleObjectException) {
                val refreshed = device.wait(Until.findObject(By.pkg(pkg).text(parentSettingsText)), 3_000L)
                assertNotNull("Parent settings button went stale and did not return", refreshed)
                refreshed!!.click()
            }
        }
        assertEquals(
            "Parent settings must open the PIN page with REASON_PARENT_SETTINGS",
            TamperGuardActivity.REASON_PARENT_SETTINGS,
            guard.intent.getStringExtra(TamperGuardActivity.EXTRA_REASON),
        )
        assertTrue(
            "Parent settings PIN page must be visible",
            device.wait(Until.hasObject(By.pkg(pkg).text(pinTitle)), EscapeTestSupport.DEFAULT_TIMEOUT_MS),
        )
        return guard
    }

    /** Starts a ring and clicks Stop on the ring screen, returning the resumed PIN page. */
    private fun startRingAndTapStop(): TamperGuardActivity {
        EscapeTestSupport.awaitActivityResumed(app, RingActivity::class.java) {
            instrumentation.runOnMainSync { Ringer.start(targetContext) }
        }
        assertTrue("Ringer must be ringing after start", Ringer.isRinging)
        assertTrue(
            "Ring screen must be visible",
            device.wait(Until.hasObject(By.pkg(pkg).text(ringTitle)), EscapeTestSupport.DEFAULT_TIMEOUT_MS),
        )
        val stopLabel = Pattern.compile(Pattern.quote(targetContext.getString(R.string.ring_stop)), Pattern.CASE_INSENSITIVE)
        return EscapeTestSupport.awaitActivityResumed(app, TamperGuardActivity::class.java) {
            val stop = device.wait(Until.findObject(By.pkg(pkg).text(stopLabel)), EscapeTestSupport.DEFAULT_TIMEOUT_MS)
            assertNotNull("Stop button must be on the ring screen", stop)
            stop!!.click()
        }
    }

    private fun submitPin(gate: TamperGuardActivity, code: String) {
        val continueText = targetContext.getString(R.string.pin_gate_continue)
        instrumentation.runOnMainSync {
            val input = EscapeTestSupport.findViews(gate.window.decorView, EditText::class.java).single()
            val continueBtn = EscapeTestSupport.findViews(gate.window.decorView, Button::class.java)
                .first { it.text.toString() == continueText }
            input.setText(code)
            assertTrue("Continue must enable once PIN digits are entered", continueBtn.isEnabled)
            continueBtn.performClick()
        }
    }

    private fun awaitSpecificInstanceDestroyed(
        target: Activity,
        timeoutMs: Long = EscapeTestSupport.DEFAULT_TIMEOUT_MS,
        trigger: () -> Unit,
    ) {
        val latch = CountDownLatch(1)
        val callbacks = object : Application.ActivityLifecycleCallbacks {
            override fun onActivityCreated(activity: Activity, savedInstanceState: Bundle?) = Unit
            override fun onActivityStarted(activity: Activity) = Unit
            override fun onActivityResumed(activity: Activity) = Unit
            override fun onActivityPaused(activity: Activity) = Unit
            override fun onActivityStopped(activity: Activity) = Unit
            override fun onActivitySaveInstanceState(activity: Activity, outState: Bundle) = Unit
            override fun onActivityDestroyed(activity: Activity) {
                if (activity === target) latch.countDown()
            }
        }
        app.registerActivityLifecycleCallbacks(callbacks)
        try {
            trigger()
            if (target.isDestroyed) return
            assertTrue(
                "Timed out after ${timeoutMs}ms waiting for ${target.javaClass.simpleName} to be destroyed",
                latch.await(timeoutMs, TimeUnit.MILLISECONDS),
            )
        } finally {
            app.unregisterActivityLifecycleCallbacks(callbacks)
        }
    }

    @Test
    fun rightPinOnRingStopsAlarmWhenParentSettingsPinPageWasOpen() {
        openParentSettingsPinPage()
        val ringGuard = startRingAndTapStop()
        assertTrue("Stop on the ring page must open TamperGuardRingActivity", ringGuard is TamperGuardRingActivity)

        awaitSpecificInstanceDestroyed(ringGuard) {
            submitPin(ringGuard, EscapeTestSupport.validTestCode())
        }

        assertFalse("the ring must be silent after the right PIN on Stop", Ringer.isRinging)
        assertTrue(
            "the ring page must be gone after the right PIN on Stop",
            device.wait(Until.gone(By.pkg(pkg).text(ringTitle)), EscapeTestSupport.DEFAULT_TIMEOUT_MS),
        )
        assertNull(
            "Parent settings must not open from the ring PIN",
            device.findObject(By.pkg(pkg).text(statusPairedTitle)),
        )
    }

    @Test
    fun wrongPinOnRingKeepsAlarmWhenParentSettingsPinPageWasOpen() {
        openParentSettingsPinPage()
        val ringGuard = startRingAndTapStop()
        val wrongText = targetContext.getString(R.string.pin_gate_wrong)
        val backText = targetContext.getString(R.string.pin_gate_back)

        try {
            TamperState.grantGrace(app, 0L)
            submitPin(ringGuard, EscapeTestSupport.wrongTestCode())

            assertTrue(
                "wrong PIN notice must be shown",
                device.wait(Until.hasObject(By.pkg(pkg).text(wrongText)), EscapeTestSupport.DEFAULT_TIMEOUT_MS),
            )
            assertTrue("the ring must keep going after a wrong PIN", Ringer.isRinging)
            assertFalse("a wrong PIN must not open Settings grace", isInGrace())

            instrumentation.runOnMainSync {
                val backBtn = EscapeTestSupport.findViews(ringGuard.window.decorView, Button::class.java)
                    .first { it.text.toString() == backText }
                backBtn.performClick()
            }
            assertTrue(
                "the ring screen must return while the alarm is still ringing",
                device.wait(Until.hasObject(By.pkg(pkg).text(ringTitle)), EscapeTestSupport.DEFAULT_TIMEOUT_MS),
            )
            assertTrue("the ring must still be active after going back", Ringer.isRinging)
        } finally {
            ringGuard.attemptStore.clear()
        }
    }

    @Test
    fun rightPinOnRingStopsAlarmWithoutOlderPinPage() {
        val ringGuard = startRingAndTapStop()

        awaitSpecificInstanceDestroyed(ringGuard) {
            submitPin(ringGuard, EscapeTestSupport.validTestCode())
        }

        assertFalse("the ring must be silent after the right PIN on Stop", Ringer.isRinging)
        assertTrue(
            "the ring page must be gone after the right PIN on Stop",
            device.wait(Until.gone(By.pkg(pkg).text(ringTitle)), EscapeTestSupport.DEFAULT_TIMEOUT_MS),
        )
    }

    @Test
    fun settingsAfterRingPinMatchTodayNoMoreNoLess() {
        // 1. Standalone ring: record Settings behaviour after the right PIN today.
        TamperState.grantGrace(app, 0L)
        assertFalse("Grace must be inactive before standalone ring", isInGrace())

        val standaloneGuard = startRingAndTapStop()
        awaitSpecificInstanceDestroyed(standaloneGuard) {
            submitPin(standaloneGuard, EscapeTestSupport.validTestCode())
        }
        assertFalse("Standalone ring must be silent after right PIN", Ringer.isRinging)
        val standaloneGrace = isInGrace()
        assertTrue("Standalone ring PIN opens Settings grace as today", standaloneGrace)

        app.startActivity(ownAppInfoIntent())
        assertTrue(
            "Settings App Info must open after standalone ring PIN",
            device.wait(Until.hasObject(By.pkg("com.android.settings")), EscapeTestSupport.DEFAULT_TIMEOUT_MS),
        )
        assertNull(
            "No second PIN gate over Settings App Info during standalone ring grace",
            device.findObject(By.pkg(pkg).text(pinTitle)),
        )

        // Reset Settings, own activities, and grace before the stacked-PIN-page case.
        EscapeTestSupport.runShell(instrumentation, "am force-stop com.android.settings")
        finishAllOwnActivities()
        device.pressHome()
        device.wait(Until.gone(By.pkg("com.android.settings")), 5_000L)
        device.wait(Until.hasObject(By.pkg(device.launcherPackageName).depth(0)), 5_000L)
        device.waitForIdle()
        TamperState.grantGrace(app, 0L)
        assertFalse("Grace must be cleared before second case", isInGrace())

        // 2. Ring over an older Parent-settings PIN page: Settings must behave identically, no more open and no less.
        openParentSettingsPinPage()
        val stackedGuard = startRingAndTapStop()
        awaitSpecificInstanceDestroyed(stackedGuard) {
            submitPin(stackedGuard, EscapeTestSupport.validTestCode())
        }
        assertFalse("Stacked ring must be silent after right PIN", Ringer.isRinging)
        assertEquals(
            "Settings grace after stopping a ring over an older PIN page must match a standalone ring",
            standaloneGrace,
            isInGrace(),
        )
        assertNull(
            "Parent settings must not open from the ring PIN",
            device.findObject(By.pkg(pkg).text(statusPairedTitle)),
        )

        app.startActivity(ownAppInfoIntent())
        assertTrue(
            "Settings App Info must open after ring PIN over an older PIN page, matching standalone ring",
            device.wait(Until.hasObject(By.pkg("com.android.settings")), EscapeTestSupport.DEFAULT_TIMEOUT_MS),
        )
        assertNull(
            "No second PIN gate over Settings App Info during ring grace, matching standalone ring",
            device.findObject(By.pkg(pkg).text(pinTitle)),
        )
    }

    companion object {
        private const val TEST_DEVICE_ID = "test-device-ring-pin-stop"
        private const val TEST_CHILD_ID = "test-child-ring-pin-stop"
    }
}
