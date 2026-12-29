using System.IO.Pipes;
using System.Net;
using System.Text.Json;
using FamilyShield.Agent.Services;
using Microsoft.Extensions.Logging.Abstractions;
using OSRA.Service;
using Xunit;

namespace FamilyShield.Agent.Tests;

/// <summary>
/// The service learns whether the lock page is in front: a Lock is confirmed only then, and a tray that hangs is started
/// again. That the page is really in front is checked by run-windows-tray.ps1 with other programs on the screen.
/// </summary>
[Collection("The lock page")]
public sealed class PageInFrontTests : IDisposable
{
    private static readonly TimeSpan Limit = TimeSpan.FromSeconds(20);
    private readonly string _dir = Path.Combine(Path.GetTempPath(), "familyshield-tests", Guid.NewGuid().ToString("N"));
    private readonly LocalRuleStore _store;
    private readonly AgentConfig _config = new() { ApiBase = "https://unit.test", ChildId = "child-1", DeviceId = "device-1" };

    public PageInFrontTests() => _store = new LocalRuleStore(NullLogger<LocalRuleStore>.Instance,
        Path.Combine(_dir, "agent.db"), Path.Combine(_dir, "status.json"));

    // Mutants: confirm a Lock when it arrives; never confirm it.
    [Theory]
    [InlineData("lock")]
    [InlineData("pause")]
    public async Task ALockIsConfirmedOnlyWhenThePageHasBeenSeen(string type)
    {
        var server = new Server { Commands = $$"""[{"id":"one","type":"{{type}}"}]""" };
        var tray = new Tray();
        var sync = Sync(server, tray);
        var looks = 0;
        sync.ConfirmDelay = (_, _) =>
        {
            if (++looks <= 5) Assert.Empty(server.Receipts);
            if (looks == 5) tray.InFront = true;
            return Task.CompletedTask;
        };
        await sync.Tick(CancellationToken.None);
        await sync.Confirming.WaitAsync(Limit);
        Assert.Equal(6, looks); // four without the page, one with it, and one that finds nothing left
        Assert.Equal(["/v1/devices/device-1/commands/one/ack"], server.Receipts);
    }

    // Mutants: confirm the Lock that the Unlock has ended; let the Unlock wait for the page.
    [Fact]
    public async Task AnUnlockIsConfirmedAndTheLockBeforeItIsNot()
    {
        var server = new Server { Commands = """[{"id":"one","type":"lock","ts":"2026-12-26T10:00:00Z"},{"id":"two","type":"unlock","ts":"2026-12-26T10:00:01Z"}]""" };
        var sync = Sync(server, new Tray());
        // A real wait: the Lock looks for its page until the Unlock behind it is read.
        sync.ConfirmDelay = (_, stop) => Task.Delay(1, stop);
        await sync.Tick(CancellationToken.None);
        await sync.Confirming.WaitAsync(Limit);
        Assert.Equal(["/v1/devices/device-1/commands/two/ack"], server.Receipts);
    }

    // Mutants: forget a receipt that did not arrive; ask again without a longer wait.
    [Fact]
    public async Task AReceiptThatDoesNotArriveIsSentAgainLessAndLessOften()
    {
        var server = new Server { Commands = """[{"id":"one","type":"lock"}]""", Refuse = 9 };
        var sync = Sync(server, new Tray { InFront = true });
        var waits = new List<double>();
        sync.ConfirmDelay = (wait, _) =>
        {
            if (wait > TimeSpan.FromSeconds(1)) waits.Add(wait.TotalSeconds);
            return Task.CompletedTask;
        };
        await sync.Tick(CancellationToken.None);
        await sync.Confirming.WaitAsync(Limit);
        Assert.Equal([10, 20, 40, 80, 160, 320, 600, 600, 600], waits);
        Assert.Equal(10, server.Receipts.Count);
    }

    // Mutant: drop the id of a command that comes with a paused plan, and the parent reads "locked" after the Unlock.
    [Fact]
    public async Task AnUnlockThatComesWithAPausedPlanIsConfirmed()
    {
        var server = new Server { Status = 428, Commands = """{"releaseCommands":[{"id":"two","type":"unlock"}]}""" };
        var sync = Sync(server, new Tray());
        sync.ConfirmDelay = (_, _) => Task.CompletedTask;
        await sync.Tick(CancellationToken.None);
        await sync.Confirming.WaitAsync(Limit);
        Assert.Equal(["/v1/devices/device-1/commands/two/ack"], server.Receipts);
    }

