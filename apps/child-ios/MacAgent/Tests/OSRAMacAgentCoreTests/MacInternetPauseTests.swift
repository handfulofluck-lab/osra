import FamilyShieldAgent
import OSRAMacAgentFilter
import XCTest
@testable import OSRAMacAgentCore

/// Pause and resume through the real files, with a stand-in for the filter extension. Each names its mutant.
final class MacInternetPauseTests: XCTestCase {

    private var directory: URL!
    private var policies: PolicySnapshotStore!
    private var liveness: FilterLivenessStore!
    private var states: PauseStateStore!
    private var clock = Date(timeIntervalSince1970: 1_800_000_000)
    private var lines: [String] = []
    /// What the filter does while the daemon waits. By default it applies whatever is on disk.
    private var filterTurn: () throws -> Void = {}

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("osra-pause-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        policies = PolicySnapshotStore(url: directory.appendingPathComponent("filter-policy.json"), expectedOwner: nil)
        liveness = FilterLivenessStore(url: directory.appendingPathComponent("filter-status.json"))
        states = PauseStateStore(url: directory.appendingPathComponent("pause-state.json"))
        filterTurn = { [unowned self] in try self.applyWhatIsOnDisk() }
        _ = try MacPolicyPublisher.publish(try rules(), helplines: ["help.example"], store: policies, now: clock)
        try applyWhatIsOnDisk()
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
    }

    private func rules(blocked: String = "blocked.example") throws -> RuleSet {
        let json = """
        {"rulesVersion": 3,
         "screenTime": {"dailyLimitMinutes": 0, "weekendLimitMinutes": 0, "bedtimeStart": "21:00",
                        "bedtimeEnd": "07:00", "schoolHours": {"start": "08:00", "end": "15:00", "days": []}},
         "webFilter": {"blockedCategories": [], "allowedDomains": [], "blockedDomains": ["\(blocked)"],
                       "safeSearchEnforced": false},
         "appRules": [], "routines": [], "alwaysAllowedApps": []}
        """
        return try JSONDecoder().decode(RuleSet.self, from: Data(json.utf8))
    }

    private func applyWhatIsOnDisk() throws {
        try liveness.write(FilterLiveness(running: true, updatedAt: clock, appliedPolicyVersion: policies.read()?.version))
    }

    private func makePause() -> MacInternetPause {
        MacInternetPause(policyStore: policies, livenessStore: liveness, stateStore: states,
                         helplines: { ["help.example"] },
                         timing: .init(wait: 2, step: 1),
                         now: { [unowned self] in self.clock },
                         sleep: { [unowned self] _ in try? self.filterTurn() },
                         log: { [unowned self] in self.lines.append($0) })
    }

    private var policy: FilterPolicy? { policies.read()?.policy }

    // Mutant: acknowledging when the file is written rather than when the filter holds it.
    func testAPauseIsDoneOnlyWhenTheFilterHoldsIt() async throws {
        let pause = makePause()
        filterTurn = {}
        let unconfirmed = await pause.shield(.internet)
        XCTAssertEqual(unconfirmed, .pending)
        XCTAssertEqual(states.read()?.isApplied, false)

        filterTurn = { [unowned self] in try self.applyWhatIsOnDisk() }
        let confirmed = await pause.shield(.internet)
        XCTAssertEqual(confirmed, .applied)
        XCTAssertEqual(states.read()?.isApplied, true)
        XCTAssertEqual(states.read()?.op, 1, "the same command offered again is not a second pause")
    }

    // Mutant: dropping the family's rules, the helplines or OSRA's own server when a pause is written.
    func testAPauseKeepsTheRulesAndTheWayBack() async {
        _ = await makePause().shield(.internet)
        XCTAssertEqual(policy?.decide(host: "school.example"), .block(reason: "paused_internet"))
        XCTAssertEqual(policy?.decide(host: "help.example"), .allow)
        XCTAssertEqual(policy?.decide(host: MacAgentServer.stagingHost), .allow)

        let resumed = await makePause().unshield(.internet)
        XCTAssertEqual(resumed, .cleared)
        XCTAssertEqual(policy?.decide(host: "school.example"), .allow)
        XCTAssertEqual(policy?.decide(host: "blocked.example"), .block(reason: "blocked_domain:blocked.example"))
    }

