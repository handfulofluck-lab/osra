package com.familyshield.agent.setup

import android.content.Context
import android.os.Build
import android.os.PowerManager
import android.util.Log
import com.familyshield.agent.BuildConfig
import com.familyshield.agent.data.AgentSettings
import com.familyshield.agent.di.WorkerEntryPoint
import com.familyshield.agent.security.TamperAlertWorker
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
 * The decision is [BatteryExemptionWatch]; this class only reads the OS, reads and writes the two persisted
 * facts, and logs. Both receivers reach the *same* settings through the same entry point, which is what makes
 * the second event returns `ALREADY_LOGGED` rather than a second log line (Codex, #1636, case B).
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
            evaluateAndRecord(context, settings, reason)
        }

    private suspend fun evaluateAndRecord(
        context: Context,
        settings: AgentSettings,
        reason: String,
    ): BatteryExemptionVerdict {
        // `getOrNull`, not `getOrDefault(false)`: an unreadable status is not a lost exemption. Treating a throw
        // as `false` made a broken PowerManager read look like a drop and consume the reporting flag
        // (Codex, #1639 readback).
        val androidExemptNow = runCatching { ignoringOptimizations(context) }.getOrNull()
        // Both reads are nullable on purpose: an unreadable persisted flag must not be read as "never observed"
        // or "not reported yet", because either would fabricate a drop.
        val observedBefore = runCatching { settings.batteryExemptObserved() }.getOrNull()
        val logged = runCatching { settings.batteryDropLogged() }.getOrNull()

        // #1707: the validated parent confirmation of the MIUI PowerKeeper step. Unreadable is unknown, never
        // "not attested": that would tell an attested family their battery step dropped.
        val attested = runCatching { MiuiAutostartPolicy.isBatterySaverConfirmed(context) }.getOrNull()

        val verdict = BatteryExemptionWatch.evaluate(observedBefore, androidExemptNow, logged, attested)

        if (BatteryExemptionWatch.authorizesWrites(verdict)) {
            runCatching { settings.setBatteryExemptObserved() }
            // A fresh positive read ends the suppression: the next drop is a new drop.
            runCatching { settings.clearBatteryDropLogged() }
        }
        if (BatteryExemptionWatch.marksDropLogged(verdict)) {
            runCatching { settings.setBatteryDropLogged() }
        }

        Log.i(TAG, BatteryExemptionWatch.logLine(verdict, reason))
        // #1636 (notice row): lead the child phone back to the battery step, once per drop episode. Guarded like
        // every other step here: a notification that cannot be posted must not cost a receiver its broadcast.
        val noticeShown = runCatching { settings.batteryDropNoticeShown() }.getOrNull()
        val paired = runCatching { settings.isSignAndUploadAllowed() }.getOrNull()
        // #1707: "after a positive setup". While the required steps are still open the battery step is in front
        // of the parent, so nothing is said yet; an unreadable latch is unknown, not "complete".
        val setupComplete = runCatching { setupCompleteFor(context, settings) }.getOrNull()
        val action = BatteryExemptionWatch.noticeAction(
            observedExemptBefore = observedBefore,
            androidExemptNow = androidExemptNow,
            noticeShown = noticeShown,
            paired = paired,
            setupComplete = setupComplete,
            powerKeeperAttested = attested,
        )
        when (action) {
            BatteryNoticeAction.SHOW -> {
                // Persist first, and show only if the write succeeded, so a failed write cannot show it twice.
                if (runCatching { settings.setBatteryDropNoticeShown() }.isSuccess) {
                    val finishSetup = runCatching { finishSetupShown(context) }.getOrDefault(false)
                    runCatching { BatteryDropNotice.show(context, finishSetup) }
                    // #1707: the parent is told in the same step, once per episode. The shown flag above is
                    // the one gate for both, so the child notice and the parent alert cannot drift apart.
                    runCatching {
                        TamperAlertWorker.enqueue(
                            context,
                            TamperAlertWorker.TYPE_BATTERY_EXEMPTION_LOST,
                            eventAtMs = System.currentTimeMillis(),
                            app = if (finishSetup) TamperAlertWorker.FINISH_SETUP else "",
                        )
                    }
                }
            }
            BatteryNoticeAction.WITHDRAW -> {
                runCatching { settings.clearBatteryDropNoticeShown() }
                runCatching { BatteryDropNotice.cancel(context) }
            }
            BatteryNoticeAction.NONE -> Unit
        }
        return verdict
    }

    /** ADR-0098: OSRA's home page has "Finish setup" now, so the child's notice and the parent's alert can name it. */
    internal fun finishSetupShown(context: Context): Boolean {
        val deviceAdmin = EntryPointAccessors.fromApplication(context.applicationContext, WorkerEntryPoint::class.java)
            .deviceAdminManager()
        if (BatteryWayOut(context, deviceAdmin).offered()) return true
        val grants = GrantChecks(context, deviceAdmin)
        val rows = OnboardingPolicy.rows(
            BuildConfig.CAPTURE_NOTIFICATIONS,
            Build.MANUFACTURER,
            batterySwitchAvailable = grants.batterySwitchAvailable(),
        ) { grants.isGranted(it) }
        return !OnboardingPolicy.canComplete(OnboardingPolicy.withAppInfoChoice(rows, AppInfoSharing.choice(context)))
    }

    /**
     * Whether this pairing finished its required setup once. The upgrade seed runs first, exactly as the alert
     * worker does, so a phone that was protected before this build counts as set up.
     */
    private suspend fun setupCompleteFor(context: Context, settings: AgentSettings): Boolean {
        val deviceId = settings.deviceId()
        SetupCompletionStore.seedUpgradeLatchIfNeeded(context, deviceId)
        return SetupCompletionStore.isCompletedForDevice(context, deviceId)
    }

    /**
     * @return the OS answer, or `null` when the service is missing — an absent service is not a lost exemption. Also
     * `null` on a phone without any screen for the setting (ADR-0098): a notice there would ask for something that
     * nobody can do.
     */
    private fun ignoringOptimizations(context: Context): Boolean? {
        val exempt = context.getSystemService(PowerManager::class.java)
            ?.isIgnoringBatteryOptimizations(context.packageName) ?: return null
        if (exempt || MiuiAutostartPolicy.hasBatterySaverScreen(context)) return exempt
        return exempt.takeIf {
            BatterySwitchPolicy.routeFor(context, activeDeviceAdmin = false) != BatterySwitchRoute.NONE
        }
    }
}
