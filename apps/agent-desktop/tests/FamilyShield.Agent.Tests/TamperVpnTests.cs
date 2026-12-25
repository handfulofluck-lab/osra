using FamilyShield.Agent.Services;
using Microsoft.Extensions.Logging.Abstractions;
using Xunit;

namespace FamilyShield.Agent.Tests;

/// <summary>
/// Feature #20 (VPN detection) tests: the LooksLikeVpn heuristic and the RuleSyncService wiring (throttled alerts via an
/// injected seam; no NIC table is touched). Feature #19, a changed web filter, is in <see cref="WebFilterServiceTests"/>.
/// </summary>
public sealed class TamperVpnTests : IDisposable
{
    private readonly string _dir = Path.Combine(Path.GetTempPath(), "familyshield-tests", Guid.NewGuid().ToString("N"));
    private readonly List<LocalRuleStore> _stores = [];

    public void Dispose()
    {
        foreach (var store in _stores) store.Dispose();
        try
        {
            Directory.Delete(_dir, recursive: true);
        }
        catch (Exception)
        {
            // temp cleanup is best-effort
        }
    }

    private LocalRuleStore CreateStore()
    {
        var store = new LocalRuleStore(NullLogger<LocalRuleStore>.Instance,
            Path.Combine(_dir, "agent.db"), Path.Combine(_dir, "status.json"));
        _stores.Add(store);
        return store;
    }

    // ---- Feature #20: VPN heuristic ----

    [Theory]
    [InlineData("TAP-Windows Adapter V9", "TAP-Windows Adapter V9")]
    [InlineData("Ethernet", "WireGuard Tunnel")]
    [InlineData("tun0", "")]
    [InlineData("wintun", "Wintun Userspace Tunnel")]
    [InlineData("surfshark", "Surfshark WireGuard")]
    public void LooksLikeVpnMatchesTunnelAdapters(string? name, string? description)
    {
        Assert.True(TamperChecks.LooksLikeVpn(name, description));
    }

    [Theory]
    [InlineData("Ethernet", "Intel(R) Ethernet Controller")]
    [InlineData("Wi-Fi", "802.11n USB Wireless LAN Card")]
    [InlineData("Local Area Connection* 12", "Microsoft Wi-Fi Direct Virtual Adapter")]
    [InlineData("Teredo Tunneling Pseudo-Interface", "Teredo Tunneling Pseudo-Interface")]
    [InlineData("", "")]
    [InlineData(null, null)]
    public void LooksLikeVpnIgnoresOrdinaryAndTeredoAdapters(string? name, string? description)
    {
        Assert.False(TamperChecks.LooksLikeVpn(name, description));
    }

    [Fact]
    public void AnyVpnUpOnlyCountsUpInterfaces()
    {
        var upVpn = new TamperChecks.VpnInterfaceInfo("tun0", "tun", IsUp: true);
        var downVpn = new TamperChecks.VpnInterfaceInfo("tap1", "tap", IsUp: false);
        var upEthernet = new TamperChecks.VpnInterfaceInfo("Ethernet", "Intel Ethernet", IsUp: true);

        Assert.True(TamperChecks.AnyVpnUp([upEthernet, upVpn]));
        Assert.False(TamperChecks.AnyVpnUp([upEthernet, downVpn]));
        Assert.False(TamperChecks.AnyVpnUp([]));
    }

    // ---- RuleSyncService wiring: throttled alerts through the injected seams ----

    [Fact]
    public void CheckVpnSaysNothingWhileThePlanIsPaused()
    {
        // #2024. Mutant: drop the ServicePaused return.
        var (api, sync) = CreateSync(
            interfaces: [new TamperChecks.VpnInterfaceInfo("tun0", "tun", IsUp: true)]);
        _stores[^1].Sync(new RuleSetDto { Service = "paused", ServiceVersion = 1 });
        sync.CheckVpn();
        Assert.Empty(api.Alerts);

        _stores[^1].Sync(new RuleSetDto { Service = "running", ServiceVersion = 2 });
        sync.CheckVpn();
        Assert.Single(api.Alerts);
    }

    [Fact]
    public void CheckVpnRaisesTheContractVpnAlert()
    {
        var (api, sync) = CreateSync(
            interfaces: [new TamperChecks.VpnInterfaceInfo("Ethernet", "Intel Ethernet", IsUp: true),
                         new TamperChecks.VpnInterfaceInfo("wg", "WireGuard Tunnel", IsUp: true)]);

        sync.CheckVpn();

        var alert = Assert.Single(api.Alerts);
        Assert.Equal("vpn_detected", alert.Category);
        Assert.Equal("warning", alert.Severity);
        Assert.Equal("VPN active", alert.Title);
        Assert.Equal("A VPN tunnel may be routing traffic around the filter", alert.Body);
        Assert.Equal("vpn_interface", alert.Metadata?["type"]);
        Assert.Equal("wg", alert.Metadata?["interface"]);
    }

    [Fact]
    public void NoVpnRaisesNothing()
    {
        var (api, sync) = CreateSync(
            interfaces: [new TamperChecks.VpnInterfaceInfo("Ethernet", "Intel Ethernet", IsUp: true)]);

        sync.CheckVpn();

        Assert.Empty(api.Alerts);
    }

    [Fact]
    public void DownVpnInterfaceRaisesNothing()
    {
        var (api, sync) = CreateSync(
            interfaces: [new TamperChecks.VpnInterfaceInfo("tap0", "tap", IsUp: false)]);

        sync.CheckVpn();

        Assert.Empty(api.Alerts);
    }

    [Fact]
    public void UnpairedAgentRaisesNothing()
    {
        var api = new FakeApiClient();
        var sync = new RuleSyncService(NullLogger<RuleSyncService>.Instance, CreateStore(),
            api, new AgentConfig())
        {
            VpnInterfacesReader = () => [new TamperChecks.VpnInterfaceInfo("tun0", "tun", IsUp: true)],
        };

        sync.CheckVpn();

        Assert.Empty(api.Alerts);
    }

    [Fact]
    public void TheVpnAlertIsThrottledToOnePerHour()
    {
        var (api, sync) = CreateSync(
            interfaces: [new TamperChecks.VpnInterfaceInfo("tun0", "tun", IsUp: true)]);

        sync.CheckVpn();
        sync.CheckVpn();
        sync.CheckVpn();
        Assert.Single(api.Alerts);

        // Rewind the throttle window past the 1 h mark: it alerts again.
        sync.LastVpnAlertUtc = DateTime.UtcNow - TimeSpan.FromHours(2);
        sync.CheckVpn();
        Assert.Equal(2, api.Alerts.Count(a => a.Category == "vpn_detected"));
    }

    private (FakeApiClient Api, RuleSyncService Sync) CreateSync(
        IReadOnlyList<TamperChecks.VpnInterfaceInfo> interfaces)
    {
        var api = new FakeApiClient();
        var config = new AgentConfig { ChildId = "child-1", DeviceId = "device-1" };
        var sync = new RuleSyncService(NullLogger<RuleSyncService>.Instance, CreateStore(),
            api, config)
        {
            VpnInterfacesReader = () => interfaces,
        };
        return (api, sync);
    }

    private sealed class FakeApiClient : ApiClient
    {
        public List<AlertDto> Alerts { get; } = [];

        public FakeApiClient() : base(new HttpClient(), new AgentConfig())
        {
        }

        public override Task<bool> PostAlert(AlertDto alert, CancellationToken ct = default)
        {
            Alerts.Add(alert);
            return Task.FromResult(true);
        }
    }
}
