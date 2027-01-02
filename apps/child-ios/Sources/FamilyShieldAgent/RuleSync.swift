import Foundation
import OSLog

/// The child's rules as `GET /v1/rules/:childId` returns them (`services/api/src/lib/ruleSync.ts`
/// `toApiRuleSet`), reduced to what the iOS agent enforces (5.5 PR C, #372). Unknown fields are ignored,
/// so a server that adds one does not break the phone.
public struct RuleSet: Decodable, Equatable {
    public struct ScreenTime: Decodable, Equatable {
        public var dailyLimitMinutes: Int
        public var weekendLimitMinutes: Int
        public var bedtimeStart: String
        public var bedtimeEnd: String
        public var schoolHours: SchoolHours
        /// ISO 1=Mon..7=Sun. Sent separately when the school-hours blocking window is disabled.
        public var schoolDays: [Int]?
        /// #1627: the parent said yes to school hours on the iPhone. Absent means no: an update of this app alone
        /// must not start to block.
        public var schoolHoursOnIphone: Bool?
    }

    public struct SchoolHours: Decodable, Equatable {
        public var start: String
        public var end: String
        /// 1=Mon..7=Sun, the contract across the API, the parent app and every agent.
        public var days: [Int]
    }

    public struct WebFilter: Decodable, Equatable {
        public var blockedCategories: [String]
        public var allowedDomains: [String]
        public var blockedDomains: [String]
        public var safeSearchEnforced: Bool
    }

    public struct AppRule: Decodable, Equatable {
        public var packageId: String
        public var appName: String
        /// "allow", "block" or "time_limit".
        public var action: String
        public var dailyLimitMinutes: Int?
    }

    /// ADR-0037 PR B3: a rule on one of this phone's app groups, by the id the phone reported.
    public struct AppGroupRule: Decodable, Equatable {
        public var groupId: String
        /// "block" (limits are PR C).
        public var action: String
    }

    public struct Routine: Decodable, Equatable {
        public var id: String?
        public var name: String
        public var startTime: String
        public var endTime: String
        /// 1=Mon..7=Sun.
        public var days: [Int]
        public var blockedApps: [String]
        public var allowedApps: [String]
        /// #1627: true blocks all apps and websites on an iPhone, false nothing. Absent on a routine the parent has
        /// not answered this for; it keeps doing what it did before.
        public var blocksIphone: Bool?
    }

    public var screenTime: ScreenTime
    public var webFilter: WebFilter
    public var appRules: [AppRule]
    public var routines: [Routine]
    public var alwaysAllowedApps: [String]
    /// ADR-0037 PR B3: absent from a server before B3a, read as none.
    public var appGroupRules: [AppGroupRule]?
    /// #475: the version the server bumps on every rule write. Absent from an older server, read as 1.
    public var rulesVersion: Int?

    /// #475: the version this rule set carries, 1 when the server sent none (its starting value).
    public var effectiveRulesVersion: Int { rulesVersion ?? 1 }

    /// Bundle identifiers the parent blocked outright (`action == "block"`).
    public var blockedBundleIdentifiers: [String] {
        appRules.filter { $0.action == "block" }.map(\.packageId)
    }

    /// ADR-0037 PR B3: the app groups the parent blocked from the parent app, lowercased (the phone makes the ids
    /// with `UUID().uuidString`, upper case; the server may hand them back in either case).
    public var blockedGroupIds: [String] {
        Array(Set((appGroupRules ?? []).filter { $0.action == "block" }.map { $0.groupId.lowercased() })).sorted()
    }

    /// Bundle identifiers the parent explicitly allowed (`action == "allow"`).
    public var allowedBundleIdentifiers: [String] {
        appRules.filter { $0.action == "allow" }.map(\.packageId)
    }
}

/// Day-of-week conversion between the rules contract and Foundation.
public enum Weekday {
    /// Rules use 1=Mon..7=Sun; `DateComponents.weekday` uses 1=Sun..7=Sat. Returns nil outside 1...7, so a
    /// bad value is dropped rather than scheduled on the wrong day.
    public static func swiftWeekday(ruleDay: Int) -> Int? {
        guard (1...7).contains(ruleDay) else { return nil }
        return ruleDay % 7 + 1
    }

