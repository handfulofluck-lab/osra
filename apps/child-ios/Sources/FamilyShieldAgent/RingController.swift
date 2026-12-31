import Combine
import Foundation

@MainActor
public final class RingController: ObservableObject {
    public static let shared = RingController()
    @Published public private(set) var state: RingState?
    public var requiresPin: Bool {
        guard let state else { return false }
        return !history.contains(state.commandId)
    }
    private let backend: RingBackend
    private let store: RingStore
    private let history: RingHistory
    private let reporter: RingAlertReporting
    private let now: () -> Date
    private let monotonic: () -> TimeInterval
    private let bootSession: () -> TimeInterval?
    private let sleep: (TimeInterval) async throws -> Void
    private var restarted = true
    private var lastScheduledIDs: Set<UUID>?
    private var lastDismissalMonotonic: TimeInterval?
    private var observationTask: Task<Void, Never>?
    private var deadlineTask: Task<Void, Never>?
    private var deadlineGeneration = 0
    private var operationGeneration = 0
    private var resumeTask: Task<RingCommandError?, Never>?
    private var resumeToken = 0
    private let audioPlayer: RingAudioPlaying
    private var schedulingCommandId: UUID?
    /// Alarms that iOS has been asked for and hasn't answered yet. Such an alarm can still come after a Stop.
    private var openSchedules = 0
    /// The newest `start` that still runs. A ring is stored only once iOS has answered. When a newer `start` is
    /// through, an older one that still waits doesn't become the newest again: it is overtaken.
    private var newestStart: (call: Int, id: UUID)?
    private var startCalls = 0
    /// A Stop for `ring`, which was just being set, that iOS refused for the ring before it. The same Stop asked again
    /// still means that one, as long as no newer ring is being set.
    private var unfinishedStop: (ring: UUID, before: UUID)?

    public init(backend: RingBackend? = nil, store: RingStore = UserDefaultsRingStore(),
                history: RingHistory = UserDefaultsRingHistory(), reporter: RingAlertReporting? = nil,
                audioPlayer: RingAudioPlaying? = nil,
                now: @escaping () -> Date = Date.init,
                monotonic: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
                bootSession: @escaping () -> TimeInterval? = { RingBootSession.current() },
                sleep: @escaping (TimeInterval) async throws -> Void = { seconds in
                    try await ContinuousClock().sleep(for: .seconds(seconds))
                }) {
        self.backend = backend ?? AlarmKitRingBackend()
        self.store = store
        self.history = history
        self.reporter = reporter ?? RingAlertReporter()
        self.audioPlayer = audioPlayer ?? RingAudioPlayer()
        self.now = now
        self.monotonic = monotonic
        self.bootSession = bootSession
        self.sleep = sleep
        observationTask = Task { [weak self] in
            guard let self else { return }
            let updates = await self.backend.updates()
            for await ids in updates {
                await self.process(scheduledIDs: ids)
            }
        }
    }

    public func enterBackground() async {
        do {
            await process(scheduledIDs: try await backend.scheduledIDs())
        } catch { }
    }

    public func start(commandId: String) async -> RingCommandError? {
        guard let id = UUID(uuidString: commandId) else { return .invalidCommand }
        return await start(id)
    }

    public func start(_ id: UUID) async -> RingCommandError? {
        startCalls += 1
        let call = startCalls
        // A ring that is over, or that is on already, isn't being set.
        if !history.contains(id), !isOn(id) { newestStart = (call, id) }
        defer { if newestStart?.call == call { newestStart = nil } }
        await drainReports()
        guard !history.contains(id) else { return nil }
        if let current = state ?? store.load(), current.commandId == id, current.stopSource == nil {
            state = current
            _ = await resume()
            return nil
        }
        guard backend.available else { return .unsupportedOS }
        guard newestStart?.call == call else { return nil }
        cancelResumeTask()
        operationGeneration += 1
        let generation = operationGeneration
        guard await backend.requestAuthorization() else { return .authorizationDenied }
        guard generation == operationGeneration else { return nil }
        cancelDeadline()
        let previous = state ?? store.load()
        if let previous, previous.commandId != id, previous.stopSource == nil {
            do {
                try await backend.stop(previous.commandId)
            } catch { }
            await audioPlayer.stop()
            guard generation == operationGeneration else { return nil }
        }
        // #1806: only here, where a new ring replaces everything before it. Setting a ring's alarm again never clears.
        backend.clearAlarms(except: id)
        schedulingCommandId = id
        defer { schedulingCommandId = nil }
        do {
            try await schedule(id, until: nil)
        } catch {
            if generation == operationGeneration {
                await restoreReplacement(previous, generation: generation)
            } else {
                try? await backend.stop(id)
            }
            return .scheduleFailed
        }
        guard generation == operationGeneration else {
            try? await backend.stop(id)
            return nil
        }
        let startedAt = now()
        let next = RingState(commandId: id, startedAt: startedAt,
                             endAt: startedAt.addingTimeInterval(RingPolicy.duration),
                             monotonicStart: monotonic(), bootSession: bootSession())
        store.save(next)
        state = next
        restarted = false
        lastScheduledIDs = [id]
        lastDismissalMonotonic = nil
        await startAudioIfActive()
        guard generation == operationGeneration,
              state?.commandId == id, state?.stopSource == nil else { return nil }
        armDeadline()
        return nil
    }

