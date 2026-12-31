using FamilyShield.Agent.Services;
using Microsoft.Data.Sqlite;
using Microsoft.Extensions.Logging.Abstractions;
using Xunit;

namespace FamilyShield.Agent.Tests;

[Collection("Environment variables")]
public sealed class EnrollmentBoundaryTests : IDisposable
{
    private static readonly DateTime Now = new(2026, 12, 15, 12, 0, 0, DateTimeKind.Utc);
    private const string Day = "2026-12-15";
    private readonly string _dir;
    private string _dbPath;
    private readonly string _statusPath;

    public EnrollmentBoundaryTests()
    {
        _dir = Path.Combine(Path.GetTempPath(), "osra-enrollment-boundary-tests", Guid.NewGuid().ToString("N"));
        Directory.CreateDirectory(_dir);
        _dbPath = Path.Combine(_dir, "agent.db");
        _statusPath = Path.Combine(_dir, "status.json");
    }

    [Fact]
    public void InterruptedUpgradePreservesEnforcementStateAndLaterPreservesFreshRows()
    {
        using (var store = OpenStore())
        {
            SeedNonUsage(store, paused: true, appMinutes: 50, bonusMinutes: 15);
            SeedAccrualDays(2);
            Assert.Equal("upgrade-x", store.GetOrCreateEnrollmentUpgradeIntent("upgrade-x"));
        }

        using var reopened = OpenStore();
        Assert.Equal("upgrade-x", reopened.EnrollmentUpgradeIntent());
        var cutover = reopened.CommitEnrollmentBoundary("upgrade-x", hasFractionalCarry: false);

        Assert.Equal(EnrollmentBoundaryKind.Upgrade, cutover.Kind);
        Assert.Equal("ambiguous", cutover.CutoverOutcome);
        Assert.True(reopened.Paused);
        Assert.Equal(50, reopened.MinutesUsedToday());
        Assert.Equal(15, reopened.BonusMinutesOn(Now));
        Assert.Equal("build-a", reopened.LastReportedBuild("upgrade-x"));
        Assert.Equal("upgrade-x", reopened.CommittedEnrollmentId());
        Assert.Null(reopened.EnrollmentUpgradeIntent());
        Assert.Equal(0, Count("usage_window_accrual"));
        Assert.Equal("ambiguous", State("enrollment_cutover"));

        reopened.AddAppMinutes("fresh-b", 7, Day, Now.AddMinutes(-7), Now);
        var retry = reopened.CommitEnrollmentBoundary("upgrade-x", hasFractionalCarry: false);
        Assert.Equal(EnrollmentBoundaryKind.SameEnrollment, retry.Kind);
        Assert.Equal(1, Count("usage_window_accrual"));
        Assert.Equal(57, reopened.MinutesUsedToday());
        Assert.True(reopened.Paused);
    }

    [Fact]
    public void TrueFreshClaimRunsTheExactScopedResetAndKeepsReceiptTombstones()
    {
        using var store = OpenStore();
        SeedNonUsage(store, paused: true, appMinutes: 50, bonusMinutes: 15);
        SeedAccrualDays(2);

        var cutover = store.CommitEnrollmentBoundary("fresh-y", hasFractionalCarry: false);

        Assert.Equal(EnrollmentBoundaryKind.FreshClaim, cutover.Kind);
        Assert.False(store.Paused);
        Assert.Equal(0, store.MinutesUsedToday());
        Assert.Equal(0, store.BonusMinutesOn(Now));
        Assert.Null(store.LastReportedBuild());
        Assert.Null(store.Current);
        var status = AgentStatus.Read(_statusPath);
        Assert.NotNull(status);
        Assert.False(status!.Paused);
        Assert.Equal(0, Count("usage_window_accrual"));
        Assert.Equal(0, Count("app_usage"));
        Assert.Equal(0, Count("url_log"));
        Assert.Equal(0, Count("ruleset"));
        Assert.Equal(0, ScalarInt("SELECT COUNT(*) FROM blocklist_domains WHERE category = 'custom'"));
        Assert.Equal(1, ScalarInt("SELECT COUNT(*) FROM blocklist_domains WHERE category = 'pack'"));
        Assert.Equal(1, Count("blocklist_apps"));
        Assert.Equal(1, Count("helpline_domains"));
        Assert.Equal(1, Count("helpline_paths"));
        Assert.Equal("1", State("usage_windows_v1_migrated"));
        Assert.Equal("0", State("paused"));
        Assert.Equal(1, Count("bonus_command_receipts"));
        Assert.Equal(0, ScalarInt("SELECT pending FROM bonus_command_receipts WHERE id = 'command-a'"));

        store.RecordBonusCommand("device-a", "command-a", 20, Now);
        Assert.Equal(0, store.BonusMinutesOn(Now));
        Assert.Equal(1, Count("bonus_command_receipts"));
    }

