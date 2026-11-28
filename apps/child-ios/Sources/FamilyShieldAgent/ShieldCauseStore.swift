import Foundation

/// U105, Codex's first finding: the shield's **text** and its **tap** must come from the same cause, and that cause
/// belongs to **one shield**, not to the device.
///
/// The action delegate is handed an opaque `ApplicationToken`, `WebDomainToken` or `ActivityCategoryToken` and never
/// learns the bundle identifier, so it cannot resolve the cause itself. The configuration side can. This records what
/// was resolved when a shield was drawn, keyed by the same opaque target the tap will carry.
///
/// The first version kept a single device-wide "last drawn" slot. The system asks for configurations for several
/// shielded apps, so the second one erased the first: a shield reading "Blocked by Bedtime" for app A could send a
/// time request because app B's daily-limit configuration was drawn after it. Keying by target removes the second
/// shield from the question entirely.
public enum ShieldCauseStore {
    private static let mapKey = "u105.shieldCauseByTarget"
    /// Enough for a family's blocked apps and sites; the map is pruned oldest-first past this, so a device that has
    /// blocked hundreds of apps over months cannot grow the app group without bound.
    static let capacity = 64

    private static var defaults: UserDefaults? { UserDefaults(suiteName: AgentIdentityStore.suiteName) }

    /// What a shield was drawn for.
    public struct Cause: Equatable {
        public let isDailyLimit: Bool
        public let resetsAt: Date?

        public init(isDailyLimit: Bool, resetsAt: Date?) {
            self.isDailyLimit = isDailyLimit
            self.resetsAt = resetsAt
        }
    }

    /// Records the situation the configuration side resolved, against every target that shield can be tapped on.
    ///
    /// An app shielded through a group's category is configured with both an application and a category, and iOS may
    /// raise the tap as either token, so the cause is filed under each key it can arrive as.
    public static func record(_ situation: ShieldText.Situation, for targets: [String]) {
        let keys = targets.filter { !$0.isEmpty }
        guard !keys.isEmpty else { return }
        let cause: Cause
        switch situation {
        case .dailyLimit(let resetsAt), .dailyLimitRequestSent(let resetsAt):
            cause = Cause(isDailyLimit: true, resetsAt: resetsAt)
        case .window:
            cause = Cause(isDailyLimit: false, resetsAt: nil)
        }
        var map = stored()
        let next = (map.keys.compactMap { map[$0]?["s"] }.max() ?? 0) + 1
        for key in keys {
            map[key] = ["s": next,
                        "d": cause.isDailyLimit ? 1 : 0,
                        "r": cause.resetsAt?.timeIntervalSince1970 ?? -1]
        }
        while map.count > capacity, let oldest = map.min(by: { ($0.value["s"] ?? 0) < ($1.value["s"] ?? 0) })?.key {
            map.removeValue(forKey: oldest)
        }
        defaults?.set(map, forKey: mapKey)
    }

    /// The cause recorded for one shield target, nil when that shield has not been drawn since this was installed.
    public static func cause(for target: String) -> Cause? {
        guard let row = stored()[target] else { return nil }
        let resets = row["r"] ?? -1
        return Cause(isDailyLimit: (row["d"] ?? 0) == 1,
                     resetsAt: resets < 0 ? nil : Date(timeIntervalSince1970: resets))
    }

    /// The reset instant when the shield on `target` is the daily limit — the tap then asks for time.
    ///
    /// nil means "not the daily limit", so the tap sends an ordinary access request. A missing entry reads as nil on
    /// purpose: a tap that cannot be tied to a drawn configuration must not invent a time request.
    public static func timeRequestResetsAt(for target: String) -> Date? {
        guard let cause = cause(for: target), cause.isDailyLimit else { return nil }
        return cause.resetsAt
    }

    /// Forget every recorded cause. Used by tests and when the device is unpaired.
    public static func clear() {
        defaults?.removeObject(forKey: mapKey)
    }

    private static func stored() -> [String: [String: Double]] {
        defaults?.dictionary(forKey: mapKey) as? [String: [String: Double]] ?? [:]
    }
}

/// The key a shield's opaque target is stored under. Both sides build it from the same token with the same encoder,
/// so the configuration that drew the shield and the tap on that shield meet at one string.
public enum ShieldTargetKey {
    public static func make<T: Encodable>(_ kind: String, _ token: T) -> String {
        let encoded = (try? JSONEncoder().encode(token))?.base64EncodedString() ?? "unknown"
        return "\(kind):\(encoded)"
    }
}
