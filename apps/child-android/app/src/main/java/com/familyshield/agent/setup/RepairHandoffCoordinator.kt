package com.familyshield.agent.setup

import android.content.Context
import com.familyshield.agent.data.AgentSettings
import com.familyshield.agent.security.UninstallAlertNotifier
import java.util.concurrent.atomic.AtomicBoolean
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.launch

/**
 * Persistence seam for the durable pending-repair flag so process-kill and write-failure recovery
 * are pure-JVM testable.
 */
interface RepairHandoffStorage {
    fun isPending(): Boolean
    fun setPending(pending: Boolean): Boolean
}

/**
 * #1647 follow-up (osra-security#139 point 3): application-owned, single-flight Re-pair handoff engine.
 *
 * Guarantees that once the parent confirms Re-pair:
 *  1. Double-taps cannot launch a second concurrent handoff (`AtomicBoolean` single-flight guard).
 *  2. A durable `pending` flag is synchronously committed BEFORE awaiting the pre-clear
 *     `unpaired_by_parent_pin` alert; if persisting the marker fails, handoff aborts without
 *     sending the alert or signalling completion.
 *  3. Execution runs on an application/process-scoped [CoroutineScope] (never an Activity's `lifecycleScope`),
 *     so Activity destruction, rotation, fold, or pressing Home cannot cancel `clearPairing()`.
 *  4. Even if the alert throws/times out, `clearPairing()` still runs.
 *  5. The durable marker is cleared and `onComplete` fires ONLY after `clearPairing()` returns
 *     without throwing; if `clearPairing()` throws, the marker stays set so [recoverPendingIfNeeded]
 *     retries cleanup on the next launch or resume.
 */
class RepairHandoffEngine(
    private val appScope: CoroutineScope,
    private val storage: RepairHandoffStorage,
    private val sendUnpairedAlert: suspend () -> Unit,
    private val clearPairing: suspend () -> Unit,
    private val inProgress: AtomicBoolean = AtomicBoolean(false),
) {
    fun isInProgress(): Boolean = inProgress.get()

    fun startRepairHandoff(
        onFailure: (() -> Unit)? = null,
        onComplete: (() -> Unit)? = null,
    ): Job? {
        if (!inProgress.compareAndSet(false, true)) return null
        val persisted = runCatching { storage.setPending(true) }.getOrDefault(false)
        if (!persisted) {
            inProgress.set(false)
            onFailure?.let { callback -> runCatching { callback() } }
            return null
        }
        return appScope.launch {
            var cleared = false
            try {
                runCatching { sendUnpairedAlert() }
                clearPairing()
                cleared = true
                runCatching { storage.setPending(false) }
            } catch (t: Throwable) {
                if (t is CancellationException) throw t
                // Retain the durable pending marker so the next launch / resume retries clearPairing().
            } finally {
                inProgress.set(false)
            }
            if (cleared) {
                onComplete?.let { callback -> runCatching { callback() } }
            } else {
                onFailure?.let { callback -> runCatching { callback() } }
            }
        }
    }

    suspend fun recoverPendingIfNeeded(): Boolean {
        if (inProgress.get() || !storage.isPending()) return false
        if (!inProgress.compareAndSet(false, true)) return false
        return try {
            clearPairing()
            runCatching { storage.setPending(false) }
            true
        } catch (t: Throwable) {
            if (t is CancellationException) throw t
            // Retain the pending marker so a subsequent resume/launch can finish cleanup.
            false
        } finally {
            inProgress.set(false)
        }
    }
}

object RepairHandoffCoordinator {
    private const val PREFS_NAME = "osra_repair_handoff"
    private const val KEY_PENDING_CLEAR = "pending_repair_clear"

    private val appScope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
    private val inProgress = AtomicBoolean(false)

    fun isInProgress(): Boolean = inProgress.get()

    private fun storageFor(context: Context): RepairHandoffStorage {
        val prefs = context.applicationContext.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
        return object : RepairHandoffStorage {
            override fun isPending(): Boolean = prefs.getBoolean(KEY_PENDING_CLEAR, false)
            override fun setPending(pending: Boolean): Boolean =
                prefs.edit().putBoolean(KEY_PENDING_CLEAR, pending).commit()
        }
    }

    private fun engineFor(
        context: Context,
        settings: AgentSettings,
    ): RepairHandoffEngine {
        val appContext = context.applicationContext
        return RepairHandoffEngine(
            appScope = appScope,
            storage = storageFor(appContext),
            sendUnpairedAlert = { UninstallAlertNotifier.postUnpairedByParentPinBeforeClear(appContext) },
            clearPairing = { settings.clearPairing() },
            inProgress = inProgress,
        )
    }

    fun startRepairHandoff(
        context: Context,
        settings: AgentSettings,
        onFailure: (() -> Unit)? = null,
        onComplete: (() -> Unit)? = null,
    ): Job? = engineFor(context, settings).startRepairHandoff(onFailure = onFailure, onComplete = onComplete)

    suspend fun recoverPendingIfNeeded(
        context: Context,
        settings: AgentSettings,
    ): Boolean = engineFor(context, settings).recoverPendingIfNeeded()
}
