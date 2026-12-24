import FamilyControls
import XCTest
@testable import FamilyShieldAgent

/// One rule refresh with the app's own apply path, stage by stage: fetch, store, Screen Time permission, daily state.
/// It runs inside the simulator app because the SwiftPM bundle has no app group container.
@available(iOS 17.4, *)
final class RuleRefreshStagesTests: XCTestCase {
    private let earlier = Date(timeIntervalSince1970: 1_700_000_000)

    private var directory: URL {
        get throws {
            try XCTUnwrap(FileManager.default.containerURL(
                forSecurityApplicationGroupIdentifier: AgentIdentityStore.suiteName), "no app group container")
        }
    }

    private func files() throws -> DailyScreenTimeFileStore { DailyScreenTimeFileStore(directory: try directory) }

    private func removeFiles() throws {
        let store = try files()
        for url in [store.stateURL, store.lockURL] where FileManager.default.fileExists(atPath: url.path) {
            try FileManager.default.removeItem(at: url)
        }
    }

    /// No daily limit, no bedtime, no routine, version 30.
    fileprivate static let rulesBody = Data("""
    { "rulesVersion": 30,
      "screenTime": { "dailyLimitMinutes": 0, "weekendLimitMinutes": 0, "bedtimeStart": "", "bedtimeEnd": "",
                      "schoolHours": { "start": "", "end": "", "days": [] } },
      "webFilter": { "blockedCategories": ["gambling"], "allowedDomains": [], "blockedDomains": [],
                     "safeSearchEnforced": true },
      "appRules": [], "routines": [], "alwaysAllowedApps": [] }
    """.utf8)

    override func setUpWithError() throws {
        try super.setUpWithError()
        AgentIdentityStore.clear()
        XCTAssertTrue(AgentIdentityStore.save(AgentIdentity(
            apiBaseURL: URL(string: "https://api.example.invalid")!, deviceToken: "device-jwt", deviceId: "dev-1",
            childId: "child-1", familyId: "fam-1", hmacSecret: "hmac")))
        // What an earlier build left: version 30 applied, nothing refused.
        RuleStore.save(try JSONDecoder().decode(RuleSet.self, from: Self.rulesBody), now: earlier)
        RuleStore.setAppliedRulesVersion(30)
        RuleStore.recordUnscheduled([])
        HelplineStore.clear()
        try removeFiles()
    }

    override func tearDownWithError() throws {
        RuleStore.clear()
        AgentIdentityStore.clear()
        try removeFiles()
        try super.tearDownWithError()
    }

    private var client: RuleSyncClient {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [RuleRefreshServer.self]
        return RuleSyncClient(session: URLSession(configuration: configuration))
    }

    /// The simulator app was never given Screen Time. The refresh stores the rules and stops at the permission check:
    /// the old version stays, nothing is listed as refused, and neither daily file is made.
    func testWithoutPermissionTheRefreshStopsBeforeTheDailyState() async throws {
        XCTAssertNotEqual(AuthorizationCenter.shared.authorizationStatus, .approved, "this row needs no permission")
        var reported: [Int] = []
        let outcome = await RuleSyncer.syncNow(client: client, reportApplied: { _, version in
            reported.append(version)
            return 202
        })
        guard case .synced(let rules) = outcome else { return XCTFail("got \(outcome)") }
        XCTAssertEqual(rules.effectiveRulesVersion, 30)
        XCTAssertGreaterThan(try XCTUnwrap(RuleStore.syncedAt()), earlier, "stored")
        XCTAssertEqual(HelplineStore.domains(), ["help.example"], "stored")
        XCTAssertEqual(RuleStore.appliedRulesVersion(), 30, "left from the earlier build")
        XCTAssertEqual(reported, [], "not applied by this refresh")
        XCTAssertEqual(RuleStore.unscheduled(), [])
        let trace = RefreshTrace.stages()
        XCTAssertTrue(trace.isSuperset(of: ["rules_stored", "apply_started", "apply_refused"]), "\(trace)")
        XCTAssertTrue(trace.isDisjoint(with: ["permission_approved", "permission_check_passed", "daily_files_written", "apply_finished"]), "\(trace)")
        let store = try files()
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.lockURL.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.stateURL.path))
        XCTAssertThrowsError(try ScreenTimeController().applyRules(rules, forDeviceID: "dev-1")) {
            XCTAssertEqual($0 as? ScreenTimeController.ApplyError, .notAuthorized)
        }
    }

    /// The step after the permission check, with the same rules: it makes both files, also with no daily limit.
    func testTheDailyStateIsWrittenWithoutALimit() throws {
        let rules = try JSONDecoder().decode(RuleSet.self, from: Self.rulesBody)
        try DailyScreenTimeMonitor.configure(rules, deviceID: "dev-1")
        let store = try files()
        XCTAssertTrue(FileManager.default.fileExists(atPath: store.lockURL.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: store.stateURL.path))
        RefreshTrace.begin()
        DailyScreenTimeMonitor.noteFiles()
        XCTAssertTrue(RefreshTrace.stages().contains("daily_files_seen"))
        try FileManager.default.removeItem(at: store.stateURL)
        RefreshTrace.begin()
        DailyScreenTimeMonitor.noteFiles()
        XCTAssertTrue(RefreshTrace.stages().contains("daily_files_missing"))
    }

    /// A lock file that can't be opened throws, so `applyRules` would list it as refused.
    func testALockThatCannotBeOpenedThrows() throws {
        let store = try files()
        try FileManager.default.createDirectory(at: store.lockURL, withIntermediateDirectories: false)
        let rules = try JSONDecoder().decode(RuleSet.self, from: Self.rulesBody)
        XCTAssertThrowsError(try DailyScreenTimeMonitor.configure(rules, deviceID: "dev-1")) {
            XCTAssertTrue($0 is DailyScreenTimeFileStore.StoreError, "got \(type(of: $0))")
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.stateURL.path))
    }
}

/// Answers the two requests of a refresh; nothing leaves the simulator.
@available(iOS 17.4, *)
private final class RuleRefreshServer: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        let body = request.url?.path == "/v1/blocklists"
            ? Data(#"{ "helplines": [{ "id": "synthetic", "domains": ["help.example"] }] }"#.utf8)
            : RuleRefreshStagesTests.rulesBody
        let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: body)
        client?.urlProtocolDidFinishLoading(self)
    }
}
