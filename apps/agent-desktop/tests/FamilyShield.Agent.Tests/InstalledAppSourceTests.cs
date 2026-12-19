using FamilyShield.Agent.Services;
using Xunit;

namespace FamilyShield.Agent.Tests;

/// <summary>
/// #1066 part C, from the #1722 review: which hives an inventory may read, and the one registry field
/// that names an executable — the seed for "already installed at pairing".
/// </summary>
public sealed class InstalledAppSourceTests
{
    [Theory]
    [InlineData(@"C:\Program Files\Vendor\app.exe")]
    [InlineData(@"""C:\Program Files\Vendor\app.exe""")]
    [InlineData(@"""C:\Program Files\Vendor\app.exe"",0")]
    [InlineData(@"C:\Program Files\Vendor\app.exe,1")]
    public void AnExecutableIsReadFromEveryShapeOfDisplayIcon(string displayIcon)
    {
        Assert.Equal(@"C:\Program Files\Vendor\app.exe", RegistryInstalledApps.ExecutableFrom(displayIcon));
    }

    [Theory]
    [InlineData(@"C:\Program Files\Vendor\app.ico")]
    [InlineData(@"C:\Program Files\Vendor\resources.dll,2")]
    [InlineData(@"https://vendor.example/logo.png")]
    [InlineData("   ")]
    [InlineData(null)]
    public void SomethingThatIsNotAnExecutableYieldsNoPath(string? displayIcon)
    {
        // Mutant: accept any DisplayIcon. Then a seed would key an .ico or a URL as if it were an app,
        // and a real first use of that app would be swallowed by an identity nothing can produce.
        Assert.Null(RegistryInstalledApps.ExecutableFrom(displayIcon));
    }

    [Fact]
    public void TheServiceReadsMachineHivesOnly()
    {
        // The reason the seam exists: in the LocalSystem host, HKCU is the service account's hive, so a
        // source that read it there would report the wrong user's installs (#1722 review, point 1).
        var service = new RegistryInstalledApps(InstallHives.Machine);
        Assert.Equal(InstallHives.Machine, service.Hives);
        Assert.False(service.Hives.HasFlag(InstallHives.User));

        var tray = new RegistryInstalledApps(InstallHives.User);
        Assert.True(tray.Hives.HasFlag(InstallHives.User));
        Assert.False(tray.Hives.HasFlag(InstallHives.Machine64));

        Assert.Equal(InstallHives.All, new RegistryInstalledApps().Hives);
    }
}
