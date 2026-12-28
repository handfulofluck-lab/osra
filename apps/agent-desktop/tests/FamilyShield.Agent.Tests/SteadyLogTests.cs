using System.Diagnostics;
using System.Net;
using System.Reflection;
using System.Runtime.CompilerServices;
using System.Text;
using FamilyShield.Agent.Services;
using Microsoft.Extensions.DependencyInjection;
using Microsoft.Extensions.Hosting;
using Microsoft.Extensions.Logging;
using Microsoft.Extensions.Logging.Abstractions;
using Microsoft.Extensions.Logging.EventLog;
using Microsoft.Extensions.Options;
using Xunit;

namespace FamilyShield.Agent.Tests;

/// <summary>A log entry that Windows does not take must not stop anything. Windows' log is replaced by one that refuses or hangs.</summary>
public sealed class SteadyLogTests : IDisposable
{
    private static readonly TimeSpan Limit = TimeSpan.FromSeconds(15);
    private readonly string _dir = Path.Combine(Path.GetTempPath(), "osra-steady-log", Guid.NewGuid().ToString("N"));

    public void Dispose()
    {
        try { Directory.Delete(_dir, recursive: true); } catch (Exception) { }
    }

    // Mutants: pass the error on; forget the count; say it again with each entry; count the line that says it.
    [Fact]
    public void WhatWindowsRefusesIsCountedAndSaidOnce()
    {
        var windows = new WindowsLog();
        var refused = 0;
        windows.OnWrite = _ => { if (++refused <= 3) throw new InvalidOperationException("Cannot open log for source"); };
        using (var log = new SteadyLog(windows))
        {
            var logger = log.CreateLogger("Part");
            for (var i = 1; i <= 5; i++) logger.LogWarning("entry {Number}", i);
        }
        Assert.Equal(["entry 4", "Log entries that could not be written before this one: 3", "entry 5"], windows.Written);
        Assert.Equal(1, windows.Closed);
    }

    // Mutant: forget the number when the line that says it is refused.
    [Fact]
    public void ANumberThatIsRefusedIsSaidLater()
    {
        var windows = new WindowsLog();
        var tries = 0;
        windows.OnWrite = _ => { if (++tries is 1 or 3) throw new InvalidOperationException("Cannot open log for source"); };
        using (var log = new SteadyLog(windows))
        {
            var logger = log.CreateLogger("Part");
            for (var i = 1; i <= 3; i++) logger.LogWarning("entry {Number}", i);
        }
        Assert.Equal(["entry 2", "entry 3", "Log entries that could not be written before this one: 1"], windows.Written);
    }

    // Mutants: wait for a free place; keep everything; leave out of the count what found no place; let the end wait for the log.
    [Fact]
    public void ALogThatHangsHoldsUpNobody()
    {
        var windows = new WindowsLog();
        using var inside = new ManualResetEventSlim();
        using var release = new ManualResetEventSlim();
        windows.OnWrite = _ => { inside.Set(); release.Wait(Limit); };
        var log = new SteadyLog(windows);
        var logger = log.CreateLogger("Part");
        logger.LogWarning("the first");
        Assert.True(inside.Wait(Limit));
        var watch = Stopwatch.StartNew();
        for (var i = 0; i < SteadyLog.Room + 800; i++) logger.LogWarning("more");
        Assert.True(watch.Elapsed < TimeSpan.FromSeconds(5), $"{watch.Elapsed}");
        Assert.Empty(windows.Written);
        release.Set();
        log.Dispose();
        Assert.Equal(["the first", "Log entries that could not be written before this one: 800"], windows.Written.Take(2));
        Assert.Equal(SteadyLog.Room + 2, windows.Written.Count);

        // After the end nothing is taken, and nothing is thrown.
        logger.LogWarning("too late");
        Assert.Equal(SteadyLog.Room + 2, windows.Written.Count);

    }

