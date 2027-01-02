using FamilyShield.Agent.Services;
using Microsoft.Data.Sqlite;
using Microsoft.Extensions.Hosting;
using Microsoft.Extensions.Logging.Abstractions;
using OSRA.Service;
using Xunit;

namespace FamilyShield.Agent.Tests;

public sealed class EnrollmentRuntimeTests : IDisposable
{
    private readonly string _dir;
    private readonly LocalRuleStore _store;

    public EnrollmentRuntimeTests()
    {
        _dir = Path.Combine(Path.GetTempPath(), "osra-enrollment-runtime-tests", Guid.NewGuid().ToString("N"));
        Directory.CreateDirectory(_dir);
        _store = new LocalRuleStore(NullLogger<LocalRuleStore>.Instance,
            Path.Combine(_dir, "agent.db"), Path.Combine(_dir, "status.json"));
        _store.Initialize();
    }

    [Fact]
    public async Task SameEnrollmentWithAnActiveHostReloadsWithoutStoppingOrCommittingAgain()
    {
        var stored = Config("same-a", "device-a");
        var activity = new FakeActivityGate();
        var hosts = new List<FakeHost>();
        var commits = new CommitCounter();
        var loadCalls = 0;
        var coordinator = Coordinator(stored, hosts, activity, commits, () => loadCalls++);

        await coordinator.StartPairedRuntime(1, CancellationToken.None);
        await coordinator.StartPairedRuntime(1, CancellationToken.None);

        Assert.Equal(2, loadCalls);
        Assert.Equal(1, commits.Count);
        var host = Assert.Single(hosts);
        Assert.Equal(1, host.StartCalls);
        Assert.Equal(0, host.StopCalls);
        Assert.True(coordinator.RuntimeStarted);
        Assert.False(activity.EnrollmentSamplingPaused);
    }

    [Fact]
    public async Task MatchingCommittedEnrollmentWithNoActiveHostStillStarts()
    {
        _store.CommitEnrollmentBoundary("same-a", hasFractionalCarry: false);
        var activity = new FakeActivityGate();
        var hosts = new List<FakeHost>();
        var commits = new CommitCounter();
        var coordinator = Coordinator(Config("same-a", "device-a"), hosts, activity, commits);

        await coordinator.StartPairedRuntime(1, CancellationToken.None);

        Assert.Equal(1, commits.Count);
        var host = Assert.Single(hosts);
        Assert.Equal(1, host.StartCalls);
        Assert.Equal("same-a", host.Config!.LocalEnrollmentId);
        Assert.True(coordinator.RuntimeStarted);
        Assert.False(activity.EnrollmentSamplingPaused);
    }

    [Fact]
    public async Task ChangedEnrollmentStopsAndClearsBeforeCommittingAndStartingB()
    {
        var stored = Config("enroll-a", "device-a");
        var activity = new FakeActivityGate();
        var hosts = new List<FakeHost>();
        var commits = new CommitCounter();
        var coordinator = Coordinator(stored, hosts, activity, commits, reload: () => stored);
        await coordinator.StartPairedRuntime(1, CancellationToken.None);
        activity.Events.Clear();
        hosts[0].Events.Clear();

        stored = Config("enroll-b", "device-b");
        activity.CarryToReport = true;
        await coordinator.StartPairedRuntime(1, CancellationToken.None);

        Assert.Equal(2, hosts.Count);
        Assert.Equal(1, hosts[0].StopCalls);
        Assert.Equal(1, hosts[1].StartCalls);
        Assert.Equal("enroll-b", hosts[1].Config!.LocalEnrollmentId);
        Assert.Equal("enroll-b", _store.CommittedEnrollmentId());
        Assert.Equal("ambiguous", State("enrollment_cutover"));
        Assert.Equal(2, commits.Count);
        Assert.Equal(
            ["pause", "stop:enroll-a", "reset", "commit:enroll-b", "start:enroll-b", "resume"],
            activity.Events);
        Assert.False(activity.EnrollmentSamplingPaused);
    }

    [Fact]
    public async Task FailedStopHoldsBWithoutCommittingOrStartingAndKeepsSamplingPaused()
    {
        var stored = Config("enroll-a", "device-a");
        var activity = new FakeActivityGate();
        var hosts = new List<FakeHost>();
        var commits = new CommitCounter();
        var coordinator = Coordinator(stored, hosts, activity, commits, reload: () => stored);
        await coordinator.StartPairedRuntime(1, CancellationToken.None);
        activity.Events.Clear();
        hosts[0].StopException = new IOException("injected stop failure");

        stored = Config("enroll-b", "device-b");
        await Assert.ThrowsAsync<IOException>(() =>
            coordinator.StartPairedRuntime(1, CancellationToken.None));

        Assert.Equal(1, commits.Count);
        var host = Assert.Single(hosts);
        Assert.Equal(1, host.StopCalls);
        Assert.Equal("enroll-a", _store.CommittedEnrollmentId());
        Assert.True(activity.EnrollmentSamplingPaused);
        Assert.DoesNotContain("reset", activity.Events);
    }

