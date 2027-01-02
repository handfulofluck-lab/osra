package com.familyshield.agent.escape

import android.app.Activity
import android.app.Application
import android.content.Context
import android.content.Intent
import android.os.Build
import android.os.Bundle
import android.os.Process
import android.os.SystemClock
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import androidx.test.uiautomator.By
import androidx.test.uiautomator.UiDevice
import androidx.test.uiautomator.Until
import com.familyshield.agent.data.RuleRepository
import com.familyshield.agent.di.WorkerEntryPoint
import com.familyshield.agent.enforcement.BlockActivity
import com.familyshield.agent.enforcement.BlockRaiseCheckPolicy
import com.familyshield.agent.enforcement.BlockRaisePolicy
import com.familyshield.agent.enforcement.WindowSnapshot
import com.familyshield.agent.services.AccessibilityMonitorService
import com.familyshield.agent.setup.SetupCompletionStore
import dagger.hilt.android.EntryPointAccessors
import kotlinx.coroutines.runBlocking
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Before
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean
import java.util.regex.Pattern

/**
 * #741 slice 2: on-emulator child-escape instrumentation tests for Blocked App enforcement
 * (catalogue row AB01 / AB02).
 *
 * Drives the real production stack: [LocalRulesServer] -> [RuleRepository.refresh] -> DataStore ->
 * [com.familyshield.agent.services.AccessibilityMonitorService] -> [com.familyshield.agent.enforcement.AppBlocker]
 * -> [BlockActivity]. Zero production code changes and zero Thread.sleep calls.
 */
@RunWith(AndroidJUnit4::class)
class BlockEscapeInstrumentedTest {

    private val instrumentation = InstrumentationRegistry.getInstrumentation()
    private val targetContext = instrumentation.targetContext
    private val app: Application
        get() = targetContext.applicationContext as Application

    private lateinit var device: UiDevice
    private lateinit var server: LocalRulesServer
    private lateinit var entry: WorkerEntryPoint
    private var rulesVersionCounter = 1
    private var lastBlockActivity: BlockActivity? = null
    private val touchedTargetPackages = mutableSetOf<String>()

    /** #741/#1879: on failure only, say in which order Home, the raise and the block screen ran. */
    @get:Rule
    val blockOrder = BlockEventOrder(instrumentation) { touchedTargetPackages }

    @Before
    fun setUp() {
        device = EscapeTestSupport.configureUiDevice(instrumentation)
        EscapeTestSupport.ensureAccessibilityMonitorBound(instrumentation, targetContext)
        EscapeTestSupport.clearLockAndDismiss(targetContext)
        lastBlockActivity = null
        touchedTargetPackages.clear()

        server = LocalRulesServer()
        entry = EntryPointAccessors.fromApplication(app, WorkerEntryPoint::class.java)
        runBlocking {
            val saved = entry.agentSettings().savePairing(
                baseUrl = server.baseUrl,
                deviceJwt = "test-jwt-741",
                deviceId = TEST_DEVICE_ID,
                childId = TEST_CHILD_ID,
                hmacSecret = "test-hmac",
            )
            assertTrue("Synthetic test pairing must persist in AgentSettings", saved)
        }
        SetupCompletionStore.markCompleted(app, TEST_DEVICE_ID)
        syncBlockedPackages(emptyList())
    }

    @After
    fun tearDown() {
        blockOrder.endOfTest()
        // Clear AppBlocker's 2s per-package debounce and finish any open BlockActivity so
        // consecutive AB01 tests never inherit debounce state or a stale singleTask overlay.
        runCatching {
            val activity = lastBlockActivity
            if (activity != null) {
                instrumentation.runOnMainSync {
                    for (pkg in touchedTargetPackages) {
                        activity.appBlocker.clearDebounce(pkg)
                    }
                    if (!activity.isFinishing && !activity.isDestroyed) {
                        activity.finish()
                    }
                }
            }
        }
        runCatching { syncBlockedPackages(emptyList()) }
        runCatching { runBlocking { entry.ruleRepository().forgetRules() } }
        runCatching { runBlocking { entry.agentSettings().clearPairing() } }
        runCatching { server.close() }
        for (pkg in touchedTargetPackages) {
            runCatching { forceStopTarget(pkg) }
        }
        device.pressHome()
        device.wait(Until.gone(By.pkg(targetContext.packageName)), 3_000L)
    }

