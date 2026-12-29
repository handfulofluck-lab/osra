package com.familyshield.agent.network.dto

/** The body of a 428 to the rules or commands read. The two marks stay untyped, so a wrong type never counts as one. */
data class PausedAnswerDto(
    val protectionEnded: Any? = null,
    val endKind: Any? = null,
    val releaseCommands: List<DeviceCommandDto>? = null,
)
