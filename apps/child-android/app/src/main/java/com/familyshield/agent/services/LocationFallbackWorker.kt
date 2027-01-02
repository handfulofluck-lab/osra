package com.familyshield.agent.services

import android.content.Context
import android.os.SystemClock
import android.util.Log
import androidx.work.CoroutineWorker
import androidx.work.ExistingWorkPolicy
import androidx.work.OneTimeWorkRequestBuilder
import androidx.work.WorkManager
import androidx.work.WorkerParameters
import com.familyshield.agent.di.WorkerEntryPoint
import com.familyshield.agent.location.FixPoint
import com.familyshield.agent.location.LocationCadencePolicy
import com.familyshield.agent.location.LocationFreshnessPolicy
import com.familyshield.agent.network.dto.LocationPingDto
import com.google.android.gms.location.LocationServices
import com.google.android.gms.location.Priority
import com.google.android.gms.tasks.CancellationTokenSource
import dagger.hilt.android.EntryPointAccessors
import java.time.Instant
import java.util.concurrent.TimeUnit
import kotlin.coroutines.resume
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.suspendCancellableCoroutine
import kotlinx.coroutines.withTimeoutOrNull

/**
 * #1357 (M6): the four-hour floor for location. `LocationService` is a foreground service and MIUI
 * will kill it; `PendingPingWorker` only re-uploads pings that were already buffered. This worker is
 * the mechanism that aims to get a fix to the server within four hours with no parent action:
 *
 * - it is **one-time** work whose delay is measured from the last usable fix, re-armed after every
 *   settled run (not a fixed period: a tick at 3h59m used to skip and wait until 8h);
 * - it asks for one balanced-power fix with a 60 s budget and posts a single ping;
 * - it does nothing when a fix was uploaded inside the window, so the normal case costs no battery;
 * - paused consent, an unpaired device and a run that gave up re-arm with a **full-window cooldown**
 *   rather than a zero delay, so no path can spin (Hydrogen, #1361).
 *
 * Timing is the pure `LocationCadencePolicy`, tested with a fake clock.
 */
