import Foundation

/// What the content filter does with one connection, decided without NetworkExtension so it can be tested.
///
/// Roadmap 5.9, build step (iii), #988. `FilterPolicy` answers "is this name blocked"; this answers the question
/// before it, "what is this connection's name", in order: the URL the system gives, the host name the system
/// gives, then the first bytes the connection sends (`ServerNameReader`).
public enum FlowJudge {
    public enum Transport: Equatable { case tcp, udp, other }

    /// The parts of a new connection that matter, copied out of `NEFilterFlow` by the provider.
    public struct Flow: Equatable {
        public var url: URL?
        public var hostname: String?
        public var transport: Transport
        public var remotePort: Int?

        public init(url: URL? = nil, hostname: String? = nil, transport: Transport, remotePort: Int? = nil) {
            self.url = url
            self.hostname = hostname
            self.transport = transport
            self.remotePort = remotePort
        }
    }

    public enum Verdict: Equatable {
        case allow
        case drop
        /// Hold the connection's first bytes and ask again with `judge(firstBytes:policy:)`.
        case readFirstBytes
    }

    public static func judge(_ flow: Flow, policy: FilterPolicy) -> Verdict {
        if let url = flow.url, let host = url.host, !ServerNameReader.isAddress(host) {
            // `.redirect` (SafeSearch) has no counterpart in a content filter, so it is allowed; the capability
            // report says `degraded` for a family that asked for it.
            if case .block = policy.decide(url: url) { return .drop }
            return .allow
        }
        if let host = flow.hostname, !host.isEmpty, !ServerNameReader.isAddress(host) {
            return verdict(forHost: host, policy: policy)
        }
        // Without a rule about names there is nothing a name could change, so no connection is held.
        guard policy.hasNameRules else { return .allow }
        switch flow.transport {
        case .tcp:
            return .readFirstBytes
        case .udp:
            // HTTP/3 with no name from the system. Browsers fall back to TCP when it does not connect, and
            // there the name can be read.
            return flow.remotePort == 443 ? .drop : .allow
        case .other:
            return .allow
        }
    }

    /// The second look, with everything the connection has sent so far.
    public static func judge(firstBytes: Data, policy: FilterPolicy) -> Verdict {
        switch ServerNameReader.read(firstBytes) {
        case .name(let host): return verdict(forHost: host, policy: policy)
        case .more: return .readFirstBytes
        case .none: return .allow
        }
    }

    private static func verdict(forHost host: String, policy: FilterPolicy) -> Verdict {
        if case .block = policy.decide(host: host) { return .drop }
        return .allow
    }
}
