using FamilyShield.Agent.Services;
using Microsoft.Extensions.Logging.Abstractions;
using Xunit;

namespace FamilyShield.Agent.Tests;

/// <summary>
/// #1066 part C: one foreground executable becomes at most one first-use alert, with the pairing
/// baseline seeded first and the system surfaces silent.
/// </summary>
public sealed class AppFirstRunReporterTests : IDisposable
{
    private readonly string _dbPath;

    public AppFirstRunReporterTests()
    {
        _dbPath = Path.Combine(Path.GetTempPath(), "familyshield-tests", Guid.NewGuid().ToString("N") + ".db");
    }

    private LocalRuleStore OpenStore()
    {
        var store = new LocalRuleStore(NullLogger<LocalRuleStore>.Instance, _dbPath);
        store.Initialize();
        return store;
    }

    private sealed class FakeApi : ApiClient
    {
        public bool Ok { get; set; } = true;
        public List<AlertDto> Posted { get; } = [];
        public FakeApi() : base(new HttpClient(), new AgentConfig()) { }

        public override Task<bool> PostAlert(AlertDto alert, CancellationToken ct = default)
        {
            Posted.Add(alert);
            return Task.FromResult(Ok);
        }
    }

    [Fact]
    public async Task TheFirstObservationSeedsAndReportsNothing()
    {
        using var store = OpenStore();
        var api = new FakeApi();
        var reporter = new AppFirstRunReporter(store, api, new AgentConfig());

        Assert.False(await reporter.ObserveAsync(@"C:\Apps\Tool.exe", "Tool.exe", "Tool"));
        Assert.Empty(api.Posted);
        Assert.True(store.FirstRunSeedRecorded());
        Assert.True(store.FirstRunSeen(@"c:\apps\tool.exe"));
    }

    [Fact]
    public async Task AnAppOpenedAfterTheBaselineAlertsOnce()
    {
        using var store = OpenStore();
        var api = new FakeApi();
        var reporter = new AppFirstRunReporter(store, api, new AgentConfig());
        await reporter.ObserveAsync(@"C:\Apps\Tool.exe", "Tool.exe", "Tool");

        Assert.True(await reporter.ObserveAsync(@"C:\Apps\Game.exe", "Game.exe", "Cool Game"));
        var alert = Assert.Single(api.Posted);
        Assert.Equal("app_first_used", alert.Category);
        Assert.Equal("Cool Game", alert.Metadata!["appName"]);
        Assert.Contains(@"c:\apps\game.exe", alert.DedupeKey!);

        // And never again.
        Assert.False(await reporter.ObserveAsync(@"C:\Apps\Game.exe", "Game.exe", "Cool Game"));
        Assert.Single(api.Posted);
    }

    [Fact]
    public async Task ANamelessAppFallsBackToTheFileName()
    {
        using var store = OpenStore();
        var api = new FakeApi();
        var reporter = new AppFirstRunReporter(store, api, new AgentConfig());
        await reporter.ObserveAsync(@"C:\Apps\Tool.exe", "Tool.exe", "Tool");

        await reporter.ObserveAsync(@"C:\Apps\mystery.exe", "mystery.exe", "   ");

        var alert = Assert.Single(api.Posted);
        Assert.Equal("mystery", alert.Metadata!["appName"]);
    }

    [Fact]
    public async Task ASystemSurfaceIsRememberedSilently()
    {
        using var store = OpenStore();
        var api = new FakeApi();
        var reporter = new AppFirstRunReporter(store, api, new AgentConfig());
        await reporter.ObserveAsync(@"C:\Apps\Tool.exe", "Tool.exe", "Tool");

        Assert.False(await reporter.ObserveAsync(@"C:\Windows\System32\notepad.exe", "notepad.exe", "Notepad"));

        Assert.Empty(api.Posted);
        Assert.True(store.FirstRunSeen(@"c:\windows\system32\notepad.exe"));
    }

    [Fact]
    public async Task AFailedPostIsRetriedRatherThanLost()
    {
        using var store = OpenStore();
        var api = new FakeApi { Ok = false };
        var reporter = new AppFirstRunReporter(store, api, new AgentConfig());
        await reporter.ObserveAsync(@"C:\Apps\Tool.exe", "Tool.exe", "Tool");

        Assert.False(await reporter.ObserveAsync(@"C:\Apps\Game.exe", "Game.exe", "Game"));
        Assert.False(store.FirstRunSeen(@"c:\apps\game.exe"));   // so it stays news

        api.Ok = true;
        Assert.True(await reporter.ObserveAsync(@"C:\Apps\Game.exe", "Game.exe", "Game"));
    }

    [Fact]
    public void TheBaselineSurvivesAReopen()
    {
        using (var store = OpenStore())
        {
            store.RecordFirstRunSeed(new[] { @"c:\apps\tool.exe" });
            store.RememberFirstRun(@"c:\apps\game.exe");
        }

        using var reopened = OpenStore();
        Assert.True(reopened.FirstRunSeedRecorded());
        Assert.True(reopened.FirstRunSeen(@"C:\Apps\Tool.exe"));
        Assert.True(reopened.FirstRunSeen(@"c:\apps\game.exe"));
    }

