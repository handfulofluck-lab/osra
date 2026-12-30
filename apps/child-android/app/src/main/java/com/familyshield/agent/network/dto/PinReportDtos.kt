package com.familyshield.agent.network.dto

/**
 * `POST /v1/devices/:id/pin-unlock` (osra#2024, osra#2248). [waitedMs] is left out after a restart, [openMinutes] when the
 * phone stays open until a parent locks it again.
 */
data class PinUnlockDto(val id: String, val waitedMs: Long?, val openMinutes: Int?)

/** `POST /v1/devices/:id/pin-relock`: the time is over. [id] is that of the unlock, [locked] whether anything came back. */
data class PinRelockDto(val id: String, val waitedMs: Long?, val locked: Boolean)
