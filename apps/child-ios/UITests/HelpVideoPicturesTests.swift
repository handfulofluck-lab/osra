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

    func testPairingPages() throws {
        for (name, pic) in [("connect", "|||0"), ("filled", "482916|Maya's iPhone||0"), ("waiting", "482916|Maya's iPhone||1"),
                            ("in-use", "482916|Maya's iPhone|pair_error_claimed|0"), ("declined", "482916|Maya's iPhone|pair_error_denied|0"),
                            ("expired", "482916|Maya's iPhone|pair_error_expired|0"), ("consent", "482916|Maya's iPhone|pair_error_consent|0")] {
            let app = XCUIApplication()
            app.launchEnvironment["OSRA_PIC"] = pic
            app.launch()
            _ = app.buttons["pair.button"].waitForExistence(timeout: 20)
            try keep(name, app)
            app.terminate()
        }
    }

    func testSetupPages() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-OSRAUITestSeed", "pin-setup"]
        app.launch()
        let new = app.secureTextFields["pin.new"]
        XCTAssertTrue(new.waitForExistence(timeout: 30))
        try keep("pin", app)
        new.tap(); new.typeText("2085")
        let again = app.secureTextFields["pin.repeat"]
        again.tap(); again.typeText("2085")
        app.buttons["pin.save"].tap()

        let action = app.buttons.matching(NSPredicate(format: "identifier CONTAINS[c] 'setup' AND identifier CONTAINS[c] 'action'")).firstMatch
        let skip = app.buttons.matching(NSPredicate(format: "identifier CONTAINS[c] 'setup' AND identifier CONTAINS[c] 'skip'")).firstMatch
        XCTAssertTrue(action.waitForExistence(timeout: 10))
        try keep("screentime", app)
        action.tap(); Thread.sleep(forTimeInterval: 3)
        try keep("screentime-asked", app)
        if board.alerts.count > 0 { board.alerts.buttons.element(boundBy: 0).tap(); Thread.sleep(forTimeInterval: 2); try keep("screentime-next", app) }
        if skip.exists, action.exists { skip.tap() }
        try keep("location", app)
        action.tap(); Thread.sleep(forTimeInterval: 2)
        try keep("location-asked", app)
        let whileUsing = board.alerts.buttons["Allow While Using App"]
        if whileUsing.waitForExistence(timeout: 5) { whileUsing.tap() }
        try keep("location-after", app)
        if action.exists {
            action.tap(); Thread.sleep(forTimeInterval: 2)
            try keep("location-always", app)
            let always = board.alerts.buttons["Change to Always Allow"]
            if always.waitForExistence(timeout: 5) { always.tap() }
        }
        try keep("ringing", app)
        if action.exists {
            action.tap(); Thread.sleep(forTimeInterval: 2)
            try keep("ringing-asked", app)
            let allow = board.alerts.buttons["Allow"]
            if allow.waitForExistence(timeout: 3) { allow.tap() }
        }
        try keep("finish", app)
        let finish = app.buttons.matching(NSPredicate(format: "identifier CONTAINS[c] 'finish'")).firstMatch
        if finish.exists { finish.tap() }
        try keep("home", app)
        app.swipeUp()
        try keep("home-2", app)
        let parent = app.buttons["status.parentSettings"]
        if parent.exists { parent.tap(); app.swipeUp(); try keep("home-parent", app) }
    }
}
