using System.Diagnostics;
using System.Text.Json;
using System.Threading.Channels;
using FamilyShield.Agent.Services;
using Microsoft.Extensions.Logging;
using Microsoft.Extensions.Logging.Abstractions;
using Xunit;

namespace FamilyShield.Agent.Tests;

public sealed class TrayClientLifecycleTests
{
    // Hang guard for async test feedback polling; not a timing measurement.
    private static readonly TimeSpan TestWatchdog = TimeSpan.FromSeconds(30);
    [Fact]
    public async Task PostConnectMessagesAreSentAndQuietConnectionsStayAlive()
    {
        var stream = new DuplexStream();
        var state = new TrayConnectionState();
        var store = NewStore(out var directory);
        try
        {
            using var worker = new TrayPipeClientWorker(new FakeClient(stream), NewActions(store),
                NullLogger<TrayPipeClientWorker>.Instance, state);
            await worker.StartAsync(CancellationToken.None);
            await Task.Delay(TimeSpan.FromSeconds(16));
            await worker.SendAsync(new TrayMessage(TrayMessageKind.sos));

            var message = await ReadFrame(stream, index: 1);
            Assert.Equal(TrayMessageKind.sos, message.Kind);
            Assert.True(state.IsConnected);
        }
        finally
        {
            store.Dispose();
            try { Directory.Delete(directory, recursive: true); } catch (Exception) { }
        }
    }

    [Fact]
    public async Task SosIsNeverDroppedBehindOrdinaryMessages()
    {
        var stream = new DuplexStream();
        var store = NewStore(out var directory);
        try
        {
            using var worker = new TrayPipeClientWorker(new FakeClient(stream), NewActions(store),
                NullLogger<TrayPipeClientWorker>.Instance);
            await worker.StartAsync(CancellationToken.None);
            for (var index = 0; index < 40; index++)
            {
                await worker.SendAsync(new TrayMessage(TrayMessageKind.foreground_sample,
                    JsonSerializer.SerializeToElement(new { processName = $"app-{index}" })));
            }
            await worker.SendAsync(new TrayMessage(TrayMessageKind.sos));

            var message = await ReadFrame(stream, index: 1);
            Assert.Equal(TrayMessageKind.sos, message.Kind);
        }
        finally
        {
            store.Dispose();
            try { Directory.Delete(directory, recursive: true); } catch (Exception) { }
        }
    }

    [Fact]
    public async Task ReconnectStartsWithHelloBeforeQueuedMessages()
    {
        var first = new DuplexStream { CloseAfterFirstFrame = true };
        var second = new DuplexStream();
        var client = new FakeClient(first, second);
        var store = NewStore(out var directory);
        try
        {
            using var worker = new TrayPipeClientWorker(client, NewActions(store),
                NullLogger<TrayPipeClientWorker>.Instance);
            await worker.StartAsync(CancellationToken.None);
            Assert.Equal(TrayMessageKind.hello, (await ReadFrame(first)).Kind);
            await worker.SendAsync(new TrayMessage(TrayMessageKind.sos));

            var message = await ReadFrame(second);
            Assert.Equal(TrayMessageKind.hello, message.Kind);
            Assert.Equal(2, client.Connections);
        }
        finally
        {
            store.Dispose();
            try { Directory.Delete(directory, recursive: true); } catch (Exception) { }
        }
    }

    // Mutants: only the debug line, as before; the warning at every try; never again after a connection that worked.
    [Fact]
    public async Task ARefusedServiceIsInTheLogOnce()
    {
        var client = new RefusingClient(worksAt: 3, new DuplexStream { CloseAfterFirstFrame = true });
        var log = new Warnings();
        var store = NewStore(out var directory);
        try
        {
            using var worker = new TrayPipeClientWorker(client, NewActions(store), log);
            await worker.StartAsync(CancellationToken.None);
            var watch = Stopwatch.StartNew();
            while (client.Tries < 6 && watch.Elapsed < TestWatchdog) await Task.Delay(50);
            await worker.StopAsync(CancellationToken.None);

            Assert.True(client.Tries >= 6);
            Assert.Equal(2, log.Lines.Count); // one for the tries before the connection, one for those after it
            Assert.All(log.Lines, line => Assert.Contains("not the OSRA service", line));
        }
        finally
        {
            store.Dispose();
            try { Directory.Delete(directory, recursive: true); } catch (Exception) { }
        }
    }

    [Fact]
    public async Task PostConnectOrdinaryMessageIsSent()
    {
        var stream = new DuplexStream();
        var store = NewStore(out var directory);
        try
        {
            using var worker = new TrayPipeClientWorker(new FakeClient(stream), NewActions(store),
                NullLogger<TrayPipeClientWorker>.Instance);
            await worker.StartAsync(CancellationToken.None);
            await worker.SendAsync(new TrayMessage(TrayMessageKind.foreground_sample,
                JsonSerializer.SerializeToElement(new { processName = "ordinary-app" })));

            Assert.Equal(TrayMessageKind.hello, (await ReadFrame(stream)).Kind);
            var message = await ReadFrame(stream, index: 1);
            Assert.Equal(TrayMessageKind.foreground_sample, message.Kind);
            Assert.Equal("ordinary-app", message.Payload!.Value.GetProperty("processName").GetString());
        }
        finally
        {
            store.Dispose();
            try { Directory.Delete(directory, recursive: true); } catch (Exception) { }
        }
    }

