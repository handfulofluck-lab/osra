using System.Net;
using System.Reflection;
using System.Text;
using FamilyShield.Agent.Services;
using Microsoft.Extensions.Logging.Abstractions;
using Xunit;

namespace FamilyShield.Agent.Tests;

/// <summary>
/// #2032 / #1507: the service's SOS path through TrayServerWorker.HandleMessage: one alert per device per
/// minute for new presses, a failed post waits in the persistent queue and is retried by its own number,
/// and a new press while one is waiting becomes a second alert after the 60 seconds (never replaces the first).
/// </summary>
public sealed class SosRateLimitTests
{
    [Fact]
    public async Task AtMostOneSosPerDevicePerMinuteIsPosted()
    {
        var directory = Path.Combine(Path.GetTempPath(), "osra-sos-tests", Guid.NewGuid().ToString("N"));
        Directory.CreateDirectory(directory);
        var store = new LocalRuleStore(NullLogger<LocalRuleStore>.Instance,
            Path.Combine(directory, "rules.db"), Path.Combine(directory, "status.json"));
        var now = new DateTime(2026, 11, 14, 12, 0, 0, DateTimeKind.Utc);
        long tick = 1_000;
        try
        {
            var alerts = new RecordingAlertHandler();
            var config = new AgentConfig { DeviceId = "device-test", ChildId = "child-test", HmacSecret = "unit-test-secret" };
            using var worker = BuildWorker(store, alerts, config, () => now, () => tick);

            await Handle(worker, new TrayMessage(TrayMessageKind.sos));
            now = now.AddSeconds(59); tick += 59_000;
            await Handle(worker, new TrayMessage(TrayMessageKind.sos));
            now = now.AddSeconds(1); tick += 1_000;
            await Handle(worker, new TrayMessage(TrayMessageKind.sos));

            Assert.Equal(2, alerts.Count);
        }
        finally
        {
            store.Dispose();
            try { Directory.Delete(directory, recursive: true); } catch (Exception) { }
        }
    }

    [Fact]
    public async Task FailedPostWaitsInTheQueueAndANewPressWhileWaitingBecomesASecondAlertAfterSixtySeconds()
    {
        var directory = Path.Combine(Path.GetTempPath(), "osra-sos-tests", Guid.NewGuid().ToString("N"));
        Directory.CreateDirectory(directory);
        var store = new LocalRuleStore(NullLogger<LocalRuleStore>.Instance,
            Path.Combine(directory, "rules.db"), Path.Combine(directory, "status.json"));
        var now = new DateTime(2026, 11, 14, 12, 0, 0, DateTimeKind.Utc);
        long tick = 5_000;
        try
        {
            var alerts = new RecordingAlertHandler { Results = new Queue<bool>([false, true]) };
            var config = new AgentConfig { DeviceId = "device-test", ChildId = "child-test", HmacSecret = "unit-test-secret" };
            var sosStore = new MemorySosStore();
            using var worker = BuildWorker(store, alerts, config, () => now, () => tick, sosStore);

            var first = await Handle(worker, new TrayMessage(TrayMessageKind.sos));
            Assert.Equal("queued", first!.Payload!.Value.GetProperty("outcome").GetString());
            Assert.False(first.Payload!.Value.GetProperty("accepted").GetBoolean());
            Assert.Equal(1, alerts.Count);

            // A new press 5 seconds later, while the first is waiting: queued as a second alert after the 60 s
            // window from the first press; never replaces the first and not posted now.
            now = now.AddSeconds(5); tick += 5_000;
            var second = await Handle(worker, new TrayMessage(TrayMessageKind.sos));
            Assert.Equal("queued", second!.Payload!.Value.GetProperty("outcome").GetString());
            Assert.Equal(1, alerts.Count);
            Assert.Equal(2, sosStore.Records.Count);

            // 61 s after the first press both are due: the first is retried by its own number (delivered),
            // then the second alert goes out.
            now = now.AddSeconds(56); tick += 56_000;
            Assert.Equal(2, (await worker.ProcessSosQueueAsync()).Delivered);
            Assert.Equal(3, alerts.Count);
            Assert.Empty(sosStore.Records);
        }
        finally
        {
            store.Dispose();
            try { Directory.Delete(directory, recursive: true); } catch (Exception) { }
        }
    }