    // Mutants: take it back at once; never confirm it again; send every change; leave out the last state.
    [Fact]
    public async Task AConfirmedLockIsTakenBackAndConfirmedAgain()
    {
        var server = new Server { Commands = """[{"id":"one","type":"lock"}]""" };
        var tray = new Tray { InFront = true };
        var sync = Sync(server, tray);
        sync.ConfirmDelay = (_, _) => Task.CompletedTask;
        await sync.Tick(CancellationToken.None);
        await sync.Confirming.WaitAsync(Limit);
        var second = 0;
        async Task Seconds(int count, bool inFront)
        {
            tray.InFront = inFront;
            for (var i = 0; i < count; i++) await sync.LookAtThePage(TimeSpan.FromSeconds(++second), CancellationToken.None);
        }

        await Seconds(8, false);
        await Seconds(1, true);
        await Seconds(8, false);
        await Seconds(1, true);
        Assert.Equal(["ok"], server.Said);
        await Seconds(15, false);
        Assert.Equal(["ok", "lost"], server.Said);
        await Seconds(4, true); // ten seconds after the last change it is still in front
        await Seconds(3, true);
        Assert.Equal(["ok", "lost", "ok"], server.Said);
        await Seconds(30, true);
        Assert.Equal(3, server.Said.Count);
        Assert.All(server.Receipts, path => Assert.Equal("/v1/devices/device-1/commands/one/ack", path));
    }

    // Mutants: count from the first look and not from the last change; send both states of a quick change.
    [Fact]
    public async Task AtMostOneChangeInTenSecondsAndTheLastStateAtTheEnd()
    {
        var watched = new ConfirmedLock();
        var said = new List<(int Second, bool Holds)>();
        var second = 0;
        async Task Look(bool? inFront)
        {
            second++;
            await watched.Look(inFront, TimeSpan.FromSeconds(second), (_, holds) => { said.Add((second, holds)); return Task.FromResult(true); });
        }
        watched.Confirmed("lock", "one");
        for (var i = 0; i < 12; i++) await Look(false);
        Assert.Equal([(12, false)], said);
        for (var i = 0; i < 20; i++) await Look(i % 2 == 0); // in front in every second look
        await Look(true);
        for (var i = 0; i < 20; i++) await Look(true);
        Assert.Equal(2, said.Count);
        Assert.True(said[1].Holds);
        Assert.InRange(said[1].Second - said[0].Second, 10, 12);
    }

    // Mutants: take back a lock that the parent has opened, by phone or with the PIN; or one on a computer where nobody is signed in.
    [Fact]
    public async Task NothingIsTakenBackAfterAnUnlockOrWhileThereIsNothingToSee()
    {
        var watched = new ConfirmedLock();
        var said = new List<bool>();
        Task Look(bool? inFront, int second) =>
            watched.Look(inFront, TimeSpan.FromSeconds(second), (_, holds) => { said.Add(holds); return Task.FromResult(true); });
        watched.Confirmed("lock", "one");
        for (var i = 0; i < 60; i++) await Look(null, i);
        for (var i = 60; i < 66; i++) await Look(false, i); // five seconds away
        for (var i = 66; i < 90; i++) await Look(null, i); // a page of Windows stops the clock, and doesn't set it back
        for (var i = 90; i < 95; i++) await Look(false, i);
        Assert.Empty(said);
        await Look(false, 96);
        Assert.Equal([false], said);

        said.Clear();
        watched.Ended();
        for (var i = 100; i < 160; i++) await Look(false, i);
        Assert.Empty(said);
    }

    // Mutants: remember the lock only in memory, so that after a restart the parent goes on reading "locked"; forget the end of it.
    [Fact]
    public async Task ARestartOfTheComputerForgetsNothing()
    {
        string? saved = null;
        var said = new List<bool>();
        async Task Restarted(bool inFront, int seconds)
        {
            var watched = new ConfirmedLock(() => saved, value => saved = value);
            for (var i = 0; i < seconds; i++)
                await watched.Look(inFront, TimeSpan.FromSeconds(i), (id, holds) => { Assert.Equal("one", id); said.Add(holds); return Task.FromResult(true); });
        }
        new ConfirmedLock(() => saved, value => saved = value).Confirmed("lock", "one");
        await Restarted(false, 15);
        Assert.Equal([false], said);
        await Restarted(false, 30);
        Assert.Equal([false], said);
        await Restarted(true, 5);
        Assert.Equal([false, true], said);
        new ConfirmedLock(() => saved, value => saved = value).Ended();
        await Restarted(false, 30);
        Assert.Equal(2, said.Count);
    }

