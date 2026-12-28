import Foundation
import NetworkExtension
import OSRAMacAgentFilter
import os

/// The content filter's system extension (roadmap 5.9, build step (iii), ADR-0036 decision 3).
///
/// Everything that decides lives in `OSRAMacAgentFilter` (`FlowJudge`, `FilterPolicy`, `ServerNameReader`) and is
/// unit-tested without a signed process; this class only moves bytes between Network Extension and those.
///
/// It enforces nothing until the bundle is signed with the Network Extension entitlement, the parent approves
/// the extension, and the host app turns the filter on (`Host/main.swift`).
///
/// It is deliberately **fail-open on a missing policy**: a Mac that has not paired yet must not lose its
/// internet. The snapshot is a root-owned `0600` file, so a Standard user cannot remove it, and the extension
/// says in its liveness file which policy it holds, so the parent is told `degraded` rather than nothing.
///
/// Connections to the internet are never given a final "allow": macOS cannot take one back
/// (developer.apple.com/forums/thread/710166). They stay watched, so a pause or a new rule ends the video that is
/// already playing and the page that is already open (#990).
public final class FilterDataProvider: NEFilterDataProvider {
    private let store = PolicySnapshotStore()
    private let livenessStore = FilterLivenessStore()
    private let log = Logger(subsystem: "com.osratech.agent", category: "filter")

    /// The system's calls and the timer arrive on different queues.
    private let lock = NSLock()
    private var policy: FilterPolicy?
    private var refresh = SnapshotRefresh()
    /// The last read failed, so the next look tries again although the file has not moved.
    private var unread = false
    /// The connections let through and still open.
    private var openFlows: [UUID: OpenFlow] = [:]

    private struct OpenFlow {
        var flow: NEFilterSocketFlow
        var description: FlowJudge.Flow
    }

    private enum Watch {
        /// How much a watched connection may move before it is looked at again. The bytes in between are not
        /// copied to this process, so the cost is one call per megabyte.
        static let pass = 1 << 20
        static let peek = 1024
        /// A Mac with more open connections than this has the rest checked once per `pass` only.
        static let maximumFlows = 20_000
    }

    private enum Period {
        /// How soon a pause or a new rule reaches connections that are already open.
        static let look = 2
        static let liveness: TimeInterval = 60
    }
    private var lastLiveness = Date.distantPast

    private let timerQueue = DispatchQueue(label: "com.osratech.agent.filter.liveness")
    private var timer: DispatchSourceTimer?

    // MARK: - Lifetime

    public override func startFilter(completionHandler: @escaping (Error?) -> Void) {
        reload()
        // Every outgoing connection, whatever the protocol. Incoming ones are not the web filter's business.
        let everythingOutgoing = NENetworkRule(remoteNetwork: nil, remotePrefix: 0,
                                               localNetwork: nil, localPrefix: 0,
                                               protocol: .any, direction: .outbound)
        let settings = NEFilterSettings(rules: [NEFilterRule(networkRule: everythingOutgoing, action: .filterData)],
                                        defaultAction: .allow)
        apply(settings) { [weak self] error in
            if let error {
                self?.log.error("event=filter_start_failed reason=settings")
                completionHandler(error)
                return
            }
            self?.log.notice("event=filter_started")
            self?.startLiveness()
            completionHandler(nil)
        }
    }

    public override func stopFilter(with reason: NEProviderStopReason, completionHandler: @escaping () -> Void) {
        timerQueue.sync {
            timer?.cancel()
            timer = nil
        }
        publishLiveness(running: false)
        log.notice("event=filter_stopped reason=\(reason.rawValue, privacy: .public)")
        completionHandler()
    }

