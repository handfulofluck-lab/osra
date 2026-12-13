using System.Net;
using System.Text.Json;
using FamilyShield.Agent.Services;
using Microsoft.Extensions.Logging.Abstractions;
using Xunit;

namespace FamilyShield.Agent.Tests;

/// <summary>
/// #1729 PR 2 (Windows agent-desktop): midnight-split dated usage windows, DST 23h/25h days,
/// midnight sub-minute remainder reset (Q4), exact sealed-batch replay after lost response,
/// >14-window backlog draining, >30-day expired-batch pruning, and API TelemetrySchema wire parity.
///
/// Mutants:
/// - Remove midnight split in ForegroundActivityAccumulator -> cross-midnight usage lands on day 2.
/// - Carry sub-minute remainder across midnight -> 55s before midnight + 10s after midnight credits 1m.
/// - Rebuild windowId with new "now" on retry -> retry changes windowId/endedAt instead of exact replay.
/// - Clear pending_usage_batch before 2xx -> failed telemetry POST loses the sealed batch.
/// - Omit >30d expired batch pruning -> stale offline batch wedges newer eligible windows.
/// - Serialize raw UrlLogEntryDto / AppUsageEntryDto on /telemetry -> breaks API TelemetrySchema check.
/// </summary>
public sealed class UsageMidnightSplit1729Tests : IDisposable
{
    private readonly string _dir;

    public UsageMidnightSplit1729Tests()
    {
        _dir = Path.Combine(Path.GetTempPath(), "osra-usage-1729-tests", Guid.NewGuid().ToString("N"));
        Directory.CreateDirectory(_dir);
    }

    public void Dispose()
    {
        try { Directory.Delete(_dir, recursive: true); } catch (Exception) { }
    }

    private LocalRuleStore CreateStore(Func<DateTime> clock, TimeZoneInfo tz)
    {
        var dbPath = Path.Combine(_dir, Guid.NewGuid().ToString("N") + ".db");
        var statusPath = Path.Combine(_dir, "status.json");
        var store = new LocalRuleStore(NullLogger<LocalRuleStore>.Instance, dbPath, statusPath, clock, tz);
        store.Initialize();
        return store;
    }

    private static TimeZoneInfo CreateFixedOffsetZone(string id, TimeSpan offset) =>
        TimeZoneInfo.CreateCustomTimeZone(id, offset, id, id);

    private static TimeZoneInfo CreateUsEasternDstZone()
    {
        // Standard UTC-5, DST UTC-4: 2nd Sunday of March 02:00 -> 1st Sunday of November 02:00.
        var rule = TimeZoneInfo.AdjustmentRule.CreateAdjustmentRule(
            new DateTime(2007, 1, 1),
            DateTime.MaxValue.Date,
            TimeSpan.FromHours(1),
            TimeZoneInfo.TransitionTime.CreateFloatingDateRule(new DateTime(1, 1, 1, 2, 0, 0), 3, 2, DayOfWeek.Sunday),
            TimeZoneInfo.TransitionTime.CreateFloatingDateRule(new DateTime(1, 1, 1, 2, 0, 0), 11, 1, DayOfWeek.Sunday));
        return TimeZoneInfo.CreateCustomTimeZone(
            "TestUsEastern",
            TimeSpan.FromHours(-5),
            "Test US Eastern",
            "Test EST",
            "Test EDT",
            [rule]);
    }

