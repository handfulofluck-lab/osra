package com.familyshield.agent.services

import android.app.admin.DevicePolicyManager
import android.content.Context
import com.familyshield.agent.commands.CommandAckPolicy
import com.familyshield.agent.commands.CommandDispatcher
import com.familyshield.agent.commands.CommandPoller
import com.familyshield.agent.data.AgentSettings
import com.familyshield.agent.data.ConsentState
import com.familyshield.agent.data.RuleRepository
import com.familyshield.agent.network.ApiService
import com.familyshield.agent.network.DeviceUnlinker
import com.familyshield.agent.network.UnlinkPolicy
import com.familyshield.agent.network.dto.CommandAckDto
import com.familyshield.agent.network.dto.DeviceCommandDto
import com.familyshield.agent.push.CommandFetchTrigger
import com.familyshield.agent.push.PushWakeHandler
import com.familyshield.agent.recovery.WorkerStallWatchdogPolicy
import com.familyshield.agent.security.DeviceAdminManager
import com.familyshield.agent.security.ParentPinStore
import java.io.File
import java.io.IOException
import java.util.concurrent.CopyOnWriteArrayList
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicInteger
import java.util.concurrent.atomic.AtomicLong
import java.util.concurrent.atomic.AtomicReference
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineStart
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.async
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeout
import okhttp3.Headers
import okhttp3.MediaType.Companion.toMediaType
import okhttp3.ResponseBody.Companion.toResponseBody
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import org.mockito.Mockito
import org.mockito.stubbing.Answer
import retrofit2.Response

/**
 * Single-owner foreground command polling and tamper-check tests when either `LocationService` or
 * `AccessibilityMonitorService` (or both) is active.
 *
 * Covers:
 * - Single active poll loop regardless of host (`LOCATION` / `ACCESSIBILITY` / both).
 * - Shared `isSignAndUploadAllowed()` eligibility gate for both foreground and worker/push entry
 *   points (separate from consent pause on a verified pairing).
 * - Unpaired rounds before pairing never count as asked (first poll fires on the next tick after
 *   pairing) and pre-pairing Accessibility uptime does not trigger a false 30-min worker stall.
 * - Periodic `CommandPollWorker` skips while Accessibility polls, push wakes still run, and the
 *   15-minute periodic backstop runs when neither host is active.
 * - Overlapping and non-overlapping mid-flight host handoffs in both directions: max 1 concurrent
 *   foreground fetch (`foregroundPollMutex`), 1 dispatch per command, fresh 0 -> 1 start
 *   immediately due, `serverPollMs` preserved.
 * - Push wake arriving beside a hanging foreground fetch OR beside a hanging ack of an earlier
 *   command dispatches Unlock immediately (< 2 s), while duplicate command IDs across overlapping
 *   polls run exactly once.
 * - Real `ForegroundCommandHost` `428` consent refusal path: preserves release commands, pauses
 *   `ConsentState`, and resets a previously long `serverPollMs` back to `IdleCadence.DEFAULT_POLL_MS`.
 * - `401 device_revoked` reaches `UnlinkPolicy` under the Accessibility host.
 * - Periodic `tamperChecksOnce` and stalled-worker drain serialize on `tamperMutex` and run when
 *   only Accessibility is active.
 * - All loops execute off the main thread (`Dispatchers.IO`) and check coroutine context `isActive`.
 */
class ForegroundCommandHostTest {

    private class FakeCommandApi(
        private val delegate: ApiService = Mockito.mock(ApiService::class.java),
        private val onAckCommand: suspend (deviceId: String, commandId: String, body: CommandAckDto) -> Unit = { _, _, _ -> },
        private val onGetCommands: suspend (String) -> Response<List<DeviceCommandDto>>,
    ) : ApiService by delegate {
        override suspend fun getCommandsWithCadence(
            deviceId: String,
            ackCapable: Int,
            runsReleaseCommands: Int,
        ): Response<List<DeviceCommandDto>> = onGetCommands(deviceId)

        override suspend fun ackCommand(
            deviceId: String,
            commandId: String,
            body: CommandAckDto,
        ) {
            onAckCommand(deviceId, commandId, body)
        }
    }

    private fun recordingDispatcher(
        onSendAck: (commandId: String, ack: CommandAckDto) -> Boolean = { _, _ -> true },
        onDispatch: (type: String, commandId: String?) -> Unit,
    ): CommandDispatcher =
        Mockito.mock(
            CommandDispatcher::class.java,
            Answer { inv ->
                when {
                    inv.method.name == "executeLocalForAck" -> {
                        onDispatch(inv.getArgument(0), inv.getArgument(2))
                        CommandAckDto(status = "ok")
                    }
                    inv.method.name == "dispatchAndAck" -> {
                        onDispatch(inv.getArgument(0), inv.getArgument(2))
                        CommandDispatcher.DispatchAckStatus.Acked
                    }
                    inv.method.name == "sendAck" || inv.method.name.startsWith("sendAck$") -> {
                        onSendAck(inv.getArgument(0), inv.getArgument(1))
                    }
                    else -> Mockito.RETURNS_DEFAULTS.answer(inv)
                }
            },
        )

    private fun newRealDispatcher(
        api: ApiService,
        settings: AgentSettings,
        consent: ConsentState,
        rules: RuleRepository,
    ): CommandDispatcher = CommandDispatcher(
        context = Mockito.mock(Context::class.java),
        rules = rules,
        devicePolicyManager = Mockito.mock(DevicePolicyManager::class.java),
        consent = consent,
        deviceAdmin = Mockito.mock(DeviceAdminManager::class.java),
        api = api,
        settings = settings,
        parentPin = Mockito.mock(ParentPinStore::class.java),
        positions = Mockito.mock(PositionUploads::class.java),
    )

    private fun recordingUnlinker(unlinkCount: AtomicInteger): DeviceUnlinker =
        Mockito.mock(
            DeviceUnlinker::class.java,
            Answer { inv ->
                if (inv.method.name == "unlink") {
                    unlinkCount.incrementAndGet()
                    Unit
                } else {
                    Mockito.RETURNS_DEFAULTS.answer(inv)
                }
            },
        )

    private fun configurableSettings(
        deviceId: () -> String? = { "dev-1" },
        signAndUploadAllowed: () -> Boolean = { true },
        pairingGeneration: () -> String? = { null },
        onRecordUpdateChannel: (deviceId: String, useTest: Boolean) -> Boolean = { _, _ -> false },
    ): AgentSettings =
        Mockito.mock(
            AgentSettings::class.java,
            Answer { inv ->
                when {
                    inv.method.name == "isSignAndUploadAllowed" -> signAndUploadAllowed()
                    inv.method.name == "deviceId" -> deviceId()
                    inv.method.name == "pairingGenerationSync" -> pairingGeneration()
                    inv.method.name == "enrollmentKey" -> null
                    inv.method.name == "pushToken" -> null
                    inv.method.name == "protectionEndSync" -> null
                    inv.method.name == "recordUpdateChannel" || inv.method.name.startsWith("recordUpdateChannel$") -> {
                        onRecordUpdateChannel(inv.getArgument(0), inv.getArgument(1))
                    }
                    else -> Mockito.RETURNS_DEFAULTS.answer(inv)
                }
            },
        )

    private fun newPoller(
        api: ApiService,
        dispatcher: CommandDispatcher = recordingDispatcher { _, _ -> },
        unlinkPolicy: UnlinkPolicy = UnlinkPolicy(confirmAfterMs = 0L),
        unlinker: DeviceUnlinker = recordingUnlinker(AtomicInteger(0)),
        consent: ConsentState = newConsentState(),
        rules: RuleRepository = Mockito.mock(RuleRepository::class.java),
        settings: AgentSettings = configurableSettings(),
    ): CommandPoller {
        val context = Mockito.mock(Context::class.java)
        return CommandPoller(
            context = context,
            api = api,
            settings = settings,
            dispatcher = dispatcher,
            unlinkPolicy = unlinkPolicy,
            unlinker = unlinker,
            consent = consent,
            rules = rules,
        )
    }

    private fun newConsentState(settings: AgentSettings = configurableSettings()): ConsentState {
        val context = Mockito.mock(Context::class.java)
        val prefs = Mockito.mock(android.content.SharedPreferences::class.java)
        Mockito.`when`(context.getSharedPreferences(Mockito.anyString(), Mockito.anyInt())).thenReturn(prefs)
        return ConsentState(settings, context)
    }

    private fun okResponse(
        commands: List<DeviceCommandDto> = emptyList(),
        pollAfterSec: Int? = null,
        updateChannel: String? = null,
    ): Response<List<DeviceCommandDto>> {
        val headersBuilder = Headers.Builder()
        if (pollAfterSec != null) headersBuilder.add(IdleCadence.POLL_AFTER_HEADER, pollAfterSec.toString())
        if (updateChannel != null) headersBuilder.add("X-OSRA-Update-Channel", updateChannel)
        return Response.success(commands, headersBuilder.build())
    }

    /**
     * Mutant: skip `isSignAndUploadAllowed()` in `CommandPoller.pollOnceWithCadence` -> a device
     * with a readable `deviceId` in `PAIRING_REQUIRED` (managed=true, signing disallowed) calls
     * `getCommandsWithCadence` before signing permission is restored.
     */
    @Test
    fun `signing disallowed with deviceId present makes zero API calls and zero dispatches until restored`() = runBlocking {
        val signingAllowed = AtomicBoolean(false)
        val apiCalls = AtomicInteger(0)
        val dispatched = CopyOnWriteArrayList<String>()

        val settings = configurableSettings(
            deviceId = { "dev-1" },
            signAndUploadAllowed = { signingAllowed.get() },
        )
        val dispatcher = recordingDispatcher { _, commandId ->
            if (commandId != null) dispatched.add(commandId)
        }
        val api = FakeCommandApi {
            apiCalls.incrementAndGet()
            okResponse(commands = listOf(DeviceCommandDto(id = "cmd-restored", type = "lock")), pollAfterSec = 120)
        }
        val poller = newPoller(api = api, dispatcher = dispatcher, settings = settings)

        // While signing is disallowed, neither foreground nor worker/push entry points enter the API.
        assertEquals(CommandPoller.CadencePollResult.NotEligible, poller.pollOnceWithCadence("accessibility"))
        poller.pollOnce()
        assertEquals("zero API calls while signing is disallowed", 0, apiCalls.get())
        assertTrue("zero dispatches while signing is disallowed", dispatched.isEmpty())

        // Once signing permission is restored, foreground polling fetches and dispatches normally.
        signingAllowed.set(true)
        assertEquals(CommandPoller.CadencePollResult.Answered(120_000L), poller.pollOnceWithCadence("accessibility"))
        assertEquals("one API call after signing restored", 1, apiCalls.get())
        assertEquals(listOf("cmd-restored"), dispatched)
    }

    /**
     * Mutant: stamp `lastPollAtMs = now` even on `PollResult.NotPaired` -> Accessibility running
     * before pairing delays the first real poll after pairing by up to 60 s instead of polling on
     * the very next tick.
     */
    @Test
    fun `accessibility started before pairing polls on the very next tick once paired`() = runBlocking {
        val clockMs = AtomicLong(1_000L)
        val paired = AtomicBoolean(false)
        val unpairedRounds = AtomicInteger(0)
        val pairedPollCount = AtomicInteger(0)
        val fourUnpairedTicksDone = CompletableDeferred<Unit>()
        val allowPairingTick = CompletableDeferred<Unit>()
        val fifthTickDone = CompletableDeferred<Unit>()

        val engine = ForegroundPollEngine(
            dispatcher = Dispatchers.Default,
            clock = { clockMs.get() },
            isPaired = { paired.get() },
            isInteractive = { true },
            isRestricted = { false },
            isRevocationPending = { false },
            pollOnce = {
                if (!paired.get()) {
                    unpairedRounds.incrementAndGet()
                    ForegroundPollEngine.PollResult.NotPaired
                } else {
                    pairedPollCount.incrementAndGet()
                    ForegroundPollEngine.PollResult.Answered(serverPollMs = 60_000L)
                }
            },
            pollDelayFn = {
                if (paired.get()) {
                    fifthTickDone.complete(Unit)
                    delay(60_000)
                } else {
                    clockMs.addAndGet(5_000L)
                    if (unpairedRounds.get() >= 4) {
                        fourUnpairedTicksDone.complete(Unit)
                        allowPairingTick.await()
                    }
                }
            },
            tamperDelayFn = { delay(60_000) },
        )

        try {
            engine.registerHost(ForegroundPollEngine.Host.ACCESSIBILITY)
            withTimeout(2_000) { fourUnpairedTicksDone.await() }
            assertEquals("zero paired polls before pairing", 0, pairedPollCount.get())
            assertEquals("exactly four unpaired ticks advanced clock to 21 s (< 60 s)", 21_000L, clockMs.get())

            paired.set(true)
            allowPairingTick.complete(Unit)
            withTimeout(2_000) { fifthTickDone.await() }
            assertEquals("first poll must fire on the very next tick after pairing without waiting 60 s", 1, pairedPollCount.get())
            assertEquals("four unpaired rounds ran beforehand", 4, unpairedRounds.get())
        } finally {
            allowPairingTick.complete(Unit)
            engine.unregisterHost(ForegroundPollEngine.Host.ACCESSIBILITY)
        }
    }

