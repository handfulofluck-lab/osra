package com.familyshield.agent.security

import com.familyshield.agent.setup.PairingDecision

/**
 * Whether an alert may be sent straight away. The rule is the one of the queued [TamperAlertWorker] job: the alert
 * carries the pairing it was raised in ([origin]), and that is compared when it is about to be sent.
 */
internal class DirectAlertGate(private val pairing: AlertPairing, private val origin: AlertPairing.Origin) {

    class Target(val childId: String, val deviceId: String?)

    /** Where to send it, or null: then nothing is sent or marked here, and the queued job decides. */
    suspend fun target(
        decision: suspend () -> PairingDecision,
        childId: suspend () -> String?,
        deviceId: suspend () -> String?,
    ): Target? {
        pairing.settle(deviceId)
        val state = decision()
        val child = childId()
        val device = deviceId()
        // After the ids are read: a pairing that changed before that has left its mark by now.
        if (AlertPairing.stepFor(setOfNotNull(origin.tag), origin.deviceId, pairing.now()) != AlertPairing.Step.GO_ON) return null
        if (TamperAlertWorker.evaluateAlertGate(state, device, child, origin.deviceId) != TamperAlertWorker.AlertGateAction.SEND) return null
        return child?.let { Target(it, device) }
    }
}
