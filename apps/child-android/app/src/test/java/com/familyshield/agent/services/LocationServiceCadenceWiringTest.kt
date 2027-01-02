package com.familyshield.agent.services

import java.io.File
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * Roadmap 5.8 (#353): [IdleCadenceTest] proves the rules; this pins that [LocationService]'s loops
 * actually go through them. The service is an Android `Service` with Hilt fields and a coroutine
 * loop, so it does not run on the JVM; its source is read instead, the same way
 * [FirebaseMessagingSvcWiringTest] pins the push path. Out of reach here: the request count on a
 * real idle phone, which is the hardware row in the PR (≤ 3 per 10 minutes, screen off and dozing).
 */
class LocationServiceCadenceWiringTest {

    private val source = sourceFile("app/src/main/java/com/familyshield/agent/services/LocationService.kt").readText()
    private val hostSource = sourceFile("app/src/main/java/com/familyshield/agent/services/ForegroundCommandHost.kt").readText()
    private val engineSource = sourceFile("app/src/main/java/com/familyshield/agent/services/ForegroundPollEngine.kt").readText()
    private val pollerSource = sourceFile("app/src/main/java/com/familyshield/agent/commands/CommandPoller.kt").readText()

    /** The text of one member, from its declaration to the next member at the same indent. */
    private fun body(declaration: String, text: String = source): String {
        val start = text.indexOf(declaration)
        assertTrue("source no longer declares `$declaration`", start >= 0)
        val next = Regex("\n    (?:/\\*\\*|private |internal |override |suspend |fun |companion )").find(text, start + declaration.length)
        return text.substring(start, next?.range?.first ?: text.length)
    }

    private val onStart get() = body("override fun onStartCommand(")

    /**
     * #383 mutant: drop the token step from the shared poll and a token the server cleared is never
     * sent again while a foreground host runs — the worker skips its poll then (IdleCadence.workerShouldPoll),
     * and no push can arrive without a token.
     */
    @Test
    fun `the service poll hands X-Push-Token to the token step after a successful answer`() {
        val poll = body("private suspend fun pollOnceInternal(", pollerSource)
        val guard = poll.indexOf("if (!response.isSuccessful) throw retrofit2.HttpException(response)")
        val step = poll.indexOf("syncPushToken(deviceId, response.headers()[PushTokenUploadPolicy.PUSH_TOKEN_HEADER])")
        assertTrue("the shared poll must guard non-2xx answers before the token step", guard >= 0)
        assertTrue("the shared poll must run the #383 token step", step >= 0)
        assertTrue("only after the 2xx check", step > guard)
        assertTrue(hostSource.contains("commandPoller.pollOnceWithCadence("))
    }

    /**
     * Mutant: put back `delay(COMMAND_POLL_INTERVAL_MS); pollCommandsOnce()` and this fails — the
     * phone polls every 60 s whatever the server says, which is 10 of the 22 idle requests.
     */
    @Test
    fun `the command loop ticks and asks IdleCadence whether a poll is due`() {
        val loop = body("private fun launchLoops(", engineSource)
        assertTrue("the loop waits one IdleCadence tick per turn", loop.contains("pollDelayFn(IdleCadence.pollTickMs("))
        assertTrue(
            "the loop polls only when IdleCadence.pollDue says so, with the server's interval and the screen state",
            loop.contains("IdleCadence.pollDue(lastPollAtMs, now, serverPollMs, isInteractive(), restricted, revocationPending)"),
        )
        assertTrue("the clock is monotonic, so a clock change cannot stall the poll", hostSource.contains("SystemClock.elapsedRealtime()"))
        assertFalse("the fixed 60 s poll constant is gone", source.contains("COMMAND_POLL_INTERVAL_MS"))
        assertFalse("the fixed 60 s poll constant is gone from host", hostSource.contains("COMMAND_POLL_INTERVAL_MS"))
    }

    /**
     * #673: the state that makes the poll 10 s. Mutants, each caught here: delete the `LockState` read
     * and the loop cannot know a lock is up; pass `false` for `restricted` and a locked phone is back
     * at the 60 s cap that cost the Flip4 run 52.4 s on a `resume_internet`; keep
     * `delay(IdleCadence.POLL_TICK_MS)` and the 10 s rule polls at 15 s.
     */
    @Test
    fun `the poll reads the lock state, so a lock or a pause is polled every 10 s`() {
        val loop = body("private fun launchLoops(", engineSource)
        assertTrue(
            "the host asks LockState, which is the state lock, pause and pause_internet all set",
            hostSource.contains("isRestricted = { LockState.isActive(context) }"),
        )
        assertTrue(
            "the state reaches the due rule",
            loop.contains("IdleCadence.pollDue(lastPollAtMs, now, serverPollMs, isInteractive(), restricted, revocationPending)"),
        )
        assertTrue(
            "and the tick is taken after the poll, so a lock set by the poll shortens the wait",
            loop.contains("pollDelayFn(IdleCadence.pollTickMs(isRestricted()))"),
        )
        assertTrue("the import is there", hostSource.contains("import com.familyshield.agent.enforcement.LockState"))
    }

    /**
     * Mutant: call `api.getCommands(deviceId)` again and the header is never read, so the phone stays
     * at 60 s. Second mutant: drop the `HttpException` and a 428 reads as an empty, successful poll,
     * so a phone whose consent was withdrawn would never pause (ADR-0008 §3).
     */
    @Test
    fun `the poll reads X-Poll-After and keeps the 428 consent path`() {
        val poll = body("private suspend fun pollOnceInternal(", pollerSource)
        val fetch = body("private suspend fun fetchCommandsForScope(", pollerSource)
        val hostPoll = body("private suspend fun pollCommandsOnce(", hostSource)
        val step = body("internal suspend fun runSinglePollStep(", engineSource)
        assertTrue(poll.contains("fetchCommandsForScope(scope)"))
        assertTrue(fetch.contains("api.getCommandsWithCadence(scope.deviceId)"))
        assertFalse("the header-less call must not come back here", poll.contains("api.getCommands("))
        assertFalse("the header-less call must not come back in fetchCommandsForScope", fetch.contains("api.getCommands("))
        assertTrue("a non-2xx answer must still throw", poll.contains("if (!response.isSuccessful) throw retrofit2.HttpException(response)"))
        assertTrue(poll.contains("IdleCadence.pollAfterMs("))
        assertTrue(poll.contains("IdleCadence.POLL_AFTER_HEADER"))
        assertTrue("a failed poll falls back to 60 s", step.contains("serverPollMs = IdleCadence.DEFAULT_POLL_MS"))
        assertTrue("the 428 still reaches ConsentState", hostPoll.contains("consentState.onPollFailure(e)"))
    }

    /** Mutant: post live activity on every tick again and a screen-off phone sends one a minute (12 of 23 in phase A). */
    @Test
    fun `live activity is posted only when IdleCadence says so, and idle once the screen is off`() {
        val loop = onStart
        assertTrue(loop.contains("if (IdleCadence.shouldPostLiveActivity(interactive, wasInteractive))"))
        assertTrue("the screen-off snapshot must report idle", loop.contains("usage.postLiveActivity(screenOn = interactive)"))
        assertFalse("no unconditional post in the loop", loop.contains("runCatching { usage.postLiveActivity() }"))
        assertTrue("the edge needs the previous state carried between ticks", loop.contains("wasInteractive = interactive"))
    }

    /** The rule is in [PositionUploadsTest]. Mutant: `flushPings()` in the loop and a stationary phone sends every minute. */
    @Test
    fun `the periodic flush goes through the one flush rule`() {
        assertTrue(onStart.contains("\n                    uploadWhileAwake()\n"))
        assertFalse("no unconditional periodic flush", onStart.contains("flushPings()"))
        val uploads = sourceFile("app/src/main/java/com/familyshield/agent/services/PositionUploads.kt").readText()
        assertTrue(uploads.contains("IdleCadence.shouldFlushWhileAwake("))
    }

    /**
     * #2335, Ahmed's row: the first check whether protection was switched off comes within a minute after the screen goes
     * on. The loop's wait goes on from where it stood, so this holds as long as the loop itself never waits for an
     * answer about positions or live activity. Mutants: wait for either again, or for the fresh fix; put the check last.
     */
    @Test
    fun `nothing the minute loop sends on its own holds up the protection check`() {
        val locLoop = onStart.substringAfter("delay(FLUSH_INTERVAL_MS)").substringBefore("foregroundHost.registerLocationHost(")
        assertTrue(locLoop.contains("val interactive = isInteractive()"))
        assertTrue(locLoop.contains("runCatching { updates.check() }"))
        assertTrue(locLoop.contains("runCatching { askForFreshFixIfStale() }"))
        assertTrue(locLoop.contains("uploadWhileAwake()"))
        assertTrue(locLoop.contains("serviceScope.launch { runCatching { usage.postLiveActivity(screenOn = interactive) } }"))
        assertTrue(source.contains("private fun askForFreshFixIfStale()") && source.contains("private fun uploadWhileAwake()"))
        // Protection checks now run on their own dedicated IO loop in ForegroundPollEngine, never waiting for
        // location fixes, position uploads, or live-activity posts.
        val engineLoop = body("private fun launchLoops(", engineSource)
        assertTrue(engineLoop.contains("tamperDelayFn(tamperIntervalMs)"))
        assertTrue(engineLoop.contains("runSerializedTamperChecks()"))
    }

    /**
     * #2335: the rules are in [PositionUploadsTest]; this pins the moments. Mutants, each caught here: drop the call at an
     * arriving position, at the fix the service asked for, or at the end of the poll; put it before the commands, or wait
     * for it there, and a Lock waits for a position.
     */
    @Test
    fun `an upload is also decided when a position arrives and when a contact ends`() {
        assertTrue(source.contains("updates.check()\n            uploadWhileAwake()\n"))
        assertTrue(body("private fun askForFreshFixIfStale()").contains("onLocation(askedIn, fix)\n                uploadWhileAwake()\n"))
        assertTrue(onStart.contains("foregroundHost.registerLocationHost(onAfterPollSuccess = { uploadWhileAwake() })"))
        val engineStep = body("internal suspend fun runSinglePollStep(", engineSource)
        val answeredBranch = engineStep.substringAfter("is PollResult.Answered ->").substringBefore("PollResult.Handled ->")
        assertTrue("upload hook runs after a 2xx foreground poll answer", answeredBranch.contains("onAfterPollSuccess()"))
        // Awake before the callback returns, and let go also when the service ends before the coroutine starts.
        assertTrue(
            body("private fun uploadWhileAwake()").contains(
                "val letGo = positions.stayAwake()\n" +
                    "        serviceScope.launch { runCatching { noting { positions.flushIfDue() } } }.invokeOnCompletion { letGo() }",
            ),
        )
    }

    /** #2335, the same for the two contacts outside the service. Mutants: upload before the poll; after one that failed. */
    @Test
    fun `a push and the poll worker decide on an upload after the poll`() {
        val main = "app/src/main/java/com/familyshield/agent"
        val push = sourceFile("$main/services/FirebaseMessagingSvc.kt").readText().substringAfter("override fun onMessageReceived(")
        assertTrue(push.contains("poller.pollOnce()\n                    reachedServer = true\n"))
        assertTrue(push.contains("WorkScheduler.syncNow(applicationContext)"))
        val after = push.substringAfter("WorkScheduler.syncNow(applicationContext)")
        assertTrue(after.contains("if (reachedServer) {"))
        assertTrue("inside FCM's window", after.contains("withTimeoutOrNull(UPLOAD_BUDGET_MS)"))
        assertTrue(after.contains("PositionUploads.afterContact(positions, UPLOAD_LIMIT_MS)"))
        val worker = sourceFile("$main/commands/CommandPollWorker.kt").readText()
        val poll = worker.indexOf("entryPoint.commandPoller().pollOnce()\n")
        assertTrue(poll in 0 until worker.indexOf("PositionUploads.afterContact(entryPoint.positionUploads())"))
    }

    /** locate_now is a parent waiting on a map: it must not wait for the 10-minute batch. */
    @Test
    fun `locate_now still flushes at once`() {
        val locate = body("private suspend fun locateNowOnce(")
        assertTrue(locate.contains("runCatching { flushPings() }"))
    }

    /** #1867 mutant: keep a second buffer or a second way up, and the rules of [PositionUploadsTest] don't hold for it. */
    @Test
    fun `positions are queued and sent only through PositionUploads`() {
        assertTrue(body("private fun onLocation(").contains("positions.add("))
        assertTrue(body("suspend fun flushPings()").contains("positions.flush()"))
        val worker = sourceFile("app/src/main/java/com/familyshield/agent/services/PendingPingWorker.kt").readText()
        assertTrue(worker.contains("positionUploads().flush()"))
        val main = sourceFile("app/src/main/java/com/familyshield/agent/services/LocationService.kt").parentFile!!.parentFile!!
        val others = main.walk().filter { it.extension == "kt" }.filter { file ->
            val text = file.readText()
            text.contains("postLocationPings(") || text.contains("pendingPingDao()")
        }.map { it.name }.toSet()
        assertEquals(setOf("PositionUploads.kt", "ApiService.kt", "FamilyShieldDatabase.kt", "StorageModule.kt", "WaitingRowsCleaner.kt"), others)
    }

    /** #2166 review. Mutant: note the period after the wait, and a late answer passes for one of the new period. */
    @Test
    fun `every request notes its period before it asks`() {
        fun before(text: String, note: String, ask: String) {
            val at = text.indexOf(note)
            assertTrue("`$note` before `$ask`", at >= 0 && at < text.indexOf(ask))
        }
        // With the return: no period, no request (Codex, #2166 review).
        val note = "val askedIn = positions.periodForRequest() ?: return\n"
        before(body("private suspend fun locateNowOnce("), note, "LocationFixFetcher.fetchLocation(fused)")
        before(body("private fun askForFreshFixIfStale()"), note, "freshBalancedFix()")
        val fetcher = sourceFile("app/src/main/java/com/familyshield/agent/services/LocationFixFetcher.kt").readText()
        before(fetcher, "val askedIn = positions.periodForRequest()", "fetchLocation(fused)")
        val worker = sourceFile("app/src/main/java/com/familyshield/agent/services/LocationFallbackWorker.kt").readText()
        before(worker, "val askedIn = deps.positionUploads().periodForRequest()", "{ currentLocation() }")
    }

    /** The rules are in [PositionUpdatesTest]. Mutants: drop the check from the loop; end the updates without `stop`; ask past the object. */
    @Test
    fun `the updates run only through PositionUpdates`() {
        assertTrue(source.contains("period = { positions.periodForRequest() }"))
        assertTrue(onStart.contains("runCatching { updates.check() }"))
        assertTrue(source.contains("for (location in result.locations) onLocation(askedIn, location)\n            updates.check()"))
        val destroy = body("override fun onDestroy()")
        assertTrue(destroy.indexOf("updates.stop()") in 0 until destroy.indexOf("serviceScope.cancel()"))
        assertEquals(2, source.split("fused.requestLocationUpdates(").size)
        assertEquals("only PositionUpdates calls it", 2, Regex("requestUpdates\\b").findAll(source).count())
    }

    /** #1867 mutant: drop the call from the loop and nothing on the phone ever asks for a newer fix. */
    @Test
    fun `the loop asks for a fresh fix when the newest one is old, never while consent is paused`() {
        assertTrue(onStart.contains("runCatching { askForFreshFixIfStale() }"))
        val ask = body("private fun askForFreshFixIfStale()")
        assertTrue(ask.contains("consentState.isPaused()"))
        assertTrue(ask.contains("LocationFreshnessPolicy.refreshDue(newest, serviceStartedElapsedMs, lastFreshAskElapsedMs, failedFreshAsks, now)"))
        assertTrue(body("private suspend fun freshBalancedFix()").contains(".setMaxUpdateAgeMillis(LocationFreshnessPolicy.MAX_UPDATE_AGE_MS)"))
    }

    /** #1867 mutant: put `updates.start(STATIONARY_INTERVAL_MS)` there and every command slows a walking phone to 5 minutes. */
    @Test
    fun `a start command keeps the interval of a phone on the move`() {
        assertTrue(onStart.contains("updates.start()\n"))
        assertFalse(onStart.contains("updates.start(STATIONARY_INTERVAL_MS)"))
    }

    /** #1867: a cached fix the server already has is not queued again, so an empty flush must not read as a failed one. */
    @Test
    fun `locate_now counts a fix the server already has as uploaded`() {
        val locate = body("private suspend fun locateNowOnce(")
        assertTrue(locate.contains("val uploaded = samePeriod && (flushed || fetched.location?.let(::isOnServer) == true)"))
        // Mutant: skip this, and a command of the earlier pairing gets its ok from a position of the new one.
        assertTrue(locate.contains("val samePeriod = askedIn == positions.periodForRequest()"))
    }

    /** #1867: the log says when and how exact, never where. */
    @Test
    fun `no log line in the location service carries a coordinate`() {
        val lines = Regex("""Log\.[a-z]\((?:[^()]|\([^()]*\))*\)""").findAll(source).map { it.value }.toList()
        assertTrue(lines.any { it.contains("fix: taken=") })
        assertTrue(lines.none { it.contains("lat") || it.contains("lng") || it.contains("longitude") })
    }

    @Test
    fun `the service poll passes a pending revocation into the due rule`() {
        // Mutant: leave the due rule at 600 s and UnlinkPolicy expires the first answer instead of confirming it.
        val loop = body("private fun launchLoops(", engineSource)
        assertTrue(hostSource.contains("isRevocationPending = { commandPoller.revocationPending() }"))
        assertTrue(loop.contains("val revocationPending = isRevocationPending()"))
        assertTrue(loop.contains("IdleCadence.pollDue(lastPollAtMs, now, serverPollMs, isInteractive(), restricted, revocationPending)"))
    }

    /** Walks up from the Gradle working directory (the `app` module) to the repository root. */
    private fun sourceFile(relative: String): File {
        var dir: File? = File(System.getProperty("user.dir") ?: ".").absoluteFile
        while (dir != null) {
            val candidate = File(dir, relative)
            if (candidate.isFile) return candidate
            dir = dir.parentFile
        }
        throw AssertionError("could not find $relative from ${System.getProperty("user.dir")}")
    }
}
