import FamilyShieldAgent
import Foundation
import OSRAMacMenuLink

/// The child's SOS on the Mac (#2032): countdown, send, queue.
///
/// It lives in the daemon and not in the menu, so an SOS goes out also when the menu is closed, ended or crashes
/// during the countdown, and when the child logs out or the Mac restarts. It never asks the rules, a pause or a lock:
/// those must not stop an SOS.
public actor SosDesk {
    public enum Pairing {
        case paired(AgentIdentity)
        /// There is a pairing, and the keychain cannot be read at the moment.
        case unreadable
        case none
    }

    /// Everything from outside, so the tests run it with their own clock, server and file.
    public struct Environment {
        var pairing: () -> Pairing
        var now: () -> Date
        var moment: () -> SosMoment?
        var sleep: (TimeInterval) async throws -> Void
        var jitter: () -> Double
        var send: (SosPress, AgentIdentity) async -> SosRules.Outcome
        var store: SosStore
        var log: (String) -> Void
        /// Seconds until a disk that refused is asked again.
        var saveAgainAfter: TimeInterval = 2
    }

    private let environment: Environment
    private var presses: [SosPress] = []
    /// Results the child has closed. They still count for `SosRules.samePress`.
    private var closed = Set<String>()
    private var settledAt: [String: Date] = [:]
    private var naps: [String: Task<Void, Error>] = [:]
    private var savingAgain = false

    public init(_ environment: Environment) { self.environment = environment }

    /// Takes up what an earlier run of the daemon left waiting. An SOS whose countdown was cut off goes out late: a
    /// false alarm is better than a lost call for help.
    public func resume() {
        presses = environment.store.load()
        if !presses.isEmpty { environment.log("event=sos_resumed count=\(presses.count)") }
        for press in presses { carry(press.key) }
    }

    // MARK: - What the menu asks

    public func press(by user: UInt32) -> SosStatus {
        if let last = newest(of: user) {
            let same = last.stage == .counting
                || ((last.stage == .waiting || last.stage == .sent) && age(last) < SosRules.samePress)
            if same {
                closed.remove(last.key)
                return status(for: user)
            }
        }
        presses.removeAll { $0.user == user && !$0.stage.isOpen }
        let kept = Set(presses.map(\.key))
        closed.formIntersection(kept)
        settledAt = settledAt.filter { kept.contains($0.key) }

        let press: SosPress
        if case .paired(let identity) = environment.pairing() {
            press = SosPress(user: user, childId: identity.childId, deviceId: identity.deviceId,
                             pressedAt: environment.now(), moment: environment.moment(), stage: .counting)
            environment.log("event=sos_pressed")
        } else {
            // Nobody can be told. The child must know that at once and not after a countdown.
            press = SosPress(user: user, childId: "", deviceId: "", pressedAt: environment.now(),
                             moment: environment.moment(), stage: .refused)
            environment.log("event=sos_refused reason=not_paired")
        }
        presses.append(press)
        save()
        if press.stage == .counting { carry(press.key) }
        return status(for: user)
    }

    /// Stops the countdown. Once it has ended the SOS is on its way and can't be taken back.
    public func cancel(by user: UInt32) -> SosStatus {
        if let last = newest(of: user), last.stage == .counting {
            presses.removeAll { $0.key == last.key }
            save()
            naps[last.key]?.cancel()
            environment.log("event=sos_cancelled")
        }
        return status(for: user)
    }

    /// The child has read the result. A waiting SOS stays on the screen.
    public func close(by user: UInt32) -> SosStatus {
        for press in presses where press.user == user && !press.stage.isOpen { closed.insert(press.key) }
        return status(for: user)
    }

    public func status(for user: UInt32) -> SosStatus {
        let shown = presses.filter { press in
            press.user == user && !closed.contains(press.key)
                && !(press.stage == .sent && secondsSinceSettled(press) > SosRules.sentShownFor)
        }
        guard let press = shown.max(by: { $0.pressedAt < $1.pressedAt }) else { return .idle }
        switch press.stage {
        case .counting:
            let left = Int((SosRules.countdown - age(press)).rounded(.up))
            return SosStatus(.counting, secondsLeft: min(Int(SosRules.countdown), max(1, left)))
        case .waiting: return SosStatus(press.attempts == 0 ? .sending : .waiting)
        case .sent: return SosStatus(.sent)
        case .refused: return SosStatus(.refused)
        case .expired: return SosStatus(.expired)
        }
    }

    // MARK: - What the daemon tells it

    /// The Mac has a connection again: do not wait for the next try.
    public func connectionReturned() {
        for press in presses where press.stage == .waiting { naps[press.key]?.cancel() }
    }

    /// The Mac may have been removed from its family. What was waiting has nobody to go to; it ends now and leaves
    /// the disk. A keychain that can't be read for a moment ends nothing.
    public func pairingChanged() {
        guard case .none = environment.pairing() else { return }
        for press in presses where press.stage.isOpen { finish(press.key, .refused, reason: " reason=not_paired") }
    }

    /// Nothing counts down, is being sent or waits, and the next SOS would survive a restart. The updater asks before it
    /// restarts the daemon.
    func isSettledOnDisk() -> Bool {
        !savingAgain && !presses.contains { $0.stage.isOpen } && environment.store.isWorking()
    }

    // MARK: - One SOS, from the press to its end

    private func carry(_ key: String) { Task { await run(key) } }

    private func run(_ key: String) async {
        while let press = presses.first(where: { $0.key == key }), press.stage.isOpen {
            let age = self.age(press)
            if press.stage == .counting {
                if age < SosRules.countdown {
                    await nap(key, SosRules.countdown - age)
                } else {
                    change(key) { $0.stage = .waiting }
                }
                continue
            }
            guard age < SosRules.giveUpAfter else { return finish(key, .expired) }

            var outcome = SosRules.Outcome.retry
            switch environment.pairing() {
            case .none: return finish(key, .refused, reason: " reason=not_paired")
            case .unreadable: break
            case .paired(let identity):
                // Never send one family's SOS with another pairing.
                guard identity.deviceId == press.deviceId, identity.childId == press.childId else {
                    return finish(key, .refused, reason: " reason=other_pairing")
                }
                outcome = await environment.send(press, identity)
            }
            switch outcome {
            case .delivered: return finish(key, .sent)
            case .refused: return finish(key, .refused, reason: " reason=server")
            case .retry:
                change(key) { $0.attempts += 1 }
                await nap(key, SosDeliveryPolicy.delay(afterAttempts: press.attempts + 1, age: age, jitter: environment.jitter()))
            }
        }
    }

    /// A wait that `connectionReturned` and `cancel` can end early.
    private func nap(_ key: String, _ seconds: TimeInterval) async {
        let sleep = environment.sleep
        let task = Task { try await sleep(seconds) }
        naps[key] = task
        _ = await task.result
        naps[key] = nil
    }

    private func finish(_ key: String, _ stage: SosPress.Stage, reason: String = "") {
        guard let press = presses.first(where: { $0.key == key }), press.stage.isOpen else { return }
        change(key) { $0.stage = stage }
        settledAt[key] = environment.now()
        naps[key]?.cancel()
        environment.log("event=sos_\(stage.rawValue)\(reason) tries=\(press.attempts + (stage == .sent ? 1 : 0))")
    }

    private func change(_ key: String, _ edit: (inout SosPress) -> Void) {
        guard let index = presses.firstIndex(where: { $0.key == key }) else { return }
        edit(&presses[index])
        save()
    }

    /// A disk that refuses must not stop the SOS: it is still sent. The disk is asked again until it agrees, because
    /// a restart would otherwise lose a waiting SOS, or send one that the child has cancelled.
    private func save() {
        do { try environment.store.save(presses) } catch {
            guard !savingAgain else { return }
            savingAgain = true
            environment.log("event=sos_save_failed")
            Task { await saveAgain() }
        }
    }

    private func saveAgain() async {
        while true {
            try? await Task.sleep(nanoseconds: UInt64(environment.saveAgainAfter * 1_000_000_000))
            if (try? environment.store.save(presses)) != nil { break }
        }
        savingAgain = false
        environment.log("event=sos_saved_late")
    }

    private func newest(of user: UInt32) -> SosPress? {
        presses.filter { $0.user == user }.max { $0.pressedAt < $1.pressedAt }
    }

    /// From the answer and not from the press: a late SOS is confirmed hours after it.
    private func secondsSinceSettled(_ press: SosPress) -> TimeInterval {
        settledAt[press.key].map { environment.now().timeIntervalSince($0) } ?? 0
    }

    private func age(_ press: SosPress) -> TimeInterval {
        press.age(now: environment.now(), moment: environment.moment())
    }
}

extension SosDesk.Environment {
    public static func live(log: @escaping (String) -> Void = AgentLog.write) -> SosDesk.Environment {
        SosDesk.Environment(
            pairing: {
                if let identity = AgentRuntime.loadIdentity() { return .paired(identity) }
                return AgentIdentityStore.holdsPairingIds ? .unreadable : .none
            },
            now: { Date() },
            moment: { SosMoment.now() },
            // This clock also runs while the Mac sleeps.
            sleep: { try await ContinuousClock().sleep(for: .seconds($0)) },
            jitter: { Double.random(in: -1...1) },
            send: { await SosSender.send($0, identity: $1) },
            store: SosStore(),
            log: log
        )
    }
}
