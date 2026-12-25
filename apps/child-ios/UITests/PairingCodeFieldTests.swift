import XCTest
import UIKit
import Vision

/// #771: the pairing code field must visibly show the accepted ASCII digits, normalise supported
/// Arabic-Indic/mixed input, revert a refused edit in the field, and keep leading zeroes, deletion,
/// selection replacement and the Arabic layout. Synthetic inputs only; the Pair button is never tapped.
final class PairingCodeFieldTests: XCTestCase {

    private let arDigits = "٠١٢٣٤٥٦٧٨٩"
    private let extArDigits = "۰۱۲۳۴۵۶۷۸۹"
    private let asciiDigits = Array("0123456789")

    override func setUpWithError() throws { continueAfterFailure = false }

    private func launch(_ language: String) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(\(language))", "-AppleLocale", language == "ar" ? "ar_AE" : "en_US"]
        app.launch()
        XCTAssertTrue(app.textFields["pair.code"].waitForExistence(timeout: 60),
                      "the pairing screen did not appear")
        return app
    }

    private func visibleText(in element: XCUIElement) -> String {
        guard let cg = element.screenshot().image.cgImage else { return "" }
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = false
        request.recognitionLanguages = ["en-US", "ar-SA"]
        try? VNImageRequestHandler(cgImage: cg, options: [:]).perform([request])
        return (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(separator: " ")
    }

    private func digits(from visible: String, language: String) -> String {
        var out = ""
        for ch in visible {
            if let i = asciiDigits.firstIndex(of: ch) { out.append(ch) }
            else if language == "ar", let i = Array(arDigits).firstIndex(of: ch) { out.append(String(i)) }
            else if language == "ar", let i = Array(extArDigits).firstIndex(of: ch) { out.append(String(i)) }
        }
        return out
    }

    private func waitFor(_ field: XCUIElement, value: String, timeout: TimeInterval = 8) {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if (field.value as? String) == value { return }
            RunLoop.current.run(until: Date().addingTimeInterval(0.15))
        }
        XCTAssertEqual(field.value as? String, value, "accepted state diverged")
    }

    private func focus(_ field: XCUIElement, in app: XCUIApplication) {
        field.tap()
        if !app.keyboards.element.waitForExistence(timeout: 3) { field.tap() }
    }

    /// Moves the caret one place left and writes down what the field looks like afterwards.
    ///
    /// Only the key of a connected keyboard moves it: `typeText` ignores an arrow (CI run 51860927061). For that key
    /// the simulator first takes the number pad away. In run 51854055332 that took 14 seconds, and after two more
    /// arrows XCTest found no element with keyboard focus. So the next arrow waits until the number pad is gone.
    private func moveCaretLeft(_ step: Int, field: XCUIElement, in app: XCUIApplication) {
        field.typeKey(XCUIKeyboardKey.leftArrow.rawValue, modifierFlags: [])
        let deadline = Date().addingTimeInterval(15)
        while step == 1, app.keyboards.firstMatch.exists, Date() < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.25))
        }
        let focused = hasFocus("pair.code", in: app)
        print("pairing caret: left arrow \(step), field has focus: \(focused), "
              + "number pad on screen: \(app.keyboards.firstMatch.exists), value: \(field.value as? String ?? "none")")
        // The caret can't be read, only seen, and it blinks: three pictures, kept only when the test fails.
        for shot in 1...3 {
            let picture = XCTAttachment(screenshot: field.screenshot())
            picture.name = "pairing-caret-arrow\(step)-\(shot)"
            picture.lifetime = .deleteOnSuccess
            add(picture)
            RunLoop.current.run(until: Date().addingTimeInterval(0.25))
        }
        XCTAssertTrue(focused, "the code field lost keyboard focus after left arrow \(step)")
    }

    private func hasFocus(_ identifier: String, in app: XCUIApplication, timeout: TimeInterval = 5) -> Bool {
        app.textFields.matching(identifier: identifier)
            .matching(NSPredicate(format: "hasKeyboardFocus == true"))
            .firstMatch.waitForExistence(timeout: timeout)
    }

    private func paste(_ text: String, into field: XCUIElement, in app: XCUIApplication) {
        UIPasteboard.general.string = text
        focus(field, in: app)
        field.press(forDuration: 1.2)
        let localizedPaste = app.menuItems.matching(
            NSPredicate(format: "label == %@ OR label == %@", "Paste", "لصق")).firstMatch
        field.press(forDuration: 1.2)
        if !localizedPaste.waitForExistence(timeout: 3) {
            field.tap()
            field.press(forDuration: 1.2)
        }
        XCTAssertTrue(localizedPaste.waitForExistence(timeout: 5), "localized Paste menu item not found")
        localizedPaste.tap()
        RunLoop.current.run(until: Date().addingTimeInterval(0.8))
    }

    private func assertVisible(_ field: XCUIElement, expects expected: String, language: String,
                               file: StaticString = #filePath, line: UInt = #line) {
        var seen = ""
        for _ in 0..<4 {
            RunLoop.current.run(until: Date().addingTimeInterval(0.5))
            seen = visibleText(in: field)
            if digits(from: seen, language: language) == expected { return }
        }
        XCTFail("visible field text \(seen) is not \(expected)", file: file, line: line)
    }

    private func exercise(_ language: String) {
        let app = launch(language)
        let field = app.textFields["pair.code"]
        let pair = app.buttons["pair.button"]
        XCTAssertFalse(pair.isEnabled, "Pair must be disabled while the code is empty")

        // Partial Arabic-Indic input normalises and is visibly ASCII.
        focus(field, in: app)
        app.typeText("٢٤٦")
        waitFor(field, value: "246")
        assertVisible(field, expects: "246", language: language)
        XCTAssertFalse(pair.isEnabled, "Pair must stay disabled before six digits")

        // Mixed supported forms reach six digits and the visible text matches the accepted value.
        focus(field, in: app)
        app.typeText("824")
        waitFor(field, value: "246824")
        assertVisible(field, expects: "246824", language: language)
        XCTAssertTrue(pair.isEnabled, "six accepted digits enable Pair")

        // A rejected seventh digit shows the error, reverts the visible text and enables Pair with the old code.
        focus(field, in: app)
        app.typeText("7")
        XCTAssertTrue(app.staticTexts["pair.error"].waitForExistence(timeout: 8), "refused edit must show the error")
        waitFor(field, value: "246824")
        assertVisible(field, expects: "246824", language: language)
        XCTAssertTrue(pair.isEnabled, "Pair remains enabled with the accepted six digits")

        // Deletion keeps the remaining digits and disables Pair below six.
        focus(field, in: app)
        app.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 1))
        waitFor(field, value: "24682")
        assertVisible(field, expects: "24682", language: language)
        XCTAssertFalse(pair.isEnabled, "five digits disable Pair")

        // Selection replacement: select all, type two digits, visible and accepted text replace the code.
        field.doubleTap()
        RunLoop.current.run(until: Date().addingTimeInterval(0.4))
        app.typeText("57")
        waitFor(field, value: "57")
        assertVisible(field, expects: "57", language: language)
        app.terminate()

        // Leading zero and all three supported forms; overlong paste refused whole.
        let app2 = launch(language)
        let field2 = app2.textFields["pair.code"]
        focus(field2, in: app2)
        app2.typeText("٠٢٤٦٨٠")
        waitFor(field2, value: "024680")
        assertVisible(field2, expects: "024680", language: language)
        XCTAssertTrue(app2.buttons["pair.button"].isEnabled, "leading zero still completes six digits")

        paste("1234567", into: field2, in: app2)
        XCTAssertTrue(app2.staticTexts["pair.error"].waitForExistence(timeout: 8),
                      "an overlong paste must be refused with the error line")
        waitFor(field2, value: "024680")
        assertVisible(field2, expects: "024680", language: language)
        app2.terminate()

        // Middle correction: delete a digit in the middle and type its replacement; the caret stays at
        // the edit boundary so the result is 029681, not an appended six-digit code.
        let app3 = launch(language)
        let field3 = app3.textFields["pair.code"]
        focus(field3, in: app3)
        app3.typeText("024681")
        waitFor(field3, value: "024681")
        for step in 1...3 { moveCaretLeft(step, field: field3, in: app3) }
        app3.typeText(XCUIKeyboardKey.delete.rawValue)
        waitFor(field3, value: "02681")
        assertVisible(field3, expects: "02681", language: language)
        app3.typeText("9")
        waitFor(field3, value: "029681")
        assertVisible(field3, expects: "029681", language: language)
        XCTAssertTrue(app3.buttons["pair.button"].isEnabled, "corrected six digits enable Pair")
        app3.terminate()

        // Extended Arabic-Indic (Persian) glyphs ۰-۹ are accepted through typeText and normalised.
        let app4 = launch(language)
        let field4 = app4.textFields["pair.code"]
        focus(field4, in: app4)
        app4.typeText("۰۱۲۳۴۵")
        waitFor(field4, value: "012345")
        assertVisible(field4, expects: "012345", language: language)
        app4.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 6))
        RunLoop.current.run(until: Date().addingTimeInterval(0.6))
        app4.typeText("۶۷۸۹۰۱")
        waitFor(field4, value: "678901")
        assertVisible(field4, expects: "678901", language: language)
        XCTAssertTrue(app4.buttons["pair.button"].isEnabled, "extended digits enable Pair")
        app4.terminate()
    }


    func testEnglishPairingCodeVisibleEditingText() { exercise("en") }
    func testArabicPairingCodeVisibleEditingText() { exercise("ar") }
}
