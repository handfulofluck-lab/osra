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
public final class FilterDataProvider: NEFilterDataProvider {
    private let store = PolicySnapshotStore()
    private let livenessStore = FilterLivenessStore()
    private let log = Logger(subsystem: "com.osratech.agent", category: "filter")

    /// The system's calls and the timer arrive on different queues.
    private let lock = NSLock()
    private var policy: FilterPolicy?
    private var refresh = SnapshotRefresh()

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

    /// The daemon treats a liveness file older than five minutes as a filter that is not running, so this
    /// refreshes once a minute. A dispatch timer, not a `Timer`: the system calls the provider on a dispatch
    /// queue, which has no run loop, so a `Timer` would never fire.
    private func startLiveness() {
        timerQueue.sync {
            let timer = DispatchSource.makeTimerSource(queue: timerQueue)
            timer.schedule(deadline: .now(), repeating: 60)
            timer.setEventHandler { [weak self] in
                // On a quiet Mac no connection asks for a reload, so the timer does.
                self?.reload()
                self?.publishLiveness(running: true)
            }
            timer.resume()
            self.timer = timer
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
        guard let policy = currentPolicy() else { return .allow() }
        switch FlowJudge.judge(Self.describe(flow), policy: policy) {
        case .allow:
            return .allow()
        case .drop:
            return .drop()
        case .readFirstBytes:
            return .filterDataVerdict(withFilterInbound: false, peekInboundBytes: 0,
                                      filterOutbound: true, peekOutboundBytes: ServerNameReader.maximumBytes)
        }
    }

    public override func handleOutboundData(from flow: NEFilterFlow,
                                            readBytesStartOffset offset: Int,
                                            readBytes: Data) -> NEFilterDataVerdict {
        guard let policy = currentPolicy() else { return .allow() }
        // Nothing is passed until the name is known, so every call starts at the connection's first byte.
        guard offset == 0 else {
            log.error("event=unexpected_offset")
            return .allow()
        }
        switch FlowJudge.judge(firstBytes: readBytes, policy: policy) {
        case .allow:
            return .allow()
        case .drop:
            return .drop()
        case .readFirstBytes:
            return NEFilterDataVerdict(passBytes: 0, peekBytes: ServerNameReader.maximumBytes)
        }
    }

    /// The connection closed its sending side before the name was complete: there is nothing to judge.
    public override func handleOutboundDataComplete(for flow: NEFilterFlow) -> NEFilterDataVerdict {
        .allow()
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
        return FlowJudge.Flow(url: flow.url,
                              hostname: socket.remoteHostname,
                              transport: transport,
                              remotePort: (socket.remoteEndpoint as? NWHostEndpoint).flatMap { Int($0.port) })
    }

    // MARK: - Policy

    /// Runs per connection, so it must not parse JSON per connection: the file's modification date says whether
    /// anything moved, and only then is the snapshot read. See `SnapshotRefresh`.
    private func currentPolicy() -> FilterPolicy? {
        let modification = modificationDate()
        return lock.withLock {
            if refresh.shouldReload(fileModification: modification) { load(fileExists: modification != nil) }
            return policy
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
        } else if fileExists {
            // There but unreadable: keep enforcing the policy in memory, and say so.
            log.error("event=policy_unreadable")
        } else {
            policy = nil
            refresh.applied(nil)
        }
    }

    private func modificationDate() -> Date? {
        let attributes = try? FileManager.default.attributesOfItem(atPath: store.url.path)
        return attributes?[.modificationDate] as? Date
    }
}
