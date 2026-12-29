using System.Globalization;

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

/// <summary>What the times say now.</summary>
/// <param name="Bedtime">The bedtime that runs, by the day it began and its hours. Null outside one.</param>
/// <param name="UsedUpDay">The day whose time is used up. Null when it isn't.</param>
internal sealed record DueTimes(bool Released, string? Bedtime = null, string? UsedUpDay = null)
{
    public static readonly DueTimes None = new(Released: false);

    /// <summary>Bedtime first (WIN-02): it holds on a day without a limit too.</summary>
    public PageDue Page => Released ? PageDue.released : Bedtime is not null ? PageDue.bedtime : UsedUpDay is not null ? PageDue.used_up : PageDue.none;

    /// <summary>Without what a parent has ended with the PIN (osra#2248). The next night and the next day count again.</summary>
    public DueTimes Without(PinEnded ended) => this with
    {
        Bedtime = Bedtime == ended.Bedtime ? null : Bedtime,
        UsedUpDay = UsedUpDay == ended.UsedUpDay ? null : UsedUpDay,
    };
}

/// <summary>
/// The service decides which page is due, with its own rules, its own minutes and its own clock. The program in each account
/// only shows it: nothing in that account's folder and no time zone there has a say.
/// </summary>
internal static class DuePage
{
    public static PageDue At(LocalRuleStore store, DateTime now) => Times(store, now).Page;

    public static DueTimes Times(LocalRuleStore store, DateTime now)
    {
        if (store.ServicePaused) return new DueTimes(Released: true);
        if (store.Current is not { } rules) return DueTimes.None;
        var bedtime = rules.BedtimeStart is { } start && rules.BedtimeEnd is { } end ? Night(now, start, end) : null;
        var limit = EffectiveLimit(rules, now.DayOfWeek, store.BonusMinutesOn(now));
        // NOTE: <= 0 or >= 1440 (#1577) means no daily cap for today.
        var usedUp = limit > 0 && limit < RuleSetSnapshot.NoDailyLimitMinutes && store.MinutesUsedToday() >= limit;
        return new DueTimes(Released: false, bedtime, usedUp ? Day(now) : null);
    }

    /// <summary>The bedtime that runs at <paramref name="now"/>, or null. One with other hours is another bedtime.</summary>
    internal static string? Night(DateTime now, TimeOnly start, TimeOnly end)
    {
        var time = TimeOnly.FromDateTime(now);
        if (!TimeWindows.IsInWindow(time, start, end)) return null;
        var began = start > end && time < end ? now.AddDays(-1) : now;
        return string.Create(CultureInfo.InvariantCulture, $"{Day(began)} {start:HH\\:mm}-{end:HH\\:mm}");
    }

    private static string Day(DateTime day) => day.ToString("yyyy-MM-dd", CultureInfo.InvariantCulture);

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
