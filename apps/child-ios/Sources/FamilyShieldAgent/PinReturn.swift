import Foundation
import os
#if os(iOS)
import DeviceActivity
import ManagedSettings
#endif

/// #2248: how long the parent PIN opens the phone.
enum OpenLength: Int, CaseIterable, Identifiable {
    case quarterHour = 15
    case hour = 60
    /// As before #2248: nothing comes back by itself.
    case untilLocked = 0

    var id: Int { rawValue }
    /// Nil has no end, on the phone and in the report to the server.
    var minutes: Int? { self == .untilLocked ? nil : rawValue }
}

/// #2248: what the parent PIN ended for 15 minutes or an hour comes back by itself, also without internet and with
/// OSRA Kids closed: iOS starts the monitor extension at that time. OSRA Kids looks as well whenever it runs, because
/// iOS sometimes doesn't start the extension, and because its schedule follows the phone's date, which can be changed.
///
/// A Lock that comes back ends when it would have ended without the PIN, 24 hours after it began: its schedule is an
/// interval from the return to that end.
enum PinReturn {
    struct Item: Codable, Equatable {
        /// The Screen Time store, or `routines` for all of them.
        let name: String
        /// A Pause and a paused internet block every website as well.
        let allWeb: Bool
        let end: Date
        var isBack = false
    }

    struct Opening: Codable, Equatable {
        /// The id of the report to the server.
        let id: UUID
        let clock: SosClock?
        let minutes: Int
        var items: [Item]
        /// The time is over. What came back stays listed until it ends or a parent ends it.
        var isOver = false
    }

    /// What reaches Screen Time. The package tests replace it.
    struct Platform {
        /// When the schedule with this name ends. That of a store's own name lifts a Lock that is on now.
        var end: (_ name: String) -> Date? = { name in
            #if os(iOS)
            return DeviceActivityCenter().schedule(for: DeviceActivityName(name))
                .flatMap { Calendar.current.date(from: $0.intervalEnd) }
            #else
            return nil
            #endif
        }
        /// False when iOS refuses the schedule.
        var schedule: (_ name: String, _ from: Date, _ to: Date) -> Bool = { name, from, to in
            #if os(iOS)
            let fields: Set<Calendar.Component> = [.year, .month, .day, .hour, .minute, .second]
            let interval = DeviceActivitySchedule(intervalStart: Calendar.current.dateComponents(fields, from: from),
                                                  intervalEnd: Calendar.current.dateComponents(fields, from: to),
                                                  repeats: false)
            return (try? DeviceActivityCenter().startMonitoring(DeviceActivityName(name), during: interval)) != nil
            #else
            return false
            #endif
        }
        var unschedule: ([String]) -> Void = { names in
            #if os(iOS)
            DeviceActivityCenter().stopMonitoring(names.map { DeviceActivityName($0) })
            #endif
        }
        /// Shields without a new 24 hours.
        var shield: (ShieldSet, _ allWeb: Bool) -> Bool = { set, allWeb in
            #if os(iOS)
            return LiveDeviceShield.write(set, blockAllWebContent: allWeb).isApplied
            #else
            return false
            #endif
        }
        /// A Lock with its own 24 hours, for an opening that can't be read.
        var freshLock: () -> Bool = {
            #if os(iOS)
            return LiveDeviceShield.startFailsafe(for: .lock)
                && LiveDeviceShield.write(.lock, blockAllWebContent: false).isApplied
            #else
            return false
            #endif
        }
        /// A new 24 hours for a shield that is on.
        var freshEnd: (ShieldSet) -> Bool = { set in
            #if os(iOS)
            return LiveDeviceShield.startFailsafe(for: set)
            #else
            return false
            #endif
        }
        /// Puts a bedtime or a routine back that started on this weekday.
        var startWindow: (_ name: String, _ weekday: Int) -> Bool = { name, weekday in
            #if os(iOS)
            RoutineShield.apply(ShieldPolicy.current(activity: name, weekday: weekday), to: name)
            #endif
            return PinUnlock.isShielded(name)
        }
        var clear: (ShieldSet) -> Void = { set in
            #if os(iOS)
            set.store.clearAllSettings()
            #endif
        }
    }

    static var platform = Platform()

    /// School hours and routines come back together, by the rules of that moment.
    static let routines = "routines"

