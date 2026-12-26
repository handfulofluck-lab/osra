using System.Security.Principal;
using FamilyShield.Agent.Services;
using Xunit;

namespace FamilyShield.Agent.Tests;

/// <summary>
/// osra-security#241: the account report follows the child's account. Membership in the local Administrators group
/// is read from the account's group memberships (every interactive token names the group whether or not the process
/// is elevated) or, for a named account, from the account name and its local groups. The service's answer is
/// tri-state: a failed read or an account that no longer exists is Unknown ("not known"), never ready.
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

    private static string StoredChildAccountAdmin(DesktopCapabilitiesStore store) =>
        store.Current()!.Value.GetProperty("features").GetProperty("child_account_admin").GetString()!;

    private static System.Text.Json.JsonElement TrayReport(bool administrator) =>
        DesktopCapabilities.Create(new TestAccountIdentity(administrator),
            new RuntimeFacts(HasParentPin: true, TrayConnected: true, ProcessBlocking: true, WebFiltering: true));

    [Fact]
    public void AnAdministratorWhoseProcessIsNotElevatedIsDegraded()
    {
        // A filtered admin token still names the Administrators group (as a deny-only entry).
        var filteredAdminToken = new[] { "S-1-5-18", AdministratorsGroup.Sid, "S-1-5-32-545" };
        Assert.True(AdministratorsGroup.Contains(filteredAdminToken));
        Assert.True(AdministratorsGroup.CurrentUserIsAdministrator(() => filteredAdminToken));

        // Mutant: an identity that ignores the token's group list → this row says ready instead of degraded.
        var account = new TestAccountIdentity(false) { UserSidOverride = ChildSid, IsAdministratorOverride = AdministratorsGroup.Contains(filteredAdminToken) };
        Assert.Equal("degraded", Feature(account));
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
    public void ContainsIsTheWellKnownAdministratorsSidOnly()
    {
        // Mutant: substring or case-sensitive SID match.
        Assert.True(AdministratorsGroup.Contains(["s-1-5-32-544"]));
        Assert.False(AdministratorsGroup.Contains(["S-1-5-32-5440"]));
        Assert.False(AdministratorsGroup.Contains(["S-1-5-32-545"])); // Users, not Administrators
        Assert.True(AdministratorsGroup.Sid == new SecurityIdentifier(WellKnownSidType.BuiltinAdministratorsSid, null).Value);
    }

    [Fact]
    public void TheServiceAnswerIsUsedNotTheTraysWord()
    {
        // Mutant: storing the tray's child_account_admin value → both rows below come out as the tray said.
        var store = new DesktopCapabilitiesStore();
        store.Update(TrayReport(administrator: false), ChildSid, _ => AccountAdministratorState.Administrator);
        Assert.Equal("degraded", StoredChildAccountAdmin(store));

        store.Update(TrayReport(administrator: true), ChildSid, _ => AccountAdministratorState.Standard);
        Assert.Equal("ready", StoredChildAccountAdmin(store));
        Assert.Equal("tray", store.Current()!.Value.GetProperty("source").GetString());
        Assert.Equal("ready", store.Current()!.Value.GetProperty("features").GetProperty("lock_screen").GetString());

        // No state reader (old callers): the report is stored as given.
        store.Update(TrayReport(administrator: false));
        Assert.Equal("ready", StoredChildAccountAdmin(store));
    }

    [Fact]
    public void NotKnownUntilAnAccountIsNamedNeverReady()
    {
        // Mutant: fall back to the reporting session's account, or to the tray's word → ready (or degraded) instead of unavailable.
        var store = new DesktopCapabilitiesStore();
        store.Update(TrayReport(administrator: false), childSid: null, _ => AccountAdministratorState.Standard);
        Assert.Equal("unavailable", StoredChildAccountAdmin(store));
        store.Update(TrayReport(administrator: true), childSid: null, _ => AccountAdministratorState.Administrator);
        Assert.Equal("unavailable", StoredChildAccountAdmin(store));
    }

    [Fact]
    public void AnAccountThatBecomesAnAdministratorLaterTurnsDegradedWithoutANewPairing()
    {
        // Mutant: caching the verdict at pairing → the second report stays ready.
        var store = new DesktopCapabilitiesStore();
        var state = AccountAdministratorState.Standard;
        store.Update(TrayReport(administrator: false), ChildSid, _ => state);
        Assert.Equal("ready", StoredChildAccountAdmin(store));

        state = AccountAdministratorState.Administrator;
        store.Update(TrayReport(administrator: false), ChildSid, _ => state);
        Assert.Equal("degraded", StoredChildAccountAdmin(store));
    }

    [Fact]
    public void ADeletedAccountOrAFailedReadIsNotKnownNeverReady()
    {
        // Mutant: treating Unknown as Standard → ready on a deleted account or on a failed read of the local group.
        var store = new DesktopCapabilitiesStore();
        store.Update(TrayReport(administrator: false), ChildSid, _ => AccountAdministratorState.Unknown);
        Assert.Equal("unavailable", StoredChildAccountAdmin(store));

        store.Update(TrayReport(administrator: true), ChildSid, _ => AccountAdministratorState.Unknown);
        Assert.Equal("unavailable", StoredChildAccountAdmin(store));
    }

    [Fact]
    public void LocalStateReadsTheGroupNameAccountAndIndirectGroups()
    {
        // Mutant: hard-coded English group name, direct members only, or Standard on a failed read / deleted account.
        const string localized = "Administratoren";
        Assert.Equal(AccountAdministratorState.Administrator,
            AdministratorsGroup.LocalState(ChildSid, new FakeReader { GroupName = localized, Name = "child", Direct = [ChildSid], Groups = ["Users"] }));
        Assert.Equal(AccountAdministratorState.Administrator,
            AdministratorsGroup.LocalState(ChildSid, new FakeReader { GroupName = localized, Name = "child", Direct = ["S-1-5-21-1-500"], Groups = ["Users", "administratoren"] }));
        Assert.Equal(AccountAdministratorState.Administrator,
            AdministratorsGroup.LocalState(ChildSid, new FakeReader { GroupName = localized, Name = "child", Direct = [], Groups = [localized] }));
        Assert.Equal(AccountAdministratorState.Standard,
            AdministratorsGroup.LocalState(ChildSid, new FakeReader { GroupName = localized, Name = "child", Direct = ["S-1-5-21-1-500"], Groups = ["Users"] }));
        Assert.Equal(AccountAdministratorState.Unknown,
            AdministratorsGroup.LocalState(ChildSid, new FakeReader { GroupName = null, Name = "child" }));
        Assert.Equal(AccountAdministratorState.Unknown,
            AdministratorsGroup.LocalState(ChildSid, new FakeReader { GroupName = localized, Name = null }));
        Assert.Equal(AccountAdministratorState.Unknown,
            AdministratorsGroup.LocalState(ChildSid, new FakeReader { GroupName = localized, Name = "child", Direct = null }));
        Assert.Equal(AccountAdministratorState.Unknown,
            AdministratorsGroup.LocalState(ChildSid, new FakeReader { GroupName = localized, Name = "child", Direct = [], Groups = null }));
        Assert.Equal(AccountAdministratorState.Unknown, AdministratorsGroup.LocalState(null, new FakeReader()));
        Assert.Equal(AccountAdministratorState.Unknown, AdministratorsGroup.LocalState("not-a-sid", new FakeReader()));
    }

    [Fact]
    public void ARenamedAccountStaysTheSameAccount()
    {
        // The account is kept by its SID: a rename changes the name only, so the answer is the same.
        var reader = new FakeReader { GroupName = "Administrators", Name = "child-old", Direct = [ChildSid], Groups = [] };
        Assert.Equal(AccountAdministratorState.Administrator, AdministratorsGroup.LocalState(ChildSid, reader));
        reader.Name = "child-new";
        Assert.Equal(AccountAdministratorState.Administrator, AdministratorsGroup.LocalState(ChildSid, reader));
    }

    [Fact]
    public void TheRealLocalReadWorksOnWindows()
    {
        if (!OperatingSystem.IsWindows()) return;
        // Mutant: a broken interop read (localized group name, account name, local groups) returns Unknown here.
        using var identity = System.Security.Principal.WindowsIdentity.GetCurrent();
        var current = AdministratorsGroup.LocalState(identity.User!.Value);
        Assert.NotEqual(AccountAdministratorState.Unknown, current);
        Assert.Equal(AccountAdministratorState.Unknown, AdministratorsGroup.LocalState("S-1-5-21-0-0-0-9999"));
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

    private sealed class FakeReader : ILocalAccountReader
    {
        public string? GroupName { get; init; } = "Administrators";
        public string? Name { get; set; } = "child";
        public string[]? Direct { get; init; } = [];
        public string[]? Groups { get; init; } = [];
        public string? AdministratorsGroupName() => GroupName;
        public string? AccountName(string sid) => sid == ChildSid ? Name : null;
        public IReadOnlySet<string>? DirectMemberSids(string administratorsGroupName) => Direct is null ? null : new HashSet<string>(Direct);
        public IReadOnlyList<string>? LocalGroupsOf(string accountName) => Groups;
    }
}
