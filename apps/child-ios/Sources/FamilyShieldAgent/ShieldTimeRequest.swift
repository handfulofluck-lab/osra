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
                            ask: (@escaping (Bool) -> Void) -> Void,
                            record: @escaping (Date, String?) -> Void = { DailyLimitRequestStore.record(resetsAt: $0, childId: $1) }) {
        ask { accepted in
            guard accepted else { return }
            // The pairing is captured now, not read later: a late callback from a pairing that has since been
            // replaced writes the old childId, and the reader ignores it (case 4).
            record(resetsAt, childId)
        }
    }
}