    private func restoreReplacement(_ previous: RingState?, generation: Int) async {
        guard let previous else {
            store.save(nil)
            state = nil
            return
        }
        var restored = previous
        if restored.stopSource != nil && !history.contains(restored.commandId) {
            restored.stopSource = nil
        }
        state = restored
        store.save(restored)
        if restored.stopSource == nil {
            do {
                if try await !backend.scheduledIDs().contains(restored.commandId) {
                    schedulingCommandId = restored.commandId
                    defer { schedulingCommandId = nil }
                    try await schedule(restored.commandId, until: restored.endAt)
                }
                guard generation == operationGeneration, state?.commandId == restored.commandId else {
                    if !isActive(restored.commandId) { try? await backend.stop(restored.commandId) }
                    return
                }
                lastScheduledIDs = [restored.commandId]
            } catch {
                lastScheduledIDs = nil
            }
        } else {
            lastScheduledIDs = []
        }
        armDeadline()
        if restored.stopSource == nil {
            await startAudioIfActive()
        }
    }

    @discardableResult
    public func stop(_ trigger: RingTrigger, commandId: UUID? = nil) async -> RingCommandError? {
        // A ring that is just being set isn't stored yet, but the parent's Stop counts for it: it must not come any more,
        // and the next Stop for it has to be answered too. A new ring replaces the one before it, so both are stopped.
        if trigger == .parentCommand, let newest = newestStart?.id, commandId == nil || commandId == newest,
           !isOn(newest) {
            newestStart = nil
            history.record(newest)
            if let before = state ?? store.load() { unfinishedStop = (newest, before.commandId) }
            return await stop(trigger)
        }
        guard let current = state ?? store.load() else {
            if let commandId {
                // The Parent app names the ring. One that this phone has already ended is asked about again when
                // something was left the first time.
                guard history.contains(commandId) else { return .invalidCommand }
                return trigger == .parentCommand ? nothingElseWaits() : nil
            }
            return trigger == .parentCommand ? await stopWithoutARing() : nil
        }
        if let commandId, commandId != current.commandId {
            if let unfinishedStop, trigger == .parentCommand, unfinishedStop == (commandId, current.commandId),
               current.stopSource == nil, newestStart == nil {
                return await stop(trigger)
            }
            // Nothing is on: only the news about another ring still waits to be sent. As above, look again.
            guard trigger == .parentCommand, current.stopSource != nil, history.contains(commandId) else { return .invalidCommand }
            return nothingElseWaits()
        }
        if let pending = current.stopSource {
            guard trigger == .parentCommand || pending == RingPolicy.stopSource(for: trigger) else { return nil }
            if let error = await resume() { return error }
            // The app was closed in the middle of the first Stop, and the ring is on again.
            if isActive(current.commandId) { return await stop(trigger, commandId: current.commandId) }
            return nothingElseWaits()
        }
        guard let source = RingPolicy.stopSource(for: trigger),
              let event = RingPolicy.event(for: trigger) else { return nil }
        cancelResumeTask()
        operationGeneration += 1
        let generation = operationGeneration
        var stopped = current
        stopped.stopSource = source
        state = stopped
        store.save(stopped)
        cancelDeadline()
        do {
            try await backend.stop(current.commandId)
        } catch {
            guard generation == operationGeneration else { return .stopFailed }
            state = current
            store.save(current)
            armDeadline()
            return .stopFailed
        }
        guard generation == operationGeneration else { return nothingElseWaits(cancelled: current.commandId) }
        // This ring's own alarm was just cancelled above. Nothing older may still wait either; a second Stop looks again.
        let left = nothingElseWaits(cancelled: current.commandId)
        history.record(current.commandId)
        lastScheduledIDs = []
        state = stopped
        store.save(stopped)
        #if os(iOS)
        RingNotifier.cancel()
        #endif
        await audioPlayer.stop()
        await report(event, for: stopped, generation: generation)
        return left
    }

