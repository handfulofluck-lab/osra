import XCTest
import CoreLocation
@testable import FamilyShieldAgent

/// #2100: "Precise Location" switched off on the iPhone gives the parent one alert, the same as on Android
/// (`precise_location_off`), against the stubbed server and the fake [LocationSource].
@MainActor
final class PreciseLocationTests: XCTestCase {

    private var source: FakeLocationSource!

    override func setUp() async throws {
        try await super.setUp()
        AgentIdentityStore.secrets = InMemorySecretStore()
        AgentIdentityStore.clear()
        LocationBuffer.clear()
        PreciseLocation.clear()
        StubProtocol.reset()
        StubProtocol.response = (201, Data("{}".utf8))
        source = FakeLocationSource()
    }

    override func tearDown() async throws {
        AgentIdentityStore.clear()
        LocationBuffer.clear()
        PreciseLocation.clear()
        StubProtocol.reset()
        try await super.tearDown()
    }

    /// A new controller is what a restart of the app gives: only the stored state is left.
    private func makeController() -> LocationController {
        LocationController(source: source, client: LocationClient(session: StubProtocol.session))
    }

    private func pair(deviceId: String = "dev-1") {
        XCTAssertTrue(AgentIdentityStore.save(AgentIdentity(
            apiBaseURL: URL(string: "https://api.example.invalid")!, deviceToken: "device-jwt", deviceId: deviceId,
            childId: "child-1", familyId: "fam-1", hmacSecret: "hmac")))
    }

    private func alerts() -> [[String: Any]] {
        StubProtocol.requests.filter { $0.request.url?.path == "/v1/alerts/internal" }
            .compactMap { try? JSONSerialization.jsonObject(with: $0.body) as? [String: Any] }
    }

    private let start = Date(timeIntervalSince1970: 1_790_000_000)

    func testPreciseThenRoughTellsTheParentOnceAlsoAfterARestart() async throws {
        pair()
        await makeController().reportPreciseLocationOff(now: start)
        XCTAssertTrue(alerts().isEmpty, "precise is on")

        source.isPrecise = false
        await makeController().reportPreciseLocationOff(now: start.addingTimeInterval(60))
        await makeController().reportPreciseLocationOff(now: start.addingTimeInterval(120))
        XCTAssertEqual(alerts().count, 1)
        let alert = try XCTUnwrap(alerts().first)
        XCTAssertEqual(alert["category"] as? String, "tamper")
        XCTAssertEqual(alert["severity"] as? String, "critical")
        XCTAssertEqual((alert["metadata"] as? [String: String]), ["type": "precise_location_off"])
        XCTAssertEqual(alert["dedupeKey"] as? String, "dev-1|precise_location_off|1790000060000")
        XCTAssertEqual(alert["childId"] as? String, "child-1")
        XCTAssertEqual(alert["deviceId"] as? String, "dev-1")
    }

    func testEachNewSwitchOffIsItsOwnAlert() async {
        pair()
        let controller = makeController()
        for (second, precise) in [(0, true), (1, false), (2, true), (3, false)] {
            source.isPrecise = precise
            await controller.reportPreciseLocationOff(now: start.addingTimeInterval(Double(second)))
        }
        XCTAssertEqual(alerts().compactMap { $0["dedupeKey"] as? String },
                       ["dev-1|precise_location_off|1790000001000", "dev-1|precise_location_off|1790000003000"])
    }

    func testAFamilyThatChoseRoughFromTheStartIsNotTold() async {
        pair()
        source.isPrecise = false
        await makeController().reportPreciseLocationOff(now: start)
        await makeController().reportPreciseLocationOff(now: start.addingTimeInterval(60))
        XCTAssertTrue(alerts().isEmpty)
    }

    func testLocationOffIsNotThisAlertButComingBackRoughIs() async {
        pair()
        let controller = makeController()
        await controller.reportPreciseLocationOff(now: start)
        source.authorizationStatus = .denied
        source.isPrecise = false
        await controller.reportPreciseLocationOff(now: start.addingTimeInterval(60))
        XCTAssertTrue(alerts().isEmpty, "location off altogether has its own alert")
        source.authorizationStatus = .authorizedAlways
        await controller.reportPreciseLocationOff(now: start.addingTimeInterval(120))
        XCTAssertEqual(alerts().count, 1)
    }

    func testAnAlertTheServerDidNotStoreIsSentAgainWithTheSameKey() async {
        pair()
        await makeController().reportPreciseLocationOff(now: start)
        source.isPrecise = false
        StubProtocol.response = (503, Data())
        await makeController().reportPreciseLocationOff(now: start.addingTimeInterval(1))
        StubProtocol.response = (201, Data("{}".utf8))
        await makeController().reportPreciseLocationOff(now: start.addingTimeInterval(500))
        await makeController().reportPreciseLocationOff(now: start.addingTimeInterval(900))
        XCTAssertEqual(alerts().compactMap { $0["dedupeKey"] as? String },
                       Array(repeating: "dev-1|precise_location_off|1790000001000", count: 2))
    }

    func testANewPairingStartsWithoutTheOldState() async {
        pair()
        await makeController().reportPreciseLocationOff(now: start)
        pair(deviceId: "dev-2")
        source.isPrecise = false
        await makeController().reportPreciseLocationOff(now: start.addingTimeInterval(60))
        XCTAssertTrue(alerts().isEmpty, "this pairing never saw precise location")
    }

    func testTheRegularReportSaysWhetherPreciseIsOnAndNothingWhileLocationIsOff() async throws {
        pair()
        LocationController.capabilityReport = {
            CapabilityReport(client: .init(version: "0.1.0", build: 1, flavour: .testflight), screenTime: .approved,
                             location: $0, backgroundRefreshOn: true, groups: nil)
        }
        defer { LocationController.capabilityReport = nil }
        let controller = makeController()
        for precise in [true, false] {
            source.isPrecise = precise
            _ = await controller.reportGrant()
            XCTAssertEqual(try lastCapabilities()["preciseLocation"] as? Bool, precise)
        }
        source.authorizationStatus = .denied
        _ = await controller.reportGrant()
        XCTAssertNil(try lastCapabilities()["preciseLocation"], "location is off: the switch says nothing")
    }

    private func lastCapabilities() throws -> [String: Any] {
        let sent = try XCTUnwrap(StubProtocol.requests.last(where: { $0.request.url?.path.hasSuffix("/telemetry") == true }))
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: sent.body) as? [String: Any])
        return try XCTUnwrap(json["capabilities"] as? [String: Any])
    }

    /// The real ways in: the permission report (launch, app open, a change of the switch) and a new position.
    func testTheReportAndANewPositionBothLook() async {
        pair()
        let controller = makeController()
        _ = await controller.reportGrant()
        source.isPrecise = false
        _ = await controller.reportGrant()
        XCTAssertEqual(alerts().count, 1)

        source.isPrecise = true
        _ = await controller.reportGrant()
        source.isPrecise = false
        await controller.record([CLLocation(latitude: 25.2, longitude: 51.5)])
        XCTAssertEqual(alerts().count, 2)
    }
}
