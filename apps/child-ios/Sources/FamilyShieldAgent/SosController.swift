import Combine
import CoreLocation
import Foundation
import Network

/// Everything an SOS needs from outside, so the tests run it with a fake clock, server and position.
@MainActor
struct SosEnvironment {
    var identity: () -> AgentIdentity? = { AgentIdentityStore.load() }
    var now: () -> Date = { Date() }
    var clock: () -> SosClock? = { SosClock.now() }
    var sleep: (TimeInterval) async throws -> Void = { try await Task.sleep(nanoseconds: UInt64($0 * 1_000_000_000)) }
    var jitter: () -> Double = { Double.random(in: -1...1) }
    var send: (SosRecord) async -> SosDeliveryPolicy.Outcome = { record in
        guard let request = record.request(), let answer = try? await AlertReporter.send(request) else { return .retry }
        return SosDeliveryPolicy.outcome(status: answer.status, body: answer.body)
    }
    /// The position the phone already has, and one fresh position. Both nil without permission.
    var cachedFix: @MainActor () -> CLLocation? = { LocationController.shared.sosCachedFix }
    var freshFix: @MainActor () async -> CLLocation? = { await LocationController.shared.sosFreshFix() }
    /// Puts a fresh position on the parent's map, by the upload every other position uses.
    var uploadFix: @MainActor (CLLocation) async -> Void = { await LocationController.shared.record([$0]) }
    /// Calls back whenever the phone gets a connection again.
    var watchConnection: @MainActor (@escaping @MainActor () -> Void) -> Void = { SosConnection.shared.watch($0) }
    var deviceModel = "iPhone"
    // Set by the host app (`SosBackgroundUploader.install`): a package test has no UIApplication.
    /// Asks iOS for time to finish; the result gives it back.
    var beginBackground: @MainActor () -> (@MainActor () -> Void) = { return {} }
    /// Hands the SOS to iOS, which sends it when there is a connection even while the app is suspended.
    var scheduleBackground: (SosRecord, TimeInterval) -> Void = { _, _ in }
    var cancelBackground: (String) -> Void = { _ in }
    /// Takes back from iOS everything whose SOS is no longer saved.
    var sweepBackground: @MainActor () -> Void = {}
}

/// #2030: the child's SOS on iPhone: countdown, send, queue. It belongs to the app and not to a screen, so a
/// countdown or a waiting SOS carries on when the screen closes or the phone is locked. It never reads the plan, the
/// rules or a lock: those must not stop an SOS.
@MainActor
public final class SosController: ObservableObject {
    public enum Phase: Equatable {
        case idle
        case counting(secondsLeft: Int)
        case cancelled
        case sending
        /// Saved on the phone, no answer from the server yet.
        case queued
        /// The server stored the alert. It says nothing about a parent having seen it.
        case delivered
        /// The server refused it, the pairing is gone, or a day passed.
        case failed
    }

    public static let shared = SosController()

    @Published public internal(set) var phase: Phase = .idle
    @Published private(set) var records: [SosRecord] = []

    var environment: SosEnvironment
    /// The press the screen talks about; older ones still waiting are sent without changing the screen.
    private var currentKey: String?
    private var failedRecord: SosRecord?
    private var deliveredAt: Date?
    /// The press whose countdown runs. It is on the phone already, but it waits for its five seconds and for Cancel.
    private var countingKey: String?
    private var countingSince: (date: Date, clock: SosClock?)?
    private var press = 0
    private var pressFired = false
    private var pressFix: CLLocation?
    private var inFlight = Set<String>()
    private var loop: Task<Void, Never>?
    private var watching = false

    init(environment: SosEnvironment? = nil) {
        self.environment = environment ?? SosEnvironment()
    }

    /// What the home screen says: the current press, or an older SOS that is still waiting.
    public var homePhase: Phase {
        switch phase {
        case .idle, .cancelled: return records.isEmpty ? .idle : .queued
        default: return phase
        }
    }

    // MARK: - The press

