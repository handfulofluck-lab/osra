package com.familyshield.agent.escape

import android.app.Activity
import android.app.ActivityManager
import android.app.Application
import android.app.Notification
import android.app.NotificationManager
import android.content.ComponentName
import android.content.Intent
import android.os.Build
import android.os.Bundle
import android.os.Process
import android.os.SystemClock
import android.util.Log
import android.view.accessibility.AccessibilityEvent
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import androidx.test.uiautomator.By
import androidx.test.uiautomator.BySelector
import androidx.test.uiautomator.StaleObjectException
import androidx.test.uiautomator.UiDevice
import androidx.test.uiautomator.Until
import com.familyshield.agent.R
import com.familyshield.agent.commands.DialerOpening
import com.familyshield.agent.commands.LockActivity
import com.familyshield.agent.commands.RingActivity
import com.familyshield.agent.commands.RingPolicy
import com.familyshield.agent.commands.Ringer
import com.familyshield.agent.di.WorkerEntryPoint
import com.familyshield.agent.enforcement.BlockActivity
import com.familyshield.agent.enforcement.LockState
import com.familyshield.agent.enforcement.VisibleWindow
import com.familyshield.agent.enforcement.WindowSnapshot
import com.familyshield.agent.location.LocationOffBlockActivity
import com.familyshield.agent.network.dto.AlertDto
import com.familyshield.agent.security.TamperGuardActivity
import com.familyshield.agent.services.AccessibilityMonitorService
import com.familyshield.agent.setup.PairingActivity
import com.familyshield.agent.setup.SetupCompletionStore
import com.familyshield.agent.sos.SosActivity
import com.familyshield.agent.sos.SosCountdown
import com.familyshield.agent.sos.SosCountdownNotice
import com.familyshield.agent.sos.SosDeliveryPolicy
import com.familyshield.agent.sos.SosOpening
import com.familyshield.agent.sos.SosPendingStore
import com.familyshield.agent.sos.SosRetryWorker
import com.familyshield.agent.sos.SosStateMachine
import com.familyshield.agent.sos.SosTileService
import com.familyshield.agent.vpn.UrlCategoryGuard
import dagger.hilt.android.EntryPointAccessors
import java.time.Instant
import java.util.concurrent.atomic.AtomicInteger
import java.util.regex.Pattern
import kotlinx.coroutines.runBlocking
import org.json.JSONObject
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith

/**
 * SOS and the dialer stay in front from the tap that opens them. Each row gives the service, at the worst moment,
 * the window reading it can get while a screen is still opening.
 */
@RunWith(AndroidJUnit4::class)
class EmergencyScreensInstrumentedTest {

    private val instrumentation = InstrumentationRegistry.getInstrumentation()
    private val app: Application
        get() = instrumentation.targetContext.applicationContext as Application

    private lateinit var device: UiDevice
    private lateinit var server: LocalRulesServer
    private lateinit var entry: WorkerEntryPoint
    private lateinit var blocked: EscapeTestSupport.TargetAppIntent
    private var version = 0

    @Before
    fun setUp() {
        device = EscapeTestSupport.configureUiDevice(instrumentation)
        EscapeTestSupport.ensureAccessibilityMonitorBound(instrumentation, app)
        EscapeTestSupport.clearLockAndDismiss(app)
        server = LocalRulesServer()
        entry = EntryPointAccessors.fromApplication(app, WorkerEntryPoint::class.java)
        runBlocking {
            assertTrue(entry.agentSettings().savePairing(server.baseUrl, "test-jwt-emergency", DEVICE_ID, CHILD_ID))
        }
        SetupCompletionStore.markCompleted(app, DEVICE_ID)
        blocked = EscapeTestSupport.findNonEssentialLaunchableApp(app)
        rules(block = false)
        usageAccess(true)
        device.pressHome()
    }

    @After
    fun tearDown() {
        readAs(null)
        runCatching { closeSos() }
        runCatching { rules(block = false) }
        runCatching { EscapeTestSupport.clearParentCodeAndGrace(app) }
        runCatching { EscapeTestSupport.clearLockAndDismiss(app) }
        runCatching { runBlocking { entry.agentSettings().clearPairing() } }
        runCatching { server.close() }
        EscapeTestSupport.runShell(instrumentation, "am force-stop ${blocked.packageName}")
        device.pressHome()
        device.wait(Until.gone(By.pkg(app.packageName)), 3_000L)
    }

    /** Our own window is read under a view's name while the dialer opens, which used to bring Lock back over it. */
    @Test
    fun emergencyCallStaysInFront() = dialerStaysInFront(R.string.lock_emergency_call)

    @Test
    fun callAParentStaysInFront() = dialerStaysInFront(R.string.c02_call_parent)

    private fun dialerStaysInFront(button: Int) {
        lock()
        whenPaused(LockActivity::class.java) { deliver(app.packageName, app.packageName, "android.widget.FrameLayout") }
        tap(button)

        assertTrue(inFront("the dialer opens"), device.wait(Until.gone(By.pkg(app.packageName)), WAIT_MS) == true)
        readAs(null)
        val dialer = device.currentPackageName
        assertFalse(inFront("Lock over the dialer"), device.wait(Until.hasObject(text(R.string.lock_locked_title)), 10_000L) == true)
        assertEquals("the dialer is still in front", dialer, device.currentPackageName)

        device.pressHome()
        assertTrue(inFront("Lock is back after the dialer"), device.wait(Until.hasObject(text(R.string.lock_locked_title)), 3_000L) == true)
    }

    /** The location screen has the same button, and the same service raises it. */
    @Test
    fun emergencyCallFromTheLocationScreenStaysInFront() {
        EscapeTestSupport.awaitActivityResumed(app, LocationOffBlockActivity::class.java) {
            EscapeTestSupport.runShell(instrumentation, "cmd location set-location-enabled false")
            device.pressHome()
        }
        try {
            val home = device.launcherPackageName
            whenPaused(LocationOffBlockActivity::class.java) { deliver(app.packageName, home, "android.widget.FrameLayout") }
            tap(R.string.lock_emergency_call)
            assertTrue(inFront("the dialer opens"), device.wait(Until.gone(By.pkg(app.packageName)), WAIT_MS) == true)
            assertFalse(inFront("our screen over the dialer"), device.wait(Until.hasObject(By.pkg(app.packageName)), 5_000L) == true)
        } finally {
            EscapeTestSupport.runShell(instrumentation, "cmd location set-location-enabled true")
        }
    }

    /** The wait is for the dialer only: another app in front ends it at once. */
    @Test
    fun anotherAppEndsTheWaitForTheDialer() = lockIsBackOverAnotherApp("otherApp") {
        tap(R.string.lock_emergency_call)
        EscapeTestSupport.pressHomeNow(instrumentation)
        // Otherwise Home can land after the app's start and cover it.
        assertTrue(inFront("Home is in front first"), eventually { opened(device.launcherPackageName) || lockVisible() })
    }

    /** Home right after "Emergency call": the wait for the dialer may leave the home screen in front, but not for longer than the wait. */
    @Test
    fun homeDuringTheWaitForTheDialerEndsWithLock() {
        var leftOut = 0
        while (!homeDuringTheWait()) {
            leftOut += 1
            assertTrue("the dialer stayed in front in $leftOut rounds, so nothing was measured", leftOut < MEASURED_ROUNDS)
            closeOurScreens()
        }
        report("leftOut", "row=homeInWait dialerInFront=$leftOut")
    }

    /** False when the dialer opened after Home: the child has the dialer, and Lock rightly stays away. */
    private fun homeDuringTheWait(): Boolean {
        lock()
        val begin = System.currentTimeMillis()
        tap(R.string.lock_emergency_call)
        EscapeTestSupport.pressHomeNow(instrumentation)
        val homeOrLock = eventually { opened(device.launcherPackageName) || lockVisible() }
        if (!homeOrLock && dialerCameLast(logSince(begin))) return false
        assertTrue(inFront("Home is in front first"), homeOrLock)
        assertTrue(inFront("Lock is back"), eventually { lockVisible() })
        SystemClock.sleep(1_500L)
        val log = logSince(begin)
        fun first(what: String, whose: String, from: Long = begin) = log.firstOrNull { it.first >= from && what in it.second && whose in it.second }?.first
        val dialer = first("START u0", "EmergencyDialer") ?: begin
        val home = first("Focus entering", "${device.launcherPackageName}/", dialer)
        val lock = checkNotNull(first("Focus entering", LockActivity::class.java.name, home ?: dialer)) { "Lock has the focus" }
        val started = first("START u0", LockActivity::class.java.name, dialer)
        val shown = first("Displayed ", LockActivity::class.java.name, dialer) ?: lock
        val onHome = lock - (home ?: lock)
        report(
            "homeInWait",
            "homeFocused=${home?.minus(dialer)} lockStarted=${started?.minus(dialer)} lockShown=${shown - dialer} " +
                "lockFocused=${lock - dialer} onHome=$onHome over3s=${onHome > 3_000L}",
        )
        assertEquals("no panel, no Home of ours", 1, homesSince(begin))
        // The wait for the dialer is 3 s, and Lock needs a moment to open after it.
        assertTrue("Lock starts ${started?.minus(dialer)} ms after the tap", started != null && started - dialer <= 3_100L)
        // The first picture: 4 s on a simulated phone, agreed on 25 Dec 2026 for simulated phones only.
        assertTrue("Lock shows ${shown - dialer} ms after the tap", shown - dialer <= (if (simulatedPhone) 4_000L else 3_600L))
        return true
    }

    /** Android's own log: the dialer is in front, and no home screen came after it. */
    private fun dialerCameLast(log: List<Pair<Long, String>>): Boolean {
        val home = checkNotNull(device.launcherPackageName)
        val last = log.lastOrNull { (_, line) ->
            ("wm_on_resume_called" in line || "Focus entering" in line) && ("EmergencyDialer" in line || home in line)
        }
        return last != null && "EmergencyDialer" in last.second
    }

    /** The notification panel is no way to hold on to the wait for the dialer. */
    @Test
    fun homeAndThePanelDuringTheWaitForTheDialerEndWithLock() = measured("homeAndPanel") { homeAndPanelDuringTheWait() }

    /** The child opens the dialer and pulls the panel over it. Lock stays away, and comes back once the child leaves the dialer. */
    @Test
    fun thePanelOverTheDialerKeepsLockAway() = panelOverTheDialer()

    /** The same without usage access: Android then does not say which app it opened last. */
    @Test
    fun thePanelOverTheDialerKeepsLockAwayWithoutUsageAccess() {
        usageAccess(false)
        panelOverTheDialer()
    }

    /**
     * Nobody is on the phone and the panel stays open over the dialer: ten seconds after the service first saw that, Lock
     * comes up. "Emergency call" on it opens the dialer again.
     */
    @Test
    fun thePanelOverTheDialerHasAnEnd() = panelOverTheDialerEnds()

    @Test
    fun thePanelOverTheDialerHasAnEndWithoutUsageAccess() {
        usageAccess(false)
        panelOverTheDialerEnds()
    }

    private fun panelOverTheDialerEnds() {
        repeat(3) { round ->
            if (round > 0) closeOurScreens()
            lock()
            val begin = System.currentTimeMillis()
            tap(R.string.lock_emergency_call)
            steadyPanelOverTheDialer(begin)
            val open = SystemClock.elapsedRealtime()
            assertFalse(inFront("Lock waits first"), LockActivity.isShowing)
            while (!lockStarted(begin) && SystemClock.elapsedRealtime() - open < 20_000L) SystemClock.sleep(100L)
            assertTrue(inFront("Lock is in front"), eventually { lockVisible() })
            val since = checkNotNull(LockActivity.dialerOpening.panelSinceMs) { "the service saw the panel" }
            val sinceWall = System.currentTimeMillis() - (SystemClock.elapsedRealtime() - since)
            val log = logSince(begin)
            val started = log.first { it.first >= sinceWall && "START u0" in it.second && LockActivity::class.java.name in it.second }.first - sinceWall
            val shown = log.first { it.first >= sinceWall && "Focus entering" in it.second && LockActivity::class.java.name in it.second }.first - sinceWall
            report("panelEnds", "started=$started shown=$shown by=${lockStartsIn(log, sinceWall)}")
            assertTrue("not before the ten seconds: $started ms", started >= DialerOpening.PANEL_LIMIT_MS)
            assertTrue("Lock is in front a second after them: $shown ms", shown <= DialerOpening.PANEL_LIMIT_MS + 1_000L)
            val again = System.currentTimeMillis()
            tap(R.string.lock_emergency_call)
            assertTrue(inFront("the dialer opens again"), eventually { "EmergencyDialer" in EscapeTestSupport.focusSummary(instrumentation) && dialerResumed(again) })
            SystemClock.sleep(4_000L)
            assertFalse(inFront("Lock over the dialer"), lockVisible())
        }
    }

