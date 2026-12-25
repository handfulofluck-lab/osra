import FamilyShieldAgent
import OSRAMacAgentFilter
import XCTest
@testable import OSRAMacAgentCore

/// A removed Mac also ends its web filter: every way out of a pairing empties the filter's own file (#690, #988).
/// The files are real, the server is not. Each names its mutant.
final class RemovedMacStopsFilteringTests: XCTestCase {
    private final class Secrets: SecretStore {
        private var values: [String: String] = [:]
        func read(_ account: String) -> String? { values[account] }
        func write(_ value: String, for account: String) -> Bool { values[account] = value; return true }
        func delete(_ account: String) { values[account] = nil }
    }

    private var directory: URL!
    private var policies: PolicySnapshotStore!
    private var states: PauseStateStore!
    private var pause: MacInternetPause!
    private var identity: AgentIdentity?
    private var proof = SecretProof.Outcome.accepted
    private var drain = AgentLoop.Drain()
    private var sync = AgentLoop.Sync.synced(version: 3)
    private let clock = Date(timeIntervalSince1970: 1_800_000_000)

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("osra-removed-\(UUID().uuidString)")
        policies = PolicySnapshotStore(url: directory.appendingPathComponent("filter-policy.json"), expectedOwner: nil)
        states = PauseStateStore(url: directory.appendingPathComponent("pause-state.json"))
        let clock = self.clock
        pause = MacInternetPause(policyStore: policies,
                                 livenessStore: FilterLivenessStore(url: directory.appendingPathComponent("filter-status.json")),
                                 stateStore: states, helplines: { [] }, timing: .init(wait: 0, step: 1),
                                 now: { clock }, sleep: { _ in }, log: { _ in })
        identity = AgentIdentity(apiBaseURL: MacAgentServer.builtIn, deviceToken: "t", deviceId: "dev-1",
                                 childId: "child-1", familyId: "family-1", hmacSecret: "s")
        try policies.write(PolicySnapshot(version: 7, rulesVersion: 3,
                                          policy: FilterPolicy(blockedDomains: ["blocked.example"]), writtenAt: clock))
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
    }

    private func makeLoop() -> AgentLoop {
        AgentLoop(AgentLoop.Dependencies(
            loadIdentity: { self.identity },
            prove: { _ in self.proof },
            drain: {
                if self.drain.revoked { self.identity = nil }
                return self.drain
            },
            syncRules: {
                if self.sync == .notPaired { self.identity = nil }
                return self.sync
            },
            heartbeat: { _ in 202 },
            confirmRemoval: {
                self.identity = nil
                return true
            },
            reconcilePause: { self.pause.reconcile() },
            release: { self.pause.release() },
            log: { _ in }))
    }

    private var isEmpty: Bool { policies.read()?.policy == FilterPolicy() }

    // Mutant: emptying the rules of a Mac that is still paired.
    func testAPairedMacKeepsItsRules() async {
        await makeLoop().tick(now: clock)
        XCTAssertFalse(isEmpty)
    }

    // Mutant: a removal that clears the pairing and not the file, while the agent runs.
    func testARemovalInTheRunningAgentEmptiesTheFilter() async {
        let loop = makeLoop()
        await loop.tick(now: clock)
        drain.revoked = true
        await loop.tick(now: clock + 60)
        XCTAssertTrue(isEmpty)
        XCTAssertEqual(policies.read()?.version, 8, "a higher version, so the filter reads it")
    }

    // Mutant: the same for a removal found at start.
    func testARemovalFoundAtStartEmptiesTheFilter() async {
        proof = .refused("device_has_no_secret")
        await makeLoop().tick(now: clock)
        XCTAssertTrue(isEmpty)
    }

    // Mutant: the same for a pairing that ended during a rule sync.
    func testAPairingThatEndedDuringASyncEmptiesTheFilter() async {
        sync = .notPaired
        await makeLoop().tick(now: clock)
        XCTAssertTrue(isEmpty)
    }

    // Mutant: `osra-agent unpair` leaving the file, which no agent may be left to repair.
    func testUnpairEmptiesTheFilter() {
        let platform = AgentIdentityStore.secrets
        AgentIdentityStore.secrets = Secrets()
        defer { AgentIdentityStore.secrets = platform }
        AgentIdentityStore.save(identity!)
        XCTAssertTrue(AgentRuntime.unpair(pause))
        XCTAssertNil(AgentIdentityStore.load())
        XCTAssertTrue(isEmpty)
    }

    // Mutant: a crash between the two steps leaving the rules for good.
    func testAStartWithoutAPairingEmptiesTheFilter() async {
        identity = nil
        await makeLoop().tick(now: clock)
        XCTAssertTrue(isEmpty)
    }

    // Mutant: one attempt only. The store refuses a file with the wrong mode, which stands in for any failed write.
    func testAFailureIsTriedAgainOnTheNextCycleAndAtTheNextStart() async throws {
        for restart in [false, true] {
            try policies.write(PolicySnapshot(version: 20, rulesVersion: 3,
                                              policy: FilterPolicy(blockedDomains: ["blocked.example"]), writtenAt: clock))
            try setMode(0o644)
            identity = nil
            var loop = makeLoop()
            await loop.tick(now: clock)
            XCTAssertFalse(isEmpty)
            try setMode(0o600)
            if restart { loop = makeLoop() }
            await loop.tick(now: clock + AgentLoop.Cadence.unpaired)
            XCTAssertTrue(isEmpty, "restart: \(restart)")
            try FileManager.default.removeItem(at: policies.url)
        }
    }

    // Mutant: leaving a file that cannot be read, although a running filter keeps the last policy it read.
    func testAFileThatCannotBeReadIsReplaced() throws {
        try Data("{".utf8).write(to: policies.url)
        try setMode(0o600)
        XCTAssertTrue(pause.release())
        XCTAssertTrue(isEmpty)
    }

    // Mutant: a removed Mac staying offline because a pause was on, or the pause coming back with the next family.
    func testAPauseEndsWithTheFamily() async throws {
        try states.write(PauseState(op: 1, desired: .paused, updatedAt: clock))
        pause.reconcile()
        XCTAssertEqual(policies.read()?.policy.pausedInternet, true)
        drain.revoked = true
        await makeLoop().tick(now: clock)
        XCTAssertTrue(isEmpty)
        XCTAssertNil(states.read())
    }

    // Mutant: creating the file on a Mac that never had one.
    func testAMacThatNeverFilteredGetsNoFile() throws {
        try FileManager.default.removeItem(at: policies.url)
        XCTAssertTrue(pause.release())
        XCTAssertFalse(FileManager.default.fileExists(atPath: policies.url.path))
    }

    private func setMode(_ mode: Int) throws {
        try FileManager.default.setAttributes([.posixPermissions: mode], ofItemAtPath: policies.url.path)
    }
}
