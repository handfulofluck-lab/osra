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

    private RuntimeCoordinator Coordinator(
        AgentConfig stored,
        List<FakeHost> hosts,
        FakeActivityGate activity,
        CommitCounter commits,
        Action? onLoad = null,
        Func<AgentConfig>? reload = null)
    {
        var transport = AgentConfig.CreateUnpairedTransport(allowEnvironmentOverrides: false);
        return new RuntimeCoordinator(
            transport,
            _store,
            new FakeSink(),
            new DesktopCapabilitiesStore(),
            () => { onLoad?.Invoke(); return reload is null ? stored : reload(); },
            config =>
            {
                var host = new FakeHost(config, activity.Events);
                hosts.Add(host);
                return host;
            },
            activity,
            (config, hadFractionalCarry) =>
            {
                commits.Count++;
                activity.Events.Add($"commit:{config.LocalEnrollmentId}");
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
