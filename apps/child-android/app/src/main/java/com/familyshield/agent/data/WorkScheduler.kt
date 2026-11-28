package com.familyshield.agent.data

import android.content.Context
import androidx.work.Constraints
import androidx.work.ExistingPeriodicWorkPolicy
import androidx.work.ExistingWorkPolicy
import androidx.work.NetworkType
import androidx.work.OneTimeWorkRequestBuilder
import androidx.work.PeriodicWorkRequestBuilder
import androidx.work.WorkManager
import com.familyshield.agent.commands.CommandPollWorker
import com.familyshield.agent.services.LocationRefreshPolicy
import com.familyshield.agent.services.LocationRefreshWorker
import com.familyshield.agent.services.PendingPingWorker
import com.familyshield.agent.telemetry.TelemetryWorker
import java.util.Calendar
import java.util.concurrent.TimeUnit

/** Enqueues the agent's periodic WorkManager jobs with ExistingPeriodicWorkPolicy.KEEP. */
object WorkScheduler {

    /** Enqueues (or keeps) the rules-sync (6 h), command-poll (60 s), location-refresh (2 h / 30 m flex),
     * pending-ping flush (30 min), telemetry (15 min) and midnight-reset (24 h) jobs. */
    fun scheduleAll(context: Context) {
        val wm = WorkManager.getInstance(context)
        val network = Constraints.Builder().setRequiredNetworkType(NetworkType.CONNECTED).build()

        wm.enqueueUniquePeriodicWork(
            RulesSyncWorker.WORK_NAME,
            ExistingPeriodicWorkPolicy.KEEP,
            PeriodicWorkRequestBuilder<RulesSyncWorker>(6, TimeUnit.HOURS)
                .setConstraints(network)
                .build(),
        )
        // NOTE: §14.2 keeps FCM receivers but adds HTTP polling so testers without FCM get commands.
        // NOTE: WorkManager clamps any periodic interval below 15 min up to 15 min, so this "60 s"
        // poll effectively runs every ~15 min; the true 60 s cadence is covered by LocationService's
        // in-process command loop while the foreground service runs.
        wm.enqueueUniquePeriodicWork(
            CommandPollWorker.WORK_NAME,
            ExistingPeriodicWorkPolicy.KEEP,
            PeriodicWorkRequestBuilder<CommandPollWorker>(60, TimeUnit.SECONDS)
                .setConstraints(network)
                .build(),
        )
        // Issue #1053: Doze-resilient background location refresh (<= 2.5-3 h spacing across Doze
        // maintenance windows) so an overnight stationary phone never goes 9 hours stale.
        wm.enqueueUniquePeriodicWork(
            LocationRefreshWorker.WORK_NAME,
            ExistingPeriodicWorkPolicy.KEEP,
            PeriodicWorkRequestBuilder<LocationRefreshWorker>(
                LocationRefreshPolicy.REFRESH_INTERVAL_HOURS,
                TimeUnit.HOURS,
                LocationRefreshPolicy.FLEX_INTERVAL_MINUTES,
                TimeUnit.MINUTES,
            )
                .setConstraints(network)
                .build(),
        )
        // Issue #1053: ensure freshly paired phones have the Room pending-ping flush backstop
        // immediately without waiting for BOOT_COMPLETED.
        PendingPingWorker.schedule(context)
        // Plan 2.6: the scan queue's periodic drain (network-constrained).
        com.familyshield.agent.social.ScanFlushWorker.schedulePeriodic(context)
        wm.enqueueUniquePeriodicWork(
            TelemetryWorker.WORK_NAME,
            ExistingPeriodicWorkPolicy.KEEP,
            PeriodicWorkRequestBuilder<TelemetryWorker>(15, TimeUnit.MINUTES)
                .setConstraints(network)
                .build(),
        )
        wm.enqueueUniquePeriodicWork(
            MidnightResetWorker.WORK_NAME,
            ExistingPeriodicWorkPolicy.KEEP,
            PeriodicWorkRequestBuilder<MidnightResetWorker>(24, TimeUnit.HOURS)
                .setInitialDelay(msUntilNextMidnight(), TimeUnit.MILLISECONDS)
                .build(),
        )
        // #1130: periodic KEEP can leave a fresh install waiting hours. Every service start also
        // requests an immediate fetch; RulesSyncWorker retries while a paired cache stays empty.
        syncNowAtStartup(context)
    }

