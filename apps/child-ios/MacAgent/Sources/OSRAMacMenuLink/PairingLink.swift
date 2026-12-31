import Foundation

/// What the pairing window shows. The daemon decides it. It holds nothing about the family.
public struct PairingState: Codable, Equatable, Sendable {
    public enum Phase: String, Codable, CaseIterable, Sendable {
        case notPaired
        /// The code is being claimed, or the parent has not answered on the phone yet.
        case waiting
        case paired
    }

    /// Why the last try ended without a pairing.
    public enum Problem: String, Codable, CaseIterable, Sendable {
        case wrongCode, codeInUse, declined, expired, noConsent, failed
    }

    /// An account of this Mac that a person can use.
    public struct Account: Codable, Equatable, Hashable, Sendable {
        public var name: String
        public var fullName: String
        public var isAdministrator: Bool

        public init(name: String, fullName: String, isAdministrator: Bool) {
            self.name = name
            self.fullName = fullName
            self.isAdministrator = isAdministrator
        }
    }

    public var phase: Phase
    public var problem: Problem?
    public var accounts: [Account]
    /// The account that is most likely the child's; nil when the parent has to choose.
    public var likelyChild: String?
    /// `notPaired` beyond doubt: only then does the menu leave the SOS out. Nil from a daemon that does not say it.
    public var isCertain: Bool?

    public init(_ phase: Phase, problem: Problem? = nil, accounts: [Account] = [], likelyChild: String? = nil,
                isCertain: Bool? = nil) {
        self.phase = phase
        self.problem = problem
        self.accounts = accounts
        self.likelyChild = likelyChild
        self.isCertain = isCertain
    }
}

public enum PairingCode {
    public static let length = 6

    /// What was typed, with the digits 0 to 9. Nil when it cannot become a code: another character, or too many.
    /// Arabic and Urdu keyboards have digits of their own (#771).
    public static func digits(_ typed: String) -> String? {
        var digits = ""
        for scalar in typed.unicodeScalars {
            switch scalar.value {
            case 0x30...0x39: digits.append(Character(scalar))
            case 0x660...0x669: digits.append(String(scalar.value - 0x660))
            case 0x6F0...0x6F9: digits.append(String(scalar.value - 0x6F0))
            default: return nil
            }
        }
        return digits.count <= length ? digits : nil
    }
}
