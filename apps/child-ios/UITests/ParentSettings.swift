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
    /// scrolling or bouncing back, and a touch then only stops the scroll. It never taps twice, so a dead button
    /// still fails its row.
    func tapOnceStill(file: StaticString = #filePath, line: UInt = #line) {
        let deadline = Date().addingTimeInterval(5)
        var last = CGRect.null
        while Date() < deadline {
            let now = frame
            if now == last && isHittable { break }
            last = now
            usleep(300_000)
        }
        XCTAssertTrue(isHittable, "\(identifier) can't be tapped at \(frame)", file: file, line: line)
        tap()
    }
}
