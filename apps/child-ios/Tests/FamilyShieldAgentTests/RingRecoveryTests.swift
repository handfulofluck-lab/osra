import Foundation
import XCTest
@testable import FamilyShieldAgent

@MainActor
final class RingRecoveryTests: XCTestCase {
    private let id = UUID(uuidString: "6F1C2B8E-3D4A-4E5F-9A0B-1C2D3E4F5A6B")!
    private var backend: FakeRingBackend!
    private var store: InMemoryRingStore!
    private var history: InMemoryRingHistory!
    private var reporter: RecordingRingReporter!
    private var audioPlayer: FakeRingAudioPlayer!
    private var wall = Date(timeIntervalSince1970: 1_000)
    private var uptime = 10.0
    private var bootSession = 1.0
    private var clockDriving = false

    override func setUp() {
        super.setUp()
        backend = FakeRingBackend()
        store = InMemoryRingStore()
        history = InMemoryRingHistory()
        reporter = RecordingRingReporter()
        audioPlayer = FakeRingAudioPlayer()
        AgentIdentityStore.secrets = InMemorySecretStore()
        AgentIdentityStore.clear()
        ParentPinStore.clear()
    }

    override func tearDown() {
        let defaults = UserDefaults(suiteName: AgentIdentityStore.suiteName)
        defaults?.removeObject(forKey: RingAlertReporter.deliveredKey)
        defaults?.removeObject(forKey: RingAlertReporter.pendingKey)
        ParentPinStore.clear()
        AgentIdentityStore.clear()
        super.tearDown()
    }

    private func controller(reporter: RingAlertReporting? = nil) -> RingController {
        RingController(backend: backend, store: store, history: history,
                       reporter: reporter ?? self.reporter,
                       audioPlayer: audioPlayer,
                       now: { self.wall }, monotonic: { self.uptime },
                       bootSession: { self.bootSession },
                       sleep: { seconds in
                           if self.clockDriving {
                               self.uptime += seconds
                           } else {
                               while !self.clockDriving {
                                   try Task.checkCancellation()
                                   await Task.yield()
                               }
                           }
                       })
    }

    private func flushTasks() async {
        for _ in 0..<8 { await Task.yield() }
    }

    /// #1744: waits for an outcome instead of a fixed number of yields. The backend and audio fakes are
    /// not main-actor types, so a stop that runs through them leaves the main actor and comes back; how
    /// many yields that takes depends on the machine. Yields first, then short real sleeps, about two
    /// seconds in all, and a failure that names what never happened.
    private func waitUntil(_ what: String, file: StaticString = #filePath, line: UInt = #line,
                           _ reached: () -> Bool) async {
        for attempt in 0..<2_000 {
            if reached() { return }
            if attempt < 50 {
                await Task.yield()
            } else {
                try? await Task.sleep(nanoseconds: 1_000_000)
            }
        }
        XCTFail("timed out waiting for \(what)", file: file, line: line)
    }

    private func pairForTransport() {
        XCTAssertTrue(AgentIdentityStore.save(AgentIdentity(
            apiBaseURL: URL(string: "https://api.example.invalid")!, deviceToken: "device-jwt", deviceId: "dev-1",
            childId: "child-1", familyId: "fam-1", hmacSecret: "hmac")))
    }

    private func transportReporter(defaults: UserDefaults, status: Int) -> RingAlertReporter {
        RingAlertReporter(defaults: defaults,
                          reporter: AlertReporter(apiBaseURL: URL(string: "https://api.example.invalid")!, hmacSecret: "hmac"),
                          sender: { _ in (status, Data()) })
    }

    func testCancellationFailureRestoresOriginalDeadline() async {
        let controller = controller()
        await controller.start(id)
        backend.stopError = RingControllerTests.TransportFailure()
        let error = await controller.stop(.pinVerified)
        XCTAssertEqual(error, .stopFailed)
        backend.stopError = nil
        uptime += 300
        clockDriving = true
        await waitUntil("the deadline to stop and report the ring") { controller.state == nil }
        XCTAssertEqual(backend.stopCalls, [id])
        XCTAssertEqual(reporter.calls.map(\.state), [.timedOut])
        XCTAssertNil(controller.state)
    }

