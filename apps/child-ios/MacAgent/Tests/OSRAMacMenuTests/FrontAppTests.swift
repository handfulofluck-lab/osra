import XCTest
@testable import OSRAMacMenu

final class FrontAppTests: XCTestCase {
    // Mutant: a locked screen, a dark display or another account's session counted as use.
    func testOnlyAnAppOnAScreenThatSomeoneCanSeeIsNamed() {
        let here: [String: Any] = ["kCGSSessionOnConsoleKey": true]
        XCTAssertEqual(FrontApp.pid(front: 10, session: here, isDisplayAsleep: false), 10)
        XCTAssertEqual(FrontApp.pid(front: nil, session: here, isDisplayAsleep: false), 0)
        XCTAssertEqual(FrontApp.pid(front: 10, session: here, isDisplayAsleep: true), 0)
        XCTAssertEqual(FrontApp.pid(front: 10, session: [:], isDisplayAsleep: false), 0)
        XCTAssertEqual(FrontApp.pid(front: 10, session: ["kCGSSessionOnConsoleKey": true, "CGSSessionScreenIsLocked": true],
                                    isDisplayAsleep: false), 0)
    }
}
