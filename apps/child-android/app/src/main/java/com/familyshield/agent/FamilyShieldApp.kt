package com.familyshield.agent

import android.app.Application
import com.familyshield.agent.di.WorkerEntryPoint
import com.familyshield.agent.enforcement.LockState
import dagger.hilt.android.EntryPointAccessors
import dagger.hilt.android.HiltAndroidApp
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.launch

@HiltAndroidApp
class FamilyShieldApp : Application() {

    private val appScope = CoroutineScope(SupervisorJob() + Dispatchers.IO)

    override fun onCreate() {
        super.onCreate()
        // ADR-0094: as early as possible after a restart, so a date changed later can't count as time that has passed.
        appScope.launch { runCatching { com.familyshield.agent.data.WaitingClock.get(this@FamilyShieldApp).now() } }
        // #1240 (B2): upgrade migration — drop any retired pre-#1183 "paused_internet" full-screen
        // overlay mode immediately on app startup while keeping network-only VPN pause intact.
        LockState.clearLegacyPausedOverlay(this)
        // #1554 (Karim, 5 Dec): OSRA's block, lock and other enforcement screens never use up screen time.
        // Each resume/pause is reported here so UsageReporter knows when one is showing.
        registerActivityLifecycleCallbacks(object : android.app.Application.ActivityLifecycleCallbacks {
            override fun onActivityResumed(activity: android.app.Activity) {
                com.familyshield.agent.telemetry.EnforcementScreenTracker.onResumed(activity.javaClass.name, instance = activity)
                com.familyshield.agent.enforcement.OwnPageInFront.onResumed(activity)
                settleWaitingAlerts()
            }
            override fun onActivityPaused(activity: android.app.Activity) {
                com.familyshield.agent.telemetry.EnforcementScreenTracker.onPaused(activity.javaClass.name, activity)
                com.familyshield.agent.enforcement.OwnPageInFront.onPaused(activity)
            }
            override fun onActivityCreated(activity: android.app.Activity, state: android.os.Bundle?) = Unit
            override fun onActivityStarted(activity: android.app.Activity) = Unit
            override fun onActivityStopped(activity: android.app.Activity) = Unit
            override fun onActivitySaveInstanceState(activity: android.app.Activity, state: android.os.Bundle) = Unit
            override fun onActivityDestroyed(activity: android.app.Activity) =
                com.familyshield.agent.telemetry.EnforcementScreenTracker.onPaused(activity.javaClass.name, activity)
        })
        // #1507 (S2, child 1499, 4 Dec): a MIUI force-stop drops every WorkManager job the app owns, so a
        // queued SOS has nothing left to retry. The record written at tap time is handed back to the queue
        // here — the first moment the app is allowed to run again — and again after a reboot (BootReceiver).
        com.familyshield.agent.sos.SosPendingRequeue.schedule(this)
        // Feature #6: start the call/SMS content observers as early as possible. Issue #229: a stream
        // whose permission is missing is not registered here; CommsCapture.onPermissionsChanged()
        // retries the registration when the grant arrives, without a reboot.
        EntryPointAccessors.fromApplication(this, WorkerEntryPoint::class.java)
            .commsCapture()
            .start()
        // Issue #465 review: an unlink is idempotent, so a start after a half-finished one finishes it.
        // Without this, a death between `clearPairing()` and dropping device admin leaves an unpaired
        // phone holding a grant nobody can remove — no device id means no poll ever calls the unlinker.
        val entry = EntryPointAccessors.fromApplication(this, WorkerEntryPoint::class.java)
        entry.agentSettings().addPairingListener { _, _ -> settleWaitingAlerts() }
        settleWaitingAlerts()
        // Before anything can read the server: a phone that is told protection has ended lets go at once, and one that
        // was stopped halfway finishes now.
        entry.consentState().addEndListener(entry.commandDispatcher()::releaseForProtectionEnd)
        entry.consentState().protectionEnd()?.let { kind ->
            appScope.launch { entry.commandDispatcher().releaseForProtectionEnd(kind) }
        }
        // #1900: the queue must be listening before the first read of the server, or an end of permission or a new
        // pairing learned in this process would leave its waiting chat lines on the phone.
        runCatching { entry.socialScanQueue() }
        runCatching { entry.waitingSearches() }
        runCatching {
            com.familyshield.agent.data.WaitingRowsCleaner(entry.database(), entry.agentSettings(), entry.consentState(), appScope) {
                com.familyshield.agent.vpn.HelplineAlertWorker.cancelAll(this)
            }.start()
        }
        // #1710: route matched server-projected time-request decisions to a de-duplicated child
        // notification whenever AskParentActivity is not in front.
        val ruleRepo = entry.ruleRepository()
        ruleRepo.addRulesChangedListener {
            com.familyshield.agent.enforcement.TimeRequestReplyNotice.onRulesRefreshed(
                context = this@FamilyShieldApp,
                decisions = ruleRepo.cachedRules()?.recentRequestDecisions.orEmpty(),
            )
        }
        appScope.launch {
            // A pairing that was interrupted is finished, and a report that still waits is sent.
            runCatching { entry.agentSettings().finishSavedPairing() }
            runCatching { com.familyshield.agent.security.ParentPinSetReport.enqueue(this@FamilyShieldApp) }
            val unlinkPending = entry.agentSettings().unlinkPending()
            if (unlinkPending) {
                com.familyshield.agent.recovery.ServiceRevivalScheduler.cancelAll(this@FamilyShieldApp)
                entry.deviceUnlinker().unlink()
            } else {
                if (com.familyshield.agent.recovery.ServiceRevivalPolicy.shouldRunStartupRecovery(unlinkPending)) {
                    val paired = entry.agentSettings().isManagedToStartNew()
                    // #1658 Part B: belt-and-braces one-time migration for MIUI/force-stopped updates where
                    // ACTION_MY_PACKAGE_REPLACED may not have fired, dropping legacy NetworkType.CONNECTED jobs.
                    runCatching {
                        com.familyshield.agent.recovery.WorkConstraintMigration.runOnceIfNeeded(
                            context = this@FamilyShieldApp,
                            paired = paired,
                            unlinkPending = unlinkPending,
                        )
                    }
                    runCatching { com.familyshield.agent.recovery.ServiceRecovery.run(this@FamilyShieldApp, reportUnboundAccessibility = false) }
                    runCatching {
                        com.familyshield.agent.recovery.ServiceRevivalScheduler.armStandingWatchdogIfNeeded(
                            context = this@FamilyShieldApp,
                            paired = paired,
                            consentPaused = entry.consentState().isPaused(),
                            unlinkPending = unlinkPending,
                        )
                    }
                }
                // Issue #1054: proactively hydrate the FCM token at startup when DataStore holds none.
                com.familyshield.agent.push.PushTokenHydrator.hydrateIfMissing(entry.agentSettings())
            }
        }
    }

    /** A waiting alert stays with the pairing it belongs to. */
    private fun settleWaitingAlerts() {
        appScope.launch(kotlinx.coroutines.Dispatchers.IO) {
            val settings = EntryPointAccessors.fromApplication(this@FamilyShieldApp, WorkerEntryPoint::class.java).agentSettings()
            com.familyshield.agent.security.AlertPairing.of(this@FamilyShieldApp).settle { settings.deviceId() }
        }
    }
}
