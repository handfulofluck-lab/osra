using System.Diagnostics;
using System.Net;
using System.Text;
using System.Text.Json;
using FamilyShield.Agent.Services;
using Microsoft.Extensions.Logging.Abstractions;
using Xunit;

namespace FamilyShield.Agent.Tests;

public sealed class DesktopOfflineFallbackTests
{
    // Hang guard for in-memory test signals and polling loops; not a timing measurement.
    private static readonly TimeSpan TestWatchdog = TimeSpan.FromSeconds(30);
    [Fact]
    public async Task RestrictedSessionFallsBackOnceAndReplaysLockOnReconnect()
    {
        var directory = Path.Combine(Path.GetTempPath(), "osra-offline-tests", Guid.NewGuid().ToString("N"));
        Directory.CreateDirectory(directory);
        var store = new LocalRuleStore(NullLogger<LocalRuleStore>.Instance,
            Path.Combine(directory, "rules.db"), Path.Combine(directory, "status.json"));
        var now = new DateTime(2026, 11, 14, 12, 0, 0, DateTimeKind.Utc);
        try
        {
            var factory = new FakeServerFactory();
            var fallback = new RecordingSessionFallback();
            var alerts = new RecordingAlertHandler();
            var config = new AgentConfig { DeviceId = "device-test", ChildId = "child-test", HmacSecret = "unit-test-secret" };
            using var worker = new TrayServerWorker(
                new FakeSessions([new InteractiveSession(7, "user", true)]), factory,
                NullLogger<TrayServerWorker>.Instance, new ForegroundActivityAccumulator(store),
                new ApiClient(new HttpClient(alerts) { BaseAddress = new Uri("https://unit.test") }, config), config,
                new TrayServerEvents(), new FakeProcessRegistry(42), new DesktopRestrictionState(), fallback, () => now);
            worker.Synchronize();
            var first = Assert.Single(factory.Servers);
            await worker.SendAsync(new TrayMessage(TrayMessageKind.@lock));
            await ReadKind(first, TrayMessageKind.@lock);

            await worker.EnforceFallback();
            Assert.Empty(fallback.Sessions);
            Assert.Equal(0, alerts.Count);

            now = now.AddSeconds(20);
            await worker.EnforceFallback();
            Assert.Equal([7], fallback.Sessions);
            Assert.Equal(1, alerts.Count);
            // #2167: OSRA did the locking, and nobody needs to have closed anything.
            Assert.Contains("\"title\":\"OSRA locked the computer\"", alerts.LastBody);
            Assert.Contains("This can happen by itself or if someone closed it.", alerts.LastBody);
            await worker.EnforceFallback();
            Assert.Equal([7], fallback.Sessions);
            Assert.Equal(1, alerts.Count);

            worker.Synchronize();
            var second = factory.Servers[1];
            await ReadKind(second, TrayMessageKind.@lock);
        }
        finally
        {
            store.Dispose();
            try { Directory.Delete(directory, recursive: true); } catch (Exception) { }
        }
    }

    // Mutant: await the alert. The service then stood still until the network gave up, and a stop took 30 seconds.
    [Fact]
    public async Task TheAlertAboutALockDoesNotHoldUpTheService()
    {
        var directory = Path.Combine(Path.GetTempPath(), "osra-offline-tests", Guid.NewGuid().ToString("N"));
        Directory.CreateDirectory(directory);
        var store = new LocalRuleStore(NullLogger<LocalRuleStore>.Instance,
            Path.Combine(directory, "rules.db"), Path.Combine(directory, "status.json"));
        var now = new DateTime(2026, 12, 26, 12, 0, 0, DateTimeKind.Utc);
        try
        {
            var fallback = new RecordingSessionFallback();
            var network = new SilentNetwork();
            var config = new AgentConfig { DeviceId = "device-test", ChildId = "child-test", HmacSecret = "unit-test-secret" };
            using var worker = new TrayServerWorker(
                new FakeSessions([new InteractiveSession(7, "user", true)]), new FakeServerFactory(),
                NullLogger<TrayServerWorker>.Instance, new ForegroundActivityAccumulator(store),
                new ApiClient(new HttpClient(network) { BaseAddress = new Uri("https://unit.test") }, config), config,
                new TrayServerEvents(), new FakeProcessRegistry(42), new DesktopRestrictionState(), fallback, () => now);
            await worker.SendAsync(new TrayMessage(TrayMessageKind.@lock));
            now = now.AddSeconds(20);

            await worker.EnforceFallback().WaitAsync(TimeSpan.FromSeconds(10));

            Assert.Equal([7], fallback.Sessions);
            await network.Asked.Task.WaitAsync(TimeSpan.FromSeconds(10));
        }
        finally
        {
            store.Dispose();
            try { Directory.Delete(directory, recursive: true); } catch (Exception) { }
        }
    }

