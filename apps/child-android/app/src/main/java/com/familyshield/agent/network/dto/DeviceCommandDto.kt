package com.familyshield.agent.network.dto

/** Pending parent command drained from GET /v1/devices/<id>/commands (§14.2 FCM-free polling). */
data class DeviceCommandDto(
    /** Durable queue row id (Phase 2b); `locate_now` reports a refusal back against it. */
    val id: String = "",
    val type: String = "",
    val payload: Map<String, Any>? = null,
    /** Server-stamped ISO-8601 issue time (`DeviceCommand.createdAt`, osra-security#118). */
    val ts: String? = null,
    /** Server-stamped ISO-8601 end of life (`DeviceCommand.expiresAt`); `reset_pin` is refused without it (#1108). */
    val expiresAt: String? = null,
)
