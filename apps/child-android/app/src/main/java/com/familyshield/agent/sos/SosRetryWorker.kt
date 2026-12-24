package com.familyshield.agent.sos

import android.content.Context
import android.net.ConnectivityManager
import android.os.Build
import android.util.Log
import androidx.work.BackoffPolicy
import androidx.work.CoroutineWorker
import androidx.work.Data
import androidx.work.ExistingWorkPolicy
import androidx.work.OutOfQuotaPolicy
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
        val reconnect = inputData.getBoolean(RECONNECT, false)
        if (!SosDeliveryPolicy.shouldKeepRetrying(now, queued.tappedAtMs)) {
            finish(applicationContext, queued.alert.dedupeKey, delivered = false)
            Log.w(TAG, "sos queue gave up after ${SosDeliveryPolicy.PERSISTENT_GIVE_UP_AFTER_MS} ms")
            return Result.success()
        }
        val entry = EntryPointAccessors.fromApplication(applicationContext, WorkerEntryPoint::class.java)
        val settings = entry.agentSettings()
        val deviceId = queued.alert.deviceId
        if (deviceId.isNullOrBlank() || deviceId != settings.deviceId() || queued.alert.childId != settings.childId()) {
            finish(applicationContext, queued.alert.dedupeKey, delivered = false)
            return Result.success()
        }
        val api = entry.apiService()
        val outcome = try {
            api.postInternalAlert(queued.alert)
            SosDeliveryPolicy.outcome(httpCode = null, delivered = true)
        } catch (err: retrofit2.HttpException) {
            Log.w(TAG, SosSendLogger.failureLine(err))
            SosDeliveryPolicy.outcome(httpCode = err.code(), delivered = false)
        } catch (err: java.io.IOException) {
            val connectivity = applicationContext.getSystemService(ConnectivityManager::class.java)
            val hasDefaultNetwork = runCatching { connectivity?.activeNetwork != null }.getOrNull()
            Log.w(TAG, SosSendLogger.failureLine(err) + " via=queue defaultNetworkPresent=$hasDefaultNetwork")
            SosDeliveryPolicy.outcome(httpCode = null, delivered = false)
        } catch (err: kotlinx.coroutines.CancellationException) {
            // WorkManager can stop and rerun an attempt. A terminal outcome cancels links by tap tag.
            throw err
        } catch (err: Exception) {
            // Anything unexpected (a serialisation or signing hiccup) must not end an SOS: try again later.
            Log.w(TAG, SosSendLogger.failureLine(err))
            SosDeliveryPolicy.Outcome.RETRY
        }
        when (outcome) {
            SosDeliveryPolicy.Outcome.DELIVERED -> {
                Log.i(TAG, SosSendLogger.successLine() + " via=queue")
                cancel(applicationContext, queued.alert.dedupeKey)
            }
            SosDeliveryPolicy.Outcome.REFUSED -> {
                finish(applicationContext, queued.alert.dedupeKey, delivered = false)
                Log.w(TAG, "sos queue stopped: the server refused the alert")
            }
            SosDeliveryPolicy.Outcome.RETRY -> Unit
        }
        if (reconnect) return Result.success() // The existing durable chain owns further retry scheduling.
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
            runCatching { SosPendingStore.advance(applicationContext, next) }
                .onFailure { Log.w(TAG, "sos pending retry index could not be saved") }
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
        private const val RECONNECT = "reconnect"

        /** Every link of one tap's chain carries this tag, so [cancel] stops whichever link is pending. */
        internal fun tagFor(dedupeKey: String): String = "sos-retry:$dedupeKey"

        /** One unique name per link: KEEP makes a double enqueue of the same link a no-op. */
        internal fun uniqueNameFor(dedupeKey: String, retryIndex: Int): String = "sos-retry:$dedupeKey:$retryIndex"

        /**
         * Queues the first persistent attempt for one tap, [SosDeliveryPolicy.PERSISTENT_FIRST_DELAY_MS] from
         * now. Called before the activity's fast tries, so a closed app still delivers. Returns true only once
         * WorkManager has confirmed the request (#1507 Codex review); the activity tries again on false.
         */
        internal suspend fun enqueue(
            context: Context, alert: AlertDto, tappedAtMs: Long, progress: SosDeliveryProgress,
        ): Boolean {
            val key = alert.dedupeKey ?: return false
            return try {
                val request = SosAlertCodec.Queued(alert.copy(dedupeKey = key), tappedAtMs, retryIndex = 0)
                runCatching { SosPendingStore.save(context, request) }
                    .onFailure { Log.w(TAG, "sos pending record could not be saved") }
                schedule(context, request, SosDeliveryPolicy.PERSISTENT_FIRST_DELAY_MS, replace = true)
                SosReconnect.track(context, request, progress)
                true
            } catch (c: kotlinx.coroutines.CancellationException) {
                throw c
            } catch (e: Exception) {
                Log.w(TAG, "sos queue could not be scheduled (${e.javaClass.simpleName})")
                false
            }
        }

        /**
         * Saves a press while its countdown runs. Nothing is sent before [SosDeliveryPolicy.PERSISTENT_FIRST_DELAY_MS],
         * which is longer than the countdown: by then it was cancelled ([forget]) or [enqueue] has replaced it, unless
         * the app was ended. [onWritten] says that the press is on disk, before the work is scheduled.
         */
        internal suspend fun hold(
            context: Context, alert: AlertDto, pressedAtMs: Long, onWritten: () -> Unit = {},
        ): Boolean = try {
            val request = SosAlertCodec.Queued(alert, pressedAtMs, retryIndex = 0)
            val saved = runCatching { SosPendingStore.save(context, request) }.isSuccess
            onWritten()
            schedule(context, request, SosDeliveryPolicy.PERSISTENT_FIRST_DELAY_MS)
            saved
        } catch (err: kotlinx.coroutines.CancellationException) {
            throw err
        } catch (err: Exception) {
            Log.w(TAG, "sos press could not be scheduled (${err.javaClass.simpleName})")
            false
        }

        /** The child cancelled the countdown: nothing of this press is left. */
        internal fun forget(context: Context, dedupeKey: String?) {
            val key = dedupeKey ?: return
            runCatching { SosPendingStore.remove(context, key) }
                .onFailure { Log.w(TAG, "sos cancelled press could not be cleared") }
            runCatching { WorkManager.getInstance(context).cancelAllWorkByTag(tagFor(key)) }
        }

        /** The pairing this SOS belongs to is gone. */
        internal fun giveUp(context: Context, dedupeKey: String?) = finish(context, dedupeKey, delivered = false)

        /** A fast try delivered the SOS: stop the queue for this tap. */
        fun cancel(context: Context, dedupeKey: String?) = finish(context, dedupeKey, delivered = true)

        /** Restore the same timed link on process start without creating another chain. */
        suspend fun requeue(context: Context, queued: SosAlertCodec.Queued): Boolean = try {
            schedule(context, queued, SosDeliveryPolicy.PERSISTENT_FIRST_DELAY_MS)
            true
        } catch (err: kotlinx.coroutines.CancellationException) {
            throw err
        } catch (err: Exception) {
            Log.w(TAG, "sos pending requeue failed (${err.javaClass.simpleName})")
            false
        }

        private fun finish(context: Context, dedupeKey: String?, delivered: Boolean) {
            val key = dedupeKey ?: return
            runCatching { SosPendingStore.remove(context, key) }
                .onFailure { Log.w(TAG, "sos pending record could not be cleared") }
            SosReconnect.finish(key, delivered)
            runCatching { WorkManager.getInstance(context).cancelAllWorkByTag(tagFor(key)) }
        }

        internal suspend fun enqueueReconnect(context: Context, queued: SosAlertCodec.Queued) {
            try {
                schedule(context, queued, delayMs = 0, reconnect = true)
            } catch (err: kotlinx.coroutines.CancellationException) {
                throw err
            } catch (err: Exception) {
                Log.w(TAG, "sos reconnect enqueue failed (${err.javaClass.simpleName})")
            }
        }

        /**
         * Enqueues one link and suspends until WorkManager has stored it: `enqueueUniqueWork` is asynchronous, and
         * `Operation.await()` (work-runtime-ktx) throws if the enqueue failed, so callers never treat an unstored
         * retry as durable.
         */
        private suspend fun schedule(
            context: Context, queued: SosAlertCodec.Queued, delayMs: Long, reconnect: Boolean = false,
            replace: Boolean = false,
        ) {
            val key = queued.alert.dedupeKey ?: throw IllegalArgumentException("queued SOS without a dedupe key")
            // The agent can reach its API even when Android reports all of its own VPN-bound jobs
            // disconnected. Run the bounded SOS attempts and let the HTTP result decide.
            val request = OneTimeWorkRequestBuilder<SosRetryWorker>()
                .setInputData(Data.Builder().putAll(SosAlertCodec.encode(queued)).putBoolean(RECONNECT, reconnect).build())
                .addTag(tagFor(key))
                // Used only when a run could not queue its successor (SosQueueStep.RERUN_THIS_ATTEMPT).
                .setBackoffCriteria(BackoffPolicy.LINEAR, SosDeliveryPolicy.PERSISTENT_FIRST_DELAY_MS, TimeUnit.MILLISECONDS)
            if (reconnect && Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                request.setExpedited(OutOfQuotaPolicy.RUN_AS_NON_EXPEDITED_WORK_REQUEST)
            } else {
                request.setInitialDelay(delayMs, TimeUnit.MILLISECONDS)
            }
            val name = if (reconnect) "${tagFor(key)}:reconnect" else uniqueNameFor(key, queued.retryIndex)
            WorkManager.getInstance(context)
                .enqueueUniqueWork(name, if (replace) ExistingWorkPolicy.REPLACE else ExistingWorkPolicy.KEEP, request.build())
                .await()
        }
    }
}
