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
            _keys.Answered(looked: true);
        }
    }

    // An entry in between that the service didn't look at: too short, or no answer. Mutant: three anew after it.
    [Fact]
    public void AnEntryThatNobodyLookedAtGivesNoThreeAnew()
    {
        for (var i = 0; i < 3; i++)
        {
            Lose();
            Assert.True(_keys.Refuses());
        }
        for (var i = 0; i < 2; i++)
        {
            Lose();
            Assert.False(_keys.Refuses());
            _keys.Sent();
            _keys.Answered(looked: i == 1);
        }
        Lose();
        Assert.True(_keys.Refuses());
    }

    // "Enter" in an empty field after a loss. Mutants: use up one of the three; send it; go on without asking after the third.
    [Fact]
    public void AnEmptyFieldUsesUpNoneOfTheThree()
    {
        for (var i = 0; i < 5; i++)
        {
            Lose();
            Assert.True(_keys.Refuses(empty: true));
            Assert.False(_keys.Refuses(empty: true));
        }
        for (var i = 0; i < 3; i++)
        {
            Lose();
            Assert.True(_keys.Refuses());
        }
        Lose();
        Assert.True(_keys.Refuses(empty: true));
        Lose();
        Assert.False(_keys.Refuses());
    }

    // The page opens behind another program, so Windows never says that it lost the keys. Mutants: don't look; ask again after a
    // single look, which can fall into the opening; add up looks that weren't in a row.
    [Theory]
    [InlineData(true, false, false, true)]
    [InlineData(false, false, true)]
    [InlineData(false, false, true, false, true)]
    [InlineData(false)]
    public void LooksThatDontFindTheKeysCountAsALoss(bool refused, params bool[] looks)
    {
        foreach (var here in looks) _keys.Look(here);
        _keys.Digit();
        Assert.Equal(refused, _keys.Refuses());
    }

    // All digits are in, and the keys go away before "Enter". Mutants: look at a loss only until the last digit; count it as sent.
    [Fact]
    public void ALossBetweenTheLastDigitAndEnterIsRefused()
    {
        _now += 60_000;
        for (var i = 0; i < 6; i++) _keys.Digit();
        _keys.Gone();
        _keys.Back();
        Assert.True(_keys.Refuses());
        _keys.Emptied();
        for (var i = 0; i < 6; i++) _keys.Digit();
        Assert.False(_keys.Refuses());
    }

    // A wrong PIN without a loss goes to the service each time, and counts there. Mutant: ask for it again.
    [Fact]
    public void AWrongPinWithoutALossIsSentEachTime()
    {
        for (var i = 0; i < 5; i++)
        {
            _keys.Digit();
            Assert.False(_keys.Refuses());
            _keys.Sent();
            _keys.Answered(looked: true);
            _keys.Emptied();
        }
    }

    // Mutant: a loss while the service is asked refuses the next entry although the page had the keys again before it began.
    [Fact]
    public void AnEntryThatWasSentIsComplete()
    {
        _keys.Sent();
        Lose();
        _keys.Answered(looked: true);
        _keys.Emptied();
        Assert.False(_keys.Refuses());
    }

    // Mutant: forget that the other program still has the keys when the answer comes.
    [Fact]
    public void AnEntryThatBeginsWhileTheKeysAreAwayIsRefused()
    {
        _keys.Sent();
        _keys.Gone();
        _keys.Answered(looked: true);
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