    /**
     * Mutant: call `isPaired()` synchronously under `stateLock` inside `registerHost()` ->
     * cold service bind (`AccessibilityMonitorService.onServiceConnected` on main thread) blocks
     * waiting on a suspended `AgentSettings` read instead of returning immediately.
     */
    @Test
    fun `cold host registration returns immediately without waiting for suspended pairing read`() = runBlocking {
        val isPairedEntered = CountDownLatch(1)
        val releaseIsPaired = CountDownLatch(1)
        val firstPollReached = CompletableDeferred<Unit>()

        val engine = ForegroundPollEngine(
            dispatcher = Dispatchers.IO,
            clock = { 5_000L },
            isPaired = {
                isPairedEntered.countDown()
                assertTrue("releaseIsPaired timed out", releaseIsPaired.await(5, TimeUnit.SECONDS))
                true
            },
            isInteractive = { true },
            isRestricted = { false },
            isRevocationPending = { false },
            pollOnce = {
                firstPollReached.complete(Unit)
                ForegroundPollEngine.PollResult.Handled
            },
            pollDelayFn = { delay(60_000) },
            tamperDelayFn = { delay(60_000) },
        )

        try {
            val startNs = System.nanoTime()
            engine.registerHost(ForegroundPollEngine.Host.ACCESSIBILITY)
            val registerMs = (System.nanoTime() - startNs) / 1_000_000L

            assertTrue("registerHost must return immediately without blocking on isPaired (was ${registerMs}ms)", registerMs < 250L)
            assertTrue("background IO loop invokes isPaired off the registration thread", isPairedEntered.await(2, TimeUnit.SECONDS))

            releaseIsPaired.countDown()
            withTimeout(2_000) { firstPollReached.await() }
            assertEquals("watchdog anchor initialized on background loop once isPaired returns true", 5_000L, engine.pairedSinceElapsedMs)
        } finally {
            releaseIsPaired.countDown()
            engine.unregisterHost(ForegroundPollEngine.Host.ACCESSIBILITY)
        }
    }

    /**
     * Mutant: initialize watchdog start anchor at Accessibility bind time before pairing ->
     * leaving Accessibility enabled for >30 min before pairing triggers a false `worker_stall_detected`
     * immediately after pairing completes.
     */
    @Test
    fun `pre-pairing accessibility uptime over 30 minutes does not trigger false worker stall right after pairing`() = runBlocking {
        val clockMs = AtomicLong(1_000L)
        val paired = AtomicBoolean(false)
        val firstUnpairedPoll = CompletableDeferred<Unit>()

        val engine = ForegroundPollEngine(
            dispatcher = Dispatchers.Default,
            clock = { clockMs.get() },
            isPaired = { paired.get() },
            isInteractive = { true },
            isRestricted = { false },
            isRevocationPending = { false },
            pollOnce = {
                if (!paired.get()) {
                    ForegroundPollEngine.PollResult.NotPaired
                } else {
                    ForegroundPollEngine.PollResult.Answered(serverPollMs = 60_000L)
                }
            },
            pollDelayFn = {
                // Signal only after runSinglePollStep has returned NotPaired and cleared the anchor (engine:190-210).
                firstUnpairedPoll.complete(Unit)
                delay(60_000)
            },
            tamperDelayFn = { delay(60_000) },
        )

        try {
            engine.registerHost(ForegroundPollEngine.Host.ACCESSIBILITY)
            withTimeout(2_000) { firstUnpairedPoll.await() }
            assertEquals("anchor stays null while unpaired", null, engine.pairedSinceElapsedMs)

            // 40 minutes pass before pairing finishes.
            clockMs.set(40L * 60_000L)
            paired.set(true)
            val anchorAtPairing = engine.syncPairedSinceElapsedMs(paired = true, nowElapsedMs = clockMs.get())
            assertEquals("anchor starts at pairing time, not pre-pairing bind time", 40L * 60_000L, anchorAtPairing)

            // 1 minute after pairing: must NOT report a 30-min stall.
            val oneMinAfterPairing = 41L * 60_000L
            assertFalse(
                "must not trigger worker stall 1 min after pairing despite 41 min of Accessibility uptime",
                WorkerStallWatchdogPolicy.shouldRecover(
                    paired = true,
                    consentPaused = false,
                    online = true,
                    lastWorkerCompletedElapsedMs = null,
                    serviceStartedElapsedMs = engine.syncPairedSinceElapsedMs(paired = true, nowElapsedMs = oneMinAfterPairing),
                    lastRecoveryElapsedMs = null,
                    nowElapsedMs = oneMinAfterPairing,
                ),
            )

            // 30 full minutes after pairing with no worker completion: genuine stall triggers normally.
            val thirtyMinAfterPairing = 70L * 60_000L
            assertTrue(
                "genuine 30-min stall after pairing must still recover",
                WorkerStallWatchdogPolicy.shouldRecover(
                    paired = true,
                    consentPaused = false,
                    online = true,
                    lastWorkerCompletedElapsedMs = null,
                    serviceStartedElapsedMs = engine.syncPairedSinceElapsedMs(paired = true, nowElapsedMs = thirtyMinAfterPairing),
                    lastRecoveryElapsedMs = null,
                    nowElapsedMs = thirtyMinAfterPairing,
                ),
            )
        } finally {
            engine.unregisterHost(ForegroundPollEngine.Host.ACCESSIBILITY)
        }
    }

    /**
     * Mutant: ignore `foregroundHostRunning` in [IdleCadence.workerShouldPoll] and the periodic
     * worker fetches alongside Accessibility's poll, or skip when `wake = true` and push wakes break.
     */
    @Test
    fun `periodic worker skips while accessibility polls, push wake still fetches, and neither-host backstop runs`() {
        assertFalse(
            "periodic worker must skip when Accessibility is actively polling without Location",
            IdleCadence.workerShouldPoll(locationServiceRunning = false, foregroundHostRunning = true, wake = false),
        )
        assertTrue(
            "push wake must still fetch when Accessibility is polling",
            IdleCadence.workerShouldPoll(locationServiceRunning = false, foregroundHostRunning = true, wake = true),
        )
        assertTrue(
            "15-minute periodic backstop must run when neither host is active",
            IdleCadence.workerShouldPoll(locationServiceRunning = false, foregroundHostRunning = false, wake = false),
        )
        assertFalse(
            "periodic worker must skip when both hosts are active",
            IdleCadence.workerShouldPoll(locationServiceRunning = true, foregroundHostRunning = true, wake = false),
        )
    }

    /**
     * Mutant: leave `serverPollMs` at 60 s or ignore dark-screen cadence when Accessibility is the
     * sole host, and the Accessibility host polls at the wrong interval.
     *
     * Synchronization: signals settle inside `pollDelayFn` (after `runSinglePollStep` writes
     * `serverPollMs`), separate from `tamperDelayFn`, and counts poll-loop ticks only.
     */
    @Test
    fun `accessibility-only host polls immediately on start, obeys server interval on dark screen, and accelerates when interactive or restricted`() = runBlocking {
        val clockMs = AtomicLong(1_000L)
        val interactive = AtomicBoolean(false)
        val restricted = AtomicBoolean(false)
        val pollTimes = CopyOnWriteArrayList<Long>()
        val pollHosts = CopyOnWriteArrayList<ForegroundPollEngine.Host>()
        val firstSettled = CompletableDeferred<Unit>()
        val secondSettled = CompletableDeferred<Unit>()
        val thirdSettled = CompletableDeferred<Unit>()
        val pollTickCount = AtomicInteger(0)
        val waitFourDarkTicks = CompletableDeferred<Unit>()
        val darkTickTarget = AtomicInteger(Int.MAX_VALUE)

        val engine = ForegroundPollEngine(
            dispatcher = Dispatchers.Default,
            clock = { clockMs.get() },
            isInteractive = { interactive.get() },
            isRestricted = { restricted.get() },
            isRevocationPending = { false },
            pollOnce = { host ->
                pollHosts.add(host)
                pollTimes.add(clockMs.get())
                ForegroundPollEngine.PollResult.Answered(serverPollMs = 300_000L)
            },
            pollDelayFn = {
                val polls = pollTimes.size
                if (polls >= 1) firstSettled.complete(Unit)
                if (polls >= 2) secondSettled.complete(Unit)
                if (polls >= 3) thirdSettled.complete(Unit)
                val tick = pollTickCount.incrementAndGet()
                if (tick >= darkTickTarget.get()) waitFourDarkTicks.complete(Unit)
                delay(5)
            },
            tamperDelayFn = { delay(60_000) },
        )

        try {
            engine.registerHost(ForegroundPollEngine.Host.ACCESSIBILITY)
            withTimeout(2_000) { firstSettled.await() }
            assertEquals(listOf(ForegroundPollEngine.Host.ACCESSIBILITY), pollHosts)
            assertEquals(300_000L, engine.serverPollMs)

            // Dark screen + 300 s server interval: advancing 120 s across 4 poll ticks must NOT poll again.
            clockMs.addAndGet(120_000L)
            darkTickTarget.set(pollTickCount.get() + 4)
            withTimeout(2_000) { waitFourDarkTicks.await() }
            assertEquals("dark screen must honor 300 s serverPollMs", 1, pollTimes.size)

            // Turning screen on caps interval at 60 s -> already 120 s elapsed, so poll fires immediately.
            interactive.set(true)
            withTimeout(2_000) { secondSettled.await() }
            assertEquals(2, pollTimes.size)

            // Entering restricted mode drops interval to 10 s -> advancing 10 s triggers third poll.
            restricted.set(true)
            clockMs.addAndGet(10_000L)
            withTimeout(2_000) { thirdSettled.await() }
            assertEquals(3, pollTimes.size)
        } finally {
            engine.unregisterHost(ForegroundPollEngine.Host.ACCESSIBILITY)
        }
    }

    /**
     * Mutant: start a second loop on host registration or cancel the shared loop when one of two
     * hosts unregisters -> concurrent fetch count > 1 or server interval lost on handoff.
     */
    @Test
    fun `overlapping mid-flight host handoff in both directions keeps one fetch and preserves server interval`() = runBlocking {
        for (direction in listOf(
            ForegroundPollEngine.Host.LOCATION to ForegroundPollEngine.Host.ACCESSIBILITY,
            ForegroundPollEngine.Host.ACCESSIBILITY to ForegroundPollEngine.Host.LOCATION,
        )) {
            val (firstHost, secondHost) = direction
            val inFlight = AtomicInteger(0)
            val maxConcurrent = AtomicInteger(0)
            val fetchCount = AtomicInteger(0)
            val fetchStarted = CompletableDeferred<Unit>()
            val releaseFetch = CompletableDeferred<Unit>()
            val firstCycleSettled = CompletableDeferred<Unit>()
            val activeFlag = AtomicBoolean(false)
            val clockMs = AtomicLong(10_000L)

            val engine = ForegroundPollEngine(
                dispatcher = Dispatchers.Default,
                clock = { clockMs.get() },
                isInteractive = { false },
                isRestricted = { false },
                isRevocationPending = { false },
                pollOnce = {
                    val nowInFlight = inFlight.incrementAndGet()
                    maxConcurrent.accumulateAndGet(nowInFlight, ::maxOf)
                    val n = fetchCount.incrementAndGet()
                    if (n == 1) {
                        fetchStarted.complete(Unit)
                        releaseFetch.await()
                    }
                    inFlight.decrementAndGet()
                    ForegroundPollEngine.PollResult.Answered(serverPollMs = 300_000L)
                },
                pollDelayFn = {
                    if (fetchCount.get() >= 1) firstCycleSettled.complete(Unit)
                    delay(10)
                },
                tamperDelayFn = { delay(60_000) },
                onActiveChanged = { activeFlag.set(it) },
            )

            try {
                engine.registerHost(firstHost)
                withTimeout(2_000) { fetchStarted.await() }

                // Hand off mid-flight: second host joins, then first host leaves while fetch is suspended.
                engine.registerHost(secondHost)
                engine.unregisterHost(firstHost)
                assertTrue("coordinator stays active across overlapping handoff $direction", activeFlag.get())
                assertTrue("engine stays active across overlapping handoff $direction", engine.isRunning)

                releaseFetch.complete(Unit)
                withTimeout(2_000) { firstCycleSettled.await() }

                assertEquals("never more than one concurrent fetch ($direction)", 1, maxConcurrent.get())
                assertEquals("handoff must not duplicate the in-flight fetch ($direction)", 1, fetchCount.get())
                assertEquals("serverPollMs must survive handoff ($direction)", 300_000L, engine.serverPollMs)
                assertEquals(secondHost, engine.activeHostOrNull())
            } finally {
                engine.unregisterHost(firstHost)
                engine.unregisterHost(secondHost)
            }
        }
    }

