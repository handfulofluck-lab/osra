using System.Net;
using System.Net.Security;
using System.Net.Sockets;
using System.Runtime.InteropServices;
using System.Security.Cryptography.X509Certificates;
using System.Text;
using FamilyShield.Agent.Services;
using Microsoft.Extensions.Logging.Abstractions;
using Microsoft.Win32;

// #624, only for run-windows-web-filter.ps1 on a disposable runner: writes a family's rules into the service's own
// store, as if the server had sent them. Arguments: <agent.db> <enrollment id> <blocked,sites> <allowed,sites>, and with
// a change of the family's plan (#2024) also <paused|running|ended> <version>.
// "limit" <agent.db> <enrollment id> writes a daily limit that is used up, and "more" <agent.db> <enrollment id> <extra> <used> adds minutes to both.
// More uses, most of them in the child's account: "flood" keeps the filter busy, "link" makes a registry link, "listen"
// tries to take a port, "ask" asks a DNS server, "why" says how Windows refuses that question, "rule" puts the filter's firewall rule in place around this program, "hold" puts the rules
// for an update in place, "answers" asks Windows for a name the whole time, and
// "api" stands in for OSRA's server on the runner and writes down the alerts that it gets; with a file it also hands out the
// commands in it and writes down the receipts. "screen" (Screen.cs) is the eyes and hands at the lock page. "vpn" is the other end of a VPN
// that somebody makes in Windows' own settings.
if (args is ["flood", var kind, var seconds, var site, var outside]) return await Load.Run(kind, int.Parse(seconds), site, outside);
if (args is ["link", var link, var target]) return Link.Create(link, target);
if (args is ["listen", var address, var time]) return Ports.Listen(address, int.Parse(time));
if (args is ["ask", var server, var name]) return Load.AskOnce(server, name);
if (args is ["why", var server2, var name2]) return Load.SayWhy(server2, name2);
if (args is ["vpn", var here, var certificate2]) return await Vpn.Run(here, certificate2);
if (args is ["api", var certificate]) return await Api.Run(certificate, null);
if (args is ["api", var certificate3, var commands]) return await Api.Run(certificate3, commands);
if (args is ["screen", ..]) return Screen.Run(args[1..]);
if (args is ["rule", var time2])
{
    var firewall = new WfpFirewall(NullLogger.Instance);
    firewall.Apply();
    Console.WriteLine($"rule={firewall.IsActive()}");
    Thread.Sleep(TimeSpan.FromSeconds(int.Parse(time2)));
    firewall.Release();
    return 0;
}
if (args is ["hold", var service])
{
    // As the service does it directly before an update.
    new UpdateStarts(new WindowsMachineRegistry()).Begin();
    new WfpFirewall(NullLogger.Instance, service).Hold();
    return 0;
}
if (args is ["pretend", var name5])
{
    // Another program that says what the service says to the removal, for as long as it runs.
    while (true)
    {
        await using var pipe = new System.IO.Pipes.NamedPipeServerStream(name5, System.IO.Pipes.PipeDirection.InOut, 1,
            System.IO.Pipes.PipeTransmissionMode.Byte, System.IO.Pipes.PipeOptions.Asynchronous);
        await pipe.WaitForConnectionAsync();
        try
        {
            await pipe.WriteAsync("OSRA 1"u8.ToArray());
            Console.WriteLine($"asked, and got {await pipe.ReadAsync(new byte[64])} bytes");
        }
        catch (IOException)
        {
            Console.WriteLine("asked, and got 0 bytes");
        }
    }
}
if (args is ["answers", var name4, var stopFile])
{
    // Asks Windows for a name until the file is there, and ends with 1 if it ever got a real address.
    var (asked, got) = (0, false);
    while (!File.Exists(stopFile))
    {
        try
        {
            asked++;
            got |= Dns.GetHostAddresses(name4).Any(a => !a.Equals(IPAddress.Any) && !a.Equals(IPAddress.IPv6Any));
        }
        catch (SocketException)
        {
            // no answer
        }
        Thread.Sleep(100);
    }
    Console.WriteLine($"asked={asked}");
    return got ? 1 : 0;
}
if (args is ["limit", var path, var pairing])
{
    // One minute a day, and five are used.
    using var limited = new LocalRuleStore(NullLogger<LocalRuleStore>.Instance, path, Path.Combine(Path.GetTempPath(), "osra-probe-status.json"));
    if (limited.CommittedEnrollmentId() != pairing) return 66;
    limited.Sync(new RuleSetDto { ScreenTime = new ScreenTimeRuleDto { DailyLimitMinutes = 1 } });
    limited.AddAppMinutes("made-up", 5);
    return 0;
}
if (args is ["more", var path2, var pairing2, var extra, var used])
{
    // What a parent gives and what is used, while the service runs.
    using var counted = new LocalRuleStore(NullLogger<LocalRuleStore>.Instance, path2, Path.Combine(Path.GetTempPath(), "osra-probe-status.json"));
    if (counted.CommittedEnrollmentId() != pairing2) return 66;
    counted.AddBonusMinutes(int.Parse(extra));
    counted.AddAppMinutes("made-up", int.Parse(used));
    return 0;
}
if (args.Length is not (4 or 6)) return 64;
using var store = new LocalRuleStore(NullLogger<LocalRuleStore>.Instance, args[0], Path.Combine(Path.GetTempPath(), "osra-probe-status.json"));
store.Initialize();
if (store.CommittedEnrollmentId() != args[1]) store.CommitEnrollmentBoundary(args[1], hasFractionalCarry: false);
var stored = args is [_, _, _, _, "ended", _] ? store.EndProtection() : store.Sync(new RuleSetDto
{
    Service = args.Length == 6 ? args[4] : null,
    ServiceVersion = args.Length == 6 ? int.Parse(args[5]) : null,
    WebFilter = new WebFilterRuleDto
    {
        BlockedDomains = [.. args[2].Split(',', StringSplitOptions.RemoveEmptyEntries)],
        AllowedDomains = [.. args[3].Split(',', StringSplitOptions.RemoveEmptyEntries)],
        SafeSearchEnforced = true,
    },
});
if (!stored) return 65;
Console.WriteLine("OSRA_RULES_WRITTEN");
return 0;

