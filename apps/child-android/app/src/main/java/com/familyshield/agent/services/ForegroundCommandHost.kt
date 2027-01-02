package com.familyshield.agent.services

import android.content.Context
import android.net.ConnectivityManager
import android.os.PowerManager
import android.os.SystemClock
import android.util.Log
import com.familyshield.agent.commands.CommandPoller
import com.familyshield.agent.data.AgentSettings
import com.familyshield.agent.data.ConsentPolicy
import com.familyshield.agent.data.ConsentState
import com.familyshield.agent.enforcement.LockState
import com.familyshield.agent.network.ApiService
import com.familyshield.agent.network.dto.AlertDto
import com.familyshield.agent.receivers.AccessibilityOffReceiver
import com.familyshield.agent.receivers.AlertThrottlePolicy
import com.familyshield.agent.receivers.VpnDetectPolicy
import com.familyshield.agent.security.PermissionObservationPolicy
import com.familyshield.agent.security.TamperAlertDedupe
import com.familyshield.agent.security.TamperState
import dagger.hilt.android.qualifiers.ApplicationContext
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import retrofit2.HttpException
import javax.inject.Inject
import javax.inject.Singleton

/**
 * Single-owner foreground host for server-paced command polling, periodic tamper checks, and
 * stalled-worker recovery.
 *
 * Both [LocationService] and [AccessibilityMonitorService] register here on startup and unregister
 * on teardown so commands keep arriving on the server-paced schedule (and tamper checks keep
 * running) while the phone is awake even when Location permission is absent and [LocationService]
 * cannot start (dark-screen cadence under accessibility alone is pending device measurement). All
 * network and check work runs on [Dispatchers.IO] — never on the main thread — and at most one
 * foreground loop ever runs at a time.
 */
