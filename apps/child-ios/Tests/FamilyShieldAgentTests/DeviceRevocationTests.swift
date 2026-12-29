import XCTest
@testable import FamilyShieldAgent

/// #690: a phone the parent removed gets `401 {"error":"device_revoked"}` on every device-token call, and then
/// leaves the paired state: pairing, rules, shields, unsent location and parent PIN all go. A removal is confirmed
/// twice, at least a minute apart and the second time by the rules route. Each path that sends the device token is
/// covered, and no other 401 unpairs. The network is stubbed (`StubProtocol`) and the clock is the test's.
final class DeviceRevocationTests: XCTestCase {
    private let store = InMemorySecretStore()
    private var shieldsCleared = 0
    private var clock = Date(timeIntervalSince1970: 1_800_000_000)
    private var platformClearShields: (() -> Void)!
    private let identity = AgentIdentity(
        apiBaseURL: URL(string: "https://api.example.invalid")!,
        deviceToken: "device-jwt",
        deviceId: "dev-1",
        childId: "child-1",
        familyId: "fam-1",
        hmacSecret: "hmac-secret"
    )

    override func setUp() {
        super.setUp()
        platformClearShields = DeviceRevocation.clearShields
        platformStopRing = DeviceRevocation.stopRing
        AgentIdentityStore.secrets = store
        AgentIdentityStore.clear()
        LocationBuffer.clear()
        StubProtocol.reset()
        shieldsCleared = 0
        DeviceRevocation.forgetPending()
        DeviceRevocation.now = { [weak self] in self?.clock ?? Date() }
        DeviceRevocation.clearShields = { [weak self] in self?.shieldsCleared += 1 }
    }

    private var platformStopRing: (() -> Void)!

    override func tearDown() {
        DeviceRevocation.stopRing = platformStopRing
        DeviceRevocation.clearShields = platformClearShields
        DeviceRevocation.now = { Date() }
        DeviceRevocation.forgetPending()
        AgentIdentityStore.clear()
        LocationBuffer.clear()
        StubProtocol.reset()
        super.tearDown()
    }

    private func json(_ object: Any) -> Data { try! JSONSerialization.data(withJSONObject: object) }
    private var revoked: (Int, Data) { (401, json(["error": "device_revoked"])) }

    /// Paired, with a parent PIN and a stored bedtime, as the removed family left it.
    private func pairWithRules() {
        XCTAssertTrue(AgentIdentityStore.save(identity))
        store.write("pbkdf2$1$AA==$AA==", for: ParentPinStore.account)
        UserDefaults(suiteName: AgentIdentityStore.suiteName)?.set("21:00", forKey: "rules.bedtimeStart")
        LocationBuffer.append([LocationPing(lat: 1, lng: 2, accuracyM: 5, timestamp: Date())])
    }

    private func assertUnpaired(file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertNil(AgentIdentityStore.load(), "pairing gone", file: file, line: line)
        XCTAssertNil(store.read(AgentIdentityStore.Keys.deviceToken), "device token gone", file: file, line: line)
        XCTAssertNil(store.read(ParentPinStore.account), "parent PIN gone", file: file, line: line)
        XCTAssertNil(RuleStore.bedtimeStart(), "rules gone", file: file, line: line)
        XCTAssertTrue(LocationBuffer.load().isEmpty, "unsent location gone", file: file, line: line)
        XCTAssertEqual(shieldsCleared, 1, "shields lifted once", file: file, line: line)
    }

    private func assertStillPaired(file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(AgentIdentityStore.load(), identity, file: file, line: line)
        XCTAssertNotNil(store.read(ParentPinStore.account), file: file, line: line)
        XCTAssertEqual(shieldsCleared, 0, file: file, line: line)
    }

    func testUnpairAndANewPairingClearBothCommandStores() {
        // osra-security#93: a Lock or Pause from the old relationship must not survive it.
        let platformClearAll = ShieldSet.clearAllStores
        defer { ShieldSet.clearAllStores = platformClearAll }
        var cleared = 0
        ShieldSet.clearAllStores = { cleared += 1 }
        pairWithRules()
        DeviceRevocation.unpair()
        XCTAssertEqual(cleared, 1, "revocation clears the Lock and Pause stores")
        XCTAssertTrue(AgentIdentityStore.saveNewPairing(identity))
        XCTAssertEqual(cleared, 2, "a new pairing clears them too")
    }

