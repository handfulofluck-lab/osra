using System.Globalization;
using System.Net;
using System.Text.Json;
using FamilyShield.Agent.Services;
using Microsoft.Extensions.Logging.Abstractions;
using Xunit;

namespace FamilyShield.Agent.Tests;

/// <summary>osra#2248: what the service does with the time that a parent chose after the PIN.</summary>
public sealed class PinOpeningsTests
{
    private const string Child = "S-1-5-21-1", Other = "S-1-5-21-2";
    private const long Minute = 60_000;
    private static readonly PinEnded ALock = new(Lock: true, Pause: false);

    private string? _file;
    private bool _diskFull;
    private long _now = 1_000;
    private string _start = "a";

    private PinOpenStore Store() => new(() => _file, text => _file = _diskFull ? throw new IOException("full") : text, NullLogger.Instance);
    private PinOpenings New() => new(Store(), () => _now, () => _start, NullLogger.Instance);
    private IReadOnlyList<PinOpenReport> Reports => Store().Now().Reports;

    // Mutants: open although the disk is full; open for everybody; forget the report.
    [Fact]
    public void ItIsStoredBeforeAnythingOpensAndOnlyForThisAccount()
    {
        var openings = New();
        _diskFull = true;
        Assert.False(openings.Open(PinOpenChoice.hour_1, ALock, Child));
        Assert.False(openings.IsFor(Child));
        _diskFull = false;
        Assert.True(openings.Open(PinOpenChoice.hour_1, ALock, Child));
        Assert.True(openings.IsFor(Child));
        Assert.False(openings.IsFor(Other));
        var report = Assert.Single(Reports);
        Assert.Equal((true, 60, (bool?)null), (report.IsOpening, report.OpenMinutes, report.Locked));
    }

    // Mutants: end it twice; end it a minute early; end "until a parent locks it again".
    [Fact]
    public void TheTimeEndsOnceAndIsReported()
    {
        var openings = New();
        openings.Open(PinOpenChoice.minutes_15, ALock, Child);
        _now += 15 * Minute - 1;
        Assert.Null(openings.TakeIfOver(DueTimes.None));
        _now += 1;
        Assert.False(openings.IsFor(Child)); // already before the service's next look
        Assert.Equal(ALock, openings.TakeIfOver(DueTimes.None)!.Ended);
        Assert.Null(openings.TakeIfOver(DueTimes.None));
        Assert.Equal([null, true], Reports.Select(report => report.Locked));

        openings.Open(PinOpenChoice.until_locked, ALock, Child);
        _now += 100_000 * Minute;
        Assert.Null(openings.TakeIfOver(DueTimes.None));
        Assert.True(openings.IsFor(Child));
    }

    // Mutants: go on with the old time after a full disk; never write the end; lose its report.
    [Fact]
    public void AnEndThatCannotBeStoredIsAnEndAllTheSameAndIsWrittenLater()
    {
        var openings = New();
        openings.Open(PinOpenChoice.minutes_15, ALock, Child);
        _now += 15 * Minute;
        _diskFull = true;
        Assert.NotNull(openings.TakeIfOver(DueTimes.None));
        Assert.False(openings.IsFor(Child));
        Assert.Null(openings.TakeIfOver(DueTimes.None));
        Assert.NotNull(Store().Now().Opening);
        _diskFull = false;
        Assert.Null(openings.TakeIfOver(DueTimes.None));
        Assert.Null(Store().Now().Opening);
        Assert.Equal(2, Reports.Count);
        Assert.Null(openings.TakeIfOver(DueTimes.None));
        Assert.Equal(2, Reports.Count);
    }

    // Mutants: let a time go on after a new start of the service; let "until a parent locks it again" end with it.
    [Theory]
    [InlineData(PinOpenChoice.minutes_15, false)]
    [InlineData(PinOpenChoice.hour_1, false)]
    [InlineData(PinOpenChoice.until_locked, true)]
    public void OnlyTheOpeningWithoutAnEndOutlivesANewStart(PinOpenChoice choice, bool goesOn)
    {
        New().Open(choice, ALock, Child);
        var again = New();
        Assert.Equal(goesOn, again.IsFor(Child));
        Assert.Equal(goesOn, again.TakeIfOver(DueTimes.None) is null);
        Assert.Equal(goesOn, again.IsFor(Child));
        (_start, _now) = ("b", 5);
        Assert.Equal(goesOn, New().IsFor(Child));
    }

