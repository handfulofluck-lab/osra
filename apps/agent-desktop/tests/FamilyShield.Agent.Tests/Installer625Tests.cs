using FamilyShield.Agent.Services;
using System.Text.RegularExpressions;
using Xunit;

namespace FamilyShield.Agent.Tests;

/// <summary>
/// #625 / #2078 / ADR-0072 §6: the WiX v5 manifest, its build script, the recovery-action value and the CI
/// job. Source-level assertions only; the real install/update/uninstall check and the ordered recovery
/// sequence (with its negative cases) are apps/agent-desktop/tests/run-windows-msi-lifecycle.ps1 on
/// windows-latest, and the signing script test is scripts/windows-release/test-sign-msi.ps1.
/// Mutant: rename the visible product back to OSRA, drop Start="install", use another recovery sequence
/// or omit the terminal stop, add the non-crash flag, drop the protected install-directory ACL, ship
/// agent.config.json, or sign inside CI.
/// </summary>
public sealed class Installer625Tests
{
    // reset 86,400 s; reboot offset 0; command offset 0; 4 actions; actions offset 20;
    // RESTART/15000, RESTART/60000, RESTART/300000, NONE/0 (SCM FailureActions binary layout, 52 bytes).
    private const string RecoveryHex =
        "805101000000000000000000040000001400000001000000983a00000100000060ea000001000000e09304000000000000000000";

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
    public void ManifestInstallsTheLocalSystemAutoServiceThatStartsAndStopsWithThePackage()
    {
        var wxs = ReadWxs();
        Assert.Contains("Name=\"OSRA Service\"", wxs);
        Assert.Contains("Start=\"auto\"", wxs);
        Assert.Contains("Account=\"LocalSystem\"", wxs);
        Assert.Contains("Start=\"install\"", wxs);
        Assert.Contains("Stop=\"both\"", wxs);
        Assert.Contains("Remove=\"uninstall\"", wxs);
        Assert.Contains("MajorUpgrade", wxs);
    }

    [Fact]
    public void ManifestWritesTheExactRecoverySequenceQuietlyAndOnlyOnInstallOrUpgrade()
    {
        var wxs = ReadWxs();
        // Quiet, windowless execution through the WiX Util quiet-exec custom action.
        Assert.Contains("BinaryRef=\"Wix4UtilCA_$(sys.BUILDARCHSHORT)\"", wxs);
        Assert.Contains("DllEntry=\"WixQuietExec\"", wxs);
        Assert.Contains("Execute=\"deferred\"", wxs);
        Assert.Contains("Impersonate=\"no\"", wxs);
        Assert.Contains("Return=\"check\"", wxs);
        Assert.DoesNotContain("ExeCommand", wxs);
        // The command line is set on the property named like the custom action and carries the exact value.
        Assert.Contains("<SetProperty Id=\"ConfigureServiceRecovery\"", wxs);
        Assert.Contains("/v FailureActions /t REG_BINARY /d " + RecoveryHex + " /f", wxs);
        Assert.Contains("Before=\"ConfigureServiceRecovery\"", wxs);
        Assert.Contains("Sequence=\"execute\"", wxs);
        // Never on repair or removal: only when the machine is not already installed.
        Assert.Contains("After=\"InstallServices\" Condition=\"NOT Installed\"", wxs);
        // The old single-delay util:ServiceConfig cannot express 15/60/300 s plus a terminal stop.
        Assert.DoesNotContain("<util:ServiceConfig", wxs);
        Assert.DoesNotContain("FailureActionsOnNonCrashFailures", wxs);
        Assert.DoesNotContain("failureflag", wxs);
    }

    [Fact]
    public void ManifestProtectsTheInstallDirectoryAndNeverShipsAgentConfigOrResetProxyTool()
    {
        var wxs = ReadWxs();
        Assert.Contains("WIX_ACCOUNT_LOCALSYSTEM", wxs);
        Assert.Contains("WIX_ACCOUNT_ADMINISTRATORS", wxs);
        Assert.Contains("WIX_ACCOUNT_USERS", wxs);
        Assert.Contains("Exclude Files=\"$(var.PublishDir)\\agent.config.json\"", wxs);
        // #624: the old reset tool is gone from the build itself, so there is nothing left to leave out.
        Assert.False(File.Exists(Path.Combine(LocateDesktopRoot(), "reset-proxy.bat")));
    }

