using OSRA.Service.LockScreen;
using Xunit;

namespace FamilyShield.Agent.Tests;

/// <summary>#1133: what the log says when the lock page wasn't in front for long.</summary>
public sealed class FrontWatchTests
{
    // Mutants: a line for a short time; one at every look; none for the end; no pause between two; forget the time between two losses.
    [Fact]
    public void OnlyALongTimeIsWrittenAndItsEnd()
    {
        var time = new FrontTime();
        var lines = new List<string>();
        void Between(int from, int to, bool away)
        {
            for (var ms = from; ms < to; ms += 100)
                if (time.Look(away, TimeSpan.FromMilliseconds(ms), () => "a.exe") is { } line) lines.Add($"{ms}: {line}");
        }

        Between(0, 2_900, away: true);
        Between(2_900, 3_000, away: false);
        Assert.Empty(lines);
        Between(3_000, 9_000, away: true);
        Between(9_000, 10_000, away: false);
        Assert.Equal(["6000: not there after 3000 ms, a.exe", "9000: back after 6000 ms"], lines);
        Between(10_000, 20_000, away: true);
        Between(20_000, 62_000, away: false);
        Assert.Equal(2, lines.Count);
        Between(62_000, 67_000, away: true);
        Assert.Equal("66000: not there after 4000 ms, a.exe", lines[^1]);
        Assert.Equal(3, lines.Count);
    }
}
