package com.familyshield.agent.sos

import android.content.Context
import android.util.Log
import androidx.work.BackoffPolicy
import androidx.work.Constraints
import androidx.work.CoroutineWorker
import androidx.work.Data
import androidx.work.ExistingWorkPolicy
import androidx.work.NetworkType
import androidx.work.OneTimeWorkRequestBuilder
import androidx.work.WorkManager
import androidx.work.WorkerParameters
import androidx.work.await
import com.familyshield.agent.di.WorkerEntryPoint
import com.familyshield.agent.network.dto.AlertDto
import dagger.hilt.android.EntryPointAccessors
import java.util.concurrent.TimeUnit
import kotlin.random.Random

/**
 * #1507: keeps a child's SOS alive until the server has it.
 *
 * [SosActivity] enqueues this at the moment the countdown fires, before its own fast tries, so the SOS is
 * already persisted if the app is closed or the phone restarts mid-send. When a fast try succeeds the activity
 * cancels the queue ([cancel]); if that races a running attempt, both POSTs carry the same dedupeKey and the
 * server stores and pages once (`raiseAlertOnce`).
 *
 * Each run is one attempt. A retryable failure (offline, timeout, 408/429/5xx) enqueues the next attempt with
 * [SosDeliveryPolicy.persistentDelayMs] (10 s doubling to 60 s, 5 min after the first half hour, jittered) and
 * ends this run once WorkManager has confirmed the next link; WorkManager's own backoff (which would grow past
 * several minutes) is used only to re-run an attempt whose successor could not be queued. The chain stops on
 * delivery, on a validation 4xx (400, 422; 401/403 are retried, a token may have rotated), or
 * [SosDeliveryPolicy.PERSISTENT_GIVE_UP_AFTER_MS] after the tap. That 24 h limit is a delivery cutoff, checked
 * when a run starts: a handset offline past it keeps the pending request in WorkManager's database until its
 * next run, which then ends the chain without posting.
 *
 * Logs are status-only ([SosSendLogger], #1305 item 27): no coordinates, names, device ids or tokens.
 */
