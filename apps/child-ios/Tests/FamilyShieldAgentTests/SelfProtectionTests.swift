import XCTest
@testable import FamilyShieldAgent

/// #1627: the shield must never cover an OSRA app.
///
/// These are the tests the issue asks for: they fail if either app — or an extension of either — can
/// reach the shield or the hidden-app list. The matching rule is the whole defect, so it is tested
/// directly rather than through FamilyControls, which cannot run here.
final class SelfProtectionTests: XCTestCase {
    func testBothOSRAAppsAreOwn() {
        XCTAssertTrue(SelfProtection.isOwn("com.osratech.parent"))
        XCTAssertTrue(SelfProtection.isOwn("com.osratech.child"))
    }

    func testExtensionsAndTestHostsAreOwn() {
        // The extensions carry the child identifier as a prefix, and a test host carries the parent's.
        XCTAssertTrue(SelfProtection.isOwn("com.osratech.child.Monitor"))
        XCTAssertTrue(SelfProtection.isOwn("com.osratech.child.ShieldConfiguration"))
        XCTAssertTrue(SelfProtection.isOwn("com.osratech.child.ShieldAction"))
        XCTAssertTrue(SelfProtection.isOwn("com.osratech.parent.RunnerTests"))
    }

    func testMatchingIgnoresCaseAndSurroundingWhitespace() {
        XCTAssertTrue(SelfProtection.isOwn(" COM.OSRATECH.PARENT "))
    }

    func testALookAlikeIdentifierIsNotOwn() {
        // A dotted prefix, not a string prefix: another vendor namespaced under the same stem must
        // remain shieldable, or a rule the parent set would silently stop working.
        XCTAssertFalse(SelfProtection.isOwn("com.osratech.childish"))
        XCTAssertFalse(SelfProtection.isOwn("com.osratech.parental"))
        XCTAssertFalse(SelfProtection.isOwn("com.example.com.osratech.parent"))
        XCTAssertFalse(SelfProtection.isOwn(""))
    }

    func testExcludingOwnDropsOurAppsAndKeepsTheRest() {
        let blocked = [
            "com.example.game",
            "com.osratech.parent",
            "com.example.chat",
            "com.osratech.child.Monitor",
        ]
        XCTAssertEqual(SelfProtection.excludingOwn(blocked), ["com.example.game", "com.example.chat"])
    }

    func testExcludingOwnLeavesAnOrdinaryListUntouched() {
        let blocked = ["com.example.a", "com.example.b"]
        XCTAssertEqual(SelfProtection.excludingOwn(blocked), blocked)
    }

    func testExcludingOwnOnAnEmptyListIsEmpty() {
        XCTAssertTrue(SelfProtection.excludingOwn([]).isEmpty)
    }

    /// The mutant this guards against is a rule list that is already only our own apps: filtering it
    /// must produce nothing to shield and nothing to hide, not the original list.
    func testAListOfOnlyOurAppsShieldsNothing() {
        let blocked = ["com.osratech.parent", "com.osratech.child"]
        XCTAssertTrue(SelfProtection.excludingOwn(blocked).isEmpty)
    }
}
