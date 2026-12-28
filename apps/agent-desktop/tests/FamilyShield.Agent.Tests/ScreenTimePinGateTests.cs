using FamilyShield.Agent.Services;
using Microsoft.Extensions.Logging.Abstractions;
using Xunit;

namespace FamilyShield.Agent.Tests;

/// <summary>
/// Tests for the desktop audit finding 1 gate in <see cref="ScreenTimeEnforcer"/>: without a
/// per-install parent PIN, bedtime and the daily screen-time cap refuse to arm; with one, the
/// overlay carries exactly that PIN and the workstation lock still happens at bedtime.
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
        public List<string> ShownPins { get; } = [];
        public int Hidden { get; set; }
        public int WorkstationLocks { get; set; }
    }

    private ScreenTimeEnforcer Enforcer(string? parentPin, Observed observed)
    {
        var enforcer = new ScreenTimeEnforcer(
            NullLogger<ScreenTimeEnforcer>.Instance, _store, new AgentConfig { ParentPin = parentPin });
        enforcer.ShowOverlay = (pin, _, _) =>
        {
            observed.ShownPins.Add(pin);
            return true;
        };
        enforcer.HideOverlay = () => observed.Hidden++;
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

    // #2024. Mutant: drop the ServicePaused check.
    [Fact]
    public void ALimitThatIsShowingGoesAwayWhenThePlanIsPaused()
    {
        SyncRules(bedtimeStart: "21:00", bedtimeEnd: "07:00");
        var observed = new Observed();
        var enforcer = Enforcer(ParentPinPolicy.Hash("4821"), observed);
        enforcer.Evaluate(BedtimeNow);
        Assert.Single(observed.ShownPins);

        var paused = new RuleSetDto { Service = "paused", ServiceVersion = 1, ScreenTime = new ScreenTimeRuleDto { BedtimeStart = "21:00", BedtimeEnd = "07:00" } };
        _store.Sync(paused);
        var hidden = observed.Hidden;
        enforcer.Evaluate(BedtimeNow);
        Assert.Single(observed.ShownPins);
        Assert.Equal(1, observed.WorkstationLocks);
        Assert.Equal(hidden + 1, observed.Hidden);
    }

    [Fact]
    public void BedtimeRefusesToArmWithoutAParentPin()
    {
        SyncRules(bedtimeStart: "21:00", bedtimeEnd: "07:00");
        var observed = new Observed();
        var enforcer = Enforcer(null, observed);

        enforcer.Evaluate(BedtimeNow);

        Assert.Empty(observed.ShownPins);
        Assert.Equal(0, observed.WorkstationLocks);
        Assert.True(observed.Hidden >= 1);
        Assert.Equal("screen_time", enforcer.LastArmRefusal);
    }

    [Fact]
    public void BedtimeArmsWithTheConfiguredPinHash()
    {
        SyncRules(bedtimeStart: "21:00", bedtimeEnd: "07:00");
        var observed = new Observed();
        var pinHash = ParentPinPolicy.Hash("4821");
        var enforcer = Enforcer(pinHash, observed);

        enforcer.Evaluate(BedtimeNow);

        var shown = Assert.Single(observed.ShownPins);
        Assert.Equal(pinHash, shown);
        Assert.True(ParentPinPolicy.Matches(shown, "4821"));
        Assert.Equal(1, observed.WorkstationLocks);
        Assert.Null(enforcer.LastArmRefusal);
    }

    [Fact]
    public void PlaintextPinDoesNotArmBedtime()
    {
        SyncRules(bedtimeStart: "21:00", bedtimeEnd: "07:00");
        var observed = new Observed();
        var enforcer = Enforcer("4821", observed);

        enforcer.Evaluate(BedtimeNow);

        Assert.Empty(observed.ShownPins);
        Assert.Equal(0, observed.WorkstationLocks);
        Assert.Equal("screen_time", enforcer.LastArmRefusal);
    }

    [Fact]
    public void LegacyDefaultPinDoesNotArmBedtime()
    {
        SyncRules(bedtimeStart: "21:00", bedtimeEnd: "07:00");
        var observed = new Observed();
        var enforcer = Enforcer(ParentPinPolicy.LegacyDefault, observed);

        enforcer.Evaluate(BedtimeNow);

        Assert.Empty(observed.ShownPins);
        Assert.Equal(0, observed.WorkstationLocks);
        Assert.Equal("screen_time", enforcer.LastArmRefusal);
    }

    [Fact]
    public void ScreenTimeCapRefusesToArmWithoutAParentPin()
    {
        SyncRules(dailyLimitMinutes: 60);
        _store.AddAppMinutes("chrome", 90);
        var observed = new Observed();
        var enforcer = Enforcer(null, observed);

        enforcer.Evaluate(DaytimeNow);

        Assert.Empty(observed.ShownPins);
        Assert.Equal("screen_time", enforcer.LastArmRefusal);
    }

    [Fact]
    public void ScreenTimeCapArmsWithTheConfiguredPinHash()
    {
        SyncRules(dailyLimitMinutes: 60);
        _store.AddAppMinutes("chrome", 90);
        var observed = new Observed();
        var pinHash = ParentPinPolicy.Hash("4821");
        var enforcer = Enforcer(pinHash, observed);

        enforcer.Evaluate(DaytimeNow);

        var shown = Assert.Single(observed.ShownPins);
        Assert.Equal(pinHash, shown);
        Assert.True(ParentPinPolicy.Matches(shown, "4821"));
        Assert.Null(enforcer.LastArmRefusal);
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
        var pinHash = ParentPinPolicy.Hash("4821");

        SyncRules(
            dailyLimitMinutes: 60,
            weekendLimitMinutes: 1440,
            bedtimeStart: "21:00",
            bedtimeEnd: "07:00");
        _store.AddAppMinutes("chrome", 1440);

        var satDayObs = new Observed();
        Enforcer(pinHash, satDayObs).Evaluate(saturdayDay);
        Assert.Empty(satDayObs.ShownPins);
        Assert.True(satDayObs.Hidden >= 1);

        var satBedObs = new Observed();
        Enforcer(pinHash, satBedObs).Evaluate(saturdayBedtime);
        Assert.Equal(pinHash, Assert.Single(satBedObs.ShownPins));
        Assert.Equal(1, satBedObs.WorkstationLocks);

        var monDayObs = new Observed();
        Enforcer(pinHash, monDayObs).Evaluate(mondayDay);
        Assert.Equal(pinHash, Assert.Single(monDayObs.ShownPins));
    }

    // Mutants: reading the server total bypasses the first cap. Reading all local
    // grants bypasses it too. Moving the daily bypass above bedtime skips the lock.
    [Fact]
    public void RestOfTodayUsesOnlyThatDaysLocalGrantAndPreservesBedtime()
    {
        var today = DateTime.Today;
        var yesterday = today.AddDays(-1);
        var pinHash = ParentPinPolicy.Hash("4821");
        SyncRules(dailyLimitMinutes: 60, bonusMinutesToday: 1440,
            bedtimeStart: "21:00", bedtimeEnd: "07:00");
        _store.AddAppMinutes("chrome", 90);
        _store.AddBonusMinutes(1440, yesterday);
        var ordinary = new Observed();
        Enforcer(pinHash, ordinary).Evaluate(today.AddHours(12));
        Assert.Single(ordinary.ShownPins);

        _store.AddBonusMinutes(1440, today);
        var extended = new Observed();
        Enforcer(pinHash, extended).Evaluate(today.AddHours(12));
        Assert.Empty(extended.ShownPins);
        Assert.True(extended.Hidden >= 1);
        var bedtime = new Observed();
        Enforcer(pinHash, bedtime).Evaluate(today.AddHours(22));
        Assert.Single(bedtime.ShownPins);
        Assert.Equal(1, bedtime.WorkstationLocks);

        Assert.Equal(0, _store.BonusMinutesOn(today.AddDays(1)));
    }

    public void Dispose()
    {
        _store.Dispose();
        try { Directory.Delete(_dir, recursive: true); } catch (Exception) { }
    }
}
