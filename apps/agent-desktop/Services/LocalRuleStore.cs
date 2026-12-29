using System.Globalization;
using System.Security.Cryptography;
using System.Text;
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

    private const string ServicePausedStateKey = "servicePaused";
    private const string ServiceVersionStateKey = "serviceVersion";
    private const string ProtectionEndedStateKey = "protectionEnded";
    private const string ConfirmedLockStateKey = "confirmedLock";

    private readonly Func<DateTime> _utcClock;
    private readonly TimeZoneInfo _timeZone;

    private string Today => UsageWindowSplitter.FormatLocalDate(_utcClock(), _timeZone);

    private readonly ILogger<LocalRuleStore> _log;
    private readonly string _statusPath;
    private readonly object _gate = new();
    private SqliteConnection? _db;
    private RuleSetSnapshot? _current;
    private bool _paused;
    private bool _servicePaused;
    /// <summary>The highest version that came with "running". A "paused" answer needs a higher one.</summary>
    private int _serviceVersion;
    private bool _protectionEnded;
    private DnsFilterTable? _filterTable;
    private string? _filterTableHost;

    /// <summary>Raised after a change that the web filter must follow at once. Never raised while the store is locked.</summary>
    internal event Action? FilterChanged;

    /// <summary>Latest synced rule set snapshot; null before the first successful sync.</summary>
    public RuleSetSnapshot? Current
    {
        get { lock (_gate) return _current; }
    }

    /// <summary>True while the internet is paused (Feature #11): no name resolves except OSRA's own server. Helpline calls stay open.</summary>
    public bool Paused
    {
        get { lock (_gate) return _paused; }
    }

    /// <summary>
    /// #2024: true while the family's plan is paused. Nothing is blocked and nothing about the child is collected.
    /// SOS, the check-in and the parent PIN never ask this.
    /// </summary>
    public bool ServicePaused
    {
        get { lock (_gate) return _servicePaused || _protectionEnded; }
    }

    /// <summary>
    /// Sets/clears the Feature #11 pause flag. The flag is in-memory for the web filter and
    /// persisted in the agent_state table (NOT the ruleset JSON blob) so a rule re-sync cannot
    /// wipe a parent's pause decision and a restart keeps it. Also refreshes status.json.
    /// #2024: does not set it while the family's plan is paused or after the end; a command that waited must not block then.
    /// </summary>
    public void SetPaused(bool paused)
    {
        EnsureOpen();
        lock (_gate)
        {
            if (paused && (_servicePaused || _protectionEnded)) return;
            _filterTable = null;
            _paused = paused;
            using var cmd = _db!.CreateCommand();
            cmd.CommandText = """
                INSERT INTO agent_state (key, value) VALUES ('paused', $v)
                ON CONFLICT(key) DO UPDATE SET value = excluded.value
                """;
            cmd.Parameters.AddWithValue("$v", paused ? "1" : "0");
            cmd.ExecuteNonQuery();
        }
        AgentStatus.Write(paused, _filterRunning, _statusPath);
        FilterChanged?.Invoke();
    }

    /// <summary>Which Lock or Pause the server has as confirmed. Saved, so it can be taken back after a restart too.</summary>
    internal string? ConfirmedLock
    {
        get
        {
            EnsureOpen();
            lock (_gate) return ReadAgentState(ConfirmedLockStateKey);
        }
        set
        {
            EnsureOpen();
            lock (_gate) WriteAgentState(ConfirmedLockStateKey, value ?? "");
        }
    }

    /// <summary>The server said that protection has ended. Saved, so a restart without a network keeps it.</summary>
    public bool ProtectionEnded
    {
        get { lock (_gate) return _protectionEnded; }
    }

    /// <summary>
    /// Protection has ended: no rule and no internet pause is left, in memory or saved, and nothing is blocked, logged or
    /// counted. The plan's state and version stay, so a late "paused" answer still doesn't count afterwards.
    /// </summary>
    public bool EndProtection()
    {
        EnsureOpen();
        lock (_gate)
        {
            using var tx = _db!.BeginTransaction();
            WriteAgentState(ProtectionEndedStateKey, "1", tx);
            WriteAgentState("paused", "0", tx);
            Exec("DELETE FROM ruleset");
            Exec("DELETE FROM blocklist_domains WHERE category = 'custom'");
            tx.Commit();
            _current = null;
            _paused = false;
            _protectionEnded = true;
            _filterTable = null;
        }
        AgentStatus.Write(false, _filterRunning, _statusPath);
        FilterChanged?.Invoke();
        return true;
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
                try
                {
                    NormalizeStoredUrlLogOnce();
                }
                catch (Exception ex)
                {
                    // osra-security#231: the clean-up is never worth the rules. The store opens as usual and the next start tries again.
                    _log.LogWarning(ex, "url_log_domain_only_cleanup_failed retry_next_start");
                }
                using (var stateCmd = _db.CreateCommand())
                {
                    stateCmd.CommandText = "SELECT value FROM agent_state WHERE key = 'paused'";
                    _paused = stateCmd.ExecuteScalar() as string == "1";
                }
                _servicePaused = ReadAgentState(ServicePausedStateKey) == "1";
                _protectionEnded = ReadAgentState(ProtectionEndedStateKey) == "1";
                _serviceVersion = int.TryParse(ReadAgentState(ServiceVersionStateKey), out var version) ? version : 0;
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
    /// #2024: false, with nothing stored, for a "paused" answer that is not newer than every "running" one so far.
    /// Its rules are empty, so keeping them would switch protection off. "running" always counts, but an older one
    /// does not lower the version. A missing or unknown value leaves the service as it is.
    /// </summary>
    public bool Sync(RuleSetDto dto)
    {
        var snapshot = RuleSetMapper.FromDto(dto);
        EnsureOpen();
        var internetResumed = false;
        lock (_gate)
        {
            // The end wins over a plan pause: only rules that are not "paused" bring protection back.
            if (_protectionEnded && dto.Service == "paused") return false;
            var servicePaused = dto.Service switch { "paused" => true, "running" => false, _ => _servicePaused };
            if (servicePaused && !_servicePaused && !(dto.ServiceVersion > _serviceVersion)) return false;
            var serviceVersion = dto.Service == "running" ? Math.Max(_serviceVersion, dto.ServiceVersion ?? 0) : _serviceVersion;
            using var tx = _db!.BeginTransaction();
            WriteAgentState(ServicePausedStateKey, servicePaused ? "1" : "0", tx);
            WriteAgentState(ServiceVersionStateKey, serviceVersion.ToString(CultureInfo.InvariantCulture), tx);
            // Only the rules mean that protection is back; a good read of the commands does not.
            DeleteAgentState(ProtectionEndedStateKey, tx);
            // An internet pause does not outlast the service that set it.
            if (servicePaused && _paused) WriteAgentState("paused", "0", tx);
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
            _servicePaused = servicePaused;
            _serviceVersion = serviceVersion;
            _protectionEnded = false;
            _filterTable = null;
            if (servicePaused && _paused)
            {
                _paused = false;
                internetResumed = true;
            }
        }
        if (internetResumed) AgentStatus.Write(false, _filterRunning, _statusPath);
        FilterChanged?.Invoke();
        return true;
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
            _filterTable = null;
        }
        FilterChanged?.Invoke();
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

    /// <summary>
    /// The web filter's rules as one table, built once after each change so that a DNS question needs no database.
    /// <paramref name="apiHost"/> stays open during an internet pause, so the parent's "resume" can arrive.
    /// </summary>
    internal DnsFilterTable FilterTable(string? apiHost)
    {
        EnsureOpen();
        lock (_gate)
        {
            if (_filterTable is not null && _filterTableHost == apiHost) return _filterTable;
            _filterTableHost = apiHost;
            if (_servicePaused || _protectionEnded) return _filterTable = DnsFilterTable.Open;
            var blockedCategories = (_current?.BlockedCategories ?? []).ToHashSet(StringComparer.OrdinalIgnoreCase);
            // The parent's own list comes from the rule set itself; 'custom' rows are its copy.
            return _filterTable = new DnsFilterTable(
                paused: _paused,
                safeSearch: _current?.SafeSearchEnforced ?? false,
                youtubeMode: _current?.YoutubeRestrictedMode,
                allowed: _current?.AllowedDomains,
                blocked: _current?.BlockedDomains,
                categoryDomains: Pairs("SELECT domain, category FROM blocklist_domains WHERE category <> 'custom'")
                    .Where(row => blockedCategories.Contains(row.Value)),
                helplines: Pairs("SELECT domain, service_id FROM helpline_domains"),
                apiHost: apiHost);
        }
    }

    private List<KeyValuePair<string, string>> Pairs(string sql)
    {
        using var command = _db!.CreateCommand();
        command.CommandText = sql;
        using var reader = command.ExecuteReader();
        var rows = new List<KeyValuePair<string, string>>();
        while (reader.Read()) rows.Add(new(reader.GetString(0), reader.GetString(1)));
        return rows;
    }

    /// <summary>
    /// The next number for a blocked site today (#830). The server ignores a number that is not higher than the last, so
    /// it has to survive a restart. The site is saved only as a keyed hash; the key and all counts go with the UTC day.
    /// </summary>
    internal int NextBlockedAttempt(string site, string day)
    {
        EnsureOpen();
        lock (_gate)
        {
            var saved = ReadAgentState(BlockedAttemptsStateKey) is { } json ? JsonSerializer.Deserialize<BlockedAttempts>(json) : null;
            if (saved?.Day != day) saved = new BlockedAttempts(day, RandomNumberGenerator.GetBytes(32), []);
            var key = Convert.ToHexString(HMACSHA256.HashData(saved.Key, Encoding.UTF8.GetBytes(site)));
            var next = saved.Counts.GetValueOrDefault(key) + 1;
            saved.Counts[key] = next;
            WriteAgentState(BlockedAttemptsStateKey, JsonSerializer.Serialize(saved));
            return next;
        }
    }

    private const string BlockedAttemptsStateKey = "blockedAttempts";

    private sealed record BlockedAttempts(string Day, byte[] Key, Dictionary<string, int> Counts);

    private volatile bool _filterRunning;

    /// <summary>True while the whole-computer web filter is in place. <see cref="WebFilterService"/> sets it.</summary>
    internal bool FilterRunning
    {
        get => _filterRunning;
        set
        {
            if (_filterRunning == value) return;
            _filterRunning = value;
            AgentStatus.Write(Paused, value, _statusPath);
        }
    }

    /// <summary>True when the web filter closes this host now.</summary>
    internal bool ShouldBlock(string host) => FilterTable(null).Decide(host).Action is DnsAction.Sink or DnsAction.NxDomain;

    /// <summary>#1811: returns the matched helpline serviceId for a host/URL, or null when not a helpline.</summary>
    public string? MatchHelpline(string? host, string? url)
    {
        if (string.IsNullOrWhiteSpace(host) && string.IsNullOrWhiteSpace(url)) return null;
        if (ServicePaused) return null; // a match raises an alert about the child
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

    /// <summary>
    /// Appends a request to the local URL log. osra-security#231 row 4: the row keeps the domain only — no path, no
    /// query, no search words — in <c>host</c> and in <c>url</c> (as <c>https://&lt;domain&gt;/</c>), before and after
    /// the upload; the server cuts an address to its host on arrival anyway (#841). An address with no usable domain
    /// is dropped: nothing of it is stored or uploaded.
    /// </summary>
    public void LogUrl(string host, string url, string? category, bool blocked)
    {
        if (ServicePaused) return;
        var domain = DomainOnly(host, url);
        if (domain.Length == 0) return;
        EnsureOpen();
        lock (_gate)
        {
            using var cmd = _db!.CreateCommand();
            cmd.CommandText = """
                INSERT INTO url_log (ts, host, url, category, blocked)
                VALUES ($ts, $host, $url, $cat, $blocked)
                """;
            cmd.Parameters.AddWithValue("$ts", UsageWindowSplitter.EnsureUtc(_utcClock()).ToString("O"));
            cmd.Parameters.AddWithValue("$host", domain);
            cmd.Parameters.AddWithValue("$url", $"https://{domain}/");
            cmd.Parameters.AddWithValue("$cat", (object?)category ?? DBNull.Value);
            cmd.Parameters.AddWithValue("$blocked", blocked ? 1 : 0);
            cmd.ExecuteNonQuery();
        }
    }

    /// <summary>The domain of a request, never its path or query; empty when neither address has a usable host (osra-security#231 row 4).</summary>
    internal static string DomainOnly(string host, string url)
    {
        var domain = DomainFrom(host);
        return domain.Length > 0 ? domain : DomainFrom(url);
    }

    private static string DomainFrom(string? candidate)
    {
        if (string.IsNullOrWhiteSpace(candidate)) return string.Empty;
        var text = candidate.Trim();
        if (Uri.TryCreate(text, UriKind.Absolute, out var absolute)) return absolute.Host.ToLowerInvariant();
        if (Uri.TryCreate("https://" + text.TrimEnd('/'), UriKind.Absolute, out var bare)) return bare.Host.ToLowerInvariant();
        return string.Empty;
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
        if (minutes <= 0 || string.IsNullOrWhiteSpace(process) || ServicePaused) return;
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
    private const string UrlLogDomainOnlyStateKey = "url_log_domain_only_v1";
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
                DeleteAgentState(BlockedAttemptsStateKey, tx); // another child's count
                WriteAgentState("paused", "0", tx);
                // #2024: another family's plan says nothing about this one.
                DeleteAgentState(ServicePausedStateKey, tx);
                DeleteAgentState(ServiceVersionStateKey, tx);
                DeleteAgentState(ProtectionEndedStateKey, tx);
                DeleteAgentState(ConfirmedLockStateKey, tx);
            }
            WriteAgentState(CommittedEnrollmentIdStateKey, configEnrollmentId, tx);
            WriteAgentState(EnrollmentCutoverStateKey, outcome, tx);
            DeleteAgentState(EnrollmentUpgradeIntentStateKey, tx);
            tx.Commit();

            if (kind == EnrollmentBoundaryKind.FreshClaim)
            {
                _current = null;
                _paused = false;
                _servicePaused = false;
                _serviceVersion = 0;
                _protectionEnded = false;
                _filterTable = null;
                AgentStatus.Write(false, _filterRunning, _statusPath);
            }
            return new EnrollmentBoundaryResult(kind, outcome);
        }
    }

    /// <summary>
    /// osra-security#231 row 4, upgrades: a store written by an older build may hold full addresses in `url_log`
    /// (path, query, search words). On the first open after the upgrade every stored row — already sent or still
    /// waiting — is rewritten to the domain only, keeping id, ts, category, blocked and uploaded. A row whose
    /// address cannot be read: if it is a blocked visit not yet sent, the row is kept without the address; any
    /// other such row is dropped. Runs once; running it again changes nothing. Only counts are logged.
    /// </summary>
    private void NormalizeStoredUrlLogOnce()
    {
        if (ReadAgentState(UrlLogDomainOnlyStateKey) == "1") return;

        var rewritten = 0;
        var kept = 0;
        var dropped = 0;
        using (var tx = _db!.BeginTransaction())
        {
            var toUpdate = new List<(long Id, string Host, string Url)>();
            var toBlank = new List<long>();
            var toDelete = new List<long>();
            using (var read = _db.CreateCommand())
            {
                read.Transaction = tx;
                read.CommandText = "SELECT id, host, url, blocked, uploaded FROM url_log ORDER BY id";
                using var reader = read.ExecuteReader();
                while (reader.Read())
                {
                    var id = reader.GetInt64(0);
                    var storedHost = reader.GetString(1);
                    var storedUrl = reader.GetString(2);
                    var blocked = reader.GetInt32(3) != 0;
                    var uploaded = reader.GetInt32(4) != 0;
                    var domain = DomainOnly(storedHost, storedUrl);
                    if (domain.Length == 0)
                    {
                        if (!uploaded && blocked) toBlank.Add(id);
                        else toDelete.Add(id);
                        continue;
                    }
                    var url = $"https://{domain}/";
                    if (!string.Equals(storedHost, domain, StringComparison.Ordinal) || !string.Equals(storedUrl, url, StringComparison.Ordinal))
                        toUpdate.Add((id, domain, url));
                }
            }
            foreach (var (id, host, url) in toUpdate)
            {
                using var cmd = _db.CreateCommand();
                cmd.Transaction = tx;
                cmd.CommandText = "UPDATE url_log SET host = $host, url = $url WHERE id = $id";
                cmd.Parameters.AddWithValue("$host", host);
                cmd.Parameters.AddWithValue("$url", url);
                cmd.Parameters.AddWithValue("$id", id);
                rewritten += cmd.ExecuteNonQuery();
            }
            foreach (var id in toBlank)
            {
                using var cmd = _db.CreateCommand();
                cmd.Transaction = tx;
                cmd.CommandText = "UPDATE url_log SET host = '', url = '' WHERE id = $id AND (host <> '' OR url <> '')";
                cmd.Parameters.AddWithValue("$id", id);
                kept += cmd.ExecuteNonQuery();
            }
            foreach (var id in toDelete)
            {
                using var cmd = _db.CreateCommand();
                cmd.Transaction = tx;
                cmd.CommandText = "DELETE FROM url_log WHERE id = $id";
                cmd.Parameters.AddWithValue("$id", id);
                dropped += cmd.ExecuteNonQuery();
            }
            tx.Commit();
        }

        // SQLite leaves the old text in free pages. Vacuum so no old address stays anywhere in the file; it cannot run
        // inside a transaction. The done mark is written only after it, so a computer switched off in between simply
        // does the clean-up again at the next start.
        using (var vacuum = _db.CreateCommand())
        {
            vacuum.CommandText = "VACUUM";
            vacuum.ExecuteNonQuery();
        }
        WriteAgentState(UrlLogDomainOnlyStateKey, "1");

        if (rewritten > 0 || dropped > 0 || kept > 0)
        {
            _log.LogInformation(
                "url_log_domain_only_cleanup rewritten={Rewritten} dropped={Dropped} kept_without_address={Kept}",
                rewritten, dropped, kept);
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
