import Foundation

/// An authenticated bonus command belongs to the local day on which it was issued.
struct DailyScreenTimeGrant: Codable, Equatable {
    let id: String
    let minutes: Int
    let issuedAt: Date
}

enum DailyScreenTimeGrantOutcome: Equatable {
    case applied
    case refused(String)
    case retry
}

struct DailyScreenTimeBonuses: Codable, Equatable {
    private(set) var grants: [DailyScreenTimeGrant] = []

    mutating func record(_ grant: DailyScreenTimeGrant, at now: Date, calendar: Calendar) -> Bool {
        guard !grant.id.isEmpty, grant.minutes > 0,
              calendar.isDate(grant.issuedAt, inSameDayAs: now) else { return false }
        grants.removeAll { !calendar.isDate($0.issuedAt, inSameDayAs: now) }
        if let existing = grants.first(where: { $0.id == grant.id }) {
            return existing == grant
        }
        grants.append(grant)
        return true
    }

    func minutes(at date: Date, calendar: Calendar) -> Int {
        grants.reduce(into: 0) { total, grant in
            guard calendar.isDate(grant.issuedAt, inSameDayAs: date) else { return }
            total += min(grant.minutes, DailyScreenTimeLimits.maximumMinutes - total)
        }
    }
}

struct DailyScreenTimeLimits: Codable, Equatable {
    struct Threshold: Equatable {
        let name: String
        let minutes: Int
    }

    static let maximumMinutes = 24 * 60
    /// #1577 contract: a day limit of 1440 means "No limit", and a bonus that lifts the day to
    /// 1440 ("Rest of today") removes the cap for that day. Neither may schedule a threshold.
    static let noLimitMinutes = maximumMinutes

    let weekdayMinutes: Int
    let weekendMinutes: Int
    // Optional so the monitor and shield can still read limits saved by older app builds.
    private let schoolDays: [Int]?

    init(weekdayMinutes: Int, weekendMinutes: Int, schoolDays: [Int]? = nil) {
        self.weekdayMinutes = weekdayMinutes
        self.weekendMinutes = weekendMinutes
        self.schoolDays = schoolDays
    }

    init(_ screenTime: RuleSet.ScreenTime) {
        let explicitDays = (screenTime.schoolDays ?? []).filter { (1...7).contains($0) }
        let validDays = explicitDays.isEmpty
            ? screenTime.schoolHours.days.filter { (1...7).contains($0) }
            : explicitDays
        self.init(
            weekdayMinutes: screenTime.dailyLimitMinutes,
            weekendMinutes: screenTime.weekendLimitMinutes,
            schoolDays: validDays.isEmpty ? nil : Set(validDays).sorted()
        )
    }

    private var weekdayThreshold: Threshold? { baseline("weekday", minutes: weekdayMinutes) }
    private var weekendThreshold: Threshold? {
        guard weekdayMinutes > 0 else { return nil }
        return baseline("weekend", minutes: weekendMinutes > 0 ? weekendMinutes : weekdayMinutes)
    }

    private func baseline(_ name: String, minutes: Int) -> Threshold? {
        guard minutes > 0, minutes < Self.noLimitMinutes else { return nil }
        let limit = minutes
        return Threshold(name: "\(name).\(limit)", minutes: limit)
    }

    func threshold(at date: Date, calendar: Calendar, bonuses: DailyScreenTimeBonuses) -> Threshold? {
        let day = Weekday.ruleDay(swiftWeekday: calendar.component(.weekday, from: date))
        let isSchoolDay = schoolDays?.contains(day) ?? (day <= 5)
        let base = isSchoolDay ? weekdayThreshold : weekendThreshold
        guard let base else { return nil }
        let bonus = bonuses.minutes(at: date, calendar: calendar)
        guard bonus > 0 else { return base }
        let minutes = min(base.minutes + bonus, Self.maximumMinutes)
        guard minutes < Self.noLimitMinutes else { return nil }
        guard minutes > base.minutes else { return base }
        let dayStart = Int(calendar.startOfDay(for: date).timeIntervalSince1970)
        return Threshold(name: "bonus.\(dayStart).\(minutes)", minutes: minutes)
    }

