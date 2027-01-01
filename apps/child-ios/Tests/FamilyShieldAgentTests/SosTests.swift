import CoreLocation
import XCTest
@testable import FamilyShieldAgent

/// #2030: the iPhone SOS, with a fake clock, server, position and connection. The real iPhone run is on the issue.
@MainActor
final class SosTests: XCTestCase {
    private var now = Date(timeIntervalSince1970: 1_790_000_000)
    /// Answers in order; the last one repeats.
    private var answers: [SosDeliveryPolicy.Outcome] = [.delivered]
    private var sent: [SosRecord] = []
    private var cached: CLLocation?
    private var fresh: CLLocation?
    private var uploaded: [CLLocation] = []
    private var scheduled: [String] = []
    private var cancelled: [String] = []
    private var sweeps = 0
    /// Runs while a try is on its way to the server.
    private var duringSend: (() -> Void)?
    private var backgroundTime = 0
    private var setConnection: (@MainActor (Bool) -> Void)?
    /// What iOS says about the connection when it is asked; nil when it has not said it yet.
    private var connected: Bool? = true
    /// How far the clock moves during each second of the countdown.
    private var countdownStep: TimeInterval = 1
    /// Retries wait until the test lets them go, unless this is set.
    private var retriesRun = false

    override func setUp() async throws {
        try await super.setUp()
        AgentIdentityStore.secrets = InMemorySecretStore()
        AgentIdentityStore.clear()
        pair()
    }

    override func tearDown() async throws {
        AgentIdentityStore.clear()
        try await super.tearDown()
    }

    private func pair(device: String = "dev-1", child: String = "child-1") {
        XCTAssertTrue(AgentIdentityStore.save(AgentIdentity(
            apiBaseURL: URL(string: "https://api.example.invalid")!, deviceToken: "device-jwt", deviceId: device,
            childId: child, familyId: "fam-1", hmacSecret: "hmac")))
    }

    /// A phone that started an hour before the first tap. `dateMoved` is by how much its date was corrected since.
    private var dateMoved: TimeInterval = 0
    private var clock: SosClock {
        let bootedAt = 1_790_000_000 - 3600 + dateMoved
        return SosClock(ticks: now.timeIntervalSince1970 - bootedAt, bootedAt: bootedAt)
    }

