import Foundation
import os
#if canImport(UIKit)
import UIKit
#endif

#if os(iOS)
import DeviceActivity
import FamilyControls
import ManagedSettings

/// FamilyShield's Screen Time controller for the child device (spec §6.2): requests
/// authorization, applies app and web shields, and schedules bedtime enforcement.
public final class ScreenTimeController {

    private static let logger = Logger(subsystem: "com.osratech.child", category: "ScreenTime")

    /// Dedicated store name for parent rule enforcement, separating rules from routine shields (IOS-05).
    public static let rulesStoreName = ManagedSettingsStore.Name("parentRules")

    /// ADR-0037: the app groups' shields, in a store of their own so a rule sync never overwrites them. Shields
    /// from several stores add up, so a blocked group and a synced rule both hold.
    public static let groupsStoreName = ManagedSettingsStore.Name("appGroups")

    /// Creates a controller backed by the rules `ManagedSettingsStore`.
    public init() {}

    /// Requests Screen Time authorization for a child account via the FamilyControls authorization center.
    ///
    /// NOTE: the host app target needs the Family Controls capability
    /// (com.apple.developer.family-controls); without it the request fails at runtime.
    public func requestAuthorization() async throws {
        try await AuthorizationCenter.shared.requestAuthorization(for: .child)
    }

