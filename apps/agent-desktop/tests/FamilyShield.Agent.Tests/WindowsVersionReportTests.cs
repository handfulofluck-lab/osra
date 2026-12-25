using FamilyShield.Agent.Services;
using Microsoft.Data.Sqlite;
using Microsoft.Extensions.Logging.Abstractions;
using Xunit;

namespace FamilyShield.Agent.Tests;

/// <summary>
/// ADR-0060 (#1686): the running build reaches the server at once after an update, and the heartbeat
/// carries the current OS version.
/// </summary>
public sealed class WindowsVersionReportTests : IDisposable
{
    private readonly string _dbPath;

    public WindowsVersionReportTests()
    {
        _dbPath = Path.Combine(Path.GetTempPath(), "familyshield-tests", Guid.NewGuid().ToString("N") + ".db");
    }

    private LocalRuleStore OpenStore()
    {
        var store = new LocalRuleStore(NullLogger<LocalRuleStore>.Instance, _dbPath);
        store.Initialize();
        return store;
    }

    private sealed class FakeApi : ApiClient
    {
        public bool Ok { get; set; } = true;
        public List<TelemetryBatchDto> Sent { get; } = [];

        /// <summary>Completes on the first telemetry POST, so a startup row never waits for a tick.</summary>
        public TaskCompletionSource<bool> FirstPost { get; } = new(TaskCreationOptions.RunContinuationsAsynchronously);
        public FakeApi() : base(new HttpClient(), new AgentConfig()) { }

        internal override Task<bool> PostTelemetry(string deviceId, TelemetryBatchDto payload, CancellationToken ct = default)
        {
            Sent.Add(payload);
            FirstPost.TrySetResult(true);
            return Task.FromResult(Ok);
        }

        internal override Task<bool> PostActivityEvents(string deviceId, ActivityEventBatchDto batch, CancellationToken ct = default)
            => Task.FromResult(true);
    }

    private static TelemetryUploader Uploader(LocalRuleStore store, FakeApi api) =>
        new(NullLogger<TelemetryUploader>.Instance, store, api, new AgentConfig { DeviceId = "dev-1" });

    [Fact]
    public async Task TheStartReportIsSentOncePerBuild()
    {
        // Mutant: record the build unconditionally, or never record it. Then every restart reports, or a
        // quiet updated device never does.
        using var store = OpenStore();
        var api = new FakeApi();
        var uploader = Uploader(store, api);

        Assert.True(uploader.ShouldReportOnStart());   // first start: the server has been told nothing yet
        await uploader.UploadOnce(CancellationToken.None);
        Assert.False(uploader.ShouldReportOnStart());  // the server has this build now
        Assert.Single(api.Sent);

        // An in-place update brings a new header; the stored one no longer matches.
        store.RecordReportedBuild("agent-desktop/0.0.9+9 (windows)");
        Assert.True(uploader.ShouldReportOnStart());
    }

    [Fact]
    public async Task AFailedStartReportIsNotRecordedAsSeen()
    {
        using var store = OpenStore();
        var api = new FakeApi { Ok = false };
        var uploader = Uploader(store, api);

        await uploader.UploadOnce(CancellationToken.None);

        Assert.Null(store.LastReportedBuild());
        Assert.True(uploader.ShouldReportOnStart());
    }

    [Fact]
    public async Task TheHeartbeatCarriesTheOsVersion()
    {
        using var store = OpenStore();
        var api = new FakeApi();
        await Uploader(store, api).UploadOnce(CancellationToken.None);

        var sent = Assert.Single(api.Sent);
        Assert.Equal(Environment.OSVersion.VersionString, sent.OsVersion);
    }

    [Fact]
    public void TheReportedBuildSurvivesARestart()
    {
        using (var store = OpenStore()) store.RecordReportedBuild(DesktopClientIdentity.Header!);

        using var reopened = OpenStore();
        Assert.Equal(DesktopClientIdentity.Header, reopened.LastReportedBuild());
    }

    [Fact]
    public async Task StartingTheWorkerReportsANewBuildImmediately()
    {
        // Codex, #1887: the rows below must fail if the startup call in TelemetryUploader.ExecuteAsync is
        // deleted. Mutant: remove that call - this row never sees a POST and times out at the signal.
        using var store = OpenStore();
        var api = new FakeApi();
        var uploader = Uploader(store, api);

        await uploader.StartAsync(CancellationToken.None);
        var posted = await Task.WhenAny(api.FirstPost.Task, Task.Delay(TimeSpan.FromSeconds(10)));
        await uploader.StopAsync(CancellationToken.None);

        Assert.Same(api.FirstPost.Task, posted);
        Assert.Single(api.Sent);
        Assert.Equal(DesktopClientIdentity.Header, store.LastReportedBuild());

        // ...and the accepted build is on disk, so a restart after this run reads it back.
        using var reopened = OpenStore();
        Assert.Equal(DesktopClientIdentity.Header, reopened.LastReportedBuild());
    }

    [Fact]
    public async Task ARestartOnTheSameBuildSendsNothingOnStart()
    {
        // Mutant: drop the stored-build comparison. Then every restart sends an unasked-for heartbeat.
        using var store = OpenStore();
        store.RecordReportedBuild(DesktopClientIdentity.Header!);
        var api = new FakeApi();
        var uploader = Uploader(store, api);

        await uploader.StartAsync(CancellationToken.None);
        await Task.Delay(TimeSpan.FromMilliseconds(400));
        await uploader.StopAsync(CancellationToken.None);

        Assert.Empty(api.Sent);
    }