    // Mutants: go on after the parent's next word; report a Lock that the server sent itself.
    [Theory]
    [InlineData(TrayMessageKind.@lock, false, false)]
    [InlineData(TrayMessageKind.pause, false, false)]
    [InlineData(TrayMessageKind.unlock, false, false)]
    [InlineData(TrayMessageKind.resume, false, false)]
    [InlineData(TrayMessageKind.wind_down, false, true)]
    [InlineData(TrayMessageKind.ring, true, false)]
    public void TheParentsNextWordEndsIt(TrayMessageKind kind, bool goesOn, bool reported)
    {
        var openings = New();
        openings.Open(PinOpenChoice.until_locked, ALock, Child);
        openings.OnCommand(kind);
        Assert.Equal(goesOn, openings.IsFor(Child));
        Assert.Equal(goesOn, New().IsFor(Child));
        Assert.Equal(reported ? [null, false] : [null], Reports.Select(report => report.Locked));
    }

    // Mutants: send the second before the first; drop one that waits; keep one that the server refuses for good; send 0 for "not known".
    [Fact]
    public async Task ReportsGoInOrderAndWaitForAnAnswer()
    {
        var openings = New();
        openings.Open(PinOpenChoice.minutes_15, ALock, Child);
        _now += 15 * Minute;
        openings.TakeIfOver(DueTimes.None);
        _now += 2 * Minute;
        var sent = new List<(bool, long?)>();
        HttpStatusCode? answer = null;
        Task Send() => openings.Send((report, waited) =>
        {
            sent.Add((report.IsOpening, waited));
            return Task.FromResult(answer);
        }, CancellationToken.None);

        await Send();
        answer = HttpStatusCode.ServiceUnavailable;
        await Send();
        Assert.Equal([(true, 17 * Minute), (true, 17 * Minute)], sent);
        Assert.True(openings.Holds("lock") && openings.Holds("pause") && openings.Holds("pause_internet"));
        Assert.False(openings.Holds("unlock") || openings.Holds("resume") || openings.Holds("sync_rules"));

        sent.Clear();
        answer = HttpStatusCode.NoContent;
        await Send();
        Assert.Equal([(true, 17 * Minute), (false, 2 * Minute)], sent);
        Assert.Empty(Reports);
        Assert.False(openings.Holds("lock"));

        openings.Open(PinOpenChoice.until_locked, ALock, Child);
        (_start, _now) = ("b", 5);
        openings = New();
        sent.Clear();
        answer = HttpStatusCode.BadRequest;
        await Send();
        Assert.Equal([(true, null)], sent);
        Assert.Empty(Reports);
    }

    // Mutant: a disk that is full after the PIN keeps every Lock from the phone away.
    [Fact]
    public async Task AFullDiskKeepsNoLockAway()
    {
        var openings = New();
        openings.Open(PinOpenChoice.until_locked, ALock, Child);
        _diskFull = true;
        var sent = 0;
        Task Send() => openings.Send((_, _) =>
        {
            sent++;
            return Task.FromResult<HttpStatusCode?>(HttpStatusCode.NoContent);
        }, CancellationToken.None);
        await Send();
        await Send();
        Assert.Equal(1, sent);
        Assert.False(openings.Holds("lock"));
        openings.OnCommand(TrayMessageKind.@lock);
        Assert.False(openings.IsFor(Child));
        _diskFull = false;
        openings.TakeIfOver(DueTimes.None);
        Assert.False(New().IsFor(Child));
    }

    // Mutants: open it again with the next start, after the parent has locked; forget the earlier family's reports only here.
    [Fact]
    public void ARecordThatCouldNotBeOpenedIsOver()
    {
        New().Open(PinOpenChoice.until_locked, ALock, Child);
        var held = true;
        var store = new PinOpenStore(() => held ? throw new IOException("held") : _file, text => _file = text, NullLogger.Instance);
        var openings = new PinOpenings(store, () => _now, () => _start, NullLogger.Instance);
        Assert.False(openings.IsFor(Child));
        openings.TakeIfOver(DueTimes.None);
        held = false;
        openings.TakeIfOver(DueTimes.None);
        Assert.False(New().IsFor(Child));

        openings.Open(PinOpenChoice.until_locked, ALock, Child);
        held = true;
        openings.NewPairing();
        Assert.False(openings.Holds("lock"));
        held = false;
        openings.TakeIfOver(DueTimes.None);
        Assert.Empty(Reports);
    }

