package com.familyshield.agent.commands

import android.content.Context

/** One process-wide decision and best-effort commit before ack; memory failure never blocks a new command. */
object CommandCompletionStore {
    const val REASON_SUPERSEDED = "superseded_by_newer_command"
    const val DETAIL_ALREADY_APPLIED = "already_applied"

    private const val PREFS = "osra_command_completion"
    private const val KEY_LAST_ISSUED_AT_MS = "last_issued_at_ms"
    private const val KEY_COMPLETED_IDS = "completed_ids"
    private const val KEY_COMPLETED_TYPE_PREFIX = "completed_type:"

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
        val lastIssuedAtMs = runCatching { prefs.getLong(KEY_LAST_ISSUED_AT_MS, 0L) }.getOrElse { return action() }
        val completedIds = runCatching {
            prefs.getStringSet(KEY_COMPLETED_IDS, emptySet())?.toMutableSet() ?: mutableSetOf()
        }.getOrElse { return action() }
        if (!commandId.isNullOrBlank() && commandId in completedIds) {
            val completedType = runCatching {
                prefs.getString(KEY_COMPLETED_TYPE_PREFIX + commandId, null)
            }.getOrElse { return action() }
            if (type == completedType) {
                return CommandOutcome.Applied(mapOf(DETAIL_ALREADY_APPLIED to "true"))
            }
            return CommandOutcome.Refused(REASON_SUPERSEDED)
        }
        if (lastIssuedAtMs > 0L && issuedAtMs != null && issuedAtMs < lastIssuedAtMs) {
            return CommandOutcome.Refused(REASON_SUPERSEDED)
        }

        val outcome = action()
        if (outcome !is CommandOutcome.Applied) return outcome
        val editor = prefs.edit()
            .putLong(KEY_LAST_ISSUED_AT_MS, maxOf(lastIssuedAtMs, issuedAtMs ?: 0L))
        if (!commandId.isNullOrBlank()) {
            completedIds += commandId
            editor.putString(KEY_COMPLETED_TYPE_PREFIX + commandId, type)
                .putStringSet(KEY_COMPLETED_IDS, completedIds)
        }
        runCatching { editor.commit() }
        return outcome
    }

    fun clear(context: Context) {
        runCatching { context.getSharedPreferences(PREFS, Context.MODE_PRIVATE).edit().clear().apply() }
    }
}
