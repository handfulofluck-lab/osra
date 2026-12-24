package com.familyshield.agent.escape

import android.accessibilityservice.AccessibilityService
import android.app.Activity
import android.app.Application
import android.app.UiAutomation
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.os.SystemClock
import android.provider.Settings
import android.util.Log
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import androidx.test.uiautomator.By
import androidx.test.uiautomator.UiDevice
import androidx.test.uiautomator.UiScrollable
import androidx.test.uiautomator.UiSelector
import androidx.test.uiautomator.Until
import com.familyshield.agent.R
import com.familyshield.agent.commands.LockActivity
import com.familyshield.agent.commands.RingActivity
import com.familyshield.agent.commands.RingPolicy
import com.familyshield.agent.commands.Ringer
import com.familyshield.agent.di.WorkerEntryPoint
import com.familyshield.agent.enforcement.BlockActivity
import com.familyshield.agent.enforcement.LockState
import com.familyshield.agent.security.TamperGuardActivity
import com.familyshield.agent.security.TamperGuardTaskActivity
import com.familyshield.agent.security.TamperState
import com.familyshield.agent.setup.PairingActivity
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

/**
 * Verification harness for PR #2134 Claims 1-3 on Android 16 (API 36).
 * Lives ONLY on temporary verification branch `verify/2134-api36`; app `src/main` is untouched.
 */
@RunWith(AndroidJUnit4::class)
class Android16Api36VerificationTest {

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
        EscapeTestSupport.runShell(instrumentation, "wm dismiss-keyguard")
        EscapeTestSupport.runShell(instrumentation, "input keyevent KEYCODE_WAKEUP")
        EscapeTestSupport.ensureAccessibilityMonitorBound(instrumentation, targetContext)
        EscapeTestSupport.clearLockAndDismiss(targetContext)
        Ringer.stop(targetContext, RingPolicy.StopSource.PARENT_COMMAND)
        EscapeTestSupport.seedParentCode(targetContext)

