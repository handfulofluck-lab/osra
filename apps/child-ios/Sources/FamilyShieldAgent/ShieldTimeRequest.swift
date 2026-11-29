import Foundation

/// U105, Codex's second finding: the "request sent" confirmation is a claim about the server, so it is recorded from
/// the server's answer and from nothing else.
///
/// The first version recorded it next to the send, so a shield could thank the child for a request that was never
/// built (no endpoint, no child id) or was rejected (401 for a bad signature, 403 for a revoked device). This is the
/// whole rule in one place, portable, so the macOS suite can hold it: ask, and record the confirmation only if the
/// sender says the server accepted it.
public enum ShieldTimeRequest {
    /// Sends one ask for time and records the confirmation against `resetsAt` once it is accepted.
    ///
    /// `ask` is called with a completion the sender must invoke exactly once; `false` means nothing was recorded, so
    /// the shield keeps asking rather than claiming a request the parent never received.
    public static func send(resetsAt: Date,
                            childId: String? = nil,
                            deviceId: String? = nil,
                            currentPairing: (() -> (childId: String?, deviceId: String?))? = nil,
                            currentGeneration: (() -> Int)? = nil,
                            ask: (@escaping (Bool) -> Void) -> Void,
                            record: @escaping (Date, String?, String?, Int) -> Void = {
                                DailyLimitRequestStore.record(resetsAt: $0, childId: $1, deviceId: $2,
                                                              generation: $3)
                            }) {
        // The lifecycle that allowed the ask is captured now: a consent reset or unpair bumps the generation and
        // any answer that arrives afterwards belongs to a state that no longer exists.
        let generationAtSend = (currentGeneration ?? { DailyLimitRequestStore.generation })()
        ask { accepted in
            guard accepted else { return }
            let generationNow = (currentGeneration ?? { DailyLimitRequestStore.generation })()
            guard generationNow == generationAtSend else { return }
            // Codex's readback, case 4: a deferred answer must not write over a newer pairing. Two guards, because
            // re-pairing to a new phone keeps the child id: the pairing captured at send time is compared with the
            // one that is current *now*, and a mismatch means this answer is stale and is dropped, not recorded.
            let now = (currentPairing ?? { (AlertReporter.pairedChildId(), AlertReporter.pairedDeviceId()) })()
            if let childId, !childId.isEmpty, now.childId != childId { return }
            if let deviceId, !deviceId.isEmpty, now.deviceId != deviceId { return }
            record(resetsAt, childId, deviceId, generationAtSend)
        }
    }
}
