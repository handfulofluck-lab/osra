namespace FamilyShield.Agent.Services;

/// <summary>Uploads buffered URL log and app usage rows every 5 minutes.</summary>
public sealed class TelemetryUploader : BackgroundService
{
    private static readonly TimeSpan UploadInterval = TimeSpan.FromMinutes(5);
    private const int MaxDrainBatchesPerFlush = 8;

    private readonly ILogger<TelemetryUploader> _log;
    private readonly LocalRuleStore _store;
    private readonly ApiClient _api;
    private readonly AgentConfig _config;
    private readonly DesktopCapabilitiesStore? _capabilities;
    private readonly Func<DateTime> _utcClock;
    private readonly TimeZoneInfo _timeZone;

    /// <summary>Creates the uploader.</summary>
    public TelemetryUploader(
        ILogger<TelemetryUploader> log,
        LocalRuleStore store,
        ApiClient api,
        AgentConfig config,
        DesktopCapabilitiesStore? capabilities = null,
        Func<DateTime>? utcClock = null,
        TimeZoneInfo? timeZone = null)
    {
        _log = log;
        _store = store;
        _api = api;
        _config = config;
        _capabilities = capabilities;
        _utcClock = utcClock ?? (() => DateTime.UtcNow);
        _timeZone = timeZone ?? TimeZoneInfo.Local;
    }

    /// <summary>Uploads batches until the worker stops; failures are logged and retried next cycle.</summary>
    protected override async Task ExecuteAsync(CancellationToken stoppingToken)
    {
        using var timer = new PeriodicTimer(UploadInterval);
        try
        {
            while (await timer.WaitForNextTickAsync(stoppingToken))
            {
                try
                {
                    await UploadOnce(stoppingToken);
                }
                catch (Exception ex)
                {
                    _log.LogError(ex, "TelemetryUploader tick failed");
                }
            }
        }
        catch (OperationCanceledException)
        {
            // normal shutdown
        }
    }

    internal async Task UploadOnce(CancellationToken ct)
    {
        var deviceId = _config.DeviceId;
        if (string.IsNullOrEmpty(deviceId))
        {
            _log.LogWarning("DeviceId not configured; skipping telemetry upload");
            return;
        }

        var nowUtc = UsageWindowSplitter.EnsureUtc(_utcClock());
        var childLocalDate = UsageWindowSplitter.FormatLocalDate(nowUtc, _timeZone);
        var batteryPct = BatteryStatus.GetBatteryPercent();
        var capabilities = _capabilities?.Current();

        var batch = _store.GetUnuploadedTelemetry();
        batch.BatteryPct = batteryPct;
        batch.Capabilities = capabilities;
        batch.ChildLocalDate = childLocalDate;

        var sealedWindows = _store.SealOrGetPendingUsageBatch(nowUtc);
        AttachUsageWindows(batch, sealedWindows);
        var allSentWindows = new List<UsageWindowDto>(sealedWindows);

        // Always POST: even with no buffered rows the battery field is the
        // device heartbeat that keeps lastSeen/battery fresh server-side.
        if (!await _api.PostTelemetry(deviceId, batch, ct))
        {
            _log.LogWarning("Telemetry POST not accepted; sealed usage batch and rows stay buffered for the next cycle");
            return;
        }

        // Clear the sealed usage batch immediately after /telemetry 2xx so an /activity failure
        // never re-posts already-committed usage windows; url_log/app_usage stay buffered until
        // /activity also succeeds.
        if (sealedWindows.Count > 0)
        {
            _store.ClearPendingUsageBatch();
        }

        // Drain any remaining >14-window backlog (bounded to MaxDrainBatchesPerFlush total POSTs).
        var drainCount = 1;
        while (drainCount < MaxDrainBatchesPerFlush && _store.HasPendingUsageAccruals())
        {
            var nextWindows = _store.SealOrGetPendingUsageBatch(nowUtc);
            if (nextWindows.Count == 0) break;

            var drainBatch = new TelemetryBatchDto
            {
                BatteryPct = batteryPct,
                Capabilities = capabilities,
                ChildLocalDate = childLocalDate,
            };
            AttachUsageWindows(drainBatch, nextWindows);

            if (!await _api.PostTelemetry(deviceId, drainBatch, ct))
            {
                _log.LogWarning("Telemetry backlog drain POST not accepted; remaining sealed batch stays buffered");
                break;
            }
            _store.ClearPendingUsageBatch();
            allSentWindows.AddRange(nextWindows);
            drainCount++;
        }

        // Feature #4: the same buffered rows are persisted as ActivityEvents for reports.
        // NOTE ordering: url_log rows are marked uploaded only after BOTH posts succeed, so
        // the events derived from them are durably stored first; on an activity failure the
        // rows stay buffered and are re-derived (idempotent createMany) next cycle.
        var events = ActivityEventMapper.FromBatch(batch, allSentWindows);
        if (events.Count > 0 && !await _api.PostActivityEvents(deviceId, new ActivityEventBatchDto { Events = events }, ct))
        {
            _log.LogWarning("Activity POST not accepted; url_log/app_usage rows stay buffered for the next cycle");
            return;
        }

        _store.MarkTelemetryUploaded(batch.UrlLogCursor);
        _log.LogInformation("Uploaded telemetry: {Urls} urls, {Apps} app-usage rows, {Windows} usage windows, {Events} activity events, battery {Battery}%",
            batch.Urls.Count, batch.AppUsage.Count, sealedWindows.Count, events.Count, batch.BatteryPct);
    }

