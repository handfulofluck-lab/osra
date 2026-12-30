package com.familyshield.agent.security

/**
 * One removal of the device admin. When it was and which pairing the phone was in are read together, once, and never
 * looked up again: the alert goes out for this event or not at all. The clock can show the same time twice, so an event
 * is the same one only when all three values are.
 */
internal data class AdminRemovedEvent(val atMs: Long, val originDeviceId: String?, val originTag: String?) {
    val origin: AlertPairing.Origin get() = AlertPairing.Origin(originDeviceId, originTag)
}
