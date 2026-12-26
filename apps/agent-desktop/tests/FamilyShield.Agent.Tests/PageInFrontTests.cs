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
        sync.ConfirmDelay = (_, _) => Task.CompletedTask;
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

        public static async Task<Pipe> Open(PageInFrontTests test)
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
                test._config, new TrayServerEvents(), registry);
            worker.Synchronize();
            var pipe = new Pipe { Worker = worker, Tray = tray, Registry = registry, Network = network };
            // One command that arrives shows that the connection counts.
            await worker.SendAsync(new TrayMessage(TrayMessageKind.ring));
            Assert.Equal(TrayMessageKind.ring, (await TrayProtocol.ReadAsync(tray, TrayDirection.ToTray)).Kind);
            return pipe;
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

        protected override Task<HttpResponseMessage> SendAsync(HttpRequestMessage request, CancellationToken cancellationToken)
        {
            var path = request.RequestUri!.AbsolutePath;
            if (path.EndsWith("/ack"))
            {
                Receipts.Add(path);
                return Answer(Refuse-- > 0 ? 503 : 200, "{}");
            }
            return path.EndsWith("/commands") ? Answer(Status, Commands) : Answer(404, "");
        }

        private static Task<HttpResponseMessage> Answer(int status, string body) =>
            Task.FromResult(new HttpResponseMessage((HttpStatusCode)status) { Content = new StringContent(body) });
    }
}
