using System.Text.Json;
using Microsoft.Data.Sqlite;

namespace FamilyShield.Agent.Services;

public enum EnrollmentBoundaryKind { SameEnrollment, Upgrade, FreshClaim }

public sealed record EnrollmentBoundaryResult(EnrollmentBoundaryKind Kind, string CutoverOutcome);

/// <summary>SQLite-backed store for the synced rule set, blocklists, URL log and per-app usage counters.</summary>
public sealed class LocalRuleStore : IDisposable
{
    private static readonly JsonSerializerOptions JsonOptions = new(JsonSerializerDefaults.Web);
    internal static string DefaultDbPath => Path.Combine(DataFolder.DefaultPath, "agent.db");

    private readonly string _dbPath;

    private const string SchemaSql = """
        CREATE TABLE IF NOT EXISTS ruleset (
            id INTEGER PRIMARY KEY CHECK (id=1),
            json TEXT NOT NULL,
            updated_at TEXT NOT NULL
        );
        CREATE TABLE IF NOT EXISTS blocklist_domains (
            domain TEXT PRIMARY KEY,
            category TEXT NOT NULL
        );
        CREATE TABLE IF NOT EXISTS blocklist_categories (
            category TEXT PRIMARY KEY
        );
        CREATE TABLE IF NOT EXISTS blocklist_apps (
            name TEXT PRIMARY KEY,
            category TEXT NOT NULL
        );
        CREATE TABLE IF NOT EXISTS helpline_domains (
            domain TEXT PRIMARY KEY,
            service_id TEXT NOT NULL
        );
        CREATE TABLE IF NOT EXISTS helpline_paths (
            rule TEXT PRIMARY KEY,
            service_id TEXT NOT NULL
        );
        CREATE TABLE IF NOT EXISTS app_usage (
            day TEXT NOT NULL,
            process TEXT NOT NULL,
            minutes INTEGER NOT NULL,
            uploaded INTEGER NOT NULL DEFAULT 0,
            PRIMARY KEY (day, process)
        );
        CREATE TABLE IF NOT EXISTS url_log (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            ts TEXT NOT NULL,
            host TEXT NOT NULL,
            url TEXT NOT NULL,
            category TEXT,
            blocked INTEGER NOT NULL,
            uploaded INTEGER NOT NULL DEFAULT 0
        );
        CREATE TABLE IF NOT EXISTS agent_state (
            key TEXT PRIMARY KEY,
            value TEXT NOT NULL
        );
        CREATE TABLE IF NOT EXISTS bonus_command_receipts (
            id TEXT PRIMARY KEY,
            device_id TEXT NOT NULL,
            day TEXT NOT NULL,
            applied INTEGER NOT NULL,
            pending INTEGER NOT NULL DEFAULT 1
        );
        CREATE TABLE IF NOT EXISTS usage_window_accrual (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            day TEXT NOT NULL,
            started_at_ms INTEGER NOT NULL,
            ended_at_ms INTEGER NOT NULL,
            process TEXT NOT NULL,
            minutes INTEGER NOT NULL
        );
        """;

    private readonly Func<DateTime> _utcClock;
    private readonly TimeZoneInfo _timeZone;

    private string Today => UsageWindowSplitter.FormatLocalDate(_utcClock(), _timeZone);

    private readonly ILogger<LocalRuleStore> _log;
    private readonly string _statusPath;
    private readonly object _gate = new();
    private SqliteConnection? _db;
    private RuleSetSnapshot? _current;
    private bool _paused;

    /// <summary>Latest synced rule set snapshot; null before the first successful sync.</summary>
    public RuleSetSnapshot? Current
    {
        get { lock (_gate) return _current; }
    }

    /// <summary>True while the internet is paused (Feature #11): the proxy sinkholes everything except allowedDomains.</summary>
    public bool Paused
    {
        get { lock (_gate) return _paused; }
    }

    /// <summary>
    /// Sets/clears the Feature #11 pause flag. The flag is in-memory for the proxy gate and
    /// persisted in the agent_state table (NOT the ruleset JSON blob) so a rule re-sync cannot
    /// wipe a parent's pause decision and a restart keeps it. Also refreshes status.json.
    /// </summary>
    public void SetPaused(bool paused)
    {
        EnsureOpen();
        lock (_gate)
        {
            _paused = paused;
            using var cmd = _db!.CreateCommand();
            cmd.CommandText = """
                INSERT INTO agent_state (key, value) VALUES ('paused', $v)
                ON CONFLICT(key) DO UPDATE SET value = excluded.value
                """;
            cmd.Parameters.AddWithValue("$v", paused ? "1" : "0");
            cmd.ExecuteNonQuery();
        }
        AgentStatus.Write(paused, HttpsInterception.IsActive, _statusPath);
    }

    /// <summary>Opens the database, creates tables and reloads the last synced rule set.</summary>
    public LocalRuleStore(
        ILogger<LocalRuleStore> log,
        string? dbPath = null,
        string? statusPath = null,
        Func<DateTime>? utcClock = null,
        TimeZoneInfo? timeZone = null)
    {
        _log = log;
        _utcClock = utcClock ?? (() => DateTime.UtcNow);
        _timeZone = timeZone ?? TimeZoneInfo.Local;
        // NOTE: dbPath/statusPath overrides exist so tests can isolate the store; production
        // uses the default %LOCALAPPDATA%\OSRA\agent.db and status.json locations.
        _dbPath = string.IsNullOrWhiteSpace(dbPath) ? DefaultDbPath : dbPath;
        _statusPath = string.IsNullOrWhiteSpace(statusPath) ? AgentStatus.DefaultPath : statusPath;
        try
        {
            EnsureOpen();
        }
        catch (Exception ex)
        {
            _log.LogError(ex, "LocalRuleStore initialization failed; will retry lazily on first use");
        }
    }

    /// <summary>Opens the database and creates the schema if it does not exist yet.</summary>
    public void Initialize()
    {
        lock (_gate)
        {
            if (_db is not null) return;
            Directory.CreateDirectory(Path.GetDirectoryName(_dbPath)!);
            var conn = new SqliteConnection($"Data Source={_dbPath}");
            try
            {
                conn.Open();
                _db = conn;
                Exec(SchemaSql);
                RetireLegacyPendingAppUsageOnce();
                using (var stateCmd = _db.CreateCommand())
                {
                    stateCmd.CommandText = "SELECT value FROM agent_state WHERE key = 'paused'";
                    _paused = stateCmd.ExecuteScalar() as string == "1";
                }
                using var cmd = _db.CreateCommand();
                cmd.CommandText = "SELECT json FROM ruleset WHERE id = 1";
                var json = cmd.ExecuteScalar() as string;
                if (!string.IsNullOrEmpty(json))
                {
                    try
                    {
                        _current = RuleSetMapper.FromJson(json);
                    }
                    catch (Exception ex)
                    {
                        _log.LogWarning(ex, "Stored rule set is corrupt; ignoring");
                    }
                }
            }
            catch
            {
                // Codex #1838 7672010912: dispose and clear a partially initialized connection so
                // EnsureOpen() retries Initialize() cleanly on the same LocalRuleStore instance.
                _db = null;
                conn.Dispose();
                throw;
            }
        }
    }

    /// <summary>Small built-in starter domains per category so category blocking works before any blocklist download.</summary>
    private static readonly Dictionary<string, string[]> BuiltinCategoryDomains = new(StringComparer.OrdinalIgnoreCase)
    {
        ["gambling"] = new[] { "bet365.com", "draftkings.com", "fanduel.com", "888casino.com", "pokerstars.com" },
        ["pornography"] = new[] { "pornhub.com", "xvideos.com", "xnxx.com", "redtube.com" },
    };

    /// <summary>
    /// Atomically replaces the stored rule set row and the rule-set-owned blocklist rows
    /// ('custom' blocked domains; built-in starter domains are re-seeded idempotently).
    /// Rows downloaded from the blocklist pack are left untouched — <see cref="SyncBlocklists"/>
    /// owns those.
    /// </summary>
    public void Sync(RuleSetDto dto)
    {
        var snapshot = RuleSetMapper.FromDto(dto);
        EnsureOpen();
        lock (_gate)
        {
            using var tx = _db!.BeginTransaction();
            Exec("DELETE FROM ruleset");
            // NOTE: only 'custom' rows belong to the rule set; pack-downloaded domains
            // (category <> 'custom') survive a rule re-sync so a failed pack fetch on a later
            // cycle does not wipe the previously downloaded lists.
            Exec("DELETE FROM blocklist_domains WHERE category = 'custom'");
            Exec("DELETE FROM blocklist_categories");
            using (var cmd = _db.CreateCommand())
            {
                cmd.CommandText = "INSERT INTO ruleset (id, json, updated_at) VALUES (1, $json, $ts)";
                cmd.Parameters.AddWithValue("$json", RuleSetMapper.ToJson(snapshot));
                cmd.Parameters.AddWithValue("$ts", UsageWindowSplitter.EnsureUtc(_utcClock()).ToString("O"));
                cmd.ExecuteNonQuery();
            }
            foreach (var category in snapshot.BlockedCategories)
            {
                using var cmd = _db.CreateCommand();
                cmd.CommandText = "INSERT OR IGNORE INTO blocklist_categories (category) VALUES ($c)";
                cmd.Parameters.AddWithValue("$c", category);
                cmd.ExecuteNonQuery();
            }
            foreach (var domain in snapshot.BlockedDomains)
            {
                using var cmd = _db.CreateCommand();
                cmd.CommandText = "INSERT OR IGNORE INTO blocklist_domains (domain, category) VALUES ($d, 'custom')";
                cmd.Parameters.AddWithValue("$d", domain);
                cmd.ExecuteNonQuery();
            }
            // Seed built-in starter domains for every blocked category so category
            // blocking is demonstrable before a real blocklist download exists.
            foreach (var category in snapshot.BlockedCategories)
            {
                if (!BuiltinCategoryDomains.TryGetValue(category, out var domains)) continue;
                foreach (var domain in domains)
                {
                    using var cmd = _db.CreateCommand();
                    cmd.CommandText = "INSERT OR IGNORE INTO blocklist_domains (domain, category) VALUES ($d, $c)";
                    cmd.Parameters.AddWithValue("$d", domain);
                    cmd.Parameters.AddWithValue("$c", category);
                    cmd.ExecuteNonQuery();
                }
            }
            tx.Commit();
            _current = snapshot;
        }
    }

