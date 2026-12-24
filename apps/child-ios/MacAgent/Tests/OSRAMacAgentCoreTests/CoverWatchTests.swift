import FamilyShieldAgent
import XCTest
@testable import OSRAMacAgentCore

/// The alert when the lock screen can't be shown. Each names its mutant.
final class CoverWatchTests: XCTestCase {
    private var clock = Date(timeIntervalSince1970: 1_798_804_800)
    private var cover: ScreenDesk.Cover? = ScreenDesk.Cover(episode: "lock:1", isShown: false)
    private var isChildOnScreen = true
    private var deviceId = "mac-1"
    private var outcome = SosRules.Outcome.delivered
    private var sent: [String] = []
    private var saved: CoverWatch.Count?

    private func makeWatch() -> CoverWatch {
        CoverWatch(CoverWatch.Environment(
            cover: { [unowned self] in self.cover }, isChildOnScreen: { [unowned self] in self.isChildOnScreen },
            identity: { [unowned self] in
                AgentIdentity(apiBaseURL: MacAgentServer.builtIn, deviceToken: "t", deviceId: self.deviceId,
                              childId: "child-1", familyId: "f", hmacSecret: "secret")
            },
            send: { [unowned self] alert, _ in
                self.sent.append(alert.episode)
                return self.outcome
            },
            load: { [unowned self] in self.saved }, save: { [unowned self] in self.saved = $0 },
            now: { [unowned self] in self.clock }, log: { _ in }))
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

    // Mutant: a type the server doesn't know, or a key that changes from try to try.
    func testTheAlertIsTheOneTheServerKnows() {
        let payload = CoverWatch.Alert(childId: "child-1", deviceId: "mac-1", episode: "lock:1").payload
        XCTAssertEqual(payload["category"] as? String, "tamper")
        XCTAssertEqual((payload["metadata"] as? [String: String]), ["type": "lock_screen_missing"])
        XCTAssertEqual(payload["dedupeKey"] as? String, "lock_screen_missing:mac-1:lock:1")
    }
}
