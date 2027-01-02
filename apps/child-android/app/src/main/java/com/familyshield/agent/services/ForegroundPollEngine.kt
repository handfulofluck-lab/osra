package com.familyshield.agent.services

import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineDispatcher
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.delay
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock

/**
 * Pure single-owner coordinator for foreground command polling, periodic tamper checks, and the
 * 30-minute stalled-worker watchdog.
 *
 * Either [Host.LOCATION] (`LocationService`) or [Host.ACCESSIBILITY] (`AccessibilityMonitorService`)
 * may host the foreground loops, or both at once:
 * - At most one command-poll loop and one periodic-check loop ever run at a time.
 * - Switching hosts while active (overlapping or non-overlapping) preserves [serverPollMs] and
 *   never runs two concurrent command fetches when backed by a serialized poller.
 * - Starting from zero hosts makes the first poll immediately due (`lastPollAtMs = null`).
 * - All loops run on [dispatcher] (`Dispatchers.IO` in production — never the main thread).
 * - Periodic tamper checks and stalled-worker recovery share [tamperMutex] so they never race.
 */
internal class ForegroundPollEngine(
    private val dispatcher: CoroutineDispatcher = Dispatchers.IO,
    private val clock: () -> Long,
    private val isPaired: () -> Boolean = { true },
    private val isInteractive: () -> Boolean,
    private val isRestricted: () -> Boolean,
    private val isRevocationPending: () -> Boolean,
    private val pollOnce: suspend (activeHost: Host) -> PollResult,
    private val onAfterPollSuccess: () -> Unit = {},
    private val runTamperChecksLocked: suspend () -> Unit = {},
    private val checkWorkerStallWatchdog: suspend (runSerializedTamperDrain: suspend (suspend () -> Unit) -> Unit) -> Unit = {},
    private val tamperIntervalMs: Long = DEFAULT_TAMPER_INTERVAL_MS,
    private val pollDelayFn: suspend (Long) -> Unit = { ms -> delay(ms) },
    private val tamperDelayFn: suspend (Long) -> Unit = { ms -> delay(ms) },
    private val onActiveChanged: (Boolean) -> Unit = {},
) {
    enum class Host { LOCATION, ACCESSIBILITY }

    sealed class PollResult {
        /** 2xx answer carrying the server's `X-Poll-After` interval. */
        data class Answered(val serverPollMs: Long) : PollResult()

        /** HTTP answer handled by `CommandPoller.onPollAnswer` (e.g. `401 device_revoked`). */
        object Handled : PollResult()

        /** Non-2xx or network error (including `428`): restore default 60 s cadence. */
        object Failure : PollResult()

        /** Unpaired / signing disallowed: zero HTTP call made, so the next paired tick stays due. */
        object NotPaired : PollResult()
    }

    private val stateLock = Any()
    private val activeHosts = mutableSetOf<Host>()
    private val tamperMutex = Mutex()

    private var loopScope: CoroutineScope? = null

    @Volatile
    var isRunning: Boolean = false
        private set

    @Volatile
    var serverPollMs: Long = IdleCadence.DEFAULT_POLL_MS

    @Volatile
    var pairedSinceElapsedMs: Long? = null
        private set

    @Volatile
    var lastSuccessfulHttpElapsedMs: Long? = null
        private set

    fun hasHost(host: Host): Boolean = synchronized(stateLock) { host in activeHosts }

    fun activeHostOrNull(): Host? = synchronized(stateLock) {
        when {
            Host.LOCATION in activeHosts -> Host.LOCATION
            Host.ACCESSIBILITY in activeHosts -> Host.ACCESSIBILITY
            else -> null
        }
    }

    fun noteSuccessfulHttp(elapsedMs: Long) {
        lastSuccessfulHttpElapsedMs = elapsedMs
    }

    /**
     * Synchronizes and returns the monotonic start anchor for the 30-minute worker-stall watchdog.
     *
     * While the phone is unpaired (e.g., Accessibility enabled during onboarding before pairing),
     * the anchor stays cleared so pre-pairing uptime never triggers a false stall right after
     * pairing. Once paired, the anchor freezes at the first paired observation until unpair or a
     * full 1 -> 0 host stop.
     */
    fun syncPairedSinceElapsedMs(paired: Boolean, nowElapsedMs: Long = clock()): Long {
        synchronized(stateLock) {
            if (!paired) {
                pairedSinceElapsedMs = null
                return nowElapsedMs
            }
            val existing = pairedSinceElapsedMs
            if (existing != null) return existing
            pairedSinceElapsedMs = nowElapsedMs
            return nowElapsedMs
        }
    }

    /**
     * Registers [host] as a live foreground host. Starts the loops on the 0 -> 1 transition only.
     *
     * Never calls [isPaired] synchronously so Android service callbacks (such as
     * `AccessibilityMonitorService.onServiceConnected` on the main thread) return immediately even
     * on cold start before `AgentSettings` has cached a pairing classification; the watchdog anchor
     * is initialized on the background IO loop instead.
     */
    fun registerHost(host: Host) {
        val startedNow: CoroutineScope?
        synchronized(stateLock) {
            activeHosts.add(host)
            if (loopScope == null) {
                pairedSinceElapsedMs = null
                isRunning = true
                onActiveChanged(true)
                val scope = CoroutineScope(SupervisorJob() + dispatcher)
                loopScope = scope
                startedNow = scope
            } else {
                startedNow = null
            }
        }
        if (startedNow != null) {
            launchLoops(startedNow)
        }
    }

    /** Unregisters [host]. Keeps loops alive seamlessly if another host remains; stops on 1 -> 0. */
    fun unregisterHost(host: Host) {
        val scopeToCancel: CoroutineScope?
        synchronized(stateLock) {
            activeHosts.remove(host)
            if (activeHosts.isEmpty() && loopScope != null) {
                isRunning = false
                pairedSinceElapsedMs = null
                onActiveChanged(false)
                scopeToCancel = loopScope
                loopScope = null
            } else {
                scopeToCancel = null
            }
        }
        scopeToCancel?.cancel()
    }

    /** Runs one serialized tamper check pass (shared by periodic ticks and stalled-worker recovery). */
    internal suspend fun runSerializedTamperChecks(beforeChecks: suspend () -> Unit = {}) {
        tamperMutex.withLock {
            beforeChecks()
            runTamperChecksLocked()
        }
    }

    /** Runs one poll attempt and updates [serverPollMs], [lastSuccessfulHttpElapsedMs], and location upload hook. */
    internal suspend fun runSinglePollStep(host: Host): PollResult {
        val outcome = pollOnce(host)
        when (outcome) {
            is PollResult.Answered -> {
                syncPairedSinceElapsedMs(paired = true, nowElapsedMs = clock())
                serverPollMs = outcome.serverPollMs
                lastSuccessfulHttpElapsedMs = clock()
                if (hasHost(Host.LOCATION)) {
                    onAfterPollSuccess()
                }
            }
            PollResult.Handled -> {
                syncPairedSinceElapsedMs(paired = isPaired(), nowElapsedMs = clock())
            }
            PollResult.Failure -> {
                syncPairedSinceElapsedMs(paired = isPaired(), nowElapsedMs = clock())
                serverPollMs = IdleCadence.DEFAULT_POLL_MS
            }
            PollResult.NotPaired -> {
                syncPairedSinceElapsedMs(paired = false, nowElapsedMs = clock())
            }
        }
        return outcome
    }

    private fun launchLoops(scope: CoroutineScope) {
        scope.launch {
            syncPairedSinceElapsedMs(paired = isPaired(), nowElapsedMs = clock())
            var lastPollAtMs: Long? = null
            while (currentCoroutineContext().isActive) {
                val now = clock()
                val restricted = isRestricted()
                val revocationPending = isRevocationPending()
                if (IdleCadence.pollDue(lastPollAtMs, now, serverPollMs, isInteractive(), restricted, revocationPending)) {
                    val host = activeHostOrNull() ?: break
                    val outcome = runSinglePollStep(host)
                    lastPollAtMs = if (outcome is PollResult.NotPaired) null else now
                }
                pollDelayFn(IdleCadence.pollTickMs(isRestricted()))
            }
        }

        scope.launch {
            while (currentCoroutineContext().isActive) {
                tamperDelayFn(tamperIntervalMs)
                try {
                    runSerializedTamperChecks()
                } catch (e: CancellationException) {
                    throw e
                } catch (_: Exception) {
                    // Individual checks log their own failures inside runTamperChecksLocked.
                }
                try {
                    checkWorkerStallWatchdog { drainPrefix ->
                        runSerializedTamperChecks(beforeChecks = drainPrefix)
                    }
                } catch (e: CancellationException) {
                    throw e
                } catch (_: Exception) {
                    // Watchdog logs its own failures.
                }
            }
        }
    }

    companion object {
        const val DEFAULT_TAMPER_INTERVAL_MS: Long = 60L * 1000L
    }
}
