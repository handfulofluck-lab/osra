import FamilyShieldAgent
import OSRAMacMenuLink
import XCTest
@testable import OSRAMacAgentCore

/// Lock, Unlock and bedtime, with a stand-in for the menu. Each names its mutant.
final class ScreenDeskTests: XCTestCase {
    private static let child: UInt32 = 501
    private static let parent: UInt32 = 502

    private var directory: URL!
    private var store: ScreenLockStore!
    /// 1 January 2027, 12:00 UTC.
    private var clock = Date(timeIntervalSince1970: 1_798_804_800)
    private var bedtime: (start: String?, end: String?) = (nil, nil)
    private var endedMenu: pid_t?
    private var lines: [String] = []
    /// What happens around the daemon while it waits.
    private var meanwhile: () async -> Void = {}

    override func setUp() {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("osra-lock-\(UUID().uuidString)")
        store = ScreenLockStore(url: directory.appendingPathComponent("screen-lock.json"))
    }

    override func tearDown() {
        meanwhile = {}
        try? FileManager.default.removeItem(at: directory)
    }

    private func makeDesk() -> ScreenDesk {
        ScreenDesk(ScreenDesk.Environment(
            isChild: { $0 == Self.child }, bedtime: { [unowned self] in self.bedtime }, store: store,
            isRunning: { [unowned self] in $0 != self.endedMenu }, now: { [unowned self] in self.clock },
            calendar: {
                var calendar = Calendar(identifier: .gregorian)
                calendar.timeZone = TimeZone(identifier: "UTC")!
                return calendar
            },
            sleep: { [unowned self] seconds in
                self.clock += seconds
                await self.meanwhile()
            },
            log: { [unowned self] in self.lines.append($0) }))
    }

    /// A menu that does what it is told and reports it.
    private func obedientMenu(_ desk: ScreenDesk) {
        var showing = ScreenNotice.Reason.open
        meanwhile = { showing = await desk.screen(of: Self.child, showing: showing, pid: 7).reason }
    }

    // Mutant: acknowledging a Lock that only the daemon knows about.
    func testALockIsAppliedOnlyWhenTheScreenIsCovered() async {
        let desk = makeDesk()
        let alone = await desk.shield(.lock)
        XCTAssertEqual(alone, .pending)
        obedientMenu(desk)
        let covered = await desk.shield(.lock)
        XCTAssertEqual(covered, .applied)
        XCTAssertEqual(lines, ["event=lock_pending", "event=screen_locked", "event=lock_applied"])
    }

    // Mutant: a menu that says "open" although it was told to lock, read as locked.
    func testAMenuThatDoesNotCoverTheScreenConfirmsNothing() async {
        let desk = makeDesk()
        meanwhile = { _ = await desk.screen(of: Self.child, showing: .open, pid: 7) }
        let outcome = await desk.shield(.lock)
        XCTAssertEqual(outcome, .pending)
    }

    // Mutant: a Lock kept only in memory, or lifted by a restart of the daemon.
    func testALockSurvivesARestart() async throws {
        _ = await makeDesk().shield(.lock)
        let notice = await makeDesk().screen(of: Self.child, showing: .open, pid: 7)
        XCTAssertEqual(notice, ScreenNotice(.locked))
        let mode = try FileManager.default.attributesOfItem(atPath: store.url.path)[.posixPermissions] as? NSNumber
        XCTAssertEqual(mode?.intValue, 0o600)
    }

    // Mutant: covering the parent's account, or taking its report as the child's.
    func testTheParentsAccountIsNeverCovered() async {
        let desk = makeDesk()
        meanwhile = { _ = await desk.screen(of: Self.parent, showing: .locked, pid: 7) }
        let outcome = await desk.shield(.lock)
        XCTAssertEqual(outcome, .pending)
        let notice = await desk.screen(of: Self.parent, showing: .open, pid: 7)
        XCTAssertEqual(notice, .open)
    }

