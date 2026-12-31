package com.familyshield.agent.security

import android.content.Context
import android.util.Log
import androidx.work.BackoffPolicy
import androidx.work.CoroutineWorker
import androidx.work.Data
import androidx.work.ExistingWorkPolicy
import androidx.work.ForegroundInfo
import androidx.work.OneTimeWorkRequestBuilder
import androidx.work.OutOfQuotaPolicy
import androidx.work.WorkManager
import androidx.work.WorkerParameters
import androidx.work.workDataOf
import com.familyshield.agent.data.AgentSettings
import com.familyshield.agent.di.WorkerEntryPoint
import com.familyshield.agent.network.dto.AlertDto
import com.familyshield.agent.setup.ManagedDecision
import com.familyshield.agent.setup.PairingDecision
import com.familyshield.agent.setup.PairingLifecycleState
import dagger.hilt.android.EntryPointAccessors
import kotlinx.coroutines.launch
import kotlinx.coroutines.sync.withLock
import java.util.concurrent.TimeUnit

/**
 * Posts one `tamper` alert to the parent (ADR-0010 §4). Enqueued as expedited work by
 * [GuardianAdminReceiver.onDisabled] (admin removed) and by the accessibility guard (a protection
 * screen was opened without the PIN), so the parent hears within seconds while the device is online
 * and WorkManager retries when it is not.
 *
 * Issue #225: the admin-removed alert carries a dedupe key — device + type + the timestamp
 * `onDisabled` recorded — because two paths enqueue this worker for one deactivation (the receiver,
 * and the 60-s drain in LocationService when it sees the pending flag or the tier drop). The second
 * run skips the POST; the server's unique index covers the case where both are already in flight.
 * `admin_disabled_pending` is cleared only after a post succeeds (or after this worker confirms one
 * already did), never on failure, so an offline device retries.
 *
 * Issue #227: a protection-screen alert is an aggregate. [GuardAttemptWindow] gives the worker the
 * window start and the running count; the server key names the window, and `attemptCount` makes a
 * repeat update that row instead of inserting (and paging) again. The client-side key includes the
 * count so a higher count is posted while a retry of the same work is a no-op.
 */
class TamperAlertWorker(context: Context, params: WorkerParameters) : CoroutineWorker(context, params) {

    /** The same as [com.familyshield.agent.commands.CommandPollWorker], also for a job that is already stored. */
    override suspend fun getForegroundInfo(): ForegroundInfo =
        com.familyshield.agent.commands.CommandPollWorker.jobNotice(applicationContext)

    override suspend fun doWork(): Result {
        return try {
            doWorkInternal()
        } finally {
            com.familyshield.agent.recovery.WorkerHeartbeat.recordWorkerCompleted()
        }
    }