    /** The same, and the Lock that makes room for the dialer reports late. */
    @Test
    fun aLateReportOfLockDoesNotBringItOverTheDialer() {
        usageAccess(false)
        panelOverTheDialer(
            meanwhile = {
                instrumentation.runOnMainSync {
                    deliver(app.packageName, "com.android.systemui", "android.widget.FrameLayout", SystemClock.uptimeMillis())
                }
            },
        )
    }

    private fun panelOverTheDialer(before: () -> Unit = {}, panelOpen: () -> Unit = {}, meanwhile: () -> Unit = {}) {
        lock()
        before()
        val begin = System.currentTimeMillis()
        tap(R.string.lock_emergency_call)
        EscapeTestSupport.runShell(instrumentation, "cmd statusbar expand-notifications")
        panelOpen()
        SystemClock.sleep(4_000L)
        meanwhile()
        SystemClock.sleep(PANEL_ROW_MS) // the open panel has an end, see [thePanelOverTheDialerHasAnEnd]
        val log = logSince(begin)
        val dialerAt = checkNotNull(log.firstOrNull { "wm_on_resume_called" in it.second && "EmergencyDialer" in it.second }) { "the dialer opened" }.first
        val locks = log.filter { it.first >= dialerAt && "START u0" in it.second && LockActivity::class.java.name in it.second }
        report("panelOverDialer", "locks=${locks.map { it.first - dialerAt }} homes=${homesSince(begin)} by=${lockStartsIn(log, dialerAt)}")
        assertEquals("Lock over the open dialer, ms after it opened", emptyList<Long>(), locks.map { it.first - dialerAt })
        assertEquals("a Home of ours on the open dialer", 0, homesSince(begin))
        EscapeTestSupport.runShell(instrumentation, "cmd statusbar collapse")
        SystemClock.sleep(2_000L)
        assertFalse(inFront("the dialer is still there with the panel closed"), lockVisible())
        assertTrue(inFront("the dialer is still there with the panel closed"), "EmergencyDialer" in EscapeTestSupport.focusSummary(instrumentation))
        EscapeTestSupport.pressHomeNow(instrumentation)
        assertTrue(inFront("Lock is back after the dialer"), eventually { lockVisible() })
    }

