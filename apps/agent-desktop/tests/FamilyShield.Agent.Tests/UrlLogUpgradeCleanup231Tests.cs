using System.Text;
using FamilyShield.Agent.Services;
using Microsoft.Data.Sqlite;
using Microsoft.Extensions.Logging;
using Microsoft.Extensions.Logging.Abstractions;
using Xunit;

namespace FamilyShield.Agent.Tests;

/// <summary>
/// osra-security#231 row 4, upgrades: a store written by an older build may hold full addresses in `url_log`.
/// On the first open after the upgrade every stored row is rewritten to the domain only — pending and already
/// uploaded alike — keeping id, ts, category, blocked and uploaded. A row whose address cannot be read and is
/// a blocked visit not yet sent is kept without its address; any other unreadable row is dropped. Reopening
/// the store again changes nothing.
/// </summary>
public sealed class UrlLogUpgradeCleanup231Tests : IDisposable
{
    private readonly string _dir = Path.Combine(Path.GetTempPath(), "osra-url-log-upgrade-231", Guid.NewGuid().ToString("N"));

    public UrlLogUpgradeCleanup231Tests() => Directory.CreateDirectory(_dir);

    [Fact]
    public void TheUpgradeCleanupRewritesOldRowsOnceAndKeepsIdsTimesAndFlags()
    {
        var dbPath = Path.Combine(_dir, "agent.db");
        var statusPath = Path.Combine(_dir, "status.json");
        using (var conn = new SqliteConnection($"Data Source={dbPath}"))
        {
            conn.Open();
            using var cmd = conn.CreateCommand();
            cmd.CommandText = """
                CREATE TABLE url_log (
                    id INTEGER PRIMARY KEY AUTOINCREMENT,
                    ts TEXT NOT NULL,
                    host TEXT NOT NULL,
                    url TEXT NOT NULL,
                    category TEXT,
                    blocked INTEGER NOT NULL,
                    uploaded INTEGER NOT NULL DEFAULT 0
                );
                INSERT INTO url_log (id, ts, host, url, category, blocked, uploaded) VALUES
                    (3, '2026-12-20T10:00:00.0000000Z', 'bad.example', 'https://bad.example/private/page?q=secret#frag', 'custom', 1, 0),
                    (4, '2026-12-21T11:00:00.0000000Z', 'old.example', 'http://old.example/old/path?token=abc', NULL, 0, 1),
                    (5, '2026-12-22T12:00:00.0000000Z', '', 'not an address at all', 'custom', 0, 0),
                    (6, '2026-12-22T12:30:00.0000000Z', 'two words here', 'another unreadable address', 'custom', 1, 1),
                    (7, '2026-12-23T09:00:00.0000000Z', 'not a host at all', 'not a link either', 'custom', 1, 0),
                    (8, '2026-12-23T13:00:00.0000000Z', 'clean.example', 'https://clean.example/', NULL, 1, 1),
                    (9, '2026-12-24T08:00:00.0000000Z', '', 'https://fromurl.example/x?y=1', NULL, 0, 0);
                """;
            cmd.ExecuteNonQuery();
        }

        // First open after the upgrade: the cleanup runs and says what it counted, naming no address.
        var firstLog = new RecordingLogger<LocalRuleStore>();
        using (var store = new LocalRuleStore(firstLog, dbPath, statusPath))
        {
            store.Initialize();
            var countLine = Assert.Single(firstLog.Lines, l => l.Contains("url_log_domain_only_cleanup", StringComparison.Ordinal));
            Assert.Contains("rewritten=3", countLine, StringComparison.Ordinal); // rows 3, 4, 9
            Assert.Contains("dropped=2", countLine, StringComparison.Ordinal); // rows 5, 6
            Assert.Contains("kept_without_address=1", countLine, StringComparison.Ordinal); // row 7
            Assert.DoesNotContain("secret", countLine, StringComparison.OrdinalIgnoreCase);
            Assert.DoesNotContain("bad.example", countLine, StringComparison.OrdinalIgnoreCase);
            var pending = store.GetUnuploadedTelemetry().Urls;
            Assert.Equal(3, pending.Count);
            Assert.Equal("bad.example", pending[0].Host);
            Assert.Equal("https://bad.example/", pending[0].Url);
            Assert.True(pending[0].Blocked);
            Assert.Equal("custom", pending[0].Category);
            Assert.Equal("", pending[1].Host); // the blocked visit not yet sent, kept without its address
            Assert.Equal("", pending[1].Url);
            Assert.True(pending[1].Blocked);
            Assert.Equal("fromurl.example", pending[2].Host); // host taken from the address as before
            Assert.Equal("https://fromurl.example/", pending[2].Url);
        }

        var first = SnapshotUrlLog(dbPath);
        Assert.Equal(5, first.Count);
        Assert.Equal("3|2026-12-20T10:00:00.0000000Z|bad.example|https://bad.example/|custom|1|0", first[0]);
        Assert.Equal("4|2026-12-21T11:00:00.0000000Z|old.example|https://old.example/|<null>|0|1", first[1]);
        Assert.Equal("7|2026-12-23T09:00:00.0000000Z|||custom|1|0", first[2]);
        Assert.Equal("8|2026-12-23T13:00:00.0000000Z|clean.example|https://clean.example/|<null>|1|1", first[3]);
        Assert.Equal("9|2026-12-24T08:00:00.0000000Z|fromurl.example|https://fromurl.example/|<null>|0|0", first[4]);
        var stored = string.Join("\n", first);
        Assert.DoesNotContain("secret", stored, StringComparison.OrdinalIgnoreCase);
        Assert.DoesNotContain("private", stored, StringComparison.OrdinalIgnoreCase);
        Assert.DoesNotContain("token", stored, StringComparison.OrdinalIgnoreCase);
        Assert.DoesNotContain("unreadable", stored, StringComparison.OrdinalIgnoreCase);
        Assert.DoesNotContain("not a host", stored, StringComparison.OrdinalIgnoreCase);
        Assert.DoesNotContain("not a link", stored, StringComparison.OrdinalIgnoreCase);
        Assert.DoesNotContain("not an address", stored, StringComparison.OrdinalIgnoreCase);

        // Reopen twice: nothing moves, nothing is rewritten again or lost, and no cleanup line is written again.
        for (var reopen = 1; reopen <= 2; reopen++)
        {
            var reopenLog = new RecordingLogger<LocalRuleStore>();
            using var store = new LocalRuleStore(reopenLog, dbPath, statusPath);
            store.Initialize();
            Assert.DoesNotContain(reopenLog.Lines, l => l.Contains("url_log_domain_only_cleanup", StringComparison.Ordinal));
            Assert.Equal(first, SnapshotUrlLog(dbPath));
            var pending = store.GetUnuploadedTelemetry().Urls;
            Assert.Equal(3, pending.Count);
            Assert.Equal("bad.example", pending[0].Host);
            Assert.Equal("", pending[1].Host);
            Assert.True(pending[1].Blocked);
        }
    }