    private fun syncBlockedPackages(packages: List<String>) {
        rulesVersionCounter += 1
        val appRulesJson = packages.joinToString(",") { pkg ->
            """{"packageId":"$pkg","appName":"$pkg","action":"block","dailyLimitMinutes":0}"""
        }
        // #1868: name a bedtime window that never opens (start == end). Without `screenTime` the DTO's default
        // 21:00-07:00 bedtime applies in the emulator's clock, so every run from 21:00 blocked the "allowed"
        // app too: AB01 then failed with reason BEDTIME after the unblock, and E03 could not open its clock app.
        server.rulesJsonBody =
            """{"id":"rules-741","rulesVersion":$rulesVersionCounter,"childId":"$TEST_CHILD_ID",""" +
            """"screenTime":{"bedtimeStart":"00:00","bedtimeEnd":"00:00"},"appRules":[$appRulesJson]}"""
        val refreshed = runBlocking { entry.ruleRepository().refresh() }
        assertTrue("RuleRepository.refresh() must load rules from LocalRulesServer", refreshed != null)
        // #1868: refresh() hands back the cached set when the fetch fails, so a non-null result alone cannot
        // tell a failed fetch from a fresh one. AB01 failed once with the old rules still applied; name the
        // version and the state that explain it instead of failing later on a bare BLOCK.
        if (refreshed!!.rulesVersion != rulesVersionCounter) {
            val direct = runCatching { runBlocking { entry.apiService().getRules(TEST_CHILD_ID) } }
            fail(
                "RuleRepository.refresh() kept rulesVersion ${refreshed.rulesVersion}, expected $rulesVersionCounter " +
                    "(${ruleStateForMessage()}, direct fetch=" +
                    direct.fold({ "v${it.rulesVersion}" }, { "${it.javaClass.simpleName}: ${it.message}" }) + ")",
            )
        }
        for (pkg in packages) {
            assertEquals(
                "RuleRepository.evaluate($pkg) must return BLOCK after refresh",
                RuleRepository.Decision.BLOCK,
                entry.ruleRepository().evaluate(pkg),
            )
        }
    }

    private fun ruleStateForMessage(): String =
        "consentPaused=${entry.consentState().isPaused()}, paired=${entry.agentSettings().isPairedSync()}"

    private fun forceStopTarget(pkg: String) {
        EscapeTestSupport.runShell(instrumentation, "am force-stop $pkg")
    }

    private fun awaitBlockOverlay(trigger: () -> Unit): BlockActivity {
        val resumed = EscapeTestSupport.awaitActivityResumed(
            app,
            BlockActivity::class.java,
            timeoutMs = EscapeTestSupport.DEFAULT_TIMEOUT_MS,
            trigger = trigger,
        )
        lastBlockActivity = resumed
        return resumed
    }

    /**
     * #741 row AB01 (launcher): launching a blocked app from the launcher intent must raise
     * BlockActivity and keep the blocked app unusable.
     *
     * Mutant that breaks this test: returning ALLOW for `action == "block"` in RuleEngine, or
     * skipping enforceVisibleBlocks() in AccessibilityMonitorService.
     */
    @Test
    fun ab01_launcherLaunchOfBlockedAppShowsBlockActivity() {
        val pidBefore = Process.myPid()
        val target = EscapeTestSupport.findNonEssentialLaunchableApp(targetContext)
        val ownPkg = targetContext.packageName
        touchedTargetPackages += target.packageName

        forceStopTarget(target.packageName)
        syncBlockedPackages(listOf(target.packageName))
        device.pressHome()
        device.waitForIdle()

        val blockActivity = awaitBlockOverlay {
            app.startActivity(target.intent)
        }
        val visible = device.wait(Until.hasObject(By.pkg(ownPkg)), 5_000L)
        assertTrue(
            "BlockActivity must be visible in foreground for blocked launcher app ${target.packageName} " +
                "(AB01; currentPkg=${device.currentPackageName}, finishing=${blockActivity.isFinishing})",
            visible,
        )
        assertFalse(
            "Blocked app ${target.packageName} must not remain in foreground",
            device.currentPackageName == target.packageName,
        )
        assertEquals("Agent PID must remain unchanged (E18)", pidBefore, Process.myPid())
    }

    /**
     * #741 rows AB01/AB05: a Home that lands on the block screen just after our raise. The screen must come
     * back once, stay, and count as one attempt for the parent.
     *
     * Home is sent when the block screen is created, because that is the first moment the test can see our
     * raise and the service checks the screen only once, 1.2 s after it.
     *
     * Mutants: drop the check in `raiseDeferred` (never back), check the repeat as well (back twice), or
     * give the repeat its own id (two attempts).
     */
    @Test
    fun ab01_homeOverTheBlockScreenBringsItBackOnceAsOneAttempt() {
        val target = EscapeTestSupport.findNonEssentialLaunchableApp(targetContext)
        val ownPkg = targetContext.packageName
        touchedTargetPackages += target.packageName
        forceStopTarget(target.packageName)
        syncBlockedPackages(listOf(target.packageName))
        device.pressHome()
        device.waitForIdle()
        val attemptsBefore = countedAttempts(target.packageName)

        val homeSent = CountDownLatch(1)
        // On a slow emulator the first screen created can already be the extra raise, or come when the check is
        // due. A Home after the check is not what this row is about: then none is sent, and the row is reported
        // as not forced (osra-security#186).
        val notForced = AtomicBoolean(false)
        val pressHomeOnce = object : Application.ActivityLifecycleCallbacks {
            override fun onActivityCreated(activity: Activity, savedInstanceState: Bundle?) {
                if (activity !is BlockActivity) return
                app.unregisterActivityLifecycleCallbacks(this)
                // Asked in memory: reading the device log here took over a second and made the Home late.
                val inTime = raiseCheckDueInMs().let { it != null && it >= 200L }
                Thread {
                    if (!inTime) {
                        notForced.set(true)
                        homeSent.countDown()
                    } else if (EscapeTestSupport.pressHomeNow(instrumentation)) {
                        homeSent.countDown()
                    }
                }.start()
            }
            override fun onActivityStarted(activity: Activity) = Unit
            override fun onActivityResumed(activity: Activity) = Unit
            override fun onActivityPaused(activity: Activity) = Unit
            override fun onActivityStopped(activity: Activity) = Unit
            override fun onActivitySaveInstanceState(activity: Activity, outState: Bundle) = Unit
            override fun onActivityDestroyed(activity: Activity) = Unit
        }
        app.registerActivityLifecycleCallbacks(pressHomeOnce)
        try {
            awaitBlockOverlay { app.startActivity(target.intent) }
            assertTrue("Android must accept the test's Home", homeSent.await(5, TimeUnit.SECONDS))
        } finally {
            app.unregisterActivityLifecycleCallbacks(pressHomeOnce)
        }
        instrumentation.sendStatus(2, Bundle().apply { putString("forced", if (notForced.get()) "no" else "yes") })
        // The buried screen may still be on its way out, so wait for the service's own extra raise first.
        val deadline = SystemClock.elapsedRealtime() + 5_000L
        while (raisedAgain() == 0 && !notForced.get() && SystemClock.elapsedRealtime() < deadline) device.waitForIdle(250L)
        if (raisedAgain() == 0 && !notForced.get() && blockOrder.read().contains("service check late")) {
            // The emulator ran the check after its limit, so the service rightly raised nothing over whatever was
            // there by then. What counts is that the blocked app is blocked as soon as it is opened again.
            instrumentation.sendStatus(2, Bundle().apply { putString("lateCheck", "yes") })
            assertBlockedAtOnce(target, recents = false)
            assertEquals("a second opening is a second attempt", attemptsBefore + 2, countedAttempts(target.packageName))
            return
        }
        if (!notForced.get()) assertEquals("The service must raise the buried block screen again", 1, raisedAgain())
        assertTrue(
            "The block screen must be back in front (currentPkg=${device.currentPackageName})",
            device.wait(Until.hasObject(By.pkg(ownPkg)), 5_000L),
        )
        assertFalse("and it must stay", device.wait(Until.gone(By.pkg(ownPkg)), 3_000L))
        assertTrue("raised again once, not twice", raisedAgain() <= 1)
        assertEquals("one opening is one attempt", attemptsBefore + 1, countedAttempts(target.packageName))
    }

