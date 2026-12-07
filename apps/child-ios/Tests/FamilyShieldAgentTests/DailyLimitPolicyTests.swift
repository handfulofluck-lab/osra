import XCTest
@testable import FamilyShieldAgent

/// Unit tests for #1577 daily screen-time `>= 1440` no-limit semantics and 60-minute ask contract.
final class DailyLimitPolicyTests: XCTestCase {

    private func screenTime(daily: Int, weekend: Int) -> RuleSet.ScreenTime {
        RuleSet.ScreenTime(
            dailyLimitMinutes: daily,
            weekendLimitMinutes: weekend,
            bedtimeStart: "21:00",
            bedtimeEnd: "07:00",
            schoolHours: RuleSet.SchoolHours(start: "08:00", end: "15:00", days: [])
        )
    }

    // Mutant: omitting the `< noLimitMinutes` check registers a 1440-minute DeviceActivity threshold
    // instead of returning nil / false.
    func testLimitAtOrAbove1440RegistersNoThresholdWhileKeepingWeekdayAndWeekendIndependent() {
        let weekendUnlimited = screenTime(daily: 120, weekend: 1440)
        XCTAssertNil(DailyLimitPolicy.effectiveDailyLimitMinutes(for: weekendUnlimited, isWeekend: true))
        XCTAssertFalse(DailyLimitPolicy.shouldRegisterThreshold(for: weekendUnlimited, isWeekend: true))
        XCTAssertEqual(DailyLimitPolicy.effectiveDailyLimitMinutes(for: weekendUnlimited, isWeekend: false), 120)
        XCTAssertTrue(DailyLimitPolicy.shouldRegisterThreshold(for: weekendUnlimited, isWeekend: false))

        let weekdayUnlimited = screenTime(daily: 1440, weekend: 180)
        XCTAssertNil(DailyLimitPolicy.effectiveDailyLimitMinutes(for: weekdayUnlimited, isWeekend: false))
        XCTAssertFalse(DailyLimitPolicy.shouldRegisterThreshold(for: weekdayUnlimited, isWeekend: false))
        XCTAssertEqual(DailyLimitPolicy.effectiveDailyLimitMinutes(for: weekdayUnlimited, isWeekend: true), 180)
        XCTAssertTrue(DailyLimitPolicy.shouldRegisterThreshold(for: weekdayUnlimited, isWeekend: true))
    }

    // Mutant: ignoring bonusMinutes or failing to cap at 1440 keeps a threshold registered after
    // a "Rest of today" (1440) bonus grant.
    func testRestOfTodayBonusClearsThresholdWhileSmallerBonusExtendsIt() {
        let rules = screenTime(daily: 120, weekend: 180)
        XCTAssertEqual(DailyLimitPolicy.effectiveDailyLimitMinutes(for: rules, isWeekend: false, bonusMinutes: 60), 180)
        XCTAssertNil(DailyLimitPolicy.effectiveDailyLimitMinutes(for: rules, isWeekend: false, bonusMinutes: 1440))
        XCTAssertFalse(DailyLimitPolicy.shouldRegisterThreshold(for: rules, isWeekend: false, bonusMinutes: 1440))
    }

    func testZeroWeekdayDisablesAllWeekAndZeroWeekendFallsBackToWeekday() {
        let allOff = screenTime(daily: 0, weekend: 180)
        XCTAssertNil(DailyLimitPolicy.effectiveDailyLimitMinutes(for: allOff, isWeekend: false))
        XCTAssertNil(DailyLimitPolicy.effectiveDailyLimitMinutes(for: allOff, isWeekend: true))

        let fallback = screenTime(daily: 120, weekend: 0)
        XCTAssertEqual(DailyLimitPolicy.effectiveDailyLimitMinutes(for: fallback, isWeekend: true), 120)
    }

    // Mutant: removing 60 from allowedTimeRequestMinutes coerces 60 to 15; accepting 45 returns 45.
    func testTimeRequestNormalizationAllows15_30_60AndRejects45() {
        XCTAssertEqual(DailyLimitPolicy.allowedTimeRequestMinutes, [15, 30, 60])
        XCTAssertEqual(DailyLimitPolicy.normalizeTimeRequestMinutes(15), 15)
        XCTAssertEqual(DailyLimitPolicy.normalizeTimeRequestMinutes(30), 30)
        XCTAssertEqual(DailyLimitPolicy.normalizeTimeRequestMinutes(60), 60)
        XCTAssertEqual(DailyLimitPolicy.normalizeTimeRequestMinutes(45), 15)
        XCTAssertEqual(DailyLimitPolicy.normalizeTimeRequestMinutes(-10), 15)
    }
}