    /** Which of our paths started Lock, and what it saw. */
    private fun lockStartsIn(log: List<Pair<Long, String>>, fromMs: Long) =
        log.filter { it.first >= fromMs && ("Lock starts, " in it.second || "lock recovery: " in it.second) }
            .map { "${it.first - fromMs} ${it.second.substringAfter("): ")}" }

    /** Without usage access: the child opens an app from the panel that is over the dialer. That is a report of another app. */
    @Test
    fun anAppFromThePanelBringsLockBackWithoutUsageAccess() {
        usageAccess(false)
        EscapeTestSupport.runShell(instrumentation, "pm grant ${app.packageName} android.permission.POST_NOTIFICATIONS")
        val notices = app.getSystemService(android.app.NotificationManager::class.java)
        notices.createNotificationChannel(
            android.app.NotificationChannel(NOTICE, NOTICE, android.app.NotificationManager.IMPORTANCE_DEFAULT),
        )
        val launch = checkNotNull(app.packageManager.getLaunchIntentForPackage(blocked.packageName))
        val open = android.app.PendingIntent.getActivity(app, 0, launch, android.app.PendingIntent.FLAG_IMMUTABLE)
        try {
            lockIsBackOverAnotherApp(
                "appFromPanel", halfInBigCount = true,
                start = {
                    // On a fresh phone the dialer can close the panel up to two seconds after its start. Then the child pulls it down again.
                    val tapped = eventually {
                        val notice = device.wait(Until.findObject(By.text(NOTICE)), 1_500L)
                        if (notice == null && !panelInFront()) EscapeTestSupport.runShell(instrumentation, "cmd statusbar expand-notifications")
                        notice != null && runCatching { notice.click() }.isSuccess
                    }
                    check(tapped) { "the notice is in the panel: ${inPanel()}" }
                },
            ) {
                notices.notify(
                    NOTICE, 1,
                    android.app.Notification.Builder(app, NOTICE).setSmallIcon(android.R.drawable.ic_dialog_info)
                        .setContentTitle(NOTICE).setContentIntent(open).setAutoCancel(true).build(),
                )
                tap(R.string.lock_emergency_call)
                assertTrue(inFront("the dialer opens"), eventually { "EmergencyDialer" in EscapeTestSupport.focusSummary(instrumentation) })
                EscapeTestSupport.runShell(instrumentation, "cmd statusbar expand-notifications")
                // The wait for the dialer is over by then.
                SystemClock.sleep(4_000L)
                assertFalse(inFront("Lock stays away from the dialer"), LockActivity.isShowing)
            }
        } finally {
            notices.cancel(NOTICE, 1)
            notices.deleteNotificationChannel(NOTICE)
        }
    }

    /**
     * A running call keeps Lock away behind the panel, also when its app was not opened from our screen. When it ends, Lock
     * is back, with the panel still open: so it was the call that kept it away.
     */
    @Test
    fun aRunningCallBehindThePanelKeepsLockAway() = runningCallBehindThePanel(fromLock = false, seconds = 6)

    /** The end that the open panel has over a dialer does not count while somebody is on the phone. */
    @Test
    fun aRunningCallBehindThePanelHasNoEnd() = runningCallBehindThePanel(fromLock = true, seconds = 14)

    private fun runningCallBehindThePanel(fromLock: Boolean, seconds: Int) {
        val audio = app.getSystemService(android.media.AudioManager::class.java)
        lock()
        try {
            callMode(audio, true)
            val begin = System.currentTimeMillis()
            tap(R.string.lock_emergency_call)
            steadyPanelOverTheDialer(begin)
            // As if the call had not started from Lock: from here on only the call itself can hold Lock back.
            if (!fromLock) LockActivity.dialerOpening.left()
            repeat(seconds * 10) {
                SystemClock.sleep(100L)
                assertEquals("the call is running", android.media.AudioManager.MODE_IN_COMMUNICATION, audio.mode)
            }
            val panelStayed = panelInFront()
            val ended = System.currentTimeMillis()
            val during = logSince(begin)
            // Lock can still start itself again just before the tap. What counts is what comes once the dialer was started.
            val dialerAt = checkNotNull(during.firstOrNull { "START u0" in it.second && "EmergencyDialer" in it.second }) { "the dialer was started" }.first
            val locks = during.filter { it.first >= dialerAt && "START u0" in it.second && LockActivity::class.java.name in it.second }
            report("callBehindPanel", "panelStayed=$panelStayed locks=${locks.map { it.first - dialerAt }} by=${lockStartsIn(during, dialerAt)}")
            assertEquals("Lock over a running call, ms after the dialer was started", emptyList<Long>(), locks.map { it.first - dialerAt })
            assertTrue(inFront("the panel was open, or this proves nothing"), panelStayed)
            callMode(audio, false)
            assertTrue(inFront("Lock is back after the call"), eventually {
                LockActivity.isShowing && lockStarted(ended)
            } || fromLock && eventually { LockActivity.isShowing && lockStarted(ended) }) // the panel's ten seconds start with the end of the call
            report("callEnded", drawing(logSince(ended), ended))
        } finally {
            callMode(audio, false)
            EscapeTestSupport.runShell(instrumentation, "cmd statusbar collapse")
        }
    }

    /**
     * The dialer closes the panel once it is drawn, up to two seconds after its start on a fresh phone. So the child pulls
     * it down again until it has stayed for two and a half seconds.
     */
    private fun steadyPanelOverTheDialer(sinceMs: Long) {
        assertTrue(inFront("the dialer opens"), eventually { dialerResumed(sinceMs) })
        var openSince = SystemClock.elapsedRealtime()
        assertTrue(inFront("the panel is open"), eventually {
            if (!panelInFront()) {
                EscapeTestSupport.runShell(instrumentation, "cmd statusbar expand-notifications")
                openSince = SystemClock.elapsedRealtime()
            }
            SystemClock.sleep(200L)
            SystemClock.elapsedRealtime() - openSince >= 2_500L && panelInFront()
        })
    }

    private fun dialerResumed(sinceMs: Long) =
        logSince(sinceMs).any { "wm_on_resume_called" in it.second && "EmergencyDialer" in it.second }

    private fun panelInFront() = "NotificationShade" in EscapeTestSupport.focusSummary(instrumentation)

    private fun lockStarted(sinceMs: Long) =
        logSince(sinceMs).any { "START u0" in it.second && LockActivity::class.java.name in it.second }

    /**
     * Without usage access, and nobody reports anything after the tap: the panel was open before the dialer could. An older
     * report of the home screen says nothing about now, so Lock stays away.
     */
    @Test
    fun aSilentDialerBehindThePanelKeepsLockAway() {
        usageAccess(false)
        val info = service().serviceInfo
        val events = info.eventTypes
        fun listen(types: Int) = instrumentation.runOnMainSync { service().serviceInfo = info.apply { eventTypes = types } }
        var begun = 0L
        try {
            panelOverTheDialer(
                before = {
                    begun = System.currentTimeMillis()
                    listen(0)
                    instrumentation.runOnMainSync {
                        @Suppress("UNCHECKED_CAST")
                        val reports = AccessibilityMonitorService::class.java.getDeclaredField("lastSeenMsByPkg")
                            .apply { isAccessible = true }.get(service()) as MutableMap<String, Long>
                        reports[checkNotNull(device.launcherPackageName)] = SystemClock.uptimeMillis()
                        // Seeing the dialer counts as its report. Here the panel is over it before the service can see it.
                        hook().set(service(), { real: WindowSnapshot ->
                            val dialer = (real.windows.map { it.packageName } + real.activePackage).any { it == "com.android.phone" }
                            if (dialer) WindowSnapshot("com.android.systemui", listOf(VisibleWindow("com.android.systemui"))) else real
                        })
                    }
                },
                panelOpen = {
                    // The panel covers the dialer before the service looks for the first time. From then on it looks by itself.
                    steadyPanelOverTheDialer(begun)
                    val look = AccessibilityMonitorService::class.java.getDeclaredField("dialerCheck").apply { isAccessible = true }
                    instrumentation.runOnMainSync { (look.get(service()) as Runnable).run() }
                },
                meanwhile = {
                    // The panel really was open over the dialer all this time, so what the service was told is what there is.
                    // With Lock over it the row fails below, with its times.
                    if (!LockActivity.isShowing) {
                        assertTrue(inFront("the panel is still open over the dialer"), panelInFront())
                        assertTrue(inFront("the dialer is behind the panel"), "EmergencyDialer" in EscapeTestSupport.focusSummary(instrumentation))
                    }
                    instrumentation.runOnMainSync { hook().set(service(), null) }
                    listen(events)
                },
            )
        } finally {
            instrumentation.runOnMainSync { hook().set(service(), null) }
            listen(events)
        }
    }

    /** Android only takes the call mode from an app that may change audio settings, and keeps it for one that acts as the phone app. */
    private fun callMode(audio: android.media.AudioManager, running: Boolean) {
        val shell = instrumentation.getUiAutomation(android.app.UiAutomation.FLAG_DONT_SUPPRESS_ACCESSIBILITY_SERVICES)
        val wanted = if (running) android.media.AudioManager.MODE_IN_COMMUNICATION else android.media.AudioManager.MODE_NORMAL
        shell.adoptShellPermissionIdentity(android.Manifest.permission.MODIFY_AUDIO_SETTINGS, android.Manifest.permission.MODIFY_PHONE_STATE)
        try {
            audio.mode = wanted
        } finally {
            shell.dropShellPermissionIdentity()
        }
        assertTrue("Android took the audio mode", eventually { audio.mode == wanted })
    }

    /**
     * Without usage access the doubt ends with the panel: the child left the dialer for the home screen, and the panel is
     * open over it. Once it closes, Lock is back within a second. Five rounds in a row.
     */
    @Test
    fun theDoubtWithoutUsageAccessEndsWithThePanel() {
        usageAccess(false)
        repeat(MEASURED_ROUNDS) { round ->
            if (round > 0) closeOurScreens()
            doubtEndsWithThePanel()
        }
    }

    private fun doubtEndsWithThePanel() {
        lock()
        val begin = System.currentTimeMillis()
        tap(R.string.lock_emergency_call)
        assertTrue(inFront("the dialer opens"), eventually { "EmergencyDialer" in EscapeTestSupport.focusSummary(instrumentation) })
        EscapeTestSupport.runShell(instrumentation, "cmd statusbar expand-notifications")
        SystemClock.sleep(1_000L)
        EscapeTestSupport.pressHomeNow(instrumentation)
        EscapeTestSupport.runShell(instrumentation, "cmd statusbar expand-notifications")
        SystemClock.sleep(4_000L)
        val closing = System.currentTimeMillis()
        EscapeTestSupport.runShell(instrumentation, "cmd statusbar collapse")
        SystemClock.sleep(4_000L)
        val log = logSince(begin)
        val focus = log.filter { "Focus entering" in it.second && it.first >= begin }
        val since = focus.takeLastWhile { LockActivity::class.java.name in it.second }.firstOrNull()?.first
        report("doubtEnds", "lockAfterClosing=${since?.minus(closing)} by=${lockStartsIn(log, begin)}")
        assertTrue("Lock is in front ${since?.minus(closing)} ms after the panel closed", since != null && since - closing <= 1_000L)
        assertTrue(inFront("Lock is in front"), lockVisible())
    }

    private fun homesSince(fromMs: Long) =
        logSince(fromMs).count { "START u0" in it.second && "android.intent.category.HOME" in it.second }

    private fun usageAccess(allowed: Boolean) {
        EscapeTestSupport.runShell(instrumentation, "appops set ${app.packageName} GET_USAGE_STATS ${if (allowed) "allow" else "ignore"}")
    }

    /** SOS or a call comes up during the wait, with the panel open. Nothing presses Home on them. */
    @Test
    fun anSosDuringTheWaitWithThePanelOpenGetsNoHome() = noHomeOfOursDuringTheWait(sosStays = true) {
        SosActivity.noteOpening()
        app.startActivity(Intent(app, SosActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
    }

    @Test
    fun aCallDuringTheWaitWithThePanelOpenGetsNoHome() {
        val audio = app.getSystemService(android.media.AudioManager::class.java)
        try {
            noHomeOfOursDuringTheWait(sosStays = false, isUp = { audio.mode == android.media.AudioManager.MODE_IN_COMMUNICATION }) {
                callMode(audio, true)
            }
        } finally {
            callMode(audio, false)
        }
    }

    private fun noHomeOfOursDuringTheWait(sosStays: Boolean, isUp: () -> Boolean = { true }, comesUp: () -> Unit) {
        lock()
        val begin = System.currentTimeMillis()
        tap(R.string.lock_emergency_call)
        EscapeTestSupport.pressHomeNow(instrumentation)
        EscapeTestSupport.runShell(instrumentation, "cmd statusbar expand-notifications")
        SystemClock.sleep(1_000L)
        val cameUp = System.currentTimeMillis() - begin
        comesUp()
        var notUp: Long? = null
        repeat(40) {
            SystemClock.sleep(100L)
            if (notUp == null && !isUp()) notUp = System.currentTimeMillis() - begin
        }
        val homes = homesSince(begin)
        val log = logSince(begin)
        report("vetoed", "sos=$sosStays cameUp=$cameUp notUp=$notUp ours=${log.count { "Home first, then Lock" in it.second }} ${drawing(log, begin)}")
        assertTrue("it was there the whole time, or this proves nothing: gone after $notUp ms", notUp == null)
        assertEquals("only the child's own Home", 1, homes)
        if (sosStays) assertTrue(inFront("SOS is in front"), SosActivity.isResumed)
    }

    /**
     * The dialer was in front, so the wait is over. The child is on the home screen by then, with the panel open, and Android
     * tells the service nothing more. Lock still comes back.
     */
    @Test
    fun lockComesBackWhenAndroidSaysNothingAfterTheDialer() {
        val dialer = checkNotNull(Intent("com.android.phone.EmergencyDialer.DIAL").resolveActivity(app.packageManager)).packageName
        val info = service().serviceInfo
        val events = info.eventTypes
        lock()
        val begin = System.currentTimeMillis()
        try {
            instrumentation.runOnMainSync { service().serviceInfo = info.apply { eventTypes = 0 } }
            // Lock can pause for a moment while it is still opening. The pause after the tap is the one that counts.
            whenPaused(LockActivity::class.java, { LockActivity.dialerOpening.remainingMs(SystemClock.elapsedRealtime()) > 0L }) {
                deliver(dialer, dialer, "com.android.phone.EmergencyDialer")
            }
            tap(R.string.lock_emergency_call)
            EscapeTestSupport.pressHomeNow(instrumentation)
            EscapeTestSupport.runShell(instrumentation, "cmd statusbar expand-notifications")
            SystemClock.sleep(7_000L)
            val log = logSince(begin)
            val tapped = checkNotNull(log.firstOrNull { "START u0" in it.second && "EmergencyDialer" in it.second }) { "the dialer was started" }.first
            assertTrue("the dialer was seen", log.any { "one more look when the wait would be over" in it.second })
            val started = log.firstOrNull { it.first >= tapped && "START u0" in it.second && LockActivity::class.java.name in it.second }?.first
            report("noEvents", "lockStarted=${started?.minus(tapped)}")
            assertTrue("Lock starts ${started?.minus(tapped)} ms after the tap", started != null && started - tapped <= 4_000L)
            assertTrue(inFront("Lock is in front"), lockVisible())
        } finally {
            instrumentation.runOnMainSync { service().serviceInfo = info.apply { eventTypes = events } }
        }
    }

    /**
     * [MEASURED_ROUNDS] rounds of a time in ms, judged by [LOCK_LIMIT_MS]. How many were over one second is written down. A round
     * without a time (null) had the dialer in front to the end. It is done again, and how many there were is written down too.
     */
    private fun measured(key: String, round: () -> Long?) {
        val times = mutableListOf<Long>()
        var leftOut = 0
        while (times.size < MEASURED_ROUNDS) {
            if (times.size + leftOut > 0) closeOurScreens()
            val time = round()
            if (time != null) times += time else leftOut += 1
            assertTrue("$leftOut rounds left out, too few were measured: $times ms", leftOut < MEASURED_ROUNDS)
        }
        report("measured", "row=$key over1s=${times.count { it > 1_000L }} of=${times.size} leftOut=$leftOut times=$times")
        assertTrue("Lock is back at once: $times ms", times.all { it <= LOCK_LIMIT_MS })
    }

    /** Milliseconds from the end of the wait until Lock is in front for good, or null when the dialer was in front to the end. */
    private fun homeAndPanelDuringTheWait(): Long? {
        lock()
        val begin = System.currentTimeMillis()
        tap(R.string.lock_emergency_call)
        EscapeTestSupport.pressHomeNow(instrumentation)
        EscapeTestSupport.runShell(instrumentation, "cmd statusbar expand-notifications")
        SystemClock.sleep(7_000L)
        val log = logSince(begin)
        val tapped = log.firstOrNull { "START u0" in it.second && "EmergencyDialer" in it.second }?.first ?: begin
        val focus = log.filter { "Focus entering" in it.second && it.first >= tapped }
        val lockSince = focus.takeLastWhile { LockActivity::class.java.name in it.second }.firstOrNull()?.first
        val dialerUp = log.any { "wm_on_resume_called" in it.second && "EmergencyDialer" in it.second }
        report("panelInWait", "dialerUp=$dialerUp lockSince=${lockSince?.minus(tapped)} ${drawing(log, tapped)} focus=${focus.map { FOCUSED.find(it.second)?.groupValues?.get(1) }}")
        if (lockSince == null && dialerCameLast(log)) return null
        assertTrue("Lock is in front, with the panel closed: ${focus.map { it.second }}", lockSince != null)
        return lockSince!! - tapped - DialerOpening.LIMIT_MS
    }

    /**
     * How long the child sees the other app: from Android's own launch line ("Displayed") until Lock has the focus. A try whose log
     * shows that the app never came up is left out and done again. Without that proof a try that has no time counts as too late.
     * [halfInBigCount]: at least half within a second is asked over all rounds of a big count, not of these few, see [LOCK_LIMIT_MS].
     */
    private fun lockIsBackOverAnotherApp(
        key: String, whileOpen: () -> Unit = {}, start: ((String) -> Unit)? = null,
        limitMs: Long = LOCK_LIMIT_MS, halfInBigCount: Boolean = false, before: () -> Unit,
    ) {
        val times = mutableListOf<Long>()
        repeat(MEASURED_ROUNDS * 3) {
            // Only an app that starts fresh gets a "Displayed" line.
            EscapeTestSupport.runShell(instrumentation, "am force-stop ${blocked.packageName}")
            lock()
            before()
            val started = System.currentTimeMillis()
            // From the shell: Android holds an app's own start back for five seconds after Home.
            val target = checkNotNull(app.packageManager.getLaunchIntentForPackage(blocked.packageName)?.component).flattenToString()
            if (start != null) start(target) else EscapeTestSupport.runShell(instrumentation, "am start -n $target")
            assertTrue(inFront("the other app opens"), eventually { opened(blocked.packageName) || lockVisible() })
            val noticed = SystemClock.elapsedRealtime()
            whileOpen()
            assertTrue(inFront("Lock is back over the other app"), eventually { lockVisible() })
            val oldClock = SystemClock.elapsedRealtime() - noticed
            SystemClock.sleep(1_500L)
            val log = logSince(started)
            val otherApp = "${blocked.packageName}/"
            fun first(what: String, whose: String, from: Long = started) =
                log.firstOrNull { it.first >= from && what in it.second && whose in it.second }?.first
            // Both of Android's own times are written down. "Displayed" decides.
            // Lock can be faster than the app's first picture. Then the time starts earlier, when the app came to the front.
            val screen = checkNotNull(ComponentName.unflattenFromString(target)).className
            val displayed = first("Displayed ", otherApp) ?: first("wm_on_resume_called", screen)
            val launched = first("wm_activity_launch_time", otherApp)
            val resumed = displayed?.let { first("wm_on_resume_called", LockActivity::class.java.name, it)?.minus(it) }
            val sinceStart = first("Focus entering", LockActivity::class.java.name)?.minus(started)
            val visible = displayed?.let { first("Focus entering", LockActivity::class.java.name, it)?.minus(it) }
            report(
                key,
                "displayedAfter=${displayed?.minus(started)} launchTimeAfter=${launched?.minus(started)} " +
                    "lockResumed=$resumed lockFocused=$visible lockAfterStart=$sinceStart oldClock=$oldClock measured=${visible != null} ${drawing(log, started)}",
            )
            if (visible == null) {
                // The resume line names the screen only, the others name the app too.
                val seen = log.filter { (_, line) ->
                    "wm_on_resume_called" in line && screen in line || otherApp in line && ("Focus entering" in line || "Displayed " in line)
                }
                assertTrue("no time, and the other app was up: $seen", seen.isEmpty() && log.any { "START u0" in it.second && otherApp in it.second })
            } else {
                times += visible
            }
            if (times.size == MEASURED_ROUNDS) {
                // Judged after the last round, so that a slow phone is measured as often as a fast one.
                assertTrue("Lock is back at once, not only when the wait is over: $times ms", times.all { it <= limitMs })
                if (!halfInBigCount) assertTrue("at least half within a second: $times", times.count { it <= 1_000L } * 2 >= times.size)
                return
            }
            LockState.clear(app)
            device.pressHome()
        }
        throw AssertionError("measured only ${times.size} of $MEASURED_ROUNDS rounds")
    }

    /**
     * What is ours and what is Android's: every Home and every start of Lock from [fromMs] on, and when Android had drawn Lock.
     * It only explains a time. No round is judged by it or left out for it.
     */
    private fun drawing(log: List<Pair<Long, String>>, fromMs: Long): String {
        fun all(what: String, whose: String) =
            log.filter { it.first >= fromMs && what in it.second && whose in it.second }.map { it.first - fromMs }.joinToString(",").ifEmpty { "none" }
        val lock = LockActivity::class.java.name
        return "homes=${all("START u0", "android.intent.category.HOME")} lockStarts=${all("START u0", lock)} lockDrawn=${all("Displayed ", lock)} lockFocused=${all("Focus entering", lock)}"
    }

    /** Android's own log since [fromMs], with the time of each line. */
    private fun logSince(fromMs: Long): List<Pair<Long, String>> {
        val since = String.format(java.util.Locale.US, "%d.%03d", fromMs / 1000, fromMs % 1000)
        return EscapeTestSupport.runShell(instrumentation, "logcat -d -b events,main,system -v epoch -T $since").lines()
            .mapNotNull { line -> LOG_TIME.find(line)?.let { (it.groupValues[1] + it.groupValues[2]).toLong() to line } }
    }

    @Test
    fun lockIsInFrontWhenTheScreenIsSwitchedOnAgain() = lockIsInFrontAfterDark {}

    /** The hardest case: the phone went dark while the wait for the dialer held Lock back and another app was opening. */
    @Test
    fun lockIsInFrontAfterDarkWithAnotherAppBehindIt() = lockIsInFrontAfterDark {
        tap(R.string.lock_emergency_call)
        EscapeTestSupport.pressHomeNow(instrumentation)
        val target = checkNotNull(app.packageManager.getLaunchIntentForPackage(blocked.packageName)?.component).flattenToString()
        EscapeTestSupport.runShell(instrumentation, "am start -n $target")
    }

    /** SOS was closed before the screen went dark, so nothing waits for it. */
    @Test
    fun lockIsInFrontAfterDarkWhenSosWasClosed() = lockIsInFrontAfterDark {
        openSosAndPress()
        assertNotNull(inFront("the child sees that it was sent"), device.wait(Until.findObject(text(R.string.sos_sent_title)), WAIT_MS))
        tap(R.string.sos_close)
        assertTrue(inFront("Lock is back"), eventually { lockVisible() })
    }

    /** SOS was in front when the screen went dark, but never comes back: then Lock comes. */
    @Test
    fun lockComesWhenSosIsNotBackAfterDark() = afterDarkWithSos("sosGone") { started ->
        wake()
        assertTrue(inFront("Lock is in front"), eventually { lockVisible() })
        SystemClock.sleep(1_500L)
        assertTrue(inFront("Lock stays"), lockVisible())
        lockFocusedAfter(started)
    }

    /** The wait after a dark screen is for SOS only, so Home is no way to use it. */
    @Test
    fun homeRightAfterDarkGetsNoWait() = afterDarkWithSos("homeAfterDark", sosStays = true) {
        wake()
        lockFocusedAfterHome("homeAfterDark")
    }

    /**
     * The child presses Home. Two times are written down until Lock has the focus: from the press, and from the moment the
     * home screen can take a tap. The second is what the child has of it, and it is returned.
     */
    private fun lockFocusedAfterHome(key: String): Long {
        val pressed = System.currentTimeMillis()
        EscapeTestSupport.pressHomeNow(instrumentation)
        assertTrue(inFront("Lock is in front"), eventually { lockVisible() })
        SystemClock.sleep(1_000L)
        val home = "${device.launcherPackageName}/"
        val log = logSince(pressed)
        fun first(what: String, whose: String) = log.firstOrNull { what in it.second && whose in it.second }?.first
        val lock = checkNotNull(first("Focus entering", LockActivity::class.java.name)) { "Lock came after Home" }
        val focused = first("Focus entering", home)
        report(
            "homeTimes",
            "row=$key homeFocused=${focused?.minus(pressed)} sosStopped=${first("wm_on_stop_called", SosActivity::class.java.name)?.minus(pressed)} " +
                "lockResumed=${first("wm_on_resume_called", LockActivity::class.java.name)?.minus(pressed)} lockFocused=${lock - pressed} " +
                drawing(log, pressed),
        )
        // Never in front, or only after Lock was: then the child never had it.
        return lock - (focused?.takeIf { it < lock } ?: lock)
    }

    @Test
    fun homeFromASentSosGetsLockAtOnce() {
        var sent = 0
        measured("homeFromSos") {
            sentSos()
            sent += 1
            lockFocusedAfterHome("homeFromSos").also { assertEquals("one alert for each press", sent, alerts()) }
        }
    }

    /** The alert has no network. SOS is not over then, and the alert arrives once when the network is back. */
    @Test
    fun homeWhileTheAlertWaitsForTheNetwork() {
        server.alertsOffline = true
        lock()
        openSosAndPress()
        assertTrue(inFront("the countdown ends"), device.wait(Until.gone(text(R.string.sos_stay_calm)), WAIT_MS) == true)
        SystemClock.sleep(1_000L)
        EscapeTestSupport.pressHomeNow(instrumentation)
        assertFalse("an alert that waits is not over", SosActivity.canBeLeft)
        assertTrue(inFront("Lock is in front"), eventually { lockVisible() })
        assertEquals("nothing arrived yet", 0, alerts())
        server.alertsOffline = false
        val until = SystemClock.elapsedRealtime() + 60_000L
        while (alerts() == 0 && SystemClock.elapsedRealtime() < until) SystemClock.sleep(100)
        SystemClock.sleep(3_000L)
        assertEquals("one alert", 1, alerts())
    }

    /** Home and straight back: once SOS is in front again, Lock never comes on top of it. */
    @Test
    fun homeAndStraightBackKeepsSosInFront() {
        sentSos()
        repeat(3) {
            val pressed = System.currentTimeMillis()
            EscapeTestSupport.pressHomeNow(instrumentation)
            // Otherwise Home can land after SOS was asked back. From here on the check for Lock runs against the way back.
            assertTrue("SOS is left", eventually { !SosActivity.isResumed })
            val back = Intent(app, SosActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK).putExtra(SosActivity.EXTRA_REOPEN, true)
            app.startActivity(back)
            SystemClock.sleep(5_000L)
            val focus = logSince(pressed).filter { "Focus entering" in it.second }.map { it.second }
            val sinceSos = focus.dropWhile { SosActivity::class.java.name !in it }
            report("sosBack", "back=${sinceSos.isNotEmpty()} focus=${focus.map { line -> FOCUSED.find(line)?.groupValues?.get(1) }}")
            assertEquals("one alert", 1, alerts())
            // Lock was started in the same moment and SOS never got to the front: that says nothing about Lock over SOS.
            if (sinceSos.isEmpty()) {
                assertTrue(inFront("then Lock is in front"), lockVisible())
                app.startActivity(back)
                assertTrue(inFront("SOS can be opened over that Lock"), eventually { SosActivity.isResumed })
                return@repeat
            }
            assertFalse("Lock on top of SOS: $focus", sinceSos.any { LockActivity::class.java.name in it })
            assertTrue(inFront("SOS is in front"), device.hasObject(text(R.string.sos_sent_title)))
            return
        }
        throw AssertionError("not measured in three tries")
    }

    @Test
    fun aSentSosIsBackAfterTheScreenWasOff() {
        sentSos()
        device.sleep()
        try {
            assertTrue("the screen is dark", eventually { !device.isScreenOn })
            SystemClock.sleep(3_000L)
        } finally {
            wake()
        }
        assertNotNull(inFront("SOS is back"), device.wait(Until.findObject(text(R.string.sos_sent_title)), WAIT_MS))
        assertFalse(inFront("Lock over SOS"), device.wait(Until.hasObject(text(R.string.lock_locked_title)), 5_000L) == true)
        assertEquals("one alert", 1, alerts())
    }

    private fun closeSos() = app.startActivity(
        Intent(app, SosActivity::class.java)
            .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            .putExtra(SosActivity.EXTRA_DISMISS, true),
    )

    /** Between two rounds: as at the start of a test. */
    private fun closeOurScreens() {
        closeSos()
        EscapeTestSupport.clearLockAndDismiss(app)
        device.pressHome()
        device.wait(Until.gone(By.pkg(app.packageName)), 3_000L)
    }

    private fun sentSos() {
        lock()
        openSosAndPress()
        assertNotNull(inFront("the child sees that it was sent"), device.wait(Until.findObject(text(R.string.sos_sent_title)), WAIT_MS))
    }

    /** The same with another app. The test starts it the way a tap on a notification would. */
    @Test
    fun anotherAppRightAfterDarkGetsNoWait() = afterDarkWithSos("appAfterDark", sosStays = true) {
        EscapeTestSupport.runShell(instrumentation, "am force-stop ${blocked.packageName}")
        val target = checkNotNull(app.packageManager.getLaunchIntentForPackage(blocked.packageName)?.component).flattenToString()
        wake()
        val start = System.currentTimeMillis()
        EscapeTestSupport.runShell(instrumentation, "am start -n $target")
        assertTrue(inFront("Lock is in front"), eventually { lockVisible() })
        SystemClock.sleep(1_500L)
        // From the moment the app can be seen. If Lock was there first, the app never was.
        val displayed = logSince(start).firstOrNull { "Displayed ${blocked.packageName}/" in it.second }?.first ?: start
        lockFocusedAfter(displayed)
    }

    /** SOS was sent and is in front, the screen goes dark for longer than every wait, and [then] says when Lock had the focus. */
    private fun afterDarkWithSos(key: String, sosStays: Boolean = false, then: (Long) -> Long?) {
        lock()
        openSosAndPress()
        assertNotNull(inFront("the child sees that it was sent"), device.wait(Until.findObject(text(R.string.sos_sent_title)), WAIT_MS))
        device.sleep()
        try {
            assertTrue("the screen is dark", eventually { !device.isScreenOn })
            SystemClock.sleep(6_000L)
            if (!sosStays) {
                val tasks = app.getSystemService(android.app.ActivityManager::class.java).appTasks
                tasks.filter { it.taskInfo?.baseActivity?.className == SosActivity::class.java.name }.forEach { it.finishAndRemoveTask() }
            }
            SystemClock.sleep(6_000L)
            val focused = then(System.currentTimeMillis())
            report("afterDark", "row=$key lockFocused=$focused")
            // No line means that Lock had the focus already.
            assertTrue("Lock comes at once: $focused ms", focused == null || focused <= (if (sosStays) LOCK_LIMIT_MS else 2_000L))
        } finally {
            wake()
        }
    }

    private fun wake() {
        device.wakeUp()
        EscapeTestSupport.runShell(instrumentation, "wm dismiss-keyguard")
    }

    private fun lockFocusedAfter(fromMs: Long): Long? =
        logSince(fromMs).firstOrNull { "Focus entering" in it.second && LockActivity::class.java.name in it.second }?.first?.minus(fromMs)

    /** The child switches the screen on again and taps at once: Lock is there first, and no other app gets a tap. */
    private fun lockIsInFrontAfterDark(before: () -> Unit) {
        EscapeTestSupport.runShell(instrumentation, "am force-stop ${blocked.packageName}")
        val begin = System.currentTimeMillis()
        lock()
        before()
        device.sleep()
        try {
            assertTrue("the screen is dark", eventually { !device.isScreenOn })
            // Longer than every wait that holds Lock back.
            SystemClock.sleep(12_000L)
            val started = System.currentTimeMillis()
            wake()
            repeat(20) {
                device.click(device.displayWidth / 2, device.displayHeight / 3)
                SystemClock.sleep(50)
            }
            SystemClock.sleep(1_500L)
            assertTrue(inFront("Lock is in front, screen on=${device.isScreenOn}"), eventually { lockVisible() })
            // Android writes a line only when a tap reaches other windows than the tap before. None: the same ones again.
            val touched = logSince(begin).filter { "input_interaction" in it.second }
            val after = touched.filter { it.first >= started }
            val windows = after.ifEmpty { touched.takeLast(1) }.map { it.second }
            val lockName = LockActivity::class.java.name
            val others = windows.count { "${blocked.packageName}/" in it }
            report(
                "afterDark",
                "lockFocused=${lockFocusedAfter(started)} tapsOnLock=${windows.count { lockName in it }} " +
                    "tapsOnTheOtherApp=$others newLines=${after.size}",
            )
            assertTrue("the taps are in the log", windows.isNotEmpty())
            assertEquals("no other app gets a tap", 0, others)
        } finally {
            wake()
        }
    }

    @Test
    fun fiveTapsEndWithTheDialerInFront() {
        lock()
        val button = checkNotNull(device.wait(Until.findObject(text(R.string.lock_emergency_call)), WAIT_MS)).visibleCenter
        repeat(5) { device.click(button.x, button.y) }
        assertTrue(inFront("the dialer opens"), device.wait(Until.gone(By.pkg(app.packageName)), WAIT_MS) == true)
        assertFalse(inFront("Lock over the dialer"), device.wait(Until.hasObject(text(R.string.lock_locked_title)), 5_000L) == true)
    }

    @Test
    fun aBlockedAppDoesNotCloseSosOpenedFromLock() {
        lock()
        sosSurvives { tap(R.string.c02_send_sos_row) }
    }

    @Test
    fun aBlockedAppDoesNotCloseSosOpenedFromTheBlockScreen() {
        rules(block = true)
        EscapeTestSupport.awaitActivityResumed(app, BlockActivity::class.java) { app.startActivity(blocked.intent) }
        sosSurvives { tap(R.string.c02_send_sos_row) }
    }

    @Test
    fun aBlockedAppDoesNotCloseSosOpenedFromChildHome() {
        openChildHome()
        sosSurvives { tap(R.string.c02_send_sos_row) }
    }

    @Test
    fun aBlockedAppDoesNotCloseSosOpenedFromTheTile() {
        val tile = ComponentName(app, SosTileService::class.java).flattenToString()
        EscapeTestSupport.runShell(instrumentation, "cmd statusbar add-tile $tile")
        try {
            // As a child does it: the panel is open first, and the tile is in it.
            val label = Pattern.compile(".*" + Pattern.quote(app.getString(R.string.sos_tile_label)) + ".*", Pattern.DOTALL)
            val there = (1..3).any {
                EscapeTestSupport.runShell(instrumentation, "cmd statusbar expand-settings")
                // Android can open the tiles on their last page of three. The new tile is on the first, so go back page by page.
                device.wait(Until.hasObject(By.desc(label)), 2_000L) == true || (1..3).any {
                    previousTilePage()
                    device.wait(Until.hasObject(By.desc(label)), 1_000L) == true
                }
            }
            assertTrue("the tile is in the panel: ${if (there) "" else inPanel()}", there)
            sosSurvives { EscapeTestSupport.runShell(instrumentation, "cmd statusbar click-tile $tile") }
        } finally {
            EscapeTestSupport.runShell(instrumentation, "cmd statusbar remove-tile $tile")
        }
    }

    @Test
    fun aBlockedPageDoesNotCloseSos() {
        lock()
        val leave = AccessibilityMonitorService::class.java
            .getDeclaredMethod("leaveBlockedPage", UrlCategoryGuard.Action::class.java).apply { isAccessible = true }
        sosSurvives(
            atTheWorstMoment = {
                assertEquals(true, leave.invoke(service(), UrlCategoryGuard.Action.BACK))
                assertEquals(true, leave.invoke(service(), UrlCategoryGuard.Action.HOME))
            },
        ) { tap(R.string.c02_send_sos_row) }
    }

    /** The Google app is blocked, and its search bar on the home screen reports something. No window is named. */
    @Test
    fun theSearchBarOfABlockedGoogleAppDoesNotCloseSos() {
        rules(block = true, packageName = GOOGLE)
        openChildHome()
        sosSurvives(atTheWorstMoment = { deliver(GOOGLE, null, "android.widget.FrameLayout") }) { tap(R.string.c02_send_sos_row) }
    }

    @Test
    fun aBlockedAppDuringTheCountdownDoesNotStopTheAlert() {
        rules(block = true)
        lock()
        openSosAndPress()
        SystemClock.sleep(2_000L)
        instrumentation.runOnMainSync { deliver(blocked.packageName, blocked.packageName, "android.app.Activity") }
        assertNotNull(inFront("the child sees that it was sent"), device.wait(Until.findObject(text(R.string.sos_sent_title)), WAIT_MS))
        assertEquals("one alert", 1, alerts())
    }

    /** Android removes the screen before it is up: our service opens it once more, and one press is one alert. */
    @Test
    fun aRemovedSosScreenComesBackOnce() {
        lock()
        val created = AtomicInteger()
        val watch = object : Lifecycle() {
            override fun onActivityCreated(activity: Activity, savedInstanceState: Bundle?) {
                if (activity is SosActivity && created.getAndIncrement() == 0) activity.finish()
            }
        }
        app.registerActivityLifecycleCallbacks(watch)
        try {
            EscapeTestSupport.awaitActivityResumed(app, SosActivity::class.java) { tap(R.string.c02_send_sos_row) }
            tap(R.string.sos_button)
            assertNotNull(inFront("the child sees that it was sent"), device.wait(Until.findObject(text(R.string.sos_sent_title)), WAIT_MS))
            SystemClock.sleep(3_000L)
            assertEquals("opened once more, not twice", 2, created.get())
            assertEquals("one alert", 1, alerts())
        } finally {
            app.unregisterActivityLifecycleCallbacks(watch)
        }
    }

    @Test
    fun sosClosedByTheChildDoesNotComeBack() {
        lock()
        EscapeTestSupport.awaitActivityDestroyed(app, SosActivity::class.java) {
            EscapeTestSupport.awaitActivityResumed(app, SosActivity::class.java) { tap(R.string.c02_send_sos_row) }
            device.pressBack()
        }
        assertTrue(inFront("SOS closes"), device.wait(Until.gone(text(R.string.sos_button)), WAIT_MS) == true)
        assertFalse(inFront("SOS after Back"), device.wait(Until.hasObject(text(R.string.sos_button)), 4_000L) == true)
        assertEquals("no alert", 0, alerts())
    }

    @Test
    fun aCancelledCountdownSendsNothingAndDoesNotComeBack() {
        lock()
        openSosAndPress()
        tap(R.string.sos_cancel)
        tap(R.string.sos_close)
        assertTrue(inFront("SOS closes"), device.wait(Until.gone(text(R.string.sos_button)), WAIT_MS) == true)
        assertFalse(inFront("SOS after Cancel"), device.wait(Until.hasObject(text(R.string.sos_button)), 6_000L) == true)
        assertEquals("no alert", 0, alerts())
    }

    /** The countdown is over and the alert is on its way: leaving the screen does not stop it. */
    @Test
    fun leavingTheScreenDoesNotStopAnAlertOnItsWay() {
        server.alertDelayMs = 2_000L
        openSosAndPress()
        assertTrue(inFront("the countdown ends"), device.wait(Until.gone(text(R.string.sos_stay_calm)), WAIT_MS) == true)
        assertEquals("the alert is still on its way", 0, alerts())
        EscapeTestSupport.pressHomeNow(instrumentation)
        assertTrue("the alert arrives", eventually { alerts() == 1 })
    }

    /** Written down, not judged: what a countdown does while something else is in front for three seconds. */
    @Test
    fun whatACountdownDoesWhileCoveredForThreeSeconds() = coverTheCountdown(3_000L)

    @Test
    fun whatACountdownDoesWhileCoveredPastItsEnd() = coverTheCountdown(8_000L)

    private fun coverTheCountdown(coverMs: Long) {
        openSosAndPress()
        val pressed = SystemClock.elapsedRealtime()
        SystemClock.sleep(1_000L)
        app.startActivity(Intent(android.provider.Settings.ACTION_DATE_SETTINGS).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
        SystemClock.sleep(coverMs)
        val whileCovered = alerts()
        app.startActivity(
            Intent(app, SosActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK).putExtra(SosActivity.EXTRA_REOPEN, true),
        )
        while (alerts() == 0 && SystemClock.elapsedRealtime() - pressed < 20_000L) SystemClock.sleep(50)
        report("covered", "forMs=$coverMs sentWhileCovered=$whileCovered sent=${alerts()} afterPressMs=${SystemClock.elapsedRealtime() - pressed}")
    }

    /** The countdown holds the block back, and then the block comes by itself: the app reports nothing any more. */
    @Test
    fun aBlockHeldBackForTheCountdownComesByItself() {
        rules(block = true)
        openSosAndPress()
        EscapeTestSupport.pressHomeNow(instrumentation)
        val target = checkNotNull(app.packageManager.getLaunchIntentForPackage(blocked.packageName)?.component).flattenToString()
        // Otherwise Home can land after the app's start, and then the app never was in front.
        eventually { opened(device.launcherPackageName) }
        EscapeTestSupport.awaitActivityResumed(app, BlockActivity::class.java, timeoutMs = 15_000L) {
            EscapeTestSupport.runShell(instrumentation, "am start -n $target")
        }
        // Written down, not judged here: whether the alert goes out when the child opens another app at once.
        report("leftCountdown", "alerts=${alerts()}")
    }

    /**
     * SOS is opened and pressed, and a blocked app is in front, all within the first two seconds after the tap that opened
     * SOS. The press is one alert, and the block screen comes: at once, or after SOS, when SOS itself comes back over the app
     * (it does that once in these two seconds). Three rounds. One in which the app was later than two seconds, or never in
     * front, doesn't count and is done again.
     */
    @Test
    fun aBlockedAppInTheFirstTwoSecondsGetsItsBlockScreen() {
        rules(block = true)
        val target = checkNotNull(app.packageManager.getLaunchIntentForPackage(blocked.packageName)?.component)
        val blocks = AtomicInteger()
        val sosResumes = AtomicInteger()
        val watch = object : Lifecycle() {
            override fun onActivityResumed(activity: Activity) {
                if (activity is BlockActivity) blocks.incrementAndGet()
                if (activity is SosActivity) sosResumes.incrementAndGet()
            }
        }
        val times = mutableListOf<Long?>()
        app.registerActivityLifecycleCallbacks(watch)
        try {
            while (times.count { it != null && it < 2_000L } < 3 && times.size < 10) {
                val alertsBefore = alerts()
                val blocksBefore = blocks.get()
                val opened = System.currentTimeMillis()
                EscapeTestSupport.awaitActivityResumed(app, SosActivity::class.java) {
                    SosActivity.noteOpening()
                    app.startActivity(Intent(app, SosActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
                }
                // An SOS tapped again on the open screen starts the countdown too. Finding the button takes too long for this row.
                app.startActivity(Intent(app, SosActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
                assertTrue(inFront("the countdown runs"), eventually { SosCountdown.isCounting && SosActivity.isResumed })
                val resumesBefore = sosResumes.get()
                EscapeTestSupport.pressHomeNow(instrumentation)
                // Otherwise Home can overtake the start of the app.
                val leaving = SystemClock.elapsedRealtime() + 500L
                while (SosActivity.isResumed && SystemClock.elapsedRealtime() < leaving) SystemClock.sleep(10L)
                EscapeTestSupport.runShell(instrumentation, "am start -n ${target.flattenToString()}")
                val end = SystemClock.elapsedRealtime() + 15_000L
                while (blocks.get() == blocksBefore && sosResumes.get() == resumesBefore && SystemClock.elapsedRealtime() < end) {
                    SystemClock.sleep(50L)
                }
                val direct = blocks.get() > blocksBefore
                val sosBack = sosResumes.get() > resumesBefore
                val arrived = logSince(opened)
                    .firstOrNull { "wm_on_resume_called" in it.second && target.className in it.second }?.first?.minus(opened)
                times += arrived
                val counts = arrived != null && arrived < 2_000L
                // The countdown and the sending end first, and a saved press would go out ten seconds after the tap.
                SystemClock.sleep(maxOf(0L, opened + 17_000L - System.currentTimeMillis()))
                assertEquals("one alert", alertsBefore + 1, alerts())
                val blockedBySos = blocks.get()
                closeSosAndWait()
                if (!direct && sosBack && blocks.get() == blockedBySos && !opened(blocked.packageName)) {
                    EscapeTestSupport.runShell(instrumentation, "am start -n ${target.flattenToString()}")
                }
                // Home can overtake the start of the app. Then it was never there, and there is nothing to block.
                val came = arrived == null && !sosBack || direct || eventually { blocks.get() > blockedBySos }
                report("firstTwoSeconds", "arrived=$arrived counts=$counts direct=$direct sosBack=$sosBack blocked=$came alerts=${alerts() - alertsBefore}")
                assertTrue(inFront("the block screen comes, app after $arrived ms, SOS back $sosBack"), came)
                assertEquals("one alert", alertsBefore + 1, alerts())
                EscapeTestSupport.runShell(instrumentation, "am force-stop ${blocked.packageName}")
                device.pressHome()
                SystemClock.sleep(2_500L) // two openings within two seconds are one for the service
            }
        } finally {
            app.unregisterActivityLifecycleCallbacks(watch)
        }
        report("firstTwoSeconds", "counted=${times.count { it != null && it < 2_000L }} of ${times.size}, times=$times")
        assertTrue("no timing evidence: $times", times.any { it != null && it < 2_000L })
    }

    @Test
    fun anSosArrivesWhenTheChildLeavesAfterOneSecond() = leaveDuringTheCountdown(1_000L)

    @Test
    fun anSosArrivesWhenTheChildLeavesAfterThreeSeconds() = leaveDuringTheCountdown(3_000L)

    @Test
    fun anSosArrivesWhenTheChildLeavesJustBeforeTheEnd() = leaveDuringTheCountdown(4_500L)

    private fun leaveDuringTheCountdown(afterMs: Long) = arrivesOnce { pressedAt ->
        SystemClock.sleep(maxOf(0L, pressedAt + afterMs - SystemClock.elapsedRealtime()))
        EscapeTestSupport.pressHomeNow(instrumentation)
        val target = checkNotNull(app.packageManager.getLaunchIntentForPackage(blocked.packageName)?.component).flattenToString()
        EscapeTestSupport.runShell(instrumentation, "am start -n $target")
    }

    @Test
    fun anSosArrivesWhenItsScreenIsRemoved() = arrivesOnce {
        SystemClock.sleep(1_000L)
        app.getSystemService(ActivityManager::class.java).appTasks
            .filter { it.taskInfo.baseActivity?.className == SosActivity::class.java.name }
            .also { assertEquals("the SOS task", 1, it.size) }
            .forEach { it.finishAndRemoveTask() }
    }

    @Test
    fun anSosArrivesUnderLock() = arrivesOnce {
        // In the first two seconds after the tap a covered SOS comes back once, and this row needs Lock to stay.
        SystemClock.sleep(SosOpening.REOPEN_AFTER_MS)
        lock()
        assertTrue(inFront("Lock covers SOS"), device.wait(Until.hasObject(text(R.string.lock_locked_title)), 4_000L) == true)
    }

    /** Away from its screen the countdown can still be stopped, by a notification that doesn't mention an SOS. */
    @Test
    fun cancelInTheNotificationStopsTheSos() {
        repeat(4) { round ->
            val before = alerts()
            val pressed = leaveDuringTheCountdown()
            if (round == 3) {
                // Three taps came too late on this emulator. What a tap on "Cancel" starts is still checked, without the tap.
                val action = app.getSystemService(NotificationManager::class.java).activeNotifications
                    .single { it.id == SosCountdownNotice.NOTIFICATION_ID }.notification.actions.single()
                assertTrue("the countdown still runs", SosCountdown.isCounting)
                action.actionIntent.send()
                report("cancel", "withoutTap=${SystemClock.elapsedRealtime() - pressed}")
                SystemClock.sleep(14_000L)
                assertEquals("no alert", before, alerts())
                assertTrue("nothing is left of the press", SosPendingStore.pending(app).isEmpty())
                return
            }
            EscapeTestSupport.runShell(instrumentation, "cmd statusbar expand-notifications")
            val cancel = device.wait(Until.findObject(cancelInNotice()), 3_000L)
            val at = cancel?.let { runCatching { it.visibleCenter }.getOrNull() }
            val shown = app.getSystemService(NotificationManager::class.java).activeNotifications.singleOrNull { it.id == SosCountdownNotice.NOTIFICATION_ID }?.notification
            // Android ignores taps on a notification that has just slid in for 0.7 seconds.
            SystemClock.sleep(700L)
            val tapped = SystemClock.elapsedRealtime() - pressed
            // A tap at the very end is another test. On a slow emulator this one can come too late; that is no answer, so it is done again.
            val inTime = at != null && shown != null && tapped < 4_500L
            report("cancel", "tapped=$tapped measured=$inTime")
            if (inTime) device.click(at!!.x, at.y)
            // The saved press would go out ten seconds after it.
            SystemClock.sleep(14_000L)
            device.pressHome()
            if (inTime) {
                assertEquals("no alert, tapped $tapped ms after the press", before, alerts())
                assertTrue("nothing is left of the press", SosPendingStore.pending(app).isEmpty())
                assertEquals("the words", app.getString(R.string.sos_countdown_notice), shown!!.extras.getCharSequence(Notification.EXTRA_TEXT).toString())
                assertEquals("nothing on the locked screen", Notification.VISIBILITY_SECRET, shown.visibility)
                assertTrue("Cancel asks for an unlocked phone", Build.VERSION.SDK_INT < Build.VERSION_CODES.S || shown.actions.single().isAuthenticationRequired)
                return
            }
            assertEquals("without a tap the alert goes out", before + 1, alerts())
            closeSosAndWait()
        }
    }

    /** Back in OSRA Kids while it counts: the same countdown is there, not a new one, and its own Cancel ends it. */
    @Test
    fun comingBackShowsTheSameCountdown() {
        repeat(3) {
            val before = alerts()
            leaveDuringTheCountdown()
            val press = checkNotNull(SosCountdown.press)
            val kids = checkNotNull(app.packageManager.getLaunchIntentForPackage(app.packageName)?.component).flattenToString()
            EscapeTestSupport.runShell(instrumentation, "am start -a android.intent.action.MAIN -c android.intent.category.LAUNCHER -n $kids")
            val cancel = device.wait(Until.findObject(text(R.string.sos_cancel)), 3_000L)
            val at = cancel?.let { runCatching { it.visibleCenter }.getOrNull() }
            val left = (SosCountdown.state.value as? SosStateMachine.State.Counting)?.remainingMs ?: 0L
            val sincePress = System.currentTimeMillis() - press.atMs
            // Too late on a slow emulator is no answer, so it is done again.
            val inTime = left > 300L
            report("comingBack", "found=${at != null} left=$left sincePress=$sincePress measured=$inTime")
            if (inTime) {
                checkNotNull(at) { inFront("the countdown and its Cancel are there again") }
                assertTrue("the same press", SosCountdown.press === press)
                assertTrue("no new five seconds: $left left, $sincePress after the press", left + sincePress <= 6_000L)
                device.click(at.x, at.y)
            }
            // The saved press would go out ten seconds after it.
            SystemClock.sleep(14_000L)
            device.pressHome()
            if (inTime) {
                assertEquals("no alert", before, alerts())
                assertTrue("nothing is left of the press", SosPendingStore.pending(app).isEmpty())
                return
            }
            assertEquals("without a tap the alert goes out", before + 1, alerts())
            closeSosAndWait()
        }
        throw AssertionError("not measured in three tries")
    }

    /** Whoever stands next to the child must not see it: it is in the panel, but Android doesn't show it by itself. */
    @Test
    fun theNoticeStaysInThePanel() {
        val pressed = leaveDuringTheCountdown()
        // Asked at once: it goes with the countdown, and looking at the screen can take a slow emulator that long.
        val shown = app.getSystemService(NotificationManager::class.java).activeNotifications.singleOrNull { it.id == SosCountdownNotice.NOTIFICATION_ID }?.notification
        report("cancel", "inPanel=${shown != null} asked=${SystemClock.elapsedRealtime() - pressed} counting=${SosCountdown.isCounting}")
        checkNotNull(shown) { "it is in the panel" }
        assertTrue("nothing at the top of the screen", device.wait(Until.findObject(cancelInNotice()), 2_500L) == null)
        val channel = app.getSystemService(NotificationManager::class.java).getNotificationChannel(shown.channelId)
        assertTrue("no sound", channel.sound == null)
        assertTrue("no vibration", !channel.shouldVibrate())
        assertEquals("hidden on the locked screen", Notification.VISIBILITY_SECRET, shown.visibility)
        assertTrue("the alert goes out", eventually { alerts() == 1 })
    }

    /** A parent clears an earlier SOS while a new one counts down: the new one goes on, on its screen and away from it. */
    @Test
    fun aParentsClearLeavesANewerCountdownAlone() {
        openSosAndPress()
        val press = checkNotNull(SosCountdown.press)
        clearFromTheParent("clear-1")
        // Also when the clear was already on its way to the screen as the child pressed.
        instrumentation.runOnMainSync {
            app.startActivity(
                Intent(app, SosActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                    .putExtra(SosActivity.EXTRA_DISMISS, true).putExtra(SosActivity.EXTRA_BY_PARENT, true),
            )
        }
        assertTrue("the countdown was still running", SosCountdown.isCounting)
        assertTrue("the alert goes out", eventually { alerts() == 1 })
        assertTrue("it is the same press", SosCountdown.press === press)
        assertTrue(inFront("SOS is still there"), SosActivity.isShowing)

        // Now the parent has it: a clear closes the screen.
        clearFromTheParent("clear-2")
        assertTrue(inFront("SOS is closed"), eventually { !SosActivity.isShowing })

        leaveDuringTheCountdown()
        clearFromTheParent("clear-3")
        assertTrue("the countdown was still running", SosCountdown.isCounting)
        assertFalse(inFront("SOS doesn't come back by itself"), SosActivity.isShowing)
        assertTrue("the second alert goes out", eventually { alerts() == 2 })
    }

    private fun clearFromTheParent(id: String) {
        val given = java.time.Instant.now()
        runBlocking { entry.commandDispatcher().dispatchAndAck("sos_clear", emptyMap(), id, given.toString()) }
    }

    /**
     * The child presses SOS and leaves for Home. Left within two seconds of the tap that opened it, SOS comes back once and
     * takes its notification away, so the child stays longer here. Returns when SOS was pressed.
     */
    private fun leaveDuringTheCountdown(): Long {
        EscapeTestSupport.awaitActivityResumed(app, SosActivity::class.java) {
            SosActivity.noteOpening()
            app.startActivity(Intent(app, SosActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
        }
        val button = checkNotNull(device.wait(Until.findObject(text(R.string.sos_button)), WAIT_MS)) { inFront("SOS is there") }.visibleCenter
        SystemClock.sleep(2_500L)
        val pressed = SystemClock.elapsedRealtime()
        // Without asking UiAutomator again: that waits until everything is quiet, and seconds count here.
        device.click(button.x, button.y)
        SystemClock.sleep(500L)
        EscapeTestSupport.pressHomeNow(instrumentation)
        SystemClock.sleep(500L)
        assertTrue("the countdown runs", SosCountdown.isCounting)
        return pressed
    }

    private fun closeSosAndWait() {
        app.startActivity(Intent(app, SosActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK).putExtra(SosActivity.EXTRA_DISMISS, true))
        SystemClock.sleep(1_500L)
    }

    private fun cancelInNotice() = By.pkg("com.android.systemui").text(Pattern.compile(app.getString(R.string.sos_cancel), Pattern.CASE_INSENSITIVE))

    @Test
    fun anSosArrivesUnderARing() {
        try {
            arrivesOnce {
                EscapeTestSupport.awaitActivityResumed(app, RingActivity::class.java) {
                    instrumentation.runOnMainSync { Ringer.start(app) }
                }
            }
        } finally {
            Ringer.stop(app, RingPolicy.StopSource.PARENT_COMMAND)
        }
    }

    @Test
    fun anSosArrivesUnderThePinScreen() {
        EscapeTestSupport.seedParentCode(app)
        arrivesOnce {
            EscapeTestSupport.awaitActivityResumed(app, TamperGuardActivity::class.java) {
                app.startActivity(
                    Intent(app, TamperGuardActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                        .putExtra(TamperGuardActivity.EXTRA_REASON, TamperGuardActivity.REASON_SETTINGS),
                )
            }
        }
    }

    /** "Cancel" wins as long as the alert is still on the phone, also when the countdown has just ended. */
    @Test
    fun cancelAtTheEndOfTheCountdownStillWins() {
        openSosAndPress()
        val end = SystemClock.elapsedRealtime() + 8_000L
        // The first moment after the countdown, on the thread that ends it.
        var cancelled = false
        while (!cancelled && SystemClock.elapsedRealtime() < end) {
            instrumentation.runOnMainSync {
                if (SosCountdown.state.value == SosStateMachine.State.Fired) {
                    cancelled = SosCountdown.cancel(app, untilItLeaves = true)
                    check(cancelled) { "the alert had left already" }
                }
            }
        }
        assertTrue("the countdown ended", cancelled)
        SystemClock.sleep(8_000L)
        assertEquals("no alert", 0, alerts())
        assertTrue("nothing is left of the press", SosPendingStore.pending(app).isEmpty())
    }

    @Test
    fun unpairingDeletesASavedPress() {
        openSosAndPress()
        assertTrue("the press is saved", eventually { SosPendingStore.pending(app).size == 1 })
        runBlocking { entry.agentSettings().clearPairing() }
        SystemClock.sleep(14_000L)
        assertEquals("no alert", 0, alerts())
        assertTrue("nothing is left of the press", SosPendingStore.pending(app).isEmpty())
    }

    /**
     * What is saved at the press is enough: without its countdown the alert goes out by itself, once.
     *
     * `scripts/check-sos-after-kill.sh` proves the same with the app killed or the phone restarted. It passes the
     * address of a server that outlives this process, and the script counts what arrives there.
     */
    @Test
    fun aSavedPressIsSentWithoutItsCountdown() {
        val outside = InstrumentationRegistry.getArguments().getString("alertServer")
        if (outside == null) {
            val pressedAt = System.currentTimeMillis()
            val alert = AlertDto(
                childId = CHILD_ID, deviceId = DEVICE_ID, severity = "critical", category = "sos", title = "SOS", body = "SOS",
                metadata = SosDeliveryPolicy.tappedAtMetadata(pressedAt),
                dedupeKey = SosDeliveryPolicy.dedupeKey(DEVICE_ID, pressedAt),
            )
            assertTrue(runBlocking { SosRetryWorker.hold(app, alert, pressedAt) })
            val end = SystemClock.elapsedRealtime() + 40_000L
            while (alerts() == 0 && SystemClock.elapsedRealtime() < end) SystemClock.sleep(200)
            assertEquals("one alert", 1, alerts())
            assertTrue("nothing is left of the press", eventually { SosPendingStore.pending(app).isEmpty() })
            return
        }
        runBlocking { assertTrue(entry.agentSettings().savePairing(outside, "test-jwt-emergency", DEVICE_ID, CHILD_ID)) }
        openSosAndPress()
        check(eventually { SosPendingStore.pending(app).size == 1 }) { "the press is not saved" }
        check(SosCountdown.isCounting) { "the countdown is over" }
        Log.i("OsraSosKill", "counting and saved")
        if (InstrumentationRegistry.getArguments().containsKey("restart")) SystemClock.sleep(60_000L) // The script restarts the phone.
        Process.killProcess(Process.myPid())
    }

    /** One press, one alert with the time of the press, whatever happens to the screen. */
    private fun arrivesOnce(during: (pressedAt: Long) -> Unit) {
        val before = System.currentTimeMillis()
        openSosAndPress()
        val pressedAt = SystemClock.elapsedRealtime()
        val after = System.currentTimeMillis()
        during(pressedAt)
        assertTrue("the alert arrives", eventually { alerts() == 1 })
        val arrivedMs = SystemClock.elapsedRealtime() - pressedAt
        // The saved press would go out ten seconds after it.
        SystemClock.sleep(maxOf(0L, 14_000L - arrivedMs))
        assertEquals("one alert", 1, alerts())
        val metadata = JSONObject(server.alertBodies.first { it.contains("\"sos\"") }).getJSONObject("metadata")
        val tappedAt = Instant.parse(metadata.getString("tappedAt")).toEpochMilli()
        assertTrue("the time of the press", tappedAt in before..after)
        report("sosArrived", "afterMs=$arrivedMs")
    }

    /** A countdown runs and the child opens another app under Lock: Lock is back as fast as over any other app. */
    @Test
    fun anotherAppDuringTheCountdownGetsLock() = lockIsBackOverAnotherApp("appInCountdown", halfInBigCount = true) {
        assertEverySosArrived()
        pressSosAndGoHome()
        pressed += 1
    }.also { assertEverySosArrived() }

    private var pressed = 0

    /** Lock or a block screen over the countdown cancels nothing: one press is one alert. */
    private fun assertEverySosArrived() = assertTrue("$pressed presses, ${alerts()} alerts", eventually { alerts() == pressed })

    /** Cancelled away from its screen, the countdown gives the child no time in another app: three times in a row. */
    @Test
    fun cancellingAgainAndAgainIsNoWayAroundLock() {
        val notices = app.getSystemService(NotificationManager::class.java)
        var cancelled = 0
        var tooLate = 0
        // Rounds in which the countdown was over first say nothing about cancelling, so there can be a second and a third set.
        var sets = 0
        while (cancelled < 3 && sets++ < 3) lockIsBackOverAnotherApp(
            "cancelAgain", limitMs = 1_000L,
            whileOpen = {
                // Lock closes the panel, so the button is pressed for the child, as soon as the other app is up.
                // The notice comes when the SOS screen is left. Its own time is written down.
                val looked = SystemClock.uptimeMillis()
                var shown: android.service.notification.StatusBarNotification? = null
                while (shown == null && SosCountdown.isCounting) {
                    shown = notices.activeNotifications.singleOrNull { it.id == SosCountdownNotice.NOTIFICATION_ID }
                    if (shown == null) SystemClock.sleep(50L)
                }
                val left = SosActivity.pausedAtMs?.let { System.currentTimeMillis() - (SystemClock.uptimeMillis() - it) }
                val notice = shown?.notification
                report("noticeWait", "${SystemClock.uptimeMillis() - looked} found=${notice != null} afterLeaving=${left?.let { shown?.postTime?.minus(it) }}")
                notice?.actions?.single()?.actionIntent?.send()
                // On a slow emulator the countdown can be over before: then the alert goes out, as it should.
                if (notice == null) tooLate += 1 else cancelled += 1
            },
        ) {
            pressSosAndGoHomeAtOnce()
        }
        SystemClock.sleep(12_000L)
        report("cancelAgain", "cancelled=$cancelled tooLate=$tooLate alerts=${alerts()}")
        assertTrue("cancelled three times", cancelled >= 3)
        assertEquals("a cancelled countdown sends nothing", tooLate, alerts())
        assertTrue("nothing is left of a press", SosPendingStore.pending(app).isEmpty())
    }

    /** SOS tapped on the Lock that came over the countdown shows that countdown: no second press and no new five seconds. */
    @Test
    fun sosOnTheLockOverACountdownShowsTheSameCountdown() {
        repeat(4) {
            val before = alerts()
            lock()
            EscapeTestSupport.awaitActivityResumed(app, SosActivity::class.java) { tap(R.string.c02_send_sos_row) }
            val button = checkNotNull(device.wait(Until.findObject(text(R.string.sos_button)), WAIT_MS)) { inFront("SOS is there") }.visibleCenter
            SystemClock.sleep(SosOpening.REOPEN_AFTER_MS)
            // Without asking UiAutomator again: that waits until everything is quiet, and seconds count here.
            device.click(button.x, button.y)
            SystemClock.sleep(300L)
            val press = checkNotNull(SosCountdown.press)
            EscapeTestSupport.pressHomeNow(instrumentation)
            val target = checkNotNull(app.packageManager.getLaunchIntentForPackage(blocked.packageName)?.component).flattenToString()
            EscapeTestSupport.runShell(instrumentation, "am start -n $target")
            assertTrue(inFront("Lock is back over the other app"), eventually { LockActivity.isShowing })
            val sos = device.wait(Until.findObject(text(R.string.c02_send_sos_row)), 3_000L)
            val counting = SosCountdown.isCounting
            runCatching { sos?.click() }
            val shown = device.wait(Until.hasObject(text(R.string.sos_cancel)), 2_000L) == true
            val left = (SosCountdown.state.value as? SosStateMachine.State.Counting)?.remainingMs ?: 0L
            val sincePress = System.currentTimeMillis() - press.atMs
            // Too late on a slow emulator is no answer, so it is done again.
            val inTime = counting && left > 300L
            report("sosOnLock", "shown=$shown left=$left sincePress=$sincePress measured=$inTime")
            if (inTime) {
                assertTrue(inFront("the countdown and its Cancel are there"), shown)
                assertTrue("the same press", SosCountdown.press === press)
                assertTrue("no new five seconds: $left left, $sincePress after the press", left + sincePress <= 6_000L)
                assertTrue("the alert goes out", eventually { alerts() == before + 1 })
                SystemClock.sleep(12_000L)
                assertEquals("one alert", before + 1, alerts())
                return
            }
            SystemClock.sleep(14_000L)
            closeOurScreens()
        }
        throw AssertionError("not measured in four tries")
    }

    /** The same with a blocked app and no Lock: the app is gone within a second. When its block screen comes is written down. */
    @Test
    fun aBlockedAppDuringTheCountdownGetsItsBlockScreen() {
        rules(block = true)
        val target = checkNotNull(app.packageManager.getLaunchIntentForPackage(blocked.packageName)?.component).flattenToString()
        val goneAfter = mutableListOf<Long>()
        repeat(MEASURED_ROUNDS) { round ->
            if (round > 0) closeOurScreens()
            EscapeTestSupport.runShell(instrumentation, "am force-stop ${blocked.packageName}")
            pressSosAndGoHome()
            val started = System.currentTimeMillis()
            EscapeTestSupport.runShell(instrumentation, "am start -n $target")
            SystemClock.sleep(6_000L)
            val log = logSince(started)
            fun first(what: String, whose: String, from: Long) = log.firstOrNull { it.first >= from && what in it.second && whose in it.second }?.first
            val shown = first("Focus entering", "${blocked.packageName}/", started) ?: first("wm_resume_activity", "${blocked.packageName}/", started)
            val gone = shown?.let { first("wm_pause_activity", "${blocked.packageName}/", it) }
            val block = first("Focus entering", BlockActivity::class.java.name, started)
            report("blockInCountdown", "shown=${shown?.minus(started)} gone=${gone?.minus(started)} blockFocused=${block?.minus(started)}")
            assertTrue(inFront("the app came up and is gone"), shown != null && gone != null)
            assertTrue(inFront("the block screen is in front"), block != null && opened(app.packageName))
            goneAfter += gone!! - shown!!
            assertTrue("one alert for each press", eventually { alerts() == round + 1 })
        }
        // 1.2 s on a simulated phone, agreed on 25 Dec 2026 for simulated phones only. A real one keeps one second.
        val limit = if (simulatedPhone) 1_200L else 1_000L
        assertTrue("the blocked app is gone within $limit ms: $goneAfter", goneAfter.all { it <= limit })
    }

    /** SOS is pressed and the child is on the home screen. SOS comes back once in the two seconds after its tap, so not before. */
    private fun pressSosAndGoHome() {
        openSosAndPress()
        SystemClock.sleep(SosOpening.REOPEN_AFTER_MS)
        EscapeTestSupport.pressHomeNow(instrumentation)
        assertTrue(inFront("Home is in front first"), eventually { opened(device.launcherPackageName) })
        assertTrue("the countdown holds our screens back on the home screen", SosActivity.isOpenOrOpening)
    }

    /** The same without UiAutomator between the press and Home: it waits until everything is quiet, and seconds count here. */
    private fun pressSosAndGoHomeAtOnce() {
        EscapeTestSupport.awaitActivityResumed(app, SosActivity::class.java) { tap(R.string.c02_send_sos_row) }
        val button = checkNotNull(device.wait(Until.findObject(text(R.string.sos_button)), WAIT_MS)) { inFront("SOS is there") }.visibleCenter
        SystemClock.sleep(SosOpening.REOPEN_AFTER_MS)
        device.click(button.x, button.y)
        assertTrue("the countdown runs", eventually { SosCountdown.isCounting })
        EscapeTestSupport.pressHomeNow(instrumentation)
        assertTrue("SOS is left", eventually { !SosActivity.isResumed })
    }

    /** Child Home is shown once a parent PIN exists; without one the PIN setup comes first. */
    private fun openChildHome() {
        EscapeTestSupport.seedParentCode(app)
        app.startActivity(Intent(app, PairingActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
    }

    /** One page back in Android's tiles, asked of the pager itself: a swipe on a phone that just started is often lost. */
    private fun previousTilePage() {
        val back = android.view.accessibility.AccessibilityNodeInfo.AccessibilityAction.ACTION_SCROLL_BACKWARD
        fun pager(node: android.view.accessibility.AccessibilityNodeInfo?): android.view.accessibility.AccessibilityNodeInfo? = when {
            node == null -> null
            back in node.actionList && "SeekBar" !in node.className?.toString().orEmpty() -> node
            else -> (0 until node.childCount).firstNotNullOfOrNull { pager(node.getChild(it)) }
        }
        instrumentation.getUiAutomation(android.app.UiAutomation.FLAG_DONT_SUPPRESS_ACCESSIBILITY_SERVICES).windows
            .firstNotNullOfOrNull { pager(it.root) }?.performAction(back.id)
    }

    /** What Android's panel shows, for the message of a row that looks for something in it. */
    private fun inPanel(): List<String> = device.findObjects(By.pkg("com.android.systemui")).mapNotNull { seen ->
        runCatching { (seen.text ?: seen.contentDescription)?.take(40) }.getOrNull()?.takeIf { it.isNotBlank() }
    }.distinct()

    private fun openSosAndPress() {
        EscapeTestSupport.awaitActivityResumed(app, SosActivity::class.java) {
            if (LockState.isActive(app)) {
                tap(R.string.c02_send_sos_row)
            } else {
                SosActivity.noteOpening()
                app.startActivity(Intent(app, SosActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
            }
        }
        tap(R.string.sos_button)
        assertNotNull(inFront("the countdown runs"), device.wait(Until.findObject(text(R.string.sos_stay_calm)), 4_000L))
    }

    /** SOS alerts at the server. A resend carries the same key, so one key is one alert. */
    private fun alerts(): Int = server.alertBodies.map(::JSONObject)
        .filter { it.optString("category") == "sos" }.map { it.getString("dedupeKey") }.toSet().size

    /** A closed SOS holds nothing: a tap on it is no way around a block. */
    @Test
    fun theBlockIsBackAsSoonAsSosIsClosed() {
        rules(block = true)
        lock()
        EscapeTestSupport.awaitActivityResumed(app, SosActivity::class.java) { tap(R.string.c02_send_sos_row) }
        LockState.clear(app)
        EscapeTestSupport.awaitActivityDestroyed(app, SosActivity::class.java) { tap(R.string.sos_close) }
        assertFalse(SosActivity.isOpenOrOpening)
        EscapeTestSupport.clearLockAndDismiss(app)
        EscapeTestSupport.awaitActivityResumed(app, BlockActivity::class.java) { app.startActivity(blocked.intent) }
    }

    /**
     * Opens SOS by a real button. Between its creation and the moment it counts as visible, the service hears from a
     * blocked app and reads that app as the one in front.
     */
    private fun sosSurvives(
        atTheWorstMoment: () -> Unit = { deliver(blocked.packageName, blocked.packageName, "android.app.Activity") },
        open: () -> Unit,
    ) {
        if (version == 0 || !blocking) rules(block = true)
        val moments = AtomicInteger()
        val screens = AtomicInteger()
        val watch = object : Lifecycle() {
            override fun onActivityCreated(activity: Activity, savedInstanceState: Bundle?) {
                if (activity is BlockActivity) screens.incrementAndGet()
                if (activity !is SosActivity || moments.getAndIncrement() > 0) return
                assertFalse("SOS is not visible yet", SosActivity.isShowing)
                atTheWorstMoment()
            }
        }
        app.registerActivityLifecycleCallbacks(watch)
        try {
            EscapeTestSupport.awaitActivityResumed(app, SosActivity::class.java) { open() }
            readAs(null)
            assertEquals("the worst moment came once", 1, moments.get())
            assertTrue(inFront("SOS is up"), device.wait(Until.hasObject(text(R.string.sos_button)), WAIT_MS) == true)
            assertFalse(
                inFront("SOS stays open"),
                device.wait(Until.gone(text(R.string.sos_button)), 3_000L) == true && !device.hasObject(text(R.string.sos_button)),
            )
            assertEquals("no block screen while SOS opens", 0, screens.get())
            tap(R.string.sos_button)
            assertNotNull(inFront("the countdown runs"), device.wait(Until.findObject(text(R.string.sos_stay_calm)), 4_000L))
            tap(R.string.sos_cancel)
        } finally {
            app.unregisterActivityLifecycleCallbacks(watch)
        }
    }

    private fun whenPaused(screen: Class<out Activity>, counts: () -> Boolean = { true }, act: () -> Unit) {
        app.registerActivityLifecycleCallbacks(object : Lifecycle() {
            override fun onActivityPaused(activity: Activity) {
                if (!screen.isInstance(activity) || !counts()) return
                app.unregisterActivityLifecycleCallbacks(this)
                act()
            }
        })
    }

    /** Main thread: one event from [pkg] while the service reads [front] as the window in front. */
    private fun deliver(pkg: String, front: String?, windowClass: String, atMs: Long = 0L) {
        val service = service()
        hook().set(service, { _: WindowSnapshot -> WindowSnapshot(front, listOfNotNull(front?.let { VisibleWindow(it) })) })
        // The service leaves 700 ms between two raises; this moment is one where it may raise.
        AccessibilityMonitorService::class.java.getDeclaredField("lastReraiseMs").apply { isAccessible = true }.setLong(service, 0L)
        @Suppress("DEPRECATION")
        val event = AccessibilityEvent.obtain(AccessibilityEvent.TYPE_WINDOW_STATE_CHANGED)
        event.packageName = pkg
        event.className = windowClass
        event.eventTime = atMs
        service.onAccessibilityEvent(event)
        hook().set(service, null)
    }

    private fun readAs(snapshot: ((WindowSnapshot) -> WindowSnapshot)?) =
        instrumentation.runOnMainSync { runCatching { hook().set(service(), snapshot) } }

    private fun hook() = AccessibilityMonitorService::class.java.getDeclaredField("snapshotForTest").apply { isAccessible = true }

    private fun service(): AccessibilityMonitorService = checkNotNull(
        AccessibilityMonitorService::class.java.getDeclaredField("activeInstance").apply { isAccessible = true }.get(null),
    ) as AccessibilityMonitorService

    private var blocking = false

    private fun rules(block: Boolean, packageName: String = blocked.packageName) {
        blocking = block
        version += 1
        val appRules = if (!block) "" else
            """{"packageId":"$packageName","appName":"blocked","action":"block","dailyLimitMinutes":0}"""
        server.rulesJsonBody = """{"id":"rules-emergency","rulesVersion":$version,"childId":"$CHILD_ID",""" +
            """"screenTime":{"bedtimeStart":"00:00","bedtimeEnd":"00:00"},"appRules":[$appRules],""" +
            """"parentCall":{"contacts":[{"displayName":"Parent","phoneE164":"$NUMBER"}]}}"""
        assertEquals(version, runBlocking { entry.ruleRepository().refresh() }?.rulesVersion)
    }

    private fun lock() {
        LockState.set(app, LockActivity.MODE_LOCKED)
        EscapeTestSupport.awaitActivityResumed(app, LockActivity::class.java) {
            app.startActivity(
                Intent(app, LockActivity::class.java)
                    .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                    .putExtra(LockActivity.EXTRA_MODE, LockActivity.MODE_LOCKED),
            )
        }
        // Optional rest before the tap, for repeat runs.
        SystemClock.sleep(InstrumentationRegistry.getArguments().getString("restMs")?.toLongOrNull() ?: 0L)
    }

    private fun tap(id: Int) {
        val found = device.wait(Until.findObject(text(id)), WAIT_MS)
            ?: device.findObject(By.pkg(app.packageName).scrollable(true))
                ?.scrollUntil(androidx.test.uiautomator.Direction.DOWN, Until.findObject(text(id)))
        assertNotNull(inFront("${app.getString(id)} is there"), found)
        // The screen can draw the button anew between the look and the tap; then nothing was tapped yet.
        try {
            found!!.click()
        } catch (_: StaleObjectException) {
            checkNotNull(device.wait(Until.findObject(text(id)), WAIT_MS)).click()
        }
    }

    private fun text(id: Int): BySelector = By.pkg(app.packageName)
        .text(Pattern.compile(Pattern.quote(app.getString(id)), Pattern.CASE_INSENSITIVE))

    private fun opened(pkg: String) = device.currentPackageName == pkg

    private fun lockVisible() = device.hasObject(text(R.string.lock_locked_title))

    private fun eventually(check: () -> Boolean): Boolean {
        val end = SystemClock.elapsedRealtime() + WAIT_MS
        while (SystemClock.elapsedRealtime() < end) {
            if (check()) return true
            SystemClock.sleep(50)
        }
        return false
    }

    private fun report(key: String, value: String) = instrumentation.sendStatus(2, Bundle().apply { putString(key, value) })

    private fun inFront(what: String) = "$what, ${EscapeTestSupport.focusSummary(instrumentation)}"

    private open class Lifecycle : Application.ActivityLifecycleCallbacks {
        override fun onActivityCreated(activity: Activity, savedInstanceState: Bundle?) = Unit
        override fun onActivityStarted(activity: Activity) = Unit
        override fun onActivityResumed(activity: Activity) = Unit
        override fun onActivityPaused(activity: Activity) = Unit
        override fun onActivityStopped(activity: Activity) = Unit
        override fun onActivitySaveInstanceState(activity: Activity, outState: Bundle) = Unit
        override fun onActivityDestroyed(activity: Activity) = Unit
    }

    private companion object {
        val FOCUSED = Regex("Focus entering \\S+ (\\S+)")
        val LOG_TIME = Regex("""^\s*(\d+)\.(\d{3})""")
        const val MEASURED_ROUNDS = 5

        /** A simulated phone on a shared computer is slower than a real one. In doubt it is a real one. */
        val simulatedPhone = Build.HARDWARE == "ranchu" || Build.HARDWARE == "goldfish"

        /**
         * How long Lock may take to be in front again. A real phone gets one second. A simulated one may take two: agreed on
         * 24 and 25 Dec 2026, for simulated phones only. In the rows agreed on the 25th at least half have to be within one
         * second over all rounds of a big count, before each change to how Lock comes up (osra-security#186).
         */
        val LOCK_LIMIT_MS = if (simulatedPhone) 2_000L else 1_000L
        const val WAIT_MS = 10_000L
        const val PANEL_ROW_MS = 4_000L
        const val DEVICE_ID = "test-device-emergency"
        const val CHILD_ID = "test-child-emergency"
        const val NOTICE = "Test notice"
        const val GOOGLE = "com.google.android.googlequicksearchbox"
        const val NUMBER = "+15555550100"
    }
}
