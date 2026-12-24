using FamilyShield.Agent.Services;
using Microsoft.Extensions.Logging.Abstractions;
using Xunit;

namespace FamilyShield.Agent.Tests;

public sealed class TrayServerWorkerTests
{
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
            for (var attempt = 0; attempt < 100 && !first.Disposed; attempt++)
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
            for (var attempt = 0; attempt < 100 && !first.Disposed; attempt++)
                await Task.Delay(10);
            Assert.True(first.Disposed);

            worker.Synchronize();

            Assert.Equal(2, factory.Servers.Count);
            var second = factory.Servers[1];
            for (var attempt = 0; attempt < 100 && second.Stream is null; attempt++)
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

    /// <summary>A worker with the minimum fakes, for the per-session transfer lifecycle rows.</summary>
    private static TrayServerWorker NewWorker(out LocalRuleStore store, out string directory)
    {
        directory = Path.Combine(Path.GetTempPath(), "osra-tray-worker-tests", Guid.NewGuid().ToString("N"));
        Directory.CreateDirectory(directory);
        store = new LocalRuleStore(NullLogger<LocalRuleStore>.Instance,
            Path.Combine(directory, "rules.db"), Path.Combine(directory, "status.json"));
        return new TrayServerWorker(
            new FakeSessions([new InteractiveSession(7, "user", true)]), new FakeServerFactory(),
            NullLogger<TrayServerWorker>.Instance, new ForegroundActivityAccumulator(store),
            new ApiClient(new HttpClient(), new AgentConfig()), new AgentConfig(), new TrayServerEvents(),
            new FakeProcessRegistry(42));
    }

    [Fact]
    public void TwoInterleavedSessionsKeepTheirOwnTransfers()
    {
        // Codex #1722: one shared assembler let two live sessions discard each other's in-progress
        // snapshot. Mutant: a single assembler field - session 2's complete transfer would reset
        // session 1's half-received one, and the second Add for session 1 would never complete.
        var worker = NewWorker(out var store, out var directory);
        try
        {
            var at = new DateTimeOffset(2026, 12, 14, 9, 0, 0, TimeSpan.Zero);
            var one = worker.AssemblerFor(1);
            var two = worker.AssemblerFor(2);
            Assert.NotSame(one, two);

            Assert.Null(one.Add("t-1", 0, 2, 1, at, new[] { new InstalledApp("{a1}", "A1") }));
            var completeTwo = two.Add("t-2", 0, 1, 2, at, new[] { new InstalledApp("{b1}", "B1") });
            Assert.NotNull(completeTwo);
            var completeOne = one.Add("t-1", 1, 2, 1, at, new[] { new InstalledApp("{a2}", "A2") });
            Assert.NotNull(completeOne);
            Assert.Equal(new[] { "{a1}", "{a2}" }, completeOne!.Apps.Select(app => app.Id));
        }
        finally
        {
            worker.Dispose();
            store.Dispose();
            try { Directory.Delete(directory, recursive: true); } catch (IOException) { }
        }
    }

    [Fact]
    public void ADisconnectDropsAHalfReceivedTransfer()
    {
        // Mutant: keep the assembler when the slot ends. A reconnect would then complete a snapshot that
        // mixes the old connection's parts with the new one's.
        var worker = NewWorker(out var store, out var directory);
        try
        {
            var at = new DateTimeOffset(2026, 12, 14, 9, 0, 0, TimeSpan.Zero);
            var before = worker.AssemblerFor(3);
            Assert.Null(before.Add("t-3", 0, 2, 3, at, new[] { new InstalledApp("{c1}", "C1") }));

            worker.ForgetSession(3);   // the slot ended, or was replaced on reconnect

            var after = worker.AssemblerFor(3);
            Assert.NotSame(before, after);
            Assert.Null(after.Add("t-3", 1, 2, 3, at, new[] { new InstalledApp("{c2}", "C2") }));
            var complete = after.Add("t-3", 0, 2, 3, at, new[] { new InstalledApp("{c1}", "C1") });
            Assert.NotNull(complete);
            Assert.Equal(new[] { "{c1}", "{c2}" }, complete!.Apps.Select(app => app.Id).OrderBy(id => id));
        }
        finally
        {
            worker.Dispose();
            store.Dispose();
            try { Directory.Delete(directory, recursive: true); } catch (IOException) { }
        }
    }

