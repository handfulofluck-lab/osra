package com.familyshield.agent.commands

import com.familyshield.agent.security.ParentPinStore.SetPrehashedResult
import java.time.Instant

/**
 * #1108: `reset_pin`, a new parent PIN set from the parent app.
 *
 * The API checks the PIN and sends only its PBKDF2 hash, in the exact format this app stores. Every doubt keeps the
 * old PIN and is acked `failed` with a reason the parent app can explain: no durable command id, no readable issue
 * or expiry time, already expired, older than the reset last applied, a hash of any other shape, or a write that did
 * not land. A repeat of a reset that was already applied is acked `ok` without touching the PIN or the notice.
 *
 * The payload is never logged: it is as good as the PIN for an offline search.
 */
object ResetPinCommand {
    const val TYPE = "reset_pin"
    const val REASON_INVALID_COMMAND = "invalid_command"
    const val REASON_EXPIRED = "command_expired"
    const val REASON_OUTDATED = "command_outdated"
    const val REASON_INVALID_PIN_HASH = "invalid_pin_hash"
    const val REASON_PIN_WRITE_FAILED = "pin_write_failed"

    fun apply(
        data: Map<String, String>,
        commandId: String?,
        issuedAtIso: String?,
        expiresAtIso: String?,
        now: Instant,
        store: (pinHash: String?, commandId: String, issuedAtMs: Long) -> SetPrehashedResult,
        onStored: () -> Unit,
    ): CommandOutcome {
        val id = commandId?.takeIf { it.isNotBlank() } ?: return CommandOutcome.Refused(REASON_INVALID_COMMAND)
        val issuedAt = parse(issuedAtIso) ?: return CommandOutcome.Refused(REASON_INVALID_COMMAND)
        val expiresAt = parse(expiresAtIso) ?: return CommandOutcome.Refused(REASON_INVALID_COMMAND)
        if (!now.isBefore(expiresAt)) return CommandOutcome.Refused(REASON_EXPIRED)
        return when (store(data["pinHash"], id, issuedAt.toEpochMilli())) {
            SetPrehashedResult.STORED -> {
                // The PIN is already changed: a notice that cannot be shown must not turn that into a failure.
                runCatching(onStored)
                CommandOutcome.Applied()
            }
            SetPrehashedResult.ALREADY_APPLIED -> CommandOutcome.Applied()
            SetPrehashedResult.OUTDATED -> CommandOutcome.Refused(REASON_OUTDATED)
            SetPrehashedResult.INVALID_SHAPE -> CommandOutcome.Refused(REASON_INVALID_PIN_HASH)
            SetPrehashedResult.WRITE_FAILED -> CommandOutcome.Refused(REASON_PIN_WRITE_FAILED)
        }
    }

    private fun parse(iso: String?): Instant? = iso?.let { runCatching { Instant.parse(it) }.getOrNull() }
}