    // #624. Mutants: run the clean-up while the service still holds the filter; after its files have gone; on a repair;
    // as the person who removes OSRA; let a failure block the removal.
    [Fact]
    public void RemovalHandsDnsAndBrowserSettingsBackBeforeTheFilesGo()
    {
        var wxs = ReadWxs();
        Assert.Contains("OSRA.Service.exe&quot; --uninstall-cleanup", wxs);
        // Mutant: also when an update removes the old version, and with that every site is open until the new service runs.
        Assert.Contains("<Custom Action=\"WebFilterCleanup\" After=\"PutRecordBack\" Condition=\"REMOVE=&quot;ALL&quot; AND NOT UPGRADINGPRODUCTCODE\" />", wxs);
        var action = wxs[wxs.IndexOf("<CustomAction Id=\"WebFilterCleanup\"", StringComparison.Ordinal)..];
        action = action[..action.IndexOf("/>", StringComparison.Ordinal)];
        Assert.Contains("Execute=\"deferred\"", action);
        Assert.Contains("Impersonate=\"no\"", action);
        Assert.Contains("Return=\"ignore\"", action);
    }

    // #624. Mutants: ask after the service was stopped; give the internet back only after steps that can fail; take the hold away
    // when an update removes the old version; let one of the steps stop a removal; run them as the person who removes OSRA.
    [Fact]
    public void TheRemovalsOwnStepsComeFirstAndNeverStopIt()
    {
        var wxs = ReadWxs();
        const string removed = "Condition=\"REMOVE=&quot;ALL&quot; AND NOT UPGRADINGPRODUCTCODE\" />";
        // Mutant: without this file Windows looks for .NET Framework 2.0, and then none of the steps runs.
        Assert.Contains("<supportedRuntime version=\"v4.0\"", File.ReadAllText(Path.Combine(LocateDesktopRoot(), "installer", "WayOut", "CustomAction.config")));
        Assert.Contains("<Content Include=\"CustomAction.config\" />", File.ReadAllText(Path.Combine(LocateDesktopRoot(), "installer", "WayOut", "OSRA.WayOut.csproj")));
        Assert.Contains("<Custom Action=\"CheckService\" After=\"InstallInitialize\" " + removed, wxs);
        Assert.Contains("<Custom Action=\"GiveInternetBack\" After=\"CheckService\" " + removed, wxs);
        // Mutant: believe the folder that the command line of a removal can name.
        Assert.Contains($"<Component Id=\"InstallDirPermissions\" Guid=\"{OSRA.WayOut.WindowsServiceEntry.FolderPart.Trim('{', '}')}\">", wxs);
        Assert.DoesNotContain("<SetProperty Id=\"CheckService\"", wxs);
        // Mutant: after the service's clean-up, which then has no record of a list that Windows brought back.
        Assert.Contains("<Custom Action=\"PutRecordBack\" After=\"StopServices\" " + removed, wxs);
        Assert.Contains("<Custom Action=\"SayWhatStays\" After=\"WebFilterCleanup\" " + removed, wxs);
        foreach (var step in new[] { "CheckService", "GiveInternetBack", "PutRecordBack", "SayWhatStays" })
            Assert.Contains($"<CustomAction Id=\"{step}\" BinaryRef=\"WayOut\" DllEntry=\"{step}\" Execute=\"deferred\" Impersonate=\"no\" Return=\"ignore\" />", wxs);
    }

    // That Windows really deletes them, keeps them in an update and puts them back is tried on a real installation. Mutants: give a file
    // another name in the app; leave its half-written copy behind; take them in an update too.
    [Fact]
    public void ARemovalTakesEveryFileAboutTheChild()
    {
        var wxs = ReadWxs();
        var lockPage = File.ReadAllText(Path.Combine(LocateDesktopRoot(), "src", "OSRA.Service", "LockScreen", "LockScreenHost.cs"));
        Assert.Contains("InDataFolder(\"lock-page.json\")", lockPage);
        foreach (var name in new[] { Path.GetFileName(LocalRuleStore.DefaultDbPath), "agent.db-journal", "agent.db-wal", "agent.db-shm", Path.GetFileName(AgentStatus.DefaultPath), Path.GetFileName(AgentStatus.DefaultPath) + ".tmp" })
            Assert.Contains($"Name=\"{name}\" Property=\"ServiceDataFolder\" On=\"uninstall\" />", wxs);
        foreach (var name in new[] { "restrictions.json", "lock-page.json", "child-account.json" })
            foreach (var file in new[] { name, name + ".tmp" })
                Assert.Contains($"Name=\"{file}\" Property=\"SharedDataFolder\" On=\"uninstall\" />", wxs);
        foreach (var folder in new[] { "ServiceDataFolder", "SharedDataFolder" })
        {
            var set = wxs[wxs.IndexOf($"<SetProperty Id=\"{folder}\"", StringComparison.Ordinal)..];
            Assert.Contains("Condition=\"REMOVE=&quot;ALL&quot; AND NOT UPGRADINGPRODUCTCODE\"", set[..set.IndexOf("/>", StringComparison.Ordinal)]);
        }
    }