    // Mutants: count Windows' own page as "away"; believe a report of it for ever.
    [Fact]
    public async Task WindowsOwnPageIsNotAway()
    {
        await using var pipe = await Pipe.Open(this);
        var windowsIsThere = true;
        pipe.Worker.WindowsShowsItsOwnPage = _ => windowsIsThere;
        async Task Says(bool windowsOwn) => await TrayProtocol.WriteAsync(pipe.Tray, new TrayMessage(TrayMessageKind.page,
            JsonSerializer.SerializeToElement(new { open = true, inFront = false, windowsOwn })), TrayDirection.ToService);
        await Says(true);
        Assert.True(await Until(() => pipe.Worker.LockPageHolds is null));
        Assert.False(pipe.Worker.LockPageInFront); // no first confirmation for it either
        await Says(false);
        Assert.True(await Until(() => pipe.Worker.LockPageHolds == false));
        await Says(true);
        Assert.True(await Until(() => pipe.Worker.LockPageHolds is null));
        await Task.Delay(3500);
        Assert.False(pipe.Worker.LockPageHolds);
        // Mutant: go by the tray's word alone. Another program's desktop can be closed to it too.
        await Says(true);
        Assert.True(await Until(() => pipe.Worker.LockPageHolds is null));
        Assert.Null(pipe.Worker.TrayPageCovered(7));
        windowsIsThere = false;
        await Says(true);
        Assert.True(await Until(() => pipe.Worker.LockPageHolds == false));
        Assert.True(pipe.Worker.TrayPageCovered(7));
    }

    // Mutants: count a program with that name that a person has started; find it in every session.
    [Fact]
    public void OnlyWindowsOwnProgramStandsForItsPage()
    {
        // Nobody is signed in to session 0, and a session with this number doesn't exist.
        Assert.False(ProcessIdentityQuery.WindowsShowsItsOwnPage(0));
        Assert.False(ProcessIdentityQuery.WindowsShowsItsOwnPage(987654));
    }

    // Mutants: take the lock back that a parent has opened with the PIN; go on so with a wrong PIN, or after the next Lock.
    [Fact]
    public async Task AfterTheRightPinThePageSaysNothingUntilTheNextLock()
    {
        Directory.CreateDirectory(_dir);
        new AgentConfig
        {
            DeviceJwt = "made-up", DeviceId = "device-1", ChildId = "child-1", HmacSecret = "made-up",
            LocalEnrollmentId = "enrollment-1", ParentPin = ParentPinPolicy.Hash("4821"),
        }.Save(_dir);
        var tries = new PinTries(new ProtectedDataFile(Path.Combine(_dir, "tries", "pin-tries.json"), directoryIsTrusted: _ => true),
            () => Environment.TickCount64, () => "this start", new PinCountMark(() => false, () => { }), NullLogger.Instance);
        await using var pipe = await Pipe.Open(this, new ServicePairing(_dir, allowEnvironmentOverrides: false,
            (_, _) => Task.CompletedTask, tries, NullLogger.Instance, (_, _, _, _, _) => throw new InvalidOperationException()));
        async Task<bool?> After(string entered)
        {
            var id = Guid.NewGuid().ToString("N");
            await TrayProtocol.WriteAsync(pipe.Tray, TrayMessages.PinCheck(id, entered), TrayDirection.ToService);
            await pipe.Hear(TrayMessageKind.pin_result);
            Assert.False(pipe.Worker.LockPageHolds);
            await TrayProtocol.WriteAsync(pipe.Tray, TrayMessages.PinOpen(id, PinOpenChoice.until_locked), TrayDirection.ToService);
            await pipe.Hear(TrayMessageKind.pin_open_result);
            return pipe.Worker.LockPageHolds;
        }
        Assert.False(await After("4822"));
        Assert.Null(await After("4821"));
        await pipe.Worker.SendAsync(new TrayMessage(TrayMessageKind.unlock));
        Assert.Null(pipe.Worker.LockPageHolds);
        await pipe.Worker.SendAsync(new TrayMessage(TrayMessageKind.@lock));
        Assert.False(pipe.Worker.LockPageHolds);
    }

