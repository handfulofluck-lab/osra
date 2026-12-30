import XCTest
@testable import FamilyShieldAgent

/// OSRA Kids on iPhone, redrawn for children (Karim, 24 Dec 2026).
///
/// Mutants:
/// - M1: put anything above SOS -> `testSosStaysFirst` fails.
/// - M2: let Parent settings start open, or re-pair without asking for the PIN -> `testParentSettings...` fails.
/// - M3: drop a language's "Parent settings" line -> `testEveryLanguageHasTheRow` fails.
/// - M4: remove the picture from the package, or leave the button unfilled -> `testTheBlockScreen...` fails.
/// - M6: drop the permissions from `HomeStatus.of` -> `testTheTick...` fails.
/// - M7: call `list.remove` or `save(FamilyActivitySelection())` from the row's button -> `testDeleting...` fails.
/// - M8: put a parent page's title only in the bar -> `testLongTitles...` fails.
/// - M9: give the ring page's button a fixed height, or the bar no colour -> `testTheRing...` fails.
/// - M5: give the location line of the home page or of the setup step one fixed sentence -> `testTheLocationLine...` fails.
final class KidsHomeEasierTests: XCTestCase {

    private func source(_ file: String) throws -> String {
        let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Sources/FamilyShieldAgent")
        return try String(contentsOf: folder.appendingPathComponent(file), encoding: .utf8)
    }

    private func position(of needle: String, in text: String) throws -> String.Index {
        try XCTUnwrap(text.range(of: needle), "missing: \(needle)").lowerBound
    }

    func testSosStaysFirst() throws {
        let text = try source("PairingView.swift")
        let home = try position(of: "} else if let identity, !showRepair {", in: text)
        let page = String(text[home...])
        let form = try position(of: "Form {", in: page)
        let sos = try position(of: "SosHomeSection(sos: sos)", in: page)
        XCTAssertEqual(page[form..<sos].trimmingCharacters(in: .whitespacesAndNewlines), "Form {", "nothing sits above SOS")
        let order = try ["SosHomeSection(sos: sos)", "HelpHomeSection(help: help)", "PairedCard(", "ScreenTimeGrantRows(row: screenTime.row)",
                         "LocationGrantRows(grant: locationGrant, action: locationAction)", "ParentSettingsSection(identity:"].map { try position(of: $0, in: page) }
        XCTAssertEqual(order, order.sorted())
    }

    func testParentSettingsStartClosedAndPairingAgainStillAsksForThePin() throws {
        let text = try source("PairingView.swift")
        XCTAssertTrue(text.contains("@State private var showParentSettings = false"), "closed by default")
        XCTAssertTrue(text.contains("ParentSettingsSection(identity: identity, isOpen: $showParentSettings) { askingRepairPin = true }"),
                      "pairing again opens the PIN question, not the pairing form")
        let gate = try position(of: "PinGateView(title: L10n.tr(\"repair_title\"))", in: text)
        let repair = try position(of: "showRepair = true", in: text)
        XCTAssertLessThan(gate, repair)
        XCTAssertEqual(text.components(separatedBy: "showRepair = true").count, 2, "the only way in is behind the gate")
        XCTAssertTrue(text.contains("PinProtectedPage(title: L10n.tr(\"groups\")) { AppGroupsView() }"))
        XCTAssertTrue(text.contains("PinProtectedPage(title: L10n.tr(\"always_open\")) { AlwaysOpenView() }"))
        XCTAssertTrue(text.contains("PinGateView(title: title) { unlocked = true }"))
    }

    func testTheLocationLineFollowsItsButtonAtSetupAndOnTheHomePage() throws {
        let text = try source("PairingView.swift")
        XCTAssertTrue(text.contains("L10n.tr(\"location_allow\"), body: L10n.tr(locationAction.explanationKey),"), "setup step")
        XCTAssertTrue(text.contains("fix: grant == .background ? nil : L10n.tr(action.explanationKey))"), "home page")
    }

