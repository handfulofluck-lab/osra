import XCTest
@testable import FamilyShieldAgent

/// The setup after the parent PIN: one permission at a time, Screen Time first, and an honest last page.
final class SetupStepsTests: XCTestCase {

    private let nothing = SetupState(screenTimeOn: false, locationAlways: false, ringingOn: false)
    private let everything = SetupState(screenTimeOn: true, locationAlways: true, ringingOn: true)

    func testScreenTimeIsAskedFirstThenLocationThenRinging() {
        var state = nothing
        XCTAssertEqual(state.next(skipped: []), .screenTime)
        state.screenTimeOn = true
        XCTAssertEqual(state.next(skipped: []), .location)
        state.locationAlways = true
        XCTAssertEqual(state.next(skipped: []), .ringing)
        state.ringingOn = true
        XCTAssertNil(state.next(skipped: []))
    }

    /// Mutant: drop `skipped` steps from `missing` as well, and the last page calls an open phone protected.
    func testASkippedStepIsNotAskedAgainButStaysListedAsOff() {
        XCTAssertEqual(nothing.next(skipped: [.screenTime]), .location)
        XCTAssertNil(nothing.next(skipped: [.screenTime, .location, .ringing]))
        XCTAssertEqual(nothing.missing, [.screenTime, .location, .ringing])
        XCTAssertTrue(everything.missing.isEmpty)
    }

    func testAPhoneThatCannotRingIsNeitherAskedNorListed() {
        let state = SetupState(screenTimeOn: true, locationAlways: true, ringingOn: nil)
        XCTAssertNil(state.next(skipped: []))
        XCTAssertEqual(state.steps, [.screenTime, .location])
        XCTAssertTrue(state.missing.isEmpty)
    }

    func testOnlyANewPairingIsSetUpAndItSurvivesARestart() throws {
        let suite = "SetupStepsTests"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        XCTAssertFalse(SetupProgress.isPending(deviceId: "old", defaults: defaults), "a phone paired before this build")
        XCTAssertFalse(SetupProgress.isPending(deviceId: nil, defaults: defaults))
        SetupProgress.begin(deviceId: "new", defaults: defaults)
        XCTAssertTrue(SetupProgress.isPending(deviceId: "new", defaults: defaults))
        XCTAssertFalse(SetupProgress.isPending(deviceId: "old", defaults: defaults))
        SetupProgress.finish(defaults: defaults)
        XCTAssertFalse(SetupProgress.isPending(deviceId: "new", defaults: defaults))
    }

    func testTheStagesAreNumberedAsInTheOtherApps() {
        XCTAssertEqual(SetupStage.total, 4)
        XCTAssertEqual(SetupStage.childPhone.rawValue, 3)
        XCTAssertEqual(SetupStage.finish.rawValue, 4)
        XCTAssertEqual(L10n.tr("setup_stage_line", language: "en", "3", "4", "Child's phone"), "Stage 3 of 4: Child's phone")
    }

    /// Mutant: put the setup steps before the parent PIN, or show them on a phone that is not being set up.
    func testTheRootAsksForThePinBeforeThePermissions() throws {
        let source = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Sources/FamilyShieldAgent/PairingView.swift")
        let text = try String(contentsOf: source, encoding: .utf8)
        let pin = try XCTUnwrap(text.range(of: "PinSetupView { pinConfigured = true }"))
        let steps = try XCTUnwrap(text.range(of: "} else if identity != nil, !showRepair, settingUp {"))
        XCTAssertLessThan(pin.lowerBound, steps.lowerBound)
    }

    /// Mutant: leave SOS off the PIN page or the permission pages, or show it while a parent does the first setup.
    func testAReopenedSetupOffersSosOnThePinPageAndOnEveryStep() throws {
        let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Sources/FamilyShieldAgent")
        let root = try String(contentsOf: folder.appendingPathComponent("PairingView.swift"), encoding: .utf8)
        let pin = try XCTUnwrap(root.range(of: "PinSetupView { pinConfigured = true }"))
        let steps = try XCTUnwrap(root.range(of: "} else if identity != nil, !showRepair, settingUp {"))
        let status = try XCTUnwrap(root.range(of: "} else if let identity, !showRepair {"))
        let given = ".environment(\\.setupSos, setupSos)"
        XCTAssertTrue(root[pin.upperBound..<steps.lowerBound].contains(given), "the PIN page")
        XCTAssertTrue(root[steps.upperBound..<status.lowerBound].contains(given), "the permission pages")
        XCTAssertTrue(root.contains("guard reopened else { return nil }"), "not in a first setup")
        XCTAssertTrue(root.contains("reopened = identity != nil"), "set when the app opens")
        XCTAssertTrue(root.contains("reopened = false\n                                showRepair = false"), "a new pairing starts over")
        let pages = try String(contentsOf: folder.appendingPathComponent("SetupViews.swift"), encoding: .utf8)
        XCTAssertTrue(pages.contains("Button(action: sos.open)"), "the page draws the button")
    }
}
