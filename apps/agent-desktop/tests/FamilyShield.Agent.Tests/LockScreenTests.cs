using System.IO.Pipes;
using System.Net;
using System.Text.Json;
using FamilyShield.Agent.Services;
using Microsoft.Extensions.Logging.Abstractions;
using OSRA.Service.LockScreen;
using Xunit;

namespace FamilyShield.Agent.Tests;

/// <summary>
/// #624: the lock page on a desktop of its own, as far as it can be tested without one. The desktop itself is tested by
/// tests/run-windows-lock-screen.ps1 on a real Windows.
/// </summary>
public sealed class LockScreenTests : IDisposable
{
    private readonly string _dir = Path.Combine(Path.GetTempPath(), "osra-lock-screen-" + Guid.NewGuid().ToString("N"));
    private static TimeSpan Ms(int milliseconds) => TimeSpan.FromMilliseconds(milliseconds);

    // Mutants: look only at the longest time away; add up for ever; count one second as too much.
    [Fact]
    public void ManyShortTimesAwayAddUp()
    {
        var away = new AwayTime();
        var now = 0;
        void Piece(int length)
        {
            Assert.True(away.Look(true, Ms(now)));
            Assert.False(away.Look(true, Ms(now += length)));
            Assert.False(away.Look(false, Ms(now)));
            now += 400;
        }
        for (var i = 0; i < 10; i++) Piece(100);
        Assert.False(away.TooMuch(Ms(now)));
        Piece(30);
        Assert.True(away.TooMuch(Ms(now)));
        Assert.False(away.TooMuch(Ms(now + 60_000)));
    }

    // Mutant: count a time away only when it is over.
    [Fact]
    public void ATimeAwayCountsWhileItLasts()
    {
        var away = new AwayTime();
        away.Look(true, Ms(0));
        Assert.False(away.TooMuch(Ms(1000)));
        Assert.True(away.TooMuch(Ms(1001)));
    }

    // Mutants: count every switch as a closing; forget them never; four times.
    [Fact]
    public void ThreeClosingsOfThePinFieldInAMinuteAreTooMany()
    {
        var away = new AwayTime();
        void Blink(int at)
        {
            away.Look(true, Ms(at));
            away.Look(false, Ms(at + 5));
        }
        for (var at = 0; at < 5000; at += 500) Blink(at); // the field stays shut all the time: once
        Assert.False(away.TooMuch(Ms(5000)));
        Blink(20_000);
        Assert.False(away.TooMuch(Ms(20_100)));
        Blink(40_000);
        Assert.True(away.TooMuch(Ms(40_100)));
    }

    // Mutants: take the word back as soon as the count is small again; never; start the minute at the first time away.
    [Fact]
    public void ItIsOverOnlyAfterAWholeMinuteWithoutAny()
    {
        var away = new AwayTime();
        away.Look(true, Ms(0));
        Assert.True(away.TooMuch(Ms(1500)));
        away.Look(false, Ms(1500));
        Assert.True(away.TooMuch(Ms(30_000)));
        away.Look(true, Ms(50_000));
        away.Look(false, Ms(50_005));
        Assert.True(away.TooMuch(Ms(109_999)));
        Assert.False(away.TooMuch(Ms(110_000)));
    }

    // Mutants: count Windows' own page like another program; count the moment after it; never count anything after it.
    [Fact]
    public void WindowsOwnPagesDoNotCount()
    {
        var away = new AwayTime();
        for (var at = 0; at < 50_000; at += 5000)
        {
            for (var ms = 0; ms <= 3000; ms += 100) away.Look(true, Ms(at + ms), windowsOwn: true); // Ctrl+Alt+Del for three seconds
            Assert.False(away.Look(true, Ms(at + 3050)));
            away.Look(false, Ms(at + 3100));
            Assert.False(away.TooMuch(Ms(at + 3100)));
        }
        // Another program that comes right behind it and stays.
        away.Look(true, Ms(60_000), windowsOwn: true);
        for (var ms = 0; ms <= 2100; ms += 10) away.Look(true, Ms(60_000 + ms));
        Assert.True(away.TooMuch(Ms(62_100)));
    }

