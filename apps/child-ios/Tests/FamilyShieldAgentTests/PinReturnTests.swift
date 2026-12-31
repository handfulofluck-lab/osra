import XCTest
@testable import FamilyShieldAgent

/// #2248: what the parent PIN ended for a time comes back by itself. Screen Time is a fake here; that iOS really
/// starts the extension, and what a restart does to its schedule, needs a real iPhone.
final class PinReturnTests: XCTestCase {
    private var shielded: [String: ShieldParts] = [:]
    private var ends: [ShieldSet: Date] = [:]
    private var schedules: [String: DateInterval] = [:]
    private var refusesSchedule = false
    private var refusedSchedule: String?
    private var refusesShield = false
    private var refusedShield: ShieldSet?
    private var refusesFreshEnd = false
    private var freshEnds: [ShieldSet] = []
    private var freshLocks = 0
    private var calendar = Calendar(identifier: .gregorian)
    private let platformParts = PinUnlock.parts
    private let platformClearWindow = PinUnlock.clearWindow
    private let defaults = UserDefaults(suiteName: AgentIdentityStore.suiteName)!
    private let bedtime = "bedtime.bedtime"
    private let id = UUID()
    private let tap = SosClock(ticks: 1000, bootedAt: 5000)

    override func setUp() {
        super.setUp()
        calendar.timeZone = TimeZone(identifier: "Asia/Dubai")!
        AgentIdentityStore.secrets = InMemorySecretStore()
        AgentIdentityStore.clear()
        StubProtocol.reset()
        XCTAssertTrue(AgentIdentityStore.save(AgentIdentity(
            apiBaseURL: URL(string: "https://api.example.invalid")!, deviceToken: "device-jwt", deviceId: "dev-1",
            childId: "child-1", familyId: "fam-1", hmacSecret: "hmac")))
        defaults.set("21:30", forKey: "rules.bedtimeStart")
        defaults.set("06:45", forKey: "rules.bedtimeEnd")
        PinUnlock.parts = { [unowned self] in shielded[$0] ?? [] }
        PinUnlock.clearWindow = { [unowned self] in shielded[$0] = nil }
        var platform = PinReturn.Platform()
        platform.end = { [unowned self] name in ShieldSet(rawValue: name).map { ends[$0] } ?? schedules[name]?.end }
        platform.freshEnd = { [unowned self] in
            guard !refusesFreshEnd else { return false }
            freshEnds.append($0)
            return true
        }
        platform.schedule = { [unowned self] name, from, to in
            guard !refusesSchedule, name != refusedSchedule else { return false }
            schedules[name] = DateInterval(start: from, end: to)
            return true
        }
        platform.unschedule = { [unowned self] names in names.forEach { schedules[$0] = nil } }
        platform.shield = { [unowned self] set, allWeb in
            guard !refusesShield, set != refusedShield else { return false }
            shielded[set.rawValue] = allWeb ? [.apps, .websites, .webFilter] : [.apps, .websites]
            return true
        }
        platform.freshLock = { [unowned self] in freshLocks += 1; return true }
        platform.startWindow = { [unowned self] name, _ in shielded[name] = [.apps, .websites]; return true }
        platform.clear = { [unowned self] in shielded[$0.rawValue] = nil }
        PinReturn.platform = platform
    }

    override func tearDown() {
        AgentIdentityStore.clear()
        PinReturn.platform = PinReturn.Platform()
        PinUnlock.parts = platformParts
        PinUnlock.clearWindow = platformClearWindow
        PinReports.holdsUnlocks = false
        StubProtocol.reset()
        super.tearDown()
    }

    /// Clears the fake stores as the real one does.
    private final class StoreShield: DeviceShielding, @unchecked Sendable {
        let clear: (ShieldSet) -> ShieldOutcome
        let apply: (ShieldSet) -> Void
        init(clear: @escaping (ShieldSet) -> ShieldOutcome, apply: @escaping (ShieldSet) -> Void) {
            self.clear = clear
            self.apply = apply
        }
        func shield(_ set: ShieldSet, blockAllWebContent: Bool) async -> ShieldOutcome { apply(set); return .applied }
        func unshield(_ set: ShieldSet) async -> ShieldOutcome { clear(set) }
    }

    private var shield: StoreShield {
        StoreShield(clear: { [unowned self] in shielded[$0.rawValue] = nil; return .cleared },
                    apply: { [unowned self] in shielded[$0.rawValue] = [.apps, .websites] })
    }

    private func at(_ day: Int, _ hour: Int, _ minute: Int = 0) -> Date {
        calendar.date(from: DateComponents(year: 2027, month: 1, day: day, hour: hour, minute: minute))!
    }

    /// The running clock `minutes` after the tap.
    private func clock(_ minutes: Double) -> SosClock { SosClock(ticks: 1000 + minutes * 60, bootedAt: 5000) }

