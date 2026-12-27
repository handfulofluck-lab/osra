import FamilyShieldAgent
import OSRAMacMenuLink
import Security
import XCTest
@testable import OSRAMacAgentCore

/// The SOS from the press to its end, with a clock, a server and a file of the test's own. Each names its mutant.
final class SosDeskTests: XCTestCase {

    /// Everything around the desk. Sleeping moves its clock, so a day passes at once.
    private final class World: @unchecked Sendable {
        private let lock = NSLock()
        private var ticks: TimeInterval = 1000
        private var dateOffset: TimeInterval = 0
        private var boot = "BOOT-A"
        private var answers: [SosRules.Outcome] = []
        private var tries: [(press: SosPress, age: TimeInterval, waited: String?)] = []
        private var written: [String] = []
        private var paired: SosDesk.Pairing
        private var asleep = false
        /// What the server answers once `answers` is used up.
        private let otherwise: SosRules.Outcome
        /// Time stands still after this many tries, so a test can look at a waiting SOS.
        private let holdsAfterTries: Int?

        init(_ pairing: SosDesk.Pairing, answers: [SosRules.Outcome] = [], otherwise: SosRules.Outcome = .delivered,
             holdsAfterTries: Int? = nil) {
            paired = pairing
            self.answers = answers
            self.otherwise = otherwise
            self.holdsAfterTries = holdsAfterTries
        }

        private func locked<T>(_ work: () -> T) -> T {
            lock.lock()
            defer { lock.unlock() }
            return work()
        }

        var moment: SosMoment { locked { SosMoment(ticks: ticks, boot: boot) } }
        var now: Date { locked { Date(timeIntervalSince1970: 1_800_000_000 + ticks + dateOffset) } }
        var sent: [(press: SosPress, age: TimeInterval, waited: String?)] { locked { tries } }
        var lines: [String] { locked { written } }
        var pairing: SosDesk.Pairing {
            get { locked { paired } }
            set { locked { paired = newValue } }
        }
        /// While true a sleep lasts until something ends it, and the clock moves only by `advance`.
        var holdsSleeps: Bool {
            get { locked { asleep } }
            set { locked { asleep = newValue } }
        }

        func advance(_ seconds: TimeInterval) { locked { ticks += seconds } }
        func moveDate(_ seconds: TimeInterval) { locked { dateOffset += seconds } }
        func restart(after seconds: TimeInterval) {
            locked {
                dateOffset += ticks + seconds - 5
                ticks = 5
                boot = "BOOT-B"
            }
        }

        func sleep(_ seconds: TimeInterval) async throws {
            if holdsSleeps { return try await Task.sleep(nanoseconds: 60_000_000_000) }
            advance(seconds)
        }

        func send(_ press: SosPress) -> SosRules.Outcome {
            let moment = moment
            let waited = (press.payload(moment: moment)["metadata"] as? [String: String])?["waitedMs"]
            let age = press.age(now: now, moment: moment)
            return locked {
                tries.append((press, age, waited))
                if tries.count == holdsAfterTries { asleep = true }
                return answers.isEmpty ? otherwise : answers.removeFirst()
            }
        }

        func log(_ line: String) { locked { written.append(line) } }
    }

    private static let child: UInt32 = 501
    private static let sibling: UInt32 = 502
    private var directory: URL!
    private var store: SosStore!