    // Mutant: go only by the time away. Fifty blinks of 5 ms are a quarter of a second, and nobody can type a PIN.
    [Fact]
    public void AFieldThatNeverOpensIsTooMuch()
    {
        var away = new AwayTime();
        for (var at = 0; at <= 10_000; at += 200)
        {
            Assert.False(away.TooMuch(Ms(at)));
            away.Look(true, Ms(at));
            away.Look(false, Ms(at + 5));
        }
        Assert.True(away.TooMuch(Ms(10_205)));
    }

    // Mutants: leave a field out; let an unknown one in; take a number for a kind.
    [Fact]
    public void EveryMessageArrivesAsItWasSent()
    {
        var id = Guid.NewGuid().ToString("N");
        ScreenMessage[] all =
        [
            new(ScreenMessageKind.show) { Reason = PageReason.Paused },
            new(ScreenMessageKind.show) { Reason = PageReason.Locked },
            new(ScreenMessageKind.report) { InFront = true, WindowsOwn = true, Disturbed = true },
            new(ScreenMessageKind.pin) { Id = id, Text = "4821" },
            ScreenMessage.Result(id, new PinReply(PinAnswer.Wait, 3)),
            ScreenMessage.Result(id, PinAnswer.NoAnswer),
            new(ScreenMessageKind.sos), new(ScreenMessageKind.sos_result) { Accepted = true }, new(ScreenMessageKind.away),
            new(ScreenMessageKind.aid) { Aid = Aid.narrator }, new(ScreenMessageKind.trouble) { Text = "x" },
        ];
        using var pipe = new MemoryStream();
        foreach (var message in all) ScreenChannel.Write(pipe, message);
        pipe.Position = 0;
        foreach (var message in all) Assert.Equal(message, ScreenChannel.Read(pipe));
        Assert.Null(ScreenChannel.Read(pipe)); // the other end is gone
    }

    // Mutant: believe what the page says without a look.
    [Theory]
    [InlineData("""{"kind":"pin","id":"1","text":"4821"}""")]
    [InlineData("""{"kind":"pin","id":"0123456789abcdef0123456789abcdef","text":"a word"}""")]
    [InlineData("""{"kind":"aid"}""")]
    [InlineData("""{"kind":"aid","aid":7}""")]
    [InlineData("""{"kind":"show"}""")]
    [InlineData("""{"kind":"open the door"}""")]
    [InlineData("""{"kind":"sos","path":"C:\\x.exe"}""")]
    [InlineData("nothing")]
    public void AMessageThatNobodySendsIsRefused(string text)
    {
        var body = System.Text.Encoding.UTF8.GetBytes(text);
        using var pipe = new MemoryStream([.. BitConverter.GetBytes(body.Length), .. body]);
        Assert.Throws<InvalidDataException>(() => ScreenChannel.Read(pipe));
    }

    [Theory]
    [InlineData(0)]
    [InlineData(-1)]
    [InlineData(1_000_000)]
    public void AMessageOfAWrongLengthIsRefused(int length)
    {
        using var pipe = new MemoryStream(BitConverter.GetBytes(length));
        Assert.Throws<InvalidDataException>(() => ScreenChannel.Read(pipe));
    }

    // Mutant: give the page the person's own variables.
    [Fact]
    public void TheVariablesOfThePageAreAFixedList()
    {
        const string name = "OSRA_TEST_VARIABLE";
        Environment.SetEnvironmentVariable(name, "x");
        try
        {
            var list = ScreenEnvironment.List(@"C:\Users\Child", @"HOME\Child");
            Assert.Equal("0", list["DOTNET_EnableDiagnostics"]);
            Assert.Equal(@"\Users\Child", list["HOMEPATH"]);
            Assert.Equal("Child", list["USERNAME"]);
            Assert.False(list.ContainsKey(name));
            Assert.Equal(25, list.Count);
            Assert.All(list.Keys, key => Assert.True(key == "DOTNET_EnableDiagnostics" ||
                !key.StartsWith("DOTNET", StringComparison.OrdinalIgnoreCase) && !key.StartsWith("COR", StringComparison.OrdinalIgnoreCase)));
        }
        finally
        {
            Environment.SetEnvironmentVariable(name, null);
        }
    }