    private static void AttachUsageWindows(TelemetryBatchDto batch, List<UsageWindowDto> windows)
    {
        if (windows.Count == 0) return;

        batch.UsageWindows = windows;
        // Claude #1729 Q3 ruling: dual-send legacy fields matching API TelemetrySchema;
        // #1729-aware APIs ignore legacy fields whenever `usageWindows` is non-empty.
        var total = 0;
        var perApp = new Dictionary<string, int>(StringComparer.OrdinalIgnoreCase);
        foreach (var w in windows)
        {
            total = Math.Min(UsageWindowSplitter.MaxMinutesPerDay, total + Math.Max(0, w.TotalMinutes));
            foreach (var app in w.AppUsage)
            {
                if (app.Minutes <= 0 || string.IsNullOrWhiteSpace(app.PackageId)) continue;
                perApp[app.PackageId] = Math.Min(
                    UsageWindowSplitter.MaxMinutesPerDay,
                    perApp.GetValueOrDefault(app.PackageId) + app.Minutes);
            }
        }
        batch.TotalMinutes = total;
        batch.WireAppUsage = perApp
            .OrderBy(kv => kv.Key, StringComparer.Ordinal)
            .Select(kv => new TelemetryAppUsageDto { PackageId = kv.Key, Minutes = kv.Value })
            .ToList();
    }
}

/// <summary>Maps buffered url_log/app_usage rows to persisted ActivityEvents (Feature #4).</summary>
public static class ActivityEventMapper
{
    /// <summary>Builds the activity batch from a telemetry batch: url events carry {domain, blocked}, app_usage events {app, minutes, localDate}.</summary>
    public static List<ActivityEventDto> FromBatch(
        TelemetryBatchDto batch,
        IReadOnlyList<UsageWindowDto>? allWindows = null)
    {
        var events = new List<ActivityEventDto>();
        foreach (var url in batch.Urls)
        {
            events.Add(new ActivityEventDto
            {
                Ts = url.Ts,
                Type = "url",
                Payload = new Dictionary<string, object> { ["domain"] = url.Host, ["blocked"] = url.Blocked },
            });
        }
        var windows = allWindows is { Count: > 0 } ? allWindows : batch.UsageWindows;
        foreach (var app in batch.AppUsage)
        {
            // #1729 / Claude #1838 ruling 7670635692: stamp /activity app_usage events with the
            // inclusive window start strictly inside app.Day (never the exclusive window end) and
            // include explicit localDate. Prefer the persisted app_usage.started_at so /activity
            // retries after /telemetry 2xx and >14-day backlog drains keep day identity; fall back
            // to matching window StartedAt across all drained batches for pre-upgrade DB rows.
            var ts = !string.IsNullOrEmpty(app.StartedAt) ? app.StartedAt : null;
            if (ts is null && windows is { Count: > 0 })
            {
                var matchingWindow = windows.FirstOrDefault(
                    w => string.Equals(w.ChildLocalDate, app.Day, StringComparison.Ordinal));
                ts = matchingWindow?.StartedAt;
            }
            var payload = new Dictionary<string, object>
            {
                ["app"] = app.Process,
                ["minutes"] = app.Minutes,
            };
            if (!string.IsNullOrEmpty(app.Day))
            {
                payload["localDate"] = app.Day;
            }
            events.Add(new ActivityEventDto
            {
                Ts = ts,
                Type = "app_usage",
                Payload = payload,
            });
        }
        return events;
    }
}

/// <summary>Reads the Windows system battery state (100% when there is no battery, e.g. desktops).</summary>
internal static class BatteryStatus
{
    private const byte NoBattery = 255;

    [System.Runtime.InteropServices.DllImport("kernel32.dll")]
    private static extern bool GetSystemPowerStatus(ref SYSTEM_POWER_STATUS status);

    [System.Runtime.InteropServices.StructLayout(System.Runtime.InteropServices.LayoutKind.Sequential)]
    private struct SYSTEM_POWER_STATUS
    {
        public byte ACLineStatus;
        public byte BatteryFlag;
        public byte BatteryLifePercent;
        public byte Reserved1;
        public int BatteryLifeTime;
        public int BatteryFullLifeTime;
    }

    /// <summary>Returns the current battery percentage, or 100 when the machine has no battery.</summary>
    public static int GetBatteryPercent()
    {
        var status = new SYSTEM_POWER_STATUS();
        if (!GetSystemPowerStatus(ref status)) return 100;
        return status.BatteryLifePercent == NoBattery ? 100 : status.BatteryLifePercent;
    }
}
