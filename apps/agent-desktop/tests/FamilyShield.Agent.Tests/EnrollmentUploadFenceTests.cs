using FamilyShield.Agent.Services;
using Microsoft.Data.Sqlite;
using Microsoft.Extensions.Logging.Abstractions;
using Xunit;

namespace FamilyShield.Agent.Tests;

public sealed class EnrollmentUploadFenceTests : IDisposable
{
    private static readonly DateTime Now = new(2026, 12, 15, 12, 0, 0, DateTimeKind.Utc);
    private readonly string _dir;
    private readonly string _dbPath;

    public EnrollmentUploadFenceTests()
    {
        _dir = Path.Combine(Path.GetTempPath(), "osra-enrollment-upload-tests", Guid.NewGuid().ToString("N"));
        Directory.CreateDirectory(_dir);
        _dbPath = Path.Combine(_dir, "agent.db");
    }

    [Fact]
    public void LateACleanupCannotClearOrMarkFreshBState()
    {
        using var store = OpenStore();
        store.CommitEnrollmentBoundary("enroll-a", hasFractionalCarry: false);
        store.AddAppMinutes("app-a", 1, "2026-12-15", Now.AddMinutes(-1), Now);
        store.SealOrGetPendingUsageBatch(Now, "enroll-a");
        store.CommitEnrollmentBoundary("enroll-b", hasFractionalCarry: false);
        store.AddAppMinutes("app-b", 1, "2026-12-15", Now.AddMinutes(-1), Now);
        store.LogUrl("b.example", "https://b.example/", null, false);
        store.SealOrGetPendingUsageBatch(Now, "enroll-b");
        var cursor = ScalarLong("SELECT MAX(id) FROM url_log");

        Assert.Empty(store.SealOrGetPendingUsageBatch(Now, "enroll-a"));
        store.ClearPendingUsageBatch("enroll-a");
        store.MarkAppUsageUploaded("enroll-a");
        store.MarkTelemetryUploaded(cursor, "enroll-a");
        store.RecordReportedBuild("build-a", "enroll-a");

        Assert.NotNull(State("pending_usage_batch"));
        Assert.Equal(0, ScalarInt("SELECT uploaded FROM app_usage WHERE process = 'app-b'"));
        Assert.Equal(0, ScalarInt("SELECT uploaded FROM url_log WHERE id = " + cursor));
        Assert.Null(store.LastReportedBuild("enroll-b"));

        store.ClearPendingUsageBatch("enroll-b");
        store.MarkAppUsageUploaded("enroll-b");
        store.MarkTelemetryUploaded(cursor, "enroll-b");
        store.RecordReportedBuild("build-b", "enroll-b");
        Assert.Null(State("pending_usage_batch"));
        Assert.Equal(1, ScalarInt("SELECT uploaded FROM app_usage WHERE process = 'app-b'"));
        Assert.Equal(1, ScalarInt("SELECT uploaded FROM url_log WHERE id = " + cursor));
        Assert.Equal("build-b", store.LastReportedBuild("enroll-b"));
    }

    [Fact]
    public async Task MismatchedPersistedIdentityProducesNoTelemetryActivitySealOrCleanup()
    {
        using var store = OpenStore();
        store.CommitEnrollmentBoundary("enroll-a", hasFractionalCarry: false);
        store.AddAppMinutes("app-a", 1, "2026-12-15", Now.AddMinutes(-1), Now);
        store.LogUrl("a.example", "https://a.example/", null, false);
        var api = new RecordingApi();
        var uploader = new TelemetryUploader(
            NullLogger<TelemetryUploader>.Instance,
            store,
            api,
            new AgentConfig { DeviceId = "device-b", LocalEnrollmentId = "enroll-b" },
            persistedEnrollmentId: () => "enroll-b",
            utcClock: () => Now,
            timeZone: TimeZoneInfo.Utc);

        await uploader.UploadOnce(CancellationToken.None);

        Assert.Empty(api.TelemetryBatches);
        Assert.Empty(api.ActivityBatches);
        Assert.Equal(1, ScalarInt("SELECT COUNT(*) FROM usage_window_accrual"));
        Assert.Equal(0, ScalarInt("SELECT uploaded FROM url_log"));
    }

    // ---- Deterministic A-check -> B-commit -> A-SQL interleaving tests -------------------------
    // Mutant: moving EnrollmentMatches back outside lock (_gate) / the SQLite transaction in any of
    // these seven methods makes its matching test fail deterministically when B commits in the gap.