    /// Apple refuses an interval shorter than this.
    static let shortestInterval: TimeInterval = 15 * 60
    private static let prefix = "osraReturn."
    private static let key = "pin.return"
    private static let logger = Logger(subsystem: "com.osratech.child", category: "PinReturn")
    private static var defaults: UserDefaults? { UserDefaults(suiteName: AgentIdentityStore.suiteName) }
    private static var allSchedules: [String] {
        (ShieldSet.allCases.map(\.rawValue) + [PinUnlock.bedtimeStore, routines]).map { prefix + $0 }
    }

    // MARK: - The parent's choice

    /// The choices for this phone now. A time after which nothing could come back is not among them.
    static func choices(now: Date = Date(), calendar: Calendar = .current) -> [OpenLength] {
        OpenLength.allCases.filter { length in
            length.minutes.map { items(for: $0, now: now, calendar: calendar) != nil } ?? true
        }
    }

    /// What would come back, or nil when nothing would, or when iOS couldn't bring a Lock back any more.
    private static func items(for minutes: Int, now: Date, calendar: Calendar) -> [Item]? {
        let back = now.addingTimeInterval(TimeInterval(minutes * 60))
        let known = load()?.items ?? []
        var items: [Item] = []
        for set in ShieldSet.allCases {
            let parts = PinUnlock.parts(set.rawValue)
            let earlier = known.first { $0.name == set.rawValue }
            // Also what an earlier PIN ended and is still to come back.
            guard !parts.isEmpty || earlier?.isBack == false else { continue }
            guard let end = earlier?.end ?? platform.end(set.rawValue),
                  end.timeIntervalSince(back) >= shortestInterval else { return nil }
            items.append(Item(name: set.rawValue, allWeb: parts.contains(.webFilter) || earlier?.allWeb == true, end: end))
        }
        let bedtime = PinUnlock.bedtimeStore
        if PinUnlock.isShielded(bedtime) || awaits(bedtime), RuleStore.isBedtime(at: back, calendar: calendar),
           let end = RuleStore.nextBedtimeEnd(after: now, calendar: calendar), end > back {
            items.append(Item(name: bedtime, allWeb: true, end: end))
        }
        if awaits(routines) || !PinUnlock.shieldedRoutines.isEmpty {
            // Also one that an earlier PIN opened: this choice replaces the earlier one.
            let ends = RoutineSkip.runs(at: now, calendar: calendar)
                .filter { PinUnlock.isShielded($0.name) || RoutineSkip.covers($0, at: now) }
                .map(\.time.end).filter { $0 > back }
            if let end = ends.max() { items.append(Item(name: routines, allWeb: true, end: end)) }
        }
        return items.isEmpty ? nil : items
    }

    /// Before the phone opens: stores the choice and hands the return to iOS. False changes nothing.
    static func prepare(id: UUID, minutes: Int, now: Date, clock: SosClock?, calendar: Calendar) -> Bool {
        guard let items = items(for: minutes, now: now, calendar: calendar) else { return false }
        let earlier = defaults?.data(forKey: key)
        let opening = Opening(id: id, clock: clock, minutes: minutes, items: items)
        save(opening)
        let back = now.addingTimeInterval(TimeInterval(minutes * 60))
        let isReady = load() == opening && items.allSatisfy {
            platform.schedule(prefix + $0.name, back, max($0.end, back.addingTimeInterval(shortestInterval)))
        }
        if !isReady {
            platform.unschedule(items.map { prefix + $0.name })
            defaults?.set(earlier, forKey: key)
            scheduleAgain(now: now, clock: clock, calendar: calendar)
        }
        return isReady
    }

    /// After a second choice that iOS refused: its schedules had replaced those of the first one. Without them nothing
    /// would bring the Lock back while OSRA Kids is closed, so then it comes back at once.
    private static func scheduleAgain(now: Date, clock: SosClock?, calendar: Calendar) {
        guard let opening = load() else { return }
        var left: TimeInterval = 0
        if !opening.isOver, let start = opening.clock, let waited = clock?.waitedMs(since: start) {
            left = TimeInterval(opening.minutes * 60) - TimeInterval(waited) / 1000
        }
        let back = now.addingTimeInterval(left)
        let isReady = opening.items.allSatisfy { item in
            // What is back already needs its end only, and the interval may have begun in the past.
            item.isBack
                ? platform.schedule(prefix + item.name, min(now, item.end.addingTimeInterval(-shortestInterval)), item.end)
                : platform.schedule(prefix + item.name, back, max(item.end, back.addingTimeInterval(shortestInterval)))
        }
        if !opening.isOver, !isReady || left <= 0 { lockAgain(now: now, clock: clock, calendar: calendar) }
    }