    /**
     * Mutant: remove `foregroundPollMutex` or `ensureActive()` in [CommandPoller] -> rapid
     * non-overlapping host swap (A stops 1 -> 0, B starts 0 -> 1 before A's late response unwinds)
     * either runs two concurrent foreground HTTP calls or dispatches A's stale command twice.
     */
    @Test
    fun `non-overlapping rapid host swap mid-flight serializes on foregroundPollMutex, keeps fresh start due, and preserves server interval`() = runBlocking {
        for (direction in listOf(
            ForegroundPollEngine.Host.LOCATION to ForegroundPollEngine.Host.ACCESSIBILITY,
            ForegroundPollEngine.Host.ACCESSIBILITY to ForegroundPollEngine.Host.LOCATION,
        )) {
            val (firstHost, secondHost) = direction
            val inFlight = AtomicInteger(0)
            val maxConcurrent = AtomicInteger(0)
            val fetchCount = AtomicInteger(0)
            val dispatchedIds = CopyOnWriteArrayList<String>()
            val firstFetchStarted = CompletableDeferred<Unit>()
            val releaseFirstFetch = CompletableDeferred<Unit>()
            val secondCycleSettled = CompletableDeferred<Unit>()

            val dispatcher = recordingDispatcher { _, commandId ->
                if (commandId != null) dispatchedIds.add(commandId)
            }

            val api = FakeCommandApi {
                val concurrent = inFlight.incrementAndGet()
                maxConcurrent.accumulateAndGet(concurrent, ::maxOf)
                val callNum = fetchCount.incrementAndGet()
                try {
                    if (callNum == 1) {
                        firstFetchStarted.complete(Unit)
                        // Simulate a late response returning even if the caller coroutine was cancelled.
                        try {
                            releaseFirstFetch.await()
                        } catch (_: CancellationException) {
                            // Uninterruptible network return: CommandPoller's ensureActive() must still block dispatch.
                        }
                        okResponse(
                            commands = listOf(DeviceCommandDto(id = "cmd-late", type = "lock")),
                            pollAfterSec = 300,
                        )
                    } else {
                        okResponse(
                            commands = listOf(DeviceCommandDto(id = "cmd-fresh", type = "lock")),
                            pollAfterSec = 300,
                        )
                    }
                } finally {
                    inFlight.decrementAndGet()
                }
            }
            val poller = newPoller(api = api, dispatcher = dispatcher)

            val engine = ForegroundPollEngine(
                dispatcher = Dispatchers.Default,
                clock = { 50_000L },
                isInteractive = { false },
                isRestricted = { false },
                isRevocationPending = { false },
                pollOnce = { host ->
                    val label = if (host == ForegroundPollEngine.Host.LOCATION) "location" else "accessibility"
                    when (val result = poller.pollOnceWithCadence(label)) {
                        CommandPoller.CadencePollResult.NotEligible -> ForegroundPollEngine.PollResult.NotPaired
                        CommandPoller.CadencePollResult.Handled -> ForegroundPollEngine.PollResult.Handled
                        is CommandPoller.CadencePollResult.Answered -> ForegroundPollEngine.PollResult.Answered(result.pollAfterMs)
                    }
                },
                pollDelayFn = {
                    if (fetchCount.get() >= 2) secondCycleSettled.complete(Unit)
                    delay(10)
                },
                tamperDelayFn = { delay(60_000) },
            )
            // Pre-seed a server interval learned before the swap to verify preservation across 1 -> 0 -> 1.
            engine.serverPollMs = 300_000L

            try {
                engine.registerHost(firstHost)
                withTimeout(2_000) { firstFetchStarted.await() }

                // Non-overlapping swap: firstHost stops (1 -> 0), secondHost starts immediately (0 -> 1).
                engine.unregisterHost(firstHost)
                engine.registerHost(secondHost)
                releaseFirstFetch.complete(Unit)

                withTimeout(2_000) { secondCycleSettled.await() }

                assertEquals("CommandPoller.foregroundPollMutex must prevent concurrent foreground fetches ($direction)", 1, maxConcurrent.get())
                assertEquals("fresh 0 -> 1 start must poll immediately ($direction)", 2, fetchCount.get())
                assertEquals("cancelled first fetch must not dispatch; second fetch dispatches once ($direction)", listOf("cmd-fresh"), dispatchedIds)
                assertEquals("serverPollMs preserved across swap ($direction)", 300_000L, engine.serverPollMs)
            } finally {
                engine.unregisterHost(firstHost)
                engine.unregisterHost(secondHost)
            }
        }
    }

    /**
     * Push wake case A (hanging foreground host fetch): a foreground poll hangs on a dead socket
     * while a push wake arrives with `unlock`. The push must fetch beside the hanging host and
     * dispatch `unlock` immediately (well within 2 s) without waiting for the hanging host fetch.
     *
     * Mutant: share `foregroundPollMutex` between `pollOnce()` and `pollOnceWithCadence()` -> push
     * blocks behind the hanging host fetch until its budget expires and `unlock` is not dispatched.
     */
    @Test
    fun `push wake during hanging foreground host fetch dispatches unlock within two seconds`() = runBlocking {
        val fetchCount = AtomicInteger(0)
        val fgStarted = CompletableDeferred<Unit>()
        val releaseFg = CompletableDeferred<Unit>()
        val dispatched = CopyOnWriteArrayList<String>()

        val dispatcher = recordingDispatcher { type, commandId ->
            dispatched.add("$type:$commandId")
        }

        val api = FakeCommandApi {
            val n = fetchCount.incrementAndGet()
            if (n == 1) {
                fgStarted.complete(Unit)
                // Simulate a dead connection hanging for much longer than the push budget.
                releaseFg.await()
                okResponse(commands = emptyList(), pollAfterSec = 600)
            } else {
                okResponse(commands = listOf(DeviceCommandDto(id = "cmd-unlock-1", type = "unlock")), pollAfterSec = 600)
            }
        }
        val poller = newPoller(api = api, dispatcher = dispatcher)

        val fgJob = async(Dispatchers.Default) { poller.pollOnceWithCadence("accessibility") }
        try {
            withTimeout(2_000) { fgStarted.await() }

            var reachedServer = false
            val fallbacks = AtomicInteger(0)
            val startNs = System.nanoTime()
            withTimeout(2_000) {
                PushWakeHandler.onPushReceived(
                    data = mapOf("w" to "1"),
                    poll = {
                        poller.pollOnce()
                        reachedServer = true
                    },
                    fallback = CommandFetchTrigger { fallbacks.incrementAndGet() },
                    budgetMs = 2_000L,
                )
            }
            val elapsedMs = (System.nanoTime() - startNs) / 1_000_000L

            assertTrue("push must reach server while host fetch is still hanging", reachedServer)
            assertEquals("no fallback needed when push completes immediately", 0, fallbacks.get())
            assertEquals("unlock must be dispatched immediately", listOf("unlock:cmd-unlock-1"), dispatched)
            assertTrue("unlock must complete well under 2 s (was ${elapsedMs}ms)", elapsedMs < 2_000L)
            assertFalse("foreground host fetch is still hanging when unlock completes", fgJob.isCompleted)
        } finally {
            releaseFg.complete(Unit)
            fgJob.await()
        }
    }

    /**
     * Push wake case B (hanging ack of an earlier command): foreground host is stuck waiting on
     * `POST /ack` for `cmd-old` when a push wake arrives and the server returns `[cmd-old, cmd-unlock]`.
     * Push must skip the in-flight `cmd-old` without waiting and dispatch `cmd-unlock` within 2 s,
     * with each command executed once.
     *
     * Mutant: serialize `pollOnce()` on `foregroundPollMutex` (blocks push until ack timeout) OR
     * omit `inFlightCommandIds` check (dispatches `cmd-old` twice).
     */
    @Test
    fun `push wake during hanging ack of earlier command dispatches unlock within two seconds without re-running in-flight command`() = runBlocking {
        val ackStarted = CountDownLatch(1)
        val releaseAck = CountDownLatch(1)
        val fetchCount = AtomicInteger(0)
        val dispatched = CopyOnWriteArrayList<String>()

        val dispatcher = Mockito.mock(
            CommandDispatcher::class.java,
            Answer { inv ->
                when {
                    inv.method.name == "executeLocalForAck" -> {
                        val type = inv.getArgument<String>(0)
                        val commandId = inv.getArgument<String?>(2)
                        dispatched.add("$type:$commandId")
                        CommandAckDto(status = "ok")
                    }
                    inv.method.name == "dispatchAndAck" -> {
                        val type = inv.getArgument<String>(0)
                        val commandId = inv.getArgument<String?>(2)
                        dispatched.add("$type:$commandId")
                        if (commandId == "cmd-old") {
                            ackStarted.countDown()
                            assertTrue("releaseAck timed out", releaseAck.await(5, TimeUnit.SECONDS))
                        }
                        CommandDispatcher.DispatchAckStatus.Acked
                    }
                    inv.method.name == "sendAck" || inv.method.name.startsWith("sendAck$") -> true
                    else -> Mockito.RETURNS_DEFAULTS.answer(inv)
                }
            },
        )

        val api = FakeCommandApi {
            if (fetchCount.incrementAndGet() == 1) {
                okResponse(commands = listOf(DeviceCommandDto(id = "cmd-old", type = "rules_updated")), pollAfterSec = 600)
            } else {
                // Server still includes unacked cmd-old alongside newly queued cmd-unlock.
                okResponse(
                    commands = listOf(
                        DeviceCommandDto(id = "cmd-old", type = "rules_updated"),
                        DeviceCommandDto(id = "cmd-unlock-2", type = "unlock"),
                    ),
                    pollAfterSec = 600,
                )
            }
        }
        val poller = newPoller(api = api, dispatcher = dispatcher)

        val fgJob = async(Dispatchers.IO) { poller.pollOnceWithCadence("accessibility") }
        try {
            assertTrue("foreground poll must enter cmd-old dispatchAndAck", ackStarted.await(2, TimeUnit.SECONDS))

            var reachedServer = false
            val fallbacks = AtomicInteger(0)
            val startNs = System.nanoTime()
            withTimeout(2_000) {
                PushWakeHandler.onPushReceived(
                    data = mapOf("w" to "1"),
                    poll = {
                        poller.pollOnce()
                        reachedServer = true
                    },
                    fallback = CommandFetchTrigger { fallbacks.incrementAndGet() },
                    budgetMs = 2_000L,
                )
            }
            val elapsedMs = (System.nanoTime() - startNs) / 1_000_000L

            assertTrue("push must complete while cmd-old ack is still hanging", reachedServer)
            assertEquals("no fallback needed", 0, fallbacks.get())
            assertTrue("unlock must complete well under 2 s (was ${elapsedMs}ms)", elapsedMs < 2_000L)
            assertEquals(
                "cmd-old must not run twice and cmd-unlock must run immediately",
                listOf("rules_updated:cmd-old", "unlock:cmd-unlock-2"),
                dispatched,
            )
            assertFalse("foreground host ack is still hanging when unlock finishes", fgJob.isCompleted)
        } finally {
            releaseAck.countDown()
            fgJob.await()
        }

        assertEquals(
            "after hanging ack completes, total dispatches remain exactly once per command",
            listOf("rules_updated:cmd-old", "unlock:cmd-unlock-2"),
            dispatched,
        )
    }

