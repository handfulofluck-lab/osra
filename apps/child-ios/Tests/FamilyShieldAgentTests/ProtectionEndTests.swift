import XCTest
@testable import FamilyShieldAgent

/// The server says that protection is off: the phone is let go. The real shields are `HostedTests/ProtectionEndStoreTests`.
final class ProtectionEndTests: XCTestCase {
    private let defaults = UserDefaults(suiteName: AgentIdentityStore.suiteName)!
    private var platformClearShields: () -> Void = {}
    private var platformStopRing: () -> Void = {}
    private var shieldsCleared = 0
    private let ended = Data(#"{"error":"monitoring_ended","childId":"child-1"}"#.utf8)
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

    func testOnlyA428WithAKnownReasonCounts() {
        for reason in ["parental_consent_required", "consent_jurisdiction_mismatch", "not_yet_available", "monitoring_ended"] {
            XCTAssertTrue(ProtectionEnd.isAnswer(status: 428, body: Data(#"{"error":"\#(reason)"}"#.utf8)), reason)
        }
        XCTAssertFalse(ProtectionEnd.isAnswer(status: 428, body: Data(#"{"error":"something_new"}"#.utf8)))
        XCTAssertFalse(ProtectionEnd.isAnswer(status: 428, body: Data("<html>".utf8)))
        XCTAssertFalse(ProtectionEnd.isAnswer(status: 428, body: nil))
        XCTAssertFalse(ProtectionEnd.isAnswer(status: 503, body: ended))
        XCTAssertFalse(ProtectionEnd.isAnswer(status: 200, body: ended))
    }

    /// Mutant: act on any 428, or on any failure.
    func testWrongAnswersChangeNothing() async {
        for (status, body) in [(428, Data(#"{"error":"something_new"}"#.utf8)), (503, ended), (599, Data())] {
            StubProtocol.response = (status, body)
            _ = await sync()
            _ = await drain()
            await ProtectionCheck.run(client: rulesClient)
            XCTAssertTrue(hasRules, "\(status)")
            XCTAssertEqual(shieldsCleared, 0, "\(status)")
            XCTAssertFalse(ProtectionEnd.isOff(identity), "\(status)")
        }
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

    /// iOS starts the app for a new position without draining the commands, so that answer has to be enough.
    func testAPositionOrATelemetryUploadLetsGo() async {
        StubProtocol.response = (428, ended)
        _ = await LocationClient(session: StubProtocol.session).upload(identity, [])
        XCTAssertFalse(hasRules)
        XCTAssertEqual(shieldsCleared, 1)
        _ = await LocationClient(session: StubProtocol.session).reportAppliedRulesVersion(identity, 1)
        XCTAssertEqual(shieldsCleared, 2)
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

    func testWhenProtectionStartsAgainTheRulesComeFirstAndALockWorks() async {
        ProtectionEnd.release(identity)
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
            ProtectionEnd.release(identity)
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
        let outcome = await sync(apply: { _ in ProtectionEnd.release(identity) })
        XCTAssertEqual(outcome, .consentWithdrawn)
        XCTAssertFalse(hasRules)
        XCTAssertEqual(shieldsCleared, 2)
    }
}
