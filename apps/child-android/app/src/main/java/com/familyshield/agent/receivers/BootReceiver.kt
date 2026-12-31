package com.familyshield.agent.receivers

import android.Manifest
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.os.Build
import android.util.Log
import androidx.core.content.ContextCompat
import com.familyshield.agent.commands.LockActivity
import com.familyshield.agent.setup.BatteryExemptionWatchdog
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.launch
import com.familyshield.agent.data.WorkScheduler
import com.familyshield.agent.update.ChildUpdateSchedule
import com.familyshield.agent.di.WorkerEntryPoint
import com.familyshield.agent.enforcement.LockEnforcementPolicy
import com.familyshield.agent.enforcement.LockState
import com.familyshield.agent.services.LocationService
import com.familyshield.agent.services.PendingPingWorker
import com.familyshield.agent.vpn.FilterVpnService
import com.familyshield.agent.vpn.VpnState
import dagger.hilt.android.EntryPointAccessors

class BootReceiver : BroadcastReceiver() {
    override fun onReceive(ctx: Context, intent: Intent) {
        // osra-security#8 F6: exported for the system's broadcast, so the one action only.
        if (!BroadcastGate.accepts(Intent.ACTION_BOOT_COMPLETED, intent.action)) return
        // Issue #128: each step is isolated. A crashing receiver is the one failure that can also
        // cost the next boot its protection, so a failed step is logged and the rest still run.
        guardStep("location service") { startLocationIfPermitted(ctx) }
        guardStep("scheduled work") {
            WorkScheduler.scheduleAll(ctx)
            PendingPingWorker.schedule(ctx)
        }
        // #1507 (S2, child 1499, 4 Dec): an SOS queued before the reboot whose WorkManager link was dropped
        // is re-queued from our own record; `KEEP` makes it a no-op when the chain is intact.
        guardStep("sos queue") { com.familyshield.agent.sos.SosPendingRequeue.schedule(ctx) }
        guardStep("updates") { ChildUpdateSchedule.schedule(ctx) }

        // #1636: MIUI drops the battery exemption on restart (Ahmed, #1085). Deferred through `goAsync` because
        // the check reads and writes DataStore, which cannot block the main thread; `finish()` always runs so a
        // failed check cannot hold the broadcast open.
        val pendingBattery = goAsync()
        CoroutineScope(SupervisorJob() + Dispatchers.IO).launch {
            try {
                val entry = EntryPointAccessors.fromApplication(ctx, WorkerEntryPoint::class.java)
                BatteryExemptionWatchdog.check(
                    ctx,
                    entry.agentSettings(),
                    BatteryExemptionWatchdog.REASON_BOOT,
                )
            } catch (t: Throwable) {
                Log.e(TAG, "boot step failed: battery exemption", t)
            } finally {
                pendingBattery.finish()
            }
        }
        // Plan 1.3: a lock/pause the parent set before the reboot is still in force after it. #1085: the settle
        // belongs to the process — the receiver opens the one gate first (onProcessStart), like ServiceRecovery, so
        // a Lock the parent already lifted is settled with the server before anything is raised (lead 8253704305
        // point 1: after a force stop Android sends BOOT_COMPLETED again at the app's first start, and the receiver
        // ran before recovery). It stands ahead of the web filter so the question is not queued behind it. The gated
        // raise then asks the same gate: during the settle bedtime is raised at once and the parent's Lock waits;
        // outside it the stored mode is raised as today (the receiver opens the gate itself with onProcessStart).
        guardStep("lock screen") {
            com.familyshield.agent.enforcement.LockRebindProcessSettle.onProcessStart(ctx)
            com.familyshield.agent.enforcement.StoredLockRaise.modeToRaiseNow(ctx) {
                val entry = EntryPointAccessors.fromApplication(ctx.applicationContext, WorkerEntryPoint::class.java)
                com.familyshield.agent.enforcement.BedtimeLockOverrideStore.ruleModeWithoutManualLock(
                    context = ctx,
                    rules = entry.ruleRepository(),
                    settings = entry.agentSettings(),
                    consent = entry.consentState(),
                )
            }?.let { mode ->
                if (LockEnforcementPolicy.isLockingMode(mode)) {
                    ctx.startActivity(
                        Intent(ctx, LockActivity::class.java)
                            .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                            .putExtra(LockActivity.EXTRA_MODE, mode),
                    )
                }
            }
        }
        // Plan 1.4: the web filter comes back with the phone (consent survives reboots; the tunnel does not).
        guardStep("web filter") {
            if (VpnState.isEnabled(ctx)) FilterVpnService.start(ctx)
        }
    }

    /**
     * Issue #128: never request a location FGS the app cannot hold. `startForegroundService()`
     * obliges the service to reach `startForeground()`; `LocationService` declines when the
     * permission is missing, stops itself, and the system then throws
     * `ForegroundServiceDidNotStartInTimeException` in this receiver.
     */
    private fun startLocationIfPermitted(ctx: Context) {
        val hasFine = granted(ctx, Manifest.permission.ACCESS_FINE_LOCATION)
        val hasCoarse = granted(ctx, Manifest.permission.ACCESS_COARSE_LOCATION)
        val hasBackground = granted(ctx, Manifest.permission.ACCESS_BACKGROUND_LOCATION)
        // Issue #472: an unlinked phone has no child to locate. The pair state is read here, not
        // assumed, so the boot path cannot start a foreground service on a deleted family's device.
        val isPaired = EntryPointAccessors.fromApplication(ctx, WorkerEntryPoint::class.java)
            .agentSettings()
            .isManagedToStartNewSync()
        if (!BootStartPolicy.shouldStartLocationService(isPaired, hasFine, hasCoarse, hasBackground, Build.VERSION.SDK_INT)) {
            Log.i(
                TAG,
                "not starting LocationService at boot (paired=$isPaired fine=$hasFine coarse=$hasCoarse background=$hasBackground)",
            )
            return
        }
        ContextCompat.startForegroundService(ctx, Intent(ctx, LocationService::class.java))
    }

    private fun granted(ctx: Context, permission: String): Boolean =
        ContextCompat.checkSelfPermission(ctx, permission) == PackageManager.PERMISSION_GRANTED

    private fun guardStep(name: String, block: () -> Unit) {
        runCatching(block).onFailure { Log.e(TAG, "boot step failed: $name", it) }
    }

    companion object {
        private const val TAG = "BootReceiver"
    }
}
