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
// More uses, most of them in the child's account: "flood" keeps the filter busy, "link" makes a registry link, "listen"
// tries to take a port, "ask" asks a DNS server, "rule" puts the filter's firewall rule in place around this program, and
// "api" stands in for OSRA's server on the runner and writes down the alerts that it gets.
if (args is ["flood", var kind, var seconds, var site, var outside]) return await Load.Run(kind, int.Parse(seconds), site, outside);
if (args is ["link", var link, var target]) return Link.Create(link, target);
if (args is ["listen", var address, var time]) return Ports.Listen(address, int.Parse(time));
if (args is ["ask", var server, var name]) return Load.AskOnce(server, name);
if (args is ["api", var certificate]) return await Api.Run(certificate);
if (args is ["rule", var time2])
{
    var firewall = new WfpFirewall(NullLogger.Instance);
    firewall.Apply();
    Console.WriteLine($"rule={firewall.IsActive()}");
    Thread.Sleep(TimeSpan.FromSeconds(int.Parse(time2)));
    firewall.Release();
    return 0;
}
if (args.Length is not (4 or 6)) return 64;
using var store = new LocalRuleStore(NullLogger<LocalRuleStore>.Instance, args[0], Path.Combine(Path.GetTempPath(), "osra-probe-status.json"));
store.Initialize();
if (store.CommittedEnrollmentId() != args[1]) store.CommitEnrollmentBoundary(args[1], hasFractionalCarry: false);
var stored = store.Sync(new RuleSetDto
{
    LocalProtectionEnded = args.Length == 6 && args[4] == "ended",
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
    public static async Task<int> Run(string thumbprint)
    {
        using var store = new X509Store(StoreName.My, StoreLocation.LocalMachine);
        store.Open(OpenFlags.ReadOnly);
        using var certificate = store.Certificates.Find(X509FindType.FindByThumbprint, thumbprint, validOnly: false)[0];
        var listener = new TcpListener(IPAddress.Loopback, 443);
        listener.Start();
        Console.WriteLine("api=ready");
        while (true)
        {
            using var client = await listener.AcceptTcpClientAsync();
            try
            {
                using var limit = new CancellationTokenSource(5000);
                await using var tls = new SslStream(client.GetStream());
                await tls.AuthenticateAsServerAsync(new SslServerAuthenticationOptions { ServerCertificate = certificate }, limit.Token);
                await Answer(tls, limit.Token);
            }
            catch (Exception ex)
            {
                Console.WriteLine($"failed: {ex.GetType().Name}");
            }
        }
    }

    private static async Task Answer(Stream stream, CancellationToken stop)
    {
        var text = "";
        var buffer = new byte[8192];
        var end = -1;
        var length = 0;
        while (end < 0 || text.Length < end + 4 + length)
        {
            var read = await stream.ReadAsync(buffer, stop);
            if (read == 0) break;
            text += Encoding.Latin1.GetString(buffer, 0, read);
            if (end >= 0 || (end = text.IndexOf("\r\n\r\n", StringComparison.Ordinal)) < 0) continue;
            var header = text[..end].Split("\r\n").FirstOrDefault(line => line.StartsWith("Content-Length:", StringComparison.OrdinalIgnoreCase));
            if (header is not null) length = int.Parse(header.Split(':')[1]);
        }
        var alert = text.StartsWith("POST /v1/alerts/internal ", StringComparison.Ordinal);
        if (alert) Console.WriteLine($"alert={text[(end + 4)..]}");
        await stream.WriteAsync(Encoding.ASCII.GetBytes(alert
            ? "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: 2\r\nConnection: close\r\n\r\n{}"
            : "HTTP/1.1 503 Service Unavailable\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"), stop);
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