    func testOnlyTheServersDeviceRevokedAnswerCounts() {
        XCTAssertTrue(DeviceRevocation.isRevoked(status: 401, body: json(["error": "device_revoked"])))
        XCTAssertFalse(DeviceRevocation.isRevoked(status: 401, body: json(["error": "session_revoked"])))
        XCTAssertFalse(DeviceRevocation.isRevoked(status: 401, body: json(["error": "invalid_signature"])))
        XCTAssertFalse(DeviceRevocation.isRevoked(status: 401, body: Data()))
        XCTAssertFalse(DeviceRevocation.isRevoked(status: 401, body: nil))
        XCTAssertFalse(DeviceRevocation.isRevoked(status: 401, body: Data("device_revoked".utf8)))
        XCTAssertFalse(DeviceRevocation.isRevoked(status: 403, body: json(["error": "device_revoked"])))
    }

    #if os(iOS)
    func testDefaultShieldClearRemovesUnscheduledActivitiesOnIOS() {
        RuleStore.recordUnscheduled(["bedtime.test"])
        defer { RuleStore.recordUnscheduled([]) }
        platformClearShields()
        XCTAssertEqual(RuleStore.unscheduled(), [], "the real iOS clear must run, not a platform-empty closure")
    }
    #endif

    @discardableResult
    private func syncRules() async -> RuleSyncer.Outcome {
        await RuleSyncer.syncNow(client: RuleSyncClient(session: StubProtocol.session), enforce: false)
    }

    private func upload() async -> LocationUploadOutcome {
        await LocationClient(session: StubProtocol.session)
            .upload(identity, [LocationPing(lat: 1, lng: 2, accuracyM: 5, timestamp: clock)])
    }

    private var paths: [String] { StubProtocol.requests.map { $0.request.url?.path ?? "" } }

    // Mutant: unpairing on the first answer.
    func testOneAnswerFromTheRulesRouteChangesNothing() async {
        pairWithRules()
        StubProtocol.response = revoked
        let outcome = await syncRules()
        if case .failed = outcome {} else { XCTFail("expected .failed, got \(outcome)") }
        assertStillPaired()
        XCTAssertEqual(RuleStore.bedtimeStart(), "21:00", "the rules stay in force")
    }

    // Mutant: counting an answer that comes too soon, or letting it move the clock of the first one.
    func testTheRulesRouteConfirmsAMinuteAfterTheFirstAnswerNotBefore() async {
        pairWithRules()
        StubProtocol.response = revoked
        await syncRules()
        clock += 59
        await syncRules()
        assertStillPaired()
        clock += 1
        let outcome = await syncRules()
        XCTAssertEqual(outcome, .notPaired)
        assertUnpaired()
        XCTAssertNil(DeviceRevocation.secondsUntilDue(), "nothing is left waiting")
    }

    // Mutant: a good answer that leaves the first one standing.
    func testAGoodAnswerInBetweenStartsAgain() async {
        pairWithRules()
        StubProtocol.response = revoked
        await syncRules()
        clock += 30
        StubProtocol.response = (202, Data())
        _ = await LocationClient(session: StubProtocol.session).reportAppliedRulesVersion(identity, 3)
        XCTAssertNil(DeviceRevocation.secondsUntilDue())
        clock += 60
        StubProtocol.response = revoked
        await syncRules()
        assertStillPaired()
    }

    // Mutant: a good answer that only counts for the first minute.
    func testAGoodAnswerTwoHoursLaterAlsoStartsAgain() async {
        pairWithRules()
        StubProtocol.response = revoked
        await syncRules()
        clock += 2 * 3_600
        StubProtocol.response = (200, Data("[]".utf8))
        _ = await CommandDrainer.drainNow(client: CommandClient(session: StubProtocol.session)) { .notPaired }
        clock += 60
        StubProtocol.response = revoked
        await syncRules()
        assertStillPaired()
    }