    // Mutants: open it without a PIN; leave it after an Unlock; open it when it is switched off.
    [Fact]
    public async Task ThePageComesAndGoesWithTheServicesOwnRecord()
    {
        using var home = new Home(_dir);
        home.Host.Look();
        Assert.Empty(home.Opened);
        await home.Lock();
        home.Host.Look();
        home.Host.Look();
        var page = Assert.Single(home.Opened);
        Assert.Equal(PageReason.Locked, page.Words!.Reason);
        Assert.Equal(ScreenState.Starting, home.Host.StateOf(7));
        await home.Worker.SendAsync(new TrayMessage(TrayMessageKind.pause)); // other words on the same page
        home.Host.Look();
        home.Host.Look();
        Assert.Equal([PageReason.Paused], page.Told.Select(message => message.Reason!.Value));
        Assert.Single(home.Opened);
        await home.Worker.SendAsync(new TrayMessage(TrayMessageKind.unlock));
        home.Host.Look();
        Assert.True(page.Closed);

        home.SwitchedOn = false;
        await home.Lock();
        home.Host.Look();
        Assert.Single(home.Opened);
        Assert.Equal(ScreenState.None, home.Host.StateOf(7));

        using var withoutPin = new Home(_dir + "-without", pin: false);
        await withoutPin.Lock();
        withoutPin.Host.Look();
        Assert.Empty(withoutPin.Opened);
    }

    // Mutants: leave the page about the times to the tray; close a parent's lock with it; end it with the PIN alone; let it
    // come back before the chosen time is over, or never; keep it while the plan is paused.
    [Fact]
    public async Task ThePageOfAUsedUpDayIsOnItsOwnDesktopToo()
    {
        using var home = new Home(_dir);
        const string child = "S-1-5-21-1";
        void Rules(string? service, int version) => Assert.True(home.Store.Sync(new RuleSetDto
        {
            Service = service, ServiceVersion = version, ScreenTime = new ScreenTimeRuleDto { DailyLimitMinutes = 60 },
        }));
        Rules("running", 1);
        home.Worker.TellPageDue();
        Assert.Null(home.Worker.PageFor(7));
        home.Store.AddAppMinutes("made-up", 60);
        home.Worker.TellPageDue();
        Assert.Equal(PageReason.UsedUp, home.Worker.PageFor(7));
        await home.Lock();
        Assert.Equal(PageReason.Locked, home.Worker.PageFor(7));
        var id = Guid.NewGuid().ToString("N");
        await home.Host.CheckPin(7, new ScreenMessage(ScreenMessageKind.pin) { Id = id, Text = "4821" });
        Assert.Equal(PageReason.Locked, home.Worker.PageFor(7, child));
        await home.Host.OpenWithPin(7, new ScreenMessage(ScreenMessageKind.open) { Id = id, Choice = PinOpenChoice.minutes_15 });
        home.Running += 15 * 60_000 - 1;
        home.Worker.TellPageDue();
        Assert.Null(home.Worker.PageFor(7, child));
        Assert.Equal(PageReason.UsedUp, home.Worker.PageFor(7, "S-1-5-21-2"));
        home.Running += 1;
        home.Worker.EndOpenTime();
        Assert.Equal(PageReason.Locked, home.Worker.PageFor(7, child));
        await home.Worker.SendAsync(new TrayMessage(TrayMessageKind.unlock));
        Assert.Equal(PageReason.UsedUp, home.Worker.PageFor(7, child));
        Rules("paused", 2);
        home.Worker.TellPageDue();
        Assert.Null(home.Worker.PageFor(7));
    }

