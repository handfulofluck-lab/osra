import Foundation

/// #2248: school hours and routines the parent PIN ended. Only what was running at the PIN is skipped, never the next
/// routine or tomorrow's school hours. No routine number is stored: it moves when a parent adds or deletes one. A
/// window whose start the parent moves behind the PIN holds the phone again.
enum RoutineSkip {
    private static let fromKey = "rules.routinesSkippedFrom"
    private static let untilKey = "rules.routinesSkippedUntil"
    private static var defaults: UserDefaults? { UserDefaults(suiteName: AgentIdentityStore.suiteName) }

    /// One routine that holds the whole phone now.
    struct Run: Equatable {
        /// Its activity and its Screen Time store.
        let name: String
        let time: DateInterval
        /// The weekday it started on: at 01:00 a routine from 22:00 to 02:00 belongs to the day before.
        let weekday: Int
    }

    /// Without `minutes` each routine stays open until its own end.
    static func begin(from now: Date, minutes: Int? = nil) {
        defaults?.set(now, forKey: fromKey)
        if let minutes {
            defaults?.set(now.addingTimeInterval(TimeInterval(minutes * 60)), forKey: untilKey)
        } else {
            defaults?.removeObject(forKey: untilKey)
        }
    }

    static func end() {
        defaults?.removeObject(forKey: fromKey)
        defaults?.removeObject(forKey: untilKey)
    }

    /// Without the routines that block single apps: the PIN never ends those.
    static func runs(at now: Date, calendar: Calendar = .current) -> [Run] {
        let routines = RuleStore.routineSchedules()
        return zip(RoutinePlan.activityNames(for: routines), routines).compactMap { name, routine in
            guard let start = parseHHMM(routine.startTime), let end = parseHHMM(routine.endTime) else { return nil }
            let overnight = (end.hour, end.minute) < (start.hour, start.minute)
            for daysAgo in [0, 1] {
                guard let day = calendar.date(byAdding: .day, value: -daysAgo, to: now),
                      let endDay = calendar.date(byAdding: .day, value: overnight ? 1 : 0, to: day),
                      let from = calendar.date(bySettingHour: start.hour, minute: start.minute, second: 0, of: day),
                      let to = calendar.date(bySettingHour: end.hour, minute: end.minute, second: 0, of: endDay),
                      from <= now, now < to else { continue }
                let weekday = calendar.component(.weekday, from: from)
                guard case .allExcept = ShieldPolicy.decide(
                    activity: name, weekday: weekday, alwaysAllowed: RuleStore.alwaysAllowedApps(),
                    allowed: RuleStore.allowedApps(), routines: routines) else { continue }
                return Run(name: name, time: DateInterval(start: from, end: to), weekday: weekday)
            }
            return nil
        }
    }

    static func covers(_ run: Run, at now: Date) -> Bool {
        guard let from = defaults?.object(forKey: fromKey) as? Date, run.time.start <= from, from <= now else { return false }
        guard let until = defaults?.object(forKey: untilKey) as? Date else { return true }
        return now < until
    }

    static func isSkipped(_ activity: String, at now: Date, calendar: Calendar = .current) -> Bool {
        guard activity.hasPrefix("routine."), defaults?.object(forKey: fromKey) != nil else { return false }
        return runs(at: now, calendar: calendar).contains { $0.name == activity && covers($0, at: now) }
    }
}
