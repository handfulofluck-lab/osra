namespace FamilyShield.Agent.Services;

/// <summary>The page about the times that is due now.</summary>
public enum PageDue
{
    /// <summary>No page about the times. A parent's own lock stays.</summary>
    none,

    bedtime,

    used_up,

    /// <summary>The family's plan is paused or protection has ended: no page at all, a parent's lock included (#2024).</summary>
    released,
}

/// <summary>
/// The service decides which page is due, with its own rules, its own minutes and its own clock. The program in each account
/// only shows it: nothing in that account's folder and no time zone there has a say.
/// </summary>
internal static class DuePage
{
    public static PageDue At(LocalRuleStore store, DateTime now)
    {
        if (store.ServicePaused) return PageDue.released;
        if (store.Current is not { } rules) return PageDue.none;
        // Bedtime first (WIN-02): it holds on a day without a limit too.
        if (rules.BedtimeStart is { } start && rules.BedtimeEnd is { } end && TimeWindows.IsInWindow(TimeOnly.FromDateTime(now), start, end))
            return PageDue.bedtime;
        var limit = EffectiveLimit(rules, now.DayOfWeek, store.BonusMinutesOn(now));
        // NOTE: <= 0 or >= 1440 (#1577) means no daily cap for today.
        if (limit <= 0 || limit >= RuleSetSnapshot.NoDailyLimitMinutes) return PageDue.none;
        return store.MinutesUsedToday() >= limit ? PageDue.used_up : PageDue.none;
    }

    /// <summary>
    /// Effective cap for <paramref name="day"/>, including grants recorded for that day.
    /// </summary>
    internal static int EffectiveLimit(RuleSetSnapshot rules, DayOfWeek day, int bonusMinutes)
    {
        var baseline = rules.EffectiveDailyLimit(day);
        if (baseline <= 0) return 0;
        return (int)Math.Min(RuleSetSnapshot.NoDailyLimitMinutes, (long)baseline + Math.Max(0, bonusMinutes));
    }
}
