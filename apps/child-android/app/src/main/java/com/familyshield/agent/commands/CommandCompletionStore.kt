package com.familyshield.agent.commands

import android.content.Context

/** One durable, process-wide decision and commit before a Lock or Unlock is acknowledged. */
object CommandCompletionStore {
    const val REASON_SUPERSEDED = "superseded"
    const val REASON_STORE_UNAVAILABLE = "completion_store_unavailable"
    const val DETAIL_ALREADY_APPLIED = "already_applied"

    private const val PREFS = "osra_command_completion"
    private const val KEY_GENERATION = "generation"
    private const val KEY_LAST_ID = "last_id"
    private const val KEY_LAST_TYPE = "last_type"
    private const val KEY_LAST_GENERATION = "last_generation"

    @Synchronized
    fun execute(
        context: Context,
        type: String,
        commandId: String?,
        action: () -> CommandOutcome,
    ): CommandOutcome {
        val prefs = context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
        val generation = prefs.getLong(KEY_GENERATION, 0L)
        val lastId = prefs.getString(KEY_LAST_ID, null)
        val lastType = prefs.getString(KEY_LAST_TYPE, null)
        val lastGeneration = prefs.getLong(KEY_LAST_GENERATION, 0L)
        if (!commandId.isNullOrBlank() && commandId == lastId) {
            if (type == lastType && generation == lastGeneration) {
                return CommandOutcome.Applied(mapOf(DETAIL_ALREADY_APPLIED to "true")
            }
            return CommandOutcome.Refused(REASON_SUPERSEDED)
        }

        val outcome = action()
        if (outcome !is CommandOutcome.Applied) return outcome
        val nextGeneration = if (generation == Long.MAX_VALUE) Long.MAX_VALUE else generation + 1L
        val editor = prefs.edit().putLong(KEY_GENERATION, nextGeneration)
        if (!commandId.isNullOrBlank()) {
            editor.putString(KEY_LAST_ID, commandId)
                .putString(KEY_LAST_TYPE, type)
                .putLong(KEY_LAST_GENERATION, nextGeneration)
        }
        return if (editor.commit()) outcome else CommandOutcome.Refused(REASON_STORE_UNAVAILABLE)
    }

    fun clear(context: Context) {
        context.getSharedPreferences(PREFS, Context.MODE_PRIVATE).edit().clear().apply()
    }
}