    // Ahmed 8179932561 point 1: SQLite leaves the old text in free pages. After the clean-up the file itself is
    // vacuumed, so none of the old search words can be read in the bytes of agent.db.
    [Fact]
    public void TheOldAddressesAreGoneFromTheFileBytes()
    {
        var dbPath = Path.Combine(_dir, "many.db");
        var statusPath = Path.Combine(_dir, "status.json");
        const int count = 400;
        using (var conn = new SqliteConnection($"Data Source={dbPath}"))
        {
            conn.Open();
            using var tx = conn.BeginTransaction();
            using (var create = conn.CreateCommand())
            {
                create.Transaction = tx;
                create.CommandText = """
                    CREATE TABLE url_log (
                        id INTEGER PRIMARY KEY AUTOINCREMENT,
                        ts TEXT NOT NULL,
                        host TEXT NOT NULL,
                        url TEXT NOT NULL,
                        category TEXT,
                        blocked INTEGER NOT NULL,
                        uploaded INTEGER NOT NULL DEFAULT 0
                    );
                    """;
                create.ExecuteNonQuery();
            }
            using (var insert = conn.CreateCommand())
            {
                insert.Transaction = tx;
                insert.CommandText = "INSERT INTO url_log (ts, host, url, category, blocked, uploaded) VALUES ($ts, $host, $url, 'custom', $blocked, $uploaded)";
                var ts = insert.Parameters.Add("$ts", SqliteType.Text);
                var host = insert.Parameters.Add("$host", SqliteType.Text);
                var url = insert.Parameters.Add("$url", SqliteType.Text);
                var blocked = insert.Parameters.Add("$blocked", SqliteType.Integer);
                var uploaded = insert.Parameters.Add("$uploaded", SqliteType.Integer);
                for (var i = 0; i < count; i++)
                {
                    ts.Value = "2026-12-20T10:00:00.0000000Z";
                    host.Value = $"site{i}.example";
                    url.Value = $"https://site{i}.example/private/page?q=oldsearchword{i}z";
                    blocked.Value = i % 2;
                    uploaded.Value = i % 3 == 0 ? 1 : 0;
                    insert.ExecuteNonQuery();
                }
            }
            tx.Commit();
        }

        var pendingExpected = Enumerable.Range(0, count).Count(i => i % 3 != 0);
        using (var store = new LocalRuleStore(NullLogger<LocalRuleStore>.Instance, dbPath, statusPath))
        {
            store.Initialize();
            Assert.Equal(pendingExpected, store.GetUnuploadedTelemetry().Urls.Count);
        }

        var text = Encoding.UTF8.GetString(ReadFileBytes(dbPath));
        for (var i = 0; i < count; i++)
            Assert.DoesNotContain($"oldsearchword{i}z", text, StringComparison.Ordinal);
        Assert.DoesNotContain("private/page", text, StringComparison.Ordinal);
        Assert.DoesNotContain("?q=", text, StringComparison.Ordinal);
        Assert.Contains("site0.example", text); // the domain itself is kept

        for (var reopen = 0; reopen < 2; reopen++)
        {
            using var store = new LocalRuleStore(NullLogger<LocalRuleStore>.Instance, dbPath, statusPath);
            store.Initialize();
        }
        Assert.DoesNotContain("oldsearchword", Encoding.UTF8.GetString(ReadFileBytes(dbPath)), StringComparison.Ordinal);
    }

