using FamilyShield.Agent.Services;
using Xunit;

namespace FamilyShield.Agent.Tests;

/// <summary>
/// Unit tests for the weekday/weekend cap and the extra minutes recorded locally for that day.
/// </summary>
public sealed class ScreenTimeEnforcerTests
{
    private static RuleSetSnapshot Rules(int daily, int? weekend = null, int bonus = 0) =>
        RuleSetMapper.FromDto(new RuleSetDto
        {
            ScreenTime = new ScreenTimeRuleDto { DailyLimitMinutes = daily, WeekendLimitMinutes = weekend },
            BonusMinutesToday = bonus,
        });

    [Fact]
    public void WeekdayLimitIncludesBonus()
    {
        Assert.Equal(150, ScreenTimeEnforcer.EffectiveLimit(Rules(120, 300), DayOfWeek.Monday, 30));
        Assert.Equal(150, ScreenTimeEnforcer.EffectiveLimit(Rules(120, 300), DayOfWeek.Friday, 30));
    }

    [Fact]
    public void WeekendOverrideLimitIncludesBonus()
    {
        Assert.Equal(330, ScreenTimeEnforcer.EffectiveLimit(Rules(120, 300), DayOfWeek.Saturday, 30));
        Assert.Equal(330, ScreenTimeEnforcer.EffectiveLimit(Rules(120, 300), DayOfWeek.Sunday, 30));
    }

    [Fact]
    public void WeekendFallsBackToDailyPlusBonus()
    {
        Assert.Equal(150, ScreenTimeEnforcer.EffectiveLimit(Rules(120, 0), DayOfWeek.Saturday, 30));
    }

    [Fact]
    public void RulesPayloadBonusIsIgnored()
    {
        Assert.Equal(120, ScreenTimeEnforcer.EffectiveLimit(Rules(120, 300, bonus: 60), DayOfWeek.Monday, 0));
        Assert.Equal(300, ScreenTimeEnforcer.EffectiveLimit(Rules(120, 300, bonus: 60), DayOfWeek.Saturday, 0));
    }

    [Fact]
    public void ExtraTimeCannotAddACapOrOverflowTheNoLimitThreshold()
    {
        Assert.Equal(0, ScreenTimeEnforcer.EffectiveLimit(Rules(0), DayOfWeek.Monday, 30));
        Assert.Equal(1440, ScreenTimeEnforcer.EffectiveLimit(Rules(120), DayOfWeek.Monday, int.MaxValue));
    }
}