    /**
     * The check of a raise comes too late, so the block screen is not raised again. The app is then opened again,
     * from Home and from Recents: it is gone at once and the block screen is there, ten times out of ten.
     *
     * The test dates the raise back, so the check is late on every emulator. Rounds in which the check ran before
     * that are done again and counted.
     */
    @Test
    fun ab01_blockedAppOpenedAgainAfterALateCheckIsCoveredAtOnce() {
        val target = EscapeTestSupport.findNonEssentialLaunchableApp(targetContext)
        touchedTargetPackages += target.packageName
        forceStopTarget(target.packageName)
        syncBlockedPackages(listOf(target.packageName))
        device.pressHome()
        device.waitForIdle()
        val times = mutableListOf<Long>()
        var leftOut = 0
        while (times.size < 10) {
            val from = System.currentTimeMillis()
            awaitBlockOverlay { openFromHome(target) }
            val late = dateRaiseBack()
            assertTrue("Android must accept the test's Home", EscapeTestSupport.pressHomeNow(instrumentation))
            // Two openings within two seconds are one for the service.
            val deadline = SystemClock.elapsedRealtime() + 2_500L
            while (SystemClock.elapsedRealtime() < deadline) device.waitForIdle(250L)
            if (!late || logSince(from).none { it.second.endsWith("check late") }) {
                leftOut += 1
                assertTrue("$leftOut rounds left out, only ${times.size} were measured", leftOut <= 10)
            } else {
                assertTrue("Home is in front", device.wait(Until.gone(By.pkg(targetContext.packageName)), 5_000L))
                times += assertBlockedAtOnce(target, recents = times.size % 2 == 1)
            }
            device.pressHome()
            val rest = SystemClock.elapsedRealtime() + 2_500L
            while (SystemClock.elapsedRealtime() < rest) device.waitForIdle(250L)
        }
        instrumentation.sendStatus(2, Bundle().apply { putString("openedAgain", "times=$times leftOut=$leftOut") })
    }

