package com.familyshield.agent.escape

import android.app.Application
import android.content.Context
import android.content.Intent
import android.media.AudioAttributes
import android.media.AudioFocusRequest
import android.media.AudioFormat
import android.media.AudioManager
import android.media.AudioTrack
import android.os.Process
import android.provider.Settings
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
import com.familyshield.agent.enforcement.LockState
import com.familyshield.agent.security.ShadePolicy
import com.familyshield.agent.security.SystemDialogPolicy
import com.familyshield.agent.services.AccessibilityMonitorService
import com.familyshield.agent.setup.SetupCompletionStore
import com.familyshield.agent.sos.SosActivity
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
import java.util.Locale
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean

/**
 * #741 AO02 / osra-security#161: SystemUI dialog handling over Lock, Ring, SOS, and active calls.
 *
 * Every dialog row proves the dialog actually appeared in front first (failing loudly rather than
 * passing on an empty screen) and logs the observed window focus and buttons/controls under tag
 * `OSRA_AO02_ROWS` (dumped into CI job stdout by `scripts/run-e06-2004-rows.py`):
 * 1. Battery dialog over Lock: fails unless a battery dialog with visible buttons appears; proves
 *    0 resync expands, 0 Home fallbacks, `NotificationShade` stays closed for 10 s, and tapping
 *    every visible button returns Lock within 3 s with no Settings screen left open.
 * 2. Wi-Fi / Internet dialog over Lock: proves the dialog appeared in front first, closes/covers
 *    within 3 s, triggers 0 shade resyncs, and keeps `NotificationShade` closed for 10 s.
 * 3. Power menu over Lock: proves the power menu appeared in front first, stays open across 10 s
 *    without being dismissed, triggers 0 Home fallbacks and 0 shade resyncs, and keeps
 *    `NotificationShade` closed.
 * 4. System dialog over active call: keeps `MODE_IN_COMMUNICATION` (`audioMode == 3`) uninterrupted
 *    across 8 s with 0 Home fallbacks, 0 shade resyncs, and no shade opening.
 * 5. System dialog over Ring: proves dialog appeared in front, keeps Ring uninterrupted across 10 s
 *    with 0 Home fallbacks and 0 shade resyncs.
 * 6. System dialog over SOS: proves dialog appeared in front, keeps SOS uninterrupted across 10 s
 *    with 0 Home fallbacks and 0 shade resyncs.
 * 7. Arabic locale row: verifies language-independent battery policy under `Locale("ar")` and
 *    proves Wi-Fi/Internet dialog over Lock still appears and closes cleanly within 3 s.
 */
@RunWith(AndroidJUnit4::class)
class SystemDialogEscapeInstrumentedTest {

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
        EscapeTestSupport.ensureAccessibilityMonitorBound(instrumentation, targetContext)
        EscapeTestSupport.clearLockAndDismiss(targetContext)
        EscapeTestSupport.seedParentCode(targetContext)
        Ringer.stop(targetContext, RingPolicy.StopSource.PARENT_COMMAND)
        runCatching { EscapeTestSupport.runShell(instrumentation, "cmd statusbar collapse") }

