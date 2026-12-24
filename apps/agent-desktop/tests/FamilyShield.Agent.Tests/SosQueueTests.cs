using System.Text.Json;
using FamilyShield.Agent.Services;
using Microsoft.Extensions.Logging;
using Xunit;

namespace FamilyShield.Agent.Tests;

/// <summary>
/// #2032 / #1507: the waiting-SOS queue: stable dedupe key, persistence before the first attempt, bounded
/// backoff and 24-hour give-up, the 60-second throttle for new presses vs a waiting SOS's own retries,
/// a second press while one is waiting, waitedMs only while certain, restart with the same key.
/// </summary>
public sealed class SosQueueTests
{
    private const string DeviceId = "dev-1";
    private const string ChildId = "child-1";
    private static readonly AgentConfig Config = new() { DeviceId = DeviceId, ChildId = ChildId };
    private static readonly JsonSerializerOptions Web = new(JsonSerializerDefaults.Web);

    private sealed class Harness
    {
        public long Wall = 1_700_000_000_000;
        public long Tick = 50_000;
        public List<AlertDto> Posts { get; } = new();
        public Queue<SosPostResult> Results { get; } = new();
        public MemoryStore Store { get; } = new();
        public RecordingLogger Log { get; } = new();
        public SosQueue Queue { get; }
        public double Jitter { get; set; }

        public Harness(ISosPendingStore? store = null)
        {
            Queue = new SosQueue(store ?? Store, Post, () => Wall, () => Tick, () => Jitter, Log);
        }

        public bool FailAll { get; set; }

        private Task<SosPostResult> Post(AlertDto alert, CancellationToken ct)
        {
            Posts.Add(alert);
            if (FailAll) return Task.FromResult(SosPostResult.NoAnswer);
            return Task.FromResult(Results.Count > 0 ? Results.Dequeue() : new SosPostResult(201));
        }

        public SosTapInput TapAt(long wall, long tick, SosFix? fix = null) => new(wall, tick, fix);

        public JsonElement LastPostJson() => JsonSerializer.SerializeToElement(Posts[^1], Web);
    }

    private static SosFix FixAt(long wallMs, double ageSeconds = 5) =>
        new(25.2769, 55.2962, 12.5, DateTimeOffset.FromUnixTimeMilliseconds(wallMs - (long)(ageSeconds * 1000)));

    [Fact]
    public async Task OnlineTapPostsOnceWithTheDedupeKeyThePressTimeAndTheFiveLocationKeys()
    {
        var h = new Harness();
        var fix = FixAt(h.Wall, 5);
        var reply = await h.Queue.TapAsync(Config, h.TapAt(h.Wall, h.Tick, fix));

        Assert.Equal(SosOutcome.sent, reply.Outcome);
        Assert.False(h.Queue.HasPending);
        Assert.Single(h.Posts);
        var json = h.LastPostJson();
        Assert.Equal("sos", json.GetProperty("category").GetString());
        var metadata = json.GetProperty("metadata");
        Assert.Equal(DeviceId, metadata.GetProperty("deviceId").GetString());
        Assert.Equal(fix.Lat, metadata.GetProperty("lat").GetDouble(), 10);
        Assert.Equal(fix.Lng, metadata.GetProperty("lng").GetDouble(), 10);
        Assert.Equal(12.5, metadata.GetProperty("accuracyM").GetDouble(), 6);
        Assert.Equal(5, metadata.GetProperty("ageSeconds").GetInt64());
        Assert.Equal(DateTimeOffset.FromUnixTimeMilliseconds(h.Wall - 5000).UtcDateTime.ToString("yyyy-MM-dd'T'HH:mm:ss.fff'Z'"),
            metadata.GetProperty("takenAt").GetString());
        Assert.Equal(DateTimeOffset.FromUnixTimeMilliseconds(h.Wall).UtcDateTime.ToString("yyyy-MM-dd'T'HH:mm:ss.fff'Z'"),
            metadata.GetProperty("tappedAt").GetString());
        Assert.Equal("0", metadata.GetProperty("waitedMs").GetString());
        Assert.Equal($"sos:{DeviceId}:{h.Wall}", json.GetProperty("dedupeKey").GetString());
    }