    [Fact]
    public async Task ForegroundSessionAcrossLocalMidnightSplitsIntoTwoDatedWindows()
    {
        // UAE UTC+4: 2026-12-13 23:57:00..2026-12-14 00:02:00 local == 2026-12-13 19:57:00Z..20:02:00Z.
        var uae = CreateFixedOffsetZone("UAE", TimeSpan.FromHours(4));
        var nowUtc = new DateTime(2026, 12, 13, 20, 2, 0, DateTimeKind.Utc);
        using var store = CreateStore(() => nowUtc, uae);
        var acc = new ForegroundActivityAccumulator(store, uae);

        var startUtc = new DateTime(2026, 12, 13, 19, 57, 0, DateTimeKind.Utc);
        for (var sec = 0; sec <= 300; sec += 5)
        {
            acc.AddSample(1, "minecraft", startUtc.AddSeconds(sec));
        }

        var api = new RecordingFakeApi { TelemetryOk = true, ActivityOk = true };
        var uploader = new TelemetryUploader(
            NullLogger<TelemetryUploader>.Instance, store, api,
            new AgentConfig { DeviceId = "dev-win-1" },
            utcClock: () => nowUtc, timeZone: uae);

        await uploader.UploadOnce(CancellationToken.None);

        var sent = Assert.Single(api.TelemetryBatches);
        Assert.Equal("2026-12-14", sent.ChildLocalDate);
        Assert.NotNull(sent.UsageWindows);
        Assert.Equal(2, sent.UsageWindows!.Count);

        var day1 = sent.UsageWindows[0];
        Assert.Equal("2026-12-13", day1.ChildLocalDate);
        Assert.Equal(3, day1.TotalMinutes);
        Assert.Equal("2026-12-13T19:57:00.000Z", day1.StartedAt);
        Assert.Equal("2026-12-13T20:00:00.000Z", day1.EndedAt);
        Assert.Equal("minecraft", Assert.Single(day1.AppUsage).PackageId);
        Assert.Equal(3, Assert.Single(day1.AppUsage).Minutes);

        var day2 = sent.UsageWindows[1];
        Assert.Equal("2026-12-14", day2.ChildLocalDate);
        Assert.Equal(2, day2.TotalMinutes);
        Assert.Equal("2026-12-13T20:00:00.000Z", day2.StartedAt);
        Assert.Equal("2026-12-13T20:02:00.000Z", day2.EndedAt);
        Assert.Equal("minecraft", Assert.Single(day2.AppUsage).PackageId);
        Assert.Equal(2, Assert.Single(day2.AppUsage).Minutes);

        // Prior-day /activity app_usage event must carry Day 1's window end timestamp so it never
        // lands in Day 2's activityMinutes bucket.
        var actBatch = Assert.Single(api.ActivityBatches);
        var day1Event = actBatch.Events.Single(e => e.Type == "app_usage" && (int)e.Payload["minutes"] == 3);
        Assert.Equal("2026-12-13T20:00:00.000Z", day1Event.Ts);
    }

    [Fact]
    public void SubMinuteRemainderResetsAtChildLocalMidnight()
    {
        // Claude #1729 Q4 ruling: 55s before midnight + 10s after midnight = 0 whole minutes.
        var uae = CreateFixedOffsetZone("UAE", TimeSpan.FromHours(4));
        var nowUtc = new DateTime(2026, 12, 13, 20, 0, 10, DateTimeKind.Utc);
        using var store = CreateStore(() => nowUtc, uae);
        var acc = new ForegroundActivityAccumulator(store, uae);

        var startUtc = new DateTime(2026, 12, 13, 19, 59, 5, DateTimeKind.Utc); // 23:59:05 UAE
        for (var sec = 0; sec <= 65; sec += 5) // ends 00:00:10 UAE
        {
            acc.AddSample(1, "chrome", startUtc.AddSeconds(sec));
        }

        Assert.Empty(store.SealOrGetPendingUsageBatch(nowUtc));
        Assert.Empty(store.GetUnuploadedTelemetry().AppUsage);
    }