    // Mutants: close it only when the wait was long enough; close it during a write; close it again with the second Dispose;
    // let an error while closing out of the thread, which ends the whole test program.
    [Theory]
    [InlineData(false)]
    [InlineData(true)]
    public void AWriteThatOutlivesTheEndClosesTheLogOnce(bool closingFails)
    {
        using var entered = new ManualResetEventSlim();
        using var release = new ManualResetEventSlim();
        using var closed = new ManualResetEventSlim();
        var windows = new WindowsLog
        {
            OnWrite = _ => { entered.Set(); release.Wait(TimeSpan.FromMinutes(1)); },
            OnClose = () => { closed.Set(); if (closingFails) throw new InvalidOperationException("can't be closed"); },
        };
        var log = new SteadyLog(windows);
        log.CreateLogger("Part").LogWarning("slow");
        Assert.True(entered.Wait(Limit));
        var watch = Stopwatch.StartNew();
        log.Dispose();
        Assert.True(watch.Elapsed < TimeSpan.FromSeconds(10), $"{watch.Elapsed}");
        Assert.Equal(0, windows.Closed);
        release.Set();
        Assert.True(closed.Wait(Limit));
        log.Dispose();
        Assert.Equal(1, windows.Closed);
        Assert.Equal(["slow"], windows.Written);
    }

    // A text that cannot be made is the writer's mistake, and it stops nobody either.
    [Fact]
    public void AnEntryWithoutATextIsOnlyLost()
    {
        var windows = new WindowsLog();
        using (var log = new SteadyLog(windows))
        {
            var logger = log.CreateLogger("Part");
            logger.Log(LogLevel.Error, default, 0, null, (_, _) => throw new FormatException("no text"));
            logger.LogWarning("the next");
        }
        Assert.Equal(["the next", "Log entries that could not be written before this one: 1"], windows.Written);
    }

    // The rules can't be read, which is a log entry, and behind them wait a Lock and later its Unlock.
    // Mutant: give the service Windows' own log.
    [Theory]
    [InlineData(Fault.Refuses)]
    [InlineData(Fault.Hangs)]
    public async Task ALockComesAndGoes(Fault fault)
    {
        using var broken = new Broken(fault);
        using var store = Store();
        var server = new Server { Commands = """[{"id":"a","type":"lock"},{"id":"b","type":"pause_internet"}]""" };
        var tray = new Tray();
        if (fault == Fault.Refuses)
        {
            await Assert.ThrowsAnyAsync<Exception>(() => Sync(broken.WithoutUs).Tick(CancellationToken.None));
            Assert.Empty(tray.Sent);
        }

        var sync = Sync(broken.WithUs);
        await sync.Tick(CancellationToken.None).WaitAsync(Limit);
        Assert.Equal([TrayMessageKind.@lock], tray.Sent);
        Assert.True(store.Paused);
        server.Commands = """[{"id":"c","type":"unlock"},{"id":"d","type":"resume_internet"}]""";
        await sync.Tick(CancellationToken.None).WaitAsync(Limit);
        Assert.Equal([TrayMessageKind.@lock, TrayMessageKind.unlock], tray.Sent);
        Assert.False(store.Paused);
        // Then the rules come, and the web filter has them.
        server.Commands = "[]";
        server.Rules = """{"service":"running","serviceVersion":1,"webFilter":{"blockedDomains":["bad.example"]}}""";
        await sync.Tick(CancellationToken.None).WaitAsync(Limit);
        Assert.True(store.ShouldBlock("bad.example", "http://bad.example/"));

        RuleSyncService Sync(ILoggerFactory log)
        {
            var config = new AgentConfig { ApiBase = "http://127.0.0.1", ChildId = "child-1", DeviceId = "device-1", DeviceJwt = "synthetic" };
            return new RuleSyncService(log.CreateLogger<RuleSyncService>(), store,
                new ApiClient(new HttpClient(server) { BaseAddress = new Uri("http://127.0.0.1") }, config), config, tray)
            {
                ReleaseProxy = () => { },
                EnsureProxyEnforced = () => { },
                ProxyRunningReader = () => true,
                ReadRegistryValue = name => name == "ProxyEnable" ? 1 : "127.0.0.1:8877",
                VpnInterfacesReader = () => [],
            };
        }
    }