    /// "Stopped" is said only when this finds nothing: no alarm but that of a newer ring, and none that is still being
    /// set. It is asked again at every Stop, because the server hearing that a ring is over says nothing about alarms.
    /// `cancelled` is a ring whose alarm was cancelled right before; it isn't cancelled twice.
    private func nothingElseWaits(cancelled: UUID? = nil) -> RingCommandError? {
        let newer = schedulingCommandId ?? state.flatMap { $0.stopSource == nil ? $0.commandId : nil }
        let cleared = backend.clearAlarms(except: newer ?? cancelled)
        return cleared && openSchedules == 0 ? nil : .stopFailed
    }

    private func isOn(_ id: UUID) -> Bool {
        guard let current = state ?? store.load() else { return false }
        return current.commandId == id && current.stopSource == nil
    }

    private func isActive(_ id: UUID) -> Bool {
        state?.commandId == id && state?.stopSource == nil
    }

    private func schedule(_ id: UUID, until: Date?) async throws {
        openSchedules += 1
        defer { openSchedules -= 1 }
        try await backend.schedule(id, until: until)
    }

    /// The parent's Stop with no ring stored: an alarm can wait all the same, or a ring is just being set. That ring
    /// takes itself back, but only a later Stop can see that it did.
    private func stopWithoutARing() async -> RingCommandError? {
        cancelResumeTask()
        operationGeneration += 1
        let cleared = backend.clearAlarms(except: nil)
        let settled = openSchedules == 0
        await audioPlayer.stop()
        return cleared && settled ? nil : .stopFailed
    }

    public func stopForUnpair() async {
        newestStart = nil
        cancelResumeTask()
        operationGeneration += 1
        let generation = operationGeneration
        cancelDeadline()
        guard let current = state ?? store.load() else {
            if generation == operationGeneration {
                backend.clearAlarms(except: nil)
                store.save(nil)
                state = nil
                reporter.clear()
                UserDefaultsRingHistory.clear()
                #if os(iOS)
                RingNotifier.cancel()
                #endif
            }
            return
        }
        do {
            try await backend.stop(current.commandId)
            guard generation == operationGeneration else { return }
            backend.clearAlarms(except: current.commandId)
            store.save(nil)
            state = nil
            lastScheduledIDs = []
            history.remove(current.commandId)
            reporter.clear()
            UserDefaultsRingHistory.clear()
            #if os(iOS)
            RingNotifier.cancel()
            #endif
            await audioPlayer.stop()
        } catch {
            if generation == operationGeneration {
                state = current
                store.save(current)
            }
        }
    }

    public func stopForConsentWithdrawal() async {
        await stopForUnpair()
    }

    @discardableResult
    public func resume() async -> RingCommandError? {
        if let resumeTask { return await resumeTask.value }
        resumeToken += 1
        let token = resumeToken
        let task = Task { await self.performResume() }
        resumeTask = task
        let result = await task.value
        if resumeToken == token { resumeTask = nil }
        return result
    }

