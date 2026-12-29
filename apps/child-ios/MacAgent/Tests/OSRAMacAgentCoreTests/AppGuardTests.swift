import FamilyShieldAgent
import OSRAMacMenuLink
import XCTest
@testable import OSRAMacAgentCore

/// Closing blocked apps. Each names its mutant.
final class AppGuardTests: XCTestCase {
    private static let child: UInt32 = 501
    /// Friday 1 January 2027, 12:00 UTC.
    private let noon = Date(timeIntervalSince1970: 1_798_804_800)
    private lazy var clock = noon
    private var rules = AppRules(blocked: ["com.example.Game"], alwaysAllowed: [], routines: [])
    private var running: [AppProcess] = []
    private var ended: [pid_t] = []
    private var canEnd = true
    private var used: [String: TimeInterval] = [:]
    private var lines: [String] = []

    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }

    private func makeGuard() -> AppGuard {
        AppGuard(AppGuard.Environment(
            rules: { [unowned self] in self.rules }, running: { [unowned self] in self.running },
            end: { [unowned self] process in
                self.ended.append(process.pid)
                return self.canEnd
            },
            now: { [unowned self] in self.clock }, calendar: { [unowned self] in self.calendar },
            log: { [unowned self] in self.lines.append($0) },
            used: { [unowned self] in self.used }))
    }

    private func process(_ identifier: String, pid: pid_t = 10, age: TimeInterval = 1) -> AppProcess {
        AppProcess(pid: pid, user: Self.child, startedAt: clock - age, identifiers: [identifier], name: "Game")
    }

    private func routine(blocked: [String] = [], allowed: [String] = [], from start: String = "11:00",
                         to end: String = "13:00", days: [Int] = [6]) throws -> RuleStore.RoutineSchedule {
        let json: [String: Any] = ["name": "Homework", "startTime": start, "endTime": end, "swiftWeekdays": days,
                                   "blockedApps": blocked, "allowedApps": allowed]
        return try JSONDecoder().decode(RuleStore.RoutineSchedule.self, from: JSONSerialization.data(withJSONObject: json))
    }

    private func isBlocked(_ identifier: String, at time: Date? = nil) -> Bool {
        rules.reason(for: [identifier], at: time ?? noon, calendar: calendar) != nil
    }

    // MARK: - The rules

    // Mutant: comparing identifiers with case, so a rule and the same app do not meet; or blocking the rest.
    func testOnlyTheBlockedAppIsBlocked() {
        XCTAssertTrue(isBlocked("com.example.game"))
        XCTAssertFalse(isBlocked("com.example.Other"))
    }

    // Mutant: an app that the parent always allows, closed by a rule or a routine.
    func testAnAlwaysAllowedAppIsNeverBlocked() throws {
        rules = AppRules(blocked: ["com.example.Game"], alwaysAllowed: ["com.example.game"],
                         routines: [try routine(blocked: ["com.example.Game"])])
        XCTAssertFalse(isBlocked("com.example.Game"))
    }

    // Mutant: a rule that names OSRA taking away the child's SOS.
    func testOSRAIsNeverBlocked() throws {
        rules = AppRules(blocked: ["com.osratech.agent.host"], alwaysAllowed: [],
                         routines: [try routine(blocked: ["com.osratech.agent.host"])])
        XCTAssertFalse(isBlocked("com.osratech.agent.host"))
    }

    // Mutant: a routine's list of allowed phone apps closing every program on the Mac.
    func testAnAllowListClosesNothing() throws {
        rules = AppRules(blocked: [], alwaysAllowed: [], routines: [try routine(allowed: ["com.whatsapp"])])
        XCTAssertFalse(isBlocked("com.apple.Safari"))
    }

    // Mutant: a routine on the wrong day or at the wrong hour; over midnight, the day after judged by its own day.
    func testARoutineBlocksInItsHoursOnly() throws {
        rules = AppRules(blocked: [], alwaysAllowed: [], routines: [try routine(blocked: ["a.b"])])
        XCTAssertTrue(isBlocked("a.b"))
        XCTAssertFalse(isBlocked("a.b", at: noon + 3600))
        XCTAssertFalse(isBlocked("a.b", at: noon + 86_400), "Saturday")

        rules = AppRules(blocked: [], alwaysAllowed: [], routines: [try routine(blocked: ["a.b"], from: "21:00", to: "07:00")])
        XCTAssertTrue(isBlocked("a.b", at: noon + 10 * 3600), "Friday 22:00")
        XCTAssertTrue(isBlocked("a.b", at: noon + 18 * 3600), "Saturday 06:00, still Friday's")
        XCTAssertFalse(isBlocked("a.b", at: noon - 6 * 3600), "Friday 06:00 would be Thursday's")
        XCTAssertFalse(isBlocked("a.b", at: noon + 34 * 3600), "Saturday 22:00")
    }

    // Mutant: a limit of 0 read as "no time at all"; a limit that ends one minute early; or "always allowed" losing to it.
    func testADailyLimitBlocksOnceItsMinutesAreUsed() {
        func reason(_ used: TimeInterval, limit: Int, alwaysAllowed: [String] = []) -> AppRules.Reason? {
            AppRules(blocked: [], alwaysAllowed: alwaysAllowed, routines: [], limits: ["com.example.Game": limit])
                .reason(for: ["com.example.Game"], at: noon, calendar: calendar, used: ["com.example.game": used])
        }
        XCTAssertNil(reason(30 * 60 - 1, limit: 30))
        XCTAssertEqual(reason(30 * 60, limit: 30), AppRules.Reason(isLimit: true))
        XCTAssertNil(reason(30 * 60, limit: 0))
        XCTAssertNil(reason(30 * 60, limit: 30, alwaysAllowed: ["com.example.Game"]))
    }

    // MARK: - Closing

    // Mutant: an app that reaches its limit ended without time to save, or explained as blocked by the parent.
    func testAnAppAtItsLimitGetsTimeToSaveAndAReason() async {
        rules = AppRules(blocked: [], alwaysAllowed: [], routines: [], limits: ["com.example.Game": 30])
        let guarding = makeGuard()
        running = [process("com.example.Game", age: 1800)]
        await guarding.look()
        let before = await guarding.closedApp(of: Self.child)
        XCTAssertEqual(before, ClosedApp.none)
        used = ["com.example.game": 1800]
        await guarding.look()
        XCTAssertEqual(ended, [])
        let shown = await guarding.closedApp(of: Self.child)
        XCTAssertTrue(shown.isLimit)
        clock += AppGuard.timeToSave
        await guarding.look()
        XCTAssertEqual(ended, [10])
    }

    // Mutant: a blocked app that the child just opened left open for the time to save.
    func testAnAppOpenedWhileBlockedIsClosedAtOnce() async {
        let guarding = makeGuard()
        running = [process("com.example.Game"), process("com.example.Other", pid: 11)]
        await guarding.look()
        XCTAssertEqual(ended, [10])
        let shown = await guarding.closedApp(of: Self.child)
        XCTAssertEqual(shown, ClosedApp(number: 1, pid: 10, name: "Game"))
        XCTAssertEqual(lines, ["event=app_blocked was_open=false"], "never the app's name")
    }

    // Mutant: ending an app with unsaved work the moment the parent blocks it; or never ending it.
    func testAnAppThatWasOpenGetsTimeToSave() async {
        let guarding = makeGuard()
        running = [process("com.example.Game", age: 600)]
        await guarding.look()
        XCTAssertEqual(ended, [])
        let shown = await guarding.closedApp(of: Self.child)
        XCTAssertEqual(shown.number, 1, "the child hears it at once")
        XCTAssertTrue(shown.wasOpen, "and that there is time to save")
        clock += AppGuard.timeToSave - 1
        await guarding.look()
        XCTAssertEqual(ended, [])
        clock += 1
        await guarding.look()
        XCTAssertEqual(ended, [10])
        let same = await guarding.closedApp(of: Self.child)
        XCTAssertEqual(same.number, 1, "told once")
    }

    // Mutant: only the last of several apps kept for the menu, so the others are ended without a word.
    func testAppsClosedTogetherAreEachHandedOut() async {
        let guarding = makeGuard()
        running = [process("com.example.Game", pid: 10, age: 600), process("com.example.Game", pid: 11, age: 600)]
        await guarding.look()
        var pids: [pid_t] = []
        for number in [0, 1, 2, 9, -1] { pids.append(await guarding.closedApp(of: Self.child, after: number).pid) }
        XCTAssertEqual(pids, [10, 11, 11, 10, 11], "9: a daemon that was restarted; -1: a menu that was")
    }

    // Mutant: a block that the parent took back in time still ending the app.
    func testABlockTakenBackLeavesTheAppAlone() async {
        let guarding = makeGuard()
        running = [process("com.example.Game", age: 600)]
        await guarding.look()
        rules = AppRules(blocked: [], alwaysAllowed: [], routines: [])
        clock += AppGuard.timeToSave
        await guarding.look()
        XCTAssertEqual(ended, [])
    }

    // Mutant: giving up after one failure, or writing it to the log every two seconds.
    func testAnAppThatDoesNotCloseIsTriedAgain() async {
        let guarding = makeGuard()
        canEnd = false
        running = [process("com.example.Game")]
        await guarding.look()
        await guarding.look()
        XCTAssertEqual(ended, [10, 10])
        XCTAssertEqual(lines.filter { $0 == "event=app_not_closed" }.count, 1)
    }

    // Mutant: a routine's block shown to the child as the parent's own.
    func testTheChildHearsWhichRoutineAndUntilWhen() async throws {
        rules = AppRules(blocked: [], alwaysAllowed: [], routines: [try routine(blocked: ["com.example.Game"])])
        let guarding = makeGuard()
        running = [process("com.example.Game")]
        await guarding.look()
        let shown = await guarding.closedApp(of: Self.child)
        XCTAssertEqual(shown.routine, "Homework")
        XCTAssertEqual(shown.until, "13:00")
        let parent = await guarding.closedApp(of: 502)
        XCTAssertEqual(parent, ClosedApp.none)
    }

    // MARK: - The running programs

    // Mutant: not finding a program that runs; or listing a part of macOS, which would then be closed.
    func testARunningProgramIsFoundAndEnded() throws {
        let sleeper = Process()
        sleeper.executableURL = URL(fileURLWithPath: "/bin/sleep")
        sleeper.arguments = ["60"]
        try sleeper.run()
        defer { if sleeper.isRunning { sleeper.terminate() } }
        let owner = try XCTUnwrap(AppProcesses.owner(of: sleeper.processIdentifier))
        XCTAssertEqual(owner.user, getuid())
        XCTAssertLessThan(abs(owner.startedAt.timeIntervalSinceNow), 60)
        XCTAssertEqual(AppProcesses.path(of: sleeper.processIdentifier), "/bin/sleep")
        XCTAssertEqual(AppProcesses.signingIdentifier(of: sleeper.processIdentifier), "com.apple.sleep")
        XCTAssertFalse(AppProcesses().running { $0 == getuid() }.contains { $0.pid == sleeper.processIdentifier })

        var process = AppProcess(pid: sleeper.processIdentifier, user: owner.user, startedAt: owner.startedAt - 5,
                                 identifiers: ["x"], name: "x")
        XCTAssertTrue(AppProcesses.end(process))
        XCTAssertTrue(sleeper.isRunning, "another program had that number before")
        process.startedAt = owner.startedAt
        XCTAssertTrue(AppProcesses.end(process))
        sleeper.waitUntilExit()
        XCTAssertEqual(sleeper.terminationReason, .uncaughtSignal)
    }

    // Mutant: a helper inside an app taken for the app, or the Finder taken for something to close; or what a
    // person installed in /usr/local taken for macOS.
    func testWhichProgramIsTheApp() {
        XCTAssertEqual(AppProcesses.bundle(path: "/Applications/Game.app/Contents/MacOS/game")?.path, "/Applications/Game.app")
        XCTAssertNil(AppProcesses.bundle(path: "/Applications/B.app/Contents/Frameworks/H.app/Contents/MacOS/H"))
        XCTAssertNil(AppProcesses.bundle(path: "/usr/local/bin/game"))
        XCTAssertTrue(AppProcesses.isPartOfMacOS("/System/Library/CoreServices/Finder.app/Contents/MacOS/Finder"))
        XCTAssertTrue(AppProcesses.isPartOfMacOS("/usr/bin/true"))
        XCTAssertFalse(AppProcesses.isPartOfMacOS("/usr/local/bin/game"))
        XCTAssertFalse(AppProcesses.isPartOfMacOS("/System/Applications/Chess.app/Contents/MacOS/Chess"))
    }
}