    // Mutant: refusing, or forgetting, a Resume while the filter is not answering.
    func testAResumeIsKeptUntilTheFilterIsBack() async throws {
        let pause = makePause()
        _ = await pause.shield(.internet)
        filterTurn = {}
        let resumed = await pause.unshield(.internet)
        XCTAssertEqual(resumed, .pending)
        XCTAssertEqual(policy?.pausedInternet, false, "written at once, so a filter that comes back starts unpaused")

        try applyWhatIsOnDisk()
        pause.reconcile()
        XCTAssertEqual(states.read()?.isApplied, true, "confirmed on the next cycle")
    }

    // Mutant: waiting for ever on a Mac that has no filter, instead of telling the parent.
    func testAMacWithNoFilterSaysSo() async throws {
        try FileManager.default.removeItem(at: liveness.url)
        filterTurn = {}
        let paused = await makePause().shield(.internet)
        XCTAssertEqual(paused, .failed("filter_not_installed"))
        XCTAssertEqual(policy?.pausedInternet, false)
        let resumed = await makePause().unshield(.internet)
        XCTAssertEqual(resumed, .cleared, "nothing is paused where nothing filters")
    }

    // Mutant: recording a pause that could not be written, or acknowledging it.
    func testAFailedWriteFailsAndMovesNothing() async throws {
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: policies.url.path)
        let outcome = await makePause().shield(.internet)
        XCTAssertEqual(outcome, .failed("policy_not_written"))
        XCTAssertNil(states.read())
    }

    // Mutant: a rule sync that ends the pause, or one that brings an ended pause back.
    func testARuleSyncDuringAPauseKeepsIt() async throws {
        _ = await makePause().shield(.internet)
        _ = try MacPolicyPublisher.publish(try rules(blocked: "new.example"), helplines: ["help.example"],
                                           pausedUntil: states.read()?.pausedUntil, store: policies, now: clock)
        XCTAssertEqual(policy?.pausedInternet, true)
        XCTAssertEqual(policy?.blockedDomains, ["new.example"])

        _ = await makePause().unshield(.internet)
        _ = try MacPolicyPublisher.publish(try rules(blocked: "newer.example"), helplines: ["help.example"],
                                           pausedUntil: states.read()?.pausedUntil, store: policies, now: clock)
        XCTAssertEqual(policy?.pausedInternet, false)
    }

    // Mutant: no end, or an end that every cycle moves forward.
    func testAPauseEndsAfterADay() async {
        let pause = makePause()
        _ = await pause.shield(.internet)
        clock += PauseState.longestPause - 1
        pause.reconcile()
        XCTAssertEqual(policy?.pausedInternet, true)
        clock += 1
        pause.reconcile()
        XCTAssertEqual(policy?.pausedInternet, false)
        XCTAssertEqual(states.read()?.desired, .unpaused)
        XCTAssertTrue(lines.contains("event=pause_ended reason=time_limit"))
    }

    // Mutant: leaving a child offline after the record of the pause is lost, or after the Mac left the family.
    func testNoRecordAndNoFamilyBothMeanOnline() async {
        let pause = makePause()
        _ = await pause.shield(.internet)
        states.clear()
        pause.reconcile()
        XCTAssertEqual(policy?.pausedInternet, false)

        _ = await pause.shield(.internet)
        pause.release()
        XCTAssertEqual(policy, FilterPolicy())
        XCTAssertNil(states.read())
    }

    // Mutant: answering for Lock, which this Mac cannot do yet.
    func testALockIsNotAPause() async {
        let outcome = await makePause().shield(.lock)
        XCTAssertFalse(outcome.isApplied)
        XCTAssertEqual(policy?.pausedInternet, false)
    }
}