    /// Starts the countdown. A second quick tap changes nothing: one press, one SOS.
    public func start() {
        switch phase {
        case .counting, .sending: return
        case .idle, .cancelled, .queued, .delivered, .failed: break
        }
        press += 1
        pressFired = false
        pressFix = nil
        currentKey = nil
        failedRecord = nil
        SosPendingStore.failedAt = nil
        phase = .counting(secondsLeft: SosDeliveryPolicy.countdownSeconds)
        let mine = press
        // Read here and not in the task: the time until the task gets its first turn counts too.
        let pressedAt = environment.now()
        let tapClock = environment.clock()
        countingSince = (pressedAt, tapClock)
        let pairing = environment.identity()
        if let pairing {
            // On the phone from the first moment: if the app is closed before the countdown ends, the next launch
            // sends it as a late SOS. Without a pairing it has no family to go to.
            let record = SosRecord(identity: pairing, deviceModel: environment.deviceModel, pressedAt: pressedAt,
                                   tapClock: tapClock, fix: environment.cachedFix())
            countingKey = record.dedupeKey
            SosPendingStore.save(SosPendingStore.load() + [record])
        }
        let endBackground = environment.beginBackground()
        Task { await self.findPosition(mine) }
        Task {
            await self.countDown(mine, pressedAt: pressedAt, tapClock: tapClock, pairing: pairing)
            endBackground()
        }
    }

    /// Stops the countdown. Nothing was sent, and the position that was being read is dropped. In the first second
    /// (`cancelWaits`) it does nothing. A negative age means the phone's date moved, and then Cancel works at once.
    public func cancel() {
        guard case .counting = phase else { return }
        if let since = countingSince, (0..<SosDeliveryPolicy.cancelWaits).contains(age(since.date, since.clock)) { return }
        press += 1
        pressFix = nil
        dropCounting()
        phase = .cancelled
    }

    /// The child closed the result; a waiting SOS keeps waiting.
    public func close() {
        switch phase {
        case .cancelled, .delivered: phase = .idle
        case .idle, .counting, .sending, .queued, .failed: break
        }
    }

    /// "Try again" after a failure: the same SOS with the same key, or a new one when a day has passed.
    public func retry() {
        guard phase == .failed else { return }
        guard let record = failedRecord,
              SosDeliveryPolicy.shouldKeepTrying(age: age(record)) else {
            start()
            return
        }
        // Unpaired or paired anew since: this SOS has no family to go to, so the screen keeps saying it was not sent.
        guard let identity = environment.identity(), identity.deviceId == record.deviceId,
              identity.childId == record.childId else { return }
        failedRecord = nil
        SosPendingStore.failedAt = nil
        send(record)
    }

    /// iOS can freeze the app anywhere in here. The SOS then goes out when the app runs again, for as long as an SOS
    /// that waits for a connection would. Known limit: iOS does not start an app again that a person has closed, so
    /// the SOS of a closed app waits until OSRA Kids is opened.
    private func countDown(_ mine: Int, pressedAt: Date, tapClock: SosClock?, pairing: AgentIdentity?) async {
        for left in stride(from: SosDeliveryPolicy.countdownSeconds, to: 0, by: -1) {
            guard press == mine else { return }
            if age(pressedAt, tapClock) > SosDeliveryPolicy.frozenAfter { break }
            phase = .counting(secondsLeft: left)
            do { try await environment.sleep(1) } catch { return }
        }
        guard press == mine else { return }
        let now = environment.now()
        guard SosDeliveryPolicy.shouldKeepTrying(age: age(pressedAt, tapClock)),
              let identity = environment.identity(),
              // Paired to another family during the freeze: this press has no family to go to.
              pairing == nil || (pairing?.deviceId == identity.deviceId && pairing?.childId == identity.childId) else {
            pressFix = nil
            dropCounting()
            phase = .failed
            return
        }
        pressFired = true
        let record = SosRecord(identity: identity, deviceModel: environment.deviceModel, pressedAt: pressedAt,
                               now: now, tapClock: tapClock, fix: SosLocation.newest(pressFix, environment.cachedFix()))
        if let fix = pressFix { Task { await self.environment.uploadFix(fix) } }
        await send(record).value
    }

    /// Uses the five seconds to get a fresh position. The alert never waits for it: one that comes later goes to the
    /// parent's map by itself.
    private func findPosition(_ mine: Int) async {
        guard let fix = await environment.freshFix(), press == mine else { return }
        if pressFired { await environment.uploadFix(fix) } else { pressFix = fix }
    }

