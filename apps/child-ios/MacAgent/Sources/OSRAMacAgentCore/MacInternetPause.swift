import FamilyShieldAgent
import Foundation
import OSRAMacAgentFilter

/// `pause_internet` and `resume_internet` on the Mac (roadmap 5.9, #990).
///
/// The daemon writes the pause into the policy file; the filter extension, another process, enforces it. So a
/// command is acknowledged only when the extension says it holds that policy, which it writes after ending the
/// connections the pause forbids. The order of events is `PauseSequencer`'s; this class does the reading,
/// writing and waiting.
///
///  * Confirmed within the wait: acknowledged as done.
///  * Not confirmed: `pending`, which is not acknowledged. The request is kept and takes effect when the filter
///    is back, and the server offers the command again meanwhile.
///  * No filter was ever installed on this Mac: a pause fails, out loud. There is nothing to wait for.
///
/// Lock and Unlock are not this class's: they go to the shared code, which answers that the Mac cannot yet.
public final class MacInternetPause: DeviceShielding, @unchecked Sendable {
    public struct Timing {
        /// The extension looks at the policy every two seconds.
        public var wait: TimeInterval
        public var step: TimeInterval

        public init(wait: TimeInterval = 10, step: TimeInterval = 0.5) {
            self.wait = wait
            self.step = step
        }
    }

    private let policyStore: PolicySnapshotStore
    private let livenessStore: FilterLivenessStore
    private let stateStore: PauseStateStore
    private let helplines: () -> [String]
    private let timing: Timing
    private let now: () -> Date
    private let sleep: (TimeInterval) async -> Void
    private let log: (String) -> Void

    public init(policyStore: PolicySnapshotStore = PolicySnapshotStore(),
                livenessStore: FilterLivenessStore = FilterLivenessStore(),
                stateStore: PauseStateStore = PauseStateStore(),
                helplines: @escaping () -> [String] = { HelplineStore.domains() },
                timing: Timing = Timing(),
                now: @escaping () -> Date = { Date() },
                sleep: @escaping (TimeInterval) async -> Void = {
                    try? await Task.sleep(nanoseconds: UInt64($0 * 1_000_000_000))
                },
                log: @escaping (String) -> Void) {
        self.policyStore = policyStore
        self.livenessStore = livenessStore
        self.stateStore = stateStore
        self.helplines = helplines
        self.timing = timing
        self.now = now
        self.sleep = sleep
        self.log = log
    }

    // MARK: - Commands

    /// The filter stops every website by itself, so `blockAllWebContent` changes nothing on a Mac.
    public func shield(_ set: ShieldSet, blockAllWebContent: Bool) async -> ShieldOutcome {
        guard set == .internet else {
            return await LiveDeviceShield().shield(set, blockAllWebContent: blockAllWebContent)
        }
        guard livenessStore.read() != nil else {
            log("event=pause_failed reason=no_filter")
            return .failed("filter_not_installed")
        }
        return await ask(.paused, done: .applied)
    }

    public func unshield(_ set: ShieldSet) async -> ShieldOutcome {
        guard set == .internet else { return await LiveDeviceShield().unshield(set) }
        // Never refused (#990): a Resume that is turned away leaves a Mac paused with no way back. With no filter
        // on this Mac nothing is paused, so writing it down is all there is to do.
        let outcome = await ask(.unpaused, done: .cleared)
        return outcome == .pending && livenessStore.read() == nil ? .cleared : outcome
    }

    private func ask(_ desired: PauseState.Desired, done: ShieldOutcome) async -> ShieldOutcome {
        let current = stateStore.read()
        let state: PauseState
        if let current, current.desired == desired, !current.isApplied {
            // The server offering the same command again. A new operation here would move the 24-hour end.
            state = current
        } else {
            state = PauseSequencer.accept(desired, current: current,
                                          filterRunning: filterVersion() != nil, now: now()).state
        }
        do {
            // The policy first: if it cannot be written, the request is not recorded as taken.
            try publish(state)
            try stateStore.write(state)
        } catch {
            log("event=\(desired == .paused ? "pause" : "resume")_failed reason=write")
            return .failed("policy_not_written")
        }

        var waited: TimeInterval = 0
        while true {
            if confirm() { return done }
            guard waited < timing.wait else { break }
            await sleep(timing.step)
            waited += timing.step
        }
        log("event=\(desired == .paused ? "pause" : "resume")_pending op=\(state.op)")
        return .pending
    }

    // MARK: - Every cycle

    /// Run at start and every minute, before anything that needs the network.
    public func reconcile() {
        guard var state = stateStore.read() else {
            // No record of a pause is no pause: a lost file must never leave a child offline.
            if policyStore.read()?.policy.pausedInternet == true {
                do {
                    try publish(nil)
                    log("event=pause_ended reason=no_record")
                } catch {
                    log("event=resume_failed reason=write")
                }
            }
            return
        }
        if let end = state.pausedUntil, now() >= end {
            state = PauseSequencer.accept(.unpaused, current: state, filterRunning: filterVersion() != nil,
                                          now: now()).state
            log("event=pause_ended reason=time_limit")
        }
        do {
            try publish(state)
            try stateStore.write(state)
        } catch {
            log("event=pause_reconcile_failed")
            return
        }
        _ = confirm()
    }

    /// The Mac belongs to no family any more: nothing stays paused or blocked. The loop calls this on every cycle
    /// without a pairing, so a failure is tried again, and a start finds what a crash left behind. False on failure.
    @discardableResult
    public func release() -> Bool {
        stateStore.clear()
        // Nothing was ever published on a Mac that was never paired; do not create the file for it. A file that
        // cannot be read is replaced: a running filter keeps the last policy it read.
        guard FileManager.default.fileExists(atPath: policyStore.url.path) else { return true }
        do {
            if try MacPolicyPublisher.clear(store: policyStore, now: now()).changed { log("event=policy_released") }
            return true
        } catch {
            log("event=policy_release_failed")
            return false
        }
    }

    // MARK: - Parts

    private func publish(_ state: PauseState?) throws {
        try MacPolicyPublisher.publishPause(until: state?.pausedUntil, helplines: helplines(),
                                            store: policyStore, now: now())
    }

    /// The policy version a running filter says it holds.
    private func filterVersion() -> Int? {
        let liveness = livenessStore.read()
        guard FilterObservation.provider(liveness: liveness, now: now()) == .running else { return nil }
        return liveness?.appliedPolicyVersion
    }

    /// Whether the parent's last request is in force, recording it the first time it is. The policy on disk
    /// always carries that request, so a filter that holds exactly that version has confirmed it.
    private func confirm() -> Bool {
        guard let state = stateStore.read(), let held = filterVersion(), held == policyStore.read()?.version else {
            return false
        }
        guard !state.isApplied else { return true }
        let next = PauseSequencer.confirm(op: state.op, version: held, current: state).state
        do {
            try stateStore.write(next)
        } catch {
            return false
        }
        log("event=\(state.desired == .paused ? "pause" : "resume")_applied op=\(state.op) version=\(held)")
        return true
    }
}