    [Theory]
    [InlineData(200, true)]
    [InlineData(204, true)]
    [InlineData(400, true)]
    [InlineData(404, true)]
    [InlineData(401, false)]
    [InlineData(403, false)]
    [InlineData(408, false)]
    [InlineData(428, false)]
    [InlineData(429, false)]
    [InlineData(500, false)]
    [InlineData(503, false)]
    public void WhatTheServerMeans(int status, bool settled) => Assert.Equal(settled, PinOpenings.IsSettled((HttpStatusCode)status));

    // Mutant: an earlier family's opening or its reports go to the new one.
    [Fact]
    public void ANewPairingBeginsEmpty()
    {
        var openings = New();
        openings.Open(PinOpenChoice.until_locked, ALock, Child);
        openings.NewPairing();
        Assert.False(openings.IsFor(Child));
        Assert.Empty(Reports);
        Assert.False(New().IsFor(Child));
    }

    // Mutants: bring nothing back; bring back a lock that the parent has ended meanwhile; count the tray's end from the open time.
    [Fact]
    public void WhatThePinEndedStandsAgain()
    {
        var now = new DateTime(2026, 12, 28, 12, 0, 0, DateTimeKind.Utc);
        var state = new DesktopRestrictionState();
        void Send(TrayMessageKind kind)
        {
            state.ObserveDevice(new TrayMessage(kind), now);
            state.Observe(7, new TrayMessage(kind), now);
        }
        Send(TrayMessageKind.@lock);
        state.MarkConnected(7, now);
        Assert.Equal(ALock, state.Standing(7, now));
        state.OpenedWithPin(7);
        Assert.Equal(PinEnded.Nothing, state.Standing(7, now));
        state.MarkDisconnected(7, now);
        now = now.AddMinutes(15);
        Assert.Equal([7], state.CloseAgain(now));
        Assert.Empty(state.CloseAgain(now));
        Assert.Equal(PageReason.Locked, state.PageFor(7, now));
        Assert.Equal(TrayMessageKind.@lock, Assert.Single(state.MessagesFor(7, now)).Kind);
        Assert.False(state.NeedsFallback(7, now.AddSeconds(5)));

        state.OpenedWithPin(7);
        Send(TrayMessageKind.unlock);
        Assert.Empty(state.CloseAgain(now));
        Assert.Null(state.PageFor(7, now));
        Send(TrayMessageKind.pause);
        Assert.True(state.Standing(7, now).Pause);
    }

    private static readonly DueTimes Tonight = new(Released: false, Bedtime: "2026-12-28 21:00-07:00", UsedUpDay: "2026-12-28");
    private static readonly PinEnded ThisNight = new(Lock: false, Pause: false, Tonight.Bedtime, Tonight.UsedUpDay);

    // Mutants: end every bedtime, not only tonight's; end it in every account; keep it ended after the time; report "not locked".
    [Fact]
    public void TheNightAndTheDayStayEndedAsLongAsTheComputerIsOpen()
    {
        var openings = New();
        openings.Open(PinOpenChoice.hour_1, ThisNight, Child);
        Assert.Equal(PageDue.none, Tonight.Without(openings.EndedFor(Child)).Page);
        Assert.Equal(PageDue.bedtime, Tonight.Without(openings.EndedFor(Other)).Page);
        Assert.Equal(PageDue.bedtime, (Tonight with { Bedtime = "2026-12-29 21:00-07:00" }).Without(openings.EndedFor(Child)).Page);
        Assert.Equal(PageDue.used_up, (Tonight with { UsedUpDay = "2026-12-29" }).Without(openings.EndedFor(Child)).Page);
        Assert.Equal(PageDue.released, new DueTimes(Released: true).Without(openings.EndedFor(Child)).Page);
        _now += 60 * Minute;
        Assert.Equal(PageDue.bedtime, Tonight.Without(openings.EndedFor(Child)).Page);
        openings.TakeIfOver(Tonight);
        Assert.True(Reports[^1].Locked);

        openings.Open(PinOpenChoice.minutes_15, ThisNight, Child);
        _now += 15 * Minute;
        openings.TakeIfOver(DueTimes.None); // the night has ended meanwhile
        Assert.False(Reports[^1].Locked);
    }

