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
        ProtectionEnd.release(try XCTUnwrap(AgentIdentityStore.load()))
        for name in names {
            XCTAssertNil(store(name).shield.applicationCategories, name)
            XCTAssertNil(store(name).shield.webDomainCategories, name)
            XCTAssertNil(store(name).webContent.blockedByFilter, name)
        }
        XCTAssertTrue(DeviceActivityCenter().activities.isEmpty)
    }
}
