import Foundation

/// U105, Codex's second finding: the "request sent" confirmation had no runtime path, because nothing ever
/// recorded that a request had been asked. This stores the **reset instant** the ask belongs to, so the next
/// shield configuration can show the confirmation — and so it stops applying when the day turns over.
///
/// Portable on purpose: the decision it feeds lives in `ShieldText.resolve`, which the macOS tests run.
public enum DailyLimitRequestStore {
    private static let key = "u105.dailyLimitRequestResetsAt"
    private static let childKey = "u105.dailyLimitRequestChildId"

    private static var defaults: UserDefaults? { UserDefaults(suiteName: AgentIdentityStore.suiteName) }

    /// Record an accepted ask against the day that resets at `resetsAt`, scoped to the pairing it was asked in.
    ///
    /// Codex's readback, case 4: a confirmation belongs to the child it was made for. A re-pair inside the same day
    /// would otherwise inherit the previous pairing's "request sent" line, and a late callback from the old pairing
    /// could write over the new one.
    public static func record(resetsAt: Date, childId: String? = nil) {
        defaults?.set(resetsAt.timeIntervalSince1970, forKey: key)
        if let childId, !childId.isEmpty {
            defaults?.set(childId, forKey: childKey)
        } else {
            defaults?.removeObject(forKey: childKey)
        }
    }

    /// The pairing the recorded ask belongs to, if any.
    public static func recordedChildId() -> String? {
        defaults?.string(forKey: childKey)
    }

    /// The reset instant a recorded ask belongs to, if any.
    public static func recordedResetsAt() -> Date? {
        guard let seconds = defaults?.object(forKey: key) as? Double else { return nil }
        return Date(timeIntervalSince1970: seconds)
    }

    /// The record, but only when it belongs to `resetsAt` — the same day. A second of slack covers a
    /// recomputed midnight across a DST boundary.
    public static func recordedResetsAt(matching resetsAt: Date, childId: String? = nil) -> Date? {
        guard let recorded = recordedResetsAt(),
              abs(recorded.timeIntervalSince(resetsAt)) < 1 else { return nil }
        // A confirmation recorded for another child (a re-pair) is not this child's confirmation.
        if let childId, !childId.isEmpty, recordedChildId() != childId { return nil }
        return recorded
    }

    /// Drop a record whose day has already turned over, so yesterday's confirmation never shows today.
    public static func clearIfStale(now: Date = Date()) {
        guard let recorded = recordedResetsAt(), recorded <= now else { return }
        defaults?.removeObject(forKey: key)
    }

    /// Forget the record entirely. Used by tests and by a device that is unpaired.
    public static func clear() {
        defaults?.removeObject(forKey: key)
        defaults?.removeObject(forKey: childKey)
    }
}