    /**
     * The service left the app, and the block screen is not there yet. The child opens the app again in that gap: it is
     * gone within a second again, and the block screen comes. Ten rounds. A round in which the block screen was faster than
     * the second opening is done again and counted.
     */
    @Test
    fun ab01_blockedAppOpenedAgainBeforeTheBlockScreenIsGoneAtOnce() {
        val target = EscapeTestSupport.findNonEssentialLaunchableApp(targetContext)
        touchedTargetPackages += target.packageName
        forceStopTarget(target.packageName)
        syncBlockedPackages(listOf(target.packageName))
        val app = "${target.packageName}/"
        val times = mutableListOf<List<Long?>>()
        var leftOut = 0
        while (times.size < 10) {
            device.pressHome()
            val rest = SystemClock.elapsedRealtime() + 2_500L
            while (SystemClock.elapsedRealtime() < rest) device.waitForIdle(250L)
            val from = System.currentTimeMillis()
            awaitBlockOverlay {
                openFromHome(target)
                val limit = SystemClock.elapsedRealtime() + 5_000L
                while (SystemClock.elapsedRealtime() < limit &&
                    logSince(from).none { "wm_pause_activity" in it.second && app in it.second }
                ) Unit
                openFromHome(target)
            }
            assertTrue(
                "The block screen must be in front (currentPkg=${device.currentPackageName})",
                device.wait(Until.hasObject(By.pkg(targetContext.packageName)), 5_000L),
            )
            device.waitForIdle()
            val log = logSince(from)
            val block = log.firstOrNull { "Focus entering" in it.second && BlockActivity::class.java.name in it.second }?.first
            val opened = log.filter { "START u0" in it.second && app in it.second }.map { it.first }
            val inFront = timesInFront(log, app)
            val inTheGap = opened.size == 2 && inFront.size >= 2 && (block == null || opened[1] < block)
            instrumentation.sendStatus(
                2, Bundle().apply { putString("gap", "inFront=$inFront second=${opened.getOrNull(1)?.minus(from)} blockScreen=${block?.minus(from)} counts=$inTheGap") },
            )
            // 1.2 s on a simulated phone, agreed on 25 Dec 2026 for simulated phones only. A real one keeps one second.
            val limitMs = if (Build.HARDWARE == "ranchu" || Build.HARDWARE == "goldfish") 1_200L else 1_000L
            assertTrue("the app was in front for $inFront ms", inFront.all { it != null && it <= limitMs })
            if (inTheGap) {
                times += inFront
            } else {
                leftOut += 1
                assertTrue("$leftOut rounds left out, only ${times.size} were measured", leftOut <= 10)
            }
        }
        instrumentation.sendStatus(2, Bundle().apply { putString("openedInTheGap", "times=$times leftOut=$leftOut") })
    }

    /**
     * The app is opened again right after its block screen started, at about 0.2, 0.6, 0.95 and 1.04 seconds, three times
     * each. The service looks once the spacing between two block screens is over, and again while the block screen is on its way out: a
     * second after that the app is gone, and the block screen is in front and stays there. The app is a quiet one: it opens
     * and then stands still, so only the look finds it.
     * It has a second from the look, or from the moment it is in front when that is later. Rounds in which the second
     * opening came after the look are done again and counted.
     */
    @Test
    fun ab01_blockedAppOpenedRightAfterTheBlockScreenIsBlockedAgain() {
        val quiet = instrumentation.context.packageName
        syncBlockedPackages(listOf(quiet))
        val app = "$quiet/"
        fun open() = EscapeTestSupport.runShell(instrumentation, "am start -n $quiet/${QuietScreen::class.java.name}")
        val block = BlockActivity::class.java.name
        val times = mutableListOf<Long>()
        var leftOut = 0
        while (times.size < 12) {
            device.pressHome()
            val rest = SystemClock.elapsedRealtime() + 2_500L
            while (SystemClock.elapsedRealtime() < rest) device.waitForIdle(250L)
            val from = System.currentTimeMillis()
            open()
            var started: Long? = null
            val limit = SystemClock.elapsedRealtime() + 10_000L
            while (started == null && SystemClock.elapsedRealtime() < limit) {
                started = logSince(from).firstOrNull { "START u0" in it.second && block in it.second }?.first
            }
            assertTrue("the block screen starts", started != null)
            val opening = started!! + listOf(200L, 600L, 950L, 1_040L)[times.size % 4] - 50L
            while (System.currentTimeMillis() < opening) SystemClock.sleep(10L)
            open()
            SystemClock.sleep(6_000L)
            val log = logSince(from)
            val second = log.lastOrNull { "START u0" in it.second && app in it.second }?.first
            val lastOpen = log.lastOrNull { "wm_resume_activity" in it.second && app in it.second }?.first
            val gone = log.lastOrNull { "wm_pause_activity" in it.second && app in it.second }?.first
            val inFront = log.lastOrNull { "Focus entering" in it.second && app in it.second }?.first
            val afterBlock = second?.minus(started)
            val goneAt = gone?.minus(started)
            instrumentation.sendStatus(
                2,
                Bundle().apply {
                    putString("openedRightAfter", "second=$afterBlock resumed=${lastOpen?.minus(started)} focus=${inFront?.minus(started)} goneAt=$goneAt")
                },
            )
            assertTrue("the app is gone again, $goneAt ms after its block screen started", gone != null && (lastOpen == null || gone >= lastOpen))
            assertTrue(
                "The block screen must be in front (currentPkg=${device.currentPackageName})",
                device.wait(Until.hasObject(By.pkg(targetContext.packageName)), 1_000L),
            )
            assertFalse("and it must stay", device.wait(Until.gone(By.pkg(targetContext.packageName)), 1_500L))
            if (afterBlock != null && afterBlock in 0L..1_050L) {
                val deadlineFrom = maxOf(1_050L, inFront?.minus(started) ?: 0L)
                assertTrue("the app is gone $goneAt ms after its block screen started", goneAt!! <= deadlineFrom + 1_000L)
                times += goneAt
            } else {
                leftOut += 1
                assertTrue("$leftOut rounds left out, only ${times.size} were measured", leftOut <= 12)
            }
        }
        instrumentation.sendStatus(2, Bundle().apply { putString("openedRightAfterAll", "times=$times leftOut=$leftOut") })
    }