    private func lock(until end: Date, _ parts: ShieldParts = [.apps, .websites]) {
        shielded["osraLock"] = parts
        ends[.lock] = end
    }

    @discardableResult
    private func open(_ minutes: Int?, at now: Date) async -> PinUnlock.Result {
        await PinUnlock.unlock(for: minutes, id: id, shield: shield, now: now, clock: tap, calendar: calendar)
    }

    private func check(_ now: Date, _ clock: SosClock?) { PinReturn.check(now: now, clock: clock, calendar: calendar) }

    /// Mutant: start a new 24 hours at the return -> the PIN makes a Lock longer.
    func testALockComesBackAndEndsWhenItWouldHaveEnded() async {
        lock(until: at(6, 12))
        let result = await open(15, at: at(5, 16))
        XCTAssertEqual(result, .open)
        XCTAssertNil(shielded["osraLock"])
        XCTAssertEqual(schedules, ["osraReturn.osraLock": DateInterval(start: at(5, 16, 15), end: at(6, 12))])
        check(at(5, 16, 14), clock(14.9))
        XCTAssertNil(shielded["osraLock"], "the time is not over")
        XCTAssertTrue(PinReturn.intervalStarted("osraReturn.osraLock", now: at(5, 16, 15), clock: clock(15), calendar: calendar))
        XCTAssertEqual(shielded["osraLock"], [.apps, .websites], "a Lock stays a Lock")
        XCTAssertTrue(PinReturn.intervalEnded("osraReturn.osraLock", now: at(6, 12), clock: clock(1200), calendar: calendar))
        XCTAssertNil(shielded["osraLock"])
        XCTAssertNil(PinReturn.load())
        XCTAssertEqual(PinReports.load().compactMap(\.locked), [true], "told once")
    }

    func testEverythingThePinEndedComesBackWithItsWebFilter() async {
        lock(until: at(6, 20), [.apps, .websites, .webFilter])
        shielded["osraPauseInternet"] = [.apps, .websites, .webFilter]
        ends[.internet] = at(6, 21)
        shielded[bedtime] = .apps
        await open(60, at: at(5, 22))
        XCTAssertTrue(shielded.isEmpty)
        XCTAssertEqual(ShieldPolicy.current(activity: bedtime, weekday: 1, now: at(5, 22, 59)), .none)
        XCTAssertEqual(schedules.count, 3)
        // Any one of the three schedules brings all back.
        XCTAssertTrue(PinReturn.intervalStarted("osraReturn.bedtime.bedtime", now: at(5, 23), clock: clock(60), calendar: calendar))
        XCTAssertEqual(Set(shielded.keys), ["osraLock", "osraPauseInternet", bedtime])
        XCTAssertEqual(shielded["osraLock"]?.contains(.webFilter), true)
        XCTAssertNotEqual(ShieldPolicy.current(activity: bedtime, weekday: 1, now: at(5, 23)), .none)
    }

    /// Mutant: offer every time always -> iOS refuses the schedule, or the parent waits for a Lock that never comes.
    func testOnlyTimesAfterWhichSomethingCanComeBackAreOffered() {
        func choices(_ now: Date) -> [OpenLength] { PinReturn.choices(now: now, calendar: calendar) }
        XCTAssertEqual(choices(at(5, 12)), [.untilLocked], "nothing is on")
        lock(until: at(5, 14))
        XCTAssertEqual(choices(at(5, 12)), [.quarterHour, .hour, .untilLocked], "the open end is last")
        XCTAssertEqual(choices(at(5, 12, 45)), [.quarterHour, .hour, .untilLocked])
        XCTAssertEqual(choices(at(5, 12, 46)), [.quarterHour, .untilLocked])
        XCTAssertEqual(choices(at(5, 13, 31)), [.untilLocked])
        ends[.lock] = nil
        XCTAssertEqual(choices(at(5, 12)), [.untilLocked], "no known end")
        shielded = [bedtime: .apps]
        XCTAssertEqual(choices(at(6, 6)), [.quarterHour, .untilLocked], "the bedtime is over at 06:45")
    }

    func testABedtimeThatIsOverDoesNotComeBack() async {
        lock(until: at(6, 12))
        shielded[bedtime] = .apps
        await open(60, at: at(6, 6))
        XCTAssertEqual(Array(schedules.keys), ["osraReturn.osraLock"])
        check(at(6, 7), clock(60))
        XCTAssertEqual(Array(shielded.keys), ["osraLock"])
    }

