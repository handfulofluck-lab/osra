using FamilyShield.Agent.Services;
using Xunit;

namespace FamilyShield.Agent.Tests;

/// <summary>
/// #1066 part C: the first-run rules Claude ruled on at 04:10 — a path is the identity, a browser's
/// update is not a new app, and a system surface is never news. Each row is a mutant of
/// <see cref="AppFirstRunPolicy"/>.
/// </summary>
public sealed class AppFirstRunPolicyTests
{
    private const string Self = "OSRA.Agent.exe";

    [Fact]
    public void ThePathIsTheIdentityAndIsNormalised()
    {
        // Mutant: compare raw paths. Windows hands back different casings for the same file.
        Assert.Equal(
            @"c:\program files\mozilla firefox\firefox.exe",
            AppFirstRunPolicy.Identity(@"C:\Program Files\Mozilla Firefox\Firefox.exe", "Firefox.exe"));
        Assert.Equal(
            AppFirstRunPolicy.Identity(@"C:\Apps\Tool.exe", "Tool.exe"),
            AppFirstRunPolicy.Identity("c:/apps/tool.exe", "tool.exe"));
    }

    [Fact]
    public void AnUnreadablePathFallsBackToTheFileName()
    {
        // Elevated and protected processes refuse MainModule; the identity then has to be coarser
        // rather than empty, or every launch of that process would look new.
        var id = AppFirstRunPolicy.Identity(null, "Elevated.exe");
        Assert.Equal("name:elevated.exe", id);
        Assert.True(AppFirstRunPolicy.IsPathless(id));
        Assert.Equal(string.Empty, AppFirstRunPolicy.Identity("  ", "  "));
    }

    [Fact]
    public void WindowsAndTheStoreFrameworkTreeAreSystemSurfaces()
    {
        Assert.True(AppFirstRunPolicy.IsSystemSurface(@"C:\Windows\System32\notepad.exe"));
        Assert.True(AppFirstRunPolicy.IsSystemSurface(@"C:\Program Files\WindowsApps\Something\app.exe"));
        Assert.False(AppFirstRunPolicy.IsSystemSurface(@"C:\Program Files\Mozilla Firefox\firefox.exe"));
    }

    [Fact]
    public void ABrowserUpdateIsTheSameApp()
    {
        // The rule that stops a versioned folder from paging a parent on every update.
        Assert.True(AppFirstRunPolicy.IsSameAppAfterMove(
            @"C:\Program Files\Google\Chrome\Application\128.0\chrome.exe",
            @"C:\Program Files\Google\Chrome\Application\129.0\chrome.exe",
            @"C:\Program Files\Google\Chrome"));
    }

    [Fact]
    public void ADifferentExecutableOrAFolderOutsideTheRootIsANewApp()
    {
        // Mutant: match on the folder alone, or on the root alone. Either would merge two apps.
        Assert.False(AppFirstRunPolicy.IsSameAppAfterMove(
            @"C:\Apps\One\tool.exe", @"C:\Apps\One\other.exe", @"C:\Apps\One"));
        Assert.False(AppFirstRunPolicy.IsSameAppAfterMove(
            @"C:\Program Files\A\app.exe", @"C:\Program Files\B\app.exe", @"C:\Program Files\A"));
        Assert.False(AppFirstRunPolicy.IsSameAppAfterMove(null, @"C:\A\app.exe", @"C:\A"));
    }

    [Fact]
    public void NothingAlertsBeforeThePairingBaseline()
    {
        Assert.Equal(
            AppFirstRunPolicy.FirstRunAction.Ignore,
            AppFirstRunPolicy.Decide(@"c:\apps\tool.exe", Self, seeded: false, alreadySeen: false, systemSurface: false));
    }

    [Fact]
    public void AnAppAlreadySeenIsNeverNewsAgain()
    {
        Assert.Equal(
            AppFirstRunPolicy.FirstRunAction.Ignore,
            AppFirstRunPolicy.Decide(@"c:\apps\tool.exe", Self, seeded: true, alreadySeen: true, systemSurface: false));
    }

    [Fact]
    public void ANewAppAlertsOnce()
    {
        Assert.Equal(
            AppFirstRunPolicy.FirstRunAction.Alert,
            AppFirstRunPolicy.Decide(@"c:\apps\tool.exe", Self, seeded: true, alreadySeen: false, systemSurface: false));
    }

    [Fact]
    public void ASystemSurfaceIsRememberedSilentlyAndThereafterSilent()
    {
        // The Android lesson applied here: the surface is not an app the child opened, so it is
        // remembered (never reconsidered) and never paged.
        Assert.Equal(
            AppFirstRunPolicy.FirstRunAction.RememberSilently,
            AppFirstRunPolicy.Decide(@"c:\windows\system32\notepad.exe", Self, seeded: true, alreadySeen: false, systemSurface: true));
        Assert.Equal(
            AppFirstRunPolicy.FirstRunAction.Ignore,
            AppFirstRunPolicy.Decide(@"c:\windows\system32\notepad.exe", Self, seeded: true, alreadySeen: true, systemSurface: true));
    }

    [Fact]
    public void TheAgentsOwnExecutableIsIgnored()
    {
        Assert.Equal(
            AppFirstRunPolicy.FirstRunAction.Ignore,
            AppFirstRunPolicy.Decide(@"c:\apps\osra\OSRA.Agent.exe", Self, seeded: true, alreadySeen: false, systemSurface: false));
        Assert.Equal(
            AppFirstRunPolicy.FirstRunAction.Ignore,
            AppFirstRunPolicy.Decide("name:osra.agent.exe", Self, seeded: true, alreadySeen: false, systemSurface: false));
    }

    [Fact]
    public void OnlyAVersionFolderMakesAnInstallRoot()
    {
        // Mutant: take the parent of any folder. Then C:\Program Files\VendorA and \VendorB would share
        // "C:\Program Files" as a root and two vendors' app.exe would be read as one app.
        Assert.Equal(
            @"C:\Program Files\Google\Chrome\Application",
            AppFirstRunPolicy.InstallRoot(@"C:\Program Files\Google\Chrome\Application\129.0\chrome.exe"));
        Assert.Null(AppFirstRunPolicy.InstallRoot(@"C:\Apps\VendorB\app.exe"));
        Assert.Null(AppFirstRunPolicy.InstallRoot(null));
    }

    [Fact]
    public void OneAppHasOneKeyWhateverTheLaunch()
    {
        var key = AppFirstRunPolicy.DedupeKey(@"c:\apps\tool.exe");
        Assert.Equal(key, AppFirstRunPolicy.DedupeKey(@"c:\apps\tool.exe"));
        Assert.NotEqual(key, AppFirstRunPolicy.DedupeKey(@"c:\apps\other.exe"));
    }
}
