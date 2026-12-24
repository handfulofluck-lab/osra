using Xunit;

namespace FamilyShield.Agent.Tests;

/// <summary>
/// #625 / #2078: the WiX v5 manifest, its build script and the CI job. Source-level assertions only;
/// the real install/uninstall check is apps/agent-desktop/tests/run-windows-msi-lifecycle.ps1 on windows-latest.
/// Mutant: rename the visible product back to OSRA, drop a service recovery action or stop stopping/removing
/// the service, drop the protected install-directory ACL, ship agent.config.json, or sign inside CI.
/// </summary>
public sealed class Installer625Tests
{
    private static string LocateDesktopRoot()
    {
        var dir = new DirectoryInfo(AppContext.BaseDirectory);
        while (dir is not null)
        {
            if (File.Exists(Path.Combine(dir.FullName, "FamilyShield.Agent.csproj")))
                return dir.FullName;
            var candidate = Path.Combine(dir.FullName, "apps", "agent-desktop");
            if (File.Exists(Path.Combine(candidate, "FamilyShield.Agent.csproj")))
                return candidate;
            dir = dir.Parent;
        }
        throw new DirectoryNotFoundException("Could not locate apps/agent-desktop from AppContext.BaseDirectory.");
    }

    private static string ReadWxs() =>
        File.ReadAllText(Path.Combine(LocateDesktopRoot(), "installer", "OSRA.wxs"));

    [Fact]
    public void ManifestNamesTheVisibleProductOsraKidsAndKeepsInternalNames()
    {
        var wxs = ReadWxs();
        Assert.Contains("<Package Name=\"OSRA Kids\"", wxs);
        Assert.Contains("Scope=\"perMachine\"", wxs);
        Assert.Contains("<Directory Id=\"INSTALLFOLDER\" Name=\"OSRA\" />", wxs);
        Assert.Contains("Name=\"OSRA Kids\"", wxs); // Start-menu shortcut and folder
        Assert.Contains("Target=\"[INSTALLFOLDER]OSRA.exe\"", wxs);
    }

    [Fact]
    public void ManifestInstallsTheLocalSystemAutoServiceWithThreeRestartsAndCleanUninstall()
    {
        var wxs = ReadWxs();
        Assert.Contains("Name=\"OSRA Service\"", wxs);
        Assert.Contains("Start=\"auto\"", wxs);
        Assert.Contains("Account=\"LocalSystem\"", wxs);
        Assert.Contains("FirstFailureActionType=\"restart\"", wxs);
        Assert.Contains("SecondFailureActionType=\"restart\"", wxs);
        Assert.Contains("ThirdFailureActionType=\"restart\"", wxs);
        Assert.Contains("Stop=\"both\"", wxs);
        Assert.Contains("Remove=\"uninstall\"", wxs);
        Assert.Contains("MajorUpgrade", wxs);
    }

    [Fact]
    public void ManifestProtectsTheInstallDirectoryAndNeverShipsOrRemovesAgentConfig()
    {
        var wxs = ReadWxs();
        Assert.Contains("WIX_ACCOUNT_LOCALSYSTEM", wxs);
        Assert.Contains("WIX_ACCOUNT_ADMINISTRATORS", wxs);
        Assert.Contains("WIX_ACCOUNT_USERS", wxs);
        Assert.Contains("Exclude Files=\"$(var.PublishDir)\\agent.config.json\"", wxs);
    }

    [Fact]
    public void CiBuildsBothUnsignedArchitecturesAndRunsTheInstallUninstallCheck()
    {
        var root = Directory.GetParent(Directory.GetParent(LocateDesktopRoot())!.FullName)!.FullName;
        var workflow = File.ReadAllText(Path.Combine(root, ".github", "workflows", "agent-desktop.yml"));
        Assert.Contains("dotnet tool install --tool-path artifacts/wix-cli wix --version 5.0.2", workflow);
        Assert.Contains("Build-Msi.ps1 -RuntimeIdentifier win-x64", workflow);
        Assert.Contains("Build-Msi.ps1 -RuntimeIdentifier win-arm64", workflow);
        Assert.Contains("run-windows-msi-lifecycle.ps1", workflow);
        Assert.Contains("OSRA.Windows-W1-msi-unsigned", workflow);
        Assert.DoesNotContain("signtool", workflow, StringComparison.OrdinalIgnoreCase);
    }

    [Fact]
    public void BuildScriptTargetsBothArchitecturesWithWixV5()
    {
        var script = File.ReadAllText(Path.Combine(LocateDesktopRoot(), "installer", "Build-Msi.ps1"));
        Assert.Contains("[ValidateSet('win-x64', 'win-arm64')]", script);
        Assert.Contains("WixToolset.Util.wixext/5.0.2", script);
        Assert.Contains("OSRA-Kids-$Version-$RuntimeIdentifier-unsigned.msi", script);
    }
}
