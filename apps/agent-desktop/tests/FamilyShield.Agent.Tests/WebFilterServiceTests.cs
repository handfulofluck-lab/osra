using FamilyShield.Agent.Services;
using Microsoft.Extensions.Logging.Abstractions;
using Xunit;

namespace FamilyShield.Agent.Tests;

/// <summary>
/// #624: when the filter runs, when it lets go, and what the parent hears. A pause of the family's plan: ServicePauseProxyTests.
/// </summary>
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

    // #624, an update. Mutants: end the hold with the old service; end it before the new filter answers; never end it.
    [Fact]
    public void TheHoldOfAnUpdateStaysUntilTheNextFilterAnswers()
    {
        _service.Tick(Now);
        _service.HoldForUpdate();
        _service.Tick(Now.AddSeconds(10)); // Windows Installer has not stopped the old service yet
        Assert.True(_filter.Firewall.Held);
        _filter.Controller.Suspend();
        Assert.True(_filter.Firewall.Held);

        using var next = new WebFilterService(NullLogger<WebFilterService>.Instance, _store, _api,
            new AgentConfig { ChildId = "child-1", DeviceId = "device-1" }, _filter.NewController(out _), () => { });
        _filter.Computer.Log.Clear();
        _filter.Firewall.EndsRefused = 1;
        next.Tick(Now.AddMinutes(1));
        Assert.True(_filter.On);
        Assert.True(_filter.Firewall.Held);
        next.Tick(Now.AddMinutes(1).AddSeconds(10));
        Assert.False(_filter.Firewall.Held);
        var log = _filter.Computer.Log;
        Assert.True(log.IndexOf("firewall on") >= 0 && log.IndexOf("firewall on") < log.IndexOf("hold off"));
        Assert.Empty(_api.Alerts);
    }

    // Mutants: open the computer at the first failure; keep it without internet when the new filter can't run at all; tell
    // the parent before the computer is open, or not again after that alert was lost.
    [Fact]
    public void AFilterThatCannotRunAfterAnUpdateOpensTheComputerAtTheSecondTry()
    {
        _filter.Firewall.Held = true;
        _filter.Server.Fails = new InvalidOperationException("made up");
        _api.Held = () => _filter.Firewall.Held;
        _service.Tick(Now);
        Assert.True(_filter.Firewall.Held);
        _api.Alerts.Clear(); // lost: nobody could reach the server
        _service.Tick(Now + WebFilterService.RetryAfterFailure);
        Assert.False(_filter.Firewall.Held);
        Assert.Equal("proxy_failed", Assert.Single(_api.Alerts).Metadata!["type"]);
        _service.Tick(Now + 2 * WebFilterService.RetryAfterFailure);
        Assert.Single(_api.Alerts); // that one arrived
    }

    // Mutant: wait for the updater's word for ever, and an update that never came leaves its rules in Windows.
    [Fact]
    public void AnUpdateThatNeverComesEndsAfterTenMinutes()
    {
        var time = TimeSpan.FromHours(3);
        _service.Uptime = () => time;
        _service.Tick(Now);
        _service.HoldForUpdate();
        time += WebFilterService.LongestUpdate - TimeSpan.FromSeconds(1);
        _service.Tick(Now.AddMinutes(1));
        Assert.True(_filter.Firewall.Held);
        time += TimeSpan.FromSeconds(1);
        _service.Tick(Now.AddMinutes(2));
        Assert.False(_filter.Firewall.Held);
        Assert.True(_filter.On);
    }

    // Mutants: update without a hold; hold a computer that has no filter; keep the hold when the update hasn't come.
    [Fact]
    public void WithoutAHoldThereIsNoUpdateAndWithoutAnUpdateNoHold()
    {
        _service.HoldForUpdate();
        Assert.False(_filter.Firewall.Held);

        _service.Tick(Now);
        _filter.Firewall.HoldFails = true;
        Assert.Throws<InvalidOperationException>(_service.HoldForUpdate);
        _filter.Firewall.HoldFails = false;
        _service.HoldForUpdate();
        _service.UpdateIsOver();
        _service.Tick(Now.AddSeconds(10));
        Assert.False(_filter.Firewall.Held);

        // The plan is paused while the update runs, or an unpaired service cleans up.
        _service.HoldForUpdate();
        _store.Sync(new RuleSetDto { Service = "paused", ServiceVersion = 1 });
        _service.Tick(Now.AddSeconds(20));
        Assert.False(_filter.Firewall.Held);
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

    // Mutants: clean up before the filter starts; clean up in the same loop, so that new rules wait for it.
    [Fact]
    public async Task ACleanUpThatTakesForeverHoldsNothingUp()
    {
        using var cleaning = new ManualResetEventSlim();
        using var finish = new ManualResetEventSlim();
        var onBeforeCleaning = false;
        using var service = _filter.Service(_store, _api, new AgentConfig { ChildId = "child-1", DeviceId = "device-1" }, () =>
        {
            onBeforeCleaning = _filter.On;
            cleaning.Set();
            finish.Wait();
        });
        await service.StartAsync(CancellationToken.None);
        try
        {
            Assert.True(cleaning.Wait(TimeSpan.FromSeconds(20)));
            Assert.True(onBeforeCleaning);
            _store.Sync(new RuleSetDto { Service = "paused", ServiceVersion = 1 });
            Assert.True(SpinWait.SpinUntil(() => _filter.Off, TimeSpan.FromSeconds(5)));
        }
        finally
        {
            finish.Set();
            await service.StopAsync(CancellationToken.None);
        }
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

    // Another program can hold the port at the first start, when there may be no network either. Mutants: count an alert
    // that did not arrive; send it again after it did.
    [Fact]
    public void AnAlertThatDidNotArriveIsSentAgainAtTheNextTry()
    {
        _filter.Server.Fails = new InvalidOperationException("in use");
        _api.Offline = true;
        _service.Tick(Now);
        _service.Tick(Now.AddMinutes(2));
        Assert.Equal(2, _api.Alerts.Count);
        _api.Offline = false;
        _service.Tick(Now.AddMinutes(4));
        Assert.Equal(3, _api.Alerts.Count);
        _service.Tick(Now.AddMinutes(6));
        Assert.Equal(3, _api.Alerts.Count);
        Assert.All(_api.Alerts, alert => Assert.Equal("proxy_failed", alert.Metadata!["type"]));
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

    // The settings are back at once, so nothing else would send it later. Mutants: count an alert that did not arrive; try
    // at every check; send it again after it did arrive; keep it over a pause of the plan (#2024).
    [Theory]
    [InlineData(false)]
    [InlineData(true)]
    public void ABypassAlertThatDidNotArriveIsSentAgain(bool pausedMeanwhile)
    {
        _service.Tick(Now);
        _api.Offline = true;
        _filter.Firewall.Active = false;
        _service.Tick(Now.AddMinutes(1));
        _service.Tick(Now.AddMinutes(1).AddSeconds(30));
        Assert.Single(_api.Alerts);
        if (pausedMeanwhile)
        {
            _store.Sync(new RuleSetDto { Service = "paused", ServiceVersion = 1 });
            _service.Tick(Now.AddMinutes(2));
            _store.Sync(new RuleSetDto { Service = "running", ServiceVersion = 2 });
        }
        _api.Offline = false;
        _service.Tick(Now.AddMinutes(3));
        _service.Tick(Now.AddMinutes(5));
        Assert.Equal(pausedMeanwhile ? 1 : 2, _api.Alerts.Count);
        Assert.All(_api.Alerts, alert => Assert.Equal("proxy_disabled", alert.Metadata!["type"]));
    }

    [Fact]
    public void AComputerWithTheFilterSwitchedOffForTestsIsNotTouched()
    {
        Service(new AgentConfig { ChildId = "child-1", DeviceId = "device-1", EnforceWebFilter = false }).Tick(Now);
        Assert.Empty(_filter.Computer.Log);
        Assert.Empty(_filter.Computer.Registry.Writes);
        Assert.Empty(_api.Alerts);
    }

    private Task Visit(string host, DateTime now) => _service.ObserveAsync(_store.FilterTable(null).Decide(host), host, now);

    private void Rules(bool siteNames) => _store.Sync(new RuleSetDto
    {
        SiteNames = siteNames,
        WebFilter = new WebFilterRuleDto { BlockedDomains = ["bad.example", "worse.example", "strict.bing.com", "osratech.com"] },
    });

    // #1218, #1222. Mutants: send the name in the child's spelling; one alert a day; one alert for each question; a count
    // for all sites together; a count that starts again.
    [Fact]
    public async Task WithTheSwitchOnEachNewAttemptIsReportedWithTheSite()
    {
        Rules(siteNames: true);
        await Visit("WWW.Bad.Example.", Now);
        await Visit("www.bad.example", Now.AddMinutes(9));
        await Visit("worse.example", Now.AddMinutes(9));
        await Visit("www.bad.example", Now.AddMinutes(10));
        Assert.Equal([("www.bad.example", 1), ("worse.example", 1), ("www.bad.example", 2)],
            _api.Alerts.Select(a => ((string)a.Metadata!["domain"], a.AttemptCount!.Value)));
        Assert.All(_api.Alerts, a => Assert.Equal(("web_threat", "info"), (a.Category, a.Severity)));
        Assert.All(_api.Alerts, AssertBlockedSiteWords);
        Assert.Equal("domain:www.bad.example:2026-12-24", _api.Alerts[2].DedupeKey);
        await Visit("www.bad.example", Now.AddDays(1));
        Assert.Equal(1, _api.Alerts[3].AttemptCount);
    }

    // Mutants: treat a missing switch as on; name the site in the key, the reason or the text; count per site.
    [Theory]
    [InlineData("""{"siteNames":false,"webFilter":{"blockedDomains":["bad.example","worse.example"]}}""")]
    [InlineData("""{"webFilter":{"blockedDomains":["bad.example","worse.example"]}}""")]
    public async Task WithTheSwitchOffOrMissingNoNameLeavesTheComputer(string rules)
    {
        _store.Sync(System.Text.Json.JsonSerializer.Deserialize<RuleSetDto>(rules)!);
        await Visit("bad.example", Now);
        await Visit("worse.example", Now.AddMinutes(1));
        await Visit("worse.example", Now.AddMinutes(10));
        Assert.Equal([1, 2], _api.Alerts.Select(a => a.AttemptCount!.Value));
        Assert.All(_api.Alerts, a => Assert.Equal("web:2026-12-24", a.DedupeKey));
        Assert.All(_api.Alerts, AssertBlockedSiteWords);
        Assert.All(_api.Alerts, a => Assert.DoesNotContain("example", System.Text.Json.JsonSerializer.Serialize(a)));
    }

    // Mutants: words that say the child opened the page; the site's name in the title or the text.
    private static void AssertBlockedSiteWords(AlertDto alert)
    {
        Assert.Equal("Blocked site", alert.Title);
        Assert.Equal("This device tried to connect to a blocked site, and OSRA stopped it. This can happen in the background, even if nobody opened the page.", alert.Body);
    }

    // Mutant: report OSRA's own names or an enforcement host that a family's rule happens to block.
    [Theory]
    [InlineData(true)]
    [InlineData(false)]
    public async Task ANameThatSaysNothingAboutTheChildIsNeverReported(bool siteNames)
    {
        Rules(siteNames);
        await Visit("strict.bing.com", Now);
        await Visit("www.osratech.com", Now);
        Assert.Empty(_api.Alerts);
        Assert.True(DnsFilterTable.IsExcludedFromReports("connectivitycheck.gstatic.com"));
        Assert.False(DnsFilterTable.IsExcludedFromReports("notosratech.com"));
    }

    // The server ignores a count that is not higher than the last one. Mutants: keep the count in memory only; save the
    // name; carry the count over to another child.
    [Fact]
    public async Task TheCountOutlivesARestartWithoutTheNameInTheFile()
    {
        Rules(siteNames: true);
        await Visit("www.bad.example", Now);
        _store.Dispose();
        await using (var file = new FileStream(Path.Combine(_dir, "agent.db"), FileMode.Open, FileAccess.Read, FileShare.ReadWrite))
        {
            var bytes = new byte[file.Length];
            await file.ReadExactlyAsync(bytes);
            Assert.DoesNotContain("www.bad.example", System.Text.Encoding.UTF8.GetString(bytes));
        }
        using var again = new LocalRuleStore(NullLogger<LocalRuleStore>.Instance,
            Path.Combine(_dir, "agent.db"), Path.Combine(_dir, "status.json"));
        Assert.Equal(2, again.NextBlockedAttempt("www.bad.example", "2026-12-24"));
        again.CommitEnrollmentBoundary("another-child", hasFractionalCarry: false);
        Assert.Equal(1, again.NextBlockedAttempt("www.bad.example", "2026-12-24"));
    }

    // A closed internet is the parent's own choice. Mutant: report every name during a pause.
    [Fact]
    public async Task APauseIsNotReported()
    {
        await _service.ObserveAsync(new DnsFilterTable(paused: true).Decide("other.example"), "other.example", Now);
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
        public bool Offline { get; set; }
        /// <summary>During the hold of an update Windows finds no server by its name.</summary>
        public Func<bool> Held { get; set; } = () => false;

        public override Task<bool> PostAlert(AlertDto alert, CancellationToken ct = default)
        {
            Alerts.Add(alert);
            return Task.FromResult(!Offline && !Held());
        }
    }
}