    [Fact]
    public void MismatchedIntentSurvivesRollbackAndIsConsumedOnlyByTheFreshClaimCommit()
    {
        using var store = OpenStore();
        SeedNonUsage(store, paused: true, appMinutes: 50, bonusMinutes: 15);
        SeedAccrualDays(1);
        Assert.Equal("intent-x", store.GetOrCreateEnrollmentUpgradeIntent("intent-x"));
        Execute("""
            CREATE TRIGGER fail_enrollment_commit BEFORE INSERT ON agent_state
            WHEN NEW.key = 'local_enrollment_id'
            BEGIN SELECT RAISE(ABORT, 'injected boundary failure'); END;
            """);

        Assert.Throws<SqliteException>(() =>
            store.CommitEnrollmentBoundary("claim-y", hasFractionalCarry: false));
        Assert.Null(store.CommittedEnrollmentId());
        Assert.Equal("intent-x", store.EnrollmentUpgradeIntent());
        Assert.True(store.Paused);
        Assert.Equal(50, store.MinutesUsedToday());
        Assert.Equal(15, store.BonusMinutesOn(Now));
        Assert.Equal(1, Count("usage_window_accrual"));

        Execute("DROP TRIGGER fail_enrollment_commit");
        var cutover = store.CommitEnrollmentBoundary("claim-y", hasFractionalCarry: false);
        Assert.Equal(EnrollmentBoundaryKind.FreshClaim, cutover.Kind);
        Assert.Null(store.EnrollmentUpgradeIntent());
        Assert.False(store.Paused);
        Assert.Equal(0, store.MinutesUsedToday());
        Assert.Equal(0, store.BonusMinutesOn(Now));
    }

    [Fact]
    public void EnvOnlyDebugIdentityGetsAStableEnrollmentIdWithoutCreatingAConfigFile()
    {
        var saved = new Dictionary<string, string?>
        {
            ["DEVICE_JWT"] = Environment.GetEnvironmentVariable("DEVICE_JWT"),
            ["DEVICE_ID"] = Environment.GetEnvironmentVariable("DEVICE_ID"),
            ["CHILD_ID"] = Environment.GetEnvironmentVariable("CHILD_ID"),
        };
        try
        {
            Environment.SetEnvironmentVariable("DEVICE_JWT", "env-jwt");
            Environment.SetEnvironmentVariable("DEVICE_ID", "env-device");
            Environment.SetEnvironmentVariable("CHILD_ID", "env-child");
            using var store = OpenStore();
            var first = new EnrollmentStartupGate(store, _dir, allowEnvironmentOverrides: true).LoadAndCommit();
            var second = new EnrollmentStartupGate(store, _dir, allowEnvironmentOverrides: true).LoadAndCommit();

            Assert.NotNull(first!.LocalEnrollmentId);
            Assert.Equal(first.LocalEnrollmentId, second!.LocalEnrollmentId);
            Assert.Equal(first.LocalEnrollmentId, store.CommittedEnrollmentId());
            Assert.False(File.Exists(Path.Combine(_dir, AgentConfig.FileName)));
        }
        finally
        {
            foreach (var (key, value) in saved) Environment.SetEnvironmentVariable(key, value);
        }
    }

