package com.familyshield.agent.recovery

import android.content.Context
import android.net.ConnectivityManager
import android.net.NetworkCapabilities
import android.os.SystemClock
import com.familyshield.agent.data.WorkScheduler
import com.familyshield.agent.update.ChildUpdateSchedule
import java.util.concurrent.atomic.AtomicLong

/**
 * #1658 Part B (item 4): in-process record of the most recent WorkManager worker execution.
 *
 * Every child worker calls [recordWorkerCompleted] as it finishes `doWork()`. Because the stall
 * this watches for is JobScheduler / WorkManager failing to dispatch `doWork()` at all while OSRA's
 * foreground services remain alive, any worker reaching `doWork()` proves the scheduler is alive.
 */
object WorkerHeartbeat {

    private const val NO_COMPLETION: Long = -1L
    private val lastCompleted = AtomicLong(NO_COMPLETION)

    private fun defaultElapsedMs(): Long =
        runCatching { SystemClock.elapsedRealtime() }.getOrElse { System.nanoTime() / 1_000_000L }

    /** Records that a WorkManager worker reached and finished `doWork()` at [nowElapsedMs]. */
    fun recordWorkerCompleted(nowElapsedMs: Long = defaultElapsedMs()) {
        if (nowElapsedMs < 0L) return
        lastCompleted.accumulateAndGet(nowElapsedMs) { prev, next ->
            if (prev == NO_COMPLETION || next > prev) next else prev
        }
    }

    /** Monotonic elapsed timestamp of the latest worker completion, or null if none has run yet. */
    fun lastCompletedElapsedMs(): Long? = lastCompleted.get().takeIf { it != NO_COMPLETION }

    /** Test-only reset for deterministic JVM runs. */
    internal fun resetForTest() {
        lastCompleted.set(NO_COMPLETION)
    }
}

/**
 * #1658 Part B (item 4): pure decision and privacy-safe log formatting for the 30-minute
 * WorkManager stall watchdog that runs inside [com.familyshield.agent.services.LocationService]'s
 * foreground heartbeat loop.
 */
object WorkerStallWatchdogPolicy {

    /** Maximum quiet stretch without a worker completion while online before recovery triggers. */
    const val STALL_THRESHOLD_MS: Long = 30L * 60L * 1000L

    /** Minimum spacing between in-process stall recovery passes so a persistent stall cannot spin. */
    const val RECOVERY_COOLDOWN_MS: Long = 30L * 60L * 1000L

    /** Explicit allowlist of transport tokens permitted in `worker_stall_detected` logs (zero PII). */
    val ALLOWED_TRANSPORTS: Set<String> = setOf(
        "wifi",
        "cellular",
        "ethernet",
        "vpn",
        "bluetooth",
        "wifi_aware",
        "lowpan",
        "usb",
    )

    /** Explicit allowlist of capability tokens permitted in `worker_stall_detected` logs (zero PII). */
    val ALLOWED_CAPABILITIES: Set<String> = setOf(
        "internet",
        "validated",
        "not_vpn",
        "not_metered",
        "not_roaming",
        "foreground",
        "not_suspended",
    )

    /**
     * Returns `true` when the phone is paired, consent is active, the phone is online, at least
     * [STALL_THRESHOLD_MS] has elapsed since the latest worker completion (or service start if no
     * worker has ever completed in this process), and the cooldown since the last recovery passed.
     */
    fun shouldRecover(
        paired: Boolean,
        consentPaused: Boolean,
        online: Boolean,
        lastWorkerCompletedElapsedMs: Long?,
        serviceStartedElapsedMs: Long,
        lastRecoveryElapsedMs: Long?,
        nowElapsedMs: Long,
    ): Boolean {
        if (!paired || consentPaused || !online) return false
        val reference = referenceElapsedMs(lastWorkerCompletedElapsedMs, serviceStartedElapsedMs)
        if (nowElapsedMs - reference < STALL_THRESHOLD_MS) return false
        if (lastRecoveryElapsedMs != null && nowElapsedMs - lastRecoveryElapsedMs < RECOVERY_COOLDOWN_MS) {
            return false
        }
        return true
    }

