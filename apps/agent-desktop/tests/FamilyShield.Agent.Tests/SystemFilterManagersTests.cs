using FamilyShield.Agent.Services;
using Xunit;

namespace FamilyShield.Agent.Tests;

public sealed class SystemFilterManagersTests
{
    [Fact]
    public void BrowserPolicyManagerWritesVerifiesUpdatesAndCleanlyRemovesHklmPolicies()
    {
        var reg = new InMemoryRegistry();
        reg.SetStringValue(BrowserPolicyManager.ChromePolicyPath, "HomepageLocation", "https://school.example");
        var manager = new BrowserPolicyManager(reg);

        var strict = new BrowserPolicySettings(DisableDoH: true, ForceSafeSearch: true, YoutubeRestrictedMode: "strict");
        manager.Apply(strict);

        Assert.Equal("off", reg.GetValue(BrowserPolicyManager.ChromePolicyPath, "DnsOverHttpsMode"));
        Assert.Equal(1, reg.GetValue(BrowserPolicyManager.ChromePolicyPath, "ForceGoogleSafeSearch"));
        Assert.Equal(2, reg.GetValue(BrowserPolicyManager.ChromePolicyPath, "ForceYouTubeRestrict"));
        Assert.Equal("off", reg.GetValue(BrowserPolicyManager.EdgePolicyPath, "DnsOverHttpsMode"));
        Assert.Equal(1, reg.GetValue(BrowserPolicyManager.EdgePolicyPath, "ForceGoogleSafeSearch"));
        Assert.Equal(2, reg.GetValue(BrowserPolicyManager.EdgePolicyPath, "ForceYouTubeRestrict"));
        Assert.Equal(0, reg.GetValue(BrowserPolicyManager.FirefoxDohPolicyPath, "Enabled"));
        Assert.Equal(1, reg.GetValue(BrowserPolicyManager.FirefoxDohPolicyPath, "Locked"));
        Assert.False(manager.HasDrift(strict));

        // Tamper detection catches any single modified or deleted policy value
        reg.SetStringValue(BrowserPolicyManager.ChromePolicyPath, "DnsOverHttpsMode", "automatic");
        Assert.True(manager.HasDrift(strict));
        manager.Apply(strict);
        Assert.False(manager.HasDrift(strict));

        // Switching SafeSearch off and YouTube to moderate updates/deletes values cleanly
        var moderate = new BrowserPolicySettings(DisableDoH: true, ForceSafeSearch: false, YoutubeRestrictedMode: "moderate");
        manager.Apply(moderate);
        Assert.Null(reg.GetValue(BrowserPolicyManager.ChromePolicyPath, "ForceGoogleSafeSearch"));
        Assert.Equal(1, reg.GetValue(BrowserPolicyManager.ChromePolicyPath, "ForceYouTubeRestrict"));
        Assert.False(manager.HasDrift(moderate));

        // Uninstall removes OSRA values without touching unrelated enterprise keys
        manager.Remove();
        Assert.Null(reg.GetValue(BrowserPolicyManager.ChromePolicyPath, "DnsOverHttpsMode"));
        Assert.Null(reg.GetValue(BrowserPolicyManager.EdgePolicyPath, "DnsOverHttpsMode"));
        Assert.Null(reg.GetValue(BrowserPolicyManager.FirefoxDohPolicyPath, "Enabled"));
        Assert.Null(reg.GetValue(BrowserPolicyManager.FirefoxDohPolicyPath, "Locked"));
        Assert.Equal("https://school.example", reg.GetValue(BrowserPolicyManager.ChromePolicyPath, "HomepageLocation"));
    }

    [Fact]
    public void NetworkDnsManagerSavesUpstreamsAppliesLocalDetectsDriftAndRestoresCleanly()
    {
        var backend = new FakeAdapterDnsBackend([
            new AdapterDnsInfo("Wi-Fi", IsUp: true, IsLoopback: false, IsVpn: false, ["192.168.1.1"], Ipv4DhcpEnabled: true, [], Ipv6DhcpEnabled: true),
            new AdapterDnsInfo("Ethernet", IsUp: true, IsLoopback: false, IsVpn: false, ["9.9.9.9"], Ipv4DhcpEnabled: false, [], Ipv6DhcpEnabled: true),
            new AdapterDnsInfo("Loopback Pseudo-Interface 1", IsUp: true, IsLoopback: true, IsVpn: false, [], Ipv4DhcpEnabled: false, [], Ipv6DhcpEnabled: false),
            new AdapterDnsInfo("wg0", IsUp: true, IsLoopback: false, IsVpn: true, ["10.0.0.1"], Ipv4DhcpEnabled: false, [], Ipv6DhcpEnabled: false),
        ]);
        var store = new InMemoryUpstreamStore();
        var manager = new NetworkDnsManager(backend, store, manageIpv6: false);

        manager.ApplyLocalDns();

        Assert.Equal(["127.0.0.1"], backend.GetIpv4("Wi-Fi"));
        Assert.Equal(["127.0.0.1"], backend.GetIpv4("Ethernet"));
        Assert.Equal(["10.0.0.1"], backend.GetIpv4("wg0")); // VPN untouched
        Assert.False(manager.HasDnsDrift());
        Assert.Equal(["192.168.1.1", "9.9.9.9"], manager.GetUpstreamResolvers());

        // Re-applying after already pointed to 127.0.0.1 MUST NOT clobber saved real upstreams
        manager.ApplyLocalDns();
        Assert.Equal(["192.168.1.1", "9.9.9.9"], manager.GetUpstreamResolvers());

        // Drift detection & re-apply on network change
        backend.SetIpv4Dns("Wi-Fi", ["8.8.8.8"]);
        Assert.True(manager.HasDnsDrift());
        manager.ApplyLocalDns();
        Assert.False(manager.HasDnsDrift());
        Assert.Equal(["127.0.0.1"], backend.GetIpv4("Wi-Fi"));

        // Restore brings Wi-Fi back to DHCP and Ethernet back to static 9.9.9.9
        manager.RestoreOriginalDns(clearState: true);
        Assert.True(backend.IsIpv4Dhcp("Wi-Fi"));
        Assert.Equal(["9.9.9.9"], backend.GetIpv4("Ethernet"));
        Assert.Null(store.Load());
    }