    [Fact]
    public async Task OfflineTapWaitsInTheStoreAndItsRetryCarriesTheSameKeyAndTheWait()
    {
        var h = new Harness();
        h.Results.Enqueue(SosPostResult.NoAnswer);
        var fix = FixAt(h.Wall, 5);
        var reply = await h.Queue.TapAsync(Config, h.TapAt(h.Wall, h.Tick, fix));

        Assert.Equal(SosOutcome.queued, reply.Outcome);
        Assert.True(reply.Offline);
        Assert.True(h.Queue.HasPending);
        Assert.Single(h.Store.Records);
        Assert.Single(h.Posts);
        Assert.Equal($"sos:{DeviceId}:{h.Wall}", h.Posts[0].DedupeKey);

        h.Wall += 2_500;
        h.Tick += 2_500;
        Assert.Equal(1, (await h.Queue.ProcessDueAsync()).Delivered);

        Assert.Equal(2, h.Posts.Count);
        Assert.Equal(h.Posts[0].DedupeKey, h.Posts[1].DedupeKey);
        var metadata = h.LastPostJson().GetProperty("metadata");
        Assert.Equal("2500", metadata.GetProperty("waitedMs").GetString());
        Assert.Equal(5, metadata.GetProperty("ageSeconds").GetInt64()); // the fix from the tap is not aged again
        Assert.Equal(fix.Lat, metadata.GetProperty("lat").GetDouble(), 10);
        Assert.False(h.Queue.HasPending);
        Assert.Empty(h.Store.Records);
    }

    [Theory]
    [InlineData(408)]
    [InlineData(429)]
    [InlineData(401)]
    [InlineData(403)]
    [InlineData(500)]
    [InlineData(503)]
    public async Task RetryableAnswersKeepTheSosWaiting(int status)
    {
        var h = new Harness();
        h.Results.Enqueue(new SosPostResult(status));
        var reply = await h.Queue.TapAsync(Config, h.TapAt(h.Wall, h.Tick));
        Assert.Equal(SosOutcome.queued, reply.Outcome);
        Assert.False(reply.Offline);
        Assert.True(h.Queue.HasPending);
    }

    [Theory]
    [InlineData(400)]
    [InlineData(404)]
    [InlineData(409)]
    [InlineData(422)]
    public async Task TerminalRefusalIsReportedAtOnceAndLeavesNothingWaiting(int status)
    {
        var h = new Harness();
        h.Results.Enqueue(new SosPostResult(status));
        var reply = await h.Queue.TapAsync(Config, h.TapAt(h.Wall, h.Tick));
        Assert.Equal(SosOutcome.refused, reply.Outcome);
        Assert.False(h.Queue.HasPending);
        Assert.Empty(h.Store.Records);
        Assert.Single(h.Posts);
    }

    [Fact]
    public async Task RetryGapsFollowThePolicyAndTheSosIsGivenUpAfterTwentyFourHours()
    {
        var h = new Harness { FailAll = true };
        long tapWall = h.Wall, tapTick = h.Tick;
        var reply = await h.Queue.TapAsync(Config, h.TapAt(tapWall, tapTick));
        Assert.Equal(SosOutcome.queued, reply.Outcome);
        Assert.Equal(tapTick + 2_000, h.Queue.NextDueTickMs);

        long[] expectedGaps = [4_000, 10_000, 20_000, 40_000, 60_000, 60_000];
        foreach (var gap in expectedGaps)
        {
            var due = h.Queue.NextDueTickMs!.Value;
            h.Tick = due;
            h.Wall = tapWall + (due - tapTick);
            await h.Queue.ProcessDueAsync();
            Assert.Equal(due + gap, h.Queue.NextDueTickMs);
        }

        // After 30 minutes since the tap the gaps widen to 5 minutes.
        h.Wall = tapWall + 31 * 60_000;
        h.Tick = tapTick + 31 * 60_000;
        await h.Queue.ProcessDueAsync();
        Assert.Equal(h.Tick + 5 * 60_000, h.Queue.NextDueTickMs);

        // At 24 hours the SOS is given up and nothing stays behind.
        h.Wall = tapWall + 24L * 60 * 60 * 1000;
        h.Tick = tapTick + 24L * 60 * 60 * 1000;
        var done = await h.Queue.ProcessDueAsync();
        Assert.Equal(0, done.Delivered);
        Assert.Equal(1, done.Expired);
        Assert.False(h.Queue.HasPending);
        Assert.Empty(h.Store.Records);
        Assert.Null(h.Queue.NextDueTickMs);
    }

