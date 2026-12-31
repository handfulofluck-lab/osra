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
        let only = board.alerts.buttons["Keep Only While Using"]
        if only.waitForExistence(timeout: 6) { only.tap() }
        Thread.sleep(forTimeInterval: 3)
        app.activate()
        Thread.sleep(forTimeInterval: 3)
        try keep("g-setup-2", app)
        app.buttons["setup.skip"].tap()
        Thread.sleep(forTimeInterval: 2)
        if app.buttons["setup.action"].exists {
            app.buttons["setup.action"].tap()
            if board.alerts.buttons["Allow"].waitForExistence(timeout: 6) { board.alerts.buttons["Allow"].tap() }
            Thread.sleep(forTimeInterval: 2)
        }
        if !app.buttons["setup.finish"].exists, app.buttons["setup.skip"].exists { app.buttons["setup.skip"].tap() }
        if app.buttons["setup.finish"].waitForExistence(timeout: 5) { app.buttons["setup.finish"].tap() }
        if app.buttons["status.syncNow"].waitForExistence(timeout: 5) { app.buttons["status.syncNow"].tap() }
        app.swipeUp()
        try keep("g-home", app)
        let fix = app.buttons["Open Settings"].firstMatch
        XCTAssertTrue(fix.waitForExistence(timeout: 5))
        fix.tap()
        let settings = XCUIApplication(bundleIdentifier: "com.apple.Preferences")
        XCTAssertTrue(settings.wait(for: .runningForeground, timeout: 15))
        Thread.sleep(forTimeInterval: 4)
        if !settings.staticTexts["Location"].firstMatch.waitForExistence(timeout: 20) {
            // A cold simulator stays on the first page of Settings; a phone opens the app's own page.
            try keep("g-root", settings)
            app.activate()
            Thread.sleep(forTimeInterval: 3)
            if fix.exists { fix.tap() }
            Thread.sleep(forTimeInterval: 8)
        }
        if !settings.staticTexts["Location"].firstMatch.exists {
            let apps = settings.staticTexts["Apps"].firstMatch
            for _ in 0..<6 where !apps.isHittable { settings.swipeUp() }
            apps.tap()
            Thread.sleep(forTimeInterval: 4)
            try keep("g-apps", settings)
            let ours = settings.buttons.matching(NSPredicate(format: "label BEGINSWITH 'OSRA Kids'")).firstMatch
            let oursCell = settings.cells.containing(.staticText, identifier: "OSRA Kids").firstMatch
            for _ in 0..<6 where !(ours.exists && ours.isHittable) && !(oursCell.exists && oursCell.isHittable) {
                settings.swipeUp()
                Thread.sleep(forTimeInterval: 1)
            }
            try keep("g-apps-2", settings)
            if oursCell.exists, oursCell.isHittable { oursCell.tap() } else if ours.exists { ours.tap() }
            Thread.sleep(forTimeInterval: 4)
        }
        try keep("g-settings", settings)
        let row = settings.staticTexts["Location"].firstMatch
        if row.waitForExistence(timeout: 8) { row.tap() } else {
            // The same page by the other way: Privacy & Security, Location Services, OSRA Kids.
            settings.terminate(); settings.launch()
            Thread.sleep(forTimeInterval: 4)
            for name in ["Privacy & Security", "Location Services", "OSRA Kids"] {
                let step = settings.staticTexts[name].firstMatch
                for _ in 0..<6 where !(step.exists && step.isHittable) { settings.swipeUp(); Thread.sleep(forTimeInterval: 1) }
                if step.exists { step.tap() }
                Thread.sleep(forTimeInterval: 3)
                try keep("g-way-\(name.prefix(3))", settings)
            }
        }
        try keep("g-choice", settings)
        let always = settings.staticTexts["Always"].firstMatch
        if always.waitForExistence(timeout: 5) { always.tap() }
        try keep("g-chosen", settings)
    }
}
