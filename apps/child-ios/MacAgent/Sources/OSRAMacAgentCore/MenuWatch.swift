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
        var start: (UInt32) -> Bool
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
        if silence >= Self.startAfter, now.timeIntervalSince(startedAt) >= Self.startAfter {
            startedAt = now
            environment.log("event=menu_started result=\(environment.start(user) ? "ok" : "failed")")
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
                steps.dropLast().forEach { _ = launchctl($0) }
                if launchctl(steps[steps.count - 1]) { return true }
                // macOS may still be ending the old one.
                Thread.sleep(forTimeInterval: 1)
                return launchctl(steps[steps.count - 1])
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

    private static func launchctl(_ arguments: [String]) -> Bool {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        process.arguments = arguments
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return false }
        process.waitUntilExit()
        return process.terminationStatus == 0
    }
}
