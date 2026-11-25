namespace FamilyShield.Agent.Services;

public sealed record AdapterDnsInfo(
    string InterfaceName,
    bool IsUp,
    bool IsLoopback,
    bool IsVpn,
    IReadOnlyList<string> Ipv4DnsServers,
    bool Ipv4DhcpEnabled,
    IReadOnlyList<string> Ipv6DnsServers,
    bool Ipv6DhcpEnabled);

public sealed record SavedAdapterDns(
    string InterfaceName,
    bool Ipv4DhcpEnabled,
    IReadOnlyList<string> Ipv4DnsServers,
    bool Ipv6DhcpEnabled,
    IReadOnlyList<string> Ipv6DnsServers);

public sealed record SavedNetworkDnsState(
    IReadOnlyList<SavedAdapterDns> Adapters,
    IReadOnlyList<string> UpstreamIpv4Servers);

public interface IAdapterDnsBackend
{
    IReadOnlyList<AdapterDnsInfo> ListAdapters();
    void SetIpv4Dns(string interfaceName, IReadOnlyList<string> servers);
    void SetIpv4Dhcp(string interfaceName);
    void SetIpv6Dns(string interfaceName, IReadOnlyList<string> servers);
    void SetIpv6Dhcp(string interfaceName);
}

public interface IUpstreamStateStore
{
    SavedNetworkDnsState? Load();
    void Save(SavedNetworkDnsState state);
    void Clear();
}

public sealed class NetworkDnsManager
{
    public static readonly IReadOnlyList<string> FallbackUpstreams = ["1.1.1.1", "8.8.8.8"];

    public NetworkDnsManager(IAdapterDnsBackend backend, IUpstreamStateStore stateStore, bool manageIpv6 = false)
    {
    }

    public void ApplyLocalDns() => throw new NotImplementedException();
    public bool HasDnsDrift() => throw new NotImplementedException();
    public IReadOnlyList<string> GetUpstreamResolvers() => throw new NotImplementedException();
    public void RestoreOriginalDns(bool clearState = false) => throw new NotImplementedException();
}