    /// <summary>
    /// Replaces the pack-owned blocklist rows with the downloaded pack: every
    /// blocklist_domains row whose category is not 'custom' (previous pack contents and the
    /// built-in starter domains) plus all blocklist_apps rows are dropped, then the pack's
    /// domains and Windows app names are inserted. 'custom' rows set by <see cref="Sync"/> are
    /// preserved. Built-in starter domains stay the fallback for blocked categories whenever a
    /// pack fetch fails and this method is never called (NOTE: simplest interpretation — the
    /// pack is the single source of truth once it downloads successfully).
    /// </summary>
    public void SyncBlocklists(BlocklistPackDto pack)
    {
        EnsureOpen();
        lock (_gate)
        {
            using var tx = _db!.BeginTransaction();
            Exec("DELETE FROM blocklist_domains WHERE category <> 'custom'");
            Exec("DELETE FROM blocklist_apps");
            Exec("DELETE FROM helpline_domains");
            Exec("DELETE FROM helpline_paths");
            foreach (var entry in pack.Categories ?? [])
            {
                var category = (entry.Category ?? "").Trim().ToLowerInvariant();
                if (category.Length == 0) continue;
                foreach (var domain in entry.Domains ?? [])
                {
                    var normalized = Normalize(domain);
                    if (normalized.Length == 0) continue;
                    using var cmd = _db.CreateCommand();
                    cmd.CommandText = "INSERT OR IGNORE INTO blocklist_domains (domain, category) VALUES ($d, $c)";
                    cmd.Parameters.AddWithValue("$d", normalized);
                    cmd.Parameters.AddWithValue("$c", category);
                    cmd.ExecuteNonQuery();
                }
                foreach (var app in entry.AppsWindows ?? [])
                {
                    // NOTE: names are normalized (lowercased, ".exe" stripped) so process
                    // matching is exact and case-insensitive like AppRule packageIds.
                    var name = RuleSetMapper.NormalizeProcessName(app);
                    if (name.Length == 0) continue;
                    using var cmd = _db.CreateCommand();
                    cmd.CommandText = "INSERT OR IGNORE INTO blocklist_apps (name, category) VALUES ($n, $c)";
                    cmd.Parameters.AddWithValue("$n", name);
                    cmd.Parameters.AddWithValue("$c", category);
                    cmd.ExecuteNonQuery();
                }
            }
            foreach (var hl in pack.Helplines ?? [])
            {
                var serviceId = (hl.Id ?? "").Trim().ToLowerInvariant();
                if (serviceId.Length == 0) continue;
                foreach (var domain in hl.Domains ?? [])
                {
                    var normalized = HelplinePolicy.NormalizeDomain(domain);
                    if (normalized.Length == 0) continue;
                    using var cmd = _db.CreateCommand();
                    cmd.CommandText = "INSERT OR IGNORE INTO helpline_domains (domain, service_id) VALUES ($d, $s)";
                    cmd.Parameters.AddWithValue("$d", normalized);
                    cmd.Parameters.AddWithValue("$s", serviceId);
                    cmd.ExecuteNonQuery();
                }
                foreach (var path in hl.Paths ?? [])
                {
                    var rule = HelplinePolicy.NormalizePathRule(path);
                    if (rule is null) continue;
                    using var cmd = _db.CreateCommand();
                    cmd.CommandText = "INSERT OR IGNORE INTO helpline_paths (rule, service_id) VALUES ($r, $s)";
                    cmd.Parameters.AddWithValue("$r", rule);
                    cmd.Parameters.AddWithValue("$s", serviceId);
                    cmd.ExecuteNonQuery();
                }
            }
            tx.Commit();
        }
    }

    /// <summary>Blocklist category for a running process name (exact, case-insensitive), or null when not listed.</summary>
    public string? LookupAppCategory(string processName)
    {
        var name = RuleSetMapper.NormalizeProcessName(processName);
        if (name.Length == 0) return null;
        EnsureOpen();
        lock (_gate)
        {
            using var cmd = _db!.CreateCommand();
            cmd.CommandText = "SELECT category FROM blocklist_apps WHERE name = $n LIMIT 1";
            cmd.Parameters.AddWithValue("$n", name);
            return cmd.ExecuteScalar() as string;
        }
    }

    /// <summary>True when the process name appears in the synced blocklist pack apps (exact, case-insensitive).</summary>
    public bool IsBlockedApp(string processName) => LookupAppCategory(processName) is not null;

    /// <summary>True when the host (or its URL) must be blocked under the synced rule set.</summary>
    public bool ShouldBlock(string host, string url)
    {
        var rs = Current;
        if (rs is null || string.IsNullOrWhiteSpace(host)) return false;
        // #1811: alert-only helplines are never blocked, even if listed in blockedDomains or a category.
        if (MatchHelpline(host, url) is not null) return false;
        if (rs.AllowedDomains.Any(d => DomainMatches(host, d))) return false;
        // NOTE: blocked domains are matched exactly and by suffix (parent-domain match covers subdomains);
        // category blocking is evaluated via LookupCategory against the synced blockedCategories list.
        if (rs.BlockedDomains.Any(d => DomainMatches(host, d))) return true;
        var category = LookupCategory(host);
        return category is not null &&
               rs.BlockedCategories.Contains(category, StringComparer.OrdinalIgnoreCase);
    }

    /// <summary>#1811: returns the matched helpline serviceId for a host/URL, or null when not a helpline.</summary>
    public string? MatchHelpline(string? host, string? url)
    {
        if (string.IsNullOrWhiteSpace(host) && string.IsNullOrWhiteSpace(url)) return null;
        EnsureOpen();
        Dictionary<string, string> domains;
        Dictionary<string, string> paths;
        lock (_gate)
        {
            domains = new Dictionary<string, string>(StringComparer.Ordinal);
            using (var cmd = _db!.CreateCommand())
            {
                cmd.CommandText = "SELECT domain, service_id FROM helpline_domains";
                using var reader = cmd.ExecuteReader();
                while (reader.Read()) domains[reader.GetString(0)] = reader.GetString(1);
            }
            paths = new Dictionary<string, string>(StringComparer.Ordinal);
            using (var cmd = _db!.CreateCommand())
            {
                cmd.CommandText = "SELECT rule, service_id FROM helpline_paths";
                using var reader = cmd.ExecuteReader();
                while (reader.Read()) paths[reader.GetString(0)] = reader.GetString(1);
            }
        }
        return HelplinePolicy.MatchRequest(host, url, domains, paths);
    }

    /// <summary>Returns the blocklist category for a host (exact or suffix match), or null when unknown.</summary>
    public string? LookupCategory(string host)
    {
        if (string.IsNullOrWhiteSpace(host)) return null;
        EnsureOpen();
        lock (_gate)
        {
            using var cmd = _db!.CreateCommand();
            cmd.CommandText = """
                SELECT category FROM blocklist_domains
                WHERE $host = domain OR $host LIKE '%.' || domain
                ORDER BY LENGTH(domain) DESC LIMIT 1
                """;
            cmd.Parameters.AddWithValue("$host", Normalize(host));
            return cmd.ExecuteScalar() as string;
        }
    }

    /// <summary>Minutes recorded today for a single process.</summary>
    public int MinutesUsedToday(string process) => QueryMinutes(process);

    /// <summary>Total minutes recorded today across all processes.</summary>
    public int MinutesUsedToday() => QueryMinutes(null);

    /// <summary>Bonus minutes granted today via bonus_time commands (Feature #10).</summary>
    public int BonusMinutesToday() => BonusMinutesOn(DateTime.Now);

    internal int BonusMinutesOn(DateTime day)
    {
        EnsureOpen();
        lock (_gate) return QueryBonusMinutes(day);
    }

    /// <summary>
    /// Adds granted bonus minutes for today (Feature #10, bonus_time command). The day is part
    /// of the agent_state key, so the counter resets at day rollover exactly like app_usage;
    /// old days' rows are kept (same retention behaviour as app_usage).
    /// </summary>
    public void AddBonusMinutes(int minutes) => AddBonusMinutes(minutes, DateTime.Now);

    internal void AddBonusMinutes(int minutes, DateTime day)
    {
        if (minutes <= 0) return;
        EnsureOpen();
        lock (_gate) WriteBonusMinutes(minutes, day);
    }

