import Foundation
import SystemConfiguration

/// Keeps the OSRA menu running in the child's session (roadmap 5.9, #628). It covers the screen, explains and tells the
/// daemon which program is in front.
///
/// macOS starts the menu at login and again when it ends (`launchd/com.osratech.agent.menu.plist`). This notices one
/// that no longer answers, starts it anew, and lets the report to the parent say so.
public actor MenuWatch {
    public static let label = "com.osratech.agent.menu"
    static let plist = "/Library/LaunchAgents/com.osratech.agent.menu.plist"

    public struct Environment {
        /// The child's account when it is the one on the screen.
        var childOnScreen: () -> UInt32?
        /// Starts the menu in that account; false when macOS refused.
        var start: (UInt32) async -> Bool
        var now: () -> Date
        var log: (String) -> Void
    }

    static let gap: TimeInterval = 5
    static let startAfter: TimeInterval = 30
    static let reportAfter: TimeInterval = 120

    private let environment: Environment
    private var watched: UInt32?
    private var lastLook: Date?
    /// The last word of the menu, or the moment from which one is expected.
    private var heardAt = Date.distantPast
    private var startedAt = Date.distantPast
    /// A start that macOS hasn't finished. Nobody waits for it, so the menu's words and the report go on.
    private(set) var starting: Task<Void, Never>?
    public private(set) var isSilent = false

    public init(_ environment: Environment) { self.environment = environment }

    /// What `launchctl` is asked to start the menu anew. It is always loaded again from `plist`, and that starts it.
    /// Only the last step has to succeed.
    static func startSteps(for user: UInt32) -> [[String]] {
        [["enable", "gui/\(user)/\(label)"], ["bootout", "gui/\(user)/\(label)"], ["bootstrap", "gui/\(user)", plist]]
    }

    public func run() async {
        while !Task.isCancelled {
            look()
            try? await Task.sleep(nanoseconds: UInt64(Self.gap * 1_000_000_000))
        }
    }

    public func heard(from user: UInt32) {
        guard user == watched else { return }
        heardAt = environment.now()
        if isSilent { environment.log("event=menu_answers") }
        isSilent = false
    }

    func look() {
        let now = environment.now()
        let user = environment.childOnScreen()
        // After a sleep, a login or a change of account the menu gets its time from the beginning.
        let isNew = user != watched || lastLook.map { now < $0 || now.timeIntervalSince($0) > 3 * Self.gap } ?? true
        lastLook = now
        if isNew {
            watched = user
            heardAt = now
            startedAt = .distantPast
        }
        guard let user else {
            isSilent = false
            return
        }
        let silence = now.timeIntervalSince(heardAt)
        if silence >= Self.reportAfter, !isSilent {
            isSilent = true
            environment.log("event=menu_silent")
        }
        if starting == nil, silence >= Self.startAfter, now.timeIntervalSince(startedAt) >= Self.startAfter {
            startedAt = now
            starting = Task {
                let isStarted = await environment.start(user)
                environment.log("event=menu_started result=\(isStarted ? "ok" : "failed")")
                starting = nil
            }
        }
    }
}

extension MenuWatch.Environment {
    public static func live(log: @escaping (String) -> Void = AgentLog.write) -> MenuWatch.Environment {
        MenuWatch.Environment(
            // The test bed's build has no menu to start.
            childOnScreen: { FileManager.default.fileExists(atPath: MenuWatch.plist) ? childAtTheScreen() : nil },
            start: { user in
                let steps = MenuWatch.startSteps(for: user)
                for step in steps.dropLast() { _ = await launchctl(step) }
                if await launchctl(steps[steps.count - 1]) { return true }
                // macOS may still be ending the old one.
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                return await launchctl(steps[steps.count - 1])
            },
            now: { Date() },
            log: log
        )
    }

    /// The child's account when it is the one on the screen, whether or not a menu is installed.
    static func childAtTheScreen() -> UInt32? {
        var user: uid_t = 0
        guard let name = SCDynamicStoreCopyConsoleUser(nil, &user, nil) as String?, name != "loginwindow",
              ChildAccount.isChild(user: user, named: MacAgentState.childUser()) else { return nil }
        return user
    }

    /// False when it fails, or when it hasn't ended after `limit` seconds and is ended here.
    static func launchctl(_ arguments: [String], program: String = "/bin/launchctl", limit: TimeInterval = 10) async -> Bool {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: program)
        process.arguments = arguments
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        return await withCheckedContinuation { answer in
            process.terminationHandler = { answer.resume(returning: $0.terminationReason == .exit && $0.terminationStatus == 0) }
            guard (try? process.run()) != nil else {
                process.terminationHandler = nil
                answer.resume(returning: false)
                return
            }
            DispatchQueue.global().asyncAfter(deadline: .now() + limit) {
                if process.isRunning { kill(process.processIdentifier, SIGKILL) }
            }
        }
    }
}
