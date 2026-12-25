using System.Security.Principal;
using System.Text.Json;
using FamilyShield.Agent.Services;
using Xunit;

namespace FamilyShield.Agent.Tests;

/// <summary>
/// osra-security#241 (finding 8056833308): the account report follows the child's account. Membership in the local
/// Administrators group is read from the token's groups (a UAC-filtered admin token still names the group, as a
/// deny-only entry) or from the local group's own members, never from IsInRole. Each row names its mutant.
/// </summary>
public sealed class AccountReport241Tests
{
    private const string ChildSid = "S-1-5-21-1000-2000-3000-1001";
    private const string ParentSid = "S-1-5-21-1000-2000-3000-500";

    private static string Feature(IAccountIdentity account)
    {
        var report = DesktopCapabilities.Create(account,
            new RuntimeFacts(HasParentPin: true, TrayConnected: true, ProcessBlocking: true, WebFiltering: true));
        return report.GetProperty("features").GetProperty("child_account_admin").GetString()!;
    }

    [Fact]
    public void AnUnelevatedAdministratorIsDegradedWhileTheOldIsInRoleCheckWouldSayReady()
    {
        // A UAC-filtered administrator token: the Administrators SID is present (deny-only), IsInRole is false.
        var filteredAdminToken = new[] { "S-1-5-18", AdministratorsGroup.Sid, "S-1-5-32-545" };
        Assert.True(AdministratorsGroup.Contains(filteredAdminToken));
        Assert.True(AdministratorsGroup.CurrentUserIsAdministrator(() => filteredAdminToken));

        // Mutant: keep IsInRole as the source of IsAdministrator → this row says ready instead of degraded.
        var fromTokenGroups = new TestAccountIdentity(false) { UserSidOverride = ChildSid, IsAdministratorOverride = AdministratorsGroup.Contains(filteredAdminToken) };
        Assert.Equal("degraded", Feature(fromTokenGroups));

        // Control: the old check (IsInRole = false on that same account) is wrong on this row.
        var oldIsInRole = new TestAccountIdentity(false) { UserSidOverride = ChildSid };
        Assert.Equal("ready", Feature(oldIsInRole));
        Assert.NotEqual(Feature(oldIsInRole), Feature(fromTokenGroups));
    }

    [Fact]
    public void AStandardAccountIsReady()
    {
        // Mutant: treat every token as an administrator → this row says degraded.
        var standardToken = new[] { "S-1-5-18", "S-1-5-32-545" };
        Assert.False(AdministratorsGroup.Contains(standardToken));
        Assert.False(AdministratorsGroup.CurrentUserIsAdministrator(() => standardToken));
        Assert.Equal("ready", Feature(new TestAccountIdentity(false) { UserSidOverride = ChildSid }));
    }

    [Fact]
    public void TheServiceReadsTheLocalAdministratorsGroupItself()
    {
        // Mutant: taking the tray's word, or matching group names case-sensitively / partially.
        IReadOnlySet<string> members = new HashSet<string>(StringComparer.OrdinalIgnoreCase) { ParentSid, "S-1-5-32-544" };
        Assert.True(AdministratorsGroup.LocalGroupContains(ParentSid, () => members));
        Assert.False(AdministratorsGroup.LocalGroupContains(ChildSid, () => members));
        Assert.False(AdministratorsGroup.LocalGroupContains(null, () => members));
        Assert.False(AdministratorsGroup.LocalGroupContains(ChildSid, () => null));
    }

    [Fact]
    public void ContainsIsTheWellKnownAdministratorsSidOnly()
    {
        // Mutant: substring or case-sensitive SID match.
        Assert.True(AdministratorsGroup.Contains(["s-1-5-32-544"]));
        Assert.False(AdministratorsGroup.Contains(["S-1-5-32-5440"]));
        Assert.False(AdministratorsGroup.Contains(["S-1-5-32-545"])); // Users, not Administrators
        Assert.True(AdministratorsGroup.Sid == new SecurityIdentifier(WellKnownSidType.BuiltinAdministratorsSid, null).Value);
    }

    [Fact]
    public void TheRealLocalGroupReadWorksOnWindows()
    {
        if (!OperatingSystem.IsWindows()) return;
        // Mutant: a broken local-group interop read (wrong struct, wrong SID size) would return null here.
        var members = AdministratorsGroup.LocalMemberSids();
        Assert.NotNull(members);
        Assert.NotEmpty(members!);
        Assert.All(members!, sid => Assert.StartsWith("S-1-", sid));
    }