    [Fact]
    public async Task FailedPipeCreateReportsTamperOnce()
    {
        var directory = Path.Combine(Path.GetTempPath(), "osra-offline-tests", Guid.NewGuid().ToString("N"));
        Directory.CreateDirectory(directory);
        var store = new LocalRuleStore(NullLogger<LocalRuleStore>.Instance,
            Path.Combine(directory, "rules.db"), Path.Combine(directory, "status.json"));
        try
        {
            var fallback = new RecordingSessionFallback();
            var alerts = new RecordingAlertHandler();
            var config = new AgentConfig { DeviceId = "device-test", ChildId = "child-test", HmacSecret = "unit-test-secret" };
            using var worker = new TrayServerWorker(
                new FakeSessions([new InteractiveSession(7, "user", true)]), new ThrowingServerFactory(),
                NullLogger<TrayServerWorker>.Instance, new ForegroundActivityAccumulator(store),
                new ApiClient(new HttpClient(alerts) { BaseAddress = new Uri("https://unit.test") }, config), config,
                new TrayServerEvents(), new FakeProcessRegistry(42), new DesktopRestrictionState(), fallback);

            worker.Synchronize();
            await worker.EnforceFallback();
            Assert.Equal(1, alerts.Count);
            Assert.Empty(fallback.Sessions);

            worker.Synchronize();
            await worker.EnforceFallback();
            Assert.Equal(1, alerts.Count);
        }
        finally
        {
            store.Dispose();
            try { Directory.Delete(directory, recursive: true); } catch (Exception) { }
        }
    }

    [Fact]
    public async Task LockWithoutAnySessionIsReplayedWhenASessionAppears()
    {
        var directory = Path.Combine(Path.GetTempPath(), "osra-offline-tests", Guid.NewGuid().ToString("N"));
        Directory.CreateDirectory(directory);
        var store = new LocalRuleStore(NullLogger<LocalRuleStore>.Instance,
            Path.Combine(directory, "rules.db"), Path.Combine(directory, "status.json"));
        try
        {
            var sessions = new List<InteractiveSession>();
            var restrictions = new DesktopRestrictionState();
            var factory = new FakeServerFactory();
            var now = new DateTime(2026, 11, 14, 12, 0, 0, DateTimeKind.Utc);
            var config = new AgentConfig { DeviceId = "device-test", ChildId = "child-test", HmacSecret = "unit-test-secret" };
            using var worker = new TrayServerWorker(
                new FakeSessions(sessions), factory, NullLogger<TrayServerWorker>.Instance,
                new ForegroundActivityAccumulator(store),
                new ApiClient(new HttpClient(), config), config, new TrayServerEvents(),
                new FakeProcessRegistry(42), restrictions, new RecordingSessionFallback(), () => now);

            await worker.SendAsync(new TrayMessage(TrayMessageKind.@lock));
            Assert.True(restrictions.NeedsFallback(7, now.AddSeconds(20)));

            sessions.Add(new InteractiveSession(7, "user", true));
            worker.Synchronize();
            await ReadKind(Assert.Single(factory.Servers), TrayMessageKind.@lock);
        }
        finally
        {
            store.Dispose();
            try { Directory.Delete(directory, recursive: true); } catch (Exception) { }
        }
    }

