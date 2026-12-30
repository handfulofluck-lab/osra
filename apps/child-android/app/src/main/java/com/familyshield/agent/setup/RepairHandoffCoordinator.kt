package com.familyshield.agent.setup

import android.content.Context
import com.familyshield.agent.data.AgentSettings
import com.familyshield.agent.security.UninstallAlertNotifier
import java.io.File
import java.io.FileOutputStream
import java.nio.file.AtomicMoveNotSupportedException
import java.nio.file.Files
import java.nio.file.StandardCopyOption
import java.security.MessageDigest
import java.util.concurrent.atomic.AtomicBoolean
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.launch

/**
 * #1754: Observable lifecycle-independent state of the Re-pair handoff so a recreated Activity
 * (after fold/rotation) still receives completion or failure without holding stale Activity callbacks.
 */
enum class RepairHandoffState {
    IDLE,
    IN_PROGRESS,
    FAILED,
    COMPLETED,
}

/**
 * Durable marker seam for the pending-repair identity so atomic disk writes, failed clears,
 * process-kill recovery, and replacement-pairing isolation are pure-JVM testable.
 */
interface RepairHandoffStorage {
    /** Returns the durably persisted pairing identity awaiting cleanup, or `null` if none. */
    fun readPendingIdentity(): String?

    /**
     * Atomically and durably persists [pairingIdentity] to disk without exposing uncommitted
     * in-memory state to readers. Returns `true` only when the durable write succeeded.
     */
    fun writePendingIdentity(pairingIdentity: String): Boolean

    /**
     * Durably removes the pending marker from disk.
     * Returns `true` only when the marker is confirmed absent on disk.
     */
    fun clearPending(): Boolean
}

/**
 * Atomic file-backed marker store (`tmp` + `fsync` + atomic replace; verified `delete()`).
 * Unlike `SharedPreferences.commit()`, a failed write never mutates an in-memory map visible to
 * same-process readers, and `clearPending()` reports the real on-disk removal outcome.
 */
class AtomicFileRepairHandoffStorage(
    private val markerFile: File,
) : RepairHandoffStorage {

    override fun readPendingIdentity(): String? {
        if (!markerFile.isFile) return null
        return runCatching {
            markerFile.readText(Charsets.UTF_8).trim().takeIf { it.isNotEmpty() }
        }.getOrNull()
    }

    override fun writePendingIdentity(pairingIdentity: String): Boolean {
        val normalized = pairingIdentity.trim()
        if (normalized.isEmpty()) return false
        val parent = markerFile.parentFile ?: return false
        if (!parent.exists() && !parent.mkdirs()) return false
        val tmp = File(parent, "${markerFile.name}.tmp")
        return try {
            FileOutputStream(tmp).use { out ->
                out.write(normalized.toByteArray(Charsets.UTF_8))
                out.flush()
                out.fd.sync()
            }
            try {
                Files.move(
                    tmp.toPath(),
                    markerFile.toPath(),
                    StandardCopyOption.REPLACE_EXISTING,
                    StandardCopyOption.ATOMIC_MOVE,
                )
            } catch (_: AtomicMoveNotSupportedException) {
                Files.move(
                    tmp.toPath(),
                    markerFile.toPath(),
                    StandardCopyOption.REPLACE_EXISTING,
                )
            }
            markerFile.isFile && readPendingIdentity() == normalized
        } catch (_: Throwable) {
            runCatching { tmp.delete() }
            false
        }
    }

    override fun clearPending(): Boolean {
        if (!markerFile.exists()) return true
        return try {
            markerFile.delete() && !markerFile.exists()
        } catch (_: Throwable) {
            false
        }
    }
}