    /// Looks at the policy file every two seconds, because on a quiet Mac no new connection would, and the daemon
    /// is waiting to hear that a pause is in force. The liveness file is written when the policy changes, and
    /// once a minute otherwise: the daemon treats one older than five minutes as a filter that is not running.
    ///
    /// A dispatch timer, not a `Timer`: the system calls the provider on a dispatch queue, which has no run
    /// loop, so a `Timer` would never fire.
    private func startLiveness() {
        timerQueue.sync {
            let timer = DispatchSource.makeTimerSource(queue: timerQueue)
            timer.schedule(deadline: .now(), repeating: .seconds(Period.look), leeway: .milliseconds(500))
            timer.setEventHandler { [weak self] in self?.look() }
            timer.resume()
            self.timer = timer
        }
    }

    private func look() {
        let modification = modificationDate()
        let (before, after): (Int, Int) = lock.withLock {
            let before = refresh.appliedVersion
            if refresh.shouldReload(fileModification: modification) || unread { load(fileExists: modification != nil) }
            return (before, refresh.appliedVersion)
        }
        // Also ends connections when nothing was written: a pause runs out on its own, and a connection opened
        // while the policy was changing may have been judged by the old one.
        endForbiddenFlows()
        let now = Date()
        // Only after the open connections were ended: "applied" has to be true when the daemon reads it.
        if before != after || now.timeIntervalSince(lastLiveness) >= Period.liveness || now < lastLiveness {
            publishLiveness(running: true)
            lastLiveness = now
        }
    }

    private func publishLiveness(running: Bool) {
        let applied = lock.withLock { refresh.appliedVersion }
        do {
            try livenessStore.write(FilterLiveness(running: running, appliedPolicyVersion: applied < 0 ? nil : applied))
        } catch {
            // The daemon then reports `unavailable`. The signed row needs this line to tell a filter that does
            // not run from one that may not write here.
            log.error("event=liveness_write_failed code=\((error as NSError).code, privacy: .public)")
        }
    }

    // MARK: - Connections

    public override func handleNewFlow(_ flow: NEFilterFlow) -> NEFilterNewFlowVerdict {
        let description = Self.describe(flow)
        let verdict: FlowJudge.Verdict = currentPolicy().map { FlowJudge.judge(description, policy: $0) } ?? .allow
        let outboundPeek: Int
        switch verdict {
        case .drop: return .drop()
        // The home network is not the internet: a pause leaves it alone, so there is nothing to come back for.
        case .allow where description.isLocal: return .allow()
        case .allow: outboundPeek = Watch.peek
        case .readFirstBytes: outboundPeek = ServerNameReader.maximumBytes
        }
        guard let socket = flow as? NEFilterSocketFlow else { return .allow() }
        remember(socket, description)
        let watch = NEFilterNewFlowVerdict.filterDataVerdict(withFilterInbound: true, peekInboundBytes: Watch.peek,
                                                             filterOutbound: true, peekOutboundBytes: outboundPeek)
        // Asks for `handle(_:)` when the connection closes, which is when it is forgotten.
        watch.shouldReport = true
        return watch
    }

    public override func handleOutboundData(from flow: NEFilterFlow,
                                            readBytesStartOffset offset: Int,
                                            readBytes: Data) -> NEFilterDataVerdict {
        let description = remembered(flow)
        // While the name is unknown nothing has been passed, so the bytes start at the connection's first.
        guard offset == 0, let policy = currentPolicy(),
              FlowJudge.judge(description, policy: policy) == .readFirstBytes
        else { return watched(description) }

        switch FlowJudge.judge(firstBytes: readBytes, of: description, policy: policy) {
        case .drop:
            forget(flow)
            return .drop()
        case .readMore:
            return NEFilterDataVerdict(passBytes: 0, peekBytes: ServerNameReader.maximumBytes)
        case .allow(let name):
            if let name { lock.withLock { openFlows[flow.identifier]?.description.hostname = name } }
            return Self.passSome()
        }
    }

    public override func handleInboundData(from flow: NEFilterFlow,
                                           readBytesStartOffset offset: Int,
                                           readBytes: Data) -> NEFilterDataVerdict {
        watched(remembered(flow))
    }

    // One direction is finished; there is nothing left in it to stop.
    public override func handleOutboundDataComplete(for flow: NEFilterFlow) -> NEFilterDataVerdict { .allow() }
    public override func handleInboundDataComplete(for flow: NEFilterFlow) -> NEFilterDataVerdict { .allow() }

