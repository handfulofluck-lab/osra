package com.familyshield.agent.setup

import android.content.Context
import android.os.PowerManager
import android.util.Log
import com.familyshield.agent.data.AgentSettings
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

        val verdict = BatteryExemptionWatch.evaluate(observedBefore, androidExemptNow, logged)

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
        val paired = runCatching { settings.isPaired() }.getOrNull()
        when (BatteryExemptionWatch.noticeAction(observedBefore, androidExemptNow, noticeShown, paired)) {
            BatteryNoticeAction.SHOW -> {
                // Persist first, and show only if the write succeeded, so a failed write cannot show it twice.
                if (runCatching { settings.setBatteryDropNoticeShown() }.isSuccess) {
                    runCatching { BatteryDropNotice.show(context) }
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

    /** @return the OS answer, or `null` when the service is missing — an absent service is not a lost exemption. */
    private fun ignoringOptimizations(context: Context): Boolean? =
        context.getSystemService(PowerManager::class.java)
            ?.isIgnoringBatteryOptimizations(context.packageName)
}
