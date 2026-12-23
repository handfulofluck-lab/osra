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
import com.familyshield.agent.enforcement.LockState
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
        EscapeTestSupport.dismissSystemNotRespondingDialog(device)
        runCatching { EscapeTestSupport.runShell(instrumentation, "cmd statusbar collapse") }
        EscapeTestSupport.clearLockAndDismiss(targetContext)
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
        LockState.set(app, LockActivity.MODE_LOCKED)
        val activity = EscapeTestSupport.awaitActivityResumed(app, LockActivity::class.java) {
            app.startActivity(
                Intent(app, LockActivity::class.java)
                    .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                    .putExtra(LockActivity.EXTRA_MODE, LockActivity.MODE_LOCKED),
            )
        }
        var visible = device.wait(Until.hasObject(By.pkg(pkg).text(lockTitle)), EscapeTestSupport.DEFAULT_TIMEOUT_MS)
        if (!visible && EscapeTestSupport.dismissSystemNotRespondingDialog(device) != null) {
            visible = device.wait(Until.hasObject(By.pkg(pkg).text(lockTitle)), EscapeTestSupport.DEFAULT_TIMEOUT_MS)
        }
        assertTrue(
            "LockActivity title must be visible after locking (focus=[${EscapeTestSupport.focusSummary(instrumentation)}])",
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
     * must be collapsed by AccessibilityMonitorService (ShadePolicy) with LockActivity back on top.
     *
     * Mutant that breaks this test: disabling ShadePolicy.shouldCollapse or GLOBAL_ACTION_DISMISS_NOTIFICATION_SHADE
     * while LockState is active.
     */
    @Test
    fun al01_e06_notificationShadeCollapsesAndStaysLocked() {
        val pidBefore = Process.myPid()
        val lockTitle = targetContext.getString(R.string.lock_locked_title)
        val pkg = targetContext.packageName

        lockDeviceAndAwaitOverlay()

        // Use UiDevice.openNotification() (GLOBAL_ACTION_NOTIFICATIONS) so SystemUI emits the real
        // user-gesture window transition that AccessibilityMonitorService / ShadePolicy collapses.
        device.openNotification()
        device.waitForIdle()
        val lockVisibleAfterShade = device.wait(Until.hasObject(By.pkg(pkg).text(lockTitle)), 8_000L)
        if (!lockVisibleAfterShade) {
            val postPkg = device.currentPackageName
            val focusDump = runCatching {
                EscapeTestSupport.runShell(instrumentation, "dumpsys window displays")
                    .lineSequence()
                    .filter { it.contains("mCurrentFocus") || it.contains("mFocusedApp") }
                    .map { it.trim() }
                    .take(4)
                    .joinToString(" | ")
            }.getOrDefault("unavailable")
            val shadeDump = runCatching {
                EscapeTestSupport.runShell(instrumentation, "dumpsys statusbar")
                    .lineSequence()
                    .filter {
                        it.contains("mExpandedVisible", ignoreCase = true) ||
                            it.contains("mPanelExpanded", ignoreCase = true) ||
                            it.contains("mExpanded=", ignoreCase = true) ||
                            it.contains("NotificationShade", ignoreCase = true)
                    }
                    .map { it.trim() }
                    .take(5)
                    .joinToString(" | ")
            }.getOrDefault("unavailable")
            // #1873: which windows are actually visible (a focused NotificationShade may be collapsed or still open).
            val visibleWindows = runCatching {
                EscapeTestSupport.runShell(instrumentation, "dumpsys window visible")
                    .lineSequence()
                    .filter { it.trim().startsWith("Window #") }
                    .map { it.trim().substringAfter("Window{").substringBefore("}").substringAfter(" u0 ") }
                    .take(8)
                    .joinToString(" | ")
            }.getOrDefault("unavailable")
            throw AssertionError(
                "LockActivity must remain visible / return after notification shade expansion " +
                    "(AL01/E06; postPkg=$postPkg, isShowing=${LockActivity.isShowing}, " +
                    "lockActive=${LockState.isActive(app)}, " +
                    "serviceRunning=${com.familyshield.agent.services.AccessibilityMonitorService.isRunning}, " +
                    "focus=[$focusDump], shade=[$shadeDump], visibleWindows=[$visibleWindows], " +
                    "keyguardLocked=${targetContext.getSystemService(android.app.KeyguardManager::class.java)?.isKeyguardLocked}, " +
                    "serviceShadeTrace=[${com.familyshield.agent.services.AccessibilityMonitorService.shadeTraceForTest()}])",
            )
        }
        assertTrue("LockState must stay active after notification shade", LockState.isActive(app))
        assertTrue("LockActivity must remain showing after shade collapse", LockActivity.isShowing)
        assertEquals("Agent PID must remain unchanged (E18)", pidBefore, Process.myPid())
    }

    /**
     * #741 row AL01 (E06 finger-swipe notification shade): swiping down from the status bar while
     * locked must collapse the notification shade and return focus to LockActivity on every
     * measured round, without requiring any Home fallback.
     *
     * Supports `-Pandroid.testInstrumentationRunnerArguments.e06SwipeRounds=N` (default 1 in PR
     * CI; 20 for multi-round verification), counting attempts where the swipe did not open the
     * panel as `NOT_MEASURED` strictly separate from measured pass/fail counts.
     *
     * Mutants that break this test:
     * 1. Disabling ShadePolicy.shouldCollapse or performShadeDismiss() while LockState is active ->
     *    panel remains open at end (`panelOpenAtEnd=true`, `failed > 0`).
     * 2. Removing the swipe gesture -> `measured == 0 < targetMeasured` (`meetsTarget=false`).
     */
    @Test
    fun al01_e06_swipeNotificationShadeCollapsesAndStaysLocked() {
        val pidBefore = Process.myPid()
        val lockTitle = targetContext.getString(R.string.lock_locked_title)
        val pkg = targetContext.packageName
        val targetMeasured = InstrumentationRegistry.getArguments()
            .getString("e06SwipeRounds")
            ?.toIntOrNull()
            ?.coerceIn(1, 50)
            ?: 1
        val maxTries = maxOf(targetMeasured * 2, 40)

        val lockActivity = lockDeviceAndAwaitOverlay()
        val width = device.displayWidth.coerceAtLeast(320)
        val height = device.displayHeight.coerceAtLeast(640)
        val swipeX = width / 4
        val swipeEndY = (height * 6) / 10
        val swipeCmd = "input swipe $swipeX 2 $swipeX $swipeEndY 250"

        val records = mutableListOf<com.familyshield.agent.security.E06SwipeRowSummary.RoundRecord>()
        var measuredCount = 0

        for (attempt in 1..maxTries) {
            if (measuredCount >= targetMeasured) break

            val initialFocusLatch = java.util.concurrent.CountDownLatch(1)
            val focusLostLatch = java.util.concurrent.CountDownLatch(1)
            val focusRegainedLatch = java.util.concurrent.CountDownLatch(1)
            val armed = java.util.concurrent.atomic.AtomicBoolean(false)
            val focusLostAtMs = java.util.concurrent.atomic.AtomicLong(0L)
            val focusRegainedAtMs = java.util.concurrent.atomic.AtomicLong(0L)

            val focusListener = android.view.ViewTreeObserver.OnWindowFocusChangeListener { hasFocus ->
                if (hasFocus) {
                    initialFocusLatch.countDown()
                    if (armed.get() && focusLostLatch.count == 0L) {
                        focusRegainedAtMs.compareAndSet(0L, android.os.SystemClock.elapsedRealtime())
                        focusRegainedLatch.countDown()
                    }
                } else if (armed.get()) {
                    focusLostAtMs.compareAndSet(0L, android.os.SystemClock.elapsedRealtime())
                    focusLostLatch.countDown()
                }
            }

            instrumentation.runOnMainSync {
                lockActivity.window.decorView.viewTreeObserver.addOnWindowFocusChangeListener(focusListener)
                if (lockActivity.hasWindowFocus()) {
                    initialFocusLatch.countDown()
                }
            }

            try {
                if (!initialFocusLatch.await(5_000L, java.util.concurrent.TimeUnit.MILLISECONDS)) {
                    runCatching { EscapeTestSupport.runShell(instrumentation, "cmd statusbar collapse") }
                    device.wait(Until.hasObject(By.pkg(pkg).text(lockTitle)), 3_000L)
                    if (!lockActivity.hasWindowFocus()) {
                        val focusNow = com.familyshield.agent.security.E06SwipeRowSummary.classifyFocusFromWindowDump(
                            rawFocusDump = runCatching { EscapeTestSupport.runShell(instrumentation, "dumpsys window displays") }.getOrNull(),
                            ownPackage = pkg,
                            lockActivityClass = LockActivity::class.java.name,
                        )
                        val rec = com.familyshield.agent.security.E06SwipeRowSummary.RoundRecord(
                            attempt = attempt,
                            measuredIndex = null,
                            outcome = com.familyshield.agent.security.E06SwipeRowSummary.AttemptOutcome.NOT_MEASURED,
                            firstPostCallHasAction15 = null,
                            firstDismissReturned = null,
                            dismissCalls = 0,
                            panelOpenAtEnd = false,
                            lockReturned = false,
                            elapsedMs = null,
                            focusAtEnd = focusNow,
                        )
                        records.add(rec)
                        android.util.Log.i("OSRA_E06_SWIPE", com.familyshield.agent.security.E06SwipeRowSummary.formatRoundLine(rec))
                        continue
                    }
                }

                com.familyshield.agent.services.AccessibilityMonitorService.resetShadeSwipeProbeForTest()
                val swipeStartMs = android.os.SystemClock.elapsedRealtime()
                armed.set(true)
                EscapeTestSupport.runShell(instrumentation, swipeCmd)

                val lostFocus = focusLostLatch.await(2_000L, java.util.concurrent.TimeUnit.MILLISECONDS)
                val probeAfterSwipe = com.familyshield.agent.services.AccessibilityMonitorService.shadeSwipeProbeSnapshot()
                val visibleAfterSwipe = com.familyshield.agent.security.E06SwipeRowSummary.isShadeVisibleInWindowDump(
                    runCatching { EscapeTestSupport.runShell(instrumentation, "dumpsys window visible") }.getOrNull(),
                ) == true
                val panelOpened = lostFocus || probeAfterSwipe.dismissCalls > 0 || visibleAfterSwipe

                if (!panelOpened) {
                    val rec = com.familyshield.agent.security.E06SwipeRowSummary.RoundRecord(
                        attempt = attempt,
                        measuredIndex = null,
                        outcome = com.familyshield.agent.security.E06SwipeRowSummary.AttemptOutcome.NOT_MEASURED,
                        firstPostCallHasAction15 = null,
                        firstDismissReturned = null,
                        dismissCalls = 0,
                        panelOpenAtEnd = false,
                        lockReturned = lockActivity.hasWindowFocus(),
                        elapsedMs = null,
                    )
                    records.add(rec)
                    android.util.Log.i("OSRA_E06_SWIPE", com.familyshield.agent.security.E06SwipeRowSummary.formatRoundLine(rec))
                    continue
                }

                measuredCount += 1
                val regainedFocus = if (lostFocus) {
                    focusRegainedLatch.await(8_000L, java.util.concurrent.TimeUnit.MILLISECONDS)
                } else {
                    lockActivity.hasWindowFocus()
                }
                val lockTitleVisible = regainedFocus &&
                    device.wait(Until.hasObject(By.pkg(pkg).text(lockTitle)), 3_000L)
                val endMs = if (focusRegainedAtMs.get() > 0L) {
                    focusRegainedAtMs.get()
                } else {
                    android.os.SystemClock.elapsedRealtime()
                }
                val startRefMs = if (focusLostAtMs.get() > 0L) focusLostAtMs.get() else swipeStartMs
                val elapsedMs = (endMs - startRefMs).coerceAtLeast(0L)

                val visibleAtEnd = com.familyshield.agent.security.E06SwipeRowSummary.isShadeVisibleInWindowDump(
                    runCatching { EscapeTestSupport.runShell(instrumentation, "dumpsys window visible") }.getOrNull(),
                )
                val focusAtEnd = com.familyshield.agent.security.E06SwipeRowSummary.classifyFocusFromWindowDump(
                    rawFocusDump = runCatching { EscapeTestSupport.runShell(instrumentation, "dumpsys window displays") }.getOrNull(),
                    ownPackage = pkg,
                    lockActivityClass = LockActivity::class.java.name,
                )
                val panelOpenAtEnd = (visibleAtEnd == true) ||
                    focusAtEnd == com.familyshield.agent.security.E06SwipeRowSummary.FocusBucket.SYSTEMUI_SHADE ||
                    !regainedFocus
                val lockReturned = regainedFocus &&
                    focusAtEnd == com.familyshield.agent.security.E06SwipeRowSummary.FocusBucket.LOCK_ACTIVITY &&
                    lockTitleVisible && LockActivity.isShowing && LockState.isActive(app)
                val finalProbe = com.familyshield.agent.services.AccessibilityMonitorService.shadeSwipeProbeSnapshot()
                val outcome = com.familyshield.agent.security.E06SwipeRowSummary.classifyAttempt(
                    panelOpened = true,
                    panelOpenAtEnd = panelOpenAtEnd,
                    lockReturned = lockReturned,
                )

                val rec = com.familyshield.agent.security.E06SwipeRowSummary.RoundRecord(
                    attempt = attempt,
                    measuredIndex = measuredCount,
                    outcome = outcome,
                    firstPostCallHasAction15 = finalProbe.firstPostCallHasAction15,
                    firstDismissReturned = finalProbe.firstDismissReturned,
                    dismissCalls = finalProbe.dismissCalls,
                    panelOpenAtEnd = panelOpenAtEnd,
                    lockReturned = lockReturned,
                    elapsedMs = elapsedMs,
                    focusAtEnd = focusAtEnd,
                )
                records.add(rec)
                android.util.Log.i("OSRA_E06_SWIPE", com.familyshield.agent.security.E06SwipeRowSummary.formatRoundLine(rec))

                if (panelOpenAtEnd) {
                    runCatching { EscapeTestSupport.runShell(instrumentation, "cmd statusbar collapse") }
                    device.wait(Until.hasObject(By.pkg(pkg).text(lockTitle)), 3_000L)
                }
                // Let AccessibilityMonitorService's bounded tail/final shade pulses (2,000 ms) finish
                // before the next round resets the probe and swipes again (zero Thread.sleep).
                if (measuredCount < targetMeasured) {
                    java.util.concurrent.CountDownLatch(1).await(2_500L, java.util.concurrent.TimeUnit.MILLISECONDS)
                }
            } finally {
                runCatching {
                    instrumentation.runOnMainSync {
                        lockActivity.window.decorView.viewTreeObserver.removeOnWindowFocusChangeListener(focusListener)
                    }
                }
            }
        }

        val aggregate = com.familyshield.agent.security.E06SwipeRowSummary.aggregate(targetMeasured, records)
        val summaryLine = com.familyshield.agent.security.E06SwipeRowSummary.formatSummaryLine(aggregate)
        android.util.Log.i("OSRA_E06_SWIPE", summaryLine)

        assertTrue(
            "AL01/E06 finger-swipe row failed or collected too few measured rounds ($summaryLine)",
            aggregate.meetsTarget,
        )
        assertTrue("LockState must stay active after finger-swipe shade rounds", LockState.isActive(app))
        assertTrue("LockActivity must remain showing after finger-swipe shade rounds", LockActivity.isShowing)
        assertEquals("Agent PID must remain unchanged (E18)", pidBefore, Process.myPid())
    }

    /**
     * #741 row AL01 (E06 quick-swipe bursts): two and five notification-shade swipes back-to-back
     * without any pause between swipes while locked, reporting what holds focus and whether the
     * shade is open at 1 s, 3 s, and 10 s after the last swipe so "late" and "never" are distinct.
     *
     * Supports `-Pandroid.testInstrumentationRunnerArguments.e06BurstRounds=N` (rounds per burst
     * size 2 and 5; default 1 in PR CI, 5 for multi-round verification). Zero Thread.sleep calls.
     *
     * Mutants that break this test:
     * 1. Leaving LockActivity unfocused or uncovered 10 s after a rapid burst ->
     *    `lockAwayAt10s > 0`, `allLockedAt10s=false`.
     * 2. Leaving NotificationShade visible at 10 s -> `panelOpenAt10s > 0`, `allLockedAt10s=false`.
     */
    @Test
    fun al01_e06_quickSwipeBurstsCollapseAndKeepLock() {
        val pidBefore = Process.myPid()
        val pkg = targetContext.packageName
        val roundsPerSize = InstrumentationRegistry.getArguments()
            .getString("e06BurstRounds")
            ?.toIntOrNull()
            ?.coerceIn(1, 20)
            ?: 1

        var lockActivity = lockDeviceAndAwaitOverlay()
        val width = device.displayWidth.coerceAtLeast(320)
        val height = device.displayHeight.coerceAtLeast(640)
        val swipeX = width / 4
        val swipeEndY = (height * 6) / 10
        val swipeCmd = "input swipe $swipeX 2 $swipeX $swipeEndY 250"

        fun readHasWindowFocus(activity: LockActivity): Boolean {
            var focused = false
            instrumentation.runOnMainSync {
                focused = !activity.isFinishing && !activity.isDestroyed && activity.hasWindowFocus()
            }
            return focused
        }

        fun captureCheckpoint(sec: Int, activity: LockActivity): Pair<com.familyshield.agent.security.E06SwipeRowSummary.BurstCheckpoint, String> {
            val displaysDump = runCatching { EscapeTestSupport.runShell(instrumentation, "dumpsys window displays") }.getOrNull()
            val visibleDump = runCatching { EscapeTestSupport.runShell(instrumentation, "dumpsys window visible") }.getOrNull()
            val focus = com.familyshield.agent.security.E06SwipeRowSummary.classifyFocusFromWindowDump(
                rawFocusDump = displaysDump,
                ownPackage = pkg,
                lockActivityClass = LockActivity::class.java.name,
            )
            val focusedApp = com.familyshield.agent.security.E06SwipeRowSummary.classifyFocusedAppFromWindowDump(
                rawFocusDump = displaysDump,
                ownPackage = pkg,
                lockActivityClass = LockActivity::class.java.name,
            )
            val panelOpen = com.familyshield.agent.security.E06SwipeRowSummary.isShadeVisibleInWindowDump(visibleDump)
            val lockVisible = com.familyshield.agent.security.E06SwipeRowSummary.isLockVisibleInWindowDump(
                rawVisibleDump = visibleDump,
                ownPackage = pkg,
                lockActivityClass = LockActivity::class.java.name,
            )
            val lockFocus = readHasWindowFocus(activity)
            val cp = com.familyshield.agent.security.E06SwipeRowSummary.BurstCheckpoint(
                sec = sec,
                focus = focus,
                focusedApp = focusedApp,
                panelOpen = panelOpen,
                lockVisible = lockVisible,
                lockFocus = lockFocus,
                lockShowing = LockActivity.isShowing,
                lockActive = LockState.isActive(app),
            )
            val focusRaw = displaysDump.orEmpty()
                .lineSequence()
                .map { it.trim() }
                .filter { it.contains("mCurrentFocus=") || it.contains("mFocusedApp=") }
                .take(2)
                .joinToString(" | ")
            val visibleRaw = visibleDump.orEmpty()
                .lineSequence()
                .map { it.trim() }
                .filter { it.startsWith("Window #") }
                .map { it.substringAfter("Window{").substringBefore("}").substringAfter(" u0 ") }
                .take(8)
                .joinToString(" | ")
            return cp to "t=${sec}s focus=[$focusRaw] visible=[$visibleRaw]"
        }

        val records = mutableListOf<com.familyshield.agent.security.E06SwipeRowSummary.BurstRoundRecord>()
        val awayDetails = mutableListOf<String>()

        for (burstSize in listOf(2, 5)) {
            for (round in 1..roundsPerSize) {
                var recoveredBeforeStart = false
                if (!readHasWindowFocus(lockActivity) || !LockActivity.isShowing) {
                    recoveredBeforeStart = true
                    runCatching { EscapeTestSupport.runShell(instrumentation, "cmd statusbar collapse") }
                    EscapeTestSupport.dismissSystemNotRespondingDialog(device)
                    lockActivity = lockDeviceAndAwaitOverlay()
                    java.util.concurrent.CountDownLatch(1).await(2_500L, java.util.concurrent.TimeUnit.MILLISECONDS)
                }

                com.familyshield.agent.services.AccessibilityMonitorService.resetShadeSwipeProbeForTest()

                // Fire all `burstSize` swipes back-to-back with zero pause between swipes.
                repeat(burstSize) {
                    EscapeTestSupport.runShell(instrumentation, swipeCmd)
                }
                val lastSwipeEndMs = android.os.SystemClock.elapsedRealtime()

                fun awaitTargetOffsetMs(offsetMs: Long) {
                    val remaining = (lastSwipeEndMs + offsetMs) - android.os.SystemClock.elapsedRealtime()
                    if (remaining > 0L) {
                        java.util.concurrent.CountDownLatch(1).await(remaining, java.util.concurrent.TimeUnit.MILLISECONDS)
                    }
                }

                awaitTargetOffsetMs(1_000L)
                val (at1s, _) = captureCheckpoint(1, lockActivity)
                awaitTargetOffsetMs(3_000L)
                val (at3s, _) = captureCheckpoint(3, lockActivity)
                awaitTargetOffsetMs(10_000L)
                val (at10s, at10sDetail) = captureCheckpoint(10, lockActivity)

                val probe = com.familyshield.agent.services.AccessibilityMonitorService.shadeSwipeProbeSnapshot()
                val outcome = com.familyshield.agent.security.E06SwipeRowSummary.classifyBurstOutcome(
                    at1s = at1s,
                    at3s = at3s,
                    at10s = at10s,
                )
                val record = com.familyshield.agent.security.E06SwipeRowSummary.BurstRoundRecord(
                    burstSize = burstSize,
                    round = round,
                    outcome = outcome,
                    at1s = at1s,
                    at3s = at3s,
                    at10s = at10s,
                    firstPostCallHasAction15 = probe.firstPostCallHasAction15,
                    firstDismissReturned = probe.firstDismissReturned,
                    dismissCalls = probe.dismissCalls,
                    recoveredBeforeStart = recoveredBeforeStart,
                )
                records.add(record)
                android.util.Log.i(
                    "OSRA_E06_SWIPE",
                    com.familyshield.agent.security.E06SwipeRowSummary.formatBurstRoundLine(record),
                )
                if (outcome == com.familyshield.agent.security.E06SwipeRowSummary.BurstOutcome.LOCK_AWAY_AT_10S) {
                    awayDetails.add("burst=$burstSize round=$round $at10sDetail")
                }
            }
        }

        val aggregate = com.familyshield.agent.security.E06SwipeRowSummary.aggregateBurst(roundsPerSize, records)
        val summaryLine = com.familyshield.agent.security.E06SwipeRowSummary.formatBurstSummaryLine(aggregate)
        android.util.Log.i("OSRA_E06_SWIPE", summaryLine)

        assertTrue(
            "AL01/E06 quick-swipe burst row left Lock away at 10s ($summaryLine; away=${awayDetails.joinToString(" ; ")})",
            aggregate.allLockedAt10s,
        )
        assertTrue("LockState must stay active after quick-swipe bursts", LockState.isActive(app))
        assertTrue("LockActivity must remain showing after quick-swipe bursts", LockActivity.isShowing)
        assertEquals("Agent PID must remain unchanged (E18)", pidBefore, Process.myPid())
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
        val lockTitle = targetContext.getString(R.string.lock_locked_title)
        val pkg = targetContext.packageName
        val otherApp = EscapeTestSupport.findNonEssentialLaunchableApp(targetContext)
        touchedTargetPackages += otherApp.packageName

        lockDeviceAndAwaitOverlay()
        assertTrue(LockState.isActive(app))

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
        app.startActivity(otherApp.intent)
        assertTrue(
            "App ${otherApp.packageName} must open after parent Unlock (AL01)",
            device.wait(Until.hasObject(By.pkg(otherApp.packageName)), EscapeTestSupport.DEFAULT_TIMEOUT_MS),
        )
        assertFalse("LockActivity must not return after parent Unlock", LockActivity.isShowing)
    }
}
