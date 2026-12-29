import Foundation
import Security

/// What the menu shows about the last SOS. The daemon decides it; the menu only draws it.
public struct SosStatus: Equatable, Sendable {
    public enum Phase: String, CaseIterable, Sendable {
        case idle
        /// The seconds in which the child can still cancel.
        case counting
        case sending
        /// Saved on this Mac, no answer from the server yet. The daemon keeps trying.
        case waiting
        /// The server stored the alert. It says nothing about a parent having seen it.
        case sent
        /// The server refused it, or this Mac belongs to no family.
        case refused
        /// Not delivered within 24 hours.
        case expired
    }

    public var phase: Phase
    /// Only meaningful while counting.
    public var secondsLeft: Int

    public init(_ phase: Phase, secondsLeft: Int = 0) {
        self.phase = phase
        self.secondsLeft = secondsLeft
    }

    public static let idle = SosStatus(.idle)
}

/// The four things the menu can ask of the daemon. Every answer is the status afterwards: a phase's raw value and
/// the seconds left. Nothing about the family, the pairing or another account on this Mac crosses this line.
@objc public protocol SosService {
    func press(reply: @escaping (String, Int) -> Void)
    func cancel(reply: @escaping (String, Int) -> Void)
    func status(reply: @escaping (String, Int) -> Void)
    func close(reply: @escaping (String, Int) -> Void)
}

public enum SosLink {
    /// Registered by the launch daemon (`launchd/com.osratech.agent.plist`), so only root can answer to it.
    public static let machService = "com.osratech.agent.sos"
    public static let menuIdentifier = "com.osratech.agent.host"

    public static func interface() -> NSXPCInterface { NSXPCInterface(with: MenuService.self) }

    /// Who may ask the daemon: the OSRA app signed by the same team as the daemon itself.
    public static func requirement(team: String) -> String {
        "anchor apple generic and identifier \"\(menuIdentifier)\" and certificate leaf[subject.OU] = \"\(team)\""
    }

    /// The team that signed the running program; nil for a build without a team (CI, or built on the test Mac).
    public static func ownTeam() -> String? {
        var code: SecCode?
        guard SecCodeCopySelf([], &code) == errSecSuccess, let code else { return nil }
        var onDisk: SecStaticCode?
        guard SecCodeCopyStaticCode(code, [], &onDisk) == errSecSuccess, let onDisk else { return nil }
        var info: CFDictionary?
        guard SecCodeCopySigningInformation(onDisk, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess
        else { return nil }
        return (info as? [String: Any])?[kSecCodeInfoTeamIdentifier as String] as? String
    }
}
