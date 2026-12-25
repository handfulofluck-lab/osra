using System.Diagnostics;
using System.Runtime.InteropServices;
using System.Text;

namespace FamilyShield.Agent.Services;

/// <summary>Polls running processes every 5 s and enforces blocked-app rules, per-app time limits and the pause allowlist (#9).</summary>
public sealed class ProcessMonitor : BackgroundService
{
    private static readonly TimeSpan PollInterval = TimeSpan.FromSeconds(5);
    private static readonly TimeSpan AlertThrottle = TimeSpan.FromMinutes(5);

    private readonly ILogger<ProcessMonitor> _log;
    private readonly LocalRuleStore _store;
    private readonly ApiClient _api;
    private readonly AgentConfig _config;
    private readonly Dictionary<string, DateTime> _lastAlert = new();
    private readonly Dictionary<string, DateTime> _pauseKillThrottle = new();
    private readonly Func<Process, bool> _protectedProcess;

    /// <summary>Creates the monitor.</summary>
    public ProcessMonitor(ILogger<ProcessMonitor> log, LocalRuleStore store, ApiClient api, AgentConfig config,
        Func<Process, bool>? protectedProcess = null)
    {
        _log = log;
        _store = store;
        _api = api;
        _config = config;
        _protectedProcess = protectedProcess ?? DefaultProtectedProcess;
    }

    /// <summary>Polls until the worker stops; individual tick failures are logged, never thrown.</summary>
    protected override async Task ExecuteAsync(CancellationToken stoppingToken)
    {
        using var timer = new PeriodicTimer(PollInterval);
        try
        {
            while (await timer.WaitForNextTickAsync(stoppingToken))
            {
                try
                {
                    Tick();
                }
                catch (Exception ex)
                {
                    _log.LogError(ex, "ProcessMonitor tick failed");
                }
            }
        }
        catch (OperationCanceledException)
        {
            // normal shutdown
        }
    }

    /// <summary>#2024: none while the family's plan is paused, whatever rules came with the pause.</summary>
    internal RuleSetSnapshot? RulesToEnforce() => _store.ServicePaused ? null : _store.Current;