    [Fact]
    public async Task UnacknowledgedSosIsRetriedOnTheNextConnection()
    {
        var first = new DuplexStream { CloseAfterFrame = 2 };
        var second = new DuplexStream();
        var client = new FakeClient(first, second);
        var store = NewStore(out var directory);
        try
        {
            using var worker = new TrayPipeClientWorker(client, NewActions(store),
                NullLogger<TrayPipeClientWorker>.Instance);
            await worker.StartAsync(CancellationToken.None);
            Assert.Equal(TrayMessageKind.hello, (await ReadFrame(first)).Kind);
            await worker.SendAsync(new TrayMessage(TrayMessageKind.sos));
            Assert.Equal(TrayMessageKind.sos, (await ReadFrame(first, index: 1)).Kind);
            for (var attempt = 0; attempt < 400 && !first.EofRead; attempt++) await Task.Delay(10);
            Assert.True(first.EofRead, $"The first stream did not reach EOF (closed={first.Closed}).");

            Assert.Equal(TrayMessageKind.hello, (await ReadFrame(second)).Kind);
            Assert.Equal(TrayMessageKind.sos, (await ReadFrame(second, index: 1)).Kind);
            Assert.Equal(2, client.Connections);
        }
        finally
        {
            store.Dispose();
            try { Directory.Delete(directory, recursive: true); } catch (Exception) { }
        }
    }

    [Fact]
    public async Task FailedSosIsRetriedAfterTheServiceResult()
    {
        var stream = new DuplexStream();
        var store = NewStore(out var directory);
        try
        {
            var actions = NewActions(store);
            var feedback = new List<bool>();
            actions.SosResult = feedback.Add;
            using var worker = new TrayPipeClientWorker(new FakeClient(stream), actions,
                NullLogger<TrayPipeClientWorker>.Instance);
            await worker.StartAsync(CancellationToken.None);
            Assert.Equal(TrayMessageKind.hello, (await ReadFrame(stream)).Kind);
            await worker.SendAsync(new TrayMessage(TrayMessageKind.sos));
            Assert.Equal(TrayMessageKind.sos, (await ReadFrame(stream, index: 1)).Kind);

            await WriteResult(stream, accepted: false);
            var retry = await ReadFrame(stream, index: 2);
            Assert.Equal(TrayMessageKind.sos, retry.Kind);
            Assert.Equal([false], feedback);

            await WriteResult(stream, accepted: true);
            var deadline = Stopwatch.StartNew();
            while (feedback.Count < 2 && deadline.Elapsed < TestWatchdog) await Task.Delay(10);
            Assert.Equal([false, true], feedback);
        }
        finally
        {
            store.Dispose();
            try { Directory.Delete(directory, recursive: true); } catch (Exception) { }
        }
    }

    private static async Task WriteResult(DuplexStream stream, bool accepted)
    {
        using var bytes = new MemoryStream();
        await TrayProtocol.WriteAsync(bytes, new TrayMessage(TrayMessageKind.sos_result,
            JsonSerializer.SerializeToElement(new { accepted })), TrayDirection.ToTray);
        await stream.WriteToClient(bytes.ToArray());
    }

    private static TrayUserActions NewActions(LocalRuleStore store) =>
        new(new ServiceLink(pairingFileExists: true), NullLogger<TrayUserActions>.Instance);

    private static async Task<TrayMessage> ReadFrame(DuplexStream stream, int index = 0)
    {
        for (var attempt = 0; attempt < 400; attempt++)
        {
            var bytes = stream.Snapshot();
            using var reading = new MemoryStream(bytes);
            var frames = new List<TrayMessage>();
            while (reading.Position < reading.Length)
            {
                if (reading.Length - reading.Position < 4) break;
                var length = BitConverter.ToInt32(bytes, (int)reading.Position);
                if (reading.Length - reading.Position < 4 + length) break;
                frames.Add(await TrayProtocol.ReadAsync(reading, TrayDirection.ToService,
                    TimeSpan.FromSeconds(1), CancellationToken.None));
            }
            if (frames.Count > index) return frames[index];
            await Task.Delay(10);
        }
        throw new TimeoutException($"The client did not write frame {index}.");
    }

    private static LocalRuleStore NewStore(out string directory)
    {
        directory = Path.Combine(Path.GetTempPath(), "osra-client-lifecycle", Guid.NewGuid().ToString("N"));
        Directory.CreateDirectory(directory);
        return new LocalRuleStore(NullLogger<LocalRuleStore>.Instance,
            Path.Combine(directory, "rules.db"), Path.Combine(directory, "status.json"));
    }

