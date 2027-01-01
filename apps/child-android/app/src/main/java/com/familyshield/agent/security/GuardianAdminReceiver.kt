package com.familyshield.agent.security

import android.app.admin.DeviceAdminReceiver
import android.content.Context
import android.content.Intent
import android.provider.Settings
import android.util.Log
import com.familyshield.agent.di.WorkerEntryPoint
import com.familyshield.agent.recovery.ServiceRecovery
import com.familyshield.agent.services.AccessibilityMonitorService
import com.familyshield.agent.setup.BatteryWayOut
import com.familyshield.agent.setup.SetupCompletionStore
import com.familyshield.agent.setup.SetupWithoutAdmin
import dagger.hilt.android.EntryPointAccessors
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.launch
import kotlinx.coroutines.withTimeoutOrNull

/**
 * Device Admin receiver (ADR-0010). Being an active admin is what lets the agent block uninstall
 * (the user must clear admin first, which we gate behind the parent PIN) and call `lockNow`.
 *
 * `onDisableRequested` returns the warning the OS shows when the child tries to turn admin off,
 * revives stopped background services (`ServiceRecovery.run`), and launches [TamperGuardTaskActivity]
 * when an unsanctioned deactivation is attempted (osra-security#78). `onDisabled` fires after admin
 * is actually removed — we record it so the next agent poll raises a tamper alert to the parent.
 *
 * The class name is itself operationally significant (issues #202 and #217): Samsung Knox keys its
 * admin registry by **component + user**, and a stale row for a previous component name refuses every
 * new activation through the system sheet with `Admin is already added`. A new component name is not in
 * that registry, so renaming the receiver is the recovery path — and the reason [COMPONENT_CLASS], the
 * manifest entry and `res/xml/device_admin.xml`'s consumer must move together.
 * `AdminReceiverContractTest` pins that.
 *
 * Renamed twice for the same reason: #209 moved `FamilyShieldDeviceAdmin` → `ParentalAdminReceiver`,
 * and #217 moved `ParentalAdminReceiver` → `GuardianAdminReceiver` after `dpm remove-active-admin`
 * stranded a Knox row on the Flip4. The root cause is the cleanup command, not the name — see
 * `docs/TESTING.md` §5, which no longer prescribes that command on a Samsung.
 */
class GuardianAdminReceiver : DeviceAdminReceiver() {

    override fun onEnabled(context: Context, intent: Intent) {
        Log.i(TAG, "device admin enabled")
        // A re-activation starts a new event; the next disable records its own timestamp.
        TamperState.forgetAdminRemoved(context)
        // Activation succeeded, so whatever an earlier parent-PIN removal recorded is no longer true.
        TamperState.setAdminRemovedByParent(context, false)
        // #1419: if an offline PIN-removal upload was still queued, drop it now that admin is back on.
        TamperState.clearPendingProtectionRemoved(context)
        TamperState.clearSanctionedRemovalPinVerified(context)
        runCatching { ProtectionRemovedWorker.cancel(context) }
            .onFailure { Log.w(TAG, "could not cancel pending protection-removed work", it) }
        runCatching {
            val settings = EntryPointAccessors.fromApplication(context.applicationContext, WorkerEntryPoint::class.java).agentSettings()
            SetupWithoutAdmin.noteAdminOn(context, settings.deviceIdSync())
        }.onFailure { Log.w(TAG, "could not note that device admin is on", it) }
        BatteryWayOut.onAdminChanged(context, active = true)
    }