    /// Both base thresholds repeat. The monitor applies only the active day's event.
    func events(at date: Date, calendar: Calendar, bonuses: DailyScreenTimeBonuses) -> [Threshold] {
        var events = [weekdayThreshold, weekendThreshold].compactMap { $0 }
        if let effective = threshold(at: date, calendar: calendar, bonuses: bonuses),
           !events.contains(effective) {
            events.append(effective)
        }
        return events
    }
}

struct DailyScreenTimeState: Codable, Equatable {
    let deviceID: String
    var limits: DailyScreenTimeLimits
    var bonuses = DailyScreenTimeBonuses()
    private var reachedDay: Date?
    private var reachedMinutes: Int?

    init(deviceID: String, limits: DailyScreenTimeLimits) {
        self.deviceID = deviceID
        self.limits = limits
    }

    func isExhausted(at date: Date, calendar: Calendar) -> Bool {
        guard let threshold = limits.threshold(at: date, calendar: calendar, bonuses: bonuses),
              let reachedDay, calendar.isDate(reachedDay, inSameDayAs: date),
              let reachedMinutes else { return false }
        return reachedMinutes >= threshold.minutes
    }

    /// What the shield should say about this saved state (#1607), decided without the writer's lock.
    enum ShieldReadback: Equatable {
        /// The limit is spent: the shield names the daily limit and offers the time request.
        case exhausted(resetsAt: Date)
        /// Nothing here holds the shield up today.
        case inactive
        /// The state belongs to another pairing, so it may not speak for this phone.
        case pairingMismatch
    }

    /// The saved snapshot, as the writer left it. `save` encodes and replaces the file atomically, so a reader
    /// that skips the lock sees the previous or the new snapshot — never a half-written one.
    static func readSnapshot(at url: URL) throws -> Self {
        try JSONDecoder().decode(Self.self, from: Data(contentsOf: url))
    }

    func shieldReadback(pairedDeviceID: String?, at date: Date, calendar: Calendar) -> ShieldReadback {
        guard pairedDeviceID == deviceID else { return .pairingMismatch }
        guard isExhausted(at: date, calendar: calendar),
              let resetsAt = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: date))
        else { return .inactive }
        return .exhausted(resetsAt: resetsAt)
    }

    /// The daily limit's reset time when this snapshot says the limit is spent, nil otherwise. Pure, so the
    /// shield's precedence stays testable off-device.
    static func dailyLimitResetsAt(snapshot: Self?, pairedDeviceID: String?, now: Date,
                                   calendar: Calendar) -> Date? {
        guard let snapshot,
              case .exhausted(let resetsAt) = snapshot.shieldReadback(pairedDeviceID: pairedDeviceID, at: now,
                                                                      calendar: calendar)
        else { return nil }
        return resetsAt
    }

    /// A queued callback for the previous allowance must never undo a grant.
    mutating func reach(_ event: String, at date: Date, calendar: Calendar) -> Bool {
        guard let threshold = limits.threshold(at: date, calendar: calendar, bonuses: bonuses),
              threshold.name == event, !isExhausted(at: date, calendar: calendar) else { return false }
        reachedDay = calendar.startOfDay(for: date)
        reachedMinutes = threshold.minutes
        return true
    }
}

#if os(iOS)
import Darwin
import DeviceActivity
import FamilyControls
import ManagedSettings
import os

@available(iOS 17.4, *)
enum DailyScreenTimeMonitor {
    static let activity = DeviceActivityName("dailyScreenTime")
    private static let store = ManagedSettingsStore(named: ManagedSettingsStore.Name(activity.rawValue))
    private static let logger = Logger(subsystem: "com.osratech.child", category: "DailyScreenTime")