    private sealed class RefusingClient(int worksAt, DuplexStream stream) : ITrayClient
    {
        private int _tries;
        public int Tries => Volatile.Read(ref _tries);
        public async Task<TrayPipeConnection> ConnectAsync(int sessionId, CancellationToken cancellationToken = default)
        {
            if (Interlocked.Increment(ref _tries) == worksAt)
            {
                await TrayProtocol.WriteAsync(stream, new TrayMessage(TrayMessageKind.hello), TrayDirection.ToService, cancellationToken);
                return new TrayPipeConnection(stream, sessionId, "user");
            }
            throw new UnauthorizedAccessException("The tray pipe server is not the OSRA service.");
        }
        public ValueTask DisposeAsync() => ValueTask.CompletedTask;
    }

    private sealed class Warnings : ILogger<TrayPipeClientWorker>
    {
        public System.Collections.Concurrent.ConcurrentQueue<string> Lines { get; } = new();
        public IDisposable? BeginScope<TState>(TState state) where TState : notnull => null;
        public bool IsEnabled(LogLevel level) => true;
        public void Log<TState>(LogLevel level, EventId id, TState state, Exception? exception, Func<TState, Exception?, string> text)
        {
            if (level >= LogLevel.Warning) Lines.Enqueue(text(state, exception));
        }
    }

    private sealed class FakeClient(params DuplexStream[] streams) : ITrayClient
    {
        private int _index;
        public int Connections { get; private set; }
        public async Task<TrayPipeConnection> ConnectAsync(int sessionId, CancellationToken cancellationToken = default)
        {
            var stream = streams[Math.Min(_index++, streams.Length - 1)];
            Connections++;
            await TrayProtocol.WriteAsync(stream, new TrayMessage(TrayMessageKind.hello), TrayDirection.ToService, cancellationToken);
            return new TrayPipeConnection(stream, sessionId, "user");
        }
        public ValueTask DisposeAsync() => ValueTask.CompletedTask;
    }

    private sealed class DuplexStream : Stream
    {
        private readonly Channel<byte> _incoming = Channel.CreateUnbounded<byte>();
        private readonly MemoryStream _outgoing = new();
        private readonly object _gate = new();
        private bool _closed;
        public bool Closed => _closed;
        public bool EofRead { get; private set; }
        public bool CloseAfterFirstFrame { get; init; }
        public int? CloseAfterFrame { get; init; }
        public override bool CanRead => true;
        public override bool CanSeek => false;
        public override bool CanWrite => true;
        public override long Length => throw new NotSupportedException();
        public override long Position { get => throw new NotSupportedException(); set => throw new NotSupportedException(); }
        public override void Flush() { }
        public override Task FlushAsync(CancellationToken cancellationToken) => Task.CompletedTask;
        public override int Read(byte[] buffer, int offset, int count) => throw new NotSupportedException();
        public override long Seek(long offset, SeekOrigin origin) => throw new NotSupportedException();
        public override void SetLength(long value) => throw new NotSupportedException();
        public override void Write(byte[] buffer, int offset, int count) =>
            WriteAsync(buffer.AsMemory(offset, count), CancellationToken.None).AsTask().GetAwaiter().GetResult();
        public override async Task<int> ReadAsync(byte[] buffer, int offset, int count, CancellationToken cancellationToken)
        {
            try
            {
                buffer[offset] = await _incoming.Reader.ReadAsync(cancellationToken);
                return 1;
            }
            catch (ChannelClosedException)
            {
                EofRead = true;
                return 0;
            }
        }
        public override async ValueTask<int> ReadAsync(Memory<byte> buffer, CancellationToken cancellationToken = default)
        {
            var one = new byte[1];
            var read = await ReadAsync(one, 0, 1, cancellationToken);
            if (read == 1) buffer.Span[0] = one[0];
            return read;
        }
        public override Task WriteAsync(byte[] buffer, int offset, int count, CancellationToken cancellationToken) =>
            WriteAsync(buffer.AsMemory(offset, count), cancellationToken).AsTask();
        public override ValueTask WriteAsync(ReadOnlyMemory<byte> buffer, CancellationToken cancellationToken = default)
        {
            lock (_gate)
            {
                _outgoing.Write(buffer.Span);
                var frames = CompleteFrameCount();
                if (!_closed && (CloseAfterFirstFrame && frames >= 1 || CloseAfterFrame is { } closeAfter && frames >= closeAfter))
                {
                    _closed = true;
                    _incoming.Writer.TryComplete();
                }
            }
            return ValueTask.CompletedTask;
        }

        private int CompleteFrameCount()
        {
            var frames = 0;
            var position = 0;
            while (position + 4 <= _outgoing.Length)
            {
                var length = BitConverter.ToInt32(_outgoing.GetBuffer(), position);
                if (length <= 0 || length > TrayProtocol.MaxFrameBytes || position + 4 + length > _outgoing.Length) break;
                position += 4 + length;
                frames++;
            }
            return frames;
        }
        public async Task WriteToClient(byte[] bytes)
        {
            foreach (var value in bytes) await _incoming.Writer.WriteAsync(value);
        }
        public byte[] Snapshot()
        {
            lock (_gate) return _outgoing.ToArray();
        }
    }
}
