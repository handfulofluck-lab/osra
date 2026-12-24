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
    private const string UserA = "S-1-5-21-1111-1001";
    private const string UserB = "S-1-5-21-2222-1002";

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
        public bool Complete { get; set; } = true;
        public InstalledInventory Read() => new(Apps.ToList(), Complete);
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

    [Fact]
    public async Task AnAppThatStaysInstalledNeverAlertsTwiceHoweverLongItStays()
    {
        // Codex's finding 2 on #1722: the decision used to be made from the current inventory alone, so an
        // app that never disappeared re-alerted once the 24 h throttle expired. An install is an
        // appearance, not a presence.
        using var store = OpenStore();
        var now = new DateTimeOffset(2026, 12, 12, 3, 0, 0, TimeSpan.Zero);
        var source = new FakeSource();
        source.Apps.Add(new InstalledApp("{edge}", "Microsoft Edge"));
        var api = new FakeApi();
        var reporter = new AppInstallReporter(source, store, api, new AgentConfig(), () => now);
        await reporter.RunOnceAsync("OSRA.Agent");

        source.Apps.Add(new InstalledApp("{firefox}", "Mozilla Firefox"));
        Assert.Equal(1, await reporter.RunOnceAsync("OSRA.Agent"));

        // Nothing changes on the machine for two days.
        now = now.AddDays(2);
        Assert.Equal(0, await reporter.RunOnceAsync("OSRA.Agent"));
        Assert.Single(api.Posted);
    }

    [Fact]
    public async Task AReinstallAfterAnAbsenceIsNewsAgainOnceTheThrottleHasPassed()
    {
        // The other side of the same rule: absence then presence *is* an install, so the throttle decides.
        using var store = OpenStore();
        var now = new DateTimeOffset(2026, 12, 12, 3, 0, 0, TimeSpan.Zero);
        var source = new FakeSource();
        source.Apps.Add(new InstalledApp("{edge}", "Microsoft Edge"));
        var api = new FakeApi();
        var reporter = new AppInstallReporter(source, store, api, new AgentConfig(), () => now);
        await reporter.RunOnceAsync("OSRA.Agent");

        source.Apps.Add(new InstalledApp("{firefox}", "Mozilla Firefox"));
        Assert.Equal(1, await reporter.RunOnceAsync("OSRA.Agent"));

        // Gone for a day, then back: a real reinstall, outside the window.
        source.Apps.RemoveAll(a => a.Id == "{firefox}");
        Assert.Equal(0, await reporter.RunOnceAsync("OSRA.Agent"));
        now = now.AddHours(25);
        source.Apps.Add(new InstalledApp("{firefox}", "Mozilla Firefox"));
        Assert.Equal(1, await reporter.RunOnceAsync("OSRA.Agent"));
        Assert.Equal(2, api.Posted.Count);
    }

    [Fact]
    public void TheRecordedScanSurvivesAReopen()
    {
        using (var store = OpenStore())
        {
            store.RecordInstallScan(new[] { "{edge}", "{firefox}" });
        }

        using var reopened = OpenStore();
        var previous = reopened.InstallPreviousScan();
        Assert.Contains("{edge}", previous);
        Assert.Contains("{firefox}", previous);
        Assert.True(reopened.InstallPreviousScan().Contains("{EDGE}")); // case-insensitive
    }

    [Fact]
    public async Task ARetryKeepsTheFirstSeenMomentSoOneInstallIsOneEvent()
    {
        // Codex's remaining half of finding 2: "keep the same event identity until the service receives
        // an acknowledgement." Mutant: stamp the retry with the retry's own clock. A POST the server
        // accepted whose answer was lost then lands twice, two rows for one install.
        using var store = OpenStore();
        var now = new DateTimeOffset(2026, 12, 12, 3, 0, 0, TimeSpan.Zero);
        var source = new FakeSource();
        source.Apps.Add(new InstalledApp("{edge}", "Microsoft Edge"));
        var api = new FakeApi { Ok = false };
        var reporter = new AppInstallReporter(source, store, api, new AgentConfig(), () => now);
        await reporter.RunOnceAsync("OSRA.Agent");

        source.Apps.Add(new InstalledApp("{firefox}", "Mozilla Firefox"));
        Assert.Equal(0, await reporter.RunOnceAsync("OSRA.Agent"));   // post failed
        var first = Assert.Single(api.Posted).DedupeKey;

        now = now.AddMinutes(30);
        api.Ok = true;
        Assert.Equal(1, await reporter.RunOnceAsync("OSRA.Agent"));
        Assert.Equal(first, api.Posted.Last().DedupeKey);

        // Acknowledged, so nothing is left pending for it.
        Assert.Null(store.InstallPendingSince("{firefox}"));
    }

    [Fact]
    public async Task ARetryAfterARestartKeepsTheFirstSeenMoment()
    {
        // Codex's point 2: the identity must survive a service restart, not just a retry inside one
        // process. Mutant: keep the pending moment in memory; a restart then re-stamps the event and the
        // server sees two installs.
        var now = new DateTimeOffset(2026, 12, 12, 3, 0, 0, TimeSpan.Zero);
        var source = new FakeSource();
        source.Apps.Add(new InstalledApp("{edge}", "Microsoft Edge"));
        string first;
        using (var store = OpenStore())
        {
            var api = new FakeApi { Ok = false };
            var reporter = new AppInstallReporter(source, store, api, new AgentConfig(), () => now);
            await reporter.RunOnceAsync("OSRA.Agent");

            source.Apps.Add(new InstalledApp("{firefox}", "Mozilla Firefox"));
            await reporter.RunOnceAsync("OSRA.Agent");   // post failed, event left pending
            first = Assert.Single(api.Posted).DedupeKey;
        }

        // The service restarts: a new store handle on the same file, a new reporter, a later clock.
        now = now.AddMinutes(30);
        using var reopened = OpenStore();
        var api2 = new FakeApi();
        var reporter2 = new AppInstallReporter(source, reopened, api2, new AgentConfig(), () => now);
        Assert.Equal(1, await reporter2.RunOnceAsync("OSRA.Agent"));
        Assert.Equal(first, Assert.Single(api2.Posted).DedupeKey);
    }

    [Fact]
    public async Task APartialReadNeverBecomesASnapshot()
    {
        // Codex's point 1, the failure that would page a parent about software the child never touched:
        // a read that failed must not be remembered as "nothing is installed". Mutant: record the scan
        // unconditionally; the empty one then makes the next complete pass look like two reinstalls.
        using var store = OpenStore();
        var now = new DateTimeOffset(2026, 12, 12, 3, 0, 0, TimeSpan.Zero);
        var source = new FakeSource();
        source.Apps.Add(new InstalledApp("{edge}", "Microsoft Edge"));
        var api = new FakeApi();
        var reporter = new AppInstallReporter(source, store, api, new AgentConfig(), () => now);
        await reporter.RunOnceAsync("OSRA.Agent");

        source.Apps.Add(new InstalledApp("{firefox}", "Mozilla Firefox"));
        Assert.Equal(1, await reporter.RunOnceAsync("OSRA.Agent"));

        // The registry read fails (policy, hive locked) and returns nothing. The throttle has expired, so
        // only the guard stands between this and a false "installed" page.
        now = now.AddHours(25);
        source.Apps.Clear();
        source.Complete = false;
        Assert.Equal(0, await reporter.RunOnceAsync("OSRA.Agent"));

        source.Apps.Add(new InstalledApp("{edge}", "Microsoft Edge"));
        source.Apps.Add(new InstalledApp("{firefox}", "Mozilla Firefox"));
        source.Complete = true;
        Assert.Equal(0, await reporter.RunOnceAsync("OSRA.Agent"));
        Assert.Single(api.Posted);
    }

    [Fact]
    public async Task APartialFirstReadDoesNotSeed()
    {
        // Mutant: seed from whatever the first pass saw. A partial baseline then misses apps that are
        // installed, and the next complete pass calls every one of them new.
        using var store = OpenStore();
        var source = new FakeSource { Complete = false };
        source.Apps.Add(new InstalledApp("{edge}", "Microsoft Edge"));
        var api = new FakeApi();
        var reporter = new AppInstallReporter(source, store, api, new AgentConfig());

        Assert.Equal(0, await reporter.RunOnceAsync("OSRA.Agent"));
        Assert.False(store.InstallSeedRecorded());

        source.Complete = true;
        source.Apps.Add(new InstalledApp("{firefox}", "Mozilla Firefox"));
        Assert.Equal(0, await reporter.RunOnceAsync("OSRA.Agent"));
        Assert.True(store.InstallSeedRecorded());
        Assert.Empty(api.Posted);
    }

    [Fact]
    public async Task TheFirstUserSnapshotSeedsAndALaterAppIsReportedOnce()
    {
        // #1722 review point 1, with the seeding rule the contract states: the first snapshot after
        // pairing (or after a session change) is a baseline, not news; a later new app is.
        using var store = OpenStore();
        var now = new DateTimeOffset(2026, 12, 12, 3, 0, 0, TimeSpan.Zero);
        var source = new FakeSource();
        source.Apps.Add(new InstalledApp("{edge}", "Microsoft Edge"));
        var api = new FakeApi();
        var reporter = new AppInstallReporter(source, store, api, new AgentConfig(), () => now);
        await reporter.RunOnceAsync("OSRA.Agent");

        var baseline = new[] { new InstalledApp("{firefox}", "Mozilla Firefox") };
        Assert.Equal(0, await reporter.ObserveUserInventoryAsync(baseline, 1, UserA, now, true, "OSRA.Agent"));
        Assert.Empty(api.Posted);

        // A second live session (fast user switching): its first snapshot seeds its own baseline and must
        // not replace session 1's. Codex 7694879160 — the reporter must still see session 1's later app.
        var b = new[] { new InstalledApp("{editor}", "Editor") };
        Assert.Equal(0, await reporter.ObserveUserInventoryAsync(b, 2, UserB, now, true, "OSRA.Agent"));
        Assert.Empty(api.Posted);

        var later = baseline.Append(new InstalledApp("{game}", "Game")).ToArray();
        Assert.Equal(1, await reporter.ObserveUserInventoryAsync(later, 1, UserA, now, true, "OSRA.Agent"));
        Assert.Single(api.Posted);

        // The same snapshot again is not a second install.
        Assert.Equal(0, await reporter.ObserveUserInventoryAsync(later, 1, UserA, now, true, "OSRA.Agent"));
        Assert.Single(api.Posted);
    }

    [Fact]
    public async Task AUserSessionChangeSeedsInsteadOfAlerting()
    {
        // A new Windows session means someone else's inventory. Mutant: treat the first snapshot of a new
        // session as appearances and the parent is paged about every app that account already had.
        using var store = OpenStore();
        var now = new DateTimeOffset(2026, 12, 12, 3, 0, 0, TimeSpan.Zero);
        var source = new FakeSource();
        source.Apps.Add(new InstalledApp("{edge}", "Microsoft Edge"));
        var api = new FakeApi();
        var reporter = new AppInstallReporter(source, store, api, new AgentConfig(), () => now);
        await reporter.RunOnceAsync("OSRA.Agent");

        var session1 = new[] { new InstalledApp("{firefox}", "Mozilla Firefox") };
        await reporter.ObserveUserInventoryAsync(session1, 1, UserA, now, true, "OSRA.Agent");   // seeds
        Assert.Empty(api.Posted);

        var session2 = new[] { new InstalledApp("{xbox}", "Xbox"), new InstalledApp("{photo}", "Photos") };
        Assert.Equal(0, await reporter.ObserveUserInventoryAsync(session2, 2, UserB, now, true, "OSRA.Agent"));
        Assert.Empty(api.Posted);

        // ...and a new app in that session is still news.
        var session2More = session2.Append(new InstalledApp("{game}", "Game")).ToArray();
        Assert.Equal(1, await reporter.ObserveUserInventoryAsync(session2More, 2, UserB, now, true, "OSRA.Agent"));
    }

    [Fact]
    public async Task APartialUserReadDoesNotReplaceTheSnapshot()
    {
        // Mutant: store whatever arrived. The ids a failed read missed then come back as installs.
        using var store = OpenStore();
        var now = new DateTimeOffset(2026, 12, 12, 3, 0, 0, TimeSpan.Zero);
        var source = new FakeSource();
        source.Apps.Add(new InstalledApp("{edge}", "Microsoft Edge"));
        var api = new FakeApi();
        var reporter = new AppInstallReporter(source, store, api, new AgentConfig(), () => now);
        await reporter.RunOnceAsync("OSRA.Agent");

        var userApps = new[] { new InstalledApp("{firefox}", "Mozilla Firefox") };
        await reporter.ObserveUserInventoryAsync(userApps, 1, UserA, now, true, "OSRA.Agent");   // seeds

        // A failed read sends nothing; if one were sent anyway, it must not become the snapshot.
        Assert.Equal(0, await reporter.ObserveUserInventoryAsync(Array.Empty<InstalledApp>(), 1, UserA, now, false, "OSRA.Agent"));
        Assert.Contains("{firefox}", store.ReadUserInstallSnapshot(1, KeyOf(store, UserA))!.Ids);
    }

    private static string KeyOf(LocalRuleStore store, string userSid) =>
        AppInstallPolicy.UserKey(store.FirstRunOpaqueSalt(), userSid);

    [Fact]
    public async Task AReconnectByTheSameUserKeepsItsBaseline()
    {
        // Codex 7695455910: the original user reconnecting on the same session id keeps its baseline, so
        // an app that appears after the reconnect is news. Mutant: re-seed on every connection and the
        // app is swallowed.
        using var store = OpenStore();
        var now = new DateTimeOffset(2026, 12, 14, 10, 0, 0, TimeSpan.Zero);
        var source = new FakeSource();
        source.Apps.Add(new InstalledApp("{edge}", "Microsoft Edge"));
        var api = new FakeApi();
        var reporter = new AppInstallReporter(source, store, api, new AgentConfig(), () => now);
        await reporter.RunOnceAsync("OSRA.Agent");

        var baseline = new[] { new InstalledApp("{firefox}", "Mozilla Firefox") };
        await reporter.ObserveUserInventoryAsync(baseline, 1, UserA, now, true, "OSRA.Agent");   // seeds

        // Same session id, same authenticated user after a reconnect.
        var later = baseline.Append(new InstalledApp("{game}", "Game")).ToArray();
        Assert.Equal(1, await reporter.ObserveUserInventoryAsync(later, 1, UserA, now.AddMinutes(5), true, "OSRA.Agent"));
        Assert.Single(api.Posted);
    }

    [Fact]
    public async Task ADifferentUserOnTheSameNumericSessionSeedsOnceThenReportsItsNextAddition()
    {
        // Codex 7695455910: a new logon reusing the numeric session id must not inherit the previous
        // user's baseline; it seeds once and then reports one genuine addition.
        using var store = OpenStore();
        var now = new DateTimeOffset(2026, 12, 14, 10, 0, 0, TimeSpan.Zero);
        var source = new FakeSource();
        source.Apps.Add(new InstalledApp("{edge}", "Microsoft Edge"));
        var api = new FakeApi();
        var reporter = new AppInstallReporter(source, store, api, new AgentConfig(), () => now);
        await reporter.RunOnceAsync("OSRA.Agent");

        await reporter.ObserveUserInventoryAsync(new[] { new InstalledApp("{firefox}", "Firefox") }, 1, UserA, now, true, "OSRA.Agent");

        // Different authenticated SID, same session id 1: its first snapshot seeds.
        var other = new[] { new InstalledApp("{editor}", "Editor") };
        Assert.Equal(0, await reporter.ObserveUserInventoryAsync(other, 1, UserB, now, true, "OSRA.Agent"));
        Assert.Empty(api.Posted);

        // ...and its first genuine addition is reported exactly once.
        var otherPlus = other.Append(new InstalledApp("{paint}", "Paint")).ToArray();
        Assert.Equal(1, await reporter.ObserveUserInventoryAsync(otherPlus, 1, UserB, now, true, "OSRA.Agent"));
        Assert.Single(api.Posted);
    }

    [Fact]
    public async Task ANewLogonOnTheSessionRetiresTheOldBaselineButKeepsALiveOne()
    {
        // Codex 7695455910: "retire the old baseline without losing a still-live one."
        using var store = OpenStore();
        var now = new DateTimeOffset(2026, 12, 14, 10, 0, 0, TimeSpan.Zero);
        var source = new FakeSource();
        source.Apps.Add(new InstalledApp("{edge}", "Microsoft Edge"));
        var api = new FakeApi();
        var reporter = new AppInstallReporter(source, store, api, new AgentConfig(), () => now);
        await reporter.RunOnceAsync("OSRA.Agent");

        await reporter.ObserveUserInventoryAsync(new[] { new InstalledApp("{firefox}", "Firefox") }, 1, UserA, now, true, "OSRA.Agent");
        await reporter.ObserveUserInventoryAsync(new[] { new InstalledApp("{chat}", "Chat") }, 2, UserB, now, true, "OSRA.Agent");

        // A different user logs on to session 1.
        await reporter.ObserveUserInventoryAsync(new[] { new InstalledApp("{editor}", "Editor") }, 1, UserB, now, true, "OSRA.Agent");

        Assert.Null(store.ReadUserInstallSnapshot(1, KeyOf(store, UserA)));     // the old logon's baseline is retired
        Assert.NotNull(store.ReadUserInstallSnapshot(1, KeyOf(store, UserB)));
        Assert.NotNull(store.ReadUserInstallSnapshot(2, KeyOf(store, UserB)));  // the still-live session 2 is untouched
    }

    [Fact]
    public void TheUserSnapshotSurvivesARestart()
    {
        // The "unavailable scan" failure Codex named: after a restart the service must read back what the
        // child's session last sent, not an empty picture that turns every app into an appearance.
        var at = new DateTimeOffset(2026, 12, 12, 3, 0, 0, TimeSpan.Zero);
        string key;
        using (var store = OpenStore())
        {
            key = KeyOf(store, UserA);
            store.RecordUserInstallSnapshot(new[] { "{firefox}" }, at, session: 3, key);
        }

        using var reopened = OpenStore();
        var snapshot = reopened.ReadUserInstallSnapshot(3, key);
        Assert.NotNull(snapshot);
        Assert.Equal(3, snapshot!.Session);
        Assert.Contains("{firefox}", snapshot.Ids);
        Assert.Equal(at, snapshot.At);

        // A different user key, or a different session, is not this baseline.
        Assert.Null(reopened.ReadUserInstallSnapshot(3, KeyOf(reopened, UserB)));
        Assert.Null(reopened.ReadUserInstallSnapshot(4, key));
    }

    [Fact]
    public async Task AFailedUserOnlyPostIsRetriedWithTheOriginalKeyThenSilent()
    {
        // Codex 7692493254 case 1: the next identical snapshot must retry a failed user-only POST with
        // the first attempt's key, then go quiet once it succeeded. Mutant: skip every id in the last
        // user snapshot and the second POST never happens.
        using var store = OpenStore();
        var now = new DateTimeOffset(2026, 12, 12, 3, 0, 0, TimeSpan.Zero);
        var source = new FakeSource();
        source.Apps.Add(new InstalledApp("{edge}", "Microsoft Edge"));
        var api = new FakeApi { Ok = false };
        var reporter = new AppInstallReporter(source, store, api, new AgentConfig(), () => now);
        await reporter.RunOnceAsync("OSRA.Agent");   // machine seed

        var baseline = new[] { new InstalledApp("{firefox}", "Mozilla Firefox") };
        await reporter.ObserveUserInventoryAsync(baseline, 1, UserA, now, true, "OSRA.Agent");   // user seed

        var withNew = baseline.Append(new InstalledApp("{game}", "Game")).ToArray();
        Assert.Equal(0, await reporter.ObserveUserInventoryAsync(withNew, 1, UserA, now, true, "OSRA.Agent"));   // POST failed
        var firstKey = Assert.Single(api.Posted).DedupeKey;

        now = now.AddMinutes(5);
        api.Ok = true;
        Assert.Equal(1, await reporter.ObserveUserInventoryAsync(withNew, 1, UserA, now, true, "OSRA.Agent"));   // retried
        Assert.Equal(2, api.Posted.Count);
        Assert.Equal(firstKey, api.Posted[1].DedupeKey);

        // Silence after success.
        Assert.Equal(0, await reporter.ObserveUserInventoryAsync(withNew, 1, UserA, now, true, "OSRA.Agent"));
        Assert.Equal(2, api.Posted.Count);
    }

    [Fact]
    public async Task AMachineOnlyScanCannotClearAUserOnlyPendingEventAcrossARestart()
    {
        // Codex 7692493254 case 2: an unchanged machine scan interleaved between the failed user POST and
        // the retry, with the store closed and reopened. The pending timestamp must survive, and both
        // attempts must carry one key.
        var now = new DateTimeOffset(2026, 12, 12, 3, 0, 0, TimeSpan.Zero);
        var source = new FakeSource();
        source.Apps.Add(new InstalledApp("{edge}", "Microsoft Edge"));
        var baseline = new[] { new InstalledApp("{firefox}", "Mozilla Firefox") };
        var withNew = baseline.Append(new InstalledApp("{game}", "Game")).ToArray();
        string firstKey;
        using (var store = OpenStore())
        {
            var api = new FakeApi { Ok = false };
            var reporter = new AppInstallReporter(source, store, api, new AgentConfig(), () => now);
            await reporter.RunOnceAsync("OSRA.Agent");
            await reporter.ObserveUserInventoryAsync(baseline, 1, UserA, now, true, "OSRA.Agent");
            await reporter.ObserveUserInventoryAsync(withNew, 1, UserA, now, true, "OSRA.Agent");   // failed
            firstKey = Assert.Single(api.Posted).DedupeKey;
            Assert.NotNull(store.InstallPendingSince("{game}"));

            // A machine-only scan runs in between; the game is never in the machine inventory.
            Assert.Equal(0, await reporter.RunOnceAsync("OSRA.Agent"));
            Assert.NotNull(store.InstallPendingSince("{game}"));
        }

        now = now.AddMinutes(10);
        using var reopened = OpenStore();
        var api2 = new FakeApi();
        var reporter2 = new AppInstallReporter(source, reopened, api2, new AgentConfig(), () => now);
        Assert.Equal(1, await reporter2.ObserveUserInventoryAsync(withNew, 1, UserA, now, true, "OSRA.Agent"));
        Assert.Equal(firstKey, Assert.Single(api2.Posted).DedupeKey);
    }

    [Fact]
    public async Task AStaleUserSnapshotStillCountsAsPresent()
    {
        // Codex 7692790360 (§C): the tray is down for days. The stale snapshot is still evidence the app
        // was there, so when the same id later shows up in the machine inventory it is not an appearance.
        using var store = OpenStore();
        var now = new DateTimeOffset(2026, 12, 12, 3, 0, 0, TimeSpan.Zero);
        var source = new FakeSource();
        source.Apps.Add(new InstalledApp("{edge}", "Microsoft Edge"));
        var api = new FakeApi();
        var reporter = new AppInstallReporter(source, store, api, new AgentConfig(), () => now);
        await reporter.RunOnceAsync("OSRA.Agent");

        var userApps = new[] { new InstalledApp("{firefox}", "Mozilla Firefox") };
        await reporter.ObserveUserInventoryAsync(userApps, 1, UserA, now, true, "OSRA.Agent");   // seeds

        // Tray silent for three days; the same id now also appears in the machine inventory.
        now = now.AddDays(3);
        source.Apps.Add(new InstalledApp("{firefox}", "Mozilla Firefox"));
        Assert.Equal(0, await reporter.RunOnceAsync("OSRA.Agent"));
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
