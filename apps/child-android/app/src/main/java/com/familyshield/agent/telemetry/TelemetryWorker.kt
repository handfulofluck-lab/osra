package com.familyshield.agent.telemetry

import android.content.Context
import androidx.work.CoroutineWorker
import androidx.work.WorkerParameters
import com.familyshield.agent.di.WorkerEntryPoint
import com.familyshield.agent.receivers.InstallCatchUp
import com.familyshield.agent.recovery.ServiceRecovery
import com.familyshield.agent.recovery.ServiceRecoveryPolicy
import com.familyshield.agent.setup.BatteryExemptionWatchdog
import dagger.hilt.android.EntryPointAccessors
import kotlinx.coroutines.delay

/**
 * #1454 item 4: pure settle-delay decision after [ServiceRecovery.run].
 * When a MIUI/OEM kill forced the worker to restart stopped services, give them a brief settle
 * window before sampling capabilities so a half-started process does not report transient
 * `unavailable` states. Steady-state ticks (empty plan) pay zero delay.
 */
object TelemetryRecoveryPolicy {
    const val RECOVERY_SETTLE_DELAY_MS: Long = 1_500L

    fun settleDelayMs(plan: ServiceRecoveryPolicy.Plan): Long =
        if (plan.restartFilter || plan.restartLocation || plan.showLock) RECOVERY_SETTLE_DELAY_MS else 0L
}

/** Every-15-min job: aggregates usage events and uploads the telemetry delta. */
class TelemetryWorker(
    context: Context,
    params: WorkerParameters,
) : CoroutineWorker(context, params) {

    /** Aggregates + uploads; retries on network failure. */
    override suspend fun doWork(): Result {
        return try {
            // Issue #1085: WorkManager is the one thing that still starts us after the OS killed the process,
            // so this tick is where the tunnel, the location service and the lock get re-established.
            // Cheap when everything is already up: a few in-process reads and an empty plan.
            val recoveryPlan = ServiceRecovery.run(applicationContext, reportUnboundAccessibility = true)
            val settleMs = TelemetryRecoveryPolicy.settleDelayMs(recoveryPlan)
            if (settleMs > 0L) delay(settleMs)
            val entryPoint = EntryPointAccessors.fromApplication(applicationContext, WorkerEntryPoint::class.java)
            // Before the upload, so the report carries the start time of a loss seen on this tick (osra-security#219).
            runCatching { com.familyshield.agent.monitoring.MonitoringNoticeWatch.check(applicationContext, "telemetry") }
            entryPoint.usageReporter().aggregateAndUpload()
            // Roadmap 3.4: piggyback on the same tick; the reporter uploads only when the list changed.
            entryPoint.installedAppsReporter().reportIfChanged()
            // #1066 A: the platform's own change feed catches installs the broadcast missed while the
            // process was dead. Quiet on every tick but the one that follows an install.
            InstallCatchUp(
                context = applicationContext,
                api = entryPoint.apiService(),
                settings = entryPoint.agentSettings(),
            ).scan()
            entryPoint.commsCapture().flush() // Feature #6 backstop alongside the 5-min in-process loop
            // The same check runs in LocationService; this one is for a phone where that service doesn't run.
            runCatching {
                com.familyshield.agent.setup.ApproximateLocation.check(applicationContext, entryPoint.agentSettings())
            }
            // #1636: the baseline and the late-drop read. Last, and guarded, so a battery read can never fail or
            // delay the upload above; only paired phones are watched.
            runCatching {
                val settings = entryPoint.agentSettings()
                if (settings.isSignAndUploadAllowed()) {
                    BatteryExemptionWatchdog.check(
                        applicationContext,
                        settings,
                        BatteryExemptionWatchdog.REASON_HEALTH_SAMPLE,
                    )
                }
            }
            Result.success()
        } catch (e: Exception) {
            if (runAttemptCount < 3) Result.retry() else Result.failure()
        } finally {
            com.familyshield.agent.recovery.WorkerHeartbeat.recordWorkerCompleted()
        }
    }

    companion object {
        /** Unique work name for the periodic telemetry aggregation. */
        const val WORK_NAME: String = "telemetry_upload"
    }
}