    private func performResume() async -> RingCommandError? {
        guard let restored = store.load() else {
            state = nil
            return nil
        }
        let isRestarted = restored.bootSession.map { $0 != bootSession() } ?? (monotonic() < restored.monotonicStart)
        let sameActive = state?.commandId == restored.commandId
            && state?.stopSource == nil
            && restored.stopSource == nil
            && !isRestarted
        if !sameActive {
            operationGeneration += 1
            lastScheduledIDs = nil
            lastDismissalMonotonic = nil
        }
        let generation = operationGeneration
        state = restored
        restarted = isRestarted
        if let source = restored.stopSource {
            let event = event(for: source)
            if history.contains(restored.commandId) {
                cancelDeadline()
                do {
                    if try await backend.scheduledIDs().contains(restored.commandId) {
                        try await backend.stop(restored.commandId)
                    }
                } catch {
                    return .stopFailed
                }
                #if os(iOS)
                RingNotifier.cancel()
                #endif
                await audioPlayer.stop()
                await report(event, for: restored, generation: generation)
                return nil
            }
            var active = restored
            active.stopSource = nil
            state = active
            store.save(active)
            await startAudioIfActive()
            guard generation == operationGeneration,
                  state?.commandId == restored.commandId, state?.stopSource == nil else { return nil }
            armDeadline()
            do {
                if try await !backend.scheduledIDs().contains(restored.commandId) {
                    history.record(restored.commandId)
                    cancelDeadline()
                    #if os(iOS)
                    RingNotifier.cancel()
                    #endif
                    await report(event, for: restored, generation: generation)
                }
            } catch {
                if generation == operationGeneration { return .stopFailed }
            }
            return nil
        }
        if restarted {
            await timeoutAfterRestart(restored)
        } else {
            await startAudioIfActive()
            guard generation == operationGeneration,
                  state?.commandId == restored.commandId, state?.stopSource == nil else { return nil }
            armDeadline()
            await drainReports()
            lastScheduledIDs = [restored.commandId]
            do {
                await process(scheduledIDs: try await backend.scheduledIDs())
            } catch { }
        }
        return nil
    }

    private func event(for source: RingStopSource) -> RingEventState {
        switch source {
        case .pinVerified: return .pinStopped
        case .parentCommand: return .parentStopped
        case .timeout: return .timedOut
        }
    }

    private func trigger(for state: RingEventState) -> RingTrigger? {
        switch state {
        case .pinStopped: return .pinVerified
        case .parentStopped: return .parentCommand
        case .timedOut: return .timeout
        case .childDismissed: return nil
        }
    }

    private func report(_ event: RingEventState, for current: RingState, generation: Int? = nil) async {
        let expectedGeneration = generation ?? operationGeneration
        let afterRestart = restarted || (event == .timedOut && current.bootSession.map { $0 != bootSession() } == true)
        let outcome = await reporter.report(state: event, ringId: current.commandId,
                                            dismissalCount: current.dismissalCount, afterRestart: afterRestart)
        if outcome == .consentWithdrawn {
            await stopForConsentWithdrawal()
            return
        }
        guard expectedGeneration == operationGeneration, state?.commandId == current.commandId else { return }
        if event == .timedOut, case .resume(let seconds) = outcome {
            await applyResume(current, seconds: seconds, generation: expectedGeneration)
            return
        }
        guard outcome == .delivered, event != .childDismissed else { return }
        if current.stopSource == nil, let trigger = trigger(for: event) {
            await stop(trigger, commandId: current.commandId)
        } else {
            store.save(nil)
            state = nil
        }
    }

    private func timeoutAfterRestart(_ current: RingState) async {
        let generation = operationGeneration
        let outcome = await reporter.report(state: .timedOut, ringId: current.commandId,
                                            dismissalCount: current.dismissalCount, afterRestart: true)
        guard generation == operationGeneration,
              state?.commandId == current.commandId, state?.stopSource == nil else { return }
        switch outcome {
        case .delivered:
            await stop(.timeout, commandId: current.commandId)
        case .resume(let seconds):
            await applyResume(current, seconds: seconds, generation: generation)
        case .consentWithdrawn:
            await stopForConsentWithdrawal()
        case .pending:
            var pending = current
            pending.endAt = RingPolicy.capEndAt(now().addingTimeInterval(RingPolicy.duration), startedAt: current.startedAt)
            pending.monotonicStart = monotonic()
            store.save(pending)
            state = pending
            restarted = false
            await startAudioIfActive()
            guard generation == operationGeneration,
                  state?.commandId == current.commandId, state?.stopSource == nil else { return }
            armDeadline()
            do {
                if try await !backend.scheduledIDs().contains(current.commandId) {
                    schedulingCommandId = current.commandId
                    defer { schedulingCommandId = nil }
                    let scheduleEnd = pending.endAt > now() ? pending.endAt : nil
                    try await schedule(current.commandId, until: scheduleEnd)
                }
                guard generation == operationGeneration,
                      state?.commandId == current.commandId, state?.stopSource == nil else {
                    if !isActive(current.commandId) { try? await backend.stop(current.commandId) }
                    return
                }
                lastScheduledIDs = [current.commandId]
            } catch { }
        }
    }

