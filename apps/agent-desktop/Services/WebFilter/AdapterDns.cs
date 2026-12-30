using System.Net;
using System.Net.NetworkInformation;
using System.Net.Sockets;
using System.Runtime.InteropServices;

namespace FamilyShield.Agent.Services;

/// <summary>One network connection. <see cref="Effective"/> is what Windows uses now, from any source.</summary>
internal sealed record AdapterInfo(
    string Id, bool Up, bool HasGateway, bool V4, bool V6, IReadOnlyList<IPAddress> Effective);

/// <summary>
/// One of the places where Windows keeps a fixed DNS list: IPv4 or IPv6, for the connection or (Windows 11) for the
/// network it is on now. The second one wins, so the filter needs it too when it is filled in.
/// </summary>
internal readonly record struct DnsSlot(bool V6, bool Profile)
{
    public static readonly DnsSlot[] All = [new(false, false), new(false, true), new(true, false), new(true, true)];

    public string ValueName => Profile ? "ProfileNameServer" : "NameServer";
    public string Code => (V6 ? "6" : "4") + (Profile ? "p" : "");
}

/// <summary>Reads the connections and sets their DNS; tests use a fake.</summary>
internal interface IAdapterBackend
{
    IReadOnlyList<AdapterInfo> List();

    /// <summary>Sets the fixed DNS list. An empty string hands it back to the network (DHCP).</summary>
    void SetServers(string id, DnsSlot slot, string servers);

    void FlushCache();
}

/// <summary>
/// Points every connection's DNS at the local resolver and puts the earlier setting back (#624, ADR-0083).
/// <para>
/// The list it writes is <c>127.0.0.1, the network's own servers, two public servers</c>. While the filter runs, the
/// firewall rule lets nobody but the service reach the later ones. When the service dies, that rule dies with it, and
/// Windows goes on to the next server by itself. So no code has to run for the computer to keep its internet.
/// </para>
/// The earlier fixed servers are saved in HKLM before a connection is changed. A standard account cannot write there.
/// </summary>
internal sealed class AdapterDns(IMachineRegistry registry, IAdapterBackend backend, ILogger log, Func<long>? milliseconds = null, Action<TimeSpan>? wait = null)
{
    internal const string JournalPath = @"HKLM\SOFTWARE\OSRA\WebFilter\Dns";
    /// <summary>
    /// The list that each connection had after our last stop. Windows can bring our list back when nobody looks any more, and
    /// then the next start or the removal needs this. It counts only where our list is; the next start clears it.
    /// </summary>
    internal const string LastPath = @"HKLM\SOFTWARE\OSRA\WebFilter\LastDns";
    private const string Interfaces4 = @"HKLM\SYSTEM\CurrentControlSet\Services\Tcpip\Parameters\Interfaces\";
    private const string Interfaces6 = @"HKLM\SYSTEM\CurrentControlSet\Services\Tcpip6\Parameters\Interfaces\";
    private const int NetworkServersInList = 3;
    private const long IgnoredForMilliseconds = 8000;
    private const int LooksAfterwards = 10;
    private static readonly TimeSpan BeforeSecondTry = TimeSpan.FromMilliseconds(300);
    private static readonly TimeSpan BetweenLooks = TimeSpan.FromMilliseconds(100);

    /// <summary>The same two as Android's filter uses when the network names none.</summary>
    internal static readonly string[] Fallback4 = ["1.1.1.1", "8.8.8.8"];
    internal static readonly string[] Fallback6 = ["2606:4700:4700::1111", "2001:4860:4860::8888"];

    private volatile IReadOnlyList<IPAddress> _upstreams = [];
    private readonly Func<long> _clock = milliseconds ?? (() => Environment.TickCount64);
    private readonly Action<TimeSpan> _wait = wait ?? Thread.Sleep;
    private long? _ignoredSince;

    /// <summary>Where the resolver sends the questions it passes on, best first.</summary>
    public IReadOnlyList<IPAddress> Upstreams => _upstreams;

    /// <summary>
    /// Brings every connection to the local resolver. True when a connection that was already on it had been changed
    /// by somebody else. Throws when the connection that carries the internet cannot be set.
    /// </summary>
    public bool Apply()
    {
        var tampered = false;
        var upstreams = new List<IPAddress>();
        foreach (var adapter in backend.List().OrderByDescending(a => a.Up).ThenByDescending(a => a.HasGateway))
        {
            foreach (var slot in DnsSlot.All)
            {
                if (!(slot.V6 ? adapter.V6 : adapter.V4)) continue;
                try
                {
                    tampered |= ApplyOne(adapter, slot, upstreams);
                }
                catch (Exception ex) when (!(adapter.Up && adapter.HasGateway))
                {
                    log.LogWarning("DNS could not be set on an idle connection: {Error}", ex.Message);
                }
            }
        }
        foreach (var server in Fallback4.Concat(Socket.OSSupportsIPv6 ? Fallback6 : []))
            Add(upstreams, IPAddress.Parse(server));
        _upstreams = upstreams;
        CheckThatWindowsListens();
        return tampered;
    }