    override fun onDisableRequested(context: Context, intent: Intent): CharSequence {
        val appContext = context.applicationContext
        runCatching {
            val entry = EntryPointAccessors.fromApplication(appContext, WorkerEntryPoint::class.java)
            val settings = entry.agentSettings()
            val paired = settings.isManagedWhenAlreadyActiveSync()
            val unlinkPending = settings.unlinkPendingSync()
            val setupCompleted = SetupCompletionStore.isCompletedForDevice(appContext, settings.deviceIdSync())
            val pinStatus = entry.parentPinStore().resolveStatus(
                deviceId = settings.deviceIdSync(),
                setupCompletedOnce = setupCompleted,
            )
            val pinConfigured = pinStatus.guardsArmed
            val removalReleased = entry.consentState().removalReleased()
            val nowMs = System.currentTimeMillis()
            val suppressed = GuardDebouncePolicy.suppress(
                nowMs = nowMs,
                lastGuardMs = lastDisableGuardMs,
                gateShowing = GuardGateState.showing,
                gateResumedSinceLaunch = GuardGateState.resumedSince(lastDisableGuardMs),
                gateMultiWindow = GuardGateState.multiWindow,
            )
            val canLaunch = Settings.canDrawOverlays(appContext) || AccessibilityMonitorService.isRunning
            when (
                AdminDisableRequestPolicy.decide(
                    paired = paired,
                    unlinkPending = unlinkPending,
                    setupCompletedOnce = setupCompleted,
                    pinConfigured = pinConfigured,
                    consentPaused = removalReleased,
                    nowMs = nowMs,
                    graceUntilMs = TamperState.graceUntil(appContext),
                    sanctionedUntilMs = TamperState.sanctionedRemovalUntil(appContext),
                    gateSuppressed = suppressed,
                    canLaunchFromBackground = canLaunch,
                )
            ) {
                AdminDisableRequestPolicy.Action.ALLOW_WITHOUT_GATE,
                AdminDisableRequestPolicy.Action.ALREADY_COVERED,
                -> Unit

                AdminDisableRequestPolicy.Action.LAUNCH_PIN_GATE,
                AdminDisableRequestPolicy.Action.RECORD_ATTEMPT_AND_BEST_EFFORT_GATE,
                -> {
                    lastDisableGuardMs = nowMs
                    runCatching { ServiceRecovery.run(appContext) }
                        .onFailure { Log.w(TAG, "service recovery on disable request failed", it) }
                    val attempt = GuardAttemptWindow.record(
                        TamperState.guardAttemptWindow(appContext),
                        nowMs,
                        TamperScreen.DEACTIVATE_ADMIN.name.lowercase(),
                    )
                    TamperState.setGuardAttemptWindow(appContext, attempt.state)
                    Log.i(
                        TAG,
                        "disable-request guard triggered: dispatching immediate + expedited alert (count=${attempt.state.count})",
                    )
                    TamperAlertWorker.enqueueAndPostGuardTriggeredImmediately(
                        appContext,
                        detail = "Screen: deactivate_admin in com.android.settings",
                        window = attempt.state,
                    )

                    runCatching {
                        appContext.startActivity(
                            Intent(appContext, TamperGuardTaskActivity::class.java)
                                .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TOP)
                                .putExtra(TamperGuardActivity.EXTRA_REASON, TamperGuardActivity.REASON_SETTINGS),
                        )
                    }.onFailure { Log.w(TAG, "could not launch TamperGuardTaskActivity on disable request", it) }
                }
            }
        }.onFailure { Log.w(TAG, "onDisableRequested guard handling failed", it) }

