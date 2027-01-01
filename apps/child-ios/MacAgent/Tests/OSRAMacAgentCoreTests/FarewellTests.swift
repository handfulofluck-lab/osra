import FamilyShieldAgent
import XCTest
@testable import OSRAMacAgentCore

/// What a Mac still sends while OSRA is being removed. Each names its mutant.
final class FarewellTests: XCTestCase {
    private let lock = NSLock()
    private var clock = Date(timeIntervalSince1970: 1_798_804_800)
    private var uptime: TimeInterval = 100
    private var paired: AgentIdentity? = FarewellTests.identity("mac-1")
    private var waiting: [SosPress] = []
    private var alerts: [[String: Any]] = []
    private var sent: [String] = []
    /// The next answers to an SOS and to the alert; the last one stays.
    private var sosAnswers: [SosRules.Outcome] = [.delivered]
    private var alertAnswers: [SosRules.Outcome] = [.delivered]
    private var lines: [String] = []

    private static func identity(_ device: String) -> AgentIdentity {
        AgentIdentity(apiBaseURL: MacAgentServer.builtIn, deviceToken: "TOKEN-MARKER", deviceId: device,
                      childId: "child-1", familyId: "fam-1", hmacSecret: "SECRET-MARKER")
    }

    private func press(_ device: String = "mac-1", _ stage: SosPress.Stage = .waiting, ago: TimeInterval = 60) -> SosPress {
        SosPress(user: 501, childId: "child-1", deviceId: device, pressedAt: clock - ago, moment: nil, stage: stage)
    }

    private func say() async -> Bool {
        await Farewell(
            identity: { self.paired }, presses: { self.waiting },
            sendSos: { press, _ in self.lock.withLock { self.sent.append(press.key); return Self.next(&self.sosAnswers) } },
            sendAlert: { payload, _ in self.lock.withLock { self.alerts.append(payload); return Self.next(&self.alertAnswers) } },
            now: { self.clock }, moment: { nil }, uptime: { self.lock.withLock { self.uptime } },
            sleep: { seconds in self.lock.withLock { self.uptime += seconds } },
            log: { line in self.lock.withLock { self.lines.append(line) } }).say()
    }

    private static func next(_ answers: inout [SosRules.Outcome]) -> SosRules.Outcome {
        answers.count > 1 ? answers.removeFirst() : answers[0]
    }

    // Mutant: no alert, a second one, or one that names another computer.
    func testTheParentHearsOnceThatOsraWasRemoved() async {
        let ok = await say()
        XCTAssertTrue(ok)
        XCTAssertEqual(alerts.count, 1)
        XCTAssertEqual(alerts.first?["dedupeKey"] as? String, "computer_removed:mac-1")
        XCTAssertEqual(alerts.first?["metadata"] as? [String: String], ["type": "computer_removed"])
        XCTAssertEqual(alerts.first?["deviceId"] as? String, "mac-1")
        XCTAssertFalse(lines.joined().contains("MARKER"))
    }

    // Mutant: giving up at the first lost connection, which macOS itself can cause when the filter goes.
    func testALostConnectionIsAskedAgain() async {
        alertAnswers = [.retry, .retry, .delivered]
        let ok = await say()
        XCTAssertTrue(ok)
        XCTAssertEqual(alerts.count, 3)
        XCTAssertEqual(Set(alerts.map { $0["dedupeKey"] as? String }).count, 1)
    }

    // Mutant: a removal that waits for the internet for ever, or one that says nothing about the lost SOS.
    func testWithoutInternetTheRemovalGoesOn() async {
        alertAnswers = [.retry]
        var ok = await say()
        XCTAssertTrue(ok, "a lost alert is no lost SOS")
        XCTAssertLessThan(uptime, 100 + Farewell.limit)

        sosAnswers = [.retry]
        waiting = [press()]
        ok = await say()
        XCTAssertFalse(ok)
    }

    // Mutant: an SOS that still counted down or waited deleted with its file.
    func testAWaitingSosGetsALastTry() async {
        waiting = [press("mac-1", .counting, ago: 2), press(ago: 3600)]
        let ok = await say()
        XCTAssertTrue(ok)
        XCTAssertEqual(Set(sent), Set(waiting.map(\.key)))

        sosAnswers = [.refused]
        let refused = await say()
        XCTAssertFalse(refused)
    }

    // Mutant: an SOS sent with another family's pairing, one of last week sent, or either counted as arrived.
    func testOnlyTheOwnSosIsSent() async {
        waiting = [press(ago: 8 * 86_400)]
        var ok = await say()
        XCTAssertTrue(ok)
        waiting = [press("mac-2")]
        ok = await say()
        XCTAssertFalse(ok)
        XCTAssertEqual(sent, [])
    }

    // Mutant: an alert without a pairing, or a lost SOS kept quiet because the key can't be read.
    func testWithoutAPairingNothingIsSent() async {
        paired = nil
        var ok = await say()
        XCTAssertTrue(ok)
        waiting = [press()]
        ok = await say()
        XCTAssertFalse(ok)
        XCTAssertTrue(alerts.isEmpty && sent.isEmpty)
    }
}
