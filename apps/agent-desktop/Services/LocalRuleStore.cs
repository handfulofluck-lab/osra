using System.Text.Json;
using Microsoft.Data.Sqlite;

namespace FamilyShield.Agent.Services;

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
        """;

    private static string Today => DateTime.Now.ToString("yyyy-MM-dd");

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
    public LocalRuleStore(ILogger<LocalRuleStore> log, string? dbPath = null, string? statusPath = null)
    {
        _log = log;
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
            _db = new SqliteConnection($"Data Source={_dbPath}");
            _db.Open();
            Exec(SchemaSql);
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
                cmd.Parameters.AddWithValue("$ts", DateTime.UtcNow.ToString("O"));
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
        if (rs.AllowedDomains.Any(d => DomainMatches(host, d))) return false;
        // NOTE: blocked domains are matched exactly and by suffix (parent-domain match covers subdomains);
        // category blocking is evaluated via LookupCategory against the synced blockedCategories list.
        if (rs.BlockedDomains.Any(d => DomainMatches(host, d))) return true;
        var category = LookupCategory(host);
        return category is not null &&
               rs.BlockedCategories.Contains(category, StringComparer.OrdinalIgnoreCase);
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

    // ---- #1066 part C: first-run state -----------------------------------------------------------
    //
    // A second set of seen identities, for foreground executables rather than installs. Kept apart from
    // the install state on purpose: the same app can be installed and first-run at different moments, and
    // merging the two sets would make an app that was installed before pairing look "already opened".

    private const string FirstRunStateKey = "first_run_state_v1";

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
            cmd.Parameters.AddWithValue("$ts", DateTime.UtcNow.ToString("O"));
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
        EnsureOpen();
        lock (_gate)
        {
            using var cmd = _db!.CreateCommand();
            // NOTE: uploaded is reset to 0 on every accrual. The server keeps only the latest
            // telemetry batch (Redis snapshot), so the cumulative row must be re-uploaded after
            // each upload or all minutes counted afterwards would be lost permanently.
            cmd.CommandText = """
                INSERT INTO app_usage (day, process, minutes, uploaded)
                VALUES ($day, $proc, $mins, 0)
                ON CONFLICT(day, process) DO UPDATE SET minutes = minutes + excluded.minutes, uploaded = 0
                """;
            cmd.Parameters.AddWithValue("$day", Today);
            cmd.Parameters.AddWithValue("$proc", process);
            cmd.Parameters.AddWithValue("$mins", minutes);
            cmd.ExecuteNonQuery();
        }
    }

    /// <summary>Returns all buffered (not yet uploaded) URL log and app usage rows.</summary>
    public TelemetryBatchDto GetUnuploadedTelemetry()
    {
        EnsureOpen();
        lock (_gate)
        {
            var batch = new TelemetryBatchDto();
            using (var cmd = _db!.CreateCommand())
            {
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

    /// <summary>
    /// Marks the URL log rows included in the uploaded batch (ids up to
    /// <paramref name="maxUrlLogId"/>) plus all buffered app usage rows as uploaded. Rows logged
    /// after the batch was read keep uploaded = 0 and go out with the next cycle.
    /// </summary>
    public void MarkTelemetryUploaded(long maxUrlLogId)
    {
        EnsureOpen();
        lock (_gate)
        {
            using (var cmd = _db!.CreateCommand())
            {
                cmd.CommandText = "UPDATE url_log SET uploaded = 1 WHERE uploaded = 0 AND id <= $id";
                cmd.Parameters.AddWithValue("$id", maxUrlLogId);
                cmd.ExecuteNonQuery();
            }
            // app_usage rows re-flag themselves (uploaded = 0) when new minutes accrue, so
            // marking all of them here cannot lose data.
            Exec("UPDATE app_usage SET uploaded = 1 WHERE uploaded = 0");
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
