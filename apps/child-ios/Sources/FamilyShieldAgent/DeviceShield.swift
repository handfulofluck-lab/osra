import Foundation
#if os(iOS)
import DeviceActivity
import FamilyControls
import ManagedSettings
#endif

/// #1089: the two Screen Time stores a parent command can switch on an iPhone child.
///
/// `lock` and `pause` share the lock store, so a parent who pauses a device and later unlocks it cannot leave
/// a half-shielded phone behind. `pause_internet` gets its own store, so resuming the internet never lifts a
/// lock, and unlocking never resumes the internet — each command clears only what it set.
///
/// Both shield every app category and every web domain except OSRA Kids, Phone and the parent's always-on
/// apps. Exempting OSRA is the force-quit recovery: iOS does not wake a force-quit app for a push, so the child
/// must be able to reopen OSRA and let the parent's Unlock through. The 24-hour interval is the second safety
/// net for a phone the child never reopens. iOS cannot cut the network itself, so "pause internet" is honestly
/// "apps and websites", which is the copy the parent screen carries.
public enum ShieldSet: String, CaseIterable, Equatable, Sendable {
    case lock = "osraLock"
    case internet = "osraPauseInternet"

    /// The longest a parent command's shield lasts on an iPhone before it lifts by itself (Ahmed, #1275).
    ///
    /// iOS does not wake a force-quit app for a push, so a parent's Unlock may not arrive even though OSRA stays
    /// openable. The second safety net is a one-off `DeviceActivity` interval named after the store: when it
    /// ends, the monitor extension clears that store (`FamilyShieldDeviceActivityMonitor.intervalDidEnd` already
    /// clears the store named after the activity, and `ShieldPolicy` applies nothing when it starts). The
    /// extension runs whatever state the app is in. Each new Lock restarts the interval; Unlock and Resume stop it.
    /// 24 hours: Karim's decision, 27 Nov 20:52 UAE (replaces 8 h): ends on its own unless the parent unlocks sooner.
    public static let failsafeSeconds: TimeInterval = 24 * 60 * 60
}

#if os(iOS)
extension ShieldSet {
    var name: ManagedSettingsStore.Name { ManagedSettingsStore.Name(rawValue) }

    var store: ManagedSettingsStore { ManagedSettingsStore(named: name) }
}
#endif

extension ShieldSet {
    /// osra-security#93: a parent's Lock or Pause belongs to one pairing. Consent withdrawal, revocation and a
    /// new pairing clear both command stores, so a lock never outlives the relationship that set it. Ordinary
    /// Unlock and Resume still clear only their own store. The package tests replace this.
    public static var clearAllStores: () -> Void = {
        #if os(iOS)
        for set in ShieldSet.allCases { set.store.clearAllSettings() }
        #endif
    }

    /// #1627: the apps the parent keeps always open stay open in a Lock or Pause. Not in "Pause internet", because an
    /// open app would still be online.
    var keepsAlwaysOpenApps: Bool { self == .lock }

    /// OSRA Kids' own bundle. Managed Settings exempts the controlling app from its `.all` category policy.
    public static let osraBundleIdentifier = ShieldPolicy.osraApps[0]

    /// The apps a Lock or Pause must never shield. OSRA Kids stays openable after a force-quit so the app can
    /// receive Unlock and Resume; without this a child who force-quits while locked has no way back. Phone stays
    /// reachable for emergency calls, and the parent's always-on list is honoured as it is during bedtime.
    public static var alwaysAllowedBundleIdentifiers: [String] {
        var seen = Set<String>()
        return (ShieldPolicy.osraApps + ShieldPolicy.essentialApps + RuleStore.alwaysAllowedApps())
            .filter { seen.insert($0).inserted }
    }

    static var explicitExemptionBundleIdentifiers: [String] {
        alwaysAllowedBundleIdentifiers.filter { $0 != osraBundleIdentifier }
    }
}

/// What one write to a Screen Time store did. `failed` carries the server-side reason, never a bare `false`:
/// the parent panel shows it in Delivery status, and a silent failure is the bug #1089 exists to end.
public enum ShieldOutcome: Equatable, Sendable {
    case applied
    /// Applied, but a best-effort exemption did not resolve (for example `phone_exception_missing`). Still a
    /// lock the child sees, so it acks ok, with the note in `detail` so it never hides behind a plain ok.
    case appliedWithNote(String)
    case cleared
    /// Taken but not confirmed yet (the Mac's filter is another process, #990). Not acked: the server offers the
    /// command again, and the parent keeps reading "waiting", which is the truth. The iPhone never returns it.
    case pending
    case failed(String)

    /// True for both kinds of applied shield.
    public var isApplied: Bool {
        switch self {
        case .applied, .appliedWithNote: return true
        case .cleared, .pending, .failed: return false
        }
    }
}