    static func ruleDay(swiftWeekday: Int) -> Int {
        (swiftWeekday + 5) % 7 + 1
    }
}

/// Parses "HH:MM" into hour and minute; nil when malformed.
public func parseHHMM(_ value: String) -> (hour: Int, minute: Int)? {
    let parts = value.split(separator: ":")
    guard parts.count == 2, let h = Int(parts[0]), let m = Int(parts[1]),
          (0...23).contains(h), (0...59).contains(m) else { return nil }
    return (h, m)
}

/// Fetches the paired child's rules with the device token.
public struct RuleSyncClient {
    private let session: URLSession

    public init(session: URLSession = .shared) {
        self.session = session
    }

    /// Errors a sync can end in; the caller keeps the last rules it stored.
    public enum SyncError: Error, Equatable {
        case httpError(status: Int)
        case unusableResponse
        /// #690: `401 device_revoked` for the second time (`DeviceRevocation`), the parent removed this phone.
        case deviceRevoked
    }

    public func fetch(for identity: AgentIdentity) async throws -> RuleSet {
        var request = URLRequest(url: identity.apiBaseURL
            .appendingPathComponent("v1/rules")
            .appendingPathComponent(identity.childId))
        request.setValue("Bearer \(identity.deviceToken)", forHTTPHeaderField: "Authorization")
        request.timeoutInterval = 30
        let (data, response) = try await session.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if DeviceRevocation.confirms(status: status, body: data, from: .rules, deviceId: identity.deviceId) {
            throw SyncError.deviceRevoked
        }
        // 428 means consent was withdrawn: the device must stop enforcing, which the caller does by clearing.
        guard status == 200 else { throw SyncError.httpError(status: status) }
        guard let rules = try? JSONDecoder().decode(RuleSet.self, from: data) else { throw SyncError.unusableResponse }
        return rules
    }

    /// #1811: Fetches alert-only helpline domains from `GET /v1/blocklists` so iOS never blocks them.
    public func fetchHelplineDomains(for identity: AgentIdentity) async throws -> [String] {
        var request = URLRequest(url: identity.apiBaseURL.appendingPathComponent("v1/blocklists"))
        request.setValue("Bearer \(identity.deviceToken)", forHTTPHeaderField: "Authorization")
        request.timeoutInterval = 30
        let (data, response) = try await session.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        DeviceRevocation.handle(status: status, body: data)
        guard status == 200 else { throw SyncError.httpError(status: status) }
        guard let pack = try? JSONDecoder().decode(BlocklistHelplinePack.self, from: data) else {
            throw SyncError.unusableResponse
        }
        return pack.allDomains
    }
}

/// Writes the synced rules into the app group, where the monitor and shield extensions read them.
public enum RuleStore {
    enum Keys {
        static let blockedApps = "apps.blockedBundleIdentifiers"
        static let allowedApps = "rules.allowedApps"
        static let alwaysAllowedApps = "rules.alwaysAllowedApps"
        static let bedtimeStart = "rules.bedtimeStart"
        static let bedtimeEnd = "rules.bedtimeEnd"
        static let bedtimeSkippedFrom = "rules.bedtimeSkippedFrom"
        static let bedtimeSkippedUntil = "rules.bedtimeSkippedUntil"
        static let blockedDomains = "rules.blockedDomains"
        static let blockedCategories = "rules.blockedCategories"
        static let routineSchedules = "rules.routineSchedules"
        static let unscheduled = "rules.unscheduledActivities"
        static let syncedAt = "rules.syncedAt"
        static let appliedRulesVersion = "rules.appliedVersion"
        static let blockedGroupIds = "rules.blockedGroupIds"
    }

    /// One routine, with its days already in Foundation's weekday numbering.
    public struct RoutineSchedule: Codable, Equatable {
        public var name: String
        public var startTime: String
        public var endTime: String
        public var swiftWeekdays: [Int]
        public var blockedApps: [String]
        public var allowedApps: [String]
        /// #1627: the parent's answer for the iPhone, see `RuleSet.Routine.blocksIphone`.
        public var blocksIphone: Bool?
        /// #1627: school hours run as one more routine that blocks everything. Only the block screen tells them apart.
        public var isSchoolHours: Bool?