    /// Mutant: trust the date -> a date set back keeps the phone open. A restart looks the same and counts as over.
    func testAChangedDateARestartOrAnUnreadableTimeEndIt() async {
        let ends: [(String, SosClock?)] = [("date set back", SosClock(ticks: 1060, bootedAt: -80_000)),
                                           ("restart", SosClock(ticks: 30, bootedAt: 6500)), ("no clock", nil)]
        for (name, later) in ends {
            lock(until: at(6, 12))
            await open(60, at: at(5, 16))
            check(at(5, 16, 1), clock(1))
            XCTAssertNil(shielded["osraLock"], name)
            check(at(5, 16, 1), later)
            XCTAssertNotNil(shielded["osraLock"], name)
            PinReturn.clear()
        }
        // Set back by an hour while the app was closed: the running clock still counts.
        lock(until: at(6, 12))
        await open(15, at: at(5, 16))
        check(at(5, 15, 20), clock(20))
        XCTAssertNotNil(shielded["osraLock"])
        PinReturn.clear()
        defaults.set(Data("?".utf8), forKey: "pin.return")
        check(at(5, 16), clock(1))
        XCTAssertEqual(freshLocks, 1)
        XCTAssertNil(defaults.data(forKey: "pin.return"))
    }

    /// Mutant: open first -> a phone that is open and never locks again although the parent chose 15 minutes.
    func testWithoutAScheduleThePhoneStaysLocked() async {
        lock(until: at(6, 12))
        refusesSchedule = true
        let refused = await open(15, at: at(5, 16))
        XCTAssertEqual(refused, .refused)
        XCTAssertNotNil(shielded["osraLock"])
        XCTAssertNil(PinReturn.load())
        let untilLocked = await open(nil, at: at(5, 16))
        XCTAssertEqual(untilLocked, .open)
        XCTAssertNil(PinReturn.load())
    }

    /// Mutant: stop the refused schedules only -> the first return is gone with them, because the names are the same.
    func testASecondChoiceThatIsRefusedKeepsTheFirstReturn() async {
        lock(until: at(6, 12))
        await open(15, at: at(5, 21, 20))
        shielded[bedtime] = .apps
        refusedSchedule = "osraReturn.bedtime.bedtime"
        let second = await PinUnlock.unlock(for: 60, id: UUID(), shield: shield, now: at(5, 21, 30), clock: clock(10),
                                            calendar: calendar)
        XCTAssertEqual(second, .refused)
        XCTAssertEqual(PinReturn.load()?.minutes, 15)
        XCTAssertEqual(schedules, ["osraReturn.osraLock": DateInterval(start: at(5, 21, 35), end: at(6, 12))])
        XCTAssertNil(shielded["osraLock"])
        // Not even the first one is taken again: locked at once, and the Lock keeps its end.
        refusesSchedule = true
        let third = await PinUnlock.unlock(for: 60, id: UUID(), shield: shield, now: at(5, 21, 31), clock: clock(11),
                                           calendar: calendar)
        XCTAssertEqual(third, .refused)
        XCTAssertNotNil(shielded["osraLock"])
        XCTAssertEqual(PinReports.load().compactMap(\.locked), [true])
        check(at(6, 11, 59), clock(870))
        XCTAssertNotNil(shielded["osraLock"])
        check(at(6, 12), clock(871))
        XCTAssertNil(shielded["osraLock"])
    }

    /// Mutant: skip whatever runs -> the next rule sync opens the single apps too.
    func testARoutineForSingleAppsIsNeverSkipped() async {
        store([routine("08:00", "15:00"), routine("09:00", "18:00", allowed: [], blocked: ["com.example.game"])])
        shielded["routine.0"] = [.apps, .websites]
        await open(15, at: at(5, 10))
        XCTAssertTrue(isSkipped("routine.0", at(5, 10, 5)))
        XCTAssertFalse(isSkipped("routine.1", at(5, 10, 5)))
        XCTAssertEqual(schedules, ["osraReturn.routines": DateInterval(start: at(5, 10, 15), end: at(5, 15))])
        check(at(5, 10, 15), clock(15))
        XCTAssertEqual(Array(shielded.keys), ["routine.0"])
    }

    func testAShieldThatDoesNotComeBackIsTriedAgain() async {
        lock(until: at(6, 12))
        await open(15, at: at(5, 16))
        refusesShield = true
        check(at(5, 16, 15), clock(15))
        XCTAssertTrue(PinReports.load().isEmpty, "never told as locked")
        refusesShield = false
        check(at(5, 16, 16), clock(16))
        XCTAssertNotNil(shielded["osraLock"])
        XCTAssertEqual(PinReports.load().compactMap(\.locked), [true])
    }

    /// The phone was off until after the end.
    func testALockThatWouldBeOverStaysAwayAndTheServerHearsIt() async {
        lock(until: at(5, 18))
        await open(15, at: at(5, 16))
        check(at(5, 19), nil)
        XCTAssertTrue(shielded.isEmpty)
        XCTAssertNil(PinReturn.load())
        XCTAssertEqual(PinReports.load().compactMap(\.locked), [false])
    }

