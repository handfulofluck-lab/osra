package com.familyshield.agent.escape

import android.app.ActivityOptions
import android.app.Application
import android.app.PendingIntent
import android.content.Intent
import android.os.Build
import android.os.SystemClock
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import androidx.test.runner.lifecycle.ActivityLifecycleMonitorRegistry
import androidx.test.runner.lifecycle.Stage
import androidx.test.uiautomator.By
import androidx.test.uiautomator.Direction
import androidx.test.uiautomator.UiDevice
import androidx.test.uiautomator.UiObject2
import androidx.test.uiautomator.Until
import androidx.work.WorkManager
import com.familyshield.agent.R
import com.familyshield.agent.commands.LockActivity
import com.familyshield.agent.data.RuleRepository
import com.familyshield.agent.di.WorkerEntryPoint
import com.familyshield.agent.enforcement.BlockActivity
import com.familyshield.agent.enforcement.LockState
import com.familyshield.agent.location.LocationOffBlockActivity
import com.familyshield.agent.location.LocationOffState
import com.familyshield.agent.setup.PairingActivity
import com.familyshield.agent.setup.SetupCompletionStore
import com.familyshield.agent.sos.SosActivity
import com.familyshield.agent.sos.SosDeliveryProgress
import com.familyshield.agent.sos.SosPendingStore
import com.familyshield.agent.sos.SosStateMachine
import dagger.hilt.android.EntryPointAccessors
import java.util.concurrent.TimeUnit
import java.util.regex.Pattern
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

/**
 * Verifies through the real [SosActivity] UI that reopening the SOS page never starts a countdown
 * on its own — only tapping the red SOS button does — and honours every reopen state transition
 * across all five entry paths (Child Home, Lock, Block, Location-off, Quick-Settings tile).
 *
 * Mutants:
 * - Calling `machine.restart(...)` in `SosActivity.onNewIntent`
 *   -> all five tests fail (reopen starts a countdown instead of waiting or preserving state).
 * - Dropping the 2-minute running-clock limit on unseen background deliveries
 *   -> [reopenAfterSentOutOfViewAfterThreeMinutesShowsFreshRedButton] fails.
 * - Dropping the 1-minute unseen "Alert sent" confirmation or forgetting to clear once seen
 *   -> [reopenAfterSentOutOfViewWithinOneMinuteShowsAlertSentThenFreshRedButtonAfterSeen] fails.
 * - Resetting a running countdown or losing SENDING/QUEUED/FAILED ("Try again") on reopen
 *   -> [reopenWhileCountdownRunningKeepsSameCountdownAndCancelStillWorks] and
 *      [reopenWhileFailedOrQueuedKeepsCurrentStatusWithoutTimeLimit] fail.
 * - Dropping an already-started countdown whose deadline passed before a screen tick (instead of restarting a fresh 5-second countdown with Cancel)
 *   -> [reopenAfterCountdownDeadlineWithoutTickRestartsCountdownAndSendsOnceWhenUncancelled] and
 *      [reopenAfterCountdownDeadlineWithoutTickCanBeCancelledToRedButton] fail.
 */
@RunWith(AndroidJUnit4::class)
class SosReopenInstrumentedTest {

    private val instrumentation = InstrumentationRegistry.getInstrumentation()
    private val targetContext = instrumentation.targetContext
    private val app: Application
        get() = targetContext.applicationContext as Application
    private val ownPkg: String
        get() = targetContext.packageName

    private lateinit var device: UiDevice
    private lateinit var server: LocalRulesServer
    private lateinit var entry: WorkerEntryPoint

    @Before
    fun setUp() {
        device = EscapeTestSupport.configureUiDevice(instrumentation)
        EscapeTestSupport.ensureAccessibilityMonitorBound(instrumentation, targetContext)
        EscapeTestSupport.clearLockAndDismiss(targetContext)
        EscapeTestSupport.seedParentCode(targetContext)
        LocationOffState.clear(app)
        clearQueuedSos()

        server = LocalRulesServer()
        entry = EntryPointAccessors.fromApplication(app, WorkerEntryPoint::class.java)
        EscapeTestSupport.clearBlockAndDismiss(instrumentation, targetContext, entry)
        saveSyntheticPairing()
        assertNotNull("allow-all rules must load", runBlocking { entry.ruleRepository().refresh() })
        EscapeTestSupport.clearBlockAndDismiss(instrumentation, targetContext, entry)
        dismissSosIfOpen()
        device.pressHome()
        device.wait(Until.gone(By.pkg(ownPkg)), 5_000L)
        device.waitForIdle()
    }