    private void Tick()
    {
        var rules = RulesToEnforce();
        if (rules is null) return;

        // Tracked for reporting (e.g. alert metadata and trace logs).
        var foregroundTitle = GetForegroundWindowTitle();
        var countedThisTick = new HashSet<string>(StringComparer.OrdinalIgnoreCase);

        // Feature #9/#11: while the internet is paused, terminate every user process whose name
        // is NOT in alwaysAllowedApps (always-allowed beats pause, mirroring the Android
        // RuleEngine ordering). Evaluated first so nothing else re-kills an allowed survivor.
        if (_store.Paused)
        {
            EnforcePauseAllowlist(rules);
        }

        // 1. Scheduled routines (§2 Routine): processes listed in blockedApps of an active
        // window are killed like blocked apps, even when no explicit AppRule exists.
        foreach (var processName in rules.ActiveRoutineBlockedApps(_store.LocalNow))
        {
            if (KillByName(processName) > 0)
            {
                _ = SendAlertAsync(processName, "app_blocked",
                    $"Blocked app started: {processName}",
                    $"OSRA terminated '{processName}' during a scheduled routine window.",
                    foregroundTitle);
            }
        }

        // 1b. Routine allowlists (BUG-004): when an active routine declares allowedApps, only
        // those processes may run — everything else is terminated (mirrors Android semantics).
        // Session-0 (services/system) processes and the agent itself are never touched.
        var routineAllowed = rules.ActiveRoutineAllowedApps(_store.LocalNow);
        if (routineAllowed.Count > 0)
        {
            var selfId = Environment.ProcessId;
            Process[] all;
            try { all = Process.GetProcesses(); }
            catch (Exception ex)
            {
                _log.LogDebug(ex, "Could not enumerate processes for the routine allowlist");
                all = [];
            }
            foreach (var process in all)
            {
                try
                {
                    if (_protectedProcess(process) || process.Id == selfId || process.ProcessName.Length == 0) continue;
                    if (routineAllowed.Contains(process.ProcessName)) continue;
                    if (process.SessionId == 0) continue; // system/services session
                    process.Kill(entireProcessTree: true);
                    _log.LogInformation("Routine allowlist: terminated {Process}", process.ProcessName);
                }
                catch (Exception ex)
                {
                    _log.LogDebug(ex, "Could not terminate a process under the routine allowlist");
                }
            }
        }

        // 2. Per-app rules.
        foreach (var rule in rules.AppRules)
        {
            if (rule.ProcessName.Length == 0) continue;
            var processes = FindMatchingProcesses(rule.ProcessName);

            try
            {
                if (rule.Action == "block" && processes.Count > 0)
                {
                    // NOTE: simplest enforcement per spec — always kill + alert; an overlay per
                    // blocked app is not implemented on desktop.
                    KillAll(processes, rule.ProcessName);
                    _ = SendAlertAsync(rule.ProcessName, "app_blocked",
                        $"Blocked app started: {rule.AppName}",
                        $"OSRA terminated the blocked process '{rule.ProcessName}'.",
                        foregroundTitle);
                }
                else if (rule.Action == "time_limit" && processes.Count > 0)
                {
                    // WIN-03: Single accumulator per tick — time is accrued by AccumulateForegroundMinutes
                    // for active foreground usage. We check if the limit is reached and enforce it.
                    if (TimeLimitReached(rule))
                    {
                        KillAll(processes, rule.ProcessName);
                        _ = SendAlertAsync(rule.ProcessName, "screen_time_exceeded",
                            $"Time limit reached: {rule.AppName}",
                            $"OSRA terminated '{rule.ProcessName}' after it used its daily limit of {rule.DailyLimitMinutes} minutes.",
                            foregroundTitle);
                    }
                }
            }
            finally
            {
                foreach (var process in processes) process.Dispose();
            }
        }

        // 3. Blocklist pack apps (Feature #1): any running user process whose name is listed
        // in the downloaded pack under a blocked category is terminated like an AppRule "block"
        // entry. Alerts reuse the shared 5-min per-process throttle in SendAlertAsync.
        EnforceBlocklistApps(rules, foregroundTitle);

        if (!string.IsNullOrEmpty(foregroundTitle))
            _log.LogTrace("Foreground window: {Title}", foregroundTitle);
    }

    /// <summary>Feature #9: true when a paused agent must kill the process — never when
    /// always-allowed, never when not paused. Pure so the whole matrix is unit-testable.</summary>
    internal static bool ShouldKillWhenPaused(string processName, IReadOnlyCollection<string> allowed, bool paused)
    {
        if (!paused) return false;
        var name = RuleSetMapper.NormalizeProcessName(processName);
        if (name.Length == 0) return false;
        return !allowed.Any(a =>
            string.Equals(RuleSetMapper.NormalizeProcessName(a), name, StringComparison.OrdinalIgnoreCase));
    }

    /// <summary>Kills every running user process not in the always-allowed list while paused (#9).</summary>
    private void EnforcePauseAllowlist(RuleSetSnapshot rules)
    {
        var selfId = Environment.ProcessId;
        Process[] all;
        try
        {
            all = Process.GetProcesses();
        }
        catch (Exception ex)
        {
            _log.LogDebug(ex, "Could not enumerate processes for the pause allowlist");
            return;
        }

        try
        {
            foreach (var process in all)
            {
                try
                {
                    if (_protectedProcess(process) || process.Id == selfId || process.ProcessName.Length == 0) continue;
                    if (process.SessionId == 0) continue; // system/services session
                    var name = RuleSetMapper.NormalizeProcessName(process.ProcessName);
                    if (!ShouldKillWhenPaused(name, rules.AlwaysAllowedApps, paused: true)) continue;
                    // NOTE: kill attempts throttled to one per process name per 5 min (Android
                    // parity) so a supervisor restarting the app cannot cause a kill storm.
                    if (_pauseKillThrottle.TryGetValue(name, out var last) &&
                        DateTime.UtcNow - last < AlertThrottle)
                    {
                        continue;
                    }
                    process.Kill(entireProcessTree: true);
                    _pauseKillThrottle[name] = DateTime.UtcNow;
                    _log.LogInformation("Pause: terminated {Process} (not always-allowed)", process.ProcessName);
                }
                catch (Exception ex)
                {
                    _log.LogDebug(ex, "Could not terminate a process under the pause allowlist");
                }
            }
        }
        finally
        {
            foreach (var process in all) process.Dispose();
        }
    }