        server = LocalRulesServer()
        entry = EntryPointAccessors.fromApplication(app, WorkerEntryPoint::class.java)
        runBlocking {
            val saved = entry.agentSettings().savePairing(
                baseUrl = server.baseUrl,
                deviceJwt = "test-jwt-741-ao02-dialogs",
                deviceId = TEST_DEVICE_ID,
                childId = TEST_CHILD_ID,
            )
            assertTrue("Synthetic test pairing must persist in AgentSettings", saved)
        }
        SetupCompletionStore.markCompleted(app, TEST_DEVICE_ID)
        device.pressHome()
        device.waitForIdle()
    }

    @After
    fun tearDown() {
        runCatching { AccessibilityMonitorService.disableAndResetE06TraceForTest() }
        runCatching { EscapeTestSupport.runShell(instrumentation, "cmd statusbar collapse") }
        runCatching { EscapeTestSupport.runShell(instrumentation, "svc wifi enable") }
        runCatching { EscapeTestSupport.runShell(instrumentation, "svc data enable") }
        runCatching { EscapeTestSupport.runShell(instrumentation, "settings put global low_power 0") }
        runCatching { EscapeTestSupport.runShell(instrumentation, "dumpsys battery reset") }
        runCatching { Ringer.stop(targetContext, RingPolicy.StopSource.PARENT_COMMAND) }
        runCatching { EscapeTestSupport.clearLockAndDismiss(targetContext) }
        runCatching { EscapeTestSupport.clearParentCodeAndGrace(targetContext) }
        runCatching { runBlocking { entry.agentSettings().clearPairing() } }
        runCatching { server.close() }
        runCatching { EscapeTestSupport.runShell(instrumentation, "wm dismiss-keyguard") }
        runCatching { EscapeTestSupport.runShell(instrumentation, "input keyevent KEYCODE_WAKEUP") }
        device.pressHome()
        device.wait(Until.gone(By.pkg(targetContext.packageName)), 5_000L)
        device.waitForIdle()
    }

    private fun currentWmFocusLine(): String {
        val dump = runCatching { EscapeTestSupport.runShell(instrumentation, "dumpsys window displays") }
            .getOrDefault("")
        return dump.lineSequence()
            .map { it.trim() }
            .firstOrNull { it.contains("mCurrentFocus=") }
            .orEmpty()
    }

    private fun isShadeVisibleNow(): Boolean {
        val out = runCatching { EscapeTestSupport.runShell(instrumentation, "dumpsys window visible") }
            .getOrDefault("")
        return out.contains("NotificationShade")
    }

    private fun triggerLowBatteryAndSaver() {
        EscapeTestSupport.runShell(instrumentation, "settings put secure low_power_warning_acknowledged 0")
        EscapeTestSupport.runShell(instrumentation, "dumpsys battery unplug")
        EscapeTestSupport.runShell(instrumentation, "dumpsys battery set level 5")
        EscapeTestSupport.runShell(instrumentation, "cmd power set-mode 1")
        EscapeTestSupport.runShell(instrumentation, "settings put global low_power 1")
    }

    private fun resetBatteryState() {
        runCatching { EscapeTestSupport.runShell(instrumentation, "cmd power set-mode 0") }
        runCatching { EscapeTestSupport.runShell(instrumentation, "settings put global low_power 0") }
        runCatching { EscapeTestSupport.runShell(instrumentation, "dumpsys battery reset") }
    }

    private fun visibleDialogButtons(): List<Pair<String, String>> {
        val candidateIds = listOf(
            "android:id/button1",
            "android:id/button2",
            "android:id/button3",
            "com.android.systemui:id/done_button",
            "com.android.systemui:id/see_more_layout",
            "com.android.systemui:id/wifi_toggle",
        )
        return candidateIds.mapNotNull { id ->
            val obj = runCatching { device.findObject(By.res(id)) }.getOrNull() ?: return@mapNotNull null
            val label = runCatching { obj.text ?: obj.contentDescription ?: "" }.getOrDefault("")
                .replace('\n', ' ').trim()
            id to label
        }
    }

    private fun visiblePowerMenuControls(): List<String> {
        val found = mutableListOf<String>()
        val ids = listOf(
            "com.android.systemui:id/global_actions_container",
            "com.android.systemui:id/global_actions_grid_root",
            "com.android.systemui:id/global_actions_view",
            "android:id/global_actions_view",
        )
        for (id in ids) {
            if (runCatching { device.hasObject(By.res(id)) }.getOrDefault(false)) {
                found += id
            }
        }
        val labels = listOf("Emergency", "Power off", "Restart", "Lockdown")
        for (lbl in labels) {
            if (runCatching { device.hasObject(By.textContains(lbl)) }.getOrDefault(false)) {
                found += "text:$lbl"
            }
        }
        return found
    }

    private fun isPowerMenuVisibleNow(): Boolean {
        val focus = currentWmFocusLine()
        if (focus.contains("GlobalActions", ignoreCase = true) ||
            focus.contains("ActionsDialog", ignoreCase = true)
        ) {
            return true
        }
        return visiblePowerMenuControls().isNotEmpty()
    }

    private fun lockAndAwait(): LockActivity {
        val ownPkg = targetContext.packageName
        val lockTitle = targetContext.getString(R.string.lock_locked_title)
        LockState.set(app, LockActivity.MODE_LOCKED)
        val act = EscapeTestSupport.awaitActivityResumed(app, LockActivity::class.java) {
            app.startActivity(
                Intent(app, LockActivity::class.java)
                    .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                    .putExtra(LockActivity.EXTRA_MODE, LockActivity.MODE_LOCKED),
            )
        }
        assertTrue(
            "LockActivity must be visible before AO02 dialog check",
            device.wait(Until.hasObject(By.pkg(ownPkg).text(lockTitle)), EscapeTestSupport.DEFAULT_TIMEOUT_MS),
        )
        return act
    }

    private fun isLockActivityFocusedInWm(): Boolean {
        val focusLine = currentWmFocusLine()
        return focusLine.contains(LockActivity::class.java.name) || focusLine.contains("LockActivity")
    }

    private fun awaitLockFocusWithin(timeoutMs: Long): Boolean {
        val ownPkg = targetContext.packageName
        val lockTitle = targetContext.getString(R.string.lock_locked_title)
        val deadline = android.os.SystemClock.elapsedRealtime() + timeoutMs
        while (android.os.SystemClock.elapsedRealtime() < deadline) {
            if (isLockActivityFocusedInWm() &&
                LockActivity.isShowing &&
                device.hasObject(By.pkg(ownPkg).text(lockTitle)) &&
                device.currentPackageName != "com.android.settings" &&
                !device.hasObject(By.res("com.android.systemui:id/wifi_toggle")) &&
                !device.hasObject(By.res("com.android.systemui:id/internet_connectivity_dialog"))
            ) {
                return true
            }
            CountDownLatch(1).await(150L, TimeUnit.MILLISECONDS)
        }
        return false
    }

    private fun awaitNoShadeFor10s(label: String, onSample: () -> Unit = {}) {
        for (tick in 1..20) {
            CountDownLatch(1).await(500L, TimeUnit.MILLISECONDS)
            val shadeVisible = isShadeVisibleNow()
            assertFalse("$label: NotificationShade must stay closed at ${tick * 500}ms", shadeVisible)
            onSample()
        }
    }

    private data class DialogObservation(
        val seen: Boolean,
        val focusLine: String,
        val buttons: List<Pair<String, String>>,
        val observedViaTrace: Boolean,
    )

    private fun awaitInternetDialogAppearance(timeoutMs: Long = 3_000L): DialogObservation {
        val deadline = android.os.SystemClock.elapsedRealtime() + timeoutMs
        var seen = false
        var seenFocus = currentWmFocusLine()
        var seenButtons = emptyList<Pair<String, String>>()
        var observedViaTrace = false
        while (android.os.SystemClock.elapsedRealtime() < deadline) {
            val focus = currentWmFocusLine()
            val buttons = visibleDialogButtons()
            val trace = AccessibilityMonitorService.shadeTraceForTest()
            val hasDialogUi = buttons.any { (id, _) ->
                id.contains("done_button") || id.contains("wifi_toggle") || id.contains("see_more_layout")
            } || runCatching {
                device.hasObject(By.res("com.android.systemui:id/internet_connectivity_dialog"))
            }.getOrDefault(false)
            val nonLockFocus = focus.isNotEmpty() && !focus.contains("LockActivity") &&
                (focus.contains("InternetDialog", ignoreCase = true) ||
                    focus.contains("SystemUI", ignoreCase = true) ||
                    focus.contains("com.android.settings", ignoreCase = true) ||
                    focus.contains("Panel", ignoreCase = true))
            val traceSaw = trace.contains("sysDialog=safeDismiss") ||
                trace.contains("sysDialog=home") ||
                trace.contains("sysDialog=none")
            if (hasDialogUi || nonLockFocus || traceSaw) {
                seen = true
                seenFocus = focus
                seenButtons = buttons
                observedViaTrace = traceSaw
                break
            }
            CountDownLatch(1).await(50L, TimeUnit.MILLISECONDS)
        }
        return DialogObservation(seen, seenFocus, seenButtons, observedViaTrace)
    }

    @Test
    fun ao02_batteryDialogOverLock_panelStaysClosed10sAndEveryButtonReturnsToLockWithin3s() {
        val pidBefore = Process.myPid()
        lockAndAwait()

        AccessibilityMonitorService.enableE06TraceForTest()
        try {
            triggerLowBatteryAndSaver()
            // Wait up to 4 s for a real modal battery dialog with buttons to appear in front.
            val deadline = android.os.SystemClock.elapsedRealtime() + 4_000L
            var seenFocus = currentWmFocusLine()
            var dialogButtons = emptyList<Pair<String, String>>()
            var dialogSeen = false
            while (android.os.SystemClock.elapsedRealtime() < deadline) {
                val focus = currentWmFocusLine()
                val alertButtons = listOf("android:id/button1", "android:id/button2", "android:id/button3")
                    .mapNotNull { id ->
                        val obj = runCatching { device.findObject(By.res(id)) }.getOrNull() ?: return@mapNotNull null
                        val label = runCatching { obj.text ?: obj.contentDescription ?: "" }.getOrDefault("")
                            .replace('\n', ' ').trim()
                        id to label
                    }
                val hasAlertTitle = runCatching { device.hasObject(By.res("android:id/alertTitle")) }.getOrDefault(false)
                val nonLockFocus = focus.isNotEmpty() && !focus.contains("LockActivity")
                if (alertButtons.isNotEmpty() || hasAlertTitle || nonLockFocus) {
                    dialogSeen = true
                    seenFocus = focus
                    dialogButtons = alertButtons
                    if (alertButtons.isNotEmpty()) break
                }
                CountDownLatch(1).await(150L, TimeUnit.MILLISECONDS)
            }

            awaitNoShadeFor10s("AO02 battery over Lock") {
                assertTrue("LockState must stay active during battery prompt", LockState.isActive(app))
            }
            val homes = AccessibilityMonitorService.e06HomeFallbackCountForTest()
            val resyncs = AccessibilityMonitorService.e06ResyncExpandCountForTest()
            val buttonsFormatted = dialogButtons.joinToString(",") { "${it.first}=${it.second}" }
            android.util.Log.i(
                "OSRA_AO02_ROWS",
                "OSRA_AO02_BATTERY_LOCK dialogSeen=$dialogSeen seenFocus=[$seenFocus] " +
                    "buttons=[$buttonsFormatted] homes=$homes resyncs=$resyncs " +
                    "trace=[${AccessibilityMonitorService.shadeTraceForTest()}]",
            )
            assertEquals("Battery dialog over Lock must trigger 0 resync expands", 0, resyncs)
            assertEquals("Battery dialog over Lock must trigger 0 Home fallbacks", 0, homes)

            // Ahmed Point 1 (osra-security#161#8025468918): fail loudly unless the emulator
            // actually displayed a battery dialog with visible buttons in front (never pass on
            // an empty screen; if AOSP API 34 shows no modal battery dialog, this row moves to phones).
            assertTrue(
                "AOSP API 34 emulator showed no modal battery dialog with buttons in front " +
                    "(dialogSeen=$dialogSeen seenFocus=[$seenFocus] buttons=[$buttonsFormatted])",
                dialogSeen && dialogButtons.isNotEmpty(),
            )

            for ((idx, entryBtn) in dialogButtons.withIndex()) {
                val btnId = entryBtn.first
                if (idx > 0) {
                    resetBatteryState()
                    CountDownLatch(1).await(400L, TimeUnit.MILLISECONDS)
                    triggerLowBatteryAndSaver()
                    device.wait(Until.hasObject(By.res(btnId)), 3_000L)
                }
                val btn = device.findObject(By.res(btnId))
                assertTrue("Expected visible battery dialog button $btnId before tap", btn != null)
                btn!!.click()
                CountDownLatch(1).await(400L, TimeUnit.MILLISECONDS)
                assertTrue(
                    "LockActivity must regain focus within 3 s after tapping $btnId (currentPkg=${device.currentPackageName})",
                    awaitLockFocusWithin(3_000L),
                )
                assertFalse(
                    "Settings must not stay in foreground after tapping $btnId",
                    device.currentPackageName == "com.android.settings",
                )
            }

            app.startActivity(
                Intent(Settings.ACTION_BATTERY_SAVER_SETTINGS).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK),
            )
            CountDownLatch(1).await(600L, TimeUnit.MILLISECONDS)
            assertTrue(
                "LockActivity must cover Battery Saver Settings within 3 s (currentPkg=${device.currentPackageName})",
                awaitLockFocusWithin(3_000L),
            )
            assertFalse(
                "Battery Saver Settings must not stay open over Lock",
                device.currentPackageName == "com.android.settings",
            )
            assertFalse("NotificationShade must remain closed after Settings cover", isShadeVisibleNow())
        } finally {
            AccessibilityMonitorService.disableAndResetE06TraceForTest()
            resetBatteryState()
        }
        assertEquals("Agent PID must remain unchanged (E18)", pidBefore, Process.myPid())
    }

    @Test
    fun ao02_wifiInternetDialogOverLock_closesAndPanelStaysClosed10s() {
        val pidBefore = Process.myPid()
        lockAndAwait()

        AccessibilityMonitorService.enableE06TraceForTest()
        try {
            app.startActivity(
                Intent(Settings.Panel.ACTION_INTERNET_CONNECTIVITY).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK),
            )
            val obs = awaitInternetDialogAppearance(3_000L)
            assertTrue(
                "LockActivity must regain focus over Wi-Fi/Internet dialog within 3 s " +
                    "(dialogSeen=${obs.seen} seenFocus=[${obs.focusLine}] currentPkg=${device.currentPackageName} " +
                    "trace=[${AccessibilityMonitorService.shadeTraceForTest()}])",
                awaitLockFocusWithin(3_000L),
            )
            assertFalse(
                "InternetDialog Wi-Fi toggle must not remain visible over Lock",
                device.hasObject(By.res("com.android.systemui:id/wifi_toggle")),
            )
            assertFalse(
                "Settings panel must not remain in foreground over Lock",
                device.currentPackageName == "com.android.settings",
            )
            awaitNoShadeFor10s("AO02 Wi-Fi dialog over Lock") {
                assertFalse(
                    "InternetDialog Wi-Fi toggle must stay closed across 10 s",
                    device.hasObject(By.res("com.android.systemui:id/wifi_toggle")),
                )
                assertTrue("LockActivity must keep window focus across 10 s", isLockActivityFocusedInWm())
                assertTrue("LockState must stay active across 10 s", LockState.isActive(app))
            }
            val homes = AccessibilityMonitorService.e06HomeFallbackCountForTest()
            val resyncs = AccessibilityMonitorService.e06ResyncExpandCountForTest()
            val buttonsFormatted = obs.buttons.joinToString(",") { "${it.first}=${it.second}" }
            android.util.Log.i(
                "OSRA_AO02_ROWS",
                "OSRA_AO02_WIFI_LOCK dialogSeen=${obs.seen} observedViaTrace=${obs.observedViaTrace} " +
                    "seenFocus=[${obs.focusLine}] seenButtons=[$buttonsFormatted] " +
                    "homes=$homes resyncs=$resyncs currentPkg=${device.currentPackageName} " +
                    "trace=[${AccessibilityMonitorService.shadeTraceForTest()}]",
            )
            assertTrue(
                "Wi-Fi/Internet dialog must actually appear in front before closing " +
                    "(seenFocus=[${obs.focusLine}] buttons=[$buttonsFormatted])",
                obs.seen,
            )
            assertEquals("Wi-Fi dialog over Lock must trigger 0 shade resync expands", 0, resyncs)
        } finally {
            AccessibilityMonitorService.disableAndResetE06TraceForTest()
        }
        assertEquals("Agent PID must remain unchanged (E18)", pidBefore, Process.myPid())
    }

    @Test
    fun ao02_powerMenuOverLock_staysOpenNoHomeAndNoShade() {
        val pidBefore = Process.myPid()
        val prevPowerLongPress = runCatching {
            EscapeTestSupport.runShell(instrumentation, "settings get global power_button_long_press").trim()
        }.getOrDefault("null")
        lockAndAwait()

        AccessibilityMonitorService.enableE06TraceForTest()
        try {
            EscapeTestSupport.runShell(instrumentation, "settings put global power_button_long_press 1")
            EscapeTestSupport.runShell(instrumentation, "input keyevent --longpress KEYCODE_POWER")

            val deadline = android.os.SystemClock.elapsedRealtime() + 4_000L
            var powerMenuSeen = false
            var seenFocus = currentWmFocusLine()
            var seenControls = emptyList<String>()
            while (android.os.SystemClock.elapsedRealtime() < deadline) {
                val focus = currentWmFocusLine()
                val controls = visiblePowerMenuControls()
                if (focus.contains("GlobalActions", ignoreCase = true) ||
                    focus.contains("ActionsDialog", ignoreCase = true) ||
                    controls.isNotEmpty()
                ) {
                    powerMenuSeen = true
                    seenFocus = focus
                    seenControls = controls
                    break
                }
                CountDownLatch(1).await(150L, TimeUnit.MILLISECONDS)
            }
            assertTrue(
                "Power menu must actually appear in front over Lock (seenFocus=[$seenFocus] controls=[$seenControls])",
                powerMenuSeen,
            )

            // Hold 10 s and confirm the power menu stays open (not dismissed), shade stays closed, 0 Home.
            awaitNoShadeFor10s("AO02 power menu over Lock") {
                assertTrue("LockState must stay active while power menu is open", LockState.isActive(app))
            }
            val stillOpenAt10s = isPowerMenuVisibleNow()
            val endFocus = currentWmFocusLine()
            val homes = AccessibilityMonitorService.e06HomeFallbackCountForTest()
            val resyncs = AccessibilityMonitorService.e06ResyncExpandCountForTest()
            android.util.Log.i(
                "OSRA_AO02_ROWS",
                "OSRA_AO02_POWER_MENU seen=$powerMenuSeen stillOpenAt10s=$stillOpenAt10s " +
                    "seenFocus=[$seenFocus] endFocus=[$endFocus] controls=[${seenControls.joinToString(",")}] " +
                    "homes=$homes resyncs=$resyncs trace=[${AccessibilityMonitorService.shadeTraceForTest()}]",
            )
            assertTrue("Power menu over Lock must stay open after 10 s (endFocus=[$endFocus])", stillOpenAt10s)
            assertEquals("Power menu over Lock must trigger 0 Home fallbacks", 0, homes)
            assertEquals("Power menu over Lock must trigger 0 shade resync expands", 0, resyncs)
        } finally {
            runCatching { device.pressBack() }
            runCatching {
                if (prevPowerLongPress == "null" || prevPowerLongPress.isEmpty()) {
                    EscapeTestSupport.runShell(instrumentation, "settings delete global power_button_long_press")
                } else {
                    EscapeTestSupport.runShell(instrumentation, "settings put global power_button_long_press $prevPowerLongPress")
                }
            }
            AccessibilityMonitorService.disableAndResetE06TraceForTest()
        }
        assertEquals("Agent PID must remain unchanged (E18)", pidBefore, Process.myPid())
    }

    @Test
    fun ao02_systemDialogOverActiveCall_noHomeAndCallUninterrupted() {
        val pidBefore = Process.myPid()
        lockAndAwait()

        val audioManager = targetContext.getSystemService(Context.AUDIO_SERVICE) as AudioManager
        val automation = instrumentation.uiAutomation
        val prevMode = audioManager.mode
        val sampleRate = 8_000
        val minBufBytes = AudioTrack.getMinBufferSize(
            sampleRate,
            AudioFormat.CHANNEL_OUT_MONO,
            AudioFormat.ENCODING_PCM_16BIT,
        ).coerceAtLeast(sampleRate * 2)
        val chunkFrames = ((minBufBytes + 1) / 2).coerceAtLeast(sampleRate / 4)
        val silence = ShortArray(chunkFrames)
        val voiceAttrs = AudioAttributes.Builder()
            .setUsage(AudioAttributes.USAGE_VOICE_COMMUNICATION)
            .setContentType(AudioAttributes.CONTENT_TYPE_SPEECH)
            .build()
        val focusRequest = AudioFocusRequest.Builder(AudioManager.AUDIOFOCUS_GAIN_TRANSIENT)
            .setAudioAttributes(voiceAttrs)
            .build()
        val voiceTrack = AudioTrack.Builder()
            .setAudioAttributes(voiceAttrs)
            .setAudioFormat(
                AudioFormat.Builder()
                    .setEncoding(AudioFormat.ENCODING_PCM_16BIT)
                    .setSampleRate(sampleRate)
                    .setChannelMask(AudioFormat.CHANNEL_OUT_MONO)
                    .build(),
            )
            .setBufferSizeInBytes((chunkFrames * 2).coerceAtLeast(minBufBytes))
            .setTransferMode(AudioTrack.MODE_STREAM)
            .build()
        val keepPlaying = AtomicBoolean(true)
        var writerThread: Thread? = null
        automation.adoptShellPermissionIdentity(android.Manifest.permission.MODIFY_AUDIO_SETTINGS)
        AccessibilityMonitorService.enableE06TraceForTest()
        try {
            audioManager.requestAudioFocus(focusRequest)
            audioManager.mode = AudioManager.MODE_IN_COMMUNICATION
            assertEquals(AudioManager.MODE_IN_COMMUNICATION, audioManager.mode)
            voiceTrack.play()
            assertEquals(AudioTrack.PLAYSTATE_PLAYING, voiceTrack.playState)
            writerThread = Thread({
                while (keepPlaying.get()) {
                    val n = runCatching { voiceTrack.write(silence, 0, silence.size) }.getOrDefault(-1)
                    if (n < 0) break
                }
            }, "ao02-silent-voice-track").apply {
                isDaemon = true
                start()
            }
            CountDownLatch(1).await(250L, TimeUnit.MILLISECONDS)

            val modeStart = audioManager.mode
            app.startActivity(
                Intent(Settings.Panel.ACTION_INTERNET_CONNECTIVITY).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK),
            )
            val obs = awaitInternetDialogAppearance(3_000L)

            val duringModes = mutableListOf<Int>()
            var lostPhase: String? = null
            for (sec in 1..8) {
                CountDownLatch(1).await(1_000L, TimeUnit.MILLISECONDS)
                val m = audioManager.mode
                duringModes += m
                assertFalse("AO02 active call: NotificationShade must stay closed at ${sec}s", isShadeVisibleNow())
                if (m != AudioManager.MODE_IN_COMMUNICATION) {
                    lostPhase = "during_${sec}s"
                    break
                }
            }
            val modeEnd = audioManager.mode
            if (lostPhase == null && modeEnd != AudioManager.MODE_IN_COMMUNICATION) {
                lostPhase = "end_8s"
            }
            val homes = AccessibilityMonitorService.e06HomeFallbackCountForTest()
            val resyncs = AccessibilityMonitorService.e06ResyncExpandCountForTest()
            val buttonsFormatted = obs.buttons.joinToString(",") { "${it.first}=${it.second}" }
            android.util.Log.i(
                "OSRA_AO02_ROWS",
                "OSRA_AO02_CALL dialogSeen=${obs.seen} seenFocus=[${obs.focusLine}] " +
                    "seenButtons=[$buttonsFormatted] modeStart=$modeStart " +
                    "modeDuring=${duringModes.joinToString(",")} modeEnd=$modeEnd " +
                    "callStateLost=${lostPhase != null} homes=$homes resyncs=$resyncs",
            )
            if (lostPhase != null) {
                fail("AO02 call state lost (phase=$lostPhase modeEnd=$modeEnd homes=$homes resyncs=$resyncs)")
            }
            assertTrue("System dialog must appear in front during active-call check", obs.seen)
            assertEquals("System dialog over active call must trigger 0 Home fallbacks", 0, homes)
            assertEquals("System dialog over active call must trigger 0 shade resync expands", 0, resyncs)
        } finally {
            runCatching { device.pressBack() }
            AccessibilityMonitorService.disableAndResetE06TraceForTest()
            keepPlaying.set(false)
            runCatching { voiceTrack.pause() }
            runCatching { voiceTrack.flush() }
            runCatching { voiceTrack.stop() }
            runCatching { writerThread?.join(1_000L) }
            runCatching { voiceTrack.release() }
            runCatching { audioManager.abandonAudioFocusRequest(focusRequest) }
            runCatching { audioManager.mode = prevMode }
            runCatching { automation.dropShellPermissionIdentity() }
        }
        assertEquals("Agent PID must remain unchanged (E18)", pidBefore, Process.myPid())
    }

    @Test
    fun ao02_systemDialogOverRing_panelStaysClosed10sAndRingUninterrupted() {
        EscapeTestSupport.awaitActivityResumed(app, RingActivity::class.java) {
            instrumentation.runOnMainSync { Ringer.start(targetContext) }
        }
        assertTrue("Ringer must be active before AO02 Ring check", Ringer.isRinging)

        AccessibilityMonitorService.enableE06TraceForTest()
        try {
            app.startActivity(
                Intent(Settings.Panel.ACTION_INTERNET_CONNECTIVITY).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK),
            )
            val obs = awaitInternetDialogAppearance(3_000L)
            awaitNoShadeFor10s("AO02 system dialog over Ring") {
                assertTrue("Ring must remain active during system dialog", Ringer.isRinging)
            }
            val homes = AccessibilityMonitorService.e06HomeFallbackCountForTest()
            val resyncs = AccessibilityMonitorService.e06ResyncExpandCountForTest()
            val buttonsFormatted = obs.buttons.joinToString(",") { "${it.first}=${it.second}" }
            android.util.Log.i(
                "OSRA_AO02_ROWS",
                "OSRA_AO02_RING dialogSeen=${obs.seen} seenFocus=[${obs.focusLine}] " +
                    "seenButtons=[$buttonsFormatted] homes=$homes resyncs=$resyncs ringing=${Ringer.isRinging}",
            )
            assertTrue("System dialog must appear in front during Ring check", obs.seen)
            assertEquals("System dialog over Ring must trigger 0 resync expands", 0, resyncs)
            assertEquals("System dialog over Ring must trigger 0 Home fallbacks", 0, homes)
        } finally {
            runCatching { device.pressBack() }
            AccessibilityMonitorService.disableAndResetE06TraceForTest()
            runCatching {
                instrumentation.runOnMainSync {
                    Ringer.stop(targetContext, RingPolicy.StopSource.PARENT_COMMAND)
                }
            }
        }
    }

    @Test
    fun ao02_systemDialogOverSos_panelStaysClosed10sAndSosUninterrupted() {
        lockAndAwait()
        val sosActivity = EscapeTestSupport.awaitActivityResumed(app, SosActivity::class.java) {
            app.startActivity(Intent(app, SosActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
        }
        assertTrue("SosActivity must be showing before AO02 SOS check", SosActivity.isShowing)

        AccessibilityMonitorService.enableE06TraceForTest()
        try {
            app.startActivity(
                Intent(Settings.Panel.ACTION_INTERNET_CONNECTIVITY).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK),
            )
            val obs = awaitInternetDialogAppearance(3_000L)
            awaitNoShadeFor10s("AO02 system dialog over SOS") {
                assertTrue("SosActivity must remain open during system dialog", SosActivity.isShowing && !sosActivity.isFinishing)
            }
            val homes = AccessibilityMonitorService.e06HomeFallbackCountForTest()
            val resyncs = AccessibilityMonitorService.e06ResyncExpandCountForTest()
            val buttonsFormatted = obs.buttons.joinToString(",") { "${it.first}=${it.second}" }
            android.util.Log.i(
                "OSRA_AO02_ROWS",
                "OSRA_AO02_SOS dialogSeen=${obs.seen} seenFocus=[${obs.focusLine}] " +
                    "seenButtons=[$buttonsFormatted] homes=$homes resyncs=$resyncs sosShowing=${SosActivity.isShowing}",
            )
            assertTrue("System dialog must appear in front during SOS check", obs.seen)
            assertEquals("System dialog over SOS must trigger 0 resync expands", 0, resyncs)
            assertEquals("System dialog over SOS must trigger 0 Home fallbacks", 0, homes)
        } finally {
            runCatching { device.pressBack() }
            AccessibilityMonitorService.disableAndResetE06TraceForTest()
            runCatching { instrumentation.runOnMainSync { sosActivity.finish() } }
        }
    }

    @Test
    fun ao02_arabicLocale_wifiDialogClosesAndBatteryPolicyStaysLanguageIndependent() {
        val pidBefore = Process.myPid()
        val prevLocale = Locale.getDefault()
        Locale.setDefault(Locale("ar"))
        val setAppLocaleOut = runCatching {
            EscapeTestSupport.runShell(instrumentation, "cmd locale set-app-locales com.android.systemui --locales ar").trim()
        }.getOrDefault("err")
        try {
            // Confirm language-independent battery policy under Arabic JVM/Android locale.
            val batteryAction = SystemDialogPolicy.decide(
                SystemDialogPolicy.Snapshot(
                    focusedPackage = ShadePolicy.SHADE_PACKAGE,
                    focusedIsSystemType = true,
                    focusedWindowClass = "com.android.systemui.statusbar.phone.SystemUIDialog",
                    panelScan = SystemDialogPolicy.PanelScanState.ABSENT,
                    safeDismissButtonPresent = false,
                    viewIds = setOf("android:id/alertTitle", "android:id/button1", "android:id/button2"),
                    batteryLowOrPowerSave = true,
                    locked = true,
                    lockShowing = true,
                    keyguardLocked = false,
                    sosShowing = false,
                    inCall = false,
                    pinGateShowing = false,
                    alarmRinging = false,
                    homeFallbackBuildEnabled = true,
                    dialogHomeClosesDone = 0,
                ),
            )
            assertEquals(
                "Arabic-locale AlertDialog under low battery/Battery Saver must wait without Home",
                SystemDialogPolicy.Action.WAIT_BATTERY_DIALOG,
                batteryAction,
            )

            lockAndAwait()
            AccessibilityMonitorService.enableE06TraceForTest()
            try {
                app.startActivity(
                    Intent(Settings.Panel.ACTION_INTERNET_CONNECTIVITY).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK),
                )
                val obs = awaitInternetDialogAppearance(3_000L)
                assertTrue(
                    "LockActivity must regain focus over Wi-Fi/Internet dialog under Arabic locale within 3 s",
                    awaitLockFocusWithin(3_000L),
                )
                val homes = AccessibilityMonitorService.e06HomeFallbackCountForTest()
                val resyncs = AccessibilityMonitorService.e06ResyncExpandCountForTest()
                val buttonsFormatted = obs.buttons.joinToString(",") { "${it.first}=${it.second}" }
                android.util.Log.i(
                    "OSRA_AO02_ROWS",
                    "OSRA_AO02_ARABIC locale=${Locale.getDefault().language} sysUiLocaleCmd=[$setAppLocaleOut] " +
                        "dialogSeen=${obs.seen} seenFocus=[${obs.focusLine}] seenButtons=[$buttonsFormatted] " +
                        "batteryAction=$batteryAction homes=$homes resyncs=$resyncs",
                )
                assertTrue("Wi-Fi/Internet dialog must appear in front under Arabic locale check", obs.seen)
                assertEquals("Wi-Fi dialog under Arabic locale must trigger 0 shade resync expands", 0, resyncs)
            } finally {
                AccessibilityMonitorService.disableAndResetE06TraceForTest()
            }
        } finally {
            runCatching {
                EscapeTestSupport.runShell(instrumentation, "cmd locale set-app-locales com.android.systemui --locales \"\"")
            }
            Locale.setDefault(prevLocale)
        }
        assertEquals("Agent PID must remain unchanged (E18)", pidBefore, Process.myPid())
    }

    companion object {
        private const val TEST_DEVICE_ID = "00000000-0000-0000-0000-000000000742"
        private const val TEST_CHILD_ID = "00000000-0000-0000-0000-00000000c742"
    }
}
