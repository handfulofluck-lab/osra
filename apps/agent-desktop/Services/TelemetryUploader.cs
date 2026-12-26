using FamilyShield.Agent.Services.Update;
using System.Text.Json;
using System.Text.Json.Nodes;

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
    private readonly Func<string?> _persistedEnrollmentId;
    private readonly IUpdateReporter? _updates;

    /// <summary>Creates the uploader.</summary>
    public TelemetryUploader(
        ILogger<TelemetryUploader> log,
        LocalRuleStore store,
        ApiClient api,
        AgentConfig config,
        DesktopCapabilitiesStore? capabilities = null,
        Func<DateTime>? utcClock = null,
        TimeZoneInfo? timeZone = null,
        Func<string?>? persistedEnrollmentId = null,
        string? configDir = null,
        IUpdateReporter? updates = null)
    {
        _log = log;
        _store = store;
        _api = api;
        _config = config;
        _capabilities = capabilities;
        _utcClock = utcClock ?? (() => DateTime.UtcNow);
        _timeZone = timeZone ?? TimeZoneInfo.Local;
        var effectiveConfigDir = configDir ?? AppContext.BaseDirectory;
        _persistedEnrollmentId = persistedEnrollmentId ?? (() =>
            EnrollmentStartupGate.ResolvePersistedEnrollmentId(effectiveConfigDir, config.AllowEnvironmentOverrides));
        _updates = updates;
    }

    /// <summary>Uploads batches until the worker stops; failures are logged and retried next cycle.</summary>
    protected override async Task ExecuteAsync(CancellationToken stoppingToken)
    {
        // ADR-0060 (#1686): a freshly updated agent reports at once rather than at the first 5-minute
        // tick. The header already rides the first request that happens, but a quiet device makes none.
        // The whole check sits inside the guard: reading the build name must not take the worker down.
        try
        {
            if (ShouldReportOnStart()) await UploadOnce(stoppingToken);
        }
        catch (OperationCanceledException)
        {
            return;
        }
        catch (Exception ex)
        {
            _log.LogError(ex, "TelemetryUploader start report failed");
        }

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

    /// <summary>
    /// True when this process carries a build the server has not been told about yet: the first start
    /// after pairing, or the first start after an in-place update (ADR-0060, #1686).
    /// </summary>
    internal bool ShouldReportOnStart()
    {
        var running = DesktopClientIdentity.Header;
        return running is not null && !string.Equals(
            _store.LastReportedBuild(_config.LocalEnrollmentId), running, StringComparison.Ordinal);
    }

    internal async Task UploadOnce(CancellationToken ct)
    {
        if (!_store.EnrollmentMatches(_config.LocalEnrollmentId) ||
            !string.Equals(_persistedEnrollmentId(), _config.LocalEnrollmentId, StringComparison.Ordinal))
        {
            _log.LogWarning("Enrollment identity is not committed; skipping telemetry and activity upload");
            return;
        }
        var deviceId = _config.DeviceId;
        if (string.IsNullOrEmpty(deviceId))
        {
            _log.LogWarning("DeviceId not configured; skipping telemetry upload");
            return;
        }

        var nowUtc = UsageWindowSplitter.EnsureUtc(_utcClock());
        var childLocalDate = UsageWindowSplitter.FormatLocalDate(nowUtc, _timeZone);
        var batteryPct = BatteryStatus.GetBatteryPercent();
        var capabilities = WithUpdate(_capabilities?.Current(_store.FilterRunning));

        var batch = _store.GetUnuploadedTelemetry(_config.LocalEnrollmentId);
        batch.BatteryPct = batteryPct;
        batch.Capabilities = capabilities;
        batch.ChildLocalDate = childLocalDate;
        // ADR-0060 decision 7 (#1686): the OS version as this machine reads it now, so the server's copy
        // does not stay at its pairing value after an OS update.
        batch.OsVersion = Environment.OSVersion.VersionString;

        var sealedWindows = _store.SealOrGetPendingUsageBatch(nowUtc, _config.LocalEnrollmentId);
        AttachUsageWindows(batch, sealedWindows);

        // Always POST: even with no buffered rows the battery field is the
        // device heartbeat that keeps lastSeen/battery fresh server-side.
        if (!await _api.PostTelemetry(deviceId, batch, ct))
        {
            _log.LogWarning("Telemetry POST not accepted; sealed usage batch and rows stay buffered for the next cycle");
            return;
        }

        // Clear the sealed usage batch immediately after /telemetry 2xx so an /activity failure
        // never re-posts already-committed usage windows; url_log rows stay buffered until
        // /activity also succeeds.
        if (sealedWindows.Count > 0)
        {
            _store.ClearPendingUsageBatch(_config.LocalEnrollmentId);
        }

        // The server has now seen this build (the header rode the POST). The receipt is optional and
        // runs after the usage acknowledgment, in its own guard: a failure to record it must never
        // leave an accepted batch pending for resend, and must leave the build retryable on the next
        // start (Codex, #1887). Normal usage-store failures are not swallowed — only this write.
        try
        {
            if (DesktopClientIdentity.Header is { } reportedBuild)
                _store.RecordReportedBuild(reportedBuild, _config.LocalEnrollmentId);
        }
        catch (Exception ex)
        {
            _log.LogWarning(ex, "could not record the reported build; the next start retries it");
        }

        // Drain any remaining >14-window backlog (bounded to MaxDrainBatchesPerFlush total POSTs).
        var drainCount = 1;
        while (drainCount < MaxDrainBatchesPerFlush && _store.HasPendingUsageAccruals(_config.LocalEnrollmentId))
        {
            var nextWindows = _store.SealOrGetPendingUsageBatch(nowUtc, _config.LocalEnrollmentId);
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
            _store.ClearPendingUsageBatch(_config.LocalEnrollmentId);
            drainCount++;
        }

        if (sealedWindows.Count > 0 || batch.AppUsage.Count > 0)
        {
            _store.MarkAppUsageUploaded(_config.LocalEnrollmentId);
        }

        // Feature #4 + Claude #1838 ruling 7670910202 + Codex 7672010912: usage minutes live
        // exclusively in dated usageWindows on /telemetry; /activity carries buffered URL events
        // within the 7-day bound (and live foreground heartbeats from ProcessMonitor) only. Sample
        // a fresh clock right before /activity dispatch so a URL that aged past the server bound
        // during a multi-batch telemetry drain is dropped rather than silently redated.
        var activityNowUtc = UsageWindowSplitter.EnsureUtc(_utcClock());
        var events = ActivityEventMapper.FromBatch(batch, activityNowUtc, out var droppedExpiredUrls);
        if (droppedExpiredUrls > 0)
        {
            _log.LogWarning("activity_url_expired_dropped count={DroppedCount}", droppedExpiredUrls);
        }
        if (events.Count > 0 && !await _api.PostActivityEvents(deviceId, new ActivityEventBatchDto { Events = events }, ct))
        {
            _log.LogWarning("Activity POST not accepted; url_log rows stay buffered for the next cycle");
            return;
        }

        _store.MarkTelemetryUploaded(batch.UrlLogCursor, _config.LocalEnrollmentId);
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

    /// <summary>ADR-0060 (#626): the Windows updater's last check rides the normal report, as on Android and the Mac.</summary>
    private JsonElement? WithUpdate(JsonElement? capabilities)
    {
        if (capabilities is not { ValueKind: JsonValueKind.Object } report || _updates?.Report() is not { } update)
            return capabilities;
        try
        {
            if (JsonNode.Parse(report.GetRawText()) is not JsonObject node) return report;
            node["update"] = JsonSerializer.SerializeToNode(update.Json(_updates.ChannelName));
            return JsonSerializer.SerializeToElement(node);
        }
        catch (JsonException)
        {
            return report;
        }
    }
}

/// <summary>Maps buffered url_log rows to persisted ActivityEvents (Feature #4).</summary>
public static class ActivityEventMapper
{
    /// <summary>
    /// Client-side freshness bound matching the API's 7-day `/activity` timestamp floor
    /// (`ACTIVITY_MAX_AGE_MS`), minus a 60-second clock-skew margin so buffered URLs older than
    /// 7 days are explicitly dropped on the client instead of silently redated onto day 7 (#1838).
    /// </summary>
    public static readonly TimeSpan MaxActivityUrlAge =
        TimeSpan.FromDays(7) - TimeSpan.FromSeconds(60);

    /// <summary>
    /// Builds the `/activity` batch from a telemetry batch: URL events carry `{domain, blocked}`.
    /// Per Claude #1838 ruling (7670910202), usage minutes travel exclusively via dated `usageWindows`
    /// on `/telemetry`, so buffered `app_usage` rows are never emitted to `/activity`.
    /// </summary>
    public static List<ActivityEventDto> FromBatch(TelemetryBatchDto batch) =>
        FromBatch(batch, nowUtc: null, out _);

    /// <summary>
    /// Builds the `/activity` batch, dropping URL events older than <see cref="MaxActivityUrlAge"/>
    /// relative to <paramref name="nowUtc"/> when a reference clock is supplied.
    /// </summary>
    public static List<ActivityEventDto> FromBatch(
        TelemetryBatchDto batch,
        DateTime? nowUtc,
        out int droppedExpiredUrls)
    {
        droppedExpiredUrls = 0;
        DateTimeOffset? cutoff = nowUtc is { } now
            ? new DateTimeOffset(UsageWindowSplitter.EnsureUtc(now) - MaxActivityUrlAge)
            : null;
        var events = new List<ActivityEventDto>();
        foreach (var url in batch.Urls)
        {
            if (cutoff is { } minTs &&
                DateTimeOffset.TryParse(
                    url.Ts,
                    System.Globalization.CultureInfo.InvariantCulture,
                    System.Globalization.DateTimeStyles.AssumeUniversal | System.Globalization.DateTimeStyles.AdjustToUniversal,
                    out var parsedTs) &&
                parsedTs < minTs)
            {
                droppedExpiredUrls++;
                continue;
            }
            events.Add(new ActivityEventDto
            {
                Ts = url.Ts,
                Type = "url",
                Payload = new Dictionary<string, object> { ["domain"] = url.Host, ["blocked"] = url.Blocked },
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