    /**
     * Enqueues a one-off immediate rules refresh (run right after pairing, §14.2, and on every push, #864).
     *
     * `APPEND_OR_REPLACE`, not `KEEP` (Ahmed's #1107 review): with `KEEP`, two rule changes seconds apart collapse
     * into one sync — and if that sync already fetched before the second change committed, the second change waits
     * for the six-hour tick. Appending gives at most the running sync plus one follow-up, which is what "a burst of
     * pushes collapses" was always meant to mean.
     */
    fun syncNow(context: Context) {
        val network = Constraints.Builder().setRequiredNetworkType(NetworkType.CONNECTED).build()
        WorkManager.getInstance(context).enqueueUniqueWork(
            RULES_SYNC_NOW,
            ExistingWorkPolicy.APPEND_OR_REPLACE,
            OneTimeWorkRequestBuilder<RulesSyncWorker>()
                .setConstraints(network)
                .build(),
        )
    }

    /**
     * Coalesces boot, pairing, package-replacement and foreground-service startup into the latest one
     * immediate worker. Push-driven [syncNow] deliberately keeps its separate APPEND_OR_REPLACE policy.
     */
    fun syncNowAtStartup(context: Context) {
        val network = Constraints.Builder().setRequiredNetworkType(NetworkType.CONNECTED).build()
        WorkManager.getInstance(context).enqueueUniqueWork(
            RULES_SYNC_NOW_STARTUP,
            ExistingWorkPolicy.REPLACE,
            OneTimeWorkRequestBuilder<RulesSyncWorker>()
                .setConstraints(network)
                .build(),
        )
    }

    /** Unique work name for the post-pairing one-off rules sync. */
    const val RULES_SYNC_NOW: String = "rules_sync_now"
    /** Unique work name for the coalesced lifecycle-startup rules sync. */
    const val RULES_SYNC_NOW_STARTUP: String = "rules_sync_now_startup"

    /**
     * Issue #1073: asks for one command poll [delayMs] from now.
     *
     * A single `401 device_revoked` is only half a confirmation, so the poller needs a second answer a minute
     * later. On a phone whose `LocationService` is down the only poll left is [CommandPollWorker], which
     * WorkManager clamps to ~15 minutes — that clamp is what made the worst case ~30 minutes. One expedited
     * one-off turns it into ~2. REPLACE, not KEEP: a newer answer replaces the pending follow-up instead of
     * queueing a second one.
     */
    fun pollCommandsSoon(context: Context, delayMs: Long = REVOKED_FOLLOW_UP_MS) {
        val network = Constraints.Builder().setRequiredNetworkType(NetworkType.CONNECTED).build()
        WorkManager.getInstance(context).enqueueUniqueWork(
            COMMAND_POLL_SOON,
            ExistingWorkPolicy.REPLACE,
            OneTimeWorkRequestBuilder<CommandPollWorker>()
                .setConstraints(network)
                .setInitialDelay(delayMs, TimeUnit.MILLISECONDS)
                .build(),
        )
    }

    /** Unique work name for the follow-up poll after a first `device_revoked` answer (#1073). */
    const val COMMAND_POLL_SOON: String = "command_poll_soon"

    /** 70 s: past the policy's 60 s confirmation interval, with room for a slow second request. */
    const val REVOKED_FOLLOW_UP_MS: Long = 70_000L

    private fun msUntilNextMidnight(): Long {
        val now = Calendar.getInstance()
        val next = Calendar.getInstance().apply {
            add(Calendar.DAY_OF_YEAR, 1)
            set(Calendar.HOUR_OF_DAY, 0)
            set(Calendar.MINUTE, 0)
            set(Calendar.SECOND, 0)
            set(Calendar.MILLISECOND, 0)
        }
        return (next.timeInMillis - now.timeInMillis).coerceAtLeast(0L)
    }
}
