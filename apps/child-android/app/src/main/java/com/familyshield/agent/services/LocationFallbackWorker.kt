package com.familyshield.agent.services

import android.content.Context
import androidx.work.Constraints
import androidx.work.CoroutineWorker
import androidx.work.ExistingWorkPolicy
import androidx.work.NetworkType
import androidx.work.OneTimeWorkRequestBuilder
import androidx.work.WorkManager
import androidx.work.WorkerParameters
import com.familyshield.agent.di.WorkerEntryPoint
import com.familyshield.agent.location.LocationCadencePolicy
import com.familyshield.agent.network.dto.LocationPingBatchDto
import com.familyshield.agent.network.dto.LocationPingDto
import com.google.android.gms.location.LocationServices
import com.google.android.gms.location.Priority
import com.google.android.gms.tasks.CancellationTokenSource
import dagger.hilt.android.EntryPointAccessors
import java.time.Instant
import java.util.concurrent.TimeUnit
import kotlin.coroutines.resume
import kotlinx.coroutines.suspendCancellableCoroutine
import kotlinx.coroutines.withTimeoutOrNull

/**
 * #1357 (M6): the four-hour floor for location. `LocationService` is a foreground service and MIUI
 * will kill it; `PendingPingWorker` only re-uploads pings that were already buffered. This worker is
 * the guarantee that a fix reaches the server within four hours with no parent action at all:
 *
 * - it runs at most once per four hours (periodic, network-constrained, `KEEP` so re-arming is free);
 * - it asks for one balanced-power fix with a 60 s budget and posts a single ping;
 * - it does nothing when a fix was uploaded inside the window, so the normal case costs no battery.
 *
 * Timing is the pure `LocationCadencePolicy`, tested with a fake clock.
 */
class LocationFallbackWorker(
    context: Context,
    params: WorkerParameters,
) : CoroutineWorker(context, params) {

    private enum class Outcome { DONE, RETRY, GIVE_UP }

    override suspend fun doWork(): Result =
        when (val outcome = runOnce()) {
            Outcome.DONE -> {
                // Re-arm from the fix this run left behind: a wake that arrives a minute early skips
                // the upload but must not push the next attempt a further four hours out (#1361).
                scheduleNext(applicationContext)
                Result.success()
            }
            // A retry keeps WorkManager's own backoff; the run that settles will re-arm.
            Outcome.RETRY -> Result.retry()
            Outcome.GIVE_UP -> {
                scheduleNext(applicationContext)
                Result.failure()
            }
        }

    private suspend fun runOnce(): Outcome {
        val deps = EntryPointAccessors.fromApplication(applicationContext, WorkerEntryPoint::class.java)
        if (deps.consentState().isPaused()) return Outcome.DONE // ADR-0008 §3: no collection on withdrawal
        val settings = deps.agentSettings()
        if (!LocationCadencePolicy.isDue(settings.lastLocationFixMs(), System.currentTimeMillis())) {
            return Outcome.DONE
        }
        val fix = withTimeoutOrNull(FIX_BUDGET_MS) { currentLocation() } ?: return Outcome.RETRY
        return try {
            deps.apiService().postLocationPings(
                LocationPingBatchDto(
                    listOf(
                        LocationPingDto(
                            lat = fix.latitude,
                            lng = fix.longitude,
                            accuracyM = fix.accuracy,
                            timestamp = Instant.ofEpochMilli(fix.time).toString(),
                        ),
                    ),
                ),
            )
            settings.recordLocationFix(System.currentTimeMillis())
            Outcome.DONE
        } catch (e: Exception) {
            if (runAttemptCount < 3) Outcome.RETRY else Outcome.GIVE_UP
        }
    }

    private suspend fun currentLocation(): android.location.Location? =
        suspendCancellableCoroutine { cont ->
            val client = LocationServices.getFusedLocationProviderClient(applicationContext)
            val token = CancellationTokenSource().token
            client.getCurrentLocation(Priority.PRIORITY_BALANCED_POWER_ACCURACY, token)
                .addOnSuccessListener { cont.resume(it) }
                .addOnFailureListener { cont.resume(null) }
        }

    companion object {
        /** Unique work name for the four-hour location floor. */
        const val WORK_NAME = "location_fallback_4h"

        /** One balanced-power fix gets 60 s before the run is retried. */
        private const val FIX_BUDGET_MS = 60_000L

        /** Registers the next attempt, delayed to the boundary measured from the last usable fix. */
        fun scheduleNext(context: Context) {
            val lastFix = runCatching {
                EntryPointAccessors.fromApplication(context, WorkerEntryPoint::class.java)
                    .agentSettings()
                    .lastLocationFixMsSync()
            }.getOrNull()
            val delayMs = LocationCadencePolicy.delayUntilDue(lastFix, System.currentTimeMillis())
            val request = OneTimeWorkRequestBuilder<LocationFallbackWorker>()
                .setInitialDelay(delayMs, TimeUnit.MILLISECONDS)
                .setConstraints(Constraints.Builder().setRequiredNetworkType(NetworkType.CONNECTED).build())
                .build()
            // REPLACE, because the delay is recomputed on every service start and after every run; two
            // pending attempts would double the wakeups the four-hour contract allows.
            WorkManager.getInstance(context).enqueueUniqueWork(
                WORK_NAME,
                ExistingWorkPolicy.REPLACE,
                request,
            )
        }
    }
}