class LocationFallbackWorker(
    context: Context,
    params: WorkerParameters,
) : CoroutineWorker(context, params) {

    private enum class Outcome { UPLOADED, NOT_DUE, PAUSED, UNPAIRED, RETRY, GIVE_UP }

    override suspend fun doWork(): Result {
        return try {
            val outcome = runOnce()
            when (outcome) {
                Outcome.UPLOADED, Outcome.NOT_DUE -> {
                    // Re-arm from the fix this run left behind: a wake that arrives a minute early skips the
                    // upload but must not push the next attempt a further four hours out (#1361).
                    rearm(cooldown = false)
                    Result.success()
                }
                Outcome.PAUSED, Outcome.UNPAIRED, Outcome.GIVE_UP -> {
                    rearm(cooldown = true)
                    if (outcome == Outcome.GIVE_UP) Log.w(TAG, "location fallback gave up; cooling down")
                    Result.success()
                }
                // A retry keeps WorkManager's own backoff; the run that settles will re-arm.
                Outcome.RETRY -> Result.retry()
            }
        } finally {
            com.familyshield.agent.recovery.WorkerHeartbeat.recordWorkerCompleted()
        }
    }

    private suspend fun runOnce(): Outcome {
        val deps = EntryPointAccessors.fromApplication(applicationContext, WorkerEntryPoint::class.java)
        // ADR-0008 §3: no collection on withdrawal, and nothing to do before pairing.
        if (deps.consentState().isPaused()) return Outcome.PAUSED
        val settings = deps.agentSettings()
        if (!settings.isSignAndUploadAllowedSync()) return Outcome.UNPAIRED
        if (settings.childNoticeWaiting()) return Outcome.PAUSED // #1374
        if (!LocationCadencePolicy.isDue(settings.lastLocationFixMs(), System.currentTimeMillis())) {
            return Outcome.NOT_DUE
        }
        val askedIn = deps.positionUploads().periodForRequest() ?: return Outcome.PAUSED
        val fix = withTimeoutOrNull(FIX_BUDGET_MS) { currentLocation() } ?: return retryOrGiveUp()
        // Through the shared queue (#2166 review): it refuses the fix when a pause or a new pairing came while we waited.
        val taken = LocationFreshnessPolicy.takenAtMs(
            fixElapsedNanos = fix.elapsedRealtimeNanos,
            fixWallMs = fix.time,
            nowMs = SystemClock.elapsedRealtime(),
            nowWallMs = System.currentTimeMillis(),
        )
        return try {
            deps.positionUploads().add(
                askedIn,
                FixPoint(taken, fix.latitude, fix.longitude, fix.accuracy, if (fix.hasSpeed()) fix.speed else null),
                LocationPingDto(
                    lat = fix.latitude,
                    lng = fix.longitude,
                    accuracyM = fix.accuracy,
                    timestamp = Instant.ofEpochMilli(fix.time).toString(),
                ),
            )
            when (deps.positionUploads().flush()) {
                PositionUploads.Outcome.UPLOADED -> {
                    settings.recordLocationFix(System.currentTimeMillis())
                    Outcome.UPLOADED
                }
                PositionUploads.Outcome.DISCARDED -> Outcome.PAUSED
                PositionUploads.Outcome.NOTHING, PositionUploads.Outcome.FAILED -> retryOrGiveUp()
            }
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            retryOrGiveUp()
        }
    }

    private fun retryOrGiveUp(): Outcome =
        if (runAttemptCount < MAX_ATTEMPTS) Outcome.RETRY else Outcome.GIVE_UP

    /**
     * The successor is chained with `APPEND_OR_REPLACE`, never enqueued with `REPLACE`: replacing the
     * unique name from inside that same work item is a self-cancellation (Hydrogen, #1361). A failure
     * would cancel a chained successor, so the settled cooldown path reports success to WorkManager and
     * records the failure in the log instead.
     */
    private fun rearm(cooldown: Boolean) = enqueueNext(applicationContext, ExistingWorkPolicy.APPEND_OR_REPLACE, cooldown)

    /** Mirrors `LocationService`'s fence: cancellation releases the token, revoked permission is "no fix". */
    private suspend fun currentLocation(): android.location.Location? =
        suspendCancellableCoroutine { cont ->
            val client = LocationServices.getFusedLocationProviderClient(applicationContext)
            val cts = CancellationTokenSource()
            cont.invokeOnCancellation { cts.cancel() }
            try {
                client.getCurrentLocation(Priority.PRIORITY_BALANCED_POWER_ACCURACY, cts.token)
                    .addOnSuccessListener { if (cont.isActive) cont.resume(it) }
                    .addOnFailureListener { if (cont.isActive) cont.resume(null) }
            } catch (e: SecurityException) {
                if (cont.isActive) cont.resume(null)
            }
        }

    companion object {
        /** Unique work name for the four-hour location floor. */
        const val WORK_NAME = "location_fallback_4h"

        /** Where the cooldown/give-up line is recorded; the worker has no other observable failure. */
        private const val TAG = "LocationFallback"

        /** One balanced-power fix gets 60 s before the run is retried. */
        private const val FIX_BUDGET_MS = 60_000L

        /** Attempts before a failing run settles into a four-hour cooldown instead of retrying. */
        private const val MAX_ATTEMPTS = 3

        /** External registration (service start, boot, package replace); REPLACE keeps one attempt pending. */
        fun scheduleNext(context: Context) = enqueueNext(context, ExistingWorkPolicy.REPLACE, cooldown = false)

        private fun enqueueNext(context: Context, policy: ExistingWorkPolicy, cooldown: Boolean) {
            val lastFix = runCatching {
                EntryPointAccessors.fromApplication(context, WorkerEntryPoint::class.java)
                    .agentSettings()
                    .lastLocationFixMsSync()
            }.getOrNull()
            val delayMs = LocationCadencePolicy.rearmDelayMs(lastFix, System.currentTimeMillis(), cooldown)
            val request = OneTimeWorkRequestBuilder<LocationFallbackWorker>()
                .setInitialDelay(delayMs, TimeUnit.MILLISECONDS)
                // No network constraint (#1658): the run tries the upload and its own retry policy handles failure.
                .build()
            WorkManager.getInstance(context).enqueueUniqueWork(WORK_NAME, policy, request)
        }
    }
}