        return context.inAppLanguage().getString(com.familyshield.agent.R.string.device_admin_disable_warning)
    }

    override fun onDisabled(context: Context, intent: Intent) {
        val outcome = AdminDisabledPolicy.classify(
            nowMs = System.currentTimeMillis(),
            sanctionedUntilMs = TamperState.sanctionedRemovalUntil(context),
        )
        when (outcome) {
            AdminDisabledOutcome.SANCTIONED_PARENT_REMOVAL -> {
                val removedAtMs = System.currentTimeMillis()
                Log.i(TAG, "device admin disabled by the parent (PIN verified) — no alert")
                TamperState.setLastTier(context, ProtectionTier.NONE.name)
                // The removal is asynchronous: onDisabled is the only place it is confirmed, and the
                // open sanctioned window is what proves the parent asked for it.
                TamperState.setAdminRemovedByParent(context, true)
                // #1419 + Ahmed R3 security condition (#1422 7351921666) + osra-security#112 +
                // consume the one-shot verified-removal window flag once and resolve a single 3-way
                // ParentPinStatus snapshot. On SET: enqueue + send now; on UNVERIFIABLE: enqueue bound
                // pending notice for WorkManager retry with 0 immediate HTTP send; on CONFIRMED_ABSENT
                // or blank enrolment identity: do nothing.
                val entry = runCatching {
                    EntryPointAccessors.fromApplication(context.applicationContext, WorkerEntryPoint::class.java)
                }.getOrNull()
                val settings = entry?.agentSettings()
                GuardianAdminOnDisabledCoordinator.handleSanctionedRemoval(
                    outcome = outcome,
                    removedAtMs = removedAtMs,
                    consumePinVerified = {
                        val verified = TamperState.isSanctionedRemovalPinVerified(context)
                        TamperState.clearSanctionedRemovalPinVerified(context)
                        verified
                    },
                    readDeviceId = { settings?.let { runCatching { it.deviceIdSync() }.getOrNull() } },
                    // the durable key, or the device id when there is none or it
                    // cannot be read. The device id marks the notice legacy-bound: held, never sent.
                    readEnrollmentKey = {
                        settings?.let {
                            runCatching { it.enrollmentKeySync() }
                                .getOrElse { _ -> runCatching { settings.deviceIdSync() }.getOrNull() }
                        }
                    },
                    resolvePinStatus = { deviceId ->
                        val setupCompleted = SetupCompletionStore.isCompletedForDevice(context.applicationContext, deviceId)
                        entry?.let {
                            runCatching {
                                it.parentPinStore().resolveStatus(
                                    deviceId = deviceId,
                                    setupCompletedOnce = setupCompleted,
                                )
                            }.getOrDefault(ParentPinStatus.UNVERIFIABLE)
                        } ?: ParentPinStatus.UNVERIFIABLE
                    },
                    enqueue = { pending ->
                        runCatching { ProtectionRemovedWorker.enqueue(context, pending) }
                            .onFailure { Log.w(TAG, "could not enqueue protection-removed notice", it) }
                    },
                    sendNow = {
                        // Ahmed's 1499 fail 5: send now, while onDisabled holds the process alive. The
                        // uninstall that follows drops the queued job above, which stays the retry path.
                        sendNowBeforeUninstall(context, "protection-removed notice") {
                            ProtectionRemovedWorker.dispatchNow(context, fromOnDisabled = true)
                        }
                    },
                )
                BatteryWayOut.onAdminChanged(context, active = false)
            }

            AdminDisabledOutcome.TAMPER_ALERT -> {
                // Issue #225: the timestamp is the event identity. Both this enqueue and the 60-s
                // drain derive the same dedupe key from it, so one deactivation posts one alert.
                // The pairing is read here too, and both ways below are given this one event.
                val event = TamperAlertWorker.adminRemovedNow(context)
                Log.w(TAG, "device admin disabled — flagging tamper alert (${event.atMs})")
                // Reconcile any pending parent-removal notice on tamper:
                // confirmed same enrolment + observedInactive -> supersede (clear);
                // confirmed same enrolment + ambiguous OR no durable key on either side -> suspend;
                // known different enrolment -> untouched (dispatcher drops on mismatch).
                // Tamper alert stays completely independent and intact.
                val currentEnrollmentKey = runCatching {
                    EntryPointAccessors.fromApplication(context.applicationContext, WorkerEntryPoint::class.java)
                        .agentSettings()
                        .durableEnrollmentKeySync()
                }.getOrNull()
                runCatching { TamperState.handleUnauthorizedAdminDisabled(context, currentEnrollmentKey) }
                    .onFailure { Log.w(TAG, "could not reconcile pending parent-removal notice on tamper", it) }
                // No parent-removal record here: an out-of-band removal stays a tamper alert.
                TamperState.noteAdminRemoved(context, event)
                // Tell the parent now, not at the next poll: expedited work survives the process
                // death that usually follows an admin removal, and LocationService's 60-s loop is
                // the fallback.
                runCatching { TamperAlertWorker.enqueue(context, event) }
                    .onFailure { Log.w(TAG, "could not enqueue tamper alert", it) }
                // Ahmed's 1499 fail 5: an uninstall follows within seconds and drops the queued job (and a
                // stuck WorkManager network constraint can hold it forever), so post it now as well.
                sendNowBeforeUninstall(context, "admin-removed tamper alert") {
                    TamperAlertWorker.postAdminRemovedNow(context, event)
                }
            }
        }
    }

    /**
     * Ahmed's 1499 fail 5: runs one bounded direct send while [goAsync] keeps the receiver (and so the
     * process) alive. Without it the process can be killed by the uninstall before a fire-and-forget
     * coroutine finishes. Failures are logged; the queued WorkManager job is the retry path.
     */
    private fun sendNowBeforeUninstall(context: Context, what: String, send: suspend () -> Any?) {
        val pending = runCatching { goAsync() }.getOrNull()
        directScope.launch {
            try {
                val done = withTimeoutOrNull(DIRECT_SEND_BUDGET_MS) {
                    runCatching { send() }.onFailure { Log.w(TAG, "direct $what failed; queued work will retry", it) }
                }
                if (done == null) Log.w(TAG, "direct $what timed out; queued work will retry")
            } finally {
                runCatching { pending?.finish() }
            }
        }
    }

    companion object {
        /**
         * The device-admin component's fully qualified class name — the one code-side place that spells
         * it. The manifest and the hardware scripts still name the component; the JVM contract test
         * resolves their relative names against the manifest namespace and fails if either drifts
         * (issue #202).
         */
        val COMPONENT_CLASS: String = GuardianAdminReceiver::class.java.name

        @Volatile private var lastDisableGuardMs: Long = 0L

        private const val TAG = "FSDeviceAdmin"

        /** Below the ~10 s Android gives a receiver that called goAsync(). */
        internal const val DIRECT_SEND_BUDGET_MS = 8_000L

        private val directScope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
    }
}
