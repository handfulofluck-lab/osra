import Foundation

/// Why the child's screen is covered, or that it is not.
public struct ScreenNotice: Equatable, Sendable {
    public enum Reason: String, CaseIterable, Sendable {
        case open
        /// The parent pressed Lock.
        case locked
        case bedtime
    }

    public var reason: Reason
    /// "07:00" for a bedtime; empty when the end is the parent's to decide.
    public var until: String

    public init(_ reason: Reason, until: String = "") {
        self.reason = reason
        self.until = until
    }

    public static let open = ScreenNotice(.open)
}

/// Everything the menu can ask of the daemon.
@objc public protocol MenuService: SosService {
    /// The menu says what covers the screen right now and hears what should. The report is the only proof the daemon
    /// has that a Lock reached the child, so it must be read from the windows and never from what was asked for.
    func screen(showing: String, reply: @escaping (String, String) -> Void)
}