    // Mutants: confirm while the page is on its way; go by the tray's word; confirm while another program takes it away.
    [Fact]
    public async Task OnlyThePageInFrontConfirmsALock()
    {
        using var home = new Home(_dir);
        await home.Lock();
        home.Host.Look();
        Assert.False(home.Worker.LockPageInFront);
        var page = home.Opened[0];
        home.Says(page, inFront: true);
        Assert.True(home.Worker.LockPageInFront);
        Assert.True(home.Worker.LockPageHolds);
        home.Says(page, inFront: true, disturbed: true);
        Assert.False(home.Worker.LockPageInFront);
        Assert.True(home.Worker.LockPageDisturbed);
        home.Says(page, windowsOwn: true);
        Assert.Null(home.Worker.LockPageHolds);
        home.Says(page, inFront: true);
        home.Now += TimeSpan.FromSeconds(4); // an old report says nothing
        Assert.False(home.Worker.LockPageHolds);
    }

    // Mutants: open the page for a wrong PIN; let the page decide; let it come back after the right one.
    [Fact]
    public async Task TheServiceChecksThePinAndEndsThePage()
    {
        using var home = new Home(_dir);
        await home.Lock();
        home.Host.Look();
        var page = home.Opened[0];
        var id = "";
        async Task<PinAnswer?> Try(string entered)
        {
            id = Guid.NewGuid().ToString("N");
            await home.Host.CheckPin(7, new ScreenMessage(ScreenMessageKind.pin) { Id = id, Text = entered });
            home.Host.Look();
            return page.Told[^1].Answer;
        }
        Assert.Equal(PinAnswer.Wrong, await Try("4822"));
        Assert.False(page.Closed);
        async Task<bool> Open()
        {
            await home.Host.OpenWithPin(7, new ScreenMessage(ScreenMessageKind.open) { Id = id, Choice = PinOpenChoice.minutes_15 });
            home.Host.Look();
            return page.Told[^1].Accepted;
        }
        Assert.False(await Open()); // nobody typed the right PIN
        Assert.Equal(PinAnswer.Right, await Try("4821"));
        Assert.False(page.Closed); // the parent chooses how long first
        Assert.True(await Open());
        Assert.True(page.Closed);
        home.Host.Look();
        Assert.Single(home.Opened);
        await home.Lock();
        home.Host.Look();
        Assert.Equal(2, home.Opened.Count);
    }

    // Mutants: never give up; give up for ever; stay with "on its way", so nothing is ever confirmed.
    [Fact]
    public async Task AHelperThatEndsAgainAndAgainLeavesTheTraysPage()
    {
        using var home = new Home(_dir);
        await home.Lock();
        for (var i = 0; i < 10; i++)
        {
            home.Host.Look();
            home.Opened[^1].Ended ??= -1;
        }
        // Three times, and once more only to go to the ordinary desktop.
        Assert.Equal(4, home.Opened.Count);
        Assert.Null(home.Opened[3].Words);
        Assert.True(home.Opened[3].Closed);
        Assert.Equal(ScreenState.None, home.Host.StateOf(7));
        await home.Worker.SendAsync(new TrayMessage(TrayMessageKind.unlock));
        home.Host.Look();
        await home.Lock();
        home.Host.Look();
        Assert.Equal(5, home.Opened.Count);
    }

    // Mutant: try again five times a second where Windows doesn't allow it.
    [Fact]
    public async Task WhereItIsNotPossibleTheTraysPageStays()
    {
        using var home = new Home(_dir);
        await home.Lock();
        home.Host.Look();
        home.Opened[0].Ended = LockScreenHelper.NotPossible;
        for (var i = 0; i < 3; i++) home.Host.Look();
        Assert.Single(home.Opened);
        Assert.Equal(ScreenState.None, home.Host.StateOf(7));
        // Mutant: remember it for ever. The next lock may find it possible, for example without Narrator.
        await home.Worker.SendAsync(new TrayMessage(TrayMessageKind.unlock));
        home.Host.Look();
        await home.Lock();
        home.Host.Look();
        Assert.Equal(2, home.Opened.Count);
    }