    [Fact]
    public async Task EnvOnlyDebugIdentityUploadsOnceThroughDefaultPersistedProviderWithoutConfigFile()
    {
        // Env-only debug mode keeps uploading via one
        // shared derivation helper without writing agent.config.json.
        // Mutant: reading only AgentConfig.Load(...)?.LocalEnrollmentId in TelemetryUploader's
        // default provider compares null against the derived ID and sends 0 POSTs.
        var saved = new Dictionary<string, string?>
        {
            ["DEVICE_JWT"] = Environment.GetEnvironmentVariable("DEVICE_JWT"),
            ["DEVICE_ID"] = Environment.GetEnvironmentVariable("DEVICE_ID"),
            ["CHILD_ID"] = Environment.GetEnvironmentVariable("CHILD_ID"),
        };
        try
        {
            Environment.SetEnvironmentVariable("DEVICE_JWT", "env-jwt");
            Environment.SetEnvironmentVariable("DEVICE_ID", "env-device");
            Environment.SetEnvironmentVariable("CHILD_ID", "env-child");
            using var store = OpenStore();
            var config = new EnrollmentStartupGate(store, _dir, allowEnvironmentOverrides: true).LoadAndCommit();
            Assert.NotNull(config);
            Assert.False(File.Exists(Path.Combine(_dir, AgentConfig.FileName)));

            var api = new RecordingTelemetryApi();
            var uploader = new TelemetryUploader(
                NullLogger<TelemetryUploader>.Instance,
                store,
                api,
                config!,
                utcClock: () => Now,
                timeZone: TimeZoneInfo.Utc,
                configDir: _dir);

            await uploader.UploadOnce(CancellationToken.None);

            Assert.Single(api.TelemetryBatches);
            Assert.False(File.Exists(Path.Combine(_dir, AgentConfig.FileName)));
            // Release mode (allowEnvironmentOverrides=false) never derives an env-only ID without a file.
            Assert.Null(EnrollmentStartupGate.ResolvePersistedEnrollmentId(_dir, allowEnvironmentOverrides: false));

            // Negative control: once a different config file is persisted, uploads stop immediately.
            new AgentConfig
            {
                DeviceJwt = "file-jwt-b",
                DeviceId = "device-b",
                ChildId = "child-b",
                LocalEnrollmentId = "enroll-file-b",
            }.Save(_dir);
            await uploader.UploadOnce(CancellationToken.None);
            Assert.Single(api.TelemetryBatches);
        }
        finally
        {
            foreach (var (key, value) in saved) Environment.SetEnvironmentVariable(key, value);
        }
    }

    [Fact]
    public void SameEnrollmentBeforeAnyCutoverReturnsNothingAndNeverNone()
    {
        // enrollment_cutover keeps only the two documented values
        // ("nothing" / "ambiguous"); same-ID with no stored cutover row returns "nothing", never "none".
        using var store = OpenStore();
        Execute("INSERT INTO agent_state (key, value) VALUES ('local_enrollment_id', 'same-no-cutover')");

        var result = store.CommitEnrollmentBoundary("same-no-cutover", hasFractionalCarry: false);

        Assert.Equal(EnrollmentBoundaryKind.SameEnrollment, result.Kind);
        Assert.Equal("nothing", result.CutoverOutcome);
        Assert.NotEqual("none", result.CutoverOutcome);

        Execute("INSERT INTO agent_state (key, value) VALUES ('enrollment_cutover', 'ambiguous')");
        var withStored = store.CommitEnrollmentBoundary("same-no-cutover", hasFractionalCarry: false);
        Assert.Equal(EnrollmentBoundaryKind.SameEnrollment, withStored.Kind);
        Assert.Equal("ambiguous", withStored.CutoverOutcome);
    }

    [Fact]
    public void UnreadableConfigHoldsTwoStartsWithoutStoreMutationThenARealClaimResets()
    {
        using var store = OpenStore();
        SeedNonUsage(store, paused: true, appMinutes: 50, bonusMinutes: 15);
        var configPath = Path.Combine(_dir, AgentConfig.FileName);
        File.WriteAllText(configPath, "{ not valid json");

        for (var start = 0; start < 2; start++)
        {
            var gate = new EnrollmentStartupGate(store, _dir, allowEnvironmentOverrides: false);
            // Not null: that would tell the service that this computer is not paired, and it would not try again.
            Assert.Throws<PairingFileException>(() => gate.LoadAndCommit());
            Assert.Null(store.CommittedEnrollmentId());
            Assert.Null(store.EnrollmentUpgradeIntent());
            Assert.True(store.Paused);
            Assert.Equal(50, store.MinutesUsedToday());
            Assert.Equal(15, store.BonusMinutesOn(Now));
        }

        var claimed = new AgentConfig
        {
            DeviceJwt = "jwt-b",
            DeviceId = "device-b",
            ChildId = "child-b",
            LocalEnrollmentId = "claim-b",
        };
        claimed.Save(_dir);
        var loaded = new EnrollmentStartupGate(store, _dir, allowEnvironmentOverrides: false).LoadAndCommit();
        Assert.Equal("claim-b", loaded!.LocalEnrollmentId);
        Assert.Equal("claim-b", store.CommittedEnrollmentId());
        Assert.False(store.Paused);
        Assert.Equal(0, store.MinutesUsedToday());
        Assert.Equal(0, store.BonusMinutesOn(Now));
    }

