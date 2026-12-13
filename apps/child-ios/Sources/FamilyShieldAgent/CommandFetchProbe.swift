import Foundation

/// A signed staging probe for notification extension entry and command fetch only.
public enum CommandFetchProbe {
    private static let stagingServer = URL(string: "https://api.staging.osratech.com")!
    public static let buildFlag = "OSRACommandFetchProbeEnabled"

    public enum Route: Equatable {
        case ring
        case passThrough
        case probe
    }

    public enum Outcome: String, Equatable {
        case identityUnavailable = "identity_unavailable"
        case credentialUnavailable = "credential_unavailable"
        case fetchFailed = "fetch_failed"
        case fetchedEmpty = "fetched_empty"
        case fetchedPending = "fetched_pending"
    }

    public static func route(marker: String?, enabled: Bool, builtInServer: URL?) -> Route {
        guard marker == "1" else { return .ring }
        return enabled && isStagingServer(builtInServer) ? .probe : .passThrough
    }

    public static func run(client: CommandClient = CommandClient()) async -> Outcome {
        await run(identity: AgentIdentityStore.commandFetchProbeIdentity(), client: client)
    }

    static func isStagingServer(_ url: URL?) -> Bool {
        guard let url, url.user == nil, url.password == nil,
              url.query == nil, url.fragment == nil else { return false }
        return PairingServerField.sameServer(url.absoluteString, stagingServer)
    }

    enum Identity {
        case unavailable
        case credentialUnavailable
        case paired(AgentIdentity)
    }

    static func run(identity: Identity, client: CommandClient) async -> Outcome {
        switch identity {
        case .unavailable: return .identityUnavailable
        case .credentialUnavailable: return .credentialUnavailable
        case .paired(let identity):
            guard isStagingServer(identity.apiBaseURL) else { return .identityUnavailable }
            guard !identity.deviceToken.isEmpty else { return .credentialUnavailable }
            do {
                let poll = try await client.poll(identity, claim: false, timeout: 4)
                return poll.commands.isEmpty ? .fetchedEmpty : .fetchedPending
            } catch {
                return .fetchFailed
            }
        }
    }
}
