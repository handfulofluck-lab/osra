using FamilyShield.Agent.Services;
using Microsoft.Extensions.Logging.Abstractions;
using Xunit;

namespace FamilyShield.Agent.Tests;

/// <summary>#624: when the filter runs, when it lets go, and what the parent hears.</summary>
public sealed class WebFilterServiceTests : IDisposable
{
    private static readonly DateTime Now = new(2026, 12, 24, 12, 0, 0, DateTimeKind.Utc);

    private readonly string _dir = Path.Combine(Path.GetTempPath(), "familyshield-tests", Guid.NewGuid().ToString("N"));
    private readonly LocalRuleStore _store;
    private readonly FakeApi _api = new();
    private readonly FakeFilter _filter = new();
    private readonly WebFilterService _service;

    public WebFilterServiceTests()
    {
        _store = new LocalRuleStore(NullLogger<LocalRuleStore>.Instance,
            Path.Combine(_dir, "agent.db"), Path.Combine(_dir, "status.json"));
        _service = Service(new AgentConfig { ChildId = "child-1", DeviceId = "device-1" });
    }

    private WebFilterService Service(AgentConfig config) => _filter.Service(_store, _api, config);

    // Mutants: keep the filter on while the plan is paused or after the end; do not come back; call our own step a bypass.
    [Fact]
    public void TheFilterFollowsThePlanAndTheEndOfProtection()
    {
        _service.Tick(Now);
        Assert.True(_filter.On);
        Assert.True(AgentStatus.Read(Path.Combine(_dir, "status.json"))!.FilterRunning);

        _store.Sync(new RuleSetDto { Service = "paused", ServiceVersion = 1 });
        _service.Tick(Now);
        Assert.True(_filter.Off);
        Assert.False(AgentStatus.Read(Path.Combine(_dir, "status.json"))!.FilterRunning);
        Assert.Null(_filter.Computer.Registry.Get(BrowserPolicies.Chrome, "DnsOverHttpsMode"));

        _store.Sync(new RuleSetDto { Service = "running", ServiceVersion = 2 });
        _service.Tick(Now);
        Assert.True(_filter.On);

        _store.EndProtection();
        _service.Tick(Now);
        Assert.True(_filter.Off);
        Assert.Empty(_api.Alerts);
    }

    // Mutant: skip the event, and a pause waits for the next check.
    [Fact]
    public void EveryRuleChangeWakesTheFilterWithTheNewRules()
    {
        var woken = 0;
        _store.FilterChanged += () => woken++;
        _store.Sync(new RuleSetDto { WebFilter = new WebFilterRuleDto { BlockedDomains = ["bad.example"] } });
        Assert.Equal(DnsAction.Sink, _store.FilterTable(null).Decide("bad.example").Action);
        _store.SetPaused(true);
        Assert.Equal(DnsAction.NxDomain, _store.FilterTable(null).Decide("other.example").Action);
        _store.SetPaused(false);
        _store.SyncBlocklists(new BlocklistPackDto { Version = 1, Categories = [] });
        _store.EndProtection();
        Assert.Equal(DnsAction.Forward, _store.FilterTable(null).Decide("bad.example").Action);
        Assert.Equal(5, woken);
    }

    // Mutants: block a category the parent did not choose; miss one that is chosen.
    [Fact]
    public void OnlyChosenCategoriesAreInTheTable()
    {
        _store.Sync(new RuleSetDto { WebFilter = new WebFilterRuleDto { BlockedCategories = ["gambling"] } });
        _store.SyncBlocklists(new BlocklistPackDto
        {
            Version = 1,
            Categories =
            [
                new BlocklistCategoryDto { Category = "gambling", Domains = ["casino.example"] },
                new BlocklistCategoryDto { Category = "dating", Domains = ["dating.example"] },
            ],
        });
        Assert.Equal("category:gambling", _store.FilterTable(null).Decide("casino.example").Reason);
        Assert.Equal(DnsAction.Forward, _store.FilterTable(null).Decide("dating.example").Action);
    }