    /// <summary>
    /// The firewall rule closes every other DNS server, so a connection that ignores the local resolver would have no
    /// DNS at all. When the connection that carries the internet still does so after a few seconds, the filter opens.
    /// </summary>
    private void CheckThatWindowsListens()
    {
        var ignored = backend.List().Any(a => a.Up && a.HasGateway && a.V4
            && a.Effective.Any(e => IsFamily(e, v6: false)) && !a.Effective.Any(IPAddress.IsLoopback));
        if (!ignored) _ignoredSince = null;
        else _ignoredSince ??= _clock();
        if (_ignoredSince is not { } since || _clock() - since < IgnoredForMilliseconds) return;
        _ignoredSince = null;
        throw new InvalidOperationException("Windows does not use the local DNS resolver");
    }

    private bool ApplyOne(AdapterInfo adapter, DnsSlot slot, List<IPAddress> upstreams)
    {
        var v6 = slot.V6;
        var name = JournalName(adapter.Id, slot);
        var current = Fixed(adapter.Id, slot);
        var saved = registry.Get(JournalPath, name) as string;
        var ours = IsOurs(current, v6);
        if (registry.Get(LastPath, name) is string last)
        {
            // Our list came back after the last stop. The record moves before it is cleared, so a crash here loses nothing.
            if (ours && saved is null) registry.Set(JournalPath, name, saved = last);
            registry.Delete(LastPath, name);
        }
        var known = saved is not null;
        var tampered = false;
        if (slot.Profile && Parse(current).Count == 0) return false; // the normal case: no list for this network
        if (!ours)
        {
            // Saved before means that this connection was on the filter, so somebody changed it since. A list for one
            // network comes and goes with that network, so there it means nothing.
            tampered = saved is not null && !slot.Profile;
            // Without a DNS server of its own there is nothing to move, and an extra list would only slow Windows down.
            if (v6 && saved is null && Parse(current).Count == 0 && FromNetwork(adapter.Id, v6).Count == 0
                && !adapter.Effective.Any(a => IsFamily(a, v6) && !IsPlaceholder(a))) return false;
            saved = string.Join(',', Parse(current));
            registry.Set(JournalPath, name, saved);
        }

        var network = new List<IPAddress>();
        foreach (var server in Parse(saved)) Add(network, server);
        foreach (var server in FromNetwork(adapter.Id, v6)) Add(network, server);
        if (!ours)
            foreach (var server in adapter.Effective.Where(a => IsFamily(a, v6))) Add(network, server);
        else if (network.Count == 0) // for example a router that names itself in its IPv6 announcements
            foreach (var server in Parse(current).Where(a => !Fallback(v6).Contains(a.ToString()))) Add(network, server);
        if (adapter.Up)
            foreach (var server in network) Add(upstreams, server);

        var wanted = string.Join(',', new[] { v6 ? "::1" : "127.0.0.1" }
            .Concat(network.Where(a => !a.IsIPv6LinkLocal).Take(NetworkServersInList).Select(a => a.ToString()))
            .Concat(Fallback(v6)).Distinct());
        if (string.Join(',', Parse(current)) == wanted) return tampered;
        try
        {
            backend.SetServers(adapter.Id, slot, wanted);
            if (!IsOurs(Fixed(adapter.Id, slot), v6)) throw new InvalidOperationException("Windows did not keep the DNS setting");
        }
        catch when (!ours && !known)
        {
            // It never was on the filter, so the next check must not read this as a change by somebody.
            registry.Delete(JournalPath, name);
            throw;
        }
        return tampered;
    }