    [Fact]
    public async Task ABrowserUpdateIsNotANewFirstUse()
    {
        // Mutant: compare the exact path only. Chrome's version folder changes on every update, so the
        // parent would be paged once per update for an app they have already been told about.
        using var store = OpenStore();
        var api = new FakeApi();
        var reporter = new AppFirstRunReporter(store, api, new AgentConfig());
        await reporter.ObserveAsync(
            @"C:\Program Files\Google\Chrome\Application\128.0\chrome.exe", "chrome.exe", "Google Chrome");

        Assert.False(await reporter.ObserveAsync(
            @"C:\Program Files\Google\Chrome\Application\129.0\chrome.exe", "chrome.exe", "Google Chrome"));

        Assert.Empty(api.Posted);
        Assert.True(store.FirstRunSeen(@"c:\program files\google\chrome\application\129.0\chrome.exe"));
    }

    [Fact]
    public async Task ADifferentAppWithTheSameNameIsStillNews()
    {
        // Mutant: match on the file name alone. Two unrelated tools called app.exe would merge, and the
        // second one would never reach the parent.
        using var store = OpenStore();
        var api = new FakeApi();
        var reporter = new AppFirstRunReporter(store, api, new AgentConfig());
        await reporter.ObserveAsync(@"C:\Apps\VendorA\app.exe", "app.exe", "Vendor A Tool");

        Assert.True(await reporter.ObserveAsync(@"C:\Apps\VendorB\app.exe", "app.exe", "Vendor B Tool"));

        var alert = Assert.Single(api.Posted);
        Assert.Equal("Vendor B Tool", alert.Metadata!["appName"]);
    }

    private sealed class FakeSource : IInstalledAppSource
    {
        public List<InstalledApp> Apps { get; } = [];
        public bool Complete { get; set; } = true;
        public InstalledInventory Read() => new(Apps.ToList(), Complete);
    }

    [Fact]
    public async Task TheInventoryAtPairingSeedsFirstUse()
    {
        // #1722 review point 3, the case #1066 requires: an app already installed when the family pairs
        // is not news when it is opened later. Mutant: seed only the first foreground process, and both
        // of these apps become first-use alerts the first time the child opens them.
        using var store = OpenStore();
        var source = new FakeSource();
        source.Apps.Add(new InstalledApp("{office}", "Office", @"C:\Program Files\Office\office.exe"));
        source.Apps.Add(new InstalledApp("{tool}", "Tool", @"C:\Program Files\Vendor\tool.exe"));
        var installs = new AppInstallReporter(source, store, new FakeApi(), new AgentConfig());

        Assert.Equal(0, await installs.RunOnceAsync("OSRA.Agent"));
        Assert.True(store.FirstRunSeedRecorded());

        var api = new FakeApi();
        var firstUse = new AppFirstRunReporter(store, api, new AgentConfig());
        Assert.False(await firstUse.ObserveAsync(@"C:\Program Files\Office\office.exe", "office.exe", "Office"));
        Assert.False(await firstUse.ObserveAsync(@"C:\Program Files\Vendor\tool.exe", "tool.exe", "Tool"));
        Assert.Empty(api.Posted);
    }

    [Fact]
    public async Task AnAppInstalledAfterPairingAlertsOnItsFirstOpen()
    {
        // The other side: the inventory seed must not swallow a genuinely new app's first use, including
        // one installed and opened inside the same minute.
        using var store = OpenStore();
        var source = new FakeSource();
        source.Apps.Add(new InstalledApp("{office}", "Office", @"C:\Program Files\Office\office.exe"));
        var installs = new AppInstallReporter(source, store, new FakeApi(), new AgentConfig());
        await installs.RunOnceAsync("OSRA.Agent");

        source.Apps.Add(new InstalledApp("{game}", "Game", @"C:\Games\Game\game.exe"));
        await installs.RunOnceAsync("OSRA.Agent");   // the install itself is news

        var api = new FakeApi();
        var firstUse = new AppFirstRunReporter(store, api, new AgentConfig());
        Assert.True(await firstUse.ObserveAsync(@"C:\Games\Game\game.exe", "game.exe", "Game"));

        var alert = Assert.Single(api.Posted);
        Assert.Equal("app_first_used", alert.Category);
    }

    [Fact]
    public async Task AnInventoryEntryWithoutAnExecutableIsCountedNotSeeded()
    {
        // #1722 review point 3: "report any unresolvable identity separately." An entry with no declared
        // executable has no path to key on, so it stays news — and the count says so.
        using var store = OpenStore();
        var source = new FakeSource();
        source.Apps.Add(new InstalledApp("{office}", "Office", @"C:\Program Files\Office\office.exe"));
        source.Apps.Add(new InstalledApp("{nameless-path}", "Patchy"));
        var installs = new AppInstallReporter(source, store, new FakeApi(), new AgentConfig());

        await installs.RunOnceAsync("OSRA.Agent");

        Assert.Equal(1, installs.UnresolvableFirstRunSeeds);
        Assert.True(store.FirstRunSeen(@"c:\program files\office\office.exe"));
    }

    [Fact]
    public async Task ThePairingSeedSurvivesARestart()
    {
        // Mutant: keep the baseline in memory. A restart then re-seeds from a machine the child has been
        // using, and everything opened in between becomes news.
        var source = new FakeSource();
        source.Apps.Add(new InstalledApp("{office}", "Office", @"C:\Program Files\Office\office.exe"));
        using (var store = OpenStore())
        {
            await new AppInstallReporter(source, store, new FakeApi(), new AgentConfig()).RunOnceAsync("OSRA.Agent");
        }

        using var reopened = OpenStore();
        var api = new FakeApi();
        var firstUse = new AppFirstRunReporter(reopened, api, new AgentConfig());
        Assert.False(await firstUse.ObserveAsync(@"C:\Program Files\Office\office.exe", "office.exe", "Office"));
        Assert.Empty(api.Posted);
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
