package com.familyshield.agent.commands

import android.content.Context

/**
 * One process-wide decision and best-effort commit before ack; memory failure never blocks a new command.
 * Completed IDs grow with the command history until unpairing clears them.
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

    @Synchronized
    fun execute(
        context: Context,
        type: String,
        commandId: String?,
        issuedAtMs: Long? = null,
        action: () -> CommandOutcome,
    ): CommandOutcome {
        val prefs = runCatching { context.getSharedPreferences(PREFS, Context.MODE_PRIVATE) }
            .getOrElse { return action() }
        val generation = runCatching { prefs.getLong(KEY_GENERATION, 0L) }.getOrElse { return action() }
        val lastId = runCatching { prefs.getString(KEY_LAST_ID, null) }.getOrElse { return action() }
        val lastType = runCatching { prefs.getString(KEY_LAST_TYPE, null) }.getOrElse { return action() }
        val lastGeneration = runCatching { prefs.getLong(KEY_LAST_GENERATION, 0L) }.getOrElse { return action() }
        val lastIssuedAtMs = runCatching { prefs.getLong(KEY_LAST_ISSUED_AT_MS, -1L) }.getOrElse { return action() }
        val newestIssuedAtMs = runCatching { prefs.getLong(KEY_NEWEST_ISSUED_AT_MS, 0L) }.getOrElse { return action() }
        val completedIds = runCatching {
            prefs.getStringSet(KEY_COMPLETED_IDS, emptySet())?.toMutableSet() ?: mutableSetOf()
        }.getOrElse { return action() }
        if (!commandId.isNullOrBlank() && commandId in completedIds) {
            if (commandId == lastId && type == lastType && generation == lastGeneration &&
                (issuedAtMs ?: -1L) == lastIssuedAtMs
            ) {
                return CommandOutcome.Applied(mapOf(DETAIL_ALREADY_APPLIED to "true"))
            }
            return CommandOutcome.Refused(REASON_SUPERSEDED)
        }
        if (newestIssuedAtMs > 0L && issuedAtMs != null && issuedAtMs < newestIssuedAtMs) {
            return CommandOutcome.Refused(REASON_SUPERSEDED)
        }

        val outcome = action()
        if (outcome !is CommandOutcome.Applied) return outcome
        val nextGeneration = if (generation == Long.MAX_VALUE) Long.MAX_VALUE else generation + 1L
        runCatching {
            val editor = prefs.edit().putLong(KEY_GENERATION, nextGeneration)
                .putLong(KEY_NEWEST_ISSUED_AT_MS, maxOf(newestIssuedAtMs, issuedAtMs ?: 0L))
            if (!commandId.isNullOrBlank()) {
                completedIds += commandId
                editor.putString(KEY_LAST_ID, commandId)
                    .putString(KEY_LAST_TYPE, type)
                    .putLong(KEY_LAST_GENERATION, nextGeneration)
                    .putLong(KEY_LAST_ISSUED_AT_MS, issuedAtMs ?: -1L)
                    .putStringSet(KEY_COMPLETED_IDS, completedIds)
            }
            editor.commit()
        }
        return outcome
    }

    fun clear(context: Context) {
        runCatching { context.getSharedPreferences(PREFS, Context.MODE_PRIVATE).edit().clear().apply() }
    }
}