    // Mutants: forget it when the server did not answer; ask once a second.
    [Fact]
    public async Task ALossThatDoesNotArriveIsSentAgainLessAndLessOften()
    {
        var watched = new ConfirmedLock();
        var tries = new List<int>();
        watched.Confirmed("pause", "one");
        // Without a network: less and less often.
        for (var i = 0; i < 200; i++)
        {
            var second = i;
            await watched.Look(false, TimeSpan.FromSeconds(i), (_, _) => { tries.Add(second); return Task.FromResult(false); });
        }
        Assert.Equal([11, 21, 41, 81, 161], tries);
    }

    // Mutants: take an open page for one in front; let an old report count for a new Lock; believe a report for ever.
    [Fact]
    public async Task OnlyAFreshReportOfAPageInFrontCounts()
    {
        await using var pipe = await Pipe.Open(this);
        Assert.False(pipe.Worker.LockPageInFront);
        await pipe.Report(open: true, inFront: false);
        await pipe.Report(open: true, inFront: true);
        Assert.True(await Until(() => pipe.Worker.LockPageInFront));

        await pipe.Worker.SendAsync(new TrayMessage(TrayMessageKind.@lock));
        Assert.False(pipe.Worker.LockPageInFront);
        await pipe.Report(open: true, inFront: true); // was on its way already
        await Task.Delay(500);
        Assert.False(pipe.Worker.LockPageInFront);
        await pipe.Report(open: true, inFront: true);
        Assert.True(await Until(() => pipe.Worker.LockPageInFront));
        await Task.Delay(3500);
        Assert.False(pipe.Worker.LockPageInFront);
    }

    // Mutants: never end a silent tray; end it after one look; count a tray that reports.
    [Fact]
    public async Task ATrayThatSaysNothingInFourLooksIsStartedAgain()
    {
        await using var pipe = await Pipe.Open(this);
        for (var i = 0; i < 6; i++)
        {
            await pipe.Report(open: false, inFront: false);
            await Task.Delay(200);
            pipe.Worker.RestartSilentTrays();
        }
        Assert.Empty(pipe.Registry.Restarted);
        for (var i = 0; i < 3; i++) pipe.Worker.RestartSilentTrays();
        Assert.Empty(pipe.Registry.Restarted);
        pipe.Worker.RestartSilentTrays();
        Assert.Equal([7], pipe.Registry.Restarted);
    }

    // Mutants: no pause, so the page only flickers; a pause that doesn't grow; one above two minutes, although SOS waits as well; remember an old day for ever.
    [Fact]
    public async Task ATrayThatStaysSilentIsStartedAgainLessAndLessOften()
    {
        await using var pipe = await Pipe.Open(this);
        var now = TimeSpan.FromHours(1);
        pipe.Worker.Uptime = () => now;
        var at = new List<double>();
        for (var second = 0; second < 1000; second += 5, now += TimeSpan.FromSeconds(5))
        {
            pipe.Worker.RestartSilentTrays();
            if (pipe.Registry.Restarted.Count > at.Count) at.Add(second);
        }
        Assert.Equal([15, 20, 80, 200, 320, 440, 560, 680, 800, 920], at);

        now += TimeSpan.FromMinutes(31);
        pipe.Worker.RestartSilentTrays();
        pipe.Worker.RestartSilentTrays();
        Assert.Equal(at.Count + 2, pipe.Registry.Restarted.Count);
    }

