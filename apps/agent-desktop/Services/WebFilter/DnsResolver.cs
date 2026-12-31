using System.Buffers.Binary;
using System.Diagnostics;
using System.Net;
using System.Net.Sockets;
using System.Runtime.InteropServices;

namespace FamilyShield.Agent.Services;

/// <summary>The local resolver as the controller sees it; tests use a fake.</summary>
internal interface IDnsServer : IDisposable
{
    /// <summary>Takes port 53 on this computer only. Throws when another program has it.</summary>
    void Start();

    /// <summary>True when a question sent through the real socket comes back in time.</summary>
    bool Probe(TimeSpan timeout);
}

/// <summary>
/// DNS for this computer, on 127.0.0.1 and ::1 only. It answers what the family's rules decide and passes the rest to
/// the network's own servers. The asked names are never written to a log or a file.
/// </summary>
internal sealed class DnsResolver : IDnsServer
{
    /// <summary>Answered here, without the network, so a lost connection never looks like a broken resolver.</summary>
    internal const string ProbeName = "osra-filter-check.invalid";

    // A question that another server has to answer holds a place meanwhile. Without a free place it is dropped, never
    // queued, and whatever is decided here needs none: too many questions slow the internet down, not the filter.
    private const int MaxWaitingQuestions = 256;
    private const int MaxTcpClients = 32;
    private static readonly TimeSpan UpstreamTimeout = TimeSpan.FromSeconds(2);
    private static readonly TimeSpan TcpIdle = TimeSpan.FromSeconds(10);

    private readonly Func<DnsFilterTable> _table;
    private readonly Func<IReadOnlyList<IPAddress>> _upstreams;
    private readonly Action<DnsDecision, string> _observe;
    private readonly ILogger _log;
    private readonly int _port;
    private readonly Func<byte[], IPAddress, bool, CancellationToken, Task<byte[]?>> _exchange;
    private readonly Func<(TimeSpan Idle, TimeSpan Own)> _processor;
    private readonly CancellationTokenSource _stop = new();
    private readonly SemaphoreSlim _waiting = new(MaxWaitingQuestions);
    private readonly SemaphoreSlim _waitingForOsra = new(8); // so the rules and the alerts still get through
    private readonly SemaphoreSlim _tcpClients = new(MaxTcpClients);
    private readonly List<IDisposable> _sockets = [];
    private int _boundPort;
    private long _received;

    public DnsResolver(
        Func<DnsFilterTable> table,
        Func<IReadOnlyList<IPAddress>> upstreams,
        Action<DnsDecision, string> observe,
        ILogger log,
        int port = 53,
        Func<byte[], IPAddress, bool, CancellationToken, Task<byte[]?>>? exchange = null,
        Func<(TimeSpan Idle, TimeSpan Own)>? processor = null)
    {
        _table = table;
        _upstreams = upstreams;
        _observe = observe;
        _log = log;
        _port = port;
        _exchange = exchange ?? Exchange;
        _processor = processor ?? Processor;
    }

    internal int BoundPort => _boundPort;

    public void Start()
    {
        try
        {
            Listen(IPAddress.Loopback, _port);
            if (Socket.OSSupportsIPv6)
            {
                try
                {
                    Listen(IPAddress.IPv6Loopback, _boundPort);
                }
                catch (SocketException ex) when (ex.SocketErrorCode is SocketError.AddressNotAvailable
                    or SocketError.AddressFamilyNotSupported)
                {
                    _log.LogInformation("IPv6 is off on this computer; the filter answers on IPv4 only");
                }
            }
        }
        catch (Exception ex)
        {
            Dispose();
            if (ex is SocketException { SocketErrorCode: SocketError.AddressAlreadyInUse or SocketError.AccessDenied })
                _log.LogWarning("Port {Port} is already in use by: {Programs}", _port, PortHolders.Names(_port));
            throw;
        }
    }

    public bool Probe(TimeSpan timeout) => ProbeAt(_boundPort, timeout);

