package com.familyshield.agent.commands

import android.Manifest
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.admin.DevicePolicyManager
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.os.Build
import android.provider.Settings
import android.util.Log
import androidx.core.app.NotificationCompat
import androidx.core.app.NotificationManagerCompat
import androidx.core.content.ContextCompat
import com.familyshield.agent.R
import com.familyshield.agent.data.AgentSettings
import com.familyshield.agent.data.ConsentState
import com.familyshield.agent.data.ProtectionEnd
import com.familyshield.agent.data.RuleRepository
import com.familyshield.agent.enforcement.UnlockRulesHoldPolicy
import com.familyshield.agent.network.ApiService
import com.familyshield.agent.network.dto.CommandAckDto
import com.familyshield.agent.security.EnforceabilityPolicy
import com.familyshield.agent.services.AccessibilityMonitorService
import com.familyshield.agent.services.LocateWakeLock
import com.familyshield.agent.services.LocationFixFetcher
import com.familyshield.agent.services.LocationService
import com.familyshield.agent.services.LocationStartPolicy
import com.familyshield.agent.services.PositionUploads
import com.familyshield.agent.sos.SosActivity
import dagger.hilt.android.qualifiers.ApplicationContext
import java.time.Instant
import javax.inject.Inject
import javax.inject.Singleton
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch

/**
 * Dispatches parent commands delivered over FCM: lock, unlock, ring, sos_clear,
 * rules_updated (forces a rule refresh), locate_now (immediate location ping),
 * pause_internet/resume_internet (Feature #11), bonus_time (Feature #10),
 * wind_down (Feature #22), show_reset_code (ADR-0031's family witness) and reset_pin (#1108).
 */