    /**
     * Push wake case C (duplicate delivery across overlapping polls):
     * 1. Simultaneous overlap: host and push both receive `cmd-dup-simultaneous` at the same time.
     * 2. Late-return overlap: push finishes `cmd-dup-late` before a slower in-flight host fetch
     *    returns the same `cmd-dup-late`.
     * In both cases the command is executed exactly once.
     *
     * Mutant: remove `inFlightCommandIds` or `completedCommandAtMs` from [CommandPoller] -> count = 2.
     */
    @Test
    fun `foreground host and push wake fetching the same command execute it once`() = runBlocking {
        val dispatched = CopyOnWriteArrayList<String>()
        val dispatcher = recordingDispatcher { type, commandId ->
            dispatched.add("$type:$commandId")
        }

        // Part 1: simultaneous overlap (both polls reach dispatch at the same instant).
        val bothArrived = CountDownLatch(2)
        val simultaneousApi = FakeCommandApi {
            bothArrived.countDown()
            assertTrue("both polls must overlap", bothArrived.await(2, TimeUnit.SECONDS))
            okResponse(commands = listOf(DeviceCommandDto(id = "cmd-dup-simultaneous", type = "lock")), pollAfterSec = 600)
        }
        val simultaneousPoller = newPoller(api = simultaneousApi, dispatcher = dispatcher)
        val hostJob1 = async(Dispatchers.IO) { simultaneousPoller.pollOnceWithCadence("accessibility") }
        val pushJob1 = async(Dispatchers.IO) { simultaneousPoller.pollOnce() }
        hostJob1.await()
        pushJob1.await()
        assertEquals(
            "simultaneous fetch of same command must dispatch once",
            listOf("lock:cmd-dup-simultaneous"),
            dispatched,
        )

        // Part 2: late-return overlap (push finishes first, then slower host returns stale response).
        val hostFetchStarted = CompletableDeferred<Unit>()
        val releaseHostFetch = CompletableDeferred<Unit>()
        val callNum = AtomicInteger(0)
        val lateReturnApi = FakeCommandApi {
            if (callNum.incrementAndGet() == 1) {
                hostFetchStarted.complete(Unit)
                releaseHostFetch.await()
                okResponse(commands = listOf(DeviceCommandDto(id = "cmd-dup-late", type = "lock")), pollAfterSec = 600)
            } else {
                okResponse(commands = listOf(DeviceCommandDto(id = "cmd-dup-late", type = "lock")), pollAfterSec = 600)
            }
        }
        val latePoller = newPoller(api = lateReturnApi, dispatcher = dispatcher)
        val hostJob2 = async(Dispatchers.Default) { latePoller.pollOnceWithCadence("accessibility") }
        try {
            withTimeout(2_000) { hostFetchStarted.await() }
            // Push fetches and completes cmd-dup-late while host response is still in flight.
            latePoller.pollOnce()
            releaseHostFetch.complete(Unit)
            hostJob2.await()
        } finally {
            releaseHostFetch.complete(Unit)
        }
        assertEquals(
            "late host response carrying already-completed command must not dispatch a second time",
            listOf("lock:cmd-dup-simultaneous", "lock:cmd-dup-late"),
            dispatched,
        )
    }

    /**
     * Push wake case D: if the push's own HTTP fetch exceeds `budgetMs`, `reachedServer` must stay
     * `false`, the fallback trigger is requested once, and a subsequent `poller.pollOnce()` runs
     * cleanly once network contact recovers.
     */
    @Test
    fun `push wake exceeding budget on slow own fetch leaves reachedServer false, requests fallback, and allows subsequent pollOnce`() = runBlocking {
        val fetchCount = AtomicInteger(0)
        val releaseSlowPush = CompletableDeferred<Unit>()
        val dispatched = CopyOnWriteArrayList<String>()

        val dispatcher = recordingDispatcher { _, commandId ->
            if (commandId != null) dispatched.add(commandId)
        }

        val api = FakeCommandApi {
            if (fetchCount.incrementAndGet() == 1) {
                releaseSlowPush.await()
                okResponse(commands = emptyList(), pollAfterSec = 600)
            } else {
                okResponse(commands = listOf(DeviceCommandDto(id = "cmd-after-timeout", type = "lock")), pollAfterSec = 600)
            }
        }
        val poller = newPoller(api = api, dispatcher = dispatcher)

        var reachedServer = false
        val fallbacks = AtomicInteger(0)
        try {
            PushWakeHandler.onPushReceived(
                data = mapOf("w" to "1"),
                poll = {
                    poller.pollOnce()
                    reachedServer = true
                },
                fallback = CommandFetchTrigger { fallbacks.incrementAndGet() },
                budgetMs = 60L,
            )

            assertFalse("timed-out push must NOT mark reachedServer true", reachedServer)
            assertEquals("timed-out push must request the one-shot fallback trigger once", 1, fallbacks.get())

            poller.pollOnce()
            assertEquals("subsequent pollOnce completed the fresh read", listOf("cmd-after-timeout"), dispatched)
        } finally {
            releaseSlowPush.complete(Unit)
        }
    }

    /**
     * Full staging enables `STAGING_UPDATE_ROUTING`; holding a mutex across the HTTP
     * fetch in `fetchCommands` serialized push wakes behind a hanging host fetch on the exact build
     * run on the staging phone. With sequence-ordered channel writes outside HTTP:
     * 1. Push Unlock reaches the second fetch and dispatches in < 2 s while host fetch #1 hangs.
     * 2. Newer fetch #2 recording `test` is NOT overwritten when late older fetch #1 finishes with
     *    no channel header (`stable`).
     * 3. A subsequent newer fetch #3 with no header updates back to `stable`.
     *
     * Mutant: wrap `pollWithUpdateChannel` in `updateChannelPoll.withLock` across HTTP OR drop the
     * sequence guard -> push hangs past 2 s or late fetch #1 overwrites `test` with `false`.
     */
    @Test
    fun `staging update routing does not block push Unlock and late older response cannot overwrite newer channel`() = runBlocking {
        val fetchCount = AtomicInteger(0)
        val fgStarted = CompletableDeferred<Unit>()
        val releaseFg = CompletableDeferred<Unit>()
        val dispatched = CopyOnWriteArrayList<String>()
        val recordedChannels = CopyOnWriteArrayList<Boolean>()

        val settings = configurableSettings(
            deviceId = { "dev-staging" },
            onRecordUpdateChannel = { _, useTest ->
                recordedChannels.add(useTest)
                false
            },
        )
        val dispatcher = recordingDispatcher { type, commandId ->
            dispatched.add("$type:$commandId")
        }
        val api = FakeCommandApi {
            when (fetchCount.incrementAndGet()) {
                1 -> {
                    fgStarted.complete(Unit)
                    releaseFg.await()
                    // Late older response carries no test header (stable = false).
                    okResponse(commands = emptyList(), pollAfterSec = 300, updateChannel = null)
                }
                2 -> okResponse(
                    commands = listOf(DeviceCommandDto(id = "cmd-staging-unlock", type = "unlock")),
                    pollAfterSec = 300,
                    updateChannel = "test",
                )
                else -> okResponse(commands = emptyList(), pollAfterSec = 300, updateChannel = null)
            }
        }
        val poller = newPoller(api = api, dispatcher = dispatcher, settings = settings)
        poller.stagingUpdateRoutingEnabled = { true }

        val fgJob = async(Dispatchers.Default) { poller.pollOnceWithCadence("accessibility") }
        try {
            withTimeout(2_000) { fgStarted.await() }

            var reachedServer = false
            val startNs = System.nanoTime()
            withTimeout(2_000) {
                PushWakeHandler.onPushReceived(
                    data = mapOf("w" to "1"),
                    poll = {
                        poller.pollOnce()
                        reachedServer = true
                    },
                    fallback = CommandFetchTrigger { },
                    budgetMs = 2_000L,
                )
            }
            val elapsedMs = (System.nanoTime() - startNs) / 1_000_000L

            assertTrue("push must reach server while staging host fetch is hanging", reachedServer)
            assertTrue("staging push Unlock must complete well under 2 s (was ${elapsedMs}ms)", elapsedMs < 2_000L)
            assertEquals(listOf("unlock:cmd-staging-unlock"), dispatched)
            assertEquals("newer fetch #2 recorded test channel", listOf(true), recordedChannels)

            // Release late older fetch #1: its stale stable response must NOT overwrite fetch #2's test channel.
            releaseFg.complete(Unit)
            fgJob.await()
            assertEquals("late older response must not overwrite newer channel", listOf(true), recordedChannels)

            // A newer fetch #3 without test header legitimately updates back to stable (false).
            poller.pollOnce()
            assertEquals("newer fetch #3 updates channel normally", listOf(true, false), recordedChannels)
        } finally {
            releaseFg.complete(Unit)
            if (!fgJob.isCompleted) fgJob.await()
        }
    }

    /**
     * Real CommandDispatcher + real CommandAckSender: push wake applies the command
     * effect once, then its wake budget expires and cancels while `POST /ack` is blocked. The
     * fallback poll receives the same command ID and must retry ONLY the acknowledgement — never
     * applying the effect a second time.
     *
     * Mutant: clear claim on `CancellationException` before `ackPendingById` is recorded ->
     * `effectCount` becomes 2 on fallback.
     */
    @Test
    fun `cancelled acknowledgement after effect application retries ack on fallback without applying effect twice`() = runBlocking {
        val effectCount = AtomicInteger(0)
        val ackAttempts = AtomicInteger(0)
        val ackSuccesses = AtomicInteger(0)
        val ackStarted = CompletableDeferred<Unit>()
        val holdFirstAck = CompletableDeferred<Unit>()

        val settings = configurableSettings(deviceId = { "dev-1" })
        val consent = newConsentState(settings)
        val rules = Mockito.mock(
            RuleRepository::class.java,
            Answer { inv ->
                if (inv.method.name == "refreshAsync") {
                    effectCount.incrementAndGet()
                    null
                } else {
                    Mockito.RETURNS_DEFAULTS.answer(inv)
                }
            },
        )
        val api = FakeCommandApi(
            onAckCommand = { _, _, _ ->
                if (ackAttempts.incrementAndGet() == 1) {
                    ackStarted.complete(Unit)
                    holdFirstAck.await()
                } else {
                    ackSuccesses.incrementAndGet()
                }
            },
            onGetCommands = {
                okResponse(
                    commands = listOf(DeviceCommandDto(id = "cmd-cancel-ack", type = "consent_granted")),
                    pollAfterSec = 300,
                )
            },
        )
        val realDispatcher = newRealDispatcher(api = api, settings = settings, consent = consent, rules = rules)
        val poller = newPoller(api = api, dispatcher = realDispatcher, consent = consent, rules = rules, settings = settings)

        var reachedServer = false
        val fallbacks = AtomicInteger(0)
        try {
            PushWakeHandler.onPushReceived(
                data = mapOf("w" to "1"),
                poll = {
                    poller.pollOnce()
                    reachedServer = true
                },
                fallback = CommandFetchTrigger { fallbacks.incrementAndGet() },
                budgetMs = 120L,
            )

            assertTrue("first ack attempt must have started before push timeout", ackStarted.isCompleted)
            assertFalse("cancelled push must not set reachedServer", reachedServer)
            assertEquals("fallback requested once", 1, fallbacks.get())
            assertEquals("effect ran exactly once before cancellation", 1, effectCount.get())
            assertEquals("first ack did not complete", 0, ackSuccesses.get())

            // Fallback poll redelivers cmd-cancel-ack: must resend ack only, keeping effectCount == 1.
            poller.pollOnce()
            assertEquals("fallback must NOT apply the command effect a second time", 1, effectCount.get())
            assertEquals("fallback must succeed sending the pending acknowledgement", 1, ackSuccesses.get())
            assertEquals("one cancelled ack attempt plus one successful resend", 2, ackAttempts.get())
        } finally {
            holdFirstAck.complete(Unit)
        }
    }