    // Mutants: tell the parent every time; never again.
    [Fact]
    public async Task ADisturbedPageIsReportedOnceAnHour()
    {
        using var home = new Home(_dir);
        await home.Lock();
        home.Host.Look();
        var uptime = TimeSpan.FromHours(5);
        home.Worker.Uptime = () => uptime;
        void Look()
        {
            home.Says(home.Opened[0], inFront: true, disturbed: true);
            home.Host.Look();
        }
        for (var i = 0; i < 5; i++) Look();
        Assert.True(SpinWait.SpinUntil(() => home.Alerts == 1, 5000));
        uptime += TimeSpan.FromMinutes(61);
        Look();
        Assert.True(SpinWait.SpinUntil(() => home.Alerts == 2, 5000));
        await Task.Delay(200);
        Assert.Equal(2, home.Alerts);
    }

    // Mutants: call the tray's page the other one; say "in front" for a page that is on its way; write without a change.
    [Fact]
    public async Task ItIsWrittenDownWhichPageThereIs()
    {
        using var home = new Home(_dir);
        void Look()
        {
            home.Now += TimeSpan.FromSeconds(2);
            if (home.Opened.Count > 0 && home.Opened[^1].Report is not null) home.Says(home.Opened[^1], inFront: true);
            home.Host.Look();
            home.Host.Look();
        }
        Look();
        await home.Lock();
        Look();
        home.Says(home.Opened[0], inFront: true);
        Look();
        Look();
        home.SwitchedOn = false;
        Look();
        await home.Worker.SendAsync(new TrayMessage(TrayMessageKind.unlock));
        Look();
        Assert.Equal(["[]", """[{"session":7,"page":"own","inFront":false}]""", """[{"session":7,"page":"own","inFront":true}]""",
            """[{"session":7,"page":"tray","inFront":false}]""", "[]"], home.Records);
    }

    // Mutants: forget them when the helper crashes; start them again a second time after a helper that ended in order.
    [Fact]
    public async Task WhatRanBeforeTheLockComesBackAfterACrashOfTheHelper()
    {
        using var home = new Home(_dir);
        await home.Lock();
        home.Host.Look();
        Assert.Null(home.Opened[0].Words!.Running);
        home.Host.Heard(7, new ScreenMessage(ScreenMessageKind.aids) { Running = [Aid.keyboard] });
        home.Opened[0].Ended = -1;
        home.Host.Look();
        Assert.Equal([Aid.keyboard], home.Opened[1].Words!.Running!);
        Assert.Equal(ScreenMessageKind.show, home.Opened[1].Words!.Kind);
        // The lock ends in the same moment as the second helper: a third one does only that.
        home.Opened[1].Ended = -1;
        await home.Worker.SendAsync(new TrayMessage(TrayMessageKind.unlock));
        home.Host.Look();
        home.Host.Look();
        Assert.Equal(3, home.Opened.Count);
        Assert.Equal(ScreenMessageKind.aids, home.Opened[2].Words!.Kind);
        Assert.Equal([Aid.keyboard], home.Opened[2].Words!.Running!);
        Assert.True(home.Opened[2].Closed);

        await home.Lock();
        home.Host.Look();
        Assert.Null(home.Opened[3].Words!.Running);
        home.Host.Heard(7, new ScreenMessage(ScreenMessageKind.aids) { Running = [Aid.keyboard] });
        await home.Worker.SendAsync(new TrayMessage(TrayMessageKind.unlock));
        home.Host.Look();
        home.Host.Look();
        Assert.Equal(4, home.Opened.Count);
    }

