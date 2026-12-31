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

    /// The menu's own settings, which outlive a menu.
    private var kept: Date?
    private var clock = Date(timeIntervalSince1970: 1_798_804_800)
    private var uptime: TimeInterval = 100
    /// What happens in a second of waiting for the daemon; the default ends the waiting at once.
    private var second: () async throws -> Void = { throw CancellationError() }

    private func makeModel() -> SosModel {
        SosModel(ask: { [unowned self] question in
            self.asked.append(question)
            return self.answer
        }, store: UnansweredPress(load: { [unowned self] in self.kept }, save: { [unowned self] in self.kept = $0 }),
           now: { [unowned self] in self.clock },
           uptime: { [unowned self] in self.uptime },
           sleep: { [unowned self] seconds in
            // The waits of the open menu are longer or shorter than this one.
            guard seconds == 1 else { throw CancellationError() }
            try await self.tick()
        })
    }

    private func tick() async throws {
        clock += 1
        uptime += 1
        try await second()
    }

    // Mutant: "not sent" while the daemon only restarts; or a second SOS for the same press.
    func testAPressIsTriedUntilTheDaemonAnswers() async {
        let model = makeModel()
        var seen: [SosStatus.Phase] = []
        let watching = model.$status.sink { seen.append($0.phase) }
        answer = nil
        second = { [unowned self] in
            XCTAssertTrue(model.canCancel)
            await model.refresh()
            if self.asked.filter({ $0 == .press }).count == 3 { self.answer = SosStatus(.counting, secondsLeft: 5) }
        }
        await model.press()
        watching.cancel()
        XCTAssertEqual(model.status, SosStatus(.counting, secondsLeft: 5))
        XCTAssertEqual(asked.filter { $0 == .press }.count, 4)
        XCTAssertFalse(seen.contains(.refused))
        XCTAssertFalse(model.canCancel)
        XCTAssertNil(kept)
    }

    // Mutant: trying for ever, or giving up early.
    func testAfterTwentySecondsItReadsAsNotSent() async {
        let model = makeModel()
        answer = nil
        second = {}
        let start = clock
        await model.press()
        XCTAssertEqual(model.status, SosStatus(.refused))
        XCTAssertEqual(clock.timeIntervalSince(start), SosModel.tryFor)
        // Mutant: a press sent by the next menu after the child has read that it was not sent.
        XCTAssertEqual(kept, UnansweredPress.givenUp)
        answer = .idle
        asked = []
        let next = makeModel()
        await next.start()
        XCTAssertEqual(next.status, SosStatus(.refused))
        XCTAssertFalse(asked.contains(.press))
    }

    // Mutant: the twenty seconds read from the clock, so an SOS ends when macOS sets it, or never ends.
    func testAClockThatIsSetDoesNotEndThePress() async {
        for jump in [-3600.0, 3600] {
            answer = nil
            asked = []
            let model = makeModel()
            second = { [unowned self] in
                self.clock += jump
                if self.asked.count == 5 { self.answer = SosStatus(.counting, secondsLeft: 5) }
            }
            await model.press()
            XCTAssertEqual(model.status.phase, .counting)
            XCTAssertEqual(asked.count, 6)
        }
    }

    // Mutant: a press lost with the menu, or an old one sent as if it were new.
    func testANewMenuTakesUpAYoungPress() async {
        // The last menu ended in the middle of a try.
        kept = clock
        clock += 118
        answer = SosStatus(.counting, secondsLeft: 5)
        var model = makeModel()
        await model.start()
        XCTAssertEqual(model.status.phase, .counting)
        XCTAssertNil(kept)

        kept = clock
        clock += 120
        answer = .idle
        asked = []
        model = makeModel()
        await model.start()
        await model.refresh()
        XCTAssertEqual(model.status, SosStatus(.refused))
        XCTAssertFalse(asked.contains(.press))
        await model.close()
        XCTAssertNil(kept)
    }

    // Mutant: a cancelled press that goes on, comes back with the next menu, or was just being taken by the daemon.
    func testACancelledPressGoesNowhere() async {
        let model = makeModel()
        answer = nil
        second = { await model.cancel() }
        await model.press()
        XCTAssertEqual(asked, [.press, .cancel])
        XCTAssertEqual(model.status, .idle)
        XCTAssertTrue(model.wasCancelled)
        XCTAssertNil(kept)

        var late: SosModel!
        var questions: [SosModel.Question] = []
        late = SosModel(ask: { question in
            questions.append(question)
            guard question == .press else { return .idle }
            await late.cancel()
            return SosStatus(.counting, secondsLeft: 5)
        }, store: UnansweredPress(load: { nil }, save: { _ in }), sleep: { _ in throw CancellationError() })
        await late.press()
        XCTAssertEqual(questions, [.press, .cancel, .cancel])
        XCTAssertEqual(late.status, .idle)
    }

    // Mutant: showing the countdown, or nothing, when the press never reached the daemon.
    func testAPressNobodyTookReadsAsNotSent() async {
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
        let model = SosModel(ask: { [unowned self] _ in self.answer },
                             store: UnansweredPress(load: { nil }, save: { _ in }), sleep: { [unowned self] _ in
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