    // #624. Whether the tray ends and comes back is tried on a real installation. Mutants: close it only for the person who
    // removes OSRA; close it after the files; let a failure block the removal; let Windows Installer ask about it.
    [Fact]
    public void RemovalAndUpdateCloseTheTrayForEverybody()
    {
        var wxs = ReadWxs();
        Assert.Contains("<Custom Action=\"CloseTray\" After=\"WebFilterCleanup\" Condition=\"REMOVE=&quot;ALL&quot;\" />", wxs);
        Assert.Contains("<Property Id=\"MSIRESTARTMANAGERCONTROL\" Value=\"Disable\" />", wxs);
        var action = wxs[wxs.IndexOf("<CustomAction Id=\"CloseTray\"", StringComparison.Ordinal)..];
        action = action[..action.IndexOf("/>", StringComparison.Ordinal)];
        Assert.Contains("Execute=\"deferred\"", action);
        Assert.Contains("Impersonate=\"no\"", action);
        Assert.Contains("Return=\"ignore\"", action);
    }

    // #2287. The limit itself is tried on a real installation in run-windows-msi-lifecycle.ps1. Mutants: other words; a build
    // number on the page; ask only one of the two numbers.
    [Fact]
    public void AWindowsThatIsTooOldIsToldInPlainWordsWhatToDo()
    {
        var launch = System.Xml.Linq.XDocument.Parse(ReadWxs()).Descendants().Single(element => element.Name.LocalName == "Launch");
        var message = launch.Attribute("Message")!.Value;
        Assert.Equal("Update Windows first\r\n\r\nOSRA Kids needs Windows 11, or Windows 10 with all its updates. "
            + "Open Windows Update, install everything it offers, then start this installer again.", message);
        var condition = launch.Attribute("Condition")!.Value;
        Assert.StartsWith("Installed OR ", condition);
        Assert.Contains("OSRAWINDOWSBUILD >= 22000", condition);
        Assert.Contains("OSRAWINDOWSBUILD = 19045 AND OSRAWINDOWSUPDATE AND", condition);
    }

