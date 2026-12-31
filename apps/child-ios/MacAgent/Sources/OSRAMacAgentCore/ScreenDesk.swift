import FamilyShieldAgent
import Foundation
import OSRAMacMenuLink

/// The parent's Lock, kept on disk so a restart does not lift it.
public struct ScreenLock: Codable, Equatable {
    public var lockedAt: Date
    /// The child's screen was covered. Until then the server offers the same command again.
    public var confirmed = false

    /// The longest a Lock lasts before it ends by itself: the iPhone's rule (Karim, 27 Nov 2026).
    var end: Date { lockedAt.addingTimeInterval(ShieldSet.failsafeSeconds) }
}

public struct ScreenLockStore {
    public static let defaultURL = URL(fileURLWithPath: "/Library/Application Support/OSRA/screen-lock.json")

    public let url: URL

    public init(url: URL = ScreenLockStore.defaultURL) { self.url = url }

    /// Nil also when the file can't be read: a broken file must never leave a child locked out.
    public func read() -> ScreenLock? {
        (try? Data(contentsOf: url)).flatMap { try? JSONDecoder().decode(ScreenLock.self, from: $0) }
    }

    public func write(_ lock: ScreenLock) throws { try PrivateFile.write(JSONEncoder().encode(lock), to: url) }

    public func clear() throws { try PrivateFile.remove(url) }
}