    @After
    fun tearDown() {
        runCatching { setLocation(on = true) }
        runCatching { LocationOffState.clear(app) }
        runCatching { dismissSosIfOpen() }
        runCatching { EscapeTestSupport.clearLockAndDismiss(targetContext) }
        runCatching { EscapeTestSupport.clearBlockAndDismiss(instrumentation, targetContext, entry) }
        runCatching { EscapeTestSupport.clearParentCodeAndGrace(targetContext) }
        runCatching { clearQueuedSos() }
        runCatching { runBlocking { entry.agentSettings().clearPairing() } }
        runCatching { server.close() }
        device.pressHome()
        device.wait(Until.gone(By.pkg(ownPkg)), 5_000L)
        device.waitForIdle()
    }

    private fun saveSyntheticPairing() {
        runBlocking {
            val saved = entry.agentSettings().savePairing(
                baseUrl = server.baseUrl,
                deviceJwt = "test-jwt-sos-reopen",
                deviceId = TEST_DEVICE_ID,
                childId = TEST_CHILD_ID,
                hmacSecret = "test-hmac",
            )
            assertTrue("Synthetic test pairing must persist in AgentSettings", saved)
        }
        SetupCompletionStore.markCompleted(app, TEST_DEVICE_ID)
        SetupCompletionStore.markFinalPageFinished(app, TEST_DEVICE_ID)
    }

    private fun clearQueuedSos() {
        runCatching {
            WorkManager.getInstance(app).cancelAllWork()
            for (item in SosPendingStore.pending(app)) {
                SosPendingStore.remove(app, item.alert.dedupeKey)
            }
        }
    }

    private fun sosLaunchIntent(): Intent =
        Intent(app, SosActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)

    private fun liveSosActivities(): List<SosActivity> {
        val stages = listOf(
            Stage.PRE_ON_CREATE,
            Stage.CREATED,
            Stage.STARTED,
            Stage.RESUMED,
            Stage.PAUSED,
            Stage.STOPPED,
        )
        var live = emptyList<SosActivity>()
        runCatching {
            instrumentation.runOnMainSync {
                val monitor = ActivityLifecycleMonitorRegistry.getInstance()
                live = stages
                    .flatMap { stage -> monitor.getActivitiesInStage(stage) }
                    .filterIsInstance<SosActivity>()
                    .filter { !it.isFinishing && !it.isDestroyed }
                    .distinct()
            }
        }
        return live
    }

    private fun dismissSosIfOpen() {
        val live = liveSosActivities()
        if (live.isEmpty()) return
        runCatching {
            EscapeTestSupport.awaitActivityDestroyed(app, SosActivity::class.java, timeoutMs = 5_000L) {
                app.startActivity(sosLaunchIntent().putExtra(SosActivity.EXTRA_DISMISS, true))
            }
        }
        for (activity in liveSosActivities()) {
            runCatching { instrumentation.runOnMainSync { if (!activity.isFinishing) activity.finish() } }
        }
    }