        /// The weekday (Foundation numbering) this window started on when it is running at `now`, else nil. At 01:00
        /// a 22:00–02:00 routine started the day before.
        func startedOn(now: Date, timeZone: TimeZone = .current) -> Int? {
            guard let start = parseHHMM(startTime), let end = parseHHMM(endTime) else { return nil }
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = timeZone
            let parts = calendar.dateComponents([.hour, .minute, .weekday], from: now)
            guard let hour = parts.hour, let minute = parts.minute, let today = parts.weekday else { return nil }
            return ShieldText.startDay(now: hour * 60 + minute, start: start.hour * 60 + start.minute,
                                       end: end.hour * 60 + end.minute, today: today,
                                       yesterday: today == 1 ? 7 : today - 1)
        }
    }

    @discardableResult
    public static func save(_ rules: RuleSet, now: Date = Date()) -> Bool {
        guard let defaults = UserDefaults(suiteName: AgentIdentityStore.suiteName) else { return false }
        defaults.set(rules.blockedBundleIdentifiers, forKey: Keys.blockedApps)
        defaults.set(rules.allowedBundleIdentifiers, forKey: Keys.allowedApps)
        defaults.set(rules.alwaysAllowedApps, forKey: Keys.alwaysAllowedApps)
        defaults.set(rules.screenTime.bedtimeStart, forKey: Keys.bedtimeStart)
        defaults.set(rules.screenTime.bedtimeEnd, forKey: Keys.bedtimeEnd)
        defaults.set(rules.webFilter.blockedDomains, forKey: Keys.blockedDomains)
        defaults.set(rules.webFilter.blockedCategories, forKey: Keys.blockedCategories)
        defaults.set(rules.blockedGroupIds, forKey: Keys.blockedGroupIds)
        var schedules = rules.routines.map {
            RoutineSchedule(name: $0.name, startTime: $0.startTime, endTime: $0.endTime,
                            swiftWeekdays: $0.days.compactMap(Weekday.swiftWeekday(ruleDay:)),
                            blockedApps: $0.blockedApps, allowedApps: $0.allowedApps, blocksIphone: $0.blocksIphone)
        }
        // The server sends no days for school hours that are off.
        let school = rules.screenTime.schoolHours
        if rules.screenTime.schoolHoursOnIphone == true, !school.days.isEmpty {
            schedules.append(RoutineSchedule(name: "School hours", startTime: school.start, endTime: school.end,
                                             swiftWeekdays: school.days.compactMap(Weekday.swiftWeekday(ruleDay:)),
                                             blockedApps: [], allowedApps: [], blocksIphone: true, isSchoolHours: true))
        }
        defaults.set(try? JSONEncoder().encode(schedules), forKey: Keys.routineSchedules)
        defaults.set(now.timeIntervalSince1970, forKey: Keys.syncedAt)
        return true
    }

    public static func routineSchedules() -> [RoutineSchedule] {
        guard let data = defaults?.data(forKey: Keys.routineSchedules) else { return [] }
        return (try? JSONDecoder().decode([RoutineSchedule].self, from: data)) ?? []
    }

    /// #602: when the rules were last fetched and stored; nil before the first sync.
    public static func syncedAt() -> Date? {
        guard let defaults, defaults.object(forKey: Keys.syncedAt) != nil else { return nil }
        return Date(timeIntervalSince1970: defaults.double(forKey: Keys.syncedAt))
    }

    public static func allowedApps() -> [String] { defaults?.stringArray(forKey: Keys.allowedApps) ?? [] }
    public static func blockedApps() -> [String] { defaults?.stringArray(forKey: Keys.blockedApps) ?? [] }
    public static func bedtimeStart() -> String? { defaults?.string(forKey: Keys.bedtimeStart) }
    public static func bedtimeEnd() -> String? { defaults?.string(forKey: Keys.bedtimeEnd) }