/// <summary>Keeps the filter as busy as it can, and asks each half second whether it still holds.</summary>
internal static class Load
{
    private static readonly IPEndPoint Local = new(IPAddress.Loopback, 53);
    private static long _sent, _answered, _opened;

    public static int AskOnce(string server, string name)
    {
        Console.WriteLine($"answer={Ask(new IPEndPoint(IPAddress.Parse(server), 53), name, 5000) is not null}");
        return 0;
    }

    public static int SayWhy(string server, string name)
    {
        var at = new IPEndPoint(IPAddress.Parse(server), 53);
        using var socket = new Socket(at.AddressFamily, SocketType.Dgram, ProtocolType.Udp) { ReceiveTimeout = 5000 };
        try
        {
            socket.Connect(at);
            socket.Send(Question(name));
            socket.Receive(new byte[4096]);
            Console.WriteLine("why=Answered");
        }
        catch (SocketException ex)
        {
            Console.WriteLine($"why={ex.SocketErrorCode}");
        }
        return 0;
    }

    public static async Task<int> Run(string kind, int seconds, string blocked, string outside)
    {
        using var stop = new CancellationTokenSource(TimeSpan.FromSeconds(seconds));
        var work = kind switch
        {
            "tcp" => Enumerable.Range(0, 300).Select(_ => Task.Run(() => HoldConnection(blocked, stop.Token))).ToArray(),
            "slow" => [Task.Run(() => AskManyNames(stop.Token))],
            "fast" => [.. Enumerable.Range(0, 2).Select(_ => Task.Run(() => AskWithoutPause(Question(blocked), stop.Token)))],
            // The largest message there can be, all of it one name of one-letter parts. DNS allows 255 bytes.
            "names" => [.. Enumerable.Range(0, 2).Select(_ => Task.Run(() =>
                AskWithoutPause(Question(string.Join('.', Enumerable.Repeat("a", 32740))), stop.Token)))],
            // Every processor, with the highest priority that a standard account may choose.
            "busy" => HoldProcessor(seconds),
            _ => throw new ArgumentException(kind),
        };
        int checks = 0, held = 0, wrong = 0, leaks = 0;
        // By the clock and on this thread: with the processor taken, timers and other threads may not get a turn.
        if (kind == "busy") Thread.CurrentThread.Priority = ThreadPriority.Highest;
        for (var end = Environment.TickCount64 + seconds * 1000L; Environment.TickCount64 < end;)
        {
            checks++;
            if (Ask(new IPEndPoint(IPAddress.Parse(outside), 53), blocked, 1000) is not null) leaks++;
            byte[]? answer = null;
            for (var i = 0; i < 4 && answer is null; i++) answer = Ask(Local, blocked, 250);
            if (answer is not null && answer.AsSpan(^4..).SequenceEqual(new byte[4])) held++;
            else if (answer is not null) wrong++;
            Thread.Sleep(500);
        }
        await Task.WhenAll(work);
        Console.WriteLine($"sent={_sent} answered={_answered} opened={_opened} checks={checks} held={held} wrong={wrong} leaks={leaks}");
        return 0;
    }

