using FamilyShield.Agent.Services;
using Microsoft.Extensions.Logging.Abstractions;
using Xunit;

namespace FamilyShield.Agent.Tests;

/// <summary>
/// Tests for the desktop audit finding 1 gate in <see cref="ScreenTimeEnforcer"/>: without a
/// per-install parent PIN, bedtime and the daily screen-time cap refuse to arm; with one, the
/// overlay shows and the workstation lock still happens at bedtime. The tray only knows that a PIN is set (#1133).
/// </summary>
public sealed class ScreenTimePinGateTests : IDisposable
{
    private readonly string _dir;
    private readonly LocalRuleStore _store;

    public ScreenTimePinGateTests()
    {
        _dir = Path.Combine(Path.GetTempPath(), "familyshield-tests", Guid.NewGuid().ToString("N"));
        _store = new LocalRuleStore(
            NullLogger<LocalRuleStore>.Instance,
            Path.Combine(_dir, "agent.db"),
            Path.Combine(_dir, "status.json"));
    }

    private sealed class Observed
    {
        public List<string> Shown { get; } = [];
        public int Hidden { get; set; }
        public int OwnHidden { get; set; }
        public int WorkstationLocks { get; set; }
    }

    /// <summary>Both halves: the service decides from its store, and the program in the account shows it.</summary>
    private sealed class Both(LocalRuleStore store, ServiceLink link, ScreenTimeEnforcer enforcer)
    {
        public string? LastArmRefusal => enforcer.LastArmRefusal;

        public void Evaluate(DateTime now)
        {
            link.Handle(TrayMessages.Page(DuePage.At(store, now)));
            enforcer.Evaluate();
        }
    }

    private Both Enforcer(bool pinSet, Observed observed)
    {
        var link = ServiceLinks.Told(pinSet);
        return new Both(_store, link, Enforcer(link, observed));
    }

    private static ScreenTimeEnforcer Enforcer(ServiceLink link, Observed observed)
    {
        var enforcer = new ScreenTimeEnforcer(
            NullLogger<ScreenTimeEnforcer>.Instance, link);
        enforcer.ShowOverlay = (_, message) => observed.Shown.Add(message);
        enforcer.HideOverlay = () => observed.Hidden++;
        enforcer.HideOwnPage = () => observed.OwnHidden++;
        // The real LockWorkStation would lock the developer's Windows session.
        enforcer.LockWorkstationAction = () => observed.WorkstationLocks++;
        return enforcer;
    }

    private static readonly DateTime BedtimeNow = new(2026, 10, 18, 22, 0, 0);
    private static readonly DateTime DaytimeNow = new(2026, 10, 18, 12, 0, 0);

    private void SyncRules(
        int dailyLimitMinutes = 60,
        int? weekendLimitMinutes = null,
        int bonusMinutesToday = 0,
        string? bedtimeStart = null,
        string? bedtimeEnd = null) =>
        _store.Sync(new RuleSetDto
        {
            ScreenTime = new ScreenTimeRuleDto
            {
                DailyLimitMinutes = dailyLimitMinutes,
                WeekendLimitMinutes = weekendLimitMinutes,
                BedtimeStart = bedtimeStart,
                BedtimeEnd = bedtimeEnd,
            },
            BonusMinutesToday = bonusMinutesToday,
        });

    // Mutants: close every page when there is no limit, or while time is left.
    [Theory]
    [InlineData(0)]
    [InlineData(60)]
    public void WithoutAReachedLimitOnlyItsOwnPageGoes(int limit)
    {
        SyncRules(dailyLimitMinutes: limit);
        var observed = new Observed();
        Enforcer(true, observed).Evaluate(DaytimeNow);
        Assert.Empty(observed.Shown);
        Assert.Equal((0, 1), (observed.Hidden, observed.OwnHidden));
    }

