package com.familyshield.agent.data

import android.content.Context
import androidx.work.ExistingPeriodicWorkPolicy
import androidx.work.ExistingWorkPolicy
import androidx.work.OneTimeWorkRequestBuilder
import androidx.work.PeriodicWorkRequestBuilder
import androidx.work.WorkManager
import androidx.work.workDataOf
import com.familyshield.agent.commands.CommandPollWorker
import com.familyshield.agent.telemetry.TelemetryWorker
import java.util.Calendar
import java.util.concurrent.TimeUnit

/**
 * Enqueues the agent's WorkManager jobs.
 *
 * #1658: no job here carries a network constraint. With OSRA's own VPN up, Android can bind OSRA's uid to that VPN
 * network after Wi-Fi or mobile data reconnects, even though the VPN excludes OSRA's uid. JobScheduler then never
 * marks CONNECTIVITY satisfied for OSRA, and every network-constrained job stalls for hours while the phone is
 * online (Redmi 4 Dec and 10 Dec). The workers try the real HTTP call and retry on failure instead, as
 * `SosRetryWorker` has done since #1521. Network-dependent periodic work uses `ExistingPeriodicWorkPolicy.UPDATE`,
 * so a phone that updates drops the constraint from the work it already has. `KEEP` would leave it stuck.
 */
object WorkScheduler {

    /** Enqueues (or updates) the rules-sync (6 h), command-poll (15 min backstop), scan-flush (15 min),
     * pending-ping (30 min), telemetry (15 min) and midnight-reset (24 h) jobs. */
    fun scheduleAll(context: Context) {
        val wm = WorkManager.getInstance(context)
        // #1658: one-time work enqueued by an older build under these names still carries the network
        // constraint and can sit stalled forever. KEEP and APPEND would queue behind it, so it is cancelled
        // and the work now uses new names. A no-op once the old work is gone.
        LEGACY_CONSTRAINED_WORK.forEach { wm.cancelUniqueWork(it) }

        wm.enqueueUniquePeriodicWork(
            RulesSyncWorker.WORK_NAME,
            ExistingPeriodicWorkPolicy.UPDATE,
            PeriodicWorkRequestBuilder<RulesSyncWorker>(6, TimeUnit.HOURS)
                .build(),
        )
        // NOTE: §14.2 keeps FCM receivers and adds HTTP polling so testers without FCM get commands.
        // #1658 Part B (item 5): WorkManager's minimum periodic interval is 15 min (an older 60 s request
        // was silently clamped up to 15 min). Real sub-minute command latency comes from LocationService's
        // in-process poll loop (10 s while locked/paused, <=60 s screen on, X-Poll-After 600 s / 60 s idle)
        // plus expedited CommandPollWorker.requestFetchNow on FCM wake; this periodic job is the 15-min
        // backstop when LocationService is not running.
        wm.enqueueUniquePeriodicWork(
            CommandPollWorker.WORK_NAME,
            ExistingPeriodicWorkPolicy.UPDATE,
            PeriodicWorkRequestBuilder<CommandPollWorker>(15, TimeUnit.MINUTES)
                .build(),
        )
        // Plan 2.6: the scan queue's periodic drain.
        com.familyshield.agent.social.ScanFlushWorker.schedulePeriodic(context)
        // #1658 Part B: register PendingPingWorker here too so fresh pairing schedules it before first reboot.
        com.familyshield.agent.services.PendingPingWorker.schedule(context)
        wm.enqueueUniquePeriodicWork(
            TelemetryWorker.WORK_NAME,
            ExistingPeriodicWorkPolicy.UPDATE,
            PeriodicWorkRequestBuilder<TelemetryWorker>(15, TimeUnit.MINUTES)
                .build(),
        )
        wm.enqueueUniquePeriodicWork(
            MidnightResetWorker.WORK_NAME,
            ExistingPeriodicWorkPolicy.KEEP,
            PeriodicWorkRequestBuilder<MidnightResetWorker>(24, TimeUnit.HOURS)
                .setInitialDelay(msUntilNextMidnight(), TimeUnit.MILLISECONDS)
                .build(),
        )
        // #1357 (M6): one location fix per four hours even with the foreground service dead. Scheduled
        // relative to the last usable fix, not on a fixed period (#1361 review).
        com.familyshield.agent.services.LocationFallbackWorker.scheduleNext(context)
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
        WorkManager.getInstance(context).enqueueUniqueWork(
            RULES_SYNC_NOW,
            ExistingWorkPolicy.APPEND_OR_REPLACE,
            OneTimeWorkRequestBuilder<RulesSyncWorker>()
                .build(),
        )
    }

    /**
     * Coalesces boot, pairing, package-replacement and foreground-service startup into the latest one
     * immediate worker. Push-driven [syncNow] deliberately keeps its separate APPEND_OR_REPLACE policy.
     */
    fun syncNowAtStartup(context: Context) {
        WorkManager.getInstance(context).enqueueUniqueWork(
            RULES_SYNC_NOW_STARTUP,
            ExistingWorkPolicy.REPLACE,
            OneTimeWorkRequestBuilder<RulesSyncWorker>()
                .build(),
        )
    }

    /** Unique work name for the post-pairing one-off rules sync. */
    const val RULES_SYNC_NOW: String = "rules_sync_now_v2"

    /**
     * #1658: unique names that older builds enqueued with a network constraint under a KEEP or APPEND policy.
     * Cancelled on every [scheduleAll]; their work now runs under new names without the constraint.
     */
    val LEGACY_CONSTRAINED_WORK: List<String> = listOf(
        "rules_sync_now",
        "command_poll_wake",
        "scan_flush_retry",
    )
    /** Unique work name for the coalesced lifecycle-startup rules sync. */
    const val RULES_SYNC_NOW_STARTUP: String = "rules_sync_now_startup"

    /**
     * Issue #1073: asks for one command poll [delayMs] from now.
     *
     * A single `401 device_revoked` is only half a confirmation, so the poller needs a second answer a minute
     * later. On a phone whose `LocationService` is down the only poll left is [CommandPollWorker], which
     * WorkManager clamps to ~15 minutes — that clamp is what made the worst case ~30 minutes. The wake flag
     * lets this confirmation run while LocationService is active. CommandPoller schedules only a new first
     * answer, so REPLACE lets a running follow-up leave a successor without moving an early repeat's deadline.
     */
    fun pollCommandsSoon(context: Context, delayMs: Long = REVOKED_FOLLOW_UP_MS) {
        WorkManager.getInstance(context).enqueueUniqueWork(
            COMMAND_POLL_SOON,
            ExistingWorkPolicy.REPLACE,
            OneTimeWorkRequestBuilder<CommandPollWorker>()
                .setInputData(workDataOf(CommandPollWorker.KEY_WAKE to true))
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