    internal bool ProbeAt(int port, TimeSpan timeout)
    {
        try
        {
            // A plain blocking socket: it must work when the thread pool is what has stopped.
            using var socket = new Socket(AddressFamily.InterNetwork, SocketType.Dgram, ProtocolType.Udp);
            socket.Connect(IPAddress.Loopback, port);
            var query = DnsMessage.Query(Random.Shared.Next(ushort.MaxValue), ProbeName, DnsMessage.TypeA);
            var buffer = new byte[512];
            var before = Interlocked.Read(ref _received);
            var asked = 0;
            var load = _processor();
            var watch = Stopwatch.StartNew();
            while (watch.Elapsed < timeout)
            {
                socket.ReceiveTimeout = (int)Math.Clamp((timeout - watch.Elapsed).TotalMilliseconds, 1, 250);
                socket.Send(query);
                asked++;
                try
                {
                    var length = socket.Receive(buffer);
                    if (DnsMessage.Answers(buffer.AsSpan(0, length), query, DnsMessage.ParseQuestion(query)!)
                        && DnsMessage.ResponseCode(buffer) == DnsMessage.NoError) return true;
                }
                catch (SocketException ex) when (ex.SocketErrorCode == SocketError.TimedOut)
                {
                    // Ask again: Windows drops questions when too many arrive at once.
                }
            }
            // Busy is not broken: it took other questions meanwhile, more than the ones from here.
            return Interlocked.Read(ref _received) - before > asked || HadNoTurn(load, watch.Elapsed);
        }
        catch (Exception ex) when (ex is SocketException or ObjectDisposedException)
        {
            return false;
        }
    }

    /// <summary>
    /// True when other programs kept the whole processor busy, so that this one hardly ran. Then the missing answer says
    /// nothing about the resolver. One that hangs in a loop uses the processor itself, and does not count.
    /// </summary>
    private bool HadNoTurn((TimeSpan Idle, TimeSpan Own) before, TimeSpan elapsed)
    {
        var now = _processor();
        return now.Idle - before.Idle < elapsed * Environment.ProcessorCount * 0.05 && now.Own - before.Own < elapsed * 0.5;
    }

    private static (TimeSpan Idle, TimeSpan Own) Processor()
    {
        using var me = Process.GetCurrentProcess();
        // Unknown counts as idle, so the filter then opens as before.
        return (GetSystemTimes(out var idle, out _, out _) ? TimeSpan.FromTicks(idle) : TimeSpan.FromTicks(DateTime.UtcNow.Ticks * Environment.ProcessorCount),
            me.TotalProcessorTime);
    }

    /// <summary>Each in units of 100 nanoseconds, added up over all processors.</summary>
    [DllImport("kernel32.dll")]
    private static extern bool GetSystemTimes(out long idle, out long kernel, out long user);

    /// <summary>One question, one answer; null when it is not a question at all, or when too many wait already.</summary>
    internal async Task<byte[]?> AnswerAsync(byte[] query, bool tcp, CancellationToken ct)
    {
        if (DnsMessage.ParseQuestion(query) is not { } question) return null;
        if (question.Name.Equals(ProbeName, StringComparison.OrdinalIgnoreCase)) return DnsMessage.Sink(query, question);
        var table = _table();
        var decision = table.Decide(question.Name);
        if (decision.Reason.Length > 0 && question.Type is DnsMessage.TypeA or DnsMessage.TypeAaaa) _observe(decision, question.Name);
        switch (decision.Action)
        {
            case DnsAction.Sink:
                return DnsMessage.Sink(query, question);
            case DnsAction.NxDomain:
                return DnsMessage.Empty(query, question, DnsMessage.NameError);
            case DnsAction.Rewrite when question.Type is not (DnsMessage.TypeA or DnsMessage.TypeAaaa):
                // Type 65 can carry the real address, so it gets an empty answer.
                return DnsMessage.Empty(query, question, DnsMessage.NoError);
        }

        var places = table.IsOsraServer(question.Name) ? _waitingForOsra : _waiting;
        if (!places.Wait(0)) return null;
        try
        {
            if (decision.Action == DnsAction.Rewrite)
            {
                var ask = DnsMessage.Query(Random.Shared.Next(ushort.MaxValue), decision.Target!, question.Type);
                var answer = await AskUpstreamAsync(ask, tcp: false, ct);
                // No answer for the enforcement host is a failure. The unprotected address is never the way out.
                return answer is null || DnsMessage.ResponseCode(answer) != DnsMessage.NoError
                    ? DnsMessage.Empty(query, question, DnsMessage.ServerFailure)
                    : DnsMessage.Rewrite(query, question, decision.Target!, DnsMessage.Addresses(answer, question.Type));
            }
            return await AskUpstreamAsync(query, tcp, ct) ?? DnsMessage.Empty(query, question, DnsMessage.ServerFailure);
        }
        finally
        {
            places.Release();
        }
    }