    // MARK: - Sending

    /// The waiting ones, and the press whose countdown runs. That one is taken from the phone and not from memory:
    /// unpairing empties the list there, and it must not come back.
    private func save() {
        SosPendingStore.save(records + SosPendingStore.load().filter { $0.dedupeKey == countingKey })
    }

    private func dropCounting() {
        guard let key = countingKey else { return }
        countingKey = nil
        SosPendingStore.save(SosPendingStore.load().filter { $0.dedupeKey != key })
    }

    /// Everything saved except the press whose countdown runs: that one still belongs to the child's Cancel.
    private func loadWaiting() {
        let known = Set(records.map(\.dedupeKey) + [countingKey].compactMap { $0 })
        records.append(contentsOf: SosPendingStore.load().filter { !known.contains($0.dedupeKey) })
    }

    /// Saved first, then sent, so an app that dies in between still has it. The task ends with the first try.
    @discardableResult
    private func send(_ record: SosRecord) -> Task<Void, Never> {
        dropForeign()
        currentKey = record.dedupeKey
        countingKey = nil // the finished record, with the newest position, replaces the one from the press
        records.append(record)
        save()
        phase = .sending
        let endBackground = environment.beginBackground()
        return Task {
            await self.attempt(record.dedupeKey)
            self.keepTrying(immediately: false)
            endBackground()
        }
    }

    /// At launch, when the app opens, on a push wake and when the connection returns: send what is waiting, now.
    public func resume() {
        environment.sweepBackground()
        loadWaiting()
        if phase == .delivered, let deliveredAt, environment.now().timeIntervalSince(deliveredAt) > 60 * 60 {
            phase = .idle // an hour-old "Alert sent" must not read as an answer to a new emergency
        }
        endOldFailure()
        speakAboutSaved()
        keepTrying(immediately: true)
    }

    /// A day-old failure ends, on the screen and on the phone. A failure without a saved time (unpaired) stays.
    private func endOldFailure() {
        guard let failedAt = SosPendingStore.failedAt,
              !SosDeliveryPolicy.shouldKeepTrying(age: abs(environment.now().timeIntervalSince(failedAt))) else { return }
        SosPendingStore.failedAt = nil
        guard phase == .failed else { return }
        failedRecord = nil
        phase = .idle
    }

    /// After a relaunch the screen has nothing of its own to say yet: then the last press speaks, failed or waiting.
    private func speakAboutSaved() {
        guard phase == .idle else { return }
        if SosPendingStore.failedAt != nil {
            phase = .failed
        } else if let newest = records.max(by: { $0.pressedAt < $1.pressedAt }) {
            currentKey = newest.dedupeKey
            phase = .queued
        }
    }

    private func keepTrying(immediately: Bool) {
        loop?.cancel()
        guard !records.isEmpty else { return }
        if !watching {
            watching = true
            environment.watchConnection { [weak self] in
                guard let self, !self.records.isEmpty else { return }
                self.keepTrying(immediately: true)
            }
        }
        loop = Task {
            var now = immediately
            while !Task.isCancelled, let next = self.records.max(by: { $0.pressedAt < $1.pressedAt }) {
                if !now {
                    do { try await self.environment.sleep(self.delay(next)) } catch { return }
                }
                now = false
                guard !Task.isCancelled else { return }
                // Newest first: an old SOS on a slow connection must not hold back the one just pressed.
                for record in self.records.sorted(by: { $0.pressedAt > $1.pressedAt }) {
                    await self.attempt(record.dedupeKey)
                }
            }
        }
    }

    private func age(_ record: SosRecord) -> TimeInterval { age(record.pressedAt, record.tapClock) }

    private func age(_ pressedAt: Date, _ tapClock: SosClock?) -> TimeInterval {
        SosDeliveryPolicy.age(now: environment.now(), pressedAt: pressedAt, clock: environment.clock(), tapClock: tapClock)
    }

    private func delay(_ record: SosRecord) -> TimeInterval {
        SosDeliveryPolicy.delay(afterAttempts: record.attempts,
                                age: age(record),
                                jitter: environment.jitter())
    }