    internal void RecordBonusCommand(string deviceId, string commandId, int minutes, DateTime day)
    {
        EnsureOpen();
        lock (_gate)
        {
            using var transaction = _db!.BeginTransaction();
            using var command = _db.CreateCommand();
            command.Transaction = transaction;
            command.CommandText = """
                INSERT INTO bonus_command_receipts (id, device_id, day, applied)
                VALUES ($id, $device, $day, $applied) ON CONFLICT(id) DO NOTHING
                """;
            command.Parameters.AddWithValue("$id", commandId);
            command.Parameters.AddWithValue("$device", deviceId);
            command.Parameters.AddWithValue("$day", day.ToString("yyyy-MM-dd"));
            command.Parameters.AddWithValue("$applied", minutes > 0 ? 1 : 0);
            if (command.ExecuteNonQuery() == 1 && minutes > 0)
                WriteBonusMinutes(minutes, day, transaction);
            transaction.Commit();
        }
    }

    internal IReadOnlyList<(string CommandId, bool Applied)> PendingBonusReceipts(string deviceId)
    {
        EnsureOpen();
        lock (_gate)
        {
            using var command = _db!.CreateCommand();
            command.CommandText = """
                SELECT id, applied FROM bonus_command_receipts
                WHERE device_id = $device AND pending = 1
                ORDER BY day, rowid LIMIT 20
                """;
            command.Parameters.AddWithValue("$device", deviceId);
            using var reader = command.ExecuteReader();
            var receipts = new List<(string, bool)>();
            while (reader.Read()) receipts.Add((reader.GetString(0), reader.GetBoolean(1)));
            return receipts;
        }
    }

    internal void CompleteBonusReceipt(string deviceId, string commandId, DateTime now)
    {
        EnsureOpen();
        lock (_gate)
        {
            using var command = _db!.CreateCommand();
            command.CommandText = """
                UPDATE bonus_command_receipts SET pending = 0 WHERE id = $id AND device_id = $device;
                DELETE FROM bonus_command_receipts WHERE day < $earliest AND pending = 0;
                """;
            command.Parameters.AddWithValue("$id", commandId);
            command.Parameters.AddWithValue("$device", deviceId);
            command.Parameters.AddWithValue("$earliest", now.AddDays(-2).ToString("yyyy-MM-dd"));
            command.ExecuteNonQuery();
        }
    }

    private void WriteBonusMinutes(int minutes, DateTime day, SqliteTransaction? transaction = null)
    {
        var total = Math.Min(RuleSetSnapshot.NoDailyLimitMinutes, (long)QueryBonusMinutes(day, transaction) + minutes);
        using var command = _db!.CreateCommand();
        command.Transaction = transaction;
        command.CommandText = """
            INSERT INTO agent_state (key, value) VALUES ($k, $v)
            ON CONFLICT(key) DO UPDATE SET value = excluded.value
            """;
        command.Parameters.AddWithValue("$k", $"bonusMinutes:{day:yyyy-MM-dd}");
        command.Parameters.AddWithValue("$v", total.ToString(System.Globalization.CultureInfo.InvariantCulture));
        command.ExecuteNonQuery();
    }

    // ---- ADR-0060 (#1686): the build the server last saw -------------------------------------------
    //
    // The header rides every request, so the server learns a new build on the next call anyway. This is
    // what lets a freshly updated agent report *at once* instead of waiting for its first 5-minute tick.

    private const string ReportedBuildKey = "reported_build_v1";

    /// <summary>
    /// Internal test seam invoked immediately before acquiring <see cref="_gate"/> in fenced
    /// read/mutation methods so interleaving tests can deterministically commit enrollment B
    /// between any unlocked pre-check and the SQLite lock/transaction.
    /// </summary>
    internal Action? BeforeFencedLockForTests { get; set; }

    /// <summary>The client header this agent last had accepted by the server, or null before the first.</summary>
    public string? LastReportedBuild(string? expectedEnrollmentId = null)
    {
        EnsureOpen();
        BeforeFencedLockForTests?.Invoke();
        lock (_gate)
        {
            using var tx = _db!.BeginTransaction();
            if (!EnrollmentMatchesLocked(expectedEnrollmentId, tx)) return null;
            return ReadAgentState(ReportedBuildKey, tx);
        }
    }

    /// <summary>Remembers the build the server has now seen, so a restart on the same build stays quiet.</summary>
    public void RecordReportedBuild(string header, string? expectedEnrollmentId = null)
    {
        if (string.IsNullOrWhiteSpace(header)) return;
        EnsureOpen();
        BeforeFencedLockForTests?.Invoke();
        lock (_gate)
        {
            using var tx = _db!.BeginTransaction();
            if (!EnrollmentMatchesLocked(expectedEnrollmentId, tx)) return;
            WriteAgentState(ReportedBuildKey, header.Trim(), tx);
            tx.Commit();
        }
    }

    // ---- #1066 part C: installed-app state -------------------------------------------------------
    //
    // Kept in agent_state rather than in the ruleset blob, for the same reason `paused` is: a rule
    // re-sync must not be able to erase the pairing seed, because re-seeding would either silence a
    // genuinely new app or re-alert every app on the machine.

    private const string InstallStateKey = "install_state_v1";

    /// <summary>Whether the pairing inventory has been recorded. Nothing alerts before it is.</summary>
    public bool InstallSeedRecorded()
    {
        EnsureOpen();
        lock (_gate) return ReadInstallState().Seeded;
    }

    /// <summary>
    /// Records the pairing inventory: every id is known from now on, and none of them ever alerts.
    /// Idempotent, and additive — a second call cannot un-know an app the first one seeded.
    /// </summary>
    public void RecordInstallSeed(IEnumerable<string> packageIds)
    {
        EnsureOpen();
        lock (_gate)
        {
            var state = ReadInstallState();
            foreach (var id in packageIds)
            {
                var key = NormalizeInstallId(id);
                if (key.Length == 0) continue;
                state.Apps.TryAdd(key, null);
            }
            state.Seeded = true;
            WriteInstallState(state);
        }
    }

    /// <summary>
    /// True when the app was in the pairing seed, which means it is **never** news.
    ///
    /// An app that has *alerted* is deliberately not "seeded known": the 24 h throttle is what keeps it
    /// quiet, and after the window a reinstall is a new install event the parent may want to see. The
    /// first version of this code conflated the two and made the throttle unreachable.
    /// </summary>
    public bool InstallSeededKnown(string packageId)
    {
        EnsureOpen();
        lock (_gate)
        {
            var key = NormalizeInstallId(packageId);
            return ReadInstallState().Apps.TryGetValue(key, out var stamp) && string.IsNullOrEmpty(stamp);
        }
    }

    /// <summary>When this app last raised an install alert, or null if it never has.</summary>
    public DateTimeOffset? InstallLastAlert(string packageId)
    {
        EnsureOpen();
        lock (_gate)
        {
            var key = NormalizeInstallId(packageId);
            if (!ReadInstallState().Apps.TryGetValue(key, out var stamp) || string.IsNullOrEmpty(stamp))
            {
                return null;
            }
            return DateTimeOffset.TryParse(stamp, System.Globalization.CultureInfo.InvariantCulture,
                System.Globalization.DateTimeStyles.RoundtripKind, out var parsed)
                ? parsed
                : null;
        }
    }

    /// <summary>
    /// Records that this app alerted, and when.
    ///
    /// Called only after the POST was accepted, so a failed POST is retried rather than lost. Nothing is
    /// written for `RememberSilently`: the throttle is derived from this timestamp, so a second pass
    /// inside the window reaches the same decision without extra state.
    /// </summary>
    public void RememberInstall(string packageId, DateTimeOffset alertedAt)
    {
        EnsureOpen();
        lock (_gate)
        {
            var key = NormalizeInstallId(packageId);
            if (key.Length == 0) return;
            var state = ReadInstallState();
            state.Apps[key] = alertedAt.ToUniversalTime().ToString("O", System.Globalization.CultureInfo.InvariantCulture);
            WriteInstallState(state);
        }
    }

    // ---- #1066 part C: the previous install scan -------------------------------------------------
    //
    // What the last pass actually saw. An install is an *appearance*: an app present in both scans has
    // not been installed, however long it stays. Without this, an app that never disappears alerts again
    // once the 24 h throttle expires — Codex's finding 2 on #1722.

    private const string InstallScanKey = "install_scan_v1";

    /// <summary>The ids the previous pass saw. Empty before the first recorded scan.</summary>
    public IReadOnlySet<string> InstallPreviousScan()
    {
        EnsureOpen();
        lock (_gate)
        {
            using var cmd = _db!.CreateCommand();
            cmd.CommandText = "SELECT value FROM agent_state WHERE key = $k";
            cmd.Parameters.AddWithValue("$k", InstallScanKey);
            var raw = cmd.ExecuteScalar() as string;
            if (string.IsNullOrWhiteSpace(raw)) return new HashSet<string>(StringComparer.OrdinalIgnoreCase);
            try
            {
                var parsed = JsonSerializer.Deserialize<List<string>>(raw, JsonOptions) ?? new List<string>();
                return new HashSet<string>(
                    parsed.Where(v => !string.IsNullOrWhiteSpace(v)).Select(v => v.Trim().ToLowerInvariant()),
                    StringComparer.OrdinalIgnoreCase);
            }
            catch (JsonException)
            {
                // A corrupt row means "we do not know what was there", which can only make the next
                // pass quieter than it should be — never noisier.
                return new HashSet<string>(StringComparer.OrdinalIgnoreCase);
            }
        }
    }