    [Fact]
    public void DstSpringForward23hAndFallBack25hMidnightBoundariesAreExact()
    {
        var eastern = CreateUsEasternDstZone();

        // Spring-forward day in US Eastern: 2026-03-08 has 23 hours (05:00Z -> next midnight 04:00Z on Mar 9).
        var springStart = new DateTime(2026, 3, 8, 5, 0, 0, DateTimeKind.Utc);
        var springNextMidnight = UsageWindowSplitter.NextLocalMidnightUtc(springStart, eastern);
        Assert.Equal(TimeSpan.FromHours(23), springNextMidnight - springStart);
        Assert.Equal(new DateTime(2026, 3, 9, 4, 0, 0, DateTimeKind.Utc), springNextMidnight);

        // Fall-back day in US Eastern: 2026-11-01 has 25 hours (04:00Z -> next midnight 05:00Z on Nov 2).
        var fallStart = new DateTime(2026, 11, 1, 4, 0, 0, DateTimeKind.Utc);
        var fallNextMidnight = UsageWindowSplitter.NextLocalMidnightUtc(fallStart, eastern);
        Assert.Equal(TimeSpan.FromHours(25), fallNextMidnight - fallStart);
        Assert.Equal(new DateTime(2026, 11, 2, 5, 0, 0, DateTimeKind.Utc), fallNextMidnight);
    }

    [Fact]
    public async Task LostTelemetryResponseReplaysExactSealedBatchWithNewNowAndClearsOnlyAfter2xx()
    {
        // Claude #1729 ruling + Codex #1837 transport control:
        // failed POST (e.g. 503 or dropped response) must retain and replay the exact sealed
        // windowId/startedAt/endedAt even when "now" advances and newer usage accrues.
        var uae = CreateFixedOffsetZone("UAE", TimeSpan.FromHours(4));
        var nowUtc = new DateTime(2026, 12, 13, 10, 5, 0, DateTimeKind.Utc);
        using var store = CreateStore(() => nowUtc, uae);

        store.AddAppMinutes(
            "roblox", 4, "2026-12-13",
            new DateTime(2026, 12, 13, 10, 0, 0, DateTimeKind.Utc),
            new DateTime(2026, 12, 13, 10, 4, 0, DateTimeKind.Utc));

        var api = new RecordingFakeApi { TelemetryOk = false, ActivityOk = true };
        var uploader = new TelemetryUploader(
            NullLogger<TelemetryUploader>.Instance, store, api,
            new AgentConfig { DeviceId = "dev-win-1" },
            utcClock: () => nowUtc, timeZone: uae);

        // Attempt 1 fails (e.g. server 503 / dropped response).
        await uploader.UploadOnce(CancellationToken.None);
        var attempt1 = Assert.Single(api.TelemetryBatches);
        var win1 = Assert.Single(attempt1.UsageWindows!);

        // Clock advances 5 minutes AND fresh usage accrues while attempt 1 is pending retry.
        nowUtc = new DateTime(2026, 12, 13, 10, 10, 0, DateTimeKind.Utc);
        store.AddAppMinutes(
            "chrome", 3, "2026-12-13",
            new DateTime(2026, 12, 13, 10, 5, 0, DateTimeKind.Utc),
            new DateTime(2026, 12, 13, 10, 8, 0, DateTimeKind.Utc));

        // Attempt 2 recovers (2xx): MUST resend the EXACT sealed window from attempt 1 first,
        // then drain the newer eligible window as a strictly non-overlapping second batch.
        api.TelemetryOk = true;
        await uploader.UploadOnce(CancellationToken.None);

        Assert.Equal(3, api.TelemetryBatches.Count);
        var replayWin = Assert.Single(api.TelemetryBatches[1].UsageWindows!);
        Assert.Equal(win1.WindowId, replayWin.WindowId);
        Assert.Equal(win1.StartedAt, replayWin.StartedAt);
        Assert.Equal(win1.EndedAt, replayWin.EndedAt);
        Assert.Equal(win1.TotalMinutes, replayWin.TotalMinutes);
        Assert.Equal("roblox", Assert.Single(replayWin.AppUsage).PackageId);

        var nextWin = Assert.Single(api.TelemetryBatches[2].UsageWindows!);
        Assert.NotEqual(win1.WindowId, nextWin.WindowId);
        Assert.Equal("chrome", Assert.Single(nextWin.AppUsage).PackageId);
        Assert.Equal(3, nextWin.TotalMinutes);
        Assert.True(
            DateTimeOffset.Parse(nextWin.StartedAt) >= DateTimeOffset.Parse(win1.EndedAt),
            "Subsequent sealed window must not overlap the previously sealed window");

        // Attempt 3 has nothing pending -> heartbeat only, no usageWindows.
        await uploader.UploadOnce(CancellationToken.None);
        Assert.Null(api.TelemetryBatches[3].UsageWindows);
    }