        server = LocalRulesServer()
        entry = EntryPointAccessors.fromApplication(app, WorkerEntryPoint::class.java)
        runBlocking {
            val saved = entry.agentSettings().savePairing(
                baseUrl = server.baseUrl,
                deviceJwt = "test-jwt-2134-api36",
                deviceId = TEST_DEVICE_ID,
                childId = TEST_CHILD_ID,
            )
            assertTrue("Synthetic test pairing must persist", saved)
        }
        SetupCompletionStore.markCompleted(app, TEST_DEVICE_ID)
        EscapeTestSupport.runShell(instrumentation, "am force-stop com.android.settings")
        device.pressHome()
        device.waitForIdle()
    }

    @After
    fun tearDown() {
        runCatching { EscapeTestSupport.runShell(instrumentation, "wm size reset") }
        runCatching { EscapeTestSupport.runShell(instrumentation, "wm density reset") }
        runCatching { Ringer.stop(targetContext, RingPolicy.StopSource.PARENT_COMMAND) }
        runCatching { EscapeTestSupport.clearLockAndDismiss(targetContext) }
        runCatching {
            app.startActivity(
                Intent(app, SosActivity::class.java)
                    .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                    .putExtra(SosActivity.EXTRA_DISMISS, true),
            )
        }
        runCatching { EscapeTestSupport.clearParentCodeAndGrace(targetContext) }
        runCatching { runBlocking { entry.agentSettings().clearPairing() } }
        runCatching { server.close() }
        runCatching { EscapeTestSupport.runShell(instrumentation, "am force-stop com.android.settings") }
        device.pressHome()
        device.waitForIdle()
    }

    @Test
    fun claim0_environmentIsAndroid16TargetingApi36() {
        val sdk = Build.VERSION.SDK_INT
        val targetSdk = targetContext.applicationInfo.targetSdkVersion
        val release = Build.VERSION.RELEASE
        Log.i(TAG, "CLAIM0 sdk=$sdk release=$release targetSdk=$targetSdk")
        assertEquals("Emulator must run Android 16 (API 36)", 36, sdk)
        assertEquals("App must target API 36", 36, targetSdk)
    }

    @Test
    fun claim1a_backOnPinGateFromSettingsGuardLandsHome() {
        val ownPkg = targetContext.packageName
        val pinTitle = targetContext.getString(R.string.pin_gate_title)
        val launcherPkg = device.launcherPackageName
        assertNotNull("Launcher package must resolve", launcherPkg)

        val appInfo = Intent(
            Settings.ACTION_APPLICATION_DETAILS_SETTINGS,
            Uri.fromParts("package", ownPkg, null),
        ).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TASK)

        EscapeTestSupport.awaitActivityResumed(app, TamperGuardActivity::class.java, timeoutMs = 12_000L) {
            app.startActivity(appInfo)
        }
        assertTrue(
            "PIN gate must be visible over Settings",
            device.wait(Until.hasObject(By.pkg(ownPkg).text(pinTitle)), 5_000L),
        )

        EscapeTestSupport.awaitActivityDestroyed(app, TamperGuardActivity::class.java, timeoutMs = 10_000L) {
            device.pressBack()
        }
        val landedHome = device.wait(Until.hasObject(By.pkg(launcherPkg)), 5_000L)
        val afterPkg = device.currentPackageName
        val focus = EscapeTestSupport.focusSummary(instrumentation)
        Log.i(TAG, "CLAIM1A_SETTINGS_GUARD landedHome=$landedHome afterPkg=$afterPkg launcher=$launcherPkg focus=$focus")
        assertTrue("Back on settings PIN gate must land on Home (afterPkg=$afterPkg launcher=$launcherPkg focus=$focus)", landedHome)
        assertFalse("Back on settings PIN gate must NOT reveal Settings ($focus)", afterPkg == "com.android.settings")
        assertTrue("Grace must remain inactive after Back", TamperState.graceUntil(targetContext) <= System.currentTimeMillis())
    }

    @Test
    fun claim1b_backOnPinGateFromInsideAppLandsHome() {
        val ownPkg = targetContext.packageName
        val parentSettingsText = targetContext.getString(R.string.c01_parent_settings)
        val pinTitle = targetContext.getString(R.string.pin_gate_title)
        val launcherPkg = device.launcherPackageName
        assertNotNull("Launcher package must resolve", launcherPkg)

        EscapeTestSupport.awaitActivityResumed(app, PairingActivity::class.java, timeoutMs = 12_000L) {
            app.startActivity(
                Intent(app, PairingActivity::class.java)
                    .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TASK),
            )
        }
        if (device.wait(Until.findObject(By.text(parentSettingsText)), 3_000L) == null) {
            runCatching { UiScrollable(UiSelector().scrollable(true)).scrollIntoView(UiSelector().text(parentSettingsText)) }
        }
        val parentSettingsBtn = device.wait(Until.findObject(By.pkg(ownPkg).text(parentSettingsText)), 10_000L)
        assertNotNull("Paired Child Home must show Parent Settings", parentSettingsBtn)

        val guard = EscapeTestSupport.awaitActivityResumed(app, TamperGuardActivity::class.java, timeoutMs = 10_000L) {
            parentSettingsBtn.click()
        }
        assertEquals(TamperGuardActivity.REASON_PARENT_SETTINGS, guard.intent.getStringExtra(TamperGuardActivity.EXTRA_REASON))
        assertTrue(
            "In-app PIN gate must be visible",
            device.wait(Until.hasObject(By.pkg(ownPkg).text(pinTitle)), 5_000L),
        )

        EscapeTestSupport.awaitActivityDestroyed(app, TamperGuardActivity::class.java, timeoutMs = 10_000L) {
            device.pressBack()
        }
        val landedHome = device.wait(Until.hasObject(By.pkg(launcherPkg)), 5_000L)
        val afterPkg = device.currentPackageName
        val focus = EscapeTestSupport.focusSummary(instrumentation)
        Log.i(TAG, "CLAIM1B_INAPP_GUARD landedHome=$landedHome afterPkg=$afterPkg launcher=$launcherPkg focus=$focus")
        assertTrue("Back on in-app PIN gate must land on Home (afterPkg=$afterPkg launcher=$launcherPkg focus=$focus)", landedHome)
        assertFalse("Back on in-app PIN gate must NOT stay in app ($focus)", afterPkg == ownPkg)
        assertTrue("Grace must remain inactive after Back", TamperState.graceUntil(targetContext) <= System.currentTimeMillis())
    }

    @Test
    fun claim2_backOnRingScreenDoesNothing() {
        val ownPkg = targetContext.packageName
        val ringTitle = targetContext.getString(R.string.ring_title)

        val ring = EscapeTestSupport.awaitActivityResumed(app, RingActivity::class.java, timeoutMs = 10_000L) {
            instrumentation.runOnMainSync { Ringer.start(targetContext) }
        }
        assertTrue(
            "RingActivity must be visible",
            device.wait(Until.hasObject(By.pkg(ownPkg).text(ringTitle)), 5_000L),
        )

        device.pressBack()
        SystemClock.sleep(1_200L)
        EscapeTestSupport.runShell(instrumentation, "input keyevent 4")
        SystemClock.sleep(1_200L)

        var stillAlive = false
        instrumentation.runOnMainSync {
            stillAlive = !ring.isFinishing && !ring.isDestroyed
        }
        val stillVisible = device.hasObject(By.pkg(ownPkg).text(ringTitle))
        val focus = EscapeTestSupport.focusSummary(instrumentation)
        Log.i(TAG, "CLAIM2_RING stillAlive=$stillAlive stillVisible=$stillVisible focus=$focus")
        assertTrue("RingActivity must not finish on Android 16 Back ($focus)", stillAlive)
        assertTrue("RingActivity title must remain visible after Back ($focus)", stillVisible)
        assertTrue("Window focus must remain on RingActivity ($focus)", focus.contains("RingActivity"))
    }

    @Test
    fun claim3_tablet600dpNoGateBlockLockRingOrSosEntersSplitScreen() {
        // Resize API 36 emulator to tablet width (800dp x 1280dp, sw=800dp >= 600dp).
        EscapeTestSupport.runShell(instrumentation, "wm size 1600x2560")
        EscapeTestSupport.runShell(instrumentation, "wm density 320")
        SystemClock.sleep(1_000L)

        // Positive control: PairingActivity has NO resizeableActivity=false, so on Android 16 sw800dp
        // its Task MUST report resizable (proving our Task parser catches resizable tasks on API 36).
        verifyScreenResizability(
            cls = PairingActivity::class.java,
            expectNonResizable = false,
        ) {
            app.startActivity(
                Intent(app, PairingActivity::class.java)
                    .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TASK),
            )
        }

        val checks = listOf(
            "TamperGuardActivity" to {
                verifyScreenResizability(TamperGuardActivity::class.java, expectNonResizable = true) {
                    app.startActivity(
                        Intent(app, TamperGuardActivity::class.java)
                            .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_LAUNCH_ADJACENT)
                            .putExtra(TamperGuardActivity.EXTRA_REASON, TamperGuardActivity.REASON_PARENT_SETTINGS),
                    )
                }
            },
            "TamperGuardTaskActivity" to {
                verifyScreenResizability(TamperGuardTaskActivity::class.java, expectNonResizable = true) {
                    app.startActivity(
                        Intent(app, TamperGuardTaskActivity::class.java)
                            .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_LAUNCH_ADJACENT)
                            .putExtra(TamperGuardActivity.EXTRA_REASON, TamperGuardActivity.REASON_SETTINGS),
                    )
                }
            },
            "BlockActivity" to {
                val blockedPkg = "com.example.blocked"
                server.rulesJsonBody =
                    """{"id":"rules-2134","rulesVersion":10,"childId":"$TEST_CHILD_ID",""" +
                    """"screenTime":{"bedtimeStart":"00:00","bedtimeEnd":"00:00"},""" +
                    """"appRules":[{"packageId":"$blockedPkg","appName":"Blocked App","action":"block","dailyLimitMinutes":0}]}"""
                val refreshed = runBlocking { entry.ruleRepository().refresh() }
                assertNotNull("RuleRepository must refresh blocked rule", refreshed)
                try {
                    verifyScreenResizability(BlockActivity::class.java, expectNonResizable = true) {
                        app.startActivity(
                            Intent(app, BlockActivity::class.java)
                                .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_LAUNCH_ADJACENT)
                                .putExtra(BlockActivity.EXTRA_PACKAGE, blockedPkg)
                                .putExtra(BlockActivity.EXTRA_REASON, "blocked_app"),
                        )
                    }
                } finally {
                    runCatching { runBlocking { entry.ruleRepository().forgetRules() } }
                }
            },
            "LockActivity" to {
                LockState.set(app, LockActivity.MODE_LOCKED)
                try {
                    verifyScreenResizability(LockActivity::class.java, expectNonResizable = true) {
                        app.startActivity(
                            Intent(app, LockActivity::class.java)
                                .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_LAUNCH_ADJACENT)
                                .putExtra(LockActivity.EXTRA_MODE, LockActivity.MODE_LOCKED),
                        )
                    }
                } finally {
                    EscapeTestSupport.clearLockAndDismiss(targetContext)
                }
            },
            "RingActivity" to {
                try {
                    verifyScreenResizability(RingActivity::class.java, expectNonResizable = true) {
                        instrumentation.runOnMainSync { Ringer.start(targetContext) }
                    }
                } finally {
                    Ringer.stop(targetContext, RingPolicy.StopSource.PARENT_COMMAND)
                }
            },
            "SosActivity" to {
                try {
                    verifyScreenResizability(SosActivity::class.java, expectNonResizable = true) {
                        app.startActivity(
                            Intent(app, SosActivity::class.java)
                                .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_LAUNCH_ADJACENT),
                        )
                    }
                } finally {
                    app.startActivity(
                        Intent(app, SosActivity::class.java)
                            .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                            .putExtra(SosActivity.EXTRA_DISMISS, true),
                    )
                }
            },
        )

        for ((name, runCheck) in checks) {
            // Open a resizable host app (Settings) before attempting adjacent/multi-window launch.
            app.startActivity(
                Intent(Settings.ACTION_SETTINGS)
                    .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK),
            )
            SystemClock.sleep(500L)
            runCheck()
            Log.i(TAG, "CLAIM3_SCREEN_PASS screen=$name")
        }
    }

    private fun <T : Activity> verifyScreenResizability(
        cls: Class<T>,
        expectNonResizable: Boolean,
        launch: () -> Unit,
    ) {
        val activity = EscapeTestSupport.awaitActivityResumed(app, cls, timeoutMs = 12_000L, trigger = launch)
        var swDp = 0
        var taskId = -1
        var inMultiWindow = true
        var inPip = true
        var curBounds = ""
        var maxBounds = ""
        var boundsMatch = false
        instrumentation.runOnMainSync {
            swDp = activity.resources.configuration.smallestScreenWidthDp
            taskId = activity.taskId
            inMultiWindow = activity.isInMultiWindowMode
            inPip = activity.isInPictureInPictureMode
            val cur = activity.windowManager.currentWindowMetrics.bounds
            val max = activity.windowManager.maximumWindowMetrics.bounds
            curBounds = cur.toShortString()
            maxBounds = max.toShortString()
            boundsMatch = (cur == max)
        }
        // Also actively request split-screen on this sw800dp Android 16 tablet to verify runtime behavior.
        val uiAuto = instrumentation.getUiAutomation(UiAutomation.FLAG_DONT_SUPPRESS_ACCESSIBILITY_SERVICES)
        val toggleAccepted = uiAuto.performGlobalAction(AccessibilityService.GLOBAL_ACTION_TOGGLE_SPLIT_SCREEN)
        SystemClock.sleep(800L)

        var inMultiWindowAfterToggle = true
        var curBoundsAfterToggle = ""
        var boundsMatchAfterToggle = false
        instrumentation.runOnMainSync {
            if (!activity.isFinishing && !activity.isDestroyed) {
                inMultiWindowAfterToggle = activity.isInMultiWindowMode
                val cur = activity.windowManager.currentWindowMetrics.bounds
                val max = activity.windowManager.maximumWindowMetrics.bounds
                curBoundsAfterToggle = cur.toShortString()
                boundsMatchAfterToggle = (cur == max)
            }
        }

        // Read the FULL Task block from `dumpsys activity activities` (up to next Task) AND `dumpsys activity recents`.
        val actDump = EscapeTestSupport.runShell(instrumentation, "dumpsys activity activities")
        val recentsDump = EscapeTestSupport.runShell(instrumentation, "dumpsys activity recents")
        val lines = actDump.lines()
        val taskIdx = lines.indexOfFirst { it.contains("Task{") && it.contains("#$taskId ") }
        val taskLines = if (taskIdx >= 0) {
            val rest = lines.subList(taskIdx + 1, lines.size)
            val nextTaskOffset = rest.indexOfFirst { it.trimStart().startsWith("* Task{") }
            val endIdx = if (nextTaskOffset >= 0) taskIdx + 1 + nextTaskOffset else minOf(lines.size, taskIdx + 120)
            lines.subList(taskIdx, minOf(endIdx, taskIdx + 120))
        } else {
            emptyList()
        }
        val recentsLines = recentsDump.lines().let { rLines ->
            val rIdx = rLines.indexOfFirst { it.contains("Task{") && it.contains("#$taskId ") }
            if (rIdx >= 0) {
                val rRest = rLines.subList(rIdx + 1, rLines.size)
                val nextRec = rRest.indexOfFirst { it.trimStart().startsWith("* Recent #") }
                val rEnd = if (nextRec >= 0) rIdx + 1 + nextRec else minOf(rLines.size, rIdx + 12)
                rLines.subList(rIdx, minOf(rEnd, rIdx + 12))
            } else {
                emptyList()
            }
        }
        val combinedLines = taskLines + recentsLines
        val taskSummary = combinedLines.filter {
            it.contains("Task{") ||
                it.contains("resize", ignoreCase = true) ||
                it.contains("multiWindow", ignoreCase = true) ||
                it.contains("mResizeMode", ignoreCase = true) ||
                it.contains("mSupportsMultiWindow", ignoreCase = true) ||
                it.contains("appCompat", ignoreCase = true) ||
                it.contains("compat", ignoreCase = true) ||
                it.contains(cls.simpleName)
        }.distinct().take(12)
        val combinedText = combinedLines.joinToString("\n")
        val taskHeaderLine = taskLines.firstOrNull().orEmpty()
        val reportsUnresizable = taskHeaderLine.contains(" nonResizable") ||
            combinedText.contains("resizeMode=RESIZE_MODE_UNRESIZEABLE")
        val reportsResizable = combinedText.contains("resizeMode=RESIZE_MODE_RESIZEABLE") ||
            combinedText.contains("isResizeable=true")

        Log.i(
            TAG,
            "CLAIM3 screen=${cls.simpleName} taskId=$taskId expectNonResizable=$expectNonResizable " +
                "swDp=$swDp inMultiWindow=$inMultiWindow afterToggle=$inMultiWindowAfterToggle toggleRet=$toggleAccepted " +
                "inPip=$inPip cur=$curBounds afterToggleBounds=$curBoundsAfterToggle max=$maxBounds " +
                "boundsMatch=$boundsMatch boundsMatchAfterToggle=$boundsMatchAfterToggle " +
                "reportsUnresizable=$reportsUnresizable reportsResizable=$reportsResizable " +
                "task=${taskSummary.joinToString(" | ").take(700)}",
        )
        assertTrue("${cls.simpleName} must run on tablet >=600dp display (got swDp=$swDp)", swDp >= 600)
        assertTrue("Task #$taskId for ${cls.simpleName} must appear in dumpsys activity activities", taskIdx >= 0)
        if (expectNonResizable) {
            assertFalse("${cls.simpleName} must NOT enter multi-window / split-screen on Android 16 tablet", inMultiWindow)
            assertFalse("${cls.simpleName} must NOT enter multi-window after TOGGLE_SPLIT_SCREEN on Android 16 tablet", inMultiWindowAfterToggle)
            assertFalse("${cls.simpleName} must NOT enter PiP on Android 16 tablet", inPip)
            assertTrue("${cls.simpleName} bounds ($curBounds) must match full display ($maxBounds)", boundsMatch)
            assertTrue("${cls.simpleName} bounds after TOGGLE_SPLIT_SCREEN ($curBoundsAfterToggle) must match full display ($maxBounds)", boundsMatchAfterToggle)
            assertFalse(
                "${cls.simpleName} Task #$taskId must NOT report resizable on Android 16 sw800dp: ${taskSummary.joinToString(" | ")}",
                reportsResizable,
            )
            assertTrue(
                "${cls.simpleName} Task #$taskId must report non-resizable on Android 16 sw800dp: ${taskSummary.joinToString(" | ")}",
                reportsUnresizable,
            )
        } else {
            assertTrue(
                "Control ${cls.simpleName} Task #$taskId must report resizable or enter split-screen on Android 16 sw800dp: ${taskSummary.joinToString(" | ")}",
                reportsResizable || inMultiWindowAfterToggle,
            )
        }
        runCatching {
            instrumentation.runOnMainSync {
                if (!activity.isFinishing && !activity.isDestroyed) activity.finish()
            }
        }
        SystemClock.sleep(400L)
    }

    companion object {
        private const val TAG = "OSRA_API36_PROOF"
        private const val TEST_DEVICE_ID = "00000000-0000-0000-0000-000000002134"
        private const val TEST_CHILD_ID = "00000000-0000-0000-0000-000000002135"
    }
}
