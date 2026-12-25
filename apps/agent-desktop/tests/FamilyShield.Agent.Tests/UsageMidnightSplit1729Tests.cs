using System.Net;
using System.Text.Json;
using FamilyShield.Agent.Services;
using Microsoft.Extensions.Logging;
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
/// - Re-emit buffered app_usage minutes onto /activity -> violates Claude #1838 ruling 7670910202 and lets /activity's 7-day clamp move Nov 29/30 minutes onto Dec 7.
/// - Drop expired >30d rows silently without a counted, content-free log line -> breaks expired-backlog observability.
/// - Forward >7d buffered URLs to /activity -> server clamps 8-day-old URL onto day 7 instead of client dropping with counted log.
/// - Re-upload legacy pre-#1729 app_usage rows on in-place upgrade -> double-counts 10m-acked+2m-new history instead of retiring once while preserving local enforcement.
/// - Reuse pre-drain nowUtc when filtering /activity URLs -> URL aging past 7d during long telemetry drain slips through and gets redated by server.
/// - Leave partial _db assigned when Initialize() throws -> same LocalRuleStore instance skips retrying RetireLegacyPendingAppUsageOnce on next access.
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

        // Claude #1838 ruling 7670910202: usage minutes have one home — dated usageWindows on
        // /telemetry. No app_usage minute events are sent to /activity.
        Assert.Empty(api.ActivityBatches);
    }

    [Fact]
    public async Task ActivityRetryAfterTelemetryAckRetriesUrlsOnlyWithoutSendingAppUsageMinutes()
    {
        // Claude #1838 ruling 7670910202: /telemetry commits usageWindows (Dec 13 = 3m, Dec 14 = 2m);
        // /activity carries URL events only. When /activity fails after /telemetry 2xx, the retry
        // re-posts only the URL event and never emits app_usage minutes or replays usageWindows.
        var uae = CreateFixedOffsetZone("UAE", TimeSpan.FromHours(4));
        var nowUtc = new DateTime(2026, 12, 13, 20, 2, 0, DateTimeKind.Utc); // 00:02 Dec 14 UAE
        using var store = CreateStore(() => nowUtc, uae);
        var acc = new ForegroundActivityAccumulator(store, uae);

        var startUtc = new DateTime(2026, 12, 13, 19, 57, 0, DateTimeKind.Utc);
        for (var sec = 0; sec <= 300; sec += 5)
        {
            acc.AddSample(1, "minecraft", startUtc.AddSeconds(sec));
        }
        store.LogUrl("school.example", "https://school.example/math", null, false);

        var api = new RecordingFakeApi { TelemetryOk = true, ActivityOk = false };
        var uploader = new TelemetryUploader(
            NullLogger<TelemetryUploader>.Instance, store, api,
            new AgentConfig { DeviceId = "dev-win-1" },
            utcClock: () => nowUtc, timeZone: uae);

        // Attempt 1: /telemetry acks usageWindows; /activity fails with URL-only payload.
        await uploader.UploadOnce(CancellationToken.None);
        Assert.Equal(2, Assert.Single(api.TelemetryBatches).UsageWindows!.Count);
        var firstAct = Assert.Single(api.ActivityBatches);
        var firstUrl = Assert.Single(firstAct.Events);
        Assert.Equal("url", firstUrl.Type);
        Assert.Equal("school.example", firstUrl.Payload["domain"]);

        // Attempt 2: clock advances 5m into Dec 14; /activity retries ONLY the URL event.
        nowUtc = new DateTime(2026, 12, 13, 20, 7, 0, DateTimeKind.Utc);
        api.ActivityOk = true;
        await uploader.UploadOnce(CancellationToken.None);

        Assert.Equal(2, api.TelemetryBatches.Count);
        Assert.Null(api.TelemetryBatches[1].UsageWindows);
        Assert.Equal(2, api.ActivityBatches.Count);
        var retryUrl = Assert.Single(api.ActivityBatches[1].Events);
        Assert.Equal("url", retryUrl.Type);
        Assert.Equal("school.example", retryUrl.Payload["domain"]);
    }

    [Fact]
    public async Task OfflineBacklogExceeding14WindowsCrossingMidnightSendsDatedWindowsOnlyAndKeepsLiveUrls()
    {
        // Codex #1838 7670771990 + Claude ruling 7670910202: 16-day Dubai backlog (Nov 29..Dec 12
        // plus Dec 13 23:57..Dec 14 00:02) drains via /telemetry usageWindows (14 + 2) so Nov 29
        // and Nov 30 stay on their exact dates and nothing is clamped onto Dec 7; a live URL event
        // inside 7 days still lands on /activity.
        var uae = CreateFixedOffsetZone("UAE", TimeSpan.FromHours(4));
        var nowUtc = new DateTime(2026, 12, 13, 20, 2, 0, DateTimeKind.Utc); // 00:02 Dec 14 UAE
        using var store = CreateStore(() => nowUtc, uae);

        // 14 older Dubai days: 2026-11-29 (14m), 2026-11-30 (13m), ..., 2026-12-12 (1m).
        for (var d = 14; d >= 1; d--)
        {
            var localDate = new DateTime(2026, 12, 13, 0, 0, 0, DateTimeKind.Unspecified).AddDays(-d);
            var dayStartUtc = new DateTime(localDate.Year, localDate.Month, localDate.Day, 6, 0, 0, DateTimeKind.Utc);
            store.AddAppMinutes("code", d, localDate.ToString("yyyy-MM-dd"), dayStartUtc, dayStartUtc.AddMinutes(d));
        }

        // Cross-midnight Dubai session (23:57 Dec 13 -> 00:02 Dec 14) -> days 15 (3m) and 16 (2m).
        var acc = new ForegroundActivityAccumulator(store, uae);
        var startUtc = new DateTime(2026, 12, 13, 19, 57, 0, DateTimeKind.Utc);
        for (var sec = 0; sec <= 300; sec += 5)
        {
            acc.AddSample(1, "minecraft", startUtc.AddSeconds(sec));
        }

        // Eight-day-old URL visit (outside the 7-day /activity bound) and a fresh URL inside 7 days.
        nowUtc = new DateTime(2026, 12, 5, 20, 2, 0, DateTimeKind.Utc);
        store.LogUrl("eightdaysold.example", "https://eightdaysold.example/old", null, false);
        nowUtc = new DateTime(2026, 12, 13, 20, 1, 0, DateTimeKind.Utc);
        store.LogUrl("library.example", "https://library.example/books", null, false);
        nowUtc = new DateTime(2026, 12, 13, 20, 2, 0, DateTimeKind.Utc); // 00:02 Dec 14 UAE

        var uploaderLog = new CapturingLogger<TelemetryUploader>();
        var api = new RecordingFakeApi { TelemetryOk = true, ActivityOk = true };
        var uploader = new TelemetryUploader(
            uploaderLog, store, api,
            new AgentConfig { DeviceId = "dev-win-1" },
            utcClock: () => nowUtc, timeZone: uae);

        await uploader.UploadOnce(CancellationToken.None);

        Assert.Equal(2, api.TelemetryBatches.Count);
        var batch1 = api.TelemetryBatches[0].UsageWindows!;
        var batch2 = api.TelemetryBatches[1].UsageWindows!;
        Assert.Equal(14, batch1.Count);
        Assert.Equal("2026-11-29", batch1[0].ChildLocalDate);
        Assert.Equal(14, batch1[0].TotalMinutes);
        Assert.Equal("2026-11-30", batch1[1].ChildLocalDate);
        Assert.Equal(13, batch1[1].TotalMinutes);
        Assert.Equal("2026-12-12", batch1[13].ChildLocalDate);
        Assert.Equal(1, batch1[13].TotalMinutes);

        Assert.Equal(2, batch2.Count);
        Assert.Equal("2026-12-13", batch2[0].ChildLocalDate);
        Assert.Equal(3, batch2[0].TotalMinutes);
        Assert.Equal("2026-12-14", batch2[1].ChildLocalDate);
        Assert.Equal(2, batch2[1].TotalMinutes);

        // /activity carries ONLY the fresh URL event with its exact timestamp — the 8-day-old URL
        // is dropped with a counted, content-free log line (never silently redated to day 7), and
        // zero app_usage rows are emitted (nothing added to Dec 7).
        var actBatch = Assert.Single(api.ActivityBatches);
        var urlEvent = Assert.Single(actBatch.Events);
        Assert.Equal("url", urlEvent.Type);
        Assert.Equal("library.example", urlEvent.Payload["domain"]);
        Assert.Equal("2026-12-13T20:01:00.0000000Z", urlEvent.Ts);
        Assert.DoesNotContain(actBatch.Events, e => e.Type == "app_usage");
        Assert.Contains(uploaderLog.Messages, m => m.Contains("activity_url_expired_dropped") && m.Contains("count=1"));
        Assert.All(uploaderLog.Messages, m => Assert.DoesNotContain("eightdaysold.example", m, StringComparison.OrdinalIgnoreCase));
        Assert.Empty(store.GetUnuploadedTelemetry().Urls);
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
        // Codex #1837 7665058132 + Claude #1838 ruling 7670910202: an offline sealed batch or
        // accrual older than 30 days is dropped with a counted, content-free log line (never sent
        // to /activity to be clamped onto another day) so fresh usage advances cleanly.
        var utc = TimeZoneInfo.Utc;
        var dayOld = new DateTime(2026, 11, 1, 10, 0, 0, DateTimeKind.Utc);
        var nowUtc = dayOld.AddMinutes(10);
        var storeLog = new CapturingLogger<LocalRuleStore>();
        var dbPath = Path.Combine(_dir, Guid.NewGuid().ToString("N") + ".db");
        using var store = new LocalRuleStore(storeLog, dbPath, Path.Combine(_dir, "status.json"), () => nowUtc, utc);
        store.Initialize();

        store.AddAppMinutes("oldgame", 5, "2026-11-01", dayOld, dayOld.AddMinutes(5));
        var api = new RecordingFakeApi { TelemetryOk = false, ActivityOk = true };
        var uploader = new TelemetryUploader(
            NullLogger<TelemetryUploader>.Instance, store, api,
            new AgentConfig { DeviceId = "dev-win-1" },
            utcClock: () => nowUtc, timeZone: utc);

        // Seal old batch and fail POST so it stays persisted in pending_usage_batch.
        await uploader.UploadOnce(CancellationToken.None);
        Assert.Single(api.TelemetryBatches[0].UsageWindows!);

        // Also queue an unsealed >30d accrual, then stay offline 31 days and record fresh usage.
        store.AddAppMinutes("ancientapp", 4, "2026-11-01", dayOld.AddMinutes(6), dayOld.AddMinutes(10));
        nowUtc = dayOld.AddDays(31);
        store.AddAppMinutes("freshapp", 7, "2026-12-02", nowUtc.AddMinutes(-7), nowUtc);

        api.TelemetryOk = true;
        await uploader.UploadOnce(CancellationToken.None);

        var recovered = api.TelemetryBatches[1];
        var freshWin = Assert.Single(recovered.UsageWindows!);
        Assert.Equal("2026-12-02", freshWin.ChildLocalDate);
        Assert.Equal(7, freshWin.TotalMinutes);
        Assert.Equal("freshapp", Assert.Single(freshWin.AppUsage).PackageId);

        // Zero app_usage events ever reach /activity; both drops emitted counted, content-free logs.
        Assert.Empty(api.ActivityBatches);
        Assert.Contains(storeLog.Messages, m => m.Contains("usage_window_expired_dropped") && m.Contains("count=1") && m.Contains("source=sealed_batch"));
        Assert.Contains(storeLog.Messages, m => m.Contains("usage_window_expired_dropped") && m.Contains("count=1") && m.Contains("source=accrual_queue"));
        Assert.All(storeLog.Messages, m =>
        {
            Assert.DoesNotContain("oldgame", m, StringComparison.OrdinalIgnoreCase);
            Assert.DoesNotContain("ancientapp", m, StringComparison.OrdinalIgnoreCase);
        });
    }

    [Theory]
    [InlineData("acked_10_then_accrued_2", true)]
    [InlineData("never_uploaded_12", false)]
    public async Task LegacyUpgradeRetiresAmbiguousPendingRowsOncePreservesLocalEnforcementAndUploadsNextWindow(
        string historyKind,
        bool hadPriorAcked10m)
    {
        // Claude #1838 Point 2 ruling (7671866994) + Codex 7671579681: both pre-#1729 histories
        // leave the identical SQLite row (minutes=12, uploaded=0) with no usage_window_accrual.
        // On upgrade: preserve local enforcement (12m), log retired count once without app names,
        // upload nothing historical on first tick, and upload subsequent dated windows normally.
        var uae = CreateFixedOffsetZone("UAE", TimeSpan.FromHours(4));
        var nowUtc = new DateTime(2026, 12, 13, 10, 0, 0, DateTimeKind.Utc); // 14:00 Dec 13 UAE
        var dbPath = Path.Combine(_dir, $"legacy-{historyKind}.db");
        var statusPath = Path.Combine(_dir, $"status-{historyKind}.json");

        using (var conn = new Microsoft.Data.Sqlite.SqliteConnection($"Data Source={dbPath}"))
        {
            conn.Open();
            using var cmd = conn.CreateCommand();
            cmd.CommandText = """
                CREATE TABLE app_usage (
                    day TEXT NOT NULL,
                    process TEXT NOT NULL,
                    minutes INTEGER NOT NULL,
                    uploaded INTEGER NOT NULL DEFAULT 0,
                    PRIMARY KEY (day, process)
                );
                CREATE TABLE agent_state (
                    key TEXT PRIMARY KEY,
                    value TEXT NOT NULL
                );
                """;
            cmd.ExecuteNonQuery();

            if (hadPriorAcked10m)
            {
                // History A: 10m uploaded=1, then +2m accrued -> (12, uploaded=0).
                using var seed = conn.CreateCommand();
                seed.CommandText = """
                    INSERT INTO app_usage (day, process, minutes, uploaded) VALUES ('2026-12-13', 'minecraft', 10, 1);
                    UPDATE app_usage SET minutes = minutes + 2, uploaded = 0 WHERE day = '2026-12-13' AND process = 'minecraft';
                    """;
                seed.ExecuteNonQuery();
            }
            else
            {
                // History B: 12m never uploaded -> (12, uploaded=0).
                using var seed = conn.CreateCommand();
                seed.CommandText = "INSERT INTO app_usage (day, process, minutes, uploaded) VALUES ('2026-12-13', 'minecraft', 12, 0);";
                seed.ExecuteNonQuery();
            }
        }

        var storeLog = new CapturingLogger<LocalRuleStore>();
        using (var store = new LocalRuleStore(storeLog, dbPath, statusPath, () => nowUtc, uae))
        {
            store.Initialize();

            // 1. Local daily enforcement retains all 12 minutes untouched.
            Assert.Equal(12, store.MinutesUsedToday());
            Assert.Equal(12, store.MinutesUsedToday("minecraft"));

            // 2. Retirement logged once with count=1 and zero app names.
            Assert.Single(storeLog.Messages, m => m.Contains("legacy_app_usage_upload_retired") && m.Contains("count=1"));
            Assert.All(storeLog.Messages, m => Assert.DoesNotContain("minecraft", m, StringComparison.OrdinalIgnoreCase));

            // 3. First post-upgrade upload sends heartbeat only — zero ambiguous historical minutes.
            var api = new RecordingFakeApi { TelemetryOk = true, ActivityOk = true };
            var uploader = new TelemetryUploader(
                NullLogger<TelemetryUploader>.Instance, store, api,
                new AgentConfig { DeviceId = "dev-win-1" },
                utcClock: () => nowUtc, timeZone: uae);

            await uploader.UploadOnce(CancellationToken.None);
            var firstTelemetry = Assert.Single(api.TelemetryBatches);
            Assert.Null(firstTelemetry.UsageWindows);
            Assert.Null(firstTelemetry.TotalMinutes);
            Assert.Null(firstTelemetry.WireAppUsage);
            Assert.Empty(api.ActivityBatches);

            // 4. Subsequent post-upgrade dated accrual (4m) updates local enforcement to 16m
            //    and uploads ONLY the fresh 4m dated window on /telemetry.
            var nextStart = new DateTime(2026, 12, 13, 10, 1, 0, DateTimeKind.Utc);
            store.AddAppMinutes("minecraft", 4, "2026-12-13", nextStart, nextStart.AddMinutes(4));
            nowUtc = nextStart.AddMinutes(5);
            Assert.Equal(16, store.MinutesUsedToday("minecraft"));

            await uploader.UploadOnce(CancellationToken.None);
            Assert.Equal(2, api.TelemetryBatches.Count);
            var nextWin = Assert.Single(api.TelemetryBatches[1].UsageWindows!);
            Assert.Equal("2026-12-13", nextWin.ChildLocalDate);
            Assert.Equal(4, nextWin.TotalMinutes);
            Assert.Equal("minecraft", Assert.Single(nextWin.AppUsage).PackageId);
            Assert.Equal(4, Assert.Single(nextWin.AppUsage).Minutes);
            Assert.Empty(api.ActivityBatches);
        }

        // 5. Reopening the store after upgrade must NOT re-emit the one-shot retirement log.
        var restartLog = new CapturingLogger<LocalRuleStore>();
        using (var reopened = new LocalRuleStore(restartLog, dbPath, statusPath, () => nowUtc, uae))
        {
            reopened.Initialize();
            Assert.Equal(16, reopened.MinutesUsedToday("minecraft"));
            Assert.DoesNotContain(restartLog.Messages, m => m.Contains("legacy_app_usage_upload_retired"));
        }
    }

    [Fact]
    public async Task UrlAgingPastBoundDuringTelemetryDrainIsDroppedWithFreshDispatchClock()
    {
        // Codex #1838 7672010912 finding 1: a URL 61s inside the server's 7-day bound at tick start
        // ages past the bound if telemetry + backlog drain takes 75s. Sampling _utcClock() right
        // before /activity dispatch drops the aged URL, preserves the fresh URL's exact timestamp,
        // and advances the URL cursor once /activity returns 2xx.
        var uae = CreateFixedOffsetZone("UAE", TimeSpan.FromHours(4));
        var tickStartUtc = new DateTime(2026, 12, 13, 20, 2, 0, DateTimeKind.Utc);
        var nowUtc = tickStartUtc;
        using var store = CreateStore(() => nowUtc, uae);

        // 15 days of usage so UploadOnce performs 2 telemetry POSTs (initial + 1 backlog drain).
        for (var d = 15; d >= 1; d--)
        {
            var localDate = new DateTime(2026, 12, 13, 0, 0, 0, DateTimeKind.Unspecified).AddDays(-d);
            var dayStartUtc = new DateTime(localDate.Year, localDate.Month, localDate.Day, 6, 0, 0, DateTimeKind.Utc);
            store.AddAppMinutes("code", d, localDate.ToString("yyyy-MM-dd"), dayStartUtc, dayStartUtc.AddMinutes(d));
        }

        // URL 1: 61 seconds inside the 7-day server window (and 1s inside MaxActivityUrlAge = 7d-60s)
        // at tick start -> will be 14s outside the server window after a 75s telemetry drain.
        nowUtc = tickStartUtc - TimeSpan.FromDays(7) + TimeSpan.FromSeconds(61);
        store.LogUrl("agingout.example", "https://agingout.example/edge", null, false);

        // URL 2: fresh URL 1 minute before tick start.
        nowUtc = tickStartUtc.AddMinutes(-1);
        store.LogUrl("fresh.example", "https://fresh.example/ok", null, false);

        nowUtc = tickStartUtc;
        var uploaderLog = new CapturingLogger<TelemetryUploader>();
        var api = new RecordingFakeApi
        {
            TelemetryOk = true,
            ActivityOk = true,
            OnPostTelemetry = () => nowUtc = nowUtc.AddSeconds(40), // 2 POSTs = +80s total drain
        };
        var uploader = new TelemetryUploader(
            uploaderLog, store, api,
            new AgentConfig { DeviceId = "dev-win-1" },
            utcClock: () => nowUtc, timeZone: uae);

        await uploader.UploadOnce(CancellationToken.None);

        Assert.Equal(2, api.TelemetryBatches.Count);
        var actBatch = Assert.Single(api.ActivityBatches);
        var urlEvent = Assert.Single(actBatch.Events);
        Assert.Equal("url", urlEvent.Type);
        Assert.Equal("fresh.example", urlEvent.Payload["domain"]);
        Assert.Equal("2026-12-13T20:01:00.0000000Z", urlEvent.Ts);
        Assert.Contains(uploaderLog.Messages, m => m.Contains("activity_url_expired_dropped") && m.Contains("count=1"));
        Assert.All(uploaderLog.Messages, m => Assert.DoesNotContain("agingout.example", m, StringComparison.OrdinalIgnoreCase));
        Assert.Empty(store.GetUnuploadedTelemetry().Urls);
    }

    [Fact]
    public async Task FailedLegacyMigrationDisposesConnectionAndRetriesCleanlyOnSameStoreInstance()
    {
        // Codex #1838 7672010912 finding 2: if RetireLegacyPendingAppUsageOnce() throws during
        // constructor Initialize(), _db must be disposed and cleared so the next access on the
        // SAME LocalRuleStore instance retries Initialize(), preserves local minutes, and records
        // retirement exactly once.
        var uae = CreateFixedOffsetZone("UAE", TimeSpan.FromHours(4));
        var nowUtc = new DateTime(2026, 12, 13, 10, 0, 0, DateTimeKind.Utc);
        var dbPath = Path.Combine(_dir, "legacy-fail-once.db");
        var statusPath = Path.Combine(_dir, "status-fail-once.json");

        using (var conn = new Microsoft.Data.Sqlite.SqliteConnection($"Data Source={dbPath}"))
        {
            conn.Open();
            using var cmd = conn.CreateCommand();
            cmd.CommandText = """
                CREATE TABLE app_usage (
                    day TEXT NOT NULL,
                    process TEXT NOT NULL,
                    minutes INTEGER NOT NULL,
                    uploaded INTEGER NOT NULL DEFAULT 0,
                    PRIMARY KEY (day, process)
                );
                CREATE TABLE agent_state (
                    key TEXT PRIMARY KEY,
                    value TEXT NOT NULL
                );
                INSERT INTO app_usage (day, process, minutes, uploaded) VALUES ('2026-12-13', 'minecraft', 12, 0);
                CREATE TRIGGER fail_once_retire BEFORE UPDATE ON app_usage
                BEGIN
                    SELECT RAISE(ABORT, 'simulated_migration_failure');
                END;
                """;
            cmd.ExecuteNonQuery();
        }

        // Constructor catches the simulated migration failure and promises lazy retry on first use.
        var storeLog = new CapturingLogger<LocalRuleStore>();
        using var store = new LocalRuleStore(storeLog, dbPath, statusPath, () => nowUtc, uae);
        Assert.DoesNotContain(storeLog.Messages, m => m.Contains("legacy_app_usage_upload_retired"));

        // Clear the transient failure condition, then access the EXACT SAME store instance.
        using (var conn = new Microsoft.Data.Sqlite.SqliteConnection($"Data Source={dbPath}"))
        {
            conn.Open();
            using var cmd = conn.CreateCommand();
            cmd.CommandText = "DROP TRIGGER fail_once_retire;";
            cmd.ExecuteNonQuery();
        }

        Assert.Equal(12, store.MinutesUsedToday("minecraft"));
        Assert.Single(storeLog.Messages, m => m.Contains("legacy_app_usage_upload_retired") && m.Contains("count=1"));
        Assert.All(storeLog.Messages, m => Assert.DoesNotContain("minecraft", m, StringComparison.OrdinalIgnoreCase));
        Assert.Empty(store.GetUnuploadedTelemetry().AppUsage);

        // First upload on the recovered instance sends heartbeat only (no historical usage).
        var api = new RecordingFakeApi { TelemetryOk = true, ActivityOk = true };
        var uploader = new TelemetryUploader(
            NullLogger<TelemetryUploader>.Instance, store, api,
            new AgentConfig { DeviceId = "dev-win-1" },
            utcClock: () => nowUtc, timeZone: uae);
        await uploader.UploadOnce(CancellationToken.None);
        Assert.Null(Assert.Single(api.TelemetryBatches).UsageWindows);
        Assert.Empty(api.ActivityBatches);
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

    private sealed class CapturingLogger<T> : ILogger<T>
    {
        public List<string> Messages { get; } = [];
        public IDisposable? BeginScope<TState>(TState state) where TState : notnull => null;
        public bool IsEnabled(LogLevel logLevel) => true;
        public void Log<TState>(LogLevel logLevel, EventId eventId, TState state, Exception? exception, Func<TState, Exception?, string> formatter)
        {
            Messages.Add(formatter(state, exception));
        }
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
        public Action? OnPostTelemetry { get; set; }
        public List<TelemetryBatchDto> TelemetryBatches { get; } = [];
        public List<ActivityEventBatchDto> ActivityBatches { get; } = [];

        public RecordingFakeApi() : base(new HttpClient(), new AgentConfig()) { }

        internal override Task<bool> PostTelemetry(string deviceId, TelemetryBatchDto payload, CancellationToken ct = default)
        {
            TelemetryBatches.Add(payload);
            OnPostTelemetry?.Invoke();
            return Task.FromResult(TelemetryOk);
        }

        internal override Task<bool> PostActivityEvents(string deviceId, ActivityEventBatchDto batch, CancellationToken ct = default)
        {
            ActivityBatches.Add(batch);
            return Task.FromResult(ActivityOk);
        }
    }
}
