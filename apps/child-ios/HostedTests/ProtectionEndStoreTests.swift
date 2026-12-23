import DeviceActivity
import ManagedSettings
import XCTest
@testable import FamilyShieldAgent

/// The real Screen Time stores inside the simulator app. iOS may drop writes of an app without Screen Time permission,
/// which a simulator can't grant; the test then skips instead of passing on stores that were empty anyway.
final class ProtectionEndStoreTests: XCTestCase {
    private let names = ["parentRules", "appGroups", "osraLock", "osraPauseInternet", "bedtime.bedtime", "routine.0"]

    private func store(_ name: String) -> ManagedSettingsStore { ManagedSettingsStore(named: ManagedSettingsStore.Name(name)) }

    override func setUp() {
        super.setUp()
        AgentIdentityStore.clear()
        XCTAssertTrue(AgentIdentityStore.save(AgentIdentity(
            apiBaseURL: URL(string: "https://api.example.invalid")!, deviceToken: "device-jwt", deviceId: "dev-1",
            childId: "child-1", familyId: "fam-1", hmacSecret: "hmac")))
    }

    override func tearDown() {
        names.forEach { store($0).clearAllSettings() }
        ProtectionEnd.resumed()
        AgentIdentityStore.clear()
        super.tearDown()
    }

    func testEveryShieldAndTheWebFilterGo() throws {
        for name in names {
            store(name).shield.applicationCategories = .all()
            store(name).shield.webDomainCategories = .all()
            store(name).webContent.blockedByFilter = .all()
        }
        try XCTSkipIf(names.contains { store($0).shield.applicationCategories == nil }, "no Screen Time permission: writes are dropped")
        // Each setting was really there, so that an empty one afterwards says something.
        for name in names {
            XCTAssertNotNil(store(name).shield.webDomainCategories, name)
            XCTAssertNotNil(store(name).webContent.blockedByFilter, name)
        }
        ProtectionEnd.release(try XCTUnwrap(AgentIdentityStore.load()), kind: .pause)
        for name in names {
            XCTAssertNil(store(name).shield.applicationCategories, name)
            XCTAssertNil(store(name).shield.webDomainCategories, name)
            XCTAssertNil(store(name).webContent.blockedByFilter, name)
        }
    }

    /// Every schedule goes, not only the bedtime. Skips only when iOS refuses a schedule for want of the Screen Time
    /// permission; then a real iPhone has to show it.
    func testEveryScheduleGoes() throws {
        let center = DeviceActivityCenter()
        let names = ["bedtime.bedtime", "routine.0"].map { DeviceActivityName($0) }
        let schedule = DeviceActivitySchedule(intervalStart: DateComponents(hour: 0, minute: 0),
                                              intervalEnd: DateComponents(hour: 23, minute: 59), repeats: true)
        defer { center.stopMonitoring(names) }
        do {
            for name in names { try center.startMonitoring(name, during: schedule) }
        } catch DeviceActivityCenter.MonitoringError.unauthorized {
            throw XCTSkip("no Screen Time permission: iOS refuses the schedule")
        }
        XCTAssertEqual(Set(center.activities), Set(names), "both schedules run before the release")
        ProtectionEnd.release(try XCTUnwrap(AgentIdentityStore.load()), kind: .pause)
        XCTAssertTrue(center.activities.isEmpty)
    }
}