    /// The parent PIN ended the bedtime that is on now (`PinUnlock`): none until the time it would have ended, or for
    /// the minutes the parent chose (#2248).
    static func skipBedtime(from now: Date, minutes: Int? = nil, calendar: Calendar = .current) {
        guard isBedtime(at: now, calendar: calendar), let end = nextBedtimeEnd(after: now, calendar: calendar) else { return }
        let until = minutes.map { min(end, now.addingTimeInterval(TimeInterval($0 * 60))) } ?? end
        defaults?.set(now, forKey: Keys.bedtimeSkippedFrom)
        defaults?.set(until, forKey: Keys.bedtimeSkippedUntil)
    }

    static func endBedtimeSkip() {
        defaults?.removeObject(forKey: Keys.bedtimeSkippedFrom)
        defaults?.removeObject(forKey: Keys.bedtimeSkippedUntil)
    }

    static func nextBedtimeEnd(after now: Date, calendar: Calendar) -> Date? {
        bedtimeEnd().flatMap(parseHHMM).flatMap {
            calendar.nextDate(after: now, matching: DateComponents(hour: $0.hour, minute: $0.minute),
                              matchingPolicy: .nextTime)
        }
    }

    /// By the parent's times alone, skipped or not.
    static func isBedtime(at now: Date, calendar: Calendar) -> Bool {
        guard let start = bedtimeStart().flatMap(parseHHMM), let end = bedtimeEnd().flatMap(parseHHMM) else { return false }
        return RoutineWindow(startHour: start.hour, startMinute: start.minute, endHour: end.hour, endMinute: end.minute)
            .contains(now, calendar: calendar)
    }

    static func isBedtimeSkipped(at now: Date) -> Bool {
        guard let from = defaults?.object(forKey: Keys.bedtimeSkippedFrom) as? Date,
              let until = defaults?.object(forKey: Keys.bedtimeSkippedUntil) as? Date else { return false }
        return now >= from && now < until
    }
    public static func alwaysAllowedApps() -> [String] { defaults?.stringArray(forKey: Keys.alwaysAllowedApps) ?? [] }
    /// ADR-0037 PR B3: the groups blocked from the parent app, as of the last sync (kept when offline).
    public static func blockedGroupIds() -> Set<String> { Set(defaults?.stringArray(forKey: Keys.blockedGroupIds) ?? []) }

    /// Records the bedtime or routine activities the system refused to monitor, in one place: the parent
    /// would otherwise believe they apply. Empty when everything was registered.
    public static func recordUnscheduled(_ names: [String]) {
        defaults?.set(names, forKey: Keys.unscheduled)
    }

    public static func unscheduled() -> [String] { defaults?.stringArray(forKey: Keys.unscheduled) ?? [] }

    /// #475: the rules version the phone has stored AND applied without an error. Nil until the first
    /// successful apply; telemetry leaves the field out while it is nil.
    public static func appliedRulesVersion() -> Int? {
        guard let defaults, defaults.object(forKey: Keys.appliedRulesVersion) != nil else { return nil }
        return defaults.integer(forKey: Keys.appliedRulesVersion)
    }

    public static func setAppliedRulesVersion(_ version: Int) {
        defaults?.set(version, forKey: Keys.appliedRulesVersion)
    }

    /// Removes every synced rule: on unpairing, and when the server answers 428 (consent withdrawn).
    public static func clear() {
        #if os(iOS)
        if #available(iOS 17.4, *) { DailyScreenTimeMonitor.clear() }
        #endif
        // #1279 case 4: a confirmation and a drawn shield belong to the pairing that made them. Unpairing (and a
        // withdrawn consent) must not leave either behind for the next pairing to inherit.
        DailyLimitRequestStore.clear()
        ShieldCauseStore.clear()
        RoutineSkip.end()
        PinReturn.clear() // #2248: no Lock comes back in another family
        HelplineStore.clear()
        guard let defaults else { return }
        for key in [Keys.blockedApps, Keys.allowedApps, Keys.alwaysAllowedApps, Keys.bedtimeStart, Keys.bedtimeEnd,
                    Keys.bedtimeSkippedFrom, Keys.bedtimeSkippedUntil,
                    Keys.blockedDomains, Keys.blockedCategories, Keys.routineSchedules, Keys.unscheduled, Keys.syncedAt,
                    Keys.appliedRulesVersion, Keys.blockedGroupIds] {
            defaults.removeObject(forKey: key)
        }
    }