    /// <summary>Kills every running user process listed in blocklist_apps under a blocked category.</summary>
    private void EnforceBlocklistApps(RuleSetSnapshot rules, string? foregroundTitle)
    {
        var selfId = Environment.ProcessId;
        Process[] all;
        try
        {
            all = Process.GetProcesses();
        }
        catch (Exception ex)
        {
            _log.LogDebug(ex, "Could not enumerate processes for the blocklist app check");
            return;
        }

        try
        {
            foreach (var process in all)
            {
                try
                {
                    if (_protectedProcess(process) || process.Id == selfId || process.ProcessName.Length == 0) continue;
                    if (process.SessionId == 0) continue; // system/services session
                    var category = _store.LookupAppCategory(process.ProcessName);
                    if (category is null) continue;
                    if (!rules.BlockedCategories.Contains(category, StringComparer.OrdinalIgnoreCase)) continue;
                    process.Kill(entireProcessTree: true);
                    _log.LogInformation("Blocklist: terminated {Process} (category {Category})", process.ProcessName, category);
                    _ = SendAlertAsync(process.ProcessName, "app_blocked",
                        $"Blocked app started: {process.ProcessName}",
                        $"OSRA terminated '{process.ProcessName}' (blocklist category '{category}').",
                        foregroundTitle);
                }
                catch (Exception ex)
                {
                    _log.LogDebug(ex, "Could not terminate a process under the blocklist app check");
                }
            }
        }
        finally
        {
            foreach (var process in all) process.Dispose();
        }
    }

    /// <summary>True when the process has used up its configured daily limit for today.</summary>
    private bool TimeLimitReached(AppRuleSnapshot rule)
    {
        if (rule.DailyLimitMinutes is not > 0) return false;
        var used = _store.MinutesUsedToday(rule.ProcessName);
        return used >= rule.DailyLimitMinutes.Value;
    }

    /// <summary>
    /// Matches a process against a rule name by ProcessName, executable file name,
    /// or PE OriginalFilename version info so renames/copies do not bypass blocking (WIN-05).
    /// </summary>
    internal static bool MatchesRule(Process process, string ruleProcessName)
    {
        if (string.Equals(process.ProcessName, ruleProcessName, StringComparison.OrdinalIgnoreCase))
            return true;

        try
        {
            var mainModule = process.MainModule;
            if (mainModule is not null)
            {
                var fileName = Path.GetFileNameWithoutExtension(mainModule.FileName);
                if (string.Equals(fileName, ruleProcessName, StringComparison.OrdinalIgnoreCase))
                    return true;

                var vi = mainModule.FileVersionInfo;
                if (!string.IsNullOrEmpty(vi.OriginalFilename))
                {
                    var orig = Path.GetFileNameWithoutExtension(vi.OriginalFilename);
                    if (string.Equals(orig, ruleProcessName, StringComparison.OrdinalIgnoreCase))
                        return true;
                }
            }
        }
        catch
        {
            // Access denied on system/elevated processes
        }
        return false;
    }