    [Fact]
    public void AnExpiredResultMessageTellsTheTrayTheSosWasNotSent()
    {
        // Given up after 24 hours the service sends this result over the pipe so the child sees
        // "Alert not sent" with the expired body (#2032).
        var message = TrayServerWorker.SosResultMessage(SosOutcome.expired, offline: true);
        Assert.Equal(TrayMessageKind.sos_result, message.Kind);
        var payload = message.Payload!.Value;
        Assert.False(payload.GetProperty("accepted").GetBoolean());
        Assert.Equal("expired", payload.GetProperty("outcome").GetString());
        Assert.True(payload.GetProperty("offline").GetBoolean());
    }

    private static TrayServerWorker BuildWorker(LocalRuleStore store, RecordingAlertHandler alerts, AgentConfig config,
        Func<DateTime> clock, Func<long> tick, ISosPendingStore? sosStore = null) =>
        new(new FakeSessions([new InteractiveSession(7, "user", true)]), new FakeServerFactory(),
            NullLogger<TrayServerWorker>.Instance, new ForegroundActivityAccumulator(store),
            new ApiClient(new HttpClient(alerts) { BaseAddress = new Uri("https://unit.test") }, config), config,
            new TrayServerEvents(), new FakeProcessRegistry(), new DesktopRestrictionState(),
            new FakeSessionFallback(), clock, null, sosStore ?? new MemorySosStore(), null, tick);

    private static async Task<TrayMessage?> Handle(TrayServerWorker worker, TrayMessage message)
    {
        var handle = typeof(TrayServerWorker).GetMethod("HandleMessage", BindingFlags.Instance | BindingFlags.NonPublic)!;
        return await (Task<TrayMessage?>)handle.Invoke(worker, [7, message, CancellationToken.None])!;
    }

    internal sealed class MemorySosStore : ISosPendingStore
    {
        public List<SosPendingRecord> Records { get; private set; } = new();
        public IReadOnlyList<SosPendingRecord> Load() => Records.Select(Clone).ToList();
        public void Save(IReadOnlyList<SosPendingRecord> records) => Records = records.Select(Clone).ToList();
        private static SosPendingRecord Clone(SosPendingRecord r) => new()
        {
            DedupeKey = r.DedupeKey, SentAtMs = r.SentAtMs, TapTickMs = r.TapTickMs, RetryIndex = r.RetryIndex,
            NextAttemptTickMs = r.NextAttemptTickMs,
            Alert = new AlertDto
            {
                DeviceId = r.Alert.DeviceId, ChildId = r.Alert.ChildId, Severity = r.Alert.Severity,
                Category = r.Alert.Category, Title = r.Alert.Title, Body = r.Alert.Body,
                Metadata = r.Alert.Metadata is null ? null : new Dictionary<string, object>(r.Alert.Metadata),
                DedupeKey = r.Alert.DedupeKey,
            },
        };
    }

    private sealed class FakeSessions(IReadOnlyList<InteractiveSession> sessions) : IInteractiveSessionSource
    {
        public IReadOnlyList<InteractiveSession> List() => sessions;
    }

    private sealed class FakeProcessRegistry : ITrayProcessRegistry
    {
        public int? ProcessIdForSession(int sessionId) => 42;
    }

    private sealed class FakeServerFactory : ITrayServerFactory
    {
        public ITrayServer Create(int sessionId, string userSid, int expectedPid) => throw new NotSupportedException();
    }

    private sealed class FakeSessionFallback : IDesktopSessionFallback
    {
        public Task LockWorkstation(int sessionId) => Task.CompletedTask;
    }

    private sealed class RecordingAlertHandler : HttpMessageHandler
    {
        public int Count { get; private set; }
        public Queue<bool>? Results { get; init; }
        protected override Task<HttpResponseMessage> SendAsync(HttpRequestMessage request, CancellationToken cancellationToken)
        {
            Count++;
            var success = Results is null || Results.Count == 0 || Results.Dequeue();
            return Task.FromResult(new HttpResponseMessage(success ? HttpStatusCode.Created : HttpStatusCode.ServiceUnavailable)
            {
                Content = new StringContent("{}", Encoding.UTF8, "application/json"),
            });
        }
    }
}