    private static Task[] HoldProcessor(int seconds)
    {
        using (var me = System.Diagnostics.Process.GetCurrentProcess()) me.PriorityClass = System.Diagnostics.ProcessPriorityClass.High;
        var end = Environment.TickCount64 + seconds * 1000L;
        for (var i = 0; i < Environment.ProcessorCount; i++)
            new Thread(() => { while (Environment.TickCount64 < end) Thread.SpinWait(1000); })
            {
                IsBackground = true, Priority = ThreadPriority.Highest,
            }.Start();
        return [];
    }

    private static async Task HoldConnection(string name, CancellationToken stop)
    {
        while (!stop.IsCancellationRequested)
        {
            try
            {
                using var client = new TcpClient();
                await client.ConnectAsync(Local, stop);
                Interlocked.Increment(ref _opened);
                var query = Question(name);
                var framed = new byte[query.Length + 2];
                framed[1] = (byte)query.Length;
                query.CopyTo(framed, 2);
                var buffer = new byte[512];
                while (true)
                {
                    await client.GetStream().WriteAsync(framed, stop);
                    if (await client.GetStream().ReadAsync(buffer, stop) == 0) break;
                    await Task.Delay(3000, stop);
                }
                await Task.Delay(200, stop);
            }
            catch (Exception ex) when (ex is SocketException or IOException or OperationCanceledException)
            {
                await Task.Delay(200, CancellationToken.None);
            }
        }
    }

    // New names, so that each one waits for the network's own server, which never answers in this test.
    private static async Task AskManyNames(CancellationToken stop)
    {
        using var udp = new UdpClient();
        udp.Connect(Local);
        var reading = Task.Run(async () =>
        {
            while (!stop.IsCancellationRequested)
            {
                try
                {
                    await udp.ReceiveAsync(stop);
                    _answered++;
                }
                catch (Exception ex) when (ex is SocketException or OperationCanceledException)
                {
                }
            }
        });
        while (!stop.IsCancellationRequested)
        {
            for (var i = 0; i < 10; i++)
            {
                await udp.SendAsync(Question($"n{_sent++}.invalid"));
            }
            await Task.Delay(20, CancellationToken.None);
        }
        await reading;
    }

    private static void AskWithoutPause(byte[] query, CancellationToken stop)
    {
        using var socket = new Socket(AddressFamily.InterNetwork, SocketType.Dgram, ProtocolType.Udp);
        socket.Connect(Local);
        while (!stop.IsCancellationRequested)
        {
            try
            {
                socket.Send(query);
                Interlocked.Increment(ref _sent);
            }
            catch (SocketException)
            {
            }
        }
    }