    [Fact]
    public async Task BacklogExceeding14WindowsDrainsInOrderWithoutDroppingAnyDay()
    {
        var utc = TimeZoneInfo.Utc;
        var nowUtc = new DateTime(2026, 12, 20, 12, 0, 0, DateTimeKind.Utc);
        using var store = CreateStore(() => nowUtc, utc);

        // 16 distinct local days inside the 30-day window -> must seal 14 then 2.
        for (var i = 16; i >= 1; i--)
        {
            var dayStart = nowUtc.Date.AddDays(-i).AddHours(10);
            store.AddAppMinutes("code", i, dayStart.ToString("yyyy-MM-dd"), dayStart, dayStart.AddMinutes(i));
        }

        var api = new RecordingFakeApi { TelemetryOk = true, ActivityOk = true };
        var uploader = new TelemetryUploader(
            NullLogger<TelemetryUploader>.Instance, store, api,
            new AgentConfig { DeviceId = "dev-win-1" },
            utcClock: () => nowUtc, timeZone: utc);

        await uploader.UploadOnce(CancellationToken.None);

        Assert.Equal(2, api.TelemetryBatches.Count);
        Assert.Equal(14, api.TelemetryBatches[0].UsageWindows!.Count);
        Assert.Equal(2, api.TelemetryBatches[1].UsageWindows!.Count);
        Assert.False(store.HasPendingUsageAccruals());
    }

    [Fact]
    public async Task ExpiredSealedBatchOlderThan30DaysIsPrunedSoFreshUsageAdvances()
    {
        // Codex #1837 7665058132: an offline sealed batch older than 30 days must never wedge
        // newer eligible usage behind repeated 400 stale_window_timestamp rejections.
        var utc = TimeZoneInfo.Utc;
        var dayOld = new DateTime(2026, 11, 1, 10, 0, 0, DateTimeKind.Utc);
        var nowUtc = dayOld.AddMinutes(10);
        using var store = CreateStore(() => nowUtc, utc);

        store.AddAppMinutes("oldgame", 5, "2026-11-01", dayOld, dayOld.AddMinutes(5));
        var api = new RecordingFakeApi { TelemetryOk = false, ActivityOk = true };
        var uploader = new TelemetryUploader(
            NullLogger<TelemetryUploader>.Instance, store, api,
            new AgentConfig { DeviceId = "dev-win-1" },
            utcClock: () => nowUtc, timeZone: utc);

        // Seal old batch and fail POST so it stays persisted in pending_usage_batch.
        await uploader.UploadOnce(CancellationToken.None);
        Assert.Single(api.TelemetryBatches[0].UsageWindows!);

        // Device stays offline for 31 days, then records fresh usage on 2026-12-02.
        nowUtc = dayOld.AddDays(31);
        store.AddAppMinutes("freshapp", 7, "2026-12-02", nowUtc.AddMinutes(-7), nowUtc);

        api.TelemetryOk = true;
        await uploader.UploadOnce(CancellationToken.None);

        var recovered = api.TelemetryBatches[1];
        var freshWin = Assert.Single(recovered.UsageWindows!);
        Assert.Equal("2026-12-02", freshWin.ChildLocalDate);
        Assert.Equal(7, freshWin.TotalMinutes);
        Assert.Equal("freshapp", Assert.Single(freshWin.AppUsage).PackageId);
    }

