import OSRAMacMenuLink
import XCTest
@testable import OSRAMacAgentCore

/// The daemon's side of the pairing window. Each names its mutant.
final class PairingDeskTests: XCTestCase {
    private final class Mac: @unchecked Sendable {
        var isPaired = false
        var isSurelyFree = true
        var tries: [String] = []
        var failure: MacPairing.Failure?
        var log: [String] = []
        var accounts: [(id: uid_t, account: PairingState.Account)] = [
            (501, .init(name: "mona", fullName: "Mona", isAdministrator: true)),
            (502, .init(name: "sara", fullName: "Sara", isAdministrator: false)),
        ]

        func desk() -> PairingDesk {
            PairingDesk(.init(isPaired: { self.isPaired }, isSurelyFree: { self.isSurelyFree }, accounts: { self.accounts },
                              pair: { code, child in
                                  self.tries.append("\(code) \(child)")
                                  if self.failure == nil { self.isPaired = true }
                                  return self.failure
                              },
                              log: { self.log.append($0) }))
        }
    }

    private func settled(_ desk: PairingDesk) async -> PairingState {
        for _ in 0..<500 {
            let state = await desk.state(for: 502)
            if state.phase != .waiting { return state }
            try? await Task.sleep(nanoseconds: 2_000_000)
        }
        return await desk.state(for: 502)
    }

    // Mutant: the child's account not passed on, or "paired" said before the pairing is stored.
    func testItPairsForTheNamedAccount() async {
        let mac = Mac()
        let desk = mac.desk()
        let first = await desk.pair(code: "٠12345", childUser: "sara", by: 501)
        XCTAssertEqual(first, PairingState(.waiting))
        let last = await settled(desk)
        XCTAssertEqual(last, PairingState(.paired))
        XCTAssertEqual(mac.tries, ["012345 sara"])
        XCTAssertEqual(mac.log, ["event=paired_in_window"])
    }

    // Mutant: a paired Mac that can be moved to another family from the child's account.
    func testAPairedMacIsNeverPairedAgain() async {
        let mac = Mac()
        mac.isPaired = true
        let state = await mac.desk().pair(code: "123456", childUser: "sara", by: 502)
        XCTAssertEqual(state, PairingState(.paired))
        XCTAssertEqual(mac.tries, [])
    }

    // Mutant: "surely no family" said when the keychain can't be read, or on a Mac that is paired or being paired.
    func testOnlyAMacWithoutAnyTraceIsSurelyFree() async {
        let mac = Mac()
        let desk = mac.desk()
        let free = await desk.state(for: 502)
        XCTAssertEqual(free.isCertain, true)
        mac.isSurelyFree = false
        let unread = await desk.state(for: 502)
        XCTAssertEqual(unread.phase, .notPaired)
        XCTAssertEqual(unread.isCertain, false)
        mac.isSurelyFree = true
        let waiting = await desk.pair(code: "123456", childUser: "sara", by: 501)
        XCTAssertNil(waiting.isCertain)
        let paired = await settled(desk)
        XCTAssertNil(paired.isCertain)
    }

    // Mutant: a code spent on an account that does not exist, or a wrong code sent to the server.
    func testABadRequestReachesNoServer() async {
        let mac = Mac()
        let desk = mac.desk()
        let short = await desk.pair(code: "12345", childUser: "sara", by: 501)
        XCTAssertEqual(short.problem, .wrongCode)
        let nobody = await desk.pair(code: "123456", childUser: "root", by: 501)
        XCTAssertEqual(nobody.problem, .failed)
        XCTAssertEqual(mac.tries, [])
    }

    // Mutant: a refusal that reads as another one, or that stays on the screen after the next try began.
    func testEveryRefusalHasItsOwnReason() async {
        let reasons: [(String, PairingState.Problem)] = [
            ("code_unknown_or_expired", .wrongCode), ("code_in_use", .codeInUse), ("denied_by_parent", .declined),
            ("code_expired", .expired), ("consent_required", .noConsent), ("network", .failed),
            ("secret_refused invalid_signature", .failed), ("keychain_unavailable", .failed),
        ]
        let mac = Mac()
        let desk = mac.desk()
        for (word, problem) in reasons {
            mac.failure = MacPairing.Failure(word: word)
            let begun = await desk.pair(code: "123456", childUser: "sara", by: 501)
            XCTAssertEqual(begun, PairingState(.waiting), word)
            let ended = await settled(desk)
            XCTAssertEqual(ended.problem, problem, word)
            XCTAssertEqual(ended.phase, .notPaired, word)
        }
    }

    // Mutant: the parent's own account proposed as the child's, or a guess between two children.
    func testOnlyAnUnmistakableAccountIsProposed() {
        let mac = Mac()
        XCTAssertEqual(PairingDesk.likelyChild(mac.accounts, asking: 501), "sara")
        mac.accounts.append((503, .init(name: "omar", fullName: "Omar", isAdministrator: false)))
        XCTAssertNil(PairingDesk.likelyChild(mac.accounts, asking: 501))
        XCTAssertEqual(PairingDesk.likelyChild(mac.accounts, asking: 503), "omar")
    }

    // Mutant: macOS's own accounts offered as the child's.
    func testOnlyPeopleAreListed() {
        XCTAssertTrue(MacAccounts.isPerson(id: 501, name: "sara", shell: "/bin/zsh"))
        XCTAssertFalse(MacAccounts.isPerson(id: 0, name: "root", shell: "/bin/sh"))
        XCTAssertFalse(MacAccounts.isPerson(id: 248, name: "_mbsetupuser", shell: "/bin/bash"))
        XCTAssertFalse(MacAccounts.isPerson(id: 501, name: "_service", shell: "/bin/zsh"))
        XCTAssertFalse(MacAccounts.isPerson(id: 502, name: "sync", shell: "/usr/bin/false"))
        XCTAssertFalse(MacAccounts.isPerson(id: UInt32(bitPattern: -2), name: "nobody", shell: "/usr/bin/false"))
        XCTAssertTrue(MacAccounts.all().contains { $0.id == getuid() }, "the account that runs this test")
    }
}
