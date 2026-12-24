import FamilyShieldAgent
import Foundation

/// Which apps the parent's rules close right now (roadmap 5.9, step (iv), #628). Android's order: an always-allowed
/// app is never closed, then a running routine's blocked apps, then the apps the parent blocked, then the daily limits.
///
/// A routine that lists only *allowed* apps closes nothing here. That list may name phone apps alone, and then every
/// program on the Mac would close.
public struct AppRules: Equatable {
    public struct Reason: Equatable {
        /// The routine that blocks the app and when it ends; both empty when the parent blocked the app itself.
        public var routine = ""
        public var until = ""
        /// The app's own minutes for today are used up.
        public var isLimit = false
    }

    var blocked: Set<String>
    var alwaysAllowed: Set<String>
    /// Minutes a day.
    var limits: [String: Int]
    var routines: [RuleStore.RoutineSchedule]

    public init(blocked: [String], alwaysAllowed: [String], routines: [RuleStore.RoutineSchedule],
                limits: [String: Int] = [:]) {
        self.blocked = Self.set(blocked)
        self.alwaysAllowed = Self.set(alwaysAllowed)
        self.routines = routines
        // As on Android, 0 means no limit.
        self.limits = limits.reduce(into: [:]) { result, rule in
            guard rule.value > 0, let app = Self.set([rule.key]).first else { return }
            result[app] = min(result[app] ?? .max, rule.value)
        }
    }

    /// The rules of the last sync.
    public static func stored() -> AppRules {
        AppRules(blocked: RuleStore.blockedApps(), alwaysAllowed: RuleStore.alwaysAllowedApps(),
                 routines: RuleStore.routineSchedules(), limits: MacAgentState.appLimits())
    }

    /// Why an app with these identifiers must close; nil when it may run. `used`: today's seconds by identifier.
    func reason(for identifiers: Set<String>, at now: Date, calendar: Calendar,
                used: [String: TimeInterval] = [:]) -> Reason? {
        let app = Self.set(identifiers)
        guard app.isDisjoint(with: alwaysAllowed) else { return nil }
        for routine in routines where Self.isRunning(routine, at: now, calendar: calendar) {
            if !app.isDisjoint(with: Self.set(routine.blockedApps)) {
                return Reason(routine: routine.name, until: routine.endTime)
            }
        }
        if !app.isDisjoint(with: blocked) { return Reason() }
        let isUsedUp = app.contains { name in limits[name].map { used[name, default: 0] >= TimeInterval($0) * 60 } ?? false }
        return isUsedUp ? Reason(isLimit: true) : nil
    }

    /// Bundle identifiers are compared without case. A rule can never close OSRA itself.
    private static func set(_ identifiers: some Sequence<String>) -> Set<String> {
        Set(identifiers.map { $0.lowercased() }.filter { !$0.hasPrefix("com.osratech.") })
    }

    /// A routine over midnight belongs to the day it started on (the iPhone's rule).
    static func isRunning(_ routine: RuleStore.RoutineSchedule, at now: Date, calendar: Calendar) -> Bool {
        guard let start = parseHHMM(routine.startTime), let end = parseHHMM(routine.endTime) else { return false }
        let window = RoutineWindow(startHour: start.hour, startMinute: start.minute,
                                   endHour: end.hour, endMinute: end.minute)
        guard window.contains(now, calendar: calendar) else { return false }
        let today = calendar.component(.weekday, from: now)
        let minutes = calendar.component(.hour, from: now) * 60 + calendar.component(.minute, from: now)
        let startedYesterday = window.wrapsMidnight && minutes < window.startMinutes
        return routine.swiftWeekdays.contains(startedYesterday ? (today + 5) % 7 + 1 : today)
    }
}