    [Fact]
    public void StartupGateReadbackDistinguishesAnInterruptedUpgradeFromANewClaim()
    {
        var existing = new AgentConfig
        {
            DeviceJwt = "jwt-a",
            DeviceId = "device-a",
            ChildId = "child-a",
        };
        existing.Save(_dir);
        using var store = OpenStore();
        SeedNonUsage(store, paused: true, appMinutes: 50, bonusMinutes: 15);
        Execute("""
            CREATE TRIGGER fail_enrollment_commit BEFORE INSERT ON agent_state
            WHEN NEW.key = 'local_enrollment_id'
            BEGIN SELECT RAISE(ABORT, 'injected boundary failure'); END;
            """);

        Assert.Throws<SqliteException>(() =>
            new EnrollmentStartupGate(store, _dir, allowEnvironmentOverrides: false).LoadAndCommit());
        var persisted = AgentConfig.Load(_dir, allowEnvironmentOverrides: false);
        Assert.False(string.IsNullOrWhiteSpace(persisted!.LocalEnrollmentId));
        Assert.Equal(persisted.LocalEnrollmentId, store.EnrollmentUpgradeIntent());
        Assert.True(store.Paused);
        Assert.Equal(50, store.MinutesUsedToday());
        Assert.Equal(15, store.BonusMinutesOn(Now));

        Execute("DROP TRIGGER fail_enrollment_commit");
        var resumed = new EnrollmentStartupGate(store, _dir, allowEnvironmentOverrides: false).LoadAndCommit();
        Assert.Equal(persisted.LocalEnrollmentId, resumed!.LocalEnrollmentId);
        Assert.Equal(persisted.LocalEnrollmentId, store.CommittedEnrollmentId());
        Assert.True(store.Paused);
        Assert.Equal(50, store.MinutesUsedToday());
        Assert.Equal(15, store.BonusMinutesOn(Now));
    }

    [Fact]
    public void SameEnrollmentIsANoOpExceptForDeletingAStrayIntentInItsTransaction()
    {
        using var store = OpenStore();
        store.CommitEnrollmentBoundary("same-a", hasFractionalCarry: false);
        store.AddAppMinutes("fresh-a", 7, Day, Now.AddMinutes(-7), Now);
        store.SetPaused(true);
        Execute("INSERT INTO agent_state (key, value) VALUES ('enrollment_upgrade_intent', 'stray-x')");

        var result = store.CommitEnrollmentBoundary("same-a", hasFractionalCarry: false);

        Assert.Equal(EnrollmentBoundaryKind.SameEnrollment, result.Kind);
        Assert.Equal("same-a", store.CommittedEnrollmentId());
        Assert.Null(store.EnrollmentUpgradeIntent());
        Assert.Equal(1, Count("usage_window_accrual"));
        Assert.Equal(7, store.MinutesUsedToday());
        Assert.True(store.Paused);
    }

    [Fact]
    public void Sealed105PlusUnsealed15AndRollback120AreExcludedExactlyOnce()
    {
        using (var sealedStore = OpenStore())
        {
            SeedAccrualDays(15);
            var sealedWindows = sealedStore.SealOrGetPendingUsageBatch(Now);
            Assert.Equal(14, sealedWindows.Count);
            Assert.Equal(105, sealedWindows.Sum(window => window.TotalMinutes));
            Assert.Equal(15, ScalarInt("SELECT COALESCE(SUM(minutes), 0) FROM usage_window_accrual"));

            var first = sealedStore.CommitEnrollmentBoundary("new-b", hasFractionalCarry: true);
            Assert.Equal(EnrollmentBoundaryKind.FreshClaim, first.Kind);
            Assert.Equal("ambiguous", first.CutoverOutcome);
            Assert.Null(State("pending_usage_batch"));
            Assert.Equal(0, Count("usage_window_accrual"));

            sealedStore.AddAppMinutes("fresh-b", 7, Day, Now.AddMinutes(-7), Now);
            var second = sealedStore.CommitEnrollmentBoundary("new-b", hasFractionalCarry: false);
            Assert.Equal(EnrollmentBoundaryKind.SameEnrollment, second.Kind);
            Assert.Equal(7, ScalarInt("SELECT COALESCE(SUM(minutes), 0) FROM usage_window_accrual"));
            Assert.Equal("ambiguous", State("enrollment_cutover"));
        }

        DeleteDb();
        using var rolledBack = OpenStore();
        SeedAccrualDays(15);
        Assert.Equal(120, ScalarInt("SELECT COALESCE(SUM(minutes), 0) FROM usage_window_accrual"));
        rolledBack.CommitEnrollmentBoundary("new-c", hasFractionalCarry: false);
        Assert.Equal(0, Count("usage_window_accrual"));
        rolledBack.AddAppMinutes("fresh-c", 7, Day, Now.AddMinutes(-7), Now);
        rolledBack.CommitEnrollmentBoundary("new-c", hasFractionalCarry: false);
        Assert.Equal(7, ScalarInt("SELECT COALESCE(SUM(minutes), 0) FROM usage_window_accrual"));
    }