    // Mutants: go by the name alone; take any folder below Windows' own, where a person may write to some.
    [Fact]
    public void OnlyWindowsOwnHelpersMayLieOverThePage()
    {
        var system = Environment.GetFolderPath(Environment.SpecialFolder.System);
        var windows = Environment.GetFolderPath(Environment.SpecialFolder.Windows);
        foreach (var name in new[] { "osk.exe", "Narrator.exe", "MAGNIFY.EXE" })
        {
            Assert.True(ScreenFront.IsHelper(Path.Combine(system, name)));
            Assert.False(ScreenFront.IsHelper(Path.Combine(windows, "Temp", name)));
            Assert.False(ScreenFront.IsHelper(Path.Combine(system, "Tasks", name)));
            Assert.False(ScreenFront.IsHelper(Path.Combine(Path.GetTempPath(), name)));
        }
        Assert.True(ScreenFront.IsHelper(Path.Combine(windows, "SystemApps", "MicrosoftWindows.Client.CBS_cw5n1h2txyewy", "TextInputHost.exe")));
        Assert.False(ScreenFront.IsHelper(Path.Combine(windows, "Temp", "TextInputHost.exe")));
        Assert.False(ScreenFront.IsHelper(Path.Combine(windows, "SystemApps", "x", "other.exe")));
        Assert.False(ScreenFront.IsHelper(Path.Combine(system, "notepad.exe")));
    }

    // Mutants: try at every look; never slow down; begin with the key; forget the count as soon as the page is in front.
    [Fact]
    public void AMenuThatComesBackIsNotClosedAtFullSpeed()
    {
        var menus = new LockOverlay.MenuTries();
        Assert.True(menus.MayTry(0));
        Assert.False(menus.ByKey);
        menus.Tried(0);
        Assert.True(menus.ByKey);
        Assert.False(menus.MayTry(999));
        var at = 0L;
        for (var i = 1; i < 10; i++)
        {
            menus.InFront(at + 200);
            Assert.False(menus.MayTry(at + 999));
            at += 1000;
            Assert.True(menus.MayTry(at));
            menus.Tried(at);
        }
        Assert.False(menus.MayTry(at + 2999));
        Assert.True(menus.MayTry(at + 3000));

        // In front for five seconds without a break: the next menu is a new one.
        menus.InFront(at + 3000);
        menus.InFront(at + 7999);
        Assert.True(menus.ByKey);
        menus.InFront(at + 8000);
        Assert.False(menus.ByKey);
        Assert.True(menus.MayTry(at + 8000));
    }

    // Mutants: close every program, every app of Windows, the touch keyboard, or a program elsewhere that has the name of a menu.
    [Fact]
    public void OnlyAMenuOfWindowsIsClosed()
    {
        var windows = Environment.GetFolderPath(Environment.SpecialFolder.Windows);
        Assert.True(ScreenFront.IsMenu(Path.Combine(windows, "SystemApps", "MicrosoftWindows.Client.CBS_cw5n1h2txyewy", "SearchHost.exe")));
        Assert.True(ScreenFront.IsMenu(Path.Combine(windows, "SystemApps", "Microsoft.Windows.StartMenuExperienceHost_cw5n1h2txyewy", "StartMenuExperienceHost.exe")));
        Assert.False(ScreenFront.IsMenu(Path.Combine(windows, "SystemApps", "MicrosoftWindows.Client.CBS_cw5n1h2txyewy", "TextInputHost.exe")));
        Assert.False(ScreenFront.IsMenu(Path.Combine(windows, "SystemApps", "ShellExperienceHost_cw5n1h2txyewy", "ShellExperienceHost.exe")));
        Assert.False(ScreenFront.IsMenu(Path.Combine(windows, "SystemApps", "..", "Temp", "SearchHost.exe")));
        Assert.False(ScreenFront.IsMenu(Path.Combine(windows, "Temp", "SearchHost.exe")));
        Assert.False(ScreenFront.IsMenu(Path.Combine(windows, "System32", "WWAHost.exe")));
    }

    // Mutant: take the time that an SOS needs on a slow network for a tray that hangs.
    [Fact]
    public async Task ASlowSosDoesNotCountAsSilence()
    {
        await using var pipe = await Pipe.Open(this);
        await TrayProtocol.WriteAsync(pipe.Tray, new TrayMessage(TrayMessageKind.sos), TrayDirection.ToService);
        await pipe.Network.Asked.Task.WaitAsync(Limit);
        for (var i = 0; i < 8; i++) pipe.Worker.RestartSilentTrays();
        Assert.Empty(pipe.Registry.Restarted);
        pipe.Network.Go.SetResult();
    }

