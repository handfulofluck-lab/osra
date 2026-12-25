import Foundation
import OSRAMacMenuLink

/// The menu's end of the line to the daemon. `.privileged` looks the name up only among the system's own services,
/// so a program of the child's account cannot stand in for the daemon.
public final class DaemonLink: @unchecked Sendable {
    private static let patience: TimeInterval = 5
    /// `SosModel` asks again, and until then the child sees nothing happen.
    private static let patienceForPress: TimeInterval = 2

    public init() {}

    public func ask(_ question: SosModel.Question) async -> SosStatus? {
        await call(patience: question == .press ? Self.patienceForPress : Self.patience) { daemon, done in
            let answer: (String, Int) -> Void = { phase, seconds in
                done(SosStatus.Phase(rawValue: phase).map { SosStatus($0, secondsLeft: seconds) })
            }
            switch question {
            case .press: daemon.press(reply: answer)
            case .cancel: daemon.cancel(reply: answer)
            case .status: daemon.status(reply: answer)
            case .close: daemon.close(reply: answer)
            }
        }
    }

    public func screen(showing: ScreenNotice.Reason) async -> ScreenNotice? {
        await call { daemon, done in
            daemon.screen(showing: showing.rawValue) { reason, until in
                done(ScreenNotice.Reason(rawValue: reason).map { ScreenNotice($0, until: until) })
            }
        }
    }

    public func closedApp(after number: Int) async -> ClosedApp? {
        await call { daemon, done in
            daemon.closedApp(after: number) { number, pid, name, routine, until, wasOpen, isLimit in
                done(ClosedApp(number: number, pid: pid, name: name, routine: routine, until: until,
                               wasOpen: wasOpen, isLimit: isLimit))
            }
        }
    }

    public func inFront(pid: Int32) async {
        let _: Bool? = await call { daemon, done in daemon.inFront(pid: pid) { done(true) } }
    }

    func isOtherAccount() async -> Bool? {
        await call { daemon, done in daemon.isOtherAccount { done($0) } }
    }

    func pairing() async -> PairingState? {
        await call { daemon, done in
            daemon.pairing { done(try? JSONDecoder().decode(PairingState.self, from: $0)) }
        }
    }

    func pair(code: String, childUser: String) async -> PairingState? {
        await call { daemon, done in
            daemon.pair(code: code, childUser: childUser) { done(try? JSONDecoder().decode(PairingState.self, from: $0)) }
        }
    }

    /// One question on its own connection; nil when the daemon does not answer in time.
    private func call<Answer>(patience: TimeInterval = DaemonLink.patience,
                              _ question: (MenuService, @escaping (Answer?) -> Void) -> Void) async -> Answer? {
        let connection = NSXPCConnection(machServiceName: SosLink.machService, options: .privileged)
        connection.remoteObjectInterface = SosLink.interface()
        connection.resume()
        defer { connection.invalidate() }
        return await withCheckedContinuation { continuation in
            let once = Once(continuation)
            guard let daemon = connection.remoteObjectProxyWithErrorHandler({ _ in once.resume(nil) }) as? MenuService
            else { return once.resume(nil) }
            DispatchQueue.global().asyncAfter(deadline: .now() + patience) { once.resume(nil) }
            question(daemon) { once.resume($0) }
        }
    }

    /// The first of answer, error and time limit counts; a continuation may be resumed only once.
    private final class Once<Answer>: @unchecked Sendable {
        private let lock = NSLock()
        private var continuation: CheckedContinuation<Answer?, Never>?

        init(_ continuation: CheckedContinuation<Answer?, Never>) { self.continuation = continuation }

        func resume(_ answer: Answer?) {
            lock.lock()
            let waiting = continuation
            continuation = nil
            lock.unlock()
            waiting?.resume(returning: answer)
        }
    }
}
