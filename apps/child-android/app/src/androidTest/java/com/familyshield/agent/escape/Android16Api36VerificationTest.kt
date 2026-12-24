package com.familyshield.agent.escape

import android.app.Activity
import android.app.Application
import android.content.Intent
import android.os.Build
import android.os.Bundle
import android.os.SystemClock
import android.provider.Settings
import android.util.Log
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import androidx.test.uiautomator.By
import androidx.test.uiautomator.UiDevice
import androidx.test.uiautomator.Until
import com.familyshield.agent.commands.LockActivity
import com.familyshield.agent.commands.RingActivity
import com.familyshield.agent.commands.RingPolicy
import com.familyshield.agent.commands.Ringer
import com.familyshield.agent.di.WorkerEntryPoint
import com.familyshield.agent.enforcement.BlockActivity
import com.familyshield.agent.enforcement.LockState
import com.familyshield.agent.security.TamperGuardActivity
import com.familyshield.agent.security.TamperGuardTaskActivity
import com.familyshield.agent.setup.PairingActivity
import com.familyshield.agent.setup.SetupCompletionStore
import com.familyshield.agent.sos.SosActivity
import dagger.hilt.android.EntryPointAccessors
import kotlinx.coroutines.runBlocking
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import java.util.concurrent.atomic.AtomicReference
import java.util.regex.Pattern