    [Fact]
    public async Task TwoSessionsActiveTogetherKeepTheirOwnTransfersAndAReturnerIsSeededFresh()
    {
        // Codex #1722: WtsInteractiveSessionSource.List returns every active session and Synchronize
        // processes each, so "A and B live at once" is the real shape — not just two assembler keys.
        // Mutant: one shared assembler; B's transfer would reset A's half-received one.
        var directory = Path.Combine(Path.GetTempPath(), "osra-tray-worker-tests", Guid.NewGuid().ToString("N"));
        Directory.CreateDirectory(directory);
        var store = new LocalRuleStore(NullLogger<LocalRuleStore>.Instance,
            Path.Combine(directory, "rules.db"), Path.Combine(directory, "status.json"));
        try
        {
            var sessions = new List<InteractiveSession> { new(7, "userA", true), new(9, "userB", true) };
            var factory = new AlwaysUpServerFactory();
            using var worker = new TrayServerWorker(
                new FakeSessions(sessions), factory,
                NullLogger<TrayServerWorker>.Instance, new ForegroundActivityAccumulator(store),
                new ApiClient(new HttpClient(), new AgentConfig()), new AgentConfig(), new TrayServerEvents(),
                new FakeProcessRegistry(42));
            worker.Synchronize();
            Assert.Equal(2, factory.Servers.Count);

            var at = new DateTimeOffset(2026, 12, 14, 9, 0, 0, TimeSpan.Zero);
            var a = worker.AssemblerFor(7);
            var b = worker.AssemblerFor(9);
            Assert.NotSame(a, b);
            Assert.Null(a.Add("t-a", 0, 2, 7, at, new[] { new InstalledApp("{a1}", "A1") }));
            Assert.NotNull(b.Add("t-b", 0, 1, 9, at, new[] { new InstalledApp("{b1}", "B1") }));
            var completeA = a.Add("t-a", 1, 2, 7, at, new[] { new InstalledApp("{a2}", "A2") });
            Assert.NotNull(completeA);
            Assert.Equal(new[] { "{a1}", "{a2}" }, completeA!.Apps.Select(app => app.Id));

            // A genuine switch: session 7 ends, and when it comes back its slot is replaced.
            Assert.Null(a.Add("t-a2", 0, 2, 7, at, new[] { new InstalledApp("{a3}", "A3") }));
            await WaitForDisposed(factory.Servers);
            worker.Synchronize();
            var returned = worker.AssemblerFor(7);
            Assert.NotSame(a, returned);
            Assert.Null(returned.Add("t-a2", 1, 2, 7, at, new[] { new InstalledApp("{a4}", "A4") }));
        }
        finally
        {
            store.Dispose();
            try { Directory.Delete(directory, recursive: true); } catch (IOException) { }
        }
    }

    [Fact]
    public async Task ProductionSlotReplacementClearsAHalfReceivedTransfer()
    {
        // Codex #1722: prove this through the production path — Synchronize replacing a completed slot —
        // not by the test calling ForgetSession. Mutant: keep the assembler across replacement; the new
        // connection's part 1 would complete a transfer half-built by the old one.
        var directory = Path.Combine(Path.GetTempPath(), "osra-tray-worker-tests", Guid.NewGuid().ToString("N"));
        Directory.CreateDirectory(directory);
        var store = new LocalRuleStore(NullLogger<LocalRuleStore>.Instance,
            Path.Combine(directory, "rules.db"), Path.Combine(directory, "status.json"));
        try
        {
            var factory = new AlwaysUpServerFactory();
            using var worker = new TrayServerWorker(
                new FakeSessions([new InteractiveSession(7, "user", true)]), factory,
                NullLogger<TrayServerWorker>.Instance, new ForegroundActivityAccumulator(store),
                new ApiClient(new HttpClient(), new AgentConfig()), new AgentConfig(), new TrayServerEvents(),
                new FakeProcessRegistry(42));
            worker.Synchronize();
            await WaitForDisposed(factory.Servers);

            var at = new DateTimeOffset(2026, 12, 14, 9, 0, 0, TimeSpan.Zero);
            var before = worker.AssemblerFor(7);
            Assert.Null(before.Add("t", 0, 2, 7, at, new[] { new InstalledApp("{x1}", "X1") }));

            worker.Synchronize();   // the completed slot is replaced: the production disconnect path

            var after = worker.AssemblerFor(7);
            Assert.NotSame(before, after);
            Assert.Null(after.Add("t", 1, 2, 7, at, new[] { new InstalledApp("{x2}", "X2") }));
            Assert.NotNull(after.Add("t", 0, 2, 7, at, new[] { new InstalledApp("{x1}", "X1") }));
        }
        finally
        {
            store.Dispose();
            try { Directory.Delete(directory, recursive: true); } catch (IOException) { }
        }
    }

    private static async Task WaitForDisposed(IReadOnlyList<FakeServer> servers)
    {
        for (var attempt = 0; attempt < 200; attempt++)
        {
            if (servers.All(server => server.Disposed)) return;
            await Task.Delay(10);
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

    /// <summary>
    /// A factory whose pipes accept at once. The fake stream reaches EOF immediately, so a slot ends as
    /// soon as it starts — the same end a real disconnect produces — which is what the lifecycle rows
    /// drive: slot creation, replacement and the per-session transfer keying around it.
    /// </summary>
    private sealed class AlwaysUpServerFactory : ITrayServerFactory
    {
        public List<FakeServer> Servers { get; } = [];

        public ITrayServer Create(int sessionId, string userSid, int expectedPid)
        {
            var server = new FakeServer(sessionId, userSid);
            Servers.Add(server);
            return server;
        }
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
