import XCTest

extension XCTestCase {
    /// iOS asks "… would like to paste from …" when it can't tie the Paste to a real touch, which happens now and then on
    /// a slow simulator. The text comes from the test runner, so the test answers Allow, as a person would. The
    /// question belongs to SpringBoard and can show up seconds after the tap: wait for it or for the text.
    ///
    /// It judges nothing. Whether the text arrived, or was refused, stays with the assertion that follows.
    func allowPasteIfAsked(timeout: TimeInterval = 15, until arrived: () -> Bool) {
        let allow = XCUIApplication(bundleIdentifier: "com.apple.springboard").buttons["Allow Paste"]
        let deadline = Date().addingTimeInterval(timeout)
        while !arrived() && Date() < deadline {
            if allow.exists {
                allow.tap()
                return
            }
            RunLoop.current.run(until: Date().addingTimeInterval(0.2))
        }
    }
}
