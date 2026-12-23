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
        ProtectionEnd.release(try XCTUnwrap(AgentIdentityStore.load()))
        for name in names {
            XCTAssertNil(store(name).shield.applicationCategories, name)
            XCTAssertNil(store(name).shield.webDomainCategories, name)
            XCTAssertNil(store(name).webContent.blockedByFilter, name)
        }
    }

    /// The bedtime schedule goes too. Skips where iOS refuses a schedule without Screen Time permission; then only a real
    /// iPhone can show it.
    func testARunningScheduleGoes() throws {
        let center = DeviceActivityCenter()
        let name = DeviceActivityName("bedtime.bedtime")
        let schedule = DeviceActivitySchedule(intervalStart: DateComponents(hour: 0, minute: 0),
                                              intervalEnd: DateComponents(hour: 23, minute: 59), repeats: true)
        do { try center.startMonitoring(name, during: schedule) } catch { throw XCTSkip("schedule refused: \(error)") }
        defer { center.stopMonitoring([name]) }
        try XCTSkipUnless(center.activities.contains(name), "iOS did not keep the schedule")
        ProtectionEnd.release(try XCTUnwrap(AgentIdentityStore.load()))
        XCTAssertFalse(center.activities.contains(name))
    }
}
