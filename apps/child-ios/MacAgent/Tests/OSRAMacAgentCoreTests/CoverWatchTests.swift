import FamilyShieldAgent
import XCTest
@testable import OSRAMacAgentCore

/// The alert when the lock screen can't be shown. Each names its mutant.
final class CoverWatchTests: XCTestCase {
    private var clock = Date(timeIntervalSince1970: 1_798_804_800)
    private var cover: ScreenDesk.Cover? = ScreenDesk.Cover(episode: "lock:1", isShown: false)
    private var isChildOnScreen = true
    private var deviceId = "mac-1"
    private var moment: SosMoment? = SosMoment(ticks: 1000, boot: "a")
    private var outcome = SosRules.Outcome.delivered
    private var sent: [String] = []
    private var saved: CoverWatch.Count?
    private var savedAlerts: [CoverWatch.Alert] = []

    private func makeWatch(_ desk: ScreenDesk? = nil) -> CoverWatch {
        CoverWatch(CoverWatch.Environment(
            cover: { [unowned self] in desk == nil ? self.cover : await desk?.cover() }, isChildOnScreen: { [unowned self] in self.isChildOnScreen },
            identity: { [unowned self] in
                AgentIdentity(apiBaseURL: MacAgentServer.builtIn, deviceToken: "t", deviceId: self.deviceId,
                              childId: "child-1", familyId: "f", hmacSecret: "secret")
            },
            send: { [unowned self] alert, _ in
                self.sent.append(alert.episode)
                return self.outcome
            },
            load: { [unowned self] in self.saved }, save: { [unowned self] in self.saved = $0 },
            loadAlerts: { [unowned self] in self.savedAlerts }, saveAlerts: { [unowned self] in self.savedAlerts = $0 },
            now: { [unowned self] in self.clock },
            moment: { [unowned self] in self.moment }, log: { _ in }))
    }

    private func pass(_ seconds: Int, _ watch: CoverWatch, isShown: Bool = false) async {
        for _ in 0..<(seconds / 5) {
            clock += 5
            if let episode = cover?.episode { cover = ScreenDesk.Cover(episode: episode, isShown: isShown) }
            await watch.look()
        }
    }

    // Mutant: an alert at once, none, or one every two minutes; the report good again before the Lock is over.
    func testOneAlertAfterTwoMinutesForEachLock() async {
        let watch = makeWatch()
        await watch.look()
        await pass(115, watch)
        XCTAssertEqual(sent, [])
        await pass(5, watch)
        XCTAssertEqual(sent, ["lock:1"])
        await pass(600, watch)
        await pass(60, watch, isShown: true)
        XCTAssertEqual(sent, ["lock:1"])
        var hasFailed = await watch.hasFailed
        XCTAssertTrue(hasFailed)
        cover = ScreenDesk.Cover(episode: "bedtime:2027-01-01", isShown: true)
        await pass(5, watch, isShown: true)
        hasFailed = await watch.hasFailed
        XCTAssertFalse(hasFailed)
        await pass(125, watch)
        XCTAssertEqual(sent, ["lock:1", "bedtime:2027-01-01"])
    }

    // Mutant: the two minutes starting anew whenever the cover was there for a moment.
    func testTheTimeWithoutACoverAddsUp() async {
        let watch = makeWatch()
        await watch.look()
        for _ in 0..<9 {
            await pass(20, watch)
            await pass(5, watch, isShown: true)
        }
        XCTAssertEqual(sent, ["lock:1"])
    }

    // Mutant: the time forgotten by a restart, or taken into another Lock.
    func testTheTimeOutlivesARestart() async {
        let first = makeWatch()
        await first.look()
        await pass(100, first)
        let second = makeWatch()
        await second.look()
        await pass(15, second)
        XCTAssertEqual(sent, [])
        await pass(5, second)
        XCTAssertEqual(sent, ["lock:1"])
        cover = ScreenDesk.Cover(episode: "lock:2", isShown: false)
        let third = makeWatch()
        await third.look()
        await pass(100, third)
        XCTAssertEqual(sent, ["lock:1"])
    }

    // Mutant: the alert sent anew by every restart during the same Lock.
    func testARestartDoesNotRepeatTheAlert() async {
        let first = makeWatch()
        await first.look()
        await pass(120, first)
        XCTAssertEqual(sent, ["lock:1"])
        defer { MacAgentState.setCoverCount(nil) }
        MacAgentState.setCoverCount(saved)
        saved = MacAgentState.coverCount()
        let second = makeWatch()
        await pass(300, second)
        XCTAssertEqual(sent, ["lock:1"])
        let hasFailed = await second.hasFailed
        XCTAssertTrue(hasFailed, "the report still says so")
        cover = ScreenDesk.Cover(episode: "lock:2", isShown: false)
        await pass(125, second)
        XCTAssertEqual(sent, ["lock:1", "lock:2"])
    }

    // Mutant: a list that grows for as long as the Mac is offline, or one that keeps the oldest.
    func testOnlyTheNewestAlertsWait() async {
        outcome = .retry
        let watch = makeWatch()
        for night in 1...25 {
            cover = ScreenDesk.Cover(episode: "lock:\(night)", isShown: false)
            await pass(125, watch)
        }
        XCTAssertEqual(savedAlerts.map(\.episode), (6...25).map { "lock:\($0)" })
    }

