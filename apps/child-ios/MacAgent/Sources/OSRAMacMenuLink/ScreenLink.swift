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

/// An app that was closed in the child's account, and why.
public struct ClosedApp: Equatable, Sendable {
    /// Rises with every closed app; 0 when none was closed.
    public var number: Int
    public var pid: Int32
    public var name: String
    /// The routine that blocks it and when that ends; empty when the parent blocked the app itself.
    public var routine: String
    public var until: String
    /// It was open when the block began, so it closes only after a few seconds.
    public var wasOpen: Bool
    /// Its time for today is used up.
    public var isLimit: Bool

    public init(number: Int, pid: Int32, name: String, routine: String = "", until: String = "",
                wasOpen: Bool = false, isLimit: Bool = false) {
        self.number = number
        self.pid = pid
        self.name = name
        self.routine = routine
        self.until = until
        self.wasOpen = wasOpen
        self.isLimit = isLimit
    }

    public static let none = ClosedApp(number: 0, pid: 0, name: "")
}

/// Everything the menu can ask of the daemon.
@objc public protocol MenuService: SosService {
    /// The menu says what covers the screen right now and hears what should. The report is the only proof the daemon
    /// has that a Lock reached the child, so it must be read from the windows and never from what was asked for.
    func screen(showing: String, reply: @escaping (String, String) -> Void)
    /// The app closed next after that number, or the last one when there is none.
    func closedApp(after number: Int, reply: @escaping (Int, Int32, String, String, String, Bool, Bool) -> Void)
    /// The number of the program in front, or 0. The daemon looks up what it is, and only counts it for this account.
    func inFront(pid: Int32, reply: @escaping () -> Void)
    /// True only when the child's account is known and the one asking is another.
    func isOtherAccount(reply: @escaping (Bool) -> Void)
    /// Both answer with a `PairingState` as JSON.
    func pairing(reply: @escaping (Data) -> Void)
    func pair(code: String, childUser: String, reply: @escaping (Data) -> Void)
}
