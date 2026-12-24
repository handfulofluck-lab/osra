package com.familyshield.agent.sos

import kotlinx.coroutines.CancellationException

/**
 * #1507 (Codex review): what one [SosRetryWorker] run returns once its attempt has an outcome.
 *
 * A retry is durable only once WorkManager has accepted the next link: `enqueueUniqueWork` is asynchronous, so
 * [enqueueNext] must await its `Operation` and throw if it failed. Until it returns, this run is not finished;
 * if it fails, this run asks WorkManager to re-run the same attempt instead of ending, so the SOS is never left
 * with no pending work. Pure, so the ordering and the failure path are JVM-tested without WorkManager.
 */
object SosQueueStep {

    enum class Next {
        /** Delivered, refused, or the next link is confirmed queued: this run may end with success. */
        DONE,

        /** The next link could not be queued: re-run this same attempt (WorkManager `Result.retry()`). */
        RERUN_THIS_ATTEMPT,
    }

    suspend fun afterAttempt(outcome: SosDeliveryPolicy.Outcome, enqueueNext: suspend () -> Unit): Next =
        when (outcome) {
            SosDeliveryPolicy.Outcome.DELIVERED, SosDeliveryPolicy.Outcome.REFUSED -> Next.DONE
            SosDeliveryPolicy.Outcome.RETRY -> try {
                enqueueNext()
                Next.DONE
            } catch (c: CancellationException) {
                throw c
            } catch (e: Exception) {
                Next.RERUN_THIS_ATTEMPT
            }
        }
}