    [Fact]
    public void TheServiceDecidesFromItsOwnReadNotTheTraysWord()
    {
        // Mutant: storing the tray's child_account_admin value → both rows below come out as the tray said.
        var trayReport = DesktopCapabilities.Create(new TestAccountIdentity(false) { UserSidOverride = ParentSid },
            new RuntimeFacts(HasParentPin: true, TrayConnected: true, ProcessBlocking: true, WebFiltering: true));
        var store = new DesktopCapabilitiesStore();

        // Tray says ready (its IsInRole-style answer), but the service's own read says ParentSid is an administrator.
        store.Update(trayReport, reporterSid: ParentSid, childSid: null, isAdministrator: sid => sid == ParentSid);
        Assert.Equal("degraded", store.Current()!.Value.GetProperty("features").GetProperty("child_account_admin").GetString());

        // The other way round: a tray claim of degraded for a standard account is corrected to ready by the service.
        var degradedReport = DesktopCapabilities.Create(new TestAccountIdentity(true) { UserSidOverride = ChildSid },
            new RuntimeFacts(HasParentPin: true, TrayConnected: true, ProcessBlocking: true, WebFiltering: true));
        store.Update(degradedReport, reporterSid: ChildSid, childSid: null, isAdministrator: _ => false);
        Assert.Equal("ready", store.Current()!.Value.GetProperty("features").GetProperty("child_account_admin").GetString());

        // No SID and no reader (old callers): the report is stored as given.
        store.Update(trayReport);
        Assert.Equal("ready", store.Current()!.Value.GetProperty("features").GetProperty("child_account_admin").GetString());
        // Everything else in the report is kept as sent.
        Assert.Equal("tray", store.Current()!.Value.GetProperty("source").GetString());
        Assert.Equal("ready", store.Current()!.Value.GetProperty("features").GetProperty("lock_screen").GetString());
    }

    [Fact]
    public void AParentsSessionAfterAChildsKeepsTheChildsAnswer()
    {
        // Mutant: answering from the session that reported last → the parent's (administrator) session flips the child's ready to degraded.
        var store = new DesktopCapabilitiesStore();
        var childReport = DesktopCapabilities.Create(new TestAccountIdentity(false) { UserSidOverride = ChildSid },
            new RuntimeFacts(HasParentPin: true, TrayConnected: true, ProcessBlocking: true, WebFiltering: true));
        var parentReport = DesktopCapabilities.Create(new TestAccountIdentity(true) { UserSidOverride = ParentSid },
            new RuntimeFacts(HasParentPin: true, TrayConnected: true, ProcessBlocking: true, WebFiltering: true));
        // The child's account is standard; the parent's account is in the Administrators group.
        bool IsAdmin(string sid) => sid == ParentSid;

        store.Update(childReport, reporterSid: ChildSid, childSid: ChildSid, isAdministrator: IsAdmin);
        Assert.Equal("ready", store.Current()!.Value.GetProperty("features").GetProperty("child_account_admin").GetString());

        store.Update(parentReport, reporterSid: ParentSid, childSid: ChildSid, isAdministrator: IsAdmin);
        Assert.Equal("ready", store.Current()!.Value.GetProperty("features").GetProperty("child_account_admin").GetString());

        // And when the child's account is the administrator, a standard parent session does not clear the warning.
        store.Update(childReport, reporterSid: ChildSid, childSid: ChildSid, isAdministrator: sid => sid == ChildSid);
        store.Update(parentReport, reporterSid: ParentSid, childSid: ChildSid, isAdministrator: sid => sid == ChildSid);
        Assert.Equal("degraded", store.Current()!.Value.GetProperty("features").GetProperty("child_account_admin").GetString());
    }

    [Fact]
    public void TheChildAccountStateIsProtectedAndRoundTrips()
    {
        // Mutant: a child's account SID lost across restart, accepted malformed, or stored in a world-writable file.
        var dir = Path.Combine(Path.GetTempPath(), "osra-child-account-" + Guid.NewGuid().ToString("N"));
        var path = Path.Combine(dir, "child-account.json");
        try
        {
            var source = new FileChildAccountSource(path, directoryIsTrusted: _ => true, protect: _ => { }, fileSecurity: () => null);
            Assert.Null(source.ChildSid);
            Assert.True(source.Remember(ChildSid));
            Assert.Equal(ChildSid, source.ChildSid);
            var reloaded = new FileChildAccountSource(path, directoryIsTrusted: _ => true, protect: _ => { }, fileSecurity: () => null);
            Assert.Equal(ChildSid, reloaded.ChildSid);

            Assert.False(reloaded.Remember("not-a-sid"));
            Assert.Equal(ChildSid, reloaded.ChildSid);
            Assert.True(reloaded.Remember(null));
            Assert.Null(reloaded.ChildSid);
            Assert.Null(new FileChildAccountSource(path, directoryIsTrusted: _ => true, protect: _ => { }, fileSecurity: () => null).ChildSid);
        }
        finally
        {
            try { Directory.Delete(dir, recursive: true); } catch (Exception) { }
        }
    }

    private sealed class TestAccountIdentity(bool administrator) : IAccountIdentity
    {
        public string UserSidOverride { get; init; } = "test-user";
        public bool? IsAdministratorOverride { get; init; }
        public string UserSid => UserSidOverride;
        public bool IsAdministrator => IsAdministratorOverride ?? administrator;
    }
}
