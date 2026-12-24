using FamilyShield.Agent.Services;
using Xunit;

namespace FamilyShield.Agent.Tests;

/// <summary>
/// #2032: the Windows SOS delivery numbers and rules, kept in step with Android (#1507) and with the
/// answers on #2032: 60 s for a new press, 1.5 s at most for the last fix, 10 s for a fresh follow-up,
/// 24 h give-up, retries by the waiting SOS's own number.
/// </summary>
public sealed class SosDeliveryPolicyTests
{
    [Fact]
    public void TheAgreedNumbersArePinned()
    {
        Assert.Equal(60_000, SosDeliveryPolicy.TapThrottleMs);
        Assert.Equal(1_500, SosDeliveryPolicy.LastFixBudgetMs);
        Assert.Equal(10_000, SosDeliveryPolicy.FreshFixBudgetMs);
        Assert.Equal(24L * 60 * 60 * 1000, SosDeliveryPolicy.GiveUpAfterMs);
        Assert.Equal(30L * 60 * 1000, SosDeliveryPolicy.FreshWindowMs);
    }

    [Theory]
    [InlineData(200, SosPostKind.delivered)]
    [InlineData(201, SosPostKind.delivered)]
    [InlineData(null, SosPostKind.retry)]
    [InlineData(408, SosPostKind.retry)]
    [InlineData(429, SosPostKind.retry)]
    [InlineData(401, SosPostKind.retry)]
    [InlineData(403, SosPostKind.retry)]
    [InlineData(500, SosPostKind.retry)]
    [InlineData(503, SosPostKind.retry)]
    [InlineData(400, SosPostKind.refused)]
    [InlineData(404, SosPostKind.refused)]
    [InlineData(409, SosPostKind.refused)]
    [InlineData(422, SosPostKind.refused)]
    [InlineData(301, SosPostKind.refused)]
    public void AnswersAreClassifiedAsDeliveredRetryOrTerminalRefusal(int? status, SosPostKind expected)
    {
        Assert.Equal(expected, SosDeliveryPolicy.Classify(status));
        Assert.Equal(expected, new SosPostResult(status).Kind);
    }

    [Fact]
    public void RetryGapsGrowFromTwoSecondsToSixtySecondsThenFiveMinutesAfterThirtyMinutes()
    {
        double none = 0.0;
        Assert.Equal(2_000, SosDeliveryPolicy.DelayMs(0, 1_000, none));
        Assert.Equal(4_000, SosDeliveryPolicy.DelayMs(1, 10_000, none));
        Assert.Equal(10_000, SosDeliveryPolicy.DelayMs(2, 20_000, none));
        Assert.Equal(20_000, SosDeliveryPolicy.DelayMs(3, 40_000, none));
        Assert.Equal(40_000, SosDeliveryPolicy.DelayMs(4, 60_000, none));
        Assert.Equal(60_000, SosDeliveryPolicy.DelayMs(5, 90_000, none));
        Assert.Equal(60_000, SosDeliveryPolicy.DelayMs(9, 90_000, none));
        Assert.Equal(300_000, SosDeliveryPolicy.DelayMs(0, SosDeliveryPolicy.FreshWindowMs, none));
    }

    [Fact]
    public void JitterStaysWithinTwentyPercentOfTheGap()
    {
        Assert.Equal(2_400, SosDeliveryPolicy.DelayMs(0, 1_000, 1.0));
        Assert.Equal(1_600, SosDeliveryPolicy.DelayMs(0, 1_000, -1.0));
        Assert.Equal(72_000, SosDeliveryPolicy.DelayMs(5, 90_000, 1.0));
        Assert.True(SosDeliveryPolicy.DelayMs(0, 1_000, -5.0) >= 1_000); // out-of-range jitter is clamped, never negative
    }

    [Fact]
    public void GiveUpIsAtTwentyFourHoursAndAClockSetBackwardsIsNeverExpired()
    {
        Assert.True(SosDeliveryPolicy.ShouldKeepRetrying(0));
        Assert.True(SosDeliveryPolicy.ShouldKeepRetrying(SosDeliveryPolicy.GiveUpAfterMs - 1));
        Assert.False(SosDeliveryPolicy.ShouldKeepRetrying(SosDeliveryPolicy.GiveUpAfterMs));
        Assert.True(SosDeliveryPolicy.ShouldKeepRetrying(-3_600_000));
    }

    [Fact]
    public void DedupeKeyIsOneStableKeyPerPress()
    {
        Assert.Equal("sos:dev-9:1766000000000", SosDeliveryPolicy.DedupeKey("dev-9", 1_766_000_000_000));
        Assert.Equal("sos:unknown:1766000000000", SosDeliveryPolicy.DedupeKey(null, 1_766_000_000_000));
        Assert.Equal("sos:unknown:1766000000000", SosDeliveryPolicy.DedupeKey("  ", 1_766_000_000_000));
    }
}