    // osra-security#177: the computer is locked and paused by family A, then it is paired with family B.
    // Mutants: clear nothing; clear after the new part has started (B's own Lock is lost).
    [Fact]
    public async Task ANewPairingEndsTheLockOfTheEarlierOneAndKeepsItsOwn()
    {
        var stored = Config("enroll-a", "device-a");
        var file = new RestrictionsInMemory();
        using var computer = new Computer(_store, file);
        var coordinator = Coordinator(stored, [], new FakeActivityGate(), new CommitCounter(), reload: () => stored, sink: computer.Worker);
        await coordinator.StartPairedRuntime(1, CancellationToken.None);
        await computer.Worker.SendAsync(new TrayMessage(TrayMessageKind.@lock));
        await computer.Worker.SendAsync(new TrayMessage(TrayMessageKind.pause));
        Assert.Equal(PageReason.Paused, computer.Page());
        Assert.Equal(PageReason.Paused, file.AfterARestart());

        stored = Config("enroll-b", "device-b");
        await coordinator.StartPairedRuntime(1, CancellationToken.None);
        Assert.Null(computer.Page());
        Assert.Null(file.AfterARestart());

        // The next family's Lock comes as soon as its part exists.
        stored = Config("enroll-c", "device-c");
        var third = Coordinator(stored, [], new FakeActivityGate(), new CommitCounter(), sink: computer.Worker,
            onHost: _ => computer.Worker.SendAsync(new TrayMessage(TrayMessageKind.@lock)).GetAwaiter().GetResult());
        await third.StartPairedRuntime(1, CancellationToken.None);
        Assert.Equal(PageReason.Locked, computer.Page());
        Assert.Equal(PageReason.Locked, file.AfterARestart());
    }

    // A wind-down that hasn't ended yet, and a stop of the service right before the new number is written down.
    // Mutant: clear only after the number is written down, so the next start takes the computer for the same pairing and keeps the lock.
    [Fact]
    public async Task AStopInTheMiddleOfANewPairingDoesNotSaveTheEarlierLock()
    {
        _store.CommitEnrollmentBoundary("enroll-a", hasFractionalCarry: false);
        var file = new RestrictionsInMemory();
        using (var computer = new Computer(_store, file))
        {
            await computer.Worker.SendAsync(new TrayMessage(TrayMessageKind.wind_down,
                System.Text.Json.JsonSerializer.SerializeToElement(new { minutes = 5 })));
            Assert.Equal(PageReason.WoundDown, file.AfterARestart(TimeSpan.FromMinutes(6)));
            var stopped = Coordinator(Config("enroll-b", "device-b"), [], new FakeActivityGate(), new CommitCounter(), sink: computer.Worker,
                beforeCommit: () => throw new IOException("the service stops here"));
            await Assert.ThrowsAsync<IOException>(() => stopped.StartPairedRuntime(1, CancellationToken.None));
        }
        Assert.Equal("enroll-a", _store.CommittedEnrollmentId());
        Assert.Null(file.AfterARestart(TimeSpan.FromMinutes(6)));
    }

    // A new start of the service and an update of the app. Mutants: clear at every start; take an update for a new pairing.
    [Theory]
    [InlineData(false)]
    [InlineData(true)]
    public async Task ARestartOrAnUpdateKeepsTheLock(bool update)
    {
        if (update) _store.GetOrCreateEnrollmentUpgradeIntent("same-a");
        else _store.CommitEnrollmentBoundary("same-a", hasFractionalCarry: false);
        var file = new RestrictionsInMemory();
        using var computer = new Computer(_store, file);
        await computer.Worker.SendAsync(new TrayMessage(TrayMessageKind.@lock));

        await Coordinator(Config("same-a", "device-a"), [], new FakeActivityGate(), new CommitCounter(), sink: computer.Worker)
            .StartPairedRuntime(1, CancellationToken.None);

        Assert.Equal("same-a", _store.CommittedEnrollmentId());
        Assert.Equal(PageReason.Locked, computer.Page());
        Assert.Equal(PageReason.Locked, file.AfterARestart());
    }

    /// <summary>The service's part for the trays, with its real record of what is locked. Nothing of Windows.</summary>
    private sealed class Computer : IInteractiveSessionSource, ITrayServerFactory, IDisposable
    {
        private readonly DesktopRestrictionState _locks;
        public TrayServerWorker Worker { get; }

        public Computer(LocalRuleStore store, IRestrictionStore file)
        {
            _locks = new DesktopRestrictionState(file);
            var config = AgentConfig.CreateUnpairedTransport(allowEnvironmentOverrides: false);
            Worker = new TrayServerWorker(this, this, NullLogger<TrayServerWorker>.Instance, new ForegroundActivityAccumulator(store),
                new ApiClient(new HttpClient { BaseAddress = new Uri("https://unit.test") }, config), config, new TrayServerEvents(),
                restrictions: _locks, store: store);
        }