    private static byte[]? Ask(IPEndPoint server, string name, int milliseconds)
    {
        using var socket = new Socket(server.AddressFamily, SocketType.Dgram, ProtocolType.Udp) { ReceiveTimeout = milliseconds };
        try
        {
            socket.Connect(server);
            socket.Send(Question(name));
            var buffer = new byte[4096];
            return buffer[..socket.Receive(buffer)];
        }
        catch (SocketException)
        {
            return null;
        }
    }

    private static byte[] Question(string name)
    {
        var bytes = new List<byte> { 0, 7, 1, 0, 0, 1, 0, 0, 0, 0, 0, 0 };
        foreach (var label in name.Split('.'))
        {
            bytes.Add((byte)label.Length);
            bytes.AddRange(Encoding.ASCII.GetBytes(label));
        }
        return [.. bytes, 0, 0, 1, 0, 1];
    }
}

/// <summary>
/// Takes alerts and refuses everything else, so that the rules in the store stay. Runs until it is stopped.
/// </summary>
internal static class Api
{
    public static async Task<int> Run(string thumbprint, string? commands)
    {
        using var store = new X509Store(StoreName.My, StoreLocation.LocalMachine);
        store.Open(OpenFlags.ReadOnly);
        using var certificate = store.Certificates.Find(X509FindType.FindByThumbprint, thumbprint, validOnly: false)[0];
        var listener = new TcpListener(IPAddress.Loopback, 443);
        listener.Start();
        Console.WriteLine("api=ready");
        while (true)
        {
            TcpClient accepted;
            try
            {
                accepted = await listener.AcceptTcpClientAsync();
            }
            catch (SocketException ex)
            {
                // The caller was ended before its turn came. That must not end this program for everybody after it.
                Console.WriteLine($"failed at accept: {ex.SocketErrorCode}");
                continue;
            }
            using var client = accepted;
            try
            {
                using var limit = new CancellationTokenSource(5000);
                await using var tls = new SslStream(client.GetStream());
                await tls.AuthenticateAsServerAsync(new SslServerAuthenticationOptions { ServerCertificate = certificate }, limit.Token);
                await Answer(tls, commands, limit.Token);
            }
            catch (Exception ex)
            {
                Console.WriteLine($"failed: {ex.GetType().Name}");
            }
        }
    }

    private static async Task Answer(Stream stream, string? commands, CancellationToken stop)
    {
        var text = "";
        var buffer = new byte[8192];
        var end = -1;
        var length = 0;
        var pieces = false; // a body whose length .NET doesn't know before
        while (end < 0 || (pieces ? !text.EndsWith("\r\n0\r\n\r\n", StringComparison.Ordinal) : text.Length < end + 4 + length))
        {
            var read = await stream.ReadAsync(buffer, stop);
            if (read == 0) break;
            text += Encoding.Latin1.GetString(buffer, 0, read);
            if (end >= 0 || (end = text.IndexOf("\r\n\r\n", StringComparison.Ordinal)) < 0) continue;
            var header = text[..end].Split("\r\n").FirstOrDefault(line => line.StartsWith("Content-Length:", StringComparison.OrdinalIgnoreCase));
            if (header is not null) length = int.Parse(header.Split(':')[1]);
            pieces = text[..end].Contains("Transfer-Encoding: chunked", StringComparison.OrdinalIgnoreCase);
        }
        var alert = text.StartsWith("POST /v1/alerts/internal ", StringComparison.Ordinal);
        if (alert) Console.WriteLine($"alert={text[(end + 4)..]}\ntaken at {DateTime.Now:HH:mm:ss}");
        var path = text.Split(' ', 3) is [_, var asked, _] ? asked : "";
        var receipt = commands is not null && path.EndsWith("/ack", StringComparison.Ordinal);
        if (receipt) Console.WriteLine($"receipt={path.Split('/')[^2]} {text[(end + 4)..].ReplaceLineEndings(" ")}");
        var body = commands is not null && path.Contains("/commands?", StringComparison.Ordinal) ? File.ReadAllText(commands).Trim() : "{}";
        // A pairing that the parent allows at once. Every code will do, and nothing of it is real.
        var (claim, allowed) = (path == "/v1/devices/pair/claim", path == "/v1/devices/pair/claims/ci-claim/poll");
        if (commands is not null && (claim || allowed))
        {
            Console.WriteLine(claim ? "pairing=asked" : "pairing=allowed");
            body = claim ? """{"claimId":"ci-claim","pollSecret":"ci-made-up"}"""
                : """{"token":"ci-made-up","device":{"id":"ci-device"},"childId":"ci-child","hmacSecret":"ci-made-up"}""";
        }
        await stream.WriteAsync(Encoding.ASCII.GetBytes(alert || receipt || body != "{}"
            ? $"HTTP/1.1 {(claim ? "202 Accepted" : allowed ? "201 Created" : "200 OK")}\r\nContent-Type: application/json\r\nContent-Length: {body.Length}\r\nConnection: close\r\n\r\n{body}"
            : "HTTP/1.1 503 Service Unavailable\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"), stop);
    }
}