    /// True while the PIN keeps this store open for a time.
    static func awaits(_ name: String) -> Bool {
        load()?.items.contains { $0.name == name && !$0.isBack } ?? false
    }

    // MARK: - The time is over

    /// Called whenever OSRA Kids or its monitor extension runs.
    static func check(now: Date = Date(), clock: SosClock? = .now(), calendar: Calendar = .current) {
        guard let opening = load() else {
            // Something is stored that nobody can read: the time counts as over.
            if defaults?.data(forKey: key) != nil, platform.freshLock() { clearUnreadable() }
            return
        }
        endLocks(now: now)
        guard !opening.isOver else { return }
        // No value after a restart or a changed date, which look the same here. Both end the time.
        if let start = opening.clock, let waited = clock?.waitedMs(since: start), waited < Int64(opening.minutes) * 60_000 {
            return
        }
        lockAgain(now: now, clock: clock, calendar: calendar)
    }

    /// The end of a Lock that came back, should iOS not have called the extension for it. Also while another shield is
    /// still refused.
    private static func endLocks(now: Date) {
        guard var opening = load() else { return }
        let over = opening.items.filter { $0.isBack && $0.end <= now }
        guard !over.isEmpty else { return }
        over.compactMap { ShieldSet(rawValue: $0.name) }.forEach(platform.clear)
        opening.items.removeAll(where: over.contains)
        opening.items.isEmpty && opening.isOver ? clear() : save(opening)
    }

    private static func lockAgain(now: Date, clock: SosClock?, calendar: Calendar) {
        guard var opening = load(), !opening.isOver else { return }
        var refused = false
        for index in opening.items.indices where !opening.items[index].isBack {
            let item = opening.items[index]
            if let set = ShieldSet(rawValue: item.name) {
                guard item.end > now else { continue }
                if platform.shield(set, item.allWeb) { opening.items[index].isBack = true } else { refused = true }
            } else if let isBack = startAgain(item.name, now: now, calendar: calendar) {
                if isBack { opening.items[index].isBack = true } else { refused = true }
            }
        }
        guard !refused else {
            logger.error("a shield did not come back; the next check tries again")
            return save(opening)
        }
        let locked = opening.items.contains(where: \.isBack)
        opening.isOver = true
        // iOS ends bedtime and routines by their own schedules.
        opening.items.removeAll { !$0.isBack || ShieldSet(rawValue: $0.name) == nil }
        PinReports.addReturn(of: opening.id, locked: locked, at: now, clock: clock)
        opening.items.isEmpty ? clear() : save(opening)
        PinReports.sendSoon()
    }

    /// The bedtime or the routines, if it is their time now. Nil when it isn't, false when a shield did not come back.
    private static func startAgain(_ name: String, now: Date, calendar: Calendar) -> Bool? {
        if name == PinUnlock.bedtimeStore {
            RuleStore.endBedtimeSkip()
            // A bedtime has no weekdays.
            return RuleStore.isBedtime(at: now, calendar: calendar) ? platform.startWindow(name, 1) : nil
        }
        RoutineSkip.end()
        let runs = RoutineSkip.runs(at: now, calendar: calendar)
        return runs.isEmpty ? nil : runs.map { platform.startWindow($0.name, $0.weekday) }.allSatisfy { $0 }
    }

    // MARK: - The monitor extension

    /// True when the activity is one of ours. iOS says the time has come, so nothing is measured again: a time zone
    /// that changed can only make it earlier.
    static func intervalStarted(_ activity: String, now: Date = Date(), clock: SosClock? = .now(),
                                calendar: Calendar = .current) -> Bool {
        guard activity.hasPrefix(prefix) else {
            check(now: now, clock: clock, calendar: calendar)
            return false
        }
        if load() != nil { lockAgain(now: now, clock: clock, calendar: calendar) }
        return true
    }

