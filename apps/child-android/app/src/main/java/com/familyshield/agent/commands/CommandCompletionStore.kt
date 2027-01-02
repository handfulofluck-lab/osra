package com.familyshield.agent.commands

import android.content.Context
import android.content.SharedPreferences

/**
 * One process-wide decision and best-effort commit before ack; memory failure never blocks a new command.
 * Completed IDs grow with the command history until unpairing clears them.
 * Cleanup advances a generation without waiting for a handler, invalidating that handler's later write.
 */
object CommandCompletionStore {
    const val REASON_SUPERSEDED = "superseded_by_newer_command"
    const val DETAIL_ALREADY_APPLIED = "already_applied"

    private const val PREFS = "osra_command_completion"
    private const val KEY_GENERATION = "generation"
    private const val KEY_LAST_ID = "last_id"
    private const val KEY_LAST_TYPE = "last_type"
    private const val KEY_LAST_GENERATION = "last_generation"
    private const val KEY_LAST_ISSUED_AT_MS = "last_issued_at_ms"
    private const val KEY_NEWEST_ISSUED_AT_MS = "newest_issued_at_ms"
    private const val KEY_COMPLETED_IDS = "completed_ids"

    private data class ReceiptState(
        val prefs: SharedPreferences,
        val generation: Long,
        val lastId: String?,
        val lastType: String?,
        val lastGeneration: Long,
        val lastIssuedAtMs: Long,
        val newestIssuedAtMs: Long,
        val completedIds: MutableSet<String>,
    )

    private sealed interface Decision {
        data class Run(val state: ReceiptState?, val clearGeneration: Long) : Decision
        data class Finish(val outcome: CommandOutcome) : Decision
    }

    private var actionInFlight = false
    private var clearGeneration = 0L

    fun execute(
        context: Context,
        type: String,
        commandId: String?,
        issuedAtMs: Long? = null,
        beforeAction: (() -> Boolean)? = null,
        afterAction: (() -> Boolean)? = null,
        action: () -> CommandOutcome,
    ): CommandOutcome {
        val decision: Decision
        synchronized(this) {
            while (actionInFlight) (this as java.lang.Object).wait()
            decision = decide(context, type, commandId, issuedAtMs)
            if (decision is Decision.Finish) return decision.outcome
            actionInFlight = true
        }
        decision as Decision.Run
        try {
            if (beforeAction?.invoke() == false) return CommandOutcome.Refused(REASON_SUPERSEDED)
            val outcome = action()
            val mayRecord = afterAction?.invoke() ?: true
            if (outcome is CommandOutcome.Applied && mayRecord) {
                synchronized(this) {
                    if (decision.clearGeneration == clearGeneration) {
                        write(decision.state, type, commandId, issuedAtMs)
                    }
                }
            }
            return outcome
        } finally {
            synchronized(this) {
                actionInFlight = false
                (this as java.lang.Object).notifyAll()
            }
        }
    }

    private fun decide(
        context: Context,
        type: String,
        commandId: String?,
        issuedAtMs: Long?,
    ): Decision {
        val prefs = runCatching { context.getSharedPreferences(PREFS, Context.MODE_PRIVATE) }
            .getOrElse { return Decision.Run(null, clearGeneration) }
        val generation = runCatching { prefs.getLong(KEY_GENERATION, 0L) }
            .getOrElse { return Decision.Run(null, clearGeneration) }
        val lastId = runCatching { prefs.getString(KEY_LAST_ID, null) }
            .getOrElse { return Decision.Run(null, clearGeneration) }
        val lastType = runCatching { prefs.getString(KEY_LAST_TYPE, null) }
            .getOrElse { return Decision.Run(null, clearGeneration) }
        val lastGeneration = runCatching { prefs.getLong(KEY_LAST_GENERATION, 0L) }
            .getOrElse { return Decision.Run(null, clearGeneration) }
        val lastIssuedAtMs = runCatching { prefs.getLong(KEY_LAST_ISSUED_AT_MS, -1L) }
            .getOrElse { return Decision.Run(null, clearGeneration) }
        val newestIssuedAtMs = runCatching { prefs.getLong(KEY_NEWEST_ISSUED_AT_MS, 0L) }
            .getOrElse { return Decision.Run(null, clearGeneration) }
        val completedIds = runCatching {
            prefs.getStringSet(KEY_COMPLETED_IDS, emptySet())?.toMutableSet() ?: mutableSetOf()
        }.getOrElse { return Decision.Run(null, clearGeneration) }
        if (!commandId.isNullOrBlank() && commandId in completedIds) {
            if (commandId == lastId && type == lastType && generation == lastGeneration &&
                (issuedAtMs ?: -1L) == lastIssuedAtMs
            ) {
                return Decision.Finish(CommandOutcome.Applied(mapOf(DETAIL_ALREADY_APPLIED to "true")))
            }
            return Decision.Finish(CommandOutcome.Refused(REASON_SUPERSEDED))
        }
        if (newestIssuedAtMs > 0L && issuedAtMs != null && issuedAtMs < newestIssuedAtMs) {
            return Decision.Finish(CommandOutcome.Refused(REASON_SUPERSEDED))
        }
        return Decision.Run(
            ReceiptState(prefs, generation, lastId, lastType, lastGeneration, lastIssuedAtMs, newestIssuedAtMs, completedIds),
            clearGeneration,
        )
    }

    private fun write(state: ReceiptState?, type: String, commandId: String?, issuedAtMs: Long?) {
        if (state == null) return
        runCatching {
            val nextGeneration = if (state.generation == Long.MAX_VALUE) Long.MAX_VALUE else state.generation + 1L
            val editor = state.prefs.edit().putLong(KEY_GENERATION, nextGeneration)
                .putLong(KEY_NEWEST_ISSUED_AT_MS, maxOf(state.newestIssuedAtMs, issuedAtMs ?: 0L))
            if (!commandId.isNullOrBlank()) {
                state.completedIds += commandId
                editor.putString(KEY_LAST_ID, commandId)
                    .putString(KEY_LAST_TYPE, type)
                    .putLong(KEY_LAST_GENERATION, nextGeneration)
                    .putLong(KEY_LAST_ISSUED_AT_MS, issuedAtMs ?: -1L)
                    .putStringSet(KEY_COMPLETED_IDS, state.completedIds)
            }
            editor.commit()
        }
    }

    fun clear(context: Context) {
        synchronized(this) {
            clearGeneration += 1L
            runCatching { context.getSharedPreferences(PREFS, Context.MODE_PRIVATE).edit().clear().apply() }
        }
    }

    fun <T> withCommandLock(action: () -> T): T = synchronized(this) {
        while (actionInFlight) (this as java.lang.Object).wait()
        action()
    }
}