    // SQLite's connection pool keeps the file handle open after the store is disposed, so the bytes are read with sharing.
    private static byte[] ReadFileBytes(string path)
    {
        using var stream = new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete);
        using var memory = new MemoryStream();
        stream.CopyTo(memory);
        return memory.ToArray();
    }

    // Ahmed 8179932561 point 2: a fault in the clean-up must not take the rules away. The store opens as usual, one
    // content-free line says the clean-up failed, and the next start tries again.
    [Fact]
    public void AFailedCleanupDoesNotTakeTheRulesAwayAndRetriesAtTheNextStart()
    {
        var dbPath = Path.Combine(_dir, "rules.db");
        var statusPath = Path.Combine(_dir, "status.json");
        using (var store = new LocalRuleStore(NullLogger<LocalRuleStore>.Instance, dbPath, statusPath))
        {
            store.Initialize();
            store.Sync(new RuleSetDto { WebFilter = new WebFilterRuleDto { BlockedDomains = ["kid-blocked.example"] } });
        }
        using (var conn = new SqliteConnection($"Data Source={dbPath}"))
        {
            conn.Open();
            using var cmd = conn.CreateCommand();
            cmd.CommandText = """
                DELETE FROM agent_state WHERE key = 'url_log_domain_only_v1';
                INSERT INTO url_log (ts, host, url, category, blocked, uploaded) VALUES
                    ('2026-12-20T10:00:00.0000000Z', 'bad.example', 'https://bad.example/private/page?q=secret', 'custom', 1, 0);
                CREATE TRIGGER refuse_url_log_change BEFORE UPDATE ON url_log BEGIN SELECT RAISE(ABORT, 'refused for the test'); END;
                """;
            cmd.ExecuteNonQuery();
        }

        // First open after the upgrade: the clean-up throws, the store opens as usual and the rules are there.
        var firstLog = new RecordingLogger<LocalRuleStore>();
        using (var store = new LocalRuleStore(firstLog, dbPath, statusPath))
        {
            store.Initialize();
            Assert.Contains(firstLog.Lines, l => l.Contains("url_log_domain_only_cleanup_failed", StringComparison.Ordinal));
            Assert.DoesNotContain(firstLog.Lines, l => l.Contains("url_log_domain_only_cleanup rewritten=", StringComparison.Ordinal));
            Assert.True(store.ShouldBlock("kid-blocked.example"));
        }
        Assert.NotEmpty(SnapshotUrlLog(dbPath)); // nothing changed by the failed attempt

        using (var conn = new SqliteConnection($"Data Source={dbPath}"))
        {
            conn.Open();
            using var cmd = conn.CreateCommand();
            cmd.CommandText = "DROP TRIGGER refuse_url_log_change;";
            cmd.ExecuteNonQuery();
        }

        // The next start tries again: with the fault gone the clean-up finishes.
        var secondLog = new RecordingLogger<LocalRuleStore>();
        using (var store = new LocalRuleStore(secondLog, dbPath, statusPath))
        {
            store.Initialize();
            Assert.Contains(secondLog.Lines, l => l.Contains("rewritten=1 dropped=0 kept_without_address=0", StringComparison.Ordinal));
            Assert.True(store.ShouldBlock("kid-blocked.example"));
        }
        var only = Assert.Single(SnapshotUrlLog(dbPath));
        Assert.Contains("|bad.example|https://bad.example/|custom|1|0", only);
    }

    public void Dispose()
    {
        try { Directory.Delete(_dir, recursive: true); } catch (Exception) { }
    }

    private static List<string> SnapshotUrlLog(string dbPath)
    {
        using var conn = new SqliteConnection($"Data Source={dbPath}");
        conn.Open();
        using var cmd = conn.CreateCommand();
        cmd.CommandText = "SELECT id, ts, host, url, COALESCE(category, '<null>'), blocked, uploaded FROM url_log ORDER BY id";
        var rows = new List<string>();
        using var reader = cmd.ExecuteReader();
        while (reader.Read())
            rows.Add($"{reader.GetInt64(0)}|{reader.GetString(1)}|{reader.GetString(2)}|{reader.GetString(3)}|{reader.GetString(4)}|{reader.GetInt32(5)}|{reader.GetInt32(6)}");
        return rows;
    }

    private sealed class RecordingLogger<T> : ILogger<T>
    {
        public List<string> Lines { get; } = [];

        public IDisposable? BeginScope<TState>(TState state) where TState : notnull => null;

        public bool IsEnabled(LogLevel logLevel) => true;

        public void Log<TState>(LogLevel logLevel, EventId eventId, TState state, Exception? exception, Func<TState, Exception?, string> formatter)
            => Lines.Add(formatter(state, exception));
    }
}
