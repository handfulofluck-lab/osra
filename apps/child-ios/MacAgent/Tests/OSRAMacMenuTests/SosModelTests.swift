import Combine
import OSRAMacMenuLink
import XCTest
@testable import OSRAMacMenu

/// What the child sees, with a daemon that answers as each test says. Each names its mutant.
@MainActor
final class SosModelTests: XCTestCase {
    /// Nil is a daemon that does not answer.
    private var answer: SosStatus? = .idle
    private var asked: [SosModel.Question] = []

    private func makeModel() -> SosModel {
        SosModel(ask: { [unowned self] question in
            self.asked.append(question)
            return self.answer
        }, sleep: { _ in throw CancellationError() })
    }

    // Mutant: showing the countdown, or nothing, when the press never reached the daemon.
    func testAPressNobodyTookReadsAsNotSentAtOnce() async {
        let model = makeModel()
        answer = nil
        await model.press()
        XCTAssertEqual(model.status, SosStatus(.refused))
    }

    // Mutant: the daemon's "idle" wiping the warning about a press it never got.
    func testTheWarningStaysUntilTheChildClosesIt() async {
        let model = makeModel()
        answer = nil
        await model.press()
        answer = .idle
        await model.refresh()
        XCTAssertEqual(model.status, SosStatus(.refused))
        await model.close()
        XCTAssertEqual(model.status, .idle)
    }

    // Mutant: a daemon that went away in the middle read as sent, or as nothing.
    func testASilentDaemonDuringTheCountdownReadsAsNotSentYet() async {
        let model = makeModel()
        answer = SosStatus(.counting, secondsLeft: 3)
        await model.press()
        answer = nil
        await model.refresh()
        XCTAssertEqual(model.status, SosStatus(.waiting))
    }

    // Mutant: "SOS cancelled" when the cancel came too late and the SOS is already on its way.
    func testACancelThatCameTooLateIsNotCalledCancelled() async {
        let model = makeModel()
        answer = SosStatus(.sending)
        await model.cancel()
        XCTAssertFalse(model.wasCancelled)
        XCTAssertEqual(model.status, SosStatus(.sending))
        answer = .idle
        await model.cancel()
        XCTAssertTrue(model.wasCancelled)
    }

    // Mutant: not asking again while an SOS is open, so "Not sent yet" stays after it was sent.
    func testTheMenuFollowsAnOpenSosUntilItIsSettled() async {
        answer = SosStatus(.sending)
        var naps = 0
        let settled = expectation(description: "settled")
        let model = SosModel(ask: { [unowned self] _ in self.answer }, sleep: { [unowned self] _ in
            await MainActor.run {
                naps += 1
                if naps == 3 { self.answer = SosStatus(.sent) }
                if naps > 3 { XCTFail("still asking after the SOS was settled") }
            }
        })
        let watching = model.$status.sink { if $0.phase == .sent { settled.fulfill() } }
        await model.press()
        await fulfillment(of: [settled], timeout: 5)
        watching.cancel()
        XCTAssertEqual(naps, 3)
    }
}