    // Mutants: bring the bedtime back with the parent's Unlock, or with the next start; keep it ended after a Lock; let what
    // is left of the opening open a later lock, or a second report about its end.
    [Theory]
    [InlineData(TrayMessageKind.unlock, true)]
    [InlineData(TrayMessageKind.resume, true)]
    [InlineData(TrayMessageKind.wind_down, true)]
    [InlineData(TrayMessageKind.@lock, false)]
    [InlineData(TrayMessageKind.pause, false)]
    public void AfterTheParentsNextWordTheNightStaysEndedOrCountsAgain(TrayMessageKind kind, bool ended)
    {
        var openings = New();
        openings.Open(PinOpenChoice.minutes_15, ThisNight with { Lock = true }, Child);
        openings.OnCommand(kind);
        var reports = Reports.Count;
        _now += 60 * Minute;
        foreach (var each in new[] { openings, New() })
        {
            Assert.False(each.IsFor(Child));
            Assert.Null(each.TakeIfOver(Tonight));
            Assert.Equal(ended ? ThisNight : PinEnded.Nothing, each.EndedFor(Child));
            Assert.Equal(PinEnded.Nothing, each.EndedFor(Other));
        }
        openings.OnCommand(TrayMessageKind.wind_down);
        Assert.Equal(reports, Reports.Count);
        openings.Open(PinOpenChoice.minutes_15, ALock, Other);
        Assert.False(openings.IsFor(Child));
        openings.OnCommand(TrayMessageKind.@lock);
        Assert.Equal(PinEnded.Nothing, openings.EndedFor(Other));
    }

    // Mutant: a time that was over, but not looked at yet, goes on for the night with the parent's Unlock.
    [Fact]
    public void AnUnlockAfterTheTimeBringsNothingBack()
    {
        var openings = New();
        openings.Open(PinOpenChoice.minutes_15, ThisNight, Child);
        _now += 15 * Minute;
        openings.OnCommand(TrayMessageKind.unlock);
        Assert.Equal(PinEnded.Nothing, openings.EndedFor(Child));
    }

    // Mutants: name a night by the day it ends; give a bedtime with other hours the same name.
    [Theory]
    [InlineData("2026-12-28 20:59", "21:00", "07:00", null)]
    [InlineData("2026-12-28 21:00", "21:00", "07:00", "2026-12-28 21:00-07:00")]
    [InlineData("2026-12-29 06:59", "21:00", "07:00", "2026-12-28 21:00-07:00")]
    [InlineData("2026-12-29 06:59", "22:00", "07:00", "2026-12-28 22:00-07:00")]
    [InlineData("2026-12-29 07:00", "21:00", "07:00", null)]
    [InlineData("2026-12-29 13:30", "13:00", "14:00", "2026-12-29 13:00-14:00")]
    public void ANightHasTheNameOfTheDayItBegan(string now, string start, string end, string? night)
    {
        var before = CultureInfo.CurrentCulture;
        CultureInfo.CurrentCulture = new CultureInfo("ar-SA"); // another calendar
        try
        {
            Assert.Equal(night, DuePage.Night(DateTime.Parse(now, CultureInfo.InvariantCulture),
                TimeOnly.Parse(start, CultureInfo.InvariantCulture), TimeOnly.Parse(end, CultureInfo.InvariantCulture)));
        }
        finally
        {
            CultureInfo.CurrentCulture = before;
        }
    }

    [Theory]
    [InlineData("""{"id":"0123456789abcdef0123456789abcdef","choice":"minutes_15"}""", true)]
    [InlineData("""{"id":"0123456789abcdef0123456789abcdef","choice":"minutes_600"}""", false)]
    [InlineData("""{"id":"0123456789abcdef0123456789abcdef","choice":2}""", false)]
    [InlineData("""{"id":"0123456789abcdef0123456789abcdef"}""", false)]
    [InlineData("""{"choice":"minutes_15"}""", false)]
    public async Task OnlyTheThreeChoicesPassThePipe(string payload, bool passes)
    {
        using var stream = new MemoryStream();
        var message = new TrayMessage(TrayMessageKind.pin_open, JsonDocument.Parse(payload).RootElement);
        var error = await Record.ExceptionAsync(() => TrayProtocol.WriteAsync(stream, message, TrayDirection.ToService));
        Assert.Equal(passes, error is null);
        Assert.NotNull(await Record.ExceptionAsync(() => TrayProtocol.WriteAsync(stream, message, TrayDirection.ToTray)));
    }
}
