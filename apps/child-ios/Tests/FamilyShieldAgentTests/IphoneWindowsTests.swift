import XCTest
@testable import FamilyShieldAgent

/// #1627: school hours and routines block the iPhone when the parent said yes to it, and only then.
final class IphoneWindowsTests: XCTestCase {

    private let utc = TimeZone(identifier: "UTC")!
    private let everything = ShieldPolicy.allExcept(["com.apple.mobilephone", "com.osratech.child", "com.osratech.parent"])

    override func setUp() {
        super.setUp()
        RuleStore.clear()
    }

    override func tearDown() {
        RuleStore.clear()
        super.tearDown()
    }

    /// `day` November 2026; the 2nd is a Monday.
    private func november(_ day: Int, _ hour: Int, _ minute: Int = 0) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = utc
        return calendar.date(from: DateComponents(year: 2026, month: 11, day: day, hour: hour, minute: minute))!
    }

    /// Stores rules as the server sends them. `school` goes into `screenTime`, `routine` into the only routine.
    private func save(school: String = "", schoolDays: String = "[1,2,3,4,5]", routine: String? = nil) throws {
        let json = """
        { "screenTime": { "dailyLimitMinutes": 120, "weekendLimitMinutes": 240, "bedtimeStart": "", "bedtimeEnd": "",
                          "schoolHours": { "start": "08:00", "end": "15:00", "days": \(schoolDays) }\(school) },
          "webFilter": { "blockedCategories": [], "allowedDomains": [], "blockedDomains": [], "safeSearchEnforced": true },
          "appRules": [], "alwaysAllowedApps": [],
          "routines": [\(routine.map { "{ \"id\": \"r1\", \"name\": \"Homework\", \($0) }" } ?? "")] }
        """
        XCTAssertTrue(RuleStore.save(try JSONDecoder().decode(RuleSet.self, from: Data(json.utf8))))
    }

    private let homework = "\"startTime\": \"16:00\", \"endTime\": \"18:00\", \"days\": [1]"

    private func running(_ activity: String, at now: Date) -> ShieldPolicy {
        ShieldPolicy.running(activity: activity, now: now, timeZone: utc)
    }

    // MARK: - School hours

    func testSchoolHoursWithTheParentsYesBlockEverythingOnSchoolDaysOnly() throws {
        try save(school: ", \"schoolHoursOnIphone\": true")
        XCTAssertEqual(RoutinePlan.activityNames(for: RuleStore.routineSchedules()), ["routine.0"])
        XCTAssertEqual(running("routine.0", at: november(2, 8)), everything)
        XCTAssertEqual(running("routine.0", at: november(2, 14, 59)), everything)
        XCTAssertEqual(running("routine.0", at: november(2, 15)), .none, "over at 15:00")
        XCTAssertEqual(running("routine.0", at: november(2, 7, 59)), .none)
        XCTAssertEqual(running("routine.0", at: november(7, 10)), .none, "Saturday")
    }

    func testAnUpdateAloneNeverStartsSchoolHours() throws {
        try save()
        XCTAssertTrue(RuleStore.routineSchedules().isEmpty, "an older server, or a parent who was not asked yet")
        try save(school: ", \"schoolHoursOnIphone\": false")
        XCTAssertTrue(RuleStore.routineSchedules().isEmpty)
    }

    func testSchoolHoursThatAreOffBlockNothing() throws {
        try save(school: ", \"schoolHoursOnIphone\": true", schoolDays: "[]")
        XCTAssertTrue(RuleStore.routineSchedules().isEmpty, "the server sends no days when school hours are off")
    }

    func testSchoolHoursComeAfterTheRoutinesSoTheirNamesStay() throws {
        try save(school: ", \"schoolHoursOnIphone\": true",
                 routine: homework + ", \"blockedApps\": [], \"allowedApps\": [], \"blocksIphone\": true")
        XCTAssertEqual(RuleStore.routineSchedules().map { $0.isSchoolHours == true }, [false, true])
        XCTAssertEqual(running("routine.0", at: november(2, 17)), everything)
        XCTAssertEqual(running("routine.1", at: november(2, 17)), .none, "each window has its own store")
        XCTAssertEqual(running("routine.1", at: november(2, 9)), everything)
    }

    // MARK: - Routines

    func testARoutineWithTheParentsYesBlocksEverythingWhateverItsLists() throws {
        for lists in ["\"blockedApps\": [], \"allowedApps\": []",
                      "\"blockedApps\": [\"com.example.game\"], \"allowedApps\": []",
                      "\"blockedApps\": [], \"allowedApps\": [\"com.example.reader\"]"] {
            try save(routine: homework + ", " + lists + ", \"blocksIphone\": true")
            XCTAssertEqual(running("routine.0", at: november(2, 17)), everything, lists)
        }
    }

    func testARoutineWithTheParentsNoBlocksNothing() throws {
        try save(routine: homework + ", \"blockedApps\": [], \"allowedApps\": [\"com.example.reader\"], \"blocksIphone\": false")
        XCTAssertEqual(running("routine.0", at: november(2, 17)), .none)
    }

    func testARoutineNobodyWasAskedAboutStaysAsItWas() throws {
        try save(routine: homework + ", \"blockedApps\": [], \"allowedApps\": []")
        XCTAssertEqual(running("routine.0", at: november(2, 17)), .none)
        try save(routine: homework + ", \"blockedApps\": [\"com.example.game\"], \"allowedApps\": []")
        XCTAssertEqual(running("routine.0", at: november(2, 17)), .only(["com.example.game"]))
    }

    func testAnOvernightRoutineSetUpAfterMidnightBelongsToTheDayBefore() throws {
        try save(routine: "\"startTime\": \"22:00\", \"endTime\": \"02:00\", \"days\": [1], "
            + "\"blockedApps\": [], \"allowedApps\": [], \"blocksIphone\": true")
        // The rules arrive on Tuesday at 01:00, inside Monday's routine.
        XCTAssertEqual(ShieldPolicy.starting(activity: "routine.0", now: november(3, 1), timeZone: utc), everything)
        XCTAssertEqual(running("routine.0", at: november(3, 1)), everything)
        XCTAssertEqual(ShieldPolicy.starting(activity: "routine.0", now: november(2, 1), timeZone: utc), .none,
                       "Monday at 01:00 is Sunday's")
        // iOS may start an interval a moment early; the day still counts.
        XCTAssertEqual(ShieldPolicy.starting(activity: "routine.0", now: november(2, 21, 59), timeZone: utc), everything)
    }

    // MARK: - What iOS is asked to monitor

    /// Stands in for `DeviceActivityCenter` and the named stores: what is monitored, and in what order it changed.
    private final class RecordingScheduler {
        var monitored: Set<String> = []
        var calls: [String] = []
        var refuses: Set<String> = []

        func sync() -> [String] {
            calls = []
            return RoutinePlan.sync(
                RuleStore.routineSchedules(),
                monitored: monitored.sorted(),
                stop: { names in
                    ActivityTeardown.stop(names, clearStore: { self.calls.append("clear \($0)") },
                                          stopMonitoring: { $0.forEach { self.calls.append("stop \($0)") } })
                    self.monitored.subtract(names)
                },
                start: { name, from, to in
                    if self.refuses.contains(name) { throw CocoaError(.featureUnsupported) }
                    self.calls.append("start \(name) \(from.hour ?? -1)-\(to.hour ?? -1)")
                    self.monitored.insert(name)
                }
            )
        }
    }

    func testARoutineSwitchedOffIsClearedAndNotRegisteredAndTheOthersKeepTheirNumber() throws {
        let scheduler = RecordingScheduler()
        scheduler.monitored = ["bedtime.bedtime"]
        let lists = ", \"blockedApps\": [], \"allowedApps\": [\"com.example.reader\"]"
        let school = ", \"schoolHoursOnIphone\": true"
        try save(school: school, routine: homework + lists + ", \"blocksIphone\": true")
        XCTAssertEqual(scheduler.sync(), [])
        XCTAssertEqual(scheduler.calls, ["start routine.0 16-18", "start routine.1 8-15"])

        // The parent says no. iOS would refuse the routine now; it must not even be asked.
        try save(school: school, routine: homework + lists + ", \"blocksIphone\": false")
        scheduler.refuses = ["routine.0"]
        XCTAssertEqual(scheduler.sync(), [], "a routine that is off never makes the rules count as refused")
        XCTAssertEqual(scheduler.calls, ["clear routine.0", "stop routine.0", "start routine.1 8-15"])
        XCTAssertEqual(scheduler.monitored, ["bedtime.bedtime", "routine.1"])
        XCTAssertEqual(running("routine.1", at: november(2, 9)), everything, "school hours are still number 1")
        XCTAssertEqual(running("routine.0", at: november(2, 17)), .none)
    }

    /// Whether iOS still sends the end of the replaced interval afterwards, only a phone can show (docs/TESTING.md 5k).
    func testARunningRoutineWithANewEndIsReplacedAndNeverStopped() throws {
        let scheduler = RecordingScheduler()
        let rest = ", \"days\": [1], \"blockedApps\": [], \"allowedApps\": [], \"blocksIphone\": true"
        try save(routine: "\"startTime\": \"16:00\", \"endTime\": \"18:00\"" + rest)
        XCTAssertEqual(scheduler.sync(), [])

        try save(routine: "\"startTime\": \"16:00\", \"endTime\": \"19:00\"" + rest)
        XCTAssertEqual(scheduler.sync(), [])
        XCTAssertEqual(scheduler.calls, ["start routine.0 16-19"], "a stop would open the phone for a moment")
        XCTAssertEqual(running("routine.0", at: november(2, 17)), everything)
        XCTAssertEqual(running("routine.0", at: november(2, 18, 30)), everything, "past the old end")
        XCTAssertEqual(running("routine.0", at: november(2, 19)), .none)
    }

    func testARoutineNobodyWasAskedAboutIsStillRegisteredAndARefusalIsReported() throws {
        let scheduler = RecordingScheduler()
        try save(routine: homework + ", \"blockedApps\": [\"com.example.game\"], \"allowedApps\": []")
        XCTAssertEqual(scheduler.sync(), [])
        XCTAssertEqual(scheduler.calls, ["start routine.0 16-18"])

        scheduler.refuses = ["routine.0"]
        XCTAssertEqual(scheduler.sync().count, 1)
        XCTAssertEqual(scheduler.calls, ["clear routine.0", "stop routine.0"], "no interval, no shield left behind")
        XCTAssertTrue(scheduler.monitored.isEmpty)
    }

    // MARK: - The block screen

    func testTheBlockScreenNamesTheWindowThatHoldsTheApp() throws {
        func window(_ hour: Int) -> ShieldText.Window? {
            ShieldText.activeWindow(bundleIdentifier: "com.example.game", now: november(2, hour), timeZone: utc,
                                    bedtimeStart: nil, bedtimeEnd: nil, routines: RuleStore.routineSchedules(),
                                    blocked: [], alwaysAllowed: [], allowed: [])
        }
        let lists = ", \"blockedApps\": [], \"allowedApps\": [\"com.example.game\"]"
        try save(school: ", \"schoolHoursOnIphone\": true", routine: homework + lists + ", \"blocksIphone\": true")
        XCTAssertEqual(window(9), .school(endsAt: "15:00"))
        XCTAssertEqual(window(17), .routine(name: "Homework", endsAt: "18:00"))

        try save(routine: homework + lists + ", \"blocksIphone\": false")
        XCTAssertNil(window(17))
        XCTAssertFalse(ShieldText.anyWindowActive(now: november(2, 17), timeZone: utc, bedtimeStart: nil, bedtimeEnd: nil,
                                                  routines: RuleStore.routineSchedules()),
                       "a routine that leaves the iPhone alone never explains a shield")
    }

    func testTheBlockScreenSaysSchoolHoursInEveryLanguage() {
        XCTAssertEqual(ShieldText.make(window: .school(endsAt: "15:00"), language: "en").subtitle,
                       "Blocked by \u{2068}School hours\u{2069} until \u{2068}15:00\u{2069}")
        for language in SharedLanguage.supportedLanguages {
            let line = ShieldText.make(window: .school(endsAt: "15:00"), language: language).subtitle ?? ""
            XCTAssertTrue(line.contains("\u{2068}15:00\u{2069}"), language)
            XCTAssertFalse(line.contains("block_window_school"), language)
        }
    }
}