    /// <summary>
    /// Puts every earlier setting back. A connection that is no longer on our list belongs to whoever changed it and
    /// stays as it is. One that is on our list without a saved setting goes back to what its network says.
    /// </summary>
    /// <param name="forGood">OSRA is about to be removed, so nobody looks after this.</param>
    public void Restore(bool forGood = false)
    {
        _ignoredSince = null;
        var back = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        foreach (var name in registry.Names(JournalPath))
        {
            if (name.Split('|') is not [var id, var code]) continue;
            var slot = Array.Find(DnsSlot.All, s => s.Code == code);
            try
            {
                var current = Fixed(id, slot) ?? "";
                var servers = IsOurs(current, slot.V6) ? registry.Get(JournalPath, name) as string ?? "" : current;
                if (servers != current) Write(id, slot, servers);
                registry.Set(LastPath, name, servers);
                registry.Delete(JournalPath, name);
                back.Add(name);
            }
            catch (Exception ex)
            {
                log.LogError("DNS could not be put back on one connection: {Error}", ex.Message);
            }
        }
        foreach (var slot in DnsSlot.All)
        {
            foreach (var id in registry.SubKeys((slot.V6 ? Interfaces6 : Interfaces4).TrimEnd('\\')))
            {
                try
                {
                    // Still saved means that it failed just above and is tried again next time.
                    if (registry.Get(JournalPath, JournalName(id, slot)) is not null) continue;
                    var last = registry.Get(LastPath, JournalName(id, slot)) as string;
                    var current = Fixed(id, slot) ?? "";
                    if (!IsOurs(current, slot.V6))
                    {
                        // Somebody chose another one since. From now on that is the one to keep.
                        if (last is not null && last != current) registry.Set(LastPath, JournalName(id, slot), current);
                        continue;
                    }
                    var servers = last ?? "";
                    Write(id, slot, servers);
                    back.Add(JournalName(id, slot));
                }
                catch (Exception ex)
                {
                    log.LogError("DNS could not be handed back on one connection: {Error}", ex.Message);
                }
            }
        }
        if (back.Count > 0 || forGood) KeepBack();
        if (forGood)
            foreach (var name in registry.Names(LastPath))
            {
                // One that Windows still refuses keeps its note, for whoever comes next.
                if (name.Split('|') is [var id, var code] && Array.Find(DnsSlot.All, s => s.Code == code) is var slot
                    && IsOurs(Fixed(id, slot), slot.V6)) continue;
                registry.Delete(LastPath, name);
            }
        _upstreams = [];
    }

    /// <summary>
    /// Seen on GitHub's Windows 11, seconds after a VPN had gone: Windows took the earlier list, and then our own was there
    /// again. So for one second this looks whether they stay. Where nothing was on our list there is no wait, except at the end.
    /// </summary>
    private void KeepBack()
    {
        for (var look = 0; look < LooksAfterwards; look++)
        {
            _wait(BetweenLooks);
            foreach (var slot in DnsSlot.All)
            foreach (var id in registry.SubKeys((slot.V6 ? Interfaces6 : Interfaces4).TrimEnd('\\')))
            {
                try
                {
                    // Still saved: Windows refused it just above, and the next start or check tries again.
                    if (registry.Get(JournalPath, JournalName(id, slot)) is not null || !IsOurs(Fixed(id, slot), slot.V6)) continue;
                    log.LogWarning("Windows brought our DNS list back after it was gone ({Kind}, look {Look}); it is put back again", slot.Code, look + 1);
                    Write(id, slot, registry.Get(LastPath, JournalName(id, slot)) as string ?? "");
                }
                catch (Exception ex)
                {
                    log.LogError("DNS could not be put back on one connection: {Error}", ex.Message);
                }
            }
        }
    }

    private void Write(string id, DnsSlot slot, string servers)
    {
        for (var attempt = 1; ; attempt++)
        {
            string trouble;
            try
            {
                backend.SetServers(id, slot, servers);
                if (!IsOurs(Fixed(id, slot), slot.V6)) return;
                trouble = "Windows said yes, but the list is still there";
            }
            catch (Exception ex)
            {
                trouble = ex.Message;
            }
            var inUse = InUse(id);
            log.LogWarning("Windows did not put the DNS list back (try {Attempt}, {Kind}, connection {State}): {Error}",
                attempt, slot.Code, inUse ? "in use" : "not in use", trouble);
            // One that is unplugged now: Windows reads the value below when it comes back. One in use would keep our list.
            if (!inUse || attempt == 2) break;
            _wait(BeforeSecondTry);
        }
        if (IsOurs(Fixed(id, slot), slot.V6)) registry.Set(Key(id, slot.V6), slot.ValueName, servers);
    }

    private bool InUse(string id)
    {
        try
        {
            return backend.List().Any(a => a.Up && string.Equals(a.Id, id, StringComparison.OrdinalIgnoreCase));
        }
        catch (Exception)
        {
            return true; // a second try does no harm
        }
    }