    [Fact]
    public void CiBuildsBothUnsignedArchitecturesRunsTheLifecycleAndTheSigningScriptTest()
    {
        var root = Directory.GetParent(Directory.GetParent(LocateDesktopRoot())!.FullName)!.FullName;
        var workflow = File.ReadAllText(Path.Combine(root, ".github", "workflows", "agent-desktop.yml"));
        Assert.Contains("dotnet tool install --tool-path artifacts/wix-cli wix --version 5.0.2", workflow);
        Assert.Contains("Build-Msi.ps1 -RuntimeIdentifier win-x64", workflow);
        Assert.Contains("Build-Msi.ps1 -RuntimeIdentifier win-arm64", workflow);
        // #626 (lead 8087955081; Codex 8088751810): two normally packaged test builds from OsraBuild (1 older, 2
        // newer), no manual -Version override; the MSI ProductVersion comes from the shared build number.
        Assert.DoesNotContain("-Version 0.0.9", workflow);
        Assert.Contains("$env:OsraBuild = '2'", workflow);
        Assert.Contains("$env:OsraBuild = '1'", workflow);
        Assert.Contains("OsraBuild: \"2\"", workflow);
        Assert.Contains("run-windows-msi-lifecycle.ps1", workflow);
        Assert.Contains("run-windows-signed-package.ps1", workflow);
        Assert.Contains("-OldMsiPath", workflow);
        Assert.Contains("test-sign-msi.ps1", workflow);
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

    // #2210. Mutants: leave one project on another .NET; raise the packages and not the oldest .NET the installer accepts,
    // or the other way round; let a newer SDK on the computer build it.
    [Fact]
    public void EveryProjectThePackagesAndTheInstallerAgreeOnTheDotNetVersion()
    {
        var root = LocateDesktopRoot();
        var projects = Directory.GetFiles(root, "*.csproj", SearchOption.AllDirectories)
            .Where(path => !path.Contains($"{Path.DirectorySeparatorChar}artifacts{Path.DirectorySeparatorChar}"))
            .Select(File.ReadAllText).ToList();
        // The removal's own steps (#624) must run without any .NET of ours, so they use the one that belongs to Windows.
        var wayOut = Assert.Single(projects, project => project.Contains("<AssemblyName>OSRA.WayOut</AssemblyName>"));
        Assert.Contains("<TargetFramework>net48</TargetFramework>", wayOut);
        projects.Remove(wayOut);
        Assert.Equal(6, projects.Count);
        Assert.All(projects, project => Assert.Contains("<TargetFramework>net10.0-windows</TargetFramework>", project));

        var script = File.ReadAllText(Path.Combine(root, "installer", "Build-Msi.ps1"));
        var oldest = Regex.Match(script, @"\$minimumRuntime = \[version\]'(10\.0\.\d+)'").Groups[1].Value;
        var packages = projects.SelectMany(project => Regex.Matches(project,
            "Include=\"Microsoft\\.(?:Extensions|Data)\\.[^\"]+\" Version=\"([^\"]+)\"")).Select(match => match.Groups[1].Value).ToList();
        Assert.Equal(5, packages.Count);
        Assert.All(packages, version => Assert.Equal(oldest, version));

        var sdk = File.ReadAllText(Path.Combine(root, "global.json"));
        Assert.Contains("\"version\": \"10.0.100\"", sdk);
        Assert.Contains("\"rollForward\": \"latestFeature\"", sdk);
    }

    [Fact]
    public void ReleaseSigningScriptTakesTheHelperPublisherPayloadAndMsiesAndIsTestedWithAMadeUpHelper()
    {
        var root = Directory.GetParent(Directory.GetParent(LocateDesktopRoot())!.FullName)!.FullName;
        var sign = File.ReadAllText(Path.Combine(root, "scripts", "windows-release", "sign-msi.ps1"));
        Assert.Contains("[Parameter(Mandatory = $true)][string]$HelperPath", sign);
        Assert.Contains("[Parameter(Mandatory = $true)][string]$Publisher", sign);
        Assert.Contains("[string]$PublishDir = ''", sign);
        Assert.Contains("[string[]]$MsiPath", sign);
        Assert.Contains("& $helper -Path $file", sign);
        Assert.Contains("Get-AuthenticodeSignature", sign);
        Assert.Contains("TimeStamperCertificate", sign);
        Assert.Contains("SignerCertificate", sign);
        Assert.Contains("GetNameInfo", sign);
        Assert.Contains("-cne", sign);
        Assert.Contains("O=(?:", sign);
        Assert.Contains("-unsigned\\.msi$", sign);
        Assert.Contains("Signed MSI already exists", sign);
        Assert.Contains("Get-FileHash", sign);
        var test = File.ReadAllText(Path.Combine(root, "scripts", "windows-release", "test-sign-msi.ps1"));
        Assert.Contains("a failing helper throws", test);
        Assert.Contains("an unsigned file throws", test);
        Assert.Contains("a signature without a time stamp throws", test);
        Assert.Contains("a missing publisher throws", test);
        Assert.Contains("a signature from another publisher throws", test);
        Assert.Contains("a publisher that differs only in case throws", test);
        Assert.Contains("success prints the certificate organisation", test);
        Assert.Contains("an existing signed target throws", test);
        Assert.Contains("signed MSIs exist under names without unsigned", test);
        Assert.Contains("payload lines are exactly the own files", test);
        Assert.Contains("the helper was never called for a third-party or data file", test);
    }

    [Fact]
    public void BuildScriptSignsThePayloadBeforePackagingAndTheMsiAfterOnlyWhenBothReleaseArgumentsAreGiven()
    {
        var script = File.ReadAllText(Path.Combine(LocateDesktopRoot(), "installer", "Build-Msi.ps1"));
        Assert.Contains("[string]$SignHelperPath = ''", script);
        Assert.Contains("[string]$Publisher = ''", script);
        Assert.Contains("Release signing needs both -SignHelperPath and -Publisher.", script);
        var payloadSign = script.IndexOf("-PublishDir $PublishDir", StringComparison.Ordinal);
        var wixBuild = script.IndexOf("& $WixPath build $wxsPath", StringComparison.Ordinal);
        var msiSign = script.IndexOf("-MsiPath $msiPath", StringComparison.Ordinal);
        Assert.True(payloadSign > 0, "Build-Msi.ps1 must sign the publish payload before packaging");
        Assert.True(wixBuild > payloadSign, "the payload is signed before wix builds the MSI");
        Assert.True(msiSign > wixBuild, "the MSI is signed after wix builds it");
        Assert.Contains("OSRA-Kids-$Version-$RuntimeIdentifier.msi", script);
        // The publisher's value is set on the release PC and never stored in the repository.
        Assert.Contains("-Publisher \"<publisher>\"", script);
    }
}
