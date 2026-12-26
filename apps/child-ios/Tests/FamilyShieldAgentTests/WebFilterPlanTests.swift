import XCTest
@testable import FamilyShieldAgent
#if os(iOS)
import ManagedSettings
#endif

/// #2288: Apple's adult filter for the adult category, open helplines, and Apple's limit of 50 sites.
///
/// Mutants: turn the adult filter on for any category → `testOnlyTheAdultCategoryTurnsTheAdultFilterOn`; put the
/// allowed sites before the helplines → `testHelplinesComeFirstAndAlwaysFit`; drop the cut →
/// `testTheFirstFiftySitesStay`; count a helpline or a repeated site → `testHelplinesAndRepeatsTakeNoPlace`; report the
/// filter without Screen Time → `testTheReportNamesTheFilterOnlyWithScreenTime`.
final class WebFilterPlanTests: XCTestCase {

    private let helplines = ["988lifeline.org", "childline.org.uk"]

    private func plan(_ categories: [String], blocked: [String] = [], allowed: [String] = [],
                      helplines: [String]? = nil) -> WebFilterPlan {
        WebFilterPlan(blockedCategories: categories, blockedDomains: blocked, allowedDomains: allowed,
                      helplines: helplines ?? self.helplines)
    }

    func testOnlyTheAdultCategoryTurnsTheAdultFilterOn() {
        XCTAssertTrue(plan(["gambling", "pornography"]).blocksAdultSites)
        XCTAssertFalse(plan(["gambling", "social_media_nsfw"]).blocksAdultSites)
        XCTAssertFalse(plan([]).blocksAdultSites)
    }

    func testHelplinesComeFirstAndAlwaysFit() {
        let allowed = (1...60).map { "ok\($0).example" }
        let exceptions = plan(["pornography"], allowed: allowed).exceptions
        XCTAssertEqual(exceptions, helplines + allowed.prefix(48))
        XCTAssertEqual(WebFilterPlan.maxAllowedSites(helplines: helplines), 48)
        XCTAssertEqual(WebFilterPlan.maxAllowedSites(helplines: allowed), 0)
        XCTAssertEqual(plan([], allowed: allowed).exceptions, [], "iOS takes exceptions only with the adult filter")
    }

    func testTheFirstFiftySitesStay() {
        let sites = (1...51).map { "bad\($0).example" }
        for categories in [["pornography"], []] {
            XCTAssertEqual(plan(categories, blocked: sites).blocked, Array(sites.prefix(50)))
            XCTAssertEqual(plan(categories, blocked: Array(sites.prefix(50))).blocked.count, 50)
        }
    }

    func testHelplinesAndRepeatsTakeNoPlace() {
        let sites = ["988lifeline.org", "chat.childline.org.uk", "Bad.example.", "bad.example", "*.worse.example", " "]
        XCTAssertEqual(plan(["pornography"], blocked: sites).blocked, ["bad.example", "worse.example"])
    }

    func testTheReportNamesTheFilterOnlyWithScreenTime() throws {
        func json(_ status: ScreenTimeStatus) -> [String: Any] {
            CapabilityReport(client: .init(version: "0.1.0", build: 7, flavour: .testflight), screenTime: status,
                             location: .background, backgroundRefreshOn: true, groups: [], maxAllowedSites: 27).json
        }
        let filter = try XCTUnwrap(json(.approved)["webFilter"] as? [String: Any])
        XCTAssertEqual(Set(filter.keys), ["adultFilter", "maxBlockedSites", "maxAllowedSites"])
        XCTAssertEqual(filter["adultFilter"] as? Bool, true)
        XCTAssertEqual(filter["maxBlockedSites"] as? Int, 50)
        XCTAssertEqual(filter["maxAllowedSites"] as? Int, 27)
        XCTAssertNil(json(.denied)["webFilter"])
        XCTAssertNil(json(.notDetermined)["webFilter"])
    }

    #if os(iOS)
    /// On the simulator only: ManagedSettings doesn't exist on the Mac. Mutants: swap the two sets; keep `.specific`.
    func testThePlanBecomesApplesPolicy() {
        func domains(_ names: [String]) -> Set<WebDomain> { Set(names.map { WebDomain(domain: $0) }) }
        guard case let .auto(blocked, exceptions) = ScreenTimeController.filterPolicy(
            plan(["pornography"], blocked: ["bad.example"], allowed: ["ok.example"]))
        else { return XCTFail("the adult category needs Apple's adult filter") }
        XCTAssertEqual(blocked, domains(["bad.example"]))
        XCTAssertEqual(exceptions, domains(helplines + ["ok.example"]))

        guard case let .specific(only) = ScreenTimeController.filterPolicy(plan([], blocked: ["bad.example"]))
        else { return XCTFail("only the parent's sites without the adult category") }
        XCTAssertEqual(only, domains(["bad.example"]))

        guard case .none = ScreenTimeController.filterPolicy(plan([])) else { return XCTFail("nothing to block") }
    }
    #endif
}