    // #2024. Mutant: drop the ServicePaused check.
    [Fact]
    public void ALimitThatIsShowingGoesAwayWhenThePlanIsPaused()
    {
        SyncRules(bedtimeStart: "21:00", bedtimeEnd: "07:00");
        var observed = new Observed();
        var enforcer = Enforcer(true, observed);
        enforcer.Evaluate(BedtimeNow);
        Assert.Single(observed.Shown);

        var paused = new RuleSetDto { Service = "paused", ServiceVersion = 1, ScreenTime = new ScreenTimeRuleDto { BedtimeStart = "21:00", BedtimeEnd = "07:00" } };
        _store.Sync(paused);
        var hidden = observed.Hidden;
        enforcer.Evaluate(BedtimeNow);
        Assert.Single(observed.Shown);
        Assert.Equal(1, observed.WorkstationLocks);
        Assert.Equal(hidden + 1, observed.Hidden);
    }

    [Fact]
    public void BedtimeRefusesToArmWithoutAParentPin()
    {
        SyncRules(bedtimeStart: "21:00", bedtimeEnd: "07:00");
        var observed = new Observed();
        var enforcer = Enforcer(false, observed);

        enforcer.Evaluate(BedtimeNow);

        Assert.Empty(observed.Shown);
        Assert.Equal(0, observed.WorkstationLocks);
        Assert.True(observed.Hidden >= 1);
        Assert.Equal("screen_time", enforcer.LastArmRefusal);
    }

    [Fact]
    public void BedtimeArmsWhenTheServiceHasAParentPin()
    {
        SyncRules(bedtimeStart: "21:00", bedtimeEnd: "07:00");
        var observed = new Observed();
        var enforcer = Enforcer(true, observed);

        enforcer.Evaluate(BedtimeNow);

        Assert.Equal(AgentStrings.OverlayBedtimeMessage(), Assert.Single(observed.Shown));
        Assert.Equal(1, observed.WorkstationLocks);
        Assert.Null(enforcer.LastArmRefusal);
    }

    [Fact]
    public void ScreenTimeCapRefusesToArmWithoutAParentPin()
    {
        SyncRules(dailyLimitMinutes: 60);
        _store.AddAppMinutes("chrome", 90);
        var observed = new Observed();
        var enforcer = Enforcer(false, observed);

        enforcer.Evaluate(DaytimeNow);

        Assert.Empty(observed.Shown);
        Assert.Equal("screen_time", enforcer.LastArmRefusal);
    }

    [Fact]
    public void ScreenTimeCapArmsWhenTheServiceHasAParentPin()
    {
        SyncRules(dailyLimitMinutes: 60);
        _store.AddAppMinutes("chrome", 90);
        var observed = new Observed();
        var enforcer = Enforcer(true, observed);

        enforcer.Evaluate(DaytimeNow);

        Assert.Equal(AgentStrings.OverlayScreenTimeMessage(), Assert.Single(observed.Shown));
        Assert.Null(enforcer.LastArmRefusal);
    }

    // Mutants: take "nothing said yet" for "nothing due", and close the page; forget the last answer.
    [Theory]
    [InlineData(PageDue.used_up)]
    [InlineData(PageDue.bedtime)]
    public void TheProgramInTheAccountShowsTheLastAnswerAndDecidesNothing(PageDue due)
    {
        var observed = new Observed();
        var link = ServiceLinks.Told(true);
        var enforcer = Enforcer(link, observed);
        enforcer.Evaluate();
        Assert.Equal((0, 0, 0), (observed.Shown.Count, observed.Hidden, observed.OwnHidden));

        link.Handle(TrayMessages.Page(due));
        enforcer.Evaluate();
        link.Disconnected();
        enforcer.Evaluate();
        Assert.Equal(2, observed.Shown.Count);
        link.Handle(TrayMessages.Page(PageDue.none));
        enforcer.Evaluate();
        Assert.Equal((2, 0, 1), (observed.Shown.Count, observed.Hidden, observed.OwnHidden));
    }