    private suspend fun doWorkInternal(): Result {
        val type = inputData.getString(KEY_TYPE) ?: return Result.success()
        val detail = inputData.getString(KEY_DETAIL) ?: ""
        val app = inputData.getString(KEY_APP).orEmpty()
        val layout = inputData.getString(KEY_LAYOUT).orEmpty()
        val accessibilityState = inputData.getString(KEY_ACCESSIBILITY_STATE).orEmpty()
        val recoveryRoute = inputData.getString(KEY_RECOVERY_ROUTE).orEmpty()
        val recheckBeforeSend = inputData.getBoolean(KEY_RECHECK_BEFORE_SEND, false)
        val entry = EntryPointAccessors.fromApplication(applicationContext, WorkerEntryPoint::class.java)
        val settings = entry.agentSettings()
        val pairing = AlertPairing.of(applicationContext)
        pairing.settle { settings.deviceId() }
        val decision = settings.classifyPairingState()
        val childId = settings.childId()
        val deviceId = settings.deviceId()
        // After the ids are read: a pairing that changed before that has left its mark by now.
        when (AlertPairing.stepFor(tags, inputData.getString(KEY_ORIGIN_DEVICE_ID), pairing.now())) {
            AlertPairing.Step.GO_ON -> Unit
            AlertPairing.Step.WAIT -> {
                Log.w(TAG, "tamper alert '$type' waits: its pairing isn't known yet")
                return Result.retry()
            }
            AlertPairing.Step.DISCARD -> {
                forgetAdminDisabledOfAnotherPairing(type)
                return Result.success()
            }
        }
        val originDeviceId = inputData.getString(KEY_ORIGIN_DEVICE_ID)?.takeIf { it.isNotBlank() }
        if (originDeviceId != null && !deviceId.isNullOrBlank() && deviceId != originDeviceId) forgetAdminDisabledOfAnotherPairing(type)
        when (evaluateAlertGate(decision, deviceId, childId, originDeviceId)) {
            AlertGateAction.SEND -> Unit
            AlertGateAction.RETRY_SAME_PAIRING -> return Result.retry()
            AlertGateAction.DISCARD -> return Result.success()
        }
        val requiredChildId = childId ?: return Result.success()
        com.familyshield.agent.setup.SetupCompletionStore.seedUpgradeLatchIfNeeded(applicationContext, deviceId)
        val setupCompleted = com.familyshield.agent.setup.SetupCompletionStore.isCompletedForDevice(applicationContext, deviceId)
        val upgradeSeeded = com.familyshield.agent.setup.SetupCompletionStore.isUpgradeSeededForDevice(applicationContext, deviceId)
        // Claude (#1208, 7202013057): drop any queued setup_incomplete notice if setup completed by send time.
        if (type == TYPE_SETUP_INCOMPLETE &&
            com.familyshield.agent.setup.FirstRunOrderPolicy.shouldDropSetupIncompleteAtSendTime(
                setupCompletedOnce = setupCompleted,
                upgradeSeededWithMissingGrants = upgradeSeeded,
            )
        ) {
            return Result.success()
        }
        // Issue #1174 / Ahmed acceptance (7200575366): no tamper alert fires before initial setup
        // completes once; only the deduplicated TYPE_SETUP_INCOMPLETE notice is allowed mid-setup.
        if (type != TYPE_SETUP_INCOMPLETE && !setupCompleted) {
            return Result.success()
        }
        // #1636: a warning still waiting from an earlier build, or from before the parent confirmed Xiaomi's battery
        // page, is no longer true. With Autostart denied, or when either can't be read, the warning goes out.
        if (type == TYPE_BATTERY_EXEMPTION_LOST &&
            runCatching {
                com.familyshield.agent.setup.BatteryExemptionWatch.listIsNoSignOfChoice(
                    powerKeeperAttested = com.familyshield.agent.setup.MiuiAutostartPolicy.isBatterySaverConfirmed(applicationContext),
                    autostartAllowed = com.familyshield.agent.setup.MiuiAutostartPolicy.isAutostartReadAsAllowed(applicationContext),
                )
            }.getOrDefault(false)
        ) {
            Log.i(TAG, "battery_exemption_lost not sent: confirmed by the parent, autostart allowed (#1636)")
            return Result.success()
        }
        if (type == TYPE_ACCESSIBILITY_OFF) {
            val eventAtMs = inputData.getLong(KEY_EVENT_AT_MS, 0L)
            if (AccessibilityRecoveryPolicy.shouldSuppressUnbindAlert(
                    recheckBeforeSend = recheckBeforeSend,
                    runAttemptCount = runAttemptCount,
                    eventAtMs = eventAtMs,
                    reboundAtMs = TamperState.accessibilityReboundAtMs(applicationContext),
                    isServiceRunning = com.familyshield.agent.services.AccessibilityMonitorService.isRunning,
                    bindingState = com.familyshield.agent.setup.MiuiAccessibilityRecoveryPolicy.readBindingState(applicationContext),
                )
            ) {
                TamperState.clearPendingAccessibilityOffWorkNameIfMatches(
                    applicationContext,
                    uniqueWorkName(TYPE_ACCESSIBILITY_OFF, eventAtMs),
                )
                Log.i(TAG, "accessibility_off suppressed: service rebound within brief-unbind grace window (#1706)")
                return Result.success()
            }
            // Past the grace window (or a real DISABLED switch-off): clear the pending-cancel slot so
            // an offline retry can never be cancelled by a later rebind (Fable/Claude #1726 review).
            TamperState.clearPendingAccessibilityOffWorkNameIfMatches(
                applicationContext,
                uniqueWorkName(TYPE_ACCESSIBILITY_OFF, eventAtMs),
            )
        }
        val guardWindow = guardWindow()
        val adminRemoved = if (type == TYPE_ADMIN_REMOVED) adminRemovedOfThisJob() else null
        val dedupeKey = dedupeKeyFor(
            type = type,
            deviceId = deviceId,
            guardWindow = guardWindow,
            app = app,
            layout = layout,
            // Never the one of adminRemovedOfThisJob(): its fallback is the time of a removed admin, which is not this event's.
            eventAtMs = inputData.getLong(KEY_EVENT_AT_MS, 0L),
            adminRemovedAtMs = adminRemoved?.atMs ?: 0L,
            // #792 B1: the count is part of the lockout key, so attempt N+1 is posted and a WorkManager retry of
            // attempt N is not.
            attemptCount = inputData.getInt(KEY_ATTEMPT_COUNT, 0),
        )
        // The window key is stable across attempts; the local key adds the count so attempt N+1 is
        // posted and a WorkManager retry of attempt N is not.
        val postKey = when {
            type == TYPE_GUARD_TRIGGERED && guardWindow != null ->
                TamperAlertDedupe.guardPostKey(deviceId, guardWindow)
            type == TYPE_SETUP_INCOMPLETE && dedupeKey != null ->
                "$dedupeKey:${app.ifBlank { detail }}"
            else -> dedupeKey
        }
        val dispatcher = TamperAlertDispatcher(
            wasPosted = { TamperState.isTamperAlertPosted(applicationContext, it) },
            recordPosted = { TamperState.markTamperAlertPosted(applicationContext, it) },
        )
        return try {
            // U2b (Antigravity): written here, before the POST, so the 60-second poll reads the same event as
            // already reported. Doing it in onUnbind raced a scope that onDestroy cancels.
            if (type == TYPE_ACCESSIBILITY_OFF && runAttemptCount == 0) {
                runCatching {
                    settings.recordAccessibilityEnabled(false)
                    settings.recordTamperAlert(com.familyshield.agent.receivers.AccessibilityOffPolicy.TYPE, inputData.getLong(KEY_EVENT_AT_MS, 0L))
                }
            }
            DISPATCH_MUTEX.withLock {
                val postedNow = dispatcher.dispatch(postKey) {
                    entry.apiService().postInternalAlert(
                        AlertDto(
                            childId = requiredChildId,
                            deviceId = deviceId,
                            severity = severityFor(type),
                            category = "tamper",
                            title = TITLES[type] ?: "Protection was changed",
                            body = bodyFor(type, detail, guardWindow),
                            metadata = metadataFor(
                                type,
                                app,
                                layout,
                                accessibilityState,
                                recoveryRoute,
                                batteryOpening(applicationContext, type, app, inputData.getLong(KEY_EVENT_AT_MS, 0L)),
                            ),
                            dedupeKey = dedupeKey,
                            attemptCount = when (type) {
                                TYPE_GUARD_TRIGGERED -> guardWindow?.count
                                TYPE_PIN_LOCKOUT -> inputData.getInt(KEY_ATTEMPT_COUNT, 0).takeIf { it > 0 }
                                else -> null
                            },
                        ),
                    )
                }
                // #1636: also when this key was already posted, so a mark lost to a kill is repaired here.
                if (type == TYPE_BATTERY_EXEMPTION_LOST) {
                    settings.markBatteryAlertDelivered(inputData.getLong(KEY_EVENT_AT_MS, 0L))
                }
                if (postedNow) {
                    Log.i(TAG, TamperAlertDedupe.formatWorkerSentLog(type, dedupeKey, deviceId, guardWindow))
                    if (type == TYPE_ACCESSIBILITY_OFF) {
                        val offAtMs = inputData.getLong(KEY_EVENT_AT_MS, 0L).takeIf { it > 0L } ?: System.currentTimeMillis()
                        // #1726 follow-up (Fable): lock around `isRunning` check + `setAccessibilityOffReportedAt`
                        // so a rebind racing the post-send write can never strand the "back on" update.
                        AccessibilityRecoveryPolicy.recordOffPostedOrEmitRestored(
                            withLock = { block -> TamperState.withAccessibilityRecoveryLock(block) },
                            isServiceRunning = { com.familyshield.agent.services.AccessibilityMonitorService.isRunning },
                            consumeReportedOff = { TamperState.consumeAccessibilityOffReportedAt(applicationContext) },
                            recordOffReported = { TamperState.setAccessibilityOffReportedAt(applicationContext, offAtMs) },
                            emitRestored = { emitAccessibilityRestoredNow(applicationContext, offAtMs) },
                        )
                    }
                }
            }
            // Only for the event of this job: another one may have been noted while it was being sent.
            adminRemoved?.let { TamperState.adminRemovedDone(applicationContext, it) }
            Result.success()
        } catch (e: Exception) {
            Log.w(TAG, "tamper alert '$type' failed; retrying", e)
            // osra-security#29 & osra-security#149: tamper alerts must never be permanently dropped on
            // offline or broken-TLS/captive-portal networks. After the initial fast linear TLS attempts,
            // slow down to a 15-minute delayed re-enqueue cadence indefinitely instead of returning
            // Result.failure().
            val tlsError = isTlsException(e)
            val networkError = !tlsError && failedOnTheWay(e)
            val tlsSlowMode = inputData.getBoolean(KEY_TLS_SLOW_MODE, false)
            when (
                retryActionFor(
                    type = type,
                    runAttemptCount = runAttemptCount,
                    networkError = networkError,
                    tlsError = tlsError,
                    tlsSlowMode = tlsSlowMode,
                )
            ) {
                RetryAction.RETRY_LINEAR -> Result.retry()
                RetryAction.SLOW_BACKOFF_REENQUEUE ->
                    if (reenqueueWithSlowTlsBackoff(type)) Result.success() else Result.retry()
                RetryAction.GIVE_UP -> Result.failure()
            }
        }
    }

    /** Otherwise the 60-second check would queue the same alert again and again, only to have it dropped here. */
    private fun forgetAdminDisabledOfAnotherPairing(type: String) {
        if (type == TYPE_ADMIN_REMOVED) TamperState.adminRemovedDone(applicationContext, eventOfThisJob())
    }

    /**
     * osra-security#149: re-enqueues the same tamper alert work with a calm 15-minute delay
     * (`TLS_SLOW_RETRY_DELAY_SECONDS`, non-expedited) and `KEY_TLS_SLOW_MODE = true` so persistent
     * TLS failures (captive portal, wrong system date, HTTPS proxy) conserve battery without ever
     * dropping the alert. Uses `APPEND_OR_REPLACE` so the delayed successor runs right after this
     * attempt returns `Result.success()`.
     */
    private fun reenqueueWithSlowTlsBackoff(type: String): Boolean = runCatching {
        val eventAtMs = inputData.getLong(KEY_EVENT_AT_MS, 0L)
        val windowStartMs = inputData.getLong(KEY_WINDOW_START_MS, 0L)
        val app = inputData.getString(KEY_APP).orEmpty()
        val request = OneTimeWorkRequestBuilder<TamperAlertWorker>()
            .setInitialDelay(TLS_SLOW_RETRY_DELAY_SECONDS, TimeUnit.SECONDS)
            .setBackoffCriteria(BackoffPolicy.LINEAR, RETRY_BACKOFF_SECONDS, TimeUnit.SECONDS)
            .setInputData(copyOfInput(inputData))
            .apply { AlertPairing.tagOf(tags)?.let(::addTag) }
            .build()
        WorkManager.getInstance(applicationContext).enqueueUniqueWork(
            uniqueWorkName(type, workNameInstant(type, eventAtMs, windowStartMs), app),
            ExistingWorkPolicy.APPEND_OR_REPLACE,
            request,
        )
        Log.i(TAG, "tamper alert '$type' slowed to ${TLS_SLOW_RETRY_DELAY_SECONDS / 60}m TLS retry cadence")
        true
    }.onFailure { err ->
        Log.w(TAG, "failed to schedule slow TLS retry for '$type'; falling back to linear retry", err)
    }.getOrDefault(false)

