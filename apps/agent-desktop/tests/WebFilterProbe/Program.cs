using System.Net;
using System.Net.Sockets;
using System.Runtime.InteropServices;
using System.Text;
using FamilyShield.Agent.Services;
using Microsoft.Extensions.Logging.Abstractions;
using Microsoft.Win32;

// #624, only for run-windows-web-filter.ps1 on a disposable runner: writes a family's rules into the service's own
// store, as if the server had sent them. Arguments: <agent.db> <enrollment id> <blocked,sites> <allowed,sites>, and with
// a change of the family's plan (#2024) also <paused|running> <version>.
// Two more uses, both run in the child's account: "flood" keeps the filter busy, "link" makes a registry link.
if (args is ["flood", var kind, var seconds, var site, var outside]) return await Load.Run(kind, int.Parse(seconds), site, outside);
if (args is ["link", var link, var target]) return Link.Create(link, target);
if (args.Length is not (4 or 6)) return 64;
using var store = new LocalRuleStore(NullLogger<LocalRuleStore>.Instance, args[0], Path.Combine(Path.GetTempPath(), "osra-probe-status.json"));
store.Initialize();
if (store.CommittedEnrollmentId() != args[1]) store.CommitEnrollmentBoundary(args[1], hasFractionalCarry: false);
var stored = store.Sync(new RuleSetDto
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
            _ => throw new ArgumentException(kind),
        };
        int checks = 0, held = 0, wrong = 0, leaks = 0;
        while (!stop.IsCancellationRequested)
        {
            checks++;
            if (await Ask(new IPEndPoint(IPAddress.Parse(outside), 53), blocked, 1000) is not null) leaks++;
            byte[]? answer = null;
            for (var i = 0; i < 4 && answer is null; i++) answer = await Ask(Local, blocked, 250);
            if (answer is not null && answer.AsSpan(^4..).SequenceEqual(new byte[4])) held++;
            else if (answer is not null) wrong++;
            await Task.Delay(500);
        }
        await Task.WhenAll(work);
        Console.WriteLine($"sent={_sent} answered={_answered} opened={_opened} checks={checks} held={held} wrong={wrong} leaks={leaks}");
        return 0;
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

    private static async Task<byte[]?> Ask(IPEndPoint server, string name, int milliseconds)
    {
        using var udp = new UdpClient();
        using var timeout = new CancellationTokenSource(milliseconds);
        try
        {
            udp.Connect(server);
            await udp.SendAsync(Question(name));
            return (await udp.ReceiveAsync(timeout.Token)).Buffer;
        }
        catch (Exception ex) when (ex is SocketException or OperationCanceledException)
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