    /**
     * Real CommandDispatcher + real CommandAckSender: two transient ack
     * failures take > 60 s (clock advances to 65 s) and return normally after exhausted retries;
     * when the server redelivers at 120 s, the poller must retry the pending ack without re-running
     * the effect, and the 90 s answered window must count from claim time (not end time).
     *
     * Mutant: mark ID answered on normal `dispatchAndAck` return when `sendOnce` failed, OR stamp
     * 90 s TTL from completion time instead of claim time -> redelivery at 120 s is dropped or
     * re-applies the effect.
     */
    @Test
    fun `two transient ack failures followed by 120s redelivery retries ack once without re-applying effect and preserves deferred redelivery`() = runBlocking {
        val clockMs = AtomicLong(0L)
        val effectCount = AtomicInteger(0)
        val ackAttempts = AtomicInteger(0)
        val ackSuccesses = AtomicInteger(0)

        val settings = configurableSettings(deviceId = { "dev-1" })
        val consent = newConsentState(settings)
        val rules = Mockito.mock(
            RuleRepository::class.java,
            Answer { inv ->
                if (inv.method.name == "refreshAsync") {
                    effectCount.incrementAndGet()
                    null
                } else {
                    Mockito.RETURNS_DEFAULTS.answer(inv)
                }
            },
        )
        val api = FakeCommandApi(
            onAckCommand = { _, _, _ ->
                when (ackAttempts.incrementAndGet()) {
                    1 -> {
                        clockMs.addAndGet(30_000L)
                        throw IOException("first transient ack timeout")
                    }
                    2 -> {
                        clockMs.addAndGet(35_000L)
                        throw IOException("second transient ack timeout")
                    }
                    else -> {
                        ackSuccesses.incrementAndGet()
                    }
                }
            },
            onGetCommands = {
                okResponse(
                    commands = listOf(DeviceCommandDto(id = "cmd-slow-fail", type = "consent_granted")),
                    pollAfterSec = 300,
                )
            },
        )
        val realDispatcher = newRealDispatcher(api = api, settings = settings, consent = consent, rules = rules)
        val poller = newPoller(api = api, dispatcher = realDispatcher, consent = consent, rules = rules, settings = settings)
        poller.monotonicClockMs = { clockMs.get() }

        // t = 0 s -> two slow transient ack failures finish at t = 65 s.
        poller.pollOnce()
        assertEquals("effect ran once", 1, effectCount.get())
        assertEquals("both bounded retries attempted", 2, ackAttempts.get())
        assertEquals("neither initial attempt succeeded", 0, ackSuccesses.get())
        assertEquals("clock reached 65 s after slow failed acks", 65_000L, clockMs.get())

        // t = 120 s -> server redelivers unanswered command; must resend ack only and succeed.
        clockMs.set(120_000L)
        poller.pollOnce()
        assertEquals("redelivery must NOT re-apply the effect", 1, effectCount.get())
        assertEquals("redelivery must send and complete the pending ack", 1, ackSuccesses.get())
        assertEquals("two failed attempts plus one successful redelivery ack", 3, ackAttempts.get())

        // Claim-time 90 s window check: a command claimed at t = 0 whose ack takes 65 s
        // to succeed expires at t = 90 s (not t = 155 s = end + 90 s).
        val claimClock = AtomicLong(0L)
        val slowSuccessDispatches = AtomicInteger(0)
        val slowSuccessApi = FakeCommandApi(
            onAckCommand = { _, _, _ -> claimClock.set(65_000L) },
            onGetCommands = {
                okResponse(commands = listOf(DeviceCommandDto(id = "cmd-slow-ok", type = "consent_granted")), pollAfterSec = 300)
            },
        )
        val slowSuccessRules = Mockito.mock(
            RuleRepository::class.java,
            Answer { inv ->
                if (inv.method.name == "refreshAsync") {
                    slowSuccessDispatches.incrementAndGet()
                    null
                } else {
                    Mockito.RETURNS_DEFAULTS.answer(inv)
                }
            },
        )
        val slowSuccessDispatcher = newRealDispatcher(api = slowSuccessApi, settings = settings, consent = newConsentState(settings), rules = slowSuccessRules)
        val slowSuccessPoller = newPoller(api = slowSuccessApi, dispatcher = slowSuccessDispatcher, rules = slowSuccessRules, settings = settings)
        slowSuccessPoller.monotonicClockMs = { claimClock.get() }

        slowSuccessPoller.pollOnce()
        assertEquals("slow succeeding command ran once and ended at 65 s", 1, slowSuccessDispatches.get())
        assertEquals(65_000L, claimClock.get())
        claimClock.set(80_000L)
        slowSuccessPoller.pollOnce()
        assertEquals("still suppressed at 80 s (< 90 s from claim)", 1, slowSuccessDispatches.get())
        claimClock.set(95_000L)
        slowSuccessPoller.pollOnce()
        assertEquals("expired at 95 s (>= 90 s from claim, even though only 30 s after ack end)", 2, slowSuccessDispatches.get())

        // Separate Deferred outcome check: suppressed during <90 s overlap, allowed at 120 s re-offer.
        val deferredClock = AtomicLong(0L)
        val deferredRuns = AtomicInteger(0)
        val deferredDispatcher = Mockito.mock(
            CommandDispatcher::class.java,
            Answer { inv ->
                if (inv.method.name == "dispatchAndAck") {
                    deferredRuns.incrementAndGet()
                    @Suppress("UNCHECKED_CAST")
                    (inv.getArgument<Any?>(6) as? ((CommandAckDto?) -> Unit))?.invoke(null)
                    CommandDispatcher.DispatchAckStatus.DeferredOrUnacked
                } else {
                    Mockito.RETURNS_DEFAULTS.answer(inv)
                }
            },
        )
        val deferredApi = FakeCommandApi {
            okResponse(commands = listOf(DeviceCommandDto(id = "cmd-locate-deferred", type = "locate_now")), pollAfterSec = 300)
        }
        val deferredPoller = newPoller(api = deferredApi, dispatcher = deferredDispatcher, settings = settings)
        deferredPoller.monotonicClockMs = { deferredClock.get() }

        deferredPoller.pollOnce()
        assertEquals("initial deferred command runs once", 1, deferredRuns.get())
        deferredClock.set(30_000L)
        deferredPoller.pollOnce()
        assertEquals("overlap within 90 s of claim is suppressed", 1, deferredRuns.get())
        deferredClock.set(120_000L)
        deferredPoller.pollOnce()
        assertEquals("120 s server redelivery of deferred command runs again", 2, deferredRuns.get())
    }

    /**
     * Server-timestamp ordering for `lock` and `unlock` only:
     * 1. Late Lock older than an applied Unlock is refused (`superseded_by_newer_command`), leaving
     *    the phone open.
     * 2. Late Unlock older than a newer applied Lock is refused (`superseded_by_newer_command`),
     *    leaving the phone locked.
     * 3. Lock then Unlock in one answer (plus equal/unreadable timestamps) run in order.
     * 4. Ring, locate_now, and rules_updated stay outside Lock/Unlock timestamp ordering.
     * 5. After a new pairing, an earlier timestamp counts again.
     *
     * Mutant: remove server-timestamp ordering in `CommandPoller.claimCommand` -> rows 1 and 2
     * apply the stale command instead of sending a refused ack.
     */
    @Test
    fun `older lock or unlock is refused with reason while ordered pairs, non-lock commands, and new pairings run`() = runBlocking {
        val currentDeviceId = AtomicReference<String?>("dev-pair-1")
        val signingAllowed = AtomicBoolean(true)
        val dispatched = CopyOnWriteArrayList<String>()
        val refusedAcks = CopyOnWriteArrayList<Pair<String, CommandAckDto>>()
        val nextBatch = AtomicReference<List<DeviceCommandDto>>(emptyList())

        val settings = configurableSettings(
            deviceId = { currentDeviceId.get() },
            signAndUploadAllowed = { signingAllowed.get() },
        )
        val dispatcher = recordingDispatcher(
            onSendAck = { id, ack ->
                if (ack.status == "failed") refusedAcks.add(id to ack)
                true
            },
            onDispatch = { type, id ->
                dispatched.add("$type:$id")
            },
        )
        val api = FakeCommandApi { okResponse(commands = nextBatch.get(), pollAfterSec = 300) }
        val poller = newPoller(api = api, dispatcher = dispatcher, settings = settings)

        // Row 1: Unlock at 10:00:05Z runs; late Lock at 10:00:00Z is NOT applied and is refused.
        nextBatch.set(listOf(DeviceCommandDto(id = "u-1", type = "unlock", ts = "2027-01-01T10:00:05Z")))
        poller.pollOnce()
        nextBatch.set(listOf(DeviceCommandDto(id = "l-old", type = "lock", ts = "2027-01-01T10:00:00Z")))
        poller.pollOnce()
        assertEquals("late Lock must not apply after newer Unlock", listOf("unlock:u-1"), dispatched)
        assertEquals(1, refusedAcks.size)
        assertEquals("l-old", refusedAcks[0].first)
        assertEquals("failed", refusedAcks[0].second.status)
        assertEquals(
            mapOf("reason" to CommandAckPolicy.REASON_SUPERSEDED_BY_NEWER_COMMAND),
            refusedAcks[0].second.detail,
        )

        // Row 2: Newer Lock at 10:00:10Z runs; late Unlock at 10:00:08Z is NOT applied and is refused.
        nextBatch.set(listOf(DeviceCommandDto(id = "l-2", type = "lock", ts = "2027-01-01T10:00:10Z")))
        poller.pollOnce()
        nextBatch.set(listOf(DeviceCommandDto(id = "u-old", type = "unlock", ts = "2027-01-01T10:00:08Z")))
        poller.pollOnce()
        assertEquals("late Unlock must not apply after newer Lock", listOf("unlock:u-1", "lock:l-2"), dispatched)
        assertEquals(2, refusedAcks.size)
        assertEquals("u-old", refusedAcks[1].first)
        assertEquals("failed", refusedAcks[1].second.status)
        assertEquals(
            mapOf("reason" to CommandAckPolicy.REASON_SUPERSEDED_BY_NEWER_COMMAND),
            refusedAcks[1].second.detail,
        )

        // Row 3: Lock then Unlock in one answer (plus equal & unreadable timestamps) run in order.
        nextBatch.set(
            listOf(
                DeviceCommandDto(id = "l-3", type = "lock", ts = "2027-01-01T10:00:20Z"),
                DeviceCommandDto(id = "u-3", type = "unlock", ts = "2027-01-01T10:00:25Z"),
                DeviceCommandDto(id = "l-eq", type = "lock", ts = "2027-01-01T10:00:25Z"),
                DeviceCommandDto(id = "u-bad-ts", type = "unlock", ts = "unreadable"),
            ),
        )
        poller.pollOnce()
        assertEquals(
            listOf("unlock:u-1", "lock:l-2", "lock:l-3", "unlock:u-3", "lock:l-eq", "unlock:u-bad-ts"),
            dispatched,
        )

        // Ring, locate_now, and rules_updated stay outside Lock/Unlock timestamp ordering.
        nextBatch.set(
            listOf(
                DeviceCommandDto(id = "r-1", type = "ring", ts = "2027-01-01T09:00:00Z"),
                DeviceCommandDto(id = "loc-1", type = "locate_now", ts = "2027-01-01T09:00:00Z"),
                DeviceCommandDto(id = "rules-1", type = "rules_updated", ts = "2027-01-01T09:00:00Z"),
            ),
        )
        poller.pollOnce()
        assertEquals(
            listOf(
                "unlock:u-1", "lock:l-2", "lock:l-3", "unlock:u-3", "lock:l-eq", "unlock:u-bad-ts",
                "ring:r-1", "locate_now:loc-1", "rules_updated:rules-1",
            ),
            dispatched,
        )

        // Row 4: New pairing forgets the prior Lock/Unlock timestamp so an earlier time runs again.
        signingAllowed.set(false)
        poller.pollOnce()
        currentDeviceId.set("dev-pair-2")
        signingAllowed.set(true)
        nextBatch.set(listOf(DeviceCommandDto(id = "l-new-pair", type = "lock", ts = "2027-01-01T08:00:00Z")))
        poller.pollOnce()
        assertEquals("lock:l-new-pair", dispatched.last())
        assertEquals("no extra refusal after new pairing", 2, refusedAcks.size)
    }

