package com.familyshield.agent.setup

import android.content.Context
import android.os.Build
import android.os.PowerManager
import android.util.Log
import androidx.work.ExistingWorkPolicy
import com.familyshield.agent.BuildConfig
import com.familyshield.agent.data.AgentSettings
import com.familyshield.agent.di.WorkerEntryPoint
import com.familyshield.agent.security.TamperAlertDedupe
import com.familyshield.agent.security.TamperAlertWorker
import com.familyshield.agent.security.TamperState
import dagger.hilt.android.EntryPointAccessors
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock

/**
 * Issue #1636: the only place the battery exemption is checked after setup.
 *
 * Called from both events Claude named — `BOOT_COMPLETED` and `MY_PACKAGE_REPLACED` — so a MIUI family whose
 * exemption was dropped by PowerKeeper learns about it instead of sitting unexempted until the next health poll
 * (and, per the 00:15 OTA rule, possibly missing the next update).
 *
 * The decision is [BatteryExemptionWatch] and the flow is [BatteryEpisodeRunner]; this class connects them to the
 * phone and runs one evaluation at a time. Both receivers reach the *same* settings through the same entry point,
 * which is why the second event returns `ALREADY_LOGGED` rather than a second log line (Codex, #1636, case B).
 */
object BatteryExemptionWatchdog {

    const val REASON_BOOT = "boot_completed"
    const val REASON_PACKAGE_REPLACED = "package_replaced"

    /**
     * #1636 (baseline): the 15-minute telemetry tick. It records the positive observation the detector needs
     * (Claude's decision 2 on #1639), and it is the read that catches MIUI's removal a few seconds *after* the
     * update broadcast (osra-security#78: whitelisted at 15:17:29, removed at 15:17:34).
     */
    const val REASON_HEALTH_SAMPLE = "health_sample"

    private const val TAG = "BatteryExemption"

    /**
     * Both receivers run in this process, and a restart and an update can arrive in the same second. The
     * read-then-write below is not atomic against a concurrent caller, so without this the two events could
     * both read `battery_drop_logged = false` and both report the drop — the double alert Codex's case B
     * exists to prevent. Serialising the whole evaluation, not just the write, is what makes the second caller
     * observe the first caller's report.
     */
    private val evaluation = Mutex()

    /**
     * Evaluates and persists. Returns the verdict so the caller can decide whether to act on it, and so a test
     * can assert the wiring without a device.
     *
     * Safe to call from a receiver: every step is `runCatching`-guarded, because a receiver that throws costs
     * the next boot its protection (the rule `BootReceiver` already states for its own steps).
     */
    suspend fun check(context: Context, settings: AgentSettings, reason: String): BatteryExemptionVerdict =
        evaluation.withLock {
            BatteryEpisodeRunner(AndroidBatteryEpisodeIo(context, settings), System::currentTimeMillis).run(reason)
        }