    [Fact]
    public void InterleavedCommitBlocksLateLastReportedBuild()
    {
        using var store = OpenStore();
        store.CommitEnrollmentBoundary("enroll-a", hasFractionalCarry: false);
        store.BeforeFencedLockForTests = () =>
        {
            store.BeforeFencedLockForTests = null;
            store.CommitEnrollmentBoundary("enroll-b", hasFractionalCarry: false);
            store.RecordReportedBuild("build-b", "enroll-b");
        };

        var readByA = store.LastReportedBuild("enroll-a");

        Assert.Null(readByA);
        Assert.Equal("build-b", store.LastReportedBuild("enroll-b"));
    }

    [Fact]
    public void InterleavedCommitBlocksLateRecordReportedBuild()
    {
        using var store = OpenStore();
        store.CommitEnrollmentBoundary("enroll-a", hasFractionalCarry: false);
        store.BeforeFencedLockForTests = () =>
        {
            store.BeforeFencedLockForTests = null;
            store.CommitEnrollmentBoundary("enroll-b", hasFractionalCarry: false);
            store.RecordReportedBuild("build-b", "enroll-b");
        };

        store.RecordReportedBuild("build-a", "enroll-a");

        Assert.Equal("build-b", store.LastReportedBuild("enroll-b"));
    }

    [Fact]
    public void InterleavedCommitBlocksLateClearPendingUsageBatch()
    {
        using var store = OpenStore();
        store.CommitEnrollmentBoundary("enroll-a", hasFractionalCarry: false);
        store.AddAppMinutes("app-a", 1, "2026-12-15", Now.AddMinutes(-1), Now);
        store.SealOrGetPendingUsageBatch(Now, "enroll-a");
        store.BeforeFencedLockForTests = () =>
        {
            store.BeforeFencedLockForTests = null;
            store.CommitEnrollmentBoundary("enroll-b", hasFractionalCarry: false);
            store.AddAppMinutes("app-b", 2, "2026-12-15", Now.AddMinutes(-2), Now);
            Assert.Single(store.SealOrGetPendingUsageBatch(Now, "enroll-b"));
        };

        store.ClearPendingUsageBatch("enroll-a");

        var batchJson = State("pending_usage_batch");
        Assert.NotNull(batchJson);
        Assert.Contains("app-b", batchJson, StringComparison.Ordinal);
    }

    [Fact]
    public void InterleavedCommitBlocksLateHasPendingUsageAccruals()
    {
        // Seed a B accrual so a stale unlocked read from A is observable.
        using var store = OpenStore();
        store.CommitEnrollmentBoundary("enroll-a", hasFractionalCarry: false);
        store.BeforeFencedLockForTests = () =>
        {
            store.BeforeFencedLockForTests = null;
            store.CommitEnrollmentBoundary("enroll-b", hasFractionalCarry: false);
            store.AddAppMinutes("app-b", 2, "2026-12-15", Now.AddMinutes(-2), Now);
        };

        var seenByA = store.HasPendingUsageAccruals("enroll-a");

        Assert.False(seenByA);
        Assert.True(store.HasPendingUsageAccruals("enroll-b"));
    }

    [Fact]
    public void InterleavedCommitBlocksLateGetUnuploadedTelemetry()
    {
        using var store = OpenStore();
        store.CommitEnrollmentBoundary("enroll-a", hasFractionalCarry: false);
        store.BeforeFencedLockForTests = () =>
        {
            store.BeforeFencedLockForTests = null;
            store.CommitEnrollmentBoundary("enroll-b", hasFractionalCarry: false);
            store.AddAppMinutes("app-b", 3, "2026-12-15", Now.AddMinutes(-3), Now);
            store.LogUrl("b.example", "https://b.example/", null, false);
        };

        var batchForA = store.GetUnuploadedTelemetry("enroll-a");

        Assert.Empty(batchForA.Urls);
        Assert.Empty(batchForA.AppUsage);
        var batchForB = store.GetUnuploadedTelemetry("enroll-b");
        Assert.Single(batchForB.Urls);
        Assert.Single(batchForB.AppUsage);
    }

    [Fact]
    public void InterleavedCommitBlocksLateMarkAppUsageUploaded()
    {
        using var store = OpenStore();
        store.CommitEnrollmentBoundary("enroll-a", hasFractionalCarry: false);
        store.BeforeFencedLockForTests = () =>
        {
            store.BeforeFencedLockForTests = null;
            store.CommitEnrollmentBoundary("enroll-b", hasFractionalCarry: false);
            store.AddAppMinutes("app-b", 4, "2026-12-15", Now.AddMinutes(-4), Now);
        };

        store.MarkAppUsageUploaded("enroll-a");

        Assert.Equal(0, ScalarInt("SELECT uploaded FROM app_usage WHERE process = 'app-b'"));
    }

