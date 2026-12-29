import FamilyShieldAgent
import XCTest
@testable import OSRAMacAgentCore

/// The list of apps the parent chooses from. Each names its mutant.
final class AppInventoryTests: XCTestCase {
    private var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("osra-apps-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: folder) }

    private func makeApp(_ path: String, _ info: [String: Any]) throws {
        let contents = folder.appendingPathComponent(path).appendingPathComponent("Contents")
        try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
        try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
            .write(to: contents.appendingPathComponent("Info.plist"))
    }

    // Mutant: an app in a maker's folder missing, one listed twice, or a program without a window or OSRA offered.
    func testTheListHoldsWhatAParentWouldLookFor() throws {
        try makeApp("Zebra.app", ["CFBundleIdentifier": "com.example.zebra", "CFBundleName": "Zebra"])
        try makeApp("Maker/Game.app", ["CFBundleIdentifier": "com.example.my-game", "CFBundleDisplayName": "a game"])
        try makeApp("Copy.app", ["CFBundleIdentifier": "com.example.zebra", "CFBundleName": "Zebra"])
        try makeApp("Hidden.app", ["CFBundleIdentifier": "com.example.hidden", "LSBackgroundOnly": true])
        try makeApp("OSRA.app", ["CFBundleIdentifier": "com.osratech.agent.host"])
        try makeApp("Broken.app", ["CFBundleIdentifier": "not an identifier"])
        try makeApp("Nameless.app", ["CFBundleIdentifier": "com.example.nameless"])
        let apps = AppInventory.apps(in: [folder, folder.appendingPathComponent("missing")])
        XCTAssertEqual(apps.map(\.label), ["a game", "Nameless", "Zebra"])
        XCTAssertEqual(apps.map(\.identifier), ["com.example.my-game", "com.example.nameless", "com.example.zebra"])
    }

    // Mutant: looking in the wrong place, so a Mac reports no apps.
    func testThisMacsOwnAppsAreFound() {
        let apps = AppInventory.apps(in: AppInventory.folders(childHome: nil))
        XCTAssertTrue(apps.contains { $0.identifier == "com.apple.calculator" && $0.isSystem })
        XCTAssertLessThanOrEqual(apps.count, AppInventory.maximumApps)
    }

    // Mutant: an icon the server drops, because it is too long or not a PNG.
    func testAnIconFitsTheServersLimit() throws {
        let icons = AppInventory.apps(in: AppInventory.folders(childHome: nil)).compactMap { AppInventory.icon(of: $0.url) }
        let icon = try XCTUnwrap(icons.first)
        XCTAssertLessThanOrEqual(icons.map(\.count).max() ?? 0, AppInventory.maximumIcon)
        XCTAssertEqual(Data(base64Encoded: icon)?.prefix(4), Data([0x89, 0x50, 0x4E, 0x47]))
    }

    // Mutant: a field the server does not take.
    func testTheBodyIsTheServersContract() throws {
        try makeApp("Zebra.app", ["CFBundleIdentifier": "com.example.zebra", "CFBundleName": "Zebra"])
        let body = AppInventory.body(AppInventory.apps(in: [folder]), icon: { _ in nil })
        XCTAssertEqual(body as NSDictionary, ["version": 1, "apps": [
            ["packageId": "com.example.zebra", "label": "Zebra", "isSystem": false] as [String: Any],
        ]] as NSDictionary)
    }

    // Mutant: sending the list every time, never again, or not to a new family; or counting a refusal as sent.
    func testTheListIsSentWhenItChangedAndOnceADay() async throws {
        try makeApp("Zebra.app", ["CFBundleIdentifier": "com.example.zebra"])
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [AppsStub.self]
        var saved: (fingerprint: String, at: Date)?
        let folder = self.folder!
        let reporter = AppInventoryReporter(session: URLSession(configuration: configuration),
                                            apps: { AppInventory.apps(in: [folder]) },
                                            last: { saved }, save: { saved = ($0, $1) })
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        func send(_ device: String = "dev-1", at time: Date) async -> Int? {
            await reporter.send(AgentIdentity(apiBaseURL: MacAgentServer.builtIn, deviceToken: "t", deviceId: device,
                                              childId: "c", familyId: "f", hmacSecret: "s"), now: time)
        }
        AppsStub.status = 503
        let refused = await send(at: now)
        XCTAssertEqual(refused, 503)
        AppsStub.status = 202
        let first = await send(at: now)
        XCTAssertEqual(first, 202)
        let same = await send(at: now + 900)
        XCTAssertNil(same)
        try makeApp("New.app", ["CFBundleIdentifier": "com.example.new"])
        let changed = await send(at: now + 1800)
        XCTAssertEqual(changed, 202)
        let nextDay = await send(at: now + 1800 + AppInventoryReporter.longest)
        XCTAssertEqual(nextDay, 202)
        let newFamily = await send("dev-2", at: now + 1801 + AppInventoryReporter.longest)
        XCTAssertEqual(newFamily, 202)
        XCTAssertEqual(AppsStub.paths.last, "/v1/devices/dev-2/apps")
    }
}

private final class AppsStub: URLProtocol {
    static var status = 202
    static var paths: [String] = []

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        Self.paths.append(request.url?.path ?? "")
        let response = HTTPURLResponse(url: request.url!, statusCode: Self.status, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}