    // Mutants: `saveNewPairing` keeping the old first answer, or `unpair` keeping it.
    func testAFirstAnswerNeverCountsForANewPairing() async {
        pairWithRules()
        StubProtocol.response = revoked
        // Paired again over the old pairing, with the same device id, so only the new pairing can clear it.
        await syncRules()
        XCTAssertTrue(AgentIdentityStore.saveNewPairing(identity))
        XCTAssertNil(DeviceRevocation.secondsUntilDue())
        clock += 60
        await syncRules()
        assertStillPaired()
        // Removed, then paired again.
        DeviceRevocation.unpair()
        XCTAssertTrue(AgentIdentityStore.save(identity))
        clock += 60
        await syncRules()
        XCTAssertEqual(AgentIdentityStore.load(), identity, "the new pairing stays")
    }

    // An error, no connection or another 401 says nothing about the removal, so the first answer stays.
    func testAnAnswerThatSaysNothingKeepsTheFirstOne() async {
        pairWithRules()
        StubProtocol.response = revoked
        await syncRules()
        clock += 30
        StubProtocol.response = (503, Data())
        await syncRules()
        StubProtocol.response = (401, json(["error": "session_revoked"]))
        await syncRules()
        XCTAssertEqual(DeviceRevocation.secondsUntilDue(), 30)
        assertStillPaired()
    }

    // The first answer is on disk, not in memory. Mutant: keeping it in a variable, so a restart forgets it.
    func testTheFirstAnswerSurvivesARestart() async {
        pairWithRules()
        StubProtocol.response = revoked
        await syncRules()
        let stored = UserDefaults(suiteName: AgentIdentityStore.suiteName)
        XCTAssertEqual(stored?.object(forKey: "removal.firstAnswerAt") as? Date, clock)
        XCTAssertEqual(stored?.string(forKey: "removal.deviceId"), identity.deviceId)
        // What a restarted app finds: only what was stored.
        DeviceRevocation.forgetPending()
        stored?.set(clock, forKey: "removal.firstAnswerAt")
        stored?.set(identity.deviceId, forKey: "removal.deviceId")
        clock += 60
        await syncRules()
        assertUnpaired()
    }

    // Mutants: an old answer, one from the future (the clock was set back) or one for another pairing counting.
    func testAnOldFutureOrForeignFirstAnswerDoesNotCount() async {
        pairWithRules()
        StubProtocol.response = revoked
        await syncRules()
        clock += DeviceRevocation.staleAfter + 1
        await syncRules()
        assertStillPaired()
        clock -= 3_600
        await syncRules()
        assertStillPaired()
        UserDefaults(suiteName: AgentIdentityStore.suiteName)?.set("dev-0", forKey: "removal.deviceId")
        clock += 60
        await syncRules()
        assertStillPaired()
    }

    func testAnother401KeepsThePairing() async {
        pairWithRules()
        StubProtocol.response = (401, json(["error": "session_revoked"]))
        let outcome = await syncRules()
        if case .failed = outcome {} else { XCTFail("expected .failed, got \(outcome)") }
        assertStillPaired()
        XCTAssertNil(DeviceRevocation.secondsUntilDue())
    }

    func testACommandPollRunsNothingAndTheRulesRouteConfirms() async {
        pairWithRules()
        StubProtocol.response = revoked
        var syncs = 0
        let first = await CommandDrainer.drainNow(client: CommandClient(session: StubProtocol.session)) {
            syncs += 1
            return .notPaired
        }
        XCTAssertFalse(first.deviceRevoked)
        XCTAssertEqual(syncs, 0)
        XCTAssertEqual(StubProtocol.requests.count, 1, "the poll only")
        assertStillPaired()
        clock += 60
        let second = await CommandDrainer.drainNow(client: CommandClient(session: StubProtocol.session)) {
            syncs += 1
            return await self.syncRules()
        }
        XCTAssertTrue(second.deviceRevoked)
        XCTAssertEqual(syncs, 1)
        XCTAssertEqual(paths.last, "/v1/rules/child-1")
        assertUnpaired()
    }

    // Mutant: letting a second answer from the location route unpair without asking the rules route.
    func testLocationAnswersAloneNeverUnpair() async {
        pairWithRules()
        StubProtocol.responder = { request in
            request.url?.path == "/v1/location/ping" ? self.revoked : (200, Data("{}".utf8))
        }
        let first = await upload()
        XCTAssertEqual(first, .unauthorized)
        XCTAssertEqual(paths, ["/v1/location/ping"])
        clock += 60
        _ = await upload()
        XCTAssertEqual(paths.last, "/v1/rules/child-1", "the rules route is asked")
        assertStillPaired()
        XCTAssertNil(DeviceRevocation.secondsUntilDue(), "its good answer starts again")
        XCTAssertEqual(LocationBuffer.load().count, 1, "the unsent location stays")
    }

