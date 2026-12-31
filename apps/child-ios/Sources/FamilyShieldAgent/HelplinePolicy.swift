import Foundation

/// #1811: Alert-only helpline domain exclusions for iPhone Child (`apps/child-ios`).
///
/// iPhone performs **no new scanning** (no VPN, no URL inspection, no `helpline_visit` alerting).
/// This helper ensures helplines synced from `GET /v1/blocklists` are never blocked by the regular
/// web filter (`ScreenTimeController.applyWebFilter`). During Pause and Pause Internet
/// (`#617 7690918085`), `DeviceShield` blocks all websites (including helplines) via `.all()` while
/// keeping phone calls open via `ShieldPolicy.essentialApps`.
public enum HelplinePolicy {
    public static func normalizeDomain(_ raw: String) -> String {
        var value = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        while value.hasSuffix(".") { value.removeLast() }
        if value.hasPrefix("*.") { value.removeFirst(2) }
        return value == "*" ? "" : value
    }

    public static func domainMatches(_ host: String, helplineDomain: String) -> Bool {
        let h = normalizeDomain(host)
        let d = normalizeDomain(helplineDomain)
        guard !h.isEmpty, !d.isEmpty else { return false }
        return h == d || h.hasSuffix("." + d)
    }

    /// Removes any domain that matches a synced helpline (exact or subdomain) from `blockedDomains`.
    public static func excludingHelplines(_ blockedDomains: [String], helplines: [String]) -> [String] {
        let normalizedHelplines = helplines.map(normalizeDomain).filter { !$0.isEmpty }
        guard !normalizedHelplines.isEmpty else { return blockedDomains }
        return blockedDomains.filter { candidate in
            !normalizedHelplines.contains { domainMatches(candidate, helplineDomain: $0) }
        }
    }

    fileprivate static func uniqueDomains(_ domains: [String]) -> [String] {
        var seen = Set<String>()
        return domains.map(normalizeDomain).filter { !$0.isEmpty && seen.insert($0).inserted }
    }
}

/// Minimal `GET /v1/blocklists` decoder for iPhone's `helplines` array only (never used for blocking).
public struct BlocklistHelplinePack: Decodable, Equatable {
    public struct Entry: Decodable, Equatable {
        public let id: String
        public let domains: [String]
    }
    public let helplines: [Entry]?

    public var allDomains: [String] {
        (helplines ?? []).flatMap(\.domains)
    }
}

/// App-group store for synced helpline domains so extensions and `DeviceShield` read the same list.
public enum HelplineStore {
    private static let domainsKey = "rules.helplineDomains"

    public static func save(_ domains: [String]) {
        let cleaned = HelplinePolicy.uniqueDomains(domains)
        // An empty response cannot replace the last usable list. Pairing and consent cleanup call clear().
        guard !cleaned.isEmpty else { return }
        UserDefaults(suiteName: AgentIdentityStore.suiteName)?.set(cleaned, forKey: domainsKey)
    }

    public static func domains() -> [String] {
        UserDefaults(suiteName: AgentIdentityStore.suiteName)?.stringArray(forKey: domainsKey) ?? []
    }

    public static func clear() {
        UserDefaults(suiteName: AgentIdentityStore.suiteName)?.removeObject(forKey: domainsKey)
    }
}
