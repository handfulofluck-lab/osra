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

/// A parent command's effect on one store. Injectable so the drainer's tests need no Screen Time: the live
/// implementation writes `ManagedSettingsStore`, the fake records calls.
public protocol DeviceShielding: Sendable {
    func shield(_ set: ShieldSet) async -> ShieldOutcome
    func unshield(_ set: ShieldSet) async -> ShieldOutcome
}

public struct LiveDeviceShield: DeviceShielding {
    public init() {}

    #if os(iOS)
    public func shield(_ set: ShieldSet) async -> ShieldOutcome {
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
        // Then the safety net: a shield that cannot lift by itself is never applied (Ahmed, #1275).
        guard Self.startFailsafe(for: set) else { return .failed("failsafe_not_scheduled") }
        let store = set.store
        store.shield.applicationCategories = .all(except: exceptions)
        store.shield.webDomainCategories = .all()
        if set == .internet {
            // The domain-category shield alone leaves uncategorised sites open in Safari. The web filter closes
            // that gap; it filters WebKit traffic, which is the honest meaning of "Pause internet" on iOS.
            // #1811: exempt synced helpline domains (capped within Apple's 50-domain WebContentSettings limit).
            let helplineDomains = Set(HelplinePolicy.pauseInternetExceptions(HelplineStore.domains()).map { WebDomain(domain: $0) })
            store.webContent.blockedByFilter = helplineDomains.isEmpty ? .all() : .all(except: helplineDomains)
        }
        // `ManagedSettingsStore` writes do not throw, so the only honest ack is a read-back. A store that did
        // not take the policy reports the failure rather than claiming a lock the child never saw. Both shield
        // halves must read back, and the internet pause must also prove its web filter took.
        let webApplied = set != .internet || store.webContent.blockedByFilter != nil
        let applied = store.shield.applicationCategories != nil
            && store.shield.webDomainCategories != nil
            && webApplied
        guard applied else { return .failed("shield_not_applied") }
        return phoneMissing ? .appliedWithNote("phone_exception_missing") : .applied
    }

    public func unshield(_ set: ShieldSet) async -> ShieldOutcome {
        let store = set.store
        store.clearAllSettings()
        // Clears every field of this store only; the child's own rules and the other store are untouched.
        let webCleared = set != .internet || store.webContent.blockedByFilter == nil
        let cleared = store.shield.applicationCategories == nil
            && store.shield.webDomainCategories == nil
            && webCleared
        // The safety interval stops only once the readback proves the store is clear (Codex, #1275): a failed
        // clear keeps the automatic lift as the way out.
        guard cleared else { return .failed("shield_still_applied") }
        DeviceActivityCenter().stopMonitoring([DeviceActivityName(set.rawValue)])
        return .cleared
    }

    /// Starts (or restarts) the one-off interval whose end lifts this store's shield. False when iOS refuses
    /// it, so the caller can refuse the shield rather than risk a lock with no way out.
    private static func startFailsafe(for set: ShieldSet, now: Date = Date()) -> Bool {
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
    public func shield(_ set: ShieldSet) async -> ShieldOutcome { .failed("shield_unavailable") }

    public func unshield(_ set: ShieldSet) async -> ShieldOutcome { .failed("shield_unavailable") }
    #endif
}