    private static var defaults: UserDefaults? { UserDefaults(suiteName: AgentIdentityStore.suiteName) }
}

/// What a running bedtime or routine interval shields. A pure decision, so the SwiftPM tests can reach it;
/// the monitor extension applies it (`FamilyShieldDeviceActivityMonitor.intervalDidStart`).
///
/// Android's rule (`RuleEngine.kt`): during bedtime, and during a routine that lists `allowedApps`,
/// everything is blocked except what is allowed. A routine that only lists `blockedApps` blocks those.
/// iOS gives no token for an app the parent chose by name, so since #1627 the parent answers one question per routine
/// instead: block the whole iPhone or not (`blocksIphone`).
public enum ShieldPolicy: Equatable {
    /// Shield every app except these bundle identifiers (`.all(except:)`).
    case allExcept([String])
    /// Shield exactly these bundle identifiers.
    case only([String])
    /// Shield nothing for this activity (not today, or nothing to block).
    case none

    /// Always reachable, as Android's essential-apps rule keeps the dialer (#165). Whether Phone stays
    /// reachable under `.all(except:)` can only be confirmed on a signed device (5.1).
    public static let essentialApps = ["com.apple.mobilephone"]

    /// The OSRA apps that no shield may cover: Kids, so a child who force-quit can still reopen it and let the
    /// parent's Unlock through, and Parent, so a guardian holding the phone can act even while a limit or a
    /// bedtime shield is on (osra#1627, osra-security#133). Built in, not left to a rule to remember.
    public static let osraApps = ["com.osratech.child", "com.osratech.parent"]

    /// The exemption list every `.all(except:)` shield writes: the parent's lists, the built-in apps, then any
    /// store-specific extras. One function so a new store cannot forget the built-ins again.
    public static func exemptions(alwaysAllowed: [String], allowed: [String], extra: [String] = []) -> [String] {
        unique(alwaysAllowed + allowed + essentialApps + osraApps + extra)
    }

    /// The decision for `activity` (`bedtime.<id>` or `routine.<index>`) starting on `weekday`
    /// (Foundation numbering, 1=Sun..7=Sat). An overnight routine is judged by the day it started on,
    /// which is the day `intervalDidStart` runs.
    public static func decide(activity: String, weekday: Int, alwaysAllowed: [String], allowed: [String],
                              routines: [RuleStore.RoutineSchedule]) -> ShieldPolicy {
        let everywhere = alwaysAllowed + allowed + essentialApps + osraApps
        if activity.hasPrefix("bedtime.") { return .allExcept(unique(everywhere)) }
        let parts = activity.split(separator: ".")
        guard parts.count == 2, parts[0] == "routine", let index = Int(parts[1]), routines.indices.contains(index)
        else { return .none }
        let routine = routines[index]
        guard routine.swiftWeekdays.contains(weekday) else { return .none }
        if let blocksIphone = routine.blocksIphone { return blocksIphone ? .allExcept(unique(everywhere)) : .none }
        if !routine.allowedApps.isEmpty { return .allExcept(unique(everywhere + routine.allowedApps)) }
        // osra-security#133: a block list that names an OSRA app would shield the recovery path itself. The
        // identifiers are filtered here, before the extension resolves them into tokens, so a rule that lists
        // them cannot take the app the parent needs to reach.
        let blocked = routine.blockedApps.filter { !osraApps.contains($0) }
        return blocked.isEmpty ? .none : .only(blocked)
    }

    /// Whether every website is shielded too. "Everything except the allowed apps" has to include the web: the
    /// app-category shield does not cover the built-in browser, so without this a child reached any site at
    /// bedtime (child-escape run, iPhone 13, 13 Nov). The allowed apps stay usable; their web pages do not.
    public var shieldsAllWeb: Bool {
        if case .allExcept = self { return true }
        return false
    }