    [Fact]
    public async Task FailedRestrictionSaveLogsAndReportsTamperOnce()
    {
        var directory = Path.Combine(Path.GetTempPath(), "osra-offline-tests", Guid.NewGuid().ToString("N"));
        Directory.CreateDirectory(directory);
        var store = new LocalRuleStore(NullLogger<LocalRuleStore>.Instance,
            Path.Combine(directory, "rules.db"), Path.Combine(directory, "status.json"));
        try
        {
            var failingStore = new FailingRestrictionStore();
            var logger = new CountingLogger<DesktopRestrictionState>();
            var restrictions = new DesktopRestrictionState(failingStore, logger);
            var alerts = new RecordingAlertHandler();
            var config = new AgentConfig { DeviceId = "device-test", ChildId = "child-test", HmacSecret = "unit-test-secret" };
            using var worker = new TrayServerWorker(
                new FakeSessions([new InteractiveSession(7, "user", true)]), new FakeServerFactory(),
                NullLogger<TrayServerWorker>.Instance, new ForegroundActivityAccumulator(store),
                new ApiClient(new HttpClient(alerts) { BaseAddress = new Uri("https://unit.test") }, config), config,
                new TrayServerEvents(), new FakeProcessRegistry(42), restrictions, new RecordingSessionFallback());

            await worker.SendAsync(new TrayMessage(TrayMessageKind.@lock));
            await alerts.AlertReceived.WaitAsync(TestWatchdog);
            Assert.Equal(TrayMessageKind.@lock, Assert.Single(restrictions.MessagesFor(7, DateTime.UtcNow)).Kind);
            await worker.SendAsync(new TrayMessage(TrayMessageKind.pause));

            Assert.Equal(1, alerts.Count);
            Assert.Equal(1, logger.ErrorCount);
        }
        finally
        {
            store.Dispose();
            try { Directory.Delete(directory, recursive: true); } catch (Exception) { }
        }
    }

    [Fact]
    public async Task MessageQueuedAfterConnectionIsWritten()
    {
        var server = new FakeServer(7, "user", new DelayedMemoryStream());
        var slot = new TrayServerWorker.SessionSlot(
            new InteractiveSession(7, "user", true), server,
            (_, _, _, _) => Task.FromResult<TrayMessage?>(null), NullLogger<TrayServerWorker>.Instance);

        var running = slot.RunAsync();
        slot.Enqueue(new TrayMessage(TrayMessageKind.@lock));
        await running;

        await ReadKind(server, TrayMessageKind.@lock);
    }

    [Fact]
    public async Task FullQueueDoesNotRemoveAnUnsentMessageAfterAnOlderWrite()
    {
        var stream = new WriteBlockingStream();
        var server = new FakeServer(7, "user", stream);
        var slot = new TrayServerWorker.SessionSlot(
            new InteractiveSession(7, "user", true), server,
            (_, _, _, _) => Task.FromResult<TrayMessage?>(null), NullLogger<TrayServerWorker>.Instance);
        slot.Enqueue(new TrayMessage(TrayMessageKind.wind_down, Minutes(1)));
        var running = slot.RunAsync();
        await stream.FirstWriteStarted;
        for (var minutes = 2; minutes <= 33; minutes++)
            slot.Enqueue(new TrayMessage(TrayMessageKind.wind_down, Minutes(minutes)));
        stream.Release();
        await running;

        var actual = new List<int>();
        var reading = new MemoryStream(server.Stream!.ToArray());
        while (reading.Position < reading.Length)
        {
            var message = await TrayProtocol.ReadAsync(reading, TrayDirection.ToTray);
            actual.Add(message.Payload!.Value.GetProperty("minutes").GetInt32());
        }
        Assert.Equal(Enumerable.Range(1, 33), actual);
    }

    private static JsonElement Minutes(int value) => JsonSerializer.SerializeToElement(new { minutes = value });

    private static async Task ReadKind(FakeServer server, TrayMessageKind expected)
    {
        var deadline = Stopwatch.StartNew();
        while (!server.Disposed && deadline.Elapsed < TestWatchdog)
            await Task.Delay(10);
        Assert.NotNull(server.Stream);
        var message = await TrayProtocol.ReadAsync(new MemoryStream(server.Stream.ToArray()), TrayDirection.ToTray);
        Assert.Equal(expected, message.Kind);
    }

    private sealed class FakeSessions(IReadOnlyList<InteractiveSession> sessions) : IInteractiveSessionSource
    {
        public IReadOnlyList<InteractiveSession> List() => sessions;
    }

    private sealed class FakeProcessRegistry(int pid) : ITrayProcessRegistry
    {
        public int? ProcessIdForSession(int sessionId) => pid;
    }

    private sealed class RecordingSessionFallback : IDesktopSessionFallback
    {
        public List<int> Sessions { get; } = [];
        public Task LockWorkstation(int sessionId)
        {
            Sessions.Add(sessionId);
            return Task.CompletedTask;
        }
    }

    private sealed class RecordingAlertHandler : HttpMessageHandler
    {
        private readonly TaskCompletionSource _alertReceived = new(TaskCreationOptions.RunContinuationsAsynchronously);
        public int Count { get; private set; }
        public string LastBody { get; private set; } = "";
        public Task AlertReceived => _alertReceived.Task;
        protected override async Task<HttpResponseMessage> SendAsync(HttpRequestMessage request, CancellationToken cancellationToken)
        {
            LastBody = await request.Content!.ReadAsStringAsync(cancellationToken);
            Count++;
            _alertReceived.TrySetResult();
            return new HttpResponseMessage(HttpStatusCode.Created)
            {
                Content = new StringContent("{}", Encoding.UTF8, "application/json"),
            };
        }
    }