@Singleton
class ForegroundCommandHost @Inject constructor(
    @ApplicationContext private val context: Context,
    private val api: ApiService,
    private val settings: AgentSettings,
    private val consentState: ConsentState,
    private val commandPoller: CommandPoller,
) {
    private val accessibilityOffReceiver = AccessibilityOffReceiver()

    @Volatile
    private var onLocationAfterPoll: (() -> Unit)? = null

    @Volatile
    private var lastWatchdogRecoveryElapsedMs: Long? = null

    private val engine = ForegroundPollEngine(
        dispatcher = Dispatchers.IO,
        clock = { SystemClock.elapsedRealtime() },
        isPaired = { settings.isSignAndUploadAllowedSync() },
        isInteractive = ::isInteractive,
        isRestricted = { LockState.isActive(context) },
        isRevocationPending = { commandPoller.revocationPending() },
        pollOnce = ::pollCommandsOnce,
        onAfterPollSuccess = { onLocationAfterPoll?.invoke() },
        runTamperChecksLocked = ::tamperChecksOnceLocked,
        checkWorkerStallWatchdog = ::checkWorkerStallWatchdog,
        onActiveChanged = { active -> isPollingActive = active },
    )

    /** Registers [LocationService] as an active foreground host. */
    fun registerLocationHost(onAfterPollSuccess: () -> Unit) {
        onLocationAfterPoll = onAfterPollSuccess
        engine.registerHost(ForegroundPollEngine.Host.LOCATION)
    }

    /** Unregisters [LocationService]; polling continues seamlessly if Accessibility is registered. */
    fun unregisterLocationHost() {
        onLocationAfterPoll = null
        engine.unregisterHost(ForegroundPollEngine.Host.LOCATION)
    }

    /** Registers [AccessibilityMonitorService] as an active foreground host. */
    fun registerAccessibilityHost() {
        engine.registerHost(ForegroundPollEngine.Host.ACCESSIBILITY)
    }

    /** Unregisters [AccessibilityMonitorService]; polling continues seamlessly if Location is registered. */
    fun unregisterAccessibilityHost() {
        engine.unregisterHost(ForegroundPollEngine.Host.ACCESSIBILITY)
    }

    /** Records a successful HTTP contact from [LocationService]'s ping uploads for the stall watchdog. */
    fun noteSuccessfulHttp(elapsedMs: Long) {
        engine.noteSuccessfulHttp(elapsedMs)
    }

    /** Executes one production foreground poll step (pollCommandsOnce + cadence update); used by JVM tests. */
    internal suspend fun runSinglePollStepForTest(host: ForegroundPollEngine.Host) {
        engine.runSinglePollStep(host)
    }

    /** Current server poll interval in ms; exposed internally for deterministic JVM cadence tests. */
    internal fun currentServerPollMsForTest(): Long = engine.serverPollMs

    /** Drain pending device commands and dispatch them; non-cancellation errors are logged, never thrown. */
    private suspend fun pollCommandsOnce(host: ForegroundPollEngine.Host): ForegroundPollEngine.PollResult {
        val sourceLabel = if (host == ForegroundPollEngine.Host.LOCATION) "location" else "accessibility"
        return try {
            when (val result = commandPoller.pollOnceWithCadence(sourceLabel)) {
                CommandPoller.CadencePollResult.NotEligible -> ForegroundPollEngine.PollResult.NotPaired
                CommandPoller.CadencePollResult.Handled -> ForegroundPollEngine.PollResult.Handled
                is CommandPoller.CadencePollResult.Answered -> ForegroundPollEngine.PollResult.Answered(result.pollAfterMs)
            }
        } catch (e: CancellationException) {
            throw e // #1305 Item 27 review: never swallow coroutine cancellation during poll or inline ack
        } catch (e: Exception) {
            consentState.onPollFailure(e) // ADR-0008 §3: 428 = consent withdrawn, pause collection
            // Issue #260: a 428 is the *expected* answer while consent is withdrawn, and ConsentState
            // already logs the transition once. Logging the whole HttpException stack every 60 seconds
            // buried the lines that mattered in a phone log that was read during a real investigation.
            if (ConsentPolicy.httpStatusOf(e) == 428) return ForegroundPollEngine.PollResult.Failure
            val http = (e as? HttpException)?.code()
            val detail = if (http != null) "http=$http" else "error=${e.javaClass.simpleName}"
            Log.w(TAG, "command poll failed $detail")
            ForegroundPollEngine.PollResult.Failure
        }
    }

    /**
     * Feature #19 accessibility-off check plus Feature #20 VPN check and periodic tamper backstops,
     * throttled per type (DataStore timestamps, see AlertThrottlePolicy). Always invoked under
     * [ForegroundPollEngine.tamperMutex] so periodic ticks and stalled-worker recovery never race.
     */
    private suspend fun tamperChecksOnceLocked() {
        if (!settings.isManagedWhenAlreadyActive()) return
        val nowMs = System.currentTimeMillis()
        runCatching { accessibilityOffReceiver.checkOnce(context, api, settings, nowMs) }
            .onFailure { Log.w(TAG, "accessibility tamper check failed", it) }
        runCatching { vpnCheckOnce(nowMs) }
            .onFailure { Log.w(TAG, "vpn check failed", it) }
        runCatching { deviceAdminCheckOnce() }
            .onFailure { Log.w(TAG, "device admin check failed", it) }
        runCatching { com.familyshield.agent.security.ProtectionRemovedWorker.enqueueIfSaved(context) }
            .onFailure { Log.w(TAG, "saved notice check failed", it) }
        runCatching { privateDnsCheckOnce(nowMs) }
            .onFailure { Log.w(TAG, "private dns check failed", it) }
        runCatching { overlayCheckOnce(nowMs) }
            .onFailure { Log.w(TAG, "overlay check failed", it) }
        runCatching { com.familyshield.agent.setup.ApproximateLocation.check(context, settings) }
            .onFailure { Log.w(TAG, "precise location check failed", it) }
    }

    /**
     * #1658 Part B (item 4): if the phone is online and no WorkManager worker has completed for
     * over 30 minutes, log `worker_stall_detected` (transports + capabilities only, zero PII) and
     * run in-process recovery: command poll, social scan queue flush, and pending tamper alerts.
     */
    private suspend fun checkWorkerStallWatchdog(
        runSerializedTamperDrain: suspend (suspend () -> Unit) -> Unit,
    ) {
        val now = SystemClock.elapsedRealtime()
        val snapshot = com.familyshield.agent.recovery.WatchdogNetworkSnapshot.read(context)
        val online = com.familyshield.agent.recovery.WorkerStallWatchdogPolicy.isOnline(
            lastSuccessfulHttpElapsedMs = engine.lastSuccessfulHttpElapsedMs,
            hasUnderlyingInternetTransport = snapshot.hasUnderlyingInternetTransport,
            nowElapsedMs = now,
        )
        val paired = settings.isSignAndUploadAllowedSync()
        val pairedSinceElapsedMs = engine.syncPairedSinceElapsedMs(paired = paired, nowElapsedMs = now)
        val lastWorkerAt = com.familyshield.agent.recovery.WorkerHeartbeat.lastCompletedElapsedMs()
        if (!com.familyshield.agent.recovery.WorkerStallWatchdogPolicy.shouldRecover(
                paired = paired,
                consentPaused = consentState.isPaused(),
                online = online,
                lastWorkerCompletedElapsedMs = lastWorkerAt,
                serviceStartedElapsedMs = pairedSinceElapsedMs,
                lastRecoveryElapsedMs = lastWatchdogRecoveryElapsedMs,
                nowElapsedMs = now,
            )
        ) {
            return
        }
        lastWatchdogRecoveryElapsedMs = now
        val stallMin = com.familyshield.agent.recovery.WorkerStallWatchdogPolicy.stallDurationMinutes(
            lastWorkerCompletedElapsedMs = lastWorkerAt,
            serviceStartedElapsedMs = pairedSinceElapsedMs,
            nowElapsedMs = now,
        )
        Log.w(
            TAG,
            com.familyshield.agent.recovery.WorkerStallWatchdogPolicy.formatStallLogLine(
                stallMinutes = stallMin,
                transports = snapshot.transports,
                capabilities = snapshot.capabilities,
            ),
        )
        val host = engine.activeHostOrNull() ?: return
        engine.runSinglePollStep(host)
        runCatching {
            val entry = dagger.hilt.android.EntryPointAccessors.fromApplication(
                context,
                com.familyshield.agent.di.WorkerEntryPoint::class.java,
            )
            entry.socialScanQueue().flush()
        }.onFailure { Log.w(TAG, "stall watchdog social scan flush failed", it) }
        runSerializedTamperDrain {
            drainPendingTamperAlertsInProcess()
        }
    }

    /** #1658 Part B (item 4): drains pending admin/protection-removed alerts directly in-process under tamperMutex. */
    private suspend fun drainPendingTamperAlertsInProcess() {
        TamperState.pendingAdminRemoved(context)?.let { event ->
            runCatching {
                com.familyshield.agent.security.TamperAlertWorker.postAdminRemovedNow(context, event)
            }.onFailure { Log.w(TAG, "stall watchdog direct admin-removed POST failed", it) }
        }
        if (TamperState.pendingProtectionRemoved(context) != null) {
            runCatching {
                com.familyshield.agent.security.ProtectionRemovedWorker.dispatchNow(context)
            }.onFailure { Log.w(TAG, "stall watchdog direct protection-removed POST failed", it) }
        }
    }

    /**
     * Plan 1.9 (bypass #7): a Private DNS provider set while the web filter is on bypasses the DNS
     * sinkhole silently (the guard covers the Settings dialog; `adb` or a different launcher does not
     * go through it). Alert once per throttle window, like the accessibility check.
     */
    private suspend fun privateDnsCheckOnce(nowMs: Long) {
        if (!com.familyshield.agent.vpn.VpnState.isEnabled(context)) return
        val mode = android.provider.Settings.Global.getString(context.contentResolver, "private_dns_mode")
        if (com.familyshield.agent.setup.OnboardingPolicy.privateDnsOk(mode)) {
            TamperState.setPrivateDnsBypassAt(context, 0L)
            return
        }
        val lastAlertMs = settings.tamperAlertTimestamp(TYPE_PRIVATE_DNS)
        if (!AlertThrottlePolicy.shouldAlert(lastAlertMs, nowMs)) return
        val eventAtMs = TamperAlertDedupe.resolvePendingEventAtMs(
            pendingAtMs = TamperState.privateDnsBypassAtMs(context),
            lastRecordedAlertMs = lastAlertMs,
            nowMs = nowMs,
        )
        if (TamperState.privateDnsBypassAtMs(context) != eventAtMs) {
            TamperState.setPrivateDnsBypassAt(context, eventAtMs)
        }
        val dedupeKey = TamperAlertDedupe.privateDnsBypassKey(settings.deviceId(), eventAtMs)
        postTamperOnce(
            nowMs = nowMs,
            type = TYPE_PRIVATE_DNS,
            title = "Web filter bypassed",
            body = "Private DNS was set to a provider on this device, which routes around OSRA's web filter",
            dedupeKey = dedupeKey,
        )
    }

    /**
     * Plan 1.9 (bypass #5): the overlay permission revoked means the lock/pause screens cannot be
     * shown. Issue #225: like the accessibility check, this is an edge over a persisted observation.
     */
    private suspend fun overlayCheckOnce(nowMs: Long) {
        val grantedNow = android.provider.Settings.canDrawOverlays(context)
        if (grantedNow) TamperState.setOverlayRevokedAt(context, 0L)
        if (!PermissionObservationPolicy.shouldAlertOnObservation(settings.overlayWasGranted(), grantedNow)) {
            settings.recordOverlayGranted(grantedNow)
            return
        }
        val lastAlertMs = settings.tamperAlertTimestamp(TYPE_OVERLAY_REVOKED)
        if (!AlertThrottlePolicy.shouldAlert(lastAlertMs, nowMs)) {
            settings.recordOverlayGranted(false)
            return
        }
        val childId = settings.childId() ?: return
        val deviceId = settings.deviceId()
        val eventAtMs = TamperAlertDedupe.resolvePendingEventAtMs(
            pendingAtMs = TamperState.overlayRevokedAtMs(context),
            lastRecordedAlertMs = lastAlertMs,
            nowMs = nowMs,
        )
        if (TamperState.overlayRevokedAtMs(context) != eventAtMs) {
            TamperState.setOverlayRevokedAt(context, eventAtMs)
        }
        runCatching {
            api.postInternalAlert(
                AlertDto(
                    childId = childId,
                    deviceId = deviceId,
                    severity = "critical",
                    category = "tamper",
                    title = "Lock screen permission removed",
                    body = "\"Display over other apps\" was turned off for OSRA; the lock and pause screens cannot be shown until it is re-enabled",
                    metadata = mapOf("type" to TYPE_OVERLAY_REVOKED),
                    dedupeKey = TamperAlertDedupe.overlayRevokedKey(deviceId, eventAtMs),
                ),
            )
        }.onSuccess {
            settings.recordOverlayGranted(false)
            settings.recordTamperAlert(TYPE_OVERLAY_REVOKED, nowMs)
        }
    }

    private suspend fun postTamperOnce(
        nowMs: Long,
        type: String,
        title: String,
        body: String,
        dedupeKey: String? = null,
    ) {
        if (!AlertThrottlePolicy.shouldAlert(settings.tamperAlertTimestamp(type), nowMs)) return
        val childId = settings.childId() ?: return
        runCatching {
            api.postInternalAlert(
                AlertDto(
                    childId = childId,
                    deviceId = settings.deviceId(),
                    severity = "critical",
                    category = "tamper",
                    title = title,
                    body = body,
                    metadata = mapOf("type" to type),
                    dedupeKey = dedupeKey,
                ),
            )
        }.onSuccess { settings.recordTamperAlert(type, nowMs) }
    }

    /**
     * ADR-0010 §4: if the admin receiver recorded a removal that has not reached the parent yet
     * (the expedited worker is the fast path; this is the backstop), or the protection tier dropped
     * to NONE since the last loop, post one tamper alert.
     */
    private fun deviceAdminCheckOnce() {
        val entry = dagger.hilt.android.EntryPointAccessors.fromApplication(
            context,
            com.familyshield.agent.di.WorkerEntryPoint::class.java,
        )
        val admin = entry.deviceAdminManager()
        val tier = admin.tier()
        val previous = TamperState.lastTier(context)
            ?.let { runCatching { com.familyshield.agent.security.ProtectionTier.valueOf(it) }.getOrNull() }
        TamperState.setLastTier(context, tier.name)
        val dropped = previous != null && com.familyshield.agent.security.TamperPolicy.shouldAlertOnTier(previous, tier)
        val event = TamperState.pendingAdminRemoved(context)
            ?: if (dropped) com.familyshield.agent.security.TamperAlertWorker.adminRemovedWithoutNotice(context) else null
        event?.let { com.familyshield.agent.security.TamperAlertWorker.enqueue(context, it) }
    }

    /** Feature #20: posts a vpn_detected warning when the active network routes through a VPN. */
    private suspend fun vpnCheckOnce(nowMs: Long) {
        val cm = context.getSystemService(ConnectivityManager::class.java) ?: return
        val caps = cm.getNetworkCapabilities(cm.activeNetwork)
        if (!VpnDetectPolicy.hasVpnTransport(caps)) return
        if (com.familyshield.agent.vpn.VpnState.isEstablished(context)) return
        if (!AlertThrottlePolicy.shouldAlert(settings.tamperAlertTimestamp(VpnDetectPolicy.TYPE), nowMs)) return
        val childId = settings.childId() ?: return
        runCatching {
            api.postInternalAlert(
                AlertDto(
                    childId = childId,
                    deviceId = settings.deviceId(),
                    severity = "warning",
                    category = "vpn_detected",
                    title = "VPN active",
                    body = "A VPN is routing this device's traffic around the filter",
                    metadata = emptyMap(),
                ),
            )
        }.onSuccess {
            settings.recordTamperAlert(VpnDetectPolicy.TYPE, nowMs)
        }
    }

    private fun isInteractive(): Boolean = context.getSystemService(PowerManager::class.java)?.isInteractive ?: true

    companion object {
        const val TYPE_PRIVATE_DNS = "private_dns_bypass"
        const val TYPE_OVERLAY_REVOKED = "overlay_revoked"
        private const val TAG = "ForegroundCommandHost"

        /** True while any foreground host (LocationService or AccessibilityMonitorService) owns the poll loop. */
        @Volatile
        var isPollingActive: Boolean = false
            internal set
    }
}