    /// <summary>Records what this pass saw, replacing the previous scan.</summary>
    public void RecordInstallScan(IEnumerable<string> packageIds)
    {
        EnsureOpen();
        lock (_gate)
        {
            var ids = packageIds
                .Where(id => !string.IsNullOrWhiteSpace(id))
                .Select(id => id.Trim().ToLowerInvariant())
                .Distinct()
                .ToList();
            using var cmd = _db!.CreateCommand();
            cmd.CommandText = """
                INSERT INTO agent_state (key, value) VALUES ($k, $v)
                ON CONFLICT(key) DO UPDATE SET value = excluded.value
                """;
            cmd.Parameters.AddWithValue("$k", InstallScanKey);
            cmd.Parameters.AddWithValue("$v", JsonSerializer.Serialize(ids, JsonOptions));
            cmd.ExecuteNonQuery();
        }
    }

    // One install event, one identity until the server has it. A POST that failed — or whose answer was
    // lost after the server accepted it — is retried with the moment the appearance was *first* seen, so
    // the retry lands on the same dedupe key instead of a second row (Codex, #1722 finding 2).

    private const string InstallPendingKey = "install_pending_v1";

    /// <summary>The first-seen moment of an install this agent has not yet handed to the server.</summary>
    public DateTimeOffset? InstallPendingSince(string packageId)
    {
        var id = (packageId ?? string.Empty).Trim().ToLowerInvariant();
        if (id.Length == 0) return null;
        EnsureOpen();
        lock (_gate)
        {
            var pending = ReadInstallPending();
            return pending.TryGetValue(id, out var raw) && DateTimeOffset.TryParse(raw, out var at) ? at : null;
        }
    }

    /// <summary>Remembers when an appearance was first seen. An existing moment is never replaced.</summary>
    public void RecordInstallPending(string packageId, DateTimeOffset at)
    {
        var id = (packageId ?? string.Empty).Trim().ToLowerInvariant();
        if (id.Length == 0) return;
        EnsureOpen();
        lock (_gate)
        {
            var pending = ReadInstallPending();
            if (!pending.ContainsKey(id)) pending[id] = at.ToString("O");
            WriteInstallPending(pending);
        }
    }

    /// <summary>Forgets a pending appearance: the server accepted it, or the app is gone.</summary>
    public void ClearInstallPending(string packageId)
    {
        var id = (packageId ?? string.Empty).Trim().ToLowerInvariant();
        if (id.Length == 0) return;
        EnsureOpen();
        lock (_gate)
        {
            var pending = ReadInstallPending();
            if (pending.Remove(id)) WriteInstallPending(pending);
        }
    }

    /// <summary>Every install still waiting for an answer, so a vanished app can be forgotten.</summary>
    public IReadOnlyCollection<string> InstallPendingIds()
    {
        EnsureOpen();
        lock (_gate) return ReadInstallPending().Keys.ToArray();
    }

    private Dictionary<string, string> ReadInstallPending()
    {
        using var cmd = _db!.CreateCommand();
        cmd.CommandText = "SELECT value FROM agent_state WHERE key = $k";
        cmd.Parameters.AddWithValue("$k", InstallPendingKey);
        var raw = cmd.ExecuteScalar() as string;
        if (string.IsNullOrWhiteSpace(raw)) return new Dictionary<string, string>(StringComparer.Ordinal);
        try
        {
            return JsonSerializer.Deserialize<Dictionary<string, string>>(raw, JsonOptions)
                   ?? new Dictionary<string, string>(StringComparer.Ordinal);
        }
        catch (JsonException)
        {
            // An unreadable row means "nothing pending": the next appearance is news again, which is the
            // noisy side but never a lost alert.
            return new Dictionary<string, string>(StringComparer.Ordinal);
        }
    }

    private void WriteInstallPending(Dictionary<string, string> pending)
    {
        using var cmd = _db!.CreateCommand();
        cmd.CommandText = """
            INSERT INTO agent_state (key, value) VALUES ($k, $v)
            ON CONFLICT(key) DO UPDATE SET value = excluded.value
            """;
        cmd.Parameters.AddWithValue("$k", InstallPendingKey);
        cmd.Parameters.AddWithValue("$v", JsonSerializer.Serialize(pending, JsonOptions));
        cmd.ExecuteNonQuery();
    }

    // ---- #1066 part C: the per-user inventory ----------------------------------------------------
    //
    // Only the child's own session can read HKCU — in the service host that hive is the service
    // account's — so the tray sends what it sees and the service keeps it here. Kept apart from the
    // machine scan on purpose: one is a machine picture, the other a user picture, and an absence must
    // not be inferred from either while the other is silent (#1722 review, point 1).

    private const string UserInstallScanKey = "install_scan_user_v1";

    private const int MaxUserBaselines = 16;

    private static string BaselineKey(int session, string userKey) => $"{session}:{userKey}";

    /// <summary>
    /// The per-user inventories the tray has sent, one baseline per (Windows session, signed-in user).
    /// Keyed by session because two can be live at once, and by the user's local key because the same
    /// numeric session id can be reused after a different logon (Codex 7694879160, 7695455910).
    /// </summary>
    public IReadOnlyDictionary<string, UserInstallSnapshot> ReadUserInstallSnapshots()
    {
        EnsureOpen();
        lock (_gate)
        {
            var result = new Dictionary<string, UserInstallSnapshot>(StringComparer.Ordinal);
            foreach (var (key, dto) in ReadUserInstallSnapshotDtos())
            {
                if (!DateTimeOffset.TryParse(dto.At, out var at)) continue;
                var sep = key.IndexOf(':');
                var session = sep > 0 && int.TryParse(key[..sep], out var parsed) ? parsed : 0;
                var ids = new HashSet<string>(
                    dto.Ids.Where(v => !string.IsNullOrWhiteSpace(v)).Select(v => v.Trim().ToLowerInvariant()),
                    StringComparer.OrdinalIgnoreCase);
                result[key] = new UserInstallSnapshot(ids, at, session);
            }
            return result;
        }
    }

    /// <summary>One session-and-user baseline, or null when it has never sent a complete snapshot.</summary>
    public UserInstallSnapshot? ReadUserInstallSnapshot(int session, string userKey) =>
        ReadUserInstallSnapshots().TryGetValue(BaselineKey(session, userKey), out var snapshot) ? snapshot : null;

    /// <summary>
    /// Records one session-and-user inventory. Called only for a complete read of that inventory.
    /// A different logon on the same numeric session retires that session's older baseline; other
    /// sessions are untouched. The map is capped, dropping the oldest baseline first.
    /// </summary>
    public void RecordUserInstallSnapshot(IReadOnlyCollection<string> ids, DateTimeOffset at, int session, string userKey)
    {
        EnsureOpen();
        lock (_gate)
        {
            var all = ReadUserInstallSnapshotDtos();
            var key = BaselineKey(session, userKey);
            foreach (var stale in all.Keys
                         .Where(k => k.StartsWith($"{session}:", StringComparison.Ordinal) && !string.Equals(k, key, StringComparison.Ordinal))
                         .ToList())
            {
                all.Remove(stale);
            }
            all[key] = new UserInstallSnapshotDto
            {
                Ids = ids.Where(v => !string.IsNullOrWhiteSpace(v)).Select(v => v.Trim().ToLowerInvariant()).Distinct().ToList(),
                At = at.ToString("O"),
            };
            while (all.Count > MaxUserBaselines)
            {
                var oldest = all.OrderBy(pair => pair.Value.At, StringComparer.Ordinal).First().Key;
                all.Remove(oldest);
            }
            using var cmd = _db!.CreateCommand();
            cmd.CommandText = """
                INSERT INTO agent_state (key, value) VALUES ($k, $v)
                ON CONFLICT(key) DO UPDATE SET value = excluded.value
                """;
            cmd.Parameters.AddWithValue("$k", UserInstallScanKey);
            cmd.Parameters.AddWithValue("$v", JsonSerializer.Serialize(all, JsonOptions));
            cmd.ExecuteNonQuery();
        }
    }

    private Dictionary<string, UserInstallSnapshotDto> ReadUserInstallSnapshotDtos()
    {
        using var cmd = _db!.CreateCommand();
        cmd.CommandText = "SELECT value FROM agent_state WHERE key = $k";
        cmd.Parameters.AddWithValue("$k", UserInstallScanKey);
        var raw = cmd.ExecuteScalar() as string;
        if (string.IsNullOrWhiteSpace(raw)) return new Dictionary<string, UserInstallSnapshotDto>(StringComparer.Ordinal);
        try
        {
            return JsonSerializer.Deserialize<Dictionary<string, UserInstallSnapshotDto>>(raw, JsonOptions)
                   ?? new Dictionary<string, UserInstallSnapshotDto>(StringComparer.Ordinal);
        }
        catch (JsonException)
        {
            // Unreadable means "no snapshot": the next pass re-records one, and nothing is inferred
            // from a picture we cannot read.
            return new Dictionary<string, UserInstallSnapshotDto>(StringComparer.Ordinal);
        }
    }

