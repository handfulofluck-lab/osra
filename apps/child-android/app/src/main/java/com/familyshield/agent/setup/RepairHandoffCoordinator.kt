package com.familyshield.agent.setup

import android.content.Context
import com.familyshield.agent.data.AgentSettings
import com.familyshield.agent.security.UninstallAlertNotifier
import java.util.concurrent.atomic.AtomicBoolean
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.launch

/**
 * Persistence seam for the durable pending-repair flag so process-kill recovery is pure-JVM testable.
 */
interface RepairHandoffStorage {
    fun isPending(): Boolean
    fun setPending(pending: Boolean)
}

/**
 * #1647 follow-up (osra-security#139 point 3): application-owned, single-flight Re-pair handoff engine.
 *
 * Guarantees that once the parent confirms Re-pair:
 *  1. Double-taps cannot launch a second concurrent handoff (`AtomicBoolean` single-flight guard).
 *  2. A durable `pending` flag is persisted BEFORE awaiting the pre-clear `unpaired_by_parent_pin` alert.
 *  3. Execution runs on an application/process-scoped [CoroutineScope] (never an Activity's `lifecycleScope`),
 *     so Activity destruction, rotation, fold, or pressing Home cannot cancel `clearPairing()`.
 *  4. Even if the alert throws/times out, `clearPairing()` and clearing the pending flag still run in `finally`.
 *  5. Even if the OS kills the process mid-POST, [recoverPendingIfNeeded] finishes `clearPairing()` on restart.
 */
class RepairHandoffEngine(
    private val appScope: CoroutineScope,
    private val storage: RepairHandoffStorage,
    private val sendUnpairedAlert: suspend () -> Unit,
    private val clearPairing: suspend () -> Unit,
) {
    private val inProgress = AtomicBoolean(false)

    fun isInProgress(): Boolean = inProgress.get()

    fun startRepairHandoff(onComplete: (() -> Unit)? = null): Job? {
        if (!inProgress.compareAndSet(false, true)) return null
        storage.setPending(true)
        return appScope.launch {
            try {
                runCatching { sendUnpairedAlert() }
            } finally {
                runCatching { clearPairing() }
                storage.setPending(false)
                inProgress.set(false)
                onComplete?.let { callback -> runCatching { callback() } }
            }
        }
    }

    suspend fun recoverPendingIfNeeded(): Boolean {
        if (inProgress.get() || !storage.isPending()) return false
        if (!inProgress.compareAndSet(false, true)) return false
        return try {
            clearPairing()
            storage.setPending(false)
            true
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
            override fun setPending(pending: Boolean) {
                prefs.edit().putBoolean(KEY_PENDING_CLEAR, pending).commit()
            }
        }
    }

    fun startRepairHandoff(
        context: Context,
        settings: AgentSettings,
        onComplete: (() -> Unit)? = null,
    ): Job? {
        if (!inProgress.compareAndSet(false, true)) return null
        val appContext = context.applicationContext
        val storage = storageFor(appContext)
        storage.setPending(true)
        return appScope.launch {
            try {
                runCatching { UninstallAlertNotifier.postUnpairedByParentPinBeforeClear(appContext) }
            } finally {
                runCatching { settings.clearPairing() }
                storage.setPending(false)
                inProgress.set(false)
                onComplete?.let { callback -> runCatching { callback() } }
            }
        }
    }

    suspend fun recoverPendingIfNeeded(
        context: Context,
        settings: AgentSettings,
    ): Boolean {
        val storage = storageFor(context.applicationContext)
        if (inProgress.get() || !storage.isPending()) return false
        if (!inProgress.compareAndSet(false, true)) return false
        return try {
            settings.clearPairing()
            storage.setPending(false)
            true
        } finally {
            inProgress.set(false)
        }
    }
}