    /**
     * True when the device appears online without trusting `NET_CAPABILITY_VALIDATED` (which can
     * stay false for OSRA's uid while OSRA's own VPN is up, #1658). Either a recent successful HTTP
     * call from the foreground service OR an underlying Wi-Fi/cellular/ethernet transport carrying
     * `NET_CAPABILITY_INTERNET` counts as online.
     */
    fun isOnline(
        lastSuccessfulHttpElapsedMs: Long?,
        hasUnderlyingInternetTransport: Boolean,
        nowElapsedMs: Long,
    ): Boolean {
        if (hasUnderlyingInternetTransport) return true
        if (lastSuccessfulHttpElapsedMs != null && nowElapsedMs >= lastSuccessfulHttpElapsedMs) {
            return nowElapsedMs - lastSuccessfulHttpElapsedMs <= STALL_THRESHOLD_MS
        }
        return false
    }

    /** Whole minutes elapsed since the latest worker completion (or service start). */
    fun stallDurationMinutes(
        lastWorkerCompletedElapsedMs: Long?,
        serviceStartedElapsedMs: Long,
        nowElapsedMs: Long,
    ): Long {
        val reference = referenceElapsedMs(lastWorkerCompletedElapsedMs, serviceStartedElapsedMs)
        return ((nowElapsedMs - reference).coerceAtLeast(0L)) / 60_000L
    }

    /**
     * Formats the privacy-safe `worker_stall_detected` log line: transports and capabilities only,
     * filtered through [ALLOWED_TRANSPORTS] and [ALLOWED_CAPABILITIES] so no SSID, IP, BSSID,
     * device id, or child id can ever be logged.
     */
    fun formatStallLogLine(
        stallMinutes: Long,
        transports: Collection<String>,
        capabilities: Collection<String>,
    ): String {
        val safeTransports = transports.map { it.lowercase() }.filter { it in ALLOWED_TRANSPORTS }.distinct().sorted()
        val safeCapabilities = capabilities.map { it.lowercase() }.filter { it in ALLOWED_CAPABILITIES }.distinct().sorted()
        return "worker_stall_detected stallMin=${stallMinutes.coerceAtLeast(0L)} " +
            "transports=[${safeTransports.joinToString(",")}] " +
            "capabilities=[${safeCapabilities.joinToString(",")}]"
    }

    private fun referenceElapsedMs(lastWorkerCompletedElapsedMs: Long?, serviceStartedElapsedMs: Long): Long =
        if (lastWorkerCompletedElapsedMs != null && lastWorkerCompletedElapsedMs >= serviceStartedElapsedMs) {
            lastWorkerCompletedElapsedMs
        } else {
            serviceStartedElapsedMs
        }
}

/**
 * Android edge helper for [WorkerStallWatchdogPolicy]: reads only transport/capability enum labels
 * from [ConnectivityManager] — never SSIDs, IPs, routes, or hostnames.
 */
object WatchdogNetworkSnapshot {

    data class Snapshot(
        val transports: List<String>,
        val capabilities: List<String>,
        val hasUnderlyingInternetTransport: Boolean,
    )