    func testALocationUploadOfARemovedPhoneUnpairsOnceTheRulesRouteConfirms() async {
        pairWithRules()
        StubProtocol.response = revoked
        _ = await upload()
        assertStillPaired()
        clock += 60
        let outcome = await upload()
        XCTAssertEqual(outcome, .unauthorized)
        assertUnpaired()
    }

    func testATelemetryReportOfARemovedPhoneUnpairsOnceTheRulesRouteConfirms() async {
        pairWithRules()
        StubProtocol.response = revoked
        _ = await LocationClient(session: StubProtocol.session).reportAppliedRulesVersion(identity, 3)
        assertStillPaired()
        clock += 60
        let status = await LocationClient(session: StubProtocol.session).reportAppliedRulesVersion(identity, 3)
        XCTAssertEqual(status, 401)
        assertUnpaired()
    }

    /// Mutant: let the report unpair by itself -> one wrong answer ends the protection.
    func testAPinReportIsAFirstAnswerOnly() async {
        pairWithRules()
        PinReports.add()
        StubProtocol.response = revoked
        let first = await CommandDrainer.drainNow(client: CommandClient(session: StubProtocol.session)) { .notPaired }
        XCTAssertFalse(first.deviceRevoked)
        assertStillPaired()
        XCTAssertEqual(PinReports.load().count, 1, "kept until the server has it")
        clock += 60
        let second = await CommandDrainer.drainNow(client: CommandClient(session: StubProtocol.session)) {
            await self.syncRules()
        }
        XCTAssertTrue(second.deviceRevoked)
        XCTAssertTrue(PinReports.load().isEmpty)
        assertUnpaired()
    }

    func testAPushTokenUploadIsAFirstAnswerOnly() async {
        pairWithRules()
        StubProtocol.response = revoked
        _ = await PushTokenRegistrar.register(tokenHex: "00abff10", session: StubProtocol.session)
        clock += 60
        _ = await PushTokenRegistrar.register(tokenHex: "00abff10", session: StubProtocol.session)
        assertStillPaired()
        await syncRules()
        assertUnpaired()
    }

    /// Every file that sends the device token also handles `device_revoked`, so a new caller cannot forget it.
    func testEveryDeviceTokenCallerHandlesRevocation() throws {
        let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Sources/FamilyShieldAgent")
        let files = try FileManager.default.contentsOfDirectory(atPath: folder.path).filter { $0.hasSuffix(".swift") }
        var callers: [String] = []
        for file in files {
            let text = try String(contentsOf: folder.appendingPathComponent(file), encoding: .utf8)
            guard text.contains("Bearer \\(identity.deviceToken)") else { continue }
            callers.append(file)
            XCTAssertTrue(text.contains("DeviceRevocation."), "\(file) sends the device token but never handles device_revoked")
        }
        XCTAssertGreaterThanOrEqual(callers.count, 4, "rules, commands, location and push: \(callers)")
    }

    @MainActor
    func testRevocationRehydratesPersistedRingBeforeClearing() async throws {
        let id = UUID()
        let backend = FakeRingBackend()
        let controller = RingController(backend: backend, store: UserDefaultsRingStore(),
                                       history: InMemoryRingHistory(), reporter: RecordingRingReporter(),
                                       audioPlayer: FakeRingAudioPlayer(),
                                       now: { Date() }, monotonic: { 0 }, bootSession: { 1 })
        await controller.stopForUnpair()
        let state = RingState(commandId: id, startedAt: Date(), endAt: Date().addingTimeInterval(300),
                              monotonicStart: 0, bootSession: 1)
        backend.scheduled = [id]
        UserDefaultsRingStore().save(state)
        await controller.resume()
        XCTAssertNotNil(controller.state)
        var stopTask: Task<Void, Never>?
        DeviceRevocation.stopRing = {
            stopTask = Task { @MainActor in await controller.stopForUnpair() }
        }
        DeviceRevocation.unpair()
        let completedStop = try XCTUnwrap(stopTask, "DeviceRevocation.stopRing was never invoked")
        await completedStop.value
        XCTAssertNil(controller.state)
        XCTAssertNil(UserDefaultsRingStore().load())
    }
}
