import XCTest
@testable import FamilyShieldAgent

/// 5.5 PR C (#372): the rules the parent sets reach the app group, with days in the right numbering.
/// The network is stubbed here (`StubProtocol`); the live API run is `IntegrationTests/LiveAPITests` case 6.
final class RuleSyncTests: XCTestCase {

    private let defaults = UserDefaults(suiteName: AgentIdentityStore.suiteName)!
    private let base = URL(string: "https://api.example.invalid")!
    private let helplinesJSON = Data(#"{"helplines":[{"id":"support","domains":["Help.Example."]}]}"#.utf8)

    /// The shape `GET /v1/rules/:childId` returns (`toApiRuleSet`), including fields the agent ignores.
    private let rulesJSON = """
    {
      "id": "rs-1", "childId": "child-1", "updatedAt": "2026-10-24T20:00:00.000Z", "bonusMinutesToday": 0,
      "screenTime": { "dailyLimitMinutes": 120, "weekendLimitMinutes": 240, "bedtimeStart": "21:30",
                      "bedtimeEnd": "06:45", "schoolHours": { "start": "08:00", "end": "15:00", "days": [1,2,3,4,5] } },
      "webFilter": { "blockedCategories": ["gambling"], "allowedDomains": [], "blockedDomains": ["bad.example"],
                     "safeSearchEnforced": true, "youtubeRestrictedMode": "strict" },
      "appRules": [
        { "packageId": "com.example.blocked", "appName": "Blocked", "action": "block" },
        { "packageId": "com.example.limited", "appName": "Limited", "action": "time_limit", "dailyLimitMinutes": 30 },
        { "packageId": "com.example.allowed", "appName": "Allowed", "action": "allow" }
      ],
      "routines": [
        { "id": "r1", "name": "Homework", "startTime": "16:00", "endTime": "18:00", "days": [1, 7],
          "blockedApps": ["com.example.game"], "allowedApps": [] },
        { "name": "Late", "startTime": "22:00", "endTime": "02:00", "days": [5, 0, 9],
          "blockedApps": [], "allowedApps": ["com.example.reader"] }
      ],
      "alwaysAllowedApps": ["com.apple.mobilephone"],
      "socialMonitoring": {}, "contactAllowlist": []
    }
    """

    override func setUp() {
        super.setUp()
        AgentIdentityStore.secrets = InMemorySecretStore()
        AgentIdentityStore.clear()
        StubProtocol.reset()
    }

    override func tearDown() {
        AgentIdentityStore.clear()
        StubProtocol.reset()
        super.tearDown()
    }

    // MARK: - Day numbering

    func testRuleDaysMapToFoundationWeekdays() {
        // Rules: 1=Mon..7=Sun. Foundation: 1=Sun..7=Sat.
        XCTAssertEqual((1...7).map { Weekday.swiftWeekday(ruleDay: $0) }, [2, 3, 4, 5, 6, 7, 1])
        XCTAssertNil(Weekday.swiftWeekday(ruleDay: 0))
        XCTAssertNil(Weekday.swiftWeekday(ruleDay: 8))
    }

    func testParsesHHMM() {
        XCTAssertEqual(parseHHMM("06:45")?.hour, 6)
        XCTAssertEqual(parseHHMM("06:45")?.minute, 45)
        XCTAssertNil(parseHHMM("24:00"))
        XCTAssertNil(parseHHMM("7"))
    }

    #if os(iOS)
    func testScreenTimeApplyIsPresentOnIOS() {
        XCTAssertNotNil(RuleSyncer.defaultApply, "iOS must always have its Screen Time apply path")
    }
    #endif

    // MARK: - Decoding and storing

    func testDecodesTheServerShapeAndPicksTheBlockedApps() throws {
        let rules = try JSONDecoder().decode(RuleSet.self, from: Data(rulesJSON.utf8))
        XCTAssertEqual(rules.blockedBundleIdentifiers, ["com.example.blocked"], "only action == block")
        XCTAssertEqual(rules.screenTime.bedtimeStart, "21:30")
        XCTAssertEqual(rules.routines.count, 2)
    }

    func testSaveWritesTheKeysTheExtensionsRead() throws {
        let rules = try JSONDecoder().decode(RuleSet.self, from: Data(rulesJSON.utf8))
        XCTAssertTrue(RuleStore.save(rules))
        XCTAssertEqual(defaults.stringArray(forKey: "apps.blockedBundleIdentifiers"), ["com.example.blocked"])
        XCTAssertEqual(RuleStore.allowedApps(), ["com.example.allowed"], "only action == allow")
        XCTAssertEqual(RuleStore.alwaysAllowedApps(), ["com.apple.mobilephone"])
        XCTAssertEqual(defaults.string(forKey: "rules.bedtimeStart"), "21:30")
        XCTAssertEqual(defaults.stringArray(forKey: "rules.blockedDomains"), ["bad.example"])
        let schedules = RuleStore.routineSchedules()
        XCTAssertEqual(schedules.map(\.swiftWeekdays), [[2, 1], [6]], "Mon,Sun -> 2,1; Fri -> 6; 0 and 9 dropped")
        XCTAssertEqual(schedules.first?.blockedApps, ["com.example.game"])
        XCTAssertEqual(schedules.last?.allowedApps, ["com.example.reader"])
    }

    // MARK: - App group rules (ADR-0037 PR B3)

    private func withGroupRules(_ rules: String) -> Data {
        Data(rulesJSON.replacingOccurrences(of: "\"alwaysAllowedApps\":",
                                            with: "\"appGroupRules\": \(rules), \"alwaysAllowedApps\":").utf8)
    }

    func testTheGroupsTheParentBlockedAreReadLowercasedAndOnce() throws {
        let rules = try JSONDecoder().decode(RuleSet.self, from: withGroupRules("""
        [{ "groupId": "6F1C2B8E-3D4A-4E5F-9A0B-1C2D3E4F5A6B", "action": "block" },
         { "groupId": "6f1c2b8e-3d4a-4e5f-9a0b-1c2d3e4f5a6b", "action": "block" },
         { "groupId": "0E9D8C7B-6A5F-4E3D-8C2B-1A0F9E8D7C6B", "action": "limit" }]
        """))
        XCTAssertEqual(rules.blockedGroupIds, ["6f1c2b8e-3d4a-4e5f-9a0b-1c2d3e4f5a6b"], "block only, one per group")
    }

    func testAServerBeforeB3aSendsNoGroupRules() throws {
        let rules = try JSONDecoder().decode(RuleSet.self, from: Data(rulesJSON.utf8))
        XCTAssertNil(rules.appGroupRules)
        XCTAssertEqual(rules.blockedGroupIds, [])
    }

    func testTheBlockedGroupsAreStoredForTheGroupsScreenAndCleared() throws {
        let rules = try JSONDecoder().decode(RuleSet.self, from: withGroupRules("""
        [{ "groupId": "6F1C2B8E-3D4A-4E5F-9A0B-1C2D3E4F5A6B", "action": "block" }]
        """))
        XCTAssertTrue(RuleStore.save(rules))
        XCTAssertEqual(RuleStore.blockedGroupIds(), ["6f1c2b8e-3d4a-4e5f-9a0b-1c2d3e4f5a6b"])
        // A later sync without the rule lifts the parent app's block.
        XCTAssertTrue(RuleStore.save(try JSONDecoder().decode(RuleSet.self, from: Data(rulesJSON.utf8))))
        XCTAssertEqual(RuleStore.blockedGroupIds(), [])
        RuleStore.save(rules)
        AgentIdentityStore.clear()
        XCTAssertEqual(RuleStore.blockedGroupIds(), [], "unpairing clears it with the other rules")
    }

    // #602: the status screen reads back exactly when the rules were stored, and nothing before the first sync.
    func testSyncedAtIsWhenTheRulesWereStored() throws {
        RuleStore.clear()
        XCTAssertNil(RuleStore.syncedAt(), "never synced")
        let at = Date(timeIntervalSince1970: 1_800_000_000)
        XCTAssertTrue(RuleStore.save(try JSONDecoder().decode(RuleSet.self, from: Data(rulesJSON.utf8)), now: at))
        XCTAssertEqual(RuleStore.syncedAt(), at)
        RuleStore.clear()
        XCTAssertNil(RuleStore.syncedAt(), "unpairing forgets it")
    }

    // #602 item 4: a stored ruleset is a successful manual sync.
    func testASyncedRulesetIsASuccessfulManualSync() throws {
        let rules = try JSONDecoder().decode(RuleSet.self, from: Data(rulesJSON.utf8))
        XCTAssertTrue(SyncStatus.succeeded(.synced(rules)))
    }

    func testUnpairingClearsTheSyncedRules() throws {
        RuleStore.save(try JSONDecoder().decode(RuleSet.self, from: Data(rulesJSON.utf8)))
        AgentIdentityStore.clear()
        XCTAssertNil(defaults.stringArray(forKey: "apps.blockedBundleIdentifiers"))
        XCTAssertTrue(RuleStore.routineSchedules().isEmpty)
    }

    // MARK: - What a running interval shields (ShieldPolicy)

    /// Bedtime and an allow-list routine shield every website as well as every app but the allowed ones; a
    /// routine that only blocks some apps does not touch the web.
    func testEverythingExceptAllowedIncludesTheWeb() {
        XCTAssertTrue(ShieldPolicy.allExcept(["com.apple.mobilephone"]).shieldsAllWeb, "bedtime covers the browser")
        XCTAssertFalse(ShieldPolicy.only(["com.example.game"]).shieldsAllWeb)
        XCTAssertFalse(ShieldPolicy.none.shieldsAllWeb)
    }

    func testTheMonitorShieldsTheWebWhenThePolicySaysSo() throws {
        let source = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Sources/FamilyShieldAgent/DeviceActivityMonitor.swift")
        let text = try String(contentsOf: source, encoding: .utf8)
        let allExcept = try XCTUnwrap(text.range(of: "case .allExcept(let allowed):"))
        let web = try XCTUnwrap(text.range(of: "if policy.shieldsAllWeb { store.shield.webDomainCategories = .all() }"))
        let only = try XCTUnwrap(text.range(of: "case .only(let blocked):"))
        XCTAssertTrue(allExcept.lowerBound < web.lowerBound && web.lowerBound < only.lowerBound,
                      "the web shield is applied in the all-except branch")
    }

    private let homework = RuleStore.RoutineSchedule(name: "Homework", startTime: "16:00", endTime: "18:00",
                                                    swiftWeekdays: [2, 1], blockedApps: ["com.example.game"], allowedApps: [])
    private let lateReading = RuleStore.RoutineSchedule(name: "Late", startTime: "22:00", endTime: "02:00",
                                                       swiftWeekdays: [6], blockedApps: [], allowedApps: ["com.example.reader"])

    private func decide(_ activity: String, weekday: Int) -> ShieldPolicy {
        ShieldPolicy.decide(activity: activity, weekday: weekday, alwaysAllowed: ["com.example.always"],
                            allowed: ["com.example.allowed"], routines: [homework, lateReading])
    }

    func testBedtimeShieldsEverythingExceptTheAllowedAppsThePhoneAndOSRA() {
        // Android's RuleEngine step 5: bedtime blocks every app that is not allowed. Not the blocked list,
        // which is shielded all day anyway. osra#1627: both OSRA apps stay openable, built in rather than
        // left to a rule to list them (osra-security#133).
        XCTAssertEqual(decide("bedtime.bedtime", weekday: 4),
                       .allExcept(["com.example.always", "com.example.allowed", "com.apple.mobilephone",
                                   "com.osratech.child", "com.osratech.parent"]))
    }

    func testAnAllowListRoutineShieldsEverythingElse() {
        XCTAssertEqual(decide("routine.1", weekday: 6),
                       .allExcept(["com.example.always", "com.example.allowed", "com.apple.mobilephone",
                                   "com.osratech.child", "com.osratech.parent", "com.example.reader"]))
    }

    func testEveryAllExceptPolicyCarriesBothOSRAApps() {
        // The invariant osra-security#133 asked for: no store may build an "everything except" shield that
        // leaves out the recovery app or the parent app. Walks every activity the policy can produce.
        let activities = ["bedtime.bedtime", "routine.0", "routine.1"]
        for activity in activities {
            for weekday in 1...7 {
                if case let .allExcept(ids) = decide(activity, weekday: weekday) {
                    XCTAssertTrue(ids.contains("com.osratech.child"), "\(activity) day \(weekday) omitted Kids")
                    XCTAssertTrue(ids.contains("com.osratech.parent"), "\(activity) day \(weekday) omitted Parent")
                }
            }
        }
    }

    func testTheExemptionListIsTheOneEveryStoreShouldWrite() {
        // DailyScreenTime and the command stores both call this, so the three stores cannot drift apart.
        XCTAssertEqual(ShieldPolicy.exemptions(alwaysAllowed: ["com.example.always"], allowed: ["com.example.allowed"]),
                       ["com.example.always", "com.example.allowed", "com.apple.mobilephone",
                        "com.osratech.child", "com.osratech.parent"])
    }

    func testABlockListRoutineNeverShieldsAnOSRAApp() {
        // osra-security#133: the scratch contract that stayed open. A block list naming both OSRA apps plus an
        // ordinary game must shield only the game — the recovery app and the parent app stay reachable.
        let routine = RuleStore.RoutineSchedule(name: "Blocklist", startTime: "08:00", endTime: "09:00",
                                                swiftWeekdays: [2], blockedApps: ["com.example.game",
                                                                                 "com.osratech.child",
                                                                                 "com.osratech.parent"],
                                                allowedApps: [])
        let policy = ShieldPolicy.decide(activity: "routine.0", weekday: 2, alwaysAllowed: [], allowed: [],
                                         routines: [routine])
        XCTAssertEqual(policy, .only(["com.example.game"]))
    }

    func testABlockListRoutineOfOnlyOSRAAppsShieldsNothing() {
        let routine = RuleStore.RoutineSchedule(name: "Nothing", startTime: "08:00", endTime: "09:00",
                                                swiftWeekdays: [2],
                                                blockedApps: ["com.osratech.child", "com.osratech.parent"],
                                                allowedApps: [])
        XCTAssertEqual(ShieldPolicy.decide(activity: "routine.0", weekday: 2, alwaysAllowed: [], allowed: [],
                                           routines: [routine]), .none)
    }

    func testABlockListRoutineShieldsOnlyItsApps() {
        XCTAssertEqual(decide("routine.0", weekday: 2), .only(["com.example.game"]))
        XCTAssertEqual(decide("routine.0", weekday: 1), .only(["com.example.game"]))
    }

    func testARoutineShieldsNothingOnADayItDoesNotRun() {
        XCTAssertEqual(decide("routine.0", weekday: 4), .none, "Homework runs Mon and Sun (2, 1), not Wed")
        // Late runs on Friday (6) from 22:00 to 02:00. The interval that starts on Saturday night is not its.
        XCTAssertEqual(decide("routine.1", weekday: 7), .none)
    }

    func testAnUnknownActivityShieldsNothing() {
        XCTAssertEqual(decide("routine.9", weekday: 2), .none)
        XCTAssertEqual(decide("routine.0.2", weekday: 2), .none, "the old per-weekday names are not honoured")
        XCTAssertEqual(decide("something", weekday: 2), .none)
    }

    func testThePolicyReadsTheStoredRules() throws {
        RuleStore.save(try JSONDecoder().decode(RuleSet.self, from: Data(rulesJSON.utf8)))
        XCTAssertEqual(ShieldPolicy.current(activity: "routine.0", weekday: 2), .only(["com.example.game"]))
        XCTAssertEqual(ShieldPolicy.current(activity: "bedtime.bedtime", weekday: 2),
                       .allExcept(["com.apple.mobilephone", "com.example.allowed",
                                   "com.osratech.child", "com.osratech.parent"]), "duplicates collapse")
    }

    // MARK: - Registering and stopping activities

    func testOneActivityPerRoutineWhateverItsDays() {
        let everyDay = RuleStore.RoutineSchedule(name: "Every day", startTime: "08:00", endTime: "09:00",
                                                 swiftWeekdays: Array(1...7), blockedApps: ["x"], allowedApps: [])
        XCTAssertEqual(RoutinePlan.activityNames(for: [everyDay]), ["routine.0"], "seven days, one activity")
        XCTAssertEqual(RoutinePlan.activityNames(for: [everyDay, homework, lateReading]),
                       ["routine.0", "routine.1", "routine.2"])
    }

    func testStoppingClearsEachShieldBeforeMonitoringStops() {
        var calls: [String] = []
        ActivityTeardown.stop(["bedtime.bedtime", "routine.0"],
                              clearStore: { calls.append("clear \($0)") },
                              stopMonitoring: { calls.append("stop \($0.joined(separator: ","))") })
        XCTAssertEqual(calls, ["clear bedtime.bedtime", "clear routine.0", "stop bedtime.bedtime,routine.0"])
    }


    // MARK: - One sync, against a stubbed server

    private func pair() {
        XCTAssertTrue(AgentIdentityStore.save(AgentIdentity(
            apiBaseURL: base, deviceToken: "device-jwt", deviceId: "dev-1",
            childId: "child-1", familyId: "fam-1", hmacSecret: "hmac")))
    }

    private var stubbedClient: RuleSyncClient { RuleSyncClient(session: StubProtocol.session) }

    func testSyncFetchesWithTheDeviceTokenAndStores() async throws {
        pair()
        StubProtocol.response = (200, Data(rulesJSON.utf8))
        let outcome = await RuleSyncer.syncNow(client: stubbedClient, enforce: false)
        guard case .synced(let rules) = outcome else { return XCTFail("got \(outcome)") }
        XCTAssertEqual(rules.blockedBundleIdentifiers, ["com.example.blocked"])
        let rulesRequest = StubProtocol.requests.first?.request
        XCTAssertEqual(rulesRequest?.url?.path, "/v1/rules/child-1")
        XCTAssertEqual(rulesRequest?.value(forHTTPHeaderField: "Authorization"), "Bearer device-jwt")
        XCTAssertEqual(defaults.stringArray(forKey: "apps.blockedBundleIdentifiers"), ["com.example.blocked"])
    }

    // MARK: - The family's plan (#2024)

    /// One sync with these fields in the server's answer; says whether the answer was applied.
    private func sync(_ service: String?, _ version: Int?, blocked: String = "com.example.own") async throws -> Bool {
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(rulesJSON.utf8)) as? [String: Any])
        if let service { json["service"] = service }
        if let version { json["serviceVersion"] = version }
        let block: [[String: String]] = blocked.isEmpty ? [] : [["packageId": blocked, "appName": "x", "action": "block"]]
        json["appRules"] = block
        StubProtocol.response = (200, try JSONSerialization.data(withJSONObject: json))
        var applied = false
        _ = await RuleSyncer.syncNow(client: stubbedClient, refreshHelplines: false, apply: { _ in applied = true },
                                     reportApplied: { _, _ in 202 })
        return applied
    }

    // Mutants: read a missing or unknown value as "running"; ignore "running" with a lower version; let a pause
    // raise the version, so that an old "running" hides the current pause for good; leave the pause behind for the next pairing.
    func testAnswersCountByTheirVersion() async throws {
        defer { ProtectionEnd.resumed() }
        pair()
        _ = try await sync(nil, nil)
        XCTAssertFalse(RuleStore.servicePaused())
        _ = try await sync("paused", 5, blocked: "")
        XCTAssertTrue(RuleStore.servicePaused())
        _ = try await sync(nil, nil)
        _ = try await sync("something_new", 9)
        XCTAssertTrue(RuleStore.servicePaused())
        _ = try await sync("running", 4)
        XCTAssertFalse(RuleStore.servicePaused())
        _ = try await sync("paused", 5, blocked: "")
        XCTAssertTrue(RuleStore.servicePaused())
        AgentIdentityStore.clear()
        XCTAssertFalse(RuleStore.servicePaused())
        pair()
        _ = try await sync("paused", 1, blocked: "")
        XCTAssertTrue(RuleStore.servicePaused(), "another family counts from the start")
    }

    // Mutant: let an old "running" lower the version.
    func testALateRunningAnswerDoesNotLetAnOldPauseIn() async throws {
        defer { ProtectionEnd.resumed() }
        pair()
        _ = try await sync("running", 8)
        _ = try await sync("running", 4)
        let applied = try await sync("paused", 7, blocked: "")
        XCTAssertFalse(applied)
        XCTAssertFalse(RuleStore.servicePaused())
        XCTAssertEqual(RuleStore.blockedApps(), ["com.example.own"])
        _ = try await sync("paused", 9, blocked: "")
        XCTAssertTrue(RuleStore.servicePaused())
    }

    // Mutant: drop the isLate return, or refuse only the flag.
    func testALatePausedAnswerIsThrownAwayWithItsEmptyRules() async throws {
        pair()
        _ = try await sync("running", 6)
        for version in [5, 6, nil] {
            let applied = try await sync("paused", version, blocked: "")
            XCTAssertFalse(applied)
            XCTAssertFalse(RuleStore.servicePaused())
            XCTAssertEqual(RuleStore.blockedApps(), ["com.example.own"])
        }
    }

    // Mutants: save after apply, omit the fetch, or cap the stored list to the pause policy limit.
    func testFetchesHelplineExclusionsBeforeApplyingRules() async throws {
        pair()
        let packDomains = (1...51).map { "help-\($0).example" }
        let pack = ["helplines": [["id": "synthetic", "domains": packDomains + [" HELP-1.EXAMPLE. "]]]]
        let blocklist = try JSONSerialization.data(withJSONObject: pack)
        StubProtocol.responder = { request in
            if request.url?.path == "/v1/blocklists" { return (200, blocklist) }
            return (200, Data(self.rulesJSON.utf8))
        }
        var applied = false
        let outcome = await RuleSyncer.syncNow(client: stubbedClient, apply: { _ in
            applied = true
            let domains = HelplineStore.domains()
            XCTAssertEqual(domains, packDomains)
            XCTAssertEqual(
                HelplinePolicy.excludingHelplines(["chat.help-51.example", "blocked.example"], helplines: domains),
                ["blocked.example"]
            )
            XCTAssertEqual(HelplinePolicy.pauseInternetExceptions(domains), Array(packDomains.prefix(50)))
        }, reportApplied: { _, _ in 202 })
        guard case .synced = outcome else { return XCTFail("got \(outcome)") }
        XCTAssertTrue(applied)
        XCTAssertEqual(StubProtocol.requests.map { $0.request.url?.path }, ["/v1/rules/child-1", "/v1/blocklists"])
        XCTAssertEqual(StubProtocol.lastRequest?.value(forHTTPHeaderField: "Authorization"), "Bearer device-jwt")
    }

    // Mutant: treat a transient blocklist error as a rule-sync failure or replace the stored list with [].
    func testBlocklistFailureKeepsLastHelplinesAndStillAppliesRules() async {
        pair()
        HelplineStore.save(["previous.example"])
        StubProtocol.responder = { request in
            if request.url?.path == "/v1/blocklists" { return (503, Data()) }
            return (200, Data(self.rulesJSON.utf8))
        }
        var applied = false
        let outcome = await RuleSyncer.syncNow(client: stubbedClient, apply: { _ in
            applied = true
            XCTAssertEqual(HelplineStore.domains(), ["previous.example"])
        }, reportApplied: { _, _ in 202 })
        guard case .synced = outcome else { return XCTFail("got \(outcome)") }
        XCTAssertTrue(applied)
        XCTAssertEqual(StubProtocol.lastRequest?.url?.path, "/v1/blocklists")
    }

    // Mutant: save an empty parsed list and erase the last known exclusions.
    func testEmptyOrMissingListKeepsPreviousExclusions() async {
        pair()
        HelplineStore.save(["previous.example"])

        for data in [
            Data(#"{"helplines":[]}"#.utf8),
            Data("{}".utf8),
            Data(#"{"helplines":[{"id":"empty","domains":["*","."]}]}"#.utf8),
        ] {
            StubProtocol.responder = { request in
                if request.url?.path == "/v1/blocklists" { return (200, data) }
                return (200, Data(self.rulesJSON.utf8))
            }
            var applied = false
            let outcome = await RuleSyncer.syncNow(client: stubbedClient, apply: { _ in
                applied = true
                XCTAssertEqual(HelplineStore.domains(), ["previous.example"])
            }, reportApplied: { _, _ in 202 })
            guard case .synced = outcome else { return XCTFail("got \(outcome)") }
            XCTAssertTrue(applied)
        }
    }

    func testOptingOutOfHelplineRefreshOnlyFetchesRules() async {
        pair()
        StubProtocol.response = (200, Data(rulesJSON.utf8))
        let outcome = await RuleSyncer.syncNow(client: stubbedClient, enforce: false, refreshHelplines: false)
        guard case .synced = outcome else { return XCTFail("got \(outcome)") }
        XCTAssertEqual(StubProtocol.requests.map { $0.request.url?.path }, ["/v1/rules/child-1"])
    }

    // Mutant: swallow consent and revocation responses as ordinary blocklist failures.
    func testBlocklistConsentWithdrawalClearsHelplinesAndSkipsApply() async {
        pair()
        HelplineStore.save(["previous.example"])
        var ended = false
        StubProtocol.responder = { request in
            if request.url?.path == "/v1/blocklists" {
                ended = true
                return (428, Data(#"{"error":"parental_consent_required"}"#.utf8))
            }
            return ended ? (428, Data(#"{"error":"parental_consent_required","protectionEnded":true}"#.utf8))
                : (200, Data(self.rulesJSON.utf8))
        }
        let outcome = await RuleSyncer.syncNow(client: stubbedClient, enforce: false, apply: { _ in
            XCTFail("Rules must not be applied after consent is withdrawn")
        }, reportApplied: { _, _ in 202 })
        XCTAssertEqual(outcome, .consentWithdrawn)
        XCTAssertTrue(HelplineStore.domains().isEmpty)
    }

    func testBlocklistRevocationUnpairsAndClearsHelplines() async {
        pair()
        HelplineStore.save(["previous.example"])
        StubProtocol.responder = { request in
            if request.url?.path == "/v1/blocklists" {
                return (401, Data(#"{"error":"device_revoked"}"#.utf8))
            }
            return (200, Data(self.rulesJSON.utf8))
        }
        let outcome = await RuleSyncer.syncNow(client: stubbedClient, enforce: false)
        XCTAssertEqual(outcome, .notPaired)
        XCTAssertNil(AgentIdentityStore.load())
        XCTAssertTrue(HelplineStore.domains().isEmpty)
    }

    // Mutant: check identity only after fetching rules and before the blocklist request.
    func testOldPairingCannotWriteHelplinesAfterRePair() async {
        pair()
        StubProtocol.responder = { request in
            if request.url?.path == "/v1/blocklists" {
                XCTAssertTrue(AgentIdentityStore.saveNewPairing(AgentIdentity(
                    apiBaseURL: self.base, deviceToken: "new-device-jwt", deviceId: "dev-2",
                    childId: "child-2", familyId: "fam-2", hmacSecret: nil)))
                HelplineStore.save(["new-pairing.example"])
                return (200, self.helplinesJSON)
            }
            return (200, Data(self.rulesJSON.utf8))
        }
        let outcome = await RuleSyncer.syncNow(client: stubbedClient, apply: { _ in
            XCTFail("Rules fetched for the previous pairing must never be applied")
        }, reportApplied: { _, _ in 202 })
        XCTAssertEqual(outcome, .notPaired)
        XCTAssertEqual(AgentIdentityStore.load()?.deviceId, "dev-2")
        XCTAssertEqual(HelplineStore.domains(), ["new-pairing.example"])
        XCTAssertNil(RuleStore.syncedAt())
    }

    func testAResponseForAnOldPairingDoesNotApplyToTheNewDevice() async {
        pair()
        StubProtocol.responder = { _ in
            XCTAssertTrue(AgentIdentityStore.saveNewPairing(AgentIdentity(
                apiBaseURL: self.base, deviceToken: "new-device-jwt", deviceId: "dev-2",
                childId: "child-2", familyId: "fam-2", hmacSecret: nil)))
            return (200, Data(self.rulesJSON.utf8))
        }
        let outcome = await RuleSyncer.syncNow(client: stubbedClient, apply: { _ in
            XCTFail("Rules fetched for the previous pairing must never be applied")
        })
        XCTAssertEqual(outcome, .notPaired)
        XCTAssertNil(RuleStore.syncedAt())
        XCTAssertEqual(AgentIdentityStore.load()?.deviceId, "dev-2")
    }

    func testWithdrawnConsentClearsTheStoredRules() async throws {
        pair()
        RuleStore.save(try JSONDecoder().decode(RuleSet.self, from: Data(rulesJSON.utf8)))
        StubProtocol.response = (428, Data(#"{"error":"parental_consent_required","protectionEnded":true}"#.utf8))
        let outcome = await RuleSyncer.syncNow(client: stubbedClient, enforce: false)
        XCTAssertEqual(outcome, .consentWithdrawn)
        XCTAssertNil(defaults.stringArray(forKey: "apps.blockedBundleIdentifiers"))
    }

    func testAnyOtherFailureKeepsTheLastRules() async throws {
        pair()
        RuleStore.save(try JSONDecoder().decode(RuleSet.self, from: Data(rulesJSON.utf8)))
        StubProtocol.response = (500, Data())
        let outcome = await RuleSyncer.syncNow(client: stubbedClient, enforce: false)
        guard case .failed = outcome else { return XCTFail("got \(outcome)") }
        XCTAssertEqual(defaults.stringArray(forKey: "apps.blockedBundleIdentifiers"), ["com.example.blocked"])
    }

    // MARK: - #475: the rules version the phone applied

    private func rules(version: Int?) -> Data {
        guard let version else { return Data(rulesJSON.utf8) }
        return Data(rulesJSON.replacingOccurrences(of: #""id": "rs-1","#, with: #""id": "rs-1", "rulesVersion": \#(version),"#).utf8)
    }

    func testTheVersionIsStoredAndReportedAfterASuccessfulApply() async throws {
        pair()
        RuleStore.clear()
        StubProtocol.response = (200, rules(version: 4))
        var reported: [Int] = []
        let outcome = await RuleSyncer.syncNow(client: stubbedClient, apply: { _ in },
                                               reportApplied: { _, v in reported.append(v); return 202 })
        guard case .synced(let synced) = outcome else { return XCTFail("got \(outcome)") }
        XCTAssertEqual(synced.rulesVersion, 4)
        XCTAssertEqual(RuleStore.appliedRulesVersion(), 4)
        XCTAssertEqual(reported, [4], "sent on telemetry straight after the apply")
    }

    func testAFailedApplyKeepsTheOldVersionAndReportsNothing() async throws {
        pair()
        RuleStore.clear()
        RuleStore.setAppliedRulesVersion(3)
        StubProtocol.response = (200, rules(version: 4))
        struct Refused: Error {}
        var reported: [Int] = []
        let outcome = await RuleSyncer.syncNow(client: stubbedClient, apply: { _ in throw Refused() },
                                               reportApplied: { _, v in reported.append(v); return 202 })
        guard case .synced = outcome else { return XCTFail("got \(outcome)") }
        XCTAssertEqual(RuleStore.appliedRulesVersion(), 3, "a refused apply is not an applied version")
        XCTAssertEqual(reported, [])
    }

    func testStoringWithoutApplyingRecordsNoVersion() async throws {
        pair()
        RuleStore.clear()
        StubProtocol.response = (200, rules(version: 4))
        var reported: [Int] = []
        _ = await RuleSyncer.syncNow(client: stubbedClient, enforce: false,
                                     reportApplied: { _, v in reported.append(v); return 202 })
        XCTAssertNil(RuleStore.appliedRulesVersion(), "fetched and stored is not applied")
        XCTAssertEqual(reported, [])
    }

    func testAServerWithoutAVersionIsReadAsOne() async throws {
        pair()
        RuleStore.clear()
        StubProtocol.response = (200, rules(version: nil))
        _ = await RuleSyncer.syncNow(client: stubbedClient, apply: { _ in }, reportApplied: { _, _ in 202 })
        XCTAssertEqual(RuleStore.appliedRulesVersion(), 1)
    }

    func testTelemetryCarriesTheAppliedVersionAndOmitsItBeforeTheFirstApply() async throws {
        pair()
        RuleStore.clear()
        let identity = try XCTUnwrap(AgentIdentityStore.load())
        let client = LocationClient(session: StubProtocol.session)
        StubProtocol.response = (202, Data("{}".utf8))

        // Before any apply: no field at all, never 0.
        _ = await client.reportGrant(identity, .background)
        var body = try XCTUnwrap(sentBody(StubProtocol.requests.last))
        XCTAssertEqual(body["locationGrant"] as? String, "background")
        XCTAssertNil(body["appliedRulesVersion"], "absent until the phone has applied a rule set")

        RuleStore.setAppliedRulesVersion(5)
        _ = await client.reportGrant(identity, .background)
        body = try XCTUnwrap(sentBody(StubProtocol.requests.last))
        XCTAssertEqual(body["appliedRulesVersion"] as? Int, 5)

        let status = await client.reportAppliedRulesVersion(identity, 6)
        XCTAssertEqual(status, 202)
        let last = try XCTUnwrap(StubProtocol.requests.last)
        XCTAssertEqual(last.request.url?.path, "/v1/devices/dev-1/telemetry")
        body = try XCTUnwrap(sentBody(last))
        XCTAssertEqual(body["appliedRulesVersion"] as? Int, 6)
        XCTAssertNil(body["locationGrant"], "the version report carries no grant it did not read")
    }

    private func sentBody(_ entry: (request: URLRequest, body: Data)?) -> [String: Any]? {
        guard let entry else { return nil }
        return (try? JSONSerialization.jsonObject(with: entry.body)) as? [String: Any]
    }

    /// #509 review: `clear()` must drop the applied version with the rules, checked directly rather than through a
    /// value left over from an earlier row. Mutant: leave `Keys.appliedRulesVersion` out of the clear list.
    func testClearRemovesTheAppliedVersionWithTheRules() throws {
        RuleStore.save(try JSONDecoder().decode(RuleSet.self, from: Data(rulesJSON.utf8)))
        RuleStore.setAppliedRulesVersion(7)
        XCTAssertEqual(RuleStore.appliedRulesVersion(), 7)
        RuleStore.clear()
        XCTAssertNil(RuleStore.appliedRulesVersion(), "a cleared phone has applied nothing")
        XCTAssertNil(defaults.object(forKey: "rules.appliedVersion"))
        XCTAssertNil(defaults.stringArray(forKey: "apps.blockedBundleIdentifiers"))
    }

    func testUnpairedDoesNotCallTheServer() async {
        let outcome = await RuleSyncer.syncNow(client: stubbedClient, enforce: false)
        XCTAssertEqual(outcome, .notPaired)
        XCTAssertNil(StubProtocol.lastRequest)
    }
}

/// Answers every request with `responder` (or `response`), and records each request with its body.
final class StubProtocol: URLProtocol {
    static var response: (Int, Data)?
    static var responder: ((URLRequest) -> (Int, Data))?
    /// Response headers for every answer (`X-Push-Token`, #383).
    static var headers: [String: String]?
    static var requests: [(request: URLRequest, body: Data)] = []
    static var lastRequest: URLRequest? {
        get { requests.last?.request }
        set { if newValue == nil { requests = [] } }
    }

    static func reset() {
        response = nil
        responder = nil
        headers = nil
        requests = []
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        Self.requests.append((request, Self.body(of: request)))
        let (status, body) = Self.responder?(request) ?? Self.response ?? (599, Data())
        let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: Self.headers)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: body)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}

    /// URLSession moves the body into a stream before a protocol sees it.
    private static func body(of request: URLRequest) -> Data {
        if let body = request.httpBody { return body }
        guard let stream = request.httpBodyStream else { return Data() }
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while stream.hasBytesAvailable {
            let read = stream.read(&buffer, maxLength: buffer.count)
            if read <= 0 { break }
            data.append(buffer, count: read)
        }
        return data
    }

    /// A session whose every request is answered by this protocol.
    static var session: URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [StubProtocol.self]
        return URLSession(configuration: config)
    }
}