    private func applyResume(_ current: RingState, seconds: Int, generation: Int) async {
        guard generation == operationGeneration, state?.commandId == current.commandId else { return }
        let cappedEndAt = RingPolicy.capEndAt(now().addingTimeInterval(TimeInterval(seconds)), startedAt: current.startedAt)
        guard cappedEndAt > now() else {
            // The server asked us to resume, but the original 5-minute cap has already passed.
            cancelDeadline()
            try? await backend.stop(current.commandId)
            history.record(current.commandId)
            store.save(nil)
            state = nil
            lastScheduledIDs = []
            await audioPlayer.stop()
            return
        }
        history.remove(current.commandId)
        var resumed = current
        resumed.stopSource = nil
        resumed.endAt = cappedEndAt
        resumed.monotonicStart = monotonic() - (RingPolicy.duration - TimeInterval(seconds))
        store.save(resumed)
        state = resumed
        restarted = false
        await startAudioIfActive()
        guard generation == operationGeneration,
              state?.commandId == current.commandId, state?.stopSource == nil else { return }
        armDeadline()
        do {
            if try await !backend.scheduledIDs().contains(current.commandId) {
                schedulingCommandId = current.commandId
                defer { schedulingCommandId = nil }
                try await schedule(current.commandId, until: resumed.endAt)
            }
            guard generation == operationGeneration, state?.commandId == current.commandId else {
                if !isActive(current.commandId) { try? await backend.stop(current.commandId) }
                return
            }
            lastScheduledIDs = [current.commandId]
        } catch {
            if generation == operationGeneration { lastScheduledIDs = nil }
        }
    }

    private func drainReports() async {
        for event in reporter.pendingEvents() {
            let generation = operationGeneration
            let outcome = await reporter.report(state: event.state, ringId: event.ringId,
                                                dismissalCount: event.dismissalCount, afterRestart: event.afterRestart)
            if outcome == .consentWithdrawn {
                await stopForConsentWithdrawal()
                return
            }
            if outcome == .pending { break }
            if event.state == .timedOut, case .resume(let seconds) = outcome,
               generation == operationGeneration,
               let current = state, current.commandId == event.ringId {
                await applyResume(current, seconds: seconds, generation: generation)
            } else if outcome == .delivered, event.state != .childDismissed,
                      generation == operationGeneration, state?.commandId == event.ringId {
                if state?.stopSource == nil, let trigger = trigger(for: event.state) {
                    await stop(trigger, commandId: event.ringId)
                } else {
                    store.save(nil)
                    state = nil
                }
            }
        }
    }

    private func cancelResumeTask() {
        resumeToken += 1
        resumeTask?.cancel()
        resumeTask = nil
    }

    private func cancelDeadline() {
        deadlineGeneration += 1
        deadlineTask?.cancel()
        deadlineTask = nil
    }

    private func armDeadline() {
        cancelDeadline()
        guard let current = state, current.stopSource == nil else { return }
        let elapsed = monotonic() - current.monotonicStart
        let remaining = restarted
            ? max(0, current.endAt.timeIntervalSince(now()))
            : max(0, RingPolicy.duration - elapsed)
        let id = current.commandId
        let generation = deadlineGeneration
        deadlineTask = Task { [weak self] in
            do {
                try await self?.sleep(remaining)
            } catch {
                return
            }
            guard let self, !Task.isCancelled else { return }
            guard generation == self.deadlineGeneration,
                  let current = self.state, current.commandId == id, current.stopSource == nil else { return }
            // #1744: the wait is over and this task now does the timeout's work. `stop()` and
            // `armDeadline()` both start with `cancelDeadline()`, which cancels `deadlineTask`; while the
            // handle still pointed at this task that cancelled the task doing the stop, and the "timed
            // out" report was then sent from a cancelled task. `URLSession` refuses a request from a
            // cancelled task, so the report stayed pending until the next resume. Dropping the handle
            // here means a later `cancelDeadline()` has no waiting task to cancel; a newer operation is
            // still told apart by `deadlineGeneration` and `operationGeneration`, as before.
            self.deadlineTask = nil
            guard RingPolicy.hasTimedOut(current, nowWall: self.now(), nowMonotonic: self.monotonic(),
                                         restarted: self.restarted) else {
                self.armDeadline()
                return
            }
            if self.restarted {
                await self.timeoutAfterRestart(current)
            } else {
                await self.stop(.timeout)
            }
        }
    }