    private sealed class SilentNetwork : HttpMessageHandler
    {
        public TaskCompletionSource Asked { get; } = new(TaskCreationOptions.RunContinuationsAsynchronously);
        protected override Task<HttpResponseMessage> SendAsync(HttpRequestMessage request, CancellationToken cancellationToken)
        {
            Asked.TrySetResult();
            return new TaskCompletionSource<HttpResponseMessage>().Task;
        }
    }

    private sealed class FakeServerFactory : ITrayServerFactory
    {
        public List<FakeServer> Servers { get; } = [];
        public ITrayServer Create(int sessionId, string userSid, int expectedPid)
        {
            var server = new FakeServer(sessionId, userSid);
            Servers.Add(server);
            return server;
        }
    }

    private sealed class ThrowingServerFactory : ITrayServerFactory
    {
        public ITrayServer Create(int sessionId, string userSid, int expectedPid) =>
            throw new UnauthorizedAccessException("The pipe name is already occupied.");
    }

    private sealed class FailingRestrictionStore : IRestrictionStore
    {
        public IReadOnlyList<SessionRestriction> Load() => [];
        public void Save(IReadOnlyList<SessionRestriction> restrictions) => throw new IOException("Write failed.");
    }

    private sealed class CountingLogger<T> : Microsoft.Extensions.Logging.ILogger<T>
    {
        public int ErrorCount { get; private set; }
        public IDisposable? BeginScope<TState>(TState state) where TState : notnull => null;
        public bool IsEnabled(Microsoft.Extensions.Logging.LogLevel logLevel) => true;
        public void Log<TState>(Microsoft.Extensions.Logging.LogLevel logLevel,
            Microsoft.Extensions.Logging.EventId eventId, TState state,
            Exception? exception, Func<TState, Exception?, string> formatter)
        {
            if (logLevel == Microsoft.Extensions.Logging.LogLevel.Error) ErrorCount++;
        }
    }

    private sealed class WriteBlockingStream : DelayedMemoryStream
    {
        private readonly TaskCompletionSource<bool> _release = new(TaskCreationOptions.RunContinuationsAsynchronously);

        public Task FirstWriteStarted { get; private set; } = Task.CompletedTask;

        public override async Task WriteAsync(byte[] buffer, int offset, int count, CancellationToken cancellationToken)
        {
            HoldFirstWrite();
            await _release.Task.WaitAsync(cancellationToken);
            await base.WriteAsync(buffer, offset, count, cancellationToken);
        }

        public override async ValueTask WriteAsync(ReadOnlyMemory<byte> buffer, CancellationToken cancellationToken = default)
        {
            HoldFirstWrite();
            await _release.Task.WaitAsync(cancellationToken);
            await base.WriteAsync(buffer, cancellationToken);
        }

        public void Release() => _release.TrySetResult(true);

        private void HoldFirstWrite()
        {
            if (FirstWriteStarted.IsCompleted) return;
            FirstWriteStarted = _release.Task;
        }
    }

    private class DelayedMemoryStream : MemoryStream
    {
        public override async ValueTask<int> ReadAsync(Memory<byte> buffer, CancellationToken cancellationToken = default)
        {
            while (true)
            {
                var bytes = ToArray();
                if (bytes.Length >= 4)
                {
                    var frameLength = BitConverter.ToInt32(bytes, 0);
                    if (bytes.Length >= frameLength + 4) return await base.ReadAsync(buffer, cancellationToken);
                }
                await Task.Delay(5, cancellationToken);
            }
        }
    }

    private sealed class FakeServer(int sessionId, string userSid, MemoryStream? stream = null) : ITrayServer
    {
        public MemoryStream? Stream { get; private set; } = stream;
        public bool Disposed { get; private set; }
        public Task<TrayPipeConnection> AcceptAsync(CancellationToken cancellationToken = default)
        {
            Stream ??= new DelayedMemoryStream();
            return Task.FromResult(new TrayPipeConnection(Stream, sessionId, userSid));
        }
        public ValueTask DisposeAsync()
        {
            Disposed = true;
            return ValueTask.CompletedTask;
        }
    }
}