    private enum StateError: Error {
        case unavailable, pairingChanged
    }

    static func configure(_ rules: RuleSet, deviceID: String) throws {
        let limits = DailyScreenTimeLimits(rules.screenTime)
        let now = Date()
        let calendar = Calendar.current
        let published = try withState { url, current -> DailyScreenTimeState in
            guard !deviceID.isEmpty, AlertReporter.pairedDeviceId() == deviceID else { throw StateError.pairingChanged }
            var state = current.flatMap { $0.deviceID == deviceID ? $0 : nil }
                ?? DailyScreenTimeState(deviceID: deviceID, limits: limits)
            state.limits = limits
            try saveAndRegister(state, previous: current, at: url, now: now, calendar: calendar)
            return state
        }
        updateShield(for: published, at: now, calendar: calendar)
    }

    static func grant(_ grant: DailyScreenTimeGrant, for identity: AgentIdentity,
                      rules: RuleSet) -> DailyScreenTimeGrantOutcome {
        guard AuthorizationCenter.shared.authorizationStatus == .approved else {
            return .refused("screen_time_not_authorized")
        }
        let limits = DailyScreenTimeLimits(rules.screenTime)
        guard limits.weekdayMinutes > 0 else { return .refused("daily_limit_unavailable") }
        let now = Date()
        let calendar = Calendar.current
        do {
            let step = try withState { url, current
                -> (outcome: DailyScreenTimeGrantOutcome, publish: DailyScreenTimeState?) in
                guard AlertReporter.pairedDeviceId() == identity.deviceId else { return (.refused("pairing_changed"), nil) }
                guard var state = current, state.deviceID == identity.deviceId, state.limits == limits else { return (.retry, nil) }
                guard state.bonuses.record(grant, at: now, calendar: calendar) else { return (.refused("invalid_bonus_grant"), nil) }
                try saveAndRegister(state, previous: current, at: url, now: now, calendar: calendar)
                return (.applied, state)
            }
            if let state = step.publish { updateShield(for: state, at: now, calendar: calendar) }
            return step.outcome
        } catch {
            return .retry
        }
    }

    static func intervalChanged() {
        let now = Date()
        let calendar = Calendar.current
        let current = (try? withState { _, state in
            state.flatMap { $0.deviceID == AlertReporter.pairedDeviceId() ? $0 : nil }
        }) ?? nil
        updateShield(for: current, at: now, calendar: calendar)
    }

    static func reached(_ event: DeviceActivityEvent.Name) -> Bool {
        let now = Date()
        let calendar = Calendar.current
        let published = (try? withState { url, current -> DailyScreenTimeState? in
            guard var state = current, state.deviceID == AlertReporter.pairedDeviceId() else { return nil }
            guard state.reach(event.rawValue, at: now, calendar: calendar) else { return nil }
            try save(state, at: url)
            return state
        }) ?? nil
        guard let published else { return false }
        updateShield(for: published, at: now, calendar: calendar)
        return true
    }

    /// U105: the daily limit's reset time when the limit is what holds the shield, or nil.
    ///
    /// #1607: read without the writer lock. `reached` publishes the shield right after it saves the snapshot,
    /// and iOS asks the shield extension for a configuration while that publish is in flight; a reader that
    /// queued on the same `flock(LOCK_EX)` could miss the extension's deadline and be drawn as the generic
    /// blocked screen. `save` replaces the file atomically, so an unlocked read sees a whole snapshot.
    static func dailyLimitResetsAt(now: Date = Date(), calendar: Calendar = .current) -> Date? {
        guard let directory = FileManager.default
            .containerURL(forSecurityApplicationGroupIdentifier: AgentIdentityStore.suiteName) else {
            logger.error("daily_limit_shield container_unavailable")
            return nil
        }
        let url = directory.appendingPathComponent("daily-screen-time.json")
        guard let snapshot = try? DailyScreenTimeState.readSnapshot(at: url) else {
            logger.info("daily_limit_shield snapshot_unavailable")
            return nil
        }
        switch snapshot.shieldReadback(pairedDeviceID: AlertReporter.pairedDeviceId(), at: now, calendar: calendar) {
        case .exhausted(let resetsAt):
            logger.info("daily_limit_shield exhausted")
            return resetsAt
        case .inactive:
            logger.info("daily_limit_shield inactive")
        case .pairingMismatch:
            logger.info("daily_limit_shield pairing_mismatch")
        }
        return nil
    }

