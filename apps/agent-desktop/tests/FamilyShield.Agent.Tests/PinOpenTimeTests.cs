using FamilyShield.Agent.Services;
using Microsoft.Extensions.Logging.Abstractions;
using Xunit;

namespace FamilyShield.Agent.Tests;

/// <summary>osra#2248: how long the computer stays open after the PIN. The rule is Android's (<c>PinOpenTime.kt</c>).</summary>
public sealed class PinOpenTimeTests
{
    private const string First = "first start";
    private static readonly PinEnded Locked = new(true, false);

    private static PinOpening Open(PinOpenChoice choice, long at = 5_000, string account = "S-1-A", PinOpening? before = null, PinEnded? ended = null, string id = "a") =>
        PinOpenTime.Open(choice, id, ended ?? Locked, account, before, at, First);

    // Mutants: count one minute more; count the date; take a restart for a short wait.
    [Theory]
    [InlineData(PinOpenChoice.minutes_15, 15)]
    [InlineData(PinOpenChoice.hour_1, 60)]
    public void TheTimeEndsByTheRunningClockAndWithEveryRestart(PinOpenChoice choice, int minutes)
    {
        var opening = Open(choice);
        Assert.False(PinOpenTime.IsOver(opening, 5_000, First));
        Assert.False(PinOpenTime.IsOver(opening, 5_000 + minutes * 60_000L - 1, First));
        Assert.True(PinOpenTime.IsOver(opening, 5_000 + minutes * 60_000L, First));
        Assert.True(PinOpenTime.IsOver(opening, 6_000, "second start"), "after a restart");
        Assert.True(PinOpenTime.IsOver(opening, 4_999, First), "the clock went back");
    }

    [Fact]
    public void WithoutAnEndItStaysOpenAlsoAfterARestart()
    {
        var opening = Open(PinOpenChoice.until_locked);
        Assert.Null(opening.Minutes);
        Assert.False(PinOpenTime.IsOver(opening, long.MaxValue, First));
        Assert.False(PinOpenTime.IsOver(opening, 0, "second start"));
    }

    // Mutants: open every account; forget what the first PIN ended; keep the first choice's end.
    [Fact]
    public void ASecondAccountOpensThatOneTooAndItsChoiceSetsTheEndForAll()
    {
        var first = Open(PinOpenChoice.hour_1, ended: new PinEnded(true, false, Bedtime: "2026-12-28"));
        var both = Open(PinOpenChoice.minutes_15, 65_000, "S-1-B", first, new PinEnded(false, true), "b");
        Assert.Equal(["S-1-A", "S-1-B"], both.Accounts);
        Assert.True(both.IsFor("s-1-b"));
        Assert.False(both.IsFor("S-1-C"));
        Assert.Equal(new PinEnded(true, true, "2026-12-28"), both.Ended);
        Assert.True(PinOpenTime.IsOver(both, 65_000 + 15 * 60_000, First));
        Assert.Equal(["S-1-A", "S-1-B"], Open(PinOpenChoice.hour_1, 70_000, "S-1-A", both).Accounts);
    }

    [Fact]
    public void AnOpeningThatIsOverAddsNothing()
    {
        var over = Open(PinOpenChoice.minutes_15, ended: new PinEnded(true, true));
        var next = Open(PinOpenChoice.hour_1, 5_000 + 15 * 60_000, "S-1-B", over, new PinEnded(false, false, UsedUpDay: "2026-12-28"));
        Assert.Equal(["S-1-B"], next.Accounts);
        Assert.Equal(new PinEnded(false, false, UsedUpDay: "2026-12-28"), next.Ended);
    }

    [Fact]
    public void WhatIsOverStaysOver()
    {
        var ended = new PinEnded(false, false, "2026-12-28", "2026-12-28");
        Assert.Equal(ended, PinOpenTime.ComesBack(ended, "2026-12-28", "2026-12-28"));
        Assert.False(PinOpenTime.ComesBack(ended, null, "2026-12-29").IsAnything);
        Assert.False(PinOpenTime.ComesBack(ended, "2026-12-29", "2026-12-29").IsAnything);
        Assert.True(PinOpenTime.ComesBack(ended with { Lock = true }, null, "2026-12-29").IsAnything);
    }