    [Fact]
    public async Task AFailedStartReportLeavesTheBuildUnrecordedForTheNextStart()
    {
        using var store = OpenStore();
        var api = new FakeApi { Ok = false };
        var uploader = Uploader(store, api);

        await uploader.StartAsync(CancellationToken.None);
        var posted = await Task.WhenAny(api.FirstPost.Task, Task.Delay(TimeSpan.FromSeconds(10)));
        await uploader.StopAsync(CancellationToken.None);

        Assert.Same(api.FirstPost.Task, posted);
        Assert.Null(store.LastReportedBuild());

        // The next start retries because the failed one was not recorded as seen.
        var api2 = new FakeApi();
        var next = Uploader(store, api2);
        await next.StartAsync(CancellationToken.None);
        var posted2 = await Task.WhenAny(api2.FirstPost.Task, Task.Delay(TimeSpan.FromSeconds(10)));
        await next.StopAsync(CancellationToken.None);
        Assert.Same(api2.FirstPost.Task, posted2);
    }

    /// <summary>
    /// Makes only the build-receipt write fail, on the real store and the real file: a BEFORE trigger
    /// that aborts any INSERT or UPDATE of the reported_build_v1 row and nothing else (Codex, #1887).
    /// </summary>
    private void InjectReceiptFailure()
    {
        using var conn = new SqliteConnection($"Data Source={_dbPath}");
        conn.Open();
        using var cmd = conn.CreateCommand();
        cmd.CommandText = """
            CREATE TRIGGER fail_reported_build_insert BEFORE INSERT ON agent_state
            WHEN NEW.key = 'reported_build_v1'
            BEGIN SELECT RAISE(ABORT, 'injected receipt failure'); END;
            CREATE TRIGGER fail_reported_build_update BEFORE UPDATE ON agent_state
            WHEN NEW.key = 'reported_build_v1'
            BEGIN SELECT RAISE(ABORT, 'injected receipt failure'); END;
            """;
        cmd.ExecuteNonQuery();
    }

    [Fact]
    public async Task AReceiptWriteFailureDoesNotHoldBackTheUsageAcknowledgment()
    {
        // Codex, #1887: the optional receipt used to be written before ClearPendingUsageBatch and without
        // a guard, so a failing receipt write left an accepted usage window pending for resend. Mutant:
        // restore that order without the try/catch - UploadOnce throws here and the window stays queued.
        using var store = OpenStore();
        InjectReceiptFailure();
        var now = new DateTime(2026, 12, 13, 10, 5, 0, DateTimeKind.Utc);
        store.AddAppMinutes("roblox", 4, "2026-12-13",
            new DateTime(2026, 12, 13, 10, 0, 0, DateTimeKind.Utc),
            new DateTime(2026, 12, 13, 10, 4, 0, DateTimeKind.Utc));

        var api = new FakeApi();
        var uploader = new TelemetryUploader(NullLogger<TelemetryUploader>.Instance, store, api,
            new AgentConfig { DeviceId = "dev-1" }, utcClock: () => now);

        await uploader.UploadOnce(CancellationToken.None);   // must not throw on the failed receipt write

        Assert.Single(api.Sent);
        Assert.Single(api.Sent[0].UsageWindows!);
        Assert.Null(store.LastReportedBuild());           // the receipt write failed...
        Assert.True(uploader.ShouldReportOnStart());      // ...so the build stays retryable

        // The accepted window is acknowledged: the next POST is a heartbeat with no windows.
        await uploader.UploadOnce(CancellationToken.None);
        Assert.Equal(2, api.Sent.Count);
        Assert.Null(api.Sent[1].UsageWindows);
    }

    [Fact]
    public async Task AFailedPostStillRetainsItsBatch()
    {
        // The other half of the same contract: a failed POST must keep the sealed batch for replay, and
        // must not record the build either.
        using var store = OpenStore();
        var now = new DateTime(2026, 12, 13, 10, 5, 0, DateTimeKind.Utc);
        store.AddAppMinutes("roblox", 4, "2026-12-13",
            new DateTime(2026, 12, 13, 10, 0, 0, DateTimeKind.Utc),
            new DateTime(2026, 12, 13, 10, 4, 0, DateTimeKind.Utc));

        var api = new FakeApi { Ok = false };
        var uploader = new TelemetryUploader(NullLogger<TelemetryUploader>.Instance, store, api,
            new AgentConfig { DeviceId = "dev-1" }, utcClock: () => now);

        await uploader.UploadOnce(CancellationToken.None);
        var first = Assert.Single(api.Sent[0].UsageWindows!);
        Assert.Null(store.LastReportedBuild());

        api.Ok = true;
        await uploader.UploadOnce(CancellationToken.None);
        var replay = Assert.Single(api.Sent[1].UsageWindows!);
        Assert.Equal(first.WindowId, replay.WindowId);
    }

    public void Dispose()
    {
        try
        {
            if (File.Exists(_dbPath)) File.Delete(_dbPath);
        }
        catch (IOException)
        {
        }
    }
}
