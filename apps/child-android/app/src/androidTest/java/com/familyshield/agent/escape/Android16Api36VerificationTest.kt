package com.familyshield.agent.escape

import android.app.Activity
import android.app.Application
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.os.SystemClock
import android.provider.Settings
import android.util.Log
import java.util.concurrent.atomic.AtomicReference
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
import java.util.regex.Pattern

/**
 * Verification harness for PR #2134 Claims 1-3 on Android 16 (API 36),
 * including real two-app split-screen positive control (`PairingActivity` + `Settings`)
 * before launching each of the six protected screens.
 *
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
        runCatching { runBlocking { entry.ruleRepository().forgetRules() } }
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
    fun claim3_tablet600dpRealSplitScreenControlAndSixProtectedScreens() {
        // Resize API 36 emulator to tablet width (800dp x 1280dp, sw=800dp >= 600dp).
        EscapeTestSupport.runShell(instrumentation, "wm size 1600x2560")
        EscapeTestSupport.runShell(instrumentation, "wm density 320")
        SystemClock.sleep(1_200L)

        val checks = listOf(
            "TamperGuardActivity" to {
                verifyProtectedScreenBreaksSplitScreen(TamperGuardActivity::class.java) {
                    app.startActivity(
                        Intent(app, TamperGuardActivity::class.java)
                            .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_LAUNCH_ADJACENT)
                            .putExtra(TamperGuardActivity.EXTRA_REASON, TamperGuardActivity.REASON_PARENT_SETTINGS),
                    )
                }
            },
            "TamperGuardTaskActivity" to {
                verifyProtectedScreenBreaksSplitScreen(TamperGuardTaskActivity::class.java) {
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
                    verifyProtectedScreenBreaksSplitScreen(BlockActivity::class.java) {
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
                    verifyProtectedScreenBreaksSplitScreen(LockActivity::class.java) {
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
                    verifyProtectedScreenBreaksSplitScreen(RingActivity::class.java) {
                        instrumentation.runOnMainSync { Ringer.start(targetContext) }
                    }
                } finally {
                    Ringer.stop(targetContext, RingPolicy.StopSource.PARENT_COMMAND)
                }
            },
            "SosActivity" to {
                try {
                    verifyProtectedScreenBreaksSplitScreen(SosActivity::class.java) {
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

        // Disable AppTamperService during claim3 so tablet 2-pane Settings does not trip the
        // accessibility guard while we set up the real two-app split-screen control.
        EscapeTestSupport.runShell(instrumentation, "settings put secure enabled_accessibility_services ''")
        SystemClock.sleep(400L)

        val failures = mutableListOf<String>()
        try {
            for ((name, runCheck) in checks) {
                // 1. REAL SPLIT-SCREEN CONTROL: put PairingActivity + Settings side-by-side in multi-window!
                enterRealSplitScreen(screenLabel = name)
                // 2. Launch the protected screen while real split-screen is active; collect result for all 6.
                try {
                    runCheck()
                    Log.i(TAG, "CLAIM3_SCREEN_PASS screen=$name")
                } catch (e: AssertionError) {
                    Log.i(TAG, "CLAIM3_SCREEN_FAIL screen=$name reason=${e.message}")
                    failures.add("$name: ${e.message}")
                }
            }
        } finally {
            runCatching { EscapeTestSupport.ensureAccessibilityMonitorBound(instrumentation, targetContext) }
        }
        if (failures.isNotEmpty()) {
            throw AssertionError("Claim 3 real split-screen failures (${failures.size}/${checks.size}):\n" + failures.joinToString("\n"))
        }
    }

    /**
     * Puts two ordinary resizable apps (`PairingActivity` and Android `Settings`) into REAL
     * Android 16 split-screen via Launcher Overview ("Split") and verifies `inMultiWindow=true`
     * with genuinely reduced (half-display) bounds on the LIVE (recreated) `PairingActivity`.
     */
    private fun enterRealSplitScreen(screenLabel: String) {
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
            SystemClock.sleep(400L)

            // Open Settings (app 1)
            app.startActivity(
                Intent(Settings.ACTION_SETTINGS)
                    .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TASK),
            )
            assertTrue(
                "Settings must open before entering split-screen",
                device.wait(Until.hasObject(By.pkg("com.android.settings")), 8_000L),
            )
            SystemClock.sleep(600L)

            // Open PairingActivity (app 2 — resizable positive control)
            val initialPairing = EscapeTestSupport.awaitActivityResumed(app, PairingActivity::class.java, timeoutMs = 12_000L) {
                app.startActivity(
                    Intent(app, PairingActivity::class.java)
                        .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TASK),
                )
            }
            livePairingRef.set(initialPairing)
            SystemClock.sleep(600L)

            // Open Recents / Overview
            device.pressRecentApps()
            SystemClock.sleep(1_400L)

            val splitPattern = Pattern.compile("Split.*", Pattern.CASE_INSENSITIVE)
            var splitBtn = device.wait(Until.findObject(By.text(splitPattern)), 2_500L)
                ?: device.findObject(By.desc(splitPattern))

            if (splitBtn == null) {
                val iconBtn = device.findObject(By.res(Pattern.compile(".*:id/(icon|task_icon|menu_option|snapshot_header).*")))
                    ?: device.findObject(By.desc(Pattern.compile("OSRA.*", Pattern.CASE_INSENSITIVE)))
                if (iconBtn != null) {
                    iconBtn.click()
                    SystemClock.sleep(1_000L)
                    splitBtn = device.wait(Until.findObject(By.text(splitPattern)), 2_500L)
                        ?: device.findObject(By.desc(splitPattern))
                }
            }

            if (splitBtn == null) {
                val overviewDump = dumpVisibleUiNodes()
                Log.i(TAG, "OVERVIEW_NODES_NO_SPLIT before=$screenLabel nodes=$overviewDump")
                throw AssertionError("Could not find Split button in Android 16 Overview before $screenLabel. Nodes: $overviewDump")
            }

            splitBtn.click()
            SystemClock.sleep(1_400L)

            // Select Settings as the second split-screen pane
            val settingsCard = device.wait(Until.findObject(By.desc(Pattern.compile(".*Settings.*", Pattern.CASE_INSENSITIVE))), 4_000L)
                ?: device.findObject(By.text(Pattern.compile(".*Settings.*", Pattern.CASE_INSENSITIVE)))
                ?: device.findObject(By.res(Pattern.compile(".*:id/snapshot.*")))
            if (settingsCard == null) {
                val selectDump = dumpVisibleUiNodes()
                Log.i(TAG, "SPLIT_SELECT_NO_SETTINGS before=$screenLabel nodes=$selectDump")
                throw AssertionError("Could not find Settings card in split-select mode before $screenLabel. Nodes: $selectDump")
            }
            Log.i(
                TAG,
                "CLAIM3_CLICK_SECOND before=$screenLabel res=${settingsCard.resourceName} " +
                    "txt=${settingsCard.text} desc=${settingsCard.contentDescription} b=${settingsCard.visibleBounds.toShortString()}",
            )
            settingsCard.click()

            // Wait up to 8s for the LIVE (recreated) PairingActivity to report inMultiWindow=true + reduced bounds
            val deadline = SystemClock.uptimeMillis() + 8_000L
            var inMw = false
            var curStr = ""
            var maxStr = ""
            var reduced = false
            var swDp = 0
            var recreated = false
            var nudged = false
            while (SystemClock.uptimeMillis() < deadline) {
                val live = livePairingRef.get()
                if (live != null) {
                    instrumentation.runOnMainSync {
                        if (!live.isFinishing && !live.isDestroyed) {
                            inMw = live.isInMultiWindowMode
                            swDp = live.resources.configuration.smallestScreenWidthDp
                            val cur = live.windowManager.currentWindowMetrics.bounds
                            val max = live.windowManager.maximumWindowMetrics.bounds
                            curStr = cur.toShortString()
                            maxStr = max.toShortString()
                            reduced = (cur.width() < max.width() || cur.height() < max.height())
                            recreated = (live !== initialPairing)
                        }
                    }
                }
                if (inMw && reduced) break
                if (!nudged && SystemClock.uptimeMillis() > deadline - 4_000L) {
                    // If split-select settled back on Launcher while rootTaskId=3 holds both tasks,
                    // bringing PairingActivity forward without CLEAR_TASK surfaces the active split pair.
                    val focusNow = EscapeTestSupport.focusSummary(instrumentation)
                    if (focusNow.contains("Launcher", ignoreCase = true)) {
                        nudged = true
                        Log.i(TAG, "CLAIM3_NUDGE_FROM_LAUNCHER before=$screenLabel focus=$focusNow")
                        app.startActivity(
                            Intent(app, PairingActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK),
                        )
                    }
                }
                SystemClock.sleep(250L)
            }

            val fullActDump = EscapeTestSupport.runShell(instrumentation, "dumpsys activity activities")
            val multiWindowTasks = fullActDump.lines()
                .filter { it.contains("mode=multi-window") }
                .take(6)
                .joinToString(" | ")
            val visibleTasks = fullActDump.lines()
                .filter { it.contains("visible=true") && it.contains("* Task{") }
                .take(6)
                .joinToString(" | ")
            val focus = EscapeTestSupport.focusSummary(instrumentation)

            Log.i(
                TAG,
                "CLAIM3_SPLIT_CONTROL before=$screenLabel pairingInMultiWindow=$inMw reduced=$reduced " +
                    "recreated=$recreated swDp=$swDp cur=$curStr max=$maxStr focus=$focus " +
                    "visibleTasks=$visibleTasks multiWindowTasks=$multiWindowTasks",
            )
            assertTrue(
                "Control PairingActivity MUST actually be in split-screen " +
                    "(inMultiWindow=$inMw reduced=$reduced recreated=$recreated cur=$curStr max=$maxStr focus=$focus " +
                    "visibleTasks=$visibleTasks tasks=$multiWindowTasks)",
                inMw && reduced,
            )
        } finally {
            app.unregisterActivityLifecycleCallbacks(callbacks)
        }
    }

    private fun dumpVisibleUiNodes(): String = runCatching {
        device.findObjects(By.clickable(true))
            .take(25)
            .joinToString(" ; ") { obj ->
                "res=${obj.resourceName}|txt=${obj.text}|desc=${obj.contentDescription}|b=${obj.visibleBounds.toShortString()}"
            }
    }.getOrDefault("unavailable")

    private fun <T : Activity> verifyProtectedScreenBreaksSplitScreen(
        cls: Class<T>,
        launch: () -> Unit,
    ) {
        val activity = EscapeTestSupport.awaitActivityResumed(app, cls, timeoutMs = 12_000L, trigger = launch)
        SystemClock.sleep(800L)
        var swDp = 0
        var displaySwDp = 0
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
            val dpi = activity.resources.displayMetrics.densityDpi.coerceAtLeast(160)
            displaySwDp = minOf(max.width(), max.height()) * 160 / dpi
            curBounds = cur.toShortString()
            maxBounds = max.toShortString()
            boundsMatch = (cur == max)
        }

        val actDump = EscapeTestSupport.runShell(instrumentation, "dumpsys activity activities")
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
        val taskHeaderLine = taskLines.firstOrNull().orEmpty()
        val taskText = taskLines.joinToString("\n")
        val reportsUnresizable = taskHeaderLine.contains(" nonResizable") ||
            taskText.contains("resizeMode=RESIZE_MODE_UNRESIZEABLE") ||
            taskText.contains("mResizeMode=RESIZE_MODE_UNRESIZEABLE")
        val settingsVisibleBeside = lines.any {
            it.contains("com.android.settings") && it.contains("visible=true")
        }

        Log.i(
            TAG,
            "CLAIM3_PROTECTED screen=${cls.simpleName} taskId=$taskId displaySwDp=$displaySwDp windowSwDp=$swDp " +
                "inMultiWindow=$inMultiWindow inPip=$inPip cur=$curBounds max=$maxBounds " +
                "boundsMatch=$boundsMatch settingsVisibleBeside=$settingsVisibleBeside " +
                "reportsUnresizable=$reportsUnresizable header=$taskHeaderLine",
        )
        try {
            assertTrue("${cls.simpleName} must run on tablet >=600dp display (got displaySwDp=$displaySwDp)", displaySwDp >= 600)
            assertFalse(
                "${cls.simpleName} must NOT stay in multi-window / split-screen on Android 16 tablet " +
                    "(taskId=$taskId cur=$curBounds max=$maxBounds settingsVisibleBeside=$settingsVisibleBeside)",
                inMultiWindow,
            )
            assertFalse("${cls.simpleName} must NOT enter PiP on Android 16 tablet", inPip)
            assertTrue("${cls.simpleName} bounds ($curBounds) must cover full display ($maxBounds)", boundsMatch)
            assertFalse("${cls.simpleName} must NOT leave Settings visible beside it", settingsVisibleBeside)
            assertTrue("${cls.simpleName} Task #$taskId must report nonResizable ($taskHeaderLine)", reportsUnresizable)
        } finally {
            runCatching {
                instrumentation.runOnMainSync {
                    if (!activity.isFinishing && !activity.isDestroyed) activity.finish()
                }
            }
            SystemClock.sleep(400L)
        }
    }

    companion object {
        private const val TAG = "OSRA_API36_PROOF"
        private const val TEST_DEVICE_ID = "00000000-0000-0000-0000-000000002134"
        private const val TEST_CHILD_ID = "00000000-0000-0000-0000-000000002135"
    }
}
