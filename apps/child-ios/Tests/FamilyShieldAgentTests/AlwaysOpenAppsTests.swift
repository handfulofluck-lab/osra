import XCTest
@testable import FamilyShieldAgent

/// #1627: the apps a parent keeps open, with plain strings as tokens. The shields themselves are rows on a real iPhone.
///
/// Mutants: a category accepted; a 21st app accepted; an unreadable choice opening something; the choice surviving the
/// family that made it; a change with the same count sent as "no change"; a choice of no apps
/// left out of the report instead of sent as 0; a shield that forgets the choice; "Pause internet" keeping an app online.
final class AlwaysOpenAppsTests: XCTestCase {

    private typealias Choice = AlwaysOpenChoice<String>
    private let suite = "AlwaysOpenAppsTests"
    private var defaults: UserDefaults!

    override func setUp() {
        super.setUp()
        defaults = UserDefaults(suiteName: suite)
        defaults.removePersistentDomain(forName: suite)
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suite)
        AlwaysOpenStore.clear()
        super.tearDown()
    }

    private func choice(_ apps: Set<String>) throws -> Choice {
        try Choice.make(apps: apps, categories: 0, sites: 0).get()
    }

    func testOnlySingleAppsAndAtMostTwenty() throws {
        let twenty = Set((1...20).map { "app\($0)" })
        XCTAssertEqual(try choice(twenty).apps, twenty)
        XCTAssertEqual(try choice([]).apps, [])
        XCTAssertThrowsError(try choice(twenty.union(["one more"]))) { XCTAssertEqual($0 as? Choice.Problem, .tooMany) }
        for (categories, sites) in [(1, 0), (0, 1)] {
            XCTAssertThrowsError(try Choice.make(apps: ["a"], categories: categories, sites: sites).get()) {
                XCTAssertEqual($0 as? Choice.Problem, .onlySingleApps)
            }
        }
    }

    func testAnUnreadableChoiceOpensNothing() throws {
        XCTAssertNil(AlwaysOpenStore.load(String.self, defaults: defaults), "never chosen")
        XCTAssertTrue(AlwaysOpenStore.save(try choice(["a", "b"]), defaults: defaults))
        XCTAssertEqual(AlwaysOpenStore.load(String.self, defaults: defaults)?.apps, ["a", "b"])
        defaults.set(Data("not a plist".utf8), forKey: AlwaysOpenStore.key)
        XCTAssertNil(AlwaysOpenStore.load(String.self, defaults: defaults))
        XCTAssertNil(AlwaysOpenStore.load(String.self, defaults: nil))
    }

    func testTheChoiceGoesWithTheFamilyThatMadeIt() throws {
        XCTAssertTrue(AlwaysOpenStore.save(try choice(["a"])))
        AgentIdentityStore.clear()
        XCTAssertNil(AlwaysOpenStore.load(String.self), "the phone left the family")

        XCTAssertTrue(AlwaysOpenStore.save(try choice(["a"])))
        let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Sources/FamilyShieldAgent")
        let source = try String(contentsOf: folder.appendingPathComponent("AgentIdentityStore.swift"), encoding: .utf8)
        let pairing = try XCTUnwrap(source.range(of: "func saveNewPairing"))
        let end = try XCTUnwrap(source.range(of: "return save(identity)", range: pairing.upperBound..<source.endIndex))
        XCTAssertTrue(source[pairing.upperBound..<end.lowerBound].contains("AlwaysOpenStore.clear()"), "a new pairing")
    }

    func testTheReportCarriesACountAndNeverAnApp() throws {
        func json(_ alwaysOpen: CapabilityReport.AlwaysOpen?) -> [String: Any]? {
            CapabilityReport(client: .init(version: "0.1.0", build: 7, flavour: .testflight), screenTime: .approved,
                             location: .background, backgroundRefreshOn: true, groups: [], alwaysOpen: alwaysOpen)
                .json["alwaysOpen"] as? [String: Any]
        }
        let first = try choice(["com.example.reader"]), second = try choice(["com.example.maps"])
        XCTAssertNotEqual(first.revision, second.revision, "a swap of one app for another is a change too")
        let sent = try XCTUnwrap(json(.init(apps: first.apps.count, revision: first.revision)))
        XCTAssertEqual(Set(sent.keys), ["apps", "revision"])
        XCTAssertEqual(sent["apps"] as? Int, 1)
        XCTAssertEqual(sent["revision"] as? String, first.revision.uuidString)
        XCTAssertNil(json(nil), "the server then keeps the last number")
    }

    func testAParentWhoGoesBackToNoAppsIsReportedAsZero() throws {
        func report() -> CapabilityReport.AlwaysOpen? { CapabilityReport.AlwaysOpen.saved(String.self, defaults: defaults) }
        XCTAssertNil(report(), "nobody chose yet")
        XCTAssertTrue(AlwaysOpenStore.save(try choice(["a", "b", "c"]), defaults: defaults))
        let three = try XCTUnwrap(report())
        XCTAssertEqual(three.apps, 3)

        XCTAssertTrue(AlwaysOpenStore.save(try choice([]), defaults: defaults))
        let none = try XCTUnwrap(report(), "without the field the server would keep the 3")
        XCTAssertNotEqual(none.revision, three.revision)
        let sent = CapabilityReport(client: .init(version: "0.1.0", build: 7, flavour: .testflight), screenTime: .approved,
                                    location: .background, backgroundRefreshOn: true, groups: [], alwaysOpen: none)
            .json["alwaysOpen"] as? [String: Any]
        XCTAssertEqual(sent?["apps"] as? Int, 0)
        XCTAssertEqual(sent?["revision"] as? String, none.revision.uuidString)
    }

    func testALockKeepsTheAppsOpenAndPauseInternetDoesNot() {
        XCTAssertTrue(ShieldSet.lock.keepsAlwaysOpenApps)
        XCTAssertFalse(ShieldSet.internet.keepsAlwaysOpenApps)
    }

    /// The shields are written only on an iPhone, so the source is read: each one that covers every app adds the choice.
    func testEveryShieldOverAllAppsAsksForTheChoice() throws {
        let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Sources/FamilyShieldAgent")
        for file in ["DeviceActivityMonitor.swift", "DailyScreenTime.swift", "DeviceShield.swift"] {
            let source = try String(contentsOf: folder.appendingPathComponent(file), encoding: .utf8)
            XCTAssertEqual(source.components(separatedBy: "applicationCategories = .all(except:").count - 1, 1, file)
            XCTAssertEqual(source.components(separatedBy: "AlwaysOpenApps.tokens()").count - 1, 1, file)
        }
    }

    /// Where `PinReturn` puts a Lock or a paused internet back, up to the write itself.
    private func sourceOfTheReturn() throws -> (caller: String, exceptions: String) {
        let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Sources/FamilyShieldAgent")
        let shield = try String(contentsOf: folder.appendingPathComponent("DeviceShield.swift"), encoding: .utf8)
        let start = try XCTUnwrap(shield.range(of: "static func write(_ set: ShieldSet"))
        let end = try XCTUnwrap(shield.range(of: "ManagedSettingsStoreAdapter(store: set.store, exceptions: exceptions)",
                                             range: start.upperBound..<shield.endIndex))
        return (try String(contentsOf: folder.appendingPathComponent("PinReturn.swift"), encoding: .utf8),
                String(shield[start.upperBound..<end.lowerBound]))
    }

    /// #2248. Mutant: add the choice only where a new Lock starts -> the Lock that comes back after the PIN forgets it.
    func testALockThatComesBackAfterThePinKeepsTheAppsOpen() throws {
        let source = try sourceOfTheReturn()
        XCTAssertTrue(source.caller.contains("LiveDeviceShield.write(set, blockAllWebContent: allWeb)"))
        XCTAssertTrue(source.exceptions.contains("exceptions.formUnion(AlwaysOpenApps.tokens())"))
    }

    /// #2248. Mutant: add the choice for every store -> after the PIN an app is online while the internet is paused.
    func testAPausedInternetThatComesBackAfterThePinOpensNoApp() throws {
        let lines = try sourceOfTheReturn().exceptions.split(separator: "\n").filter { $0.contains("AlwaysOpenApps") }
        XCTAssertEqual(lines.map { $0.trimmingCharacters(in: .whitespaces) },
                       ["if set.keepsAlwaysOpenApps { exceptions.formUnion(AlwaysOpenApps.tokens()) }"])
    }
}