    private async Task<byte[]?> AskUpstreamAsync(byte[] query, bool tcp, CancellationToken ct)
    {
        var question = DnsMessage.ParseQuestion(query)!;
        byte[]? refused = null;
        foreach (var server in _upstreams())
        {
            using var timeout = CancellationTokenSource.CreateLinkedTokenSource(ct);
            timeout.CancelAfter(UpstreamTimeout);
            try
            {
                var answer = await _exchange(query, server, tcp, timeout.Token);
                if (answer is null || !DnsMessage.Answers(answer, query, question)) continue;
                if (DnsMessage.ResponseCode(answer) is DnsMessage.NoError or DnsMessage.NameError) return answer;
                refused ??= answer;
            }
            catch (Exception ex) when (ex is SocketException or IOException or OperationCanceledException
                && !ct.IsCancellationRequested)
            {
                // The next server.
            }
        }
        return refused;
    }

    private static async Task<byte[]?> Exchange(byte[] query, IPAddress server, bool tcp, CancellationToken ct)
    {
        using var socket = new Socket(server.AddressFamily, tcp ? SocketType.Stream : SocketType.Dgram,
            tcp ? ProtocolType.Tcp : ProtocolType.Udp);
        // Connected, so only this server can answer, from a new random port each time.
        await socket.ConnectAsync(new IPEndPoint(server, 53), ct);
        if (tcp)
        {
            using var stream = new NetworkStream(socket);
            await WriteFramedAsync(stream, query, ct);
            return await ReadFramedAsync(stream, ct);
        }
        await socket.SendAsync(query, ct);
        var question = DnsMessage.ParseQuestion(query)!;
        var buffer = new byte[ushort.MaxValue];
        while (true)
        {
            var length = await socket.ReceiveAsync(buffer, ct);
            if (DnsMessage.Answers(buffer.AsSpan(0, length), query, question)) return buffer[..length];
        }
    }

    private void Listen(IPAddress address, int port)
    {
        var udp = new Socket(address.AddressFamily, SocketType.Dgram, ProtocolType.Udp)
        {
            ExclusiveAddressUse = true,
            ReceiveBufferSize = 1 << 20,
        };
        _sockets.Add(udp);
        if (OperatingSystem.IsWindows())
        {
            // SIO_UDP_CONNRESET off: a client that went away must not end the receive loop.
            udp.IOControl(unchecked((int)0x9800000C), [0, 0, 0, 0], null);
        }
        udp.Bind(new IPEndPoint(address, port));
        if (_boundPort == 0) _boundPort = ((IPEndPoint)udp.LocalEndPoint!).Port;

        var tcp = new Socket(address.AddressFamily, SocketType.Stream, ProtocolType.Tcp) { ExclusiveAddressUse = true };
        _sockets.Add(tcp);
        tcp.Bind(new IPEndPoint(address, _boundPort));
        tcp.Listen(64);

        _ = Task.Run(() => ServeUdpAsync(udp));
        _ = Task.Run(() => ServeTcpAsync(tcp));
    }