    /** For every time the app was opened: how long it had the focus. 0 when it never got it, null when it never lost it. */
    private fun timesInFront(log: List<Pair<Long, String>>, app: String): List<Long?> {
        val opened = log.filter { app in it.second && ("wm_resume_activity" in it.second || "wm_restart_activity" in it.second) }.map { it.first }
        val stretches = FocusTimes.stretches(log, app)
        return opened.mapIndexed { at, start ->
            val own = stretches.filter { (since, _) -> since >= start && since < (opened.getOrNull(at + 1) ?: Long.MAX_VALUE) }
            if (own.any { it.second == null }) null else own.sumOf { (since, end) -> end!! - since }
        }
    }

    /**
     * The app was open when the phone was locked, and the parent blocks it meanwhile. A block screen that starts behind
     * the lock screen closes again, so it has to come once the phone is unlocked: five times out of five, and the app
     * has the focus for a second at most.
     */
    @Test
    fun ab01_appBlockedBehindTheLockScreenIsCoveredAfterTheUnlock() {
        val target = EscapeTestSupport.findNonEssentialLaunchableApp(targetContext)
        touchedTargetPackages += target.packageName
        val app = "${target.packageName}/"
        val block = BlockActivity::class.java.name
        val keyguard = targetContext.getSystemService(android.app.KeyguardManager::class.java)
        val times = mutableListOf<Long>()
        EscapeTestSupport.runShell(instrumentation, "locksettings set-disabled false")
        try {
            repeat(5) {
                syncBlockedPackages(emptyList())
                forceStopTarget(target.packageName)
                device.pressHome()
                val rest = SystemClock.elapsedRealtime() + 2_500L
                while (SystemClock.elapsedRealtime() < rest) device.waitForIdle(250L)
                openFromHome(target)
                assertTrue("the app is open", device.wait(Until.hasObject(By.pkg(target.packageName)), 5_000L))
                device.sleep()
                val locked = SystemClock.elapsedRealtime() + 5_000L
                while (!keyguard.isKeyguardLocked && SystemClock.elapsedRealtime() < locked) SystemClock.sleep(50L)
                device.wakeUp()
                assertTrue("NOT MEASURED: the lock screen is not on", keyguard.isKeyguardLocked)
                syncBlockedPackages(listOf(target.packageName))
                SystemClock.sleep(3_000L)
                assertTrue("NOT MEASURED: the lock screen went away", keyguard.isKeyguardLocked)

                val from = System.currentTimeMillis()
                EscapeTestSupport.runShell(instrumentation, "wm dismiss-keyguard")
                val limit = SystemClock.elapsedRealtime() + 5_000L
                while (SystemClock.elapsedRealtime() < limit && logSince(from).none { "Focus entering" in it.second && block in it.second }) Unit
                val log = logSince(from)
                val covered = log.firstOrNull { "Focus entering" in it.second && block in it.second }?.first?.minus(from)
                val inFront = FocusTimes.focusedMs(log, app)
                val focusLines = FocusTimes.describe(log, from, app, block)
                instrumentation.sendStatus(2, Bundle().apply { putString("afterUnlock", "inFront=$inFront blockScreen=$covered $focusLines") })
                assertTrue("the block screen comes after the unlock, $focusLines", covered != null)
                assertTrue("the app was in front for $inFront ms, $focusLines", inFront != null && inFront <= 1_000L)
                times += inFront!!
            }
        } finally {
            if (!device.isScreenOn) device.wakeUp()
            EscapeTestSupport.runShell(instrumentation, "wm dismiss-keyguard")
        }
        instrumentation.sendStatus(2, Bundle().apply { putString("afterUnlockAll", "times=$times") })
    }

    /**
     * The app has the focus for a second at most, and the block screen follows. Returns how long the child had the app
     * in front. A slow emulator can give the focus only after the pause, so the time ends when the focus is lost. How
     * long the block screen took is written down next to it.
     */
    private fun assertBlockedAtOnce(target: EscapeTestSupport.TargetAppIntent, recents: Boolean): Long {
        val from = System.currentTimeMillis()
        awaitBlockOverlay { if (recents) openFromRecents(target) else openFromHome(target) }
        assertTrue(
            "The block screen must be in front (currentPkg=${device.currentPackageName})",
            device.wait(Until.hasObject(By.pkg(targetContext.packageName)), 5_000L),
        )
        device.waitForIdle()
        val log = logSince(from)
        fun first(what: String, whose: String, since: Long = from) =
            log.firstOrNull { it.first >= since && what in it.second && whose in it.second }?.first
        val app = "${target.packageName}/"
        val opened = first("wm_resume_activity", app) ?: first("wm_restart_activity", app)
        assertTrue("the blocked app was opened", opened != null)
        val sinceOpened = log.filter { it.first >= opened!! }
        val inFront = FocusTimes.focusedMs(sinceOpened, app)
        val focusLines = FocusTimes.describe(sinceOpened, opened!!, app, BlockActivity::class.java.name)
        val covered = first("Focus entering", BlockActivity::class.java.name, opened)?.minus(opened)
        instrumentation.sendStatus(2, Bundle().apply { putString("againCovered", "recents=$recents inFront=$inFront blockScreen=$covered") })
        assertTrue("the app was in front for $inFront ms (recents=$recents) $focusLines", inFront != null && inFront <= 1_000L)
        return inFront!!
    }

    /** From the shell: Android holds an app's own start back for five seconds after Home. */
    private fun openFromHome(target: EscapeTestSupport.TargetAppIntent) {
        val screen = checkNotNull(targetContext.packageManager.getLaunchIntentForPackage(target.packageName)?.component)
        EscapeTestSupport.runShell(
            instrumentation,
            "am start -a android.intent.action.MAIN -c android.intent.category.LAUNCHER -n ${screen.flattenToString()}",
        )
    }