    // Mutants: forget them with the crash; do nothing after the lock when none ran before it; do it twice.
    [Fact]
    public async Task WhatThePageHadStartedIsTakenOffWindowsListAfterACrashOfTheHelper()
    {
        using var home = new Home(_dir);
        await home.Lock();
        home.Host.Look();
        home.Host.Heard(7, new ScreenMessage(ScreenMessageKind.aids) { Running = [], Ours = [Aid.narrator] });
        home.Opened[0].Ended = -1;
        home.Host.Look();
        Assert.Equal([Aid.narrator], home.Opened[1].Words!.Ours!);
        Assert.Null(home.Opened[1].Words!.Running);
        home.Opened[1].Ended = -1;
        await home.Worker.SendAsync(new TrayMessage(TrayMessageKind.unlock));
        home.Host.Look();
        home.Host.Look();
        Assert.Equal(3, home.Opened.Count);
        Assert.Equal(ScreenMessageKind.aids, home.Opened[2].Words!.Kind);
        Assert.Equal([Aid.narrator], home.Opened[2].Words!.Ours!);
        Assert.Empty(home.Opened[2].Words!.Running!);
    }

    // Mutants: let in everything of this person; everybody with the note; leave the list open afterwards.
    [Fact]
    public void TheDesktopAsksForThePersonAndTheNote()
    {
        Assert.Equal("D:P(A;;GA;;;SY)", LockScreenHelper.ListWith(null, 5));
        Assert.Equal("D:P(A;;GA;;;SY)(XA;;GA;;;S-1-5-21-1;(OSRA://LOCKPAGE == 5))", LockScreenHelper.ListWith("S-1-5-21-1", 5));
    }

    // Mutants: empty the whole list, and with it what the person uses; look for a part of a name only.
    [Theory]
    [InlineData("narrator,magnifierpane,osk", new[] { Aid.narrator }, "magnifierpane,osk")]
    [InlineData("narrator,magnifierpane,osk", new[] { Aid.magnifier, Aid.keyboard }, "narrator")]
    [InlineData("osk", new[] { Aid.keyboard }, "")]
    [InlineData("oskother, Narrator", new[] { Aid.keyboard, Aid.narrator }, "oskother")]
    [InlineData(" sticky , osk", new[] { Aid.narrator }, " sticky , osk")]
    [InlineData("", new[] { Aid.narrator }, "")]
    public void OnlyWhatThePageHadStartedIsTakenOffWindowsList(string list, Aid[] ended, string rest) =>
        Assert.Equal(rest, WindowsAidList.Without(list, ended));

    // Mutant: let the program take its first step before the question, or in spite of the answer.
    [Fact]
    public void AProgramWithoutTheRuleNeverTakesItsFirstStep()
    {
        Directory.CreateDirectory(_dir);
        Started Start(string file, bool withTheRules)
        {
            using var own = SessionLauncher.Token.OfThisProgram();
            return SessionLauncher.Create(own, $"\"{Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.Windows), "regedit.exe")}\" /e \"{file}\" HKEY_CURRENT_USER\\Console",
                @"winsta0\default", null, inherit: false, forWindowsOwn: withTheRules, IntPtr.Zero, SessionLauncher.StartsNoOther);
        }
        string with = Path.Combine(_dir, "with.reg"), without = Path.Combine(_dir, "without.reg");
        using (var started = Start(with, withTheRules: true)) Assert.True(started.Wait(20_000));
        Assert.True(File.Exists(with));
        Assert.Throws<InvalidOperationException>(() => Start(without, withTheRules: false));
        Thread.Sleep(2000);
        Assert.False(File.Exists(without));
    }

    // Mutant: send an SOS from the page only once, also when it didn't go out.
    [Fact]
    public async Task AnSosFromThePageIsSentUntilItGoesOut()
    {
        using var home = new Home(_dir) { RefuseAlerts = 1 };
        await home.Lock();
        home.Host.Look();
        await home.Host.SendSos(7).WaitAsync(TimeSpan.FromSeconds(20));
        Assert.Equal([false, true], home.Opened[0].Told.Where(m => m.Kind == ScreenMessageKind.sos_result).Select(m => m.Accepted));
    }

