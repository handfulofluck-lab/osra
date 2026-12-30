using System.Net;
using FamilyShield.Agent.Services;
using Microsoft.Extensions.Logging.Abstractions;

namespace FamilyShield.Agent.Tests;

/// <summary>A registry in memory. No test in this project changes the computer it runs on.</summary>
internal sealed class FakeRegistry : IMachineRegistry
{
    private readonly SortedDictionary<string, SortedDictionary<string, object>> _keys = new(StringComparer.OrdinalIgnoreCase);

    public List<string> Writes { get; } = [];

    /// <summary>Every value, to compare the computer before and after.</summary>
    public Dictionary<string, object> Snapshot() => _keys
        .SelectMany(k => k.Value.Select(v => ($"{k.Key}|{v.Key}", v.Value)))
        .ToDictionary(p => p.Item1, p => p.Value);

    public object? Get(string path, string name) => _keys.GetValueOrDefault(path)?.GetValueOrDefault(name);

    public void Set(string path, string name, object value)
    {
        Writes.Add($"{path}|{name}");
        if (!_keys.TryGetValue(path, out var key)) _keys[path] = key = new(StringComparer.OrdinalIgnoreCase);
        key[name] = value;
    }

    public void Delete(string path, string name)
    {
        Writes.Add($"{path}|{name}");
        _keys.GetValueOrDefault(path)?.Remove(name);
    }

    public IReadOnlyList<string> Names(string path) => [.. _keys.GetValueOrDefault(path)?.Keys.ToArray() ?? []];

    public IReadOnlyList<string> SubKeys(string path) =>
        [.. _keys.Keys.Where(k => k.StartsWith(path + "\\", StringComparison.OrdinalIgnoreCase))
            .Select(k => k[(path.Length + 1)..].Split('\\')[0]).Distinct(StringComparer.OrdinalIgnoreCase)];

    public int SubKeyCount(string path) => SubKeys(path).Count;

    public void DeleteKey(string path)
    {
        if (SubKeys(path).Count > 0) throw new InvalidOperationException("The key has keys below it");
        _keys.Remove(path);
    }

    public void DeleteKeyIfEmpty(string path)
    {
        if (_keys.GetValueOrDefault(path) is { Count: 0 } && SubKeys(path).Count == 0) _keys.Remove(path);
    }
}

/// <summary>A computer with network connections. Like Windows, it keeps a fixed DNS list in the registry.</summary>
internal sealed class FakeComputer : IAdapterBackend
{
    public const string Wifi = "{11111111-1111-1111-1111-111111111111}";
    public const string Cable = "{22222222-2222-2222-2222-222222222222}";
    public const string Key4 = @"HKLM\SYSTEM\CurrentControlSet\Services\Tcpip\Parameters\Interfaces\";
    public const string Key6 = @"HKLM\SYSTEM\CurrentControlSet\Services\Tcpip6\Parameters\Interfaces\";

    public FakeRegistry Registry { get; } = new();
    public List<AdapterInfo> Adapters { get; } = [];
    public List<string> Log { get; } = [];
    public Func<string, bool> Refuses { get; set; } = _ => false;
    public bool IgnoresLocalResolver { get; set; }
    public int Flushes { get; private set; }

    public FakeComputer()
    {
        Adapters.Add(new AdapterInfo(Wifi, Up: true, HasGateway: true, V4: true, V6: true, []));
        Registry.Set(Key4 + Wifi, "DhcpNameServer", "192.168.1.1");
        Registry.Set(Key4 + Wifi, "NameServer", "");
        Registry.Writes.Clear();
    }

    public string Dns(string id = Wifi, bool v6 = false, string value = "NameServer") =>
        Registry.Get((v6 ? Key6 : Key4) + id, value) as string ?? "";