    private sealed class UserInstallSnapshotDto
    {
        public List<string> Ids { get; set; } = [];
        public string At { get; set; } = string.Empty;
    }

    // ---- #1066 part C: first-run state -----------------------------------------------------------
    // A second set of seen identities, for foreground executables rather than installs. Kept apart from
    // the install state on purpose: the same app can be installed and first-run at different moments,
    // and merging the two sets would make an app installed before pairing look "already opened".

    private const string FirstRunStateKey = "first_run_state_v1";

    // osra-security#159: the salt that makes outbound first-use identifiers opaque and installation-scoped.
    // Generated once, kept with the first-use state; never sent anywhere.
    private const string FirstRunOpaqueSaltKey = "first_run_opaque_salt_v1";

    /// <summary>The per-installation random salt for opaque first-use identifiers, created on first use.</summary>
    public byte[] FirstRunOpaqueSalt()
    {
        EnsureOpen();
        lock (_gate)
        {
            using (var read = _db!.CreateCommand())
            {
                read.CommandText = "SELECT value FROM agent_state WHERE key = $k";
                read.Parameters.AddWithValue("$k", FirstRunOpaqueSaltKey);
                if (read.ExecuteScalar() is string existing && existing.Length > 0)
                {
                    try
                    {
                        var decoded = Convert.FromBase64String(existing);
                        if (decoded.Length >= 16) return decoded;
                    }
                    catch (FormatException)
                    {
                        // Unreadable salt: replace it. The identifiers change, and a new opaque id is
                        // still round-trips through the same dedupe rule from this point on.
                    }
                }
            }

            var salt = System.Security.Cryptography.RandomNumberGenerator.GetBytes(32);
            using var write = _db!.CreateCommand();
            write.CommandText = """
                INSERT INTO agent_state (key, value) VALUES ($k, $v)
                ON CONFLICT(key) DO UPDATE SET value = excluded.value
                """;
            write.Parameters.AddWithValue("$k", FirstRunOpaqueSaltKey);
            write.Parameters.AddWithValue("$v", Convert.ToBase64String(salt));
            write.ExecuteNonQuery();
            return salt;
        }
    }

    /// <summary>Whether the pairing baseline for foreground executables has been recorded.</summary>
    public bool FirstRunSeedRecorded()
    {
        EnsureOpen();
        lock (_gate) return ReadFirstRunState().Seeded;
    }

    /// <summary>Records the pairing baseline: every identity is seen, and none of them alerts.</summary>
    public void RecordFirstRunSeed(IEnumerable<string> identities)
    {
        EnsureOpen();
        lock (_gate)
        {
            var state = ReadFirstRunState();
            foreach (var identity in identities)
            {
                var key = (identity ?? string.Empty).Trim().ToLowerInvariant();
                if (key.Length > 0) state.Seen.Add(key);
            }
            state.Seeded = true;
            WriteFirstRunState(state);
        }
    }

    /// <summary>True when this identity has been seen (seeded or already reported).</summary>
    public bool FirstRunSeen(string identity)
    {
        EnsureOpen();
        lock (_gate)
        {
            var key = (identity ?? string.Empty).Trim().ToLowerInvariant();
            return key.Length > 0 && ReadFirstRunState().Seen.Contains(key);
        }
    }

    /// <summary>
    /// Every identity seen so far, lower-cased. The first-use reporter needs the set rather than one
    /// answer: an executable that moved inside its install root is the same app under a new path, and
    /// finding that out means comparing the new path with the ones already known.
    /// </summary>
    public IReadOnlyList<string> FirstRunIdentitySnapshot()
    {
        EnsureOpen();
        lock (_gate) return ReadFirstRunState().Seen.ToArray();
    }

    /// <summary>Marks an identity seen, so it is never news again. Called after the alert was accepted.</summary>
    public void RememberFirstRun(string identity)
    {
        EnsureOpen();
        lock (_gate)
        {
            var key = (identity ?? string.Empty).Trim().ToLowerInvariant();
            if (key.Length == 0) return;
            var state = ReadFirstRunState();
            if (!state.Seen.Add(key)) return;
            WriteFirstRunState(state);
        }
    }

    private FirstRunState ReadFirstRunState()
    {
        using var cmd = _db!.CreateCommand();
        cmd.CommandText = "SELECT value FROM agent_state WHERE key = $k";
        cmd.Parameters.AddWithValue("$k", FirstRunStateKey);
        var raw = cmd.ExecuteScalar() as string;
        if (string.IsNullOrWhiteSpace(raw)) return new FirstRunState();
        try
        {
            var parsed = JsonSerializer.Deserialize<FirstRunState>(raw, JsonOptions);
            if (parsed is null) return new FirstRunState();
            parsed.Seen = new HashSet<string>(parsed.Seen.Select(v => v.Trim().ToLowerInvariant()), StringComparer.Ordinal);
            return parsed;
        }
        catch (JsonException)
        {
            // A corrupt row must not stop the agent; "no baseline" is the safe side.
            return new FirstRunState();
        }
    }

    private void WriteFirstRunState(FirstRunState state)
    {
        using var cmd = _db!.CreateCommand();
        cmd.CommandText = """
            INSERT INTO agent_state (key, value) VALUES ($k, $v)
            ON CONFLICT(key) DO UPDATE SET value = excluded.value
            """;
        cmd.Parameters.AddWithValue("$k", FirstRunStateKey);
        cmd.Parameters.AddWithValue("$v", JsonSerializer.Serialize(state, JsonOptions));
        cmd.ExecuteNonQuery();
    }

    private sealed class FirstRunState
    {
        public bool Seeded { get; set; }
        public HashSet<string> Seen { get; set; } = new(StringComparer.Ordinal);
    }

    private static string NormalizeInstallId(string? packageId) =>
        (packageId ?? string.Empty).Trim().ToLowerInvariant();

    private InstallState ReadInstallState()
    {
        using var cmd = _db!.CreateCommand();
        cmd.CommandText = "SELECT value FROM agent_state WHERE key = $k";
        cmd.Parameters.AddWithValue("$k", InstallStateKey);
        var raw = cmd.ExecuteScalar() as string;
        if (string.IsNullOrWhiteSpace(raw)) return new InstallState();
        try
        {
            var parsed = JsonSerializer.Deserialize<InstallState>(raw, JsonOptions);
            if (parsed is null) return new InstallState();
            // System.Text.Json cannot restore a comparer, so keys are normalised on the way in and out.
            parsed.Apps = new Dictionary<string, string?>(
                parsed.Apps.ToDictionary(kv => NormalizeInstallId(kv.Key), kv => kv.Value),
                StringComparer.Ordinal);
            return parsed;
        }
        catch (JsonException)
        {
            // A corrupt row must not stop the agent; treat it as "no seed yet", which is the safe side.
            return new InstallState();
        }
    }

    private void WriteInstallState(InstallState state)
    {
        using var cmd = _db!.CreateCommand();
        cmd.CommandText = """
            INSERT INTO agent_state (key, value) VALUES ($k, $v)
            ON CONFLICT(key) DO UPDATE SET value = excluded.value
            """;
        cmd.Parameters.AddWithValue("$k", InstallStateKey);
        cmd.Parameters.AddWithValue("$v", JsonSerializer.Serialize(state, JsonOptions));
        cmd.ExecuteNonQuery();
    }

    private sealed class InstallState
    {
        public bool Seeded { get; set; }
        public Dictionary<string, string?> Apps { get; set; } = new(StringComparer.Ordinal);
    }

    /// <summary>Appends a request to the local URL log.</summary>
    public void LogUrl(string host, string url, string? category, bool blocked)
    {
        EnsureOpen();
        lock (_gate)
        {
            using var cmd = _db!.CreateCommand();
            cmd.CommandText = """
                INSERT INTO url_log (ts, host, url, category, blocked)
                VALUES ($ts, $host, $url, $cat, $blocked)
                """;
            cmd.Parameters.AddWithValue("$ts", UsageWindowSplitter.EnsureUtc(_utcClock()).ToString("O"));
            cmd.Parameters.AddWithValue("$host", host);
            cmd.Parameters.AddWithValue("$url", url);
            cmd.Parameters.AddWithValue("$cat", (object?)category ?? DBNull.Value);
            cmd.Parameters.AddWithValue("$blocked", blocked ? 1 : 0);
            cmd.ExecuteNonQuery();
        }
    }

    /// <summary>Adds minutes to today's usage counter for a process.</summary>
    public void AddAppMinutes(string process, int minutes)
    {
        if (minutes <= 0) return;
        var endUtc = UsageWindowSplitter.EnsureUtc(_utcClock());
        var day = UsageWindowSplitter.FormatLocalDate(endUtc, _timeZone);
        var startUtc = endUtc - TimeSpan.FromMinutes(minutes);
        if (UsageWindowSplitter.FormatLocalDate(startUtc, _timeZone) != day)
        {
            // Keep the synthetic start strictly inside the same local day when minutes straddle midnight.
            var startSlices = UsageWindowSplitter.SplitAcrossLocalMidnights(startUtc, endUtc, _timeZone);
            startUtc = startSlices.Count > 0 ? startSlices[^1].StartUtc : endUtc.AddSeconds(-1);
        }
        if (startUtc >= endUtc) startUtc = endUtc.AddSeconds(-1);
        AddAppMinutes(process, minutes, day, startUtc, endUtc);
    }