    func testTheTickNeedsEveryPermissionAndARecentContact() throws {
        let now = Date(timeIntervalSince1970: 1_790_000_000)
        let fresh = SyncStatus.State.fresh(now), stale = SyncStatus.State.stale(now)
        let all = SetupState(screenTimeOn: true, locationAlways: true, ringingOn: true)
        XCTAssertEqual(HomeStatus.of(fresh, missing: all.missing), .fine)
        XCTAssertEqual(HomeStatus.of(.never, missing: all.missing), .fine, "just paired")
        XCTAssertEqual(HomeStatus.of(stale, missing: all.missing), .outOfDate)
        for off in SetupStep.allCases {
            let state = SetupState(screenTimeOn: off != .screenTime, locationAlways: off != .location, ringingOn: off != .ringing)
            for sync in [fresh, stale, .never] {
                XCTAssertEqual(HomeStatus.of(sync, missing: state.missing), .somethingOff, "\(off)")
            }
        }
        let noAlarms = SetupState(screenTimeOn: true, locationAlways: true, ringingOn: nil)
        XCTAssertEqual(HomeStatus.of(fresh, missing: noAlarms.missing), .fine, "a phone that cannot ring is not blamed")
        XCTAssertEqual(HomeStatus.fine.title, L10n.tr("status_paired"))
        XCTAssertEqual(HomeStatus.somethingOff.title, L10n.tr("setup_done_missing"))
        XCTAssertEqual(HomeStatus.outOfDate.title, L10n.tr("status_out_of_date"))
        XCTAssertEqual(L10n.tr("status_out_of_date", language: "en"), "Not up to date")
        XCTAssertEqual(L10n.tr("status_out_of_date", language: "ar"), "لم يصل أي تحديث منذ مدة")
        let text = try source("PairingView.swift")
        XCTAssertTrue(text.contains("missing: setupState.missing,"), "the home page passes what is really off")
        XCTAssertTrue(text.contains("Text(status.title)"))
    }

    func testDeletingAGroupOrAllAlwaysOpenAppsAsksFirst() throws {
        let groups = try source("AppGroupsView.swift")
        XCTAssertEqual(groups.components(separatedBy: "list.remove(").count, 2, "one place deletes")
        XCTAssertLessThan(try position(of: ".alert(L10n.tr(\"groups_delete_ask\")", in: groups), try position(of: "list.remove(", in: groups))
        let open = try source("AlwaysOpenApps.swift")
        XCTAssertEqual(open.components(separatedBy: "save(FamilyActivitySelection())").count, 2, "one place removes all")
        XCTAssertLessThan(try position(of: ".alert(L10n.tr(\"always_open_remove_ask\")", in: open),
                          try position(of: "save(FamilyActivitySelection())", in: open))
        for text in [groups, open] { XCTAssertTrue(text.contains("Button(L10n.tr(\"sos_cancel\"), role: .cancel) {}")) }
        XCTAssertEqual(L10n.tr("groups_delete_ask", language: "ar"), "حذف هذه المجموعة؟")
        XCTAssertEqual(L10n.tr("groups_delete_note", language: "ar"), "لن تحظر هذه المجموعة تطبيقاتها بعد ذلك.")
        XCTAssertEqual(L10n.tr("always_open_remove_ask", language: "ar"), "إزالة كل التطبيقات المفتوحة دائمًا؟")
    }

    func testLongTitlesOfTheParentPagesWrapOnThePage() throws {
        for (file, title) in [("AppGroupsView.swift", "PageTitle(text: L10n.tr(\"groups\"))"),
                              ("AlwaysOpenApps.swift", "PageTitle(text: L10n.tr(\"always_open\"))"),
                              ("ParentPinViews.swift", "if let title { PageTitle(text: title) }")] {
            let text = try source(file)
            XCTAssertTrue(text.contains(title), file)
            XCTAssertTrue(text.contains(".navigationBarTitleDisplayMode(.inline)"), file)
        }
    }

    func testTheRingPagesButtonGrowsAndStandsOnASolidBar() throws {
        let text = try source("RingView.swift")
        XCTAssertFalse(text.contains(".frame(height: 52)"))
        XCTAssertTrue(text.contains("minHeight: 52"))
        XCTAssertTrue(text.contains(".background(pageColor.ignoresSafeArea(edges: .bottom))"))
    }

    func testEveryLanguageHasTheRow() {
        var seen = Set<String>()
        for language in SharedLanguage.supportedLanguages {
            let line = L10n.tr("status_parent_settings", language: language)
            XCTAssertNotEqual(line, "status_parent_settings", language)
            seen.insert(line)
        }
        XCTAssertEqual(seen.count, SharedLanguage.supportedLanguages.count, "no language falls back to English")
    }

    func testTheBlockScreenShowsTheMarkAndAFilledButton() throws {
        XCTAssertNotNil(Bundle.module.path(forResource: "OsraKidsMark@3x", ofType: "png"), "the mark ships in the package")
        let text = try source("ShieldConfiguration.swift")
        XCTAssertTrue(text.contains("icon: OsraMark.tile,"))
        XCTAssertFalse(text.contains("primaryButtonBackgroundColor: nil"), "its colours: ShieldPaletteTests")
        #if os(iOS)
        let tile = try XCTUnwrap(OsraMark.tile)
        XCTAssertEqual(tile.size, CGSize(width: 60, height: 60))
        #endif
    }
}
