import Foundation
import OSRAMacMenuLink

/// Closes the apps that the parent's rules block (roadmap 5.9, step (iv), #628; ADR-0036 rule 3, tier 1).
///
/// The daemon looks at the running programs every two seconds and ends the blocked ones itself, so it works without
/// the menu. The menu only tells the child why. An app that was already open when the block began is asked to quit
/// first, so the child can save their work.
public actor AppGuard {
    public struct Environment {
        var rules: () -> AppRules
        /// The programs of the child's account.
        var running: () -> [AppProcess]
        /// False when the program could not be ended.
        var end: (AppProcess) -> Bool
        var now: () -> Date
        var calendar: () -> Calendar
        var log: (String) -> Void
        /// Today's seconds by identifier, for the daily limits.
        var used: () async -> [String: TimeInterval] = { [:] }
    }

    public static let gap: TimeInterval = 2
    /// A program younger than this was started while it was blocked.
    static let justStarted: TimeInterval = 10
    static let timeToSave: TimeInterval = 20
    static let remembered = 50

    private struct Closing {
        var process: AppProcess
        var deadline: Date
        var isReported = false
    }

    private let environment: Environment
    private var closing: [pid_t: Closing] = [:]
    /// The newest at the end.
    private var closed: [UInt32: [ClosedApp]] = [:]
    private var count = 0

    public init(_ environment: Environment) { self.environment = environment }

    public func run() async {
        while !Task.isCancelled {
            await look()
            try? await Task.sleep(nanoseconds: UInt64(Self.gap * 1_000_000_000))
        }
    }

    /// The app closed next after that number in this account, for the menu to explain: a routine can close several at
    /// once. The last one when there is no newer one, or when the menu has no number yet.
    public func closedApp(of user: UInt32, after number: Int = -1) -> ClosedApp {
        guard let apps = closed[user], let last = apps.last else { return .none }
        // The daemon was restarted since, and counts from one.
        if number > last.number { return apps[0] }
        return number < 0 ? last : apps.first { $0.number > number } ?? last
    }

    func look() async {
        let used = await environment.used()
        let now = environment.now()
        let rules = environment.rules()
        let calendar = environment.calendar()
        var next: [pid_t: Closing] = [:]
        for process in environment.running() {
            guard let reason = rules.reason(for: process.identifiers, at: now, calendar: calendar,
                                            used: used) else { continue }
            var item: Closing
            // The time to save is given once for each start of a program, whatever else is read about it later.
            if let current = closing[process.pid], current.process.startedAt == process.startedAt {
                item = current
                item.process = process
            } else {
                let isNew = now.timeIntervalSince(process.startedAt) < Self.justStarted
                item = Closing(process: process, deadline: isNew ? now : now + Self.timeToSave)
                count += 1
                let app = ClosedApp(number: count, pid: process.pid, name: process.name,
                                    routine: reason.routine, until: reason.until, wasOpen: !isNew,
                                    isLimit: reason.isLimit)
                closed[process.user] = (closed[process.user] ?? []).suffix(Self.remembered - 1) + [app]
                environment.log("event=app_blocked was_open=\(!isNew)")
            }
            if now >= item.deadline, !environment.end(process), !item.isReported {
                item.isReported = true
                environment.log("event=app_not_closed")
            }
            next[process.pid] = item
        }
        closing = next
    }
}

extension AppGuard.Environment {
    public static func live(usage: AppUsage? = nil,
                            log: @escaping (String) -> Void = AgentLog.write) -> AppGuard.Environment {
        let processes = AppProcesses()
        return AppGuard.Environment(
            rules: { AppRules.stored() },
            running: {
                let child = MacAgentState.childUser()
                return processes.running { ChildAccount.isChild(user: $0, named: child) }
            },
            end: { AppProcesses.end($0) },
            now: { Date() },
            calendar: { .autoupdatingCurrent },
            log: log,
            used: { await usage?.usedToday() ?? [:] }
        )
    }
}
