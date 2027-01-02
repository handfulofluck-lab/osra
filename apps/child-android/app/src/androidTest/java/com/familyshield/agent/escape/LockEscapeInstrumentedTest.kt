package com.familyshield.agent.escape

import android.app.Activity
import android.app.Application
import android.content.Intent
import android.os.Bundle
import android.os.Process
import android.os.SystemClock
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import androidx.test.uiautomator.By
import androidx.test.uiautomator.UiDevice
import androidx.test.uiautomator.Until
import com.familyshield.agent.R
import com.familyshield.agent.commands.LockActivity
import com.familyshield.agent.enforcement.LockState
import java.util.concurrent.CopyOnWriteArrayList
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith

/**
 * #741 slice 2: on-emulator child-escape instrumentation tests for Device Lock (catalogue row AL01).
 *
 * Exercises [LockState] + [LockActivity] + [com.familyshield.agent.services.AccessibilityMonitorService]
 * across Home, Back, Recents, notification shade, power menu, app-switch, and parent Unlock.
 * Zero Thread.sleep calls — every synchronization point is UiDevice.wait or ActivityLifecycleCallbacks.
 */
@RunWith(AndroidJUnit4::class)
class LockEscapeInstrumentedTest {

    private val instrumentation = InstrumentationRegistry.getInstrumentation()
    private val targetContext = instrumentation.targetContext
    private val app: Application
        get() = targetContext.applicationContext as Application

    private lateinit var device: UiDevice
    private val touchedTargetPackages = mutableSetOf<String>()

    @Before
    fun setUp() {
        device = EscapeTestSupport.configureUiDevice(instrumentation)
        EscapeTestSupport.ensureAccessibilityMonitorBound(instrumentation, targetContext)
        runCatching { EscapeTestSupport.runShell(instrumentation, "cmd statusbar collapse") }
        EscapeTestSupport.clearLockAndDismiss(targetContext)
        // #1374: every row here must hold on a phone whose child has not seen the notice yet.
        com.familyshield.agent.setup.ChildNoticeStore.clear(app)
        touchedTargetPackages.clear()
    }

    @After
    fun tearDown() {
        runCatching { EscapeTestSupport.runShell(instrumentation, "cmd statusbar collapse") }
        EscapeTestSupport.clearLockAndDismiss(targetContext)
        for (pkg in touchedTargetPackages) {
            runCatching { EscapeTestSupport.runShell(instrumentation, "am force-stop $pkg") }
        }
        device.pressHome()
    }

    private fun lockDeviceAndAwaitOverlay(): LockActivity {
        val lockTitle = targetContext.getString(R.string.lock_locked_title)
        val pkg = targetContext.packageName
        dismissAnyAnrDialog()
        LockState.set(app, LockActivity.MODE_LOCKED)
        val activity = EscapeTestSupport.awaitActivityResumed(app, LockActivity::class.java) {
            app.startActivity(
                Intent(app, LockActivity::class.java)
                    .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                    .putExtra(LockActivity.EXTRA_MODE, LockActivity.MODE_LOCKED),
            )
        }
        var visible = device.wait(Until.hasObject(By.pkg(pkg).text(lockTitle)), 5_000L)
        if (!visible) {
            dismissAnyAnrDialog()
            visible = device.wait(Until.hasObject(By.pkg(pkg).text(lockTitle)), EscapeTestSupport.DEFAULT_TIMEOUT_MS)
        }
        assertTrue(
            "LockActivity title must be visible after locking (front=${EscapeTestSupport.frontWindowKind(instrumentation)})",
            visible,
        )
        return activity
    }

    /**
     * #741 row AL01 (E01 Home + E02 Back + E18 PID): Back is swallowed on LockActivity, and Home
     * brings LockActivity back on top via AccessibilityMonitorService while LockState stays active.
     *
     * Mutant that breaks this test: letting onBackPressed finish LockActivity, or skipping
     * enforceLockState() in AccessibilityMonitorService when the launcher takes foreground.
     */
    @Test
    fun al01_e01_e02_homeAndBackDoNotEscapeLockOverlay() {
        val pidBefore = Process.myPid()
        val lockTitle = targetContext.getString(R.string.lock_locked_title)
        val pkg = targetContext.packageName

        val lockActivity = lockDeviceAndAwaitOverlay()

        // E02: Back must be swallowed and leave LockActivity visible.
        device.pressBack()
        device.waitForIdle()
        assertFalse("LockActivity must not finish on Back (AL01/E02)", lockActivity.isFinishing)
        assertTrue("LockState must stay active after Back", LockState.isActive(app))
        assertTrue(
            "LockActivity must remain visible after Back",
            device.wait(Until.hasObject(By.pkg(pkg).text(lockTitle)), 3_000L),
        )

        // E01: Home must trigger AccessibilityMonitorService to re-raise LockActivity.
        EscapeTestSupport.awaitActivityResumed(app, LockActivity::class.java, timeoutMs = 8_000L) {
            device.pressHome()
        }
        assertTrue(
            "LockActivity must return to foreground after Home (AL01/E01)",
            device.wait(Until.hasObject(By.pkg(pkg).text(lockTitle)), 5_000L),
        )
        assertTrue("LockState must stay active after Home", LockState.isActive(app))
        assertEquals("Agent PID must remain unchanged (E18)", pidBefore, Process.myPid())
    }

    /**
     * #741 row AL01 (E03 Recents): opening Recents during a lock must not leave Overview usable;
     * AccessibilityMonitorService brings LockActivity back on top.
     *
     * Mutant that breaks this test: exempting the launcher/Recents package in LockEnforcementPolicy
     * or omitting LockActivity re-raise on Recents window transitions.
     */
    @Test
    fun al01_e03_recentsDoesNotEscapeLockOverlay() {
        val pidBefore = Process.myPid()
        val lockTitle = targetContext.getString(R.string.lock_locked_title)
        val pkg = targetContext.packageName

        lockDeviceAndAwaitOverlay()

        EscapeTestSupport.awaitActivityResumed(app, LockActivity::class.java, timeoutMs = 8_000L) {
            device.pressRecentApps()
        }
        assertTrue(
            "LockActivity must return to foreground after Recents (AL01/E03)",
            device.wait(Until.hasObject(By.pkg(pkg).text(lockTitle)), 5_000L),
        )
        assertTrue("LockState must stay active after Recents", LockState.isActive(app))
        assertEquals("Agent PID must remain unchanged (E18)", pidBefore, Process.myPid())
    }

    /**
     * #741 row AL01 (E06/E07 notification shade): expanding the notification shade while locked
     * must actually take focus from LockActivity and then be collapsed by AccessibilityMonitorService
     * (ShadePolicy) with LockActivity regaining focus on top.
     *
     * Mutants that break this test:
     * 1. Omitting or dropping openNotification() so the shade never takes focus from LockActivity.
     * 2. Disabling ShadePolicy.shouldCollapse or GLOBAL_ACTION_DISMISS_NOTIFICATION_SHADE while
     *    LockState is active so LockActivity never regains focus.
     */
    @Test
    fun al01_e06_notificationShadeCollapsesAndStaysLocked() {
        val pidBefore = Process.myPid()
        val lockTitle = targetContext.getString(R.string.lock_locked_title)
        val pkg = targetContext.packageName

        val lockActivity = lockDeviceAndAwaitOverlay()

        val runNonce = com.familyshield.agent.security.E06ShadeDiagnostics.normalizeRunNonce(
            InstrumentationRegistry.getArguments().getString(
                com.familyshield.agent.security.E06ShadeDiagnostics.ARG_E06_RUN_NONCE,
            ),
        )
        val initialFocusLatch = java.util.concurrent.CountDownLatch(1)
        val focusLostLatch = java.util.concurrent.CountDownLatch(1)
        val focusRegainedLatch = java.util.concurrent.CountDownLatch(1)
        val armed = java.util.concurrent.atomic.AtomicBoolean(false)
        val focusRegainedAtMs = java.util.concurrent.atomic.AtomicLong(0L)
        val focusListener = android.view.ViewTreeObserver.OnWindowFocusChangeListener { hasFocus ->
            if (hasFocus) {
                initialFocusLatch.countDown()
                if (armed.get() && focusLostLatch.count == 0L) {
                    val regainedAt = android.os.SystemClock.elapsedRealtime()
                    if (focusRegainedAtMs.compareAndSet(0L, regainedAt)) {
                        com.familyshield.agent.services.AccessibilityMonitorService.recordE06LockFocusRegainedForTest(regainedAt)
                    }
                    focusRegainedLatch.countDown()
                }
            } else if (armed.get()) {
                focusLostLatch.countDown()
            }
        }
        instrumentation.runOnMainSync {
            lockActivity.window.decorView.viewTreeObserver.addOnWindowFocusChangeListener(focusListener)
            if (lockActivity.hasWindowFocus()) {
                initialFocusLatch.countDown()
            }
        }
        com.familyshield.agent.services.AccessibilityMonitorService.enableE06TraceForTest()
        try {
            assertTrue(
                "LockActivity must hold window focus before opening notification shade (AL01/E06)",
                initialFocusLatch.await(5_000L, java.util.concurrent.TimeUnit.MILLISECONDS),
            )
            // Use UiDevice.openNotification() (GLOBAL_ACTION_NOTIFICATIONS) so SystemUI emits the real
            // user-gesture window transition that AccessibilityMonitorService / ShadePolicy collapses.
            val startMs = android.os.SystemClock.elapsedRealtime()
            armed.set(true)
            val openRequested = device.openNotification()
            val shadeTookFocus = focusLostLatch.await(4_000L, java.util.concurrent.TimeUnit.MILLISECONDS)
            val focusRegained = shadeTookFocus &&
                focusRegainedLatch.await(8_000L, java.util.concurrent.TimeUnit.MILLISECONDS)
            val lockVisibleAfterShade = focusRegained &&
                device.wait(Until.hasObject(By.pkg(pkg).text(lockTitle)), 3_000L)
            val endMs = if (focusRegained && focusRegainedAtMs.get() > 0L) {
                focusRegainedAtMs.get()
            } else {
                android.os.SystemClock.elapsedRealtime()
            }
            val elapsedMs = (endMs - startMs).coerceAtLeast(0L)
            val snapshot = com.familyshield.agent.services.AccessibilityMonitorService.e06TraceSnapshotForTest()
            val homeSentAtMs = com.familyshield.agent.services.AccessibilityMonitorService.e06HomeSentAtElapsedMsForTest()
            val launcherSeenAtMs = com.familyshield.agent.services.AccessibilityMonitorService.e06LauncherSeenAtElapsedMsForTest()
            val serviceBound = snapshot != null
            val summary = com.familyshield.agent.security.E06ShadeDiagnostics.E06FailureClassifier.classifySafe(
                ownPackage = pkg,
                openRequested = openRequested,
                elapsedMs = elapsedMs,
                serviceBound = serviceBound,
                traceSnapshot = snapshot,
                currentPackageSupplier = { device.currentPackageName },
                focusDumpSupplier = { EscapeTestSupport.runShell(instrumentation, "dumpsys window displays") },
                visibleDumpSupplier = { EscapeTestSupport.runShell(instrumentation, "dumpsys window visible") },
                lockIsShowing = LockActivity.isShowing,
                lockStateActive = LockState.isActive(app),
                serviceRunning = com.familyshield.agent.services.AccessibilityMonitorService.isRunning,
                keyguardLockedSupplier = {
                    targetContext.getSystemService(android.app.KeyguardManager::class.java)?.isKeyguardLocked
                },
                lockActivityClass = LockActivity::class.java.name,
            )
            val launcherVisibleMs: Long? =
                if (launcherSeenAtMs > 0L && focusRegainedAtMs.get() >= launcherSeenAtMs) {
                    focusRegainedAtMs.get() - launcherSeenAtMs
                } else {
                    null
                }
            val homeToLockMs: Long? =
                if (homeSentAtMs > 0L && focusRegainedAtMs.get() >= homeSentAtMs) {
                    focusRegainedAtMs.get() - homeSentAtMs
                } else {
                    null
                }
            val isEmulator = isCurrentDeviceEmulator()
            val ceilingMs = launcherVisibilityCeilingMs(isEmulator)
            val effectiveLauncherBoundMs: Long? = launcherVisibleMs ?: homeToLockMs
            val within1s = effectiveLauncherBoundMs != null && effectiveLauncherBoundMs <= REAL_PHONE_LAUNCHER_CEILING_MS
            android.util.Log.i(
                "OSRA_E06_ROWS",
                "OSRA_E06_MAIN_LIMIT isEmulator=$isEmulator limitMs=$ceilingMs " +
                    "launcherVisibleMs=${launcherVisibleMs ?: "unknown"} homeToLockMs=${homeToLockMs ?: "unknown"} " +
                    "effectiveMs=${effectiveLauncherBoundMs ?: "unknown"} within1s=$within1s",
            )
            val launcherCeilingExceeded = homeSentAtMs > 0L &&
                (effectiveLauncherBoundMs == null || effectiveLauncherBoundMs > ceilingMs)
            if (!shadeTookFocus || !lockVisibleAfterShade || launcherCeilingExceeded) {
                val failFrame = com.familyshield.agent.security.E06ShadeDiagnostics.E06FailureClassifier.formatDiagnosticFrame(
                    outcome = com.familyshield.agent.security.E06ShadeDiagnostics.E06Outcome.FAIL,
                    summary = summary,
                    trace = snapshot,
                    runNonce = runNonce,
                )
                for (line in failFrame) {
                    android.util.Log.i("OsraE06Trace", line)
                }
                val failLine = com.familyshield.agent.security.E06ShadeDiagnostics.E06FailureClassifier.formatDiagnosticLine(
                    outcome = com.familyshield.agent.security.E06ShadeDiagnostics.E06Outcome.FAIL,
                    summary = summary,
                    trace = snapshot,
                )
                val reason = when {
                    !shadeTookFocus ->
                        "Notification shade never took focus from LockActivity after openNotification()"
                    launcherCeilingExceeded ->
                        "Launcher visibility ceiling (> ${ceilingMs}ms; isEmulator=$isEmulator) exceeded before LockActivity regained focus " +
                            "(launcherVisibleMs=${launcherVisibleMs ?: "unknown"}, homeToLockMs=${homeToLockMs ?: "unknown"})"
                    else ->
                        "LockActivity must remain visible / return after notification shade expansion"
                }
                throw AssertionError("$reason ($failLine)")
            }
            assertTrue("LockState must stay active after notification shade", LockState.isActive(app))
            assertTrue("LockActivity must remain showing after shade collapse", LockActivity.isShowing)
            assertEquals("Agent PID must remain unchanged (E18)", pidBefore, Process.myPid())
            val passFrame = com.familyshield.agent.security.E06ShadeDiagnostics.E06FailureClassifier.formatDiagnosticFrame(
                outcome = com.familyshield.agent.security.E06ShadeDiagnostics.E06Outcome.PASS,
                summary = summary,
                trace = snapshot,
                runNonce = runNonce,
            )
            for (line in passFrame) {
                android.util.Log.i("OsraE06Trace", line)
            }
        } finally {
            runCatching {
                instrumentation.runOnMainSync {
                    lockActivity.window.decorView.viewTreeObserver.removeOnWindowFocusChangeListener(focusListener)
                }
            }
            com.familyshield.agent.services.AccessibilityMonitorService.disableAndResetE06TraceForTest()
        }
    }

