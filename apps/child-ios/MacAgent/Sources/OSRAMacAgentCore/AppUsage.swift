import FamilyShieldAgent
import Foundation

/// The minutes of one stretch of a day, as the server takes them (`usageWindows`, #1729). It carries its own id, so a
/// window that is sent twice counts once.
struct UsageWindow: Codable, Equatable {
    var id: String
    /// "2027-01-01", the day on this Mac. A window never reaches over midnight.
    var day: String
    var startedAt: Date
    var endedAt: Date
    var minutes: [String: Int]
    /// How often the server refused this window by itself.
    var refusals = 0

    var json: [String: Any] {
        let time = ISO8601DateFormatter()
        let apps = minutes.sorted { ($1.value, $0.key) < ($0.value, $1.key) }.prefix(AppUsage.maximumApps)
        return ["windowId": id, "childLocalDate": day,
                "startedAt": time.string(from: startedAt), "endedAt": time.string(from: endedAt),
                "totalMinutes": min(1440, apps.reduce(0) { $0 + $1.value }),
                "appUsage": apps.map { ["packageId": $0.key, "minutes": min(1440, $0.value)] as [String: Any] }]
    }
}

/// How long the child used which app (roadmap 5.9, step (iv), #628): for the parent's report and for the daily limits.
///
/// Only the child's session knows which app is in front, so the OSRA menu names that program every few seconds. The
/// daemon looks up itself what the program is, adds the time, and keeps the count on disk. Only an app's identifier and
/// whole minutes leave this Mac: never a window's title, a document or a time of day for one app.
public actor AppUsage {
    public struct State: Codable, Equatable {
        struct Open: Codable, Equatable {
            var day: String
            var startedAt: Date
            var endedAt: Date
            var seconds: [String: TimeInterval] = [:]
        }

        /// The pairing the count belongs to; nil until something is sent.
        var deviceId: String?
        /// Seconds by day and by every identifier of an app, in lower case. The limits read it.
        var used: [String: [String: TimeInterval]] = [:]
        var open: Open?
        /// Finished windows that the server has not confirmed.
        var waiting: [UsageWindow] = []
    }

    public struct Environment {
        /// False without a pairing, or when the family withdrew its consent: then nothing is counted or kept.
        var isAllowed: () -> Bool
        var isChild: (UInt32) -> Bool
        /// The program, when it runs in that account and is an app that counts.
        var app: (pid_t, UInt32) -> AppProcess?
        var store: AppUsageStore
        var now: () -> Date
        var timeZone: () -> TimeZone
        var log: (String) -> Void
    }

    /// The menu speaks every 5 seconds. A longer silence is a sleeping Mac or no menu, and is never counted.
    static let longestGap: TimeInterval = 15
    static let saveEvery: TimeInterval = 30
    /// The server's limits: windows in one upload, apps in one window, and an age of 30 days.
    static let maximumWindows = 14
    static let maximumApps = 300
    /// A window refused this often is let go.
    static let maximumRefusals = 3
    static let longestKept: TimeInterval = 29 * 24 * 60 * 60

    private let environment: Environment
    private var state: State
    private var lastHeard: [UInt32: Date] = [:]
    private var savedAt: Date?

    public init(_ environment: Environment) {
        self.environment = environment
        state = environment.store.read() ?? State()
    }

    // MARK: - Counting

    /// The program in front in this account; 0 while nobody can see the screen.
    public func inFront(pid: pid_t, user: UInt32) {
        guard environment.isAllowed() else { return forget() }
        let now = environment.now()
        let before = lastHeard.updateValue(now, forKey: user)
        guard pid > 0, let before, before < now, now.timeIntervalSince(before) <= Self.longestGap,
              environment.isChild(user), let app = environment.app(pid, user) else { return }

        let day = dayText(now)
        if let open = state.open, open.day != day { finishOpen(keepingRest: false) }
        // The few seconds before midnight are left out, so a window never holds two days.
        let start = max(before, calendar.startOfDay(for: now))
        let elapsed = now.timeIntervalSince(start)
        var open = state.open ?? State.Open(day: day, startedAt: start, endedAt: now)
        open.startedAt = min(open.startedAt, start)
        open.endedAt = now
        if let name = app.reportedIdentifier { open.seconds[name, default: 0] += elapsed }
        state.open = open
        for identifier in Set(app.identifiers.map { $0.lowercased() }) {
            state.used[day, default: [:]][identifier, default: 0] += elapsed
        }
        if savedAt.map({ now.timeIntervalSince($0) >= Self.saveEvery || now < $0 }) ?? true { save() }
    }

    /// Today's seconds by identifier, in lower case.
    public func usedToday() -> [String: TimeInterval] {
        environment.isAllowed() ? state.used[dayText(environment.now())] ?? [:] : [:]
    }

    // MARK: - Sending

    /// The next windows for the server. The same ones come back until `sent` names them.
    func toSend(deviceId: String) -> [UsageWindow] {
        guard environment.isAllowed() else {
            forget()
            return []
        }
        if let owner = state.deviceId, owner != deviceId { state = State() }
        state.deviceId = deviceId
        let now = environment.now()
        if let open = state.open, open.day != dayText(now) { finishOpen(keepingRest: false) }
        // While the server can't be reached the open window grows, so a month offline is about 30 windows.
        if state.waiting.allSatisfy({ $0.refusals > 0 }) { finishOpen(keepingRest: true) }
        // The server refuses the whole upload for one window that is too old or in the future.
        state.waiting.removeAll { $0.startedAt < now - Self.longestKept || $0.endedAt > now + 24 * 60 * 60 }
        let days = Set((-3...3).map { dayText(now + TimeInterval($0) * 24 * 60 * 60) })
        state.used = state.used.filter { days.contains($0.key) }
        save()
        return Array(state.waiting.filter { $0.endedAt <= now }.prefix(Self.maximumWindows))
    }

    func sent(_ windows: [UsageWindow]) {
        let done = Set(windows.map(\.id))
        state.waiting.removeAll { done.contains($0.id) }
        save()
    }

    func refused(_ window: UsageWindow) {
        guard let index = state.waiting.firstIndex(where: { $0.id == window.id }) else { return }
        state.waiting[index].refusals += 1
        if state.waiting[index].refusals >= Self.maximumRefusals {
            state.waiting.remove(at: index)
            environment.log("event=usage_dropped reason=refused")
        }
        save()
    }

    // MARK: - Keeping

    /// Turns the open window into whole minutes. What is left over goes into the next one of the same day.
    private func finishOpen(keepingRest: Bool) {
        guard let open = state.open else { return }
        let minutes = open.seconds.mapValues { Int($0 / 60) }.filter { $0.value > 0 }
        if minutes.isEmpty {
            if !keepingRest { state.open = nil }
            return
        }
        state.waiting.append(UsageWindow(id: UUID().uuidString, day: open.day, startedAt: open.startedAt,
                                         endedAt: open.endedAt, minutes: minutes))
        guard keepingRest else { return state.open = nil }
        let rest = open.seconds.mapValues { $0.truncatingRemainder(dividingBy: 60) }.filter { $0.value > 0 }
        state.open = State.Open(day: open.day, startedAt: open.endedAt, endedAt: open.endedAt, seconds: rest)
    }

    /// Without a pairing nobody may call for days, so the file isn't left to the next call.
    func forgetUnlessAllowed() {
        if !environment.isAllowed() { forget() }
    }

    private func forget() {
        lastHeard = [:]
        savedAt = nil
        state = State()
        try? environment.store.clear()
    }

    private func save() {
        savedAt = environment.now()
        do { try environment.store.write(state) } catch { environment.log("event=usage_save_failed") }
    }

    /// The Gregorian calendar whatever the Mac shows: the server's dates are.
    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = environment.timeZone()
        return calendar
    }

    private func dayText(_ date: Date) -> String {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }
}

