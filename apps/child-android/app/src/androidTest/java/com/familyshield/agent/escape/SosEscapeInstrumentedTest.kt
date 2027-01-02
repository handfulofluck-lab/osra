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
import com.familyshield.agent.commands.Ringer
import com.familyshield.agent.di.WorkerEntryPoint
import com.familyshield.agent.enforcement.LockState
import com.familyshield.agent.setup.SetupCompletionStore
import com.familyshield.agent.sos.SosActivity
import com.familyshield.agent.sos.SosStateMachine
import dagger.hilt.android.EntryPointAccessors
import kotlinx.coroutines.runBlocking
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import java.util.concurrent.CopyOnWriteArrayList
import java.util.concurrent.TimeUnit
import java.util.regex.Pattern

/**
 * #741 slice 3: on-emulator instrumentation tests for Child SOS pocket-dial guard (catalogue row AQ01).
 *
 * Verifies that the SOS countdown cannot skip straight to firing and cancels cleanly with zero
 * alert POSTs. (SOS over active Device Lock is tracked separately as #1852 so this PR stays
 * strictly test-only.) Zero production code changes and zero Thread.sleep calls.
 */
@RunWith(AndroidJUnit4::class)
class SosEscapeInstrumentedTest {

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

        server = LocalRulesServer()
        entry = EntryPointAccessors.fromApplication(app, WorkerEntryPoint::class.java)
        runBlocking {
            val saved = entry.agentSettings().savePairing(
                baseUrl = server.baseUrl,
                deviceJwt = "test-jwt-741-aq01",
                deviceId = TEST_DEVICE_ID,
                childId = TEST_CHILD_ID,
                hmacSecret = "test-hmac",
            )
            assertTrue("Synthetic test pairing must persist in AgentSettings", saved)
        }
        SetupCompletionStore.markCompleted(app, TEST_DEVICE_ID)
    }

    @After
    fun tearDown() {
        runCatching {
            app.startActivity(
                Intent(app, SosActivity::class.java)
                    .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                    .putExtra(SosActivity.EXTRA_DISMISS, true),
            )
        }
        runCatching { EscapeTestSupport.clearLockAndDismiss(targetContext) }
        runCatching { runBlocking { entry.agentSettings().clearPairing() } }
        runCatching { server.close() }
        device.pressHome()
        device.wait(Until.gone(By.pkg(targetContext.packageName)), 3_000L)
    }

    /**
     * Read-only screen state for the AQ01 failure message: package names, window names and flags, never on-screen
     * text. Called only once the assertion has already failed, so it adds no wait to a passing run.
     */
    private fun sosScreenState(activity: Activity): String =
        "currentPkg=${device.currentPackageName}, " +
            "focus=[${EscapeTestSupport.focusSummary(instrumentation)}], " +
            "ownNodesVisible=${device.hasObject(By.pkg(targetContext.packageName))}, " +
            "notRespondingDialog=${device.hasObject(By.res("android", "aerr_wait"))}, " +
            "sosShowing=${SosActivity.isShowing}, sosWindowFocus=${activity.hasWindowFocus()}, " +
            "sosFinishing=${activity.isFinishing}, sosDestroyed=${activity.isDestroyed}, " +
            "lockShowing=${LockActivity.isShowing}, ringing=${Ringer.isRinging}"

    /**
     * #741 row AQ01 (pocket-dial guard & cancel): tapping the SOS button starts the cancelable
     * countdown without skipping directly to firing, and tapping Cancel transitions to the
     * cancelled state with zero alert POSTs to the server (checked immediately upon cancellation,
     * without sleeping for an additional countdown duration).
     *
     * Mutant that breaks this test: firing the SOS alert immediately on tap (skipping Counting)
     * or ignoring the Cancel button inside SosStateMachine.
     */
    @Test
    fun aq01_sosCountdownCanBeCanceledAndResistsFastPocketDialTaps() {
        val pidBefore = Process.myPid()
        val ownPkg = targetContext.packageName
        val sosButtonText = targetContext.getString(R.string.sos_button)
        val stayCalmText = targetContext.getString(R.string.sos_stay_calm)
        val cancelText = targetContext.getString(R.string.sos_cancel)
        val cancelledText = targetContext.getString(R.string.sos_cancelled)
        val closeText = targetContext.getString(R.string.sos_close)

        val sosBtnPattern = Pattern.compile(Pattern.quote(sosButtonText), Pattern.CASE_INSENSITIVE)
        val cancelPattern = Pattern.compile(Pattern.quote(cancelText), Pattern.CASE_INSENSITIVE)
        val closePattern = Pattern.compile(Pattern.quote(closeText), Pattern.CASE_INSENSITIVE)

        val sosActivity = EscapeTestSupport.awaitActivityResumed(app, SosActivity::class.java) {
            app.startActivity(
                Intent(app, SosActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK),
            )
        }

        val sosBtn = device.wait(Until.findObject(By.pkg(ownPkg).text(sosBtnPattern)), EscapeTestSupport.DEFAULT_TIMEOUT_MS)
        if (sosBtn == null) {
            // #741 AQ01: SosActivity resumed, but its button never appeared. Say what was on screen instead.
            fail("SOS button must be visible on SosActivity (AQ01; ${sosScreenState(sosActivity)})")
        }
        sosBtn!!.click()

        // Countdown screen must appear (not immediate Alert sent).
        val countingVisible = device.wait(Until.hasObject(By.pkg(ownPkg).text(stayCalmText)), 4_000L)
        assertTrue(
            "SOS must enter cancelable countdown before sending (AQ01; currentPkg=${device.currentPackageName})",
            countingVisible,
        )
        assertEquals("No SOS alert may be posted before countdown completes", 0, server.alertPostCount.get())

        val cancelBtn = device.wait(Until.findObject(By.pkg(ownPkg).text(cancelPattern)), 3_000L)
        assertNotNull("Cancel button must be visible during SOS countdown", cancelBtn)
        // UI/UX Bureau (#2056, 8236591126): under stress a small word is hard to hit. 32 dp is free on each side.
        val button = generateSequence(cancelBtn) { it.parent }.first { it.isClickable }.visibleBounds
        val full = device.displayWidth - 64 * targetContext.resources.displayMetrics.density
        assertTrue("Cancel must be as wide as the page: ${button.width()} of $full px", button.width() >= full - 2)
        awaitCancelWorks()
        cancelBtn.click()

        val cancelledVisible = device.wait(Until.hasObject(By.pkg(ownPkg).text(cancelledText)), 4_000L)
        assertTrue("SOS cancelled confirmation must appear after Cancel (AQ01)", cancelledVisible)
        assertEquals("Canceled SOS must never POST an alert", 0, server.alertPostCount.get())

        EscapeTestSupport.awaitActivityDestroyed(app, SosActivity::class.java) {
            val closeBtn = device.wait(Until.findObject(By.pkg(ownPkg).text(closePattern)), 3_000L)
            assertNotNull("Close button must be visible on SosActivity", closeBtn)
            closeBtn.click()
        }
        assertEquals("Agent PID must remain unchanged (E18)", pidBefore, Process.myPid())
    }

    /**
     * #2030: a countdown that nobody cancels sends one SOS. Not before it ends, and only the server's answer
     * brings the words that OSRA received it.
     *
     * Mutants that break this test: a countdown loop that never ends or forgets `onFired()`, one that fires early,
     * and one that fires twice.
     */
    @Test
    fun aq01_sosIsSentOnceWhenTheCountdownRunsOut() {
        val ownPkg = targetContext.packageName
        fun anyCase(id: Int) =
            By.pkg(ownPkg).text(Pattern.compile(Pattern.quote(targetContext.getString(id)), Pattern.CASE_INSENSITIVE))

        EscapeTestSupport.awaitActivityResumed(app, SosActivity::class.java) {
            app.startActivity(
                Intent(app, SosActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK),
            )
        }
        val sosBtn = device.wait(Until.findObject(anyCase(R.string.sos_button)), EscapeTestSupport.DEFAULT_TIMEOUT_MS)
        assertNotNull("SOS button must be visible on SosActivity", sosBtn)
        val pressedAtMs = SystemClock.elapsedRealtime()
        sosBtn.click()

        val sos = server.sosPosts.poll(20, TimeUnit.SECONDS)
        assertNotNull("The SOS must reach the server when the countdown runs out", sos)
        val waitedMs = sos!!.receivedAtMs - pressedAtMs
        assertTrue(
            "The SOS must not leave before the countdown ends; it came after $waitedMs ms",
            waitedMs >= SosStateMachine.DEFAULT_COUNTDOWN_MS,
        )

        for (id in listOf(R.string.sos_sent_title, R.string.sos_sent_body)) {
            val words = targetContext.getString(id)
            assertTrue("After the server's answer the page must say: $words",
                device.wait(Until.hasObject(By.pkg(ownPkg).text(words)), EscapeTestSupport.DEFAULT_TIMEOUT_MS))
        }
        assertOneSos(sos)

        EscapeTestSupport.awaitActivityDestroyed(app, SosActivity::class.java) {
            val closeBtn = device.wait(Until.findObject(anyCase(R.string.sos_close)), 3_000L)
            assertNotNull("Close button must be visible after the SOS was sent", closeBtn)
            closeBtn.click()
        }
    }

    /**
     * Ahmed on #2599: a frightened child taps SOS twice, quickly, and the second tap lands on the wide "Cancel".
     * The SOS still goes out, once.
     *
     * Mutant that breaks this test: a "Cancel" that works from the first moment of the countdown.
     */
    @Test
    fun aq01_secondQuickTapOnCancelDoesNotStopTheSos() {
        val ownPkg = targetContext.packageName
        fun find(id: Int) = checkNotNull(
            device.wait(
                Until.findObject(
                    By.pkg(ownPkg).text(Pattern.compile(Pattern.quote(targetContext.getString(id)), Pattern.CASE_INSENSITIVE)),
                ),
                EscapeTestSupport.DEFAULT_TIMEOUT_MS,
            ),
        ) { targetContext.getString(id) }

        EscapeTestSupport.awaitActivityResumed(app, SosActivity::class.java) {
            app.startActivity(
                Intent(app, SosActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK),
            )
        }
        // One countdown only to learn where "Cancel" is: looking for it takes longer than the second that counts.
        find(R.string.sos_button).click()
        val cancel = find(R.string.sos_cancel).visibleCenter
        awaitCancelWorks()
        device.click(cancel.x, cancel.y)
        find(R.string.sos_cancelled)

        var quick = false
        for (attempt in 1..5) {
            val sos = find(R.string.sos_button).visibleCenter
            val pressedAtMs = SystemClock.elapsedRealtime()
            device.click(sos.x, sos.y)
            // Long enough for the countdown page to be there.
            SystemClock.sleep(300L)
            device.click(cancel.x, cancel.y)
            quick = SystemClock.elapsedRealtime() - pressedAtMs < SosStateMachine.CANCEL_WAITS_MS
            if (quick) break
            // A slow emulator: "Cancel" may rightly have worked. Start again from the first page.
            if (!device.wait(Until.hasObject(By.pkg(ownPkg).text(targetContext.getString(R.string.sos_cancelled))), 1_000L)) {
                find(R.string.sos_cancel).click()
                find(R.string.sos_cancelled)
            }
        }
        assertTrue("The emulator was too slow for two taps within a second", quick)

        val sos = server.sosPosts.poll(20, TimeUnit.SECONDS)
        assertNotNull("The second quick tap must not cancel the SOS", sos)
        assertOneSos(sos!!)
    }

    /**
     * Lock screen SOS entry (`#1793#7677797145 §2`, `7681237909`): while Device Lock is active,
     * tapping "Send SOS to my parents" (`c02_send_sos_row`) opens [SosActivity] on top of Lock
     * while keeping Emergency call and Call a parent reachable; both Close and system Back return
     * straight to [LockActivity] with no other app reachable in between and zero SOS alerts posted.
     *
     * Uses the #1868 never-open bedtime window (`00:00`–`00:00`) so the emulator's wall clock never
     * injects an unrelated scheduled bedtime mode.
     */
    @Test
    fun aq01_lockSosButtonOpensSosAndCloseReturnsToLockWithNoEscape() {
        val pidBefore = Process.myPid()
        val ownPkg = targetContext.packageName
        val lockTitle = targetContext.getString(R.string.lock_locked_title)
        val emergencyCallText = targetContext.getString(R.string.lock_emergency_call)
        val callParentText = targetContext.getString(R.string.c02_call_parent)
        val sendSosText = targetContext.getString(R.string.c02_send_sos_row)
        val sosButtonText = targetContext.getString(R.string.sos_button)
        val closeText = targetContext.getString(R.string.sos_close)

        val sendSosPattern = Pattern.compile(Pattern.quote(sendSosText), Pattern.CASE_INSENSITIVE)
        val sosBtnPattern = Pattern.compile(Pattern.quote(sosButtonText), Pattern.CASE_INSENSITIVE)
        val closePattern = Pattern.compile(Pattern.quote(closeText), Pattern.CASE_INSENSITIVE)

        // #1868 never-open bedtime window so wall-clock bedtime never interferes.
        server.rulesJsonBody =
            """{"id":"rules-lock-sos","rulesVersion":1,"childId":"$TEST_CHILD_ID",""" +
                """"screenTime":{"bedtimeStart":"00:00","bedtimeEnd":"00:00"},"appRules":[]}"""
        val refreshed = runBlocking { entry.ruleRepository().refresh() }
        assertNotNull("RuleRepository.refresh() must load never-open bedtime fixture", refreshed)
        assertEquals(1, refreshed?.rulesVersion)

        val resumedActivities = CopyOnWriteArrayList<String>()
        val tracker = object : Application.ActivityLifecycleCallbacks {
            override fun onActivityCreated(a: Activity, s: Bundle?) = Unit
            override fun onActivityStarted(a: Activity) = Unit
            override fun onActivityResumed(a: Activity) { resumedActivities.add(a::class.java.simpleName) }
            override fun onActivityPaused(a: Activity) = Unit
            override fun onActivityStopped(a: Activity) = Unit
            override fun onActivitySaveInstanceState(a: Activity, o: Bundle) = Unit
            override fun onActivityDestroyed(a: Activity) = Unit
        }
        app.registerActivityLifecycleCallbacks(tracker)
        try {
            LockState.set(app, LockActivity.MODE_LOCKED)
            EscapeTestSupport.awaitActivityResumed(app, LockActivity::class.java) {
                app.startActivity(
                    Intent(app, LockActivity::class.java)
                        .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                        .putExtra(LockActivity.EXTRA_MODE, LockActivity.MODE_LOCKED),
                )
            }
            assertTrue(
                "LockActivity title must be visible",
                device.wait(Until.hasObject(By.pkg(ownPkg).text(lockTitle)), EscapeTestSupport.DEFAULT_TIMEOUT_MS),
            )
            assertTrue(
                "Emergency call button must remain visible on LockActivity",
                device.wait(Until.hasObject(By.pkg(ownPkg).text(emergencyCallText)), 3_000L),
            )
            assertTrue(
                "Call a parent button must remain visible on LockActivity",
                device.wait(Until.hasObject(By.pkg(ownPkg).text(callParentText)), 3_000L),
            )
            val sendSosBtn = device.wait(Until.findObject(By.pkg(ownPkg).text(sendSosPattern)), 5_000L)
            assertNotNull("Send SOS to my parents button must be visible on LockActivity", sendSosBtn)

            // 1. Lock -> tap Send SOS -> SosActivity opens and stays on top of Lock.
            EscapeTestSupport.awaitActivityResumed(app, SosActivity::class.java) {
                sendSosBtn.click()
            }
            assertTrue(
                "SOS button must be visible on SosActivity opened from Lock",
                device.wait(Until.hasObject(By.pkg(ownPkg).text(sosBtnPattern)), EscapeTestSupport.DEFAULT_TIMEOUT_MS),
            )
            assertTrue("SosActivity.isShowing must be true while SOS is open over Lock", SosActivity.isShowing)
            assertTrue("LockState must stay active while SOS is open", LockState.isActive(app))

            // 2. Tap Close on SosActivity -> returns straight back to LockActivity.
            EscapeTestSupport.awaitActivityResumed(app, LockActivity::class.java) {
                val closeBtn = device.wait(Until.findObject(By.pkg(ownPkg).text(closePattern)), 5_000L)
                assertNotNull("Close button must be visible on SosActivity", closeBtn)
                closeBtn.click()
            }
            assertTrue(
                "LockActivity must be visible right after closing SOS",
                device.wait(Until.hasObject(By.pkg(ownPkg).text(lockTitle)), EscapeTestSupport.DEFAULT_TIMEOUT_MS),
            )
            assertFalse("SosActivity must no longer be showing after Close", SosActivity.isShowing)
            assertTrue("LockState must stay active after Close", LockState.isActive(app))

            // 3. Second return path: Lock -> Send SOS -> system Back -> straight back to LockActivity.
            val sendSosBtnAgain = device.wait(Until.findObject(By.pkg(ownPkg).text(sendSosPattern)), 5_000L)
            assertNotNull("Send SOS button must remain reachable on LockActivity after Close", sendSosBtnAgain)
            EscapeTestSupport.awaitActivityResumed(app, SosActivity::class.java) {
                sendSosBtnAgain.click()
            }
            assertTrue(
                "SOS screen must open on second tap",
                device.wait(Until.hasObject(By.pkg(ownPkg).text(sosBtnPattern)), EscapeTestSupport.DEFAULT_TIMEOUT_MS),
            )
            EscapeTestSupport.awaitActivityResumed(app, LockActivity::class.java) {
                device.pressBack()
            }
            assertTrue(
                "LockActivity must be visible right after Back from SOS",
                device.wait(Until.hasObject(By.pkg(ownPkg).text(lockTitle)), EscapeTestSupport.DEFAULT_TIMEOUT_MS),
            )
            assertFalse("SosActivity must no longer be showing after Back", SosActivity.isShowing)
            assertTrue("LockState must stay active after Back from SOS", LockState.isActive(app))

            // 4. Verify zero non-Lock/non-SOS OSRA activities were resumed and Home cannot escape Lock.
            assertTrue(
                "Only LockActivity and SosActivity may resume during Lock -> SOS -> Close/Back; saw=$resumedActivities",
                resumedActivities.all { it == "LockActivity" || it == "SosActivity" },
            )
            EscapeTestSupport.awaitActivityResumed(app, LockActivity::class.java, timeoutMs = 8_000L) {
                device.pressHome()
            }
            assertTrue(
                "LockActivity must still block Home after returning from SOS",
                device.wait(Until.hasObject(By.pkg(ownPkg).text(lockTitle)), 5_000L),
            )
            assertEquals("Opening and closing SOS must never POST an alert", 0, server.alertPostCount.get())
            assertEquals("Agent PID must remain unchanged (E18)", pidBefore, Process.myPid())
        } finally {
            app.unregisterActivityLifecycleCallbacks(tracker)
        }
    }

    /** "Cancel" works after the first second (#2599), and then the page counts from 4 or less. */
    private fun awaitCancelWorks() {
        val counting = targetContext.getString(R.string.sos_sending, "#")
        val fourOrLess = Pattern.compile(Pattern.quote(counting.substringBefore("#")) + "[1-4]" + Pattern.quote(counting.substringAfter("#")))
        assertTrue(
            "The countdown must go on",
            device.wait(Until.hasObject(By.pkg(targetContext.packageName).text(fourOrLess)), 3_000L),
        )
    }

    /**
     * The page and the queue may both send a press at the same moment. The server stores one alert for one key, so
     * a second key would be a second SOS for the parent.
     */
    private fun assertOneSos(first: LocalRulesServer.SosPost) {
        val keys = mutableSetOf(dedupeKeyOf(first))
        val quietAtMs = SystemClock.elapsedRealtime() + 5_000L
        while (true) {
            val next = server.sosPosts.poll(quietAtMs - SystemClock.elapsedRealtime(), TimeUnit.MILLISECONDS) ?: break
            keys.add(dedupeKeyOf(next))
        }
        assertEquals("One press must be one SOS for the parent", 1, keys.size)
    }

    private fun dedupeKeyOf(post: LocalRulesServer.SosPost): String =
        checkNotNull(Regex("\"dedupeKey\":\"([^\"]+)\"").find(post.body)) { "SOS without a dedupe key" }.groupValues[1]

    companion object {
        private const val TEST_DEVICE_ID = "test-device-741-aq01"
        private const val TEST_CHILD_ID = "test-child-741-aq01"
    }
}