    public override func handle(_ report: NEFilterReport) {
        if report.event == .flowClosed, let flow = report.flow { forget(flow) }
    }

    /// The next stretch of a connection that is already open.
    private func watched(_ description: FlowJudge.Flow) -> NEFilterDataVerdict {
        guard let policy = currentPolicy() else { return Self.passSome() }
        return FlowJudge.isAllowed(description, policy: policy) ? Self.passSome() : .drop()
    }

    private static func passSome() -> NEFilterDataVerdict {
        NEFilterDataVerdict(passBytes: Watch.pass, peekBytes: Watch.peek)
    }

    private func endForbiddenFlows() {
        let now = Date()
        let forbidden: [NEFilterSocketFlow] = lock.withLock {
            guard let policy = policy?.at(now) else { return [] }
            let entries = openFlows.filter { !FlowJudge.isAllowed($0.value.description, policy: policy) }
            for key in entries.keys { openFlows[key] = nil }
            return entries.values.map(\.flow)
        }
        guard !forbidden.isEmpty else { return }
        for flow in forbidden { update(flow, using: .drop(), for: .any) }
        log.notice("event=connections_ended count=\(forbidden.count, privacy: .public)")
    }

    private func remember(_ flow: NEFilterSocketFlow, _ description: FlowJudge.Flow) {
        lock.withLock {
            guard openFlows.count < Watch.maximumFlows else { return }
            openFlows[flow.identifier] = OpenFlow(flow: flow, description: description)
        }
    }

    private func remembered(_ flow: NEFilterFlow) -> FlowJudge.Flow {
        lock.withLock { openFlows[flow.identifier]?.description } ?? Self.describe(flow)
    }

    private func forget(_ flow: NEFilterFlow) {
        lock.withLock { openFlows[flow.identifier] = nil }
    }

    private static func describe(_ flow: NEFilterFlow) -> FlowJudge.Flow {
        guard let socket = flow as? NEFilterSocketFlow else {
            return FlowJudge.Flow(url: flow.url, transport: .other)
        }
        let transport: FlowJudge.Transport
        switch socket.socketProtocol {
        case IPPROTO_TCP: transport = .tcp
        case IPPROTO_UDP: transport = .udp
        default: transport = .other
        }
        let remote = socket.remoteEndpoint as? NWHostEndpoint
        return FlowJudge.Flow(url: flow.url,
                              hostname: socket.remoteHostname,
                              transport: transport,
                              remotePort: remote.flatMap { Int($0.port) },
                              isLocal: remote.map { NetworkAddress.isLocal($0.hostname) } ?? false)
    }

    // MARK: - Policy

    /// Runs per connection, so it must not parse JSON per connection: the file's modification date says whether
    /// anything moved, and only then is the snapshot read. See `SnapshotRefresh`.
    private func currentPolicy() -> FilterPolicy? {
        let modification = modificationDate()
        return lock.withLock {
            if refresh.shouldReload(fileModification: modification) { load(fileExists: modification != nil) }
            return policy?.at(Date())
        }
    }

    private func reload() {
        let modification = modificationDate()
        lock.withLock {
            _ = refresh.shouldReload(fileModification: modification)
            load(fileExists: modification != nil)
        }
    }

    /// Call with the lock held.
    private func load(fileExists: Bool) {
        if let snapshot = store.read() {
            if snapshot.version != refresh.appliedVersion {
                log.notice("event=policy_applied version=\(snapshot.version, privacy: .public)")
            }
            policy = snapshot.policy
            refresh.applied(snapshot)
            unread = false
        } else if fileExists {
            // There but unreadable: keep enforcing the policy in memory, and say so.
            if !unread { log.error("event=policy_unreadable") }
            unread = true
        } else {
            policy = nil
            refresh.applied(nil)
            unread = false
        }
    }

    private func modificationDate() -> Date? {
        let attributes = try? FileManager.default.attributesOfItem(atPath: store.url.path)
        return attributes?[.modificationDate] as? Date
    }
}