class SosRetryWorker(
    context: Context,
    params: WorkerParameters,
) : CoroutineWorker(context, params) {

    override suspend fun doWork(): Result {
        val queued = SosAlertCodec.decode(inputData.keyValueMap) ?: return Result.success()
        val now = System.currentTimeMillis()
        if (!SosDeliveryPolicy.shouldKeepRetrying(now, queued.tappedAtMs)) {
            Log.w(TAG, "sos queue gave up after ${SosDeliveryPolicy.PERSISTENT_GIVE_UP_AFTER_MS} ms")
            // #1507 (S2): the record exists so a dropped job can be rebuilt; past the cap it must not
            // come back on the next app start.
            runCatching { SosPendingStore.remove(applicationContext, queued.alert.dedupeKey) }
            return Result.success()
        }
        val api = EntryPointAccessors.fromApplication(applicationContext, WorkerEntryPoint::class.java).apiService()
        val outcome = try {
            api.postInternalAlert(queued.alert)
            SosDeliveryPolicy.outcome(httpCode = null, delivered = true)
        } catch (err: retrofit2.HttpException) {
            Log.w(TAG, SosSendLogger.failureLine(err))
            SosDeliveryPolicy.outcome(httpCode = err.code(), delivered = false)
        } catch (err: java.io.IOException) {
            Log.w(TAG, SosSendLogger.failureLine(err))
            SosDeliveryPolicy.outcome(httpCode = null, delivered = false)
        } catch (err: kotlinx.coroutines.CancellationException) {
            // Stopped by WorkManager (constraints lost, or the activity's success cancelled the queue). A cancel
            // from a fast-try success is the only one that should end the chain, and that one also cancels
            // the next link by tag; anything else is retried by WorkManager re-running this same request.
            throw err
        } catch (err: Exception) {
            // Anything unexpected (a serialisation or signing hiccup) must not end an SOS: try again later.
            Log.w(TAG, SosSendLogger.failureLine(err))
            SosDeliveryPolicy.Outcome.RETRY
        }
        when (outcome) {
            SosDeliveryPolicy.Outcome.DELIVERED -> Log.i(TAG, SosSendLogger.successLine() + " via=queue")
            SosDeliveryPolicy.Outcome.REFUSED -> Log.w(TAG, "sos queue stopped: the server refused the alert")
            SosDeliveryPolicy.Outcome.RETRY -> Unit
        }
        if (outcome != SosDeliveryPolicy.Outcome.RETRY) {
            // #1507 (S2): answered, one way or the other — nothing left for a restart to deliver. A
            // storage failure here must not fail the run: the alert is already with the server.
            runCatching { SosPendingStore.remove(applicationContext, queued.alert.dedupeKey) }
        }
        // #1507 (Codex review): this run ends only once the next link is confirmed queued. If WorkManager refuses
        // it, the same attempt is re-run (Result.retry, 10 s linear backoff) so the SOS never has no pending work.
        val next = SosQueueStep.afterAttempt(outcome) {
            val delayMs = SosDeliveryPolicy.persistentDelayMs(
                retryIndex = queued.retryIndex,
                sinceTapMs = now - queued.tappedAtMs,
                jitter = Random.nextDouble(-1.0, 1.0),
            )
            Log.w(TAG, "sos queue retry ${queued.retryIndex + 1} in $delayMs ms")
            val next = queued.copy(retryIndex = queued.retryIndex + 1)
            schedule(applicationContext, next, delayMs)
            // #1507 (S2): the stored copy follows the live chain, so a restart re-queues the same
            // link instead of restarting from retry 0. `schedule` above already rethrew on failure;
            // a storage failure here must not undo a queued successor.
            runCatching { SosPendingStore.save(applicationContext, next) }
        }
        return when (next) {
            SosQueueStep.Next.DONE -> Result.success()
            SosQueueStep.Next.RERUN_THIS_ATTEMPT -> {
                Log.w(TAG, "sos queue could not queue the next attempt; re-running this one")
                Result.retry()
            }
        }
    }

    companion object {
        private const val TAG = "SosRetryWorker"

        /** Every link of one tap's chain carries this tag, so [cancel] stops whichever link is pending. */
        internal fun tagFor(dedupeKey: String): String = "sos-retry:$dedupeKey"

        /** One unique name per link: KEEP makes a double enqueue of the same link a no-op. */
        internal fun uniqueNameFor(dedupeKey: String, retryIndex: Int): String = "sos-retry:$dedupeKey:$retryIndex"

        /**
         * Queues the first persistent attempt for one tap, [SosDeliveryPolicy.PERSISTENT_FIRST_DELAY_MS] from
         * now. Called before the activity's fast tries, so a closed app still delivers. Returns true only once
         * WorkManager has confirmed the request (#1507 Codex review); the activity tries again on false.
         */
        suspend fun enqueue(context: Context, alert: AlertDto, tappedAtMs: Long): Boolean {
            val key = alert.dedupeKey ?: return false
            return try {
                schedule(
                    context,
                    SosAlertCodec.Queued(alert = alert.copy(dedupeKey = key), tappedAtMs = tappedAtMs, retryIndex = 0),
                    SosDeliveryPolicy.PERSISTENT_FIRST_DELAY_MS,
                )
                true
            } catch (c: kotlinx.coroutines.CancellationException) {
                throw c
            } catch (e: Exception) {
                Log.w(TAG, "sos queue could not be scheduled (${e.javaClass.simpleName})")
                false
            }
        }

        /**
         * #1507 (S2): re-queues a record found on disk after the OS dropped our jobs. `KEEP` makes it a
         * no-op when the live chain still holds this link, so the normal start costs one lookup.
         */
        suspend fun requeue(context: Context, queued: SosAlertCodec.Queued): Boolean = try {
            schedule(context, queued, SosDeliveryPolicy.PERSISTENT_FIRST_DELAY_MS)
            true
        } catch (c: kotlinx.coroutines.CancellationException) {
            throw c
        } catch (e: Exception) {
            Log.w(TAG, "sos pending requeue failed (${e.javaClass.simpleName})")
            false
        }

        /** A fast try delivered the SOS: stop the queue for this tap. */
        fun cancel(context: Context, dedupeKey: String?) {
            val key = dedupeKey ?: return
            runCatching { WorkManager.getInstance(context).cancelAllWorkByTag(tagFor(key)) }
        }

        /**
         * Enqueues one link and suspends until WorkManager has stored it: `enqueueUniqueWork` is asynchronous, and
         * `Operation.await()` (work-runtime-ktx) throws if the enqueue failed, so callers never treat an unstored
         * retry as durable.
         */
        private suspend fun schedule(context: Context, queued: SosAlertCodec.Queued, delayMs: Long) {
            val key = queued.alert.dedupeKey ?: throw IllegalArgumentException("queued SOS without a dedupe key")
            val request = OneTimeWorkRequestBuilder<SosRetryWorker>()
                .setInitialDelay(delayMs, TimeUnit.MILLISECONDS)
                .setConstraints(Constraints.Builder().setRequiredNetworkType(NetworkType.CONNECTED).build())
                .setInputData(Data.Builder().putAll(SosAlertCodec.encode(queued)).build())
                .addTag(tagFor(key))
                // Used only when a run could not queue its successor (SosQueueStep.RERUN_THIS_ATTEMPT).
                .setBackoffCriteria(BackoffPolicy.LINEAR, SosDeliveryPolicy.PERSISTENT_FIRST_DELAY_MS, TimeUnit.MILLISECONDS)
                .build()
            WorkManager.getInstance(context)
                .enqueueUniqueWork(uniqueNameFor(key, queued.retryIndex), ExistingWorkPolicy.KEEP, request)
                .await()
        }
    }
}
