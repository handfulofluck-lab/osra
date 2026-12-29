using System.Diagnostics;
using FamilyShield.Agent.Services;
using Microsoft.Extensions.Logging.Abstractions;
using Xunit;

namespace FamilyShield.Agent.Tests;

public sealed class TrayServerWorkerTests
{
    // Hang guard for in-memory fake-pipe polling loops; not a timing measurement.
    private static readonly TimeSpan TestWatchdog = TimeSpan.FromSeconds(30);
    [Fact]
    public async Task CompletedSessionIsReplacedOnNextSynchronize()
    {
        var directory = Path.Combine(Path.GetTempPath(), "osra-tray-worker-tests", Guid.NewGuid().ToString("N"));
        Directory.CreateDirectory(directory);
        var store = new LocalRuleStore(NullLogger<LocalRuleStore>.Instance,
            Path.Combine(directory, "rules.db"), Path.Combine(directory, "status.json"));
        try
        {
            var factory = new FakeServerFactory();
            using var worker = new TrayServerWorker(
                new FakeSessions([new InteractiveSession(7, "user", true)]), factory,
                NullLogger<TrayServerWorker>.Instance, new ForegroundActivityAccumulator(store),
                new ApiClient(new HttpClient(), new AgentConfig()), new AgentConfig(), new TrayServerEvents(), new FakeProcessRegistry(42));

            worker.Synchronize();
            var first = Assert.Single(factory.Servers);
            var deadline = Stopwatch.StartNew();
            while (!first.Disposed && deadline.Elapsed < TestWatchdog)
                await Task.Delay(10);
            Assert.True(first.Disposed, "The fake pipe must reach EOF before the next synchronization pass.");

            worker.Synchronize();

            Assert.Equal(2, factory.Servers.Count);
        }
        finally
        {
            store.Dispose();
            try { Directory.Delete(directory, recursive: true); } catch (IOException) { }
        }
    }

    // Mutant: count every account that is signed in.
    [Fact]
    public void AMinuteCountsOnceWhenTwoPeopleAreSignedIn()
    {
        var directory = Path.Combine(Path.GetTempPath(), "osra-tray-worker-tests", Guid.NewGuid().ToString("N"));
        Directory.CreateDirectory(directory);
        var store = new LocalRuleStore(NullLogger<LocalRuleStore>.Instance,
            Path.Combine(directory, "rules.db"), Path.Combine(directory, "status.json"));
        try
        {
            using var worker = new TrayServerWorker(
                new FakeSessions([new InteractiveSession(7, "child", true), new InteractiveSession(8, "other", false)]), new FakeServerFactory(),
                NullLogger<TrayServerWorker>.Instance, new ForegroundActivityAccumulator(store),
                new ApiClient(new HttpClient(), new AgentConfig()), new AgentConfig(), new TrayServerEvents(), new FakeProcessRegistry(42));
            var start = DateTime.UtcNow;
            for (var i = 0; i <= 12; i++)
            {
                worker.CountSample(7, "demo", start.AddSeconds(i * 5));
                worker.CountSample(8, "demo", start.AddSeconds(i * 5));
            }
            Assert.Equal(1, Assert.Single(store.GetUnuploadedTelemetry().AppUsage).Minutes);
        }
        finally
        {
            store.Dispose();
            try { Directory.Delete(directory, recursive: true); } catch (IOException) { }
        }
    }

    [Fact]
    public async Task PendingCommandsSurviveAFailedConnection()
    {
        var directory = Path.Combine(Path.GetTempPath(), "osra-tray-worker-tests", Guid.NewGuid().ToString("N"));
        Directory.CreateDirectory(directory);
        var store = new LocalRuleStore(NullLogger<LocalRuleStore>.Instance,
            Path.Combine(directory, "rules.db"), Path.Combine(directory, "status.json"));
        try
        {
            var factory = new FakeServerFactory();
            using var worker = new TrayServerWorker(
                new FakeSessions([new InteractiveSession(7, "user", true)]), factory,
                NullLogger<TrayServerWorker>.Instance, new ForegroundActivityAccumulator(store),
                new ApiClient(new HttpClient(), new AgentConfig()), new AgentConfig(), new TrayServerEvents(), new FakeProcessRegistry(42));
            worker.Synchronize();
            var first = Assert.Single(factory.Servers);
            await worker.SendAsync(new TrayMessage(TrayMessageKind.@lock));
            var firstDeadline = Stopwatch.StartNew();
            while (!first.Disposed && firstDeadline.Elapsed < TestWatchdog)
                await Task.Delay(10);
            Assert.True(first.Disposed);

            worker.Synchronize();

            Assert.Equal(2, factory.Servers.Count);
            var second = factory.Servers[1];
            var secondDeadline = Stopwatch.StartNew();
            while (second.Stream is null && secondDeadline.Elapsed < TestWatchdog)
                await Task.Delay(10);
            Assert.NotNull(second.Stream);
            var message = await TrayProtocol.ReadAsync(new MemoryStream(second.Stream.ToArray()), TrayDirection.ToTray);
            Assert.Equal(TrayMessageKind.@lock, message.Kind);
        }
        finally
        {
            store.Dispose();
            try { Directory.Delete(directory, recursive: true); } catch (IOException) { }
        }
    }