    /**
     * The remove-protection window computed by the guard. Work enqueued by a pre-#227 build (or a
     * malformed input) has no window and falls back to the old one-page-per-run behaviour.
     */
    private fun guardWindow(): GuardAttemptWindow.State? {
        if (inputData.getString(KEY_TYPE) != TYPE_GUARD_TRIGGERED) return null
        val start = inputData.getLong(KEY_WINDOW_START_MS, 0L)
        val count = inputData.getInt(KEY_ATTEMPT_COUNT, 0)
        if (start <= 0L || count <= 0) return null
        val screens = GuardAttemptWindow.decodeScreens(inputData.getString(KEY_SCREENS))
        return GuardAttemptWindow.State(windowStartMs = start, count = count, screens = screens)
    }

    /** The first attempt keeps the specific screen detail; later ones give the count and every screen tried. */

    /**
     * The disable timestamp the receiver recorded. The work-input copy is the authority so a
     * re-enable (`onEnabled`) cannot redirect a late retry to a different key; the persisted value
     * is the fallback, and a tier drop observed without `onDisabled` stamps itself now.
     */
    private fun adminRemovedOfThisJob(): AdminRemovedEvent {
        val event = eventOfThisJob()
        if (event.atMs > 0L) return event
        // Only the time is taken from what is written down, so an event of another pairing isn't ended here.
        val now = event.copy(atMs = System.currentTimeMillis())
        return event.copy(atMs = TamperState.adminRemovedOr(applicationContext, now).atMs)
    }

    /** Time, device id and tag as the job was given them. */
    private fun eventOfThisJob() = AdminRemovedEvent(
        atMs = inputData.getLong(KEY_EVENT_AT_MS, 0L),
        originDeviceId = inputData.getString(KEY_ORIGIN_DEVICE_ID),
        originTag = AlertPairing.tagOf(tags),
    )

    /** Retry decision for a failed [TamperAlertWorker] attempt (osra-security#149). */
    internal enum class RetryAction {
        /** Standard WorkManager linear 60 s backoff (`Result.retry()`). */
        RETRY_LINEAR,
        /** Slow 15-minute delayed re-enqueue cadence for persistent TLS errors — never drops the alert. */
        SLOW_BACKOFF_REENQUEUE,
        /** Stop retrying (the server refused the alert itself, past [MAX_ATTEMPTS_PER_ALERT]). */
        GIVE_UP,
    }

    internal enum class AlertGateAction { SEND, RETRY_SAME_PAIRING, DISCARD }