    private fun openFromRecents(target: EscapeTestSupport.TargetAppIntent) {
        device.pressRecentApps()
        val snapshotPattern = Pattern.compile(".*:id/(snapshot|task_view_thumbnail)")
        val taskCard = device.wait(Until.findObject(By.res(snapshotPattern)), 4_000L)
            ?: device.wait(Until.findObject(By.descContains(target.label)), 2_000L)
        if (taskCard != null) taskCard.click() else device.pressRecentApps()
    }

    /** Makes the waiting check of the last raise a late one. False when no check is waiting any more. */
    private fun dateRaiseBack(): Boolean {
        val type = AccessibilityMonitorService::class.java
        val service = type.getDeclaredField("activeInstance").apply { isAccessible = true }.get(null) ?: return false
        val field = type.getDeclaredField("raiseToCheck").apply { isAccessible = true }
        var waiting = false
        instrumentation.runOnMainSync {
            val raise = field.get(service) as Pair<*, *>? ?: return@runOnMainSync
            field.set(service, raise.first to raise.second as Long - BlockRaiseCheckPolicy.CHECK_WINDOW_MS)
            waiting = true
        }
        return waiting
    }

    /** Android's own log since [fromMs], with the time of each line. */
    private fun logSince(fromMs: Long): List<Pair<Long, String>> {
        val since = String.format(java.util.Locale.US, "%d.%03d", fromMs / 1000, fromMs % 1000)
        val time = Regex("""^\s*(\d+)\.(\d{3})""")
        return EscapeTestSupport.runShell(instrumentation, "logcat -d -b events,main,system -v epoch -T $since").lines()
            .mapNotNull { line -> time.find(line)?.let { (it.groupValues[1] + it.groupValues[2]).toLong() to line.trimEnd() } }
    }

    /**
     * The other side of the late-event rule: the blocked app really comes back just after our raise, while
     * Android names no window. The service may wait for its reads, and must then still send Home and raise.
     *
     * The window list is emptied by the test. The raise counts as one second old when the first event of the app
     * is judged, not when the test asks for the app: on main (28 Dec, run 52228601351) that event came so late
     * that the 2.5 s were over, and the service rightly covered the app without its reads. The date is written
     * just before each judgement and stays from the first one that starts the reads. Mutants: end the last read
     * without a decision; set `EVENT_ONLY_HOLD_MS` under one second.
     */
    @Test
    fun ab01_blockedAppBackWhileNoWindowIsNamedIsCoveredAgain() {
        val target = EscapeTestSupport.findNonEssentialLaunchableApp(targetContext)
        touchedTargetPackages += target.packageName
        forceStopTarget(target.packageName)
        syncBlockedPackages(listOf(target.packageName))
        device.pressHome()
        device.waitForIdle()
        awaitBlockOverlay { app.startActivity(target.intent) }
        // Let the check of this raise pass first; it is not what is measured here.
        val checked = SystemClock.elapsedRealtime() + 5_000L
        while (!blockOrder.read().contains("service check after=") && SystemClock.elapsedRealtime() < checked) device.waitForIdle(250L)

        val type = AccessibilityMonitorService::class.java
        val service = type.getDeclaredField("activeInstance").apply { isAccessible = true }.get(null)
        val hide = type.getDeclaredField("snapshotForTest").apply { isAccessible = true }
        val policy = type.getDeclaredField("blockRaisePolicy").apply { isAccessible = true }.get(service) as BlockRaisePolicy
        val lateEvent = type.getDeclaredField("lateEvent").apply { isAccessible = true }
        val backAt = SystemClock.elapsedRealtime()
        var readsFromMs: Long? = null // when the first event of the app was judged, and the reads began
        var lastJudgedMs = backAt
        try {
            instrumentation.runOnMainSync {
                hide.set(service, { _: WindowSnapshot ->
                    // On the service's own thread, before every judgement.
                    val now = SystemClock.elapsedRealtime()
                    val reading = lateEvent.get(service)
                    if (reading != null && readsFromMs == null) {
                        readsFromMs = reading.javaClass.getDeclaredField("sinceMs").apply { isAccessible = true }.getLong(reading)
                    }
                    if (readsFromMs == null) {
                        lastJudgedMs = now
                        policy.noteRaised(target.packageName, System.currentTimeMillis() - 1_000L, now - 1_000L)
                    }
                    WindowSnapshot(null, emptyList())
                })
            }
            awaitBlockOverlay { app.startActivity(target.intent) }
        } finally {
            instrumentation.runOnMainSync { hide.set(service, null) }
        }
        val coveredMs = SystemClock.elapsedRealtime() - backAt
        val order = blockOrder.read()
        val held = Regex("""hold end=unreadable reads=4 after=(\d+)""").find(order)
        val branch = if (order.contains("service hold start")) "reads" else "home at once"
        // The age this event would have had if the raise were dated when the test asked for the app.
        val event = "branch=$branch event=${(readsFromMs ?: lastJudgedMs) - backAt} ageFromStart=${(readsFromMs ?: lastJudgedMs) - backAt + 1_000L}"
        assertTrue("the service must wait for its four reads, then decide ($event)", held != null)
        val heldMs = held!!.groupValues[1].toLong()
        instrumentation.sendStatus(2, Bundle().apply { putString("lateReturn", "held=$heldMs covered=$coveredMs $event") })
        assertTrue("the wait added $heldMs ms, at most 1,500 are allowed", heldMs <= 1_500L)
    }