    [Fact]
    public async Task PostTelemetrySerializesApiSchemaConformantJsonWithoutRawUrlsOrLegacyProcessShape()
    {
        var handler = new RecordingHttpHandler();
        var client = new ApiClient(
            new HttpClient(handler) { BaseAddress = new Uri("http://localhost:3000") },
            new AgentConfig());

        var batch = new TelemetryBatchDto
        {
            BatteryPct = 88,
            ChildLocalDate = "2026-12-13",
            TotalMinutes = 5,
            WireAppUsage = [new TelemetryAppUsageDto { PackageId = "minecraft", Minutes = 5 }],
            UsageWindows =
            [
                new UsageWindowDto
                {
                    WindowId = "windows:1797191820000-1797192000000",
                    StartedAt = "2026-12-13T19:57:00.000Z",
                    EndedAt = "2026-12-13T20:00:00.000Z",
                    ChildLocalDate = "2026-12-13",
                    TotalMinutes = 5,
                    AppUsage = [new TelemetryAppUsageDto { PackageId = "minecraft", Minutes = 5 }],
                },
            ],
            // Local buffers for /activity must NOT leak onto /telemetry JSON.
            Urls = [new UrlLogEntryDto { Ts = "2026-12-13T19:58:00.000Z", Host = "example.com", Url = "https://example.com/", Blocked = false }],
            AppUsage = [new AppUsageEntryDto { Day = "2026-12-13", Process = "minecraft", Minutes = 5 }],
        };

        Assert.True(await client.PostTelemetry("dev-win-1", batch));

        using var doc = JsonDocument.Parse(handler.LastBody!);
        var root = doc.RootElement;
        Assert.False(root.TryGetProperty("urls", out _), "Raw UrlLogEntryDto list must not be sent on /telemetry");
        Assert.Equal("2026-12-13", root.GetProperty("childLocalDate").GetString());
        Assert.Equal(88, root.GetProperty("batteryPct").GetInt32());
        Assert.Equal(5, root.GetProperty("totalMinutes").GetInt32());

        var legacyApp = Assert.Single(root.GetProperty("appUsage").EnumerateArray().ToList());
        Assert.Equal("minecraft", legacyApp.GetProperty("packageId").GetString());
        Assert.Equal(5, legacyApp.GetProperty("minutes").GetInt32());
        Assert.False(legacyApp.TryGetProperty("process", out _));

        var win = Assert.Single(root.GetProperty("usageWindows").EnumerateArray().ToList());
        Assert.Equal("windows:1797191820000-1797192000000", win.GetProperty("windowId").GetString());
        Assert.Equal("2026-12-13T19:57:00.000Z", win.GetProperty("startedAt").GetString());
        Assert.Equal("2026-12-13T20:00:00.000Z", win.GetProperty("endedAt").GetString());
        Assert.Equal("2026-12-13", win.GetProperty("childLocalDate").GetString());
        Assert.Equal(5, win.GetProperty("totalMinutes").GetInt32());
        var winApp = Assert.Single(win.GetProperty("appUsage").EnumerateArray().ToList());
        Assert.Equal("minecraft", winApp.GetProperty("packageId").GetString());
        Assert.Equal(5, winApp.GetProperty("minutes").GetInt32());
    }

    private sealed class RecordingHttpHandler : HttpMessageHandler
    {
        public string? LastBody { get; private set; }

        protected override async Task<HttpResponseMessage> SendAsync(HttpRequestMessage request, CancellationToken cancellationToken)
        {
            LastBody = request.Content is null ? null : await request.Content.ReadAsStringAsync(cancellationToken);
            return new HttpResponseMessage(HttpStatusCode.Accepted);
        }
    }

    private sealed class RecordingFakeApi : ApiClient
    {
        public bool TelemetryOk { get; set; } = true;
        public bool ActivityOk { get; set; } = true;
        public List<TelemetryBatchDto> TelemetryBatches { get; } = [];
        public List<ActivityEventBatchDto> ActivityBatches { get; } = [];

        public RecordingFakeApi() : base(new HttpClient(), new AgentConfig()) { }

        internal override Task<bool> PostTelemetry(string deviceId, TelemetryBatchDto payload, CancellationToken ct = default)
        {
            TelemetryBatches.Add(payload);
            return Task.FromResult(TelemetryOk);
        }

        internal override Task<bool> PostActivityEvents(string deviceId, ActivityEventBatchDto batch, CancellationToken ct = default)
        {
            ActivityBatches.Add(batch);
            return Task.FromResult(ActivityOk);
        }
    }
}
