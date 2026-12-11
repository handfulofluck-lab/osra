package com.familyshield.agent.setup

import android.content.Context
import android.os.PowerManager
import android.util.Log
import com.familyshield.agent.data.AgentSettings
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock

/** Result of a single serialised watchdog evaluation. */
data class BatteryExemptionCheckResult(
    val verdict: BatteryExemptionVerdict,
    val noticeAction: BatteryExemptionNoticeAction,
)

/**
 * Minimal persistence/state contract consumed by [BatteryExemptionWatchdog] so unit tests can
 * exercise the real watchdog (concurrency, persist-before-emit, upgrade from `#1639`, and
 * recovery) without needing Android DataStore.
 */
interface BatteryExemptionStore {
    suspend fun batteryExemptObserved(): Boolean
    suspend fun setBatteryExemptObserved()
    suspend fun batteryDropLogged(): Boolean
    suspend fun setBatteryDropLogged()
    suspend fun clearBatteryDropLogged()
    suspend fun batteryDropNoticeDelivered(): Boolean
    suspend fun setBatteryDropNoticeDelivered()
    suspend fun clearBatteryDropNoticeDelivered()
    suspend fun isPaired(): Boolean
}

/**
 * Issue #1636: the single serialised place the Android battery exemption is sampled, recorded, and
 * turned into the child-phone notice.
 *
 * Called from:
 * - `BOOT_COMPLETED` ([com.familyshield.agent.receivers.BootReceiver])
 * - `MY_PACKAGE_REPLACED` ([com.familyshield.agent.receivers.PackageReplacedReceiver])
 * - 15-second post-update settled worker ([BatteryExemptionRecheckWorker]) to catch MIUI
 *   PowerKeeper removing the UID from `deviceidle` ~5 s after `install -r`
 * - Setup resume ([PairingActivity], `allowNotify = false`) to record a real positive baseline and
 *   cancel the notice on recovery without popping a redundant banner on top of setup
 * - Periodic normal health samples ([com.familyshield.agent.telemetry.UsageReporter]) so a positive
 *   Android exemption is recorded as baseline and silent drops are caught even if a broadcast missed.
 *
 * Both the diagnostic flag (`battery_drop_logged`) and the notice flag
 * (`battery_drop_notice_delivered`) are evaluated and persisted under one process-wide [Mutex].
 * On `NOTIFY`, the delivered flag is persisted and confirmed **before** the notification is posted
 * so a failed write or crash cannot produce a double alert (Codex, #1636 comment 7567145207).
 */
object BatteryExemptionWatchdog {

    const val REASON_BOOT = "boot_completed"
    const val REASON_PACKAGE_REPLACED = "package_replaced"
    const val REASON_POST_UPDATE_SETTLED = "post_update_settled"
    const val REASON_SETUP = "setup"
    const val REASON_HEALTH_SAMPLE = "health_sample"

    private const val TAG = "BatteryExemption"

    /**
     * Both receivers and the settled worker run in this process, and a restart and an update can
     * arrive in the same second. Serialising the whole read-evaluate-write-emit sequence prevents
     * overlapping callers from both reading `false` and double-logging or double-notifying.
     */
    private val evaluation = Mutex()

    /**
     * Backward-compatible entry point returning the diagnostic [BatteryExemptionVerdict].
     * Also runs the notice path (post on drop, cancel on recovery) when [allowNotify] is true.
     */
    suspend fun check(
        context: Context,
        settings: AgentSettings,
        reason: String,
        allowNotify: Boolean = true,
    ): BatteryExemptionVerdict =
        checkAndNotify(context, settings, reason, allowNotify = allowNotify).verdict

