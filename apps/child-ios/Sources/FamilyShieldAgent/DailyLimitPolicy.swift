import Foundation

/// Pure daily screen-time limit and time-request duration policy for OSRA Kids (#1577).
///
/// Mirrors the API and Android child contract:
/// - `dailyLimitMinutes <= 0` disables the daily limit for the whole week (legacy encoding).
/// - `weekendLimitMinutes <= 0` falls back to `dailyLimitMinutes` on Saturday/Sunday.
/// - Any base or effective limit `>= 1440` (24 hours) means **No limit**: callers register no
///   `DeviceActivity` threshold event and display "No limit" (never "24 h left"), while keeping
///   weekday and weekend limits independent and leaving bedtime/school/routine schedules active.
/// - Child extra-time requests allow `15`, `30`, or `60` minutes (+1 h); unsupported durations
///   normalize safely to `15`.
public enum DailyLimitPolicy {
    /// One full day (24 hours) stored as "No limit" so weekday and weekend limits stay independent.
    public static let noLimitMinutes: Int = 1440

    /// Allowed child extra-time request durations in minutes (#1577: +15 min, +30 min, +1 h).
    public static let allowedTimeRequestMinutes: [Int] = [15, 30, 60]

    /// Returns the finite daily screen-time cap in minutes for today, or `nil` when today has no
    /// daily cap (`<= 0`, base `>= 1440`, or base + today's bonus `>= 1440`).
    public static func effectiveDailyLimitMinutes(
        dailyLimitMinutes: Int,
        weekendLimitMinutes: Int,
        isWeekend: Bool,
        bonusMinutes: Int = 0
    ) -> Int? {
        guard dailyLimitMinutes > 0 else { return nil }
        let base = (isWeekend && weekendLimitMinutes > 0) ? weekendLimitMinutes : dailyLimitMinutes
        guard base < noLimitMinutes else { return nil }
        let effective = base + max(0, bonusMinutes)
        return effective < noLimitMinutes ? effective : nil
    }

    /// Convenience overload reading `RuleSet.ScreenTime` directly.
    public static func effectiveDailyLimitMinutes(
        for screenTime: RuleSet.ScreenTime,
        isWeekend: Bool,
        bonusMinutes: Int = 0
    ) -> Int? {
        effectiveDailyLimitMinutes(
            dailyLimitMinutes: screenTime.dailyLimitMinutes,
            weekendLimitMinutes: screenTime.weekendLimitMinutes,
            isWeekend: isWeekend,
            bonusMinutes: bonusMinutes
        )
    }

    /// True only when a finite daily threshold (< 1440 min) applies today and should be registered
    /// as a `DeviceActivity` threshold event.
    public static func shouldRegisterThreshold(
        for screenTime: RuleSet.ScreenTime,
        isWeekend: Bool,
        bonusMinutes: Int = 0
    ) -> Bool {
        effectiveDailyLimitMinutes(for: screenTime, isWeekend: isWeekend, bonusMinutes: bonusMinutes) != nil
    }

    /// Normalizes a requested duration to the allowed set (`15`, `30`, `60`), defaulting to `15`.
    public static func normalizeTimeRequestMinutes(_ minutes: Int) -> Int {
        allowedTimeRequestMinutes.contains(minutes) ? minutes : 15
    }
}
