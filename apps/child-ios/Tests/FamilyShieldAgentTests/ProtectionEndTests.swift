import XCTest
@testable import FamilyShieldAgent

/// The server says that protection is off: the phone is let go. The real shields are `HostedTests/ProtectionEndStoreTests`.
final class ProtectionEndTests: XCTestCase {
    private let defaults = UserDefaults(suiteName: AgentIdentityStore.suiteName)!
    private var platformClearShields: () -> Void = {}
    private var platformStopRing: () -> Void = {}
    private var platformGiveUp: () -> Void = {}
    private var shieldsCleared = 0
    private let ended = Data(#"{"error":"monitoring_ended","childId":"child-1","protectionEnded":true}"#.utf8)
    private let rulesJSON = """
    { "id": "rs-1", "childId": "child-1", "rulesVersion": 3,
      "screenTime": { "dailyLimitMinutes": 120, "weekendLimitMinutes": 240, "bedtimeStart": "21:30", "bedtimeEnd": "06:45",
                      "schoolHours": { "start": "08:00", "end": "15:00", "days": [1] } },
      "webFilter": { "blockedCategories": [], "allowedDomains": [], "blockedDomains": ["bad.example"],
                     "safeSearchEnforced": true },
      "appRules": [{ "packageId": "com.example.blocked", "appName": "Blocked", "action": "block" }],
      "routines": [], "alwaysAllowedApps": [] }
    """

    override func setUp() {
        super.setUp()
        platformClearShields = DeviceRevocation.clearShields
        platformStopRing = DeviceRevocation.stopRing
        platformGiveUp = ProtectionEnd.giveUpPermission
        ProtectionEnd.giveUpPermission = {}
        AgentIdentityStore.secrets = InMemorySecretStore()
        AgentIdentityStore.clear()
        StubProtocol.reset()
        ProtectionEnd.resumed()
        DeviceRevocation.clearShields = { [weak self] in self?.shieldsCleared += 1 }
        DeviceRevocation.stopRing = {}
        pair()
        defaults.set(["com.example.blocked"], forKey: "apps.blockedBundleIdentifiers")
    }

    override func tearDown() {
        DeviceRevocation.clearShields = platformClearShields
        DeviceRevocation.stopRing = platformStopRing
        ProtectionEnd.giveUpPermission = platformGiveUp
        ProtectionEnd.resumed()
        AgentIdentityStore.clear()
        StubProtocol.reset()
        super.tearDown()
    }

    private func pair(deviceId: String = "dev-1") {
        XCTAssertTrue(AgentIdentityStore.save(AgentIdentity(
            apiBaseURL: URL(string: "https://api.example.invalid")!, deviceToken: "device-jwt", deviceId: deviceId,
            childId: "child-1", familyId: "fam-1", hmacSecret: "hmac")))
    }

    private var identity: AgentIdentity { AgentIdentityStore.load()! }
    private var hasRules: Bool { !RuleStore.blockedApps().isEmpty }
    private var rulesClient: RuleSyncClient { RuleSyncClient(session: StubProtocol.session) }

    private func sync(apply: RuleSyncer.Apply? = nil) async -> RuleSyncer.Outcome {
        await RuleSyncer.syncNow(client: rulesClient, enforce: false, refreshHelplines: false, apply: apply,
                                 reportApplied: { _, _ in 202 })
    }

    private func drain(shield: FakeShield = FakeShield(outcomes: []), ring: FakeRingCommands = FakeRingCommands()) async -> CommandDrainer.Result {
        await CommandDrainer.drainNow(client: CommandClient(session: StubProtocol.session),
                                      tokenSession: StubProtocol.session, ring: ring, shield: shield) { await self.sync() }
    }

    /// Commands for the poll, `rules` for the rule fetch, an empty 200 for the acks.
    private func answer(commands: [[String: Any]], rules: (Int, Data)) {
        StubProtocol.responder = { request in
            let path = request.url?.path ?? ""
            if path.hasSuffix("/commands") { return (200, try! JSONSerialization.data(withJSONObject: commands)) }
            return path.contains("/v1/rules/") ? rules : (200, Data("{}".utf8))
        }
    }

    private func body(_ json: String) -> Data { Data(json.utf8) }

    /// Mutant: read a missing kind as final.
    func testOnlyA428WithTheServersMarkCounts() {
        func kind(_ json: String, status: Int = 428) -> ProtectionEnd.Kind? {
            ProtectionEnd.kind(status: status, body: body(json))
        }
        XCTAssertEqual(kind(#"{"error":"something_new","protectionEnded":true,"endKind":"final"}"#), .final)
        for json in [#"{"protectionEnded":true,"endKind":"pause"}"#, #"{"protectionEnded":true,"endKind":"other"}"#,
                     #"{"protectionEnded":true,"endKind":1}"#, #"{"protectionEnded":true}"#] {
            XCTAssertEqual(kind(json), .pause, json)
        }
        for json in [#"{"error":"parental_consent_required"}"#, #"{"endKind":"final"}"#,
                     #"{"protectionEnded":false,"endKind":"final"}"#, #"{"protectionEnded":"true"}"#, #"[true]"#, "<html>"] {
            XCTAssertNil(kind(json), json)
        }
        XCTAssertNil(ProtectionEnd.kind(status: 428, body: nil))
        XCTAssertNil(ProtectionEnd.kind(status: 503, body: ended))
        XCTAssertNil(ProtectionEnd.kind(status: 200, body: ended))
    }

    /// The permission goes only with a final end, after the shields, whichever read or extension learns of it.
    func testOnlyAFinalEndGivesThePermissionBack() async {
        var order: [String] = []
        DeviceRevocation.clearShields = { order.append("shields") }
        ProtectionEnd.giveUpPermission = { order.append("permission") }
        StubProtocol.response = (428, body(#"{"protectionEnded":true,"endKind":"pause"}"#))
        _ = await sync()
        await ProtectionCheck.run(client: rulesClient)
        XCTAssertEqual(order, ["shields", "shields"])
        order = []
        StubProtocol.response = (428, body(#"{"protectionEnded":true,"endKind":"final"}"#))
        _ = await sync()
        await ProtectionCheck.run(client: rulesClient)
        XCTAssertEqual(order, ["shields", "permission", "shields", "permission"])
    }

    /// Mutant: run everything in the list -> a Lock from a 428 locks the phone.
    func testA428RunsOnlyTheCommandsThatLetGo() async {
        let list = #"[{"id":"c1","type":"lock"},{"id":"c2","type":"unlock"},{"id":"c3","type":"rules_updated"},"#
            + #"{"id":"c4","type":"resume_internet"},{"id":"c5","type":"ring"},{"id":"c6","type":"stop_ring"},"#
            + #"{"id":"c7","type":"resume"},{"id":"c8","type":"sos_clear"}]"#
        for mark in ["", #""protectionEnded":true,"endKind":"final","#] {
            StubProtocol.reset()
            defaults.set(["com.example.blocked"], forKey: "apps.blockedBundleIdentifiers")
            let answer = body("{\(mark)\"error\":\"x\",\"releaseCommands\":\(list)}")
            StubProtocol.responder = { request in
                let path = request.url?.path ?? ""
                if path.hasSuffix("/ack") { return (200, Data("{}".utf8)) }
                return (428, path.hasSuffix("/commands") ? answer : Data(#"{"error":"x"}"#.utf8))
            }
            let shield = FakeShield(outcomes: [.cleared, .cleared, .cleared])
            let ring = FakeRingCommands()
            let result = await drain(shield: shield, ring: ring)
            XCTAssertEqual(shield.calls, ["unshield lock", "unshield internet", "unshield lock"], mark)
            XCTAssertEqual(ring.stopCalls, 1, mark)
            XCTAssertEqual(result.handled, ["unlock", "resume_internet", "stop_ring", "resume"], mark)
            XCTAssertEqual(result.refused, ["sos_clear"], mark)
            XCTAssertTrue(result.consentWithdrawn, mark)
            XCTAssertEqual(hasRules, mark.isEmpty, "without the mark the rules stay")
            XCTAssertEqual(StubProtocol.requests.filter { $0.request.url?.path.hasSuffix("/ack") == true }.count, 5, mark)
        }
    }

    /// Mutant: act on any 428, or on any failure.
    func testWrongAnswersChangeNothing() async {
        for (status, body) in [(428, body(#"{"error":"parental_consent_required"}"#)), (503, ended), (599, Data())] {
            StubProtocol.response = (status, body)
            _ = await sync()
            _ = await drain()
            _ = await LocationClient(session: StubProtocol.session).upload(identity, [])
            await ProtectionCheck.run(client: rulesClient)
            XCTAssertTrue(hasRules, "\(status)")
            XCTAssertEqual(shieldsCleared, 0, "\(status)")
            XCTAssertFalse(ProtectionEnd.isOff(identity), "\(status)")
        }
    }

    /// Mutant: treat an unmarked 428 like any other failure.
    func testAPauseWithoutTheMarkStopsARingAndKeepsTheRules() async {
        var ringsStopped = 0
        DeviceRevocation.stopRing = { ringsStopped += 1 }
        StubProtocol.response = (428, body(#"{"error":"something_new"}"#))
        let outcome = await sync()
        XCTAssertEqual(outcome, .consentWithdrawn)
        XCTAssertEqual(ringsStopped, 1)
        XCTAssertTrue(hasRules)
        XCTAssertEqual(shieldsCleared, 0)
    }

    func testTheRuleSyncLetsGoAndItIsRemembered() async {
        StubProtocol.response = (428, ended)
        let outcome = await sync()
        XCTAssertEqual(outcome, .consentWithdrawn)
        XCTAssertFalse(hasRules)
        XCTAssertEqual(shieldsCleared, 1)
        XCTAssertTrue(ProtectionEnd.isOff(identity))
        pair(deviceId: "dev-2")
        XCTAssertFalse(ProtectionEnd.isOff(identity), "a new pairing starts clean")
    }

    /// Mutant: leave it to the rule sync alone.
    func testTheCommandPollLetsGoEvenWhenTheRuleSyncFails() async {
        StubProtocol.responder = { $0.url?.path.hasSuffix("/commands") == true ? (428, self.ended) : (503, Data()) }
        let result = await drain()
        XCTAssertTrue(result.consentWithdrawn)
        XCTAssertFalse(hasRules)
        XCTAssertEqual(shieldsCleared, 1)
    }

    /// iOS starts the app for a new position without draining the commands, so the phone asks for the rules at once.
    /// Mutant: let go on the answer to the upload itself.
    func testAPositionOrTheTelemetryOnlyMakesThePhoneAsk() async {
        let client = LocationClient(session: StubProtocol.session)
        let rules = Data(rulesJSON.utf8)
        StubProtocol.responder = { $0.url?.path.contains("/v1/rules/") == true ? (200, rules) : (428, self.ended) }
        _ = await client.upload(identity, [])
        _ = await client.reportGrant(identity, .noAccess)
        XCTAssertTrue(hasRules, "the rules answered 200")
        XCTAssertEqual(shieldsCleared, 0)

        StubProtocol.response = (428, ended)
        StubProtocol.responder = nil
        _ = await client.upload(identity, [])
        XCTAssertFalse(hasRules)
        XCTAssertEqual(shieldsCleared, 1)
    }

    func testTheExtensionLetsGoWithoutTheApp() async {
        StubProtocol.response = (428, ended)
        await ProtectionCheck.run(client: rulesClient)
        XCTAssertFalse(hasRules)
        XCTAssertEqual(shieldsCleared, 1)
        XCTAssertTrue(ProtectionEnd.isOff(identity))
    }

    /// Mutant: drop the check in the loop.
    func testALockInTheSameDrainIsRefusedAndAnUnlockRuns() async {
        answer(commands: [["id": "c1", "type": "rules_updated"], ["id": "c2", "type": "lock"],
                          ["id": "c3", "type": "pause_internet"], ["id": "c4", "type": "ring"],
                          ["id": "c5", "type": "unlock"]],
               rules: (428, ended))
        let shield = FakeShield(outcomes: [])
        let result = await drain(shield: shield)
        XCTAssertEqual(result.refused, ["lock", "pause_internet", "ring"])
        XCTAssertEqual(result.handled, ["rules_updated", "unlock"])
        XCTAssertEqual(shield.calls, ["unshield lock"])
        let reasons = StubProtocol.requests.filter { $0.request.url?.path.hasSuffix("/ack") == true }
            .compactMap { try? JSONSerialization.jsonObject(with: $0.body) as? [String: Any] }
            .compactMap { ($0["detail"] as? [String: Any])?["reason"] as? String }
        XCTAssertEqual(reasons, Array(repeating: "protection_ended", count: 3))
    }

    // MARK: - The family's plan is paused (#2024)

    private func plan(_ service: String, _ version: Int) -> Data {
        var json = try! JSONSerialization.jsonObject(with: Data(rulesJSON.utf8)) as! [String: Any]
        json["service"] = service
        json["serviceVersion"] = version
        return try! JSONSerialization.data(withJSONObject: json)
    }

    /// Mutants: release after saving, which forgets the pause; release at every paused answer; refuse the ring; let a
    /// lock through; call `resumed()` for a paused answer.
    func testAPlanPauseLetsGoOnceKeepsRingingAndEndsWithTheRules() async {
        let commands = [["id": "c1", "type": "rules_updated"], ["id": "c2", "type": "lock"], ["id": "c3", "type": "ring"]]
        answer(commands: commands, rules: (200, plan("paused", 1)))
        let ring = FakeRingCommands()
        let result = await drain(ring: ring)
        XCTAssertEqual(result.refused, ["lock"])
        XCTAssertEqual(ring.startedIds, ["c3"])
        XCTAssertEqual(ring.consentWithdrawalCalls, 0)
        XCTAssertTrue(RuleStore.servicePaused())
        XCTAssertEqual(shieldsCleared, 1)
        _ = await sync(apply: { _ in XCTFail("nothing is applied in a pause") })
        XCTAssertEqual(shieldsCleared, 1)

        answer(commands: [["id": "c4", "type": "lock"]], rules: (200, plan("running", 2)))
        let after = await drain()
        XCTAssertEqual(after.handled, ["lock"])
        XCTAssertTrue(hasRules)
        XCTAssertFalse(RuleStore.servicePaused())
    }

    /// Mutant: throw the answer away as before; follow a late one.
    func testTheExtensionFollowsAPlanPauseThatCounts() async {
        StubProtocol.response = (200, plan("running", 6))
        _ = await sync()
        StubProtocol.response = (200, plan("paused", 5))
        await ProtectionCheck.run(client: rulesClient)
        XCTAssertFalse(RuleStore.servicePaused())
        XCTAssertTrue(hasRules)
        StubProtocol.response = (200, plan("paused", 7))
        await ProtectionCheck.run(client: rulesClient)
        XCTAssertTrue(RuleStore.servicePaused())
        XCTAssertEqual(shieldsCleared, 1)
    }

    func testWhenProtectionStartsAgainTheRulesComeFirstAndALockWorks() async {
        ProtectionEnd.release(identity, kind: .pause)
        answer(commands: [["id": "c1", "type": "lock"]], rules: (200, Data(rulesJSON.utf8)))
        let result = await drain()
        XCTAssertEqual(result.handled, ["lock"])
        XCTAssertTrue(hasRules)
        XCTAssertFalse(ProtectionEnd.isOff(identity))
    }

    /// Two syncs at once: the older one still has rules from before the end.
    func testRulesFetchedBeforeTheEndAreNotApplied() async {
        let identity = self.identity
        StubProtocol.responder = { _ in
            ProtectionEnd.release(identity, kind: .pause)
            return (200, Data(self.rulesJSON.utf8))
        }
        let outcome = await sync(apply: { _ in XCTFail("old rules applied") })
        XCTAssertEqual(outcome, .failed("protection_ended_meanwhile"))
        XCTAssertFalse(hasRules)
        XCTAssertTrue(ProtectionEnd.isOff(identity))
    }

    func testAnEndWhileRulesAreAppliedClearsThemAgain() async {
        let identity = self.identity
        StubProtocol.response = (200, Data(rulesJSON.utf8))
        let outcome = await sync(apply: { _ in ProtectionEnd.release(identity, kind: .pause) })
        XCTAssertEqual(outcome, .consentWithdrawn)
        XCTAssertFalse(hasRules)
        XCTAssertEqual(shieldsCleared, 2)
    }
}
