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
        pair()
    }

    private func pair() {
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

    /// Ahmed: an unlock that arrives at app start opens the phone also when iOS never answers.
    func testAnUnlockStillRunsAfterAWaitWithoutAnAnswer() async throws {
        RuleStore.setAppliedRulesVersion(4)
        let start = makeStart()
        CommandDrainer.settleScreenTime = { await start.settle() }
        StubProtocol.response = (200, Data(#"[{ "id": "c1", "type": "unlock" }]"#.utf8))
        let shield = FakeShield(outcomes: [])
        _ = await CommandDrainer.drainNow(client: CommandClient(session: StubProtocol.session), shield: shield,
                                          sync: { .notPaired })
        XCTAssertEqual(status, .notDetermined)
        XCTAssertEqual(sleeps, 50)
        XCTAssertEqual(shield.calls, ["unshield lock"])
    }

    // MARK: - An apply that never returns

    /// It is given up on, noted and told to the parent; no second one starts beside it; and when it returns after all,
    /// the app refreshes again and the rules count as applied.
    func testAStalledApplyIsNoticedToldAndTriedAgain() async {
        StubProtocol.response = (200, rules)
        let runner = ApplyRunner()
        let stuck = DispatchSemaphore(value: 0)
        let retried = expectation(description: "refreshed again")
        var told: [Bool] = []
        RuleSyncer.inForceChanged = { told.append(!RuleStore.applyOwed()) }
        RuleSyncer.retryAfterStall = { retried.fulfill() }
        defer {
            RuleSyncer.inForceChanged = {}
            RuleSyncer.retryAfterStall = {}
        }
        func refresh(_ apply: @escaping RuleSyncer.Apply) async {
            _ = await RuleSyncer.syncNow(client: RuleSyncClient(session: StubProtocol.session), refreshHelplines: false,
                                         apply: apply, runner: runner, applyWithin: 0.2, reportApplied: { _, _ in 202 })
        }

        await refresh { _ in stuck.wait() }
        XCTAssertNil(RuleStore.appliedRulesVersion())
        XCTAssertEqual(RefreshTrace.stages(), ["rules_stored", "apply_started", "apply_stalled"])
        XCTAssertEqual(told, [false])

        await refresh { _ in XCTFail("a second apply beside the stuck one") }
        XCTAssertEqual(RefreshTrace.stages(), ["rules_stored", "earlier_apply_running"])
        XCTAssertEqual(told, [false], "told once")

        stuck.signal()
        await fulfillment(of: [retried], timeout: 5)
        await refresh { _ in }
        XCTAssertEqual(RuleStore.appliedRulesVersion(), 5)
        XCTAssertEqual(RefreshTrace.stages(), ["rules_stored", "apply_started", "apply_finished"])
        XCTAssertEqual(told, [false, true])
    }

    /// A call that never comes back and holds its own thread for good. The refresh still ends, the last step reached stays
    /// readable, later refreshes end at once, and a new app process (a new runner) applies the rules.
    func testACallThatNeverReturnsCannotHoldTheRefresh() async {
        StubProtocol.response = (200, rules)
        func refresh(_ runner: ApplyRunner, _ apply: @escaping RuleSyncer.Apply) async -> TimeInterval {
            let start = Date()
            _ = await RuleSyncer.syncNow(client: RuleSyncClient(session: StubProtocol.session), refreshHelplines: false,
                                         apply: apply, runner: runner, applyWithin: 0.5, reportApplied: { _, _ in 202 })
            return Date().timeIntervalSince(start)
        }
        let runner = ApplyRunner()
        let first = await refresh(runner) { _ in
            RefreshTrace.note(.appsApplied)
            while true { Thread.sleep(forTimeInterval: 60) }
        }
        XCTAssertLessThan(first, 10)
        XCTAssertEqual(RefreshTrace.stages(), ["rules_stored", "apply_started", "apps_applied", "apply_stalled"])
        XCTAssertTrue(RuleStore.applyOwed())

        let second = await refresh(runner) { _ in XCTFail("a second apply beside the stuck one") }
        XCTAssertLessThan(second, 10)
        XCTAssertNil(RuleStore.appliedRulesVersion())

        _ = await refresh(ApplyRunner()) { _ in }
        XCTAssertEqual(RuleStore.appliedRulesVersion(), 5)
        XCTAssertFalse(RuleStore.applyOwed())
    }

    /// If every apply ends late, a paired phone refreshes again once, not in a loop. An unpaired phone is cleaned up
    /// after every late end, and that does not use up the refresh.
    func testLateEndsRefreshOnceAndAlwaysCleanUp() async {
        StubProtocol.response = (200, rules)
        let runner = ApplyRunner()
        let done = Order()
        RuleSyncer.retryAfterStall = { done.add("refreshed") }
        RuleSyncer.clearAfterStall = { done.add("cleaned up") }
        defer {
            RuleSyncer.retryAfterStall = {}
            RuleSyncer.clearAfterStall = {}
        }
        for unpaired in [true, false, false, true, true] {
            pair()
            let stuck = DispatchSemaphore(value: 0)
            _ = await RuleSyncer.syncNow(client: RuleSyncClient(session: StubProtocol.session), refreshHelplines: false,
                                         apply: { _ in stuck.wait() }, runner: runner, applyWithin: 0.1,
                                         reportApplied: { _, _ in 202 })
            XCTAssertTrue(RefreshTrace.stages().contains("apply_stalled"))
            if unpaired { AgentIdentityStore.clear() }
            stuck.signal()
            // Longer than the late end needs to report itself.
            try? await Task.sleep(nanoseconds: 500_000_000)
        }
        XCTAssertEqual(done.names, ["cleaned up", "refreshed", "cleaned up", "cleaned up"])
    }

    /// Two refreshes at once: the second waits, and its rules are the ones written last.
    func testASecondApplyWaitsForAFastOne() async throws {
        let runner = ApplyRunner()
        let order = Order()
        async let first: Void = runner.run(within: 5, endedLate: {}) {
            Thread.sleep(forTimeInterval: 0.3)
            order.add("first")
        }
        try await Task.sleep(nanoseconds: 100_000_000)
        try await runner.run(within: 5, endedLate: {}) { order.add("second") }
        try await first
        XCTAssertEqual(order.names, ["first", "second"])
    }

    func testRulesThatAreNotInForceAreReportedAsLimited() throws {
        func features(inForce: Bool) throws -> [String: String] {
            let report = CapabilityReport(client: .init(version: "1.0.0", build: 70, flavour: .dev), screenTime: .approved,
                                          location: .noAccess, backgroundRefreshOn: true, groups: nil,
                                          rulesInForce: inForce)
            return try XCTUnwrap(report.json["features"] as? [String: String])
        }
        let limited = try features(inForce: false)
        XCTAssertEqual(limited["app_blocking"], "degraded")
        XCTAssertEqual(limited["screen_time"], "degraded")
        XCTAssertEqual(limited["lock_screen"], "ready", "Lock doesn't depend on the stored rules")
        XCTAssertEqual(try features(inForce: true)["screen_time"], "ready")
    }

    func testTheTraceHoldsOnlyFixedNamesAndTimes() async throws {
        StubProtocol.response = (200, rules)
        status = .approved
        await sync()
        let defaults = try XCTUnwrap(UserDefaults(suiteName: AgentIdentityStore.suiteName))
        let trace = try XCTUnwrap(defaults.dictionary(forKey: RefreshTrace.key))
        XCTAssertTrue(Set(trace.keys).isSubset(of: Set(RefreshTrace.Stage.allCases.map(\.rawValue))))
        XCTAssertTrue(trace.values.allSatisfy { $0 is Date })
        RuleStore.clear()
        XCTAssertNil(defaults.dictionary(forKey: RefreshTrace.key), "unpairing removes it")
    }
}

private final class Order: @unchecked Sendable {
    private let lock = NSLock()
    private var list: [String] = []
    var names: [String] { lock.withLock { list } }
    func add(_ name: String) { lock.withLock { list.append(name) } }
}

/// Refuses a Lock without the permission, as `LiveDeviceShield` does.
private struct PermissionShield: DeviceShielding {
    let approved: @Sendable () async -> Bool

    func shield(_ set: ShieldSet, blockAllWebContent: Bool) async -> ShieldOutcome {
        await approved() ? .applied : .failed("not_authorized")
    }

    func unshield(_ set: ShieldSet) async -> ShieldOutcome { .cleared }
}