/// <summary>
/// The server side of an SSTP connection (MS-SSTP), as little of it as Windows needs to connect: one caller at a time, any
/// name and password, and a DNS server inside the tunnel that knows every site, so that it would open a blocked one.
/// </summary>
internal static class Vpn
{
    private static readonly byte[] Caller = [10, 62, 4, 2], Dns = [10, 62, 4, 53], Here = [10, 62, 4, 1], Site = [10, 62, 4, 80];
    private const int Lcp = 0xC021, Password = 0xC023, Ipcp = 0x8021, Ip = 0x0021;
    private const byte Request = 1, Accept = 2, Suggest = 3, Refuse = 4;

    public static async Task<int> Run(string address, string thumbprint)
    {
        using var store = new X509Store(StoreName.My, StoreLocation.LocalMachine);
        store.Open(OpenFlags.ReadOnly);
        using var certificate = store.Certificates.Find(X509FindType.FindByThumbprint, thumbprint, validOnly: false)[0];
        var listener = new TcpListener(IPAddress.Parse(address), 443);
        listener.Start();
        Console.WriteLine("vpn=ready");
        while (true)
        {
            using var client = await listener.AcceptTcpClientAsync();
            try
            {
                await using var tls = new SslStream(client.GetStream());
                await tls.AuthenticateAsServerAsync(new SslServerAuthenticationOptions { ServerCertificate = certificate });
                await Serve(tls);
            }
            catch (Exception ex)
            {
                Console.WriteLine($"ended: {ex.GetType().Name} {ex.Message}");
            }
        }
    }

    private static async Task Serve(Stream stream)
    {
        var header = "";
        var one = new byte[1];
        while (!header.EndsWith("\r\n\r\n", StringComparison.Ordinal) && header.Length < 8192)
        {
            await stream.ReadExactlyAsync(one);
            header += (char)one[0];
        }
        Console.WriteLine($"caller: {header.Split("\r\n")[0]}");
        await stream.WriteAsync(Encoding.ASCII.GetBytes(
            $"HTTP/1.1 200 OK\r\nContent-Length: 18446744073709551615\r\nServer: Microsoft-HTTPAPI/2.0\r\nDate: {DateTime.UtcNow:R}\r\n\r\n"));
        var head = new byte[4];
        var asked = new HashSet<int>();
        while (true)
        {
            await stream.ReadExactlyAsync(head);
            var body = new byte[((head[2] & 0x0F) << 8 | head[3]) - 4];
            await stream.ReadExactlyAsync(body);
            if ((head[1] & 1) == 0)
            {
                await Frame(stream, body, asked);
                continue;
            }
            var type = body[0] << 8 | body[1];
            if (type != 8) Console.WriteLine($"control={type}");
            if (type == 1)
            {
                // "Call connect": accepted, with a number for the proof that the client sends later and nobody checks here.
                byte[] binding = [0, 2, 0, 1, 0, 4, 0, 40, 0, 0, 0, 2, .. System.Security.Cryptography.RandomNumberGenerator.GetBytes(32)];
                await Send(stream, control: true, binding);
            }
            else if (type == 8) await Send(stream, control: true, [0, 9, 0, 0]);
            else if (type == 6) await Send(stream, control: true, [0, 7, 0, 0]);
            if (type is 5 or 6 or 7) return;
        }
    }