    public IReadOnlyList<AdapterInfo> List() => [.. Adapters.Select(a =>
    {
        var set = Dns(a.Id);
        var from = set.Length > 0 && !IgnoresLocalResolver ? set : Registry.Get(Key4 + a.Id, "DhcpNameServer") as string ?? "";
        return a with
        {
            Effective = [.. from.Split([',', ' '], StringSplitOptions.RemoveEmptyEntries).Select(IPAddress.Parse),
                .. a.Effective.Where(e => e.AddressFamily == System.Net.Sockets.AddressFamily.InterNetworkV6)],
        };
    })];

    public void SetServers(string id, DnsSlot slot, string servers)
    {
        if (Refuses(id)) throw new InvalidOperationException("refused");
        Log.Add($"dns {(servers.Length == 0 ? "back" : servers.Split(',')[0])}");
        Registry.Set((slot.V6 ? Key6 : Key4) + id, slot.ValueName, servers);
    }

    public void FlushCache() => Flushes++;
}

internal sealed class FakeFirewall(List<string> log) : IFirewallBackend
{
    public bool Active { get; set; }
    public Exception? Fails { get; set; }
    public bool PortReserved { get; private set; }

    public void ReservePort() => PortReserved = true;

    public void FreePort() => PortReserved = false;

    public bool Held { get; set; }
    public bool HoldFails { get; set; }
    public int EndsRefused { get; set; }

    public void Hold()
    {
        if (HoldFails) throw new InvalidOperationException("no hold");
        log.Add("hold on");
        Held = true;
    }

    public bool EndHold()
    {
        if (EndsRefused > 0)
        {
            EndsRefused--;
            return false;
        }
        if (Held) log.Add("hold off");
        Held = false;
        return true;
    }

    public void Apply()
    {
        if (Fails is not null) throw Fails;
        log.Add("firewall on");
        Active = true;
    }

    /// <summary>Runs in the middle of a check, after the DNS settings.</summary>
    public Action? Checked { get; set; }

    public bool IsActive()
    {
        Checked?.Invoke();
        return Active;
    }

    public void Release()
    {
        if (Active) log.Add("firewall off");
        Active = false;
    }
}

internal sealed class FakeDnsServer(List<string> log) : IDnsServer
{
    public Exception? Fails { get; set; }
    public bool Silent { get; set; }

    public void Start()
    {
        if (Fails is not null) throw Fails;
        log.Add("resolver on");
    }

    public bool Probe(TimeSpan timeout) => !Silent;

    public void Dispose() => log.Add("resolver off");
}

/// <summary>The real controller on a computer in memory.</summary>
internal sealed class FakeFilter
{
    public long Milliseconds { get; set; }
    public Action Waited { get; set; } = () => { };
    public FakeComputer Computer { get; } = new();
    public FakeFirewall Firewall { get; }
    public FakeDnsServer Server { get; }
    public AdapterDns Dns { get; }
    public WebFilterController Controller { get; }

    public FakeFilter()
    {
        Firewall = new FakeFirewall(Computer.Log);
        Server = new FakeDnsServer(Computer.Log);
        Controller = NewController(out var dns);
        Dns = dns;
    }

    /// <summary>As after a crash: the rules and the resolver have gone, the registry is as it was.</summary>
    public WebFilterController NewController(out AdapterDns dns)
    {
        dns = new AdapterDns(Computer.Registry, Computer, NullLogger.Instance, () => Milliseconds, _ => Waited());
        return new WebFilterController(dns, Firewall, new BrowserPolicies(Computer.Registry, NullLogger.Instance),
            (_, _) => Server, Computer.FlushCache, new UpdateStarts(Computer.Registry));
    }

    public WebFilterService Service(LocalRuleStore store, ApiClient api, AgentConfig config, Action? clean = null) =>
        new(NullLogger<WebFilterService>.Instance, store, api, config, Controller, clean ?? (() => { }));

    public bool On => Firewall.Active && Computer.Dns().StartsWith("127.0.0.1,", StringComparison.Ordinal);

    public bool Off => !Firewall.Active && Computer.Dns().Length == 0;
}