    // The second press within a minute is a log entry. Mutant: give the worker Windows' own log, and its window gets no answer.
    [Theory]
    [InlineData(Fault.Refuses)]
    [InlineData(Fault.Hangs)]
    public async Task AnSosGoesOutOnceAndEachPressGetsItsAnswer(Fault fault)
    {
        using var broken = new Broken(fault);
        using var store = Store();
        if (fault == Fault.Refuses)
        {
            var (_, lost) = Press(broken.WithoutUs);
            await lost();
            await Assert.ThrowsAnyAsync<Exception>(lost);
        }

        var (server, press) = Press(broken.WithUs);
        for (var i = 0; i < 2; i++)
        {
            var answer = await press().WaitAsync(Limit);
            Assert.Equal(TrayMessageKind.sos_result, answer!.Kind);
            Assert.True(answer.Payload!.Value.GetProperty("accepted").GetBoolean());
        }
        Assert.Equal(1, server.Alerts);

        (Server, Func<Task<TrayMessage?>>) Press(ILoggerFactory log)
        {
            var alerts = new Server();
            var config = new AgentConfig { DeviceId = "device-test", ChildId = "child-test", HmacSecret = "unit-test-secret" };
            var worker = new TrayServerWorker(new NoSessions(), new NoServers(), log.CreateLogger<TrayServerWorker>(),
                new ForegroundActivityAccumulator(store),
                new ApiClient(new HttpClient(alerts) { BaseAddress = new Uri("https://unit.test") }, config), config,
                new TrayServerEvents(), restrictions: new DesktopRestrictionState(), clock: () => new DateTime(2026, 12, 26, 12, 0, 0, DateTimeKind.Utc));
            var handle = typeof(TrayServerWorker).GetMethod("HandleMessage", BindingFlags.Instance | BindingFlags.NonPublic)!;
            return (alerts, () => (Task<TrayMessage?>)handle.Invoke(worker, [7, "user", new TrayMessage(TrayMessageKind.sos), CancellationToken.None])!);
        }
    }

    // .NET ends the whole program when a part that runs in the background fails. The first row is the check itself.
    [Theory]
    [InlineData(false)]
    [InlineData(true)]
    public async Task ThePartsInTheBackgroundGoOn(bool withUs)
    {
        using var broken = new Broken(Fault.Refuses);
        var rounds = new Rounds();
        var builder = Host.CreateApplicationBuilder();
        builder.Services.AddSingleton<ILoggerFactory>(withUs ? broken.WithUs : broken.WithoutUs);
        builder.Services.AddHostedService(provider => rounds.With(provider.GetRequiredService<ILogger<Rounds>>()));
        using var host = builder.Build();
        var stopping = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
        host.Services.GetRequiredService<IHostApplicationLifetime>().ApplicationStopping.Register(() => stopping.TrySetResult());
        try { await host.StartAsync(); } catch (Exception) when (!withUs) { return; }
        var first = await Task.WhenAny(rounds.Ten.Task, stopping.Task, Task.Delay(Limit));
        Assert.Same(withUs ? rounds.Ten.Task : stopping.Task, first);
        try { await host.StopAsync(); } catch (Exception) when (!withUs) { }
    }

    // Mutants: leave Windows' own in; keep a second one; write every small note into Windows' log.
    [Fact]
    public void AHostUsesItInPlaceOfWindowsOwn()
    {
        var builder = Host.CreateApplicationBuilder();
        Assert.Contains(builder.Services, service => service.ImplementationType == typeof(EventLogLoggerProvider));
        SteadyLog.Use(builder.Services);
        SteadyLog.Use(builder.Services);
        using var host = builder.Build();
        var logs = host.Services.GetServices<ILoggerProvider>().ToList();
        Assert.Single(logs.OfType<SteadyLog>());
        Assert.Empty(logs.OfType<EventLogLoggerProvider>());
        var rules = host.Services.GetRequiredService<IOptions<LoggerFilterOptions>>().Value.Rules
            .Where(rule => rule.ProviderName == typeof(SteadyLog).FullName).ToList();
        Assert.NotEmpty(rules);
        Assert.All(rules, rule => Assert.Equal((false, true),
            (rule.Filter!(null, null, LogLevel.Information), rule.Filter!(null, null, LogLevel.Warning))));
    }

    // Mutant: forget one. The service builds a second host for a paired computer, and the web filter runs in that one.
    [Fact]
    public void EveryHostOfOsraUsesIt()
    {
        var source = Path.GetFullPath(Path.Combine(Here(), "..", "..", "..", "src"));
        var hosts = Directory.GetFiles(source, "*.cs", SearchOption.AllDirectories)
            .Where(file => !file.Split(Path.DirectorySeparatorChar).Any(part => part is "bin" or "obj"))
            .Select(File.ReadAllText).Where(text => text.Contains("CreateApplicationBuilder(")).ToList();
        Assert.Equal(3, hosts.Count);
        Assert.All(hosts, text =>
        {
            Assert.Equal(2, text.Split("CreateApplicationBuilder(").Length);
            Assert.InRange(text.IndexOf("SteadyLog.Use(builder.Services);", StringComparison.Ordinal),
                text.IndexOf("CreateApplicationBuilder(", StringComparison.Ordinal), text.LastIndexOf("builder.Build()", StringComparison.Ordinal));
        });
    }

