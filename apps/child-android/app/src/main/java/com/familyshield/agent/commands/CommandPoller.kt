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
import com.familyshield.agent.network.dto.PushTokenDto
import com.familyshield.agent.push.PushTokenHydrator
import com.familyshield.agent.push.PushTokenUploadPolicy
import com.familyshield.agent.update.ChildUpdateSchedule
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
    private val updateChannelPoll = Mutex()

    internal suspend fun fetchCommands(deviceId: String): Response<List<DeviceCommandDto>> {
        if (!BuildConfig.STAGING_UPDATE_ROUTING) return api.getCommandsWithCadence(deviceId)
        return updateChannelPoll.withLock {
            pollWithUpdateChannel({ api.getCommandsWithCadence(deviceId) }) { useTest ->
                if (settings.recordUpdateChannel(deviceId, useTest)) {
                    runCatching { ChildUpdateSchedule.channelChanged(context) }.onFailure {
                        Log.w(TAG, "could not schedule the staging update check")
                    }
                }
            }
        }
    }

    /** Fetches and dispatches pending commands; per-command failures are swallowed and logged. */
    suspend fun pollOnce() {
        if (!settings.isSignAndUploadAllowed()) return
        val deviceId = settings.deviceId()
            ?: return // NOTE: not paired yet — nothing to poll
        // Issue #383: the poll is where the server says whether it still holds this phone's token, so
        // the response is read before anything is uploaded. The cadence call keeps the headers; the
        // body is what the dispatcher needs.
        val response = fetchCommands(deviceId)
        val serverClock = ServerClock.from(response.headers())
        // Issue #465: a revoked device is not a transient failure to retry forever. The answer is read in
        // one place so both polls — this one and LocationService's — reach the same decision.
        if (onPollAnswer(response)) return
        if (!response.isSuccessful) throw retrofit2.HttpException(response)
        // Issue #319 + #1054 (Ahmed 8179950083): an already-stored token uploads right away;
        // missing-token hydration runs only after commands have been dispatched so a phone without
        // a push address never waits up to 5 s before running a Lock or SOS command.
        runPollAfterResponse(
            syncStoredToken = {
                syncPushToken(deviceId, response.headers()[PushTokenUploadPolicy.PUSH_TOKEN_HEADER])
            },
            dispatchCommands = {
                val commands = runnable(response.body().orEmpty())
                if (commands.isNotEmpty()) {
                    Log.i(TAG, CommandLogFormat.fetchLine("poller", response.code(), commands.map { it.type }))
                }
                dispatchAll(commands, serverClock)
            },
            // #287 part (b): the parent's current Lock decision, after the answer's commands (Ahmed 8249529190
            // point 1) and before optional hydration. A missing or older one changes nothing; a newer `unlocked`
            // lifts only the parent's manual Lock through the #2610 lift path; `locked` never locks on its own.
            applyLockDecision = {
                applyLockDecisionAnswer(deviceId, response.headers()[com.familyshield.agent.enforcement.LockDecisionApplier.HEADER], serverClock)
            },
            hydrateMissingToken = {
                hydrateMissingPushToken(deviceId, response.headers()[PushTokenUploadPolicy.PUSH_TOKEN_HEADER])
            },
        )
    }

    /**
     * #287 part (b): applies one successful answer's `X-Lock-Decision` to the phone — the one place both poll
     * callers ([pollOnce] and `LocationService.pollCommandsOnce`) reach through [runPollAfterResponse]. The pairing
     * that asked ([deviceId], noted before the request) is compared with the live one now; only the answer's own
     * server time ([serverClock], the HTTP `Date`) is used to reject a number that lies far ahead.
     */
    suspend fun applyLockDecisionAnswer(deviceId: String, headerValue: String?, serverClock: ServerClock?) {
        // Ahmed 8249529190 point 4: the pairing noted before the request is compared with the live one now.
        val stillLive = settings.deviceId() == deviceId
        runCatching {
            com.familyshield.agent.enforcement.LockDecisionApplier.onPollAnswer(
                context = context,
                deviceId = deviceId,
                headerValue = headerValue,
                serverTimeMs = serverClock?.now()?.toEpochMilli(),
                isLivePairing = { stillLive },
                liftManualLock = { dispatcher.liftManualLockForDecision() },
            )
        }.onFailure { Log.w(TAG, "lock decision answer not applied") }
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

    private suspend fun dispatchAll(commands: List<DeviceCommandDto>, serverClock: ServerClock?) {
        CommandBatchRunner.dispatchAll(
            commands = commands,
            dispatchOne = { command ->
                // NOTE: server payload values are untyped JSON; dispatcher takes strings.
                val payload = command.payload?.mapValues { (_, v) -> v.toString() } ?: emptyMap()
                dispatcher.dispatchAndAck(
                    command.type, payload, command.id,
                    issuedAtIso = command.ts, expiresAtIso = command.expiresAt, serverClock = serverClock,
                )
            },
            onFailure = { command, error ->
                Log.w(TAG, CommandLogFormat.dispatchFailureLine(command.type, error))
            },
        )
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
    suspend fun onPollAnswer(response: retrofit2.Response<List<DeviceCommandDto>>): Boolean {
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
            dispatchAll(refused.releaseCommands, serverClock = null)
            return false
        }
        val code = DeviceRevoked.codeFromBody(body)
        if (!DeviceRevoked.isRevoked(response.code(), code)) return false
        val previousRevokedAtMs = unlinkPolicy.pendingSinceMs()
        if (unlinkPolicy.onDeviceRevoked(System.currentTimeMillis())) {
            unlinker.unlink()
            if (settings.deviceId().isNullOrBlank()) unlinkPolicy.onUnlinkFinished()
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
 * run next without waiting for Firebase, then the answer's Lock decision is applied (#287 part (b):
 * the commands of an answer first, its field afterwards — Ahmed 8249529190 point 1), and
 * missing-token hydration runs last so a phone whose push address never arrives never delays a Lock
 * or SOS command.
 */
internal suspend fun runPollAfterResponse(
    syncStoredToken: suspend () -> Unit,
    dispatchCommands: suspend () -> Unit,
    applyLockDecision: suspend () -> Unit,
    hydrateMissingToken: suspend () -> Unit,
) {
    syncStoredToken()
    dispatchCommands()
    applyLockDecision()
    hydrateMissingToken()
}
