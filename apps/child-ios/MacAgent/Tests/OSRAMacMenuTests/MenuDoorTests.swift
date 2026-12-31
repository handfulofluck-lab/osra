import XCTest
@testable import OSRAMacMenu

/// Whose menu it is. Each names its mutant.
final class MenuDoorTests: XCTestCase {
    // Mutant: no SOS for a child because the daemon did not answer or no account was named.
    func testTheMenuIsShownUnlessItIsClearlyAnotherAccount() async {
        for answer in [nil, false] as [Bool?] {
            var naps = 0
            await MenuDoor.wait(ask: { answer }, nap: { naps += 1 })
            XCTAssertEqual(naps, 0)
        }
    }

    // Mutant: the SOS in the parent's own account; or none after the parent named this account.
    func testItWaitsInAnotherAccountUntilThatChanges() async {
        var naps = 0
        await MenuDoor.wait(ask: { naps < 3 }, nap: { naps += 1 })
        XCTAssertEqual(naps, 3)
    }

    // Mutant: a menu that goes away under an open SOS, or on a missing answer.
    func testItLeavesOnlyWithoutAnOpenSos() async {
        var naps = 0
        await MenuDoor.leaveWhenClosed(ask: { naps == 1 ? nil : true }, isSosOpen: { naps < 3 },
                                       nap: { naps += 1 }, leave: {})
        XCTAssertEqual(naps, 3)
    }
}
