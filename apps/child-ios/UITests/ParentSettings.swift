import XCTest

extension XCUIApplication {
    /// Pairing again and the app groups sit under "Parent settings", closed at the bottom of the home page. Opens it
    /// unless its rows are already on the screen, so a second call never closes it.
    func openParentSettings() {
        if buttons["status.repair"].exists { return }
        let row = buttons["status.parentSettings"]
        for _ in 0..<4 {
            if row.exists && row.isHittable { break }
            swipeUp()
        }
        XCTAssertTrue(row.waitForExistence(timeout: 5), "Parent settings is not on the home page")
        row.tap()
    }
}
