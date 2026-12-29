import XCTest
import UIKit
import FamilyShieldAgent

/// #739, catalogue row **KP01**, the rows the seed made possible: a pasted PIN, a PIN longer than the app accepts,
/// the attempt count surviving a relaunch, and a fast double tap on save.
///
/// Every assertion is against a line the app itself renders (`ParentPin.validationError`'s refusals and
/// `PinGateMessage`) rather than a sentence written here, so a wording change in the catalogue moves the test with
/// the app instead of reddening it.
final class PinRulesSeededTests: XCTestCase {

    private let seedArgument = "-OSRAUITestSeed"
    private let pinSetup = "pin-setup"
    /// A PIN the app accepts: four digits, not one repeated digit, and not on `ParentPin.weakPins` ("1234" is).
    private let goodPin = "2085"

    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    private func launchSeeded() -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = [seedArgument, pinSetup]
        app.launch()
        XCTAssertTrue(app.secureTextFields["pin.new"].waitForExistence(timeout: 30),
                      "the seeded launch did not reach the PIN setup screen")
        return app
    }

    /// Taps, waits for the field to actually take focus, then types.
    ///
    /// The bare `tap(); typeText()` failed once with *"Neither element nor any descendant has keyboard focus"* — a
    /// tap landing while a sheet was still settling. That is the harness being impatient, not the app misbehaving,
    /// so the wait belongs here rather than in a retry of the whole case.
    ///
    /// **Keystrokes go through the application, not the element** (Antigravity's B2 fix, `7043304116`). That fix
    /// turns animations off for a seeded launch; with the focus animation gone, the element-level `typeText` is
    /// dispatched before the field is first responder and the row dies on its first character. Typing through
    /// `app` sends the keys to whatever is focused — the field this line just tapped — and the value check below is
    /// what keeps that honest: if the characters went nowhere, this fails here, with a sentence that says which
    /// field and why, instead of further down on an assertion about the app.
    /// Waits for `element` to both exist and be hittable (have a valid on-screen hit point) before `timeout`.
    /// Prevents tapping transient UIKit callouts (such as `UIEditMenuInteraction`'s Paste item) while layout or
    /// keyboard scrolling is still moving them — which otherwise yields XCTest `Computed hit point {-1, -1}` (#1847).
    private func waitForHittable(_ element: XCUIElement, timeout: TimeInterval) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if element.exists && element.isHittable {
                return true
            }
            RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        }
        return element.exists && element.isHittable
    }

    /// Taps `field`, waits until it has the focus itself, then for the software keyboard to settle. The keyboard alone
    /// says nothing for a second field: it is still up from the first one, so a lost tap went unnoticed.
    private func focus(_ field: XCUIElement, in app: XCUIApplication) {
        func hasFocus(within seconds: TimeInterval) -> Bool {
            let deadline = Date().addingTimeInterval(seconds)
            while Date() < deadline {
                if (field.value(forKey: "hasKeyboardFocus") as? Bool) ?? false { return true }
                RunLoop.current.run(until: Date().addingTimeInterval(0.1))
            }
            return false
        }
        XCTAssertTrue(field.waitForExistence(timeout: 10), "the field never appeared")
        XCTAssertTrue(waitForHittable(field, timeout: 5), "the field never became hittable")
        field.tap()
        if !hasFocus(within: 3) {
            // Without the focus animation the first tap can land before the field is ready to take it. One more tap
            // is the smallest remedy, and it cannot hide a wrong value — only a tap that never registered.
            field.tap()
            _ = hasFocus(within: 3)
        }
        _ = app.keyboards.element.waitForExistence(timeout: 3)
    }

    private func type(_ text: String, into field: XCUIElement, in app: XCUIApplication) {
        focus(field, in: app)
        let before = (field.value as? String) ?? ""
        app.typeText(text)
        let typed = Date().addingTimeInterval(3)
        while ((field.value as? String) ?? "") == before && Date() < typed { usleep(100_000) }
        XCTAssertNotEqual((field.value as? String) ?? "", before,
                          "no character reached the field; the focus is on: \(focusedFields(in: app))")
    }

    /// Which PIN field has the focus, for the message of a red run. Never a value, only the identifier.
    private func focusedFields(in app: XCUIApplication) -> String {
        let names = app.secureTextFields.matching(NSPredicate(format: "hasKeyboardFocus == true"))
            .allElementsBoundByIndex.map(\.identifier)
        return names.isEmpty ? "no PIN field" : names.joined(separator: ", ")
    }

    private func save(_ app: XCUIApplication) {
        app.buttons["pin.save"].tap()
    }

    /// Save on the seeded screen, so the later rows start from a status screen with a PIN set.
    private func setUpPin(_ app: XCUIApplication) {
        type(goodPin, into: app.secureTextFields["pin.new"], in: app)
        type(goodPin, into: app.secureTextFields["pin.repeat"], in: app)
        save(app)
        XCTAssertTrue(app.staticTexts["status.paired"].waitForExistence(timeout: 20),
                      "the status screen did not follow a valid PIN")
    }

    /// The repair action sits at the bottom of the status screen; four swipes is what it took at the iPhone 13 size.
    /// Shared by the lock rows below, so a change to how the gate is reached reaches every row that needs it.
    private func openGate(in app: XCUIApplication) {
        app.openParentSettings()
        let repair = app.buttons["status.repair"]
        for _ in 0..<4 {
            if repair.exists { break }
            app.swipeUp()
        }
        XCTAssertTrue(repair.waitForExistence(timeout: 5), "the repair action is not on the status screen")
        repair.tap()
        XCTAssertTrue(app.secureTextFields["pin.gate"].waitForExistence(timeout: 10), "the gate did not appear")
    }

    private func submitWrongPin(into app: XCUIApplication) {
        type("9999", into: app.secureTextFields["pin.gate"], in: app)
        app.buttons["pin.continue"].tap()
    }

    /// XCUITest has no "any of these labels" wait, so poll. The row below uses it to ask whether the gate said *some*
    /// shorter delay, which is the only assertion that works without parsing a numeral out of a sentence the
    /// catalogue is free to change.
    private func waitForMessage(in app: XCUIApplication, oneOf candidates: [String], timeout: TimeInterval) -> String? {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            for candidate in candidates where app.staticTexts[candidate].exists {
                return candidate
            }
            RunLoop.current.run(until: Date().addingTimeInterval(0.2))
        }
        return nil
    }

    /// Catalogue E12, the long case: nine digits never reach the hash. The refusal is the app's own line, and the
    /// screen stays where it is so the parent can correct it.
    func testAPinLongerThanEightDigitsIsRefused() {
        let app = launchSeeded()
        type("123456789", into: app.secureTextFields["pin.new"], in: app)
        type("123456789", into: app.secureTextFields["pin.repeat"], in: app)
        save(app)

        XCTAssertTrue(app.staticTexts[L10n.tr("pin_too_long")].waitForExistence(timeout: 5),
                      "nine digits must be refused with the app's own too-long line")
        XCTAssertTrue(app.secureTextFields["pin.new"].exists, "the setup screen stays put after a refusal")
    }

    /// Catalogue E12, the pasted case: a value arriving in one block must be judged by the same rules as a typed
    /// one. The PIN field uses a number pad, so a *typed* letter is impossible and the first version of this row was
    /// testing nothing — the character never arrived. A real paste can carry anything, so that is what this does:
    /// twelve digits through the pasteboard must be refused as too long rather than silently truncated to eight.
    func testAPastedValueIsJudgedByTheSameRulesRatherThanTruncated() {
        let app = launchSeeded()
        let pastedPin = "123456789012"
        UIPasteboard.general.string = pastedPin

        let field = app.secureTextFields["pin.new"]
        // Focus first so the keyboard and Form scroll settle before opening the Paste callout (#1847).
        focus(field, in: app)
        let before = (field.value as? String) ?? ""

        let paste = app.menuItems["Paste"]
        field.press(forDuration: 1.2)
        if !waitForHittable(paste, timeout: 5) {
            // Tapping the focused empty field cursor or retrying long-press once re-opens a dismissed callout
            // without weakening any delivery or validation assertion.
            field.tap()
            if !waitForHittable(paste, timeout: 2) {
                field.press(forDuration: 1.2)
            }
        }
        guard waitForHittable(paste, timeout: 5) else {
            return XCTFail("the Paste menu item did not become hittable; this row cannot judge pasting until it does")
        }
        paste.tap()

        // Confirm all twelve masked characters reached pin.new before moving to pin.repeat and saving (#1847).
        // Mutant: a missed Paste tap leaves the placeholder unchanged; silent truncation to 8 leaves 8 bullets instead of 12.
        let expectedMasked = String(repeating: "\u{2022}", count: pastedPin.count)
        let deliveryDeadline = Date().addingTimeInterval(5)
        while ((field.value as? String) ?? "") != expectedMasked && Date() < deliveryDeadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        }
        let actualValue = (field.value as? String) ?? ""
        XCTAssertNotEqual(actualValue, before,
                          "pasting left pin.new unchanged: the Paste tap did not deliver any characters")
        XCTAssertEqual(actualValue, expectedMasked,
                       "all twelve pasted digits must reach pin.new as masked bullets before submitting (got count \(actualValue.count))")

        type(pastedPin, into: app.secureTextFields["pin.repeat"], in: app)
        save(app)

        XCTAssertTrue(app.staticTexts[L10n.tr("pin_too_long")].waitForExistence(timeout: 5),
                      "a pasted twelve-digit value must be refused as too long, not truncated to eight")
        XCTAssertTrue(app.secureTextFields["pin.new"].exists, "the setup screen stays put after a refusal")
    }

    /// Catalogue KP01, "attempt limit survives a relaunch": the count lives in the app-group defaults, so a killed
    /// app must not hand a child a fresh set of five. Two wrong attempts, a relaunch, then one more must leave
    /// **two** — which is only true if the count came back with the app.
    ///
    /// The relaunch deliberately carries **no seed**: the seed wipes the identity and PIN, which would reset the
    /// very thing this row measures.
    func testTheAttemptCountSurvivesARelaunch() {
        let app = launchSeeded()
        setUpPin(app)

        func openGate() {
            app.openParentSettings()
            let repair = app.buttons["status.repair"]
            for _ in 0..<4 {
                if repair.exists { break }
                app.swipeUp()
            }
            XCTAssertTrue(repair.waitForExistence(timeout: 5), "the repair action is not on the status screen")
            repair.tap()
            XCTAssertTrue(app.secureTextFields["pin.gate"].waitForExistence(timeout: 10),
                          "the gate did not appear")
        }

        func wrongPin() {
            type("9999", into: app.secureTextFields["pin.gate"], in: app)
            app.buttons["pin.continue"].tap()
        }

        openGate()
        wrongPin()
        XCTAssertTrue(app.staticTexts[L10n.tr("pin_wrong", 4)].waitForExistence(timeout: 5),
                      "the first wrong PIN must leave four tries")
        wrongPin()
        XCTAssertTrue(app.staticTexts[L10n.tr("pin_wrong", 3)].waitForExistence(timeout: 5),
                      "the second wrong PIN must leave three tries")

        app.terminate()
        let relaunched = XCUIApplication()
        relaunched.launch()
        XCTAssertTrue(relaunched.staticTexts["status.paired"].waitForExistence(timeout: 30),
                      "the unseeded relaunch did not come back to the paired status screen")

        relaunched.openParentSettings()
        let repair = relaunched.buttons["status.repair"]
        for _ in 0..<4 {
            if repair.exists { break }
            relaunched.swipeUp()
        }
        repair.tap()
        XCTAssertTrue(relaunched.secureTextFields["pin.gate"].waitForExistence(timeout: 10))
        type("9999", into: relaunched.secureTextFields["pin.gate"], in: relaunched)
        relaunched.buttons["pin.continue"].tap()

        XCTAssertTrue(relaunched.staticTexts[L10n.tr("pin_wrong", 2)].waitForExistence(timeout: 5),
                      "the third wrong attempt must leave two tries: the count did not survive the relaunch")
    }

    /// Catalogue KP01, "backgrounding the app mid-entry": a child who leaves the app with a half-typed PIN and comes
    /// back must find the gate still asking, and must not get the attempts they already spent back.
    ///
    /// **The first version of this row asserted nothing**, and Antigravity and Ahmed both caught it: it typed two
    /// digits, backgrounded, and then checked "four tries left" — but a typed digit spends nothing, because
    /// `ParentPinStore.check` runs only when Continue is tapped. Four was what a fresh counter also reports, so a
    /// non-persistent lockout passed it. This version **spends an attempt before backgrounding** and requires three
    /// left afterwards, which only holds if the count survived.
    func testBackgroundingMidEntryNeitherBypassesNorResetsTheGate() {
        let app = launchSeeded()
        setUpPin(app)

        func openGate() {
            app.openParentSettings()
            let repair = app.buttons["status.repair"]
            for _ in 0..<4 {
                if repair.exists { break }
                app.swipeUp()
            }
            XCTAssertTrue(repair.waitForExistence(timeout: 5), "the gated action is not on the status screen")
            repair.tap()
            XCTAssertTrue(app.secureTextFields["pin.gate"].waitForExistence(timeout: 10),
                          "the gate did not appear")
        }

        func wrongPin(_ pin: String) {
            type(pin, into: app.secureTextFields["pin.gate"], in: app)
            app.buttons["pin.continue"].tap()
        }

        openGate()
        wrongPin("0000")
        XCTAssertTrue(app.staticTexts[L10n.tr("pin_wrong", 4)].waitForExistence(timeout: 5),
                      "the first wrong attempt must leave four tries")

        // Mid-entry means a *half-typed* field, not an empty one: two digits go in and Continue is never tapped,
        // so the app is left exactly as a child would leave it when they press home. Ahmed asked for this and he
        // was right — the previous version spent an attempt and then left no partial entry behind.
        type("99", into: app.secureTextFields["pin.gate"], in: app)

        XCUIDevice.shared.press(.home)
        app.activate()

        // "No crash, no pass" is the requirement, not "the sheet survives": iOS may dismiss a presented sheet when
        // the app goes to the background, and the status screen behind it is not gated — the action is.
        if !app.secureTextFields["pin.gate"].exists {
            XCTAssertTrue(app.staticTexts["status.paired"].waitForExistence(timeout: 15),
                          "the app did not come back from the background")
            openGate()
        }

        wrongPin("0000")
        XCTAssertTrue(app.staticTexts[L10n.tr("pin_wrong", 3)].waitForExistence(timeout: 5),
                      "the attempt spent before backgrounding must still be spent: three tries, not four")
    }

    /// Catalogue E13, fast taps: two taps on save with no wait between them must not crash and must not leave the
    /// parent on a half-saved screen.
    ///
    /// **What this row does not prove:** that the PIN was written once. A UI test cannot see the number of Keychain
    /// writes, so a duplicate write with the same value would pass here. The catalogue asks for "no crash, no pass",
    /// and that is what it asserts.
    func testAFastDoubleTapOnSaveDoesNotCrashOrStall() {
        let app = launchSeeded()
        type(goodPin, into: app.secureTextFields["pin.new"], in: app)
        type(goodPin, into: app.secureTextFields["pin.repeat"], in: app)

        // An **absolute** point, resolved before the first tap, not a coordinate bound to the element: a
        // `coordinate(withNormalizedOffset:)` derived from the button re-resolves the element on every tap, so the
        // second tap failed with "No matches found" once the screen had moved on — which is the app behaving
        // correctly and the row measuring the wrong thing. Two taps at the same screen point is what a person's
        // fast double tap is.
        let frame = app.buttons["pin.save"].frame
        let point = app.coordinate(withNormalizedOffset: CGVector(dx: 0, dy: 0))
            .withOffset(CGVector(dx: frame.midX, dy: frame.midY))
        point.tap()
        point.tap()

        XCTAssertTrue(app.staticTexts["status.paired"].waitForExistence(timeout: 20),
                      "a double tap on save must still land on the status screen")
        XCTAssertFalse(app.staticTexts["pin.setError"].exists, "a double tap must not produce a refusal")
    }

    /// Catalogue KP01, "the gate locks after five wrong PINs": the fifth failure must produce the app's own locked
    /// line, at the first delay. Before this row, nothing in the suite ever reached the lock, so
    /// `PinLockout.freeAttempts`, its doubling and `PinGateMessage`'s `.locked` arm were exercised by unit tests only
    /// and never on a screen.
    ///
    /// The mutants this catches are the bound and the branch: `freeAttempts` moved from 5 to 6, or the `locked`
    /// return in `ParentPinStore.check` deleted, leaves the fifth attempt saying `pin_wrong 1` and this row red.
    /// Catalogue KP01, "the gate locks after five wrong PINs" and "the locked line counts down": one row, because
    /// both are about the same five failures.
    ///
    /// **Why one row rather than two** (Antigravity's B2, `7043304116`): the seeded app never idles, so XCUITest
    /// waited its 60-second animation timeout on every interaction and a single wrong-PIN submission cost about six
    /// minutes. Two rows meant ten submissions and the job's 30-minute ceiling; one row means five, and both
    /// assertions keep their own mutant. The animation wait itself is fixed at the source in `UITestSeed.apply`.
    ///
    /// **The mutants this row still kills:**
    /// - `PinLockout.freeAttempts` from 5 to 6, or the `locked` return in `ParentPinStore.check` deleted: the fifth
    ///   attempt then says `pin_wrong 1` and the lock assertion goes red.
    /// - `check` returning `firstDelay` instead of `remaining`, or the view keeping its first `message`: both renders
    ///   say the same number and the countdown assertion goes red.
    ///
    /// The countdown half never parses a numeral out of the sentence — the Arabic `one` and `two` arms have none — it
    /// asks whether the line is a *member* of the shorter delays. The second tap has to land inside the 30-second
    /// window (after it, a further failure would return 60), so the row waits 1.5 s to guarantee a tick.
    func testTheGateLocksOnTheFifthWrongPinAndCountsDownInsideTheLock() {
        let app = launchSeeded()
        setUpPin(app)
        openGate(in: app)

        for left in stride(from: PinLockout.freeAttempts - 1, through: 1, by: -1) {
            submitWrongPin(into: app)
            XCTAssertTrue(app.staticTexts[L10n.tr("pin_wrong", left)].waitForExistence(timeout: 5),
                          "wrong PIN \(PinLockout.freeAttempts - left) of \(PinLockout.freeAttempts) must leave \(left) tries")
        }

        submitWrongPin(into: app)
        XCTAssertTrue(app.staticTexts[L10n.tr("pin_locked", Int(PinLockout.firstDelay))].waitForExistence(timeout: 5),
                      "the fifth wrong PIN must lock the gate with the app's first delay, not offer a sixth try")
        XCTAssertTrue(app.secureTextFields["pin.gate"].exists,
                      "a locked gate keeps its field: nothing is wiped and the parent can still reach it")
        let locked = app.staticTexts[A11yID.pinGateMessage].label

        Thread.sleep(forTimeInterval: 1.5)
        app.buttons["pin.continue"].tap()

        let shorter = (1..<Int(PinLockout.firstDelay)).map { L10n.tr("pin_locked", $0) }
        let now = waitForMessage(in: app, oneOf: shorter, timeout: 10)
        XCTAssertNotNil(now,
                        "a second tap inside the lock must report the remaining time as one of the shorter delays; "
                        + "the gate still says \"\(locked)\"")
        XCTAssertNotEqual(now, Optional(locked), "the countdown did not move between the two taps")
    }

    /// #749 (catalogue KN02): opening Re-pair from Status shows Cancel; tapping it returns to Status
    /// with the old pairing intact and never unpairs the phone.
    func testRepairFormCancelReturnsToStatusWithPairingIntact() {
        let app = launchSeeded()
        setUpPin(app)
        openGate(in: app)

        type(goodPin, into: app.secureTextFields["pin.gate"], in: app)
        app.buttons["pin.continue"].tap()

        let pair = app.buttons["pair.button"]
        XCTAssertTrue(pair.waitForExistence(timeout: 10), "the re-pair form did not open after the parent PIN")
        let cancel = app.buttons["pair.cancel"]
        XCTAssertTrue(cancel.waitForExistence(timeout: 5), "the re-pair form has no Cancel button (#749)")
        XCTAssertTrue(waitForHittable(cancel, timeout: 5), "the re-pair Cancel button never became hittable")
        cancel.tap()

        XCTAssertTrue(app.staticTexts["status.paired"].waitForExistence(timeout: 10),
                      "Cancel on the re-pair form did not return to the status screen")
        XCTAssertFalse(pair.exists, "the re-pair form remained visible after Cancel")
    }
}
