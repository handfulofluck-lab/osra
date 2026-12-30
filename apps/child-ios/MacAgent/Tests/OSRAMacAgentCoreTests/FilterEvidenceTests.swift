import XCTest
import OSRAMacAgentFilter
@testable import OSRAMacAgentCore

/// Codex's requirement (#989 `7073566839`): prove the capability drops when the evidence goes stale, with a
/// synthetic fixture rather than an unsupported way of killing a process. These tests use the real stores on
/// disk, not a mock, so the path from "a file with an old timestamp" to "the parent is told the filter is not
/// running" is the one that actually runs on a Mac.
final class FilterEvidenceTests: XCTestCase {

    private var directory: URL!
    private var policyStore: PolicySnapshotStore!
    private var livenessStore: FilterLivenessStore!
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("osra-evidence-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        policyStore = PolicySnapshotStore(url: directory.appendingPathComponent("filter-policy.json"), expectedOwner: nil)
        livenessStore = FilterLivenessStore(url: directory.appendingPathComponent("filter-status.json"))
        try policyStore.write(PolicySnapshot(version: 1,
                                             rulesVersion: 4,
                                             policy: FilterPolicy(blockedDomains: ["blocked.example"]),
                                             writtenAt: now))
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
    }

    // The healthy case, so the fixture below is a change of one variable rather than a different setup.
    func testFreshEvidenceWithAPolicyIsARunningFilter() throws {
        try livenessStore.write(FilterLiveness(running: true, updatedAt: now.addingTimeInterval(-30),
                                               appliedPolicyVersion: 1))
        let status = FilterObservation.current(safeSearchRequested: false,
                                               store: policyStore,
                                               livenessStore: livenessStore,
                                               now: now)
        XCTAssertEqual(status, FilterStatus(provider: .running, policyLoaded: true))
        // Not `ready` until a signed row has proven the filter's coverage.
        XCTAssertEqual(status.webFilterState, "degraded")
    }

    // The fixture Codex asked for: the extension stopped refreshing, the file is still on disk and still says
    // `running: true`, and the report must stop claiming a filter. This is the failure a killed process leaves.
    func testStaleEvidenceDropsTheCapabilityEvenThoughTheFileSaysRunning() throws {
        try livenessStore.write(FilterLiveness(running: true, updatedAt: now.addingTimeInterval(-6 * 60)))
        let status = FilterObservation.current(safeSearchRequested: false,
                                               store: policyStore,
                                               livenessStore: livenessStore,
                                               now: now)
        XCTAssertEqual(status.webFilterState, "unavailable")
        // And nothing else was allowed to promote it: the policy file is still there and still valid.
        XCTAssertNotNil(policyStore.read())
    }

    // The same fixture one tick inside the window: the boundary must be where the code says it is, not where a
    // flaky run happens to fall.
    func testTheBoundaryIsTheWindowItself() throws {
        try livenessStore.write(FilterLiveness(running: true, updatedAt: now.addingTimeInterval(-300)))
        XCTAssertEqual(FilterObservation.current(safeSearchRequested: false, store: policyStore,
                                                 livenessStore: livenessStore, now: now).webFilterState, "degraded")
        try livenessStore.write(FilterLiveness(running: true, updatedAt: now.addingTimeInterval(-301)))
        XCTAssertEqual(FilterObservation.current(safeSearchRequested: false, store: policyStore,
                                                 livenessStore: livenessStore, now: now).webFilterState, "unavailable")
    }

    // A clean stop writes its own word, and it must not need the window to expire to be believed.
    func testACleanStopIsBelievedImmediately() throws {
        try livenessStore.write(FilterLiveness(running: false, updatedAt: now))
        XCTAssertEqual(FilterObservation.current(safeSearchRequested: false, store: policyStore,
                                                 livenessStore: livenessStore, now: now).webFilterState, "unavailable")
    }

    // Running, fresh, with the family asking for SafeSearch: the Mac cannot enforce it, so `degraded`.
    func testAPolicyAskingForSafeSearchDegradesTheReport() throws {
        try livenessStore.write(FilterLiveness(running: true, updatedAt: now))
        XCTAssertEqual(FilterObservation.current(safeSearchRequested: true, store: policyStore,
                                                 livenessStore: livenessStore, now: now).webFilterState, "degraded")
    }

    // Mutant: asking whether the DAEMON can read the policy. It wrote the file, so it always can; an extension
    // the system keeps out of that folder would be reported as filtering while it enforces nothing.
    func testAnExtensionThatHoldsNoPolicyIsNotCounted() throws {
        try livenessStore.write(FilterLiveness(running: true, updatedAt: now))
        let status = FilterObservation.current(safeSearchRequested: false, store: policyStore,
                                               livenessStore: livenessStore, now: now)
        XCTAssertEqual(status, FilterStatus(provider: .running, policyLoaded: false))
    }

    // Mutant: accepting any old version for ever, or none at all for the seconds the extension needs.
    func testAnOldPolicyCountsOnlyWhileTheNewOneIsArriving() throws {
        let snapshot = PolicySnapshot(version: 5, rulesVersion: 4, policy: FilterPolicy(), writtenAt: now)
        func applied(_ version: Int?, after seconds: TimeInterval) -> Bool {
            FilterObservation.policyApplied(snapshot: snapshot,
                                            liveness: FilterLiveness(running: true, updatedAt: now,
                                                                     appliedPolicyVersion: version),
                                            now: now.addingTimeInterval(seconds))
        }
        XCTAssertTrue(applied(5, after: 9_999))
        XCTAssertTrue(applied(4, after: 60))
        XCTAssertFalse(applied(4, after: 121))
        XCTAssertFalse(applied(4, after: -60), "a clock that went back is not evidence")
        XCTAssertFalse(applied(6, after: 0), "a version nobody wrote")
        XCTAssertFalse(applied(nil, after: 0))
    }
}