    // Mutant: let the page and the tray ask the server at the same moment, when both have heard the keys.
    [Fact]
    public async Task ThePageAndTheTrayTogetherSendOneSos()
    {
        using var home = new Home(_dir) { AlertTakes = TimeSpan.FromMilliseconds(300) };
        var sos = new TrayMessage(TrayMessageKind.sos);
        var answers = await Task.WhenAll(home.Worker.FromScreen(7, sos, CancellationToken.None), home.Worker.FromScreen(7, sos, CancellationToken.None))
            .WaitAsync(TimeSpan.FromSeconds(20));
        Assert.Equal(1, home.Alerts);
        Assert.All(answers, answer => Assert.True(answer!.Payload!.Value.GetProperty("accepted").GetBoolean()));
    }

    // Mutants: leave the old lock in the record after the PIN, so a new time ends at once; forget the new one.
    [Fact]
    public void AfterThePinOnlySomethingNewLocks()
    {
        var now = new DateTime(2026, 12, 26, 12, 0, 0, DateTimeKind.Utc);
        var state = new DesktopRestrictionState();
        void Send(TrayMessage message)
        {
            state.ObserveDevice(message, now);
            state.Observe(7, message, now);
        }
        Send(new TrayMessage(TrayMessageKind.@lock));
        state.MarkConnected(7, now);
        Assert.Equal(PageReason.Locked, state.PageFor(7, now));
        state.OpenedWithPin(7);
        Assert.Null(state.PageFor(7, now));
        Assert.Empty(state.MessagesFor(7, now));
        state.MarkDisconnected(7, now);
        Assert.False(state.NeedsFallback(7, now.AddMinutes(5)));
        Send(new TrayMessage(TrayMessageKind.wind_down, JsonSerializer.SerializeToElement(new { minutes = 10 })));
        Assert.Null(state.PageFor(7, now));
        Assert.Equal(PageReason.WoundDown, state.PageFor(7, now.AddMinutes(10)));
        Send(new TrayMessage(TrayMessageKind.pause));
        Assert.Equal(PageReason.Paused, state.PageFor(7, now));
    }

    // Mutant: open every session when one person's page was opened.
    [Fact]
    public void ThePinOpensOnlyTheSessionWhereItWasTyped()
    {
        var now = DateTime.UtcNow;
        var state = new DesktopRestrictionState();
        state.ObserveDevice(new TrayMessage(TrayMessageKind.@lock), now);
        foreach (var session in new[] { 7, 8 }) state.MarkConnected(session, now);
        state.OpenedWithPin(7);
        Assert.Null(state.PageFor(7, now));
        Assert.Equal(PageReason.Locked, state.PageFor(8, now));
    }

    public void Dispose()
    {
        foreach (var folder in new[] { _dir, _dir + "-without" })
        {
            // SQLite may keep its file open for a moment longer.
            try { if (Directory.Exists(folder)) Directory.Delete(folder, recursive: true); } catch (IOException) { }
        }
    }

    private sealed class Screen(ScreenMessage? words) : ILockScreen
    {
        public ScreenMessage? Words { get; } = words;
        public List<ScreenMessage> Told { get; } = [];
        public bool Closed { get; private set; }
        public ScreenMessage? Report { get; set; }
        public TimeSpan ReportedAt { get; set; }
        public int? Ended { get; set; }
        public void Tell(ScreenMessage message) => Told.Add(message);
        public void Dispose() => Closed = true;
    }

