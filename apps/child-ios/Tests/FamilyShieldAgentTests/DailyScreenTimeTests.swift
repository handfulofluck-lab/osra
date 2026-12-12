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
        XCTAssertTrue(readback.contains("loadSnapshot"), "the read must not go through a lock-taking helper")
        XCTAssertFalse(readback.contains("withState"))
    }

    /// osra-security#141: every path that changes the shared store does it **inside** the writer lock, so a
    /// process that read an older allowance cannot publish after a newer grant, threshold or cleanup.
    ///
    /// Mutant: move any `updateShield(for:` call out of its `withState` closure — the locked-section check below
    /// then fails for that entry point, which is the shape the review found at `455c33e2`.
    func testDailyShieldPublishesInsideTheWriterLock() throws {
        let monitor = try monitorSource()
        let cases = [
            ("static func configure(", "static func grant("),
            ("static func grant(", "static func intervalChanged("),
            ("static func intervalChanged(", "static func reached("),
            ("static func reached(", "/// U105: the daily limit's reset time"),
        ]
        for (start, end) in cases {
            let text = try XCTUnwrap(section(of: start, until: end, in: monitor), start)
            let locked = try XCTUnwrap(lockedSection(of: text), "\(start) has no withState closure")
            XCTAssertTrue(locked.contains("updateShield(for:"),
                          "\(start) publishes the store outside the writer lock")
        }
    }

    /// osra-security#142: when the writer lock cannot be taken, the body does not run — so no publisher can clear
    /// a limit the phone is still owed just because this process could not read the state.
    func testDailyShieldPublishesNothingWhenTheWriterLockCannotBeTaken() throws {
        let store = DailyScreenTimeFileStore(
            directory: FileManager.default.temporaryDirectory.appendingPathComponent("no-such-dir-\(UUID().uuidString)"))
        var published = false
        XCTAssertThrowsError(try store.withLock { _, _ in published = true }) { error in
            XCTAssertEqual(error as? DailyScreenTimeFileStore.StoreError, .unavailable)
        }
        XCTAssertFalse(published, "a failed lock must not reach the publisher")
    }

    /// osra-security#141, concurrency: eight writers, ten read-modify-write-and-publish rounds each. Every
    /// publication is inside the critical section that read the state it commits, so the sequence of published
    /// allowances is strictly increasing and the file ends on the last one — no older allowance ever lands after
    /// a newer commit. Mutant: move `save` or the publish outside `withLock` and the sequence stops being ordered.
    func testDailyShieldWritesKeepCommitOrderAcrossWriters() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = DailyScreenTimeFileStore(directory: directory)
        let start = DailyScreenTimeState(deviceID: "device", limits: .init(weekdayMinutes: 60, weekendMinutes: 120))
        try store.save(start)

        let published = NSMutableArray()
        let guardPublished = NSLock()
        let group = DispatchGroup()
        // A read-modify-write that is not serialised loses updates the moment two writers overlap, so the
        // section holds for long enough for a second writer to be inside it if the lock were not taken.
        let startTogether = DispatchSemaphore(value: 0)
        for _ in 0..<12 {
            DispatchQueue.global().async(group: group) {
                _ = startTogether.wait(timeout: .now() + 5)   // all writers enter together
                for _ in 0..<20 {
                    _ = try? store.withLock { _, current in
                        var next = current ?? start
                        usleep(2000)
                        let minutes = (next.limits.weekdayMinutes) + 1
                        next.limits = DailyScreenTimeLimits(weekdayMinutes: minutes, weekendMinutes: 120)
                        try store.save(next)
                        guardPublished.lock()
                        published.add(minutes)
                        guardPublished.unlock()
                    }
                }
            }
        }
        for _ in 0..<12 { startTogether.signal() }
        XCTAssertEqual(group.wait(timeout: .now() + 120), .success)

        let values = published.compactMap { $0 as? Int }
        XCTAssertEqual(values.count, 240)
        XCTAssertEqual(values, values.sorted(), "a writer published out of commit order")
        XCTAssertEqual(Set(values).count, values.count, "two writers published the same allowance")
        XCTAssertEqual(try store.loadSnapshot().limits.weekdayMinutes, 300)
    }

    // MARK: - #1720 review: the writer's threshold marker

    /// The reached-limit commit saves the exhausted snapshot, then announces it, then publishes: the marker is
    /// written only when the snapshot a shield would read is already on disk, and before the publish that makes
    /// iOS ask the shield. Mutants: announce before the save (the snapshot read inside `written` is not
    /// exhausted), or publish before announcing (the order row fails).
    func testThresholdMarkerIsWrittenAfterTheSnapshotIsSavedAndBeforeThePublish() throws {
        let friday = date(27)
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = DailyScreenTimeFileStore(directory: directory)
        try store.save(DailyScreenTimeState(deviceID: "device", limits: .init(weekdayMinutes: 60, weekendMinutes: 120)))

        var steps: [String] = []
        var readbackWhenAnnounced: DailyScreenTimeState.ShieldReadback?
        let outcome = try store.withLock { _, current in
            DailyScreenTimeState.commitThreshold(
                "weekday.60", current: current, pairedDeviceID: "device", at: friday, calendar: calendar,
                persist: { try store.save($0) },
                written: {
                    steps.append("written")
                    readbackWhenAnnounced = (try? store.loadSnapshot())?
                        .shieldReadback(pairedDeviceID: "device", at: friday, calendar: calendar)
                },
                publish: { state in
                    steps.append("publish")
                    XCTAssertTrue(state.isExhausted(at: friday, calendar: calendar))
                })
        }
        XCTAssertEqual(outcome, .snapshotWritten)
        XCTAssertEqual(steps, ["written", "publish"])
        XCTAssertEqual(readbackWhenAnnounced, .exhausted(resetsAt: calendar.startOfDay(for: date(28))))

        // Nothing to commit announces nothing: the same threshold again, another pairing, no state at all.
        var touched = false
        let spent = try store.loadSnapshot()
        let fresh = DailyScreenTimeState(deviceID: "device", limits: .init(weekdayMinutes: 60, weekendMinutes: 120))
        let nothing: [(DailyScreenTimeState?, String?)] = [(spent, "device"), (fresh, "other-device"), (nil, "device")]
        for (current, paired) in nothing {
            let result = DailyScreenTimeState.commitThreshold(
                "weekday.60", current: current, pairedDeviceID: paired, at: friday, calendar: calendar,
                persist: { _ in touched = true }, written: { touched = true }, publish: { _ in touched = true })
            XCTAssertEqual(result, .notApplicable)
        }
        XCTAssertFalse(touched)
    }

    /// A save that fails writes no marker and publishes nothing; the answer is `stateUnavailable`, and the file
    /// still holds the snapshot from before. Mutant: ignore the save's failure (`try?`) and the marker is announced.
    func testThresholdMarkerIsAbsentWhenTheSnapshotCannotBeSaved() throws {
        struct SaveFailed: Error {}
        let friday = date(27)
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = DailyScreenTimeFileStore(directory: directory)
        try store.save(DailyScreenTimeState(deviceID: "device", limits: .init(weekdayMinutes: 60, weekendMinutes: 120)))

        var steps: [String] = []
        let outcome = try store.withLock { _, current in
            DailyScreenTimeState.commitThreshold(
                "weekday.60", current: current, pairedDeviceID: "device", at: friday, calendar: calendar,
                persist: { _ in throw SaveFailed() },
                written: { steps.append("written") },
                publish: { _ in steps.append("publish") })
        }
        XCTAssertEqual(outcome, .stateUnavailable)
        XCTAssertEqual(steps, [])
        XCTAssertEqual(try store.loadSnapshot().shieldReadback(pairedDeviceID: "device", at: friday, calendar: calendar),
                       .inactive)
    }

    /// The monitor's wiring: the marker text is logged from the `written` step only, a failure logs
    /// `daily_limit_threshold state_unavailable`, and neither line interpolates anything (no app id, no family data).
    func testReachedLogsTheMarkerOnlyFromTheWrittenStep() throws {
        let monitor = try monitorSource()
        let reached = try XCTUnwrap(section(of: "static func reached(_ event: DeviceActivityEvent.Name) -> Bool {",
                                            until: "/// U105: the daily limit's reset time", in: monitor))
        XCTAssertEqual(reached.components(separatedBy: "daily_limit_threshold snapshot_written").count, 2)
        XCTAssertTrue(reached.contains("written: { logger.info(\"daily_limit_threshold snapshot_written\") },"))
        XCTAssertTrue(reached.contains(
            "if outcome == .stateUnavailable { logger.error(\"daily_limit_threshold state_unavailable\") }"))
        XCTAssertTrue(reached.contains("persist: { try save($0, at: url) },"), "the save's failure must reach the commit")
        XCTAssertTrue(reached.contains("return outcome == .snapshotWritten"))
        for line in reached.components(separatedBy: "\n") where line.contains("logger.") {
            XCTAssertFalse(line.contains("\\("), "a threshold log line must be fixed text: \(line)")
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

    /// The text inside the first `withState {` closure of `text`, found by matching its braces.
    private func lockedSection(of text: String) -> String? {
        guard let open = text.range(of: "withState {") else { return nil }
        let body = text[open.upperBound...]
        var depth = 1
        var index = body.startIndex
        while index < body.endIndex {
            switch body[index] {
            case "{": depth += 1
            case "}":
                depth -= 1
                if depth == 0 { return String(body[body.startIndex..<index]) }
            default: break
            }
            index = body.index(after: index)
        }
        return nil
    }
}
