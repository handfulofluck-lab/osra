import AppKit
import CoreGraphics

/// Which program the child has in front of them. The menu names only its number; the daemon looks up what it is.
@MainActor
enum FrontApp {
    static let gap: TimeInterval = 5

    static func run(tell: @escaping (pid_t) async -> Void) async {
        while !Task.isCancelled {
            await tell(pid(front: NSWorkspace.shared.frontmostApplication?.processIdentifier, session: session(),
                           isDisplayAsleep: CGDisplayIsAsleep(CGMainDisplayID()) != 0))
            try? await Task.sleep(nanoseconds: UInt64(gap * 1_000_000_000))
        }
    }

    /// 0 while nobody can see the app: another account is on the screen, it is locked, or the display is dark.
    nonisolated static func pid(front: pid_t?, session: [String: Any], isDisplayAsleep: Bool) -> pid_t {
        guard let front, !isDisplayAsleep, session["kCGSSessionOnConsoleKey"] as? Bool == true,
              session["CGSSessionScreenIsLocked"] as? Bool != true else { return 0 }
        return front
    }

    private static func session() -> [String: Any] { CGSessionCopyCurrentDictionary() as? [String: Any] ?? [:] }
}