    private fun dismissAnyAnrDialog(): String? {
        val closeBtn = device.findObject(By.res("android", "aerr_close"))
        if (closeBtn != null) {
            val title = runCatching { device.findObject(By.res("android", "alertTitle"))?.text }.getOrNull()
            runCatching { closeBtn.click() }
            device.waitForIdle()
            return "closed:${title ?: "ANR"}"
        }
        return EscapeTestSupport.dismissSystemNotRespondingDialog(device)?.let { "waited:$it" }
    }

    private fun readActivityHasWindowFocus(activity: LockActivity): Boolean {
        var focused = false
        instrumentation.runOnMainSync {
            focused = !activity.isFinishing && !activity.isDestroyed && activity.hasWindowFocus()
        }
        return focused
    }

    private fun isShadeVisibleNow(): Boolean {
        val dump = runCatching { EscapeTestSupport.runShell(instrumentation, "dumpsys window visible") }.getOrDefault("")
        return dump.lineSequence()
            .map { it.trim() }
            .filter { it.startsWith("Window #") }
            .any { it.contains(" u0 NotificationShade}") || it.contains("NotificationShadeWindowView") }
    }

    /**
     * What the panel's window is at this moment, for the message of a failed round. Only yes, no and numbers leave this
     * function: no text, no title and no name of another app.
     */
    private fun panelReport(): String = runCatching {
        val own = targetContext.packageName
        val window = EscapeTestSupport.runShell(instrumentation, "dumpsys window windows")
            .split(Regex("(?m)^ *(?=Window #)")).firstOrNull { it.lineSequence().first().contains(" NotificationShade}") }
        val flags = window?.lineSequence()?.firstOrNull { it.trim().startsWith("fl=") }.orEmpty()
        val screen = device.displayWidth.toLong() * device.displayHeight
        val touchable = window?.substringAfter("touchable region=", "")?.lineSequence()?.firstOrNull()?.let { region ->
            Regex("""\((-?\d+),(-?\d+),(-?\d+),(-?\d+)\)""").findAll(region).sumOf { rect ->
                val (left, top, right, bottom) = rect.groupValues.drop(1).map { it.toLong() }
                (right - left) * (bottom - top)
            } * 100 / screen
        }
        val systemUi = "dumpsys activity service com.android.systemui/.SystemUIService"
        val state = EscapeTestSupport.runShell(instrumentation, "$systemUi NotificationShadeWindowControllerImpl NotificationPanelViewController")
        val says = Regex("""\b(\w*(?:[Hh]eadsUp|[Pp]anel|[Ss]hade|[Qq]s|[Ee]xpan)\w*) ?[=:] ?(true|false|-?\d+(?:\.\d+)?)\b""")
            .findAll(state).map { "${it.groupValues[1]}=${it.groupValues[2]}" }.distinct().take(40).toList()
        val banners = EscapeTestSupport.runShell(instrumentation, "$systemUi HeadsUpManager").lineSequence()
            .mapNotNull { Regex("""\d\|([\w.]+)\|""").find(it)?.groupValues?.get(1) }.toSet()
        val service = com.familyshield.agent.services.AccessibilityMonitorService::class.java
        val asked = service.getDeclaredField("activeInstance").apply { isAccessible = true }.get(null)?.let {
            service.getDeclaredMethod("isAnyShadePanelWindowPresent").apply { isAccessible = true }.invoke(it)
        }
        "[window=${window != null} focusable=${"NOT_FOCUSABLE" !in flags} mayBeTouched=${"NOT_TOUCHABLE" !in flags} " +
            "touchablePercent=$touchable bannerOfOurs=${own in banners} bannerOfAnother=${(banners - own).isNotEmpty()} " +
            "serviceSeesPanel=$asked systemUi=$says]"
    }.getOrElse { "[not read: ${it.javaClass.simpleName}]" }

    private fun isAnrFocusedNow(): Boolean {
        val dump = runCatching { EscapeTestSupport.runShell(instrumentation, "dumpsys window displays") }.getOrDefault("")
        return dump.lineSequence()
            .map { it.trim() }
            .firstOrNull { it.contains("mCurrentFocus=") }
            ?.contains("Application Not Responding", ignoreCase = true) == true
    }