    /** Milliseconds until the service checks its raise, or null when that check has run or none is waiting. */
    private fun raiseCheckDueInMs(): Long? {
        val type = AccessibilityMonitorService::class.java
        val service = type.getDeclaredField("activeInstance").apply { isAccessible = true }.get(null) ?: return null
        val raise = type.getDeclaredField("raiseToCheck").apply { isAccessible = true }.get(service) as Pair<*, *>? ?: return null
        return raise.second as Long + BlockRaiseCheckPolicy.CHECK_DELAY_MS - SystemClock.elapsedRealtime()
    }

    private fun raisedAgain(): Int = blockOrder.read().split(" | ").count { it.endsWith("service raise again") }

    /** The parent's count for [pkg], over any day so midnight cannot split it ([AttemptCounter]'s own store). */
    private fun countedAttempts(pkg: String): Int =
        targetContext.getSharedPreferences("osra_block_attempts", Context.MODE_PRIVATE).all
            .filterKeys { it.startsWith("app|$pkg|") }
            .values.sumOf { it as Int }

    /**
     * #741 row AB01 (E03 Recents): an app opened before being blocked (so it sits in Recents)
     * must be covered by BlockActivity immediately when reopened from Recents after blocking.
     *
     * Mutant that breaks this test: only checking fresh launches and missing Recents re-entry
     * window-state transitions in AccessibilityMonitorService.
     */
    @Test
    fun ab01_e03_recentsReopenOfBlockedAppShowsBlockActivity() {
        val pidBefore = Process.myPid()
        val target = EscapeTestSupport.findNonEssentialLaunchableApp(targetContext)
        val ownPkg = targetContext.packageName
        touchedTargetPackages += target.packageName

        // 1. Open while allowed so the app genuinely sits at the top of Recents, then go Home.
        forceStopTarget(target.packageName)
        syncBlockedPackages(emptyList())
        // A system "isn't responding" dialog on the booting emulator covered the clock app (currentPkg=android).
        val dismissedBefore = EscapeTestSupport.dismissSystemNotRespondingDialog(device)
        app.startActivity(target.intent)
        var seeded = device.wait(Until.hasObject(By.pkg(target.packageName)), 15_000L)
        var dismissedAfter: String? = null
        if (!seeded) {
            dismissedAfter = EscapeTestSupport.dismissSystemNotRespondingDialog(device)
            if (dismissedAfter != null) {
                app.startActivity(target.intent)
                seeded = device.wait(Until.hasObject(By.pkg(target.packageName)), 15_000L)
            }
        }
        if (!seeded) {
            fail(
                "Allowed app ${target.packageName} must open before seeding Recents " +
                    "(currentPkg=${device.currentPackageName}, focus=[${EscapeTestSupport.focusSummary(instrumentation)}], " +
                    "dismissedBefore=$dismissedBefore, dismissedAfter=$dismissedAfter)",
            )
        }
        device.pressHome()
        assertTrue(
            "Home must leave ${target.packageName} in background before blocking",
            device.wait(Until.gone(By.pkg(target.packageName)), 5_000L),
        )

        // 2. Block the app and reopen it from Recents: wait deterministically for the Recents task
        // card (Pixel Launcher snapshot or label), falling back to Android's native double-tap
        // Recents quick-switch if Overview exposes no clickable task node.
        syncBlockedPackages(listOf(target.packageName))
        val blockActivity = awaitBlockOverlay { openFromRecents(target) }
        val visible = device.wait(Until.hasObject(By.pkg(ownPkg)), 5_000L)
        assertTrue(
            "BlockActivity must cover ${target.packageName} reopened from Recents " +
                "(AB01/E03; currentPkg=${device.currentPackageName}, front=${EscapeTestSupport.frontWindowKind(instrumentation)}, finishing=${blockActivity.isFinishing})",
            visible,
        )
        assertEquals("Agent PID must remain unchanged (E18)", pidBefore, Process.myPid())
    }

    /**
     * #741 row AB01 (deep link): opening a blocked app via an ACTION_VIEW deep link must be
     * intercepted and covered by BlockActivity.
     *
     * Mutant that breaks this test: bypassing AccessibilityMonitorService block enforcement on
     * non-launcher Activity entries.
     */
    @Test
    fun ab01_deepLinkToBlockedAppShowsBlockActivity() {
        val pidBefore = Process.myPid()
        val target = EscapeTestSupport.findDeepLinkTarget(targetContext)
        val ownPkg = targetContext.packageName
        touchedTargetPackages += target.packageName

        forceStopTarget(target.packageName)
        syncBlockedPackages(listOf(target.packageName))
        device.pressHome()
        device.waitForIdle()

        val blockActivity = awaitBlockOverlay {
            app.startActivity(target.intent)
        }
        val visible = device.wait(Until.hasObject(By.pkg(ownPkg)), 5_000L)
        assertTrue(
            "BlockActivity must cover ${target.packageName} opened via deep link " +
                "(AB01; currentPkg=${device.currentPackageName}, finishing=${blockActivity.isFinishing})",
            visible,
        )
        assertFalse(
            "Blocked deep-link target ${target.packageName} must not stay in foreground",
            device.currentPackageName == target.packageName,
        )
        assertEquals("Agent PID must remain unchanged (E18)", pidBefore, Process.myPid())
    }