    // Mutant: a missing cover taken for one that is there; or a bedtime that becomes another one at midnight.
    func testTheCoverIsWhatTheMenuLastSaid() async {
        let desk = makeDesk()
        var cover = await desk.cover()
        XCTAssertNil(cover)
        bedtime = ("21:00", "07:00")
        clock += 10 * 3600
        cover = await desk.cover()
        XCTAssertEqual(cover, ScreenDesk.Cover(episode: "bedtime:2027-1-1", isShown: false))
        _ = await desk.screen(of: Self.child, showing: .bedtime, pid: 7)
        clock += 5
        cover = await desk.cover()
        XCTAssertEqual(cover?.isShown, true)
        clock += 4 * 3600
        cover = await desk.cover()
        XCTAssertEqual(cover, ScreenDesk.Cover(episode: "bedtime:2027-1-1", isShown: false), "02:00, and no word since")
        _ = await desk.shield(.lock)
        cover = await desk.cover()
        XCTAssertEqual(cover?.episode.hasPrefix("lock:"), true)
    }

    // Mutant: a cover that outlives the program that drew it, or a Lock confirmed by a report from such a program.
    func testACoverGoesWithItsMenu() async {
        let desk = makeDesk()
        obedientMenu(desk)
        _ = await desk.shield(.lock)
        var cover = await desk.cover()
        XCTAssertEqual(cover?.isShown, true)
        endedMenu = 7
        cover = await desk.cover()
        XCTAssertEqual(cover?.isShown, false)
        clock += 60
        let outcome = await desk.shield(.lock)
        XCTAssertEqual(outcome, .pending)
    }

    // Mutant: a Lock without an end.
    func testALockEndsByItselfAfterADay() async {
        let desk = makeDesk()
        obedientMenu(desk)
        _ = await desk.shield(.lock)
        clock += ShieldSet.failsafeSeconds
        let notice = await desk.screen(of: Self.child, showing: .locked, pid: 7)
        XCTAssertEqual(notice, .open)
        XCTAssertNil(store.read())
    }

    // Mutant: a Lock taken while the clock was ahead, lasting longer than a day after the clock is put right.
    func testALockFromAClockThatWasAheadStillEndsAfterADay() async {
        let desk = makeDesk()
        obedientMenu(desk)
        clock += 90 * 86_400
        _ = await desk.shield(.lock)
        clock -= 90 * 86_400
        let corrected = await desk.screen(of: Self.child, showing: .locked, pid: 7)
        XCTAssertEqual(corrected, ScreenNotice(.locked))
        XCTAssertEqual(store.read(), ScreenLock(lockedAt: clock, confirmed: true))
        clock += ShieldSet.failsafeSeconds
        let nextDay = await desk.screen(of: Self.child, showing: .locked, pid: 7)
        XCTAssertEqual(nextDay, .open)
    }

    // Mutant: the server's repeated offer of one command moving the end, or a new Lock not moving it.
    func testOnlyANewLockMovesTheEnd() async {
        let desk = makeDesk()
        let first = clock
        _ = await desk.shield(.lock)
        clock += 120
        _ = await desk.shield(.lock)
        XCTAssertEqual(store.read()?.lockedAt, first)
        obedientMenu(desk)
        _ = await desk.shield(.lock)
        clock += 3600
        let second = clock
        _ = await desk.shield(.lock)
        XCTAssertEqual(store.read()?.lockedAt, second)
    }

    // Mutant: "unlocked" while the child still sees the lock; or an Unlock refused because no menu runs.
    func testAnUnlockIsDoneWhenTheScreenIsFree() async {
        let desk = makeDesk()
        obedientMenu(desk)
        _ = await desk.shield(.lock)
        meanwhile = { _ = await desk.screen(of: Self.child, showing: .locked, pid: 7) }
        let stuck = await desk.unshield(.lock)
        XCTAssertEqual(stuck, .pending)
        meanwhile = {}
        clock += 60
        let nobody = await desk.unshield(.lock)
        XCTAssertEqual(nobody, .cleared)
        XCTAssertNil(store.read())
    }