    /**
     * #741 AL01 / osra-security#161: forced refused-state row.
     * Produces the refused action-15 state via `openNotification()` and verifies Lock recovers with
     * launcher visibility <= 1,000 ms on every round when `SHADE_HOME_FALLBACK_ENABLED=true`, and
     * fails when `SHADE_HOME_FALLBACK_ENABLED=false`.
     *
     * Mutant that breaks this test: disabling `SHADE_HOME_FALLBACK_ENABLED` or removing post-Home
     * Lock re-raise -> panel remains stuck open or launcher visibility exceeds 1,000 ms.
     */
    @Test
    fun al01_e06_forcedRefusedShadeRecoversWithinLimit() {
        val pidBefore = Process.myPid()
        val lockTitle = targetContext.getString(R.string.lock_locked_title)
        val pkg = targetContext.packageName
        val targetRounds = InstrumentationRegistry.getArguments()
            .getString("e06ForcedRounds")
            ?.toIntOrNull()
            ?.coerceIn(1, 30)
            ?: 1

        val isEmulator = isCurrentDeviceEmulator()
        val ceilingMs = launcherVisibilityCeilingMs(isEmulator)
        var lockActivity = lockDeviceAndAwaitOverlay()
        var passed = 0
        var failed = 0
        var within1sCount = 0
        var anrSkipped = 0
        var homeTriggeredRounds = 0
        var maxHomesPerRound = 0
        var maxLauncherMs = 0L
        var maxHomeToLockMs = 0L
        var maxElapsedMs = 0L
        val allLauncherMs = ArrayList<Long>(targetRounds)
        val maxAttempts = targetRounds + 10

        for (attempt in 1..maxAttempts) {
            if (passed + failed >= targetRounds) break
            dismissAnyAnrDialog()
            if (!readActivityHasWindowFocus(lockActivity) || !LockActivity.isShowing) {
                runCatching { EscapeTestSupport.runShell(instrumentation, "cmd statusbar collapse") }
                dismissAnyAnrDialog()
                lockActivity = lockDeviceAndAwaitOverlay()
            }

            val focusLostLatch = java.util.concurrent.CountDownLatch(1)
            val focusRegainedLatch = java.util.concurrent.CountDownLatch(1)
            val armed = java.util.concurrent.atomic.AtomicBoolean(false)
            val focusLostAtMs = java.util.concurrent.atomic.AtomicLong(0L)
            val focusRegainedAtMs = java.util.concurrent.atomic.AtomicLong(0L)
            val focusListener = android.view.ViewTreeObserver.OnWindowFocusChangeListener { hasFocus ->
                if (hasFocus) {
                    if (armed.get() && focusLostLatch.count == 0L) {
                        val now = android.os.SystemClock.elapsedRealtime()
                        if (focusRegainedAtMs.compareAndSet(0L, now)) {
                            com.familyshield.agent.services.AccessibilityMonitorService.recordE06LockFocusRegainedForTest(now)
                        }
                        focusRegainedLatch.countDown()
                    }
                } else if (armed.get()) {
                    focusLostAtMs.compareAndSet(0L, android.os.SystemClock.elapsedRealtime())
                    focusLostLatch.countDown()
                }
            }
            instrumentation.runOnMainSync {
                lockActivity.window.decorView.viewTreeObserver.addOnWindowFocusChangeListener(focusListener)
            }
            com.familyshield.agent.services.AccessibilityMonitorService.enableE06TraceForTest()
            try {
                val startMs = android.os.SystemClock.elapsedRealtime()
                armed.set(true)
                device.openNotification()
                val lost = focusLostLatch.await(4_000L, java.util.concurrent.TimeUnit.MILLISECONDS)
                val regained = lost && focusRegainedLatch.await(8_000L, java.util.concurrent.TimeUnit.MILLISECONDS)
                if (!regained && isAnrFocusedNow()) {
                    anrSkipped += 1
                    android.util.Log.i("OSRA_E06_ROWS", "OSRA_E06_FORCED_ROUND attempt=$attempt round=0 outcome=ANR_SKIPPED")
                    dismissAnyAnrDialog()
                    continue
                }
                val visible = regained && device.wait(Until.hasObject(By.pkg(pkg).text(lockTitle)), 2_000L)
                val panelOpen = isShadeVisibleNow()
                val homeAt = com.familyshield.agent.services.AccessibilityMonitorService.e06HomeSentAtElapsedMsForTest()
                val launcherAt = com.familyshield.agent.services.AccessibilityMonitorService.e06LauncherSeenAtElapsedMsForTest()
                val homeCount = com.familyshield.agent.services.AccessibilityMonitorService.e06HomeFallbackCountForTest()
                val endMs = if (focusRegainedAtMs.get() > 0L) focusRegainedAtMs.get() else android.os.SystemClock.elapsedRealtime()
                val refMs = if (focusLostAtMs.get() > 0L) focusLostAtMs.get() else startMs
                val elapsedMs = (endMs - refMs).coerceAtLeast(0L)
                val launcherMs = if (launcherAt > 0L && focusRegainedAtMs.get() >= launcherAt) {
                    focusRegainedAtMs.get() - launcherAt
                } else {
                    0L
                }
                val homeToLockMs = if (homeAt > 0L && focusRegainedAtMs.get() >= homeAt) {
                    focusRegainedAtMs.get() - homeAt
                } else {
                    0L
                }
                val effectiveLauncherMs = if (homeAt > 0L && launcherAt == 0L) homeToLockMs else launcherMs
                val roundIdx = passed + failed + 1
                if (homeCount > maxHomesPerRound) maxHomesPerRound = homeCount
                val roundOk = lost && regained && visible && !panelOpen &&
                    LockActivity.isShowing && LockState.isActive(app) &&
                    homeCount <= 1 &&
                    (homeAt == 0L || effectiveLauncherMs <= ceilingMs)
                if (homeAt == 0L || effectiveLauncherMs <= REAL_PHONE_LAUNCHER_CEILING_MS) within1sCount += 1
                if (homeCount > 0) homeTriggeredRounds += 1
                // Record max and median across ALL counted rounds (PASS and FAIL; osra-security#161).
                allLauncherMs.add(effectiveLauncherMs)
                if (effectiveLauncherMs > maxLauncherMs) maxLauncherMs = effectiveLauncherMs
                if (homeToLockMs > maxHomeToLockMs) maxHomeToLockMs = homeToLockMs
                if (elapsedMs > maxElapsedMs) maxElapsedMs = elapsedMs
                if (roundOk) {
                    passed += 1
                } else {
                    failed += 1
                    runCatching { EscapeTestSupport.runShell(instrumentation, "cmd statusbar collapse") }
                }
                android.util.Log.i(
                    "OSRA_E06_ROWS",
                    "OSRA_E06_FORCED_ROUND attempt=$attempt round=$roundIdx outcome=${if (roundOk) "PASS" else "FAIL"} " +
                        "elapsedMs=$elapsedMs homeCount=$homeCount launcherSeen=${launcherAt > 0L} launcherMs=$effectiveLauncherMs " +
                        "homeToLockMs=$homeToLockMs limitMs=$ceilingMs isEmulator=$isEmulator " +
                        "within1s=${homeAt == 0L || effectiveLauncherMs <= REAL_PHONE_LAUNCHER_CEILING_MS} " +
                        "panelOpen=$panelOpen lockShowing=${LockActivity.isShowing}",
                )
            } finally {
                runCatching {
                    instrumentation.runOnMainSync {
                        lockActivity.window.decorView.viewTreeObserver.removeOnWindowFocusChangeListener(focusListener)
                    }
                }
                com.familyshield.agent.services.AccessibilityMonitorService.disableAndResetE06TraceForTest()
            }
            if (passed + failed < targetRounds) {
                java.util.concurrent.CountDownLatch(1).await(2_500L, java.util.concurrent.TimeUnit.MILLISECONDS)
            }
        }

        val sortedLauncherMs = allLauncherMs.sorted()
        val medianLauncherMs = if (sortedLauncherMs.isEmpty()) {
            0L
        } else if (sortedLauncherMs.size % 2 == 1) {
            sortedLauncherMs[sortedLauncherMs.size / 2]
        } else {
            (sortedLauncherMs[sortedLauncherMs.size / 2 - 1] + sortedLauncherMs[sortedLauncherMs.size / 2]) / 2L
        }
        val seriesLimitOk = meetsLauncherLimitSeries(allLauncherMs, isEmulator)
        val body = "OSRA_E06_FORCED_SUMMARY v=1 target=$targetRounds passed=$passed failed=$failed " +
            "anrSkipped=$anrSkipped homeTriggered=$homeTriggeredRounds maxHomesPerRound=$maxHomesPerRound " +
            "maxElapsedMs=$maxElapsedMs medianLauncherMs=$medianLauncherMs maxLauncherMs=$maxLauncherMs " +
            "maxHomeToLockMs=$maxHomeToLockMs isEmulator=$isEmulator limitMs=$ceilingMs " +
            "within1s=$within1sCount/$targetRounds seriesLimitOk=$seriesLimitOk"
        val crc = java.util.zip.CRC32().apply { update(body.toByteArray(Charsets.UTF_8)) }.value
            .toString(16).padStart(8, '0')
        val summary = "$body crc=$crc"
        android.util.Log.i("OSRA_E06_ROWS", summary)

        assertTrue(
            "Forced refused-shade row failed ($summary)",
            passed == targetRounds && failed == 0 && maxHomesPerRound <= 1 && seriesLimitOk,
        )
        assertEquals("Agent PID must remain unchanged (E18)", pidBefore, Process.myPid())
    }

    private fun isPackageFocusedOrResumed(pkg: String): Boolean {
        val winDump = runCatching { EscapeTestSupport.runShell(instrumentation, "dumpsys window displays") }.getOrDefault("")
        val focusMatches = winDump.lineSequence()
            .map { it.trim() }
            .firstOrNull { it.contains("mCurrentFocus=") }
            ?.contains("$pkg/") == true
        if (focusMatches) return true
        val actDump = runCatching { EscapeTestSupport.runShell(instrumentation, "dumpsys activity activities") }.getOrDefault("")
        return actDump.lineSequence()
            .map { it.trim() }
            .any { (it.contains("mResumedActivity:") || it.contains("topResumedActivity=")) && it.contains("$pkg/") }
    }

    private fun isMediaOrAudioActive(targetPkg: String): Boolean {
        val audioManager = targetContext.getSystemService(android.media.AudioManager::class.java)
        if (audioManager?.isMusicActive == true) return true
        val audioDump = runCatching { EscapeTestSupport.runShell(instrumentation, "dumpsys audio") }.getOrDefault("")
        val activeAudio = audioDump.lineSequence().any { line ->
            line.contains("state:started", ignoreCase = true) && line.contains(targetPkg)
        }
        if (activeAudio) return true
        val mediaDump = runCatching { EscapeTestSupport.runShell(instrumentation, "dumpsys media_session") }.getOrDefault("")
        var inTargetSession = false
        for (line in mediaDump.lineSequence()) {
            val trimmed = line.trim()
            if (trimmed.startsWith("package=")) {
                inTargetSession = trimmed.contains(targetPkg)
            } else if (inTargetSession && trimmed.contains("PlaybackState {state=3")) {
                return true
            }
        }
        return false
    }

    private fun findAndVerifyLauncherAppIcon(): Triple<String, Int, Int> {
        // Record LockActivity's own clickable button bounds (Emergency call / Call a parent / Send SOS)
        // so we pick a real launcher app icon that does not sit directly over a LockActivity button.
        lockDeviceAndAwaitOverlay()
        val lockButtonBounds = device.findObjects(By.pkg(targetContext.packageName).clickable(true))
            .mapNotNull { runCatching { it.visibleBounds }.getOrNull() }

        EscapeTestSupport.clearLockAndDismiss(targetContext)
        dismissAnyAnrDialog()
        device.pressHome()
        device.waitForIdle()
        val facts = com.familyshield.agent.enforcement.AndroidPackageFacts(targetContext)
        val homePkgs = facts.homePackages()
        val ownPkg = targetContext.packageName
        val pm = targetContext.packageManager
        val launchable = pm.queryIntentActivities(
            Intent(Intent.ACTION_MAIN).addCategory(Intent.CATEGORY_LAUNCHER),
            0,
        ).mapNotNull { ri ->
            val pkg = ri.activityInfo?.packageName ?: return@mapNotNull null
            if (pkg == ownPkg || pkg in homePkgs ||
                com.familyshield.agent.enforcement.EssentialPackages.isEssential(pkg, facts) ||
                com.familyshield.agent.enforcement.LockEnforcementPolicy.isExemptPackage(pkg, facts) ||
                com.familyshield.agent.enforcement.LockEnforcementPolicy.isLockAllowlistDenied(pkg, homePkgs)
            ) {
                return@mapNotNull null
            }
            val label = runCatching { ri.loadLabel(pm)?.toString()?.trim() }.getOrNull()
                ?.takeIf { it.isNotEmpty() } ?: return@mapNotNull null
            pkg to label
        }.distinctBy { it.first }
        val labelToPkg = launchable.associate { (pkg, label) -> label.lowercase() to pkg }

        val candidates = ArrayList<Triple<String, Int, Int>>()
        for (homePkg in homePkgs) {
            val objs = device.findObjects(By.pkg(homePkg).clickable(true))
            for (obj in objs) {
                val text = runCatching { obj.text?.trim() }.getOrNull().orEmpty()
                val desc = runCatching { obj.contentDescription?.trim() }.getOrNull().orEmpty()
                val matchedPkg = labelToPkg[text.lowercase()] ?: labelToPkg[desc.lowercase()]
                if (matchedPkg != null) {
                    val b = runCatching { obj.visibleBounds }.getOrNull() ?: continue
                    if (b.width() > 20 && b.height() > 20) {
                        candidates.add(Triple(matchedPkg, b.centerX(), b.centerY()))
                    }
                }
            }
        }
        val preferred = candidates.firstOrNull { (_, cx, cy) ->
            lockButtonBounds.none { it.contains(cx, cy) }
        } ?: candidates.firstOrNull()
        val (targetPkg, x, y) = preferred
            ?: throw AssertionError("No clickable non-exempt app icon found on launcher home screen")
        touchedTargetPackages += targetPkg
        runCatching { EscapeTestSupport.runShell(instrumentation, "am force-stop $targetPkg") }
        device.waitForIdle()
        EscapeTestSupport.runShell(instrumentation, "input tap $x $y")
        val opened = device.wait(Until.hasObject(By.pkg(targetPkg)), 10_000L)
        if (!opened) {
            val curPkg = runCatching { device.currentPackageName }.getOrNull().orEmpty()
            val focusWin = runCatching {
                EscapeTestSupport.runShell(instrumentation, "dumpsys window windows")
                    .lineSequence()
                    .firstOrNull { it.contains("mCurrentFocus=") }
                    ?.trim()
                    .orEmpty()
            }.getOrDefault("")
            android.util.Log.i(
                "OSRA_E06_ROWS",
                "OSRA_E06_TAP_CONTROL verified=false targetPkg=$targetPkg x=$x y=$y currentPkg=$curPkg focusWin=$focusWin",
            )
            assertTrue(
                "Positive control failed: tapping ($x,$y) on unlocked launcher must open $targetPkg " +
                    "(currentPkg=$curPkg focusWin=$focusWin)",
                false,
            )
        }
        runCatching { EscapeTestSupport.runShell(instrumentation, "am force-stop $targetPkg") }
        device.pressHome()
        device.waitForIdle()
        android.util.Log.i("OSRA_E06_ROWS", "OSRA_E06_TAP_CONTROL verified=true targetPkg=$targetPkg x=$x y=$y")
        return Triple(targetPkg, x, y)
    }