/// Lock, Unlock and bedtime on the Mac (roadmap 5.9, step (iv), #628).
///
/// The daemon decides; the OSRA menu in the child's session covers the screen and reports every two seconds what is
/// really on it. **Lock is acknowledged only after that report.** With nobody logged in, or no menu running, the
/// command stays unacknowledged ("waiting" for the parent) and the screen is covered when the menu next asks.
///
/// Only the child's account is covered, so a parent can always use their own. School hours and routines are not a
/// lock: a computer may be needed for school, so they come with app blocking.
public actor ScreenDesk: DeviceShielding {
    public struct Environment {
        /// Whether this account is the child's.
        var isChild: (UInt32) -> Bool
        /// The synced bedtime as "HH:MM"; nil or empty when the parent switched it off.
        var bedtime: () -> (start: String?, end: String?)
        var store: ScreenLockStore
        /// Whether the program that reported is still there.
        var isRunning: (pid_t) -> Bool
        var now: () -> Date
        var calendar: () -> Calendar
        var sleep: (TimeInterval) async -> Void
        var log: (String) -> Void
    }

    private struct Report {
        var showing: ScreenNotice.Reason
        var pid: pid_t
        var at: Date
    }

    /// The menu reports every two seconds; one that has been silent this long is gone.
    private static let fresh: TimeInterval = 10
    private static let wait: TimeInterval = 10
    private static let step: TimeInterval = 0.5

    private let environment: Environment
    private var reports: [UInt32: Report] = [:]
    private var lastLogged = ScreenNotice.Reason.open

    public init(_ environment: Environment) { self.environment = environment }

    // MARK: - What the menu asks

    /// `pid` is the program that asks, as macOS names it: its report counts only while it runs.
    public func screen(of user: UInt32, showing: ScreenNotice.Reason, pid: pid_t) -> ScreenNotice {
        guard environment.isChild(user) else { return .open }
        reports[user] = Report(showing: showing, pid: pid, at: environment.now())
        let answer = wanted()
        if showing == answer.reason, showing != lastLogged {
            lastLogged = showing
            environment.log("event=screen_\(showing.rawValue)")
        }
        return answer
    }

    /// The Lock or bedtime that is on. `episode` names it, the same after a restart of the daemon.
    public struct Cover: Equatable, Sendable {
        var episode: String
        /// A menu that still runs said within the last ten seconds that the screen is covered.
        var isShown: Bool
    }

    public func cover() -> Cover? {
        let now = environment.now()
        let reason = wanted().reason
        let episode: String
        switch reason {
        case .open: return nil
        case .locked:
            guard let lock = environment.store.read() else { return nil }
            episode = "lock:\(Int64((lock.lockedAt.timeIntervalSince1970 * 1000).rounded()))"
        case .bedtime: episode = "bedtime:\(bedtimeDay(now))"
        }
        return Cover(episode: episode, isShown: standing(now).contains { $0.showing == reason })
    }

    /// The reports that still say what is on the screen: a cover goes with the program that drew it.
    private func standing(_ now: Date) -> [Report] {
        reports.values.filter { now.timeIntervalSince($0.at) < Self.fresh && environment.isRunning($0.pid) }
    }

    /// The day the bedtime began: after midnight that is yesterday.
    private func bedtimeDay(_ now: Date) -> String {
        let calendar = environment.calendar()
        let time = calendar.dateComponents([.hour, .minute], from: now)
        let start = environment.bedtime().start.flatMap(parseHHMM)
        let isAfterMidnight = start.map { ($0.hour, $0.minute) > (time.hour ?? 0, time.minute ?? 0) } ?? false
        let day = isAfterMidnight ? calendar.date(byAdding: .day, value: -1, to: now) ?? now : now
        let parts = calendar.dateComponents([.year, .month, .day], from: day)
        return "\(parts.year ?? 0)-\(parts.month ?? 0)-\(parts.day ?? 0)"
    }

    func reason() -> ScreenNotice.Reason { wanted().reason }

    /// A Lock that starts later than now was written while the clock was wrong: it starts now, so that it still ends
    /// after 24 hours.
    private func currentLock(at now: Date) -> ScreenLock? {
        guard var lock = environment.store.read() else { return nil }
        if lock.lockedAt > now {
            lock.lockedAt = now
            try? environment.store.write(lock)
        }
        return lock
    }

    private func wanted() -> ScreenNotice {
        let now = environment.now()
        if let lock = currentLock(at: now) {
            if now < lock.end { return ScreenNotice(.locked) }
            try? environment.store.clear()
            environment.log("event=lock_ended reason=time_limit")
        }
        let bedtime = environment.bedtime()
        // Equal times mean no bedtime; `RoutineWindow` would read them as the whole day.
        guard let startText = bedtime.start, let endText = bedtime.end,
              let start = parseHHMM(startText), let end = parseHHMM(endText), start != end else { return .open }
        let window = RoutineWindow(startHour: start.hour, startMinute: start.minute,
                                   endHour: end.hour, endMinute: end.minute)
        return window.contains(now, calendar: environment.calendar()) ? ScreenNotice(.bedtime, until: endText) : .open
    }

    // MARK: - The parent's commands

    /// The cover hides the whole screen, so `blockAllWebContent` changes nothing on a Mac.
    public func shield(_ set: ShieldSet, blockAllWebContent: Bool) async -> ShieldOutcome {
        guard set == .lock else { return .failed("shield_unavailable") }
        let asked = environment.now()
        do {
            // The same unconfirmed command, offered again, must not move the 24-hour end; a new Lock does.
            let current = currentLock(at: asked)
            let isOfferedAgain = current.map { !$0.confirmed && asked < $0.end } ?? false
            if !isOfferedAgain { try environment.store.write(ScreenLock(lockedAt: asked)) }
        } catch {
            environment.log("event=lock_failed reason=write")
            return .failed("lock_not_written")
        }
        let covered = await until { $0.contains { $0.showing == .locked && $0.at >= asked } }
        guard covered, var lock = environment.store.read() else {
            environment.log("event=lock_pending")
            return .pending
        }
        lock.confirmed = true
        try? environment.store.write(lock)
        environment.log("event=lock_applied")
        return .applied
    }

    public func unshield(_ set: ShieldSet) async -> ShieldOutcome {
        guard set == .lock else { return .failed("shield_unavailable") }
        do {
            try environment.store.clear()
        } catch {
            environment.log("event=unlock_failed reason=write")
            return .failed("shield_still_applied")
        }
        // With no menu running nothing is covered, so there is nothing to wait for.
        let lifted = await until { !$0.contains { $0.showing == .locked } }
        environment.log(lifted ? "event=unlock_applied" : "event=unlock_pending")
        return lifted ? .cleared : .pending
    }

    /// Whether the menus' standing reports satisfy `done` within the wait.
    private func until(_ done: ([Report]) -> Bool) async -> Bool {
        var waited: TimeInterval = 0
        while true {
            if done(standing(environment.now())) { return true }
            guard waited < Self.wait else { return false }
            await environment.sleep(Self.step)
            waited += Self.step
        }
    }
}

extension ScreenDesk.Environment {
    public static func live(log: @escaping (String) -> Void = AgentLog.write) -> ScreenDesk.Environment {
        ScreenDesk.Environment(
            isChild: { ChildAccount.isChild(user: $0, named: MacAgentState.childUser()) },
            bedtime: { (RuleStore.bedtimeStart(), RuleStore.bedtimeEnd()) },
            store: ScreenLockStore(),
            isRunning: { AppProcesses.owner(of: $0) != nil },
            now: { Date() },
            calendar: { .autoupdatingCurrent },
            sleep: { try? await Task.sleep(nanoseconds: UInt64($0 * 1_000_000_000)) },
            log: log
        )
    }
}

/// Lock goes to the screen, Pause internet to the filter.
struct MacShield: DeviceShielding {
    let screen: DeviceShielding
    let internet: DeviceShielding

    func shield(_ set: ShieldSet, blockAllWebContent: Bool) async -> ShieldOutcome {
        await part(set).shield(set, blockAllWebContent: blockAllWebContent)
    }
    func unshield(_ set: ShieldSet) async -> ShieldOutcome { await part(set).unshield(set) }

    private func part(_ set: ShieldSet) -> DeviceShielding {
        switch set {
        case .lock: return screen
        case .internet: return internet
        }
    }
}
