import Foundation

/// #1627: OSRA must never shield its own apps.
///
/// The child app's shield is configured from rules the parent sets. A rule that names
/// `com.osratech.parent` — or a category shield whose category happens to contain it — would put the
/// OSRA Parent app behind the OSRA shield on the same phone, and `blockedApplications` would hide it
/// outright. A parent who shares a handset, or a lab that tests this way, then cannot open the app
/// that is supposed to control the restriction.
///
/// So both paths through `ScreenTimeController` filter through this type: the bundle-identifier rules
/// drop our own identifiers before anything is persisted or applied, and the group path passes our
/// own tokens as the `except:` set of every category shield.
///
/// Pure and JVM-free on purpose: the bundle identifiers and the matching rule are the part that can
/// be wrong, so they are the part that is unit-tested.
public enum SelfProtection {
    /// Every OSRA bundle identifier an iPhone can carry. Extensions (`…child.Monitor`,
    /// `…child.ShieldConfiguration`, `…child.ShieldAction`) and test hosts (`…parent.RunnerTests`) are
    /// covered by the dotted-prefix rule below rather than listed one by one, so a new extension is
    /// protected the day it is added.
    public static let ownBundleIdentifiers: [String] = [
        "com.osratech.parent",
        "com.osratech.child",
    ]

    /// True for an OSRA app or any of its extensions. Matching is on the exact identifier or a dotted
    /// suffix, so `com.osratech.child` and `com.osratech.child.Monitor` match while a look-alike such
    /// as `com.osratech.childish` does not.
    public static func isOwn(_ bundleIdentifier: String) -> Bool {
        let candidate = bundleIdentifier
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        guard !candidate.isEmpty else { return false }
        return ownBundleIdentifiers.contains { candidate == $0 || candidate.hasPrefix($0 + ".") }
    }

    /// The identifiers that may be shielded: everything the parent asked for except our own apps.
    public static func excludingOwn(_ bundleIdentifiers: [String]) -> [String] {
        bundleIdentifiers.filter { !isOwn($0) }
    }
}