/**
 * #1647 follow-up (osra-security#139 point 3): application-owned, single-flight Re-pair handoff engine.
 *
 * Guarantees that once the parent confirms Re-pair:
 *  1. Double-taps cannot launch a second concurrent handoff (`AtomicBoolean` single-flight guard).
 *  2. The current pairing identity is read and durably persisted via [RepairHandoffStorage.writePendingIdentity]
 *     BEFORE awaiting the pre-clear `unpaired_by_parent_pin` alert; if persisting fails, handoff aborts
 *     with no alert, no cleanup, no completion callback, and no uncommitted pending state left behind.
 *  3. Execution runs on an application/process-scoped [CoroutineScope] (never an Activity's `lifecycleScope`),
 *     so Activity destruction, rotation, fold, or pressing Home cannot cancel `clearPairing()`.
 *  4. Even if the alert throws/times out, `clearPairing()` still runs.
 *  5. `onComplete` fires ONLY after BOTH `clearPairing()` and [RepairHandoffStorage.clearPending] succeed;
 *     if either fails, `onFailure` runs and recovery remains possible.
 *  6. [recoverPendingIfNeeded] checks that the active pairing identity matches the persisted marker before
 *     calling `clearPairing()`, so a stale marker can never wipe a replacement pairing.
 */
