import XCTest
@testable import FamilyShieldAgent

/// #1811: Verifies iPhone Child never blocks synced helpline domains and caps
/// `pause_internet` `WebContentSettings` exceptions at Apple's 50-domain limit.
///
/// Mutants:
/// - Skip `HelplinePolicy.excludingHelplines` → `testExcludingHelplinesStripsExactAndSubdomainMatches` fails.
/// - Drop the 50-domain cap → `testPauseInternetExceptionsCapsAtFifty` fails.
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

    func testPauseInternetExceptionsCapsAtFiftyAndDeduplicates() {
        let input = (1...65).map { "line\($0).org" } + ["LINE1.ORG."]
        let result = HelplinePolicy.pauseInternetExceptions(input)
        XCTAssertEqual(result.count, HelplinePolicy.maxManagedSettingsWebDomains)
        XCTAssertEqual(result.first, "line1.org")
        XCTAssertEqual(Set(result).count, 50)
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