    private async Task ServeUdpAsync(Socket socket)
    {
        // As large as a message can be: a larger one than the buffer would be an error each time.
        var buffer = new byte[ushort.MaxValue];
        var v4 = socket.AddressFamily == AddressFamily.InterNetwork;
        var any = new IPEndPoint(v4 ? IPAddress.Any : IPAddress.IPv6Any, 0);
        while (!_stop.IsCancellationRequested)
        {
            try
            {
                var received = await socket.ReceiveFromAsync(buffer, SocketFlags.None, any, _stop.Token);
                if (v4) Interlocked.Increment(ref _received);
                // What is decided here is answered before the next question is read. The others go on by themselves.
                _ = ReplyAsync(socket, buffer[..received.ReceivedBytes], received.RemoteEndPoint);
            }
            catch (Exception ex) when (ex is ObjectDisposedException or OperationCanceledException)
            {
                return;
            }
            catch (SocketException)
            {
                await Task.Delay(50);
            }
        }
    }

    private async Task ReplyAsync(Socket socket, byte[] query, EndPoint asker)
    {
        try
        {
            if (await AnswerAsync(query, tcp: false, _stop.Token) is { } answer)
                await socket.SendToAsync(answer, SocketFlags.None, asker, _stop.Token);
        }
        catch (Exception ex) when (ex is SocketException or ObjectDisposedException or OperationCanceledException)
        {
            // The asker has gone, or the filter stops.
        }
        catch (Exception ex)
        {
            _log.LogError("A DNS question failed: {Error}", ex.GetType().Name);
        }
    }

    private async Task ServeTcpAsync(Socket listener)
    {
        while (!_stop.IsCancellationRequested)
        {
            try
            {
                var client = await listener.AcceptAsync(_stop.Token);
                if (_tcpClients.Wait(0)) _ = ServeTcpClientAsync(client);
                else client.Dispose();
            }
            catch (Exception ex) when (ex is ObjectDisposedException or OperationCanceledException)
            {
                return;
            }
            catch (SocketException)
            {
                await Task.Delay(50);
            }
        }
    }

    private async Task ServeTcpClientAsync(Socket client)
    {
        try
        {
            using var stream = new NetworkStream(client, ownsSocket: true);
            while (true)
            {
                using var reading = CancellationTokenSource.CreateLinkedTokenSource(_stop.Token);
                reading.CancelAfter(TcpIdle);
                if (await ReadFramedAsync(stream, reading.Token) is not { } query) return;
                if (await AnswerAsync(query, tcp: true, _stop.Token) is not { } answer) return;
                using var writing = CancellationTokenSource.CreateLinkedTokenSource(_stop.Token);
                writing.CancelAfter(TcpIdle);
                await WriteFramedAsync(stream, answer, writing.Token);
            }
        }
        catch (Exception ex) when (ex is IOException or SocketException or ObjectDisposedException or OperationCanceledException)
        {
            // The asker has gone, or the filter stops.
        }
        catch (Exception ex)
        {
            _log.LogError("A DNS question failed: {Error}", ex.GetType().Name);
        }
        finally
        {
            client.Dispose();
            _tcpClients.Release();
        }
    }

    private static async Task WriteFramedAsync(Stream stream, byte[] message, CancellationToken ct)
    {
        var framed = new byte[message.Length + 2];
        BinaryPrimitives.WriteUInt16BigEndian(framed, (ushort)message.Length);
        message.CopyTo(framed, 2);
        await stream.WriteAsync(framed, ct);
    }

    private static async Task<byte[]?> ReadFramedAsync(Stream stream, CancellationToken ct)
    {
        var header = new byte[2];
        if (await stream.ReadAtLeastAsync(header, 2, throwOnEndOfStream: false, ct) < 2) return null;
        var message = new byte[BinaryPrimitives.ReadUInt16BigEndian(header)];
        await stream.ReadExactlyAsync(message, ct);
        return message;
    }

    public void Dispose()
    {
        _stop.Cancel();
        foreach (var socket in _sockets) socket.Dispose();
        _sockets.Clear();
    }
}