    [Fact]
    public async Task StopAsyncWaitsForSlotPipeCleanupBeforeReturning()
    {
        var directory = Path.Combine(Path.GetTempPath(), "osra-tray-worker-tests", Guid.NewGuid().ToString("N"));
        Directory.CreateDirectory(directory);
        var store = new LocalRuleStore(NullLogger<LocalRuleStore>.Instance,
            Path.Combine(directory, "rules.db"), Path.Combine(directory, "status.json"));
        try
        {
            var server = new DelayedDisposeServer(7, "user", TimeSpan.FromMilliseconds(120));
            using var worker = new TrayServerWorker(
                new FakeSessions([new InteractiveSession(7, "user", true)]), new SingleServerFactory(server),
                NullLogger<TrayServerWorker>.Instance, new ForegroundActivityAccumulator(store),
                new ApiClient(new HttpClient(), new AgentConfig()), new AgentConfig(), new TrayServerEvents(), new FakeProcessRegistry(42));

            await worker.StartAsync(CancellationToken.None);
            await server.AcceptStarted.WaitAsync(TimeSpan.FromSeconds(5));

            await worker.StopAsync(CancellationToken.None);

            Assert.True(server.Disposed, "StopAsync must wait for SessionSlot pipe disposal before returning.");
        }
        finally
        {
            store.Dispose();
            try { Directory.Delete(directory, recursive: true); } catch (IOException) { }
        }
    }

    [Fact]
    public async Task DisposeWaitsForSlotPipeCleanupBeforeReturning()
    {
        var directory = Path.Combine(Path.GetTempPath(), "osra-tray-worker-tests", Guid.NewGuid().ToString("N"));
        Directory.CreateDirectory(directory);
        var store = new LocalRuleStore(NullLogger<LocalRuleStore>.Instance,
            Path.Combine(directory, "rules.db"), Path.Combine(directory, "status.json"));
        try
        {
            var server = new DelayedDisposeServer(7, "user", TimeSpan.FromMilliseconds(120));
            var worker = new TrayServerWorker(
                new FakeSessions([new InteractiveSession(7, "user", true)]), new SingleServerFactory(server),
                NullLogger<TrayServerWorker>.Instance, new ForegroundActivityAccumulator(store),
                new ApiClient(new HttpClient(), new AgentConfig()), new AgentConfig(), new TrayServerEvents(), new FakeProcessRegistry(42));

            worker.Synchronize();
            await server.AcceptStarted.WaitAsync(TimeSpan.FromSeconds(5));

            worker.Dispose();

            Assert.True(server.Disposed, "Dispose must wait for SessionSlot pipe disposal before returning.");
        }
        finally
        {
            store.Dispose();
            try { Directory.Delete(directory, recursive: true); } catch (IOException) { }
        }
    }

    private sealed class FakeSessions(IReadOnlyList<InteractiveSession> sessions) : IInteractiveSessionSource
    {
        public IReadOnlyList<InteractiveSession> List() => sessions;
    }

    private sealed class FakeProcessRegistry(int pid) : ITrayProcessRegistry
    {
        public int? ProcessIdForSession(int sessionId) => pid;
    }

    private sealed class FakeServerFactory : ITrayServerFactory
    {
        public List<FakeServer> Servers { get; } = [];
        public List<int> ExpectedPids { get; } = [];

        public ITrayServer Create(int sessionId, string userSid, int expectedPid)
        {
            ExpectedPids.Add(expectedPid);
            var server = new FakeServer(sessionId, userSid, failConnection: Servers.Count == 0);
            Servers.Add(server);
            return server;
        }
    }

    private sealed class FakeServer(int sessionId, string userSid, bool failConnection = false) : ITrayServer
    {
        public bool Disposed { get; private set; }
        public MemoryStream? Stream { get; private set; }

        public async Task<TrayPipeConnection> AcceptAsync(CancellationToken cancellationToken = default)
        {
            if (failConnection)
            {
                await Task.Yield();
                throw new IOException("The first connection failed.");
            }
            Stream = new MemoryStream();
            return new TrayPipeConnection(Stream, sessionId, userSid);
        }

        public ValueTask DisposeAsync()
        {
            Disposed = true;
            return ValueTask.CompletedTask;
        }
    }

    private sealed class SingleServerFactory(ITrayServer server) : ITrayServerFactory
    {
        public ITrayServer Create(int sessionId, string userSid, int expectedPid) => server;
    }

    private sealed class DelayedDisposeServer(int sessionId, string userSid, TimeSpan disposeDelay) : ITrayServer
    {
        private readonly TaskCompletionSource _acceptStarted = new(TaskCreationOptions.RunContinuationsAsynchronously);
        public Task AcceptStarted => _acceptStarted.Task;
        public bool Disposed { get; private set; }

        public async Task<TrayPipeConnection> AcceptAsync(CancellationToken cancellationToken = default)
        {
            _acceptStarted.TrySetResult();
            await Task.Delay(Timeout.InfiniteTimeSpan, cancellationToken);
            return new TrayPipeConnection(new MemoryStream(), sessionId, userSid);
        }

        public async ValueTask DisposeAsync()
        {
            await Task.Delay(disposeDelay);
            Disposed = true;
        }
    }
}
