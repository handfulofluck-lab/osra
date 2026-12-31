package com.familyshield.agent.capabilities

import android.content.Context
import android.os.Process
import android.os.SystemClock
import androidx.work.BackoffPolicy
import androidx.work.CoroutineWorker
import androidx.work.ExistingWorkPolicy
import androidx.work.OneTimeWorkRequestBuilder
import androidx.work.WorkManager
import androidx.work.WorkerParameters
import com.familyshield.agent.di.WorkerEntryPoint
import com.familyshield.agent.setup.AccessibilityBindingState
import com.familyshield.agent.setup.MiuiAccessibilityRecoveryPolicy
import dagger.hilt.android.EntryPointAccessors
import java.util.concurrent.TimeUnit
import kotlinx.coroutines.delay

/**
 * #2647: Android connects the accessibility service a moment after it starts OSRA (1.2 seconds on the Redmi). A report
 * from that moment said "accessibility is missing" while its switch was on, and the parent was warned after a restart.
 *
 * So for two minutes after OSRA's start, a switch that is on without a connected service sends no permission report at
 * all; the server keeps the last one. OSRA never runs before the first unlock, so after a restart of the phone these two
 * minutes begin with that unlock or later. A switch that is off is reported at once, and the phone's own alert for a
 * service that stays away (`ServiceRecovery`) is not touched.
 */
object ReportAfterStartPolicy {
    const val WAIT_MS = 2 * 60_000L

    /** How long to wait before a report may say that accessibility is missing; 0 is now. */
    fun remainingWaitMs(binding: AccessibilityBindingState, sinceStartMs: Long): Long =
        if (binding != AccessibilityBindingState.ENABLED_BUT_NOT_BOUND) 0L else (WAIT_MS - sinceStartMs.coerceAtLeast(0L)).coerceAtLeast(0L)
}

/**
 * Sends the report that was held back, whatever it says by then. A system that keeps ending OSRA would otherwise begin
 * the two minutes again and again, and the parent would never hear of a real loss. Survives a restart.
 */
class ReportAfterStartWorker(context: Context, params: WorkerParameters) : CoroutineWorker(context, params) {

    override suspend fun doWork(): Result {
        // This job may itself have started OSRA, so the service gets its moment here too.
        var waitedMs = 0L
        while (waitedMs < CONNECT_MS && unbound(applicationContext)) {
            delay(STEP_MS)
            waitedMs += STEP_MS
        }
        val sent = EntryPointAccessors.fromApplication(applicationContext, WorkerEntryPoint::class.java)
            .usageReporter()
            .reportCapabilities(waitAfterStart = false)
        return if (sent || runAttemptCount >= MAX_RETRIES) Result.success() else Result.retry()
    }

    companion object {
        internal const val NAME = "report_after_start"
        private const val CONNECT_MS = 10_000L
        private const val STEP_MS = 500L

        /** After that the regular report carries the same state. */
        private const val MAX_RETRIES = 10

        private fun unbound(context: Context) =
            MiuiAccessibilityRecoveryPolicy.readBindingState(context) == AccessibilityBindingState.ENABLED_BUT_NOT_BOUND

        /** True when the report has to wait. The one that follows is then already planned. */
        internal fun holdsBack(context: Context): Boolean {
            val wait = ReportAfterStartPolicy.remainingWaitMs(
                binding = MiuiAccessibilityRecoveryPolicy.readBindingState(context),
                sinceStartMs = SystemClock.elapsedRealtime() - Process.getStartElapsedRealtime(),
            )
            if (wait <= 0L) return false
            // Without the planned report nothing may be held back. No network constraint: see `TamperAlertWorker.enqueue` (#1658).
            return runCatching {
                WorkManager.getInstance(context).enqueueUniqueWork(
                    NAME,
                    // KEEP: a second start must not push the report further away.
                    ExistingWorkPolicy.KEEP,
                    OneTimeWorkRequestBuilder<ReportAfterStartWorker>()
                        .setInitialDelay(wait, TimeUnit.MILLISECONDS)
                        .setBackoffCriteria(BackoffPolicy.LINEAR, 30, TimeUnit.SECONDS)
                        .build(),
                )
            }.isSuccess
        }
    }
}