    @Suppress("DEPRECATION") // allNetworks lets us see Wi-Fi/cellular even when activeNetwork points at OSRA's VPN
    fun read(context: Context): Snapshot {
        val cm = runCatching { context.getSystemService(ConnectivityManager::class.java) }.getOrNull()
            ?: return Snapshot(emptyList(), emptyList(), hasUnderlyingInternetTransport = false)
        val activeCaps = runCatching { cm.getNetworkCapabilities(cm.activeNetwork) }.getOrNull()
        val transports = extractTransports(activeCaps)
        val capabilities = extractCapabilities(activeCaps)
        val allCaps = buildList {
            if (activeCaps != null) add(activeCaps)
            runCatching { cm.allNetworks }.getOrNull()?.forEach { net ->
                runCatching { cm.getNetworkCapabilities(net) }.getOrNull()?.let { add(it) }
            }
        }
        val hasUnderlyingInternet = allCaps.any { caps ->
            caps.hasCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET) &&
                (
                    caps.hasTransport(NetworkCapabilities.TRANSPORT_WIFI) ||
                        caps.hasTransport(NetworkCapabilities.TRANSPORT_CELLULAR) ||
                        caps.hasTransport(NetworkCapabilities.TRANSPORT_ETHERNET)
                    )
        }
        return Snapshot(
            transports = transports,
            capabilities = capabilities,
            hasUnderlyingInternetTransport = hasUnderlyingInternet,
        )
    }

    private fun extractTransports(caps: NetworkCapabilities?): List<String> {
        if (caps == null) return emptyList()
        return buildList {
            if (caps.hasTransport(NetworkCapabilities.TRANSPORT_WIFI)) add("wifi")
            if (caps.hasTransport(NetworkCapabilities.TRANSPORT_CELLULAR)) add("cellular")
            if (caps.hasTransport(NetworkCapabilities.TRANSPORT_ETHERNET)) add("ethernet")
            if (caps.hasTransport(NetworkCapabilities.TRANSPORT_VPN)) add("vpn")
            if (caps.hasTransport(NetworkCapabilities.TRANSPORT_BLUETOOTH)) add("bluetooth")
            if (caps.hasTransport(NetworkCapabilities.TRANSPORT_WIFI_AWARE)) add("wifi_aware")
            if (caps.hasTransport(NetworkCapabilities.TRANSPORT_LOWPAN)) add("lowpan")
        }
    }

    private fun extractCapabilities(caps: NetworkCapabilities?): List<String> {
        if (caps == null) return emptyList()
        return buildList {
            if (caps.hasCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET)) add("internet")
            if (caps.hasCapability(NetworkCapabilities.NET_CAPABILITY_VALIDATED)) add("validated")
            if (caps.hasCapability(NetworkCapabilities.NET_CAPABILITY_NOT_VPN)) add("not_vpn")
            if (caps.hasCapability(NetworkCapabilities.NET_CAPABILITY_NOT_METERED)) add("not_metered")
            if (caps.hasCapability(NetworkCapabilities.NET_CAPABILITY_NOT_ROAMING)) add("not_roaming")
            if (caps.hasCapability(NetworkCapabilities.NET_CAPABILITY_FOREGROUND)) add("foreground")
            if (caps.hasCapability(NetworkCapabilities.NET_CAPABILITY_NOT_SUSPENDED)) add("not_suspended")
        }
    }
}

/**
 * #1658 Part B (Claude / Antigravity review on #1659): belt-and-braces one-time WorkManager
 * re-registration from [com.familyshield.agent.FamilyShieldApp.onCreate].
 *
 * `PackageReplacedReceiver` re-registers work on `ACTION_MY_PACKAGE_REPLACED`, but on MIUI or
 * force-stopped updates that broadcast may be suppressed. Running this once on the first paired
 * cold start guarantees legacy `NetworkType.CONNECTED` jobs are updated/cancelled immediately.
 */
object WorkConstraintMigration {

    private const val PREFS_NAME = "work_migration_state"
    private const val KEY_DROPPED_1658 = "work_constraints_dropped_1658"

    fun shouldRun(paired: Boolean, unlinkPending: Boolean, alreadyMigrated: Boolean): Boolean =
        paired && !unlinkPending && !alreadyMigrated

    fun runOnceIfNeeded(context: Context, paired: Boolean, unlinkPending: Boolean): Boolean {
        val prefs = context.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
        if (!shouldRun(paired, unlinkPending, prefs.getBoolean(KEY_DROPPED_1658, false))) {
            return false
        }
        val mainOk = runCatching { WorkScheduler.scheduleAll(context) }.isSuccess
        val updateOk = runCatching { ChildUpdateSchedule.schedule(context) }.isSuccess
        if (mainOk && updateOk) {
            prefs.edit().putBoolean(KEY_DROPPED_1658, true).apply()
            return true
        }
        return false
    }
}