    static func clear() {
        do {
            try withState { url, _ in
                try? FileManager.default.removeItem(at: url)
                DeviceActivityCenter().stopMonitoring([activity])
                store.clearAllSettings()
            }
        } catch {
            DeviceActivityCenter().stopMonitoring([activity])
            store.clearAllSettings()
        }
    }

    private static func saveAndRegister(_ state: DailyScreenTimeState, previous: DailyScreenTimeState?, at url: URL,
                                        now: Date, calendar: Calendar) throws {
        if state != previous { try save(state, at: url) }
        let center = DeviceActivityCenter()
        let thresholds = state.limits.events(at: now, calendar: calendar, bonuses: state.bonuses)
        let events = Dictionary(uniqueKeysWithValues: thresholds.map {
            (DeviceActivityEvent.Name($0.name),
             DeviceActivityEvent(threshold: DateComponents(minute: $0.minutes), includesPastActivity: true))
        })
        guard !events.isEmpty else {
            if center.activities.contains(activity) { center.stopMonitoring([activity]) }
            return
        }
        // Read back the registered events even if the grant is already persisted. The app can
        // be terminated between writing the state and replacing the system's schedule.
        guard center.events(for: activity) != events else { return }
        let schedule = DeviceActivitySchedule(intervalStart: DateComponents(hour: 0, minute: 0),
                                              intervalEnd: DateComponents(hour: 23, minute: 59, second: 59),
                                              repeats: true)
        do {
            try center.startMonitoring(activity, during: schedule, events: events)
        } catch {
            if let previous {
                try save(previous, at: url)
            } else {
                try FileManager.default.removeItem(at: url)
            }
            throw error
        }
    }

    private static func updateShield(for state: DailyScreenTimeState?, at date: Date, calendar: Calendar) {
        guard let state, state.isExhausted(at: date, calendar: calendar) else {
            store.clearAllSettings()
            return
        }
        let exceptions = ShieldPolicy.exemptions(alwaysAllowed: RuleStore.alwaysAllowedApps(),
                                                 allowed: RuleStore.allowedApps())
        store.shield.applicationCategories = .all(except: TokenResolver.applicationTokens(forBundleIdentifiers: exceptions))
        store.shield.webDomainCategories = .all()
    }

    /// Both the app and the activity extension update this state. Use a separate lock file so atomic
    /// replacement of the state file never replaces a lock another process is waiting on.
    private static func withState<T>(_ action: (URL, DailyScreenTimeState?) throws -> T) throws -> T {
        guard let directory = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: AgentIdentityStore.suiteName)
        else { throw StateError.unavailable }
        let lock = directory.appendingPathComponent("daily-screen-time.lock")
        let descriptor = open(lock.path, O_CREAT | O_RDWR, mode_t(S_IRUSR | S_IWUSR))
        guard descriptor >= 0 else { throw StateError.unavailable }
        defer { close(descriptor) }
        guard flock(descriptor, LOCK_EX) == 0 else { throw StateError.unavailable }
        defer { flock(descriptor, LOCK_UN) }
        let url = directory.appendingPathComponent("daily-screen-time.json")
        let state = try? DailyScreenTimeState.readSnapshot(at: url)
        return try action(url, state)
    }

    private static func save(_ state: DailyScreenTimeState, at url: URL) throws {
        try JSONEncoder().encode(state).write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }
}
#endif