class RepairHandoffEngine(
    private val appScope: CoroutineScope,
    private val storage: RepairHandoffStorage,
    private val currentPairingIdentity: suspend () -> String?,
    private val sendUnpairedAlert: suspend () -> Unit,
    private val clearPairing: suspend () -> Unit,
    private val classifyPairingState: suspend () -> PairingLifecycleState = {
        if (currentPairingIdentity().isNullOrBlank()) PairingLifecycleState.UNPAIRED else PairingLifecycleState.PAIRED
    },
    private val inProgress: AtomicBoolean = AtomicBoolean(false),
    private val stateFlow: MutableStateFlow<RepairHandoffState> = MutableStateFlow(RepairHandoffState.IDLE),
) {
    val state: StateFlow<RepairHandoffState>
        get() = stateFlow.asStateFlow()

    internal fun stateFlowForTesting(): MutableStateFlow<RepairHandoffState> = stateFlow

    fun isInProgress(): Boolean = inProgress.get()

    fun acknowledgeCompleted(): Boolean =
        stateFlow.compareAndSet(RepairHandoffState.COMPLETED, RepairHandoffState.IDLE)

    fun clearFailed(): Boolean =
        stateFlow.compareAndSet(RepairHandoffState.FAILED, RepairHandoffState.IDLE)

    fun acknowledgeTerminalState() {
        acknowledgeCompleted()
        clearFailed()
    }

    fun startRepairHandoff(
        onFailure: (() -> Unit)? = null,
        onComplete: (() -> Unit)? = null,
    ): Job? {
        if (!inProgress.compareAndSet(false, true)) return null
        stateFlow.value = RepairHandoffState.IN_PROGRESS
        return appScope.launch {
            var completed = false
            try {
                val identity = currentPairingIdentity()?.trim().orEmpty()
                if (identity.isNotEmpty() && runCatching { storage.writePendingIdentity(identity) }.getOrDefault(false)) {
                    runCatching { sendUnpairedAlert() }
                    clearPairing()
                    completed = runCatching { storage.clearPending() }.getOrDefault(false)
                }
            } catch (t: Throwable) {
                if (t is CancellationException) throw t
                // Retain the durable pending marker so the next launch / resume retries clearPairing().
            } finally {
                inProgress.set(false)
            }
            if (completed) {
                stateFlow.value = RepairHandoffState.COMPLETED
                onComplete?.let { callback -> runCatching { callback() } }
            } else {
                stateFlow.value = RepairHandoffState.FAILED
                onFailure?.let { callback -> runCatching { callback() } }
            }
        }
    }

    suspend fun recoverPendingIfNeeded(): Boolean {
        if (inProgress.get()) return false
        if (runCatching { storage.readPendingIdentity() }.getOrNull() == null) return false
        if (!inProgress.compareAndSet(false, true)) return false
        return try {
            val pendingIdentity = runCatching { storage.readPendingIdentity() }.getOrNull() ?: return false
            // Classify pairing state first; never run clearPairing() or remove the pending marker
            // while the state is TEMPORARILY_UNAVAILABLE, UNCLASSIFIED, or TRANSITION_IN_PROGRESS.
            val lifecycleState = runCatching { classifyPairingState() }.getOrNull() ?: return false
            when (lifecycleState) {
                PairingLifecycleState.TEMPORARILY_UNAVAILABLE,
                PairingLifecycleState.UNCLASSIFIED,
                PairingLifecycleState.TRANSITION_IN_PROGRESS,
                -> return false

                PairingLifecycleState.UNPAIRED -> {
                    // Confirmed-absent pairing (interrupted mid-cleanup after identifiers were removed):
                    // resume idempotent clearPairing() to finish trailing enrolment cleanup.
                    clearPairing()
                    val cleared = runCatching { storage.clearPending() }.getOrDefault(false)
                    if (cleared) {
                        stateFlow.value = RepairHandoffState.COMPLETED
                    }
                    cleared
                }

                PairingLifecycleState.PAIRED,
                PairingLifecycleState.PAIRING_REQUIRED,
                -> {
                    val activeIdentity = currentPairingIdentity()?.trim().orEmpty()
                    if (activeIdentity.isEmpty()) {
                        // Cannot confirm active identity against pending marker: retain marker and do nothing.
                        return false
                    }
                    if (activeIdentity != pendingIdentity) {
                        // Confirmed replacement pairing: never wipe the new pairing; clean up the stale marker instead.
                        runCatching { storage.clearPending() }
                        return false
                    }
                    clearPairing()
                    val cleared = runCatching { storage.clearPending() }.getOrDefault(false)
                    if (cleared) {
                        stateFlow.value = RepairHandoffState.COMPLETED
                    }
                    cleared
                }
            }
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
    private const val MARKER_FILENAME = "osra_repair_handoff.pending"

    private val appScope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
    private val inProgress = AtomicBoolean(false)
    private val stateFlow = MutableStateFlow(RepairHandoffState.IDLE)

    val state: StateFlow<RepairHandoffState>
        get() = stateFlow.asStateFlow()

    fun isInProgress(): Boolean = inProgress.get()

    fun acknowledgeCompleted(): Boolean =
        stateFlow.compareAndSet(RepairHandoffState.COMPLETED, RepairHandoffState.IDLE)

    fun clearFailed(): Boolean =
        stateFlow.compareAndSet(RepairHandoffState.FAILED, RepairHandoffState.IDLE)

    fun acknowledgeTerminalState() {
        acknowledgeCompleted()
        clearFailed()
    }

    private fun storageFor(context: Context): RepairHandoffStorage =
        AtomicFileRepairHandoffStorage(File(context.applicationContext.filesDir, MARKER_FILENAME))

    private suspend fun pairingIdentityOf(settings: AgentSettings): String? {
        val deviceId = settings.deviceId()?.trim().orEmpty()
        if (deviceId.isNotEmpty()) return "device:$deviceId"
        val token = settings.deviceToken()?.trim().orEmpty()
        if (token.isEmpty()) return null
        val digest = MessageDigest.getInstance("SHA-256")
            .digest(token.toByteArray(Charsets.UTF_8))
            .joinToString("") { "%02x".format(it) }
        return "token:$digest"
    }

    private fun engineFor(
        context: Context,
        settings: AgentSettings,
    ): RepairHandoffEngine {
        val appContext = context.applicationContext
        return RepairHandoffEngine(
            appScope = appScope,
            storage = storageFor(appContext),
            currentPairingIdentity = { pairingIdentityOf(settings) },
            sendUnpairedAlert = { UninstallAlertNotifier.postUnpairedByParentPinBeforeClear(appContext) },
            clearPairing = { settings.clearPairing() },
            classifyPairingState = { settings.classifyPairingState().state },
            inProgress = inProgress,
            stateFlow = stateFlow,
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
