import FamilyShieldAgent
import Foundation
import Network
import OSRAMacMenuLink

/// The daemon's end of the line to the OSRA menu. A signed daemon answers only the OSRA app of the same team, and
/// macOS itself says which account is asking. A build without a team (the test bed's) answers any local program.
public final class SosListener: NSObject, NSXPCListenerDelegate {
    private let desk: SosDesk
    private let screen: ScreenDesk
    private let apps: AppGuard
    private let usage: AppUsage
    private let watch: MenuWatch
    private let pairing: PairingDesk
    private let listener = NSXPCListener(machServiceName: SosLink.machService)
    private let connection = NWPathMonitor()

    public init(desk: SosDesk, screen: ScreenDesk, apps: AppGuard, usage: AppUsage, watch: MenuWatch,
                pairing: PairingDesk) {
        self.desk = desk
        self.screen = screen
        self.apps = apps
        self.usage = usage
        self.watch = watch
        self.pairing = pairing
    }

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
        peer.exportedObject = MenuAnswers(desk: desk, screen: screen, apps: apps, usage: usage, watch: watch,
                                          pairing: pairing, user: peer.effectiveUserIdentifier,
                                          pid: peer.processIdentifier)
        peer.resume()
        return true
    }
}

/// One connection's answers, bound to the account behind it: no request can name another one.
final class MenuAnswers: NSObject, MenuService {
    private let desk: SosDesk
    private let screen: ScreenDesk
    private let apps: AppGuard
    private let usage: AppUsage
    private let watch: MenuWatch
    private let pairingDesk: PairingDesk
    private let user: UInt32
    private let pid: pid_t

    init(desk: SosDesk, screen: ScreenDesk, apps: AppGuard, usage: AppUsage, watch: MenuWatch,
         pairing: PairingDesk, user: UInt32, pid: pid_t) {
        self.desk = desk
        self.screen = screen
        self.apps = apps
        self.usage = usage
        self.watch = watch
        pairingDesk = pairing
        self.user = user
        self.pid = pid
    }

    func press(reply: @escaping (String, Int) -> Void) { answer(reply) { await $0.press(by: $1) } }
    func cancel(reply: @escaping (String, Int) -> Void) { answer(reply) { await $0.cancel(by: $1) } }
    func status(reply: @escaping (String, Int) -> Void) { answer(reply) { await $0.status(for: $1) } }
    func close(reply: @escaping (String, Int) -> Void) { answer(reply) { await $0.close(by: $1) } }

    func screen(showing: String, reply: @escaping (String, String) -> Void) {
        Task { [screen, watch, user, pid] in
            await watch.heard(from: user)
            let notice = await screen.screen(of: user, showing: ScreenNotice.Reason(rawValue: showing) ?? .open, pid: pid)
            reply(notice.reason.rawValue, notice.until)
        }
    }

    func closedApp(after number: Int, reply: @escaping (Int, Int32, String, String, String, Bool, Bool) -> Void) {
        Task { [apps, user] in
            let app = await apps.closedApp(of: user, after: number)
            reply(app.number, app.pid, app.name, app.routine, app.until, app.wasOpen, app.isLimit)
        }
    }

    func inFront(pid: Int32, reply: @escaping () -> Void) {
        Task { [usage, user] in
            await usage.inFront(pid: pid, user: user)
            reply()
        }
    }

    func isOtherAccount(reply: @escaping (Bool) -> Void) {
        // A Mac without a family has no child's account, even while it remembers the last one: any account can pair it.
        reply(AgentIdentityStore.holdsPairingIds && ChildAccount.isAnother(user: user, named: MacAgentState.childUser()))
    }

    func pairing(reply: @escaping (Data) -> Void) {
        Task { [pairingDesk, user] in reply(Self.data(await pairingDesk.state(for: user))) }
    }

    func pair(code: String, childUser: String, reply: @escaping (Data) -> Void) {
        Task { [pairingDesk, user] in reply(Self.data(await pairingDesk.pair(code: code, childUser: childUser, by: user))) }
    }

    private static func data(_ state: PairingState) -> Data { (try? JSONEncoder().encode(state)) ?? Data() }

    private func answer(_ reply: @escaping (String, Int) -> Void,
                        _ ask: @escaping (SosDesk, UInt32) async -> SosStatus) {
        Task { [desk, user] in
            let status = await ask(desk, user)
            reply(status.phase.rawValue, status.secondsLeft)
        }
    }
}