    [Fact]
    public async Task SecondPressAfterAConfirmedAlertInsideSixtySecondsIsNotANewAlert()
    {
        var h = new Harness();
        await h.Queue.TapAsync(Config, h.TapAt(h.Wall, h.Tick));
        h.Wall += 30_000; h.Tick += 30_000;
        var duplicate = await h.Queue.TapAsync(Config, h.TapAt(h.Wall, h.Tick));
        Assert.Equal(SosOutcome.sent, duplicate.Outcome);
        Assert.Single(h.Posts);

        h.Wall += 30_000; h.Tick += 30_000;
        await h.Queue.TapAsync(Config, h.TapAt(h.Wall, h.Tick));
        Assert.Equal(2, h.Posts.Count);
    }

    [Fact]
    public async Task NewPressWhileWaitingBecomesASecondAlertAfterSixtySecondsNeverReplacingTheFirst()
    {
        var h = new Harness { FailAll = true };
        await h.Queue.TapAsync(Config, h.TapAt(h.Wall, h.Tick));
        long firstWall = h.Wall;
        long firstTick = h.Tick;
        string firstKey = h.Posts[0].DedupeKey!;

        h.Wall += 10_000; h.Tick += 10_000;
        var second = await h.Queue.TapAsync(Config, h.TapAt(h.Wall, h.Tick));
        Assert.Equal(SosOutcome.queued, second.Outcome);
        Assert.Single(h.Posts); // not posted now
        Assert.Equal(2, h.Queue.Snapshot().Count);
        var records = h.Queue.Snapshot();
        Assert.Equal(firstKey, records[0].DedupeKey);
        Assert.NotEqual(firstKey, records[1].DedupeKey);
        Assert.Equal(firstTick + 60_000, records[1].NextAttemptTickMs);

        // At the 60-second mark the second alert goes out with its own key while the first is still kept.
        h.Wall = firstWall + 60_000;
        h.Tick = firstTick + 60_000;
        await h.Queue.ProcessDueAsync();
        Assert.Contains(h.Posts, p => p.DedupeKey == records[1].DedupeKey);
        Assert.True(h.Queue.HasPending);
        Assert.Contains(h.Queue.Snapshot(), r => r.DedupeKey == firstKey);
    }

    [Fact]
    public async Task RestartResendsTheSameAlertWithTheSameKeyAndOmitsWaitedMsWhenTheBootChanged()
    {
        var h = new Harness();
        h.Results.Enqueue(SosPostResult.NoAnswer);
        await h.Queue.TapAsync(Config, h.TapAt(h.Wall, h.Tick, FixAt(h.Wall)));
        Assert.Single(h.Store.Records);

        // The computer restarted: the boot clock starts again low, the wall clock moved on.
        var restarted = new Harness(h.Store) { Wall = h.Wall + 60_000, Tick = 3_000 };
        Assert.Equal(1, (await restarted.Queue.ProcessDueAsync()).Delivered);
        Assert.Single(restarted.Posts);
        var json = restarted.LastPostJson();
        Assert.Equal($"sos:{DeviceId}:{h.Wall}", json.GetProperty("dedupeKey").GetString());
        var metadata = json.GetProperty("metadata");
        Assert.False(metadata.TryGetProperty("waitedMs", out _));
        Assert.Equal(25.2769, metadata.GetProperty("lat").GetDouble(), 10);
        Assert.False(restarted.Queue.HasPending);
        Assert.Empty(h.Store.Records);
    }

    [Fact]
    public async Task ServiceRestartInsideOneBootStillKnowsTheWait()
    {
        var h = new Harness();
        h.Results.Enqueue(SosPostResult.NoAnswer);
        await h.Queue.TapAsync(Config, h.TapAt(h.Wall, h.Tick));

        var again = new Harness(h.Store) { Wall = h.Wall + 45_000, Tick = h.Tick + 45_000 };
        Assert.Equal(1, (await again.Queue.ProcessDueAsync()).Delivered);
        var metadata = again.LastPostJson().GetProperty("metadata");
        Assert.Equal("45000", metadata.GetProperty("waitedMs").GetString());
    }