    [Fact]
    public void WindowsFirewallManagerBuildsSpecEnforcesDetectsDriftAndRemoves()
    {
        var backend = new FakeFirewallBackend();
        var manager = new WindowsFirewallManager(backend, @"C:\Program Files\OSRA\OSRA.Service.exe");

        var spec = manager.BuildSpec();
        Assert.Equal(WindowsFirewallManager.ProviderKey, spec.ProviderKey);
        Assert.Equal(WindowsFirewallManager.SubLayerKey, spec.SubLayerKey);
        Assert.Equal([53, 853], spec.BlockedPorts);
        Assert.Equal(@"C:\Program Files\OSRA\OSRA.Service.exe", spec.AllowedServicePath);

        Assert.True(manager.HasDrift());
        manager.Apply();
        Assert.False(manager.HasDrift());
        Assert.Equal(1, backend.ApplyCalls);

        backend.SimulateTamper();
        Assert.True(manager.HasDrift());

        manager.Remove();
        Assert.Equal(1, backend.RemoveCalls);
        Assert.True(manager.HasDrift());
    }

    private sealed class InMemoryRegistry : IRegistryBackend
    {
        private readonly Dictionary<string, Dictionary<string, object>> _keys = new(StringComparer.OrdinalIgnoreCase);

        public object? GetValue(string subKeyPath, string valueName) =>
            _keys.TryGetValue(subKeyPath, out var map) && map.TryGetValue(valueName, out var v) ? v : null;

        public void SetStringValue(string subKeyPath, string valueName, string value) => GetOrCreate(subKeyPath)[valueName] = value;
        public void SetDwordValue(string subKeyPath, string valueName, int value) => GetOrCreate(subKeyPath)[valueName] = value;

        public void DeleteValue(string subKeyPath, string valueName)
        {
            if (_keys.TryGetValue(subKeyPath, out var map)) map.Remove(valueName);
        }

        public void DeleteSubKeyIfEmpty(string subKeyPath)
        {
            if (_keys.TryGetValue(subKeyPath, out var map) && map.Count == 0) _keys.Remove(subKeyPath);
        }

        private Dictionary<string, object> GetOrCreate(string path)
        {
            if (!_keys.TryGetValue(path, out var map))
            {
                map = new Dictionary<string, object>(StringComparer.OrdinalIgnoreCase);
                _keys[path] = map;
            }
            return map;
        }
    }

    private sealed class FakeAdapterDnsBackend(IReadOnlyList<AdapterDnsInfo> initial) : IAdapterDnsBackend
    {
        private readonly Dictionary<string, AdapterDnsInfo> _adapters = initial.ToDictionary(a => a.InterfaceName, StringComparer.OrdinalIgnoreCase);

        public IReadOnlyList<AdapterDnsInfo> ListAdapters() => _adapters.Values.ToArray();
        public IReadOnlyList<string> GetIpv4(string name) => _adapters[name].Ipv4DnsServers;
        public bool IsIpv4Dhcp(string name) => _adapters[name].Ipv4DhcpEnabled;

        public void SetIpv4Dns(string interfaceName, IReadOnlyList<string> servers) =>
            _adapters[interfaceName] = _adapters[interfaceName] with { Ipv4DnsServers = servers.ToArray(), Ipv4DhcpEnabled = false };

        public void SetIpv4Dhcp(string interfaceName) =>
            _adapters[interfaceName] = _adapters[interfaceName] with { Ipv4DnsServers = [], Ipv4DhcpEnabled = true };

        public void SetIpv6Dns(string interfaceName, IReadOnlyList<string> servers) =>
            _adapters[interfaceName] = _adapters[interfaceName] with { Ipv6DnsServers = servers.ToArray(), Ipv6DhcpEnabled = false };

        public void SetIpv6Dhcp(string interfaceName) =>
            _adapters[interfaceName] = _adapters[interfaceName] with { Ipv6DnsServers = [], Ipv6DhcpEnabled = true };
    }

    private sealed class InMemoryUpstreamStore : IUpstreamStateStore
    {
        private SavedNetworkDnsState? _state;
        public SavedNetworkDnsState? Load() => _state;
        public void Save(SavedNetworkDnsState state) => _state = state;
        public void Clear() => _state = null;
    }

    private sealed class FakeFirewallBackend : IFirewallBackend
    {
        private bool _enforced;
        public int ApplyCalls { get; private set; }
        public int RemoveCalls { get; private set; }

        public void Apply(FirewallRuleSpec spec) { ApplyCalls++; _enforced = true; }
        public bool IsEnforced(FirewallRuleSpec spec) => _enforced;
        public void Remove(FirewallRuleSpec spec) { RemoveCalls++; _enforced = false; }
        public void SimulateTamper() => _enforced = false;
    }
}
