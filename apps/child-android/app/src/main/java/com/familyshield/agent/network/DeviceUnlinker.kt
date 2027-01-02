package com.familyshield.agent.network

import android.content.Context
import android.content.Intent
import android.util.Log
import com.familyshield.agent.data.AgentSettings
import com.familyshield.agent.data.RuleRepository
import com.familyshield.agent.enforcement.LockState
import com.familyshield.agent.security.DeviceAdminManager
import com.familyshield.agent.security.ParentPinStore
import com.familyshield.agent.services.LocationService
import com.familyshield.agent.vpn.FilterVpnService
import dagger.hilt.android.qualifiers.ApplicationContext
import kotlinx.coroutines.NonCancellable
import kotlinx.coroutines.delay
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext
import javax.inject.Inject
import javax.inject.Singleton

/** One step of an unlink, named so a row can assert the order rather than the wording of a comment. */
internal data class UnlinkStep(val name: String, val run: suspend () -> Unit)

/**
 * Issue #465 review: the unlink **sequence**, pulled out of the Android object so the JVM suite can run it.
 *
 * The sequence is the whole correctness argument, so leaving it untested was the defect: `UnlinkOrderTest`
 * called `RuleRepository.decide` and `UnlinkPolicy` and never touched the unlinker, so swapping two steps
 * back changed nothing in the suite.
 *
 * - **Every step is guarded on its own.** One failure must not skip the rest, or the phone is left worse
 *   than before — an unpaired phone still holding device admin.
 * - **The pending flag is written first and cleared last, and only on full success.** If any step threw, or
 *   the admin grant is still active afterwards, the flag stays set and the next start runs the whole
 *   sequence again; every step is idempotent, so re-running is safe. If the first write fails, no removal
 *   step runs: the still-paired polling path can retry without leaving an unmarked partial removal.
 * - **The sequence cannot be cancelled half-way (#472 review).** On a paired phone the unlink runs
 *   inside `LocationService`'s own scope, and the `location` step stops that service — whose
 *   `onDestroy` cancels the scope. Without [NonCancellable] the later steps (`clearPairing`,
 *   `forgetRules`, `clearPending`) throw `CancellationException`, `runCatching` swallows it, and the
 *   phone can end up with the admin removed and the notice shown but the pairing still stored.
 *   Whoever started an unlink, it finishes.
 * - **Android switches the admin off a moment after it was asked to**, so the answer is awaited for up to
 *   [adminWaitMs]. Asked only once, it was still "active" and the mark of a finished removal stayed.
 */
internal suspend fun runUnlinkSteps(
    steps: List<UnlinkStep>,
    markPending: suspend () -> Unit,
    clearPending: suspend () -> Unit,
    /** Runs only after every step succeeded and the admin is off; false or a throw leaves the mark for the next start. */
    deletePin: suspend () -> Boolean = { true },
    isAdminActive: () -> Boolean,
    adminWaitMs: Long = ADMIN_OFF_WAIT_MS,
    onFailure: (UnlinkStep, Throwable) -> Unit = { _, _ -> },
): Boolean = withContext(NonCancellable) {
    val pendingMarked = runCatching { markPending() }.isSuccess
    if (!pendingMarked) return@withContext false
    var allSucceeded = true
    for (step in steps) {
        runCatching { step.run() }.onFailure { failure ->
            allSucceeded = false
            onFailure(step, failure)
        }
    }
    val done = allSucceeded && awaitAdminOff(isAdminActive, adminWaitMs) &&
        runCatching { deletePin() }.getOrDefault(false)
    if (done) runCatching { clearPending() }
    done
}

internal const val ADMIN_OFF_WAIT_MS: Long = 10_000L
private const val ADMIN_OFF_POLL_MS: Long = 100L

private suspend fun awaitAdminOff(isAdminActive: () -> Boolean, waitMs: Long): Boolean {
    var waited = 0L
    while (isAdminActive()) {
        if (waited >= waitMs) return false
        delay(ADMIN_OFF_POLL_MS)
        waited += ADMIN_OFF_POLL_MS
    }
    return true
}

/**
 * Issue #465 review: the **production** step list, in one place, so a row can assert the order the phone
 * actually runs instead of the order a test wrote down for itself. Swapping two steps here turns U5 red;
 * the first version of these rows built its own list, which is why the swap survived.
 */
internal fun buildUnlinkSteps(
    stopVpn: suspend () -> Unit,
    clearLock: suspend () -> Unit,
    // Issue #472 review: the service that is already running is the one that polls, so it is the one
    // that saw the 401. Stopping it before the pairing is cleared means no poll can run in the window
    // between "no device id" and "service gone".
    stopLocation: suspend () -> Unit,
    clearPairing: suspend () -> Unit,
    forgetRules: suspend () -> Unit,
    removeAdmin: suspend () -> Unit,
    notify: suspend () -> Unit,
): List<UnlinkStep> = listOf(
    // The VPN first: it is the one thing still dropping packets while the rest runs.
    UnlinkStep("vpn", stopVpn),
    UnlinkStep("lock", clearLock),
    UnlinkStep("location", stopLocation),
    // Pairing before rules: a paired phone with no rules blocks every app (AND-03).
    UnlinkStep("pairing", clearPairing),
    UnlinkStep("rules", forgetRules),
    // The admin grant is the agent's own; it removes itself, because the PIN belonged to a parent
    // account that no longer exists.
    UnlinkStep("admin", removeAdmin),
    UnlinkStep("notice", notify),
)

