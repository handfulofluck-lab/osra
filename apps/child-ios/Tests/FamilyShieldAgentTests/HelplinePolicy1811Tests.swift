import XCTest
@testable import FamilyShieldAgent

/// #1811: Verifies iPhone Child never blocks synced helpline domains under the regular web filter,
/// while Pause and Pause Internet (`#617 7690918085`) block all websites including helplines via
/// `.all()` with no `.all(except:)` helpline exemption (and Phone calls stay open).
///
/// Mutants:
/// - Skip `HelplinePolicy.excludingHelplines` → `testExcludingHelplinesStripsExactAndSubdomainMatches` fails.
/// - Reintroduce `.all(except: helplineDomains)` on `DeviceShield` `blockedByFilter` or `webDomainCategories`
///   → `testDeviceShieldPauseAndPauseInternetDoNotExemptHelplineWebsites` fails.
final class HelplinePolicy1811Tests: XCTestCase {

    func testExcludingHelplinesStripsExactAndSubdomainMatches() {
        let helplines = ["988lifeline.org", "childline.org.uk", "dfwac.ae"]
        let blocked = [
            "988lifeline.org",
            "chat.988lifeline.org",
            "www.childline.org.uk.",
            "not988lifeline.org",
            "thetrevorproject.org",
            "example-bad.com",
        ]
        let filtered = HelplinePolicy.excludingHelplines(blocked, helplines: helplines)
        XCTAssertEqual(filtered, ["not988lifeline.org", "thetrevorproject.org", "example-bad.com"])
    }

    func testDeviceShieldPauseAndPauseInternetDoNotExemptHelplineWebsites() throws {
        // 1. Pin both command routes and independent store clearing (`pause` -> `.lock`, `pause_internet` -> `.internet`).
        XCTAssertEqual(CommandAction.forType("pause"), .shield(.lock))
        XCTAssertEqual(CommandAction.forType("resume"), .unshield(.lock))
        XCTAssertEqual(CommandAction.forType("lock"), .shield(.lock))
        XCTAssertEqual(CommandAction.forType("unlock"), .unshield(.lock))
        XCTAssertEqual(CommandAction.forType("pause_internet"), .shield(.internet))
        XCTAssertEqual(CommandAction.forType("resume_internet"), .unshield(.internet))
        XCTAssertNotEqual(ShieldSet.lock.rawValue, ShieldSet.internet.rawValue)

        let testFile = URL(fileURLWithPath: #filePath)
        let repoChildIos = testFile
            .deletingLastPathComponent() // FamilyShieldAgentTests
            .deletingLastPathComponent() // Tests
            .deletingLastPathComponent() // child-ios
        let shieldPath = repoChildIos
            .appendingPathComponent("Sources/FamilyShieldAgent/DeviceShield.swift")
        let source = try String(contentsOf: shieldPath, encoding: .utf8)

        // 2. Both `.lock` (Lock/Pause) and `.internet` (Pause Internet) unconditionally set
        //    webDomainCategories = .all() and webContent.blockedByFilter = .all() with zero helpline exemptions,
        //    and read back webContent.blockedByFilter on both shield and unshield.
        XCTAssertTrue(source.contains("store.shield.webDomainCategories = .all()"))
        XCTAssertTrue(source.contains("store.webContent.blockedByFilter = .all()"))
        XCTAssertFalse(source.contains("if set == .internet"))
        XCTAssertFalse(source.contains("store.webContent.blockedByFilter = helplineDomains"))
        XCTAssertFalse(source.contains("pauseInternetExceptions"))
        XCTAssertFalse(source.contains("webDomainCategories = .all(except:"))
        XCTAssertTrue(source.contains("&& store.webContent.blockedByFilter != nil"))
        XCTAssertTrue(source.contains("&& store.webContent.blockedByFilter == nil"))

        // 3. Calls remain open: Phone bundle ID stays in essentialApps exempted from applicationCategories.
        XCTAssertTrue(ShieldPolicy.essentialApps.contains("com.apple.mobilephone"))
        XCTAssertTrue(source.contains("store.shield.applicationCategories = .all(except: exceptions)"))
    }

    func testBlocklistHelplinePackDecodesOnlyHelplines() throws {
        let json = """
        {
          "version": 2,
          "updatedAt": "2026-12-13T00:00:00.000Z",
          "categories": [{"category": "lgbt", "domains": ["thetrevorproject.org"]}],
          "helplines": [
            {"id": "988lifeline", "name": "988", "topic": "crisis", "domains": ["988lifeline.org"]},
            {"id": "childline_uk", "name": "Childline", "topic": "abuse", "domains": ["childline.org.uk"]}
          ]
        }
        """
        let pack = try JSONDecoder().decode(BlocklistHelplinePack.self, from: Data(json.utf8))
        XCTAssertEqual(pack.allDomains, ["988lifeline.org", "childline.org.uk"])
    }
}