    // Mutants: leave the old program running; take it off the list and start a second one beside it.
    [Fact]
    public void TheSupervisorEndsTheTrayAndStartsANewOne()
    {
        var launcher = new Launcher();
        using var supervisor = new TraySupervisor(new Sessions(), launcher, NullLogger<TraySupervisor>.Instance);
        supervisor.Synchronize();
        launcher.Started[0].CanEnd = false;
        supervisor.Restart(7);
        Assert.Single(launcher.Started);
        launcher.Started[0].CanEnd = true;
        supervisor.Restart(7);
        Assert.Equal(2, launcher.Started.Count);
        Assert.True(launcher.Started[0].HasExited);
        Assert.Equal(launcher.Started[1].ProcessId, supervisor.ProcessIdForSession(7));
    }

    // Mutant: report from another thread than the page's own, and a page that hangs looks well.
    [Fact]
    public async Task APageThatHangsReportsNothing()
    {
        var tray = new Tray();
        using var hang = new ManualResetEventSlim();
        using var reporter = new PageReporter(tray, NullLogger<PageReporter>.Instance);
        await reporter.Report(CancellationToken.None).WaitAsync(Limit);
        Assert.Equal(TrayMessageKind.page, Assert.Single(tray.Sent).Kind);

        var busy = Task.Run(() => LockOverlay.OnPages(_ => hang.Wait(Limit)));
        await Task.Delay(300);
        var report = reporter.Report(CancellationToken.None);
        await Task.Delay(1000);
        Assert.Single(tray.Sent);
        hang.Set();
        await report.WaitAsync(Limit);
        await busy;
        Assert.Equal(2, tray.Sent.Count);
    }

    // Mutants: let the service send it; take a report without one of its two answers.
    [Fact]
    public async Task ThePageReportGoesOnlyToTheService()
    {
        var report = Report(true, true);
        await TrayProtocol.WriteAsync(new MemoryStream(), report, TrayDirection.ToService);
        await Assert.ThrowsAsync<UnauthorizedAccessException>(() => TrayProtocol.WriteAsync(new MemoryStream(), report, TrayDirection.ToTray));
        var half = new TrayMessage(TrayMessageKind.page, JsonSerializer.SerializeToElement(new { open = true }));
        await Assert.ThrowsAsync<JsonException>(() => TrayProtocol.WriteAsync(new MemoryStream(), half, TrayDirection.ToService));
    }

    private static TrayMessage Report(bool open, bool inFront) =>
        new(TrayMessageKind.page, JsonSerializer.SerializeToElement(new { open, inFront }));

    private static async Task<bool> Until(Func<bool> condition)
    {
        for (var i = 0; i < 100 && !condition(); i++) await Task.Delay(20);
        return condition();
    }

    private RuleSyncService Sync(Server server, Tray tray) => new(NullLogger<RuleSyncService>.Instance, _store,
        new ApiClient(new HttpClient(server) { BaseAddress = new Uri(_config.ApiBase!) }, _config), _config, tray)
    {
        VpnInterfacesReader = () => [],
    };

    public void Dispose()
    {
        _store.Dispose();
        try { Directory.Delete(_dir, recursive: true); } catch (Exception) { }
    }

    /// <summary>The service's side with a real two-way connection; the test plays the tray.</summary>
    private sealed class Pipe : IAsyncDisposable
    {
        public required TrayServerWorker Worker { get; init; }
        public required Stream Tray { get; init; }
        public required Registry Registry { get; init; }
        public required SlowNetwork Network { get; init; }

        public static async Task<Pipe> Open(PageInFrontTests test, ServicePairing? pairing = null)
        {
            var name = "osra-test-" + Guid.NewGuid().ToString("N");
            var service = new NamedPipeServerStream(name, PipeDirection.InOut, 1, PipeTransmissionMode.Byte, PipeOptions.Asynchronous);
            var tray = new NamedPipeClientStream(".", name, PipeDirection.InOut, PipeOptions.Asynchronous);
            await Task.WhenAll(service.WaitForConnectionAsync(), tray.ConnectAsync()).WaitAsync(Limit);
            var registry = new Registry();
            var network = new SlowNetwork();
            var worker = new TrayServerWorker(new Sessions(), new Factory(service), NullLogger<TrayServerWorker>.Instance,
                new ForegroundActivityAccumulator(test._store),
                new ApiClient(new HttpClient(network) { BaseAddress = new Uri(test._config.ApiBase!) }, test._config),
                test._config, new TrayServerEvents { Pairing = pairing }, registry);
            worker.Synchronize();
            var pipe = new Pipe { Worker = worker, Tray = tray, Registry = registry, Network = network };
            // One command that arrives shows that the connection counts.
            await worker.SendAsync(new TrayMessage(TrayMessageKind.ring));
            await pipe.Hear(TrayMessageKind.ring);
            return pipe;
        }