    @Suppress("DEPRECATION")
    private fun sendTilePendingIntent(pending: PendingIntent) {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE) {
            val opts = ActivityOptions.makeBasic()
                .setPendingIntentBackgroundActivityStartMode(
                    ActivityOptions.MODE_BACKGROUND_ACTIVITY_START_ALLOWED,
                )
                .toBundle()
            pending.send(app, 0, null, null, null, null, opts)
        } else {
            pending.send()
        }
    }

    private fun textSelector(id: Int) =
        By.pkg(ownPkg).text(Pattern.compile(Pattern.quote(targetContext.getString(id)), Pattern.CASE_INSENSITIVE))

    private fun findText(id: Int, timeoutMs: Long = EscapeTestSupport.DEFAULT_TIMEOUT_MS): UiObject2 = checkNotNull(
        device.wait(Until.findObject(textSelector(id)), timeoutMs),
    ) { "Expected '${targetContext.getString(id)}' (focus=${EscapeTestSupport.focusSummary(instrumentation)})" }

    private fun hasText(id: Int, timeoutMs: Long = 1_500L): Boolean =
        device.wait(Until.hasObject(textSelector(id)), timeoutMs)

    private fun pressHomeAndWaitGone() {
        device.pressHome()
        assertTrue(
            "OSRA must leave foreground after Home",
            device.wait(Until.gone(By.pkg(ownPkg)), 5_000L),
        )
        device.waitForIdle()
    }

    private fun setLocation(on: Boolean) {
        EscapeTestSupport.runShell(instrumentation, "cmd location set-location-enabled $on --user 0")
        val until = SystemClock.elapsedRealtime() + 5_000L
        while (LocationOffState.isSystemLocationEnabled(app) != on && SystemClock.elapsedRealtime() < until) {
            SystemClock.sleep(100L)
        }
        assertEquals("Location switch state", on, LocationOffState.isSystemLocationEnabled(app))
    }

    private fun scrollOwnPageFor(pattern: Pattern): UiObject2 {
        val sel = By.pkg(ownPkg).text(pattern)
        val deadline = SystemClock.elapsedRealtime() + EscapeTestSupport.DEFAULT_TIMEOUT_MS
        while (SystemClock.elapsedRealtime() < deadline) {
            EscapeTestSupport.dismissSystemNotRespondingDialog(device)
            device.findObject(sel)?.let { return it }
            val scrollable = device.findObject(By.pkg(ownPkg).scrollable(true))
            if (scrollable != null) {
                for (step in 1..6) {
                    val moved = runCatching { scrollable.scroll(Direction.DOWN, 0.85f) }.getOrDefault(false)
                    device.findObject(sel)?.let { return it }
                    if (!moved) break
                }
            } else {
                device.swipe(device.displayWidth / 2, device.displayHeight * 3 / 4, device.displayWidth / 2, device.displayHeight / 4, 20)
            }
            device.wait(Until.findObject(sel), 1_000L)?.let { return it }
        }
        val ownTexts = runCatching {
            device.findObjects(By.pkg(ownPkg))
                .mapNotNull { runCatching { it.text }.getOrNull()?.trim() }
                .filter { it.isNotEmpty() && !it.matches(Regex("^\\d{4,8}$")) }
                .distinct()
                .take(20)
                .joinToString(" | ")
        }.getOrDefault("unavailable")
        return checkNotNull(device.findObject(sel)) {
            "Could not reach '$pattern' (focus=${EscapeTestSupport.focusSummary(instrumentation)}, texts=$ownTexts)"
        }
    }

    private fun awaitDeliveryStatus(activity: SosActivity, expected: SosDeliveryProgress.Status) {
        val deadline = SystemClock.elapsedRealtime() + 10_000L
        while (activity.currentDeliveryStatus != expected && SystemClock.elapsedRealtime() < deadline) {
            SystemClock.sleep(50L)
        }
        assertEquals(
            "SosActivity delivery status must reach $expected",
            expected,
            activity.currentDeliveryStatus,
        )
    }

    @Test
    fun reopenAfterHomeFromIdleAndCancelledWaitsForRedButton() {
        // 1. Idle -> Home -> reopen: must wait for the red button with no countdown.
        EscapeTestSupport.awaitActivityResumed(app, SosActivity::class.java) {
            app.startActivity(sosLaunchIntent())
        }
        findText(R.string.sos_button)
        pressHomeAndWaitGone()

        EscapeTestSupport.awaitActivityResumed(app, SosActivity::class.java) {
            app.startActivity(sosLaunchIntent())
        }
        findText(R.string.sos_button)
        assertFalse("Reopening from Idle must not start a countdown", hasText(R.string.sos_stay_calm, 1_000L))
        assertEquals("Reopening from Idle must never send an alert", 0, server.alertPostCount.get())

        // 2. Cancelled -> Home -> reopen: must return to the fresh red button (cancelled notice cleared, no countdown).
        val pressedAtMs = SystemClock.elapsedRealtime()
        findText(R.string.sos_button).click()
        findText(R.string.sos_stay_calm)
        val waitUntilCancelable = 1_150L - (SystemClock.elapsedRealtime() - pressedAtMs)
        if (waitUntilCancelable > 0L) SystemClock.sleep(waitUntilCancelable)
        findText(R.string.sos_cancel).click()
        findText(R.string.sos_cancelled)

        pressHomeAndWaitGone()
        EscapeTestSupport.awaitActivityResumed(app, SosActivity::class.java) {
            app.startActivity(sosLaunchIntent())
        }
        findText(R.string.sos_button)
        assertNull("Cancelled notice must be cleared on fresh reopen", device.findObject(textSelector(R.string.sos_cancelled)))
        assertFalse("Reopening from Cancelled must not start a countdown", hasText(R.string.sos_stay_calm, 1_000L))
        assertEquals("Cancelled + reopen must never send an alert", 0, server.alertPostCount.get())
    }

    @Test
    fun reopenWhileCountdownRunningKeepsSameCountdownAndCancelStillWorks() {
        EscapeTestSupport.awaitActivityResumed(app, SosActivity::class.java) {
            app.startActivity(sosLaunchIntent())
        }
        val pressedAtMs = SystemClock.elapsedRealtime()
        findText(R.string.sos_button).click()
        findText(R.string.sos_stay_calm)

        // Leave via Home while countdown is active, then reopen after >1s has elapsed on the original countdown.
        SystemClock.sleep(300L)
        pressHomeAndWaitGone()
        val waitPastGuard = 1_200L - (SystemClock.elapsedRealtime() - pressedAtMs)
        if (waitPastGuard > 0L) SystemClock.sleep(waitPastGuard)

        EscapeTestSupport.awaitActivityResumed(app, SosActivity::class.java) {
            app.startActivity(sosLaunchIntent())
        }
        assertTrue(
            "Running countdown must continue on reopen without resetting to the red button",
            hasText(R.string.sos_stay_calm, 2_000L),
        )
        // Tap Cancel immediately on reopen: if onNewIntent had restarted a fresh 5s countdown,
        // the 1s pocket-dial guard (CANCEL_WAITS_MS) would ignore this tap and the alert would fire.
        findText(R.string.sos_cancel, 2_000L).click()
        assertTrue(
            "Cancel must work immediately because the original countdown was kept rather than restarted",
            hasText(R.string.sos_cancelled, 3_000L),
        )
        assertEquals("Cancelled kept countdown must send zero alerts", 0, server.alertPostCount.get())
    }

    @Test
    fun reopenAfterCountdownDeadlineWithoutTickRestartsCountdownAndSendsOnceWhenUncancelled() {
        var clockOffsetMs = 0L
        var frozenElapsedMs: Long? = null
        val sos = EscapeTestSupport.awaitActivityResumed(app, SosActivity::class.java) {
            app.startActivity(sosLaunchIntent())
        }
        sos.elapsedClock = { frozenElapsedMs ?: (SystemClock.elapsedRealtime() + clockOffsetMs) }

        findText(R.string.sos_button).click()
        findText(R.string.sos_stay_calm)
        // Hold the countdown clock while leaving via Home so the page stays in Counting.
        frozenElapsedMs = SystemClock.elapsedRealtime()
        pressHomeAndWaitGone()

        // Jump the running clock just past the 5s deadline before a tick runs, then deliver reopen.
        instrumentation.runOnMainSync {
            clockOffsetMs = SosStateMachine.DEFAULT_COUNTDOWN_MS + 500L
            frozenElapsedMs = null
            instrumentation.callActivityOnNewIntent(sos, sosLaunchIntent())
        }
        EscapeTestSupport.awaitActivityResumed(app, SosActivity::class.java) {
            app.startActivity(sosLaunchIntent())
        }

        // 1. Fresh 5-second countdown with Cancel is shown (never dropped to red button, never sent at once).
        findText(R.string.sos_stay_calm)
        findText(R.string.sos_cancel)
        assertNull("Reopen after deadline must show countdown, not red button", device.findObject(textSelector(R.string.sos_button)))
        assertNull("Reopen after deadline must not send immediately before the fresh countdown", server.sosPosts.poll())

        // 2. When nobody cancels, exactly one alert goes out after the fresh countdown finishes.
        val post = server.sosPosts.poll(20, TimeUnit.SECONDS)
        assertNotNull("Uncancelled restarted countdown must send one SOS alert", post)
        findText(R.string.sos_sent_title)
        assertNull("Exactly one SOS alert must be sent", server.sosPosts.poll())
    }

    @Test
    fun reopenAfterCountdownDeadlineWithoutTickCanBeCancelledToRedButton() {
        var clockOffsetMs = 0L
        var frozenElapsedMs: Long? = null
        val sos = EscapeTestSupport.awaitActivityResumed(app, SosActivity::class.java) {
            app.startActivity(sosLaunchIntent())
        }
        sos.elapsedClock = { frozenElapsedMs ?: (SystemClock.elapsedRealtime() + clockOffsetMs) }

        findText(R.string.sos_button).click()
        findText(R.string.sos_stay_calm)
        frozenElapsedMs = SystemClock.elapsedRealtime()
        pressHomeAndWaitGone()

        var restartedAtMs = 0L
        instrumentation.runOnMainSync {
            clockOffsetMs = SosStateMachine.DEFAULT_COUNTDOWN_MS + 500L
            frozenElapsedMs = null
            restartedAtMs = SystemClock.elapsedRealtime()
            instrumentation.callActivityOnNewIntent(sos, sosLaunchIntent())
        }
        EscapeTestSupport.awaitActivityResumed(app, SosActivity::class.java) {
            app.startActivity(sosLaunchIntent())
        }
        findText(R.string.sos_stay_calm)
        val waitPastGuard = 1_200L - (SystemClock.elapsedRealtime() - restartedAtMs)
        if (waitPastGuard > 0L) SystemClock.sleep(waitPastGuard)
        findText(R.string.sos_cancel).click()

        // 3. Cancelling the restarted countdown sends nothing and returns to the red button.
        findText(R.string.sos_cancelled)
        findText(R.string.sos_button)
        assertEquals("Cancelled restarted countdown must send zero alerts", 0, server.alertPostCount.get())
    }

    @Test
    fun reopenAfterSentOutOfViewWithinOneMinuteShowsAlertSentThenFreshRedButtonAfterSeen() {
        var clockOffsetMs = 0L
        val sos = EscapeTestSupport.awaitActivityResumed(app, SosActivity::class.java) {
            app.startActivity(sosLaunchIntent())
        }
        sos.elapsedClock = { SystemClock.elapsedRealtime() + clockOffsetMs }

        findText(R.string.sos_button).click()
        findText(R.string.sos_stay_calm)
        SystemClock.sleep(400L)
        pressHomeAndWaitGone()

        // Wait for the real background delivery to complete while the SOS page is out of view.
        val firstPost = server.sosPosts.poll(20, TimeUnit.SECONDS)
        assertNotNull("Background countdown must deliver the SOS alert", firstPost)
        awaitDeliveryStatus(sos, SosDeliveryProgress.Status.DELIVERED)

        // 1. Reopen 1 minute later (<= 2 min running clock): must show "Alert sent", never a countdown.
        clockOffsetMs = 60_000L
        EscapeTestSupport.awaitActivityResumed(app, SosActivity::class.java) {
            app.startActivity(sosLaunchIntent())
        }
        findText(R.string.sos_sent_title)
        assertFalse("1-minute reopen of unseen sent alert must not start a countdown", hasText(R.string.sos_stay_calm, 1_000L))
        assertNull("1-minute reopen of unseen sent alert shows Alert sent, not red button", device.findObject(textSelector(R.string.sos_button)))
        assertNull("No second SOS alert may be sent on reopen", server.sosPosts.poll())

        // 2. Now the child has seen "Alert sent" and leaves via Home -> next reopen shows fresh red button.
        pressHomeAndWaitGone()
        EscapeTestSupport.awaitActivityResumed(app, SosActivity::class.java) {
            app.startActivity(sosLaunchIntent())
        }
        findText(R.string.sos_button)
        assertFalse("Seen sent alert must not reappear on subsequent reopen", hasText(R.string.sos_sent_title, 1_000L))
        assertFalse("Reopen after seen sent alert must not start a countdown", hasText(R.string.sos_stay_calm, 1_000L))
        assertNull("Still only the original single SOS alert", server.sosPosts.poll())
    }

    @Test
    fun reopenAfterSentOutOfViewAfterThreeMinutesShowsFreshRedButton() {
        var clockOffsetMs = 0L
        val sos = EscapeTestSupport.awaitActivityResumed(app, SosActivity::class.java) {
            app.startActivity(sosLaunchIntent())
        }
        sos.elapsedClock = { SystemClock.elapsedRealtime() + clockOffsetMs }

        findText(R.string.sos_button).click()
        findText(R.string.sos_stay_calm)
        SystemClock.sleep(400L)
        pressHomeAndWaitGone()

        val firstPost = server.sosPosts.poll(20, TimeUnit.SECONDS)
        assertNotNull("Background countdown must deliver the SOS alert", firstPost)
        awaitDeliveryStatus(sos, SosDeliveryProgress.Status.DELIVERED)

        // Reopen 3 minutes later (> 2 min running clock): old "Alert sent" must not greet the child.
        clockOffsetMs = 3 * 60_000L
        EscapeTestSupport.awaitActivityResumed(app, SosActivity::class.java) {
            app.startActivity(sosLaunchIntent())
        }
        findText(R.string.sos_button)
        assertFalse("3-minute-old unseen Alert sent must not show on reopen", hasText(R.string.sos_sent_title, 1_000L))
        assertFalse("3-minute reopen must not auto-start a countdown", hasText(R.string.sos_stay_calm, 1_000L))
        assertNull("No second SOS alert may be sent on 3-minute reopen", server.sosPosts.poll())
    }

    @Test
    fun reopenWhileFailedOrQueuedKeepsCurrentStatusWithoutTimeLimit() {
        // 1. FAILED ("Try again"): stays intact on reopen even 10 minutes later.
        runBlocking { entry.agentSettings().clearPairing() }
        var clockOffsetMs = 0L
        val failedSos = EscapeTestSupport.awaitActivityResumed(app, SosActivity::class.java) {
            app.startActivity(sosLaunchIntent())
        }
        failedSos.elapsedClock = { SystemClock.elapsedRealtime() + clockOffsetMs }
        findText(R.string.sos_button).click()
        findText(R.string.sos_retry, timeoutMs = 15_000L)
        findText(R.string.sos_failed_title)

        pressHomeAndWaitGone()
        clockOffsetMs = 10 * 60_000L
        EscapeTestSupport.awaitActivityResumed(app, SosActivity::class.java) {
            app.startActivity(sosLaunchIntent())
        }
        findText(R.string.sos_retry)
        findText(R.string.sos_failed_title)
        assertFalse("Reopen of FAILED state must not start a countdown", hasText(R.string.sos_stay_calm, 1_000L))
        assertNull("Reopen of FAILED state must not throw away Try again", device.findObject(textSelector(R.string.sos_button)))

        EscapeTestSupport.awaitActivityDestroyed(app, SosActivity::class.java) {
            app.startActivity(sosLaunchIntent().putExtra(SosActivity.EXTRA_DISMISS, true))
        }

        // 2. SENDING / QUEUED (offline server): stays intact on reopen even 10 minutes later.
        saveSyntheticPairing()
        server.silent = true
        clockOffsetMs = 0L
        val sendingSos = EscapeTestSupport.awaitActivityResumed(app, SosActivity::class.java) {
            app.startActivity(sosLaunchIntent())
        }
        sendingSos.elapsedClock = { SystemClock.elapsedRealtime() + clockOffsetMs }
        findText(R.string.sos_button).click()
        val deadline = SystemClock.elapsedRealtime() + 15_000L
        var sawInFlight = false
        while (SystemClock.elapsedRealtime() < deadline) {
            if (device.hasObject(textSelector(R.string.sos_sending_title)) ||
                device.hasObject(textSelector(R.string.sos_queued_title))
            ) {
                sawInFlight = true
                break
            }
            SystemClock.sleep(100L)
        }
        assertTrue("Offline SOS must reach SENDING or QUEUED state", sawInFlight)

        pressHomeAndWaitGone()
        clockOffsetMs = 10 * 60_000L
        EscapeTestSupport.awaitActivityResumed(app, SosActivity::class.java) {
            app.startActivity(sosLaunchIntent())
        }
        assertTrue(
            "Reopen of SENDING/QUEUED state must stay intact without time limit",
            hasText(R.string.sos_sending_title, 2_000L) || hasText(R.string.sos_queued_title, 2_000L),
        )
        assertFalse("Reopen of SENDING/QUEUED must not start a countdown", hasText(R.string.sos_stay_calm, 1_000L))
        assertNull("Reopen of SENDING/QUEUED must not discard in-flight status", device.findObject(textSelector(R.string.sos_button)))
    }

    @Test
    fun allFiveEntryPathsAndDoubleQuickTileTapNeverStartCountdown() {
        val sendSosRowPattern = Pattern.compile(Pattern.quote(targetContext.getString(R.string.c02_send_sos_row)), Pattern.CASE_INSENSITIVE)
        val childHomeSosPattern = Pattern.compile("Send SOS.*", Pattern.CASE_INSENSITIVE)

        // Path 1: Child Home (PairingActivity) -> open SOS -> Home -> open SOS again from Child Home.
        EscapeTestSupport.awaitActivityResumed(app, PairingActivity::class.java, timeoutMs = 12_000L) {
            app.startActivity(
                Intent(app, PairingActivity::class.java)
                    .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TASK),
            )
        }
        EscapeTestSupport.awaitActivityResumed(app, SosActivity::class.java) {
            scrollOwnPageFor(childHomeSosPattern).click()
        }
        findText(R.string.sos_button)
        pressHomeAndWaitGone()

        EscapeTestSupport.awaitActivityResumed(app, PairingActivity::class.java, timeoutMs = 12_000L) {
            app.startActivity(
                Intent(app, PairingActivity::class.java)
                    .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TASK),
            )
        }
        EscapeTestSupport.awaitActivityResumed(app, SosActivity::class.java) {
            scrollOwnPageFor(childHomeSosPattern).click()
        }
        findText(R.string.sos_button)
        assertFalse("Child Home second open must not start countdown", hasText(R.string.sos_stay_calm, 800L))
        pressHomeAndWaitGone()

        // Path 2: Lock page (LockActivity) -> reopen existing SOS task.
        LockState.set(app, LockActivity.MODE_LOCKED)
        EscapeTestSupport.awaitActivityResumed(app, LockActivity::class.java) {
            app.startActivity(
                Intent(app, LockActivity::class.java)
                    .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                    .putExtra(LockActivity.EXTRA_MODE, LockActivity.MODE_LOCKED),
            )
        }
        EscapeTestSupport.awaitActivityResumed(app, SosActivity::class.java) {
            scrollOwnPageFor(sendSosRowPattern).click()
        }
        findText(R.string.sos_button)
        assertFalse("Lock page reopen must not start countdown", hasText(R.string.sos_stay_calm, 800L))
        EscapeTestSupport.clearLockAndDismiss(targetContext)
        pressHomeAndWaitGone()

        // Path 3: Block page (BlockActivity) -> reopen existing SOS task.
        val target = EscapeTestSupport.findNonEssentialLaunchableApp(app)
        server.rulesJsonBody =
            """{"id":"rules-sos-reopen","rulesVersion":2,"childId":"$TEST_CHILD_ID",""" +
                """"screenTime":{"bedtimeStart":"00:00","bedtimeEnd":"00:00"},""" +
                """"appRules":[{"packageId":"${target.packageName}","appName":"${target.packageName}","action":"block","dailyLimitMinutes":0}]}"""
        val blockedRules = runBlocking { entry.ruleRepository().refresh() }
        assertNotNull("blocked rule must load", blockedRules)
        assertEquals(2, blockedRules?.rulesVersion)
        assertEquals(
            "RuleRepository.evaluate(${target.packageName}) must return BLOCK",
            RuleRepository.Decision.BLOCK,
            entry.ruleRepository().evaluate(target.packageName),
        )
        EscapeTestSupport.awaitActivityResumed(app, BlockActivity::class.java, timeoutMs = 15_000L) {
            app.startActivity(target.intent)
        }
        EscapeTestSupport.awaitActivityResumed(app, SosActivity::class.java) {
            scrollOwnPageFor(sendSosRowPattern).click()
        }
        findText(R.string.sos_button)
        assertFalse("Block page reopen must not start countdown", hasText(R.string.sos_stay_calm, 800L))
        server.rulesJsonBody =
            """{"id":"rules-sos-reopen","rulesVersion":3,"childId":"$TEST_CHILD_ID",""" +
                """"screenTime":{"bedtimeStart":"00:00","bedtimeEnd":"00:00"},"appRules":[]}"""
        assertNotNull("allow-all rules must reload", runBlocking { entry.ruleRepository().refresh() })
        EscapeTestSupport.clearBlockAndDismiss(instrumentation, targetContext, entry)
        EscapeTestSupport.runShell(instrumentation, "am force-stop ${target.packageName}")
        pressHomeAndWaitGone()

        // Path 4: Location-off page (LocationOffBlockActivity) -> reopen existing SOS task.
        EscapeTestSupport.awaitActivityResumed(app, LocationOffBlockActivity::class.java) {
            setLocation(on = false)
        }
        EscapeTestSupport.awaitActivityResumed(app, SosActivity::class.java) {
            scrollOwnPageFor(sendSosRowPattern).click()
        }
        findText(R.string.sos_button)
        assertFalse("Location page reopen must not start countdown", hasText(R.string.sos_stay_calm, 800L))
        setLocation(on = true)
        LocationOffState.clear(app)
        pressHomeAndWaitGone()

        // Path 5: Quick-Settings tile PendingIntent fired twice rapidly -> one page, no countdown.
        val tilePendingIntent = PendingIntent.getActivity(
            app,
            0,
            sosLaunchIntent(),
            PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
        )
        val tileSos = EscapeTestSupport.awaitActivityResumed(app, SosActivity::class.java) {
            sendTilePendingIntent(tilePendingIntent)
            sendTilePendingIntent(tilePendingIntent)
        }
        findText(R.string.sos_button)
        assertFalse("Two rapid tile launches must not start a countdown", hasText(R.string.sos_stay_calm, 1_500L))
        // One more tile tap while already in front -> still one page, no countdown.
        sendTilePendingIntent(tilePendingIntent)
        device.waitForIdle()
        findText(R.string.sos_button)
        assertFalse("Tile tap while SOS is already in front must not start a countdown", hasText(R.string.sos_stay_calm, 1_000L))
        assertEquals("Only one SosActivity instance may exist after rapid tile taps", 1, liveSosActivities().size)
        assertEquals(
            "No SOS alert posted across all five entry paths + double tile tap",
            0,
            server.sosPosts.size,
        )

        // EXTRA_DISMISS (parent sos_clear) still closes the single-task SosActivity.
        EscapeTestSupport.awaitActivityDestroyed(app, SosActivity::class.java) {
            app.startActivity(sosLaunchIntent().putExtra(SosActivity.EXTRA_DISMISS, true))
        }
        assertTrue("EXTRA_DISMISS must finish SosActivity", tileSos.isDestroyed || tileSos.isFinishing)
    }

    companion object {
        private const val TEST_DEVICE_ID = "test-device-sos-reopen"
        private const val TEST_CHILD_ID = "test-child-sos-reopen"
    }
}