@Singleton
class CommandDispatcher @Inject constructor(
    @ApplicationContext private val context: Context,
    private val rules: RuleRepository,
    private val devicePolicyManager: DevicePolicyManager,
    private val consent: ConsentState,
    private val deviceAdmin: com.familyshield.agent.security.DeviceAdminManager,
    private val api: ApiService,
    private val settings: AgentSettings,
    private val parentPin: com.familyshield.agent.security.ParentPinStore,
    private val positions: PositionUploads,
) {
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Default)
    private val mainHandler = android.os.Handler(android.os.Looper.getMainLooper())
    private val unlockHoldSeq = java.util.concurrent.atomic.AtomicLong(0)
    private var windDownJob: Job? = null
    internal var beforeLockState: () -> Unit = {}
    private val ackSender = CommandAckSender(
        send = { commandId, ack ->
            settings.deviceId()?.let { deviceId ->
                api.ackCommand(deviceId = deviceId, commandId = commandId, body = ack)
            }
        },
        log = { message, _ -> Log.w(TAG, message) },
        infoLog = { message -> Log.i(TAG, message) },
        maxAttempts = 2,
    )

    /**
     * Executes the command [type] with its string [data] payload.
     *
     * [commandId] is the durable queue row (`DeviceCommand.id`) when the command came from a poll.
     * Issue #231: a command that runs is acked `ok` so `/commands/history` reaches `acked` instead
     * of staying `delivered`; what `ok` means per command is documented on [CommandAckPolicy], and
     * `locate_now` defers its ack to [LocationService], which is the only place that knows a fix
     * was obtained. A refused or throwing handler is acked `failed` with `detail.reason`.
     *
     * No durable row is left unaudited: an unknown type is `failed` with `unsupported_command`, an
     * unparseable minutes payload with `invalid_payload`, and `lock`/`pause` are `ok` only when
     * [EnforceabilityPolicy] finds a path that can actually show the screen. `unlock`/`resume` are
     * always `ok` and carry `detail.screen = dismissed|not_showing` instead (issue #233 review).
     */
    fun dispatch(type: String, data: Map<String, String>, commandId: String? = null, issuedAtIso: String? = null, expiresAtIso: String? = null) {
        val outcome = executeCommand(type, data, commandId, issuedAtIso, expiresAtIso, serverClock = null)
        reportOutcome(commandId, outcome)
    }

    sealed class DispatchAckStatus {
        /** Command effect ran and the server accepted its acknowledgement. */
        object Acked : DispatchAckStatus()

        /** Command effect ran and produced [ack], but sending the acknowledgement did not succeed. */
        data class AckPending(val ack: CommandAckDto) : DispatchAckStatus()

        /** Outcome was [CommandOutcome.Deferred] (e.g. `locate_now`, `show_reset_code`) or had no command id. */
        object DeferredOrUnacked : DispatchAckStatus()
    }

    /**
     * Runs only the synchronous local command effect and computes its acknowledgement payload
     * without network I/O. Allows [CommandPoller] to serialize `lock`/`unlock` freshness checks
     * through their synchronous local effect and pending-ack recording, releasing before any
     * network acknowledgement.
     */
    fun executeLocalForAck(
        type: String,
        data: Map<String, String>,
        commandId: String? = null,
        issuedAtIso: String? = null,
        expiresAtIso: String? = null,
        serverClock: ServerClock? = null,
        expectedDeviceId: String? = null,
        expectedGeneration: String? = null,
    ): CommandAckDto? {
        val outcome = executeCommand(type, data, commandId, issuedAtIso, expiresAtIso, serverClock, expectedDeviceId, expectedGeneration)
        val id = commandId?.takeIf { it.isNotBlank() } ?: return null
        return CommandAckPolicy.ackFor(id, outcome)
    }

    /**
     * #1305 Item 27: executes the command and awaits its ack inline so background pollers
     * (`CommandPoller`, `CommandPollWorker`, `PushWakeHandler`, `LocationService`) never finish
     * and yield their wake-lock before the HTTP `POST /ack` completes.
     *
     * Invokes [onApplied] immediately after [executeLocalForAck] returns and before [sendAck]
     * suspends, so callers can record `"applied, answer pending"` before a push-budget cancellation
     * can unwind during the ack HTTP call.
     */
    suspend fun dispatchAndAck(
        type: String,
        data: Map<String, String>,
        commandId: String? = null,
        issuedAtIso: String? = null,
        expiresAtIso: String? = null,
        serverClock: ServerClock? = null,
        onApplied: ((CommandAckDto?) -> Unit)? = null,
        expectedDeviceId: String? = null,
        expectedGeneration: String? = null,
    ): DispatchAckStatus {
        val ack = executeLocalForAck(type, data, commandId, issuedAtIso, expiresAtIso, serverClock, expectedDeviceId, expectedGeneration)
        val id = commandId?.takeIf { it.isNotBlank() }
        onApplied?.invoke(ack)
        if (id == null || ack == null) return DispatchAckStatus.DeferredOrUnacked
        return if (sendAck(id, ack, expectedDeviceId, expectedGeneration)) {
            DispatchAckStatus.Acked
        } else {
            DispatchAckStatus.AckPending(ack)
        }
    }

    /**
     * Sends an already-computed command acknowledgement without re-applying the command effect.
     * When [expectedDeviceId] or [expectedGeneration] is provided, checks before every attempt
     * (including retries) that the pairing has not changed so a stale pairing never sends an ack
     * under a newer pairing's device ID.
     */
    suspend fun sendAck(
        commandId: String,
        ack: CommandAckDto,
        expectedDeviceId: String? = null,
        expectedGeneration: String? = null,
    ): Boolean {
        if (expectedDeviceId == null && expectedGeneration == null) {
            if (settings.deviceId().isNullOrBlank()) return false
            return ackSender.sendOnce(commandId, ack)
        }
        val scopedSender = CommandAckSender(
            send = { id, body ->
                val targetDeviceId = expectedDeviceId ?: settings.deviceId() ?: return@CommandAckSender
                api.ackCommand(deviceId = targetDeviceId, commandId = id, body = body)
            },
            log = { message, _ -> Log.w(TAG, message) },
            infoLog = { message -> Log.i(TAG, message) },
            maxAttempts = 2,
            shouldSend = { isAckScopeCurrent(expectedDeviceId, expectedGeneration) },
        )
        return scopedSender.sendOnce(commandId, ack)
    }

    private suspend fun isAckScopeCurrent(expectedDeviceId: String?, expectedGeneration: String?): Boolean {
        if (!settings.isSignAndUploadAllowed()) return false
        val currentDeviceId = settings.deviceId()?.takeIf { it.isNotBlank() } ?: return false
        if (expectedDeviceId != null && currentDeviceId != expectedDeviceId) return false
        if (expectedGeneration != null) {
            val currentGen = settings.pairingGenerationSync()?.takeIf { it.isNotBlank() }
                ?: settings.enrollmentKey()?.takeIf { it.isNotBlank() }
                ?: currentDeviceId
            if (currentGen != expectedGeneration) return false
        }
        return true
    }

    private fun executeCommand(
        type: String,
        data: Map<String, String>,
        commandId: String?,
        issuedAtIso: String?,
        expiresAtIso: String?,
        serverClock: ServerClock?,
        expectedDeviceId: String? = null,
        expectedGeneration: String? = null,
    ): CommandOutcome {
        // An old Lock, ring or pause that arrives after the end must not act on a phone that has let go.
        if (!ProtectionEnd.mayRun(ended = consent.protectionEnd() != null, type = type)) {
            return CommandOutcome.Refused(REASON_PROTECTION_ENDED)
        }
        // ADR-0008 §3: consent lifecycle commands pause/resume the whole agent.
        if (consent.onCommand(type)) {
            if (consent.isPaused()) {
                windDownJob?.cancel(); windDownJob = null
                rules.setPausedInternet(false)
            } else {
                rules.refreshAsync()
            }
            return CommandOutcome.Applied()
        }
        if (type == "lock" || type == "unlock" || type == "resume") {
            val issuedAtMs = issuedAtIso?.let { runCatching { Instant.parse(it).toEpochMilli() }.getOrNull() }
            val commandDeviceId = expectedDeviceId ?: settings.deviceIdSync()
            val commandGeneration = expectedGeneration ?: settings.pairingGenerationSync()
            val samePairing = {
                commandDeviceId != null &&
                    settings.deviceIdSync() == commandDeviceId &&
                    settings.pairingGenerationSync() == commandGeneration
            }
            return CommandCompletionStore.execute(
                context,
                type,
                commandId,
                beforeAction = { commandId.isNullOrBlank() || samePairing() },
                afterAction = {
                    if (commandId.isNullOrBlank()) {
                        true
                    } else {
                        val currentPairing = samePairing()
                        if (!currentPairing && type == "lock") {
                            runCatching { clearManualOverlay() }
                                .onFailure { Log.w(TAG, "could not take back lock after pairing changed", it) }
                        }
                        currentPairing
                    }
                },
                action = {
                    CommandAckPolicy.outcomeOf(
                        { runHandler(type, data, commandId, issuedAtIso, expiresAtIso, serverClock) },
                        onFailure = { Log.w(TAG, "command '$type' failed", it) },
                    )
                },
                issuedAtMs = issuedAtMs,
            )
        }
        return CommandAckPolicy.outcomeOf(
            { runHandler(type, data, commandId, issuedAtIso, expiresAtIso, serverClock) },
            onFailure = { Log.w(TAG, "command '$type' failed", it) },
        )
    }

    /** Runs one handler and says what the ack should claim. Every outcome is acked or deferred. */
    private fun runHandler(
        type: String,
        data: Map<String, String>,
        commandId: String?,
        issuedAtIso: String?,
        expiresAtIso: String?,
        serverClock: ServerClock?,
    ): CommandOutcome =
        when (type) {
            "lock" -> lock(issuedAtIso)
            "unlock" -> unlock(issuedAtIso = issuedAtIso)
            // #1445 (Claude 7370842551): legacy `resume` clears any leftover manual overlay ONLY
            // and never lifts an active scheduled bedtime lock; only an explicit parent `unlock`
            // issued during tonight's bedtime window suppresses it. Full-screen `pause` was retired
            // by Bureau decision (#1454 item 5).
            "resume" -> resume(issuedAtIso)
            "ring" -> { ring(); CommandOutcome.Applied() }
            "sos_clear" -> { sosClear(); CommandOutcome.Applied() }
            "stop_ring" -> { Ringer.stop(context, RingPolicy.StopSource.PARENT_COMMAND); CommandOutcome.Applied() }
            // Issue #231: the refresh is accepted here, not awaited. refresh() has no failure signal
            // (it falls back to the cached set), so "ok" claims the request was taken up, not that
            // new rules arrived.
            // Issue #826: refreshing the store is not enough — the running filter keeps its old config
            // until it reloads, so a parent's new blocked list took 10+ minutes to land. The reload is
            // best-effort and comes after the refresh, so the filter reads the new set; a failed
            // refresh still reloads from whatever is cached.
            "rules_updated" -> {
                val actor = data["byName"]?.trim()?.takeIf { it.isNotEmpty() }
                com.familyshield.agent.ui.home.ChildHomeStore.clearPendingRequest(context)
                com.familyshield.agent.ui.home.ChildHomeStore.recordDecision(
                    context,
                    com.familyshield.agent.ui.home.ChildDecisionRecord(
                        kind = "rules_updated",
                        byName = actor,
                        timestampMs = System.currentTimeMillis(),
                        todayOnly = false,
                    ),
                )
                scope.launch {
                    val beforeRules = runCatching { rules.currentRules() }.getOrNull()
                    val beforeWebFilter = beforeRules?.webFilter
                    val beforeAppRules = beforeRules?.appRules.orEmpty()
                    var afterWebFilter: com.familyshield.agent.network.dto.WebFilterRuleDto? = null
                    var afterAppRules: List<com.familyshield.agent.network.dto.AppRuleDto> = emptyList()
                    val failed = refreshThenReload(
                        refresh = {
                            val refreshed = rules.refresh()
                            afterWebFilter = refreshed?.webFilter
                            afterAppRules = refreshed?.appRules.orEmpty()
                        },
                        // #848 (Kimi): a rule edit must not revive a filter that is not running — that
                        // would also undo a paused state or a consent the child has not given yet. The
                        // refresh still lands; the next start applies it.
                        reload = { com.familyshield.agent.vpn.FilterVpnService.reload(context, startIfStopped = false) },
                    )
                    // #826 happened because the parent's change was live nowhere and nothing said so.
                    // A failed step is logged rather than swallowed.
                    for (stage in failed) Log.w(TAG, "rules_updated: $stage failed; the change may not be live yet")
                    // #1224 + #1439: briefly switch an active MODE_DNS tunnel through MODE_SINKHOLE_ALL (~1 s)
                    // when a domain, category, or app-derived domain is newly blocked so open TCP/QUIC tabs drop;
                    // when an app or domain is unblocked without a new block, re-establish MODE_DNS in place so
                    // OS/browser resolvers drop cached 0.0.0.0 sinkhole entries immediately.
                    if ("refresh" !in failed) {
                        val resetTriggered = runCatching {
                            com.familyshield.agent.vpn.WebFilterConnectionReset.resetIfNeeded(
                                context = context,
                                rules = rules,
                                consent = consent,
                                before = beforeWebFilter,
                                after = afterWebFilter,
                                beforeAppRules = beforeAppRules,
                                afterAppRules = afterAppRules,
                            )
                        }.onFailure { Log.w(TAG, "rules_updated: brief tunnel reset failed", it) }.getOrDefault(false)
                        if (!resetTriggered &&
                            com.familyshield.agent.vpn.WebFilterConnectionReset.hasRemovedBlockedDomains(
                                before = beforeWebFilter,
                                after = afterWebFilter,
                                beforeAppRules = beforeAppRules,
                                afterAppRules = afterAppRules,
                            )
                        ) {
                            com.familyshield.agent.vpn.FilterVpnService.flushDnsCache(context)
                        }
                    }
                }
                CommandOutcome.Applied()
            }
            // Issue #231: starting the service is not a fix — LocationService acks once it has one.
            "locate_now" -> locateNow(commandId)
            // Feature #11: pause the internet — block everything except alwaysAllowedApps and
            // keep the overlay up until resume_internet arrives.
            "pause_internet" -> {
                val actor = data["byName"]?.trim()?.takeIf { it.isNotEmpty() }
                com.familyshield.agent.ui.home.ChildHomeStore.recordDecision(
                    context,
                    com.familyshield.agent.ui.home.ChildDecisionRecord(
                        kind = "pause_internet",
                        byName = actor,
                        timestampMs = System.currentTimeMillis(),
                        todayOnly = true,
                    ),
                )
                pauseInternet()
            }
            "resume_internet" -> {
                val actor = data["byName"]?.trim()?.takeIf { it.isNotEmpty() }
                com.familyshield.agent.ui.home.ChildHomeStore.recordDecision(
                    context,
                    com.familyshield.agent.ui.home.ChildDecisionRecord(
                        kind = "resume_internet",
                        byName = actor,
                        timestampMs = System.currentTimeMillis(),
                        todayOnly = true,
                    ),
                )
                resumeInternet()
                CommandOutcome.Applied()
            }
            // Feature #10: grant N extra screen-time minutes for today only.
            // #1305 Item 27 (F2): POST /controls/children/:id/bonus bumps `rulesVersion`, so trigger
            // an immediate rules refresh alongside the local grant so `appliedRulesVersion` catches up
            // and the parent's "The phone hasn't picked this change up yet" banner clears right away.
            "bonus_time" -> dispatchMinutes(data) { mins ->
                rules.addBonusMinutes(mins)
                rules.refreshAsync()
                val actor = data["byName"]?.trim()?.takeIf { it.isNotEmpty() }
                com.familyshield.agent.ui.home.ChildHomeStore.clearPendingRequest(context)
                com.familyshield.agent.ui.request.AskParentActivity.clearPendingRequest(context)
                com.familyshield.agent.enforcement.RequestDecisionNotifier.notifyTimeGranted(mins)
                com.familyshield.agent.ui.home.ChildHomeStore.recordDecision(
                    context,
                    com.familyshield.agent.ui.home.ChildDecisionRecord(
                        kind = "bonus_time",
                        minutes = mins,
                        byName = actor,
                        timestampMs = System.currentTimeMillis(),
                        todayOnly = true,
                    ),
                )
            }
            // Feature #22: warn, then lock after N minutes. Issue #231: the ack claims the warning
            // is posted and the timer armed, not that the lock has fired — the parent asked for the
            // warning, and waiting minutes for the timer would leave the row `delivered` meanwhile.
            "wind_down" -> dispatchMinutes(data) { mins ->
                com.familyshield.agent.ui.home.ChildHomeStore.setWindDownUntil(
                    context,
                    System.currentTimeMillis() + mins.toLong() * 60_000L,
                )
                windDown(mins)
            }
            // ADR-0031: the family witness. Deferred, not acked at display: see [showResetCode].
            "show_reset_code" -> showResetCode(data, commandId)
            // #1108: the parent reset the PIN from the parent app. The payload is the API-derived hash and is
            // never logged; see [ResetPinCommand].
            ResetPinCommand.TYPE -> ResetPinCommand.apply(
                data = data,
                commandId = commandId,
                issuedAtIso = issuedAtIso,
                expiresAtIso = expiresAtIso,
                now = serverClock?.now() ?: Instant.now(),
                store = { hash, id, issuedAtMs ->
                    parentPin.setPrehashed(hash, id, issuedAtMs) { !settings.deviceIdSync().isNullOrBlank() }
                },
                onStored = ::postPinResetNotification,
            )
            // Issue #231 review: a type this agent does not know must not stay `delivered` forever.
            // `unsupported_command` lets the parent say "update OSRA on the child's phone".
            else -> {
                Log.w(TAG, "refusing unknown command type '$type'")
                unknownTypeOutcome()
            }
        }

    /**
     * Parses and validates the minutes payload: tolerates "30" and "30.0" (the poll worker
     * stringifies JSON numbers), clamps to 1..240, and refuses an unparseable value with
     * [invalidMinutesOutcome] instead of leaving the row unaudited.
     */
    private fun dispatchMinutes(data: Map<String, String>, action: (Int) -> Unit): CommandOutcome {
        val raw = data["minutes"]
        val minutes = parseMinutes(raw)
        if (minutes == null) {
            Log.w(TAG, "refusing command: invalid minutes payload '$raw' (expected 1..240)")
            return invalidMinutesOutcome()
        }
        action(minutes)
        return CommandOutcome.Applied()
    }

    /**
     * ADR-0031: show the 8-digit family-witness code, and keep it clearable.
     *
     * - **Empty payload** is the API's withdrawal (`clearResetCodePayloads` writes `payload = {}`):
     *   clear the notice if it is the same command row, cancel its notification and ack `ok` with
     *   `screen=withdrawn`. This is why the row is *not* acked at display: an ack clears the payload,
     *   and then there is no redelivery left to carry the withdrawal.
     * - **Malformed or expired payload** is a `failed` ack with the parser's reason; nothing is
     *   shown. Acking clears a credential that could not be used anyway.
     * - **Valid payload with nothing that can show it** — overlay app-op off, accessibility unbound
     *   and notifications disabled — is refused `reset_code_screen_unavailable` instead of leaving a
     *   silent row. The overlay or the bound accessibility service is what exempts the
     *   `startActivity` below from Android's background-activity-launch rule, exactly as for
     *   [lock]/[pause]; a notification needs no such exemption and covers a locked phone, so it counts
     *   as a way to show the code.
     * - **Valid payload** enters [ResetCodeState], a code-less notification is posted when
     *   notifications are allowed, and [ResetCodeActivity] is started when a background launch is
     *   allowed; the outcome is [CommandOutcome.Deferred] and the notice acks when it ends.
     *
     * The payload is never logged: it is the only place the plaintext code exists on this device.
     */
    private fun showResetCode(data: Map<String, String>, commandId: String?): CommandOutcome {
        val canLaunch = Settings.canDrawOverlays(context) || AccessibilityMonitorService.isRunning
        val canNotify = NotificationManagerCompat.from(context).areNotificationsEnabled()
        return when (val decision = ResetCodePolicy.decide(data, commandId, Instant.now(), canShowScreen = canLaunch || canNotify)) {
            is ResetCodeDecision.Refuse -> {
                Log.w(TAG, "show_reset_code refused: ${decision.reason}")
                CommandOutcome.Refused(decision.reason)
            }
            is ResetCodeDecision.Withdraw -> {
                ResetCodeState.clearIfCommand(decision.commandId)?.let { cancelResetCodeNotification() }
                CommandOutcome.Applied(ResetCodePolicy.ackDetail(ResetCodeEnd.WITHDRAWN))
            }
            is ResetCodeDecision.Show -> {
                val previous = ResetCodeState.show(decision.notice)
                if (previous != null && previous.commandId != decision.notice.commandId) {
                    // Only one code is on screen. The replaced row is acked so it does not sit
                    // delivered; acking also clears its plaintext, which nothing is showing now.
                    reportOutcome(previous.commandId, CommandOutcome.Applied(ResetCodePolicy.ackDetail(ResetCodeEnd.SUPERSEDED)))
                }
                // The notification never carries the code, so it may sit on the lock screen: it is
                // what a child sees on a locked phone, and the only way in when no background launch
                // is allowed.
                if (canNotify) postResetCodeNotification(decision.notice)
                if (canLaunch) {
                    context.startActivity(
                        Intent(context, ResetCodeActivity::class.java)
                            .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK),
                    )
                }
                CommandOutcome.Deferred
            }
        }
    }

    /** ADR-0031: "a code for your parent is waiting". Never the code itself. */
    private fun postResetCodeNotification(notice: ResetCodeNotice) {
        runCatching {
            val nm = context.getSystemService(NotificationManager::class.java) ?: return@runCatching
            nm.createNotificationChannel(
                NotificationChannel(
                    CHANNEL_COMMANDS,
                    context.getString(R.string.notification_channel_commands),
                    NotificationManager.IMPORTANCE_HIGH,
                ),
            )
            val open = PendingIntent.getActivity(
                context,
                RESET_CODE_NOTIFICATION_ID,
                Intent(context, ResetCodeActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK),
                PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
            )
            val notification = NotificationCompat.Builder(context, CHANNEL_COMMANDS)
                .setSmallIcon(R.drawable.ic_stat_osra)
                .setContentTitle(context.getString(R.string.reset_code_title))
                .setContentText(context.getString(R.string.reset_code_notification_text))
                .setPriority(NotificationCompat.PRIORITY_HIGH)
                .setCategory(NotificationCompat.CATEGORY_REMINDER)
                .setContentIntent(open)
                .setAutoCancel(true)
                .setOnlyAlertOnce(true) // the 120-second redelivery re-posts the same notification quietly
                .setTimeoutAfter(ResetCodePolicy.remaining(notice.expiresAt, Instant.now()).toMillis())
                .build()
            nm.notify(RESET_CODE_NOTIFICATION_ID, notification)
        }
    }

    /** #1108: tells the child, openly, that the PIN changed. It names no PIN and offers no way to choose one. */
    private fun postPinResetNotification() {
        val nm = context.getSystemService(NotificationManager::class.java) ?: return
        nm.createNotificationChannel(
            NotificationChannel(
                CHANNEL_COMMANDS,
                context.getString(R.string.notification_channel_commands),
                NotificationManager.IMPORTANCE_HIGH,
            ),
        )
        nm.notify(
            PIN_RESET_NOTIFICATION_ID,
            NotificationCompat.Builder(context, CHANNEL_COMMANDS)
                .setSmallIcon(R.drawable.ic_stat_osra)
                .setContentTitle(context.getString(R.string.pin_reset_notice))
                .setPriority(NotificationCompat.PRIORITY_HIGH)
                .setCategory(NotificationCompat.CATEGORY_STATUS)
                .setAutoCancel(true)
                .build(),
        )
    }

    private fun cancelResetCodeNotification() {
        runCatching { NotificationManagerCompat.from(context).cancel(RESET_CODE_NOTIFICATION_ID) }
    }

    /** Sends at most one ack for [outcome]; a blank id (the FCM path) has no durable row. */
    private fun reportOutcome(commandId: String?, outcome: CommandOutcome) {
        val id = commandId?.takeIf { it.isNotBlank() } ?: return
        val ack = CommandAckPolicy.ackFor(id, outcome) ?: return
        scope.launch { ackSender.sendOnce(id, ack) }
    }

    /**
     * Issue #231: the deferred `locate_now` ack. Called by [LocationService] once it has (or has
     * not) obtained a fix, so `ok` means "the parent can see where the child is", not "the service
     * was asked to start". [uploaded] is [LocationService.flushPings]'s result: a fix that only sits
     * in the phone's buffer is not observable, so no ack is sent and the row is re-offered at 120 s.
     */
    fun ackLocateNow(
        commandId: String?,
        fix: LocateFix?,
        uploaded: Boolean,
        locationServicesEnabled: Boolean = true,
    ) {
        val id = commandId?.takeIf { it.isNotBlank() } ?: return
        val ack = CommandAckPolicy.locateAck(id, fix, uploaded, locationServicesEnabled) ?: return
        scope.launch { ackSender.sendOnce(id, ack) }
    }

    /**
     * ADR-0031: the deferred `show_reset_code` ack, sent by [ResetCodeActivity] when the notice ends.
     * Same shape as [ackLocateNow]: `ok` means the notice was on screen, `detail.screen` how it ended
     * (`expired`, `dismissed`). `superseded` is acked here by [showResetCode] instead, because it is
     * the dispatcher — not the screen — that replaces one code with another.
     */
    fun ackResetCode(commandId: String?, end: ResetCodeEnd) {
        reportOutcome(commandId, CommandOutcome.Applied(ResetCodePolicy.ackDetail(end)))
    }

    /**
     * Locks the device immediately when device owner, otherwise shows the full-screen overlay.
     *
     * Issue #231 review D1: `startActivity` does not fail when the OS blocks a background launch, so
     * the ack is decided by [EnforceabilityPolicy] from the paths that can actually lock, not by the
     * handler returning. `LockState` is written first in every case — including a refusal — so the
     * lock lands the moment the parent turns the accessibility service on, which is what makes the
     * screen hold (#389 review).
     */
    /**
     * #830: posts one `lock_period` activity row (start, end, attempts, mode). A period left open by a
     * process death is posted with no end time rather than dropped. Failures are best effort: the lock
     * itself must never depend on reporting.
     */
    private fun reportLockPeriod(period: com.familyshield.agent.enforcement.LockPeriodTracker.Period?) {
        if (period == null) return
        val payload = com.familyshield.agent.enforcement.LockPeriodTracker.payload(period)
        val consentPeriod = settings.consentPeriodSync()
        scope.launch {
            val deviceId = settings.deviceId() ?: return@launch
            runCatching {
                api.postActivityEvents(
                    deviceId,
                    com.familyshield.agent.network.dto.ActivityEventBatchDto(
                        events = listOf(
                            com.familyshield.agent.network.dto.ActivityEventDto(
                                type = "lock_period",
                                payload = payload,
                                consentPeriod = consentPeriod,
                            ),
                        ),
                    ),
                )
            }
        }
    }

    private fun lock(issuedAtIso: String? = null): CommandOutcome {
        // #2610 F: a newer Lock is the parent's newer word over any held Unlock completion (Codex 8261322483 point 2).
        unlockHoldSeq.incrementAndGet()
        UnlockRulesHoldPolicy.cancel()
        // ADR-0010: a real screen lock when admin/owner permits it; the overlay stays up either way
        // so the child sees the "locked by your parent" screen and cannot swipe back to their apps.
        beforeLockState()
        // #1085: the server issue time is kept with the lock, so an Unlock older than this Lock lifts nothing.
        com.familyshield.agent.enforcement.LockState.set(
            context,
            LockActivity.MODE_LOCKED,
            issuedAtMs = commandIssuedAtMs(issuedAtIso),
        )
        reportLockPeriod(com.familyshield.agent.enforcement.LockPeriodTracker.start(context, LockActivity.MODE_LOCKED))
        val adminLocked = deviceAdmin.lockNow()
        val outcome = EnforceabilityPolicy.lockOutcome(
            canOverlay = Settings.canDrawOverlays(context),
            accessibilityRunning = AccessibilityMonitorService.isRunning,
            adminLocked = adminLocked,
        )
        // Best effort in the refused case too: if the policy is wrong about the OS, the attempt costs
        // nothing and the persisted LockState still applies when a grant returns.
        context.startActivity(
            Intent(context, LockActivity::class.java)
                .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                .putExtra(LockActivity.EXTRA_MODE, LockActivity.MODE_LOCKED),
        )
        // Issue #1183 after-test follow-up (gated behind LockForceCloseFlags.enabled, Lock only):
        // best-effort background process cleanup + honest ack detail after LockActivity takes foreground.
        val closeDetail = com.familyshield.agent.enforcement.LockAppCloser.closeForLock(
            context = context,
            rules = rules,
            devicePolicyManager = devicePolicyManager,
        )
        return com.familyshield.agent.enforcement.LockForceClosePolicy.mergeAckDetail(outcome, closeDetail)
    }

    /**
     * Dismisses the overlay via [LockActivity] and cancels any pending wind-down. `resume` shares
     * this call so any leftover lock overlay is dismissed cleanly.
     *
     * Issue #233 review (F1/F2): `LockState` is cleared first, then the outcome depends on whether
     * [LockActivity] is on screen. When it is, our own visible window is what lets Android start the
     * activity from the background (`BAL_ALLOW_VISIBLE_WINDOW`), even with overlay and accessibility
     * off — so the launch happens and the screen goes away. When it is not, there is nothing to take
     * down and a blind launch would only create the blocked activity record whose replayed
     * `MODE_UNLOCK` finished a later `lock` (F2), so no launch is made. Either way the ack is `ok`
     * with `detail.screen = dismissed|not_showing`: a refusal here fired exactly when the unlock had
     * worked, telling the parent the phone was still covered.
     */
    private fun unlock(issuedAtIso: String? = null): CommandOutcome {
        // #1085: an Unlock older than the manual Lock stored now lifts nothing; a newer Lock stands.
        if (!unlockMayLift(issuedAtIso)) return CommandOutcome.Refused(CommandAckPolicy.REASON_UNLOCK_OLDER_THAN_LOCK)
        // #1445 + osra-security#118: suppress tonight's bedtime lock ONLY for an explicit `unlock`
        // whose server issue timestamp (`ts`) falls inside the same active bedtime window.
        // One read of the cached rules for the readiness flag and the decision, so both describe the same sample.
        val cachedRules = rules.cachedRules()
        val rulesReady = cachedRules != null
        val handledAt = java.time.ZonedDateTime.now()
        val windowId = com.familyshield.agent.enforcement.BedtimeLockPolicy.bedtimeWindowToSuppressOnUnlock(
            ruleSet = cachedRules,
            commandType = "unlock",
            issuedAtIso = issuedAtIso,
            handledAt = handledAt,
        )
        windowId?.let { windowId ->
            com.familyshield.agent.enforcement.BedtimeLockOverrideStore.suppress(context, windowId)
        }
        // Booleans only, no command data: was the command handled (a refusal is logged above), were rules ready,
        // did the two instants resolve to the same active window — separates a refused command, a missed
        // suppression and a wrong first screen (Codex 8253967797 point 3). A missing cache is not kept for later:
        // late rules stay out of this change (lead 8254016351 point 3).
        Log.i(TAG, "unlock decision rulesReady=$rulesReady sameWindow=${windowId != null}")
        // #2610 F (lead 8259396986, 31 Dec 20:19): with no rules cached yet, closing the page at once shows the
        // screen behind it (OSRA's own "My day") until the rules arrive and the bedtime page is raised. Keep the
        // Lock page up until the rules are read — [UnlockRulesHoldPolicy.HOLD_MS] — then the page still in front
        // re-reads the stored state in place (bedtime redraws it; nothing holding finishes it). No late
        // suppression: the decision above stays the one from the rules cached when the unlock was handled.
        if (UnlockRulesHoldPolicy.hold(rulesReady, LockActivity.isShowing)) return holdLockPageUntilRulesRead()
        return clearManualOverlay()
    }

    /**
     * #2610 F: the manual Lock is lifted now (state cleared, its period ended) but the shown Lock page is kept
     * until the rules are read, so the child never sees the screen behind it for a moment before bedtime.
     * Bounded by [UnlockRulesHoldPolicy.HOLD_MS] from the Unlock; the completion ([completeHeldUnlock]) acts in
     * place on the page still in front only — nothing is launched, no task is brought to the front.
     */
    private fun holdLockPageUntilRulesRead(): CommandOutcome {
        // Codex 8261322483 point 2: one token per accepted lift/clear; a newer Unlock, a newer Lock or another
        // lift increments it, so only the newest hold can complete. Two held Unlocks give one completion.
        val token = unlockHoldSeq.incrementAndGet()
        val startedAtMs = android.os.SystemClock.elapsedRealtime()
        UnlockRulesHoldPolicy.begin(token, startedAtMs)
        releaseManualLockState()
        scope.launch {
            var rulesRead = false
            var evaluationFailed = false
            var ruleMode: String? = null
            while (android.os.SystemClock.elapsedRealtime() - startedAtMs < UnlockRulesHoldPolicy.HOLD_MS) {
                if (rules.cachedRules() != null) {
                    rulesRead = true
                    val mode = runCatching {
                        com.familyshield.agent.enforcement.BedtimeLockOverrideStore.ruleModeWithoutManualLock(
                            context = context, rules = rules, settings = settings, consent = consent,
                        )
                    }
                    evaluationFailed = mode.isFailure
                    ruleMode = mode.getOrNull()
                    break
                }
                delay(25L)
            }
            val waitMs = android.os.SystemClock.elapsedRealtime() - startedAtMs
            val modeWord = UnlockRulesHoldPolicy.modeWord(rulesRead, ruleMode, evaluationFailed)
            mainHandler.post { completeHeldUnlock(token, rulesRead, modeWord, waitMs) }
        }
        return EnforceabilityPolicy.unlockHeldOutcome()
    }

    /**
     * Main thread: completes one held Unlock **in place** on the page still in front (Codex 8261322483 points 1–4).
     * A stale token (a newer Unlock, a newer Lock, a lift that already cleared the state) does nothing; a newer
     * stored Lock keeps the page; otherwise [LockActivity.refreshHeldPage] re-reads the stored state on the resumed
     * page only — bedtime redraws the same page, nothing holding finishes it. No launch, no task to the front, no
     * keyguard dismissal. Fixed words only in the log: waitMs is the worker wait from the Unlock until the
     * completion was posted — it is not the visible page time, which is measured on the A33 from the Unlock to the
     * visible change (Codex 8261650346).
     */
    private fun completeHeldUnlock(token: Long, rulesRead: Boolean, modeWord: String, waitMs: Long) {
        UnlockRulesHoldPolicy.complete(token)
        if (unlockHoldSeq.get() != token) return
        if (UnlockRulesHoldPolicy.pageStays(com.familyshield.agent.enforcement.LockState.mode(context) == LockActivity.MODE_LOCKED)) return
        val acted = runCatching { LockActivity.refreshHeldPage() }.getOrDefault(false)
        if (acted) Log.i(TAG, "unlock hold rulesRead=$rulesRead ruleMode=$modeWord waitMs=$waitMs")
    }

    /** #1445 (Claude 7370842551): ends a manual Pause without suppressing an active bedtime lock. */
    private fun resume(issuedAtIso: String? = null): CommandOutcome {
        // #1085: the same rule as an Unlock: one issued before the stored Lock lifts nothing.
        if (!unlockMayLift(issuedAtIso)) return CommandOutcome.Refused(CommandAckPolicy.REASON_UNLOCK_OLDER_THAN_LOCK)
        return clearManualOverlay()
    }

    /**
     * #1085: whether this Unlock/Resume may lift the stored manual Lock. Only a clear, newer answer lifts: one the
     * server issued before the stored Lock lifts nothing (see [com.familyshield.agent.enforcement.LockRebindSettlePolicy.unlockLifts]).
     * Unknown times keep the old rule.
     */
    private fun unlockMayLift(issuedAtIso: String?): Boolean {
        val lockIssued = com.familyshield.agent.enforcement.LockState.issuedAtMs(context)
        if (com.familyshield.agent.enforcement.LockRebindSettlePolicy.unlockLifts(lockIssued, commandIssuedAtMs(issuedAtIso))) return true
        Log.i(TAG, "unlock refused older_than_lock=true")
        return false
    }

    /** The server issue time of a command (`ts`), in epoch millis, or null when absent or unreadable. */
    private fun commandIssuedAtMs(issuedAtIso: String?): Long? =
        issuedAtIso?.trim()?.takeIf { it.isNotEmpty() }?.let {
            runCatching { java.time.Instant.parse(it).toEpochMilli() }.getOrNull()
        }

    private fun clearManualOverlay(): CommandOutcome {
        // #2610 F: any lift that clears the state supersedes a held Unlock completion (one effective completion).
        unlockHoldSeq.incrementAndGet()
        UnlockRulesHoldPolicy.cancel()
        releaseManualLockState()
        val showing = LockActivity.isShowing
        if (showing) dismissLockPage()
        return EnforceabilityPolicy.unlockOutcome(lockScreenShowing = showing)
    }

    /** The state half of lifting the manual Lock: wind-down cancelled, LockState cleared, its period ended. */
    private fun releaseManualLockState() {
        windDownJob?.cancel()
        windDownJob = null
        com.familyshield.agent.ui.home.ChildHomeStore.clearWindDown(context)
        com.familyshield.agent.enforcement.LockState.clear(context)
        reportLockPeriod(com.familyshield.agent.enforcement.LockPeriodTracker.end(context))
    }

    /** Takes the shown Lock page down the way an Unlock does. */
    private fun dismissLockPage() {
        context.startActivity(
            Intent(context, LockActivity::class.java)
                .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                .putExtra(LockActivity.EXTRA_MODE, LockActivity.MODE_UNLOCK),
        )
    }

    /**
     * The server said that protection has ended: let go of everything this phone holds. Bedtime, limits, blocked apps
     * and the web filter are already off through [ConsentState.isPaused]. What stays on without this is the parent's
     * own Lock, the paused internet and a running ring. After a final end the app gives up its removal protection too.
     * Safe to run again on a phone that already let go.
     */
    fun releaseForProtectionEnd(kind: ProtectionEnd.Kind) {
        runCatching { clearManualOverlay() }.onFailure { Log.w(TAG, "lock not released", it) }
        runCatching {
            if (rules.isInternetPaused() ||
                com.familyshield.agent.vpn.FilterVpnService.tunnelMode == com.familyshield.agent.vpn.FilterVpnService.MODE_SINKHOLE_ALL
            ) {
                resumeInternet()
            }
        }.onFailure { Log.w(TAG, "internet not released", it) }
        runCatching { if (Ringer.isRinging) Ringer.stop(context, RingPolicy.StopSource.PARENT_COMMAND) }
            .onFailure { Log.w(TAG, "ring not stopped", it) }
        runCatching { rules.recheckOpenScreens() }.onFailure { Log.w(TAG, "open screens not rechecked", it) }
        if (kind == ProtectionEnd.Kind.FINAL) {
            runCatching { if (deviceAdmin.isAdminActive()) deviceAdmin.removeAdmin() }
                .onFailure { Log.w(TAG, "removal protection not released", it) }
        }
    }

    /**
     * Enables pause-the-internet (Feature #11, updated for #1183): network-only pause.
     *
     * The VPN sinkhole (`MODE_SINKHOLE_ALL`) takes the default route and drops every packet that
     * is not from an always-allowed app, while offline apps stay open and usable (no app block in
     * [RuleEngine] and no full-screen [LockActivity] overlay). A non-blocking ongoing notification
     * informs the child that internet is paused until [resumeInternet] clears it.
     *
     * Issue #231 review D2: without the consent the sinkhole cannot stop packets, so `ok` would be
     * false (measured: `ping 8.8.8.8` still answered after an acked pause). The refusal is
     * [EnforceabilityPolicy.REASON_WEB_FILTER_NOT_SET_UP]; the paused state is persisted anyway so
     * the pause applies once the filter is set up.
     *
     * "Set up" is the stored consent **and** the OS still allowing the tunnel
     * ([com.familyshield.agent.vpn.FilterVpnService.isPrepared]): `VpnState.isEnabled` is only ever
     * set true, so a consent revoked in Settings would otherwise leave the flag saying yes while
     * `FilterVpnService.start` silently returns and no packet is dropped.
     */
    private fun pauseInternet(): CommandOutcome {
        rules.setPausedInternet(true)
        reportLockPeriod(com.familyshield.agent.enforcement.LockPeriodTracker.start(context, LockActivity.MODE_PAUSED_INTERNET))
        val webFilterSetUp = com.familyshield.agent.vpn.VpnState.isEnabled(context) &&
            com.familyshield.agent.vpn.FilterVpnService.isPrepared(context)
        if (webFilterSetUp) {
            runCatching { com.familyshield.agent.vpn.FilterVpnService.start(context, com.familyshield.agent.vpn.FilterVpnService.MODE_SINKHOLE_ALL) }
        }
        // Issue #234 review: `isRunning` only says the service object exists — `onCreate` sets it
        // before `establish()`, and it stays true when `establish()` returns null. Wait for the mode
        // of a tunnel that is actually established instead.
        val tunnelRunning = webFilterSetUp &&
            com.familyshield.agent.security.EnforceabilityPolicy.awaitFilterRunning(
                isRunning = {
                    com.familyshield.agent.security.EnforceabilityPolicy.isSinkholeEstablished(
                        com.familyshield.agent.vpn.FilterVpnService.tunnelMode,
                        com.familyshield.agent.vpn.FilterVpnService.MODE_SINKHOLE_ALL,
                    )
                },
            )
        postPausedInternetNotification()
        return EnforceabilityPolicy.pauseInternetOutcome(webFilterSetUp, tunnelRunning)
    }

    /** Clears network-only pause-the-internet (#1183), restores DNS mode, and cancels the notice. */
    private fun resumeInternet() {
        rules.setPausedInternet(false)
        cancelPausedInternetNotification(context)
        // Hydrogen's #836 blocker: `unlock()` closes the lock period, but this path (resume_internet)
        // cleared the state and never reported it, leaving a `paused_internet` period open until the
        // next lock command. Close and report it here too.
        reportLockPeriod(com.familyshield.agent.enforcement.LockPeriodTracker.end(context))
        if (com.familyshield.agent.vpn.VpnState.isEnabled(context)) {
            runCatching { com.familyshield.agent.vpn.FilterVpnService.start(context, com.familyshield.agent.vpn.FilterVpnService.MODE_DNS) }
        }
        // #1183 / #1240 B2: if an upgraded build still held retired MODE_PAUSED_INTERNET in
        // LockState, clear and dismiss it — without ever touching an independent MODE_LOCKED/PAUSED lock.
        if (com.familyshield.agent.enforcement.LockState.clearLegacyPausedOverlay(context)) {
            context.startActivity(
                Intent(context, LockActivity::class.java)
                    .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                    .putExtra(LockActivity.EXTRA_MODE, LockActivity.MODE_DISMISS),
            )
        }
    }

    /** Issue #1183: non-blocking ongoing notice while internet is paused (replaces full-screen overlay). */
    private fun postPausedInternetNotification() {
        runCatching {
            val nm = context.getSystemService(NotificationManager::class.java) ?: return
            nm.createNotificationChannel(
                NotificationChannel(
                    CHANNEL_COMMANDS,
                    context.getString(R.string.notification_channel_commands),
                    NotificationManager.IMPORTANCE_HIGH,
                ),
            )
            val notification = NotificationCompat.Builder(context, CHANNEL_COMMANDS)
                .setSmallIcon(R.drawable.ic_stat_osra)
                .setContentTitle(context.getString(R.string.lock_paused_internet_title))
                .setContentText(context.getString(R.string.notification_paused_internet_body))
                // Closed, the notice cuts the sentence after one line; opened, it shows all of it.
                .setStyle(NotificationCompat.BigTextStyle().bigText(context.getString(R.string.notification_paused_internet_body)))
                .setPriority(NotificationCompat.PRIORITY_DEFAULT)
                .setCategory(NotificationCompat.CATEGORY_STATUS)
                .setOngoing(true)
                .setAutoCancel(false)
                .build()
            nm.notify(PAUSED_INTERNET_NOTIFICATION_ID, notification)
        }
    }

    /**
     * Wind-down (Feature #22): posts a heads-up notification that the screen will lock in
     * [minutes], then locks after the delay. A new wind_down replaces the pending one and
     * unlock cancels it (job cancellation on unlock).
     * NOTE: the delay is Android-timed (coroutine + delay), which is not unit-testable on the
     * JVM — scheduling correctness is covered by inspection, not tests.
     */
    private fun windDown(minutes: Int) {
        postWindDownNotification(minutes)
        windDownJob?.cancel()
        windDownJob = scope.launch {
            delay(minutes.toLong() * 60_000L)
            lock()
        }
    }

    /** Shows the "Screen will lock in N minutes" heads-up notification (IMPORTANCE_HIGH channel). */
    private fun postWindDownNotification(minutes: Int) {
        runCatching {
            val nm = context.getSystemService(NotificationManager::class.java) ?: return
            nm.createNotificationChannel(
                NotificationChannel(
                    CHANNEL_COMMANDS,
                    context.getString(R.string.notification_channel_commands),
                    NotificationManager.IMPORTANCE_HIGH,
                ),
            )
            val notification = NotificationCompat.Builder(context, CHANNEL_COMMANDS)
                .setSmallIcon(R.drawable.ic_stat_osra)
                .setContentTitle(context.getString(R.string.notification_wind_down_title))
                .setContentText(
                    context.resources.getQuantityString(R.plurals.notification_wind_down_text, minutes, minutes),
                )
                .setPriority(NotificationCompat.PRIORITY_HIGH)
                .setCategory(NotificationCompat.CATEGORY_REMINDER)
                .setAutoCancel(true)
                .build()
            nm.notify(WIND_DOWN_NOTIFICATION_ID, notification)
        }
    }

    /** Rings the alarm stream at full volume until stopped or after 60 s. */
    /** Plan 1.7: the ring is [Ringer] — max alarm volume, screen on, stop needs the parent PIN or a parent command. */
    private fun ring() {
        Ringer.start(context)
    }

    /** Stops any active ring and dismisses the SOS screen (parent-side sos_clear, Feature #14). */
    private fun sosClear() {
        Ringer.stop(context, RingPolicy.StopSource.PARENT_COMMAND)
        // NOTE: single-task SosActivity re-delivers via onNewIntent and finishes on EXTRA_DISMISS.
        context.startActivity(
            Intent(context, SosActivity::class.java)
                .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                .putExtra(SosActivity.EXTRA_DISMISS, true),
        )
    }

    /**
     * Asks LocationService for an immediate ping + flush.
     *
     * Issue #132: a poll or FCM delivery is a background context, so the location foreground service
     * needs the background grant — fine/coarse alone is while-in-use. Starting it anyway is the
     * #128 failure in this call site: Android 14+ refuses `startForeground()`, and at best
     * `locate_now` dies silently with the parent told nothing. The guard runs first and the refusal
     * becomes a `failed` command ack keyed by [LocationStartPolicy.Decision.reason], so
     * `/v1/devices/:id/commands/history` says `failed` with `detail.reason` instead of the command
     * looking merely undelivered.
     *
     * Issue #231: on a successful start the outcome is [CommandOutcome.Deferred], not `ok`.
     * [LocationService] carries the row id through the intent and acks `ok` only after it has a
     * fresh or recent cached fix, so `acked` in the parent's history means the map can move.
     */
    private fun locateNow(commandId: String?): CommandOutcome {
        val decision = locateNowDecision(
            isPaired = settings.isSignAndUploadAllowedSync(),
            hasFineLocation = granted(Manifest.permission.ACCESS_FINE_LOCATION),
            hasCoarseLocation = granted(Manifest.permission.ACCESS_COARSE_LOCATION),
            hasBackgroundLocation = granted(Manifest.permission.ACCESS_BACKGROUND_LOCATION),
            apiLevel = Build.VERSION.SDK_INT,
        )
        if (decision != LocationStartPolicy.Decision.START) {
            val reason = decision.reason ?: CommandAckPolicy.REASON_LOCATION_UNAVAILABLE
            Log.w(
                TAG,
                "locate_now refused: $reason — a location foreground service started from the background " +
                    "needs fine or coarse location and, on Android 10+, \"Location (allow all the time)\"",
            )
            return CommandOutcome.Refused(reason)
        }
        if (!LocationService.isSystemLocationEnabled(context)) {
            Log.w(TAG, "locate_now refused: ${CommandAckPolicy.REASON_LOCATION_SERVICES_DISABLED} — system Location is off")
            return CommandOutcome.Refused(CommandAckPolicy.REASON_LOCATION_SERVICES_DISABLED)
        }
        // Issue #1054: acquire a bounded PARTIAL_WAKE_LOCK synchronously before starting
        // LocationService so Doze cannot suspend the CPU across the FCM/poll -> service handoff.
        val wakeLockHeld = LocateWakeLock.acquire(context)
        return try {
            // NOTE: must be startForegroundService — LocationService calls startForeground() in
            // onStartCommand, and a plain startService() from the background (FCM/worker context)
            // throws IllegalStateException on API 26+, silently killing locate_now.
            ContextCompat.startForegroundService(
                context,
                Intent(context, LocationService::class.java)
                    .setAction(LocationService.ACTION_PING_NOW)
                    .putExtra(LocationService.EXTRA_COMMAND_ID, commandId)
                    .putExtra(LocationService.EXTRA_HOLDS_WAKE_LOCK, wakeLockHeld),
            )
            CommandOutcome.Deferred
        } catch (e: Exception) {
            // Issue #1054: on API 31+ in background (locked/dozing phone), the OS can throw
            // ForegroundServiceStartNotAllowedException / IllegalStateException even when the
            // background location grant is held. Fall back to a direct one-shot fix on scope
            // under the held PARTIAL_WAKE_LOCK rather than failing immediately.
            Log.w(TAG, "locate_now: startForegroundService refused; running direct one-shot fallback", e)
            try {
                scope.launch {
                    try {
                        LocationFixFetcher.runDirectLocate(
                            context = context,
                            positions = positions,
                            consentState = consent,
                            onUploaded = { settings.recordLocationFix(System.currentTimeMillis()) },
                            onComplete = { fix, uploaded -> ackLocateNow(commandId, fix, uploaded) },
                        )
                    } finally {
                        if (wakeLockHeld) LocateWakeLock.release()
                    }
                }
                CommandOutcome.Deferred
            } catch (launchError: Exception) {
                if (wakeLockHeld) LocateWakeLock.release()
                Log.w(TAG, "locate_now: direct one-shot fallback failed to launch", launchError)
                CommandOutcome.Refused("foreground_service_start_failed")
            }
        }
    }

    private fun granted(permission: String): Boolean =
        ContextCompat.checkSelfPermission(context, permission) == PackageManager.PERMISSION_GRANTED

    companion object {
        private const val TAG = "CommandDispatcher"

        /** A restricting command that arrived after protection had ended. */
        internal const val REASON_PROTECTION_ENDED = "protection_ended"
        internal const val CHANNEL_COMMANDS = "commands"
        private const val WIND_DOWN_NOTIFICATION_ID = 42

        /** The ADR-0031 notice's notification; [ResetCodeActivity] cancels it when the notice ends. */
        internal const val RESET_CODE_NOTIFICATION_ID = 43

        /** #1108: "Your parent reset the PIN". */
        internal const val PIN_RESET_NOTIFICATION_ID = 45

        /** Issue #1183: non-blocking ongoing notice while internet is paused (network-only). */
        internal const val PAUSED_INTERNET_NOTIFICATION_ID = 44

        internal fun cancelPausedInternetNotification(context: Context) {
            runCatching {
                context.getSystemService(NotificationManager::class.java)?.cancel(PAUSED_INTERNET_NOTIFICATION_ID)
            }
        }
        private const val MIN_MINUTES = 1
        private const val MAX_MINUTES = 240

        /**
         * Issue #826: a rule refresh must reach the running filter, in that order. Kept here as a pure
         * suspend function so the JVM suite can hold the ordering and the best-effort behaviour without
         * a tunnel: a refresh that throws still reloads (from the cached set), and a reload that throws
         * does not undo the refresh. Returns the steps that failed so the caller can say so (#848) —
         * the silence is what made #826 last 10+ minutes.
         */
        internal suspend fun refreshThenReload(refresh: suspend () -> Unit, reload: suspend () -> Unit): List<String> {
            val failed = mutableListOf<String>()
            runCatching { refresh() }.onFailure { failed += "refresh" }
            runCatching { reload() }.onFailure { failed += "reload" }
            return failed
        }

        /**
         * Issue #132: the `locate_now` pre-start gate, pure so the JVM suite holds it. A refused
         * command reports [LocationStartPolicy.Decision.reason] to the server instead of failing
         * silently.
         */
        internal fun locateNowDecision(
            isPaired: Boolean,
            hasFineLocation: Boolean,
            hasCoarseLocation: Boolean,
            hasBackgroundLocation: Boolean,
            apiLevel: Int,
        ): LocationStartPolicy.Decision = LocationStartPolicy.decide(
            isPaired = isPaired,
            hasFineLocation = hasFineLocation,
            hasCoarseLocation = hasCoarseLocation,
            hasBackgroundLocation = hasBackgroundLocation,
            apiLevel = apiLevel,
        )

        /**
         * Pure minutes parser for command payloads: returns the clamped value in 1..240, or null
         * when [raw] is missing, not a number, or not finite (`NaN`/`Infinity` parse as doubles but
         * are not a duration the parent asked for).
         */
        internal fun parseMinutes(raw: String?): Int? =
            raw?.toDoubleOrNull()?.takeIf { it.isFinite() }?.toInt()?.coerceIn(MIN_MINUTES, MAX_MINUTES)

        /**
         * Issue #231 review: a type this agent does not implement is acked `failed` with
         * [CommandAckPolicy.REASON_UNSUPPORTED_COMMAND], so the parent can say "update OSRA on your
         * child's phone" instead of the row staying `delivered` forever.
         */
        internal fun unknownTypeOutcome(): CommandOutcome =
            CommandOutcome.Refused(CommandAckPolicy.REASON_UNSUPPORTED_COMMAND)

        /**
         * Issue #231 review: an unparseable `bonus_time`/`wind_down` payload is acked `failed` with
         * [CommandAckPolicy.REASON_INVALID_PAYLOAD]; nothing ran, and silence left the row `delivered`.
         */
        internal fun invalidMinutesOutcome(): CommandOutcome =
            CommandOutcome.Refused(CommandAckPolicy.REASON_INVALID_PAYLOAD)
    }
}
