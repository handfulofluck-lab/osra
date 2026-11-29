import Foundation

/// U105, Codex's second finding: the "request sent" confirmation had no runtime path, because nothing ever
/// recorded that a request had been asked. This stores the **reset instant** the ask belongs to, so the next
/// shield configuration can show the confirmation — and so it stops applying when the day turns over.
///
/// Portable on purpose: the decision it feeds lives in `ShieldText.resolve`, which the macOS tests run.
public enum DailyLimitRequestStore {
    private static let key = "u105.dailyLimitRequestResetsAt"
    private static let childKey = "u105.dailyLimitRequestChildId"
    private static let deviceKey = "u105.dailyLimitRequestDeviceId"
    private static let generationKey = "u105.dailyLimitRequestGeneration"
    private static let recordGenerationKey = "u105.dailyLimitRequestRecordGeneration"

    private static var defaults: UserDefaults? { UserDefaults(suiteName: AgentIdentityStore.suiteName) }

    /// Record an accepted ask against the day that resets at `resetsAt`, scoped to the pairing it was asked in.
    ///
    /// Codex's readback, case 4: a confirmation belongs to the child it was made for. A re-pair inside the same day
    /// would otherwise inherit the previous pairing's "request sent" line, and a late callback from the old pairing
    /// could write over the new one.
    public static func record(resetsAt: Date, childId: String? = nil, deviceId: String? = nil,
                              generation: Int? = nil) {
        defaults?.set(resetsAt.timeIntervalSince1970, forKey: key)
        store(childId, childKey)
        store(deviceId, deviceKey)
        // Codex's round-4 point 2: the record is bound to the generation it was written under. If a cleanup runs
        // between the callback's check and its write, the generation has moved and this record is already void —
        // so the check and the write do not have to be serialised.
        defaults?.set(generation ?? self.generation, forKey: recordGenerationKey)
    }

    private static func store(_ value: String?, _ key: String) {
        if let value, !value.isEmpty { defaults?.set(value, forKey: key) }
        else { defaults?.removeObject(forKey: key) }
    }

    /// The pairing the recorded ask belongs to, if any.
    public static func recordedChildId() -> String? {
        defaults?.string(forKey: childKey)
    }

    public static func recordedDeviceId() -> String? {
        defaults?.string(forKey: deviceKey)
    }

    /// Bumped whenever the pending state is invalidated (unpair, consent reset). A deferred answer that was sent
    /// under an older generation must not confirm anything — Codex's readback, round 3, case 2.
    public static var generation: Int {
        defaults?.integer(forKey: generationKey) ?? 0
    }

    /// The reset instant a recorded ask belongs to, if any.
    public static func recordedResetsAt() -> Date? {
        guard let seconds = defaults?.object(forKey: key) as? Double else { return nil }
        return Date(timeIntervalSince1970: seconds)
    }

    /// The record, but only when it belongs to `resetsAt` — the same day. A second of slack covers a
    /// recomputed midnight across a DST boundary.
    public static func recordedResetsAt(matching resetsAt: Date, childId: String? = nil,
                                        deviceId: String? = nil) -> Date? {
        guard let recorded = recordedResetsAt(),
              abs(recorded.timeIntervalSince(resetsAt)) < 1 else { return nil }
        // A record written under an older generation belongs to a state that has been invalidated.
        guard (defaults?.integer(forKey: recordGenerationKey) ?? 0) == generation else { return nil }
        // A confirmation recorded for another child **or another device of the same child** is not this one's:
        // Codex's readback, case 4 — re-pairing to a new phone keeps the child id, so the child alone is not enough.
        if let childId, !childId.isEmpty, recordedChildId() != childId { return nil }
        if let deviceId, !deviceId.isEmpty, recordedDeviceId() != deviceId { return nil }
        return recorded
    }

    /// Drop a record whose day has already turned over, so yesterday's confirmation never shows today.
    public static func clearIfStale(now: Date = Date()) {
        guard let recorded = recordedResetsAt(), recorded <= now else { return }
        defaults?.removeObject(forKey: key)
    }

    /// Forget the record entirely. Used by tests and by a device that is unpaired.
    public static func clear() {
        defaults?.set(generation + 1, forKey: generationKey)
        defaults?.removeObject(forKey: key)
        defaults?.removeObject(forKey: childKey)
        defaults?.removeObject(forKey: deviceKey)
    }
}
