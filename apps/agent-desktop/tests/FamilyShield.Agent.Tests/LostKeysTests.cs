using FamilyShield.Agent.Services;
using Xunit;

namespace FamilyShield.Agent.Tests;

/// <summary>#1133: which entries of a PIN are asked for again. The page itself is looked at in <see cref="LockPageTests"/>.</summary>
public sealed class LostKeysTests
{
    private readonly LostKeys _keys;
    private long _now = 1_000_000;

    public LostKeysTests() => _keys = new LostKeys(() => _now);

    // Mutant: refuse the next entry as well.
    [Fact]
    public void OnlyTheEntryAfterALossIsRefused()
    {
        Assert.False(_keys.Refuses());
        Lose();
        Assert.True(_keys.Refuses());
        Assert.False(_keys.Refuses());
    }

    // Mutants: no limit; one more or one less; go on without a new count after an entry was sent.
    [Fact]
    public void TheFourthInARowIsSent()
    {
        foreach (var _ in Enumerable.Range(0, 2))
        {
            for (var i = 0; i < 3; i++)
            {
                Lose();
                Assert.True(_keys.Refuses());
            }
            Lose();
            Assert.False(_keys.Refuses());
            _keys.Sent();
            _keys.Answered();
        }
    }

    // Mutant: a loss while the service is asked refuses the next entry although the page had the keys again before it began.
    [Fact]
    public void AnEntryThatWasSentIsComplete()
    {
        _keys.Sent();
        Lose();
        _keys.Answered();
        _keys.Emptied();
        Assert.False(_keys.Refuses());
    }

    // Mutant: forget that the other program still has the keys when the answer comes.
    [Fact]
    public void AnEntryThatBeginsWhileTheKeysAreAwayIsRefused()
    {
        _keys.Sent();
        _keys.Gone();
        _keys.Answered();
        _keys.Emptied();
        _keys.Back();
        Assert.True(_keys.Refuses());
    }

    // Mutant: refuse a PIN that the person began anew.
    [Fact]
    public void AnEmptiedFieldBeginsANewEntry()
    {
        Lose();
        _keys.Emptied();
        Assert.False(_keys.Refuses());
    }

    // Mutants: no such time; one second more or less; look at the clock when the PIN is sent instead of at its first digit; count
    // from the first loss; let a second loss not begin it anew.
    [Theory]
    [InlineData(true, 10)]
    [InlineData(false, 9)]
    [InlineData(false, 5, -1, 8)]
    [InlineData(false, 9, 0, 9)]
    [InlineData(false, 9, 0, 9, -1, 20)]
    [InlineData(true, 9, 0, 10)]
    public void AfterTenQuietSecondsBeforeTheFirstDigitNothingIsMissing(bool sent, params int[] then)
    {
        // A number is seconds with the keys here, 0 is one more loss, -1 the first digit.
        Lose();
        foreach (var what in then)
        {
            if (what == 0) Lose();
            else if (what < 0) _keys.Digit();
            else _now += what * 1000;
        }
        _keys.Digit();
        Assert.Equal(!sent, _keys.Refuses());
    }

    // Mutant: let the ten seconds count for a part of the PIN too.
    [Fact]
    public void ALossWithDigitsInTheFieldAlwaysCounts()
    {
        _keys.Digit();
        _keys.Digit();
        Lose();
        _now += 60_000;
        _keys.Digit();
        Assert.True(_keys.Refuses());
    }

    // Mutant: count the time in which another program had the keys.
    [Fact]
    public void WhenOnlyTheDigitShowsThatTheKeysAreBackThereWereNoQuietSeconds()
    {
        _keys.Gone();
        _now += 60_000;
        _keys.Digit();
        Assert.True(_keys.Refuses());
    }

    // Mutant: ask only once for a page, so the second entry never gets its ten seconds.
    [Fact]
    public void AnotherEntryIsLookedAtAnew()
    {
        _keys.Digit();
        _keys.Emptied();
        Lose();
        _now += 10_000;
        _keys.Digit();
        Assert.False(_keys.Refuses());
    }

    private void Lose()
    {
        _keys.Gone();
        _keys.Back();
    }
}