    public func process(scheduledIDs: Set<UUID>) async {
        let generation = operationGeneration
        await drainReports()
        guard let current = state, current.stopSource == nil else {
            if generation == operationGeneration { lastScheduledIDs = scheduledIDs }
            return
        }
        if RingPolicy.hasTimedOut(current, nowWall: now(), nowMonotonic: monotonic(), restarted: restarted) {
            if restarted {
                await timeoutAfterRestart(current)
            } else {
                await stop(.timeout)
            }
            if generation == operationGeneration { lastScheduledIDs = scheduledIDs }
            return
        }
        guard schedulingCommandId != current.commandId else { return }
        if scheduledIDs.contains(current.commandId) {
            if await backend.isAlerting(current.commandId) {
                await backend.cancelSentinels(for: current.commandId)
            }
            guard generation == operationGeneration,
                  state?.commandId == current.commandId, state?.stopSource == nil else { return }
            lastScheduledIDs = scheduledIDs
            return
        }

        // A schedule cancels and re-adds the chain. Its cancel snapshots can be delivered after
        // `schedulingCommandId` clears, so reconcile against the live backend before treating a
        // main-alarm-absent snapshot as a dismissal.
        let commandId = current.commandId
        let fresh: Set<UUID>
        do {
            fresh = try await backend.scheduledIDs()
        } catch {
            return
        }
        guard generation == operationGeneration,
              let refreshed = state, refreshed.commandId == commandId, refreshed.stopSource == nil else { return }
        if fresh.contains(commandId) {
            lastScheduledIDs = fresh
            return
        }
        guard lastScheduledIDs?.contains(commandId) == true else {
            lastScheduledIDs = fresh
            return
        }
        if restarted {
            await rearm(refreshed, generation: generation)
            return
        }
        if let lastDismissalMonotonic,
           monotonic() - lastDismissalMonotonic < RingPolicy.minimumDismissalInterval {
            // Suppress the duplicate report, not the re-arm: the ring must stay armed after every
            // main-alarm disappearance, even when the report is coalesced.
            await rearm(refreshed, generation: generation)
            return
        }
        lastDismissalMonotonic = monotonic()
        await rearmAndReportDismissal(refreshed, generation: generation)
    }

    /// Starts audio only while this ring is still the active, unstoppable ring. The concrete player is
    /// idempotent; this guard covers a stop that interleaves while an injected player's `start` is suspended.
    private func startAudioIfActive() async {
        let generation = operationGeneration
        guard let current = state, current.stopSource == nil else { return }
        await audioPlayer.start()
        guard generation == operationGeneration,
              state?.commandId == current.commandId, state?.stopSource == nil else {
            if let latest = state, latest.commandId != current.commandId {
                return
            }
            await audioPlayer.stop()
            return
        }
    }

    private func rearm(_ current: RingState, generation: Int) async {
        schedulingCommandId = current.commandId
        defer { schedulingCommandId = nil }
        do {
            try await schedule(current.commandId, until: current.endAt)
        } catch {
            return
        }
        guard generation == operationGeneration,
              state?.commandId == current.commandId, state?.stopSource == nil else {
            if !isActive(current.commandId) { try? await backend.stop(current.commandId) }
            return
        }
        lastScheduledIDs = [current.commandId]
        armDeadline()
        await startAudioIfActive()
    }

    private func rearmAndReportDismissal(_ current: RingState, generation: Int) async {
        schedulingCommandId = current.commandId
        defer { schedulingCommandId = nil }
        do {
            try await schedule(current.commandId, until: current.endAt)
        } catch {
            return
        }
        guard generation == operationGeneration,
              state?.commandId == current.commandId, state?.stopSource == nil else {
            if !isActive(current.commandId) { try? await backend.stop(current.commandId) }
            return
        }
        var dismissed = current
        dismissed.dismissalCount += 1
        dismissed.endAt = RingPolicy.capEndAt(dismissed.endAt, startedAt: dismissed.startedAt)
        store.save(dismissed)
        state = dismissed
        let outcome = await reporter.report(state: .childDismissed, ringId: current.commandId,
                                            dismissalCount: dismissed.dismissalCount)
        if outcome == .consentWithdrawn {
            await stopForConsentWithdrawal()
            return
        }
        guard generation == operationGeneration,
              state?.commandId == current.commandId, state?.stopSource == nil else { return }
        lastScheduledIDs = [current.commandId]
        armDeadline()
        await startAudioIfActive()
    }
}