/**
 * Android 16 (API 36) tablet multi-window measurement harness with PairingActivity set to
 * resizeableActivity="false":
 * - Probe A: default API 36 sw800dp split attempt + all 6 protected screens
 * - Probe B: force_resizable_activities=1 split attempt + all 6 protected screens
 * - Probe C: enable_freeform_support=1 floating window launch (both default and forced-resizable)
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
        EscapeTestSupport.runShell(instrumentation, "settings put secure enabled_accessibility_services ''")
        EscapeTestSupport.runShell(instrumentation, "settings put global force_resizable_activities 0")
        EscapeTestSupport.runShell(instrumentation, "settings put global enable_freeform_support 0")
        EscapeTestSupport.runShell(instrumentation, "wm size 1600x2560")
        EscapeTestSupport.runShell(instrumentation, "wm density 320")
        EscapeTestSupport.runShell(instrumentation, "am force-stop com.android.settings")
        device.pressHome()
        SystemClock.sleep(800L)
    }

    @After
    fun tearDown() {
        runCatching { EscapeTestSupport.runShell(instrumentation, "settings put global force_resizable_activities 0") }
        runCatching { EscapeTestSupport.runShell(instrumentation, "settings put global enable_freeform_support 0") }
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
        runCatching { runBlocking { entry.ruleRepository().forgetRules() } }
        runCatching { runBlocking { entry.agentSettings().clearPairing() } }
        runCatching { server.close() }
        runCatching { EscapeTestSupport.runShell(instrumentation, "am force-stop com.android.settings") }
        device.pressHome()
    }

    @Test
    fun probeA_defaultApi36_pairingNonResizable_andSixScreens() {
        Log.i(TAG, "ENV sdk=${Build.VERSION.SDK_INT} release=${Build.VERSION.RELEASE} targetSdk=${targetContext.applicationInfo.targetSdkVersion}")
        assertEquals(36, Build.VERSION.SDK_INT)
        assertEquals(36, targetContext.applicationInfo.targetSdkVersion)

        val splitResult = attemptOverviewSplit(tag = "PROBE_A_DEFAULT")
        Log.i(TAG, "PROBE_A_SPLIT_RESULT $splitResult")
        measureAllSixScreens(probeTag = "PROBE_A_DEFAULT", forceResizable = false)
    }

    @Test
    fun probeB_forcedResizable_splitScreenBehavior() {
        EscapeTestSupport.runShell(instrumentation, "settings put global force_resizable_activities 1")
        SystemClock.sleep(600L)
        val propVal = EscapeTestSupport.runShell(instrumentation, "settings get global force_resizable_activities").trim()
        Log.i(TAG, "PROBE_B_SETTING force_resizable_activities=$propVal")

        val splitResult = attemptOverviewSplit(tag = "PROBE_B_FORCED")
        Log.i(TAG, "PROBE_B_SPLIT_RESULT $splitResult")
        measureAllSixScreens(probeTag = "PROBE_B_FORCED", forceResizable = true)
    }

    @Test
    fun probeC_floatingFreeformWindow_defaultAndForced() {
        EscapeTestSupport.runShell(instrumentation, "settings put global enable_freeform_support 1")
        SystemClock.sleep(600L)

        for (forced in listOf(0, 1)) {
            EscapeTestSupport.runShell(instrumentation, "settings put global force_resizable_activities $forced")
            SystemClock.sleep(400L)
            val label = if (forced == 0) "PROBE_C_FREEFORM_DEFAULT" else "PROBE_C_FREEFORM_FORCED"

            // Open Settings underneath so we can tell if another app stays visible behind/beside freeform
            EscapeTestSupport.runShell(instrumentation, "am force-stop com.android.settings")
            app.startActivity(
                Intent(Settings.ACTION_SETTINGS)
                    .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TASK),
            )
            device.wait(Until.hasObject(By.pkg("com.android.settings")), 6_000L)
            SystemClock.sleep(500L)

            // Try launching PairingActivity in WINDOWING_MODE_FREEFORM (5) via am start --windowingMode 5
            val pkg = targetContext.packageName
            val outPairing = EscapeTestSupport.runShell(
                instrumentation,
                "am start -W --windowingMode 5 -n $pkg/com.familyshield.agent.setup.PairingActivity",
            ).replace("\n", " | ")
            SystemClock.sleep(1_200L)
            logWindowState(label, "PairingActivity", outPairing)

            // Try launching TamperGuardActivity in WINDOWING_MODE_FREEFORM (5) directly
            val outGuard = EscapeTestSupport.runShell(
                instrumentation,
                "am start -W --windowingMode 5 -n $pkg/com.familyshield.agent.security.TamperGuardActivity --es extra_reason parent_settings",
            ).replace("\n", " | ")
            SystemClock.sleep(1_000L)
            logWindowState(label, "TamperGuardActivity", outGuard)

            // Try launching RingActivity via Ringer while PairingActivity may be in freeform
            instrumentation.runOnMainSync { Ringer.start(targetContext) }
            SystemClock.sleep(1_000L)
            logWindowState(label, "RingActivity_via_Ringer", "Ringer.start()")
            Ringer.stop(targetContext, RingPolicy.StopSource.PARENT_COMMAND)
            SystemClock.sleep(500L)

            // Try launching LockActivity in WINDOWING_MODE_FREEFORM (5)
            LockState.set(app, LockActivity.MODE_LOCKED)
            val outLock = EscapeTestSupport.runShell(
                instrumentation,
                "am start -W --windowingMode 5 -n $pkg/com.familyshield.agent.commands.LockActivity --es mode locked",
            ).replace("\n", " | ")
            SystemClock.sleep(1_000L)
            logWindowState(label, "LockActivity", outLock)
            EscapeTestSupport.clearLockAndDismiss(targetContext)
            SystemClock.sleep(400L)

            // Also check if Overview shows a freeform/desktop option on PairingActivity
            device.pressHome()
            SystemClock.sleep(400L)
        }
    }

    private fun logWindowState(probeTag: String, screen: String, amOut: String) {
        val actDump = EscapeTestSupport.runShell(instrumentation, "dumpsys activity activities")
        val lines = actDump.lines()
        val ownTasks = lines.filter { it.contains("com.osratech.child") && it.contains("* Task{") }
            .take(4)
            .joinToString(" || ")
        val freeformTasks = lines.filter { it.contains("mode=freeform") || it.contains("mode=multi-window") }
            .take(4)
            .joinToString(" || ")
        val settingsVisible = lines.any { it.contains("com.android.settings") && it.contains("visible=true") }
        val focus = EscapeTestSupport.focusSummary(instrumentation)
        val winDump = EscapeTestSupport.runShell(instrumentation, "dumpsys window windows")
        val frameLines = winDump.lines()
            .filter {
                it.contains("Window{") && it.contains("com.osratech.child") ||
                    it.contains("Frames: containing=")
            }
            .take(8)
            .joinToString(" || ")
        Log.i(
            TAG,
            "$probeTag screen=$screen settingsVisible=$settingsVisible focus=$focus " +
                "ownTasks=$ownTasks specialTasks=$freeformTasks amOut=$amOut",
        )
    }

    private fun measureAllSixScreens(probeTag: String, forceResizable: Boolean) {
        val checks = listOf<Pair<String, () -> Unit>>(
            "TamperGuardActivity" to {
                measureScreen(probeTag, TamperGuardActivity::class.java) {
                    app.startActivity(
                        Intent(app, TamperGuardActivity::class.java)
                            .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_LAUNCH_ADJACENT)
                            .putExtra(TamperGuardActivity.EXTRA_REASON, TamperGuardActivity.REASON_PARENT_SETTINGS),
                    )
                }
            },
            "TamperGuardTaskActivity" to {
                measureScreen(probeTag, TamperGuardTaskActivity::class.java) {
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
                    """{"id":"rules-246","rulesVersion":11,"childId":"$TEST_CHILD_ID",""" +
                    """"screenTime":{"bedtimeStart":"00:00","bedtimeEnd":"00:00"},""" +
                    """"appRules":[{"packageId":"$blockedPkg","appName":"Blocked App","action":"block","dailyLimitMinutes":0}]}"""
                runBlocking { entry.ruleRepository().refresh() }
                try {
                    measureScreen(probeTag, BlockActivity::class.java) {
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
                    measureScreen(probeTag, LockActivity::class.java) {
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
                    measureScreen(probeTag, RingActivity::class.java) {
                        instrumentation.runOnMainSync { Ringer.start(targetContext) }
                    }
                } finally {
                    Ringer.stop(targetContext, RingPolicy.StopSource.PARENT_COMMAND)
                }
            },
            "SosActivity" to {
                try {
                    measureScreen(probeTag, SosActivity::class.java) {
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
            if (forceResizable) {
                attemptOverviewSplit(tag = "${probeTag}_BEFORE_$name")
            } else {
                // Ensure PairingActivity + Settings are in recents and PairingActivity is on top
                EscapeTestSupport.runShell(instrumentation, "am force-stop com.android.settings")
                app.startActivity(
                    Intent(Settings.ACTION_SETTINGS)
                        .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TASK),
                )
                device.wait(Until.hasObject(By.pkg("com.android.settings")), 6_000L)
                SystemClock.sleep(300L)
                EscapeTestSupport.awaitActivityResumed(app, PairingActivity::class.java, timeoutMs = 10_000L) {
                    app.startActivity(
                        Intent(app, PairingActivity::class.java)
                            .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TASK),
                    )
                }
                SystemClock.sleep(300L)
            }
            runCheck()
        }
    }

    private fun attemptOverviewSplit(tag: String): String {
        val livePairingRef = AtomicReference<PairingActivity?>(null)
        val callbacks = object : Application.ActivityLifecycleCallbacks {
            override fun onActivityCreated(a: Activity, s: Bundle?) {
                if (a is PairingActivity) livePairingRef.set(a)
            }
            override fun onActivityStarted(a: Activity) {
                if (a is PairingActivity) livePairingRef.set(a)
            }
            override fun onActivityResumed(a: Activity) {
                if (a is PairingActivity) livePairingRef.set(a)
            }
            override fun onActivityPaused(a: Activity) {}
            override fun onActivityStopped(a: Activity) {}
            override fun onActivitySaveInstanceState(a: Activity, outState: Bundle) {}
            override fun onActivityDestroyed(a: Activity) {
                if (a is PairingActivity) livePairingRef.compareAndSet(a, null)
            }
        }
        app.registerActivityLifecycleCallbacks(callbacks)
        try {
            EscapeTestSupport.runShell(instrumentation, "am force-stop com.android.settings")
            device.pressHome()
            SystemClock.sleep(300L)

            app.startActivity(
                Intent(Settings.ACTION_SETTINGS)
                    .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TASK),
            )
            device.wait(Until.hasObject(By.pkg("com.android.settings")), 8_000L)
            SystemClock.sleep(500L)

            val initialPairing = EscapeTestSupport.awaitActivityResumed(app, PairingActivity::class.java, timeoutMs = 12_000L) {
                app.startActivity(
                    Intent(app, PairingActivity::class.java)
                        .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TASK),
                )
            }
            livePairingRef.set(initialPairing)
            val pairingTaskId = initialPairing.taskId
            val preDump = EscapeTestSupport.runShell(instrumentation, "dumpsys activity activities")
            val pairingHeader = preDump.lines().firstOrNull { it.contains("Task{") && it.contains("#$pairingTaskId ") }.orEmpty()
            SystemClock.sleep(500L)

            device.pressRecentApps()
            SystemClock.sleep(1_300L)

            val splitPattern = Pattern.compile("Split.*", Pattern.CASE_INSENSITIVE)
            var splitBtn = device.wait(Until.findObject(By.text(splitPattern)), 2_000L)
                ?: device.findObject(By.desc(splitPattern))
            if (splitBtn == null) {
                val iconBtn = device.findObject(By.res(Pattern.compile(".*:id/(icon|task_icon|menu_option|snapshot_header).*")))
                    ?: device.findObject(By.desc(Pattern.compile("OSRA.*", Pattern.CASE_INSENSITIVE)))
                if (iconBtn != null) {
                    iconBtn.click()
                    SystemClock.sleep(900L)
                    splitBtn = device.wait(Until.findObject(By.text(splitPattern)), 2_000L)
                        ?: device.findObject(By.desc(splitPattern))
                }
            }
            if (splitBtn == null) {
                return "splitButtonOffered=false pairingHeader=$pairingHeader"
            }

            splitBtn.click()
            SystemClock.sleep(1_300L)

            val settingsCard = device.wait(Until.findObject(By.desc(Pattern.compile(".*Settings.*", Pattern.CASE_INSENSITIVE))), 3_500L)
                ?: device.findObject(By.text(Pattern.compile(".*Settings.*", Pattern.CASE_INSENSITIVE)))
                ?: device.findObject(By.res(Pattern.compile(".*:id/snapshot.*")))
            if (settingsCard == null) {
                return "splitButtonOffered=true settingsCardFound=false pairingHeader=$pairingHeader"
            }
            settingsCard.click()

            val deadline = SystemClock.uptimeMillis() + 5_000L
            var inMw = false
            var curStr = ""
            var maxStr = ""
            var reduced = false
            while (SystemClock.uptimeMillis() < deadline) {
                val live = livePairingRef.get()
                if (live != null) {
                    instrumentation.runOnMainSync {
                        if (!live.isFinishing && !live.isDestroyed) {
                            inMw = live.isInMultiWindowMode
                            val cur = live.windowManager.currentWindowMetrics.bounds
                            val max = live.windowManager.maximumWindowMetrics.bounds
                            curStr = cur.toShortString()
                            maxStr = max.toShortString()
                            reduced = (cur.width() < max.width() || cur.height() < max.height())
                        }
                    }
                }
                if (inMw && reduced) break
                SystemClock.sleep(250L)
            }
            val postDump = EscapeTestSupport.runShell(instrumentation, "dumpsys activity activities")
            val mwTasks = postDump.lines().filter { it.contains("mode=multi-window") }.take(4).joinToString(" | ")
            val res = "splitButtonOffered=true pairingInMultiWindow=$inMw reduced=$reduced cur=$curStr max=$maxStr pairingHeader=$pairingHeader mwTasks=$mwTasks"
            Log.i(TAG, "$tag $res")
            return res
        } finally {
            app.unregisterActivityLifecycleCallbacks(callbacks)
        }
    }

    private fun <T : Activity> measureScreen(
        probeTag: String,
        cls: Class<T>,
        launch: () -> Unit,
    ) {
        val activity = EscapeTestSupport.awaitActivityResumed(app, cls, timeoutMs = 12_000L, trigger = launch)
        SystemClock.sleep(700L)
        var taskId = -1
        var inMw = true
        var inPip = true
        var curStr = ""
        var maxStr = ""
        var boundsMatch = false
        instrumentation.runOnMainSync {
            taskId = activity.taskId
            inMw = activity.isInMultiWindowMode
            inPip = activity.isInPictureInPictureMode
            val cur = activity.windowManager.currentWindowMetrics.bounds
            val max = activity.windowManager.maximumWindowMetrics.bounds
            curStr = cur.toShortString()
            maxStr = max.toShortString()
            boundsMatch = (cur == max)
        }
        val actDump = EscapeTestSupport.runShell(instrumentation, "dumpsys activity activities")
        val lines = actDump.lines()
        val taskHeader = lines.firstOrNull { it.contains("Task{") && it.contains("#$taskId ") }.orEmpty()
        val settingsVisible = lines.any { it.contains("com.android.settings") && it.contains("visible=true") }
        Log.i(
            TAG,
            "${probeTag}_SCREEN screen=${cls.simpleName} taskId=$taskId inMultiWindow=$inMw inPip=$inPip " +
                "cur=$curStr max=$maxStr boundsMatch=$boundsMatch settingsVisibleBeside=$settingsVisible header=$taskHeader",
        )
        runCatching {
            instrumentation.runOnMainSync {
                if (!activity.isFinishing && !activity.isDestroyed) activity.finish()
            }
        }
        SystemClock.sleep(300L)
    }

    companion object {
        private const val TAG = "OSRA_API36_PROOF"
        private const val TEST_DEVICE_ID = "00000000-0000-0000-0000-000000002134"
        private const val TEST_CHILD_ID = "00000000-0000-0000-0000-000000002135"
    }
}
