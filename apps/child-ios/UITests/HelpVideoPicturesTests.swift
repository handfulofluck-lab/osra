import XCTest

/// Pictures of the real pages for the help videos (osra#2658), with the iPhone's own status bar and questions. Never merged.
final class HelpVideoPicturesTests: XCTestCase {
    private let board = XCUIApplication(bundleIdentifier: "com.apple.springboard")

    override func setUpWithError() throws { continueAfterFailure = true }

    private func keep(_ name: String, _ app: XCUIApplication) throws {
        Thread.sleep(forTimeInterval: 1.5)
        let folder = try XCTUnwrap(ProcessInfo.processInfo.environment["OSRA_PIC_DIR"])
        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        try XCUIScreen.main.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: "\(folder)/\(name).png"))
        try (app.debugDescription + "\n=====\n" + board.alerts.debugDescription)
            .write(toFile: "\(folder)/\(name).txt", atomically: true, encoding: .utf8)
    }

    private func tapAlert(_ label: String) {
        let button = board.alerts.buttons[label]
        XCTAssertTrue(button.waitForExistence(timeout: 8), label)
        button.tap(); Thread.sleep(forTimeInterval: 2)
    }

    func testFinishedPhone() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-OSRAUITestSeed", "pin-setup"]
        app.launchEnvironment["OSRA_PIC_ON"] = "1"
        app.launch()
        let new = app.secureTextFields["pin.new"]
        XCTAssertTrue(new.waitForExistence(timeout: 30))
        new.tap(); new.typeText("2085")
        let again = app.secureTextFields["pin.repeat"]
        again.tap(); again.typeText("2085")
        app.buttons["pin.save"].tap()
        let action = app.buttons["setup.action"]
        XCTAssertTrue(action.waitForExistence(timeout: 10))
        action.tap()
        tapAlert("Allow While Using App")
        try keep("f-location", app)
        if board.alerts.count == 0 { action.tap() }
        tapAlert("Change to Always Allow")
        action.tap()
        tapAlert("Allow")
        try keep("f-finish", app)
        app.buttons["setup.finish"].tap()
        if app.buttons["status.syncNow"].waitForExistence(timeout: 5) { app.buttons["status.syncNow"].tap() }
        try keep("f-home", app)
        app.swipeUp()
        try keep("f-home-2", app)
        app.openParentSettings()
        Thread.sleep(forTimeInterval: 1)
        app.swipeUp()
        try keep("f-parent", app)
        app.buttons["status.alwaysOpen"].firstMatch.tap()
        try keep("f-gate", app)
        let field = app.secureTextFields.firstMatch
        if field.waitForExistence(timeout: 5) { field.tap(); field.typeText("2085") }
        try keep("f-gate-2", app)
        app.buttons["pin.continue"].tap()
        try keep("f-always", app)
        app.buttons["alwaysOpen.choose"].firstMatch.tap()
        Thread.sleep(forTimeInterval: 10)
        try keep("f-list", app)
    }
}
