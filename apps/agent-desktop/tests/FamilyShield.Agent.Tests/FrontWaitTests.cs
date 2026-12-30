using OSRA.Service.LockScreen;
using Xunit;

namespace FamilyShield.Agent.Tests;

/// <summary>#1133: when the lock page's helper takes the front for the page.</summary>
public sealed class FrontWaitTests
{
    // Mutants: help at once, so the page never tries by itself; help at every look; never get slower; go on after the page is back.
    [Fact]
    public void ItGivesThePageTimeAndThenHelpsLessAndLessOften()
    {
        var wait = new FrontWait();
        var helped = new List<int>();
        for (var ms = 0; ms <= 10_000; ms += 100)
            if (wait.Help(away: true, TimeSpan.FromMilliseconds(ms))) helped.Add(ms);
        Assert.Equal([600, 1100, 1600, 2100, 2600, 3100, 3600, 4100, 4600, 5100, 7100, 9100], helped);
        Assert.Equal(TimeSpan.FromSeconds(10), wait.Lasted(TimeSpan.FromSeconds(10)));

        Assert.False(wait.Help(away: false, TimeSpan.FromMilliseconds(10_100)));
        Assert.Equal(0, wait.Helped);
        Assert.False(wait.Help(away: true, TimeSpan.FromMilliseconds(10_200)));
        Assert.False(wait.Help(away: true, TimeSpan.FromMilliseconds(10_700)));
        Assert.True(wait.Help(away: true, TimeSpan.FromMilliseconds(10_800)));
    }
}
