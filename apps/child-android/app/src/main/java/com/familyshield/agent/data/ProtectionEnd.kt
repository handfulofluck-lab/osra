package com.familyshield.agent.data

import com.familyshield.agent.network.dto.DeviceCommandDto
import com.familyshield.agent.network.dto.PausedAnswerDto
import com.squareup.moshi.Moshi
import com.squareup.moshi.kotlin.reflect.KotlinJsonAdapterFactory

/**
 * What a 428 to the signed-in read of the rules or commands means (ADR-0008, amendment 2026-12-24). Free of Android
 * types, so it is unit-testable.
 *
 * Every 428 pauses. Only one with the server's mark means that protection has ended, and the phone then lets go of
 * everything it holds. A push, a queued command or a 428 to an upload never does.
 */
object ProtectionEnd {

    /** [FINAL] also gives up the removal protection. [PAUSE] and [UNKNOWN] keep it. */
    enum class Kind { FINAL, PAUSE, UNKNOWN }

    /** [kind] is null for a plain pause. [releaseCommands] holds the parent's waiting safe commands. */
    data class Answer(val kind: Kind?, val releaseCommands: List<DeviceCommandDto>)

    /** The kinds that only loosen, equal to the server's `SAFE_DIRECTION_COMMANDS`. */
    val SAFE_COMMANDS: Set<String> = setOf("unlock", "resume", "resume_internet", "sos_clear", "stop_ring")

    /** These carry no restriction, and a phone needs them to learn that protection is back. */
    private val STATE_COMMANDS = setOf(ConsentPolicy.COMMAND_REVOKED, ConsentPolicy.COMMAND_GRANTED, "rules_updated", "show_reset_code")

    /** Whether a command may still run. After the end an old Lock, ring or pause must not. */
    fun mayRun(ended: Boolean, type: String): Boolean = !ended || type in SAFE_COMMANDS || type in STATE_COMMANDS

    /** Null for any status but 428. An unreadable body is a plain pause: it releases nothing. */
    fun parse(httpStatus: Int, body: String?): Answer? {
        if (httpStatus != ConsentPolicy.HTTP_PRECONDITION_REQUIRED) return null
        val dto = body?.takeIf { it.isNotBlank() }?.let { runCatching { adapter.fromJson(it) }.getOrNull() }
            ?: return Answer(null, emptyList())
        val kind = when {
            // A real `true`. The text "true" or the number 1 is not the server's mark.
            dto.protectionEnded != true -> null
            dto.endKind == "final" -> Kind.FINAL
            dto.endKind == "pause" -> Kind.PAUSE
            else -> Kind.UNKNOWN
        }
        return Answer(kind, dto.releaseCommands.orEmpty().filter { it.type in SAFE_COMMANDS })
    }

    private val adapter by lazy { Moshi.Builder().add(KotlinJsonAdapterFactory()).build().adapter(PausedAnswerDto::class.java) }
}
