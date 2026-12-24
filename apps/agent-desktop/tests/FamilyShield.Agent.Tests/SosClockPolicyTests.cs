using FamilyShield.Agent.Services;
using Xunit;

namespace FamilyShield.Agent.Tests;

/// <summary>
/// #2032: how long a waiting SOS has waited. Within one start of the computer the sleep-counting clock
/// decides; after a restart, or when the clocks disagree by more than the tolerance, the wait is not
/// certain and is left out (an SOS never looks older than it is).
/// </summary>
public sealed class SosClockPolicyTests
{
    private const long Wall0 = 1_766_000_000_000;
    private const long Tick0 = 5_000_000;

    [Fact]
    public void WithinOneBootTheSleepCountingClockGivesTheWait()
    {
        var tap = new SosTapMoment(Wall0, Tick0);
        Assert.Equal(45_000, SosClockPolicy.WaitedMs(tap, Wall0 + 45_000, Tick0 + 45_000));
        Assert.Equal(0, SosClockPolicy.WaitedMs(tap, Wall0, Tick0));
    }

    [Fact]
    public void WithinOneBootTheWallClockJumpingByASecondsizedStepDoesNotChangeTheWait()
    {
        var tap = new SosTapMoment(Wall0, Tick0);
        // NTP steps the wall clock by 5 s while only 20 s passed on the boot clock.
        Assert.Equal(20_000, SosClockPolicy.WaitedMs(tap, Wall0 + 25_000, Tick0 + 20_000));
        Assert.Equal(20_000, SosClockPolicy.AgeMs(tap, Wall0 + 25_000, Tick0 + 20_000));
    }

    [Fact]
    public void ARestartMakesTheWaitUncertainAndTheAgeFallsBackToTheWallClock()
    {
        var tap = new SosTapMoment(Wall0, Tick0);
        // After a restart the boot clock is smaller than at the tap: the wait is not certain.
        Assert.Null(SosClockPolicy.WaitedMs(tap, Wall0 + 60_000, 3_000));
        Assert.Equal(60_000, SosClockPolicy.AgeMs(tap, Wall0 + 60_000, 3_000));
    }

    [Fact]
    public void ARestartLongEnoughToPassTheOldTickIsStillDetectedByTheBootDrift()
    {
        var tap = new SosTapMoment(Wall0, Tick0);
        // Restart, then the computer has been up for 10 minutes: the tick is now higher than at the tap,
        // but the estimated boot time moved by more than the tolerance (the time it was off).
        var nowTick = Tick0 + 600_000;
        var nowWall = Wall0 + 10 * 60_000 + 90_000; // 90 s spent off/restarting
        Assert.Null(SosClockPolicy.WaitedMs(tap, nowWall, nowTick));
        Assert.Equal(nowWall - Wall0, SosClockPolicy.AgeMs(tap, nowWall, nowTick));
    }

    [Fact]
    public void AWallClockStepBeyondTheToleranceLeavesTheWaitOut()
    {
        var tap = new SosTapMoment(Wall0, Tick0);
        Assert.Null(SosClockPolicy.WaitedMs(tap, Wall0 + 3_600_000, Tick0 + 10_000));
    }

    [Fact]
    public void AClockSetBackwardsGivesANegativeAgeThatCountsAsFresh()
    {
        var tap = new SosTapMoment(Wall0, Tick0);
        // Restart plus the wall clock two hours back: age is negative and the 24-hour rule treats it as fresh.
        Assert.True(SosClockPolicy.AgeMs(tap, Wall0 - 7_200_000, 1_000) < 0);
        Assert.True(SosDeliveryPolicy.ShouldKeepRetrying(SosClockPolicy.AgeMs(tap, Wall0 - 7_200_000, 1_000)));
    }

    [Fact]
    public void TheBootDriftToleranceIsTwentySeconds()
    {
        var tap = new SosTapMoment(Wall0, Tick0);
        Assert.Equal(10_000, SosClockPolicy.WaitedMs(tap, Wall0 + 10_000 + 20_000, Tick0 + 10_000));
        Assert.Null(SosClockPolicy.WaitedMs(tap, Wall0 + 10_000 + 20_001, Tick0 + 10_000));
    }
}