        public async Task<TrayMessage> Hear(TrayMessageKind kind)
        {
            while (true)
            {
                var message = await TrayProtocol.ReadAsync(Tray, TrayDirection.ToTray).WaitAsync(Limit);
                if (message.Kind == kind) return message;
            }
        }

        public Task Report(bool open, bool inFront) =>
            TrayProtocol.WriteAsync(Tray, PageInFrontTests.Report(open, inFront), TrayDirection.ToService);

        public async ValueTask DisposeAsync()
        {
            await Tray.DisposeAsync();
            Worker.Dispose();
        }
    }

    private sealed class Factory(Stream stream) : ITrayServerFactory
    {
        public ITrayServer Create(int sessionId, string userSid, int expectedPid) => new OneConnection(stream, sessionId);
    }

    private sealed class OneConnection(Stream stream, int sessionId) : ITrayServer
    {
        public Task<TrayPipeConnection> AcceptAsync(CancellationToken cancellationToken = default) =>
            Task.FromResult(new TrayPipeConnection(stream, sessionId, "user"));
        public ValueTask DisposeAsync() => ValueTask.CompletedTask;
    }

    private sealed class Sessions : IInteractiveSessionSource
    {
        public IReadOnlyList<InteractiveSession> List() => [new InteractiveSession(7, "user", true)];
    }

    private sealed class Registry : ITrayProcessRegistry
    {
        public List<int> Restarted { get; } = [];
        public int? ProcessIdForSession(int sessionId) => 42;
        public void Restart(int sessionId) => Restarted.Add(sessionId);
    }

    private sealed class Launcher : ITrayLauncher
    {
        public List<Program> Started { get; } = [];
        public ITrayProcess StartInstalledTray(InteractiveSession session)
        {
            Started.Add(new Program(100 + Started.Count));
            return Started[^1];
        }
    }

    private sealed class Program(int processId) : ITrayProcess
    {
        public bool CanEnd { get; set; } = true;
        public int ProcessId { get; } = processId;
        public bool HasExited { get; private set; }
        public void End() => HasExited = CanEnd;
        public void Dispose() { }
    }

    private sealed class Tray : ITrayCommandSink
    {
        public volatile bool InFront;
        public List<TrayMessage> Sent { get; } = [];
        public bool LockPageInFront => InFront;
        public Task SendAsync(TrayMessage message, CancellationToken cancellationToken = default)
        {
            Sent.Add(message);
            return Task.CompletedTask;
        }
    }

    private sealed class SlowNetwork : HttpMessageHandler
    {
        public TaskCompletionSource Asked { get; } = new(TaskCreationOptions.RunContinuationsAsynchronously);
        public TaskCompletionSource Go { get; } = new(TaskCreationOptions.RunContinuationsAsynchronously);
        protected override async Task<HttpResponseMessage> SendAsync(HttpRequestMessage request, CancellationToken cancellationToken)
        {
            Asked.TrySetResult();
            await Go.Task.WaitAsync(cancellationToken);
            return new HttpResponseMessage(HttpStatusCode.Created);
        }
    }

    private sealed class Server : HttpMessageHandler
    {
        public int Status { get; init; } = 200;
        public required string Commands { get; init; }
        public int Refuse { get; set; }
        public List<string> Receipts { get; } = [];
        public List<string> Said { get; } = [];

        protected override Task<HttpResponseMessage> SendAsync(HttpRequestMessage request, CancellationToken cancellationToken)
        {
            var path = request.RequestUri!.AbsolutePath;
            if (path.EndsWith("/ack"))
            {
                using var body = JsonDocument.Parse(request.Content!.ReadAsStream(cancellationToken));
                Said.Add(body.RootElement.GetProperty("status").GetString()!);
                Receipts.Add(path);
                return Answer(Refuse-- > 0 ? 503 : 200, "{}");
            }
            return path.EndsWith("/commands") ? Answer(Status, Commands) : Answer(404, "");
        }

        private static Task<HttpResponseMessage> Answer(int status, string body) =>
            Task.FromResult(new HttpResponseMessage((HttpStatusCode)status) { Content = new StringContent(body) });
    }
}