    [Fact]
    public void ANumberThatNobodyKnowsIsLeftOut()
    {
        Assert.Equal(250, PinOpenTime.PassedMs(1_000, First, 1_250, First));
        Assert.Null(PinOpenTime.PassedMs(1_000, First, 1_250, "second start"));
        Assert.Null(PinOpenTime.PassedMs(1_000, First, 999, First));
        Assert.Null(PinOpenTime.PassedMs(1_000, "", 1_250, ""));
    }

    private sealed class Disk
    {
        public string? Text;
        public Exception? OnRead, OnWrite;
        public PinOpenStore Store() => new(
            () => OnRead is null ? Text : throw OnRead,
            text => { if (OnWrite is not null) throw OnWrite; Text = text; }, NullLogger.Instance);
    }

    private static PinOpenState With(PinOpening opening, params PinOpenReport[] reports) => new(opening, reports);

    [Fact]
    public void TheRecordComesBackAsItWasWritten()
    {
        var disk = new Disk();
        var opening = Open(PinOpenChoice.until_locked, ended: new PinEnded(true, true, "2026-12-28", "2026-12-27"));
        disk.Store().Change(_ => With(opening, new PinOpenReport("a", null, null, 5_000, First), new PinOpenReport("a", null, true, 9_000, First)));
        var read = disk.Store().Now();
        Assert.False(read.Unreadable);
        Assert.Equal(opening.Accounts, read.Opening!.Accounts);
        Assert.Equal(opening with { Accounts = read.Opening.Accounts }, read.Opening);
        Assert.Equal([true, false], read.Reports.Select(report => report.IsOpening));
    }

    // Mutant: take any text that is JSON.
    [Theory]
    [InlineData("")]
    [InlineData("{")]
    [InlineData("null")]
    [InlineData("[]")]
    [InlineData("""{"opening":null}""")]
    [InlineData("""{"opening":{"id":"a","minutes":600,"atMs":1,"start":"s","ended":{},"accounts":["S"]},"reports":[]}""")]
    [InlineData("""{"opening":{"id":"a","minutes":15,"atMs":1,"start":"s","ended":{},"accounts":[]},"reports":[]}""")]
    [InlineData("""{"opening":{"id":"a","minutes":15,"atMs":1,"start":"s","accounts":["S"]},"reports":[]}""")]
    [InlineData("""{"opening":{"id":"a","minutes":15,"atMs":-1,"start":"s","ended":{},"accounts":["S"]},"reports":[]}""")]
    public void ADamagedRecordOpensNothing(string text)
    {
        var state = new Disk { Text = text }.Store().Now();
        Assert.True(state.Unreadable);
        Assert.Null(state.Opening);
    }

    // Mutants: hold the change although the disk refused it; write over a file that another program holds.
    [Fact]
    public void AChangeHoldsOnlyOnceItIsOnTheDisk()
    {
        var disk = new Disk { OnWrite = new IOException() };
        Assert.Throws<IOException>(() => disk.Store().Change(_ => With(Open(PinOpenChoice.hour_1))));
        Assert.Null(disk.Text);

        disk = new Disk { Text = "kept", OnRead = new IOException() };
        Assert.True(disk.Store().Now().Unreadable);
        Assert.Throws<IOException>(() => disk.Store().Change(_ => With(Open(PinOpenChoice.hour_1))));
        Assert.Equal("kept", disk.Text);
    }

    // Mutant: read outside the lock. Two answers at the same moment would then lose one.
    [Fact]
    public void ReadingAndWritingAreOneStep()
    {
        var disk = new Disk();
        var store = disk.Store();
        store.Change(_ => PinOpenState.Empty with { Reports = [] });
        Parallel.For(0, 30, i => store.Change(state =>
        {
            Thread.Sleep(1);
            return state with { Reports = [.. state.Reports, new PinOpenReport($"r{i}", 15, null, i, First)] };
        }));
        Assert.Equal(30, store.Now().Reports.Count);
    }

    [Fact]
    public void WhenTheServerIsAwayForLongTheOldestOpeningGoesWithBothItsReports()
    {
        var store = new Disk().Store();
        var reports = Enumerable.Range(0, 25).SelectMany(i => new[]
            { new PinOpenReport($"r{i}", 15, null, i, First), new PinOpenReport($"r{i}", 15, true, i, First) }).ToArray();
        var kept = store.Change(_ => new PinOpenState(null, reports)).Reports;
        Assert.Equal(PinOpenStore.MaxReports, kept.Count);
        Assert.Equal("r5", kept[0].Id);
        Assert.True(kept[0].IsOpening);
    }
}
