import Foundation
import XCTest
@testable import FamilyShieldAgent

final class DailyScreenTimeTests: XCTestCase {
    private var calendar: Calendar {
        var result = Calendar(identifier: .gregorian)
        result.timeZone = TimeZone(secondsFromGMT: 4 * 60 * 60)!
        return result
    }

    private func date(_ day: Int, hour: Int = 12) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: 11, day: day, hour: hour))!
    }

    private func limits(from json: String) throws -> DailyScreenTimeLimits {
        try DailyScreenTimeLimits(JSONDecoder().decode(RuleSet.ScreenTime.self, from: Data(json.utf8)))
    }

    func testDailyLimitFollowsExplicitSchoolWeekWithSchoolHoursOff() throws {
        // The old hard-coded weekend rejects Friday's weekend event and accepts Sunday's.
        let limits = try limits(from: """
            {"dailyLimitMinutes":60,"weekendLimitMinutes":120,"bedtimeStart":"21:00","bedtimeEnd":"07:00",
             "schoolDays":[7,1,2,3,4],"schoolHours":{"start":"08:00","end":"15:00","days":[]}}
            """)
        let persisted = try JSONDecoder().decode(DailyScreenTimeLimits.self, from: JSONEncoder().encode(limits))
        var state = DailyScreenTimeState(deviceID: "device", limits: persisted)

        XCTAssertFalse(state.reach("weekday.60", at: date(27), calendar: calendar))
        XCTAssertTrue(state.reach("weekend.120", at: date(27), calendar: calendar)) // Friday
        XCTAssertTrue(state.isExhausted(at: date(27), calendar: calendar))
        XCTAssertTrue(state.reach("weekend.120", at: date(28), calendar: calendar)) // Saturday
        XCTAssertFalse(state.reach("weekend.120", at: date(29), calendar: calendar))
        XCTAssertTrue(state.reach("weekday.60", at: date(29), calendar: calendar)) // Sunday
    }

    func testDailyLimitUsesLegacySchoolHoursDaysWhenExplicitDaysAreMissingOrInvalid() throws {
        let gulfWeek = try limits(from: """
            {"dailyLimitMinutes":60,"weekendLimitMinutes":120,"bedtimeStart":"21:00","bedtimeEnd":"07:00",
             "schoolHours":{"start":"08:00","end":"15:00","days":[7,1,2,3,4]}}
            """)
        let mondayToFriday = try limits(from: """
            {"dailyLimitMinutes":60,"weekendLimitMinutes":120,"bedtimeStart":"21:00","bedtimeEnd":"07:00",
             "schoolDays":[0,8],"schoolHours":{"start":"08:00","end":"15:00","days":[1,2,3,4,5]}}
            """)

        XCTAssertEqual(gulfWeek.threshold(at: date(27), calendar: calendar, bonuses: .init())?.minutes, 120)
        XCTAssertEqual(gulfWeek.threshold(at: date(29), calendar: calendar, bonuses: .init())?.minutes, 60)
        XCTAssertEqual(mondayToFriday.threshold(at: date(27), calendar: calendar, bonuses: .init())?.minutes, 60)
        XCTAssertEqual(mondayToFriday.threshold(at: date(28), calendar: calendar, bonuses: .init())?.minutes, 120)
        XCTAssertEqual(mondayToFriday.threshold(at: date(29), calendar: calendar, bonuses: .init())?.minutes, 120)
    }

    func testDailyLimitDefaultsToSaturdaySundayWithNoValidDaysAndReadsOldSavedState() throws {
        let fallback = try limits(from: """
            {"dailyLimitMinutes":60,"weekendLimitMinutes":120,"bedtimeStart":"21:00","bedtimeEnd":"07:00",
             "schoolDays":[],"schoolHours":{"start":"08:00","end":"15:00","days":[-1,0,8]}}
            """)
        let previous = try JSONDecoder().decode(
            DailyScreenTimeLimits.self, from: Data(#"{"weekdayMinutes":60,"weekendMinutes":120}"#.utf8))
        XCTAssertEqual(fallback, previous)
        XCTAssertEqual(fallback.threshold(at: date(27), calendar: calendar, bonuses: .init())?.minutes, 60)
        XCTAssertEqual(fallback.threshold(at: date(28), calendar: calendar, bonuses: .init())?.minutes, 120)
        XCTAssertEqual(fallback.threshold(at: date(29), calendar: calendar, bonuses: .init())?.minutes, 120)
    }

    func testBonusRaisesCumulativeThresholdOnlyOnItsDay() {
        let friday = date(27)
        let saturday = date(28)
        let limits = DailyScreenTimeLimits(weekdayMinutes: 5, weekendMinutes: 30)
        var bonuses = DailyScreenTimeBonuses()

        XCTAssertEqual(limits.threshold(at: friday, calendar: calendar, bonuses: bonuses)?.minutes, 5)
        XCTAssertTrue(bonuses.record(
            DailyScreenTimeGrant(id: "grant", minutes: 15, issuedAt: friday),
            at: friday, calendar: calendar
        ))
        let effective = limits.threshold(at: friday, calendar: calendar, bonuses: bonuses)
        XCTAssertEqual(effective?.minutes, 20)
        XCTAssertEqual(limits.events(at: friday, calendar: calendar, bonuses: bonuses).map(\.minutes), [5, 30, 20])
        XCTAssertEqual(limits.threshold(at: saturday, calendar: calendar, bonuses: bonuses)?.minutes, 30)
    }

    func testRedeliveryDoesNotAddASecondGrantAndYesterdayCannotBeRecorded() {
        let issued = date(27, hour: 23)
        let grant = DailyScreenTimeGrant(id: "grant", minutes: 15, issuedAt: issued)
        var bonuses = DailyScreenTimeBonuses()
        XCTAssertTrue(bonuses.record(grant, at: issued, calendar: calendar))
        XCTAssertTrue(bonuses.record(grant, at: issued, calendar: calendar))
        XCTAssertEqual(bonuses.minutes(at: issued, calendar: calendar), 15)

        let nextDay = date(28, hour: 0)
        XCTAssertFalse(bonuses.record(grant, at: nextDay, calendar: calendar))
        XCTAssertEqual(bonuses.minutes(at: nextDay, calendar: calendar), 0)
    }

    func testBonusCannotCreateACapOnAnUnlimitedDay() {
        let friday = date(27)
        var bonuses = DailyScreenTimeBonuses()
        XCTAssertTrue(bonuses.record(
            DailyScreenTimeGrant(id: "grant", minutes: 15, issuedAt: friday),
            at: friday, calendar: calendar
        ))
        let limits = DailyScreenTimeLimits(weekdayMinutes: 0, weekendMinutes: 30)
        XCTAssertNil(limits.threshold(at: friday, calendar: calendar, bonuses: bonuses))
        XCTAssertNil(limits.threshold(at: date(28), calendar: calendar, bonuses: bonuses))
        XCTAssertTrue(limits.events(at: friday, calendar: calendar, bonuses: bonuses).isEmpty)
    }

    func testAbsentWeekendOverrideKeepsWeekdayLimit() {
        let limits = DailyScreenTimeLimits(weekdayMinutes: 40, weekendMinutes: 0)
        XCTAssertEqual(limits.threshold(at: date(28), calendar: calendar,
                                        bonuses: DailyScreenTimeBonuses())?.minutes, 40)
    }

    func testMaximumValueCannotOverflowDailyMinutes() {
        let friday = date(27)
        var bonuses = DailyScreenTimeBonuses()
        XCTAssertTrue(bonuses.record(
            DailyScreenTimeGrant(id: "large", minutes: Int.max, issuedAt: friday),
            at: friday, calendar: calendar
        ))
        let limits = DailyScreenTimeLimits(weekdayMinutes: 5, weekendMinutes: 30)
        // A bonus that reaches the whole day is "Rest of today": no cap, rather than a 1440 threshold.
        XCTAssertNil(limits.threshold(at: friday, calendar: calendar, bonuses: bonuses))
    }

    func testNoLimitDaySchedulesNoThresholdWhileOtherDayKeepsItsCap() {
        // #1577: finite school-day cap, unlimited weekend.
        let limits = DailyScreenTimeLimits(weekdayMinutes: 120, weekendMinutes: DailyScreenTimeLimits.noLimitMinutes)
        let none = DailyScreenTimeBonuses()
        XCTAssertEqual(limits.threshold(at: date(27), calendar: calendar, bonuses: none)?.minutes, 120)
        XCTAssertNil(limits.threshold(at: date(28), calendar: calendar, bonuses: none))
        XCTAssertEqual(limits.events(at: date(28), calendar: calendar, bonuses: none).map(\.minutes), [120])
        XCTAssertFalse(limits.events(at: date(27), calendar: calendar, bonuses: none).contains { $0.minutes >= 1440 })

        // Unlimited school days with an inherited weekend (0) are unlimited every day.
        let allDays = DailyScreenTimeLimits(weekdayMinutes: DailyScreenTimeLimits.noLimitMinutes, weekendMinutes: 0)
        XCTAssertTrue(allDays.events(at: date(27), calendar: calendar, bonuses: none).isEmpty)
        XCTAssertNil(allDays.threshold(at: date(28), calendar: calendar, bonuses: none))

        // Unlimited school days with a finite weekend keep the weekend cap.
        let weekendOnly = DailyScreenTimeLimits(weekdayMinutes: DailyScreenTimeLimits.noLimitMinutes, weekendMinutes: 90)
        XCTAssertNil(weekendOnly.threshold(at: date(27), calendar: calendar, bonuses: none))
        XCTAssertEqual(weekendOnly.threshold(at: date(28), calendar: calendar, bonuses: none)?.minutes, 90)
    }

    func testRestOfTodayLiftsTodayOnlyAndUnshields() {
        // #1577: "Rest of today" is a 1440-minute bonus; tomorrow's finite cap stays.
        let thursday = date(26)
        var state = DailyScreenTimeState(deviceID: "device", limits: .init(weekdayMinutes: 60, weekendMinutes: 30))
        XCTAssertTrue(state.reach("weekday.60", at: thursday, calendar: calendar))
        XCTAssertTrue(state.isExhausted(at: thursday, calendar: calendar))
        XCTAssertTrue(state.bonuses.record(
            .init(id: "rest", minutes: DailyScreenTimeLimits.noLimitMinutes, issuedAt: thursday),
            at: thursday, calendar: calendar
        ))
        XCTAssertNil(state.limits.threshold(at: thursday, calendar: calendar, bonuses: state.bonuses))
        XCTAssertFalse(state.isExhausted(at: thursday, calendar: calendar))
        XCTAssertFalse(state.reach("weekday.60", at: thursday, calendar: calendar))
        XCTAssertFalse(state.limits.events(at: thursday, calendar: calendar, bonuses: state.bonuses)
            .contains { $0.minutes >= 1440 })
        XCTAssertEqual(state.limits.threshold(at: date(27), calendar: calendar, bonuses: state.bonuses)?.minutes, 60)
        XCTAssertTrue(state.reach("weekday.60", at: date(27), calendar: calendar))
    }

    func testOldThresholdCannotReshieldAfterGrant() {
        let friday = date(27)
        var state = DailyScreenTimeState(deviceID: "device", limits: .init(weekdayMinutes: 5, weekendMinutes: 30))
        XCTAssertTrue(state.reach("weekday.5", at: friday, calendar: calendar))
        XCTAssertTrue(state.isExhausted(at: friday, calendar: calendar))
        XCTAssertTrue(state.bonuses.record(
            .init(id: "grant", minutes: 15, issuedAt: friday), at: friday, calendar: calendar
        ))
        XCTAssertFalse(state.isExhausted(at: friday, calendar: calendar))
        XCTAssertFalse(state.reach("weekday.5", at: friday, calendar: calendar))
        let extended = state.limits.threshold(at: friday, calendar: calendar, bonuses: state.bonuses)!
        XCTAssertTrue(state.reach(extended.name, at: friday, calendar: calendar))
        XCTAssertTrue(state.isExhausted(at: friday, calendar: calendar))
        XCTAssertFalse(state.reach(extended.name, at: friday, calendar: calendar))
        XCTAssertFalse(state.isExhausted(at: date(28), calendar: calendar))
        XCTAssertFalse(state.reach(extended.name, at: date(28), calendar: calendar))
        XCTAssertTrue(state.reach("weekend.30", at: date(28), calendar: calendar))
    }

    // MARK: - #1607: the shield reads the saved snapshot, not the writer

    /// The saved snapshot answers the shield on its own: spent limit for this pairing and this day only.
    func testShieldReadbackNamesTheDailyLimitOnlyForThisPairingAndDay() throws {
        let friday = date(27)
        var state = DailyScreenTimeState(deviceID: "device", limits: .init(weekdayMinutes: 60, weekendMinutes: 120))
        XCTAssertTrue(state.reach("weekday.60", at: friday, calendar: calendar))
        let url = try saved(state)
        defer { try? FileManager.default.removeItem(at: url) }

        let snapshot = try DailyScreenTimeState.readSnapshot(at: url)
        XCTAssertEqual(snapshot.shieldReadback(pairedDeviceID: "device", at: friday, calendar: calendar),
                       .exhausted(resetsAt: calendar.startOfDay(for: date(28))))
        XCTAssertEqual(snapshot.shieldReadback(pairedDeviceID: "other-device", at: friday, calendar: calendar),
                       .pairingMismatch)
        XCTAssertEqual(snapshot.shieldReadback(pairedDeviceID: "device", at: date(28), calendar: calendar), .inactive)

        XCTAssertEqual(DailyScreenTimeState.dailyLimitResetsAt(snapshot: snapshot, pairedDeviceID: "device",
                                                               now: friday, calendar: calendar),
                       calendar.startOfDay(for: date(28)))
        XCTAssertNil(DailyScreenTimeState.dailyLimitResetsAt(snapshot: snapshot, pairedDeviceID: "other-device",
                                                             now: friday, calendar: calendar))
        XCTAssertNil(DailyScreenTimeState.dailyLimitResetsAt(snapshot: nil, pairedDeviceID: "device",
                                                             now: friday, calendar: calendar))
    }

    /// A grant the parent sends must take the name away from the shield on the next read.
    func testShieldReadbackGoesInactiveWhenAGrantRaisesTheThreshold() throws {
        let friday = date(27)
        var state = DailyScreenTimeState(deviceID: "device", limits: .init(weekdayMinutes: 5, weekendMinutes: 30))
        XCTAssertTrue(state.reach("weekday.5", at: friday, calendar: calendar))
        XCTAssertTrue(state.bonuses.record(.init(id: "grant", minutes: 15, issuedAt: friday),
                                           at: friday, calendar: calendar))
        let url = try saved(state)
        defer { try? FileManager.default.removeItem(at: url) }
        XCTAssertEqual(try DailyScreenTimeState.readSnapshot(at: url)
            .shieldReadback(pairedDeviceID: "device", at: friday, calendar: calendar), .inactive)
    }

    /// Mutant, shield read: `dailyLimitResetsAt` calls the writer-locked `withState` again. The renderer would
    /// then queue on the lock that `reached` holds while publishing the shield (#1607).
    func testDailyShieldReadPathDoesNotTakeTheWriterLock() throws {
        let monitor = try monitorSource()
        let readback = try XCTUnwrap(section(of: "static func dailyLimitResetsAt(now: Date = Date()",
                                             until: "static func clear", in: monitor))
        XCTAssertTrue(readback.contains("DailyScreenTimeState.readSnapshot"))
        XCTAssertFalse(readback.contains("withState"))
    }

    /// Mutant, publish: an `updateShield(for:` call goes back inside a `withState` closure, so the shield is
    /// published while the exclusive lock is held and the extension's read is starved (#1607).
    func testDailyShieldIsPublishedAfterTheWriterLockIsReleased() throws {
        let monitor = try monitorSource()
        // Each pair: the function to inspect, the text that opens the next one, and the marker that closes the
        // locked section in the fixed shape of that function.
        let cases = [
            ("static func reached(", "/// U105: the daily limit's reset time", "}) ?? nil"),
            ("static func configure(", "static func grant(", "return state"),
            ("static func grant(", "static func intervalChanged(", ".applied, state)"),
            ("static func intervalChanged(", "static func reached(", "}) ?? nil"),
        ]
        for (start, end, unlockMarker) in cases {
            let text = try XCTUnwrap(section(of: start, until: end, in: monitor), start)
            let publish = try XCTUnwrap(text.range(of: "updateShield(for:"), start)
            let unlocked = try XCTUnwrap(text.range(of: unlockMarker), "\(start) has no \(unlockMarker)")
            XCTAssertGreaterThan(publish.lowerBound, unlocked.upperBound,
                                 "\(start) publishes the shield before its locked section ends")
        }
    }

    private func saved(_ state: DailyScreenTimeState) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try JSONEncoder().encode(state).write(to: url, options: .atomic)
        return url
    }

    private func monitorSource() throws -> String {
        let source = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/FamilyShieldAgent/DailyScreenTime.swift")
        return try String(contentsOf: source, encoding: .utf8)
    }

    private func section(of start: String, until end: String, in source: String) -> String? {
        source.components(separatedBy: start).last?.components(separatedBy: end).first
    }
}