    override func setUp() {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("osra-sos-\(UUID().uuidString)")
        store = SosStore(url: directory.appendingPathComponent("sos-pending.json"))
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: directory)
    }

    private func identity(device: String = "DEVICE-MARKER") -> AgentIdentity {
        AgentIdentity(apiBaseURL: MacAgentServer.builtIn, deviceToken: "TOKEN-MARKER", deviceId: device,
                      childId: "CHILD-MARKER", familyId: "FAMILY-MARKER", hmacSecret: "SECRET-MARKER",
                      childName: "NAME-MARKER")
    }

    private func makeDesk(_ world: World) -> SosDesk {
        SosDesk(SosDesk.Environment(pairing: { world.pairing }, now: { world.now }, moment: { world.moment },
                                    sleep: { try await world.sleep($0) }, jitter: { 0 },
                                    send: { press, _ in world.send(press) }, store: store, log: { world.log($0) },
                                    saveAgainAfter: 0.02))
    }

    /// Waits until the SOS shows `phase`; the work runs in its own task.
    private func reach(_ phase: SosStatus.Phase, _ desk: SosDesk, user: UInt32 = SosDeskTests.child,
                       file: StaticString = #filePath, line: UInt = #line) async {
        var last = SosStatus.idle
        for _ in 0..<1000 {
            last = await desk.status(for: user)
            if last.phase == phase { return }
            try? await Task.sleep(nanoseconds: 5_000_000)
        }
        XCTFail("still \(last.phase), expected \(phase)", file: file, line: line)
    }

    private func file() -> [SosPress] { store.load() }

    // Mutant: an update that restarts the daemon during a countdown, or while the disk keeps no SOS.
    func testAnUpdateWaitsForAnSosAndForTheDisk() async throws {
        let desk = makeDesk(World(.paired(identity())))
        var isSettled = await desk.isSettledOnDisk()
        XCTAssertTrue(isSettled)
        XCTAssertEqual(file().count, 0)

        let world = World(.paired(identity()))
        world.holdsSleeps = true
        let counting = makeDesk(world)
        _ = await counting.press(by: Self.child)
        isSettled = await counting.isSettledOnDisk()
        XCTAssertFalse(isSettled)
        XCTAssertEqual(file().count, 1)
        _ = await counting.cancel(by: Self.child)

        try FileManager.default.removeItem(at: directory)
        try Data().write(to: directory)
        isSettled = await desk.isSettledOnDisk()
        XCTAssertFalse(isSettled)
    }

    // Mutant: sending at the press, without the seconds in which the child can cancel.
    func testAPressCountsDownThenSendsOnce() async throws {
        let world = World(.paired(identity()))
        let desk = makeDesk(world)
        let first = await desk.press(by: Self.child)
        XCTAssertEqual(first.phase, .counting)
        await reach(.sent, desk)
        XCTAssertEqual(world.sent.count, 1)
        XCTAssertGreaterThanOrEqual(world.sent[0].age, SosRules.countdown)
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.url.path), "a confirmed SOS leaves the disk")
    }

    // Mutant: a cancelled SOS sent all the same, or left on disk and sent after a restart.
    func testACancelledSosIsNeverSent() async {
        let world = World(.paired(identity()))
        world.holdsSleeps = true
        let desk = makeDesk(world)
        _ = await desk.press(by: Self.child)
        world.advance(4)
        let counting = await desk.status(for: Self.child)
        XCTAssertEqual(counting, SosStatus(.counting, secondsLeft: 1))
        let after = await desk.cancel(by: Self.child)
        XCTAssertEqual(after, .idle)
        XCTAssertEqual(file(), [])
        world.advance(60)
        try? await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertEqual(world.sent.count, 0)
    }

    // Mutant: a disk that refuses at the moment of Cancel asked only once, so a restart sends the cancelled SOS.
    func testACancelReachesADiskThatRefusedAtFirst() async throws {
        let world = World(.paired(identity()))
        world.holdsSleeps = true
        let desk = makeDesk(world)
        _ = await desk.press(by: Self.child)
        world.advance(1) // the key holds the time of the press
        _ = await desk.press(by: Self.sibling)
        XCTAssertEqual(file().count, 2)

        let files = FileManager.default
        try files.setAttributes([.posixPermissions: 0o500], ofItemAtPath: directory.path)
        _ = await desk.cancel(by: Self.child)
        XCTAssertEqual(file().count, 2, "the disk did not refuse, so this test shows nothing")
        try files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)

        for _ in 0..<500 where file().count != 1 { try await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertEqual(file().map(\.user), [Self.sibling])
    }

    // Mutant: keeping the SOS only in memory during the countdown.
    func testAnSosCutOffDuringTheCountdownGoesOutAfterwards() async {
        let world = World(.paired(identity()))
        world.holdsSleeps = true
        _ = await makeDesk(world).press(by: Self.child)
        XCTAssertEqual(file().map(\.stage), [.counting])

        // The new start has a world of its own: the first desk ended with its Mac, so its clock must never go on.
        let restarted = World(.paired(identity()))
        restarted.restart(after: 90)
        let desk = makeDesk(restarted)
        await desk.resume()
        await reach(.sent, desk)
        XCTAssertEqual(restarted.sent.count, 1)
        XCTAssertNil(restarted.sent[0].waited, "after a restart the waiting time is not certain")
    }

    // Mutant: "sent" before the server confirmed it, a new key per try, or giving up during an outage (#1507).
    func testAnOutageIsRiddenOutWithOneKey() async {
        let world = World(.paired(identity()), answers: Array(repeating: .retry, count: 12))
        let desk = makeDesk(world)
        _ = await desk.press(by: Self.child)
        await reach(.sent, desk)
        XCTAssertEqual(world.sent.count, 13)
        XCTAssertEqual(Set(world.sent.map(\.press.key)).count, 1)
        XCTAssertEqual(world.sent[0].press.key, "sos:DEVICE-MARKER:1800001000000")
        XCTAssertGreaterThan(Int(world.sent[12].waited ?? "") ?? 0, 5 * 60 * 1000)
    }

    // Mutant: calling an unanswered SOS "sending" for ever, or a file that a standard account can read.
    func testAnUnansweredSosReadsAsNotSentYetAndIsPrivate() async throws {
        let world = World(.paired(identity()), otherwise: .retry, holdsAfterTries: 1)
        let desk = makeDesk(world)
        _ = await desk.press(by: Self.child)
        await reach(.waiting, desk)
        let mode = try FileManager.default.attributesOfItem(atPath: store.url.path)[.posixPermissions] as? NSNumber
        XCTAssertEqual(mode?.intValue, 0o600)
    }

    // Mutant: trying for ever, or ending without telling the child.
    func testAfterADayItSaysNotSentAndLeavesTheDisk() async {
        let world = World(.paired(identity()), otherwise: .retry)
        let desk = makeDesk(world)
        _ = await desk.press(by: Self.child)
        await reach(.expired, desk)
        XCTAssertLessThan(world.sent.last?.age ?? .infinity, SosRules.giveUpAfter)
        XCTAssertGreaterThan(world.sent.last?.age ?? 0, SosRules.giveUpAfter - 400)
        XCTAssertEqual(file(), [])
    }

    // Mutant: trying again after a refusal, or leaving the child with "sending".
    func testARefusalIsShownAtOnce() async {
        let world = World(.paired(identity()), otherwise: .refused)
        let desk = makeDesk(world)
        _ = await desk.press(by: Self.child)
        await reach(.refused, desk)
        XCTAssertEqual(world.sent.count, 1)
        XCTAssertEqual(file(), [])
        // The child can press again without waiting for the minute.
        let again = await desk.press(by: Self.child)
        XCTAssertEqual(again.phase, .counting)
    }

    // Mutant: a countdown on a Mac without a family, which would look as if help were on its way.
    func testAnUnpairedMacSaysNotSentAtOnce() async {
        let world = World(.none)
        let status = await makeDesk(world).press(by: Self.child)
        XCTAssertEqual(status, SosStatus(.refused))
        XCTAssertEqual(file(), [])
    }

    // Mutant: a second press during the countdown cancelling it, starting it anew or adding a second alert.
    func testASecondPressDuringTheCountdownChangesNothing() async {
        let world = World(.paired(identity()))
        world.holdsSleeps = true
        let desk = makeDesk(world)
        _ = await desk.press(by: Self.child)
        let first = file()
        world.advance(3)
        let second = await desk.press(by: Self.child)
        XCTAssertEqual(second, SosStatus(.counting, secondsLeft: 2))
        XCTAssertEqual(file(), first)
    }

    // Mutant: a second alert for an impatient second click, or none for a new call for help a minute later.
    func testASecondPressCountsOnlyAfterAMinute() async {
        let world = World(.paired(identity()), otherwise: .retry, holdsAfterTries: 1)
        let desk = makeDesk(world)
        _ = await desk.press(by: Self.child)
        await reach(.waiting, desk)
        let tooSoon = await desk.press(by: Self.child)
        XCTAssertEqual(tooSoon.phase, .waiting)
        XCTAssertEqual(file().count, 1)
        world.advance(SosRules.samePress)
        let later = await desk.press(by: Self.child)
        XCTAssertEqual(later.phase, .counting)
        XCTAssertEqual(file().count, 2, "the waiting one is never replaced")
    }

    // Mutant: telling one account on this Mac that another one asked for help.
    func testAnotherAccountIsToldNothing() async {
        let world = World(.paired(identity()))
        world.holdsSleeps = true
        let desk = makeDesk(world)
        _ = await desk.press(by: Self.child)
        let seen = await desk.status(for: Self.sibling)
        XCTAssertEqual(seen, .idle)
        _ = await desk.cancel(by: Self.sibling)
        let still = await desk.status(for: Self.child)
        XCTAssertEqual(still.phase, .counting)
    }

    // Mutant: sending one family's SOS to the next family after a new pairing.
    func testAnotherPairingEndsAWaitingSos() async throws {
        let world = World(.paired(identity(device: "OTHER")))
        try store.save([SosPress(user: Self.child, childId: "CHILD-MARKER", deviceId: "DEVICE-MARKER",
                                 pressedAt: world.now, moment: world.moment, stage: .waiting)])
        let desk = makeDesk(world)
        await desk.resume()
        await reach(.refused, desk)
        XCTAssertEqual(world.sent.count, 0)
        XCTAssertEqual(file(), [])
    }

    // Mutant: a keychain that can't be read for a moment ending the SOS; or a removed Mac keeping it.
    func testOnlyALostPairingEndsAWaitingSos() async {
        let world = World(.paired(identity()))
        world.holdsSleeps = true
        let desk = makeDesk(world)
        _ = await desk.press(by: Self.child)
        world.pairing = .unreadable
        await desk.pairingChanged()
        XCTAssertEqual(file().count, 1)
        world.pairing = .none
        await desk.pairingChanged()
        XCTAssertEqual(file(), [])
        let status = await desk.status(for: Self.child)
        XCTAssertEqual(status.phase, .refused)
    }

    // Mutant: waiting out the gap although the Mac is online again.
    func testAReturningConnectionTriesAtOnce() async {
        let world = World(.paired(identity()))
        try? store.save([SosPress(user: Self.child, childId: "CHILD-MARKER", deviceId: "DEVICE-MARKER",
                                  pressedAt: world.now, moment: world.moment, stage: .waiting)])
        world.holdsSleeps = true
        world.pairing = .unreadable // the first try gets no answer
        let desk = makeDesk(world)
        await desk.resume()
        await reach(.waiting, desk)
        world.pairing = .paired(identity())
        for _ in 0..<200 where world.sent.isEmpty {
            await desk.connectionReturned()
            try? await Task.sleep(nanoseconds: 5_000_000)
        }
        await reach(.sent, desk)
    }

    // Mutant: a corrected date ending an SOS that is minutes old, or making it look old.
    func testAChangedDateNeitherEndsNorAgesAnSos() async {
        let world = World(.paired(identity()))
        world.holdsSleeps = true
        let desk = makeDesk(world)
        _ = await desk.press(by: Self.child)
        world.moveDate(3 * 24 * 60 * 60)
        let ahead = await desk.status(for: Self.child)
        XCTAssertEqual(ahead, SosStatus(.counting, secondsLeft: 5))
        world.moveDate(-9 * 24 * 60 * 60)
        let back = await desk.status(for: Self.child)
        XCTAssertEqual(back, SosStatus(.counting, secondsLeft: 5))
    }

    // Mutant: an hour-old "Alert sent" greeting a child who needs help again.
    func testAnOldConfirmationIsNotShownAgain() async {
        let world = World(.paired(identity()))
        let desk = makeDesk(world)
        _ = await desk.press(by: Self.child)
        await reach(.sent, desk)
        world.advance(SosRules.sentShownFor + 1)
        let later = await desk.status(for: Self.child)
        XCTAssertEqual(later, .idle)
    }

    // Mutant: any id, name, token or key in the log.
    func testTheLogHoldsNothingPersonal() async {
        let world = World(.paired(identity()), answers: [.retry, .retry])
        let desk = makeDesk(world)
        _ = await desk.press(by: Self.child)
        await reach(.sent, desk)
        XCTAssertEqual(world.lines, ["event=sos_pressed", "event=sos_sent tries=3"])
    }

    // Mutant: a hotel's Wi-Fi page counted as "Alert sent"; or a refusal repeated for a day.
    func testOnlyTheServersStoredAlertCountsAsDelivered() {
        let stored = Data(#"{"alert":{"id":"a1"}}"#.utf8)
        XCTAssertEqual(SosDeliveryPolicy.outcome(status: 201, body: stored), .delivered)
        XCTAssertEqual(SosDeliveryPolicy.outcome(status: 200, body: stored), .delivered)
        XCTAssertEqual(SosDeliveryPolicy.outcome(status: 200, body: Data("<html>".utf8)), .retry)
        for status in [401, 403, 408, 429, 500, 503] {
            XCTAssertEqual(SosDeliveryPolicy.outcome(status: status, body: nil), .retry, "\(status)")
        }
        for status in [400, 404, 428] {
            XCTAssertEqual(SosDeliveryPolicy.outcome(status: status, body: nil), .refused, "\(status)")
        }
        XCTAssertEqual(SosDeliveryPolicy.outcome(status: nil, body: nil), .retry)
    }

    // Mutant: a body the server's schema refuses, a missing signature, or a try that hangs past ten seconds.
    func testTheRequestIsTheOneThePhonesSend() throws {
        let press = SosPress(user: Self.child, childId: "c", deviceId: "d",
                             pressedAt: Date(timeIntervalSince1970: 1_800_000_000),
                             moment: SosMoment(ticks: 10, boot: "B"), stage: .waiting)
        let request = try XCTUnwrap(SosSender.request(press, identity: identity(), moment: SosMoment(ticks: 12.5, boot: "B")))
        XCTAssertEqual(request.url?.path, "/v1/alerts/internal")
        XCTAssertEqual(request.timeoutInterval, 10)
        XCTAssertNotNil(request.value(forHTTPHeaderField: InternalSigner.signatureHeader))
        let body = try XCTUnwrap(try JSONSerialization.jsonObject(with: request.httpBody ?? Data()) as? [String: Any])
        XCTAssertEqual(body["category"] as? String, "sos")
        XCTAssertEqual(body["severity"] as? String, "critical")
        XCTAssertEqual(body["dedupeKey"] as? String, "sos:d:1800000000000")
        XCTAssertEqual(body["metadata"] as? [String: String],
                       ["deviceId": "d", "tappedAt": "2027-01-15T08:00:00.000Z", "waitedMs": "2500"])
    }

    // Mutant: no clock on this macOS, which would silently drop `waitedMs` from every SOS.
    func testThisMacHasAClockThatSurvivesAChangedDate() throws {
        let first = try XCTUnwrap(SosMoment.now())
        let second = try XCTUnwrap(SosMoment.now())
        XCTAssertGreaterThanOrEqual(try XCTUnwrap(second.since(first)), 0)
        XCTAssertNil(second.since(SosMoment(ticks: 0, boot: "another start")))
    }

    // Mutant: a misspelt requirement. The listener would refuse the OSRA menu itself, and only on a signed Mac.
    func testThePeerRequirementIsOneMacOSUnderstands() {
        var requirement: SecRequirement?
        XCTAssertEqual(SecRequirementCreateWithString(SosLink.requirement(team: "ABCDE12345") as CFString, [], &requirement),
                       errSecSuccess)
    }
}