    /// <summary>
    /// Atomically accrues <paramref name="minutes"/> for <paramref name="process"/> on local calendar
    /// day <paramref name="localDay"/> over UTC window `[startedAtUtc, endedAtUtc)` into both the
    /// local daily enforcement counter (`app_usage`) and the incremental `#1729` usage-window queue
    /// (`usage_window_accrual`).
    /// </summary>
    public void AddAppMinutes(
        string process,
        int minutes,
        string localDay,
        DateTime startedAtUtc,
        DateTime endedAtUtc)
    {
        if (minutes <= 0 || string.IsNullOrWhiteSpace(process)) return;
        var startUtc = UsageWindowSplitter.EnsureUtc(startedAtUtc);
        var endUtc = UsageWindowSplitter.EnsureUtc(endedAtUtc);
        if (endUtc <= startUtc) endUtc = startUtc.AddSeconds(1);
        var startMs = new DateTimeOffset(startUtc).ToUnixTimeMilliseconds();
        var endMs = new DateTimeOffset(endUtc).ToUnixTimeMilliseconds();

        EnsureOpen();
        lock (_gate)
        {
            using var tx = _db!.BeginTransaction();
            using (var cmd = _db.CreateCommand())
            {
                cmd.Transaction = tx;
                // NOTE: uploaded is reset to 0 on every accrual. Local daily totals stay in
                // app_usage for enforcement, while server usage minutes travel exclusively via
                // dated usageWindows on /telemetry (#1729, Claude #1838 7670910202).
                cmd.CommandText = """
                    INSERT INTO app_usage (day, process, minutes, uploaded)
                    VALUES ($day, $proc, $mins, 0)
                    ON CONFLICT(day, process) DO UPDATE SET minutes = minutes + excluded.minutes, uploaded = 0
                    """;
                cmd.Parameters.AddWithValue("$day", localDay);
                cmd.Parameters.AddWithValue("$proc", process);
                cmd.Parameters.AddWithValue("$mins", minutes);
                cmd.ExecuteNonQuery();
            }
            using (var cmd = _db.CreateCommand())
            {
                cmd.Transaction = tx;
                cmd.CommandText = """
                    INSERT INTO usage_window_accrual (day, started_at_ms, ended_at_ms, process, minutes)
                    VALUES ($day, $startMs, $endMs, $proc, $mins)
                    """;
                cmd.Parameters.AddWithValue("$day", localDay);
                cmd.Parameters.AddWithValue("$startMs", startMs);
                cmd.Parameters.AddWithValue("$endMs", endMs);
                cmd.Parameters.AddWithValue("$proc", process);
                cmd.Parameters.AddWithValue("$mins", minutes);
                cmd.ExecuteNonQuery();
            }
            tx.Commit();
        }
    }

    private const string PendingUsageBatchStateKey = "pending_usage_batch";
    private const string LastSealedUsageEndMsStateKey = "last_sealed_usage_end_ms";
    private const string LegacyUsageMigratedStateKey = "usage_windows_v1_migrated";
    private const string CommittedEnrollmentIdStateKey = "local_enrollment_id";
    private const string EnrollmentUpgradeIntentStateKey = "enrollment_upgrade_intent";
    private const string EnrollmentCutoverStateKey = "enrollment_cutover";

    public string? CommittedEnrollmentId()
    {
        EnsureOpen();
        lock (_gate) return ReadAgentState(CommittedEnrollmentIdStateKey);
    }

    public bool EnrollmentMatches(string? expectedEnrollmentId)
    {
        EnsureOpen();
        lock (_gate) return EnrollmentMatchesLocked(expectedEnrollmentId, transaction: null);
    }

    private bool EnrollmentMatchesLocked(string? expectedEnrollmentId, SqliteTransaction? transaction)
    {
        var committed = ReadAgentState(CommittedEnrollmentIdStateKey, transaction);
        if (committed is null) return expectedEnrollmentId is null;
        return expectedEnrollmentId is not null &&
               string.Equals(committed, expectedEnrollmentId, StringComparison.Ordinal);
    }

    public string? EnrollmentUpgradeIntent()
    {
        EnsureOpen();
        lock (_gate) return ReadAgentState(EnrollmentUpgradeIntentStateKey);
    }

    public string? GetOrCreateEnrollmentUpgradeIntent(string proposedId)
    {
        if (string.IsNullOrWhiteSpace(proposedId)) throw new ArgumentException("Enrollment ID is required", nameof(proposedId));
        EnsureOpen();
        lock (_gate)
        {
            using var tx = _db!.BeginTransaction();
            if (ReadAgentState(CommittedEnrollmentIdStateKey, tx) is not null) return null;
            var existing = ReadAgentState(EnrollmentUpgradeIntentStateKey, tx);
            if (existing is not null) return existing;
            WriteAgentState(EnrollmentUpgradeIntentStateKey, proposedId, tx);
            tx.Commit();
            return proposedId;
        }
    }

    public EnrollmentBoundaryResult CommitEnrollmentBoundary(string configEnrollmentId, bool hasFractionalCarry)
    {
        if (string.IsNullOrWhiteSpace(configEnrollmentId))
            throw new ArgumentException("Enrollment ID is required", nameof(configEnrollmentId));
        EnsureOpen();
        lock (_gate)
        {
            using var tx = _db!.BeginTransaction();
            var committed = ReadAgentState(CommittedEnrollmentIdStateKey, tx);
            var intent = ReadAgentState(EnrollmentUpgradeIntentStateKey, tx);
            if (string.Equals(committed, configEnrollmentId, StringComparison.Ordinal))
            {
                if (intent is not null) DeleteAgentState(EnrollmentUpgradeIntentStateKey, tx);
                var existingOutcome = ReadAgentState(EnrollmentCutoverStateKey, tx) ?? "nothing";
                tx.Commit();
                return new EnrollmentBoundaryResult(EnrollmentBoundaryKind.SameEnrollment, existingOutcome);
            }

            var kind = committed is null && string.Equals(intent, configEnrollmentId, StringComparison.Ordinal)
                ? EnrollmentBoundaryKind.Upgrade
                : EnrollmentBoundaryKind.FreshClaim;
            var hasAccruals = false;
            using (var read = _db.CreateCommand())
            {
                read.Transaction = tx;
                read.CommandText = "SELECT EXISTS(SELECT 1 FROM usage_window_accrual LIMIT 1)";
                hasAccruals = Convert.ToInt32(read.ExecuteScalar()) != 0;
            }
            var outcome = hasFractionalCarry || hasAccruals ||
                          !string.IsNullOrEmpty(ReadAgentState(PendingUsageBatchStateKey, tx))
                ? "ambiguous"
                : "nothing";

            void Run(string sql)
            {
                using var cmd = _db.CreateCommand();
                cmd.Transaction = tx;
                cmd.CommandText = sql;
                cmd.ExecuteNonQuery();
            }

            Run("DELETE FROM usage_window_accrual");
            DeleteAgentState(PendingUsageBatchStateKey, tx);
            DeleteAgentState(LastSealedUsageEndMsStateKey, tx);
            if (kind == EnrollmentBoundaryKind.FreshClaim)
            {
                Run("DELETE FROM app_usage");
                Run("DELETE FROM url_log");
                Run("DELETE FROM ruleset");
                Run("DELETE FROM blocklist_domains WHERE category = 'custom'");
                Run("DELETE FROM blocklist_categories");
                Run("DELETE FROM agent_state WHERE key LIKE 'bonusMinutes:%'");
                Run("UPDATE bonus_command_receipts SET pending = 0");
                DeleteAgentState(ReportedBuildKey, tx);
                WriteAgentState("paused", "0", tx);
            }
            WriteAgentState(CommittedEnrollmentIdStateKey, configEnrollmentId, tx);
            WriteAgentState(EnrollmentCutoverStateKey, outcome, tx);
            DeleteAgentState(EnrollmentUpgradeIntentStateKey, tx);
            tx.Commit();

            if (kind == EnrollmentBoundaryKind.FreshClaim)
            {
                _current = null;
                _paused = false;
                AgentStatus.Write(false, HttpsInterception.IsActive, _statusPath);
            }
            return new EnrollmentBoundaryResult(kind, outcome);
        }
    }

    /// <summary>
    /// Claude #1838 Point 2 ruling (7671866994) + Codex 7671579681: pre-#1729 SQLite stores carry
    /// cumulative `(day, process, minutes, uploaded=0)` rows without acknowledged subtotals or
    /// window bounds. Retain those rows intact for local enforcement (<see cref="MinutesUsedToday()"/>),
    /// retire their upload eligibility once with a counted, content-free log line, and never upload
    /// ambiguous pre-upgrade totals. Subsequent post-upgrade accruals upload normally via dated windows.
    /// </summary>
    private void RetireLegacyPendingAppUsageOnce()
    {
        if (ReadAgentState(LegacyUsageMigratedStateKey) == "1") return;

        using var tx = _db!.BeginTransaction();
        var hasAccruals = false;
        using (var accCmd = _db.CreateCommand())
        {
            accCmd.Transaction = tx;
            accCmd.CommandText = "SELECT EXISTS(SELECT 1 FROM usage_window_accrual LIMIT 1)";
            hasAccruals = Convert.ToInt32(accCmd.ExecuteScalar()) != 0;
        }
        var hasPendingBatch = !string.IsNullOrEmpty(ReadAgentState(PendingUsageBatchStateKey, tx));
        var retiredCount = 0;
        if (!hasAccruals && !hasPendingBatch)
        {
            using var retireCmd = _db.CreateCommand();
            retireCmd.Transaction = tx;
            retireCmd.CommandText = "UPDATE app_usage SET uploaded = 1 WHERE uploaded = 0";
            retiredCount = retireCmd.ExecuteNonQuery();
        }
        WriteAgentState(LegacyUsageMigratedStateKey, "1", tx);
        tx.Commit();

        if (retiredCount > 0)
        {
            _log.LogWarning("legacy_app_usage_upload_retired count={RetiredCount}", retiredCount);
        }
    }

