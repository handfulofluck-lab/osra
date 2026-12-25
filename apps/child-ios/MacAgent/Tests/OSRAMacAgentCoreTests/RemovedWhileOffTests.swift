import FamilyShieldAgent
import XCTest
@testable import OSRAMacAgentCore

/// A removal is confirmed twice before the Mac lets go, also when it was off while the parent removed it (#690).
/// The network is stubbed and the clock is the test's.
final class RemovedWhileOffTests: XCTestCase {

    private final class Secrets: SecretStore {
        private var values: [String: String] = [:]
        func read(_ account: String) -> String? { values[account] }
        func write(_ value: String, for account: String) -> Bool { values[account] = value; return true }
        func delete(_ account: String) { values[account] = nil }
    }

    private final class Stub: URLProtocol {
        static var answer: (status: Int, body: String) = (200, "")
        static var paths: [String] = []

        override class func canInit(with request: URLRequest) -> Bool { true }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
        override func startLoading() {
            Self.paths.append(request.url?.path ?? "")
            let response = HTTPURLResponse(url: request.url!, statusCode: Self.answer.status, httpVersion: nil,
                                           headerFields: nil)!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Data(Self.answer.body.utf8))
            client?.urlProtocolDidFinishLoading(self)
        }
        override func stopLoading() {}
    }

    private static let removed = (401, #"{"error":"device_revoked"}"#)
    private static let rules = (200, """
        {"rulesVersion": 3,
         "screenTime": {"dailyLimitMinutes": 0, "weekendLimitMinutes": 0, "bedtimeStart": "21:00",
                        "bedtimeEnd": "07:00", "schoolHours": {"start": "08:00", "end": "15:00", "days": []}},
         "webFilter": {"blockedCategories": [], "allowedDomains": [], "blockedDomains": [],
                       "safeSearchEnforced": false},
         "appRules": [], "routines": [], "alwaysAllowedApps": []}
        """)

    private var clock = Date(timeIntervalSince1970: 1_800_000_000)
    private var platformSecrets: SecretStore!
    private var platformStopRing: (() -> Void)!

    override func setUp() {
        super.setUp()
        platformSecrets = AgentIdentityStore.secrets
        AgentIdentityStore.secrets = Secrets()
        platformStopRing = DeviceRevocation.stopRing
        DeviceRevocation.stopRing = {}
        DeviceRevocation.now = { [weak self] in self?.clock ?? Date() }
        Stub.paths = []
        // Unpairing also forgets a first answer that another test left behind.
        DeviceRevocation.unpair()
        AgentIdentityStore.save(AgentIdentity(apiBaseURL: MacAgentServer.builtIn, deviceToken: "t", deviceId: "dev-1",
                                              childId: "child-1", familyId: "family-1", hmacSecret: "s"))
    }

    override func tearDown() {
        DeviceRevocation.unpair()
        DeviceRevocation.now = { Date() }
        DeviceRevocation.stopRing = platformStopRing
        AgentIdentityStore.secrets = platformSecrets
        super.tearDown()
    }

    private func ask() async -> Bool {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [Stub.self]
        return await AgentRuntime.askWhetherRemoved(client: RuleSyncClient(session: URLSession(configuration: configuration)))
    }

    // Mutant: asking only when a first "removed" answer is already waiting. A Mac that was off has none, so it
    // would keep its pairing for ever. The other mutant: letting go on the first answer.
    func testAMacThatWasOffLetsGoOnTheSecondAnswer() async {
        Stub.answer = Self.removed
        let first = await ask()
        XCTAssertFalse(first)
        XCTAssertNotNil(AgentIdentityStore.load())
        XCTAssertEqual(Stub.paths, ["/v1/rules/child-1"])

        clock += AgentLoop.Cadence.refused
        let second = await ask()
        XCTAssertTrue(second)
        XCTAssertNil(AgentIdentityStore.load())
    }

    // Mutant: taking a refused secret alone for a removal, or not starting again after a good answer.
    func testAGoodAnswerInBetweenStartsAgain() async {
        for answer in [Self.removed, Self.rules, Self.removed] {
            Stub.answer = answer
            let left = await ask()
            XCTAssertFalse(left)
            clock += AgentLoop.Cadence.refused
        }
        XCTAssertNotNil(AgentIdentityStore.load())
    }

    // Mutant: counting a server fault as an answer.
    func testAFaultIsNotAnAnswer() async {
        for answer in [(500, ""), (401, #"{"error":"unauthorized"}"#), (503, "")] {
            Stub.answer = answer
            let left = await ask()
            XCTAssertFalse(left)
            clock += AgentLoop.Cadence.refused
        }
        XCTAssertNil(DeviceRevocation.secondsUntilDue(), "nothing was counted")
    }
}