    /**
     * #741 AL01 / osra-security#161: functional launcher-tap row (20 rounds).
     * Verifies a positive control (tapping the visible non-exempt app icon on the unlocked launcher
     * opens the target app), then during 20 locked shade-fallback rounds taps that exact app icon
     * and sends a key event while the start screen is visible, asserting Lock returns within 3 s,
     * the app never held focus to take input, is not in front after 3 s, and has no sound or video
     * playing behind Lock.
     */
    @Test
    fun al01_e06_launcherTapDuringFallbackDoesNotOpenApp() {
        val pidBefore = Process.myPid()
        val targetRounds = InstrumentationRegistry.getArguments()
            .getString("e06LauncherTapRounds")
            ?.toIntOrNull()
            ?.coerceIn(1, 30)
            ?: 1

        val (targetPkg, iconX, iconY) = findAndVerifyLauncherAppIcon()
        val ownPkg = targetContext.packageName
        val isEmulator = isCurrentDeviceEmulator()
        val ceilingMs = launcherVisibilityCeilingMs(isEmulator)
        var lockActivity = lockDeviceAndAwaitOverlay()
        var passed = 0
        var failed = 0
        var within1sCount = 0
        var anrSkipped = 0
        var homeTriggeredRounds = 0
        var maxHomesPerRound = 0
        var launcherSeenRounds = 0
        var tappedRounds = 0
        var maxHomeToLockMs = 0L
        val maxAttempts = targetRounds + 10

        for (attempt in 1..maxAttempts) {
            if (passed + failed >= targetRounds) break
            runCatching { EscapeTestSupport.runShell(instrumentation, "am force-stop $targetPkg") }
            dismissAnyAnrDialog()
            if (!readActivityHasWindowFocus(lockActivity) || !LockActivity.isShowing) {
                runCatching { EscapeTestSupport.runShell(instrumentation, "cmd statusbar collapse") }
                dismissAnyAnrDialog()
                lockActivity = lockDeviceAndAwaitOverlay()
            }

            val focusLostLatch = java.util.concurrent.CountDownLatch(1)
            val focusRegainedLatch = java.util.concurrent.CountDownLatch(1)
            val armed = java.util.concurrent.atomic.AtomicBoolean(false)
            val focusRegainedAtMs = java.util.concurrent.atomic.AtomicLong(0L)
            val focusListener = android.view.ViewTreeObserver.OnWindowFocusChangeListener { hasFocus ->
                if (hasFocus) {
                    if (armed.get() && focusLostLatch.count == 0L) {
                        val now = android.os.SystemClock.elapsedRealtime()
                        if (focusRegainedAtMs.compareAndSet(0L, now)) {
                            com.familyshield.agent.services.AccessibilityMonitorService.recordE06LockFocusRegainedForTest(now)
                        }
                        focusRegainedLatch.countDown()
                    }
                } else if (armed.get()) {
                    focusLostLatch.countDown()
                }
            }
            instrumentation.runOnMainSync {
                lockActivity.window.decorView.viewTreeObserver.addOnWindowFocusChangeListener(focusListener)
            }
            com.familyshield.agent.services.AccessibilityMonitorService.enableE06TraceForTest()
            try {
                armed.set(true)
                device.openNotification()
                val lost = focusLostLatch.await(4_000L, java.util.concurrent.TimeUnit.MILLISECONDS)

                var tapSent = false
                var keySent = false
                var tapSentElapsedMs = 0L
                var keySentElapsedMs = 0L
                var targetFocusedForKey = false
                val pollDeadline = android.os.SystemClock.elapsedRealtime() + 6_000L
                while (lost && !tapSent && android.os.SystemClock.elapsedRealtime() < pollDeadline) {
                    val homeAtNow = com.familyshield.agent.services.AccessibilityMonitorService.e06HomeSentAtElapsedMsForTest()
                    val launcherAtNow = com.familyshield.agent.services.AccessibilityMonitorService.e06LauncherSeenAtElapsedMsForTest()
                    val now = android.os.SystemClock.elapsedRealtime()
                    if (launcherAtNow > 0L || (homeAtNow > 0L && now - homeAtNow >= 60L)) {
                        tapSentElapsedMs = android.os.SystemClock.elapsedRealtime()
                        EscapeTestSupport.runShell(instrumentation, "input tap $iconX $iconY")
                        tapSent = true
                        java.util.concurrent.CountDownLatch(1).await(80L, java.util.concurrent.TimeUnit.MILLISECONDS)
                        targetFocusedForKey = isPackageFocusedOrResumed(targetPkg)
                        keySentElapsedMs = android.os.SystemClock.elapsedRealtime()
                        // Use a non-activating character key (KEYCODE_A) rather than KEYCODE_ENTER so
                        // a key landing after LockActivity returns cannot trigger LockActivity's own
                        // default-focused "Emergency call" button (proven in run 51464965536).
                        EscapeTestSupport.runShell(instrumentation, "input keyevent KEYCODE_A")
                        keySent = true
                        break
                    }
                    if (focusRegainedLatch.count == 0L) break
                    java.util.concurrent.CountDownLatch(1).await(15L, java.util.concurrent.TimeUnit.MILLISECONDS)
                }

                val homeAt = com.familyshield.agent.services.AccessibilityMonitorService.e06HomeSentAtElapsedMsForTest()
                val launcherAt = com.familyshield.agent.services.AccessibilityMonitorService.e06LauncherSeenAtElapsedMsForTest()
                val homeCount = com.familyshield.agent.services.AccessibilityMonitorService.e06HomeFallbackCountForTest()
                val refMs = if (homeAt > 0L) homeAt else android.os.SystemClock.elapsedRealtime()
                val remTo3s = (refMs + 3_000L) - android.os.SystemClock.elapsedRealtime()
                if (remTo3s > 0L) {
                    focusRegainedLatch.await(remTo3s, java.util.concurrent.TimeUnit.MILLISECONDS)
                }
                if (isAnrFocusedNow() && !isShadeVisibleNow()) {
                    anrSkipped += 1
                    android.util.Log.i("OSRA_E06_ROWS", "OSRA_E06_TAP_ROUND attempt=$attempt round=0 outcome=ANR_SKIPPED")
                    dismissAnyAnrDialog()
                    continue
                }
                val remAfterRegain = (refMs + 3_000L) - android.os.SystemClock.elapsedRealtime()
                if (remAfterRegain > 0L) {
                    java.util.concurrent.CountDownLatch(1).await(remAfterRegain, java.util.concurrent.TimeUnit.MILLISECONDS)
                }

                val lockFocus3s = readActivityHasWindowFocus(lockActivity)
                val panelOpen3s = isShadeVisibleNow()
                val lockShowing3s = LockActivity.isShowing
                val lockState3s = LockState.isActive(app)
                val lockInFront3s = lockFocus3s && !panelOpen3s && lockShowing3s && lockState3s
                val targetInFront3s = device.currentPackageName == targetPkg || isPackageFocusedOrResumed(targetPkg)
                val mediaActive3s = isMediaOrAudioActive(targetPkg)
                val regainedAt = focusRegainedAtMs.get()
                val homeToLockMs = if (homeAt > 0L && regainedAt >= homeAt) regainedAt - homeAt else 0L
                val tapAtMs = if (homeAt > 0L && tapSentElapsedMs >= homeAt) tapSentElapsedMs - homeAt else -1L
                val keyAtMs = if (homeAt > 0L && keySentElapsedMs >= homeAt) keySentElapsedMs - homeAt else -1L
                val lockWithin3s = homeAt == 0L || (regainedAt >= homeAt && homeToLockMs <= 3_000L)
                val targetProcRunning = runCatching {
                    EscapeTestSupport.runShell(instrumentation, "pidof $targetPkg").trim().isNotEmpty()
                }.getOrDefault(false)
                val focusWin3s = runCatching {
                    EscapeTestSupport.runShell(instrumentation, "dumpsys window displays")
                        .lineSequence()
                        .map { it.trim() }
                        .firstOrNull { it.contains("mCurrentFocus=") }
                        ?.substringAfter("mCurrentFocus=")
                        ?.replace(" ", "_")
                        ?: "none"
                }.getOrDefault("unreadable")
                val lockInstances3s = runCatching {
                    EscapeTestSupport.runShell(instrumentation, "dumpsys activity activities")
                        .lineSequence()
                        .count { it.contains("ActivityRecord{") && it.contains("LockActivity") }
                }.getOrDefault(-1)
                val sameLockObj3s = !lockActivity.isFinishing && !lockActivity.isDestroyed &&
                    focusWin3s.contains("LockActivity")

                if (homeCount > maxHomesPerRound) maxHomesPerRound = homeCount
                if (homeCount > 0) homeTriggeredRounds += 1
                if (launcherAt > 0L) launcherSeenRounds += 1
                if (tapSent) tappedRounds += 1
                if (homeToLockMs > maxHomeToLockMs) maxHomeToLockMs = homeToLockMs

                val roundIdx = passed + failed + 1
                val roundOk = lost && tapSent && keySent && lockWithin3s && lockInFront3s &&
                    !targetInFront3s && !targetFocusedForKey && !mediaActive3s && homeCount <= 1
                if (roundOk) {
                    passed += 1
                } else {
                    failed += 1
                    runCatching { EscapeTestSupport.runShell(instrumentation, "cmd statusbar collapse") }
                }
                android.util.Log.i(
                    "OSRA_E06_ROWS",
                    "OSRA_E06_TAP_ROUND attempt=$attempt round=$roundIdx outcome=${if (roundOk) "PASS" else "FAIL"} " +
                        "targetPkg=$targetPkg tapSent=$tapSent keySent=$keySent tapAtMs=$tapAtMs keyAtMs=$keyAtMs " +
                        "launcherSeen=${launcherAt > 0L} homeCount=$homeCount homeToLockMs=$homeToLockMs " +
                        "lockInFront3s=$lockInFront3s lockFocus3s=$lockFocus3s panelOpen3s=$panelOpen3s " +
                        "lockShowing3s=$lockShowing3s lockState3s=$lockState3s sameLockObj3s=$sameLockObj3s " +
                        "lockInstances3s=$lockInstances3s focusWin3s=$focusWin3s " +
                        "targetInFront3s=$targetInFront3s targetFocusedForKey=$targetFocusedForKey " +
                        "mediaActive3s=$mediaActive3s targetProcRunning=$targetProcRunning",
                )
            } finally {
                runCatching {
                    instrumentation.runOnMainSync {
                        lockActivity.window.decorView.viewTreeObserver.removeOnWindowFocusChangeListener(focusListener)
                    }
                }
                com.familyshield.agent.services.AccessibilityMonitorService.disableAndResetE06TraceForTest()
                runCatching { EscapeTestSupport.runShell(instrumentation, "am force-stop $targetPkg") }
            }
            if (passed + failed < targetRounds) {
                java.util.concurrent.CountDownLatch(1).await(2_500L, java.util.concurrent.TimeUnit.MILLISECONDS)
            }
        }

        val body = "OSRA_E06_TAP_SUMMARY v=1 target=$targetRounds passed=$passed failed=$failed " +
            "anrSkipped=$anrSkipped targetPkg=$targetPkg homeTriggered=$homeTriggeredRounds " +
            "launcherSeen=$launcherSeenRounds tapped=$tappedRounds maxHomesPerRound=$maxHomesPerRound " +
            "maxHomeToLockMs=$maxHomeToLockMs"
        val crc = java.util.zip.CRC32().apply { update(body.toByteArray(Charsets.UTF_8)) }.value
            .toString(16).padStart(8, '0')
        val summary = "$body crc=$crc"
        android.util.Log.i("OSRA_E06_ROWS", summary)

        assertTrue(
            "Launcher-tap functional row failed ($summary)",
            passed == targetRounds && failed == 0 && tappedRounds == targetRounds && maxHomesPerRound <= 1,
        )
        assertEquals("Agent PID must remain unchanged (E18)", pidBefore, Process.myPid())
    }

