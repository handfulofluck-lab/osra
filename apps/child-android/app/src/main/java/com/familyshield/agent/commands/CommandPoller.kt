package com.familyshield.agent.commands

import android.content.Context
import android.util.Log
import com.familyshield.agent.BuildConfig
import com.familyshield.agent.data.AgentSettings
import com.familyshield.agent.data.ConsentState
import com.familyshield.agent.data.ProtectionEnd
import com.familyshield.agent.data.RuleRepository
import com.familyshield.agent.data.WorkScheduler
import dagger.hilt.android.qualifiers.ApplicationContext
import com.familyshield.agent.network.DeviceRevoked
import com.familyshield.agent.network.dto.DeviceCommandDto
import com.familyshield.agent.network.DeviceUnlinker
import com.familyshield.agent.network.UnlinkPolicy
import com.familyshield.agent.network.ApiService
import com.familyshield.agent.network.dto.CommandAckDto
import com.familyshield.agent.network.dto.PushTokenDto
import com.familyshield.agent.push.PushTokenHydrator
import com.familyshield.agent.push.PushTokenUploadPolicy
import com.familyshield.agent.update.ChildUpdateSchedule
import java.time.Instant
import java.util.concurrent.atomic.AtomicLong
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import retrofit2.Response
import javax.inject.Inject
import javax.inject.Singleton

/**
 * One command fetch-and-dispatch pass: `GET /v1/devices/<id>/commands`, then each row dispatched and
 * acked through [CommandDispatcher]. This is **the one code path** Decision 2 (#319, 2026-10-23)
 * requires: the periodic [CommandPollWorker], the in-process push wake-up and the fallback worker all
 * call [pollOnce], so push and poll carry the same idempotent acks.
 *
 * The pass returns normally when there is nothing to do (not paired yet) and throws when the fetch
 * itself fails. What a failure means is the caller's decision: [CommandPollWorker] retries (up to three
 * attempts), and [com.familyshield.agent.push.PushWakeHandler] hands the failure to the one-shot worker.
 * A per-command failure is swallowed and logged here, exactly as the worker did before the extraction.
 */