    [Fact]
    public void InterleavedCommitBlocksLateMarkTelemetryUploadedAcrossBothTables()
    {
        // Keep the original A URL cutoff (AUTOINCREMENT leaves B's URL id > cursorA)
        // and seed B with nonempty unuploaded app_usage + url_log, asserting both tables independently.
        using var store = OpenStore();
        store.CommitEnrollmentBoundary("enroll-a", hasFractionalCarry: false);
        store.LogUrl("a.example", "https://a.example/", null, false);
        var cursorA = ScalarLong("SELECT MAX(id) FROM url_log");
        long cursorB = 0;

        store.BeforeFencedLockForTests = () =>
        {
            store.BeforeFencedLockForTests = null;
            store.CommitEnrollmentBoundary("enroll-b", hasFractionalCarry: false);
            store.AddAppMinutes("app-b", 5, "2026-12-15", Now.AddMinutes(-5), Now);
            store.LogUrl("b.example", "https://b.example/", null, false);
            cursorB = ScalarLong("SELECT MAX(id) FROM url_log");
        };

        store.MarkTelemetryUploaded(cursorA, "enroll-a");

        Assert.True(cursorB > cursorA);
        Assert.Equal(0, ScalarInt("SELECT uploaded FROM app_usage WHERE process = 'app-b'"));
        Assert.Equal(0, ScalarInt("SELECT uploaded FROM url_log WHERE id = " + cursorB));

        // Also assert a stale cutoff >= cursorB cannot flip B's url_log or app_usage either.
        store.MarkTelemetryUploaded(cursorB, "enroll-a");
        Assert.Equal(0, ScalarInt("SELECT uploaded FROM app_usage WHERE process = 'app-b'"));
        Assert.Equal(0, ScalarInt("SELECT uploaded FROM url_log WHERE id = " + cursorB));

        // Positive control: enrollment B marks both tables uploaded.
        store.MarkTelemetryUploaded(cursorB, "enroll-b");
        Assert.Equal(1, ScalarInt("SELECT uploaded FROM app_usage WHERE process = 'app-b'"));
        Assert.Equal(1, ScalarInt("SELECT uploaded FROM url_log WHERE id = " + cursorB));
    }

    private LocalRuleStore OpenStore()
    {
        var store = new LocalRuleStore(NullLogger<LocalRuleStore>.Instance,
            _dbPath, Path.Combine(_dir, "status.json"), () => Now, TimeZoneInfo.Utc);
        store.Initialize();
        return store;
    }

    private string? State(string key)
    {
        using var conn = new SqliteConnection($"Data Source={_dbPath}");
        conn.Open();
        using var cmd = conn.CreateCommand();
        cmd.CommandText = "SELECT value FROM agent_state WHERE key = $key";
        cmd.Parameters.AddWithValue("$key", key);
        return cmd.ExecuteScalar() as string;
    }

    private int ScalarInt(string sql) => Convert.ToInt32(Scalar(sql));

    private long ScalarLong(string sql) => Convert.ToInt64(Scalar(sql));

    private object? Scalar(string sql)
    {
        using var conn = new SqliteConnection($"Data Source={_dbPath}");
        conn.Open();
        using var cmd = conn.CreateCommand();
        cmd.CommandText = sql;
        return cmd.ExecuteScalar();
    }

    private sealed class RecordingApi : ApiClient
    {
        public List<TelemetryBatchDto> TelemetryBatches { get; } = [];
        public List<ActivityEventBatchDto> ActivityBatches { get; } = [];
        public RecordingApi() : base(new HttpClient(), new AgentConfig()) { }

        internal override Task<bool> PostTelemetry(string deviceId, TelemetryBatchDto payload, CancellationToken ct = default)
        {
            TelemetryBatches.Add(payload);
            return Task.FromResult(true);
        }

        internal override Task<bool> PostActivityEvents(string deviceId, ActivityEventBatchDto batch, CancellationToken ct = default)
        {
            ActivityBatches.Add(batch);
            return Task.FromResult(true);
        }
    }

    public void Dispose()
    {
        try { Directory.Delete(_dir, recursive: true); } catch (Exception) { }
    }
}