    /**
     * Evaluates both the diagnostic verdict and the child-phone notice action on real Android state.
     * Safe to call from a broadcast receiver or worker: every OS/storage call is `runCatching`-guarded.
     */
    suspend fun checkAndNotify(
        context: Context,
        settings: AgentSettings,
        reason: String,
        allowNotify: Boolean = true,
    ): BatteryExemptionCheckResult = checkInternal(
        store = settings,
        reason = reason,
        allowNotify = allowNotify,
        readAndroidExempt = { ignoringOptimizations(context) },
        onNotify = { BatteryExemptionNotifier.post(context) },
        onCancelNotice = { BatteryExemptionNotifier.cancel(context) },
        log = { line -> Log.i(TAG, line) },
    )

    /**
     * Testable core executing the real [Mutex], nullable reads, write-before-emit ordering, and
     * recovery cancellation without Android framework mocks.
     */
    internal suspend fun checkInternal(
        store: BatteryExemptionStore,
        reason: String,
        allowNotify: Boolean = true,
        readAndroidExempt: () -> Boolean?,
        onNotify: () -> Unit,
        onCancelNotice: () -> Unit,
        log: (String) -> Unit = { line -> runCatching { Log.i(TAG, line) } },
    ): BatteryExemptionCheckResult = evaluation.withLock {
        evaluateAndRecord(
            store = store,
            reason = reason,
            allowNotify = allowNotify,
            readAndroidExempt = readAndroidExempt,
            onNotify = onNotify,
            onCancelNotice = onCancelNotice,
            log = log,
        )
    }

    private suspend fun evaluateAndRecord(
        store: BatteryExemptionStore,
        reason: String,
        allowNotify: Boolean,
        readAndroidExempt: () -> Boolean?,
        onNotify: () -> Unit,
        onCancelNotice: () -> Unit,
        log: (String) -> Unit,
    ): BatteryExemptionCheckResult {
        // `getOrNull`, not `getOrDefault(false)`: an unreadable status is not a lost exemption.
        val androidExemptNow = runCatching { readAndroidExempt() }.getOrNull()
        val observedBefore = runCatching { store.batteryExemptObserved() }.getOrNull()
        val logged = runCatching { store.batteryDropLogged() }.getOrNull()
        val noticeDelivered = runCatching { store.batteryDropNoticeDelivered() }.getOrNull()
        val isPaired = runCatching { store.isPaired() }.getOrNull()

        val verdict = BatteryExemptionWatch.evaluate(observedBefore, androidExemptNow, logged)
        val noticeAction = BatteryExemptionWatch.evaluateNotice(
            observedExemptBefore = observedBefore,
            androidExemptNow = androidExemptNow,
            noticeDelivered = noticeDelivered,
            isPaired = isPaired,
        )

        if (BatteryExemptionWatch.authorizesWrites(verdict)) {
            runCatching { store.setBatteryExemptObserved() }
            runCatching { store.clearBatteryDropLogged() }
        }
        if (BatteryExemptionWatch.marksDropLogged(verdict)) {
            runCatching { store.setBatteryDropLogged() }
        }

        if (BatteryExemptionWatch.authorizesNoticeClear(noticeAction)) {
            runCatching { store.clearBatteryDropNoticeDelivered() }
            runCatching { onCancelNotice() }
        } else if (allowNotify && BatteryExemptionWatch.marksNoticeDelivered(noticeAction)) {
            // Codex (#1636, 7567145207): persist the delivered claim and verify it succeeded BEFORE
            // emitting the notification, so a failed write or crash cannot produce a double notice.
            val persisted = runCatching { store.setBatteryDropNoticeDelivered() }.isSuccess
            if (persisted) {
                runCatching { onNotify() }
            }
        }

        log(BatteryExemptionWatch.logLine(verdict, reason))
        return BatteryExemptionCheckResult(verdict = verdict, noticeAction = noticeAction)
    }

    /** @return the OS answer, or `null` when the service is missing — an absent service is not a lost exemption. */
    private fun ignoringOptimizations(context: Context): Boolean? =
        context.getSystemService(PowerManager::class.java)
            ?.isIgnoringBatteryOptimizations(context.packageName)
}