    func testPreviousCancelFailureDoesNotBlockReplacement() async {
        let replacement = UUID()
        let controller = controller()
        await controller.start(id)
        backend.stopError = RingControllerTests.TransportFailure()
        let error = await controller.start(replacement)
        XCTAssertNil(error)
        XCTAssertEqual(controller.state?.commandId, replacement)
        XCTAssertTrue(backend.scheduled.contains(replacement))
        backend.stopError = nil
        uptime += 300
        clockDriving = true
        await waitUntil("the replacement ring to time out and report") { controller.state == nil }
        XCTAssertEqual(backend.stopCalls, [replacement])
        XCTAssertEqual(reporter.calls.map(\.state), [.timedOut])
    }

    func testEmptyStopTargetUsesCurrentRing() async {
        let controller = controller()
        await controller.start(id)
        let error = await LiveRingCommands(controller: controller).stopRing(targetId: "")
        XCTAssertNil(error)
        XCTAssertEqual(backend.stopCalls, [id])
        XCTAssertNil(controller.state)
    }

    func testWrongStopTargetIsFailedWithoutStoppingCurrentRing() async {
        let controller = controller()
        await controller.start(id)
        let error = await LiveRingCommands(controller: controller).stopRing(targetId: UUID().uuidString)
        XCTAssertEqual(error, .invalidCommand)
        XCTAssertEqual(controller.state?.commandId, id)
        XCTAssertTrue(backend.stopCalls.isEmpty)
    }

    func testAlarmKitUsesLongerLeadTimeAndSafeErrorLogging() throws {
        let source = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Sources/FamilyShieldAgent/AlarmKitRingBackend.swift")
        let backend = try String(contentsOf: source, encoding: .utf8)
        // #760 redesign: a lead time longer than 2 s avoids the re-ring-after-dismiss race where
        // AlarmKit dropped a schedule whose fire date was already in the past.
        XCTAssertTrue(backend.contains(".fixed(fireDate)"))
        XCTAssertTrue(backend.contains("leadTime: TimeInterval = 5"))
        XCTAssertFalse(backend.contains("for (index, offset) in dates.enumerated()"),
                       "one ring command must schedule one alarm, not the sentinel chain")
        XCTAssertTrue(backend.contains("stopIntent: StopRingButtonIntent()"))
        XCTAssertTrue(backend.contains("StopRingButtonIntent"))
        XCTAssertTrue(backend.contains("RingAlarmLog"))
        XCTAssertTrue(backend.contains("type(of: error)"))
        XCTAssertTrue(backend.contains("authorization state="))
        XCTAssertTrue(backend.contains("schedule fireDate="))
    }

    func testRingServiceExtensionDoesNotCallAlarmKitOrDrainer() throws {
        let source = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Extensions/RingService/RingServiceExtension.swift")
        let extensionSource = try String(contentsOf: source, encoding: .utf8)
        XCTAssertFalse(extensionSource.contains("RingPushDrainer"))
        XCTAssertFalse(extensionSource.contains("AlarmKit"))
        XCTAssertFalse(extensionSource.contains("AlarmManager"))
        XCTAssertTrue(extensionSource.contains("ShieldText.resolvedLanguage()"))
        XCTAssertTrue(extensionSource.contains("L10n.tr(\"ring_notification_title\", language: language)"))
        XCTAssertTrue(extensionSource.contains("L10n.tr(\"ring_notification_body\", language: language)"))
    }

    func testAppEntitlementsIncludeTimeSensitiveCapability() throws {
        let source = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("App/OSRAAgent.entitlements")
        let entitlements = try String(contentsOf: source, encoding: .utf8)
        XCTAssertTrue(entitlements.contains("com.apple.developer.usernotifications.time-sensitive"))
    }

    func testFailedReplacementSchedulingRestoresAlarmAndDeadline() async {
        let replacement = UUID()
        backend.scheduleError = RingControllerTests.TransportFailure()
        backend.scheduleErrorID = replacement
        let controller = controller()
        await controller.start(id)
        let error = await controller.start(replacement)
        XCTAssertEqual(error, .scheduleFailed)
        XCTAssertEqual(controller.state?.commandId, id)
        XCTAssertEqual(backend.scheduled, [id])
        backend.stopCalls = []
        uptime += 300
        clockDriving = true
        await waitUntil("the deadline to stop and report the ring") { !self.reporter.calls.isEmpty }
        XCTAssertEqual(backend.stopCalls, [id])
        XCTAssertEqual(reporter.calls.map(\.state), [.timedOut])
    }