    /// <summary>A computer with one person signed in, and a service without Windows' part.</summary>
    private sealed class Home : HttpMessageHandler, IInteractiveSessionSource, IDisposable
    {
        private readonly LocalRuleStore _store;
        private int _alerts;
        public List<Screen> Opened { get; } = [];
        public TimeSpan Now { get; set; } = TimeSpan.FromHours(1);
        public long Running { get; set; } = 1_000;
        public bool SwitchedOn { get; set; } = true;
        public List<string> Records { get; } = [];
        public int RefuseAlerts { get; set; }
        public TimeSpan AlertTakes { get; set; }
        public int Alerts => Volatile.Read(ref _alerts);
        public LocalRuleStore Store => _store;
        public TrayServerWorker Worker { get; }
        public LockScreenHost Host { get; }

        public Home(string dir, bool pin = true)
        {
            Directory.CreateDirectory(dir);
            var config = new AgentConfig
            {
                DeviceJwt = "made-up", DeviceId = "device-1", ChildId = "child-1", HmacSecret = "made-up",
                LocalEnrollmentId = "enrollment-1", ParentPin = pin ? ParentPinPolicy.Hash("4821") : null,
            };
            config.Save(dir);
            var tries = new PinTries(new ProtectedDataFile(Path.Combine(dir, "tries", "pin-tries.json"), directoryIsTrusted: _ => true),
                () => Environment.TickCount64, () => "this start", new PinCountMark(() => false, () => { }), NullLogger.Instance);
            var pairing = new ServicePairing(dir, allowEnvironmentOverrides: false, (_, _) => Task.CompletedTask, tries,
                NullLogger.Instance, (_, _, _, _, _) => throw new InvalidOperationException());
            _store = new LocalRuleStore(NullLogger<LocalRuleStore>.Instance, Path.Combine(dir, "agent.db"), Path.Combine(dir, "status.json"));
            _store.Initialize();
            _store.CommitEnrollmentBoundary("enrollment-1", hasFractionalCarry: false);
            string? record = null;
            var openings = new PinOpenings(new PinOpenStore(() => record, text => record = text, NullLogger.Instance),
                () => Running, () => "this start", NullLogger.Instance);
            Worker = new TrayServerWorker(this, new NoPipes(), NullLogger<TrayServerWorker>.Instance,
                new ForegroundActivityAccumulator(_store),
                new ApiClient(new HttpClient(this) { BaseAddress = new Uri("https://unit.test") }, config),
                config, new TrayServerEvents { Pairing = pairing }, store: _store, openings: openings);
            Host = new LockScreenHost(Worker, this, NullLogger<LockScreenHost>.Instance)
            {
                SwitchedOn = () => SwitchedOn,
                Uptime = () => Now,
                Record = Records.Add,
                Open = (_, words, _) =>
                {
                    Opened.Add(new Screen(words));
                    return Opened[^1];
                },
            };
        }

        public IReadOnlyList<InteractiveSession> List() => [new InteractiveSession(7, "S-1-5-21-1", true)];
        public Task Lock() => Worker.SendAsync(new TrayMessage(TrayMessageKind.@lock));

        public void Says(Screen page, bool inFront = false, bool windowsOwn = false, bool disturbed = false)
        {
            page.Report = new ScreenMessage(ScreenMessageKind.report) { InFront = inFront, WindowsOwn = windowsOwn, Disturbed = disturbed };
            page.ReportedAt = Now;
        }

        protected override async Task<HttpResponseMessage> SendAsync(HttpRequestMessage request, CancellationToken cancellationToken)
        {
            if (RefuseAlerts-- > 0) return new HttpResponseMessage(HttpStatusCode.ServiceUnavailable);
            Interlocked.Increment(ref _alerts);
            if (AlertTakes > TimeSpan.Zero) await Task.Delay(AlertTakes, cancellationToken);
            return new HttpResponseMessage(HttpStatusCode.Created) { Content = new StringContent("{}") };
        }

        void IDisposable.Dispose()
        {
            Host.Dispose();
            Worker.Dispose();
            _store.Dispose();
            base.Dispose();
        }
    }

    private sealed class NoPipes : ITrayServerFactory
    {
        public ITrayServer Create(int sessionId, string userSid, int expectedPid) => throw new NotSupportedException();
    }
}