    /**
     * Independent internet-pair and resume command ordering:
     * 1. `pause_internet`/`resume_internet` order independently of `lock`/`unlock`/`resume`:
     *    - Older `pause_internet` after newer `resume_internet` is refused (`superseded_by_newer_command`).
     *    - Older `resume_internet` after newer `pause_internet` is refused (`superseded_by_newer_command`).
     *    - Older `resume` after newer `lock` is refused (`superseded_by_newer_command`).
     *    - Newer internet command does NOT refuse an older `lock`, and newer `lock` does NOT refuse
     *      an older internet command.
     * 2. Separate effect locks (`internetEffectLock` vs `lockEffectLock`): a `pause_internet` waiting
     *    inside its local effect (simulating `awaitFilterRunning`) does NOT hold up a concurrent
     *    `lock`, while concurrent `pause_internet`/`resume_internet` serialize on `internetEffectLock`
     *    so final internet state follows the newer command in both directions.
     *
     * Mutant: share `lockEffectLock` or a single timestamp tracker across both pairs, or omit
     * `resume`/`pause_internet`/`resume_internet` from `orderChannelFor` -> Lock blocks behind
     * `pause_internet`, cross-pair refusal occurs, or stale internet/resume applies backwards.
     */
    @Test
    fun `internet pair and resume order independently with separate effect lock so pause_internet never blocks lock`() = runBlocking {
        val currentDeviceId = AtomicReference<String?>("dev-inet-1")
        val currentGen = AtomicReference<String?>("gen-inet-1")
        val dispatched = CopyOnWriteArrayList<String>()
        val refusedAcks = CopyOnWriteArrayList<Pair<String, CommandAckDto>>()
        val nextBatch = AtomicReference<List<DeviceCommandDto>>(emptyList())

        val settings = configurableSettings(
            deviceId = { currentDeviceId.get() },
            pairingGeneration = { currentGen.get() },
        )
        val dispatcher = recordingDispatcher(
            onSendAck = { id, ack ->
                if (ack.status == "failed") refusedAcks.add(id to ack)
                true
            },
            onDispatch = { type, id ->
                dispatched.add("$type:$id")
            },
        )
        val api = FakeCommandApi { okResponse(commands = nextBatch.get(), pollAfterSec = 300) }
        val poller = newPoller(api = api, dispatcher = dispatcher, settings = settings)

        // Row 1: Older pause_internet after newer resume_internet -> refused.
        nextBatch.set(listOf(DeviceCommandDto(id = "ri-1", type = "resume_internet", ts = "2027-01-01T10:00:05Z")))
        poller.pollOnce()
        nextBatch.set(listOf(DeviceCommandDto(id = "pi-old", type = "pause_internet", ts = "2027-01-01T10:00:00Z")))
        poller.pollOnce()
        assertEquals(listOf("resume_internet:ri-1"), dispatched)
        assertEquals(listOf("pi-old"), refusedAcks.map { it.first })
        assertEquals(
            mapOf("reason" to CommandAckPolicy.REASON_SUPERSEDED_BY_NEWER_COMMAND),
            refusedAcks.last().second.detail,
        )

        // Row 2: Older resume_internet after newer pause_internet -> refused.
        nextBatch.set(listOf(DeviceCommandDto(id = "pi-2", type = "pause_internet", ts = "2027-01-01T10:00:10Z")))
        poller.pollOnce()
        nextBatch.set(listOf(DeviceCommandDto(id = "ri-old", type = "resume_internet", ts = "2027-01-01T10:00:08Z")))
        poller.pollOnce()
        assertEquals(listOf("resume_internet:ri-1", "pause_internet:pi-2"), dispatched)
        assertEquals(listOf("pi-old", "ri-old"), refusedAcks.map { it.first })

        // Row 3: Newer internet command (10:00:10Z) leaves an older Lock (10:00:02Z) alone;
        // then older resume (10:00:01Z) after that Lock (10:00:02Z) is refused.
        nextBatch.set(listOf(DeviceCommandDto(id = "lock-older-than-inet", type = "lock", ts = "2027-01-01T10:00:02Z")))
        poller.pollOnce()
        nextBatch.set(listOf(DeviceCommandDto(id = "resume-older-than-lock", type = "resume", ts = "2027-01-01T10:00:01Z")))
        poller.pollOnce()
        assertEquals(
            listOf("resume_internet:ri-1", "pause_internet:pi-2", "lock:lock-older-than-inet"),
            dispatched,
        )
        assertEquals(listOf("pi-old", "ri-old", "resume-older-than-lock"), refusedAcks.map { it.first })

        // Row 4: Newer Lock (10:05:00Z) leaves an older internet command (10:01:00Z, still newer than 10:00:10Z) alone.
        nextBatch.set(listOf(DeviceCommandDto(id = "lock-newer", type = "lock", ts = "2027-01-01T10:05:00Z")))
        poller.pollOnce()
        nextBatch.set(listOf(DeviceCommandDto(id = "ri-after-newer-lock", type = "resume_internet", ts = "2027-01-01T10:01:00Z")))
        poller.pollOnce()
        assertEquals(
            listOf(
                "resume_internet:ri-1", "pause_internet:pi-2",
                "lock:lock-older-than-inet", "lock:lock-newer", "resume_internet:ri-after-newer-lock",
            ),
            dispatched,
        )

        // Row 5a: pause_internet waiting inside its filter wait does NOT hold up a concurrent Lock.
        val pauseEntered = CountDownLatch(1)
        val releasePause = CountDownLatch(1)
        val concurrentDispatched = CopyOnWriteArrayList<String>()
        val concurrentDispatcher = Mockito.mock(
            CommandDispatcher::class.java,
            Answer { inv ->
                when {
                    inv.method.name == "executeLocalForAck" -> {
                        val type = inv.getArgument<String>(0)
                        val id = inv.getArgument<String?>(2)
                        if (id == "pi-waiting-filter") {
                            pauseEntered.countDown()
                            assertTrue("releasePause timed out", releasePause.await(5, TimeUnit.SECONDS))
                        }
                        concurrentDispatched.add("$type:$id")
                        CommandAckDto(status = "ok")
                    }
                    inv.method.name == "sendAck" || inv.method.name.startsWith("sendAck$") -> true
                    else -> Mockito.RETURNS_DEFAULTS.answer(inv)
                }
            },
        )
        val concurrentCall = AtomicInteger(0)
        val concurrentApi = FakeCommandApi {
            if (concurrentCall.incrementAndGet() == 1) {
                okResponse(
                    commands = listOf(DeviceCommandDto(id = "pi-waiting-filter", type = "pause_internet", ts = "2027-01-01T11:00:00Z")),
                    pollAfterSec = 300,
                )
            } else {
                okResponse(
                    commands = listOf(DeviceCommandDto(id = "lock-must-not-wait", type = "lock", ts = "2027-01-01T11:00:01Z")),
                    pollAfterSec = 300,
                )
            }
        }
        val concurrentPoller = newPoller(api = concurrentApi, dispatcher = concurrentDispatcher)
        val pauseJob = async(Dispatchers.IO) { concurrentPoller.pollOnceWithCadence("accessibility") }
        try {
            assertTrue("pause_internet must enter its local effect", pauseEntered.await(2, TimeUnit.SECONDS))
            val startNs = System.nanoTime()
            withTimeout(1_000) { concurrentPoller.pollOnce() }
            val lockElapsedMs = (System.nanoTime() - startNs) / 1_000_000L
            assertTrue("Lock must complete immediately while pause_internet waits for filter (was ${lockElapsedMs}ms)", lockElapsedMs < 500L)
            assertEquals("Lock executed before pause_internet finished filter wait", listOf("lock:lock-must-not-wait"), concurrentDispatched)
            assertFalse("pause_internet is still waiting inside internetEffectLock", pauseJob.isCompleted)
        } finally {
            releasePause.countDown()
            pauseJob.await()
        }

        // Row 5b: Concurrent older pause_internet vs newer resume_internet serialize on internetEffectLock
        // so final internet state always follows the newer command.
        val inetFinalState = AtomicReference("initial")
        val inetOrder = CopyOnWriteArrayList<String>()
        val olderInetEntered = CountDownLatch(1)
        val releaseOlderInet = CountDownLatch(1)
        val newerInetStarted = CountDownLatch(1)
        val inetDispatcher = Mockito.mock(
            CommandDispatcher::class.java,
            Answer { inv ->
                when {
                    inv.method.name == "executeLocalForAck" -> {
                        val type = inv.getArgument<String>(0)
                        val id = inv.getArgument<String?>(2)
                        if (id == "pi-older-s2") {
                            olderInetEntered.countDown()
                            assertTrue("releaseOlderInet timed out", releaseOlderInet.await(5, TimeUnit.SECONDS))
                        }
                        inetOrder.add(type)
                        inetFinalState.set(type)
                        CommandAckDto(status = "ok")
                    }
                    inv.method.name == "sendAck" || inv.method.name.startsWith("sendAck$") -> true
                    else -> Mockito.RETURNS_DEFAULTS.answer(inv)
                }
            },
        )
        val inetCall = AtomicInteger(0)
        val inetApi = FakeCommandApi {
            if (inetCall.incrementAndGet() == 1) {
                okResponse(
                    commands = listOf(DeviceCommandDto(id = "pi-older-s2", type = "pause_internet", ts = "2027-01-01T12:00:00Z")),
                    pollAfterSec = 300,
                )
            } else {
                newerInetStarted.countDown()
                okResponse(
                    commands = listOf(DeviceCommandDto(id = "ri-newer-s2", type = "resume_internet", ts = "2027-01-01T12:00:05Z")),
                    pollAfterSec = 300,
                )
            }
        }
        val inetPoller = newPoller(api = inetApi, dispatcher = inetDispatcher)
        val olderInetJob = async(Dispatchers.IO) { inetPoller.pollOnceWithCadence("accessibility") }
        var newerInetJob: kotlinx.coroutines.Deferred<Unit>? = null
        try {
            assertTrue(olderInetEntered.await(2, TimeUnit.SECONDS))
            newerInetJob = async(Dispatchers.IO) { inetPoller.pollOnce() }
            assertTrue(newerInetStarted.await(2, TimeUnit.SECONDS))
            delay(40)
            assertEquals("newer resume_internet waits on internetEffectLock while older pause_internet runs", "initial", inetFinalState.get())
            releaseOlderInet.countDown()
            olderInetJob.await()
            newerInetJob.await()
            assertEquals(listOf("pause_internet", "resume_internet"), inetOrder)
            assertEquals("resume_internet", inetFinalState.get())
        } finally {
            releaseOlderInet.countDown()
            if (!olderInetJob.isCompleted) olderInetJob.await()
            newerInetJob?.let { if (!it.isCompleted) it.await() }
        }
    }