    // Mutant: an alert for a covered screen, a parent at the screen, no Lock, or a Mac that slept.
    func testNoAlertWhenNothingIsMissing() async {
        let watch = makeWatch()
        await pass(600, watch, isShown: true)
        isChildOnScreen = false
        await pass(600, watch)
        isChildOnScreen = true
        await watch.look()
        clock += 8 * 3600
        await pass(60, watch)
        cover = nil
        await pass(600, watch)
        XCTAssertEqual(sent, [])
    }

    // Mutant: an alert lost without internet, repeated every five seconds, or sent for another family.
    func testAnAlertWaitsForTheInternetAndGoesOnce() async {
        let watch = makeWatch()
        outcome = .retry
        await watch.look()
        await pass(120, watch)
        cover = nil
        await pass(55, watch)
        XCTAssertEqual(sent.count, 1)
        outcome = .delivered
        await pass(300, watch)
        XCTAssertEqual(sent.count, 2)

        outcome = .retry
        cover = ScreenDesk.Cover(episode: "lock:2", isShown: false)
        await pass(125, watch)
        deviceId = "mac-2"
        await pass(300, watch)
        XCTAssertEqual(sent, ["lock:1", "lock:1", "lock:2"])
    }

    // Mutant: an alert kept only in memory, sent again after the server's answer, or replaced by the next Lock's.
    func testAWaitingAlertOutlivesARestart() async {
        let first = makeWatch()
        outcome = .retry
        await first.look()
        await pass(120, first)
        cover = ScreenDesk.Cover(episode: "lock:2", isShown: false)
        await pass(125, first)
        cover = nil
        sent = []
        outcome = .delivered
        await pass(300, makeWatch())
        XCTAssertEqual(sent, ["lock:1", "lock:2"])
        await pass(300, makeWatch())
        XCTAssertEqual(sent, ["lock:1", "lock:2"])
        XCTAssertEqual(savedAlerts, [])
    }

    // Mutant: a report that counts for ten seconds although its program is gone, or a menu that works taken for missing.
    func testAMenuCoversTheScreenOnlyWhileItRuns() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("osra-cover-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        for (every, isEnding, alerts) in [(10, true, 1), (2, false, 0)] {
            sent = []
            saved = nil
            var running: pid_t?
            let store = ScreenLockStore(url: folder.appendingPathComponent("screen-lock.json"))
            try store.write(ScreenLock(lockedAt: clock))
            let desk = ScreenDesk(ScreenDesk.Environment(
                isChild: { _ in true }, bedtime: { (nil, nil) }, store: store, isRunning: { $0 == running },
                now: { [unowned self] in self.clock }, calendar: { Calendar(identifier: .gregorian) }, sleep: { _ in },
                log: { _ in }))
            let watch = makeWatch(desk)
            for second in 0..<180 {
                if second % every == 0 {
                    running = isEnding ? pid_t(1000 + second) : 1000
                    _ = await desk.screen(of: 501, showing: .locked, pid: running ?? 0)
                } else if isEnding {
                    running = nil
                }
                await watch.look()
                clock += 1
            }
            XCTAssertEqual(sent.count, alerts, "a report every \(every) seconds")
        }
    }

    // Mutant: a type the server doesn't know, or a key that changes from try to try.
    func testTheAlertIsTheOneTheServerKnows() {
        let payload = CoverWatch.Alert(childId: "child-1", deviceId: "mac-1", episode: "lock:1").payload(moment: moment)
        XCTAssertEqual(payload["category"] as? String, "tamper")
        XCTAssertEqual((payload["metadata"] as? [String: String]), ["type": "lock_screen_missing"])
        XCTAssertEqual(payload["dedupeKey"] as? String, "lock_screen_missing:mac-1:lock:1")
    }

    // Mutant: no time at all, one from the last try, a guess after a restart of the Mac, or a second alert.
    func testAWaitingAlertSaysHowLongItWaited() async {
        func waited(_ ticks: TimeInterval, _ boot: String) -> String? {
            let payload = savedAlerts.first?.payload(moment: SosMoment(ticks: ticks, boot: boot))
            return (payload?["metadata"] as? [String: String])?["waitedMs"]
        }
        outcome = .retry
        let first = makeWatch()
        await first.look()
        await pass(120, first)
        XCTAssertEqual(waited(1000, "a"), "0")
        moment = SosMoment(ticks: 1500, boot: "a")
        await pass(120, first)
        await pass(10, makeWatch())
        XCTAssertEqual(savedAlerts.count, 1)
        XCTAssertEqual(waited(4600.5, "a"), "3600500")
        XCTAssertNil(waited(4600, "b"))
    }

    // Mutant: an alert that an older version stored lost with the update.
    func testAnAlertStoredWithoutATimeStillGoes() throws {
        let stored = Data(#"[{"childId":"child-1","deviceId":"mac-1","episode":"lock:1"}]"#.utf8)
        let alerts = try JSONDecoder().decode([CoverWatch.Alert].self, from: stored)
        XCTAssertEqual(alerts.first?.payload(moment: moment)["metadata"] as? [String: String], ["type": "lock_screen_missing"])
    }
}