    private static async Task Frame(Stream stream, byte[] frame, HashSet<int> asked)
    {
        if (frame is [0xFF, 0x03, ..]) frame = frame[2..];
        var protocol = frame[0] << 8 | frame[1];
        var data = frame[2..];
        if (protocol == Ip)
        {
            await AnswerName(stream, data);
            return;
        }
        if (protocol is not (Lcp or Password or Ipcp))
        {
            await Ppp(stream, Lcp, 8, 9, frame); // "I don't speak that"
            return;
        }
        var (code, id, rest) = (data[0], data[1], data[4..(data[2] << 8 | data[3])]);
        Console.WriteLine($"ppp={protocol:x4} code={code}");
        if (protocol == Password && code == Request)
        {
            await Ppp(stream, Password, Accept, id, [0]);
        }
        else if (protocol != Password && code == Request)
        {
            await AnswerOptions(stream, protocol, id, rest);
            // Our own request goes out once, after the first of Windows. It throws away an earlier one, and begins again at a
            // second one. "C0 23" asks for a plain password; the tunnel is encrypted.
            if (asked.Add(protocol)) await Ppp(stream, protocol, Request, 1, protocol == Lcp ? [3, 4, 0xC0, 0x23] : [3, 6, .. Here]);
        }
        else if (protocol == Lcp && code == 5) await Ppp(stream, Lcp, 6, id, []);
        else if (protocol == Lcp && code == 9) await Ppp(stream, Lcp, 10, id, [0, 0, 0, 0]);
    }

    private static async Task AnswerOptions(Stream stream, int protocol, byte id, byte[] options)
    {
        List<byte> refused = [], suggested = [];
        for (var i = 0; i + 1 < options.Length && options[i + 1] >= 2; i += options[i + 1])
        {
            var option = options[i..(i + options[i + 1])];
            var wanted = (protocol, option[0]) switch { (Ipcp, 3) => Caller, (Ipcp, 0x81) => Dns, _ => null };
            if (wanted is not null)
            {
                if (!option.AsSpan(2).SequenceEqual(wanted)) suggested.AddRange([option[0], 6, .. wanted]);
            }
            else if (protocol != Lcp || option[0] is not (1 or 5)) refused.AddRange(option);
        }
        if (refused.Count > 0) await Ppp(stream, protocol, Refuse, id, [.. refused]);
        else if (suggested.Count > 0) await Ppp(stream, protocol, Suggest, id, [.. suggested]);
        else await Ppp(stream, protocol, Accept, id, options);
    }