    /// `decide` with the rules stored by the last sync.
    public static func current(activity: String, weekday: Int, now: Date = Date(),
                               calendar: Calendar = .current) -> ShieldPolicy {
        if activity.hasPrefix("bedtime."), RuleStore.isBedtimeSkipped(at: now) { return .none }
        if RoutineSkip.isSkipped(activity, at: now, calendar: calendar) { return .none }
        return decide(activity: activity, weekday: weekday, alwaysAllowed: RuleStore.alwaysAllowedApps(),
               allowed: RuleStore.allowedApps(), routines: RuleStore.routineSchedules())
    }

    /// What the starting interval of `activity` shields. An interval registered after midnight belongs to the day before.
    public static func starting(activity: String, now: Date = Date(), timeZone: TimeZone = .current) -> ShieldPolicy {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        return current(activity: activity, weekday: RoutinePlan.schedule(for: activity)?
            .startedOn(now: now, timeZone: timeZone) ?? calendar.component(.weekday, from: now), now: now, calendar: calendar)
    }

    /// What the routine behind `activity` shields at `now`; `.none` outside its window.
    static func running(activity: String, now: Date = Date(), timeZone: TimeZone = .current) -> ShieldPolicy {
        guard let day = RoutinePlan.schedule(for: activity)?.startedOn(now: now, timeZone: timeZone) else { return .none }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        return current(activity: activity, weekday: day, now: now, calendar: calendar)
    }

    private static func unique(_ ids: [String]) -> [String] {
        var seen = Set<String>()
        return ids.filter { seen.insert($0).inserted }
    }
}

/// The activities to monitor for the synced routines: one daily activity per routine, whatever its days.
/// The weekday check happens when an interval starts (`ShieldPolicy.decide`), so a seven-day routine costs
/// one activity, not seven, against `DeviceActivityCenter`'s per-app cap (`excessiveActivities`).
public enum RoutinePlan {
    public static func activityNames(for routines: [RuleStore.RoutineSchedule]) -> [String] {
        routines.indices.map { "routine.\($0)" }
    }

    /// The stored routine an activity name stands for.
    static func schedule(for activity: String) -> RuleStore.RoutineSchedule? {
        let routines = RuleStore.routineSchedules()
        return zip(activityNames(for: routines), routines).first { $0.0 == activity }?.1
    }

    /// Brings the monitored routine activities in line with `routines`, and returns the ones that were refused.
    /// `start` throws when the system refuses an interval; `stop` clears the shields and ends the monitoring.
    ///
    /// #1627: a routine the parent said no to for the iPhone is stopped and not registered, so it cannot take one of
    /// the few places iOS gives or make the whole sync count as refused. It keeps its number: the stored list and
    /// the names of the others do not move.
    static func sync(_ routines: [RuleStore.RoutineSchedule], monitored: [String], stop: ([String]) -> Void,
                     start: (_ name: String, _ from: DateComponents, _ to: DateComponents) throws -> Void) -> [String] {
        let wanted = zip(activityNames(for: routines), routines).filter { $0.1.blocksIphone != false }
        let stale = monitored.filter { name in name.hasPrefix("routine.") && !wanted.contains { $0.0 == name } }
        if !stale.isEmpty { stop(stale) }
        var refused: [String] = []
        for (name, routine) in wanted {
            guard let from = parseHHMM(routine.startTime), let to = parseHHMM(routine.endTime) else {
                refused.append("\(routine.name): bad time")
                stop([name])
                continue
            }
            do {
                try start(name, DateComponents(hour: from.hour, minute: from.minute),
                          DateComponents(hour: to.hour, minute: to.minute))
            } catch {
                // Without an interval nothing would end the shield.
                refused.append("\(routine.name): \(error.localizedDescription)")
                stop([name])
            }
        }
        return refused
    }
}

