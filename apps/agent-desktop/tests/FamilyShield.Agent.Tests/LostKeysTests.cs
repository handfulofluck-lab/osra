using FamilyShield.Agent.Services;
using Xunit;

namespace FamilyShield.Agent.Tests;

/// <summary>#1133: which entries of a PIN are asked for again. The page itself is looked at in <see cref="LockPageTests"/>.</summary>
public sealed class LostKeysTests
{
    private readonly LostKeys _keys = new();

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

    private void Lose()
    {
        _keys.Gone();
        _keys.Back();
    }
}