    private func sentMetadata(_ record: SosRecord, clock: SosClock?) throws -> [String: Any] {
        let request = try XCTUnwrap(record.request(clock: clock))
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(request.httpBody)) as? [String: Any])
        return try XCTUnwrap(body["metadata"] as? [String: Any])
    }

    private func makeController() -> SosController {
        var environment = SosEnvironment()
        environment.now = { self.now }
        environment.clock = { self.clock }
        environment.jitter = { 0 }
        environment.sleep = { seconds in try await self.pass(seconds) }
        environment.send = { record in await self.answer(record) }
        environment.cachedFix = { self.cached }
        environment.freshFix = { self.fresh }
        environment.uploadFix = { self.uploaded.append($0) }
        environment.watchConnection = {
            self.setConnection = $0
            if let connected = self.connected { $0(connected) }
        }
        environment.beginBackground = {
            self.backgroundTime += 1
            return { self.backgroundTime -= 1 }
        }
        environment.scheduleBackground = { record, _ in self.scheduled.append(record.dedupeKey) }
        environment.cancelBackground = { self.cancelled.append($0) }
        environment.sweepBackground = { self.sweeps += 1 }
        return SosController(environment: environment)
    }

    private func pass(_ seconds: TimeInterval) async throws {
        if seconds == 1 {
            now += countdownStep
        } else if retriesRun {
            now += seconds
        } else {
            try await Task.sleep(nanoseconds: 60_000_000_000)
        }
        await Task.yield()
        try Task.checkCancellation()
    }

    private func connection(_ connected: Bool) {
        self.connected = connected
        setConnection?(connected)
    }

    private func answer(_ record: SosRecord) -> SosDeliveryPolicy.Outcome {
        sent.append(record)
        duringSend?()
        return answers.count > 1 ? answers.removeFirst() : answers[0]
    }

    private func wait(_ what: String, line: UInt = #line, until condition: () -> Bool) async {
        for _ in 0..<600 {
            if condition() { return }
            try? await Task.sleep(nanoseconds: 5_000_000)
        }
        XCTFail("timed out: \(what)", line: line)
    }

    private func fix(ageSeconds: TimeInterval, accuracy: Double = 20) -> CLLocation {
        CLLocation(coordinate: CLLocationCoordinate2D(latitude: 25.2854, longitude: -0.00001), altitude: 0,
                   horizontalAccuracy: accuracy, verticalAccuracy: -1, timestamp: now.addingTimeInterval(-ageSeconds))
    }

    // MARK: - What an answer means

    /// Mutant: accept any 200 -> a Wi-Fi login page reads "Alert sent".
    func testOnlyTheServersStoredAlertCountsAsDelivered() {
        let stored = Data(#"{"alert":{"id":"a1"}}"#.utf8)
        XCTAssertEqual(SosDeliveryPolicy.outcome(status: 201, body: stored), .delivered)
        XCTAssertEqual(SosDeliveryPolicy.outcome(status: 200, body: stored), .delivered, "a repeated key answers 200")
        for body in ["<html>Sign in to the Wi-Fi</html>", "{}", #"{"alert":{}}"#, #"{"alert":{"id":""}}"#, ""] {
            XCTAssertEqual(SosDeliveryPolicy.outcome(status: 200, body: Data(body.utf8)), .retry, body)
        }
        XCTAssertEqual(SosDeliveryPolicy.outcome(status: 202, body: stored), .retry)
    }

    func testRefusalsStopAndEverythingElseIsTriedAgain() {
        for status in [400, 404, 409, 422, 428] {
            XCTAssertEqual(SosDeliveryPolicy.outcome(status: status, body: nil), .refused, "\(status)")
        }
        for status in [302, 401, 403, 408, 429, 500, 503] {
            XCTAssertEqual(SosDeliveryPolicy.outcome(status: status, body: nil), .retry, "\(status)")
        }
        XCTAssertEqual(SosDeliveryPolicy.outcome(status: nil, body: nil), .retry, "offline")
    }

    func testTheGapsGrowThenSlowDownAndEndAfterADay() {
        let gaps = (1...7).map { SosDeliveryPolicy.delay(afterAttempts: $0, age: 60) }
        XCTAssertEqual(gaps, [2, 4, 10, 20, 40, 60, 60])
        XCTAssertEqual(SosDeliveryPolicy.delay(afterAttempts: 1, age: 31 * 60), 300)
        XCTAssertEqual(SosDeliveryPolicy.delay(afterAttempts: 6, age: 60, jitter: 5), 72, "jitter is at most 20 %")
        let day: TimeInterval = 24 * 60 * 60
        XCTAssertTrue(SosDeliveryPolicy.shouldKeepTrying(age: day - 1))
        XCTAssertFalse(SosDeliveryPolicy.shouldKeepTrying(age: day))
        XCTAssertTrue(SosDeliveryPolicy.shouldKeepTrying(age: -3600), "clock set back")
    }

    // MARK: - Position

    /// Mutant: write the numbers with `"\(value)"` -> -0.00001 becomes "-1e-05", which the server refuses.
    func testThePositionTravelsAsTheFiveKeysTheServerReads() {
        let data = SosLocation.metadata(fix(ageSeconds: 90), now: now)
        XCTAssertEqual(data["lat"], "25.285400")
        XCTAssertEqual(data["lng"], "-0.000010")
        XCTAssertEqual(data["accuracyM"], "20.0")
        XCTAssertEqual(data["ageSeconds"], "90")
        XCTAssertEqual(data["takenAt"], SosLocation.iso(now.addingTimeInterval(-90)))
        XCTAssertEqual(data.count, 5)
        XCTAssertEqual(SosLocation.metadata(nil, now: now), [:])
        XCTAssertEqual(SosLocation.metadata(fix(ageSeconds: 1, accuracy: -1), now: now), [:], "iOS calls it invalid")
    }

    func testTheNewerPositionIsUsedAndTheFreshOneAlsoGoesToTheMap() async {
        cached = fix(ageSeconds: 3600)
        fresh = fix(ageSeconds: 0)
        let sos = makeController()
        sos.start()
        await wait("sent") { sos.phase == .delivered && !self.uploaded.isEmpty }
        XCTAssertEqual(sent.first?.metadata["takenAt"], SosLocation.iso(fresh!.timestamp))
        XCTAssertEqual(uploaded.count, 1)
    }

    /// Mutant: await the fresh position before the send -> this never gets past "sending".
    func testNoPositionNeverDelaysTheAlert() async {
        let sos = makeController()
        sos.environment.freshFix = {
            try? await Task.sleep(nanoseconds: 60_000_000_000)
            return nil
        }
        sos.start()
        await wait("sent without a position") { sos.phase == .delivered }
        XCTAssertNil(sent.first?.metadata["lat"])
        XCTAssertNotNil(sent.first?.metadata["tappedAt"], "the time of the press travels anyway")
        XCTAssertEqual(uploaded.count, 0)
    }

    // MARK: - The press

    func testTwoQuickTapsSendOneSos() async {
        let sos = makeController()
        sos.start()
        sos.start()
        await wait("sent") { sos.phase == .delivered }
        try? await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertEqual(sent.count, 1)
        XCTAssertEqual(backgroundTime, 0, "the time iOS gave is handed back")
    }

    func testCancelSendsNothingAndDropsThePosition() async {
        fresh = fix(ageSeconds: 0)
        let sos = makeController()
        sos.start()
        sos.cancel()
        try? await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertEqual(sos.phase, .cancelled)
        XCTAssertTrue(sent.isEmpty)
        XCTAssertTrue(uploaded.isEmpty)
        XCTAssertTrue(SosPendingStore.load().isEmpty)
        XCTAssertEqual(backgroundTime, 0)
    }

    /// The app leaves the screen during the countdown: iOS is asked for time before the first second, so it goes on.
    func testTheCountdownHoldsBackgroundTimeUntilTheFirstTryEnds() async {
        let sos = makeController()
        var duringSend = 0
        sos.environment.send = { _ in
            duringSend = self.backgroundTime
            return .delivered
        }
        sos.start()
        XCTAssertEqual(backgroundTime, 1)
        await wait("sent") { sos.phase == .delivered && self.backgroundTime == 0 }
        XCTAssertGreaterThanOrEqual(duringSend, 1)
    }

    /// iOS froze the app mid-countdown: the SOS goes out when the app runs again, with the time of the tap everywhere.
    /// Mutant: build the record with the time of the send -> the parent sees a wrong time and the day starts anew.
    func testAFrozenCountdownSendsWithTheTimeOfTheTap() async throws {
        countdownStep = 600
        cached = fix(ageSeconds: 10)
        let tap = now
        let sos = makeController()
        sos.start()
        await wait("sent") { sos.phase == .delivered && self.backgroundTime == 0 }
        XCTAssertEqual(now, tap.addingTimeInterval(600), "it does not count the other four seconds first")
        XCTAssertEqual(sent.count, 1)
        let record = try XCTUnwrap(sent.first)
        XCTAssertEqual(record.pressedAt, tap)
        XCTAssertEqual(record.dedupeKey, SosDeliveryPolicy.dedupeKey(deviceId: "dev-1", pressedAt: tap))
        XCTAssertEqual(record.metadata["tappedAt"], SosLocation.iso(tap))
        // The position keeps its own time, and its age is the age at the send.
        XCTAssertEqual(record.metadata["takenAt"], SosLocation.iso(tap.addingTimeInterval(-10)))
        XCTAssertEqual(record.metadata["ageSeconds"], "610")
    }

    /// Mutant: read the press time inside the countdown task -> a freeze before its first turn is not counted.
    func testAFreezeBeforeTheFirstSecondCountsFromTheTap() async {
        let tap = now
        let sos = makeController()
        sos.start()
        now += 31 // nothing has awaited yet, so no task of this press has run
        await wait("sent") { sos.phase == .delivered && self.backgroundTime == 0 }
        XCTAssertEqual(now, tap.addingTimeInterval(31), "sent at once")
        XCTAssertEqual(sent.map(\.pressedAt), [tap])
    }

    func testCancelBeforeTheFreezeStillCounts() async {
        fresh = fix(ageSeconds: 0)
        let sos = makeController()
        sos.start()
        sos.cancel()
        now += 31
        try? await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertEqual(sos.phase, .cancelled)
        XCTAssertTrue(sent.isEmpty)
        XCTAssertTrue(uploaded.isEmpty)
        XCTAssertTrue(SosPendingStore.load().isEmpty)
    }

    /// The same day as for an SOS that waits for a connection, counted from the tap.
    func testAFrozenPressGoesOutForADayAndNotLonger() async {
        let day = SosDeliveryPolicy.giveUpAfter
        let sos = makeController()
        sos.start()
        now += day - 1
        await wait("sent") { sos.phase == .delivered && self.backgroundTime == 0 }
        XCTAssertEqual(sent.count, 1)

        fresh = fix(ageSeconds: 0)
        sos.start()
        now += day
        await wait("not sent") { sos.phase == .failed && self.backgroundTime == 0 }
        try? await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertEqual(sent.count, 1)
        XCTAssertTrue(uploaded.isEmpty)
        XCTAssertTrue(SosPendingStore.load().isEmpty)
    }

    func testAFrozenPressNeverGoesToAnotherFamily() async {
        let sos = makeController()
        sos.start()
        now += 600
        pair(device: "dev-2", child: "child-2")
        await wait("not sent") { sos.phase == .failed && self.backgroundTime == 0 }
        XCTAssertTrue(sent.isEmpty)
        XCTAssertTrue(SosPendingStore.load().isEmpty)
    }

    /// A short hiccup still counts down all five seconds, so the child can cancel.
    func testAShortDelayBeforeTheFirstSecondStillSends() async {
        let tap = now
        let sos = makeController()
        sos.start()
        now += 20
        await wait("sent") { sos.phase == .delivered && self.backgroundTime == 0 }
        XCTAssertEqual(now, tap.addingTimeInterval(25))
        XCTAssertEqual(sent.map(\.pressedAt), [tap])
    }

    // MARK: - The queue

    /// Mutant: send first and save after -> an app that dies during the first try has lost the SOS.
    func testItIsSavedBeforeTheFirstTry() async {
        let sos = makeController()
        var savedDuringSend = 0
        sos.environment.send = { _ in
            savedDuringSend = SosPendingStore.load().count
            return .delivered
        }
        sos.start()
        await wait("sent") { sos.phase == .delivered }
        XCTAssertEqual(savedDuringSend, 1)
        XCTAssertTrue(SosPendingStore.load().isEmpty, "nothing with a position stays behind")
    }

    /// Mutant: show the "sent" words while the phone is sending or offline -> a child relies on an alert nobody has.
    func testOfflineItWaitsAndGoesWhenTheConnectionReturns() async {
        answers = [.retry, .delivered]
        let sos = makeController()
        var titleWhileSending: String?
        sos.environment.send = { record in
            if titleWhileSending == nil { titleWhileSending = SosText.title(await sos.phase) }
            return await self.answer(record)
        }
        sos.start()
        await wait("queued") { sos.phase == .queued }
        XCTAssertEqual(titleWhileSending, L10n.tr("sos_sending_title"))
        XCTAssertEqual(SosText.title(sos.phase), L10n.tr("sos_queued_title"))
        XCTAssertEqual(SosPendingStore.load().count, 1)
        XCTAssertEqual(scheduled.count, 1, "iOS has it too, for when the app is suspended")
        connection(false)
        XCTAssertEqual(sent.count, 1)
        connection(true)
        await wait("delivered") { sos.phase == .delivered }
        XCTAssertEqual(SosText.title(sos.phase), L10n.tr("sos_sent_title"))
        XCTAssertEqual(SosText.detail(sos.phase), L10n.tr("sos_sent_body"))
        XCTAssertEqual(Set(sent.map(\.dedupeKey)).count, 1, "the same SOS, so parents get one alert")
        XCTAssertEqual(cancelled, [sent[0].dedupeKey])
    }

    func testANewLaunchSendsWhatWasWaiting() async {
        answers = [.retry]
        let first = makeController()
        first.start()
        await wait("queued") { first.phase == .queued }

        answers = [.delivered]
        let second = makeController()
        second.resume()
        XCTAssertEqual(second.homePhase, .queued, "the home screen says it is still waiting")
        await wait("delivered") { second.phase == .delivered }
        XCTAssertTrue(SosPendingStore.load().isEmpty)
    }

    func testItGivesUpAfterADayAndSaysSo() async {
        answers = [.retry]
        retriesRun = true
        let sos = makeController()
        sos.start()
        await wait("failed") { sos.phase == .failed }
        XCTAssertTrue(SosPendingStore.load().isEmpty)
        XCTAssertLessThan(sent.count, 400)
    }

    /// The words tell the child to press SOS again, so that is the button, and it is a new SOS.
    func testARefusalIsShownAtOnceAndSosAgainIsANewOne() async {
        answers = [.refused, .delivered]
        let sos = makeController()
        sos.start()
        await wait("failed") { sos.phase == .failed }
        XCTAssertTrue(scheduled.isEmpty)
        XCTAssertFalse(sos.isOffline)
        sos.start()
        await wait("delivered") { sos.phase == .delivered }
        XCTAssertEqual(sent.count, 2)
        XCTAssertNotEqual(sent[0].dedupeKey, sent[1].dedupeKey)
    }

    // MARK: - Why it is not sent

    /// Mutant: always one text -> a child without internet reads that OSRA can't be reached, or the other way round.
    func testTheWaitingTextFollowsTheConnection() async {
        answers = [.retry]
        connected = nil
        let sos = makeController()
        sos.start()
        await wait("queued") { sos.phase == .queued }
        XCTAssertFalse(sos.isOffline, "never \"no internet\" before iOS has said it")
        connection(false)
        XCTAssertTrue(sos.isOffline)
        connection(true)
        XCTAssertFalse(sos.isOffline)
    }

    private func failAfterADay(_ during: () -> Void = {}) async -> SosController {
        answers = [.retry]
        let sos = makeController()
        sos.start()
        await wait("queued") { sos.phase == .queued }
        during()
        now += SosDeliveryPolicy.giveUpAfter
        sos.resume()
        await wait("failed") { sos.phase == .failed }
        let relaunched = makeController()
        relaunched.resume()
        XCTAssertEqual(relaunched.phase, .failed)
        XCTAssertEqual(relaunched.isOffline, sos.isOffline, "the reason is kept")
        return sos
    }

    /// Mutant: say it for every SOS that is a day old -> "no internet" on a phone whose app was swiped away or that
    /// had a connection all day.
    func testOnlyADayWithoutInternetSaysSo() async {
        connected = false
        let offline = await failAfterADay()
        XCTAssertTrue(offline.isOffline)
        offline.start()
        XCTAssertFalse(SosPendingStore.failedOffline, "a new press forgets the old reason")
        offline.cancel()

        for (first, last) in [(true, true), (true, false), (nil, false)] as [(Bool?, Bool)] {
            connected = first
            let sos = await failAfterADay { self.connection(last) }
            XCTAssertFalse(sos.isOffline, "\(String(describing: first)), then \(last)")
            sos.start()
            sos.cancel()
        }
    }

    /// The connection is back, but OSRA Kids did not run meanwhile. Mutant: look only at the tries -> "no internet" on
    /// a phone that is online.
    func testAReturnOfTheConnectionAfterADayIsNotCalledOffline() async {
        connected = false
        answers = [.retry]
        let sos = makeController()
        sos.start()
        await wait("queued") { sos.phase == .queued }
        now += SosDeliveryPolicy.giveUpAfter
        connection(true)
        await wait("failed") { sos.phase == .failed }
        XCTAssertFalse(sos.isOffline)
    }

    /// Mutant: drop the identity check in `attempt` -> the old family's SOS goes out under the new pairing.
    func testAWaitingSosNeverGoesToAnotherFamily() async {
        answers = [.retry]
        let sos = makeController()
        sos.start()
        await wait("queued") { sos.phase == .queued }
        pair(device: "dev-2", child: "child-2")
        sos.resume()
        await wait("dropped") { sos.phase == .failed }
        XCTAssertEqual(sent.count, 1)
        XCTAssertFalse(sos.isOffline)
    }

    func testUnpairingAndANewPairingDeleteAWaitingSos() {
        let identity = AgentIdentityStore.load()!
        let record = SosRecord(identity: identity, deviceModel: "iPhone", pressedAt: now, fix: nil)
        SosPendingStore.save([record])
        AgentIdentityStore.clear()
        XCTAssertTrue(SosPendingStore.load().isEmpty)
        SosPendingStore.save([record])
        XCTAssertTrue(AgentIdentityStore.saveNewPairing(identity))
        XCTAssertTrue(SosPendingStore.load().isEmpty)
    }

    /// Mutant: drop the check in `settle` -> an SOS that was on its way during the unpairing is saved again.
    func testUnpairingDuringATrySavesNothingAgain() async {
        answers = [.retry]
        duringSend = { AgentIdentityStore.clear() }
        let sos = makeController()
        sos.start()
        await wait("failed") { sos.phase == .failed }
        XCTAssertEqual(sent.count, 1)
        XCTAssertTrue(SosPendingStore.load().isEmpty)
        XCTAssertTrue(scheduled.isEmpty, "iOS gets nothing of an unpaired phone")
    }

    /// Mutant: end the waiting ones one by one -> the second is saved again when the first one goes.
    func testUnpairingDropsEveryWaitingSosAtOnce() async {
        answers = [.retry]
        let sos = makeController()
        for count in 1...2 {
            sos.start()
            await wait("queued \(count)") { self.scheduled.count == count && sos.phase == .queued }
        }
        XCTAssertEqual(SosPendingStore.load().count, 2)
        AgentIdentityStore.clear()
        sos.pairingCleared()
        XCTAssertEqual(sos.phase, .failed)
        XCTAssertTrue(sos.records.isEmpty)
        XCTAssertTrue(SosPendingStore.load().isEmpty)
        XCTAssertEqual(Set(cancelled), Set(scheduled))
        XCTAssertEqual(sweeps, 1)
    }

    func testClearingThePairingTellsTheAppAndAnEmptyListDoesNot() {
        var told = 0
        SosPendingStore.onCleared = { told += 1 }
        defer { SosPendingStore.onCleared = nil }
        SosPendingStore.save([])
        XCTAssertEqual(told, 0)
        let identity = AgentIdentityStore.load()!
        SosPendingStore.onCleared = {
            told += 1
            XCTAssertNil(AgentIdentityStore.load(), "the identity goes first")
        }
        AgentIdentityStore.clear()
        XCTAssertEqual(told, 1)
        SosPendingStore.onCleared = { told += 1 }
        XCTAssertTrue(AgentIdentityStore.saveNewPairing(identity))
        XCTAssertEqual(told, 2)
    }

    func testEveryLaunchSweepsAlsoWithNothingWaiting() {
        makeController().resume()
        XCTAssertEqual(sweeps, 1)
    }

    func testOnlyTheFilesOfASavedSosStay() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let files = SosUploadFiles(folder: folder)
        for key in ["sos:dev-1:1", "sos:dev-1:2"] { try Data("{}".utf8).write(to: XCTUnwrap(files.url(key))) }
        try Data("{}".utf8).write(to: folder.appendingPathComponent("other.json"))
        XCTAssertFalse(files.areLocked)
        files.removeAll(except: ["sos:dev-1:2"])
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted(),
                       ["other.json", "sos-dev-1-2.json"])
    }

    func testAnUploadIosFinishedSettlesTheSos() async {
        answers = [.retry]
        let sos = makeController()
        sos.start()
        await wait("queued") { sos.phase == .queued }
        let key = sent[0].dedupeKey
        // The signature was too old by the time iOS sent it: one more try now, signed again.
        await sos.backgroundFinished(key, .retry)
        XCTAssertEqual(sent.count, 2)
        await sos.backgroundFinished(key, .delivered)
        XCTAssertEqual(sos.phase, .delivered)
        XCTAssertTrue(SosPendingStore.load().isEmpty)
    }

    // MARK: - Closed during the countdown

    /// Mutant: save only when the countdown ends -> the press of an app that is closed at once is lost.
    func testAPressSurvivesClosingTheAppDuringTheCountdown() async {
        let closed = makeController()
        closed.environment.sleep = { _ in throw CancellationError() } // closed in the first second
        let pressedAt = now
        closed.start()
        let saved = SosPendingStore.load().map(\.dedupeKey)
        XCTAssertEqual(SosPendingStore.load().map(\.pressedAt), [pressedAt], "on the phone from the press on")
        // Its countdown must be over before the clock moves: a frozen app that still lives sends too.
        await wait("the app is gone") { backgroundTime == 0 }
        XCTAssertTrue(sent.isEmpty)
        XCTAssertEqual(SosPendingStore.load().map(\.dedupeKey), saved)

        now += 600
        let relaunched = makeController()
        relaunched.resume()
        XCTAssertEqual(relaunched.phase, .queued, "the child sees that it is on its way")
        await wait("sent late") { relaunched.phase == .delivered }
        XCTAssertEqual(sent.map(\.pressedAt), [pressedAt])
        XCTAssertEqual(sent.map(\.dedupeKey), saved)
        XCTAssertTrue(SosPendingStore.load().isEmpty)
    }

    /// Mutant: let `resume` or the answer to another SOS load the counting press -> it goes out before Cancel ends.
    func testAWakeDuringTheCountdownNeitherSendsNorLosesThePress() async {
        let older = await leaveAWaitingSos()
        let before = sent.count
        let sos = makeController()
        sos.environment.sleep = { _ in try await Task.sleep(nanoseconds: 60_000_000_000) }
        sos.start()
        answers = [.delivered]
        sos.resume()
        await wait("the older one is sent") { sos.records.isEmpty }
        XCTAssertEqual(sent.dropFirst(before).map(\.dedupeKey), [older])
        guard case .counting = sos.phase else { return XCTFail("the countdown goes on") }
        XCTAssertEqual(SosPendingStore.load().count, 1, "saving the older one's end keeps the new press")
        sos.cancel()
        XCTAssertTrue(SosPendingStore.load().isEmpty)
        let relaunched = makeController()
        relaunched.resume()
        XCTAssertEqual(relaunched.phase, .idle, "Cancel holds after a relaunch too")
    }

    /// Mutant: write the counting press back from memory -> the old family's SOS and position return after unpairing.
    func testUnpairingDuringTheCountdownDeletesThePress() async {
        _ = await leaveAWaitingSos()
        let sos = makeController()
        sos.environment.sleep = { _ in try await Task.sleep(nanoseconds: 60_000_000_000) }
        sos.resume()
        sos.start()
        XCTAssertEqual(SosPendingStore.load().count, 2)
        AgentIdentityStore.clear()
        sos.pairingCleared()
        XCTAssertTrue(SosPendingStore.load().isEmpty)
        sos.cancel()
    }

    // MARK: - An answer after a relaunch

    /// Leaves one saved SOS behind, as an app does that iOS closed while the SOS waited.
    private func leaveAWaitingSos() async -> String {
        answers = [.retry]
        let sos = makeController()
        sos.start()
        await wait("queued") { sos.phase == .queued }
        return sent[sent.count - 1].dedupeKey
    }

    /// iOS starts the app for the answer, before anything calls `resume`.
    /// Mutant: settle without choosing the press the screen talks about -> the SOS is gone and the screen says nothing.
    func testARefusalOnAFreshControllerIsShownAlsoAfterAnotherRelaunch() async {
        let key = await leaveAWaitingSos()
        let relaunched = makeController()
        await relaunched.backgroundFinished(key, .refused)
        XCTAssertEqual(relaunched.phase, .failed)
        XCTAssertTrue(relaunched.records.isEmpty)
        XCTAssertTrue(SosPendingStore.load().isEmpty)
        XCTAssertTrue(cancelled.contains(key))
        relaunched.resume()
        XCTAssertEqual(relaunched.phase, .failed)

        // Closed again before the child looked.
        let again = makeController()
        again.resume()
        XCTAssertEqual(again.phase, .failed)
        XCTAssertEqual(again.homePhase, .failed)
        answers = [.delivered]
        again.start()
        await wait("sent") { again.phase == .delivered }
        let last = makeController()
        last.resume()
        XCTAssertEqual(last.phase, .idle, "a new press ends the old message")
    }

    func testADeliveryOnAFreshControllerIsShown() async {
        let key = await leaveAWaitingSos()
        let relaunched = makeController()
        await relaunched.backgroundFinished(key, .delivered)
        XCTAssertEqual(relaunched.phase, .delivered)
        XCTAssertNil(SosPendingStore.failedAt)
    }

    /// Mutant: let any answer speak -> the refusal of an old SOS hides a new emergency.
    func testAnOlderAnswerDoesNotReplaceANewerSos() async {
        let older = await leaveAWaitingSos()
        let sos = makeController()
        sos.resume()
        await wait("tried") { self.sent.count == 2 }
        sos.start()
        await sos.backgroundFinished(older, .refused)
        guard case .counting = sos.phase else { return XCTFail("the countdown goes on") }
        XCTAssertNil(SosPendingStore.failedAt)
        await wait("queued") { sos.phase == .queued }
        XCTAssertEqual(sos.records.count, 1)
        XCTAssertNotEqual(sos.records.first?.dedupeKey, older)
    }

    /// Mutant: look at the age only after a relaunch -> an app that stays open shows the old failure for ever.
    func testAFailureEndsAfterADayAlsoInTheSameController() {
        SosPendingStore.failedAt = now
        let sos = makeController()
        sos.resume()
        XCTAssertEqual(sos.phase, .failed)
        now += 25 * 60 * 60
        sos.resume()
        XCTAssertEqual(sos.phase, .idle)
        XCTAssertNil(SosPendingStore.failedAt)
    }

    func testAnOldFailureAndAnUnpairedPhoneSayNothing() {
        SosPendingStore.failedAt = now.addingTimeInterval(-25 * 60 * 60)
        let old = makeController()
        old.resume()
        XCTAssertEqual(old.phase, .idle)
        XCTAssertNil(SosPendingStore.failedAt, "the time is not kept either")
        SosPendingStore.failedAt = now
        AgentIdentityStore.clear()
        XCTAssertNil(SosPendingStore.failedAt)
    }

    // MARK: - The request and the screen

    func testTheRequestIsASignedCriticalSosAlert() throws {
        let record = SosRecord(identity: AgentIdentityStore.load()!, deviceModel: "iPhone", pressedAt: now, fix: nil)
        let request = try XCTUnwrap(record.request())
        XCTAssertEqual(request.url?.path, "/v1/alerts/internal")
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(request.httpBody)) as? [String: Any])
        XCTAssertEqual(body["category"] as? String, "sos")
        XCTAssertEqual(body["severity"] as? String, "critical")
        XCTAssertEqual(body["childId"] as? String, "child-1")
        XCTAssertEqual(body["deviceId"] as? String, "dev-1")
        XCTAssertEqual(body["dedupeKey"] as? String, "sos:dev-1:1790000000000")
        XCTAssertNotNil(request.value(forHTTPHeaderField: InternalSigner.signatureHeader))
        let again = try XCTUnwrap(record.request())
        XCTAssertNotEqual(request.value(forHTTPHeaderField: InternalSigner.nonceHeader),
                          again.value(forHTTPHeaderField: InternalSigner.nonceHeader), "every try is signed anew")
    }

    /// A parent's Lock or Pause exempts OSRA Kids, and the SOS itself reads no rule, lock or plan.
    // MARK: - How long it waited

    /// Mutant: subtract two dates -> a phone whose date is corrected while a fresh SOS waits makes it look hours old.
    func testTheWaitIgnoresTheDateAndARestartGivesNoValue() {
        let tap = SosClock(ticks: 1000, bootedAt: 5000)
        XCTAssertEqual(SosClock(ticks: 1060, bootedAt: 5000.4).waitedMs(since: tap), 60_000)
        XCTAssertEqual(SosClock(ticks: 1000 + 8 * 3600, bootedAt: 5001).waitedMs(since: tap), 8 * 3_600_000, "asleep")
        for correction: TimeInterval in [3 * 3600, -3 * 3600] {
            XCTAssertNil(SosClock(ticks: 1060, bootedAt: 5000 + correction).waitedMs(since: tap))
        }
        // Restarted: the count began again, and may already be past the old one.
        XCTAssertNil(SosClock(ticks: 40, bootedAt: 6100).waitedMs(since: tap))
        XCTAssertNil(SosClock(ticks: 9000, bootedAt: 6100).waitedMs(since: tap))
    }

    /// Mutant: count the 24 hours by the date -> correcting the date ends an SOS that is ten minutes old.
    func testADateMovedByTwoDaysDoesNotEndAWaitingSos() async {
        answers = [.retry]
        let sos = makeController()
        sos.start()
        await wait("queued") { sos.phase == .queued }
        now += 600 + 2 * SosDeliveryPolicy.giveUpAfter
        dateMoved = 2 * SosDeliveryPolicy.giveUpAfter
        answers = [.delivered]
        connection(false)
        connection(true)
        await wait("delivered") { sos.phase == .delivered }
        XCTAssertEqual(Set(sent.map(\.dedupeKey)).count, 1)
    }

    func testTheAgeComesFromTheCountAndOnlyAfterARestartFromTheDate() {
        let tap = SosClock(ticks: 1000, bootedAt: 5000)
        func age(_ clock: SosClock?, tapClock: SosClock?) -> TimeInterval {
            SosDeliveryPolicy.age(now: now + 90_000, pressedAt: now, clock: clock, tapClock: tapClock)
        }
        XCTAssertEqual(age(SosClock(ticks: 1600, bootedAt: 5000), tapClock: tap), 600)
        XCTAssertEqual(age(SosClock(ticks: 1600, bootedAt: 94_400), tapClock: tap), 600, "date corrected")
        XCTAssertEqual(age(SosClock(ticks: 40, bootedAt: 94_960), tapClock: tap), 90_000, "restarted")
        XCTAssertEqual(age(nil, tapClock: tap), 90_000)
        XCTAssertEqual(age(SosClock(ticks: 1600, bootedAt: 5000), tapClock: nil), 90_000, "saved by an older version")
    }

    func testEveryTryCarriesHowLongTheSosHasWaited() async throws {
        let sos = makeController()
        sos.start()
        now += 8 * 3600
        await wait("sent") { sos.phase == .delivered }
        let record = try XCTUnwrap(sent.first)
        XCTAssertEqual(try sentMetadata(record, clock: clock)["waitedMs"] as? String, "28800000")
        now += 60
        XCTAssertEqual(try sentMetadata(record, clock: clock)["waitedMs"] as? String, "28860000", "read at every try")
        XCTAssertNil(try sentMetadata(record, clock: nil)["waitedMs"])
        XCTAssertNotNil(try sentMetadata(record, clock: nil)["tappedAt"])
    }

    /// The saved SOS keeps the clock of its tap, and one that an older version saved is still read.
    func testASavedSosKeepsItsClock() throws {
        let identity = try XCTUnwrap(AgentIdentityStore.load())
        SosPendingStore.save([SosRecord(identity: identity, deviceModel: "iPhone", pressedAt: now, tapClock: clock, fix: nil)])
        let saved = try XCTUnwrap(SosPendingStore.load().first)
        XCTAssertEqual(saved.tapClock, clock)
        var old = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(saved)) as? [String: Any])
        old["tapClock"] = nil
        let read = try JSONDecoder().decode(SosRecord.self, from: JSONSerialization.data(withJSONObject: old))
        XCTAssertNil(read.tapClock)
        XCTAssertNil(try sentMetadata(read, clock: clock)["waitedMs"])
    }

    /// The real clock of the machine that runs the test can be read and does not go back.
    func testTheClockOfThePhoneCanBeRead() throws {
        let first = try XCTUnwrap(SosClock.now())
        let waited = try XCTUnwrap(XCTUnwrap(SosClock.now()).waitedMs(since: first))
        XCTAssertTrue((0..<5000).contains(waited), "\(waited)")
    }

    func testLockPauseAndThePlanCannotStopAnSos() throws {
        XCTAssertTrue(ShieldSet.alwaysAllowedBundleIdentifiers.contains(ShieldSet.osraBundleIdentifier))
        let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Sources/FamilyShieldAgent")
        for file in ["SosController.swift", "SosDelivery.swift"] {
            let source = try String(contentsOf: folder.appendingPathComponent(file), encoding: .utf8)
            for word in ["RuleStore", "ShieldSet", "ShieldPolicy", "entitlement"] {
                XCTAssertFalse(source.contains(word), "\(file) reads \(word)")
            }
        }
    }

    func testTheCountdownUsesTheSameDigitsInEveryLanguage() {
        for language in SharedLanguage.supportedLanguages {
            let line = L10n.tr("sos_sending", language: language, "5")
            XCTAssertTrue(line.contains("5"), "\(language): \(line)")
            XCTAssertFalse(line.contains("%"), "\(language): \(line)")
        }
        XCTAssertEqual(SosText.home(.queued), L10n.tr("sos_queued_title"))
        XCTAssertNil(SosText.home(.idle))
        XCTAssertNotEqual(SosText.title(.queued), SosText.title(.delivered))
        for offline in [false, true] {
            let waiting = SosText.detail(.queued, offline: offline)
            XCTAssertEqual(waiting, L10n.tr(offline ? "sos_no_internet_body" : "sos_no_answer_body") + " " + L10n.tr("sos_keep_app"))
            XCTAssertEqual(SosText.detail(.failed, offline: offline), L10n.tr(offline ? "sos_expired_body" : "sos_failed_body"))
        }
        XCTAssertEqual(L10n.tr("sos_keep_app", language: "en"), "Don't swipe OSRA Kids away.")

        // After an SOS no language tells a child to stay where they are: that place can be the danger.
        let sentTitles = [
            "en": "Alert sent",
            "ar": "أُرسل التنبيه",
            "fr": "Alerte envoyée",
            "id": "Peringatan terkirim",
            "ms": "Amaran dihantar",
            "tr": "Uyarı gönderildi",
            "ur": "الرٹ بھیج دیا گیا",
        ]
        XCTAssertEqual(Set(sentTitles.keys), Set(SharedLanguage.supportedLanguages))
        for (language, title) in sentTitles {
            XCTAssertEqual(L10n.tr("sos_sent_title", language: language), title)
            // It names OSRA as the one that has the alert; nothing says that a parent has seen it.
            let body = L10n.tr("sos_sent_body", language: language)
            XCTAssertTrue(body.contains(language == "ar" ? "استلم تطبيق أسرة التنبيه." : "OSRA"), "\(language): \(body)")
        }
        XCTAssertEqual(L10n.tr("sos_sent_body", language: "en"),
                       "OSRA received the alert. Keep your phone with you. If you are in danger, go to a safe place.")
    }
}