/// Stopping activities without leaving a shield behind: a running interval keeps its shield in its own
/// named store, which only `intervalDidEnd` would clear. So each store is cleared before monitoring stops.
public enum ActivityTeardown {
    public static func stop(_ names: [String], clearStore: (String) -> Void, stopMonitoring: ([String]) -> Void) {
        names.forEach(clearStore)
        stopMonitoring(names)
    }
}

/// One sync: fetch the rules with the device token, store them for the extensions, and enforce them.
public enum RuleSyncer {
    private static let logger = Logger(subsystem: "com.osratech.child", category: "RuleSync")

    public enum Outcome: Equatable {
        case notPaired
        case synced(RuleSet)
        /// 428: consent was withdrawn, so every stored rule and shield was removed (ADR-0008 §2b).
        case consentWithdrawn
        /// Any other failure; the last stored rules stay in force.
        case failed(String)
    }

    /// Applies a fetched rule set; throws when the phone did not put it in force.
    public typealias Apply = (RuleSet) throws -> Void
    /// Sends the applied version to the server (`POST /v1/devices/:id/telemetry`); returns the HTTP status.
    public typealias ReportApplied = (AgentIdentity, Int) async -> Int

    /// The real apply: Screen Time, where the frameworks exist; nil (nothing applied) elsewhere.
    public static var defaultApply: Apply? { defaultApply(forDeviceID: nil) }

    private static func defaultApply(forDeviceID deviceID: String?) -> Apply? {
        #if os(iOS)
        return { try ScreenTimeController().applyRules($0, forDeviceID: deviceID) }
        #else
        return nil
        #endif
    }

    /// One sync. `enforce: false` stores the rules without applying them, so no version is recorded; a test
    /// that stands in for Screen Time passes `apply`.
    ///
    /// #475: the applied version is recorded only after `apply` returns without throwing, and then sent on
    /// telemetry at once, so the parent's "not picked up yet" line clears without waiting for the next
    /// grant report. A refused or failed apply keeps the old version, and the line stays.
    @discardableResult
    public static func syncNow(client: RuleSyncClient = RuleSyncClient(), enforce: Bool = true,
                               refreshHelplines: Bool = true,
                               apply: Apply? = nil,
                               reportApplied: ReportApplied = { await LocationClient().reportAppliedRulesVersion($0, $1) }) async -> Outcome {
        guard let identity = AgentIdentityStore.load() else { return .notPaired }
        do {
            let rules = try await client.fetch(for: identity)
            guard AgentIdentityStore.load() == identity else { return .notPaired }
            if refreshHelplines {
                let helplines: [String]?
                do {
                    helplines = try await client.fetchHelplineDomains(for: identity)
                } catch let error as RuleSyncClient.SyncError
                    where error == .httpError(status: 428) {
                    throw error
                } catch {
                    // A temporary blocklist failure leaves the most recent exclusions in place.
                    helplines = nil
                }
                try Task.checkCancellation()
                guard AgentIdentityStore.load() == identity else { return .notPaired }
                if let helplines { HelplineStore.save(helplines) }
            }
            RuleStore.save(rules)
            if let applying = apply ?? (enforce ? defaultApply(forDeviceID: identity.deviceId) : nil) {
                do {
                    try applying(rules)
                    RuleStore.setAppliedRulesVersion(rules.effectiveRulesVersion)
                    _ = await reportApplied(identity, rules.effectiveRulesVersion)
                } catch {
                    logger.error("rules \(rules.effectiveRulesVersion) stored but not applied: \(String(describing: error), privacy: .public)")
                }
            }
            return .synced(rules)
        } catch RuleSyncClient.SyncError.httpError(status: 428) {
            guard AgentIdentityStore.load() == identity else { return .notPaired }
            RuleStore.clear()
            DeviceRevocation.stopRing()
            #if os(iOS)
            if enforce { ScreenTimeController().clearRules() }
            #endif
            return .consentWithdrawn
        } catch RuleSyncClient.SyncError.deviceRevoked {
            guard AgentIdentityStore.load() == identity else { return .notPaired }
            // #690: the parent removed this phone. Nothing stays paired or enforced; the app shows pairing.
            DeviceRevocation.unpair()
            return .notPaired
        } catch {
            return .failed(String(describing: error))
        }
    }
}