    func attempt(_ key: String) async {
        guard !inFlight.contains(key) else { return }
        dropForeign() // never send one family's SOS with another pairing
        guard let record = records.first(where: { $0.dedupeKey == key }) else { return }
        guard SosDeliveryPolicy.shouldKeepTrying(age: age(record)) else {
            finish(key, .failed)
            return
        }
        inFlight.insert(key)
        let send = environment.send
        // Its own task: restarting the loop must not cut off a request that is already on its way.
        let outcome = await Task { await send(record) }.value
        inFlight.remove(key)
        settle(key, outcome)
    }

    /// The phone was unpaired or paired anew. What waited for the old family goes now, not at the next try.
    func pairingCleared() {
        dropForeign(unpaired: true)
        environment.sweepBackground()
    }

    /// Drops every SOS that belongs to no pairing of this phone. All at once: ending them one by one would save the
    /// others again, with their position. Without an identity the saved list decides, because the Keychain can be
    /// unreadable for a moment and `AgentIdentityStore.clear` empties the list. After a clear nothing is in doubt.
    private func dropForeign(unpaired: Bool = false) {
        guard !records.isEmpty else { return }
        let belongs: (SosRecord) -> Bool
        if let identity = environment.identity() {
            belongs = { $0.deviceId == identity.deviceId && $0.childId == identity.childId }
        } else {
            let saved = unpaired ? [] : Set(SosPendingStore.load().map(\.dedupeKey))
            belongs = { saved.contains($0.dedupeKey) }
        }
        let foreign = records.filter { !belongs($0) }
        guard !foreign.isEmpty else { return }
        records.removeAll { !belongs($0) }
        save()
        for record in foreign {
            environment.cancelBackground(record.dedupeKey)
            if record.dedupeKey == currentKey {
                phase = .failed
                failedRecord = record
            }
        }
    }

    private func settle(_ key: String, _ outcome: SosDeliveryPolicy.Outcome) {
        // Unpaired while the try was on its way: it must not be saved or given to iOS again.
        if outcome == .retry { dropForeign() }
        guard let index = records.firstIndex(where: { $0.dedupeKey == key }) else { return }
        switch outcome {
        case .delivered: finish(key, .delivered)
        case .refused: finish(key, .failed)
        case .retry:
            records[index].attempts += 1
            save()
            if key == currentKey, phase == .sending { phase = .queued }
            environment.scheduleBackground(records[index], delay(records[index]))
        }
    }

    private func finish(_ key: String, _ result: Phase) {
        guard let index = records.firstIndex(where: { $0.dedupeKey == key }) else { return }
        let record = records.remove(at: index)
        dropForeign()
        save()
        environment.cancelBackground(key)
        guard key == currentKey else { return }
        phase = result
        if result == .delivered {
            deliveredAt = environment.now()
        } else {
            failedRecord = record
            SosPendingStore.failedAt = environment.now()
        }
    }

    /// iOS finished an upload it was given. No answer means one more try now, freshly signed: the signature of an
    /// upload that waited for a connection is often too old by the time it is sent.
    func backgroundFinished(_ key: String, _ outcome: SosDeliveryPolicy.Outcome) async {
        if records.isEmpty { loadWaiting() }
        endOldFailure()
        speakAboutSaved() // iOS may have started the app only for this answer, and the child must see it later
        if outcome == .retry { await attempt(key) } else { settle(key, outcome) }
    }
}

extension LocationController {
    /// The last position iOS holds, whatever its age: the alert carries the age.
    var sosCachedFix: CLLocation? { grant == .noAccess ? nil : source.lastFix }

    /// One fresh position. The app is on screen, so "While using the app" is enough.
    func sosFreshFix() async -> CLLocation? {
        grant == .noAccess ? nil : await source.requestOneFix(timeout: Self.fixTimeout)
    }
}

/// Tells the controller when a lost connection is back.
@MainActor
final class SosConnection {
    static let shared = SosConnection()
    private let monitor = NWPathMonitor()
    private var connected: Bool?

    func watch(_ onReturn: @escaping @MainActor () -> Void) {
        monitor.pathUpdateHandler = { path in
            let now = path.status == .satisfied
            Task { @MainActor in
                let shared = SosConnection.shared
                // The first report describes the present, not a return.
                if now, shared.connected == false { onReturn() }
                shared.connected = now
            }
        }
        monitor.start(queue: .main)
    }
}
