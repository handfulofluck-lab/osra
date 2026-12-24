import XCTest
@testable import FamilyShieldAgent

/// #1805 follow-up: the permission reads as undetermined first and is approved later.
@MainActor
final class ScreenTimeStartTests: XCTestCase {
    private var status = ScreenTimeStatus.notDetermined
    private var sleeps = 0
    private var approveAfter: Int?

    private let rules = Data("""
    { "rulesVersion": 5,
      "screenTime": { "dailyLimitMinutes": 0, "weekendLimitMinutes": 0, "bedtimeStart": "", "bedtimeEnd": "",
                      "schoolHours": { "start": "", "end": "", "days": [] } },
      "webFilter": { "blockedCategories": [], "allowedDomains": [], "blockedDomains": [], "safeSearchEnforced": true },
      "appRules": [], "routines": [], "alwaysAllowedApps": [] }
    """.utf8)

    override func setUp() async throws {
        try await super.setUp()
        AgentIdentityStore.secrets = InMemorySecretStore()
        AgentIdentityStore.clear()
        RuleStore.clear()
        StubProtocol.reset()
        XCTAssertTrue(AgentIdentityStore.save(AgentIdentity(
            apiBaseURL: URL(string: "https://api.example.invalid")!, deviceToken: "device-jwt", deviceId: "dev-1",
            childId: "child-1", familyId: "fam-1", hmacSecret: "hmac")))
    }

    override func tearDown() async throws {
        CommandDrainer.settleScreenTime = {}
        RuleStore.clear()
        AgentIdentityStore.clear()
        StubProtocol.reset()
        try await super.tearDown()
    }

    private func makeStart() -> ScreenTimeStart {
        ScreenTimeStart(status: { self.status }, sleep: { _ in
            self.sleeps += 1
            if self.sleeps == self.approveAfter { self.status = .approved }
        })
    }

    private struct NotAuthorized: Error {}

    private func sync() async {
        _ = await RuleSyncer.syncNow(client: RuleSyncClient(session: StubProtocol.session), refreshHelplines: false,
                                     apply: { _ in if self.status != .approved { throw NotAuthorized() } },
                                     reportApplied: { _, _ in 202 })
    }

    func testTheWaitEndsWhenThePermissionIsApproved() async {
        RuleStore.setAppliedRulesVersion(4)
        approveAfter = 3
        await makeStart().settle()
        XCTAssertEqual(status, .approved)
        XCTAssertEqual(sleeps, 3)
    }

    func testAPermissionThatNeverSettlesCostsOneWait() async {
        RuleStore.setAppliedRulesVersion(4)
        let start = makeStart()
        await start.settle()
        XCTAssertEqual(sleeps, 50)
        await start.settle()
        XCTAssertEqual(sleeps, 50, "a second drain does not wait again")
        XCTAssertLessThan(ScreenTimeStart.longestWaitSeconds, CommandDrainer.wakeDeadlineSeconds)
    }

    func testAPhoneThatNeverAppliedRulesDoesNotWait() async {
        await makeStart().settle()
        XCTAssertEqual(sleeps, 0)
    }

    /// Undetermined first, approved later: the refused rules are applied without a new app open.
    func testRulesRefusedAtStartAreAppliedWhenThePermissionArrives() async {
        StubProtocol.response = (200, rules)
        let start = makeStart()
        await sync()
        XCTAssertNil(RuleStore.appliedRulesVersion())
        XCTAssertTrue(RuleStore.applyOwed())

        status = .approved
        await start.statusChanged(to: .approved) { await self.sync() }
        XCTAssertEqual(RuleStore.appliedRulesVersion(), 5)
        XCTAssertFalse(RuleStore.applyOwed())

        let requests = StubProtocol.requests.count
        await start.statusChanged(to: .approved) { await self.sync() }
        XCTAssertEqual(StubProtocol.requests.count, requests, "nothing is owed any more")
    }

    func testADeniedPermissionAppliesNothing() async {
        RuleStore.setApplyOwed(true)
        var synced = false
        await makeStart().statusChanged(to: .denied) { synced = true }
        XCTAssertFalse(synced)
        XCTAssertTrue(RuleStore.applyOwed())
    }

    /// The Lock is written only after the wait, and the wait comes before the first request.
    func testALockWaitsForThePermissionAtStart() async throws {
        RuleStore.setAppliedRulesVersion(4)
        approveAfter = 2
        let start = makeStart()
        var requestsBeforeTheAnswer = -1
        CommandDrainer.settleScreenTime = {
            await start.settle()
            requestsBeforeTheAnswer = StubProtocol.requests.count
        }
        StubProtocol.response = (200, Data(#"[{ "id": "c1", "type": "lock" }]"#.utf8))
        let shield = PermissionShield { await MainActor.run { self.status == .approved } }
        let result = await CommandDrainer.drainNow(client: CommandClient(session: StubProtocol.session), shield: shield,
                                                   sync: { .notPaired })
        XCTAssertEqual(result.handled, ["lock"])
        XCTAssertEqual(requestsBeforeTheAnswer, 0)
        let ack = try XCTUnwrap(StubProtocol.requests.first { $0.request.url?.path.hasSuffix("/ack") == true })
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: ack.body) as? [String: Any])
        XCTAssertEqual(body["status"] as? String, "ok")
    }
}

/// Refuses a Lock without the permission, as `LiveDeviceShield` does.
private struct PermissionShield: DeviceShielding {
    let approved: @Sendable () async -> Bool

    func shield(_ set: ShieldSet, blockAllWebContent: Bool) async -> ShieldOutcome {
        await approved() ? .applied : .failed("not_authorized")
    }

    func unshield(_ set: ShieldSet) async -> ShieldOutcome { .cleared }
}
