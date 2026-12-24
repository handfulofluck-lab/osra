import Foundation

/// How far the last rule refresh got, in the app group: fixed names, each with its time. It holds no rule, app or
/// website, and it is never sent; a tester reads it from the phone's preferences when the log shows nothing.
enum RefreshTrace {
    enum Stage: String, CaseIterable {
        case rulesStored = "rules_stored"
        case applyStarted = "apply_started"
        case permissionApproved = "permission_approved"
        case permissionDenied = "permission_denied"
        case permissionUndetermined = "permission_undetermined"
        case appsApplied = "apps_applied"
        case groupsApplied = "groups_applied"
        case webFilterApplied = "web_filter_applied"
        case permissionCheckPassed = "permission_check_passed"
        case schedulesApplied = "schedules_applied"
        case dailyFilesWritten = "daily_files_written"
        /// Read back from the app's own view of the group folder, which a tool on a computer may see differently.
        case dailyFilesSeen = "daily_files_seen"
        case dailyFilesMissing = "daily_files_missing"
        /// The group folder the app was given also holds the group's preferences file.
        case groupFolderHasPreferences = "group_folder_has_preferences"
        case applyFinished = "apply_finished"
        case applyRefused = "apply_refused"
        case applyStalled = "apply_stalled"
        case earlierApplyRunning = "earlier_apply_running"
    }

    static let key = "rules.lastRefresh"
    private static let lock = NSLock()
    private static var defaults: UserDefaults? { UserDefaults(suiteName: AgentIdentityStore.suiteName) }

    /// A new refresh starts a new trace.
    static func begin(at now: Date = Date()) {
        lock.lock()
        defer { lock.unlock() }
        defaults?.set([Stage.rulesStored.rawValue: now], forKey: key)
    }

    static func note(_ stage: Stage, at now: Date = Date()) {
        lock.lock()
        defer { lock.unlock() }
        var trace = defaults?.dictionary(forKey: key) ?? [:]
        trace[stage.rawValue] = now
        defaults?.set(trace, forKey: key)
    }

    static func stages() -> Set<String> { Set((defaults?.dictionary(forKey: key) ?? [:]).keys) }
}

/// Runs one apply at a time on a thread of its own, so a call into iOS that never returns is noticed. It can't be
/// stopped from outside. A second apply waits for it and is not started beside it: the older rules could be written last.
public final class ApplyRunner: @unchecked Sendable {
    enum Failure: Error, Equatable { case stalled, earlierApplyRunning }

    public static let shared = ApplyRunner()
    /// Leaves a woken drain time for its requests (`CommandDrainer.wakeDeadlineSeconds`).
    public static let longestApplySeconds: Double = 10

    private let lock = NSLock()
    private var running = false
    private var stalled = false
    private var lateEndTold = false

    /// `endedLate` is called when an apply that was given up on returns after all, once per runner: if every apply
    /// ended late, the app would refresh without a pause and overwrite its own trace.
    func run(within seconds: Double = longestApplySeconds, endedLate: @escaping () -> Void,
             _ work: @escaping () throws -> Void) async throws {
        let deadline = Date().addingTimeInterval(seconds)
        while !claim() {
            guard !isStalled(), Date() < deadline else { throw Failure.earlierApplyRunning }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        let result: Result<Void, Error> = await withCheckedContinuation { continuation in
            let answer = OneAnswer(continuation)
            DispatchQueue.global(qos: .userInitiated).async {
                let result = Result { try work() }
                self.set(running: false, stalled: false)
                if !answer.give(result), self.isFirstLateEnd() { endedLate() }
            }
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + seconds) {
                if answer.give(.failure(Failure.stalled)) { self.noteStall() }
            }
        }
        try result.get()
    }

    private func claim() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard !running else { return false }
        running = true
        return true
    }

    private func set(running: Bool, stalled: Bool) {
        lock.lock()
        defer { lock.unlock() }
        self.running = running
        self.stalled = stalled
    }

    /// Nothing is stalled if it has ended in the meantime.
    private func noteStall() {
        lock.lock()
        defer { lock.unlock() }
        stalled = running
    }

    private func isFirstLateEnd() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        defer { lateEndTold = true }
        return !lateEndTold
    }

    private func isStalled() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return stalled
    }

    private final class OneAnswer: @unchecked Sendable {
        private let lock = NSLock()
        private var continuation: CheckedContinuation<Result<Void, Error>, Never>?

        init(_ continuation: CheckedContinuation<Result<Void, Error>, Never>) { self.continuation = continuation }

        /// False when the other side answered first.
        func give(_ result: Result<Void, Error>) -> Bool {
            lock.lock()
            let waiting = continuation
            continuation = nil
            lock.unlock()
            waiting?.resume(returning: result)
            return waiting != nil
        }
    }
}
