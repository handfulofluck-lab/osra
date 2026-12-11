using FamilyShield.Agent.Services;
using Microsoft.Extensions.Logging.Abstractions;
using Xunit;

namespace FamilyShield.Agent.Tests;

/// <summary>
/// #1066 part C: one pass over the inventory becomes at most one alert per new app. The fake source
/// stands in for the registry, so every row exercises the plumbing rather than the machine.
/// </summary>
public sealed class AppInstallReporterTests : IDisposable
{
    private readonly string _dbPath;

    public AppInstallReporterTests()
    {
        _dbPath = Path.Combine(Path.GetTempPath(), "familyshield-tests", Guid.NewGuid().ToString("N") + ".db");
    }

    private LocalRuleStore OpenStore()
    {
        var store = new LocalRuleStore(NullLogger<LocalRuleStore>.Instance, _dbPath);
        store.Initialize();
        return store;
    }

    private sealed class FakeSource : IInstalledAppSource
    {
        public List<InstalledApp> Apps { get; } = [];
        public IReadOnlyList<InstalledApp> Read() => Apps;
    }

    private sealed class FakeApi : ApiClient
    {
        public bool Ok { get; init; } = true;
        public List<AlertDto> Posted { get; } = [];
        public FakeApi() : base(new HttpClient(), new AgentConfig()) { }

        public override Task<bool> PostAlert(AlertDto alert, CancellationToken ct = default)
        {
            Posted.Add(alert);
            return Task.FromResult(Ok);
        }
    }

    [Fact]
    public async Task TheFirstPassSeedsAndReportsNothing()
    {
        using var store = OpenStore();
        var source = new FakeSource();
        source.Apps.Add(new InstalledApp("{firefox}", "Mozilla Firefox"));
        source.Apps.Add(new InstalledApp("{edge}", "Microsoft Edge"));
        var api = new FakeApi();
        var reporter = new AppInstallReporter(source, store, api, new AgentConfig());

        var alerted = await reporter.RunOnceAsync("OSRA.Agent");

        Assert.Equal(0, alerted);
        Assert.Empty(api.Posted);
        Assert.True(store.InstallSeedRecorded());
        Assert.True(store.InstallSeededKnown("{firefox}"));
    }

    [Fact]
    public async Task AnAppThatAppearsAfterTheSeedIsReportedOnce()
    {
        using var store = OpenStore();
        var source = new FakeSource();
        source.Apps.Add(new InstalledApp("{edge}", "Microsoft Edge"));
        var api = new FakeApi();
        var reporter = new AppInstallReporter(source, store, api, new AgentConfig());
        await reporter.RunOnceAsync("OSRA.Agent");

        source.Apps.Add(new InstalledApp("{firefox}", "Mozilla Firefox"));
        var alerted = await reporter.RunOnceAsync("OSRA.Agent");

        Assert.Equal(1, alerted);
        var alert = Assert.Single(api.Posted);
        Assert.Equal("install_request", alert.Category);
        Assert.Equal("info", alert.Severity);
        Assert.Equal("Mozilla Firefox", alert.Metadata!["appName"]);
        Assert.Equal("{firefox}", alert.Metadata["packageId"]);
        // One key per install event, so a retried POST is one row.
        Assert.Contains("{firefox}", alert.DedupeKey!);

        // And never again on the next pass.
        Assert.Equal(0, await reporter.RunOnceAsync("OSRA.Agent"));
        Assert.Single(api.Posted);
    }

    [Fact]
    public async Task AFailedPostIsNotRememberedSoTheNextPassRetries()
    {
        using var store = OpenStore();
        var source = new FakeSource();
        source.Apps.Add(new InstalledApp("{edge}", "Microsoft Edge"));
        var api = new FakeApi { Ok = false };
        var reporter = new AppInstallReporter(source, store, api, new AgentConfig());
        await reporter.RunOnceAsync("OSRA.Agent");

        source.Apps.Add(new InstalledApp("{firefox}", "Mozilla Firefox"));
        Assert.Equal(0, await reporter.RunOnceAsync("OSRA.Agent"));   // post failed
        Assert.Null(store.InstallLastAlert("{firefox}"));             // so it was not remembered

        api.Ok = true;
        Assert.Equal(1, await reporter.RunOnceAsync("OSRA.Agent"));   // retried on the next pass
    }

    [Fact]
    public async Task AReinstallInsideTheThrottleIsSilentButKnown()
    {
        using var store = OpenStore();
        var now = new DateTimeOffset(2026, 12, 12, 3, 0, 0, TimeSpan.Zero);
        var source = new FakeSource();
        source.Apps.Add(new InstalledApp("{edge}", "Microsoft Edge"));
        var api = new FakeApi();
        var reporter = new AppInstallReporter(source, store, api, new AgentConfig(), () => now);
        await reporter.RunOnceAsync("OSRA.Agent");

        source.Apps.Add(new InstalledApp("{firefox}", "Mozilla Firefox"));
        Assert.Equal(1, await reporter.RunOnceAsync("OSRA.Agent"));

        // The app is removed and comes back two hours later: not a second page, but known.
        source.Apps.RemoveAll(a => a.Id == "{firefox}");
        await reporter.RunOnceAsync("OSRA.Agent");
        now = now.AddHours(2);
        source.Apps.Add(new InstalledApp("{firefox}", "Mozilla Firefox"));
        Assert.Equal(0, await reporter.RunOnceAsync("OSRA.Agent"));

        // After the window it may alert again: it is a new install event.
        now = now.AddHours(23);
        source.Apps.RemoveAll(a => a.Id == "{firefox}");
        await reporter.RunOnceAsync("OSRA.Agent");
        source.Apps.Add(new InstalledApp("{firefox}", "Mozilla Firefox"));
        Assert.Equal(1, await reporter.RunOnceAsync("OSRA.Agent"));
    }

    [Fact]
    public async Task AnAppWithNoLabelIsNeverReported()
    {
        // The reader skips entries without a display name, and the reporter trusts the source; this
        // row pins the other half: an id that arrives with a blank label must not become a page that
        // reads as a package id.
        using var store = OpenStore();
        var source = new FakeSource();
        source.Apps.Add(new InstalledApp("{edge}", "Microsoft Edge"));
        var api = new FakeApi();
        var reporter = new AppInstallReporter(source, store, api, new AgentConfig());
        await reporter.RunOnceAsync("OSRA.Agent");

        source.Apps.Add(new InstalledApp("{nameless}", "   "));
        await reporter.RunOnceAsync("OSRA.Agent");

        Assert.DoesNotContain(api.Posted, a => a.Metadata!["packageId"] as string == "{nameless}");
    }

    public void Dispose()
    {
        try
        {
            if (File.Exists(_dbPath)) File.Delete(_dbPath);
        }
        catch (IOException)
        {
        }
    }
}