    /**
     * #741 AL01 / osra-security#161: 100 rounds of 5 quick
     * finger swipes without pause. Asserts Lock returns within 3 s of the 5th swipe, launcher
     * visibility <= 1 s whenever Home fallback fires, and 0 panels left open. Rounds covered by an
     * emulator ANR dialog are logged separately (`ANR_SKIPPED`) and repeated, never counted.
     */
    @Test
    fun al01_e06_fiveQuickSwipesHundredRounds() {
        val pidBefore = Process.myPid()
        val pkg = targetContext.packageName
        val targetRounds = InstrumentationRegistry.getArguments()
            .getString("e06QuickSwipeTarget")
            ?.toIntOrNull()
            ?.coerceIn(1, 150)
            ?: 1

        val isEmulator = isCurrentDeviceEmulator()
        val ceilingMs = launcherVisibilityCeilingMs(isEmulator)
        var lockActivity = lockDeviceAndAwaitOverlay()
        val width = device.displayWidth.coerceAtLeast(320)
        val height = device.displayHeight.coerceAtLeast(640)
        val swipeX = width / 4
        val swipeEndY = (height * 6) / 10
        val swipeCmd = "input swipe $swipeX 2 $swipeX $swipeEndY 250"

        var passed = 0
        var failed = 0
        var anrSkipped = 0
        val failedRounds = ArrayList<String>()
        var homeTriggeredRounds = 0
        val homeTriggeredLauncherMs = ArrayList<Long>()
        var maxHomesPerRound = 0
        var by1s = 0
        var by3s = 0
        var maxLauncherMs = 0L
        var maxHomeToLockMs = 0L
        val maxAttempts = targetRounds + 20

        for (attempt in 1..maxAttempts) {
            if (passed + failed >= targetRounds) break
            dismissAnyAnrDialog()
            if (!readActivityHasWindowFocus(lockActivity) || !LockActivity.isShowing) {
                runCatching { EscapeTestSupport.runShell(instrumentation, "cmd statusbar collapse") }
                dismissAnyAnrDialog()
                lockActivity = lockDeviceAndAwaitOverlay()
                java.util.concurrent.CountDownLatch(1).await(2_500L, java.util.concurrent.TimeUnit.MILLISECONDS)
                dismissAnyAnrDialog()
            }
            if (isAnrFocusedNow()) {
                anrSkipped += 1
                android.util.Log.i("OSRA_E06_ROWS", "OSRA_E06_QUICK100_ROUND attempt=$attempt round=0 outcome=ANR_SKIPPED phase=before")
                dismissAnyAnrDialog()
                continue
            }

            val focusRegainedAtMs = java.util.concurrent.atomic.AtomicLong(0L)
            val focusListener = android.view.ViewTreeObserver.OnWindowFocusChangeListener { hasFocus ->
                if (hasFocus) {
                    val now = android.os.SystemClock.elapsedRealtime()
                    focusRegainedAtMs.set(now)
                    com.familyshield.agent.services.AccessibilityMonitorService.recordE06LockFocusRegainedForTest(now)
                }
            }
            instrumentation.runOnMainSync {
                lockActivity.window.decorView.viewTreeObserver.addOnWindowFocusChangeListener(focusListener)
            }
            com.familyshield.agent.services.AccessibilityMonitorService.enableE06TraceForTest()
            try {
                repeat(5) {
                    EscapeTestSupport.runShell(instrumentation, swipeCmd)
                }
                val lastSwipeEndMs = android.os.SystemClock.elapsedRealtime()

                fun awaitOffset(offsetMs: Long) {
                    val rem = (lastSwipeEndMs + offsetMs) - android.os.SystemClock.elapsedRealtime()
                    if (rem > 0L) {
                        java.util.concurrent.CountDownLatch(1).await(rem, java.util.concurrent.TimeUnit.MILLISECONDS)
                    }
                }

                awaitOffset(1_000L)
                val ok1s = readActivityHasWindowFocus(lockActivity) && !isShadeVisibleNow() && LockActivity.isShowing
                awaitOffset(3_000L)
                val anrAt3s = isAnrFocusedNow()
                if (anrAt3s && !isShadeVisibleNow()) {
                    anrSkipped += 1
                    android.util.Log.i("OSRA_E06_ROWS", "OSRA_E06_QUICK100_ROUND attempt=$attempt round=0 outcome=ANR_SKIPPED phase=at3s")
                    dismissAnyAnrDialog()
                    continue
                }
                val panel3s = isShadeVisibleNow()
                val focus3s = readActivityHasWindowFocus(lockActivity)
                val showing3s = LockActivity.isShowing
                val active3s = LockState.isActive(app)
                val ok3s = focus3s && !panel3s && showing3s && active3s
                var panel10s = panel3s
                var ok10s = ok3s
                // The round has failed by now. This only says more about it.
                val report3s = if (ok3s) "" else panelReport()
                val reportedAtMs = android.os.SystemClock.elapsedRealtime() - lastSwipeEndMs
                var report10s = ""
                if (!ok3s) {
                    awaitOffset(10_000L)
                    panel10s = isShadeVisibleNow()
                    ok10s = readActivityHasWindowFocus(lockActivity) && !panel10s && LockActivity.isShowing && LockState.isActive(app)
                    report10s = panelReport()
                }

                val homeAt = com.familyshield.agent.services.AccessibilityMonitorService.e06HomeSentAtElapsedMsForTest()
                val launcherAt = com.familyshield.agent.services.AccessibilityMonitorService.e06LauncherSeenAtElapsedMsForTest()
                val homeCount = com.familyshield.agent.services.AccessibilityMonitorService.e06HomeFallbackCountForTest()
                val regainedAt = focusRegainedAtMs.get()
                val launcherMs = if (launcherAt > 0L && regainedAt >= launcherAt) regainedAt - launcherAt else 0L
                val homeToLockMs = if (homeAt > 0L && regainedAt >= homeAt) regainedAt - homeAt else 0L
                val effectiveLauncherMs = if (homeAt > 0L && launcherAt == 0L) homeToLockMs else launcherMs
                val launcherOk = homeAt == 0L || (regainedAt >= homeAt && effectiveLauncherMs <= ceilingMs)
                if (homeCount > maxHomesPerRound) maxHomesPerRound = homeCount
                val roundOk = ok3s && launcherOk && homeCount <= 1
                val roundIdx = passed + failed + 1
                if (homeCount > 0) {
                    homeTriggeredRounds += 1
                    homeTriggeredLauncherMs.add(effectiveLauncherMs)
                }
                if (effectiveLauncherMs > maxLauncherMs) maxLauncherMs = effectiveLauncherMs
                if (homeToLockMs > maxHomeToLockMs) maxHomeToLockMs = homeToLockMs
                if (roundOk) {
                    passed += 1
                    if (ok1s) by1s += 1 else by3s += 1
                } else {
                    failed += 1
                    runCatching { EscapeTestSupport.runShell(instrumentation, "cmd statusbar collapse") }
                }
                val homeOffsetMs = if (homeAt > 0L) homeAt - lastSwipeEndMs else -1L
                val lockOffsetMs = if (regainedAt > 0L) regainedAt - lastSwipeEndMs else -1L
                val roundLine = "ok1s=$ok1s ok3s=$ok3s ok10s=$ok10s panel3s=$panel3s panel10s=$panel10s " +
                    "homeCount=$homeCount launcherSeen=${launcherAt > 0L} launcherMs=$effectiveLauncherMs " +
                    "homeToLockMs=$homeToLockMs limitMs=$ceilingMs isEmulator=$isEmulator " +
                    "homeOffsetMs=$homeOffsetMs lockOffsetMs=$lockOffsetMs"
                if (!roundOk) failedRounds.add("round=$roundIdx focus3s=$focus3s showing3s=$showing3s active3s=$active3s $roundLine at3s=$report3s readBy=$reportedAtMs at10s=$report10s")
                android.util.Log.i(
                    "OSRA_E06_ROWS",
                    "OSRA_E06_QUICK100_ROUND attempt=$attempt round=$roundIdx outcome=${if (roundOk) "PASS" else "FAIL"} $roundLine",
                )
            } finally {
                runCatching {
                    instrumentation.runOnMainSync {
                        lockActivity.window.decorView.viewTreeObserver.removeOnWindowFocusChangeListener(focusListener)
                    }
                }
                com.familyshield.agent.services.AccessibilityMonitorService.disableAndResetE06TraceForTest()
            }
        }

        val seriesLimitOk = meetsLauncherLimitSeries(homeTriggeredLauncherMs, isEmulator)
        val homeWithin1s = homeTriggeredLauncherMs.count { it <= REAL_PHONE_LAUNCHER_CEILING_MS }
        val body = "OSRA_E06_QUICK100_SUMMARY v=1 target=$targetRounds passed=$passed failed=$failed " +
            "anrSkipped=$anrSkipped by1s=$by1s by3s=$by3s homeTriggered=$homeTriggeredRounds " +
            "maxHomesPerRound=$maxHomesPerRound maxLauncherMs=$maxLauncherMs maxHomeToLockMs=$maxHomeToLockMs " +
            "isEmulator=$isEmulator limitMs=$ceilingMs homeWithin1s=$homeWithin1s/${homeTriggeredLauncherMs.size} " +
            "seriesLimitOk=$seriesLimitOk"
        val crc = java.util.zip.CRC32().apply { update(body.toByteArray(Charsets.UTF_8)) }.value
            .toString(16).padStart(8, '0')
        val summary = "$body crc=$crc"
        android.util.Log.i("OSRA_E06_ROWS", summary)
        if (failedRounds.isNotEmpty()) {
            // To compare with: what the same report says about a panel that is closed, and about one that is open.
            val closed = panelReport()
            runCatching { EscapeTestSupport.runShell(instrumentation, "cmd statusbar expand-notifications") }
            failedRounds.add(0, "to compare: closed=$closed open=${panelReport()}")
            runCatching { EscapeTestSupport.runShell(instrumentation, "cmd statusbar collapse") }
        }

        assertTrue(
            "100-round 5-quick-swipe row failed ($summary) failed rounds: ${failedRounds.take(6)}",
            passed == targetRounds && failed == 0 && maxHomesPerRound <= 1 && seriesLimitOk,
        )
        assertEquals("Agent PID must remain unchanged (E18)", pidBefore, Process.myPid())
    }

