import Foundation
import XCTest
@testable import FamilyShieldAgent

final class CommandFetchProbeTests: XCTestCase {
    private let staging = URL(string: "https://api.staging.osratech.com")!
    private let otherServer = URL(string: "https://api.example.test")!

    override func setUp() {
        super.setUp()
        StubProtocol.reset()
    }

    override func tearDown() {
        StubProtocol.reset()
        super.tearDown()
    }

    func testRingAndDisabledProbeKeepTheirOwnNotificationPaths() {
        XCTAssertEqual(CommandFetchProbe.route(marker: nil, enabled: true, builtInServer: staging), .ring)
        XCTAssertEqual(CommandFetchProbe.route(marker: "1", enabled: false, builtInServer: staging), .passThrough)
        XCTAssertEqual(CommandFetchProbe.route(marker: "1", enabled: true, builtInServer: staging), .probe)
    }

    func testEnabledProbeIsStillRestrictedToTheExactStagingOrigin() {
        for server in [
            nil, otherServer,
            URL(string: "http://api.staging.osratech.com"),
            URL(string: "https://api.staging.osratech.com:444"),
            URL(string: "https://api.staging.osratech.com/elsewhere"),
            URL(string: "https://api.staging.osratech.com?parameter=other")
        ] {
            XCTAssertEqual(CommandFetchProbe.route(marker: "1", enabled: true, builtInServer: server), .passThrough)
        }
    }

    func testMissingCredentialStopsBeforeNetworkAccess() async {
        let client = CommandClient(session: StubProtocol.session)
        let outcome = await CommandFetchProbe.run(identity: .credentialUnavailable, client: client)
        XCTAssertEqual(outcome, .credentialUnavailable)
        XCTAssertTrue(StubProtocol.requests.isEmpty)
    }

    func testIdentityForAnotherServerStopsBeforeNetworkAccess() async {
        let client = CommandClient(session: StubProtocol.session)
        let outcome = await CommandFetchProbe.run(identity: .paired(identity(server: otherServer)), client: client)
        XCTAssertEqual(outcome, .identityUnavailable)
        XCTAssertTrue(StubProtocol.requests.isEmpty)
    }

    func testPendingProbeUsesOneAuthenticatedPeekAndLeavesTheQueueUntouched() async throws {
        StubProtocol.response = (200, Data(#"[{"id":"cmd-1","type":"lock"}]"#.utf8))
        let client = CommandClient(session: StubProtocol.session)
        let outcome = await CommandFetchProbe.run(identity: .paired(identity(server: staging)), client: client)
        XCTAssertEqual(outcome, .fetchedPending)
        XCTAssertEqual(StubProtocol.requests.count, 1)
        let request = try XCTUnwrap(StubProtocol.lastRequest)
        XCTAssertEqual(request.httpMethod, "GET")
        XCTAssertEqual(request.url?.host, staging.host)
        XCTAssertEqual(request.url?.path, "/v1/devices/dev-probe/commands")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer fixture-device-jwt")
        XCTAssertTrue(request.url?.query?.contains("peek=1") == true)
    }

    func testEmptyFetchAndRefusedFetchAreReportedSeparately() async {
        let client = CommandClient(session: StubProtocol.session)
        let paired = CommandFetchProbe.Identity.paired(identity(server: staging))
        StubProtocol.response = (200, Data("[]".utf8))
        let empty = await CommandFetchProbe.run(identity: paired, client: client)
        XCTAssertEqual(empty, .fetchedEmpty)
        StubProtocol.response = (401, Data(#"{"error":"invalid_token"}"#.utf8))
        let refused = await CommandFetchProbe.run(identity: paired, client: client)
        XCTAssertEqual(refused, .fetchFailed)
    }

    // Mutant: let the URL session follow a redirect to the ordinary command queue without peek=1.
    func testRedirectWithoutPeekIsRefusedBeforeASecondRequest() async {
        StubProtocol.redirectTo = staging.appendingPathComponent("v1/devices/dev-probe/commands")
        StubProtocol.response = (200, Data("[]".utf8))
        let client = CommandClient(session: StubProtocol.session)
        let outcome = await CommandFetchProbe.run(identity: .paired(identity(server: staging)), client: client)

        XCTAssertEqual(outcome, .fetchFailed)
        XCTAssertEqual(StubProtocol.requests.count, 1)
        XCTAssertTrue(StubProtocol.lastRequest?.url?.query?.contains("peek=1") == true)
    }

    private func identity(server: URL) -> AgentIdentity {
        AgentIdentity(
            apiBaseURL: server,
            deviceToken: "fixture-device-jwt",
            deviceId: "dev-probe",
            childId: "synthetic-child",
            familyId: "synthetic-family",
            hmacSecret: nil
        )
    }
}
