import Foundation

/// What the content filter does with one connection, decided without NetworkExtension so it can be tested.
///
/// Roadmap 5.9, build step (iii), #988 and #990. `FilterPolicy` answers "is this name blocked"; this answers the
/// question before it, "what is this connection's name", in order: the URL the system gives, the host name the
/// system gives, then the first bytes the connection sends (`ServerNameReader`).
public enum FlowJudge {
    public enum Transport: Equatable { case tcp, udp, other }

    /// The parts of a connection that matter, copied out of `NEFilterFlow` by the provider.
    public struct Flow: Equatable {
        public var url: URL?
        public var hostname: String?
        public var transport: Transport
        public var remotePort: Int?
        /// This Mac or the network it is on (`NetworkAddress.isLocal`), not the internet.
        public var isLocal: Bool

        public init(url: URL? = nil,
                    hostname: String? = nil,
                    transport: Transport,
                    remotePort: Int? = nil,
                    isLocal: Bool = false) {
            self.url = url
            self.hostname = hostname
            self.transport = transport
            self.remotePort = remotePort
            self.isLocal = isLocal
        }

        var hasName: Bool {
            if let host = url?.host, !ServerNameReader.isAddress(host) { return true }
            if let hostname, !hostname.isEmpty, !ServerNameReader.isAddress(hostname) { return true }
            return false
        }
    }

    public enum Verdict: Equatable {
        case allow
        case drop
        /// Hold the connection's first bytes and ask again with `judge(firstBytes:of:policy:)`.
        case readFirstBytes
    }

    /// A new connection.
    public static func judge(_ flow: Flow, policy: FilterPolicy) -> Verdict {
        // Without a rule about names there is nothing a name could change, so no connection is held.
        if !flow.hasName, flow.transport == .tcp, policy.hasNameRules || policy.pausedInternet {
            return .readFirstBytes
        }
        return isAllowed(flow, policy: policy) ? .allow : .drop
    }

    public enum FirstBytes: Equatable {
        /// The name, when there was one, is kept: a later rule is checked against it.
        case allow(name: String?)
        case drop
        case readMore
    }

    /// The second look, with everything the connection has sent so far.
    public static func judge(firstBytes: Data, of flow: Flow, policy: FilterPolicy) -> FirstBytes {
        switch ServerNameReader.read(firstBytes) {
        case .more:
            return .readMore
        case .none:
            return isAllowed(flow, policy: policy) ? .allow(name: nil) : .drop
        case .name(let host):
            if case .block = policy.decide(host: host) { return .drop }
            return .allow(name: host)
        }
    }

    /// Whether a connection, new or already open, may go on under this policy. It is asked again for every open
    /// connection when the policy changes, so a pause or a new rule also ends what was already playing.
    public static func isAllowed(_ flow: Flow, policy: FilterPolicy) -> Bool {
        if let url = flow.url, let host = url.host, !ServerNameReader.isAddress(host) {
            // `.redirect` (SafeSearch) has no counterpart in a content filter, so it is allowed; the capability
            // report says `degraded` for a family that asked for it.
            if case .block = policy.decide(url: url) { return false }
            return true
        }
        if flow.hasName, let hostname = flow.hostname {
            if case .block = policy.decide(host: hostname) { return false }
            return true
        }
        // From here on the connection has no name.
        if policy.pausedInternet, !flow.isLocal, !keepsNetworkAlive(flow) { return false }
        // HTTP/3. Browsers fall back to TCP when it does not connect, and there the name can be read.
        if policy.hasNameRules, flow.transport == .udp, flow.remotePort == 443 { return false }
        return true
    }

    /// Finding addresses (DNS) and staying on the network (DHCP). Without them the Mac could not reach OSRA's
    /// server or a helpline during a pause.
    private static func keepsNetworkAlive(_ flow: Flow) -> Bool {
        flow.transport == .udp && [53, 67, 547].contains(flow.remotePort)
    }
}
