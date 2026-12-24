using System.Net.NetworkInformation;

namespace FamilyShield.Agent.Services;

/// <summary>
/// Pure helpers behind the Feature #20 VPN check. A change to the web filter itself is noticed by
/// <see cref="WebFilterService"/>, which also repairs it.
/// </summary>
public static class TamperChecks
{
    /// <summary>A network interface reduced to the fields the VPN heuristic needs.</summary>
    public readonly record struct VpnInterfaceInfo(string Name, string Description, bool IsUp);

    /// <summary>Production interface enumeration (Feature #20): name/description/up of every NIC.</summary>
    public static IReadOnlyList<VpnInterfaceInfo> ListInterfaces()
    {
        var list = new List<VpnInterfaceInfo>();
        // NOTE: enumeration is platform-integration (can throw on some NIC states); callers catch.
        foreach (var ni in NetworkInterface.GetAllNetworkInterfaces())
        {
            list.Add(new VpnInterfaceInfo(ni.Name, ni.Description ?? "", ni.OperationalStatus == OperationalStatus.Up));
        }
        return list;
    }

    /// <summary>True when any up interface looks like a VPN tunnel adapter.</summary>
    public static bool AnyVpnUp(IEnumerable<VpnInterfaceInfo> interfaces) =>
        interfaces.Any(i => i.IsUp && LooksLikeVpn(i.Name, i.Description));

    /// <summary>
    /// Feature #20 heuristic: VPN tunnel adapters name/describe themselves with tap/tun/wireguard.
    /// NOTE: "tun" must not match inside "tunnel" — the Teredo Tunneling pseudo-interface is not a VPN.
    /// </summary>
    public static bool LooksLikeVpn(string? name, string? description) =>
        ContainsAdapterToken(name) || ContainsAdapterToken(description);

    private static bool ContainsAdapterToken(string? text)
    {
        if (string.IsNullOrWhiteSpace(text)) return false;
        var s = text.ToLowerInvariant();
        if (s.Contains("wireguard") || s.Contains("tap")) return true;
        var i = s.IndexOf("tun", StringComparison.Ordinal);
        while (i >= 0)
        {
            var after = i + 3;
            if (after >= s.Length || !char.IsLetter(s, after)) return true;
            i = s.IndexOf("tun", i + 3, StringComparison.Ordinal);
        }
        return false;
    }
}