    /**
     * `lock`/`unlock` must be serialized from the final freshness check
     * through synchronous local execution and pending-ack recording (and released before network
     * acknowledgement), so two concurrent polls with different IDs can never execute their effects
     * in reverse order of their server timestamps. Tests both directions (`older Lock vs newer
     * Unlock` -> open; `older Unlock vs newer Lock` -> locked) across both critical schedules:
     * 1. Older command parked right before entering `lockEffectLock` while newer runs -> older is
     *    refused (`superseded_by_newer_command`) and never overwrites newer state.
     * 2. Older command enters `lockEffectLock` first and pauses inside its synchronous effect while
     *    newer waits on `lockEffectLock` -> newer runs strictly AFTER older finishes, so final state
     *    always reflects the newer command.
     *
     * Mutant: drop `lockEffectLock` around `claimCommand` + `executeLocalForAck` -> schedule 2 lets
     * newer run before older finishes and older overwrites final state backwards.
     */
    @Test
    fun `concurrent lock and unlock serialize from freshness check through local effect in both directions`() = runBlocking {
        data class PairCase(
            val olderType: String,
            val newerType: String,
            val expectedFinalState: String,
        )
        val cases = listOf(
            PairCase(olderType = "lock", newerType = "unlock", expectedFinalState = "unlock"),
            PairCase(olderType = "unlock", newerType = "lock", expectedFinalState = "lock"),
        )

        for (case in cases) {
            // Schedule 1: older parked right before lockEffectLock while newer completes -> older refused.
            run {
                val finalState = AtomicReference("initial")
                val barrierReached = CountDownLatch(1)
                val releaseBarrier = CountDownLatch(1)
                val refused = CopyOnWriteArrayList<String>()

                val dispatcher = Mockito.mock(
                    CommandDispatcher::class.java,
                    Answer { inv ->
                        when {
                            inv.method.name == "dispatchAndAck" -> {
                                if (inv.getArgument<String?>(2) == "barrier-${case.olderType}") {
                                    barrierReached.countDown()
                                    assertTrue("releaseBarrier timed out", releaseBarrier.await(5, TimeUnit.SECONDS))
                                }
                                CommandDispatcher.DispatchAckStatus.Acked
                            }
                            inv.method.name == "executeLocalForAck" -> {
                                finalState.set(inv.getArgument<String>(0))
                                CommandAckDto(status = "ok")
                            }
                            inv.method.name == "sendAck" || inv.method.name.startsWith("sendAck$") -> {
                                val ack = inv.getArgument<CommandAckDto>(1)
                                if (ack.status == "failed") refused.add(inv.getArgument<String>(0))
                                true
                            }
                            else -> Mockito.RETURNS_DEFAULTS.answer(inv)
                        }
                    },
                )
                val callNum = AtomicInteger(0)
                val api = FakeCommandApi {
                    if (callNum.incrementAndGet() == 1) {
                        okResponse(
                            commands = listOf(
                                DeviceCommandDto(id = "barrier-${case.olderType}", type = "rules_updated"),
                                DeviceCommandDto(id = "older-${case.olderType}", type = case.olderType, ts = "2027-01-01T10:00:00Z"),
                            ),
                            pollAfterSec = 300,
                        )
                    } else {
                        okResponse(
                            commands = listOf(
                                DeviceCommandDto(id = "newer-${case.newerType}", type = case.newerType, ts = "2027-01-01T10:00:05Z"),
                            ),
                            pollAfterSec = 300,
                        )
                    }
                }
                val poller = newPoller(api = api, dispatcher = dispatcher)
                val olderJob = async(Dispatchers.IO) { poller.pollOnceWithCadence("accessibility") }
                try {
                    assertTrue(barrierReached.await(2, TimeUnit.SECONDS))
                    poller.pollOnce()
                    assertEquals(case.expectedFinalState, finalState.get())
                    releaseBarrier.countDown()
                    olderJob.await()
                    assertEquals("schedule 1 final state must follow newer (${case.newerType})", case.expectedFinalState, finalState.get())
                    assertEquals(listOf("older-${case.olderType}"), refused)
                } finally {
                    releaseBarrier.countDown()
                    if (!olderJob.isCompleted) olderJob.await()
                }
            }

            // Schedule 2: older enters synchronous effect first and holds lockEffectLock while newer waits ->
            // newer cannot overtake and finish before older writes its state.
            run {
                val finalState = AtomicReference("initial")
                val executionOrder = CopyOnWriteArrayList<String>()
                val olderInEffect = CountDownLatch(1)
                val releaseOlderEffect = CountDownLatch(1)
                val newerPollStarted = CountDownLatch(1)

                val dispatcher = Mockito.mock(
                    CommandDispatcher::class.java,
                    Answer { inv ->
                        when {
                            inv.method.name == "executeLocalForAck" -> {
                                val type = inv.getArgument<String>(0)
                                val id = inv.getArgument<String?>(2)
                                if (id == "older-s2-${case.olderType}") {
                                    olderInEffect.countDown()
                                    assertTrue("releaseOlderEffect timed out", releaseOlderEffect.await(5, TimeUnit.SECONDS))
                                }
                                executionOrder.add(type)
                                finalState.set(type)
                                CommandAckDto(status = "ok")
                            }
                            inv.method.name == "sendAck" || inv.method.name.startsWith("sendAck$") -> true
                            else -> Mockito.RETURNS_DEFAULTS.answer(inv)
                        }
                    },
                )
                val callNum = AtomicInteger(0)
                val api = FakeCommandApi {
                    if (callNum.incrementAndGet() == 1) {
                        okResponse(
                            commands = listOf(
                                DeviceCommandDto(id = "older-s2-${case.olderType}", type = case.olderType, ts = "2027-01-01T10:00:00Z"),
                            ),
                            pollAfterSec = 300,
                        )
                    } else {
                        newerPollStarted.countDown()
                        okResponse(
                            commands = listOf(
                                DeviceCommandDto(id = "newer-s2-${case.newerType}", type = case.newerType, ts = "2027-01-01T10:00:05Z"),
                            ),
                            pollAfterSec = 300,
                        )
                    }
                }
                val poller = newPoller(api = api, dispatcher = dispatcher)
                val olderJob = async(Dispatchers.IO) { poller.pollOnceWithCadence("accessibility") }
                var newerJob: kotlinx.coroutines.Deferred<Unit>? = null
                try {
                    assertTrue(olderInEffect.await(2, TimeUnit.SECONDS))
                    newerJob = async(Dispatchers.IO) { poller.pollOnce() }
                    assertTrue(newerPollStarted.await(2, TimeUnit.SECONDS))
                    // Give newer a brief moment to hit lockEffectLock; it must NOT write finalState while older holds lockEffectLock.
                    delay(40)
                    assertEquals("newer must wait for older synchronous effect inside lockEffectLock", "initial", finalState.get())

                    releaseOlderEffect.countDown()
                    olderJob.await()
                    newerJob.await()
                    assertEquals("execution order must place older before newer", listOf(case.olderType, case.newerType), executionOrder)
                    assertEquals("schedule 2 final state must follow newer (${case.newerType})", case.expectedFinalState, finalState.get())
                } finally {
                    releaseOlderEffect.countDown()
                    if (!olderJob.isCompleted) olderJob.await()
                    newerJob?.let { if (!it.isCompleted) it.await() }
                }
            }
        }
    }

    /**
     * Pairing generation guards every step (before `onPollAnswer`, before
     * each effect, and before every ack attempt/retry), including re-pairing with the same device ID.
     *
     * 1. Poll A held under `(dev-A, gen-A)` -> pairing changes to `(dev-B, gen-B)` -> B runs Unlock ->
     *    release A with Lock (even with a newer timestamp): zero A effect, zero A ack under B, and
     *    B's Lock/Unlock ordering stays intact.
     * 2. Re-pair with the **same device ID** `(dev-B, gen-B)` -> `(dev-B, gen-C)`: held Poll B
     *    released with `401 device_revoked` causes zero unlink of C, `revocationPending == false`,
     *    and preserves C's ordering.
     * 3. Real `CommandAckSender` retry aborts if pairing advances during retry backoff: zero ack
     *    sent under the new pairing's device ID.
     *
     * Mutant: omit pairing generation check before `onPollAnswer`, `dispatchAll`, or `sendAck` ->
     * A's Lock applies under B, A's 401 unlinks C, or A's ack retry posts to B's device ID.
     */
    @Test
    fun `late response from previous pairing is discarded without effect, unlink, or ack under new pairing including same device ID`() = runBlocking {
        // Part 1 & 2: late Lock across device change + late 401 device_revoked across same-device-ID re-pairing.
        val currentDeviceId = AtomicReference<String?>("dev-A")
        val currentGen = AtomicReference<String?>("gen-A")
        val dispatched = CopyOnWriteArrayList<String>()
        val ackedCommands = CopyOnWriteArrayList<Pair<String, String>>()
        val unlinkCount = AtomicInteger(0)

        val pollAStarted = CompletableDeferred<Unit>()
        val releasePollA = CompletableDeferred<Unit>()
        val pollBRevokeStarted = CompletableDeferred<Unit>()
        val releasePollBRevoke = CompletableDeferred<Unit>()
        val nextBatch = AtomicReference<List<DeviceCommandDto>>(emptyList())
        val mode = AtomicReference("hold-A-lock")

        val settings = configurableSettings(
            deviceId = { currentDeviceId.get() },
            pairingGeneration = { currentGen.get() },
        )
        val dispatcher = recordingDispatcher(
            onSendAck = { id, ack ->
                ackedCommands.add(id to ack.status)
                true
            },
            onDispatch = { type, id ->
                dispatched.add("$type:$id")
            },
        )
        val api = FakeCommandApi { requestedDeviceId ->
            when {
                mode.get() == "hold-A-lock" && requestedDeviceId == "dev-A" -> {
                    pollAStarted.complete(Unit)
                    releasePollA.await()
                    okResponse(
                        commands = listOf(DeviceCommandDto(id = "cmd-A-lock", type = "lock", ts = "2027-01-01T10:00:50Z")),
                        pollAfterSec = 300,
                    )
                }
                mode.get() == "hold-B-revoke" && currentGen.get() == "gen-B" -> {
                    pollBRevokeStarted.complete(Unit)
                    releasePollBRevoke.await()
                    Response.error(401, """{"error":"device_revoked"}""".toResponseBody("application/json".toMediaType()))
                }
                else -> okResponse(commands = nextBatch.get(), pollAfterSec = 300)
            }
        }
        val poller = newPoller(
            api = api,
            dispatcher = dispatcher,
            unlinkPolicy = UnlinkPolicy(confirmAfterMs = 0L),
            unlinker = recordingUnlinker(unlinkCount),
            settings = settings,
        )

        // Part 1: Hold Poll A, switch pairing to (dev-B, gen-B), B runs Unlock at 10:00:10Z, then release A with Lock.
        val pollAJob = async(Dispatchers.IO) { poller.pollOnceWithCadence("accessibility") }
        try {
            withTimeout(2_000) { pollAStarted.await() }
            currentDeviceId.set("dev-B")
            currentGen.set("gen-B")
            nextBatch.set(listOf(DeviceCommandDto(id = "cmd-B-unlock", type = "unlock", ts = "2027-01-01T10:00:10Z")))
            poller.pollOnce()
            assertEquals(listOf("unlock:cmd-B-unlock"), dispatched)

            releasePollA.complete(Unit)
            assertEquals(CommandPoller.CadencePollResult.NotEligible, pollAJob.await())
            assertEquals("late Poll A Lock must NOT execute under B", listOf("unlock:cmd-B-unlock"), dispatched)
            assertFalse("late Poll A must NOT send any ack under B", ackedCommands.any { it.first == "cmd-A-lock" })

            // Confirm B's ordering (10:00:10Z) was NOT cleared by late A: older Lock for B is still refused.
            nextBatch.set(listOf(DeviceCommandDto(id = "cmd-B-old-lock", type = "lock", ts = "2027-01-01T10:00:05Z")))
            poller.pollOnce()
            assertEquals("B's Lock/Unlock ordering preserved after discarded A response", listOf("unlock:cmd-B-unlock"), dispatched)
            assertTrue("older Lock for B refused with failed ack", ackedCommands.contains("cmd-B-old-lock" to "failed"))

            // Part 2: Re-pair with SAME device ID (dev-B, gen-B -> dev-B, gen-C); held 401 from gen-B must NOT unlink gen-C.
            mode.set("hold-B-revoke")
            val pollBRevokeJob = async(Dispatchers.IO) { poller.pollOnceWithCadence("accessibility") }
            try {
                withTimeout(2_000) { pollBRevokeStarted.await() }
                // Same device ID "dev-B", new pairing generation "gen-C".
                currentGen.set("gen-C")
                nextBatch.set(listOf(DeviceCommandDto(id = "cmd-C-unlock", type = "unlock", ts = "2027-01-01T10:00:30Z")))
                poller.pollOnce()
                assertEquals(listOf("unlock:cmd-B-unlock", "unlock:cmd-C-unlock"), dispatched)

                releasePollBRevoke.complete(Unit)
                assertEquals(CommandPoller.CadencePollResult.NotEligible, pollBRevokeJob.await())
                assertEquals("stale 401 from gen-B must NOT unlink gen-C", 0, unlinkCount.get())
                assertFalse("stale 401 must NOT mark revocationPending on gen-C", poller.revocationPending())

                // C's ordering (10:00:30Z) stays intact after discarded stale 401.
                nextBatch.set(listOf(DeviceCommandDto(id = "cmd-C-old-lock", type = "lock", ts = "2027-01-01T10:00:25Z")))
                poller.pollOnce()
                assertEquals(listOf("unlock:cmd-B-unlock", "unlock:cmd-C-unlock"), dispatched)
                assertTrue(ackedCommands.contains("cmd-C-old-lock" to "failed"))
            } finally {
                releasePollBRevoke.complete(Unit)
                if (!pollBRevokeJob.isCompleted) pollBRevokeJob.await()
            }
        } finally {
            releasePollA.complete(Unit)
            if (!pollAJob.isCompleted) pollAJob.await()
        }

        // Part 3: Real CommandDispatcher + CommandAckSender aborts retry if pairing changes during retry backoff.
        val retryDeviceId = AtomicReference<String?>("dev-old")
        val retryGen = AtomicReference<String?>("gen-1")
        val ackDevicesCalled = CopyOnWriteArrayList<String>()
        val retrySettings = configurableSettings(
            deviceId = { retryDeviceId.get() },
            pairingGeneration = { retryGen.get() },
        )
        val retryConsent = newConsentState(retrySettings)
        val retryRules = Mockito.mock(RuleRepository::class.java)
        val retryApi = FakeCommandApi(
            onAckCommand = { deviceId, _, _ ->
                ackDevicesCalled.add(deviceId)
                // Attempt 1 fails transiently; pairing changes before attempt 2 runs.
                retryDeviceId.set("dev-new")
                retryGen.set("gen-2")
                throw IOException("transient ack failure before re-pairing")
            },
            onGetCommands = {
                okResponse(
                    commands = listOf(DeviceCommandDto(id = "cmd-retry-abort", type = "consent_granted")),
                    pollAfterSec = 300,
                )
            },
        )
        val retryDispatcher = newRealDispatcher(api = retryApi, settings = retrySettings, consent = retryConsent, rules = retryRules)
        val retryPoller = newPoller(api = retryApi, dispatcher = retryDispatcher, consent = retryConsent, rules = retryRules, settings = retrySettings)
        retryPoller.pollOnce()
        assertEquals(
            "ack retry must abort after pairing change and never post under the new pairing's device ID",
            listOf("dev-old"),
            ackDevicesCalled,
        )
    }

