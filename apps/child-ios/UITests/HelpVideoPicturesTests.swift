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

    /// Buttons of the phone's question from top to bottom; side by side, the agreeing one is on the left in Arabic.
    private func tapAlert(_ which: String) {
        XCTAssertTrue(board.alerts.buttons.firstMatch.waitForExistence(timeout: 8), which)
        let all = board.alerts.buttons.allElementsBoundByIndex.sorted { ($0.frame.minY, $0.frame.minX) < ($1.frame.minY, $1.frame.minX) }
        guard let first = all.first, let last = all.last else { return }
        switch which {
        case "Allow While Using App": (all.count > 1 ? all[1] : first).tap()
        case "Change to Always Allow": last.tap()
        default: first.tap()
        }
        Thread.sleep(forTimeInterval: 2)
    }

    func testPairingPages() throws {
        for (name, pic) in [("connect", "|||0"), ("filled", "482916|هاتف مايا||0"), ("waiting", "482916|هاتف مايا||1"),
                            ("in-use", "482916|هاتف مايا|pair_error_claimed|0"), ("declined", "482916|هاتف مايا|pair_error_denied|0"),
                            ("expired", "482916|هاتف مايا|pair_error_expired|0"), ("consent", "482916|هاتف مايا|pair_error_consent|0")] {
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
        action.tap()
        XCTAssertTrue(board.alerts.buttons.firstMatch.waitForExistence(timeout: 30), "first location question")
        try keep("location-asked", app)
        tapAlert("Allow While Using App")
        if !board.alerts.buttons.firstMatch.waitForExistence(timeout: 8) { action.tap() }
        XCTAssertTrue(board.alerts.buttons.firstMatch.waitForExistence(timeout: 30), "second location question")
        try keep("location-after", app)
        tapAlert("Change to Always Allow")
        XCTAssertFalse(board.alerts.buttons.firstMatch.exists, "no question open on the ringing page")
        try keep("location-always", app)
        action.tap()
        XCTAssertTrue(board.alerts.buttons.firstMatch.waitForExistence(timeout: 30), "ringing question")
        try keep("ringing", app)
        tapAlert("Allow")
        try keep("finish", app)
        let finish = app.buttons.matching(NSPredicate(format: "identifier CONTAINS[c] 'finish'")).firstMatch
        if finish.exists { finish.tap() }
        try keep("home", app)
        app.swipeUp()
        try keep("home-2", app)
        let parent = app.buttons["status.parentSettings"]
        if parent.exists { parent.tap(); app.swipeUp(); try keep("home-parent", app) }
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

    /// The way back when location is only "While in use": home page, Settings, Location, Always.
    func testLocationWayBack() throws {
        let app = XCUIApplication()
        app.resetAuthorizationStatus(for: .location)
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
        try keep("g-setup", app)
        if board.alerts.count == 0 { action.tap() }
        if board.alerts.buttons.firstMatch.waitForExistence(timeout: 6) { tapAlert("Keep Only While Using") }
        Thread.sleep(forTimeInterval: 3)
        app.activate()
        Thread.sleep(forTimeInterval: 3)
        try keep("g-setup-2", app)
        app.buttons["setup.skip"].tap()
        Thread.sleep(forTimeInterval: 2)
        if app.buttons["setup.action"].exists {
            app.buttons["setup.action"].tap()
            if board.alerts.buttons.firstMatch.waitForExistence(timeout: 6) { tapAlert("Allow") }
            Thread.sleep(forTimeInterval: 2)
        }
        if !app.buttons["setup.finish"].exists, app.buttons["setup.skip"].exists { app.buttons["setup.skip"].tap() }
        if app.buttons["setup.finish"].waitForExistence(timeout: 5) { app.buttons["setup.finish"].tap() }
        if app.buttons["status.syncNow"].waitForExistence(timeout: 5) { app.buttons["status.syncNow"].tap() }
        app.swipeUp()
        try keep("g-home", app)
        let fix = app.buttons["فتح الإعدادات"].firstMatch
        XCTAssertTrue(fix.waitForExistence(timeout: 5))
        fix.tap()
        let settings = XCUIApplication(bundleIdentifier: "com.apple.Preferences")
        XCTAssertTrue(settings.wait(for: .runningForeground, timeout: 15))
        let row = settings.buttons["com.osratech.child"].firstMatch
        if !row.waitForExistence(timeout: 20) {
            try keep("g-root", settings)
            app.activate()
            Thread.sleep(forTimeInterval: 3)
            if fix.exists { fix.tap() }
            Thread.sleep(forTimeInterval: 8)
        }
        if !row.exists {
            let apps = settings.descendants(matching: .any).matching(NSPredicate(format: "identifier == 'com.apple.settings.apps' OR label == 'التطبيقات'")).firstMatch
            for _ in 0..<6 where !(apps.exists && apps.isHittable) { settings.swipeUp() }
            if apps.exists { apps.tap() }
            Thread.sleep(forTimeInterval: 4)
            try keep("g-apps", settings)
            let ours = settings.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH 'أسرة للأطفال' OR label BEGINSWITH 'OSRA Kids'")).firstMatch
            for _ in 0..<8 where !(ours.exists && ours.isHittable) { settings.swipeUp(); Thread.sleep(forTimeInterval: 1) }
            try keep("g-apps-2", settings)
            if ours.exists { ours.tap() }
            Thread.sleep(forTimeInterval: 4)
        }
        try keep("g-settings", settings)
        if row.waitForExistence(timeout: 8) { row.tap() }
        Thread.sleep(forTimeInterval: 2)
        try keep("g-choice", settings)
        let always = settings.cells["LOCATION_SERVICES_AUTH_ALWAYS"].firstMatch
        if always.waitForExistence(timeout: 5) { always.tap() }
        try keep("g-chosen", settings)
    }
}