    /// <summary>Finds all running processes matching the rule name or binary origin (WIN-05).</summary>
    private List<Process> FindMatchingProcesses(string ruleProcessName)
    {
        var result = new List<Process>();
        try
        {
            var byName = Process.GetProcessesByName(ruleProcessName);
            result.AddRange(byName);
        }
        catch (Exception ex)
        {
            _log.LogDebug(ex, "Could not get processes by name {Name}", ruleProcessName);
        }

        try
        {
            var all = Process.GetProcesses();
            foreach (var p in all)
            {
                if (result.Any(r => r.Id == p.Id))
                {
                    p.Dispose();
                    continue;
                }
                if (MatchesRule(p, ruleProcessName))
                {
                    result.Add(p);
                }
                else
                {
                    p.Dispose();
                }
            }
        }
        catch (Exception ex)
        {
            _log.LogDebug(ex, "Could not scan processes for rule matching {Name}", ruleProcessName);
        }

        return result;
    }

    /// <summary>Kills every running process with the given name or matching binary; returns how many were found.</summary>
    private int KillByName(string processName)
    {
        var processes = FindMatchingProcesses(processName);
        try
        {
            KillAll(processes, processName);
            return processes.Count;
        }
        finally
        {
            foreach (var process in processes) process.Dispose();
        }
    }

    private static bool DefaultProtectedProcess(Process process)
    {
        if (process.Id == Environment.ProcessId) return true;
        try
        {
            var file = process.MainModule?.FileName;
            var tray = Path.GetFullPath(Path.Combine(AppContext.BaseDirectory, "OSRA.exe"));
            return file is not null && string.Equals(Path.GetFullPath(file), tray, StringComparison.OrdinalIgnoreCase);
        }
        catch (Exception)
        {
            return false;
        }
    }

    private void KillAll(IEnumerable<Process> processes, string processName)
    {
        foreach (var process in processes)
        {
            if (_protectedProcess(process)) continue;
            try
            {
                process.Kill(entireProcessTree: true);
                _log.LogInformation("Killed blocked process {Name} (pid {Pid})", processName, process.Id);
            }
            catch (Exception ex)
            {
                _log.LogWarning(ex, "Could not kill {Name} (pid {Pid})", processName, process.Id);
            }
        }
    }

    private async Task SendAlertAsync(string processName, string category, string title, string body, string? windowTitle)
    {
        if (_lastAlert.TryGetValue(processName, out var last) &&
            DateTime.UtcNow - last < AlertThrottle)
        {
            return; // NOTE: throttle kills to one alert per process per 5 min to avoid alert spam.
        }
        _lastAlert[processName] = DateTime.UtcNow;

        try
        {
            await _api.PostAlert(new AlertDto
            {
                DeviceId = _config.DeviceId,
                ChildId = _config.ChildId,
                Severity = "warning",
                Category = category,
                Title = title,
                Body = body,
                Metadata = new Dictionary<string, object>
                {
                    ["process"] = processName,
                    ["windowTitle"] = windowTitle ?? "",
                },
            });
        }
        catch (Exception ex)
        {
            _log.LogError(ex, "Failed to post {Category} alert for {Name}", category, processName);
        }
    }

    /// <summary>Display label for the live foreground feed: the process name, or 'idle' when none (#29).</summary>
    internal static string ForegroundAppLabel(string? processName) =>
        string.IsNullOrEmpty(processName) ? "idle" : processName;

    private static string? GetForegroundWindowTitle()
    {
        try
        {
            var handle = GetForegroundWindow();
            if (handle == IntPtr.Zero) return null;
            var buffer = new StringBuilder(512);
            return GetWindowText(handle, buffer, buffer.Capacity) > 0 ? buffer.ToString() : null;
        }
        catch (Exception)
        {
            return null;
        }
    }

    [DllImport("user32.dll")]
    private static extern IntPtr GetForegroundWindow();

    [DllImport("user32.dll", CharSet = CharSet.Unicode)]
    private static extern int GetWindowText(IntPtr hWnd, StringBuilder text, int count);
}