    /**
     * Exercises the real [ForegroundCommandHost] production path for a `428` consent refusal on a
     * verified pairing (where `isSignAndUploadAllowed()` remains `true`):
     * 1. First poll returns `200` with `X-Poll-After: 300`, setting `serverPollMs = 300_000L`.
     * 2. Second poll returns `428` carrying a release `unlock` command.
     * 3. Without any manual `consent.onPollFailure` call in the test, asserts `releaseCommands` ran,
     *    `consent.isPaused()` became `true` through `ForegroundCommandHost.pollCommandsOnce`, and
     *    `serverPollMs` reset from `300_000L` back to `IdleCadence.DEFAULT_POLL_MS` (`60_000L`).
     *
     * Mutant: return early before `dispatchAll(refused.releaseCommands)` on 428, or fail to reset
     * `serverPollMs = IdleCadence.DEFAULT_POLL_MS` on `PollResult.Failure` -> this test fails.
     */
    @Test
    fun `ForegroundCommandHost 428 path preserves release commands, pauses ConsentState, and resets long serverPollMs to default`() = runBlocking {
        val dispatched = CopyOnWriteArrayList<String>()
        val dispatcher = recordingDispatcher { type, commandId ->
            dispatched.add("$type:$commandId")
        }
        val settings = configurableSettings(deviceId = { "dev-1" }, signAndUploadAllowed = { true })
        val consent = newConsentState(settings)
        val callNum = AtomicInteger(0)
        val bodyJson = """{"error":"parental_consent_required","childId":"c","releaseCommands":[{"id":"rel-1","type":"unlock","payload":{},"ts":"2027-01-01T00:00:00.000Z"}]}"""
        val api = FakeCommandApi {
            if (callNum.incrementAndGet() == 1) {
                okResponse(commands = emptyList(), pollAfterSec = 300)
            } else {
                Response.error(428, bodyJson.toResponseBody("application/json".toMediaType()))
            }
        }
        val poller = newPoller(api = api, dispatcher = dispatcher, consent = consent, settings = settings)
        val hostContext = Mockito.mock(Context::class.java)
        val host = ForegroundCommandHost(
            context = hostContext,
            api = api,
            settings = settings,
            consentState = consent,
            commandPoller = poller,
        )

        // Step 1: 200 with X-Poll-After: 300 raises serverPollMs to 300_000 ms.
        host.runSinglePollStepForTest(ForegroundPollEngine.Host.ACCESSIBILITY)
        assertEquals("prior 200 sets long server interval", 300_000L, host.currentServerPollMsForTest())
        assertFalse("consent not paused before 428", consent.isPaused())

        // Step 2: 428 through real ForegroundCommandHost.pollCommandsOnce + engine failure reset.
        host.runSinglePollStepForTest(ForegroundPollEngine.Host.ACCESSIBILITY)
        assertTrue("ForegroundCommandHost must pause ConsentState on 428", consent.isPaused())
        assertEquals("release unlock command inside 428 must be dispatched", listOf("unlock:rel-1"), dispatched)
        assertEquals(
            "428 failure must reset long serverPollMs back to default 60 s",
            IdleCadence.DEFAULT_POLL_MS,
            host.currentServerPollMsForTest(),
        )
    }

    /**
     * Mutant: bypass `onPollAnswer` on the accessibility foreground poll -> `401 device_revoked`
     * fails to unlink the device.
     */
    @Test
    fun `401 device_revoked under accessibility host reaches UnlinkPolicy and unlinks`() = runBlocking {
        val unlinkCount = AtomicInteger(0)
        val unlinker = recordingUnlinker(unlinkCount)
        val policy = UnlinkPolicy(confirmAfterMs = 0L)
        val api = FakeCommandApi {
            Response.error(401, """{"error":"device_revoked"}""".toResponseBody("application/json".toMediaType()))
        }
        val poller = newPoller(api = api, unlinkPolicy = policy, unlinker = unlinker)

        Mockito.mockStatic(androidx.work.WorkManager::class.java).use { wmStatic ->
            val wm = Mockito.mock(androidx.work.WorkManager::class.java)
            wmStatic.`when`<androidx.work.WorkManager> {
                androidx.work.WorkManager.getInstance(Mockito.any())
            }.thenReturn(wm)

            // First revoked answer records pending revocation; second confirms and unlinks.
            assertEquals(CommandPoller.CadencePollResult.Handled, poller.pollOnceWithCadence("accessibility"))
            assertTrue("first revoked answer must mark revocationPending", poller.revocationPending())
            assertEquals(0, unlinkCount.get())

            assertEquals(CommandPoller.CadencePollResult.Handled, poller.pollOnceWithCadence("accessibility"))
            assertEquals("second revoked answer must unlink once", 1, unlinkCount.get())
        }
    }

    /**
     * Mutant: remove `tamperMutex` from [ForegroundPollEngine] -> periodic tamper checks and
     * stalled-worker drain overlap concurrently.
     */
    @Test
    fun `periodic tamper checks and stalled-worker drain serialize on tamperMutex and run under accessibility host`() = runBlocking {
        val inTamper = AtomicInteger(0)
        val maxConcurrentTamper = AtomicInteger(0)
        val tamperRuns = AtomicInteger(0)
        val drainRuns = AtomicInteger(0)
        val firstTamperStarted = CompletableDeferred<Unit>()
        val releaseFirstTamper = CompletableDeferred<Unit>()

        val engine = ForegroundPollEngine(
            dispatcher = Dispatchers.Default,
            clock = { 1_000L },
            isInteractive = { true },
            isRestricted = { false },
            isRevocationPending = { false },
            pollOnce = { ForegroundPollEngine.PollResult.Handled },
            runTamperChecksLocked = {
                val cur = inTamper.incrementAndGet()
                maxConcurrentTamper.accumulateAndGet(cur, ::maxOf)
                val n = tamperRuns.incrementAndGet()
                if (n == 1) {
                    firstTamperStarted.complete(Unit)
                    releaseFirstTamper.await()
                }
                inTamper.decrementAndGet()
            },
            tamperIntervalMs = 20L,
            pollDelayFn = { delay(60_000) },
            tamperDelayFn = { delay(20) },
        )

        try {
            engine.registerHost(ForegroundPollEngine.Host.ACCESSIBILITY)
            withTimeout(2_000) { firstTamperStarted.await() }

            // Start the stalled-worker drain undispatched so it suspends directly on tamperMutex.
            val watchdogJob = launch(start = CoroutineStart.UNDISPATCHED) {
                engine.runSerializedTamperChecks(beforeChecks = {
                    val cur = inTamper.incrementAndGet()
                    maxConcurrentTamper.accumulateAndGet(cur, ::maxOf)
                    drainRuns.incrementAndGet()
                    delay(20)
                    inTamper.decrementAndGet()
                })
            }
            assertEquals("stalled-worker drain must wait while periodic tamper checks hold tamperMutex", 0, drainRuns.get())

            releaseFirstTamper.complete(Unit)
            withTimeout(2_000) { watchdogJob.join() }

            assertEquals("periodic and stalled-worker tamper paths must never overlap", 1, maxConcurrentTamper.get())
            assertEquals("stalled-worker drain ran once after periodic pass finished", 1, drainRuns.get())
            assertTrue("tamperChecksOnce ran under accessibility-only host", tamperRuns.get() >= 2)
        } finally {
            engine.unregisterHost(ForegroundPollEngine.Host.ACCESSIBILITY)
        }
    }

    /**
     * Off-main-thread, coroutine-context `isActive`, and lock-scope check: foreground polling and
     * tamper checks run strictly off the caller/main thread (`Dispatchers.IO`), loops check
     * `currentCoroutineContext().isActive` without a shadowing `isActive` member, and
     * `foregroundPollMutex` serializes foreground hosts without blocking `pollOnce()` or wrapping
     * unrelated checks (`tamperChecksOnce` or `uploadWhileAwake`).
     */
    @Test
    fun `foreground host runs off main thread, checks coroutine isActive, and keeps push and unrelated checks outside foregroundPollMutex`() = runBlocking {
        val callerThread = Thread.currentThread().name
        val pollThread = AtomicReference<String>()
        val done = CompletableDeferred<Unit>()

        val engine = ForegroundPollEngine(
            dispatcher = Dispatchers.IO,
            clock = { 1_000L },
            isInteractive = { true },
            isRestricted = { false },
            isRevocationPending = { false },
            pollOnce = {
                pollThread.set(Thread.currentThread().name)
                done.complete(Unit)
                ForegroundPollEngine.PollResult.Handled
            },
            pollDelayFn = { delay(50) },
            tamperDelayFn = { delay(60_000) },
        )
        try {
            engine.registerHost(ForegroundPollEngine.Host.ACCESSIBILITY)
            withTimeout(2_000) { done.await() }
            assertNotEquals("poll loop must run on IO dispatcher, not caller thread", callerThread, pollThread.get())
        } finally {
            engine.unregisterHost(ForegroundPollEngine.Host.ACCESSIBILITY)
        }

        val hostSrc = sourceFile("app/src/main/java/com/familyshield/agent/services/ForegroundCommandHost.kt")
        val engineSrc = sourceFile("app/src/main/java/com/familyshield/agent/services/ForegroundPollEngine.kt")
        val a11ySrc = sourceFile("app/src/main/java/com/familyshield/agent/services/AccessibilityMonitorService.kt")
        val pollerSrc = sourceFile("app/src/main/java/com/familyshield/agent/commands/CommandPoller.kt")
        val pollOnceBody = pollerSrc.substringAfter("suspend fun pollOnce()").substringBefore("\n    }")

        assertTrue("ForegroundCommandHost uses Dispatchers.IO", hostSrc.contains("dispatcher = Dispatchers.IO"))
        assertFalse("ForegroundCommandHost must never use Dispatchers.Main", hostSrc.contains("Dispatchers.Main"))
        assertFalse("ForegroundCommandHost must never call runBlocking", hostSrc.contains("runBlocking"))
        assertTrue("ForegroundPollEngine checks currentCoroutineContext().isActive", engineSrc.contains("while (currentCoroutineContext().isActive)"))
        assertFalse("ForegroundPollEngine must not declare a shadowing var isActive", engineSrc.contains("var isActive"))
        assertTrue("AccessibilityMonitorService registers on bind", a11ySrc.contains("foregroundHost.registerAccessibilityHost()"))
        assertTrue("AccessibilityMonitorService unregisters on unbind/destroy", a11ySrc.contains("foregroundHost.unregisterAccessibilityHost()"))
        assertTrue("CommandPoller serializes foreground hosts on foregroundPollMutex", pollerSrc.contains("foregroundPollMutex.withLock"))
        assertFalse("CommandPoller.pollOnce must not block on foregroundPollMutex", pollOnceBody.contains("foregroundPollMutex"))
        assertFalse("CommandPoller must not pull tamper checks into poll lock", pollerSrc.contains("tamperChecksOnce"))
        assertFalse("CommandPoller must not pull position uploads into poll lock", pollerSrc.contains("uploadWhileAwake"))
    }

    private fun sourceFile(relative: String): String {
        var dir: File? = File(System.getProperty("user.dir") ?: ".").absoluteFile
        while (dir != null) {
            val candidate = File(dir, relative)
            if (candidate.isFile) return candidate.readText()
            dir = dir.parentFile
        }
        throw AssertionError("could not find $relative from ${System.getProperty("user.dir")}")
    }
}