@Singleton
class CommandPoller @Inject constructor(
    @ApplicationContext private val context: Context,
    private val api: ApiService,
    private val settings: AgentSettings,
    private val dispatcher: CommandDispatcher,
    private val unlinkPolicy: UnlinkPolicy,
    private val unlinker: DeviceUnlinker,
    private val consent: ConsentState,
    private val rules: RuleRepository,
) {
    internal sealed class CadencePollResult {
        /** Device is unpaired or signing/upload is disallowed: zero HTTP request made. */
        object NotEligible : CadencePollResult()

        /** HTTP answer was handled by [onPollAnswer] (e.g. `401 device_revoked`). */
        object Handled : CadencePollResult()

        /** 2xx answer carrying the server's `X-Poll-After` interval in ms. */
        data class Answered(val pollAfterMs: Long) : CadencePollResult()
    }

    private enum class OrderChannel { LOCK, INTERNET }

    private data class PairingScope(val deviceId: String, val generation: String)

    private data class PendingAck(val ack: CommandAckDto, val claimedAtMs: Long)

    private sealed class ClaimAction {
        object Skip : ClaimAction()
        data class Execute(val claimedAtMs: Long) : ClaimAction()
        data class ResendAck(val ack: CommandAckDto, val claimedAtMs: Long) : ClaimAction()
    }

    internal var stagingUpdateRoutingEnabled: () -> Boolean = { BuildConfig.STAGING_UPDATE_ROUTING }
    private val updateChannelSeq = AtomicLong(0L)
    private val updateChannelLock = Any()
    private var lastRecordedChannelSeq: Long = 0L

    private val foregroundPollMutex = Mutex()
    private val lockEffectLock = Any()
    private val internetEffectLock = Any()
    private val commandGateLock = Any()
    private val inFlightCommandIds = mutableSetOf<String>()
    private val ackPendingById = LinkedHashMap<String, PendingAck>()
    private val answeredAtMs = LinkedHashMap<String, Long>()
    private val deferredAtMs = LinkedHashMap<String, Long>()
    private var activeScope: PairingScope? = null
    private var newestLockCommandServerTs: Instant? = null
    private var newestInternetCommandServerTs: Instant? = null
    internal var monotonicClockMs: () -> Long = { System.nanoTime() / 1_000_000L }

    internal suspend fun fetchCommands(deviceId: String): Response<List<DeviceCommandDto>> =
        fetchCommandsForScope(PairingScope(deviceId = deviceId, generation = currentGenerationFallback(deviceId)))

    private suspend fun fetchCommandsForScope(scope: PairingScope): Response<List<DeviceCommandDto>> {
        if (!stagingUpdateRoutingEnabled()) return api.getCommandsWithCadence(scope.deviceId)
        val seq = updateChannelSeq.incrementAndGet()
        return pollWithUpdateChannel({ api.getCommandsWithCadence(scope.deviceId) }) { useTest ->
            val liveGen = settings.pairingGenerationSync()?.takeIf { it.isNotBlank() }
            val stillSameGen = liveGen == null || liveGen == scope.generation
            val changed = synchronized(updateChannelLock) {
                if (!stillSameGen || seq < lastRecordedChannelSeq) {
                    false
                } else {
                    lastRecordedChannelSeq = seq
                    settings.recordUpdateChannel(scope.deviceId, useTest)
                }
            }
            if (changed) {
                runCatching { ChildUpdateSchedule.channelChanged(context) }.onFailure {
                    Log.w(TAG, "could not schedule the staging update check")
                }
            }
        }
    }

    private suspend fun currentGenerationFallback(deviceId: String): String =
        settings.pairingGenerationSync()?.takeIf { it.isNotBlank() }
            ?: settings.enrollmentKey()?.takeIf { it.isNotBlank() }
            ?: deviceId

    private suspend fun currentPairingScope(): PairingScope? {
        if (!settings.isSignAndUploadAllowed()) return null
        val deviceId = settings.deviceId()?.takeIf { it.isNotBlank() } ?: return null
        return PairingScope(deviceId = deviceId, generation = currentGenerationFallback(deviceId))
    }

    private suspend fun isScopeCurrent(scope: PairingScope): Boolean = currentPairingScope() == scope

    private fun isLiveGenerationCurrent(scope: PairingScope): Boolean {
        val liveGen = settings.pairingGenerationSync()?.takeIf { it.isNotBlank() }
        return liveGen == null || liveGen == scope.generation
    }

    /**
     * Fetches and dispatches pending commands; per-command failures are swallowed and logged.
     *
     * Does NOT acquire [foregroundPollMutex]: a push wake or worker must be able to fetch and
     * dispatch Lock/Unlock/Ring immediately even while a foreground host's older HTTP fetch or
     * command ack is hanging on a dead connection. Per-command deduplication in [dispatchAll]
     * guarantees that if both paths receive the same command ID, it runs once.
     */
    suspend fun pollOnce() {
        pollOnceInternal(sourceLabel = "poller")
    }

    /**
     * Foreground host command fetch-and-dispatch pass, serialized on [foregroundPollMutex] across
     * `LocationService` and `AccessibilityMonitorService` so the two foreground services never
     * fetch concurrently (including across mid-flight host handoffs) while sharing the same
     * [AgentSettings.isSignAndUploadAllowed] eligibility gate and per-command claim gate.
     */
    internal suspend fun pollOnceWithCadence(sourceLabel: String): CadencePollResult =
        foregroundPollMutex.withLock {
            pollOnceInternal(sourceLabel = sourceLabel)
        }

    private suspend fun pollOnceInternal(sourceLabel: String): CadencePollResult {
        val scope = currentPairingScope()
        if (scope == null) {
            resetForUnpaired()
            return CadencePollResult.NotEligible // NOTE: not paired yet — nothing to poll
        }
        syncActiveScope(scope)
        val deviceId = scope.deviceId
        // Issue #383: the poll is where the server says whether it still holds this phone's token, so
        // the response is read before anything is uploaded. The cadence call keeps the headers; the
        // body is what the dispatcher needs.
        val response = fetchCommandsForScope(scope)
        currentCoroutineContext().ensureActive()
        // Discard stale responses from an earlier pairing generation before onPollAnswer or dispatch
        // so a late 401/428/Lock from pairing A can never unlink, pause, or overwrite pairing B.
        if (!isScopeCurrent(scope)) return CadencePollResult.NotEligible
        val serverClock = ServerClock.from(response.headers())
        // Issue #465: a revoked device is not a transient failure to retry forever. The answer is read in
        // one place so every poll — worker, push wake, and foreground host — reaches the same decision.
        if (onPollAnswer(response, scope)) return CadencePollResult.Handled
        if (!response.isSuccessful) throw retrofit2.HttpException(response)
        if (!isScopeCurrent(scope)) return CadencePollResult.NotEligible
        var pollAfterMs = com.familyshield.agent.services.IdleCadence.DEFAULT_POLL_MS
        // Issue #319 + #1054 (Ahmed 8179950083): an already-stored token uploads right away;
        // missing-token hydration runs only after commands have been dispatched so a phone without
        // a push address never waits up to 5 s before running a Lock or SOS command.
        runPollAfterResponse(
            syncStoredToken = {
                if (isScopeCurrent(scope)) {
                    syncPushToken(deviceId, response.headers()[PushTokenUploadPolicy.PUSH_TOKEN_HEADER])
                }
            },
            dispatchCommands = {
                pollAfterMs = com.familyshield.agent.services.IdleCadence.pollAfterMs(
                    response.headers()[com.familyshield.agent.services.IdleCadence.POLL_AFTER_HEADER],
                )
                val commands = runnable(response.body().orEmpty())
                if (commands.isNotEmpty()) {
                    Log.i(TAG, CommandLogFormat.fetchLine(sourceLabel, response.code(), commands.map { it.type }))
                }
                dispatchAll(commands, serverClock, scope = scope)
            },
            hydrateMissingToken = {
                if (isScopeCurrent(scope)) {
                    hydrateMissingPushToken(deviceId, response.headers()[PushTokenUploadPolicy.PUSH_TOKEN_HEADER])
                }
            },
        )
        return CadencePollResult.Answered(pollAfterMs)
    }

    /**
     * A good read of the commands does not say that protection is back; only the rules do. So a paused phone reads the
     * rules first. If they do not arrive, only the safe commands run: an Unlock must never wait. The others stay without
     * an ack, and the server offers them again.
     */
    suspend fun runnable(commands: List<DeviceCommandDto>): List<DeviceCommandDto> {
        if (consent.isPaused()) rules.refresh()
        return if (consent.isPaused()) commands.filter { it.type in ProtectionEnd.SAFE_COMMANDS } else commands
    }

    private suspend fun dispatchAll(
        commands: List<DeviceCommandDto>,
        serverClock: ServerClock?,
        scope: PairingScope? = null,
    ) {
        val activeRequestScope = scope ?: currentPairingScope() ?: return
        CommandBatchRunner.dispatchAll(
            commands = commands,
            dispatchOne = { command ->
                if (isScopeCurrent(activeRequestScope)) {
                    val channel = orderChannelFor(command.type)
                    if (channel != null) {
                        dispatchOrderedCommand(command, serverClock, activeRequestScope, channel)
                    } else {
                        dispatchRegularCommand(command, serverClock, activeRequestScope)
                    }
                }
            },
            onFailure = { command, error ->
                Log.w(TAG, CommandLogFormat.dispatchFailureLine(command.type, error))
            },
        )
    }

    /**
     * Serializes an ordered command channel (`lock`/`unlock`/`resume` on [lockEffectLock], or
     * `pause_internet`/`resume_internet` on its own [internetEffectLock] so `pause_internet`'s
     * filter wait never delays a Lock) from its final freshness check through synchronous local
     * execution and `"applied, answer pending"` recording, then releases the lock BEFORE any
     * network acknowledgement so a hanging `POST /ack` never blocks a newer command while
     * guaranteeing final local state follows the newer server timestamp.
     */
    private suspend fun dispatchOrderedCommand(
        command: DeviceCommandDto,
        serverClock: ServerClock?,
        scope: PairingScope,
        channel: OrderChannel,
    ) {
        val effectLock = if (channel == OrderChannel.LOCK) lockEffectLock else internetEffectLock
        val postEffectAck: ClaimAction.ResendAck? = synchronized(effectLock) {
            if (!isLiveGenerationCurrent(scope)) return@synchronized null
            when (val action = claimCommand(command, scope, channel)) {
                ClaimAction.Skip -> null
                is ClaimAction.ResendAck -> action
                is ClaimAction.Execute -> {
                    var ack: CommandAckDto? = null
                    var executed = false
                    try {
                        val payload = command.payload?.mapValues { (_, v) -> v.toString() } ?: emptyMap()
                        ack = dispatcher.executeLocalForAck(
                            command.type, payload, command.id,
                            issuedAtIso = command.ts, expiresAtIso = command.expiresAt, serverClock = serverClock,
                            expectedDeviceId = scope.deviceId, expectedGeneration = scope.generation,
                        )
                        executed = true
                        if (ack != null) {
                            recordAppliedAckPending(command.id, ack, action.claimedAtMs, scope)
                        } else {
                            recordDeferred(command.id, action.claimedAtMs, scope)
                        }
                    } finally {
                        if (!executed || ack == null) {
                            finishExecuteClaim(
                                commandId = command.id,
                                claimedAtMs = action.claimedAtMs,
                                scope = scope,
                                acked = false,
                                deferred = executed && ack == null,
                                appliedAckPending = false,
                            )
                        }
                    }
                    ack?.let { ClaimAction.ResendAck(ack = it, claimedAtMs = action.claimedAtMs) }
                }
            }
        }
        if (postEffectAck == null) return
        sendAndFinishAck(command.id, postEffectAck, scope)
    }

    private suspend fun dispatchRegularCommand(
        command: DeviceCommandDto,
        serverClock: ServerClock?,
        scope: PairingScope,
    ) {
        when (val action = claimCommand(command, scope, channel = null)) {
            ClaimAction.Skip -> Unit
            is ClaimAction.ResendAck -> sendAndFinishAck(command.id, action, scope)
            is ClaimAction.Execute -> {
                var appliedAckKnown = false
                var acked = false
                var deferred = false
                var pendingAck: CommandAckDto? = null
                try {
                    // NOTE: server payload values are untyped JSON; dispatcher takes strings.
                    val payload = command.payload?.mapValues { (_, v) -> v.toString() } ?: emptyMap()
                    val status = dispatcher.dispatchAndAck(
                        command.type, payload, command.id,
                        issuedAtIso = command.ts, expiresAtIso = command.expiresAt, serverClock = serverClock,
                        onApplied = { ack ->
                            appliedAckKnown = true
                            if (ack != null) {
                                pendingAck = ack
                                recordAppliedAckPending(command.id, ack, action.claimedAtMs, scope)
                            } else {
                                deferred = true
                                recordDeferred(command.id, action.claimedAtMs, scope)
                            }
                        },
                        expectedDeviceId = scope.deviceId,
                        expectedGeneration = scope.generation,
                    )
                    when (status) {
                        CommandDispatcher.DispatchAckStatus.Acked -> acked = true
                        is CommandDispatcher.DispatchAckStatus.AckPending -> {
                            appliedAckKnown = true
                            pendingAck = status.ack
                            recordAppliedAckPending(command.id, status.ack, action.claimedAtMs, scope)
                        }
                        CommandDispatcher.DispatchAckStatus.DeferredOrUnacked -> {
                            appliedAckKnown = true
                            deferred = true
                            recordDeferred(command.id, action.claimedAtMs, scope)
                        }
                        null -> {
                            // Mocked dispatchers in unit tests that return default null.
                            acked = true
                        }
                    }
                } finally {
                    finishExecuteClaim(
                        commandId = command.id,
                        claimedAtMs = action.claimedAtMs,
                        scope = scope,
                        acked = acked,
                        deferred = deferred,
                        appliedAckPending = appliedAckKnown && !acked && !deferred && pendingAck != null,
                    )
                }
            }
        }
    }

    private suspend fun sendAndFinishAck(
        commandId: String,
        action: ClaimAction.ResendAck,
        scope: PairingScope,
    ) {
        var acked = false
        try {
            if (isScopeCurrent(scope)) {
                acked = dispatcher.sendAck(
                    commandId = commandId,
                    ack = action.ack,
                    expectedDeviceId = scope.deviceId,
                    expectedGeneration = scope.generation,
                )
            }
        } finally {
            finishResendAckClaim(
                commandId = commandId,
                claimedAtMs = action.claimedAtMs,
                scope = scope,
                acked = acked,
            )
        }
    }

    private fun orderChannelFor(type: String): OrderChannel? = when (type) {
        "lock", "unlock", "resume" -> OrderChannel.LOCK
        "pause_internet", "resume_internet" -> OrderChannel.INTERNET
        else -> null
    }

    private fun syncActiveScope(scope: PairingScope) {
        synchronized(commandGateLock) {
            if (!isLiveGenerationCurrent(scope)) return
            if (activeScope != scope) {
                activeScope = scope
                newestLockCommandServerTs = null
                newestInternetCommandServerTs = null
                inFlightCommandIds.clear()
                ackPendingById.clear()
                answeredAtMs.clear()
                deferredAtMs.clear()
            }
        }
    }

    /**
     * Claims [command] for single execution across overlapping foreground and push/worker polls,
     * bound strictly to [scope], separating `"applied, answer pending"` from `"answered"` and
     * `"deferred"`, counting the 90 s overlap window from claim time sampled inside the monitor,
     * and rejecting stale commands in [channel] (`lock`/`unlock`/`resume` or
     * `pause_internet`/`resume_internet`, tracked independently) whose server timestamp
     * (`command.ts`) is strictly older than the newest command already applied in that channel for
     * the current pairing.
     */
    private fun claimCommand(
        command: DeviceCommandDto,
        scope: PairingScope,
        channel: OrderChannel?,
    ): ClaimAction {
        val commandId = command.id
        synchronized(commandGateLock) {
            if (!isLiveGenerationCurrent(scope)) return ClaimAction.Skip
            if (activeScope == null) {
                activeScope = scope
            } else if (activeScope != scope) {
                return ClaimAction.Skip
            }
            val nowMs = monotonicClockMs()
            pruneExpiredLocked(nowMs)

            if (commandId.isNotBlank()) {
                if (commandId in inFlightCommandIds) return ClaimAction.Skip
                if (commandId in answeredAtMs || commandId in deferredAtMs) return ClaimAction.Skip
                val pending = ackPendingById[commandId]
                if (pending != null) {
                    inFlightCommandIds.add(commandId)
                    return ClaimAction.ResendAck(ack = pending.ack, claimedAtMs = pending.claimedAtMs)
                }
            }

            if (channel != null) {
                val cmdTs = parseServerTs(command.ts)
                if (cmdTs != null) {
                    val newest = when (channel) {
                        OrderChannel.LOCK -> newestLockCommandServerTs
                        OrderChannel.INTERNET -> newestInternetCommandServerTs
                    }
                    if (newest != null && cmdTs.isBefore(newest)) {
                        val refusedAck = CommandAckPolicy.ackFor(
                            commandId,
                            CommandOutcome.Refused(CommandAckPolicy.REASON_SUPERSEDED_BY_NEWER_COMMAND),
                        )
                        if (commandId.isNotBlank() && refusedAck != null) {
                            inFlightCommandIds.add(commandId)
                            putBoundedLocked(ackPendingById, commandId, PendingAck(refusedAck, nowMs))
                            return ClaimAction.ResendAck(ack = refusedAck, claimedAtMs = nowMs)
                        }
                        return ClaimAction.Skip
                    }
                    when (channel) {
                        OrderChannel.LOCK -> newestLockCommandServerTs = cmdTs
                        OrderChannel.INTERNET -> newestInternetCommandServerTs = cmdTs
                    }
                }
            }

            if (commandId.isNotBlank()) {
                inFlightCommandIds.add(commandId)
            }
            return ClaimAction.Execute(claimedAtMs = nowMs)
        }
    }

    private fun recordAppliedAckPending(
        commandId: String,
        ack: CommandAckDto,
        claimedAtMs: Long,
        scope: PairingScope,
    ) {
        if (commandId.isBlank()) return
        synchronized(commandGateLock) {
            if (activeScope != scope) return
            putBoundedLocked(ackPendingById, commandId, PendingAck(ack = ack, claimedAtMs = claimedAtMs))
        }
    }

    private fun recordDeferred(commandId: String, claimedAtMs: Long, scope: PairingScope) {
        if (commandId.isBlank()) return
        synchronized(commandGateLock) {
            if (activeScope != scope) return
            ackPendingById.remove(commandId)
            putBoundedLocked(deferredAtMs, commandId, claimedAtMs)
        }
    }

    private fun finishExecuteClaim(
        commandId: String,
        claimedAtMs: Long,
        scope: PairingScope,
        acked: Boolean,
        deferred: Boolean,
        appliedAckPending: Boolean,
    ) {
        if (commandId.isBlank()) return
        synchronized(commandGateLock) {
            if (activeScope != scope) return
            val nowMs = monotonicClockMs()
            inFlightCommandIds.remove(commandId)
            when {
                acked -> {
                    ackPendingById.remove(commandId)
                    putBoundedLocked(answeredAtMs, commandId, claimedAtMs)
                }
                deferred -> {
                    ackPendingById.remove(commandId)
                    putBoundedLocked(deferredAtMs, commandId, claimedAtMs)
                }
                appliedAckPending -> {
                    // Effect already ran; keep ackPendingById so fallback/redelivery retries the ack only.
                }
                else -> {
                    ackPendingById.remove(commandId)
                }
            }
            pruneExpiredLocked(nowMs)
        }
    }

    private fun finishResendAckClaim(
        commandId: String,
        claimedAtMs: Long,
        scope: PairingScope,
        acked: Boolean,
    ) {
        if (commandId.isBlank()) return
        synchronized(commandGateLock) {
            if (activeScope != scope) return
            val nowMs = monotonicClockMs()
            inFlightCommandIds.remove(commandId)
            if (acked) {
                ackPendingById.remove(commandId)
                putBoundedLocked(answeredAtMs, commandId, claimedAtMs)
            }
            pruneExpiredLocked(nowMs)
        }
    }

    private fun resetForUnpaired() {
        synchronized(commandGateLock) {
            activeScope = null
            newestLockCommandServerTs = null
            newestInternetCommandServerTs = null
            inFlightCommandIds.clear()
            ackPendingById.clear()
            answeredAtMs.clear()
            deferredAtMs.clear()
        }
    }

    private fun <V> putBoundedLocked(map: LinkedHashMap<String, V>, key: String, value: V) {
        map.remove(key)
        map[key] = value
        while (map.size > MAX_RECENT_COMMANDS) {
            val oldestKey = map.keys.firstOrNull() ?: break
            map.remove(oldestKey)
        }
    }

    private fun pruneExpiredLocked(nowMs: Long) {
        val answeredIt = answeredAtMs.entries.iterator()
        while (answeredIt.hasNext()) {
            val entry = answeredIt.next()
            if (nowMs - entry.value >= RECENT_COMMAND_TTL_MS || nowMs < entry.value) {
                answeredIt.remove()
            }
        }
        val deferredIt = deferredAtMs.entries.iterator()
        while (deferredIt.hasNext()) {
            val entry = deferredIt.next()
            if (nowMs - entry.value >= RECENT_COMMAND_TTL_MS || nowMs < entry.value) {
                deferredIt.remove()
            }
        }
        val pendingIt = ackPendingById.entries.iterator()
        while (pendingIt.hasNext()) {
            val entry = pendingIt.next()
            val age = nowMs - entry.value.claimedAtMs
            if (age >= ACK_PENDING_TTL_MS || age < 0L) {
                pendingIt.remove()
            }
        }
    }

    private fun parseServerTs(ts: String?): Instant? =
        ts?.trim()?.takeIf { it.isNotEmpty() }?.let { raw ->
            try {
                Instant.parse(raw)
            } catch (_: Exception) {
                null
            }
        }

    /** Whether one revoked answer is awaiting its confirming answer inside UnlinkPolicy's stale window. */
    fun revocationPending(): Boolean = unlinkPolicy.pendingSinceMs() != null

    /**
     * Issue #465: the shared answer path for **every** poll, and the reason it is shared.
     *
     * On a normally paired phone the WorkManager run is skipped while `LocationService` is up
     * (`IdleCadence.workerShouldPoll`), and the service makes its own `getCommandsWithCadence` call. When
     * the answer was read only here, the `401 device_revoked` went to the service's own failure handler
     * and the phone stayed locked — the bug this whole change exists to fix. Both callers now go through
     * this method.
     *
     * Returns true when the poll must stop because the phone is no longer linked.
     */
    suspend fun onPollAnswer(response: retrofit2.Response<List<DeviceCommandDto>>): Boolean =
        onPollAnswer(response, scope = null)

    private suspend fun onPollAnswer(
        response: retrofit2.Response<List<DeviceCommandDto>>,
        scope: PairingScope?,
    ): Boolean {
        if (scope != null && !isScopeCurrent(scope)) return true
        if (response.isSuccessful) {
            // A good answer proves the phone is still linked, so a half-confirmation is dropped.
            unlinkPolicy.onLinked()
            return false
        }
        // One definite signal, and only one: a network error, a 5xx or a plain 401 a refresh could fix
        // must never unlink a phone, so the decision reads the status and the body's error code.
        val body = runCatching { response.errorBody()?.string() }.getOrNull()
        val refused = consent.onReadRefused(response.code(), body)
        if (refused != null) {
            // While protection is off the parent's Unlock travels in the refusal itself. Each is acked as usual. The
            // caller still sees the 428, so its own pause handling and poll cadence stay as they are.
            dispatchAll(refused.releaseCommands, serverClock = null, scope = scope)
            return false
        }
        val code = DeviceRevoked.codeFromBody(body)
        if (!DeviceRevoked.isRevoked(response.code(), code)) return false
        if (scope != null && !isScopeCurrent(scope)) return true
        val previousRevokedAtMs = unlinkPolicy.pendingSinceMs()
        if (unlinkPolicy.onDeviceRevoked(System.currentTimeMillis())) {
            unlinker.unlink()
            if (settings.deviceId().isNullOrBlank()) unlinkPolicy.onUnlinkFinished()
            resetForUnpaired()
            return true
        }
        // Issue #1073: the first answer is not a confirmation, so ask again shortly. Without this the second
        // answer waits for the worker's ~15-minute clamp and the phone stays linked up to ~30 minutes.
        // Only a new first answer replaces the unique work: early repeats keep their original deadline,
        // while a first answer from the running follow-up itself still has a successor to confirm it.
        if (unlinkPolicy.pendingSinceMs() != previousRevokedAtMs) {
            WorkScheduler.pollCommandsSoon(context)
        }
        return true
    }

    /**
     * Issue #319: publishes an already-stored FCM token when [PushTokenUploadPolicy] says the
     * server does not have it yet. Never waits to hydrate a missing token (see
     * [hydrateMissingPushToken]), so commands never block on Play Services. The marker is only
     * advanced after the POST succeeds, so a 401/500/offline attempt is retried on the next poll
     * instead of being forgotten — the exact failure the old `onNewToken`-only path had no
     * recovery from.
     */
    suspend fun syncPushToken(deviceId: String, pushTokenHeader: String?) {
        val stored = settings.pushToken()?.takeIf { it.isNotBlank() } ?: return
        val serverHasToken = PushTokenUploadPolicy.serverHasToken(pushTokenHeader)
        if (!PushTokenUploadPolicy.shouldUpload(stored, settings.uploadedPushToken(), deviceId, serverHasToken)) return
        runCatching { api.postPushToken(deviceId, PushTokenDto(stored)) }
            .onSuccess { settings.recordUploadedPushToken(stored) }
            .onFailure { Log.w(TAG, "push token upload failed; retried on the next poll", it) }
    }

    /**
     * Issue #1054 (Ahmed 8179950083): hydrates a missing FCM token and uploads it **after**
     * commands have been dispatched so a phone without a push address never delays Lock/SOS.
     */
    suspend fun hydrateMissingPushToken(deviceId: String, pushTokenHeader: String?) {
        if (!settings.pushToken().isNullOrBlank()) return
        val hydrated = PushTokenHydrator.hydrateIfMissing(settings)?.takeIf { it.isNotBlank() } ?: return
        val serverHasToken = PushTokenUploadPolicy.serverHasToken(pushTokenHeader)
        if (!PushTokenUploadPolicy.shouldUpload(hydrated, settings.uploadedPushToken(), deviceId, serverHasToken)) return
        runCatching { api.postPushToken(deviceId, PushTokenDto(hydrated)) }
            .onSuccess { settings.recordUploadedPushToken(hydrated) }
            .onFailure { Log.w(TAG, "push token upload failed; retried on the next poll", it) }
    }

    companion object {
        private const val TAG: String = "CommandPoller"
        private const val RECENT_COMMAND_TTL_MS: Long = 90L * 1000L
        private const val ACK_PENDING_TTL_MS: Long = 10L * 60L * 1000L
        private const val MAX_RECENT_COMMANDS: Int = 256
    }
}

/** A failed fetch, including an old server with no channel header, restores stable. */
internal suspend fun <T> pollWithUpdateChannel(
    fetch: suspend () -> Response<T>,
    record: (useTest: Boolean) -> Unit,
): Response<T> {
    var useTest = false
    try {
        return fetch().also { response ->
            useTest = response.isSuccessful && response.headers()["X-OSRA-Update-Channel"] == "test"
        }
    } finally {
        record(useTest)
    }
}

/**
 * Issue #1054 (Ahmed 8179950083): shared post-response poll order for both [CommandPoller.pollOnce]
 * and `LocationService.pollCommandsOnce`. An already-stored push token uploads immediately, commands
 * run next without waiting for Firebase, and missing-token hydration runs last so a phone whose push
 * address never arrives never delays a Lock or SOS command.
 */
internal suspend fun runPollAfterResponse(
    syncStoredToken: suspend () -> Unit,
    dispatchCommands: suspend () -> Unit,
    hydrateMissingToken: suspend () -> Unit,
) {
    syncStoredToken()
    dispatchCommands()
    hydrateMissingToken()
}
