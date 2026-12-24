using FamilyShield.Agent.Services;
using Microsoft.Extensions.Logging.Abstractions;
using Xunit;

namespace FamilyShield.Agent.Tests;

/// <summary>
/// #1066 part C: the persisted half of the install detector. <see cref="AppInstallPolicy"/> decides;
/// this proves the state it reads survives a reopen and cannot be erased by a rule sync.
/// </summary>
public sealed class InstallStateStoreTests : IDisposable
{
    private readonly string _dbPath;

    public InstallStateStoreTests()
    {
        _dbPath = Path.Combine(Path.GetTempPath(), "familyshield-tests", Guid.NewGuid().ToString("N") + ".db");
    }

    private LocalRuleStore Open()
    {
        var store = new LocalRuleStore(NullLogger<LocalRuleStore>.Instance, _dbPath);
        store.Initialize();
        return store;
    }

    [Fact]
    public void NothingIsSeededUntilThePairingInventoryLands()
    {
        using var store = Open();
        Assert.False(store.InstallSeedRecorded());
        Assert.False(store.InstallSeededKnown("Mozilla.Firefox"));
        Assert.Null(store.InstallLastAlert("Mozilla.Firefox"));
    }

    [Fact]
    public void ASeedMakesEveryAppKnownAndNoneOfThemAlerted()
    {
        using var store = Open();
        store.RecordInstallSeed(new[] { "Mozilla.Firefox", "Microsoft.Edge" });

        Assert.True(store.InstallSeedRecorded());
        Assert.True(store.InstallSeededKnown("Mozilla.Firefox"));
        Assert.True(store.InstallSeededKnown("Microsoft.Edge"));
        // Seeded apps are known but never "alerted": the policy must still call them news only if
        // they were not in the seed, and the seed must not look like a page that already happened.
        Assert.Null(store.InstallLastAlert("Mozilla.Firefox"));
    }

    [Fact]
    public void KnownIdsAreCaseInsensitive()
    {
        using var store = Open();
        store.RecordInstallSeed(new[] { "Microsoft.Edge" });

        Assert.True(store.InstallSeededKnown("microsoft.edge"));
        Assert.True(store.InstallSeededKnown("  MICROSOFT.EDGE  "));
    }

    [Fact]
    public void ASecondSeedCannotUnknowAnApp()
    {
        // Rule syncs and re-pairings must not shrink the seed, or every app it dropped would alert again.
        using var store = Open();
        store.RecordInstallSeed(new[] { "Mozilla.Firefox", "Microsoft.Edge" });
        store.RecordInstallSeed(new[] { "Mozilla.Firefox" });

        Assert.True(store.InstallSeededKnown("Microsoft.Edge"));
    }

    [Fact]
    public void AnAlertMomentIsRememberedToTheSecond()
    {
        using var store = Open();
        var at = new DateTimeOffset(2026, 12, 12, 3, 0, 5, TimeSpan.FromHours(4));

        store.RememberInstall("Mozilla.Firefox", at);

        var read = store.InstallLastAlert("Mozilla.Firefox");
        Assert.NotNull(read);
        Assert.Equal(at.ToUniversalTime(), read!.Value.ToUniversalTime());
        // And the lookup is case-insensitive — but this app is *alerted*, not seeded, which is the
        // distinction the 24 h throttle depends on.
        Assert.False(store.InstallSeededKnown("mozilla.firefox"));
    }

    [Fact]
    public void AnAlertedAppIsNotSeededKnown()
    {
        // The distinction the throttle depends on: an app that alerted may become news again after the
        // window, so it must not look like one that came with the machine.
        using var store = Open();
        store.RememberInstall("Mozilla.Firefox", new DateTimeOffset(2026, 12, 12, 1, 0, 0, TimeSpan.Zero));

        Assert.False(store.InstallSeededKnown("Mozilla.Firefox"));
        Assert.NotNull(store.InstallLastAlert("Mozilla.Firefox"));
    }

    [Fact]
    public void TheStateSurvivesAReopen()
    {
        using (var store = Open())
        {
            store.RecordInstallSeed(new[] { "Microsoft.Edge" });
            store.RememberInstall("Mozilla.Firefox", new DateTimeOffset(2026, 12, 12, 1, 0, 0, TimeSpan.Zero));
        }

        using var reopened = Open();
        Assert.True(reopened.InstallSeedRecorded());
        Assert.True(reopened.InstallSeededKnown("Microsoft.Edge"));
        Assert.NotNull(reopened.InstallLastAlert("Mozilla.Firefox"));
    }

    [Fact]
    public void ARuleSyncDoesNotEraseTheSeed()
    {
        // The reason this lives in agent_state and not in the ruleset blob.
        using var store = Open();
        store.RecordInstallSeed(new[] { "Microsoft.Edge" });
        store.Sync(new RuleSetDto
        {
            ScreenTime = new ScreenTimeRuleDto { DailyLimitMinutes = 60 },
            WebFilter = new WebFilterRuleDto(),
        });

        Assert.True(store.InstallSeedRecorded());
        Assert.True(store.InstallSeededKnown("Microsoft.Edge"));
    }

    public void Dispose()
    {
        try
        {
            if (File.Exists(_dbPath)) File.Delete(_dbPath);
        }
        catch (IOException)
        {
            // A locked temp file is not a test failure.
        }
    }
}
