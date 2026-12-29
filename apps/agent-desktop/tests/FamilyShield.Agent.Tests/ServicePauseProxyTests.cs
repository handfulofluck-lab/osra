using System.Collections.Concurrent;
using FamilyShield.Agent.Services;
using Microsoft.Extensions.Logging;
using Microsoft.Extensions.Logging.Abstractions;
using Xunit;

namespace FamilyShield.Agent.Tests;

/// <summary>
/// #2024: the web filter during a pause of the family's plan. These rows began with the proxy that #624 replaced by a DNS
/// filter, and hold for the new one: during a pause nothing is filtered, read, logged or reported, and afterwards
/// everything is as before. The old row about certificates has no successor, because nothing decrypts a connection any more;
/// <see cref="ABrowserUsesTheNetworksOwnSettingsDuringAPause"/> looks at what the new filter changes instead.
/// Not covered: a real browser, and a service that is killed; those are rows in run-windows-web-filter.ps1.
/// </summary>
public sealed class ServicePauseProxyTests : IDisposable
{
    private static readonly DateTime Now = new(2026, 12, 24, 12, 0, 0, DateTimeKind.Utc);

    private readonly string _dir = Path.Combine(Path.GetTempPath(), "familyshield-tests", Guid.NewGuid().ToString("N"));
    private readonly LocalRuleStore _store;
    private readonly Lines _log = new();
    private readonly FakeApi _api = new();
    private readonly FakeFilter _filter = new();
    private readonly WebFilterService _service;
    private int _version;

    public ServicePauseProxyTests()
    {
        _store = new LocalRuleStore(NullLogger<LocalRuleStore>.Instance,
            Path.Combine(_dir, "agent.db"), Path.Combine(_dir, "status.json"));
        _service = new WebFilterService(_log, _store, _api, new AgentConfig { ChildId = "child-1", DeviceId = "device-1" },
            _filter.Controller, () => { });
    }

    private void Plan(string service) => _store.Sync(new RuleSetDto { Service = service, ServiceVersion = ++_version });

    private void Rules(bool siteNames) => _store.Sync(new RuleSetDto
    {
        SiteNames = siteNames,
        WebFilter = new WebFilterRuleDto { BlockedDomains = ["bad.example"] },
    });

    private Task Visit(string host, DateTime now) => _service.ObserveAsync(_store.FilterTable(null).Decide(host), host, now);

    // Mutants: only stop the resolver during a pause; leave the browser settings; do not come back after it.
    [Fact]
    public void ABrowserUsesTheNetworksOwnSettingsDuringAPause()
    {
        var before = _filter.Computer.Registry.Snapshot();
        _service.Tick(Now);
        Assert.True(_filter.On);
        Assert.NotEqual(before, _filter.Computer.Registry.Snapshot());

        Plan("paused");
        _service.Tick(Now);
        Assert.True(_filter.Off);
        // Only the note of the last list stays, for a list of ours that comes back late.
        Assert.Equal(before, _filter.Computer.Registry.Snapshot().Where(v => !v.Key.StartsWith(AdapterDns.LastPath, StringComparison.Ordinal)).ToDictionary());

        Plan("running");
        _service.Tick(Now);
        Assert.True(_filter.On);
        Assert.Empty(_api.Alerts);
    }

    // #2024. Mutants: drop the ServicePaused return in ObserveAsync; count the attempt all the same;
    // write the site's name to the log.
    [Fact]
    public async Task NothingAboutVisitedSitesIsKeptOrSentWhileThePlanIsPaused()
    {
        Rules(siteNames: true);
        _store.SyncBlocklists(new BlocklistPackDto { Helplines = [new HelplineEntryDto { Id = "help", Domains = ["help.example"] }] });
        var before = _store.FilterTable(null);
        _service.Tick(Now);
        _store.Sync(new RuleSetDto
        {
            Service = "paused", ServiceVersion = 1, SiteNames = true,
            WebFilter = new WebFilterRuleDto { BlockedDomains = ["bad.example"], SafeSearchEnforced = true },
        });
        // Asked just before the pause, noticed after it began.
        foreach (var host in new[] { "bad.example", "help.example" })
            await _service.ObserveAsync(before.Decide(host), host, Now);
        _service.Tick(Now);
        Assert.True(_filter.Off);
        foreach (var host in new[] { "bad.example", "help.example", "www.google.com" })
        {
            Assert.Equal(DnsDecision.Forward, _store.FilterTable(null).Decide(host));
            await Visit(host, Now);
        }
        Assert.Empty(_api.Alerts);
        Assert.Empty(_store.GetUnuploadedTelemetry().Urls);
        Assert.DoesNotContain(_log.All, line => line.Contains("example") || line.Contains("google"));

        _store.Sync(new RuleSetDto
        {
            Service = "running", ServiceVersion = 2, SiteNames = true,
            WebFilter = new WebFilterRuleDto { BlockedDomains = ["bad.example"] },
        });
        await Visit("bad.example", Now);
        await Visit("bad.example", Now.AddMinutes(1));
        Assert.Equal(1, Assert.Single(_api.Alerts).AttemptCount);
    }

    // #2024. Mutants: tell the parent although the pause has begun; count that untold alert as this hour's.
    [Fact]
    public void AFilterThatFailsWhileThePauseBeginsRaisesNoAlert()
    {
        _filter.Computer.Refuses = _ =>
        {
            _store.Sync(new RuleSetDto { Service = "paused", ServiceVersion = 1 });
            return true;
        };
        _service.Tick(Now);
        Assert.True(_store.ServicePaused);
        Assert.Empty(_api.Alerts);

        _filter.Computer.Refuses = _ => true;
        _service.Tick(Now.AddSeconds(30));
        Assert.Empty(_api.Alerts);
        _store.Sync(new RuleSetDto { Service = "running", ServiceVersion = 2 });
        _service.Tick(Now.AddMinutes(1));
        Assert.Equal("proxy_failed", Assert.Single(_api.Alerts).Metadata!["type"]);
    }

    // Mutant: try to start during a pause, which uses up the one alert an hour before anybody may hear it.
    [Fact]
    public void AFilterThatCannotStartRaisesNoAlertDuringAPause()
    {
        _filter.Server.Fails = new InvalidOperationException("in use");
        Plan("paused");
        _service.Tick(Now);
        Assert.Empty(_api.Alerts);

        Plan("running");
        _service.Tick(Now.AddMinutes(1));
        var alert = Assert.Single(_api.Alerts);
        Assert.Equal(("tamper", "warning", "proxy_failed"), (alert.Category, alert.Severity, alert.Metadata!["type"]));
        Assert.Equal("Web filter failed to start", alert.Title);
    }

    public void Dispose()
    {
        _store.Dispose();
        try { Directory.Delete(_dir, recursive: true); }
        catch (Exception) { /* temp cleanup is best-effort */ }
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

    private sealed class Lines : ILogger<WebFilterService>
    {
        public ConcurrentQueue<string> All { get; } = new();
        public IDisposable? BeginScope<TState>(TState state) where TState : notnull => null;
        public bool IsEnabled(LogLevel logLevel) => true;
        public void Log<TState>(LogLevel logLevel, EventId eventId, TState state, Exception? exception, Func<TState, Exception?, string> formatter) =>
            All.Enqueue(formatter(state, exception));
    }
}
