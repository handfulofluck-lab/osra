import XCTest
@testable import FamilyShieldAgent

/// #2024: the parent PIN ends a Lock without internet. The stores are fakes; the real shields need a real iPhone.
final class PinUnlockTests: XCTestCase {
    private var shielded: Set<String> = []
    private var bedtimeRefuses = false
    private var calendar = Calendar(identifier: .gregorian)
    private let platformIsShielded = PinUnlock.isShielded
    private let platformClearBedtime = PinUnlock.clearBedtime
    private let defaults = UserDefaults(suiteName: AgentIdentityStore.suiteName)!
    private let every: Set<String> = ["osraLock", "osraPauseInternet", "bedtime.bedtime"]

    override func setUp() {
        super.setUp()
        calendar.timeZone = TimeZone(identifier: "Asia/Dubai")!
        AgentIdentityStore.secrets = InMemorySecretStore()
        RuleStore.clear()
        defaults.set("21:30", forKey: "rules.bedtimeStart")
        defaults.set("06:45", forKey: "rules.bedtimeEnd")
        PinUnlock.isShielded = { [unowned self] in shielded.contains($0) }
        PinUnlock.clearBedtime = { [unowned self] in if !bedtimeRefuses { shielded.remove("bedtime.bedtime") } }
    }

    override func tearDown() {
        PinUnlock.isShielded = platformIsShielded
        PinUnlock.clearBedtime = platformClearBedtime
        RuleStore.clear()
        super.tearDown()
    }

    private func at(_ day: Int, _ hour: Int, _ minute: Int = 0) -> Date {
        calendar.date(from: DateComponents(year: 2027, month: 1, day: day, hour: hour, minute: minute))!
    }

    private func bedtimePolicy(_ now: Date) -> ShieldPolicy {
        ShieldPolicy.current(activity: "bedtime.bedtime", weekday: 1, now: now)
    }

    /// Mutant: offer it always -> a button that ends nothing, or a gate without a PIN behind it.
    func testTheButtonNeedsAPinAndSomethingToEnd() {
        shielded = every
        XCTAssertFalse(PinUnlock.isOffered, "no PIN set")
        XCTAssertTrue(ParentPinStore.set("4729"))
        for name in every {
            shielded = [name]
            XCTAssertTrue(PinUnlock.isOffered, name)
        }
        shielded = ["parentRules", "appGroups", "routine.0"]
        XCTAssertFalse(PinUnlock.isOffered, "limits and blocked apps are not what the PIN ends")
    }

    func testItClearsOnlyWhatIsOn() async {
        shielded = ["osraPauseInternet"]
        let shield = FakeShield(outcomes: [.cleared])
        let done = await PinUnlock.unlock(shield: shield, now: at(5, 22), calendar: calendar)
        XCTAssertTrue(done)
        XCTAssertEqual(shield.calls, ["unshield internet"])
        XCTAssertNotEqual(bedtimePolicy(at(5, 22, 5)), .none, "no bedtime was on, so none is skipped")
    }

    /// Mutant: clear the store without remembering it -> the next rule sync starts the bedtime again.
    func testTheBedtimeStaysAwayThisNightOnly() async {
        shielded = every
        let done = await PinUnlock.unlock(shield: FakeShield(outcomes: [.cleared, .cleared]), now: at(5, 23), calendar: calendar)
        XCTAssertTrue(done)
        XCTAssertFalse(shielded.contains("bedtime.bedtime"))
        XCTAssertEqual(bedtimePolicy(at(5, 23, 1)), .none)
        XCTAssertEqual(bedtimePolicy(at(6, 6, 44)), .none)
        XCTAssertNotEqual(bedtimePolicy(at(6, 6, 45)), .none)
        XCTAssertNotEqual(bedtimePolicy(at(6, 21, 30)), .none, "the next night is a bedtime again")
        XCTAssertNotEqual(bedtimePolicy(at(4, 22)), .none, "a date set back does not stretch it")
        RuleStore.clear()
        XCTAssertNotEqual(bedtimePolicy(at(5, 23, 1)), .none, "a new pairing starts with its own bedtime")
    }

    func testAfterMidnightItEndsTheSameMorning() async {
        shielded = ["bedtime.bedtime"]
        _ = await PinUnlock.unlock(shield: FakeShield(outcomes: []), now: at(6, 1), calendar: calendar)
        XCTAssertEqual(bedtimePolicy(at(6, 3)), .none)
        XCTAssertNotEqual(bedtimePolicy(at(6, 7)), .none)
    }

    /// The PIN screen stays open then, instead of saying that the phone is free.
    func testAShieldThatStaysIsNotASuccess() async {
        shielded = ["osraLock"]
        let lock = await PinUnlock.unlock(shield: FakeShield(outcomes: [.failed("shield_still_applied")]), now: at(5, 12), calendar: calendar)
        XCTAssertFalse(lock)
        shielded = ["bedtime.bedtime"]
        bedtimeRefuses = true
        let bedtime = await PinUnlock.unlock(shield: FakeShield(outcomes: []), now: at(5, 23), calendar: calendar)
        XCTAssertFalse(bedtime)
    }
}