    // Mutants: stay half on after a failure; retry at every check; tell the parent nothing, or every minute.
    [Theory]
    [InlineData("port")]
    [InlineData("silent")]
    [InlineData("firewall")]
    [InlineData("dns")]
    public void WhenTheFilterCannotRunTheComputerStaysOpenAndTheParentIsTold(string part)
    {
        if (part == "port") _filter.Server.Fails = new InvalidOperationException("in use");
        if (part == "silent") _filter.Server.Silent = true;
        if (part == "firewall") _filter.Firewall.Fails = new InvalidOperationException("refused");
        if (part == "dns") _filter.Computer.Refuses = _ => true;
        _service.Tick(Now);
        Assert.True(_filter.Off);
        var alert = Assert.Single(_api.Alerts);
        Assert.Equal(("tamper", "warning", "proxy_failed"), (alert.Category, alert.Severity, alert.Metadata!["type"]));

        _filter.Server.Fails = _filter.Firewall.Fails = null;
        _filter.Server.Silent = false;
        _filter.Computer.Refuses = _ => false;
        _service.Tick(Now.AddSeconds(30));
        Assert.True(_filter.Off);
        _service.Tick(Now.AddSeconds(61));
        Assert.True(_filter.On);
        Assert.Single(_api.Alerts);
    }

    // Mutants: no alert; an alert at every check; the words of the old proxy.
    [Fact]
    public void ABypassIsRepairedAndToldOnceAnHour()
    {
        _service.Tick(Now);
        for (var minute = 1; minute <= 3; minute++)
        {
            _filter.Firewall.Active = false;
            _service.Tick(Now.AddMinutes(minute));
            Assert.True(_filter.On);
        }
        var alert = Assert.Single(_api.Alerts);
        Assert.Equal(("tamper", "critical", "proxy_disabled"), (alert.Category, alert.Severity, alert.Metadata!["type"]));
        Assert.Equal("Web filter was bypassed", alert.Title);
        Assert.DoesNotContain("proxy", alert.Body);
        _filter.Firewall.Active = false;
        _service.Tick(Now.AddMinutes(62));
        Assert.Equal(2, _api.Alerts.Count);
    }

    [Fact]
    public void AComputerWithTheFilterSwitchedOffForTestsIsNotTouched()
    {
        Service(new AgentConfig { ChildId = "child-1", DeviceId = "device-1", EnforceWebFilter = false }).Tick(Now);
        Assert.Empty(_filter.Computer.Log);
        Assert.Empty(_filter.Computer.Registry.Writes);
        Assert.Empty(_api.Alerts);
    }

    // Mutants: name the site; one alert for each request; send a helpline as a blocked site.
    [Fact]
    public async Task TheParentHearsOnceADayWithoutTheSitesName()
    {
        var table = new DnsFilterTable(blocked: ["bad.example"], categoryDomains: [new("casino.example", "gambling")]);
        await _service.ObserveAsync(table.Decide("bad.example"), Now);
        await _service.ObserveAsync(table.Decide("casino.example"), Now.AddHours(1));
        var alert = Assert.Single(_api.Alerts);
        Assert.Equal(("web_threat", "info", "web:2026-12-24"), (alert.Category, alert.Severity, alert.DedupeKey));
        Assert.DoesNotContain("bad.example", System.Text.Json.JsonSerializer.Serialize(alert));
        await _service.ObserveAsync(table.Decide("casino.example"), Now.AddDays(1));
        Assert.Equal("category", _api.Alerts[1].Metadata!["reason"]);
    }

    // A closed internet is the parent's own choice. Mutant: report every name during a pause.
    [Fact]
    public async Task APauseIsNotReported()
    {
        await _service.ObserveAsync(new DnsFilterTable(paused: true).Decide("other.example"), Now);
        Assert.Empty(_api.Alerts);
    }

    public void Dispose()
    {
        _store.Dispose();
        try
        {
            Directory.Delete(_dir, recursive: true);
        }
        catch (Exception)
        {
            // temp cleanup is best-effort
        }
    }

    private sealed class FakeApi() : ApiClient(new HttpClient(), new AgentConfig())
    {
        public List<AlertDto> Alerts { get; } = [];

        public override Task<bool> PostAlert(AlertDto alert, CancellationToken ct = default)
        {
            Alerts.Add(alert);
            return Task.FromResult(true);
        }
    }
}