    // MARK: - The parent's last word

    private func drain(_ type: String) async {
        StubProtocol.reset()
        StubProtocol.responder = { request in
            guard request.url?.path.hasSuffix("/commands") == true else { return (200, Data("{}".utf8)) }
            return (200, Data(#"[{"id":"c1","type":"\#(type)"}]"#.utf8))
        }
        _ = await CommandDrainer.drainNow(client: CommandClient(session: StubProtocol.session), shield: shield) {
            .failed("not used")
        }
    }

    /// The real clock, because the drain reads it.
    private func openNow(_ minutes: Int) async {
        lock(until: Date().addingTimeInterval(80_000))
        shielded["osraPauseInternet"] = [.apps, .websites, .webFilter]
        ends[.internet] = Date().addingTimeInterval(80_000)
        let result = await PinUnlock.unlock(for: minutes, id: id, shield: shield)
        XCTAssertEqual(result, .open)
        XCTAssertEqual(schedules.count, 2)
    }

    /// Mutant: forget the timer on a command -> the phone closes after a parent opened it, or a new Lock ends early.
    func testUnlockAndANewLockDeleteTheTimer() async {
        for type in ["unlock", "resume", "lock", "pause"] {
            await openNow(15)
            await drain(type)
            XCTAssertNil(PinReturn.load(), type)
            XCTAssertTrue(schedules.isEmpty, type)
            XCTAssertEqual(shielded["osraLock"] != nil, ["lock", "pause"].contains(type), type)
            // iOS may still call the extension for a schedule that was stopped.
            XCTAssertTrue(PinReturn.intervalEnded("osraReturn.osraLock"))
            XCTAssertEqual(shielded["osraLock"] != nil, ["lock", "pause"].contains(type), type)
            shielded = [:]
        }
        XCTAssertTrue(PinReports.load().isEmpty, "the server knows it from the command")
    }

    func testACommandForTheInternetLeavesTheTimerForTheRest() async {
        for type in ["resume_internet", "pause_internet"] {
            await openNow(15)
            await drain(type)
            XCTAssertEqual(PinReturn.load()?.items.map(\.name), ["osraLock"], type)
            XCTAssertEqual(Array(schedules.keys), ["osraReturn.osraLock"], type)
            shielded = [:]
            PinReturn.clear()
        }
    }

    /// Codex on #2084. Mutant: forget everything on a command for the Lock -> a paused internet that is back has no end.
    func testACommandForTheLockLeavesAPausedInternetThatIsBackItsEnd() async throws {
        let internet = "osraReturn.osraPauseInternet"
        for type in ["unlock", "resume", "lock", "pause"] {
            for (lockIsBack, callbackComes) in [(true, true), (true, false), (false, true), (false, false)] {
                let name = "\(type), Lock back \(lockIsBack), callback \(callbackComes)"
                await openNow(15)
                let end = try XCTUnwrap(ends[.internet])
                refusedShield = lockIsBack ? nil : .lock
                PinReturn.check(clock: nil)
                XCTAssertEqual(shielded["osraLock"] != nil, lockIsBack, name)
                XCTAssertNotNil(shielded["osraPauseInternet"], name)
                refusedShield = nil
                await drain(type)
                let isLocked = ["lock", "pause"].contains(type)
                XCTAssertEqual(shielded["osraLock"] != nil, isLocked, name)
                XCTAssertEqual(PinReturn.load()?.items.map(\.name), ["osraPauseInternet"], name)
                XCTAssertEqual(schedules.mapValues(\.end), [internet: end], name)
                // The end of the old Lock may still be called, and nothing brings that Lock back.
                XCTAssertTrue(PinReturn.intervalEnded("osraReturn.osraLock", now: end.addingTimeInterval(-120)), name)
                XCTAssertEqual(shielded["osraLock"] != nil, isLocked, name)
                XCTAssertNotNil(shielded["osraPauseInternet"], name)
                if callbackComes {
                    XCTAssertTrue(PinReturn.intervalEnded(internet, now: end), name)
                } else {
                    PinReturn.check(now: end, clock: nil)
                }
                XCTAssertNil(shielded["osraPauseInternet"], name)
                XCTAssertEqual(shielded["osraLock"] != nil, isLocked, name)
                XCTAssertNil(PinReturn.load(), name)
                XCTAssertTrue(schedules.isEmpty, name)
                shielded = [:]
            }
        }
    }

    /// Mutant: list only what is noted as back -> the app is stopped right after the shield and its end is lost.
    func testAPausedInternetThatIsOnButNotNotedKeepsItsEnd() async {
        await openNow(15)
        shielded["osraPauseInternet"] = [.apps, .websites, .webFilter]
        await drain("unlock")
        XCTAssertEqual(PinReturn.load()?.items.map(\.name), ["osraPauseInternet"])
        XCTAssertEqual(Array(schedules.keys), ["osraReturn.osraPauseInternet"])
        PinReturn.check(now: ends[.internet]!, clock: nil)
        XCTAssertNil(shielded["osraPauseInternet"])
        XCTAssertNil(PinReturn.load())
    }

    /// Mutant: keep the old end after a new Pause internet -> it lifts the new one early.
    func testTheOldEndNeverLiftsANewPausedInternet() async {
        for first in [nil, "unlock"] {
            await openNow(15)
            PinReturn.check(clock: nil)
            if let first { await drain(first) }
            await drain("pause_internet")
            XCTAssertNil(schedules["osraReturn.osraPauseInternet"])
            XCTAssertTrue(PinReturn.intervalEnded("osraReturn.osraPauseInternet", now: ends[.internet]!))
            PinReturn.check(now: ends[.internet]!, clock: nil)
            XCTAssertNotNil(shielded["osraPauseInternet"], first ?? "no command before")
            shielded = [:]
            PinReturn.clear()
        }
    }

    /// Mutant: look at the ends only when everything is back -> a Lock that iOS refuses holds the internet back too.
    func testAPausedInternetEndsAlsoWhileTheLockIsRefused() async {
        await openNow(15)
        refusedShield = .lock
        PinReturn.check(clock: nil)
        XCTAssertNotNil(shielded["osraPauseInternet"])
        PinReturn.check(now: ends[.internet]!, clock: nil)
        XCTAssertNil(shielded["osraPauseInternet"])
    }

    /// Mutant: only a new Lock for a time nobody can read -> a paused internet that is back has no end.
    func testAPausedInternetGetsAnEndWhenTheTimeCannotBeRead() {
        let paused: ShieldParts = [.apps, .websites, .webFilter]
        let ways: [(String, () -> Void)] = [("check", { PinReturn.check() }), ("unlock", { PinReturn.parentUnlocked() }),
                                            ("lock", { PinReturn.parentLocked() })]
        for (name, act) in ways {
            for refused in [false, true] {
                shielded["osraPauseInternet"] = paused
                freshEnds = []
                refusesFreshEnd = refused
                defaults.set(Data("?".utf8), forKey: "pin.return")
                act()
                XCTAssertEqual(freshEnds, refused ? [] : [.internet], name)
                XCTAssertEqual(shielded["osraPauseInternet"], refused ? nil : paused, name)
                XCTAssertNil(defaults.data(forKey: "pin.return"), name)
            }
        }
        shielded["osraPauseInternet"] = paused
        freshEnds = []
        refusesFreshEnd = false
        PinReturn.parentUnlocked()
        XCTAssertTrue(freshEnds.isEmpty, "without a PIN time it has its own 24 hours")
    }

    /// Ahmed on #2084. Mutant: lift on every call -> the end of a replaced schedule opens a Lock that is back.
    func testAnEndThatIOSReportsTooEarlyLeavesTheLockOn() async {
        let lockReturn = "osraReturn.osraLock"
        lock(until: at(6, 12))
        await open(15, at: at(5, 16))
        check(at(5, 16, 15), clock(15))
        let planned = schedules
        XCTAssertTrue(PinReturn.intervalEnded(lockReturn, now: at(5, 17), clock: clock(60), calendar: calendar))
        XCTAssertNotNil(shielded["osraLock"])
        XCTAssertEqual(schedules, planned, "a schedule that is right is not replaced")
        // After a flight the same wall clock time is another moment.
        schedules[lockReturn] = DateInterval(start: at(5, 16, 15), end: at(6, 9))
        XCTAssertTrue(PinReturn.intervalEnded(lockReturn, now: at(6, 9), clock: clock(1020), calendar: calendar))
        XCTAssertNotNil(shielded["osraLock"])
        XCTAssertEqual(schedules, [lockReturn: DateInterval(start: at(6, 9), end: at(6, 12))])
        // Without a schedule nothing would lift it.
        schedules[lockReturn] = nil
        refusesSchedule = true
        XCTAssertTrue(PinReturn.intervalEnded(lockReturn, now: at(6, 10), clock: clock(1080), calendar: calendar))
        XCTAssertNil(shielded["osraLock"])
        XCTAssertNil(PinReturn.load())
    }

    func testTheBedtimeFollowsTheParentsLastWord() async {
        shielded[bedtime] = .apps
        await open(15, at: at(5, 22))
        PinReturn.parentUnlocked(now: at(5, 22, 5), calendar: calendar)
        XCTAssertEqual(ShieldPolicy.current(activity: bedtime, weekday: 1, now: at(6, 3)), .none, "open for this night")
        RuleStore.endBedtimeSkip()
        shielded[bedtime] = .apps
        await open(15, at: at(5, 22))
        PinReturn.parentLocked(now: at(5, 22, 5), calendar: calendar)
        XCTAssertNotNil(shielded[bedtime])
        XCTAssertNotEqual(ShieldPolicy.current(activity: bedtime, weekday: 1, now: at(5, 22, 6)), .none)
    }

    // MARK: - School hours and routines

    /// 5 January 2027 is a Tuesday, weekday 3.
    private func routine(_ start: String, _ end: String, days: [Int] = [3], allowed: [String] = ["com.example.reader"],
                         blocked: [String] = []) -> RuleStore.RoutineSchedule {
        RuleStore.RoutineSchedule(name: "Homework", startTime: start, endTime: end, swiftWeekdays: days,
                                  blockedApps: blocked, allowedApps: allowed)
    }

    private func store(_ routines: [RuleStore.RoutineSchedule]) {
        defaults.set(try? JSONEncoder().encode(routines), forKey: "rules.routineSchedules")
    }

    private func isSkipped(_ name: String, _ now: Date) -> Bool { RoutineSkip.isSkipped(name, at: now, calendar: calendar) }

    /// Mutant: skip by number -> the parent adds a routine and the wrong one stays open.
    func testARoutineComesBackAlsoUnderAnotherNumber() async {
        let homework = routine("16:00", "18:00")
        store([homework])
        shielded["routine.0"] = [.apps, .websites]
        XCTAssertEqual(PinReturn.choices(now: at(5, 16, 30), calendar: calendar), [.quarterHour, .hour, .untilLocked])
        await open(15, at: at(5, 16, 30))
        XCTAssertTrue(shielded.isEmpty)
        XCTAssertEqual(schedules, ["osraReturn.routines": DateInterval(start: at(5, 16, 45), end: at(5, 18))])
        store([routine("08:00", "09:00"), homework])
        XCTAssertTrue(isSkipped("routine.1", at(5, 16, 44)), "a rule sync doesn't lock it")
        XCTAssertFalse(isSkipped("routine.1", at(5, 16, 45)))
        XCTAssertTrue(PinReturn.intervalStarted("osraReturn.routines", now: at(5, 16, 45), clock: clock(15), calendar: calendar))
        XCTAssertEqual(Array(shielded.keys), ["routine.1"])
        XCTAssertEqual(PinReports.load().compactMap(\.locked), [true])
        XCTAssertNil(PinReturn.load(), "iOS ends the routine by its own schedule")
    }

    /// Mutant: skip every routine until a parent locks -> tomorrow's school hours don't block.
    func testThePinNeverOpensTheNextRoutineOrTomorrow() async {
        store([routine("08:00", "15:00", days: [3, 4]), routine("15:00", "16:00"), routine("22:00", "02:00")])
        shielded["routine.0"] = [.apps, .websites]
        await open(nil, at: at(5, 9))
        XCTAssertTrue(isSkipped("routine.0", at(5, 14, 59)))
        XCTAssertFalse(isSkipped("routine.1", at(5, 15)))
        XCTAssertFalse(isSkipped("routine.0", at(6, 9)))
        shielded["routine.2"] = [.apps, .websites]
        await open(nil, at: at(6, 1))
        XCTAssertTrue(isSkipped("routine.2", at(6, 1, 59)), "it began the evening before")
    }

    func testARoutineThatIsOverOrBlocksSingleAppsDoesNotComeBack() async {
        store([routine("16:00", "17:00"), routine("16:00", "20:00", allowed: [], blocked: ["com.example.game"])])
        shielded["routine.0"] = [.apps, .websites]
        XCTAssertEqual(PinReturn.choices(now: at(5, 16, 30), calendar: calendar), [.quarterHour, .untilLocked])
        lock(until: at(6, 12))
        await open(60, at: at(5, 16, 30))
        check(at(5, 17, 30), clock(60))
        XCTAssertEqual(Array(shielded.keys), ["osraLock"])
    }

    func testARoutineFollowsTheParentsLastWord() async {
        store([routine("16:00", "18:00")])
        shielded["routine.0"] = [.apps, .websites]
        await open(15, at: at(5, 16, 30))
        PinReturn.parentUnlocked(now: at(5, 16, 35), calendar: calendar)
        XCTAssertTrue(isSkipped("routine.0", at(5, 17, 59)))
        shielded["routine.0"] = [.apps, .websites]
        await open(15, at: at(5, 16, 40))
        PinReturn.parentLocked(now: at(5, 16, 45), calendar: calendar)
        XCTAssertNotNil(shielded["routine.0"])
        XCTAssertFalse(isSkipped("routine.0", at(5, 16, 46)))
    }

    // MARK: - A rule sync during the time the PIN gave

    /// As `ScreenTimeController.scheduleRoutines`: iOS starts the interval of a window that runs, and the sync writes
    /// its shield again.
    private func syncRoutines(_ now: Date) {
        let refused = RoutinePlan.sync(RuleStore.routineSchedules(), monitored: [], stop: { _ in }, start: { name, _, _ in
            write(ShieldPolicy.starting(activity: name, now: now, timeZone: calendar.timeZone), name)
            write(ShieldPolicy.running(activity: name, now: now, timeZone: calendar.timeZone), name)
        })
        XCTAssertTrue(refused.isEmpty)
    }

    private func write(_ policy: ShieldPolicy, _ name: String) {
        shielded[name] = policy == .none ? nil : [.apps, .websites]
    }

    /// Puts back what the rules say, as the real one does.
    private func useRulesForTheReturn(at now: Date) {
        PinReturn.platform.startWindow = { [unowned self] name, weekday in
            write(ShieldPolicy.current(activity: name, weekday: weekday, now: now, calendar: calendar), name)
            return shielded[name] != nil
        }
    }

    private func wholePhone(_ start: String, _ end: String, days: [Int]) -> RuleStore.RoutineSchedule {
        RuleStore.RoutineSchedule(name: "Homework", startTime: start, endTime: end, swiftWeekdays: days,
                                  blockedApps: [], allowedApps: [], blocksIphone: true)
    }

    /// Ahmed's row on #2253. Mutant: write the shield without asking `RoutineSkip` -> the sync closes the phone early.
    func testARuleSyncDuringTheTimeLeavesThePhoneOpenUntilItIsOver() async {
        store([wholePhone("16:00", "18:00", days: [3])])
        syncRoutines(at(5, 16))
        XCTAssertNotNil(shielded["routine.0"], "the routine holds the phone")
        let result = await open(15, at: at(5, 16, 30))
        XCTAssertEqual(result, .open)
        for minute in [30, 37, 44] {
            syncRoutines(at(5, 16, minute))
            XCTAssertTrue(shielded.isEmpty, "16:\(minute)")
        }
        // A parent makes the routine longer meanwhile: also then the time the PIN gave stays.
        store([wholePhone("16:00", "19:00", days: [3])])
        syncRoutines(at(5, 16, 44))
        XCTAssertTrue(shielded.isEmpty)
        useRulesForTheReturn(at: at(5, 16, 45))
        check(at(5, 16, 45), clock(15))
        XCTAssertNotNil(shielded["routine.0"])
        syncRoutines(at(5, 17))
        XCTAssertNotNil(shielded["routine.0"], "and a later sync keeps it")
    }

    /// 4 January 2027 is a Monday, weekday 2. Mutant: judge it by today's weekday -> on Tuesday nothing comes back.
    func testAfterMidnightARoutineOfTheDayBeforeStaysOpenAndComesBack() async {
        store([wholePhone("22:00", "02:00", days: [2])])
        syncRoutines(at(4, 22))
        XCTAssertNotNil(shielded["routine.0"])
        await open(15, at: at(5, 0, 5))
        syncRoutines(at(5, 0, 7))
        XCTAssertTrue(shielded.isEmpty)
        check(at(5, 0, 19), clock(14))
        XCTAssertTrue(shielded.isEmpty, "still open at 00:19")
        useRulesForTheReturn(at: at(5, 0, 20))
        check(at(5, 0, 20), clock(15))
        XCTAssertNotNil(shielded["routine.0"], "back at 00:20")
        XCTAssertEqual(PinReports.load().compactMap(\.locked), [true])
        syncRoutines(at(5, 1, 59))
        XCTAssertNotNil(shielded["routine.0"])
        syncRoutines(at(5, 2))
        XCTAssertTrue(shielded.isEmpty, "over at 02:00")
    }

    /// Mutant: bring back what the PIN ended without looking at its end now -> a finished routine holds the phone.
    func testATimerNeverBringsAFinishedRoutineBack() async {
        store([wholePhone("22:00", "00:15", days: [2])])
        syncRoutines(at(5, 0, 5))
        XCTAssertNotNil(shielded["routine.0"])
        XCTAssertEqual(PinReturn.choices(now: at(5, 0, 5), calendar: calendar), [.untilLocked],
                       "it could not come back, so no time is offered")
        // It ends at 02:00 when the PIN opens it, and a parent moves the end to 00:15 meanwhile.
        store([wholePhone("22:00", "02:00", days: [2])])
        await open(15, at: at(5, 0, 5))
        store([wholePhone("22:00", "00:15", days: [2])])
        syncRoutines(at(5, 0, 7))
        XCTAssertTrue(shielded.isEmpty)
        useRulesForTheReturn(at: at(5, 0, 20))
        check(at(5, 0, 20), clock(15))
        XCTAssertTrue(shielded.isEmpty)
        XCTAssertEqual(PinReports.load().compactMap(\.locked), [false])
        syncRoutines(at(5, 0, 21))
        XCTAssertTrue(shielded.isEmpty)
    }

    /// Mutant: take only what is shielded now -> a bedtime that began meanwhile is all that comes back.
    func testAnotherPinDuringTheTimeStartsItAgainForEverything() async {
        lock(until: at(6, 12))
        await open(60, at: at(5, 21))
        shielded[bedtime] = .apps
        await open(15, at: at(5, 21, 40))
        XCTAssertEqual(PinReturn.load()?.items.map(\.name), ["osraLock", bedtime])
        XCTAssertEqual(schedules["osraReturn.osraLock"], DateInterval(start: at(5, 21, 55), end: at(6, 12)))
    }

    /// Mutant: read the end from the first schedule, which is gone -> no time is offered after a return.
    func testThePinOpensALockThatCameBack() async {
        lock(until: at(6, 12))
        await open(15, at: at(5, 16))
        check(at(5, 16, 15), clock(15))
        ends = [:]
        XCTAssertEqual(PinReturn.choices(now: at(5, 17), calendar: calendar), [.quarterHour, .hour, .untilLocked])
        await open(15, at: at(5, 17))
        XCTAssertEqual(schedules["osraReturn.osraLock"], DateInterval(start: at(5, 17, 15), end: at(6, 12)))
    }

    /// Mutant: keep it -> a Lock of the old family closes the phone of the new one.
    func testNothingComesBackInAnotherFamily() async {
        lock(until: at(6, 12))
        await open(15, at: at(5, 16))
        AgentIdentityStore.clear()
        XCTAssertNil(PinReturn.load())
        XCTAssertTrue(schedules.isEmpty)
        XCTAssertTrue(PinReturn.intervalStarted("osraReturn.osraLock", now: at(5, 16, 15), clock: clock(15), calendar: calendar))
        XCTAssertNil(shielded["osraLock"])
    }

    // MARK: - What the server hears

    /// Mutant: send the return first -> the server doesn't know the opening, and the phone drops the report.
    func testTheServerHearsTheTimeAndThenTheReturn() async throws {
        PinReports.addUnlock(id: id, openMinutes: 15, clock: tap)
        PinReports.addReturn(of: id, locked: true, at: Date(), clock: clock(15))
        let identity = try XCTUnwrap(AgentIdentityStore.load())
        let client = CommandClient(session: StubProtocol.session)
        StubProtocol.responder = { _ in (500, Data()) }
        let unknown = await PinReports.flush(identity, client: client, clock: clock(16))
        XCTAssertTrue(unknown)
        XCTAssertEqual(StubProtocol.requests.map { $0.request.url?.lastPathComponent }, ["pin-unlock"])
        StubProtocol.reset()
        StubProtocol.responder = { request in (request.url?.lastPathComponent == "pin-unlock" ? 204 : 500, Data()) }
        let waiting = await PinReports.flush(identity, client: client, clock: clock(16))
        XCTAssertFalse(waiting, "a return never holds back a Lock")
        let requests = StubProtocol.requests
        XCTAssertEqual(requests.map { $0.request.url?.path }, ["/v1/devices/dev-1/pin-unlock", "/v1/devices/dev-1/pin-relock"])
        let bodies = try requests.map { try XCTUnwrap(JSONSerialization.jsonObject(with: $0.body) as? [String: Any]) }
        XCTAssertEqual(bodies.map { $0["id"] as? String }, [id.uuidString.lowercased(), id.uuidString.lowercased()])
        XCTAssertEqual(bodies[0]["openMinutes"] as? Int, 15)
        XCTAssertNil(bodies[0]["locked"])
        XCTAssertEqual(bodies[1]["locked"] as? Bool, true)
        XCTAssertEqual(bodies[1]["waitedMs"] as? Int, 60_000)
        XCTAssertEqual(PinReports.load().map(\.returnOf), [id], "kept until the server has it")
    }

    /// Mutant: report before anything opened -> the parents read that a locked phone is open.
    @MainActor
    func testAChoiceThatChangedNothingIsNotReported() async {
        let attempt = PinUnlockAttempt(unlock: { minutes, _ in minutes == nil ? .open : .refused }, tellServer: {})
        let line = await attempt.open(for: .hour)
        XCTAssertEqual(line, L10n.tr("sos_retry"))
        XCTAssertTrue(PinReports.load().isEmpty)
        let none = await attempt.open(for: .untilLocked)
        XCTAssertNil(none)
        XCTAssertEqual(PinReports.load().map(\.openMinutes), [nil])
    }
}