        public PageReason? Page() => _locks.PageFor(7, DateTime.UtcNow);
        public IReadOnlyList<InteractiveSession> List() => [new InteractiveSession(7, "S-1-5-21-1", true)];
        public ITrayServer Create(int sessionId, string userSid, int expectedPid) => throw new NotSupportedException();
        public void Dispose() => Worker.Dispose();
    }

    private sealed class RestrictionsInMemory : IRestrictionStore
    {
        private IReadOnlyList<SessionRestriction> _saved = [];
        public IReadOnlyList<SessionRestriction> Load() => _saved;
        public void Save(IReadOnlyList<SessionRestriction> restrictions) => _saved = restrictions;

        public PageReason? AfterARestart(TimeSpan later = default)
        {
            var copy = new RestrictionsInMemory { _saved = _saved };
            return new DesktopRestrictionState(copy).PageFor(7, DateTime.UtcNow + later);
        }
    }

    private RuntimeCoordinator Coordinator(
        AgentConfig stored,
        List<FakeHost> hosts,
        FakeActivityGate activity,
        CommitCounter commits,
        Action? onLoad = null,
        Func<AgentConfig>? reload = null,
        ITrayCommandSink? sink = null,
        Action? beforeCommit = null,
        Action<AgentConfig>? onHost = null)
    {
        var transport = AgentConfig.CreateUnpairedTransport(allowEnvironmentOverrides: false);
        return new RuntimeCoordinator(
            transport,
            _store,
            sink ?? new FakeSink(),
            new DesktopCapabilitiesStore(),
            () => { onLoad?.Invoke(); return reload is null ? stored : reload(); },
            config =>
            {
                var host = new FakeHost(config, activity.Events);
                hosts.Add(host);
                onHost?.Invoke(config);
                return host;
            },
            activity,
            (config, hadFractionalCarry) =>
            {
                commits.Count++;
                activity.Events.Add($"commit:{config.LocalEnrollmentId}");
                beforeCommit?.Invoke();
                return _store.CommitEnrollmentBoundary(config.LocalEnrollmentId!, hadFractionalCarry);
            });
    }

    private sealed class CommitCounter
    {
        public int Count { get; set; }
    }

    private static AgentConfig Config(string enrollmentId, string deviceId) => new()
    {
        DeviceJwt = $"jwt-{deviceId}",
        DeviceId = deviceId,
        ChildId = "child-a",
        LocalEnrollmentId = enrollmentId,
    };

    private string? State(string key)
    {
        using var conn = new SqliteConnection($"Data Source={Path.Combine(_dir, "agent.db")}");
        conn.Open();
        using var cmd = conn.CreateCommand();
        cmd.CommandText = "SELECT value FROM agent_state WHERE key = $key";
        cmd.Parameters.AddWithValue("$key", key);
        return cmd.ExecuteScalar() as string;
    }

    private sealed class FakeSink : ITrayCommandSink
    {
        public Task SendAsync(TrayMessage message, CancellationToken cancellationToken = default) => Task.CompletedTask;
    }

    private sealed class FakeActivityGate : IEnrollmentActivityGate
    {
        public bool EnrollmentSamplingPaused { get; private set; }
        public bool CarryToReport { get; set; }
        public List<string> Events { get; } = [];

        public void PauseEnrollmentSampling()
        {
            EnrollmentSamplingPaused = true;
            Events.Add("pause");
        }

        public bool ResetEnrollmentCarry()
        {
            Events.Add("reset");
            return CarryToReport;
        }

        public void ResumeEnrollmentSampling()
        {
            EnrollmentSamplingPaused = false;
            Events.Add("resume");
        }
    }

    private sealed class FakeHost(AgentConfig config, List<string> events) : IHost
    {
        public AgentConfig Config { get; } = config;
        public List<string> Events { get; } = events;
        public int StartCalls { get; private set; }
        public int StopCalls { get; private set; }
        public Exception? StopException { get; set; }
        public IServiceProvider Services => throw new NotSupportedException();

        public Task StartAsync(CancellationToken cancellationToken = default)
        {
            StartCalls++;
            Events.Add($"start:{Config.LocalEnrollmentId}");
            return Task.CompletedTask;
        }

        public Task StopAsync(CancellationToken cancellationToken = default)
        {
            StopCalls++;
            Events.Add($"stop:{Config.LocalEnrollmentId}");
            if (StopException is not null) throw StopException;
            return Task.CompletedTask;
        }

        public void Dispose() { }
    }

    public void Dispose()
    {
        _store.Dispose();
        try { Directory.Delete(_dir, recursive: true); } catch (Exception) { }
    }
}
