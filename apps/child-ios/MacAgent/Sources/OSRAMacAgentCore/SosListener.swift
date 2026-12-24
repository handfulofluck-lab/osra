import Foundation
import Network
import OSRAMacMenuLink

/// The daemon's end of the line to the OSRA menu. A signed daemon answers only the OSRA app of the same team, and
/// macOS itself says which account is asking. A build without a team (the test bed's) answers any local program.
public final class SosListener: NSObject, NSXPCListenerDelegate {
    private let desk: SosDesk
    private let listener = NSXPCListener(machServiceName: SosLink.machService)
    private let connection = NWPathMonitor()

    public init(desk: SosDesk) { self.desk = desk }

    public func start(team: String? = SosLink.ownTeam()) {
        if let team { listener.setConnectionCodeSigningRequirement(SosLink.requirement(team: team)) }
        AgentLog.write("event=sos_listening peer_check=\(team == nil ? "off" : "on")")
        listener.delegate = self
        listener.resume()
        connection.pathUpdateHandler = { [desk] path in
            if path.status == .satisfied { Task { await desk.connectionReturned() } }
        }
        connection.start(queue: DispatchQueue(label: "com.osratech.agent.sos.connection"))
    }

    public func listener(_ listener: NSXPCListener, shouldAcceptNewConnection peer: NSXPCConnection) -> Bool {
        peer.exportedInterface = SosLink.interface()
        peer.exportedObject = SosAnswers(desk: desk, user: peer.effectiveUserIdentifier)
        peer.resume()
        return true
    }
}

/// One connection's answers, bound to the account behind it: no request can name another one.
final class SosAnswers: NSObject, SosService {
    private let desk: SosDesk
    private let user: UInt32

    init(desk: SosDesk, user: UInt32) {
        self.desk = desk
        self.user = user
    }

    func press(reply: @escaping (String, Int) -> Void) { answer(reply) { await $0.press(by: $1) } }
    func cancel(reply: @escaping (String, Int) -> Void) { answer(reply) { await $0.cancel(by: $1) } }
    func status(reply: @escaping (String, Int) -> Void) { answer(reply) { await $0.status(for: $1) } }
    func close(reply: @escaping (String, Int) -> Void) { answer(reply) { await $0.close(by: $1) } }

    private func answer(_ reply: @escaping (String, Int) -> Void,
                        _ ask: @escaping (SosDesk, UInt32) async -> SosStatus) {
        Task { [desk, user] in
            let status = await ask(desk, user)
            reply(status.phase.rawValue, status.secondsLeft)
        }
    }
}