    /// The end of a Lock that came back. iOS may also call this for a schedule that was stopped or replaced: then nothing
    /// is listed, or the stored end is still to come.
    static func intervalEnded(_ activity: String, now: Date = Date(), clock: SosClock? = .now(),
                              calendar: Calendar = .current) -> Bool {
        check(now: now, clock: clock, calendar: calendar)
        guard activity.hasPrefix(prefix) else { return false }
        let name = String(activity.dropFirst(prefix.count))
        if var opening = load(), let set = ShieldSet(rawValue: name),
           let item = opening.items.first(where: { $0.name == name && $0.isBack }) {
            // Too early: the shield stays, but only with a schedule that ends it.
            if item.end.timeIntervalSince(now) > 60, isScheduled(activity, until: item.end, now: now) { return true }
            platform.clear(set)
            opening.items.removeAll { $0.name == name }
            opening.items.isEmpty ? clear() : save(opening)
        }
        return true
    }

    /// True when iOS ends this at the right time. A schedule follows the phone's time zone and the stored end doesn't,
    /// so after a flight the schedule is made again. One that is right stays: replacing it could call the end again.
    private static func isScheduled(_ activity: String, until end: Date, now: Date) -> Bool {
        if let planned = platform.end(activity), abs(planned.timeIntervalSince(end)) <= 60 { return true }
        return platform.schedule(activity, min(now, end.addingTimeInterval(-shortestInterval)), end)
    }

    // MARK: - The parent's last word

    /// Unlock and Resume: the phone stays open, also for the rest of this bedtime and of the routines the PIN ended.
    static func parentUnlocked(now: Date = Date(), calendar: Calendar = .current) {
        if awaits(PinUnlock.bedtimeStore) { RuleStore.skipBedtime(from: now, calendar: calendar) }
        if awaits(routines) { RoutineSkip.begin(from: now) }
        endOpening()
    }

    /// A new Lock or Pause: the open time is over, so a bedtime or routine the PIN ended is back too.
    static func parentLocked(now: Date = Date(), calendar: Calendar = .current) {
        let windows = [PinUnlock.bedtimeStore, routines].filter(awaits)
        endOpening()
        for name in windows { _ = startAgain(name, now: now, calendar: calendar) }
    }

    /// A command for the Lock ends the open time. A paused internet that is on is not the Lock's: what is listed here is
    /// its only way out, because the PIN stopped its first 24 hours.
    private static func endOpening() {
        let name = ShieldSet.internet.rawValue
        guard var opening = load() else {
            if defaults?.object(forKey: key) != nil { clearUnreadable() }
            return
        }
        // Its store counts as well: the app may have been stopped between the shield and the note that it is back.
        guard var item = opening.items.first(where: { $0.name == name }), item.isBack || PinUnlock.isShielded(name) else {
            return clear()
        }
        item.isBack = true
        opening.items = [item]
        opening.isOver = true
        save(opening)
        platform.unschedule(allSchedules.filter { $0 != prefix + name })
    }

    /// The end of a paused internet is lost with a record that nobody can read. It gets a new one, or it is lifted.
    private static func clearUnreadable() {
        if PinUnlock.isShielded(ShieldSet.internet.rawValue), !platform.freshEnd(.internet) { platform.clear(.internet) }
        clear()
    }

    /// Pause internet and Resume internet: the parent has decided about the internet, the time goes on for the rest.
    static func parentSetInternet() {
        guard var opening = load() else { return }
        let name = ShieldSet.internet.rawValue
        opening.items.removeAll { $0.name == name }
        // Kept without items while the time runs: the server still waits to hear that it is over.
        opening.items.isEmpty && opening.isOver ? clear() : save(opening)
        platform.unschedule([prefix + name])
    }

    /// Also with the pairing and with a withdrawn consent (`RuleStore.clear`).
    static func clear() {
        guard defaults?.object(forKey: key) != nil else { return }
        defaults?.removeObject(forKey: key)
        platform.unschedule(allSchedules)
    }

    static func load() -> Opening? {
        defaults?.data(forKey: key).flatMap { try? JSONDecoder().decode(Opening.self, from: $0) }
    }

    private static func save(_ opening: Opening) {
        if let data = try? JSONEncoder().encode(opening) { defaults?.set(data, forKey: key) }
    }
}