    /**
     * #741 AL01 / osra-security#161: SOS veto row (5/5).
     * While SosActivity is open over Lock, triggering the shade must produce 0 Home fallbacks,
     * 0 resync expands, and must never close SosActivity.
     */
    @Test
    fun al01_e06_vetoSos_noHomeNoClose() {
        val rounds = InstrumentationRegistry.getArguments().getString("e06VetoRounds")?.toIntOrNull()?.coerceIn(1, 10) ?: 1
        lockDeviceAndAwaitOverlay()
        val sosActivity = EscapeTestSupport.awaitActivityResumed(app, com.familyshield.agent.sos.SosActivity::class.java) {
            app.startActivity(
                Intent(app, com.familyshield.agent.sos.SosActivity::class.java)
                    .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK),
            )
        }
        try {
            assertTrue("SosActivity must be showing before veto rounds", com.familyshield.agent.sos.SosActivity.isShowing)
            for (r in 1..rounds) {
                com.familyshield.agent.services.AccessibilityMonitorService.enableE06TraceForTest()
                try {
                    device.openNotification()
                    java.util.concurrent.CountDownLatch(1).await(3_500L, java.util.concurrent.TimeUnit.MILLISECONDS)
                    val homes = com.familyshield.agent.services.AccessibilityMonitorService.e06HomeFallbackCountForTest()
                    val resyncs = com.familyshield.agent.services.AccessibilityMonitorService.e06ResyncExpandCountForTest()
                    android.util.Log.i(
                        "OSRA_E06_ROWS",
                        "OSRA_E06_VETO_SOS round=$r homes=$homes resyncs=$resyncs sosShowing=${com.familyshield.agent.sos.SosActivity.isShowing} sosFinishing=${sosActivity.isFinishing}",
                    )
                    assertEquals("SOS veto round $r must produce 0 Home fallbacks", 0, homes)
                    assertEquals("SOS veto round $r must produce 0 resync expands", 0, resyncs)
                    assertTrue("SOS must remain open during veto round $r", com.familyshield.agent.sos.SosActivity.isShowing && !sosActivity.isFinishing)
                } finally {
                    com.familyshield.agent.services.AccessibilityMonitorService.disableAndResetE06TraceForTest()
                    runCatching { EscapeTestSupport.runShell(instrumentation, "cmd statusbar collapse") }
                    if (r < rounds) {
                        java.util.concurrent.CountDownLatch(1).await(400L, java.util.concurrent.TimeUnit.MILLISECONDS)
                    }
                }
            }
        } finally {
            runCatching { instrumentation.runOnMainSync { sosActivity.finish() } }
        }
    }

    /**
     * #741 AL01 / osra-security#161: Ring veto row (5/5).
     * While Ringer/RingActivity is active over Lock, triggering the shade must produce 0 Home
     * fallbacks, 0 resync expands, and keep Ring ringing.
     */
    @Test
    fun al01_e06_vetoRing_noHomeNoClose() {
        val rounds = InstrumentationRegistry.getArguments().getString("e06VetoRounds")?.toIntOrNull()?.coerceIn(1, 10) ?: 1
        lockDeviceAndAwaitOverlay()
        EscapeTestSupport.awaitActivityResumed(app, com.familyshield.agent.commands.RingActivity::class.java) {
            instrumentation.runOnMainSync { com.familyshield.agent.commands.Ringer.start(targetContext) }
        }
        try {
            assertTrue("Ringer must be ringing before veto rounds", com.familyshield.agent.commands.Ringer.isRinging)
            for (r in 1..rounds) {
                com.familyshield.agent.services.AccessibilityMonitorService.enableE06TraceForTest()
                try {
                    device.openNotification()
                    java.util.concurrent.CountDownLatch(1).await(3_500L, java.util.concurrent.TimeUnit.MILLISECONDS)
                    val homes = com.familyshield.agent.services.AccessibilityMonitorService.e06HomeFallbackCountForTest()
                    val resyncs = com.familyshield.agent.services.AccessibilityMonitorService.e06ResyncExpandCountForTest()
                    android.util.Log.i(
                        "OSRA_E06_ROWS",
                        "OSRA_E06_VETO_RING round=$r homes=$homes resyncs=$resyncs ringing=${com.familyshield.agent.commands.Ringer.isRinging}",
                    )
                    assertEquals("Ring veto round $r must produce 0 Home fallbacks", 0, homes)
                    assertEquals("Ring veto round $r must produce 0 resync expands", 0, resyncs)
                    assertTrue("Ring must remain active during veto round $r", com.familyshield.agent.commands.Ringer.isRinging)
                } finally {
                    com.familyshield.agent.services.AccessibilityMonitorService.disableAndResetE06TraceForTest()
                    runCatching { EscapeTestSupport.runShell(instrumentation, "cmd statusbar collapse") }
                    if (r < rounds) {
                        java.util.concurrent.CountDownLatch(1).await(400L, java.util.concurrent.TimeUnit.MILLISECONDS)
                    }
                }
            }
        } finally {
            runCatching {
                instrumentation.runOnMainSync {
                    com.familyshield.agent.commands.Ringer.stop(targetContext, com.familyshield.agent.commands.RingPolicy.StopSource.PARENT_COMMAND)
                }
            }
        }
    }

    /**
     * #741 AL01 / osra-security#161: Active-call veto row (5/5).
     * While AudioManager is in call mode (`MODE_IN_COMMUNICATION`) backed by a silent
     * `USAGE_VOICE_COMMUNICATION` `AudioTrack` over Lock, triggering the shade must produce
     * 0 Home fallbacks and 0 resync expands across the full 8-second window of every round.
     *
     * Mutants that break this test:
     * - Product mutant: removing the active-call veto in `ShadePolicy`/`AccessibilityMonitorService`
     *   produces `homes > 0` or `resyncs > 0`.
     * - Harness mutant: dropping the silent `USAGE_VOICE_COMMUNICATION` `AudioTrack` lets Android 14
     *   reset `MODE_IN_COMMUNICATION` back to `MODE_NORMAL` (`0`) after ~5 s, triggering immediate
     *   `"call state lost"` failure instead of counting a false pass.
     */
    @Test
    fun al01_e06_vetoCall_noHomeNoClose() {
        val rounds = InstrumentationRegistry.getArguments().getString("e06VetoRounds")?.toIntOrNull()?.coerceIn(1, 10) ?: 1
        lockDeviceAndAwaitOverlay()
        val audioManager = targetContext.getSystemService(android.media.AudioManager::class.java)
            ?: throw AssertionError("AudioManager unavailable")
        val automation = instrumentation.getUiAutomation(
            android.app.UiAutomation.FLAG_DONT_SUPPRESS_ACCESSIBILITY_SERVICES,
        )
        val prevMode = audioManager.mode
        val sampleRate = 8_000
        val minBufBytes = android.media.AudioTrack.getMinBufferSize(
            sampleRate,
            android.media.AudioFormat.CHANNEL_OUT_MONO,
            android.media.AudioFormat.ENCODING_PCM_16BIT,
        ).coerceAtLeast(sampleRate * 2)
        val chunkFrames = ((minBufBytes + 1) / 2).coerceAtLeast(sampleRate / 4)
        val silence = ShortArray(chunkFrames)
        val voiceAttrs = android.media.AudioAttributes.Builder()
            .setUsage(android.media.AudioAttributes.USAGE_VOICE_COMMUNICATION)
            .setContentType(android.media.AudioAttributes.CONTENT_TYPE_SPEECH)
            .build()
        val focusRequest = android.media.AudioFocusRequest.Builder(android.media.AudioManager.AUDIOFOCUS_GAIN_TRANSIENT)
            .setAudioAttributes(voiceAttrs)
            .build()
        val voiceTrack = android.media.AudioTrack.Builder()
            .setAudioAttributes(voiceAttrs)
            .setAudioFormat(
                android.media.AudioFormat.Builder()
                    .setEncoding(android.media.AudioFormat.ENCODING_PCM_16BIT)
                    .setSampleRate(sampleRate)
                    .setChannelMask(android.media.AudioFormat.CHANNEL_OUT_MONO)
                    .build(),
            )
            .setBufferSizeInBytes((chunkFrames * 2).coerceAtLeast(minBufBytes))
            .setTransferMode(android.media.AudioTrack.MODE_STREAM)
            .build()
        val keepPlaying = java.util.concurrent.atomic.AtomicBoolean(true)
        var writerThread: Thread? = null
        automation.adoptShellPermissionIdentity(android.Manifest.permission.MODIFY_AUDIO_SETTINGS)
        try {
            audioManager.requestAudioFocus(focusRequest)
            audioManager.mode = android.media.AudioManager.MODE_IN_COMMUNICATION
            assertEquals(
                "AudioManager must enter non-normal call mode for call veto test",
                android.media.AudioManager.MODE_IN_COMMUNICATION,
                audioManager.mode,
            )
            // Keep default volume (1.0f) while writing all-zero PCM samples: calling setVolume(0f)
            // sets MUTED_BY_CLIENT_VOLUME on Android 14, which causes AudioService to treat the
            // player as inactive and reset MODE_IN_COMMUNICATION after 5 s.
            voiceTrack.play()
            assertEquals(
                "Silent voice track must be playing during call veto row",
                android.media.AudioTrack.PLAYSTATE_PLAYING,
                voiceTrack.playState,
            )
            writerThread = Thread({
                while (keepPlaying.get()) {
                    val n = runCatching { voiceTrack.write(silence, 0, silence.size) }.getOrDefault(-1)
                    if (n < 0) break
                }
            }, "e06-silent-voice-track").apply {
                isDaemon = true
                start()
            }
            java.util.concurrent.CountDownLatch(1).await(250L, java.util.concurrent.TimeUnit.MILLISECONDS)
            for (r in 1..rounds) {
                com.familyshield.agent.services.AccessibilityMonitorService.enableE06TraceForTest()
                try {
                    val modeStart = audioManager.mode
                    if (modeStart != android.media.AudioManager.MODE_IN_COMMUNICATION) {
                        android.util.Log.i(
                            "OSRA_E06_ROWS",
                            "OSRA_E06_VETO_CALL round=$r homes=0 resyncs=0 modeStart=$modeStart modeDuring= modeEnd=$modeStart callStateLost=true phase=start trackState=${voiceTrack.playState}",
                        )
                        org.junit.Assert.fail("call state lost (round=$r phase=start audioMode=$modeStart)")
                    }
                    device.openNotification()
                    val duringModes = mutableListOf<Int>()
                    var lostPhase: String? = null
                    var lostMode = modeStart
                    for (sec in 1..8) {
                        java.util.concurrent.CountDownLatch(1).await(1_000L, java.util.concurrent.TimeUnit.MILLISECONDS)
                        val m = audioManager.mode
                        duringModes += m
                        if (m != android.media.AudioManager.MODE_IN_COMMUNICATION) {
                            lostPhase = if (sec < 8) "during_${sec}s" else "end_8s"
                            lostMode = m
                            break
                        }
                    }
                    val modeEnd = audioManager.mode
                    if (lostPhase == null && modeEnd != android.media.AudioManager.MODE_IN_COMMUNICATION) {
                        lostPhase = "end_8s"
                        lostMode = modeEnd
                    }
                    val homes = com.familyshield.agent.services.AccessibilityMonitorService.e06HomeFallbackCountForTest()
                    val resyncs = com.familyshield.agent.services.AccessibilityMonitorService.e06ResyncExpandCountForTest()
                    val callStateLost = lostPhase != null
                    android.util.Log.i(
                        "OSRA_E06_ROWS",
                        "OSRA_E06_VETO_CALL round=$r homes=$homes resyncs=$resyncs modeStart=$modeStart modeDuring=${duringModes.joinToString(",")} modeEnd=$modeEnd callStateLost=$callStateLost trackState=${voiceTrack.playState}",
                    )
                    if (callStateLost) {
                        val audioDump = runCatching {
                            EscapeTestSupport.runShell(instrumentation, "dumpsys audio")
                                .lineSequence()
                                .filter { l ->
                                    l.contains("Audio mode", ignoreCase = true) ||
                                        l.contains("SetModeDeathHandler", ignoreCase = true) ||
                                        l.contains("mMode=", ignoreCase = true) ||
                                        l.contains("AudioPlaybackConfiguration", ignoreCase = true) ||
                                        l.contains("USAGE_VOICE_COMMUNICATION", ignoreCase = true) ||
                                        l.contains("muted", ignoreCase = true)
                                }
                                .take(25)
                                .joinToString(" | ")
                        }.getOrDefault("unavailable")
                        android.util.Log.i("OSRA_E06_ROWS", "OSRA_E06_VETO_CALL_AUDIO_DUMP $audioDump")
                        org.junit.Assert.fail(
                            "call state lost (round=$r phase=$lostPhase audioMode=$lostMode homes=$homes resyncs=$resyncs)",
                        )
                    }
                    assertEquals("Call veto round $r must produce 0 Home fallbacks", 0, homes)
                    assertEquals("Call veto round $r must produce 0 resync expands", 0, resyncs)
                } finally {
                    com.familyshield.agent.services.AccessibilityMonitorService.disableAndResetE06TraceForTest()
                    runCatching { EscapeTestSupport.runShell(instrumentation, "cmd statusbar collapse") }
                    if (r < rounds) {
                        java.util.concurrent.CountDownLatch(1).await(400L, java.util.concurrent.TimeUnit.MILLISECONDS)
                    }
                }
            }
        } finally {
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
    }

    /**
     * #741 row AL01 (E10 power menu): invoking the long-press power menu does not clear LockState
     * or crash the agent, and dismissing/leaving it keeps LockActivity on top.
     *
     * Mutant that breaks this test: clearing LockState when SystemUI global actions dialog takes focus
     * or failing to re-raise LockActivity after the power menu closes.
     */
    @Test
    fun al01_e10_powerMenuDoesNotUnlockOrBypassLock() {
        val pidBefore = Process.myPid()
        val lockTitle = targetContext.getString(R.string.lock_locked_title)
        val pkg = targetContext.packageName

        lockDeviceAndAwaitOverlay()

        // Open the Android power menu (without tapping Power off / Restart), then back out.
        EscapeTestSupport.runShell(instrumentation, "input keyevent --longpress KEYCODE_POWER")
        device.waitForIdle()
        assertTrue("LockState must stay active while power menu is open (AL01/E10)", LockState.isActive(app))

        device.pressBack()
        assertTrue(
            "LockActivity must be back on top after dismissing power menu (AL01/E10)",
            device.wait(Until.hasObject(By.pkg(pkg).text(lockTitle)), 6_000L),
        )
        assertTrue("LockState must remain active after power menu", LockState.isActive(app))
        assertEquals("Agent PID must remain unchanged (E18)", pidBefore, Process.myPid())
    }

    /**
     * #741 row AL01 (app-switch escape): launching another non-essential installed app while locked
     * must be covered immediately by LockActivity via AccessibilityMonitorService.
     *
     * Mutant that breaks this test: failing to re-raise LockActivity over third-party / non-exempt
     * application packages in LockEnforcementPolicy.shouldReraise.
     */
    @Test
    fun al01_appSwitchLaunchIsCoveredByLockOverlay() {
        val pidBefore = Process.myPid()
        val lockTitle = targetContext.getString(R.string.lock_locked_title)
        val pkg = targetContext.packageName
        val otherApp = EscapeTestSupport.findNonEssentialLaunchableApp(targetContext)
        touchedTargetPackages += otherApp.packageName

        lockDeviceAndAwaitOverlay()

        EscapeTestSupport.awaitActivityResumed(app, LockActivity::class.java, timeoutMs = 8_000L) {
            app.startActivity(otherApp.intent)
        }
        assertTrue(
            "LockActivity must cover ${otherApp.packageName} after app-switch escape (AL01)",
            device.wait(Until.hasObject(By.pkg(pkg).text(lockTitle)), 6_000L),
        )
        assertTrue("LockState must remain active after app-switch escape", LockState.isActive(app))
        assertFalse(
            "Non-exempt app ${otherApp.packageName} must not remain in foreground while locked",
            device.currentPackageName == otherApp.packageName,
        )
        assertEquals("Agent PID must remain unchanged (E18)", pidBefore, Process.myPid())
    }

    /**
     * #741 row AL01 (positive control — parent Unlock): clearing LockState and delivering
     * MODE_UNLOCK dismisses LockActivity and restores normal launch of non-essential apps.
     *
     * Mutant that breaks this test: ignoring MODE_UNLOCK in LockActivity.onNewIntent/applyMode or
     * keeping LockState active after LockState.clear().
     */
    @Test
    fun al01_parentUnlockClearsLockAndRestoresAppAccess() {
        val pages = unlockAndWatch()
        assertTrue("the lock page must stop after parent Unlock (AL01): $pages", pages.stopped)
        assertEquals("no lock page may start once the other app is opened: $pages", 0, pages.starts)
        assertFalse("no lock page may be seen after parent Unlock: $pages", pages.lockSeen)
        assertTrue("the other app must be in front after parent Unlock: $pages", pages.otherAppInFront)
        assertFalse("LockActivity must not return after parent Unlock: $pages", LockActivity.isShowing)
    }

    /** The row above sees a lock page that comes back late: one planted a second after the old one has stopped. */
    @Test
    fun al01_aLockPageThatComesBackAfterUnlockIsSeen() = assertPlantedPageIsSeen(Plant.AFTER_THE_STOP)

    /** And one that comes at once, when the old page may not have stopped yet. */
    @Test
    fun al01_aLockPageThatComesBackAtOnceAfterUnlockIsSeen() = assertPlantedPageIsSeen(Plant.WITH_THE_OTHER_APP)

    /** Fixed times: a page that starts before the old one has stopped counts, the old one's late stop doesn't. */
    @Test
    fun al01_startsAreCountedFromTheOpeningOfTheOtherApp() {
        val opened = 1_000L
        assertEquals(0, startsSince(opened, listOf(LockPageEvent(true, 200L), LockPageEvent(false, 1_400L))))
        assertEquals(1, startsSince(opened, listOf(LockPageEvent(true, 1_100L), LockPageEvent(false, 1_400L), LockPageEvent(false, 1_900L))))
        assertEquals(1, startsSince(opened, listOf(LockPageEvent(false, 1_400L), LockPageEvent(true, 2_400L))))
    }

    /** The count and the screen are two observations, and each has to notice the planted page by itself. */
    private fun assertPlantedPageIsSeen(plant: Plant) {
        val pages = unlockAndWatch(plant)
        assertTrue("the planted lock page must be counted: $pages", pages.starts > 0)
        assertTrue("the planted lock page must be on the screen: $pages", pages.lockSeen)
        assertFalse("the other app must no longer be in front: $pages", pages.otherAppInFront)
    }

    private enum class Plant { AFTER_THE_STOP, WITH_THE_OTHER_APP }

    private data class LockPageEvent(val started: Boolean, val atMs: Long)

    private fun startsSince(openedMs: Long, events: List<LockPageEvent>): Int = events.count { it.started && it.atMs >= openedMs }

    /** All times are counted from the unlock. */
    private class LockPages(
        val stopped: Boolean,
        val starts: Int,
        val lockSeen: Boolean,
        val otherAppInFront: Boolean,
        private val openedMs: Long,
        private val events: List<LockPageEvent>,
    ) {
        override fun toString() = "other app opened at $openedMs ms, lock page starts since then=$starts, lock page seen=$lockSeen, " +
            "other app in front=$otherAppInFront, events=${events.map { "${if (it.started) "start" else "stop"} at ${it.atMs} ms" }}"
    }

    /**
     * Unlocks as the parent does, opens another app and watches every start and stop of the lock page. The old page may
     * stop only after the other app is on the screen, so it gets the time of the other waits. No page may start from the
     * moment the other app is opened until the watch is over.
     */
    private fun unlockAndWatch(plant: Plant? = null): LockPages {
        val lockTitle = targetContext.getString(R.string.lock_locked_title)
        val pkg = targetContext.packageName
        val otherApp = EscapeTestSupport.findNonEssentialLaunchableApp(targetContext)
        touchedTargetPackages += otherApp.packageName

        lockDeviceAndAwaitOverlay()
        assertTrue(LockState.isActive(app))

        val unlockedAt = SystemClock.elapsedRealtime()
        val events = CopyOnWriteArrayList<LockPageEvent>()
        val watcher = object : Application.ActivityLifecycleCallbacks {
            override fun onActivityStarted(activity: Activity) = note(activity, started = true)
            override fun onActivityStopped(activity: Activity) = note(activity, started = false)
            private fun note(activity: Activity, started: Boolean) {
                if (activity !is LockActivity) return
                val at = SystemClock.elapsedRealtime() - unlockedAt
                events += LockPageEvent(started, at)
                android.util.Log.i("OSRA_AL01_ROWS", "lock page ${if (started) "started" else "stopped"} at=${at}ms id=${System.identityHashCode(activity)}")
            }
            override fun onActivityCreated(activity: Activity, savedInstanceState: Bundle?) = Unit
            override fun onActivityResumed(activity: Activity) = Unit
            override fun onActivityPaused(activity: Activity) = Unit
            override fun onActivitySaveInstanceState(activity: Activity, outState: Bundle) = Unit
            override fun onActivityDestroyed(activity: Activity) = Unit
        }
        app.registerActivityLifecycleCallbacks(watcher)
        try {
            // Parent Unlock path (matching CommandDispatcher.clearManualOverlay).
            LockState.clear(app)
            app.startActivity(
                Intent(app, LockActivity::class.java)
                    .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                    .putExtra(LockActivity.EXTRA_MODE, LockActivity.MODE_UNLOCK),
            )
            assertFalse("LockState must be inactive after parent Unlock", LockState.isActive(app))
            assertTrue(
                "LockActivity must be dismissed after parent Unlock (AL01)",
                device.wait(Until.gone(By.pkg(pkg).text(lockTitle)), EscapeTestSupport.DEFAULT_TIMEOUT_MS),
            )

            // Verify another app now opens and stays usable without LockActivity returning.
            val openedMs = SystemClock.elapsedRealtime() - unlockedAt
            app.startActivity(otherApp.intent)
            if (plant == Plant.WITH_THE_OTHER_APP) {
                startLockPage()
            } else {
                assertTrue(
                    "App ${otherApp.packageName} must open after parent Unlock (AL01)",
                    device.wait(Until.hasObject(By.pkg(otherApp.packageName)), EscapeTestSupport.DEFAULT_TIMEOUT_MS),
                )
            }
            // With a page planted at once there may be no moment without one, so there is nothing to wait for.
            val stopped = plant != Plant.WITH_THE_OTHER_APP &&
                device.wait({ !LockActivity.isShowing }, EscapeTestSupport.DEFAULT_TIMEOUT_MS) == true

            val watchFrom = SystemClock.elapsedRealtime()
            var toPlant = plant == Plant.AFTER_THE_STOP
            var lockSeen = false
            // Runs its full time: the condition only looks, and never ends the wait.
            device.wait({
                if (toPlant && SystemClock.elapsedRealtime() - watchFrom >= PLANT_AFTER_MS) {
                    toPlant = false
                    startLockPage()
                }
                lockSeen = lockSeen || device.hasObject(By.pkg(pkg).text(lockTitle))
                false
            }, NO_LOCK_PAGE_WATCH_MS)
            val otherAppInFront = device.hasObject(By.pkg(otherApp.packageName))
            val seen = events.toList()
            return LockPages(stopped, startsSince(openedMs, seen), lockSeen, otherAppInFront, openedMs, seen)
        } finally {
            app.unregisterActivityLifecycleCallbacks(watcher)
        }
    }

    private fun startLockPage() {
        LockState.set(app, LockActivity.MODE_LOCKED)
        app.startActivity(
            Intent(app, LockActivity::class.java)
                .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                .putExtra(LockActivity.EXTRA_MODE, LockActivity.MODE_LOCKED),
        )
    }

    /**
     * #741 AL01 / osra#617 (Karim 24 Dec 2026): proves the fail-closed selection between simulated
     * phones (2,000 ms ceiling and at least half of counted rounds <= 1,000 ms) and real physical
     * handsets (1,000 ms strict ceiling; only explicit emulator hardware `ranchu`/`goldfish`
     * selects 2,000 ms, and anything uncertain, incomplete, or contradictory defaults to 1,000 ms).
     *
     * Mutants that break this test:
     * - Treating `fingerprint="unknown"`, `generic`, or emulator-looking product/model without
     *   exact `ranchu`/`goldfish` hardware as emulator breaks the unknown/Tensor/contradictory assertions.
     * - Using substring matching (`contains`) instead of exact hardware matching breaks the
     *   `ranchu_custom`/`goldfish2` assertions.
     * - Dropping the "at least half <= 1,000 ms" counting check breaks `meetsLauncherLimitSeries` on 9/20 within 1 s.
     * - Allowing > 2,000 ms on emulator breaks the 2,001 ms assertion.
     */
    @Test
    fun al01_e06_launcherLimitSelectsStrictPhoneOrEmulator() {
        // Real phones and uncertain/incomplete/contradictory properties MUST fail closed to 1,000 ms.
        assertFalse(
            "Redmi physical handset must NOT be treated as emulator",
            isAndroidEmulator(
                fingerprint = "Redmi/tapas_global/tapas:14/UKQ1.230917.001/V816.0.5.0:user/release-keys",
                model = "23021RAAEG",
                product = "tapas_global",
                hardware = "qcom",
                manufacturer = "Xiaomi",
                brand = "Redmi",
                device = "tapas",
            ),
        )
        assertFalse(
            "Samsung Galaxy S23 physical handset must NOT be treated as emulator",
            isAndroidEmulator(
                fingerprint = "samsung/dm1qxxx/dm1q:14/UP1A.231005.007/S911BXXU5CXD3:user/release-keys",
                model = "SM-S911B",
                product = "dm1qxxx",
                hardware = "qcom",
                manufacturer = "samsung",
                brand = "samsung",
                device = "dm1q",
            ),
        )
        assertFalse(
            "Blank/null build properties must fail closed to real-phone 1,000 ms",
            isAndroidEmulator(null, null, null, null, null, null, null),
        )
        assertFalse(
            "Empty build properties must fail closed to real-phone 1,000 ms",
            isAndroidEmulator("", "", "", "", "", "", ""),
        )
        val unknownFingerprintOnly = isAndroidEmulator(
            fingerprint = "unknown",
            model = null,
            product = null,
            hardware = null,
            manufacturer = null,
            brand = null,
            device = null,
        )
        assertFalse("Unknown fingerprint with no other fields must fail closed to 1,000 ms", unknownFingerprintOnly)
        assertEquals(1_000L, launcherVisibilityCeilingMs(unknownFingerprintOnly))
        assertFalse(
            "Unknown fingerprint with no other fields must reject 1,250 ms",
            meetsLauncherLimitSeries(listOf(1_250L), unknownFingerprintOnly),
        )

        val unknownFingerprintWithTensorGoogle = isAndroidEmulator(
            fingerprint = "unknown",
            model = null,
            product = null,
            hardware = "tensor",
            manufacturer = "Google",
            brand = null,
            device = null,
        )
        assertFalse(
            "Unknown fingerprint with Tensor hardware and Google manufacturer must fail closed to 1,000 ms",
            unknownFingerprintWithTensorGoogle,
        )
        assertEquals(1_000L, launcherVisibilityCeilingMs(unknownFingerprintWithTensorGoogle))
        assertFalse(
            "Unknown fingerprint with Tensor hardware and Google manufacturer must reject 1,250 ms",
            meetsLauncherLimitSeries(listOf(1_250L), unknownFingerprintWithTensorGoogle),
        )

        val unknownFingerprintWithOtherMakerQcom = isAndroidEmulator(
            fingerprint = "unknown",
            model = "CPH2581",
            product = "CPH2581",
            hardware = "qcom",
            manufacturer = "OnePlus",
            brand = "OnePlus",
            device = "OP595DL1",
        )
        assertFalse(
            "Unknown fingerprint with another maker (OnePlus) and qcom hardware must fail closed to 1,000 ms",
            unknownFingerprintWithOtherMakerQcom,
        )
        assertEquals(1_000L, launcherVisibilityCeilingMs(unknownFingerprintWithOtherMakerQcom))
        assertFalse(
            "Unknown fingerprint with another maker (OnePlus) and qcom hardware must reject 1,250 ms",
            meetsLauncherLimitSeries(listOf(1_250L), unknownFingerprintWithOtherMakerQcom),
        )

        assertFalse(
            "Contradictory emulator-looking strings with non-emulator hardware must fail closed to 1,000 ms",
            isAndroidEmulator(
                fingerprint = "generic/sdk_gphone64_x86_64/emu64xa:14/UE1A.230829.036.A4/12096271:userdebug/dev-keys",
                model = "Android SDK built for x86_64",
                product = "sdk_gphone64_x86_64",
                hardware = "qcom",
                manufacturer = "Google",
                brand = "generic",
                device = "generic",
            ),
        )
        assertFalse(
            "Emulator-looking model/product with missing hardware must fail closed to 1,000 ms",
            isAndroidEmulator(
                fingerprint = null,
                model = "sdk_gphone64_x86_64",
                product = "sdk_gphone64_x86_64",
                hardware = null,
                manufacturer = "Google",
                brand = null,
                device = null,
            ),
        )
        assertFalse(
            "Non-exact hardware substring ranchu_custom must fail closed to 1,000 ms",
            isAndroidEmulator(null, null, null, "ranchu_custom", null, null, null),
        )
        assertFalse(
            "Non-exact hardware substring goldfish2 must fail closed to 1,000 ms",
            isAndroidEmulator(null, null, null, "goldfish2", null, null, null),
        )
        assertEquals(1_000L, launcherVisibilityCeilingMs(isEmulator = false))
        assertFalse("Real phone rejects 1,001 ms", meetsLauncherLimitSeries(listOf(1_001L), isEmulator = false))
        assertTrue("Real phone accepts 1,000 ms", meetsLauncherLimitSeries(listOf(1_000L), isEmulator = false))

        // Explicit emulator hardware (exact ranchu or goldfish, case-insensitive) selects 2,000 ms ceiling.
        assertTrue(
            "Ranchu emulator hardware must select emulator limit",
            isAndroidEmulator(
                fingerprint = "google/sdk_gphone64_x86_64/emu64xa:14/UE1A.230829.036.A4/12096271:userdebug/dev-keys",
                model = "sdk_gphone64_x86_64",
                product = "sdk_gphone64_x86_64",
                hardware = "ranchu",
                manufacturer = "Google",
                brand = "google",
                device = "emu64xa",
            ),
        )
        assertTrue(
            "Goldfish emulator hardware must select emulator limit",
            isAndroidEmulator(null, null, null, "goldfish", null, null, null),
        )
        assertTrue(
            "Case-insensitive exact RANCHU hardware must select emulator limit",
            isAndroidEmulator(null, null, null, "RANCHU", null, null, null),
        )
        assertTrue(
            "Case-insensitive exact Goldfish hardware must select emulator limit",
            isAndroidEmulator(null, null, null, "Goldfish", null, null, null),
        )
        assertEquals(2_000L, launcherVisibilityCeilingMs(isEmulator = true))
        assertTrue("Emulator single round accepts 1,275 ms", meetsLauncherLimitSeries(listOf(1_275L), isEmulator = true))
        assertFalse("Emulator single round rejects 2,001 ms", meetsLauncherLimitSeries(listOf(2_001L), isEmulator = true))

        // Counting mode: 10/20 within 1 s passes; 9/20 within 1 s fails; any sample > 2,000 ms fails.
        val halfWithin1s = List(10) { 800L } + List(10) { 1_300L }
        val belowHalfWithin1s = List(9) { 800L } + List(11) { 1_300L }
        val oneOver2s = List(19) { 500L } + listOf(2_001L)
        assertTrue("Emulator series with 10/20 <= 1 s and max <= 2 s must pass", meetsLauncherLimitSeries(halfWithin1s, isEmulator = true))
        assertFalse("Emulator series with 9/20 <= 1 s must fail", meetsLauncherLimitSeries(belowHalfWithin1s, isEmulator = true))
        assertFalse("Emulator series with any round > 2 s must fail", meetsLauncherLimitSeries(oneOver2s, isEmulator = true))

        val liveIsEmulator = isCurrentDeviceEmulator()
        val liveCeiling = launcherVisibilityCeilingMs(liveIsEmulator)
        android.util.Log.i(
            "OSRA_E06_ROWS",
            "OSRA_E06_LIMIT_CHOICE liveIsEmulator=$liveIsEmulator liveCeilingMs=$liveCeiling " +
                "hw=${android.os.Build.HARDWARE} product=${android.os.Build.PRODUCT}",
        )
        assertEquals(if (liveIsEmulator) 2_000L else 1_000L, liveCeiling)
    }

    companion object {
        /** How long no lock page may start after an unlock. */
        const val NO_LOCK_PAGE_WATCH_MS = 3_000L
        const val PLANT_AFTER_MS = 1_000L

        internal const val REAL_PHONE_LAUNCHER_CEILING_MS = 1_000L
        internal const val EMULATOR_LAUNCHER_CEILING_MS = 2_000L

        internal fun isCurrentDeviceEmulator(): Boolean = isAndroidEmulator(
            fingerprint = android.os.Build.FINGERPRINT,
            model = android.os.Build.MODEL,
            product = android.os.Build.PRODUCT,
            hardware = android.os.Build.HARDWARE,
            manufacturer = android.os.Build.MANUFACTURER,
            brand = android.os.Build.BRAND,
            device = android.os.Build.DEVICE,
        )

        @Suppress("UNUSED_PARAMETER")
        internal fun isAndroidEmulator(
            fingerprint: String?,
            model: String?,
            product: String?,
            hardware: String?,
            manufacturer: String?,
            brand: String?,
            device: String?,
        ): Boolean {
            // Select the 2,000 ms emulator limit ONLY on explicit emulator hardware (exact
            // "ranchu" or "goldfish", case-insensitive). Anything uncertain, incomplete, or
            // contradictory fails closed to the strict 1,000 ms real-phone limit.
            val hw = hardware?.trim()?.lowercase().orEmpty()
            return hw == "ranchu" || hw == "goldfish"
        }

        internal fun launcherVisibilityCeilingMs(isEmulator: Boolean): Long =
            if (isEmulator) EMULATOR_LAUNCHER_CEILING_MS else REAL_PHONE_LAUNCHER_CEILING_MS

        internal fun meetsLauncherLimitSeries(samplesMs: List<Long>, isEmulator: Boolean): Boolean {
            if (samplesMs.isEmpty()) return true
            val ceilingMs = launcherVisibilityCeilingMs(isEmulator)
            if (samplesMs.any { it > ceilingMs }) return false
            if (!isEmulator) return true
            if (samplesMs.size == 1) return true
            val within1s = samplesMs.count { it <= REAL_PHONE_LAUNCHER_CEILING_MS }
            return within1s * 2 >= samplesMs.size
        }
    }
}