    [Fact]
    public async Task AClockSetBackwardsCountsAsFreshNeverAsExpired()
    {
        var h = new Harness { FailAll = true };
        long tapWall = h.Wall, tapTick = h.Tick;
        await h.Queue.TapAsync(Config, h.TapAt(tapWall, tapTick));
        // The wall clock jumps two hours back while the SOS is ten minutes old on the boot clock:
        // the wait is uncertain (boot drift), the age comes from the wall clock and is negative: fresh.
        h.Wall = tapWall - 7_200_000 + 600_000;
        h.Tick = tapTick + 600_000;
        await h.Queue.ProcessDueAsync();
        Assert.True(h.Queue.HasPending);
        Assert.Equal(h.Tick + 4_000, h.Queue.NextDueTickMs); // the second retry gap is 4 s, never a 2-hour stall
        Assert.False(h.LastPostJson().GetProperty("metadata").TryGetProperty("waitedMs", out _));
    }

    [Fact]
    public async Task RetainForDropsAWaitingSosFromAnotherPairing()
    {
        var h = new Harness { FailAll = true };
        await h.Queue.TapAsync(Config, h.TapAt(h.Wall, h.Tick));
        Assert.True(h.Queue.HasPending);

        var queue = new SosQueue(h.Store, (_, _) => Task.FromResult(new SosPostResult(201)), () => h.Wall, () => h.Tick);
        queue.RetainFor("other-device", ChildId);
        Assert.False(queue.HasPending);
        Assert.Empty(h.Store.Records);
    }

    [Fact]
    public async Task AStoreThatCannotSaveStillTriesToSendAndKeepsTheSosInMemory()
    {
        var failing = new FailingStore();
        var h = new Harness(failing);
        h.Results.Enqueue(SosPostResult.NoAnswer);
        var reply = await h.Queue.TapAsync(Config, h.TapAt(h.Wall, h.Tick));
        Assert.Equal(SosOutcome.queued, reply.Outcome);
        Assert.True(h.Queue.HasPending);
        Assert.NotEmpty(h.Log.Messages);

        h.Wall += 2_000; h.Tick += 2_000;
        Assert.Equal(1, (await h.Queue.ProcessDueAsync()).Delivered);
        Assert.False(h.Queue.HasPending);
    }

    [Fact]
    public async Task ThePositionNeverAppearsInAnyLog()
    {
        var h = new Harness();
        h.Results.Enqueue(SosPostResult.NoAnswer);
        await h.Queue.TapAsync(Config, h.TapAt(h.Wall, h.Tick, FixAt(h.Wall)));
        h.Wall += 2_000; h.Tick += 2_000;
        await h.Queue.ProcessDueAsync();
        // Also force the store to complain while a positioned SOS is waiting.
        var failing = new FailingStore();
        var h2 = new Harness(failing);
        await h2.Queue.TapAsync(Config, h2.TapAt(h2.Wall, h2.Tick, FixAt(h2.Wall)));

        foreach (var message in h.Log.Messages.Concat(h2.Log.Messages))
        {
            Assert.DoesNotContain("25.27", message);
            Assert.DoesNotContain("55.29", message);
            Assert.DoesNotContain("25.2769", message);
            Assert.DoesNotContain("55.2962", message);
        }
    }

    private sealed class MemoryStore : ISosPendingStore
    {
        public List<SosPendingRecord> Records { get; private set; } = new();

        public IReadOnlyList<SosPendingRecord> Load() =>
            Records.Select(r => JsonSerializer.Deserialize<SosPendingRecord>(JsonSerializer.Serialize(r, Web), Web)!).ToList();

        public void Save(IReadOnlyList<SosPendingRecord> records) =>
            Records = records.Select(r => JsonSerializer.Deserialize<SosPendingRecord>(JsonSerializer.Serialize(r, Web), Web)!).ToList();
    }

    private sealed class FailingStore : ISosPendingStore
    {
        public IReadOnlyList<SosPendingRecord> Load() => [];
        public void Save(IReadOnlyList<SosPendingRecord> records) => throw new IOException("disk full");
    }

    private sealed class RecordingLogger : ILogger
    {
        public List<string> Messages { get; } = new();
        public IDisposable? BeginScope<TState>(TState state) where TState : notnull => null;
        public bool IsEnabled(LogLevel logLevel) => true;
        public void Log<TState>(LogLevel logLevel, EventId eventId, TState state, Exception? exception, Func<TState, Exception?, string> formatter)
        {
            lock (Messages) Messages.Add(formatter(state, exception) + (exception is null ? "" : " " + exception));
        }
    }
}