    private LocalRuleStore OpenStore()
    {
        var store = new LocalRuleStore(
            NullLogger<LocalRuleStore>.Instance, _dbPath, _statusPath, () => Now, TimeZoneInfo.Utc);
        store.Initialize();
        return store;
    }

    private void SeedNonUsage(LocalRuleStore store, bool paused, int appMinutes, int bonusMinutes)
    {
        store.SetPaused(paused);
        Execute($"""
            INSERT INTO app_usage (day, process, minutes, uploaded) VALUES ('{Day}', 'app-a', {appMinutes}, 0);
            INSERT INTO url_log (ts, host, url, blocked, uploaded) VALUES ('2026-12-15T10:00:00Z', 'example.test', 'https://example.test/', 0, 0);
            INSERT INTO ruleset (id, json, updated_at) VALUES (1, 'seed', '2026-12-15T10:00:00Z');
            INSERT INTO blocklist_domains (domain, category) VALUES ('custom.test', 'custom'), ('pack.test', 'pack');
            INSERT INTO blocklist_categories (category) VALUES ('custom');
            INSERT INTO blocklist_apps (name, category) VALUES ('pack-app', 'pack');
            INSERT INTO helpline_domains (domain, service_id) VALUES ('help.test', 'help');
            INSERT INTO helpline_paths (rule, service_id) VALUES ('help.test/path', 'help');
            INSERT INTO bonus_command_receipts (id, device_id, day, applied, pending) VALUES ('command-a', 'device-a', '{Day}', 1, 1);
            INSERT INTO agent_state (key, value) VALUES ('bonusMinutes:{Day}', '{bonusMinutes}'), ('reported_build_v1', 'build-a');
            """);
    }

    private void SeedAccrualDays(int count)
    {
        for (var day = 1; day <= count; day++)
        {
            var windowDay = Now.Date.AddDays(day - count);
            var startedMs = new DateTimeOffset(windowDay.AddHours(1)).ToUnixTimeMilliseconds();
            var endedMs = new DateTimeOffset(windowDay.AddHours(2)).ToUnixTimeMilliseconds();
            Execute($"""
                INSERT INTO usage_window_accrual (day, started_at_ms, ended_at_ms, process, minutes)
                VALUES ('{windowDay:yyyy-MM-dd}', {startedMs}, {endedMs}, 'app-a', {day});
                """);
        }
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

    private int Count(string table) => ScalarInt($"SELECT COUNT(*) FROM {table}");

    private int ScalarInt(string sql)
    {
        using var conn = new SqliteConnection($"Data Source={_dbPath}");
        conn.Open();
        using var cmd = conn.CreateCommand();
        cmd.CommandText = sql;
        return Convert.ToInt32(cmd.ExecuteScalar());
    }

    private void Execute(string sql)
    {
        using var conn = new SqliteConnection($"Data Source={_dbPath}");
        conn.Open();
        using var cmd = conn.CreateCommand();
        cmd.CommandText = sql;
        cmd.ExecuteNonQuery();
    }

    private void DeleteDb()
    {
        _dbPath = Path.Combine(_dir, Guid.NewGuid().ToString("N") + ".db");
    }

    private sealed class RecordingTelemetryApi : ApiClient
    {
        public List<TelemetryBatchDto> TelemetryBatches { get; } = [];
        public RecordingTelemetryApi() : base(new HttpClient(), new AgentConfig()) { }

        internal override Task<bool> PostTelemetry(string deviceId, TelemetryBatchDto payload, CancellationToken ct = default)
        {
            TelemetryBatches.Add(payload);
            return Task.FromResult(true);
        }
    }

    public void Dispose()
    {
        try { Directory.Delete(_dir, recursive: true); } catch (Exception) { }
    }
}