/// #1811 (#617 7690918085, #1892#7696226355): keeps the WebKit web-filter policy decision separate from
/// `ShieldSet` store identity so `lock` and `pause` continue to share `ShieldSet.lock` (`"osraLock"`) and
/// `#1089`'s shared release behavior without widening standalone `lock` beyond `main`.
public enum ShieldWebContentPolicy: Equatable, Sendable {
    /// True when the command must also block all WebKit websites (`webContent.blockedByFilter = .all()`)
    /// with zero helpline exemptions: `pause` (on `"osraLock"`) and `pause_internet` (on `"osraPauseInternet"`).
    /// Standalone `lock` returns `false`, preserving `main`'s Lock behavior unchanged.
    public static func blocksAllWebContent(commandType: String, set: ShieldSet) -> Bool {
        switch set {
        case .internet:
            return true
        case .lock:
            return commandType == "pause"
        }
    }
}

/// Minimal surface over one named `ManagedSettingsStore` so apply/readback/clear semantics are shared
/// verbatim between `LiveDeviceShield` (iOS) and portable macOS tests without introducing a third store.
protocol ShieldStoreHandling: AnyObject {
    var hasApplicationCategories: Bool { get }
    var hasWebDomainCategories: Bool { get }
    var hasWebContentFilter: Bool { get }
    func applyCategoryShields()
    func applyBlockAllWebContent()
    func clearAllSettings()
}

/// A parent command's effect on one store. Injectable so the drainer's tests need no Screen Time: the live
/// implementation writes `ManagedSettingsStore`, the fake records calls.
public protocol DeviceShielding: Sendable {
    func shield(_ set: ShieldSet, blockAllWebContent: Bool) async -> ShieldOutcome
    func unshield(_ set: ShieldSet) async -> ShieldOutcome
}

public extension DeviceShielding {
    func shield(_ set: ShieldSet) async -> ShieldOutcome {
        await shield(set, blockAllWebContent: set == .internet)
    }
}

#if os(iOS)
private final class ManagedSettingsStoreAdapter: ShieldStoreHandling {
    private let store: ManagedSettingsStore
    private let exceptions: Set<ApplicationToken>

    init(store: ManagedSettingsStore, exceptions: Set<ApplicationToken> = []) {
        self.store = store
        self.exceptions = exceptions
    }

    var hasApplicationCategories: Bool { store.shield.applicationCategories != nil }
    var hasWebDomainCategories: Bool { store.shield.webDomainCategories != nil }
    var hasWebContentFilter: Bool { store.webContent.blockedByFilter != nil }

    func applyCategoryShields() {
        store.shield.applicationCategories = .all(except: exceptions)
        store.shield.webDomainCategories = .all()
    }

    func applyBlockAllWebContent() {
        // #1811 (#617 7690918085): block all WebKit websites with zero helpline exemptions during
        // `pause` (on `osraLock`) and `pause_internet` (on `osraPauseInternet`). Phone calls stay
        // open via `applicationCategories` exemptions; OSRA Kids recovery stays exempt per Apple's
        // controlling-app contract + 24h failsafe.
        store.webContent.blockedByFilter = .all()
    }

    func clearAllSettings() {
        store.clearAllSettings()
    }
}
#endif

public struct LiveDeviceShield: DeviceShielding {
    public init() {}

    /// Shared apply + readback logic for `LiveDeviceShield.shield(_:blockAllWebContent:)`.
    ///
    /// - Standalone `lock` (`blockAllWebContent == false`): writes `applicationCategories` and
    ///   `webDomainCategories` only — identical to `main`. Does not clear `webContent.blockedByFilter`,
    ///   so a `lock` arriving while `pause` is already active on `"osraLock"` never downgrades `pause`.
    /// - `pause` / `pause_internet` (`blockAllWebContent == true`): also sets
    ///   `webContent.blockedByFilter = .all()` with zero helpline exemptions and requires it in readback.
    static func applyShield(
        to store: ShieldStoreHandling,
        blockAllWebContent: Bool,
        phoneMissing: Bool
    ) -> ShieldOutcome {
        store.applyCategoryShields()
        if blockAllWebContent {
            store.applyBlockAllWebContent()
        }
        // `ManagedSettingsStore` writes do not throw, so the only honest ack is a read-back. A store that did
        // not take the policy reports the failure rather than claiming a lock the child never saw.
        let webApplied = !blockAllWebContent || store.hasWebContentFilter
        let applied = store.hasApplicationCategories
            && store.hasWebDomainCategories
            && webApplied
        guard applied else { return .failed("shield_not_applied") }
        return phoneMissing ? .appliedWithNote("phone_exception_missing") : .applied
    }