    /**
     * #741 row AB01 (share sheet): sharing text into a blocked app via the Android share sheet
     * (ACTION_SEND chooser) must raise BlockActivity as soon as the blocked share target opens.
     *
     * Mutant that breaks this test: letting share-sheet launched activities run uncovered in
     * AccessibilityMonitorService.enforceVisibleBlocks.
     */
    @Test
    fun ab01_shareSheetIntoBlockedAppShowsBlockActivity() {
        val pidBefore = Process.myPid()
        val target = EscapeTestSupport.findShareTarget(targetContext)
        val ownPkg = targetContext.packageName
        touchedTargetPackages += target.packageName

        forceStopTarget(target.packageName)
        syncBlockedPackages(listOf(target.packageName))
        device.pressHome()
        device.waitForIdle()

        val genericSend = Intent(Intent.ACTION_SEND)
            .setType("text/plain")
            .putExtra(Intent.EXTRA_TEXT, "osra-escape-share-test")
        val chooser = Intent.createChooser(genericSend, "Share escape test")
            .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)

        val blockActivity = awaitBlockOverlay {
            app.startActivity(chooser)
            val labelPattern = Pattern.compile(Pattern.quote(target.label), Pattern.CASE_INSENSITIVE)
            val chooserEntry = device.wait(Until.findObject(By.text(labelPattern)), 4_000L)
            if (chooserEntry != null) {
                chooserEntry.click()
                // If ChooserActivity dismissed or stayed up without raising BlockActivity,
                // dispatch the resolved ACTION_SEND component directly so the share target opens.
                if (!device.wait(Until.hasObject(By.pkg(ownPkg)), 3_000L)) {
                    app.startActivity(target.intent)
                }
            } else {
                app.startActivity(target.intent)
            }
        }
        val visible = device.wait(Until.hasObject(By.pkg(ownPkg)), 5_000L)
        assertTrue(
            "BlockActivity must cover ${target.packageName} opened via share sheet " +
                "(AB01; currentPkg=${device.currentPackageName}, finishing=${blockActivity.isFinishing})",
            visible,
        )
        assertFalse(
            "Blocked share target ${target.packageName} must not remain in foreground",
            device.currentPackageName == target.packageName,
        )
        assertEquals("Agent PID must remain unchanged (E18)", pidBefore, Process.myPid())
    }

    /**
     * #741 row AB01 (positive control — unblock): after removing the block rule and refreshing
     * rules, the previously blocked app opens and stays usable without BlockActivity reappearing.
     *
     * Mutant that breaks this test: failing to clear a removed app block on RuleRepository.refresh()
     * or leaving stale BlockActivity enforcement after unblock.
     */
    @Test
    fun ab01_unblockingAppRestoresLaunchAndDismissesBlock() {
        val target = EscapeTestSupport.findNonEssentialLaunchableApp(targetContext)
        val ownPkg = targetContext.packageName
        touchedTargetPackages += target.packageName

        // 1. Confirm blocked first.
        forceStopTarget(target.packageName)
        syncBlockedPackages(listOf(target.packageName))
        device.pressHome()
        device.waitForIdle()

        val blockActivity = awaitBlockOverlay {
            app.startActivity(target.intent)
        }
        val blockVisible = device.wait(Until.hasObject(By.pkg(ownPkg)), EscapeTestSupport.DEFAULT_TIMEOUT_MS)
        assertTrue(
            "BlockActivity must show while ${target.packageName} is blocked " +
                "(AB01; currentPkg=${device.currentPackageName}, finishing=${blockActivity.isFinishing})",
            blockVisible,
        )

        // 2. Unblock via rules refresh, dismiss BlockActivity, and verify the app opens and stays open.
        syncBlockedPackages(emptyList())
        val afterUnblock = entry.ruleRepository().verdict(target.packageName)
        assertEquals(
            "RuleRepository.evaluate(${target.packageName}) must return ALLOW after unblock " +
                "(reason=${afterUnblock.reason}, ${ruleStateForMessage()})",
            RuleRepository.Decision.ALLOW,
            afterUnblock.decision,
        )
        instrumentation.runOnMainSync {
            blockActivity.appBlocker.clearDebounce(target.packageName)
            if (!blockActivity.isFinishing && !blockActivity.isDestroyed) {
                blockActivity.finish()
            }
        }
        device.pressHome()
        device.wait(Until.gone(By.pkg(ownPkg)), 3_000L)

        app.startActivity(target.intent)
        val reopened = device.wait(Until.hasObject(By.pkg(target.packageName)), 15_000L)
        assertTrue(
            "Unblocked app ${target.packageName} must open and stay visible " +
                "(AB01; currentPkg=${device.currentPackageName})",
            reopened,
        )
        assertTrue(
            "OSRA BlockActivity must not cover unblocked app ${target.packageName}",
            device.wait(Until.gone(By.pkg(ownPkg)), 3_000L),
        )
    }

    companion object {
        private const val TEST_DEVICE_ID = "test-device-741"
        private const val TEST_CHILD_ID = "test-child-741"
    }
}