    /// <summary>
    /// Returns the immutable sealed usage-window batch awaiting HTTP 2xx acknowledgement, or atomically
    /// seals up to <see cref="UsageWindowSplitter.MaxUsageWindowsPerBatch"/> oldest local days from
    /// `usage_window_accrual` into `agent_state['pending_usage_batch']` before the first send (#1729).
    ///
    /// Expired windows older than <see cref="UsageWindowSplitter.MaxClientUsageWindowAge"/> are pruned
    /// so an offline batch past the server's 30-day horizon never wedges newer usage.
    /// </summary>
    public List<UsageWindowDto> SealOrGetPendingUsageBatch(DateTime nowUtc, string? expectedEnrollmentId = null)
    {
        var now = UsageWindowSplitter.EnsureUtc(nowUtc);
        var nowMs = new DateTimeOffset(now).ToUnixTimeMilliseconds();
        var cutoffMs = new DateTimeOffset(now - UsageWindowSplitter.MaxClientUsageWindowAge)
            .ToUnixTimeMilliseconds();

        EnsureOpen();
        lock (_gate)
        {
            using var tx = _db!.BeginTransaction();
            if (!EnrollmentMatchesLocked(expectedEnrollmentId, tx)) return [];

            // 1. Reuse existing sealed batch verbatim (same windowIds, timestamps, minutes) on retry.
            var existingJson = ReadAgentState(PendingUsageBatchStateKey, tx);
            if (!string.IsNullOrEmpty(existingJson))
            {
                try
                {
                    var existing = JsonSerializer.Deserialize<List<UsageWindowDto>>(existingJson, JsonOptions);
                    if (existing is { Count: > 0 })
                    {
                        var eligible = UsageWindowSplitter.PruneExpiredWindows(existing, now);
                        var droppedSealed = existing.Count - eligible.Count;
                        if (droppedSealed > 0)
                        {
                            // Claude #1838 7670910202: counted, content-free drop log (no app/URL/PII).
                            _log.LogWarning(
                                "usage_window_expired_dropped count={DroppedCount} source=sealed_batch",
                                droppedSealed);
                        }
                        if (eligible.Count > 0)
                        {
                            if (droppedSealed > 0)
                            {
                                WriteAgentState(
                                    PendingUsageBatchStateKey,
                                    JsonSerializer.Serialize(eligible, JsonOptions),
                                    tx);
                                tx.Commit();
                            }
                            return eligible;
                        }
                    }
                }
                catch (Exception ex)
                {
                    _log.LogWarning(ex, "Stored pending_usage_batch is corrupt; clearing");
                }
                DeleteAgentState(PendingUsageBatchStateKey, tx);
            }

            // 2. Drop accrual rows older than the 30-day eligibility horizon so they never block fresh rows.
            using (var pruneCmd = _db.CreateCommand())
            {
                pruneCmd.Transaction = tx;
                pruneCmd.CommandText = "DELETE FROM usage_window_accrual WHERE started_at_ms < $cutoff";
                pruneCmd.Parameters.AddWithValue("$cutoff", cutoffMs);
                var droppedAccruals = pruneCmd.ExecuteNonQuery();
                if (droppedAccruals > 0)
                {
                    _log.LogWarning(
                        "usage_window_expired_dropped count={DroppedCount} source=accrual_queue",
                        droppedAccruals);
                }
            }

            // 3. Read remaining accruals ordered oldest-day first, sealing at most 14 distinct local days.
            var rows = new List<(long Id, string Day, long StartMs, long EndMs, string Process, int Minutes)>();
            using (var readCmd = _db.CreateCommand())
            {
                readCmd.Transaction = tx;
                readCmd.CommandText = """
                    SELECT id, day, started_at_ms, ended_at_ms, process, minutes
                    FROM usage_window_accrual
                    ORDER BY day ASC, id ASC
                    """;
                using var reader = readCmd.ExecuteReader();
                while (reader.Read())
                {
                    rows.Add((
                        reader.GetInt64(0),
                        reader.GetString(1),
                        reader.GetInt64(2),
                        reader.GetInt64(3),
                        reader.GetString(4),
                        reader.GetInt32(5)));
                }
            }

            if (rows.Count == 0)
            {
                tx.Commit();
                return [];
            }

            long lastSealedEndMs = 0;
            var rawLastEnd = ReadAgentState(LastSealedUsageEndMsStateKey, tx);
            if (long.TryParse(rawLastEnd, System.Globalization.NumberStyles.Integer,
                    System.Globalization.CultureInfo.InvariantCulture, out var parsedLastEnd))
            {
                lastSealedEndMs = parsedLastEnd;
            }

            var selectedDays = new List<string>();
            var daySet = new HashSet<string>(StringComparer.Ordinal);
            foreach (var r in rows)
            {
                if (daySet.Contains(r.Day)) continue;
                if (selectedDays.Count >= UsageWindowSplitter.MaxUsageWindowsPerBatch) break;
                daySet.Add(r.Day);
                selectedDays.Add(r.Day);
            }

            var consumedIds = new List<long>();
            var windows = new List<UsageWindowDto>(selectedDays.Count);
            var runningPrevEndMs = lastSealedEndMs;

            foreach (var day in selectedDays)
            {
                long minStart = long.MaxValue;
                long maxEnd = long.MinValue;
                var perApp = new Dictionary<string, int>(StringComparer.OrdinalIgnoreCase);

                foreach (var r in rows)
                {
                    if (!string.Equals(r.Day, day, StringComparison.Ordinal)) continue;
                    consumedIds.Add(r.Id);
                    if (r.StartMs < minStart) minStart = r.StartMs;
                    if (r.EndMs > maxEnd) maxEnd = r.EndMs;
                    if (r.Minutes > 0 && !string.Equals(r.Process, "idle", StringComparison.OrdinalIgnoreCase))
                    {
                        var cur = perApp.GetValueOrDefault(r.Process);
                        perApp[r.Process] = Math.Min(UsageWindowSplitter.MaxMinutesPerDay, cur + r.Minutes);
                    }
                }

                if (perApp.Count == 0) continue;

                // Keep consecutive sealed windows strictly non-overlapping (adjacent allowed) without
                // pushing timestamps into the future on a backward wall-clock jump.
                var startMs = minStart;
                if (runningPrevEndMs > startMs && runningPrevEndMs < nowMs)
                {
                    startMs = runningPrevEndMs;
                }
                var endMs = maxEnd > startMs ? maxEnd : startMs + 1000L;
                var nextMidnightMs = new DateTimeOffset(
                    UsageWindowSplitter.NextLocalMidnightUtc(
                        DateTimeOffset.FromUnixTimeMilliseconds(startMs).UtcDateTime,
                        _timeZone)).ToUnixTimeMilliseconds();
                if (endMs > nextMidnightMs && nextMidnightMs > startMs)
                {
                    endMs = nextMidnightMs;
                }
                if (endMs <= startMs) endMs = startMs + 1000L;

                var appDtos = perApp
                    .OrderBy(kv => kv.Key, StringComparer.Ordinal)
                    .Select(kv => new TelemetryAppUsageDto { PackageId = kv.Key, Minutes = kv.Value })
                    .ToList();
                var totalMinutes = Math.Min(
                    UsageWindowSplitter.MaxMinutesPerDay,
                    appDtos.Sum(a => a.Minutes));

                windows.Add(new UsageWindowDto
                {
                    WindowId = UsageWindowSplitter.BuildWindowId(startMs, endMs),
                    StartedAt = DateTimeOffset.FromUnixTimeMilliseconds(startMs).UtcDateTime
                        .ToString("yyyy-MM-ddTHH:mm:ss.fffZ", System.Globalization.CultureInfo.InvariantCulture),
                    EndedAt = DateTimeOffset.FromUnixTimeMilliseconds(endMs).UtcDateTime
                        .ToString("yyyy-MM-ddTHH:mm:ss.fffZ", System.Globalization.CultureInfo.InvariantCulture),
                    ChildLocalDate = day,
                    TotalMinutes = totalMinutes,
                    AppUsage = appDtos,
                });
                if (endMs > runningPrevEndMs) runningPrevEndMs = endMs;
            }

            foreach (var id in consumedIds)
            {
                using var delCmd = _db.CreateCommand();
                delCmd.Transaction = tx;
                delCmd.CommandText = "DELETE FROM usage_window_accrual WHERE id = $id";
                delCmd.Parameters.AddWithValue("$id", id);
                delCmd.ExecuteNonQuery();
            }

            if (windows.Count > 0)
            {
                WriteAgentState(
                    PendingUsageBatchStateKey,
                    JsonSerializer.Serialize(windows, JsonOptions),
                    tx);
                WriteAgentState(
                    LastSealedUsageEndMsStateKey,
                    runningPrevEndMs.ToString(System.Globalization.CultureInfo.InvariantCulture),
                    tx);
            }

            tx.Commit();
            return windows;
        }
    }