    func testDeliveredRestartTimeoutCancelsScheduledAlarm() async throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: AgentIdentityStore.suiteName))
        pairForTransport()
        let pendingReporter = transportReporter(defaults: defaults, status: 500)
        let controller = controller(reporter: pendingReporter)
        await controller.start(id)
        let outcome = await pendingReporter.report(state: .timedOut, ringId: id,
                                                   dismissalCount: 0, afterRestart: true)
        XCTAssertEqual(outcome, .pending)
        let recreated = self.controller(reporter: transportReporter(defaults: defaults, status: 201))
        await recreated.resume()
        XCTAssertEqual(backend.stopCalls, [id])
        XCTAssertEqual(backend.scheduled, [])
        XCTAssertNil(recreated.state)
    }

    func testPendingRestartReportCannotResurrectPinStoppedRing() async {
        let controller = controller()
        await controller.start(id)
        wall = wall.addingTimeInterval(600)
        uptime = 0
        bootSession = 2
        reporter.statuses = [201, 500]
        var release: (() -> Void)?
        reporter.reportGate = {
            self.reporter.reportGate = nil
            await withCheckedContinuation { continuation in
                release = { continuation.resume() }
            }
        }
        let resumed = Task { await controller.resume() }
        await waitUntil("the restart report to reach its gate") { release != nil }
        await controller.stop(.pinVerified)
        XCTAssertNil(controller.state)
        release?()
        await resumed.value
        XCTAssertNil(controller.state)
        XCTAssertNil(store.load())
        XCTAssertEqual(audioPlayer.startCalls, 1,
                       "a pending restart report must not restart audio after a PIN stop")
        XCTAssertGreaterThanOrEqual(audioPlayer.stopCalls, 1)
    }

    func testOfflineRestartPendingStartsAudioAndSchedulesAgain() async {
        let controller = controller()
        await controller.start(id)
        wall = wall.addingTimeInterval(600)
        uptime = 0
        bootSession = 2
        backend.scheduled = []
        reporter.statuses = [500, 201]
        await controller.resume()
        XCTAssertEqual(controller.state?.commandId, id)
        XCTAssertEqual(audioPlayer.startCalls, 2,
                       "an offline reboot must restart audio while the ring is pending")
        XCTAssertTrue(backend.scheduled.contains(id),
                      "an offline reboot must schedule the alarm again")
        clockDriving = true
        uptime += 300
        // #1744: this row failed now and then on the macOS runner with the stop half done (state still
        // there with `stopSource: timeout`, one report). It waits for the outcome, not for eight yields.
        await waitUntil("the second timed-out report to be delivered") { controller.state == nil }
        XCTAssertNil(controller.state)
        XCTAssertEqual(reporter.calls.map(\.state), [.timedOut, .timedOut])
    }

    /// #1744: a ring that times out through the in-app deadline must report "timed out" then, not at
    /// the next resume. The sender here does what `URLSession.data(for:)` does: it refuses a request
    /// made from a cancelled task. Before the fix the deadline task cancelled itself on its way into
    /// `stop()` (`cancelDeadline()` cancelled the task that was running it), so this sender threw, the
    /// report came back pending, and the ring stayed stored with `stopSource: timeout`.
    ///
    /// Mutant: remove `self.deadlineTask = nil` from the deadline task in `armDeadline()`; the report
    /// is then sent from a cancelled task and every assertion after the wait fails.
    func testDeadlineTimeoutReportIsDeliveredNotLeftPending() async throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: AgentIdentityStore.suiteName))
        pairForTransport()
        let sends = RingSendRecorder()
        let transport = RingAlertReporter(
            defaults: defaults,
            reporter: AlertReporter(apiBaseURL: URL(string: "https://api.example.invalid")!, hmacSecret: "hmac"),
            sender: { _ in
                sends.total += 1
                if Task.isCancelled {
                    sends.fromCancelledTask += 1
                    throw CancellationError()
                }
                return (201, Data())
            })
        let controller = controller(reporter: transport)
        await controller.start(id)
        uptime += 300
        clockDriving = true
        await waitUntil("the timed-out report to be sent") { sends.total > 0 }
        await waitUntil("the ring to be cleared after a delivered report") { controller.state == nil }
        XCTAssertEqual(sends.fromCancelledTask, 0,
                       "the timed-out report must not be sent from a cancelled task")
        XCTAssertEqual(sends.total, 1)
        XCTAssertNil(controller.state)
        XCTAssertNil(store.load())
        XCTAssertTrue(transport.pendingEvents().isEmpty,
                      "a ring that timed out must be reported then, not left for the next resume")
        XCTAssertEqual(backend.stopCalls, [id])
    }

    func testLateStopResponseCannotClearReplacement() async {
        let replacement = UUID()
        let controller = controller()
        await controller.start(id)
        var release: (() -> Void)?
        reporter.reportGate = {
            self.reporter.reportGate = nil
            await withCheckedContinuation { continuation in
                release = { continuation.resume() }
            }
        }
        let stopped = Task { await controller.stop(.parentCommand) }
        await waitUntil("the stop report to reach its gate") { release != nil }
        await controller.start(replacement)
        release?()
        await stopped.value
        XCTAssertEqual(controller.state?.commandId, replacement)
        XCTAssertEqual(store.load()?.commandId, replacement)
        XCTAssertEqual(backend.scheduled, [replacement])
    }

    func testUnpairDuringSchedulingCannotRestoreRing() async {
        var release: (() -> Void)?
        backend.scheduleGate = {
            await withCheckedContinuation { continuation in
                release = { continuation.resume() }
            }
        }
        let controller = controller()
        let started = Task { await controller.start(id) }
        await waitUntil("the first scheduling to reach its gate") { release != nil }
        await controller.stopForUnpair()
        release?()
        await started.value
        XCTAssertNil(controller.state)
        XCTAssertNil(store.load())
        XCTAssertEqual(backend.scheduled, [])
        XCTAssertFalse(history.contains(id))
    }

    func testConcurrentColdLaunchAndStopIntentResumeDoesNotDropChildDismissed() async {
        let initial = controller()
        await initial.start(id)
        let recreated = controller()
        backend.scheduled = []
        var release: (() -> Void)?
        backend.scheduleGate = {
            self.backend.scheduleGate = nil
            await withCheckedContinuation { continuation in
                release = { continuation.resume() }
            }
        }
        let launchResume = Task { await recreated.resume() }
        await waitUntil("the launch resume to reach the scheduling gate") { release != nil }
        let intentResume = Task { await recreated.resume() }
        await flushTasks()
        release?()
        _ = await launchResume.value
        _ = await intentResume.value
        XCTAssertEqual(backend.scheduled, [id])
        XCTAssertEqual(recreated.state?.dismissalCount, 1)
        XCTAssertEqual(reporter.calls.map(\.state), [.childDismissed])
    }

    func testStopIntentResumeDuringObservationRearmDoesNotDropChildDismissed() async {
        let controller = controller()
        await controller.start(id)
        var release: (() -> Void)?
        backend.scheduleGate = {
            self.backend.scheduleGate = nil
            await withCheckedContinuation { continuation in
                release = { continuation.resume() }
            }
        }
        backend.scheduled = []
        backend.emit([])
        await waitUntil("the re-arm to reach the scheduling gate") { release != nil }
        // The resume runs to its end while the re-arm is still held: it sees that a scheduling is under
        // way and leaves the dismissal to it. Waiting for that end makes sure that the two overlap.
        let intentFinished = RingFlag()
        let intentResume = Task {
            await controller.resume()
            intentFinished.isSet = true
        }
        await waitUntil("the stop intent's resume to finish while the re-arm is held") { intentFinished.isSet }
        release?()
        await intentResume.value
        // Audio starts three times: with the ring, with the resume, and as the last step of the re-arm.
        await waitUntil("the re-arm to report the dismissal and finish") {
            !reporter.calls.isEmpty && audioPlayer.startCalls >= 3
        }
        // The assertions below also say that no second alarm and no second report follow. Nothing marks
        // the moment when something did not happen, so this stays a fixed wait: 100 ms of real time,
        // where a late second one would show up.
        try? await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertEqual(backend.scheduled, [id])
        XCTAssertEqual(controller.state?.dismissalCount, 1)
        XCTAssertEqual(reporter.calls.map(\.state), [.childDismissed])
    }
}

/// Set by a task in a test when it has finished.
@MainActor
private final class RingFlag {
    var isSet = false
}

/// #1744: what the cancellation-aware sender saw. A class, so the sender closure only holds a reference.
private final class RingSendRecorder {
    var total = 0
    var fromCancelledTask = 0
}