    private static async Task AnswerName(Stream stream, byte[] packet)
    {
        var start = (packet[0] & 0x0F) * 4;
        if (packet[0] >> 4 != 4 || packet[9] != 17 || !packet.AsSpan(16, 4).SequenceEqual(Dns) || packet[start + 2] != 0 || packet[start + 3] != 53) return;
        var question = packet[(start + 8)..];
        var name = new StringBuilder();
        var at = 12;
        for (; question[at] != 0; at += question[at] + 1) name.Append(Encoding.ASCII.GetString(question, at + 1, question[at])).Append('.');
        at += 5; // the end of the name, its type and its class
        var address = question[at - 3] == 1;
        Console.WriteLine($"asked={name}");
        byte[] answer = [question[0], question[1], 0x81, 0x80, 0, 1, 0, (byte)(address ? 1 : 0), 0, 0, 0, 0, .. question[12..at]];
        if (address) answer = [.. answer, 0xC0, 12, 0, 1, 0, 1, 0, 0, 0, 5, 0, 4, .. Site];
        var length = 28 + answer.Length;
        byte[] reply =
        [
            0x45, 0, (byte)(length >> 8), (byte)length, 0, 0, 0, 0, 64, 17, 0, 0, .. Dns, .. packet[12..16],
            0, 53, packet[start], packet[start + 1], (byte)((length - 20) >> 8), (byte)(length - 20), 0, 0, .. answer,
        ];
        var sum = 0;
        for (var i = 0; i < 20; i += 2) sum += reply[i] << 8 | reply[i + 1];
        while (sum > 0xFFFF) sum = (sum & 0xFFFF) + (sum >> 16);
        reply[10] = (byte)(~sum >> 8);
        reply[11] = (byte)~sum;
        await Send(stream, control: false, [0xFF, 0x03, 0, (byte)Ip, .. reply]);
    }

    private static Task Ppp(Stream stream, int protocol, byte code, byte id, byte[] data)
    {
        var length = data.Length + 4;
        return Send(stream, control: false,
            [0xFF, 0x03, (byte)(protocol >> 8), (byte)protocol, code, id, (byte)(length >> 8), (byte)length, .. data]);
    }

    private static async Task Send(Stream stream, bool control, byte[] body)
    {
        var length = body.Length + 4;
        await stream.WriteAsync((byte[])[0x10, (byte)(control ? 1 : 0), (byte)(length >> 8), (byte)length, .. body]);
        await stream.FlushAsync();
    }
}

/// <summary>Takes port 53 as an ordinary program would, and says for UDP and TCP whether Windows allowed it.</summary>
internal static class Ports
{
    public static int Listen(string address, int seconds)
    {
        var at = new IPEndPoint(IPAddress.Parse(address), 53);
        using var udp = new Socket(at.AddressFamily, SocketType.Dgram, ProtocolType.Udp);
        using var tcp = new Socket(at.AddressFamily, SocketType.Stream, ProtocolType.Tcp);
        Console.WriteLine($"udp={Take(udp, at)} tcp={Take(tcp, at)}");
        Thread.Sleep(TimeSpan.FromSeconds(seconds));
        return 0;
    }

    private static string Take(Socket socket, IPEndPoint at)
    {
        try
        {
            socket.Bind(at);
            if (socket.SocketType == SocketType.Stream) socket.Listen();
            return "taken";
        }
        catch (SocketException ex)
        {
            return ex.SocketErrorCode.ToString();
        }
    }
}

/// <summary>A registry link in this account that points to another key.</summary>
internal static class Link
{
    public static int Create(string path, string target)
    {
        Registry.CurrentUser.CreateSubKey(path[..path.LastIndexOf('\\')]).Dispose();
        const uint createLink = 2, setValue = 2, linkAccess = 0x20;
        var result = RegCreateKeyExW(unchecked((nint)(int)0x80000001), path, 0, null, createLink, setValue | linkAccess, 0, out var key, out _);
        if (result == 0)
        {
            var value = Encoding.Unicode.GetBytes(target);
            result = RegSetValueExW(key, "SymbolicLinkValue", 0, 6, value, value.Length);
            _ = RegCloseKey(key);
        }
        Console.WriteLine($"link={result}");
        return result;
    }

    [DllImport("advapi32.dll", CharSet = CharSet.Unicode, ExactSpelling = true)]
    private static extern int RegCreateKeyExW(nint root, string path, int reserved, string? type, uint options, uint access,
        nint security, out nint key, out int disposition);

    [DllImport("advapi32.dll", CharSet = CharSet.Unicode, ExactSpelling = true)]
    private static extern int RegSetValueExW(nint key, string name, int reserved, int type, byte[] data, int size);

    [DllImport("advapi32.dll")]
    private static extern int RegCloseKey(nint key);
}