    /// <summary>Clears the sealed usage-window batch after `POST /v1/devices/:id/telemetry` returns 2xx.</summary>
    public void ClearPendingUsageBatch(string? expectedEnrollmentId = null)
    {
        EnsureOpen();
        BeforeFencedLockForTests?.Invoke();
        lock (_gate)
        {
            using var tx = _db!.BeginTransaction();
            if (!EnrollmentMatchesLocked(expectedEnrollmentId, tx)) return;
            DeleteAgentState(PendingUsageBatchStateKey, tx);
            tx.Commit();
        }
    }

    /// <summary>True when additional unsealed usage-window accrual rows remain (e.g. >14-day backlog).</summary>
    public bool HasPendingUsageAccruals(string? expectedEnrollmentId = null)
    {
        EnsureOpen();
        BeforeFencedLockForTests?.Invoke();
        lock (_gate)
        {
            using var tx = _db!.BeginTransaction();
            if (!EnrollmentMatchesLocked(expectedEnrollmentId, tx)) return false;
            using var cmd = _db.CreateCommand();
            cmd.Transaction = tx;
            cmd.CommandText = "SELECT EXISTS(SELECT 1 FROM usage_window_accrual LIMIT 1)";
            return Convert.ToInt32(cmd.ExecuteScalar()) != 0;
        }
    }

    private string? ReadAgentState(string key, SqliteTransaction? tx = null)
    {
        using var cmd = _db!.CreateCommand();
        cmd.Transaction = tx;
        cmd.CommandText = "SELECT value FROM agent_state WHERE key = $k";
        cmd.Parameters.AddWithValue("$k", key);
        return cmd.ExecuteScalar() as string;
    }

    private void WriteAgentState(string key, string value, SqliteTransaction? tx = null)
    {
        using var cmd = _db!.CreateCommand();
        cmd.Transaction = tx;
        cmd.CommandText = """
            INSERT INTO agent_state (key, value) VALUES ($k, $v)
            ON CONFLICT(key) DO UPDATE SET value = excluded.value
            """;
        cmd.Parameters.AddWithValue("$k", key);
        cmd.Parameters.AddWithValue("$v", value);
        cmd.ExecuteNonQuery();
    }

    private void DeleteAgentState(string key, SqliteTransaction? tx = null)
    {
        using var cmd = _db!.CreateCommand();
        cmd.Transaction = tx;
        cmd.CommandText = "DELETE FROM agent_state WHERE key = $k";
        cmd.Parameters.AddWithValue("$k", key);
        cmd.ExecuteNonQuery();
    }

    /// <summary>Returns all buffered (not yet uploaded) URL log and app usage rows.</summary>
    public TelemetryBatchDto GetUnuploadedTelemetry(string? expectedEnrollmentId = null)
    {
        EnsureOpen();
        BeforeFencedLockForTests?.Invoke();
        lock (_gate)
        {
            using var tx = _db!.BeginTransaction();
            if (!EnrollmentMatchesLocked(expectedEnrollmentId, tx)) return new TelemetryBatchDto();
            var batch = new TelemetryBatchDto();
            using (var cmd = _db.CreateCommand())
            {
                cmd.Transaction = tx;
                cmd.CommandText = "SELECT id, ts, host, url, category, blocked FROM url_log WHERE uploaded = 0 ORDER BY id";
                using var reader = cmd.ExecuteReader();
                while (reader.Read())
                {
                    batch.UrlLogCursor = reader.GetInt64(0);
                    batch.Urls.Add(new UrlLogEntryDto
                    {
                        Ts = reader.GetString(1),
                        Host = reader.GetString(2),
                        Url = reader.GetString(3),
                        Category = reader.IsDBNull(4) ? null : reader.GetString(4),
                        Blocked = reader.GetInt32(5) != 0,
                    });
                }
            }
            using (var cmd = _db.CreateCommand())
            {
                cmd.Transaction = tx;
                cmd.CommandText = "SELECT day, process, minutes FROM app_usage WHERE uploaded = 0 ORDER BY day, process";
                using var reader = cmd.ExecuteReader();
                while (reader.Read())
                {
                    batch.AppUsage.Add(new AppUsageEntryDto
                    {
                        Day = reader.GetString(0),
                        Process = reader.GetString(1),
                        Minutes = reader.GetInt32(2),
                    });
                }
            }
            return batch;
        }
    }

    /// <summary>Marks buffered local app_usage rows as uploaded once /telemetry 2xx has committed their usageWindows.</summary>
    public void MarkAppUsageUploaded(string? expectedEnrollmentId = null)
    {
        EnsureOpen();
        BeforeFencedLockForTests?.Invoke();
        lock (_gate)
        {
            using var tx = _db!.BeginTransaction();
            if (!EnrollmentMatchesLocked(expectedEnrollmentId, tx)) return;
            using var cmd = _db.CreateCommand();
            cmd.Transaction = tx;
            cmd.CommandText = "UPDATE app_usage SET uploaded = 1 WHERE uploaded = 0";
            cmd.ExecuteNonQuery();
            tx.Commit();
        }
    }

    /// <summary>
    /// Marks the URL log rows included in the uploaded batch (ids up to
    /// <paramref name="maxUrlLogId"/>) plus all buffered app usage rows as uploaded. Rows logged
    /// after the batch was read keep uploaded = 0 and go out with the next cycle.
    /// </summary>
    public void MarkTelemetryUploaded(long maxUrlLogId, string? expectedEnrollmentId = null)
    {
        EnsureOpen();
        BeforeFencedLockForTests?.Invoke();
        lock (_gate)
        {
            using var tx = _db!.BeginTransaction();
            if (!EnrollmentMatchesLocked(expectedEnrollmentId, tx)) return;
            using (var cmd = _db.CreateCommand())
            {
                cmd.Transaction = tx;
                cmd.CommandText = "UPDATE url_log SET uploaded = 1 WHERE uploaded = 0 AND id <= $id";
                cmd.Parameters.AddWithValue("$id", maxUrlLogId);
                cmd.ExecuteNonQuery();
            }
            // app_usage rows re-flag themselves (uploaded = 0) when new minutes accrue, so
            // marking all of them here cannot lose data.
            using (var cmd = _db.CreateCommand())
            {
                cmd.Transaction = tx;
                cmd.CommandText = "UPDATE app_usage SET uploaded = 1 WHERE uploaded = 0";
                cmd.ExecuteNonQuery();
            }
            tx.Commit();
        }
    }

    /// <summary>Closes the database connection.</summary>
    public void Dispose()
    {
        lock (_gate)
        {
            _db?.Dispose();
            _db = null;
        }
    }

    private void EnsureOpen()
    {
        lock (_gate)
        {
            if (_db is null) Initialize();
        }
    }

    private int QueryMinutes(string? process)
    {
        EnsureOpen();
        lock (_gate)
        {
            using var cmd = _db!.CreateCommand();
            cmd.CommandText = process is null
                ? "SELECT COALESCE(SUM(minutes), 0) FROM app_usage WHERE day = $day AND process != 'idle'"
                : "SELECT COALESCE(SUM(minutes), 0) FROM app_usage WHERE day = $day AND process = $proc";
            cmd.Parameters.AddWithValue("$day", Today);
            if (process is not null) cmd.Parameters.AddWithValue("$proc", process);
            return Convert.ToInt32(cmd.ExecuteScalar());
        }
    }

    private int QueryBonusMinutes(DateTime day, SqliteTransaction? transaction = null)
    {
        using var cmd = _db!.CreateCommand();
        cmd.Transaction = transaction;
        cmd.CommandText = "SELECT value FROM agent_state WHERE key = $k";
        cmd.Parameters.AddWithValue("$k", $"bonusMinutes:{day:yyyy-MM-dd}");
        var raw = cmd.ExecuteScalar() as string;
        return int.TryParse(raw, System.Globalization.NumberStyles.Integer,
            System.Globalization.CultureInfo.InvariantCulture, out var n) && n > 0 ? n : 0;
    }

    private void Exec(string sql)
    {
        using var cmd = _db!.CreateCommand();
        cmd.CommandText = sql;
        cmd.ExecuteNonQuery();
    }

    private static string Normalize(string host) => host.Trim().TrimEnd('.').ToLowerInvariant();

    private static bool DomainMatches(string host, string domain)
    {
        var h = Normalize(host);
        var d = Normalize(domain);
        return h == d || h.EndsWith("." + d, StringComparison.Ordinal);
    }
}

/// <summary>
/// The per-user installed inventory the child's session last sent: the ids it held, when it read them,
/// and which Windows session read them (#1066 part C, from the #1722 review).
/// </summary>
/// <param name="Ids">Lower-cased app ids.</param>
/// <param name="At">When the sender read the registry, not when the service stored it.</param>
/// <param name="Session">The Windows session id, so a user switch is visible rather than inferred.</param>
public sealed record UserInstallSnapshot(IReadOnlySet<string> Ids, DateTimeOffset At, int Session);