    // Mutants: let the page of a used-up day stay after a parent has given more time, or away when that is used too; carry
    // the minutes over midnight.
    [Fact]
    public void ExtraTimeAndMidnightEndTheUsedUpDay()
    {
        var now = new DateTime(2026, 10, 19, 12, 0, 0, DateTimeKind.Utc);
        using var store = new LocalRuleStore(NullLogger<LocalRuleStore>.Instance, Path.Combine(_dir, "clock.db"),
            Path.Combine(_dir, "clock.json"), () => now, TimeZoneInfo.Utc);
        store.Sync(new RuleSetDto { ScreenTime = new ScreenTimeRuleDto { DailyLimitMinutes = 60 } });
        store.AddAppMinutes("made-up", 60);
        Assert.Equal(PageDue.used_up, DuePage.At(store, now));
        store.AddBonusMinutes(15, now);
        Assert.Equal(PageDue.none, DuePage.At(store, now));
        store.AddAppMinutes("made-up", 15);
        Assert.Equal(PageDue.used_up, DuePage.At(store, now));
        now = now.Date.AddDays(1).AddMinutes(-1);
        Assert.Equal(PageDue.used_up, DuePage.At(store, now));
        now = now.AddMinutes(1);
        Assert.Equal(PageDue.none, DuePage.At(store, now));
    }

    // Mutant (#1577): removing the `>= 1440` no-limit bypass in ScreenTimeEnforcer.Evaluate arms the
    // overlay on a 1440-minute weekend when 1440 minutes are used; bypassing before the bedtime check
    // breaks the Saturday 22:00 bedtime lock assertion.
    [Fact]
    public void FullDayLimit1440BypassesDailyCapWhilePreservingBedtimeAndIndependentWeekdayCap()
    {
        var saturdayDay = new DateTime(2026, 10, 17, 12, 0, 0);
        var saturdayBedtime = new DateTime(2026, 10, 17, 22, 0, 0);
        var mondayDay = new DateTime(2026, 10, 19, 12, 0, 0);

        SyncRules(
            dailyLimitMinutes: 60,
            weekendLimitMinutes: 1440,
            bedtimeStart: "21:00",
            bedtimeEnd: "07:00");
        _store.AddAppMinutes("chrome", 1440);

        var satDayObs = new Observed();
        Enforcer(true, satDayObs).Evaluate(saturdayDay);
        Assert.Empty(satDayObs.Shown);
        Assert.Equal((0, 1), (satDayObs.Hidden, satDayObs.OwnHidden));

        var satBedObs = new Observed();
        Enforcer(true, satBedObs).Evaluate(saturdayBedtime);
        Assert.Single(satBedObs.Shown);
        Assert.Equal(1, satBedObs.WorkstationLocks);

        var monDayObs = new Observed();
        Enforcer(true, monDayObs).Evaluate(mondayDay);
        Assert.Single(monDayObs.Shown);
    }

    // Mutants: reading the server total bypasses the first cap. Reading all local
    // grants bypasses it too. Moving the daily bypass above bedtime skips the lock.
    [Fact]
    public void RestOfTodayUsesOnlyThatDaysLocalGrantAndPreservesBedtime()
    {
        var today = DateTime.Today;
        var yesterday = today.AddDays(-1);
        SyncRules(dailyLimitMinutes: 60, bonusMinutesToday: 1440,
            bedtimeStart: "21:00", bedtimeEnd: "07:00");
        _store.AddAppMinutes("chrome", 90);
        _store.AddBonusMinutes(1440, yesterday);
        var ordinary = new Observed();
        Enforcer(true, ordinary).Evaluate(today.AddHours(12));
        Assert.Single(ordinary.Shown);

        _store.AddBonusMinutes(1440, today);
        var extended = new Observed();
        Enforcer(true, extended).Evaluate(today.AddHours(12));
        Assert.Empty(extended.Shown);
        Assert.Equal((0, 1), (extended.Hidden, extended.OwnHidden));
        var bedtime = new Observed();
        Enforcer(true, bedtime).Evaluate(today.AddHours(22));
        Assert.Single(bedtime.Shown);
        Assert.Equal(1, bedtime.WorkstationLocks);

        Assert.Equal(0, _store.BonusMinutesOn(today.AddDays(1)));
    }

    public void Dispose()
    {
        _store.Dispose();
        try { Directory.Delete(_dir, recursive: true); } catch (Exception) { }
    }
}