    // Mutant: a broken file locking a child out.
    func testAnUnreadableLockIsNoLock() async throws {
        try PrivateFile.write(Data("{".utf8), to: store.url)
        let notice = await makeDesk().screen(of: Self.child, showing: .open, pid: 7)
        XCTAssertEqual(notice, .open)
    }

    // Mutant: a bedtime that ends at midnight, starts late, or runs on after its end.
    func testBedtimeCoversItsHoursAcrossMidnight() async {
        bedtime = ("21:00", "07:00")
        let desk = makeDesk()
        let noon = clock
        for (hours, covered) in [(0.0, false), (8.99, false), (9.0, true), (13.0, true), (18.99, true), (19.0, false)] {
            clock = noon + hours * 3600
            let notice = await desk.screen(of: Self.child, showing: .open, pid: 7)
            XCTAssertEqual(notice, covered ? ScreenNotice(.bedtime, until: "07:00") : .open, "\(hours) h after noon")
        }
    }

    // Mutant: a bedtime the parent switched off (blank times), or equal times, covering the whole day.
    func testNoBedtimeCoversNothing() async {
        let desk = makeDesk()
        for times in [("", ""), ("08:00", "08:00"), ("25:00", "07:00")] {
            bedtime = (times.0, times.1)
            let notice = await desk.screen(of: Self.child, showing: .open, pid: 7)
            XCTAssertEqual(notice, .open, "\(times)")
        }
    }

    // Mutant: the bedtime replacing a Lock, so that the morning lifts it.
    func testALockOutlastsTheBedtime() async {
        bedtime = ("11:00", "13:00")
        let desk = makeDesk()
        _ = await desk.shield(.lock)
        let notice = await desk.screen(of: Self.child, showing: .bedtime, pid: 7)
        XCTAssertEqual(notice, ScreenNotice(.locked))
    }

    // Mutant: Lock sent to the filter, or Pause internet to the screen.
    func testEachCommandReachesItsOwnPart() async {
        struct Fixed: DeviceShielding {
            let name: String
            func shield(_ set: ShieldSet, blockAllWebContent: Bool) async -> ShieldOutcome { .failed(name) }
            func unshield(_ set: ShieldSet) async -> ShieldOutcome { .failed(name) }
        }
        let shield = MacShield(screen: Fixed(name: "screen"), internet: Fixed(name: "internet"))
        let answers = [await shield.shield(.lock), await shield.unshield(.lock),
                       await shield.shield(.internet), await shield.unshield(.internet)]
        XCTAssertEqual(answers, [.failed("screen"), .failed("screen"), .failed("internet"), .failed("internet")])
    }

    // Mutant: the menu, and its SOS, taken from a child whose account was never named or cannot be looked up.
    func testOnlyAKnownOtherAccountIsAnother() {
        XCTAssertTrue(ChildAccount.isAnother(user: getuid(), named: "root"))
        XCTAssertFalse(ChildAccount.isAnother(user: getuid(), named: NSUserName()))
        XCTAssertFalse(ChildAccount.isAnother(user: getuid(), named: nil))
        XCTAssertFalse(ChildAccount.isAnother(user: getuid(), named: "no-such-account-osra"))
    }

    // Mutant: an administrator covered when the parent named no account, or a named child left out.
    func testWhoseAccountTheRulesApplyTo() {
        XCTAssertFalse(ChildAccount.isChild(user: 0, named: nil), "root is an administrator")
        XCTAssertTrue(ChildAccount.isChild(user: getuid(), named: NSUserName()))
        XCTAssertFalse(ChildAccount.isChild(user: getuid(), named: "root"))
        XCTAssertFalse(ChildAccount.isChild(user: getuid(), named: "no-such-account-osra"))
    }
}