    companion object {
        const val TYPE_ADMIN_REMOVED = "device_admin_removed"
        const val TYPE_GUARD_TRIGGERED = "protection_screen_opened"
        /**
         * osra-security#24 / #792, Antigravity B1: a PIN lockout is its own alert, not a protection-screen
         * attempt. Sharing [TYPE_GUARD_TRIGGERED] made [bodyFor] replace the lockout sentence with the
         * five-attempt aggregation whenever the count reached five, so the parent never read the duration.
         */
        const val TYPE_PIN_LOCKOUT = "parent_pin_locked"
        const val TYPE_VPN_REVOKED = "content_filter_disconnected"

        /** osra-security#29, second half: the accessibility service was unbound while paired. */
        const val TYPE_ACCESSIBILITY_OFF = "accessibility_off"
        /** Issue #1706: accessibility service rebound after a reported off episode; clears parent status. */
        const val TYPE_ACCESSIBILITY_RESTORED = "accessibility_restored"
        const val TYPE_BLOCK_BYPASS = "block_bypass"
        /** Issue #1174: paired phone has not finished required onboarding permissions yet. */
        const val TYPE_SETUP_INCOMPLETE = "setup_incomplete_permissions"
        /** Issue #1236: MIUI silently aborted Lock/Block/Guard Activity starts; fallback cover raised. */
        const val TYPE_MIUI_LAUNCH_BLOCKED = "miui_launch_blocked"
        /** Issue #1438: child turned system Location services off while protected. */
        const val TYPE_LOCATION_DISABLED = "location_disabled"
        /** Issue #1438: child turned system Location services back on after an off episode. */
        const val TYPE_LOCATION_RESTORED = "location_restored"
        /**
         * #1707: Android does not exempt OSRA from battery limits on a paired, set-up phone. Sent once per
         * episode by `BatteryExemptionWatchdog`, together with the child-phone notice.
         */
        const val TYPE_BATTERY_EXEMPTION_LOST = "battery_exemption_lost"
        /** osra-security#219: OSRA's own notifications were turned off on a set-up phone. Once per loss. */
        const val TYPE_NOTIFICATIONS_OFF = "notifications_off"

        /**
         * ADR-0098: the parent PIN opened the battery steps, for which Device admin goes off. Once per use of the PIN. `app`
         * carries [com.familyshield.agent.setup.BatteryOpening].
         */
        const val TYPE_BATTERY_SETTING_OPENED = "battery_setting_opened"

        /** `app` of [TYPE_BATTERY_EXEMPTION_LOST] when OSRA's home page on the phone has "Finish setup". */
        const val FINISH_SETUP = "finish_setup"

        /** The exact location was switched off after the setup; the phone shares only an approximate one. */
        const val TYPE_PRECISE_LOCATION_OFF = "precise_location_off"
        private const val KEY_TYPE = "type"
        private const val KEY_DETAIL = "detail"
        private const val KEY_EVENT_AT_MS = "event_at_ms"
        private const val KEY_WINDOW_START_MS = "window_start_ms"
        private const val KEY_ATTEMPT_COUNT = "attempt_count"
        private const val KEY_APP = "app"
        private const val KEY_LAYOUT = "layout"
        private const val KEY_SCREENS = "screens"
        private const val KEY_ACCESSIBILITY_STATE = "accessibility_state"
        private const val KEY_RECOVERY_ROUTE = "recovery_route"
        private const val KEY_RECHECK_BEFORE_SEND = "recheck_before_send"
        private const val KEY_ORIGIN_DEVICE_ID = "origin_device_id"
        private const val TAG = "TamperAlertWorker"

        internal fun evaluateAlertGate(
            decision: PairingDecision,
            currentDeviceId: String?,
            currentChildId: String?,
            originDeviceId: String?,
        ): AlertGateAction {
            if (!originDeviceId.isNullOrBlank() && currentDeviceId != originDeviceId) {
                return AlertGateAction.DISCARD
            }
            if (!decision.canSignAndUpload) {
                return if (decision.state == PairingLifecycleState.TEMPORARILY_UNAVAILABLE &&
                    decision.managed == ManagedDecision.MANAGED &&
                    !currentChildId.isNullOrBlank() &&
                    !currentDeviceId.isNullOrBlank()
                ) {
                    AlertGateAction.RETRY_SAME_PAIRING
                } else {
                    AlertGateAction.DISCARD
                }
            }
            return if (currentChildId.isNullOrBlank()) AlertGateAction.DISCARD else AlertGateAction.SEND
        }

        internal fun severityFor(type: String): String = when (type) {
            TYPE_SETUP_INCOMPLETE -> "warning"
            // #1707: protection may stop, but nobody tampered: a warning, like unfinished setup.
            TYPE_BATTERY_EXEMPTION_LOST, TYPE_BATTERY_SETTING_OPENED -> "warning"
            TYPE_LOCATION_RESTORED, TYPE_ACCESSIBILITY_RESTORED -> "info"
            else -> "critical"
        }

        private val TITLES = mapOf(
            TYPE_ADMIN_REMOVED to "Device admin was removed",
            TYPE_GUARD_TRIGGERED to "Someone tried to remove protection",
            TYPE_VPN_REVOKED to "Content filter was disconnected",
            TYPE_ACCESSIBILITY_OFF to "Protection was disabled",
            TYPE_ACCESSIBILITY_RESTORED to "Accessibility turned back on",
            TYPE_BLOCK_BYPASS to "A blocked app stayed on screen",
            TYPE_PIN_LOCKOUT to "Too many wrong parent-PIN tries",
            TYPE_SETUP_INCOMPLETE to "Setup is not finished yet",
            TYPE_MIUI_LAUNCH_BLOCKED to "The phone blocked an OSRA screen",
            TYPE_LOCATION_DISABLED to "Location was turned off",
            TYPE_LOCATION_RESTORED to "Location was turned back on",
            TYPE_BATTERY_EXEMPTION_LOST to "Battery setting needs attention",
            TYPE_NOTIFICATIONS_OFF to "OSRA Kids notifications are off",
            TYPE_BATTERY_SETTING_OPENED to "OSRA's battery setting was opened",
            TYPE_PRECISE_LOCATION_OFF to "Precise location was switched off",
        )
        private val BODIES = mapOf(
            TYPE_ACCESSIBILITY_OFF to "The OSRA accessibility service was turned off on this device",
            TYPE_ACCESSIBILITY_RESTORED to "Accessibility is back on for this device. Protection has resumed.",
            TYPE_ADMIN_REMOVED to "OSRA's device-admin rights were turned off on this device. Uninstall is no longer blocked.",
            TYPE_GUARD_TRIGGERED to "A protection-removal screen was opened on this device and the PIN was asked for.",
            TYPE_VPN_REVOKED to "OSRA's web filter (VPN) was disconnected on this device — another VPN app took over or it was turned off in Settings. Web filtering is off until it is reconnected.",
            TYPE_BLOCK_BYPASS to "A blocked app stayed visible in picture-in-picture or split screen after the block screen was shown twice.",
            TYPE_SETUP_INCOMPLETE to "Some required permissions are still missing on this device. Protection will start once setup finishes.",
            TYPE_MIUI_LAUNCH_BLOCKED to com.familyshield.agent.setup.MiuiLaunchBackstopPolicy.ALERT_BODY,
            TYPE_LOCATION_DISABLED to "Location services were turned off on this device. Other apps are blocked until location is turned back on.",
            TYPE_LOCATION_RESTORED to "Location is back on for this device. Normal use has resumed.",
            TYPE_NOTIFICATIONS_OFF to "OSRA Kids can't show its notice on your child's phone, because its notifications are off. On that phone, open OSRA Kids and turn them on.",
            TYPE_BATTERY_EXEMPTION_LOST to "This phone is not letting OSRA run in the background, so protection may stop. On the phone, open OSRA and set Battery to \"No restrictions\".",
            TYPE_BATTERY_SETTING_OPENED to "The parent PIN was used on your child's device to change OSRA's battery setting. Device admin, which protects OSRA from being removed, is off until the last step is done. If you or another parent didn't do this, check the device.",
            TYPE_PRECISE_LOCATION_OFF to "This phone now shares only a rough location. Alerts for saved places may not arrive. On the phone, turn on precise location for OSRA Kids.",
        )

        /** Issue #175 / #1359: structured alert metadata (e.g. block bypass layout or MIUI accessibility recovery route). */
        internal fun metadataFor(
            type: String,
            app: String,
            layout: String,
            accessibilityState: String = "",
            recoveryRoute: String = "",
            batteryOpening: Map<String, String> = emptyMap(),
        ): Map<String, String> = when (type) {
            TYPE_BATTERY_SETTING_OPENED -> batteryOpening + ("type" to type)
            TYPE_BATTERY_EXEMPTION_LOST ->
                if (app == FINISH_SETUP) mapOf("type" to type, "finishSetup" to "true") else mapOf("type" to type)
            TYPE_BLOCK_BYPASS -> mapOf("type" to type, "app" to app, "layout" to layout)
            TYPE_SETUP_INCOMPLETE -> mapOf("type" to type, "missingGrants" to app)
            TYPE_MIUI_LAUNCH_BLOCKED -> mapOf(
                "type" to type,
                "surface" to com.familyshield.agent.setup.MiuiBackstopSurface.fromWire(app).wire,
            )
            TYPE_ACCESSIBILITY_OFF -> buildMap {
                put("type", type)
                if (accessibilityState.isNotBlank()) put("accessibilityState", accessibilityState)
                if (recoveryRoute.isNotBlank()) put("recoveryRoute", recoveryRoute)
            }
            else -> mapOf("type" to type)
        }

        /** Counted again for every try, because the alert may go out long after the PIN was typed. */
        private fun batteryOpening(context: Context, type: String, app: String, eventAtMs: Long): Map<String, String> =
            if (type != TYPE_BATTERY_SETTING_OPENED) {
                emptyMap()
            } else {
                com.familyshield.agent.setup.BatteryOpening.metadata(
                    raw = app,
                    eventAtMs = eventAtMs,
                    nowElapsedMs = android.os.SystemClock.elapsedRealtime(),
                    nowMs = System.currentTimeMillis(),
                    nowBootCount = com.familyshield.agent.telemetry.BootClock.bootCountNow(context),
                )
            }

        /**
         * #813 review (Claude): the dedupe key as a pure function, so a test can drive it. It used to be computed
         * inline, and a row that only read the source could not tell a deleted branch from a wired one — the two
         * types below were exactly that mistake.
         */
        internal fun dedupeKeyFor(
            type: String,
            deviceId: String?,
            guardWindow: GuardAttemptWindow.State?,
            app: String,
            layout: String,
            eventAtMs: Long,
            adminRemovedAtMs: Long,
            attemptCount: Int = 0,
        ): String? = when (type) {
            TYPE_ADMIN_REMOVED -> TamperAlertDedupe.adminRemovalKey(deviceId, adminRemovedAtMs)
            TYPE_GUARD_TRIGGERED -> guardWindow?.let { TamperAlertDedupe.guardAggregateKey(deviceId, it.windowStartMs) }
            TYPE_BLOCK_BYPASS -> TamperAlertDedupe.blockBypassKey(deviceId, app, layout, eventAtMs)
            TYPE_ACCESSIBILITY_OFF -> TamperAlertDedupe.accessibilityOffKey(deviceId, eventAtMs)
            TYPE_ACCESSIBILITY_RESTORED -> eventAtMs.takeIf { it > 0L }?.let { TamperAlertDedupe.accessibilityRestoredKey(deviceId, it) }
            // #792 B1, landed with the #813 fold as Claude and Antigravity asked: a lockout key carries the instant
            // and the count, so the next lockout is a new key and a retry of this one is not.
            TYPE_PIN_LOCKOUT -> TamperAlertDedupe.pinLockoutKey(deviceId, eventAtMs, attemptCount)
            // #1305 Item 30 (Ahmed 7298977662): key VPN revocation on its event instant; pre-upgrade jobs
            // without eventAtMs (<= 0) stay null rather than colliding on 0.
            TYPE_VPN_REVOKED -> eventAtMs.takeIf { it > 0L }?.let { TamperAlertDedupe.vpnRevokedKey(deviceId, it) }
            TYPE_SETUP_INCOMPLETE -> deviceId?.takeIf { it.isNotBlank() }?.let { "setup_incomplete:$it" }
            TYPE_MIUI_LAUNCH_BLOCKED -> {
                val instantMs = if (eventAtMs > 0L) eventAtMs else System.currentTimeMillis()
                val dayUtc = java.time.Instant.ofEpochMilli(instantMs)
                    .atOffset(java.time.ZoneOffset.UTC)
                    .toLocalDate()
                    .toString()
                com.familyshield.agent.setup.MiuiLaunchBackstopPolicy.dedupeKey(
                    deviceId = deviceId,
                    surface = com.familyshield.agent.setup.MiuiBackstopSurface.fromWire(app),
                    dayUtc = dayUtc,
                )
            }
            TYPE_LOCATION_DISABLED -> eventAtMs.takeIf { it > 0L }?.let { TamperAlertDedupe.locationDisabledKey(deviceId, it) }
            TYPE_LOCATION_RESTORED -> eventAtMs.takeIf { it > 0L }?.let { TamperAlertDedupe.locationRestoredKey(deviceId, it) }
            TYPE_NOTIFICATIONS_OFF -> eventAtMs.takeIf { it > 0L }?.let { TamperAlertDedupe.notificationsOffKey(deviceId, it) }
            // #1707: one row per episode; a retry of the same episode carries the same instant.
            TYPE_BATTERY_EXEMPTION_LOST ->
                eventAtMs.takeIf { it > 0L }?.let { TamperAlertDedupe.batteryExemptionLostKey(deviceId, it) }
            // ADR-0098: one row per use of the PIN, also for a second one in the same hour.
            TYPE_BATTERY_SETTING_OPENED ->
                eventAtMs.takeIf { it > 0L }?.let { TamperAlertDedupe.batterySettingOpenedKey(deviceId, it) }
            TYPE_PRECISE_LOCATION_OFF ->
                eventAtMs.takeIf { it > 0L }?.let { TamperAlertDedupe.preciseLocationOffKey(deviceId, it) }
            else -> null
        }

        /**
         * #1658 Part B (Ahmed 7619096332): distinguishes TLS/SSL failures (`SSLException`, a subclass
         * of `IOException`) from plain offline/connectivity `IOException` so a broken TLS path caps
         * retries instead of spinning every 60 s forever.
         */
        internal fun isTlsException(error: Throwable): Boolean {
            var current: Throwable? = error
            var depth = 0
            while (current != null && depth < 8) {
                if (current is javax.net.ssl.SSLException) return true
                current = current.cause
                depth += 1
            }
            return false
        }

        /**
         * #1900: whether a try failed before the server judged the alert itself: no connection, a server fault
         * (5xx), or an answer that only asks to come back later (408, 429) or is about the phone's signature
         * (401). Such a try is repeated like an offline one. Any other 4xx is a refusal and counts.
         */
        internal fun failedOnTheWay(error: Throwable): Boolean = when (error) {
            is java.io.IOException -> true
            is retrofit2.HttpException -> error.code() >= 500 || error.code() in RETRY_LATER_STATUSES
            else -> false
        }

        private val RETRY_LATER_STATUSES = setOf(401, 408, 429)

        /**
         * Decides how failing attempt N should proceed:
         *
         * - Failures on the way, see [failedOnTheWay] (`networkError = true`, `tlsError = false`), retry linearly
         *   without cap so an offline phone delivers promptly when connectivity returns.
         * - TLS/SSL failures (`tlsError = true`, Ahmed #1659 / osra-security#149) retry linearly for
         *   the first [MAX_TLS_ATTEMPTS_PER_ALERT] attempts (10 linear 60 s steps: 1+2+...+9 = ~45 min),
         *   then switch to [RetryAction.SLOW_BACKOFF_REENQUEUE] (15-minute delayed re-enqueue cadence)
         *   indefinitely — conserving battery while NEVER dropping any tamper alert (including
         *   accessibility-off/restored, VPN-revoked, block-bypass, PIN-lockout, and setup-incomplete).
         * - Accessibility unbind and restored alerts (`TYPE_ACCESSIBILITY_OFF`,
         *   `TYPE_ACCESSIBILITY_RESTORED`) never give up.
         */
        internal fun retryActionFor(
            type: String,
            runAttemptCount: Int,
            networkError: Boolean = false,
            tlsError: Boolean = false,
            tlsSlowMode: Boolean = false,
        ): RetryAction {
            if (tlsError) {
                return if (!tlsSlowMode && runAttemptCount < MAX_TLS_ATTEMPTS_PER_ALERT) {
                    RetryAction.RETRY_LINEAR
                } else {
                    RetryAction.SLOW_BACKOFF_REENQUEUE
                }
            }
            return if (
                networkError ||
                type == TYPE_ACCESSIBILITY_OFF ||
                type == TYPE_ACCESSIBILITY_RESTORED ||
                runAttemptCount < MAX_ATTEMPTS_PER_ALERT
            ) {
                RetryAction.RETRY_LINEAR
            } else {
                RetryAction.GIVE_UP
            }
        }

        /** True whenever attempt N keeps trying (either linearly or on the slowed 15-minute TLS cadence). */
        internal fun shouldRetry(
            type: String,
            runAttemptCount: Int,
            networkError: Boolean = false,
            tlsError: Boolean = false,
            tlsSlowMode: Boolean = false,
        ): Boolean = retryActionFor(type, runAttemptCount, networkError, tlsError, tlsSlowMode) != RetryAction.GIVE_UP

        /** #1658: linear retry step, so an offline phone tries again within minutes of reconnecting. */
        internal const val RETRY_BACKOFF_SECONDS = 60L

        /** How many times an ordinary tamper alert retries before giving up. */
        internal const val MAX_ATTEMPTS_PER_ALERT = 5

        /**
         * #1658 Part B + osra-security#149: fast linear TLS attempts (10 linear 60 s steps:
         * 1+2+...+9 = ~45 min total) before slowing down to [TLS_SLOW_RETRY_DELAY_SECONDS] (15 min)
         * indefinitely instead of ever dropping the alert.
         */
        internal const val MAX_TLS_ATTEMPTS_PER_ALERT = 10

        /** osra-security#149: slowed TLS retry cadence (15 minutes) after [MAX_TLS_ATTEMPTS_PER_ALERT]. */
        internal const val TLS_SLOW_RETRY_DELAY_SECONDS = 15L * 60L

        private const val KEY_TLS_SLOW_MODE = "tls_slow_mode"

        /**
         * Issue #227 D1 (Claude's review): one unique name per type meant a new window's enqueue
         * **cancelled the previous window's pending retry**, so attempts made while the phone was
         * offline were dropped as soon as the child tried again in the next window. Guard alerts are
         * therefore unique per window: REPLACE still coalesces inside a window (newest count wins),
         * and a new window no longer cancels the old one. Every other type keeps the old name.
         */
        /**
         * The sentence the parent reads. #792 (Antigravity B1): a \`TYPE_PIN_LOCKOUT\` never reaches
         * [GuardAttemptWindow.body], which ignores the detail above a count of one and would replace the
         * lockout sentence with the protection-screen aggregation.
         */
        internal fun bodyFor(type: String, detail: String, window: GuardAttemptWindow.State?): String = when {
            type == TYPE_GUARD_TRIGGERED && window != null && window.count > 1 ->
                GuardAttemptWindow.body(window.count, window.screens, detail)
            else -> detail.ifBlank { BODIES[type] ?: "" }
        }

        internal fun uniqueWorkName(type: String, windowStartMs: Long, app: String = ""): String = when {
            type == TYPE_GUARD_TRIGGERED && windowStartMs > 0L -> "tamper_alert_${type}_$windowStartMs"
            // Issue #175: one bypass per episode; a second app's episode must not cancel the first's retry.
            type == TYPE_BLOCK_BYPASS -> "tamper_alert_${type}_${app}_$windowStartMs"
            // #792 B1: eventAtMs arrives as windowStartMs for this type; one work item per lockout.
            type == TYPE_PIN_LOCKOUT && windowStartMs > 0L -> "tamper_alert_${type}_$windowStartMs"
            // U1: one work item per unbind, so a second one cannot cancel the first one's retry.
            (type == TYPE_ACCESSIBILITY_OFF || type == TYPE_ACCESSIBILITY_RESTORED) && windowStartMs > 0L ->
                "tamper_alert_${type}_$windowStartMs"
            // Issue #1236: keep Lock, Block, and Guard backstop alerts on independent work chains.
            type == TYPE_MIUI_LAUNCH_BLOCKED ->
                "tamper_alert_${type}_${com.familyshield.agent.setup.MiuiBackstopSurface.fromWire(app).wire}"
            // #1305 Item 30: one work item per VPN revocation instant so a new disconnect cannot cancel an older retry.
            type == TYPE_VPN_REVOKED && windowStartMs > 0L -> "tamper_alert_${type}_$windowStartMs"
            // #1438: one work item per location off/on transition so a rapid toggle never cancels the off-alert retry.
            (type == TYPE_LOCATION_DISABLED || type == TYPE_LOCATION_RESTORED) && windowStartMs > 0L ->
                "tamper_alert_${type}_$windowStartMs"
            // #1707: one work item per battery episode, so a later episode cannot cancel this one's retry.
            (type == TYPE_BATTERY_EXEMPTION_LOST || type == TYPE_BATTERY_SETTING_OPENED || type == TYPE_PRECISE_LOCATION_OFF ||
                type == TYPE_NOTIFICATIONS_OFF) && windowStartMs > 0L -> "tamper_alert_${type}_$windowStartMs"
            else -> "tamper_alert_$type"
        }

        /**
         * #792 (Antigravity B1, to land with the #813 fold as Claude ordered): which instant names the work item.
         * Event-keyed types carry their own event instant — block bypass, unbind (U1), lockout (B1), VPN
         * revocation (#1305 Item 30), and location off/on transitions (#1438); everything else is aggregated by
         * the guard window.
         */
        internal fun workNameInstant(type: String, eventAtMs: Long, windowStartMs: Long): Long =
            if (type == TYPE_BLOCK_BYPASS ||
                type == TYPE_PIN_LOCKOUT ||
                type == TYPE_ACCESSIBILITY_OFF ||
                type == TYPE_ACCESSIBILITY_RESTORED ||
                type == TYPE_VPN_REVOKED ||
                type == TYPE_LOCATION_DISABLED ||
                type == TYPE_LOCATION_RESTORED ||
                type == TYPE_BATTERY_EXEMPTION_LOST ||
                type == TYPE_BATTERY_SETTING_OPENED ||
                type == TYPE_PRECISE_LOCATION_OFF ||
                type == TYPE_NOTIFICATIONS_OFF
            ) {
                eventAtMs
            } else {
                windowStartMs
            }

        /** Everything a job knows about its alert. */
        internal fun inputOf(
            type: String,
            detail: String,
            eventAtMs: Long,
            windowStartMs: Long,
            attemptCount: Int,
            screens: List<String>,
            app: String,
            layout: String,
            accessibilityState: String,
            recoveryRoute: String,
            recheckBeforeSend: Boolean,
            originDeviceId: String?,
        ): Data = workDataOf(
            KEY_TYPE to type,
            KEY_DETAIL to detail,
            KEY_EVENT_AT_MS to eventAtMs,
            KEY_WINDOW_START_MS to windowStartMs,
            KEY_ATTEMPT_COUNT to attemptCount,
            KEY_SCREENS to GuardAttemptWindow.encodeScreens(screens),
            KEY_APP to app,
            KEY_LAYOUT to layout,
            KEY_ACCESSIBILITY_STATE to accessibilityState,
            KEY_RECOVERY_ROUTE to recoveryRoute,
            KEY_RECHECK_BEFORE_SEND to recheckBeforeSend,
            KEY_ORIGIN_DEVICE_ID to originDeviceId,
        )

        /** A copy of everything the job was given, so no value can be forgotten here. The two below change on purpose. */
        internal fun copyOfInput(input: Data): Data = Data.Builder()
            .putAll(input)
            // Past any brief-unbind grace window; never re-suppress.
            .putBoolean(KEY_RECHECK_BEFORE_SEND, false)
            .putBoolean(KEY_TLS_SLOW_MODE, true)
            .build()

        /**
         * Enqueues one expedited alert of [type]; a second enqueue of the same type replaces the
         * first. For [TYPE_GUARD_TRIGGERED], [windowStartMs] and [attemptCount] identify the
         * per-window aggregate row and its count (issue #227).
         */
        fun enqueue(
            context: Context,
            type: String,
            detail: String = "",
            eventAtMs: Long = 0L,
            windowStartMs: Long = 0L,
            attemptCount: Int = 0,
            screens: List<String> = emptyList(),
            app: String = "",
            layout: String = "",
            accessibilityState: String = "",
            recoveryRoute: String = "",
            initialDelaySeconds: Long = 0L,
            recheckBeforeSend: Boolean = false,
            existingWorkPolicy: ExistingWorkPolicy = ExistingWorkPolicy.REPLACE,
        ) = enqueue(
            origin = originNow(context),
            context = context,
            type = type,
            detail = detail,
            eventAtMs = eventAtMs,
            windowStartMs = windowStartMs,
            attemptCount = attemptCount,
            screens = screens,
            app = app,
            layout = layout,
            accessibilityState = accessibilityState,
            recoveryRoute = recoveryRoute,
            initialDelaySeconds = initialDelaySeconds,
            recheckBeforeSend = recheckBeforeSend,
            existingWorkPolicy = existingWorkPolicy,
        )

        /** The pairing an alert belongs to, read when it is raised. Never throws: what can't be read is "unknown". */
        private fun originNow(context: Context): AlertPairing.Origin = runCatching {
            AlertPairing.of(context).originOf(
                runCatching {
                    EntryPointAccessors.fromApplication(
                        context.applicationContext,
                        WorkerEntryPoint::class.java,
                    ).agentSettings().deviceIdSync()
                }.getOrNull(),
            )
        }.getOrElse { AlertPairing.Origin(null, AlertPairing.UNKNOWN_UNREAD) }

        /** A removal of the admin that is noticed now, with the pairing the phone is in. */
        internal fun adminRemovedNow(context: Context): AdminRemovedEvent {
            val atMs = System.currentTimeMillis()
            val origin = originNow(context)
            return AdminRemovedEvent(atMs, origin.deviceId, origin.tag)
        }

        /** The admin is gone and nothing told us. An event that is written down already is that one. */
        internal fun adminRemovedWithoutNotice(context: Context): AdminRemovedEvent =
            TamperState.adminRemovedOr(context, adminRemovedNow(context))

        /** The alert can wait through a new pairing, so the job is given the pairing of the event, not today's. */
        internal fun enqueue(context: Context, event: AdminRemovedEvent) {
            enqueue(origin = event.origin, context = context, type = TYPE_ADMIN_REMOVED, eventAtMs = event.atMs)
        }

        /** Null: nothing is sent or marked here, and the queued job decides by the same rule. */
        private suspend fun directTarget(context: Context, origin: AlertPairing.Origin, settings: AgentSettings): DirectAlertGate.Target? =
            DirectAlertGate(AlertPairing.of(context), origin).target(
                decision = { settings.classifyPairingState() },
                childId = { settings.childId() },
                deviceId = { settings.deviceId() },
            )

        private fun enqueue(
            origin: AlertPairing.Origin,
            context: Context,
            type: String,
            detail: String = "",
            eventAtMs: Long = 0L,
            windowStartMs: Long = 0L,
            attemptCount: Int = 0,
            screens: List<String> = emptyList(),
            app: String = "",
            layout: String = "",
            accessibilityState: String = "",
            recoveryRoute: String = "",
            initialDelaySeconds: Long = 0L,
            recheckBeforeSend: Boolean = false,
            existingWorkPolicy: ExistingWorkPolicy = ExistingWorkPolicy.REPLACE,
        ) {
            if (origin.deviceId == null) Log.w(TAG, "tamper alert '$type' queued, its pairing couldn't be read")
            val builder = OneTimeWorkRequestBuilder<TamperAlertWorker>()
                .apply { origin.tag?.let(::addTag) }
                // #1658: no network constraint. With OSRA's VPN up, Android can leave a CONNECTED job waiting for
                // hours while the phone is online (Redmi 4 and 10 Dec), so the alert never went out. The worker tries
                // the POST instead. A network failure always retries (see shouldRetry), and linear backoff keeps the
                // first try after a reconnect within minutes, not the hours exponential backoff reaches
                // (osra-security#29).
                .setBackoffCriteria(BackoffPolicy.LINEAR, RETRY_BACKOFF_SECONDS, TimeUnit.SECONDS)
                .setInputData(
                    inputOf(
                        type = type,
                        detail = detail,
                        eventAtMs = eventAtMs,
                        windowStartMs = windowStartMs,
                        attemptCount = attemptCount,
                        screens = screens,
                        app = app,
                        layout = layout,
                        accessibilityState = accessibilityState,
                        recoveryRoute = recoveryRoute,
                        recheckBeforeSend = recheckBeforeSend,
                        originDeviceId = origin.deviceId,
                    ),
                )
            if (AccessibilityRecoveryPolicy.shouldUseExpeditedWork(initialDelaySeconds)) {
                builder.setExpedited(OutOfQuotaPolicy.RUN_AS_NON_EXPEDITED_WORK_REQUEST)
            } else {
                builder.setInitialDelay(initialDelaySeconds, TimeUnit.SECONDS)
            }
            val request = builder.build()
            WorkManager.getInstance(context).enqueueUniqueWork(
                // U1 (Antigravity) for the unbind and #792 B1 for the lockout: without this both types passed 0L and
                // every event of the type collapsed onto one static work name, cancelling the previous one's retry.
                uniqueWorkName(type, workNameInstant(type, eventAtMs, windowStartMs), app),
                existingWorkPolicy,
                request,
            )
        }

        private const val DIRECT_ALERT_TIMEOUT_MS = 4_000L

        /**
         * Ahmed's 1499 fail 5: the admin-removed alert posted straight from [GuardianAdminReceiver.onDisabled].
         * An uninstall follows the removal within seconds and drops any queued WorkManager job, and on a phone
         * whose WorkManager network constraint is stuck (osra-security#78) the queued job never ran at all. Shares
         * [DISPATCH_MUTEX] and the worker's dedupe key, so the queued worker skips once this one lands.
         * Throws on failure; the caller bounds it with a timeout and keeps the queued worker as the fallback.
         */
        internal suspend fun postAdminRemovedNow(context: Context, event: AdminRemovedEvent): Boolean {
            val entry = EntryPointAccessors.fromApplication(context.applicationContext, WorkerEntryPoint::class.java)
            return sendAdminRemoved(context, event, entry.agentSettings()) { entry.apiService().postInternalAlert(it) }
        }

        /** [postAdminRemovedNow] with the settings and the request given to it. */
        internal suspend fun sendAdminRemoved(
            context: Context,
            event: AdminRemovedEvent,
            settings: AgentSettings,
            post: suspend (AlertDto) -> Unit,
        ): Boolean {
            val appContext = context.applicationContext
            val target = directTarget(appContext, event.origin, settings) ?: return false
            val childId = target.childId
            val deviceId = target.deviceId
            com.familyshield.agent.setup.SetupCompletionStore.seedUpgradeLatchIfNeeded(appContext, deviceId)
            if (!com.familyshield.agent.setup.SetupCompletionStore.isCompletedForDevice(appContext, deviceId)) return false
            val dedupeKey = dedupeKeyFor(
                type = TYPE_ADMIN_REMOVED,
                deviceId = deviceId,
                guardWindow = null,
                app = "",
                layout = "",
                eventAtMs = 0L,
                adminRemovedAtMs = event.atMs,
            )
            val dispatcher = TamperAlertDispatcher(
                wasPosted = { TamperState.isTamperAlertPosted(appContext, it) },
                recordPosted = { TamperState.markTamperAlertPosted(appContext, it) },
            )
            val posted = DISPATCH_MUTEX.withLock {
                dispatcher.dispatch(dedupeKey) {
                    post(
                        AlertDto(
                            childId = childId,
                            deviceId = deviceId,
                            severity = severityFor(TYPE_ADMIN_REMOVED),
                            category = "tamper",
                            title = TITLES[TYPE_ADMIN_REMOVED] ?: "Device admin was removed",
                            body = bodyFor(TYPE_ADMIN_REMOVED, "", null),
                            metadata = metadataFor(TYPE_ADMIN_REMOVED, "", ""),
                            dedupeKey = dedupeKey,
                        ),
                    )
                }
            }
            TamperState.adminRemovedDone(appContext, event)
            if (posted) Log.i(TAG, "admin-removed tamper alert sent directly from onDisabled")
            return posted
        }

        private val DISPATCH_MUTEX = kotlinx.coroutines.sync.Mutex()
        private val directAlertScope = kotlinx.coroutines.CoroutineScope(
            kotlinx.coroutines.SupervisorJob() + kotlinx.coroutines.Dispatchers.IO,
        )

        /**
         * osra-security#78 (Ahmed review): enqueues the durable expedited [TamperAlertWorker] **and**
         * launches an immediate bounded (`4 s`) direct HTTP POST sharing [DISPATCH_MUTEX] and
         * [TamperAlertDedupe] (`postKey` / `dedupeKey`) so an online parent receives the alert before
         * deactivation confirmation without risking duplicate sends or hijacking ordered-broadcast state.
         */
        fun enqueueAndPostGuardTriggeredImmediately(
            context: Context,
            detail: String,
            window: GuardAttemptWindow.State,
        ) {
            val appContext = context.applicationContext
            val origin = originNow(appContext)
            runCatching {
                enqueue(
                    origin = origin,
                    context = appContext,
                    type = TYPE_GUARD_TRIGGERED,
                    detail = detail,
                    windowStartMs = window.windowStartMs,
                    attemptCount = window.count,
                    screens = window.screens,
                )
            }.onFailure { Log.w(TAG, "could not enqueue expedited guard alert", it) }

            directAlertScope.launch {
                runCatching {
                    kotlinx.coroutines.withTimeout(DIRECT_ALERT_TIMEOUT_MS) {
                        val entry = EntryPointAccessors.fromApplication(appContext, WorkerEntryPoint::class.java)
                        val settings = entry.agentSettings()
                        val target = directTarget(appContext, origin, settings) ?: return@withTimeout
                        val childId = target.childId
                        val deviceId = target.deviceId
                        com.familyshield.agent.setup.SetupCompletionStore.seedUpgradeLatchIfNeeded(appContext, deviceId)
                        if (!com.familyshield.agent.setup.SetupCompletionStore.isCompletedForDevice(appContext, deviceId)) {
                            return@withTimeout
                        }
                        val dedupeKey = TamperAlertDedupe.guardAggregateKey(deviceId, window.windowStartMs)
                        val postKey = TamperAlertDedupe.guardPostKey(deviceId, window)
                        val dispatcher = TamperAlertDispatcher(
                            wasPosted = { TamperState.isTamperAlertPosted(appContext, it) },
                            recordPosted = { TamperState.markTamperAlertPosted(appContext, it) },
                        )
                        DISPATCH_MUTEX.withLock {
                            val postedNow = dispatcher.dispatch(postKey) {
                                entry.apiService().postInternalAlert(
                                    AlertDto(
                                        childId = childId,
                                        deviceId = deviceId,
                                        severity = "critical",
                                        category = "tamper",
                                        title = TITLES[TYPE_GUARD_TRIGGERED] ?: "Someone tried to remove protection",
                                        body = bodyFor(TYPE_GUARD_TRIGGERED, detail, window),
                                        metadata = metadataFor(TYPE_GUARD_TRIGGERED, "", ""),
                                        dedupeKey = dedupeKey,
                                        attemptCount = window.count,
                                    ),
                                )
                            }
                            if (postedNow) {
                                Log.i(
                                    TAG,
                                    "guard tamper alert sent directly (${TamperAlertDedupe.formatDirectGuardSentFields(dedupeKey, deviceId, window, detail)})",
                                )
                            }
                        }
                    }
                }.onFailure { Log.w(TAG, "direct guard tamper alert failed; expedited worker will retry", it) }
            }
        }

        /**
         * #1438: enqueues the durable expedited [TamperAlertWorker] **and** attempts an immediate
         * bounded (`4 s`) direct HTTP POST sharing [DISPATCH_MUTEX] and [TamperAlertDedupe] so the
         * parent is alerted within seconds when location is turned off or back on, with guaranteed
         * deduplication and offline WorkManager retry.
         */
        fun enqueueAndPostLocationEventImmediately(
            context: Context,
            type: String,
            eventAtMs: Long,
        ) {
            if (type != TYPE_LOCATION_DISABLED && type != TYPE_LOCATION_RESTORED) return
            val appContext = context.applicationContext
            val origin = originNow(appContext)
            runCatching {
                enqueue(
                    origin = origin,
                    context = appContext,
                    type = type,
                    eventAtMs = eventAtMs,
                )
            }.onFailure { Log.w(TAG, "could not enqueue expedited location tamper alert '$type'", it) }

            directAlertScope.launch {
                runCatching {
                    kotlinx.coroutines.withTimeout(DIRECT_ALERT_TIMEOUT_MS) {
                        val entry = EntryPointAccessors.fromApplication(appContext, WorkerEntryPoint::class.java)
                        val settings = entry.agentSettings()
                        val target = directTarget(appContext, origin, settings) ?: return@withTimeout
                        val childId = target.childId
                        val deviceId = target.deviceId
                        com.familyshield.agent.setup.SetupCompletionStore.seedUpgradeLatchIfNeeded(appContext, deviceId)
                        if (!com.familyshield.agent.setup.SetupCompletionStore.isCompletedForDevice(appContext, deviceId)) {
                            return@withTimeout
                        }
                        val dedupeKey = dedupeKeyFor(
                            type = type,
                            deviceId = deviceId,
                            guardWindow = null,
                            app = "",
                            layout = "",
                            eventAtMs = eventAtMs,
                            adminRemovedAtMs = 0L,
                        )
                        val dispatcher = TamperAlertDispatcher(
                            wasPosted = { TamperState.isTamperAlertPosted(appContext, it) },
                            recordPosted = { TamperState.markTamperAlertPosted(appContext, it) },
                        )
                        DISPATCH_MUTEX.withLock {
                            val postedNow = dispatcher.dispatch(dedupeKey) {
                                entry.apiService().postInternalAlert(
                                    AlertDto(
                                        childId = childId,
                                        deviceId = deviceId,
                                        severity = severityFor(type),
                                        category = "tamper",
                                        title = TITLES[type] ?: "Protection was changed",
                                        body = bodyFor(type, "", null),
                                        metadata = metadataFor(type, "", ""),
                                        dedupeKey = dedupeKey,
                                    ),
                                )
                            }
                            if (postedNow) {
                                Log.i(
                                    TAG,
                                    "location tamper alert '$type' sent directly (dedupeKey=${TamperAlertDedupe.maskDedupeKey(dedupeKey, deviceId)})",
                                )
                            }
                        }
                    }
                }.onFailure { Log.w(TAG, "direct location tamper alert '$type' failed; expedited worker will retry", it) }
            }
        }

        /**
         * #1658 Part B (item 3): direct-POST-first helper for the 5 tamper alert types that
         * previously relied solely on WorkManager (`TYPE_VPN_REVOKED`, `TYPE_ACCESSIBILITY_OFF`,
         * `TYPE_BLOCK_BYPASS`, `TYPE_PIN_LOCKOUT`, `TYPE_SETUP_INCOMPLETE`).
         *
         * Always enqueues the durable expedited [TamperAlertWorker] first for offline/retry safety,
         * then launches a bounded (`4 s`) direct HTTP POST sharing [DISPATCH_MUTEX],
         * [TamperAlertDispatcher], and the exact same `dedupeKey`/`postKey` and setup guards as
         * [doWork]. If the direct POST lands first, the queued worker skips via `TamperState`.
         */
        fun enqueueAndPostImmediately(
            context: Context,
            type: String,
            detail: String = "",
            eventAtMs: Long = 0L,
            attemptCount: Int = 0,
            app: String = "",
            layout: String = "",
            accessibilityState: String = "",
            recoveryRoute: String = "",
            existingWorkPolicy: ExistingWorkPolicy = ExistingWorkPolicy.REPLACE,
        ) {
            val appContext = context.applicationContext
            // Read once, here: the queued job and the direct send belong to the same pairing.
            val origin = originNow(appContext)
            runCatching {
                enqueue(
                    origin = origin,
                    context = appContext,
                    type = type,
                    detail = detail,
                    eventAtMs = eventAtMs,
                    attemptCount = attemptCount,
                    app = app,
                    layout = layout,
                    accessibilityState = accessibilityState,
                    recoveryRoute = recoveryRoute,
                    existingWorkPolicy = existingWorkPolicy,
                )
            }.onFailure { Log.w(TAG, "could not enqueue expedited tamper alert '$type'", it) }

            directAlertScope.launch {
                runCatching {
                    kotlinx.coroutines.withTimeout(DIRECT_ALERT_TIMEOUT_MS) {
                        val entry = EntryPointAccessors.fromApplication(appContext, WorkerEntryPoint::class.java)
                        val settings = entry.agentSettings()
                        // Anything but a clear yes is left to the queued job, which waits or drops by the same rule.
                        val target = directTarget(appContext, origin, settings) ?: return@withTimeout
                        val childId = target.childId
                        val deviceId = target.deviceId
                        com.familyshield.agent.setup.SetupCompletionStore.seedUpgradeLatchIfNeeded(appContext, deviceId)
                        val setupCompleted = com.familyshield.agent.setup.SetupCompletionStore.isCompletedForDevice(appContext, deviceId)
                        val upgradeSeeded = com.familyshield.agent.setup.SetupCompletionStore.isUpgradeSeededForDevice(appContext, deviceId)
                        if (type == TYPE_SETUP_INCOMPLETE &&
                            com.familyshield.agent.setup.FirstRunOrderPolicy.shouldDropSetupIncompleteAtSendTime(
                                setupCompletedOnce = setupCompleted,
                                upgradeSeededWithMissingGrants = upgradeSeeded,
                            )
                        ) {
                            return@withTimeout
                        }
                        if (type != TYPE_SETUP_INCOMPLETE && !setupCompleted) {
                            return@withTimeout
                        }
                        val dedupeKey = dedupeKeyFor(
                            type = type,
                            deviceId = deviceId,
                            guardWindow = null,
                            app = app,
                            layout = layout,
                            eventAtMs = eventAtMs,
                            adminRemovedAtMs = 0L,
                            attemptCount = attemptCount,
                        )
                        val postKey = when {
                            type == TYPE_SETUP_INCOMPLETE && dedupeKey != null ->
                                "$dedupeKey:${app.ifBlank { detail }}"
                            else -> dedupeKey
                        }
                        if (type == TYPE_ACCESSIBILITY_OFF) {
                            runCatching {
                                settings.recordAccessibilityEnabled(false)
                                settings.recordTamperAlert(
                                    com.familyshield.agent.receivers.AccessibilityOffPolicy.TYPE,
                                    eventAtMs,
                                )
                            }
                        }
                        val dispatcher = TamperAlertDispatcher(
                            wasPosted = { TamperState.isTamperAlertPosted(appContext, it) },
                            recordPosted = { TamperState.markTamperAlertPosted(appContext, it) },
                        )
                        DISPATCH_MUTEX.withLock {
                            val postedNow = dispatcher.dispatch(postKey) {
                                entry.apiService().postInternalAlert(
                                    AlertDto(
                                        childId = childId,
                                        deviceId = deviceId,
                                        severity = severityFor(type),
                                        category = "tamper",
                                        title = TITLES[type] ?: "Protection was changed",
                                        body = bodyFor(type, detail, null),
                                        metadata = metadataFor(
                                            type,
                                            app,
                                            layout,
                                            accessibilityState,
                                            recoveryRoute,
                                            batteryOpening(appContext, type, app, eventAtMs),
                                        ),
                                        dedupeKey = dedupeKey,
                                        attemptCount = when (type) {
                                            TYPE_PIN_LOCKOUT -> attemptCount.takeIf { it > 0 }
                                            else -> null
                                        },
                                    ),
                                )
                            }
                            if (type == TYPE_BATTERY_EXEMPTION_LOST) settings.markBatteryAlertDelivered(eventAtMs)
                            if (postedNow) {
                                if (type == TYPE_ACCESSIBILITY_OFF && eventAtMs > 0L) {
                                    AccessibilityRecoveryPolicy.recordOffPostedOrEmitRestored(
                                        withLock = { block -> TamperState.withAccessibilityRecoveryLock(block) },
                                        isServiceRunning = { com.familyshield.agent.services.AccessibilityMonitorService.isRunning },
                                        consumeReportedOff = { TamperState.consumeAccessibilityOffReportedAt(appContext) },
                                        recordOffReported = { TamperState.setAccessibilityOffReportedAt(appContext, eventAtMs) },
                                        emitRestored = { emitAccessibilityRestoredNow(appContext, eventAtMs) },
                                    )
                                }
                                Log.i(
                                    TAG,
                                    "tamper alert '$type' sent directly (dedupeKey=${TamperAlertDedupe.maskDedupeKey(dedupeKey, deviceId)})",
                                )
                            }
                        }
                    }
                }.onFailure { Log.w(TAG, "direct tamper alert '$type' failed; expedited worker will retry", it) }
            }
        }

        /**
         * #1706 / #1726 follow-up: enqueues the calm "back on" recovery alert and an immediate
         * telemetry upload once an `accessibility_off` POST lands after the service already rebound.
         */
        internal fun emitAccessibilityRestoredNow(context: Context, offAtMs: Long) {
            val appContext = context.applicationContext
            enqueue(appContext, TYPE_ACCESSIBILITY_RESTORED, eventAtMs = offAtMs)
            WorkManager.getInstance(appContext).enqueueUniqueWork(
                "telemetry_accessibility_restored",
                ExistingWorkPolicy.REPLACE,
                OneTimeWorkRequestBuilder<com.familyshield.agent.telemetry.TelemetryWorker>().build(),
            )
        }
    }
}
