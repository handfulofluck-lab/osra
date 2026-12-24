using FamilyShield.Agent.Services;
using Xunit;

namespace FamilyShield.Agent.Tests;

/// <summary>
/// #1066 part C: the install detector's three rules — seeded not inferred, once per package per day,
/// and the agent's own install is never news. Each row is a mutant of <see cref="AppInstallPolicy"/>.
/// </summary>
public sealed class AppInstallPolicyTests
{
    private const string Self = "OSRA.Agent";

    private static readonly DateTimeOffset Now = new(2026, 12, 12, 3, 0, 0, TimeSpan.FromHours(4));

    [Fact]
    public void NothingAlertsBeforeThePairingSeed()
    {
        // Mutant: treat an unseeded agent as seeded. The first tick after pairing would then page the
        // parent about every app already on the machine.
        Assert.Equal(
            AppInstallPolicy.InstallAction.Ignore,
            AppInstallPolicy.Decide("Mozilla.Firefox", Self, seeded: false, alreadyKnown: false, lastAlertAt: null, Now));
    }

    [Fact]
    public void ANewPackageAlertsOnceTheInventoryIsSeeded()
    {
        Assert.Equal(
            AppInstallPolicy.InstallAction.Alert,
            AppInstallPolicy.Decide("Mozilla.Firefox", Self, seeded: true, alreadyKnown: false, lastAlertAt: null, Now));
    }

    [Fact]
    public void AnAppThatWasOnTheMachineAtPairingIsNeverNews()
    {
        // Mutant: infer "new" from the current inventory instead of diffing against the seed.
        Assert.Equal(
            AppInstallPolicy.InstallAction.Ignore,
            AppInstallPolicy.Decide("Microsoft.Edge", Self, seeded: true, alreadyKnown: true, lastAlertAt: null, Now));
    }

    [Fact]
    public void AReinstallInsideADayIsQuietButRemembered()
    {
        // The 24 h throttle, in the direction that matters: a reinstall is not a second page, and it
        // must still be recorded so the *next* tick does not alert either.
        var last = Now.AddHours(-23);
        Assert.Equal(
            AppInstallPolicy.InstallAction.RememberSilently,
            AppInstallPolicy.Decide("Mozilla.Firefox", Self, seeded: true, alreadyKnown: false, last, Now));
    }

    [Fact]
    public void TheThrottleExpiresAtExactlyTwentyFourHours()
    {
        // Half-open, like every other window in this agent: at exactly 24 h the package may alert again.
        Assert.Equal(
            AppInstallPolicy.InstallAction.Alert,
            AppInstallPolicy.Decide("Mozilla.Firefox", Self, seeded: true, alreadyKnown: false, Now.AddHours(-24), Now));
    }

    [Fact]
    public void TheAgentsOwnPackageIsIgnored()
    {
        // An agent self-update must not page the parent, seeded or not.
        Assert.Equal(
            AppInstallPolicy.InstallAction.Ignore,
            AppInstallPolicy.Decide(Self, Self, seeded: true, alreadyKnown: false, lastAlertAt: null, Now));
        Assert.Equal(
            AppInstallPolicy.InstallAction.Ignore,
            AppInstallPolicy.Decide(Self.ToLowerInvariant(), Self, seeded: true, alreadyKnown: false, lastAlertAt: null, Now));
    }

    [Fact]
    public void ABlankPackageIsIgnored()
    {
        // Mutant: let a blank through. A stored blank id is a key nothing can ever match again.
        Assert.Equal(
            AppInstallPolicy.InstallAction.Ignore,
            AppInstallPolicy.Decide("   ", Self, seeded: true, alreadyKnown: false, lastAlertAt: null, Now));
    }

    [Fact]
    public void TheSeedDropsBlanksAndTheAgentsOwnPackage()
    {
        var seed = AppInstallPolicy.SeedSet(
            new[] { "Mozilla.Firefox", "Microsoft.Edge", "Mozilla.Firefox", Self, "", "  " },
            Self);

        Assert.Equal(2, seed.Count);
        Assert.Contains("Mozilla.Firefox", seed);
        Assert.Contains("Microsoft.Edge", seed);
        Assert.DoesNotContain(Self, seed);
    }

    [Fact]
    public void TheSeedIsCaseInsensitive()
    {
        // Registry product codes and Store family names differ in casing between Windows builds.
        var seed = AppInstallPolicy.SeedSet(new[] { "Microsoft.Edge" }, Self);
        Assert.Contains("microsoft.edge", seed);
    }

    [Fact]
    public void OneInstallEventHasOneKeyAndTwoInstallsHaveTwo()
    {
        var first = AppInstallPolicy.DedupeKey("Mozilla.Firefox", Now);
        Assert.Equal(first, AppInstallPolicy.DedupeKey("  Mozilla.Firefox ", Now));
        Assert.Equal(first, AppInstallPolicy.DedupeKey("mozilla.firefox", Now));
        Assert.NotEqual(first, AppInstallPolicy.DedupeKey("Mozilla.Firefox", Now.AddDays(3)));
    }
}