    /// Shared clear + readback logic for `LiveDeviceShield.unshield(_:)`.
    ///
    /// Clears every field of this store only; the child's own rules and the other store are untouched.
    /// Always checks `hasWebContentFilter == false` on both stores so a prior `pause` on `"osraLock"`
    /// or `pause_internet` on `"osraPauseInternet"` cannot silently stick after release, and a subsequent
    /// standalone `lock` starts with a clean `webContent` filter.
    static func clearShield(
        from store: ShieldStoreHandling,
        stopFailsafe: () -> Void
    ) -> ShieldOutcome {
        store.clearAllSettings()
        let cleared = !store.hasApplicationCategories
            && !store.hasWebDomainCategories
            && !store.hasWebContentFilter
        // The safety interval stops only once the readback proves the store is clear (Codex, #1275): a failed
        // clear keeps the automatic lift as the way out.
        guard cleared else { return .failed("shield_still_applied") }
        stopFailsafe()
        return .cleared
    }

    #if os(iOS)
    public func shield(_ set: ShieldSet, blockAllWebContent: Bool) async -> ShieldOutcome {
        guard AuthorizationCenter.shared.authorizationStatus == .approved else {
            return .failed("not_authorized")
        }
        // The safety net first: a shield that cannot lift by itself is never applied (Ahmed, #1275).
        guard Self.startFailsafe(for: set) else { return .failed("failsafe_not_scheduled") }
        return Self.write(set, blockAllWebContent: blockAllWebContent)
    }

    /// The shield alone. Of its own for a Lock whose end is already scheduled (#2248).
    static func write(_ set: ShieldSet, blockAllWebContent: Bool) -> ShieldOutcome {
        // A write without Screen Time authorization is dropped by iOS. Never report that as a lock.
        guard AuthorizationCenter.shared.authorizationStatus == .approved else {
            return .failed("not_authorized")
        }
        // Apple's applicationCategories contract exempts the controlling app from `.all`, so OSRA Kids
        // stays reachable to receive Unlock even when a lookup by its own bundle ID yields no token (#1089).
        // https://developer.apple.com/documentation/managedsettings/shieldsettings/applicationcategories-swift.property
        var exceptions: Set<ApplicationToken> = []
        var phoneMissing = false
        for bundle in ShieldSet.explicitExemptionBundleIdentifiers {
            if let token = Application(bundleIdentifier: bundle).token {
                exceptions.insert(token)
            } else if ShieldPolicy.essentialApps.contains(bundle) {
                // Phone stays best effort (Claude's decision on #1275): emergency calls from the lock screen are
                // outside Screen Time, but a missing exemption is reported, never a silent ok.
                phoneMissing = true
            }
        }
        if set.keepsAlwaysOpenApps { exceptions.formUnion(AlwaysOpenApps.tokens()) }
        let adapter = ManagedSettingsStoreAdapter(store: set.store, exceptions: exceptions)
        return applyShield(to: adapter, blockAllWebContent: blockAllWebContent, phoneMissing: phoneMissing)
    }

    public func unshield(_ set: ShieldSet) async -> ShieldOutcome {
        let adapter = ManagedSettingsStoreAdapter(store: set.store)
        return Self.clearShield(from: adapter) {
            DeviceActivityCenter().stopMonitoring([DeviceActivityName(set.rawValue)])
        }
    }

    /// Starts (or restarts) the one-off interval whose end lifts this store's shield. False when iOS refuses
    /// it, so the caller can refuse the shield rather than risk a lock with no way out.
    static func startFailsafe(for set: ShieldSet, now: Date = Date()) -> Bool {
        let calendar = Calendar.current
        let fields: Set<Calendar.Component> = [.year, .month, .day, .hour, .minute, .second]
        let schedule = DeviceActivitySchedule(
            intervalStart: calendar.dateComponents(fields, from: now),
            intervalEnd: calendar.dateComponents(fields, from: now.addingTimeInterval(ShieldSet.failsafeSeconds)),
            repeats: false
        )
        // No stopMonitoring first: starting the same name replaces its schedule, and a stop here could race an
        // interval end that clears the store this Lock is about to write.
        do {
            try DeviceActivityCenter().startMonitoring(DeviceActivityName(set.rawValue), during: schedule)
            return true
        } catch {
            return false
        }
    }

    #else
    // ManagedSettings exists only on iOS; the macOS build (package tests) never writes a real store.
    public func shield(_ set: ShieldSet, blockAllWebContent: Bool) async -> ShieldOutcome {
        .failed("shield_unavailable")
    }

    public func unshield(_ set: ShieldSet) async -> ShieldOutcome { .failed("shield_unavailable") }
    #endif
}
