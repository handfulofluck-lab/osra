import Foundation
import FamilyShieldAgent

/// The few things the daemon keeps beside the shared identity and rule stores, in the same root-owned
/// preferences (`/var/root/Library/Preferences`, which a standard user cannot read). None is a secret.
public enum MacAgentState {
    enum Keys {
        static let childUser = "mac.childUser"
        static let rulesVersion = "mac.rulesVersion"
        static let appsFingerprint = "mac.appsFingerprint"
        static let appsReportedAt = "mac.appsReportedAt"
        static let appLimits = "mac.appLimits"
        static let hasDayLimit = "mac.hasDayLimit"
        static let coverEpisode = "mac.coverEpisode"
        static let coverMissing = "mac.coverMissing"
        static let coverRaised = "mac.coverRaised"
        static let coverAlerts = "mac.coverAlerts"
    }

    private static var defaults: UserDefaults? { UserDefaults(suiteName: AgentIdentityStore.suiteName) }

    /// The child's macOS account name, given at pairing; nil when the parent did not say. It stays on this Mac:
    /// it is never logged and never sent.
    public static func childUser() -> String? { defaults?.string(forKey: Keys.childUser) }

    public static func setChildUser(_ name: String?) {
        if let name { defaults?.set(name, forKey: Keys.childUser) } else { defaults?.removeObject(forKey: Keys.childUser) }
    }

    /// The version of the rules stored by the last sync; nil before the first one.
    public static func rulesVersion() -> Int? {
        guard let defaults, defaults.object(forKey: Keys.rulesVersion) != nil else { return nil }
        return defaults.integer(forKey: Keys.rulesVersion)
    }

    public static func setRulesVersion(_ version: Int?) {
        if let version { defaults?.set(version, forKey: Keys.rulesVersion) } else { defaults?.removeObject(forKey: Keys.rulesVersion) }
    }

    /// The daily minutes per app from the last rule sync.
    static func appLimits() -> [String: Int] { defaults?.dictionary(forKey: Keys.appLimits) as? [String: Int] ?? [:] }

    static func setAppLimits(_ rules: [RuleSet.AppRule]) {
        let limits = rules.filter { $0.action == "time_limit" }.map { ($0.packageId, $0.dailyLimitMinutes ?? 0) }
        defaults?.set(Dictionary(limits, uniquingKeysWith: min), forKey: Keys.appLimits)
    }

    /// Whether the last rule sync held a daily limit for the whole device, which the Mac doesn't keep yet.
    static func hasDayLimit() -> Bool { defaults?.bool(forKey: Keys.hasDayLimit) ?? false }

    static func setDayLimit(_ rules: RuleSet.ScreenTime?) {
        let limits = rules.map { [$0.dailyLimitMinutes, $0.weekendLimitMinutes] } ?? []
        // 0 and a whole day both mean "no limit".
        defaults?.set(limits.contains { $0 > 0 && $0 < 24 * 60 }, forKey: Keys.hasDayLimit)
    }

    /// The last list of apps the server took, and when.
    static func appsReport() -> (fingerprint: String, at: Date)? {
        guard let defaults, let fingerprint = defaults.string(forKey: Keys.appsFingerprint) else { return nil }
        return (fingerprint, Date(timeIntervalSince1970: defaults.double(forKey: Keys.appsReportedAt)))
    }

    static func setAppsReport(_ fingerprint: String?, at now: Date) {
        defaults?.set(fingerprint, forKey: Keys.appsFingerprint)
        defaults?.set(now.timeIntervalSince1970, forKey: Keys.appsReportedAt)
    }

    /// How long the screen was not covered in the Lock or bedtime that is on (`CoverWatch`).
    static func coverCount() -> CoverWatch.Count? {
        guard let defaults, let episode = defaults.string(forKey: Keys.coverEpisode) else { return nil }
        return CoverWatch.Count(episode: episode, missing: defaults.double(forKey: Keys.coverMissing),
                                isRaised: defaults.bool(forKey: Keys.coverRaised))
    }

    static func setCoverCount(_ count: CoverWatch.Count?) {
        defaults?.set(count?.episode, forKey: Keys.coverEpisode)
        defaults?.set(count?.missing ?? 0, forKey: Keys.coverMissing)
        defaults?.set(count?.isRaised ?? false, forKey: Keys.coverRaised)
    }

    /// The alerts about it that the server hasn't answered yet.
    static func coverAlerts() -> [CoverWatch.Alert] {
        guard let data = defaults?.data(forKey: Keys.coverAlerts) else { return [] }
        return (try? JSONDecoder().decode([CoverWatch.Alert].self, from: data)) ?? []
    }

    static func setCoverAlerts(_ alerts: [CoverWatch.Alert]) {
        defaults?.set(alerts.isEmpty ? nil : try? JSONEncoder().encode(alerts), forKey: Keys.coverAlerts)
    }

    public static func clear() {
        setCoverCount(nil)
        setCoverAlerts([])
        setAppsReport(nil, at: .distantPast)
        setChildUser(nil)
        setAppLimits([])
        setDayLimit(nil)
        setRulesVersion(nil)
    }
}