    private static string Here([CallerFilePath] string path = "") => path;

    private LocalRuleStore Store() =>
        new(NullLogger<LocalRuleStore>.Instance, Path.Combine(_dir, "agent.db"), Path.Combine(_dir, "status.json"));

    public enum Fault { Refuses, Hangs }

    /// <summary>The same broken log twice: as .NET hands it to everybody, and behind ours.</summary>
    private sealed class Broken : IDisposable
    {
        private readonly ManualResetEventSlim _release = new();
        public ILoggerFactory WithoutUs { get; }
        public ILoggerFactory WithUs { get; }

        public Broken(Fault fault)
        {
            Action<string> write = fault == Fault.Refuses
                ? _ => throw new InvalidOperationException("Cannot open log for source")
                : _ => _release.Wait(TimeSpan.FromMinutes(1));
            WithoutUs = new LoggerFactory([new WindowsLog { OnWrite = write }]);
            WithUs = new LoggerFactory([new SteadyLog(new WindowsLog { OnWrite = write })]);
        }

        public void Dispose()
        {
            _release.Set();
            WithUs.Dispose();
            WithoutUs.Dispose();
        }
    }

    private sealed class WindowsLog : ILoggerProvider, ILogger
    {
        public Action<string> OnWrite { get; set; } = _ => { };
        public List<string> Written { get; } = [];
        public Action OnClose { get; set; } = () => { };
        public int Closed;
        public ILogger CreateLogger(string categoryName) => this;
        public void Dispose()
        {
            Interlocked.Increment(ref Closed);
            OnClose();
        }
        public IDisposable? BeginScope<TState>(TState state) where TState : notnull => null;
        public bool IsEnabled(LogLevel logLevel) => true;

        public void Log<TState>(LogLevel logLevel, EventId eventId, TState state, Exception? exception, Func<TState, Exception?, string> formatter)
        {
            var text = formatter(state, exception);
            OnWrite(text);
            Written.Add(text);
        }
    }

    private sealed class Rounds : BackgroundService
    {
        private ILogger? _log;
        public TaskCompletionSource Ten { get; } = new(TaskCreationOptions.RunContinuationsAsynchronously);

        public Rounds With(ILogger log)
        {
            _log = log;
            return this;
        }

        protected override async Task ExecuteAsync(CancellationToken stoppingToken)
        {
            for (var round = 1; !stoppingToken.IsCancellationRequested; round++)
            {
                await Task.Delay(10, stoppingToken);
                _log!.LogWarning("round {Round}", round);
                if (round == 10) Ten.TrySetResult();
            }
        }
    }

    private sealed class Server : HttpMessageHandler
    {
        public string Commands { get; set; } = "[]";
        public string? Rules { get; set; }
        public int Alerts { get; private set; }

        protected override Task<HttpResponseMessage> SendAsync(HttpRequestMessage request, CancellationToken cancellationToken)
        {
            var path = request.RequestUri!.PathAndQuery;
            var (status, body) = path.StartsWith("/v1/rules/") ? (Rules is null ? HttpStatusCode.NotFound : HttpStatusCode.OK, Rules ?? "")
                : path.Contains("/commands") ? (HttpStatusCode.OK, Commands)
                : path.Contains("/alerts") ? (HttpStatusCode.Created, "{}") : (HttpStatusCode.NotFound, "");
            if (path.Contains("/alerts")) Alerts++;
            return Task.FromResult(new HttpResponseMessage(status) { Content = new StringContent(body, Encoding.UTF8, "application/json") });
        }
    }

    private sealed class Tray : ITrayCommandSink
    {
        public List<TrayMessageKind> Sent { get; } = [];

        public Task SendAsync(TrayMessage message, CancellationToken cancellationToken = default)
        {
            Sent.Add(message.Kind);
            return Task.CompletedTask;
        }
    }

    private sealed class NoSessions : IInteractiveSessionSource
    {
        public IReadOnlyList<InteractiveSession> List() => [];
    }

    private sealed class NoServers : ITrayServerFactory
    {
        public ITrayServer Create(int sessionId, string userSid, int expectedPid) => throw new NotSupportedException();
    }
}