    /// Shields the apps whose bundle identifiers appear in `packageIds`.
    /// Persists packageIds in shared app group (IOS-05) and applies tokens/blocked apps.
    public func applyBlockedApps(packageIds: [String]) {
        guard ensureAuthorized(#function) else { return }
        // #1627: a rule that names an OSRA app would shield or hide the very app that sets the rule.
        // Filtered before it is persisted, so the phone never stores an intent to restrict itself and
        // a later restart cannot reapply one.
        let shieldableIds = SelfProtection.excludingOwn(packageIds)
        UserDefaults(suiteName: AgentIdentityStore.suiteName)?
            .set(shieldableIds, forKey: "apps.blockedBundleIdentifiers")

        let store = ManagedSettingsStore(named: Self.rulesStoreName)
        let tokens = TokenResolver.applicationTokens(forBundleIdentifiers: shieldableIds)
        store.shield.applications = tokens.isEmpty ? nil : tokens
        // #1090: hide only the apps no shield can cover. `blockedApplications` removes the icon from the Home Screen
        // and the App Library, so hiding a shielded app moves it instead of blocking it.
        let hidden = BlockedAppHiding.hiddenBundleIdentifiers(shieldableIds) {
            Application(bundleIdentifier: $0).token != nil
        }
        store.application.blockedApplications = Set(hidden.map { Application(bundleIdentifier: $0) })
    }

    /// ADR-0037: shields exactly the apps, categories and websites of the blocked groups, nothing else. These are
    /// picker tokens, so iOS shows the OSRA shield (and Request access) instead of hiding the app, which is what
    /// `blockedApplications` does for the bundle-id rules above.
    /// [serverBlocked]: the groups the parent blocked from the parent app (ADR-0037 PR B3); the last synced set by
    /// default, so the groups screen's own commits keep them.
    public func applyGroups(_ groups: AppGroupList<FamilyActivitySelection>,
                            serverBlocked: Set<String> = RuleStore.blockedGroupIds()) {
        guard ensureAuthorized(#function) else { return }
        // The groups screen can be opened while protection is off; its choice is saved and applies when it is on again.
        if let identity = AgentIdentityStore.load(), ProtectionEnd.isOff(identity) { return }
        let store = ManagedSettingsStore(named: Self.groupsStoreName)
        let selections = groups.blockedSelections(alsoBlocked: serverBlocked)
        // #1627: exclude our own apps here too. A blocked group can contain an OSRA app, and a
        // category shield covers every app in its category unless it is excepted, so both the token
        // set and the `except:` argument are filtered rather than trusted.
        let ownTokens = TokenResolver.applicationTokens(forBundleIdentifiers: SelfProtection.ownBundleIdentifiers)
        let apps = selections.reduce(into: Set<ApplicationToken>()) {
            $0.formUnion($1.applicationTokens)
        }.subtracting(ownTokens)
        let categories = selections.reduce(into: Set<ActivityCategoryToken>()) { $0.formUnion($1.categoryTokens) }
        let sites = selections.reduce(into: Set<WebDomainToken>()) { $0.formUnion($1.webDomainTokens) }
        store.shield.applications = apps.isEmpty ? nil : apps
        store.shield.applicationCategories = categories.isEmpty ? nil : .specific(categories, except: ownTokens)
        store.shield.webDomains = sites.isEmpty ? nil : sites
        // A web-domain category shield covers web domains, not installed apps, so the application
        // exception above does not belong here — passing it would not even typecheck, and none of
        // OSRA's apps is a web domain.
        store.shield.webDomainCategories = categories.isEmpty ? nil : .specific(categories, except: [])
    }

    /// Applies the web filter: `blockedDomains` feed the web-content filter policy while
    /// `blockedCategories` feed the web-domain and application category shields (IOS-03).
    public func applyWebFilter(blockedCategories: [String], blockedDomains: [String]) {
        guard ensureAuthorized(#function) else { return }
        let store = ManagedSettingsStore(named: Self.rulesStoreName)
        // #1811: helplines outside the lgbt category are never blocked, even if listed in blockedDomains.
        let filteredDomains = HelplinePolicy.excludingHelplines(blockedDomains, helplines: HelplineStore.domains())
        let domains = Set(filteredDomains.map { WebDomain(domain: $0) })
        store.webContent.blockedByFilter = domains.isEmpty
            ? WebContentSettings.FilterPolicy.none
            : WebContentSettings.FilterPolicy.specific(domains)
        let categories = TokenResolver.categoryTokens(forNames: blockedCategories)
        store.shield.webDomainCategories = categories.isEmpty
            ? nil
            : ShieldSettings.ActivityCategoryPolicy.specific(categories, except: [])
        store.shield.applicationCategories = categories.isEmpty
            ? nil
            : ShieldSettings.ActivityCategoryPolicy.specific(categories, except: [])
    }

    /// Registers a daily repeating bedtime schedule using RoutineWindow semantics (IOS-06).
    public func scheduleBedtime(window: RoutineWindow, routineID: String = "bedtime") throws {
        let (start, end) = window.toScheduleComponents()
        try scheduleBedtime(start: start, end: end, routineID: routineID)
    }

    /// Registers a daily repeating bedtime schedule under the activity name `bedtime.<routineID>`.
    public func scheduleBedtime(start: DateComponents, end: DateComponents, routineID: String = "bedtime") throws {
        guard ensureAuthorized(#function) else { return }
        guard let sHour = start.hour, let sMin = start.minute,
              let eHour = end.hour, let eMin = end.minute else {
            throw NSError(domain: "com.osratech.child", code: 400, userInfo: [
                NSLocalizedDescriptionKey: "Invalid start or end DateComponents: hour and minute required"
            ])
        }
        let sanitizedStart = DateComponents(hour: min(23, max(0, sHour)), minute: min(59, max(0, sMin)))
        let sanitizedEnd = DateComponents(hour: min(23, max(0, eHour)), minute: min(59, max(0, eMin)))

        let name = DeviceActivityName("bedtime.\(routineID)")
        // NOTE: DeviceActivitySchedule requires at least hour and minute in the
        // components, and a repeating interval must span at least 15 minutes.
        let schedule = DeviceActivitySchedule(
            intervalStart: sanitizedStart,
            intervalEnd: sanitizedEnd,
            repeats: true,
            warningTime: nil
        )
        try DeviceActivityCenter().startMonitoring(name, during: schedule, events: [:])
    }

    /// Enforces a synced rule set (5.5 PR C): blocked apps, the web filter, bedtime and the routines.
    /// Without Screen Time authorization each step logs and does nothing, as the methods above do. Any
    /// bedtime or routine activity the system refuses is recorded in `RuleStore.unscheduled()`.
    ///
    /// #475: throws when the rules were not put in force, so the caller does not report them as applied:
    /// `notAuthorized` without Screen Time authorization, `unscheduled` when the system refused a bedtime or
    /// routine activity.
    public func applyRules(_ rules: RuleSet, forDeviceID deviceID: String? = nil) throws {
        applyBlockedApps(packageIds: rules.blockedBundleIdentifiers)
        applyGroups(AppGroupStore<FamilyActivitySelection>().load(), serverBlocked: Set(rules.blockedGroupIds))
        applyWebFilter(blockedCategories: rules.webFilter.blockedCategories,
                       blockedDomains: rules.webFilter.blockedDomains)
        guard ensureAuthorized(#function) else { throw ApplyError.notAuthorized }
        var refused: [String] = []
        if let start = parseHHMM(rules.screenTime.bedtimeStart), let end = parseHHMM(rules.screenTime.bedtimeEnd) {
            do {
                try scheduleBedtime(start: DateComponents(hour: start.hour, minute: start.minute),
                                    end: DateComponents(hour: end.hour, minute: end.minute))
            } catch {
                // The old bedtime would keep running with the times the parent replaced (Claude on #380):
                // stop it, clearing its shield, so the phone never enforces a window nobody set.
                refused.append("bedtime: \(error.localizedDescription)")
                let center = DeviceActivityCenter()
                Self.stop(center.activities.filter { $0.rawValue.hasPrefix("bedtime.") }, center: center)
            }
        } else {
            // #1172: the server blanks the times of a Bedtime the parent switched off. Stop any bedtime this
            // phone scheduled earlier, so switching it off on the parent app really ends it here too.
            let center = DeviceActivityCenter()
            Self.stop(center.activities.filter { $0.rawValue.hasPrefix("bedtime.") }, center: center)
        }
        refused += scheduleRoutines(RuleStore.routineSchedules())
        if #available(iOS 17.4, *), let deviceID = deviceID ?? AlertReporter.pairedDeviceId() {
            do {
                try DailyScreenTimeMonitor.configure(rules, deviceID: deviceID)
            } catch {
                refused.append("daily screen time: \(error.localizedDescription)")
            }
        }
        Self.scheduleProtectionCheck()
        RuleStore.recordUnscheduled(refused)
        if !refused.isEmpty {
            Self.logger.error("\(refused.count) activities not monitored: \(refused.joined(separator: "; "), privacy: .public)")
            throw ApplyError.unscheduled(refused)
        }
    }

    /// Why `applyRules` did not put a rule set in force (#475).
    public enum ApplyError: Error, Equatable {
        case notAuthorized
        case unscheduled([String])
    }

    /// Registers one daily activity per routine (`RoutinePlan`); the monitor applies the shield only on the
    /// routine's weekdays (`ShieldPolicy`). Stale routine activities are stopped first, their shields cleared.
    /// Returns the routines the system refused.
    @discardableResult
    public func scheduleRoutines(_ routines: [RuleStore.RoutineSchedule]) -> [String] {
        guard ensureAuthorized(#function) else { return [] }
        let center = DeviceActivityCenter()
        Self.stop(center.activities.filter { $0.rawValue.hasPrefix("routine.") }, center: center)
        var refused: [String] = []
        for (routine, name) in zip(routines, RoutinePlan.activityNames(for: routines)) {
            guard let start = parseHHMM(routine.startTime), let end = parseHHMM(routine.endTime) else {
                refused.append("\(routine.name): bad time")
                continue
            }
            // Daily repeating; an end earlier than the start runs past midnight.
            let schedule = DeviceActivitySchedule(
                intervalStart: DateComponents(hour: start.hour, minute: start.minute),
                intervalEnd: DateComponents(hour: end.hour, minute: end.minute),
                repeats: true
            )
            do {
                try center.startMonitoring(DeviceActivityName(name), during: schedule)
            } catch {
                refused.append("\(routine.name): \(error.localizedDescription)")
            }
        }
        return refused
    }

    /// The rules hold without it, so a refusal is logged and does not count as rules that are not in force.
    private static func scheduleProtectionCheck() {
        let center = DeviceActivityCenter()
        let name = DeviceActivityName(ProtectionCheck.activity)
        guard !center.activities.contains(name) else { return }
        do {
            try center.startMonitoring(name, during: DeviceActivitySchedule(
                intervalStart: DateComponents(hour: ProtectionCheck.startHour, minute: 0),
                intervalEnd: DateComponents(hour: ProtectionCheck.endHour, minute: 0),
                repeats: true))
        } catch {
            logger.error("protection check not scheduled: \(error.localizedDescription, privacy: .public)")
        }
    }

    /// Removes every rule shield and schedule (consent withdrawn, or unpaired), including the shield of an
    /// interval that is running right now.
    public func clearRules() {
        let center = DeviceActivityCenter()
        Self.stop(center.activities, center: center)
        // A shield stays in its store when iOS has dropped the activity that owned it, so these go by name too.
        for name in ["bedtime.bedtime"] + (0..<20).map({ "routine.\($0)" }) {
            ManagedSettingsStore(named: ManagedSettingsStore.Name(name)).clearAllSettings()
        }
        ManagedSettingsStore(named: Self.rulesStoreName).clearAllSettings()
        // Consent withdrawn stops every enforcement, the groups' shields included (the groups stay saved).
        ManagedSettingsStore(named: Self.groupsStoreName).clearAllSettings()
        // osra-security#93: and the parent's Lock and Pause, which live in their own stores.
        ShieldSet.clearAllStores()
        RuleStore.recordUnscheduled([])
    }

    /// Clears each activity's named store, then stops monitoring it (`ActivityTeardown`).
    private static func stop(_ activities: [DeviceActivityName], center: DeviceActivityCenter) {
        guard !activities.isEmpty else { return }
        ActivityTeardown.stop(
            activities.map(\.rawValue),
            clearStore: { ManagedSettingsStore(named: ManagedSettingsStore.Name($0)).clearAllSettings() },
            stopMonitoring: { center.stopMonitoring($0.map { DeviceActivityName($0) }) }
        )
    }

    /// Logs a warning and returns false when Screen Time authorization is missing.
    private func ensureAuthorized(_ function: String) -> Bool {
        guard Self.isAuthorized else {
            Self.logger.warning("\(function): no Screen Time authorization; call requestAuthorization() first.")
            return false
        }
        return true
    }

    /// After a final end (`ProtectionEnd`): iOS keeps an app with this permission from being removed by the child.
    static func giveUpAuthorization() {
        guard isAuthorized else { return }
        AuthorizationCenter.shared.revokeAuthorization { result in
            if case .failure(let error) = result {
                Self.logger.error("Screen Time permission not given back: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    /// True when the app holds Screen Time authorization.
    private static var isAuthorized: Bool {
        AuthorizationCenter.shared.authorizationStatus == .approved
    }
}

/// The real [ScreenTimeAuthorizing]: FamilyControls' authorization center, for a child account (5.5, #372).
public final class FamilyControlsAuthorizer: ScreenTimeAuthorizing {
    public init() {}

    public var status: ScreenTimeStatus {
        switch AuthorizationCenter.shared.authorizationStatus {
        case .approved: return .approved
        case .denied: return .denied
        default: return .notDetermined
        }
    }

    public func request() async throws {
        try await ScreenTimeController().requestAuthorization()
    }
}

/// The picker's selection is what an app group holds; its counts are all the server may ever learn (ADR-0037).
extension FamilyActivitySelection: AppGroupSelection {
    public var counts: AppGroupCounts {
        AppGroupCounts(apps: applicationTokens.count, categories: categoryTokens.count, sites: webDomainTokens.count)
    }
}

/// Bridge from rule identifiers to Screen Time tokens. A bundle id yields a token only for an app the picker has
/// already returned, so for most rules it yields none and the app is hidden instead (`blockedApplications`).
///
/// ADR-0037: this no longer reads a saved picker selection. It used to return every picked token for any rule,
/// whatever bundle ids were asked for; picked apps now live in app groups and are shielded per group.
enum TokenResolver {
    static func applicationTokens(forBundleIdentifiers bundleIdentifiers: [String]) -> Set<ApplicationToken> {
        Set(bundleIdentifiers.compactMap { Application(bundleIdentifier: $0).token })
    }

    /// Category names in a rule cannot be turned into tokens without the picker, so they shield nothing here.
    static func categoryTokens(forNames names: [String]) -> Set<ActivityCategoryToken> {
        []
    }
}
#if canImport(UIKit)
extension CapabilityReport {
    @MainActor private static var screenTimeReporting = ScreenTimeReportingState()

    /// ADR-0034 A6 / ADR-0037: this phone's report: the build, Screen Time, location, background refresh, and the
    /// app groups as id + label + counts (never the picker's tokens). Nil keeps the server's last report.
    @MainActor
    public static func live(location: LocationGrant) -> CapabilityReport? {
        let app = UIApplication.shared
        guard let screenTime = screenTimeReporting.statusForReport(
            FamilyControlsAuthorizer().status,
            protectedDataAvailable: app.isProtectedDataAvailable,
            foregroundActive: app.applicationState == .active
        ) else { return nil }
        // Nil when the store cannot be read, so the report leaves `groups` out and never erases the parent's copy.
        let groups = AppGroupStore<FamilyActivitySelection>().loadIfReadable()?.groups.map {
            CapabilityReport.Group(id: $0.id, label: $0.label, counts: $0.counts)
        }
        return CapabilityReport(client: .current(), screenTime: screenTime, location: location,
                                backgroundRefreshOn: app.backgroundRefreshStatus == .available,
                                groups: groups)
    }
}
#endif
#endif