    /** The real phone behind [BatteryEpisodeRunner]: reads, the persisted facts, the notice and the alert queue. */
    private class AndroidBatteryEpisodeIo(
        private val context: Context,
        private val settings: AgentSettings,
    ) : BatteryEpisodeIo {

        /** ADR-0098: the way back is "Finish setup" on OSRA's home page. Read once a sample, so notice and alert agree. */
        private val finishSetup by lazy { runCatching { finishSetupShown(context) }.getOrDefault(false) }

        /**
         * `null` when the service is missing: an absent service is not a lost exemption. Also `null` on a phone without
         * any screen for the setting (ADR-0098): a notice there would ask for something that nobody can do.
         */
        override fun exemptNow(): Boolean? {
            val exempt = context.getSystemService(PowerManager::class.java)
                ?.isIgnoringBatteryOptimizations(context.packageName) ?: return null
            if (exempt || MiuiAutostartPolicy.hasBatterySaverScreen(context)) return exempt
            return exempt.takeIf {
                BatterySwitchPolicy.routeFor(context, activeDeviceAdmin = false) != BatterySwitchRoute.NONE
            }
        }

        override fun lastUpdateAtMs(): Long? {
            @Suppress("DEPRECATION") // flag-based getPackageInfo is deprecated at 33 but valid from 26
            val info = context.packageManager.getPackageInfo(context.packageName, 0)
            return info.lastUpdateTime.takeIf { it > info.firstInstallTime }
        }

        /** #1707: the validated parent confirmation of the MIUI PowerKeeper step. */
        override fun powerKeeperAttested(): Boolean = MiuiAutostartPolicy.isBatterySaverConfirmed(context)

        override fun autostartAllowed(): Boolean = MiuiAutostartPolicy.isAutostartReadAsAllowed(context)

        override suspend fun paired(): Boolean? = settings.classifyPairingState().pairedOrUnknown()

        /**
         * Whether this pairing finished its required setup once. The upgrade seed runs first, exactly as the alert
         * worker does, so a phone that was protected before this build counts as set up.
         */
        override suspend fun setupComplete(): Boolean {
            val deviceId = settings.deviceId()
            SetupCompletionStore.seedUpgradeLatchIfNeeded(context, deviceId)
            return SetupCompletionStore.isCompletedForDevice(context, deviceId)
        }

        override suspend fun observedExemptBefore(): Boolean = settings.batteryExemptObserved()
        override suspend fun dropLogged(): Boolean = settings.batteryDropLogged()

        override suspend fun recordHeld() {
            runCatching { settings.setBatteryExemptObserved() }
            // A fresh positive read ends the suppression: the next drop is a new drop.
            runCatching { settings.clearBatteryDropLogged() }
        }

        override suspend fun markDropLogged() = settings.setBatteryDropLogged()

        override suspend fun episode(): BatteryEpisode = settings.batteryEpisode()
        override suspend fun beginEpisode(startedAtMs: Long) = settings.saveBatteryEpisode(startedAtMs, alertDelivered = false)
        override suspend fun adoptEpisode(startedAtMs: Long, alertDelivered: Boolean) =
            settings.saveBatteryEpisode(startedAtMs, alertDelivered)
        override suspend fun clearEpisode() = settings.clearBatteryEpisode()

        override suspend fun postedAlertInstant(): Long? =
            TamperAlertDedupe.batteryExemptionLostInstant(TamperState.postedTamperAlertKeys(context), settings.deviceId())

        override fun showNotice() = BatteryDropNotice.show(context, finishSetup)
        override fun cancelNotice() = BatteryDropNotice.cancel(context)

        /**
         * Direct POST plus the durable worker (#1658): an unexempted phone is the one whose background jobs Android
         * holds back. `KEEP`, so a repeat never cancels a retry in flight or resets its slow TLS cadence.
         */
        override fun sendParentAlert(startedAtMs: Long) {
            TamperAlertWorker.enqueueAndPostImmediately(
                context,
                TamperAlertWorker.TYPE_BATTERY_EXEMPTION_LOST,
                eventAtMs = startedAtMs,
                app = if (finishSetup) TamperAlertWorker.FINISH_SETUP else "",
                existingWorkPolicy = ExistingWorkPolicy.KEEP,
            )
        }

        override fun log(line: String) {
            Log.i(TAG, line)
        }
    }

    /** ADR-0098: OSRA's home page has "Finish setup" now, so the child's notice and the parent's alert can name it. */
    internal fun finishSetupShown(context: Context): Boolean {
        val entry = EntryPointAccessors.fromApplication(context.applicationContext, WorkerEntryPoint::class.java)
        val deviceAdmin = entry.deviceAdminManager()
        if (BatteryWayOut(context, deviceAdmin).offered()) return true
        val grants = GrantChecks(context, deviceAdmin)
        val rows = OnboardingPolicy.rows(
            BuildConfig.CAPTURE_NOTIFICATIONS,
            Build.MANUFACTURER,
            batterySwitchAvailable = grants.batterySwitchAvailable(),
        ) { grants.isGranted(it) }
            .let { OnboardingPolicy.withAppInfoChoice(it, AppInfoSharing.choice(context)) }
            .let { SetupWithoutAdmin.applyTo(context, it, entry.agentSettings().deviceIdSync()) }
        return !OnboardingPolicy.canComplete(rows)
    }
}