/// The count on disk, for root only.
public struct AppUsageStore {
    public static let defaultURL = URL(fileURLWithPath: "/Library/Application Support/OSRA/app-usage.json")

    public let url: URL

    public init(url: URL = AppUsageStore.defaultURL) { self.url = url }

    func read() -> AppUsage.State? {
        (try? Data(contentsOf: url)).flatMap { try? JSONDecoder().decode(AppUsage.State.self, from: $0) }
    }

    func write(_ state: AppUsage.State) throws { try PrivateFile.write(JSONEncoder().encode(state), to: url) }

    func clear() throws { try PrivateFile.remove(url) }
}

extension AppUsage.Environment {
    public static func live(log: @escaping (String) -> Void = AgentLog.write) -> AppUsage.Environment {
        var last: AppProcess?
        return AppUsage.Environment(
            isAllowed: { AgentIdentityStore.holdsPairingIds && RuleStore.syncedAt() != nil },
            isChild: { ChildAccount.isChild(user: $0, named: MacAgentState.childUser()) },
            app: { pid, user in
                last = AppProcesses.process(pid: pid, last: last)
                guard let app = last, app.user == user, !app.identifiers.isEmpty,
                      !app.identifiers.contains(where: { $0.lowercased().hasPrefix("com.osratech.") }) else { return nil }
                return app
            },
            store: AppUsageStore(),
            now: { Date() },
            timeZone: { .autoupdatingCurrent },
            log: log
        )
    }
}