    /// <summary>Ours starts at the local resolver and ends with the two public servers.</summary>
    internal static bool IsOurs(string? servers, bool v6)
    {
        var list = Parse(servers).Select(a => a.ToString()).ToArray();
        return list.Length >= 3 && list[0] == (v6 ? "::1" : "127.0.0.1") && Fallback(v6).All(list.Contains);
    }

    private static string[] Fallback(bool v6) => v6 ? Fallback6 : Fallback4;

    private static string JournalName(string id, DnsSlot slot) => $"{id}|{slot.Code}";

    private static string Key(string id, bool v6) => (v6 ? Interfaces6 : Interfaces4) + id;

    private string? Fixed(string id, DnsSlot slot) => registry.Get(Key(id, slot.V6), slot.ValueName) as string;

    private List<IPAddress> FromNetwork(string id, bool v6)
    {
        if (!v6) return Parse(registry.Get(Interfaces4 + id, "DhcpNameServer") as string);
        var found = new List<IPAddress>();
        if (registry.Get(Interfaces6 + id, "Dhcpv6DNSServers") is byte[] raw)
            for (var i = 0; i + 16 <= raw.Length; i += 16) found.Add(new IPAddress(raw.AsSpan(i, 16)));
        return found;
    }

    private static List<IPAddress> Parse(string? servers)
    {
        var found = new List<IPAddress>();
        foreach (var part in (servers ?? "").Split([' ', ',', ';'], StringSplitOptions.RemoveEmptyEntries))
            if (IPAddress.TryParse(part, out var address)) found.Add(address);
        return found;
    }

    private static bool IsFamily(IPAddress address, bool v6) =>
        address.AddressFamily == (v6 ? AddressFamily.InterNetworkV6 : AddressFamily.InterNetwork);

    /// <summary>fec0:0:0:ffff::1 to ::3 stand for "no server" in Windows.</summary>
    private static bool IsPlaceholder(IPAddress address) => address.IsIPv6SiteLocal;

    private static void Add(List<IPAddress> list, IPAddress address)
    {
        if (IPAddress.IsLoopback(address) || IsPlaceholder(address) || address.Equals(IPAddress.Any)
            || address.Equals(IPAddress.IPv6Any) || list.Contains(address)) return;
        list.Add(address);
    }
}

internal sealed class WindowsAdapterBackend : IAdapterBackend
{
    private const ulong SettingIpv6 = 0x1;
    private const ulong SettingNameServer = 0x2;
    private const ulong SettingProfileNameServer = 0x200;

    public IReadOnlyList<AdapterInfo> List()
    {
        var found = new List<AdapterInfo>();
        foreach (var adapter in NetworkInterface.GetAllNetworkInterfaces())
        {
            if (adapter.NetworkInterfaceType == NetworkInterfaceType.Loopback) continue;
            var ip = adapter.GetIPProperties();
            found.Add(new AdapterInfo(adapter.Id, adapter.OperationalStatus == OperationalStatus.Up,
                ip.GatewayAddresses.Any(g => !g.Address.Equals(IPAddress.Any)),
                adapter.Supports(NetworkInterfaceComponent.IPv4), adapter.Supports(NetworkInterfaceComponent.IPv6),
                [.. ip.DnsAddresses]));
        }
        return found;
    }

    public void SetServers(string id, DnsSlot slot, string servers)
    {
        var settings = new DnsInterfaceSettings
        {
            Version = 1,
            Flags = (slot.Profile ? SettingProfileNameServer : SettingNameServer) | (slot.V6 ? SettingIpv6 : 0),
            NameServer = slot.Profile ? null : servers,
            ProfileNameServer = slot.Profile ? servers : null,
        };
        var error = SetInterfaceDnsSettings(Guid.Parse(id), in settings);
        if (error != 0) throw new InvalidOperationException($"SetInterfaceDnsSettings failed with {error}");
    }

    public void FlushCache() => DnsFlushResolverCache();

    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    private struct DnsInterfaceSettings
    {
        public uint Version;
        public ulong Flags;
        [MarshalAs(UnmanagedType.LPWStr)] public string? Domain;
        [MarshalAs(UnmanagedType.LPWStr)] public string? NameServer;
        [MarshalAs(UnmanagedType.LPWStr)] public string? SearchList;
        public uint RegistrationEnabled;
        public uint RegisterAdapterName;
        public uint EnableLlmnr;
        public uint QueryAdapterName;
        [MarshalAs(UnmanagedType.LPWStr)] public string? ProfileNameServer;
    }

    [DllImport("iphlpapi.dll")]
    private static extern uint SetInterfaceDnsSettings(Guid adapter, in DnsInterfaceSettings settings);

    [DllImport("dnsapi.dll")]
    private static extern bool DnsFlushResolverCache();
}
