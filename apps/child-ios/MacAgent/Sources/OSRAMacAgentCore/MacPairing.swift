import Darwin
import FamilyShieldAgent
import Foundation
import OSRAMacMenuLink

/// One pairing, from the code to the stored identity. The command line and the pairing window both use it.
enum MacPairing {
    struct Failure: Error, Equatable {
        /// A fixed word, never the server's own text.
        var word: String
    }

    /// `code`: six digits. `childUser`: an account that exists on this Mac, or nil when nobody named one.
    /// `willWait` runs just before the server is asked and the parent's Allow is waited for.
    static func run(code: String, childUser: String?, deviceName: String? = nil,
                    willWait: () -> Void = {}) async -> Failure? {
        // Before the code is spent: a keychain that refuses the daemon would leave the server with a device
        // this Mac cannot be.
        guard SystemKeychainSecretStore().selfTest() else { return Failure(word: "keychain_unavailable") }
        willWait()
        let report = MacCapabilityReport(childAccount: childUser.map(ChildAccount.kind(ofUser:)))
        let identity: AgentIdentity
        do {
            identity = try await PairingClient().claim(baseURL: MacAgentServer.builtIn, code: code,
                                                       deviceName: deviceName ?? MacDevice.computerName(),
                                                       device: MacDevice.claimDevice(report: report))
        } catch {
            return Failure(word: AgentCLI.word(for: error))
        }
        // Nothing is stored, and nothing says "paired", until the server has accepted this Mac's signature.
        switch await AgentCLI.proveWithRetries(identity) {
        case .accepted: break
        case .refused(let reason): return Failure(word: "secret_refused \(reason)")
        case .clockSkew: return Failure(word: "secret_unverified clock_skew")
        case .inconclusive(let status): return Failure(word: "secret_unverified status_\(status)")
        }
        guard AgentIdentityStore.saveNewPairing(identity) else { return Failure(word: "store_failed") }
        MacAgentState.setRulesVersion(nil)
        MacAgentState.setChildUser(childUser)
        return nil
    }
}

/// The daemon's side of the pairing window: it pairs a Mac that belongs to no family, once at a time. A Mac that is
/// paired stays so whatever the window asks; only the parent's app or an administrator's command ends a pairing.
public actor PairingDesk {
    public struct Dependencies {
        var isPaired: () -> Bool
        /// No secret of a pairing either, and the keychain could be read.
        var isSurelyFree: () -> Bool
        var accounts: () -> [(id: uid_t, account: PairingState.Account)]
        var pair: (_ code: String, _ childUser: String) async -> MacPairing.Failure?
        var log: (String) -> Void
    }

    private let deps: Dependencies
    private var isWaiting = false
    private var problem: PairingState.Problem?

    public init(_ deps: Dependencies) { self.deps = deps }

    func state(for user: uid_t) -> PairingState {
        if isWaiting { return PairingState(.waiting) }
        if deps.isPaired() {
            problem = nil
            return PairingState(.paired)
        }
        let accounts = deps.accounts()
        return PairingState(.notPaired, problem: problem, accounts: accounts.map(\.account),
                            likelyChild: Self.likelyChild(accounts, asking: user), isCertain: deps.isSurelyFree())
    }

    /// Answers at once; the window asks again for the outcome.
    func pair(code typed: String, childUser: String, by user: uid_t) -> PairingState {
        guard !isWaiting, !deps.isPaired() else { return state(for: user) }
        guard let code = PairingCode.digits(typed), code.count == PairingCode.length else {
            problem = .wrongCode
            return state(for: user)
        }
        guard deps.accounts().contains(where: { $0.account.name == childUser }) else {
            problem = .failed
            return state(for: user)
        }
        isWaiting = true
        problem = nil
        Task { await finish(code: code, childUser: childUser) }
        return state(for: user)
    }

    private func finish(code: String, childUser: String) async {
        let failure = await deps.pair(code, childUser)
        problem = failure.map { Self.problem(for: $0.word) }
        isWaiting = false
        deps.log(failure.map { "event=pairing_failed reason=\($0.word)" } ?? "event=paired_in_window")
    }

    static func problem(for word: String) -> PairingState.Problem {
        switch word {
        case "invalid_code", "code_unknown_or_expired": return .wrongCode
        case "code_in_use": return .codeInUse
        case "denied_by_parent": return .declined
        case "code_expired": return .expired
        case "consent_required": return .noConsent
        default: return .failed
        }
    }

    /// The standard account that asks, or the only standard one there is.
    static func likelyChild(_ accounts: [(id: uid_t, account: PairingState.Account)], asking user: uid_t) -> String? {
        let standard = accounts.filter { !$0.account.isAdministrator }
        return (standard.first { $0.id == user } ?? (standard.count == 1 ? standard.first : nil))?.account.name
    }
}

extension PairingDesk.Dependencies {
    public static func live(log: @escaping (String) -> Void = AgentLog.write) -> PairingDesk.Dependencies {
        PairingDesk.Dependencies(
            // The ids and not the secret: a keychain that is unreadable for a moment must not open a paired Mac.
            isPaired: { AgentIdentityStore.holdsPairingIds },
            isSurelyFree: { SystemKeychainSecretStore().isSurelyEmpty() },
            accounts: { MacAccounts.all() },
            pair: { await MacPairing.run(code: $0, childUser: $1) },
            log: log
        )
    }
}

enum MacAccounts {
    /// The accounts people use. macOS gives them numbers from 501; its own services are below, or have no shell.
    static func all() -> [(id: uid_t, account: PairingState.Account)] {
        var found: [(uid_t, String, String)] = []
        setpwent()
        while let entry = getpwent() {
            let name = String(cString: entry.pointee.pw_name)
            let shell = entry.pointee.pw_shell.map { String(cString: $0) } ?? ""
            guard isPerson(id: entry.pointee.pw_uid, name: name, shell: shell) else { continue }
            let fullName = entry.pointee.pw_gecos.map { String(cString: $0) } ?? ""
            if !found.contains(where: { $0.1 == name }) { found.append((entry.pointee.pw_uid, name, fullName)) }
        }
        endpwent()
        // After the list is read: this looks accounts up again.
        return found.map { id, name, fullName in
            (id, PairingState.Account(name: name, fullName: fullName.isEmpty ? name : fullName,
                                      isAdministrator: ChildAccount.kind(ofUser: name) == .administrator))
        }
    }

    static func isPerson(id: uid_t, name: String, shell: String) -> Bool {
        (501..<60_000).contains(id) && !name.hasPrefix("_") && !shell.hasSuffix("/false") && !shell.hasSuffix("/nologin")
    }
}