/**
 * Issue #465: what a phone does when the server says its family is gone.
 *
 * A deleted family's phone used to stay locked and enforcing forever: the poll threw on the
 * `401 device_revoked`, `clearPairing()` was reachable only from the PIN-gated Re-pair button, and the
 * device-admin grant came off only through the PIN-gated removal. Nobody could unpair it — the parent
 * account that would have, no longer exists — and the child cannot uninstall a device admin. Play
 * reviewers expect deleting an account to release the device.
 *
 * The order is [runUnlinkSteps]'s, and the reason the pairing goes **before** the rules is
 * `RuleRepository.decide`: a phone that is still *paired* with **no** rules answers BLOCK for every
 * non-essential app (AND-03). Forgetting the rules first would leave that window, and a throw from
 * `clearPairing()` would have made it permanent — every app blocked, no parent to fix it.
 */
@Singleton
class DeviceUnlinker @Inject constructor(
    @ApplicationContext private val context: Context,
    private val settings: AgentSettings,
    private val rules: RuleRepository,
    private val admin: DeviceAdminManager,
    private val pin: ParentPinStore,
) {

    /** True once an unlink ran in this process and was not aborted before any removal step. */
    @Volatile
    var unlinked: Boolean = false
        private set

    /** Replaceable in tests, which have no app resources. */
    internal var showNotice: (Context) -> Unit = { UnlinkedNotice.show(it) }
    internal var afterClearLock: () -> Unit = {}

    private val running = Mutex()

    /**
     * Runs once per pairing, not once per process: a phone that was paired again since the last unlink has a device id
     * again, and its next removal has to run too. A second caller waits for the first and then finds nothing to do.
     */
    suspend fun unlink() = running.withLock {
        if (unlinked && settings.deviceId().isNullOrBlank()) return@withLock
        var pendingMarked = false
        unlinked = false
        val clearLock = {
            LockState.clear(context)
            com.familyshield.agent.enforcement.BedtimeLockOverrideStore.clear(context)
            com.familyshield.agent.commands.CommandDispatcher.cancelPausedInternetNotification(context)
            // S2 (osra-security#39): the period, not just the visible lock, or a re-paired phone
            // uploads the previous child's open period as the new child's first lock.
            com.familyshield.agent.enforcement.LockPeriodTracker.clear(context)
            afterClearLock()
        }
        val done = runUnlinkSteps(
            steps = buildUnlinkSteps(
                stopVpn = { FilterVpnService.stop(context) },
                clearLock = clearLock,
                stopLocation = { LocationService.stop(context) },
                clearPairing = {
                    settings.clearPairing()
                    com.familyshield.agent.commands.CommandCompletionStore.withCommandLock {
                        if (settings.deviceIdSync().isNullOrBlank()) clearLock()
                    }
                },
                forgetRules = { rules.forgetRules() },
                removeAdmin = { admin.removeAdmin() },
                notify = {
                    if (settings.removalNoticeDue()) {
                        showNotice(context)
                        settings.recordRemovalNotice()
                    }
                },
            ),
            markPending = {
                settings.setUnlinkPending(true)
                com.familyshield.agent.recovery.ServiceRevivalScheduler.cancelAll(context)
                pendingMarked = true
            },
            clearPending = { settings.finishUnlink() },
            // The next parent must not find a PIN that somebody else set. "Pair again" keeps it: it only clears the
            // pairing. A phone that was paired again in the meantime keeps its PIN too.
            deletePin = { !settings.deviceId().isNullOrBlank() || pin.clear() },
            isAdminActive = { admin.isAdminActive() },
            onFailure = { step, error -> Log.w("DeviceUnlinker", "unlink step ${step.name} failed: ${error.javaClass.simpleName}") },
        )
        if (!pendingMarked || (!done && !settings.deviceId().isNullOrBlank())) return@withLock
        unlinked = true
        // Issue #471: the unlink runs on a coroutine, so a status screen that is already on top kept
        // saying "device admin: on / web filter: connected" until the activity was recreated — the
        // opposite of what this sequence just did. The broadcast is package-scoped and carries no data:
        // the screen re-reads the state it already trusts instead of being told what it is.
        runCatching { context.sendBroadcast(Intent(ACTION_UNLINKED).setPackage(context.packageName)) }
        Unit
    }

    companion object {
        /** Sent after an unlink completes; `PairingActivity` re-renders from the pair state (#471). */
        const val ACTION_UNLINKED: String = "com.familyshield.agent.action.UNLINKED"
    }
}
