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
        row.tapOnceStill()
    }
}

extension XCUIElement {
    /// One tap, after the page has stopped moving. The rows sit at the end of the page, where a swipe can still be
    /// scrolling or bouncing back, and a touch then only stops the scroll. It taps only a row that stands still and can
    /// be tapped, and never twice. If that doesn't come in time it fails without a tap, so a moving page and a dead
    /// button give different failures.
    func tapOnceStill(file: StaticString = #filePath, line: UInt = #line) {
        let deadline = Date().addingTimeInterval(10)
        var before = CGRect.null
        var last = CGRect.null
        while Date() < deadline {
            before = last
            last = frame
            if last == before && isHittable {
                tap()
                return
            }
            usleep(300_000)
        }
        XCTFail("\(identifier) wasn't tapped: hittable \(isHittable), last frames \(before) and \(last)",
                file: file, line: line)
    }
}
