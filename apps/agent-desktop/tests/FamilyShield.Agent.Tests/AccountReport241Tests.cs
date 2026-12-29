using System.Security.Principal;
using FamilyShield.Agent.Services;
using Xunit;

namespace FamilyShield.Agent.Tests;

/// <summary>
/// osra-security#241: the account report follows the child's account. Membership in the local Administrators group
/// is read from the account's group memberships (every interactive token names the group whether or not the process
/// is elevated) or, for a named account, from the account name and its local groups. The service's answer is the
/// strictest of its own read and the child's own sign-in answer; a failed read or an account that no longer exists
/// is Unknown, and a known degraded stays. Unknown is "not known" and never ready.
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
        store.Current(filterRunning: false)!.Value.GetProperty("features").GetProperty("child_account_admin").GetString()!;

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
    public void ReadyNeedsBothAnswersAndTheStrictestCounts()
    {
        // Mutant: trust the tray alone, the list alone, or the reporting session alone.
        var store = new DesktopCapabilitiesStore();

        // The child's own sign-in answer has not been seen yet (only another session reported): not known.
        store.Update(TrayReport(false), ParentSid, ChildSid, _ => AccountAdministratorState.Standard);
        Assert.Equal("unavailable", StoredChildAccountAdmin(store));

        // The child's own session reports standard and the list says standard: ready.
        store.Update(TrayReport(false), ChildSid, ChildSid, _ => AccountAdministratorState.Standard);
        Assert.Equal("ready", StoredChildAccountAdmin(store));

        // A parent's later session cannot change the child's answer, even saying administrator.
        store.Update(TrayReport(true), ParentSid, ChildSid, _ => AccountAdministratorState.Standard);
        Assert.Equal("ready", StoredChildAccountAdmin(store));

        // The list now says administrator while the child's sign-in still says standard: strictest wins.
        store.Update(TrayReport(false), ChildSid, ChildSid, _ => AccountAdministratorState.Administrator);
        Assert.Equal("degraded", StoredChildAccountAdmin(store));

        // The other way round: list standard, the child's own sign-in says administrator: degraded.
        var second = new DesktopCapabilitiesStore();
        second.Update(TrayReport(true), ChildSid, ChildSid, _ => AccountAdministratorState.Standard);
        Assert.Equal("degraded", StoredChildAccountAdmin(second));

        // Everything else in the report is kept as sent.
        Assert.Equal("tray", second.Current(filterRunning: false)!.Value.GetProperty("source").GetString());
        Assert.Equal("ready", second.Current(filterRunning: false)!.Value.GetProperty("features").GetProperty("lock_screen").GetString());

        // No state reader (old callers): the report is stored as given.
        second.Update(TrayReport(false));
        Assert.Equal("ready", StoredChildAccountAdmin(second));
    }

    [Fact]
    public void NotKnownUntilAnAccountIsNamedNeverReady()
    {
        // Mutant: fall back to the reporting session's account, or to the tray's word → ready instead of unavailable.
        var store = new DesktopCapabilitiesStore();
        store.Update(TrayReport(false), ChildSid, childSid: null, _ => AccountAdministratorState.Standard);
        Assert.Equal("unavailable", StoredChildAccountAdmin(store));
        store.Update(TrayReport(true), ChildSid, childSid: null, _ => AccountAdministratorState.Administrator);
        Assert.Equal("unavailable", StoredChildAccountAdmin(store));
    }

    [Fact]
    public void AnAdministratorAnswerCountsAtOnceEvenBeforeTheOtherAnswerIsSeen()
    {
        // Ahmed (osra-security#241, 26 Dec): strictest first - either source saying administrator is degraded at
        // once, even while the other answer is missing. Mutant: checking "missing" first leaves a named
        // administrator account unavailable until the child signs in, and hides a sign-in answer behind a failed read.
        var byList = new DesktopCapabilitiesStore();
        byList.Update(TrayReport(false), ParentSid, ChildSid, _ => AccountAdministratorState.Administrator);
        Assert.Equal("degraded", StoredChildAccountAdmin(byList));

        var bySignIn = new DesktopCapabilitiesStore();
        bySignIn.Update(TrayReport(true), ChildSid, ChildSid, _ => AccountAdministratorState.Unknown);
        Assert.Equal("degraded", StoredChildAccountAdmin(bySignIn));

        var neither = new DesktopCapabilitiesStore();
        neither.Update(TrayReport(false), ParentSid, ChildSid, _ => AccountAdministratorState.Standard);
        Assert.Equal("unavailable", StoredChildAccountAdmin(neither));
        neither.Update(TrayReport(false), ChildSid, ChildSid, _ => AccountAdministratorState.Standard);
        Assert.Equal("ready", StoredChildAccountAdmin(neither));
    }

    [Fact]
    public void TheStoredReportSaysWhetherAnAccountIsNamedAndNeverCarriesIt()
    {
        // osra#2333 / osra-security#241: the report the API receives says childAccountNamed yes or no beside source,
        // never the account's name or its Windows ID. Mutant: putting the SID or the name in the report, omitting the
        // bit for a computer with no account named, or saying true when no account is named.
        var store = new DesktopCapabilitiesStore();
        store.Update(TrayReport(false), ChildSid, ChildSid, _ => AccountAdministratorState.Standard);
        Assert.True(store.Current(filterRunning: false)!.Value.GetProperty("childAccountNamed").GetBoolean());
        Assert.Equal("ready", StoredChildAccountAdmin(store));

        store.Update(TrayReport(true), ChildSid, ChildSid, _ => AccountAdministratorState.Standard);
        Assert.True(store.Current(filterRunning: false)!.Value.GetProperty("childAccountNamed").GetBoolean());
        Assert.Equal("degraded", StoredChildAccountAdmin(store));

        var unnamed = new DesktopCapabilitiesStore();
        unnamed.Update(TrayReport(false), ChildSid, childSid: null, _ => AccountAdministratorState.Standard);
        Assert.False(unnamed.Current(filterRunning: false)!.Value.GetProperty("childAccountNamed").GetBoolean());
        Assert.Equal("unavailable", StoredChildAccountAdmin(unnamed));

        var unreadable = new DesktopCapabilitiesStore();
        unreadable.Update(TrayReport(false), ChildSid, ChildSid, _ => AccountAdministratorState.Unknown);
        Assert.True(unreadable.Current(filterRunning: false)!.Value.GetProperty("childAccountNamed").GetBoolean());
        Assert.Equal("unavailable", StoredChildAccountAdmin(unreadable));

        foreach (var stored in new[] { store, unnamed, unreadable })
            Assert.DoesNotContain(ChildSid, stored.Current(filterRunning: false)!.Value.GetRawText(), StringComparison.OrdinalIgnoreCase);

        // An old caller (no state reader) stores the report as given, with no bit.
        var legacy = new DesktopCapabilitiesStore();
        legacy.Update(TrayReport(false));
        Assert.False(legacy.Current(filterRunning: false)!.Value.TryGetProperty("childAccountNamed", out _));
    }

    [Fact]
    public void AnAccountThatBecomesAnAdministratorLaterTurnsDegradedWithoutANewPairing()
    {
        // Mutant: caching the verdict at pairing → the second report stays ready.
        var store = new DesktopCapabilitiesStore();
        var state = AccountAdministratorState.Standard;
        store.Update(TrayReport(false), ChildSid, ChildSid, _ => state);
        Assert.Equal("ready", StoredChildAccountAdmin(store));

        state = AccountAdministratorState.Administrator;
        store.Update(TrayReport(false), ChildSid, ChildSid, _ => state);
        Assert.Equal("degraded", StoredChildAccountAdmin(store));
    }

    [Fact]
    public void ADeletedAccountOrAFailedReadIsNeverReadyAndAKnownDegradedStays()
    {
        // Mutant: treating Unknown as Standard → ready on a deleted account or on a failed read.
        var store = new DesktopCapabilitiesStore();
        store.Update(TrayReport(false), ChildSid, ChildSid, _ => AccountAdministratorState.Standard);
        store.Update(TrayReport(false), ChildSid, ChildSid, _ => AccountAdministratorState.Unknown);
        Assert.Equal("unavailable", StoredChildAccountAdmin(store));

        // A known degraded stays through a failed read until a later read says otherwise.
        var known = new DesktopCapabilitiesStore();
        known.Update(TrayReport(false), ChildSid, ChildSid, _ => AccountAdministratorState.Administrator);
        Assert.Equal("degraded", StoredChildAccountAdmin(known));
        known.Update(TrayReport(false), ChildSid, ChildSid, _ => AccountAdministratorState.Unknown);
        Assert.Equal("degraded", StoredChildAccountAdmin(known));
        known.Update(TrayReport(false), ChildSid, ChildSid, _ => AccountAdministratorState.Standard);
        Assert.Equal("ready", StoredChildAccountAdmin(known));
    }

    [Fact]
    public void LocalStateReadsTheGroupNameAccountAndIndirectGroups()
    {
        // Mutant: hard-coded English group name, direct members only, or Standard on a failed read / deleted account.
        // The group name here is localized (resolved from the fixed SID S-1-5-32-544) and handed in.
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
    public void AFailedLocalGroupsReadIsNotKnownEvenWhenNothingWasRead()
    {
        // Mutant: a non-zero NetUserGetLocalGroups result with zero entries handled as an empty list, which
        // LocalState reads as "belongs to no local groups" and answers Standard instead of Unknown.
        Assert.Null(AdministratorsGroup.LocalGroupsResult(5, IntPtr.Zero, 0));
        Assert.Null(AdministratorsGroup.LocalGroupsResult(2221, IntPtr.Zero, 2));
        Assert.Null(AdministratorsGroup.LocalGroupsResult(0, IntPtr.Zero, 2));
        Assert.Empty(AdministratorsGroup.LocalGroupsResult(0, IntPtr.Zero, 0)!);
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
        // Mutant: a broken interop read (group name from the fixed SID, account name, local groups) returns Unknown here.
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

    [Fact]
    public void TheChoiceBelongsToOnePairingAndIsOnlyAdoptedByThatSessionsPairing()
    {
        // Ahmed (osra-security#241, 26 Dec): a choice is staged in memory only; a pairing completion removes the
        // previous pairing's account first and adopts only a choice sent from that same sign-in session.
        // Mutant: writing on child_account directly keeps the old account through a re-pair closed with the X,
        // and lets a choice from another session count.
        var dir = Path.Combine(Path.GetTempPath(), "osra-child-pairing-" + Guid.NewGuid().ToString("N"));
        var path = Path.Combine(dir, "child-account.json");
        try
        {
            FileChildAccountSource Open() => new(path, directoryIsTrusted: _ => true, protect: _ => { }, fileSecurity: () => null);
            var source = Open();
            source.Stage(7, ChildSid);
            Assert.Null(source.ChildSid);
            Assert.Null(Open().ChildSid);

            Assert.True(source.AdoptForPairing(7));
            Assert.Equal(ChildSid, source.ChildSid);
            Assert.Equal(ChildSid, Open().ChildSid);

            // Paired again and the page closed with the X: no choice from this session -> no account named.
            Assert.True(source.AdoptForPairing(8));
            Assert.Null(source.ChildSid);
            Assert.Null(Open().ChildSid);

            // A choice sent earlier from another session does not count, and the other pairing drops it.
            source.Stage(7, ChildSid);
            Assert.True(source.AdoptForPairing(8));
            Assert.Null(source.ChildSid);
            Assert.Null(Open().ChildSid);
            Assert.True(source.AdoptForPairing(7));
            Assert.Null(source.ChildSid);

            // A malformed SID is ignored at staging; an invalid session id too.
            source.Stage(9, "not-a-sid");
            source.Stage(0, ChildSid);
            Assert.True(source.AdoptForPairing(9));
            Assert.Null(source.ChildSid);
        }
        finally
        {
            try { Directory.Delete(dir, recursive: true); } catch (Exception) { }
        }
    }

    [Fact]
    public void AFailedSaveIsReportedAndLeavesNoAccountNamed()
    {
        // Ahmed: Remember's answer is looked at and logged by the service. A save that cannot be made reports
        // false and names no account.
        var dir = Path.Combine(Path.GetTempPath(), "osra-child-save-" + Guid.NewGuid().ToString("N"));
        Directory.CreateDirectory(dir);
        var blocker = Path.Combine(dir, "blocker");
        File.WriteAllText(blocker, "not a directory");
        try
        {
            var source = new FileChildAccountSource(Path.Combine(blocker, "child-account.json"),
                directoryIsTrusted: _ => true, protect: _ => { }, fileSecurity: () => null);
            Assert.False(source.Remember(ChildSid));
            Assert.Null(source.ChildSid);
            source.Stage(7, ChildSid);
            Assert.False(source.AdoptForPairing(7));
            Assert.Null(source.ChildSid);
        }
        finally
        {
            try { Directory.Delete(dir, recursive: true); } catch (Exception) { }
        }
    }

    [Fact]
    public void AFailedAdoptionNamesNobodyInMemoryEvenWhenAnOldAccountWasStored()
    {
        // Ahmed (osra-security#241, 26 Dec): an old account is stored, the new pairing's save fails, and this run
        // of the service names nobody. Mutant: leaving the old _childSid in memory on a failed write/delete.
        var dir = Path.Combine(Path.GetTempPath(), "osra-child-failed-adopt-" + Guid.NewGuid().ToString("N"));
        var path = Path.Combine(dir, "child-account.json");
        var source = new FileChildAccountSource(path, directoryIsTrusted: _ => true, protect: _ => { }, fileSecurity: () => null);
        try
        {
            Assert.True(source.Remember(ChildSid));
            Assert.Equal(ChildSid, source.ChildSid);

            // Break the store so the next save cannot succeed (the directory path becomes a file).
            Directory.Delete(dir, recursive: true);
            File.WriteAllText(dir, "blocker");
            source.Stage(8, ParentSid);
            Assert.False(source.AdoptForPairing(8));
            Assert.Null(source.ChildSid);
        }
        finally
        {
            try { if (File.Exists(dir)) File.Delete(dir); else Directory.Delete(dir, recursive: true); } catch (Exception) { }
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
internal static class BrokenOnPurpose { internal const int X = "text"; }
