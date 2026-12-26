using System.Globalization;
using System.Reflection;
using System.Windows.Forms;
using FamilyShield.Agent.Services;
using Microsoft.Extensions.DependencyInjection;
using Microsoft.Extensions.Logging.Abstractions;
using OSRA.Service;
using Xunit;

namespace FamilyShield.Agent.Tests;

/// <summary>
/// osra-security#241: the child-account page. After pairing the parent chooses the child's Windows account from a
/// list — nothing chosen beforehand, built-in and disabled accounts left out, an administrator account can be
/// chosen and carries the agreed note. The page's five lines are the lead's English wording (and stay English in
/// the other six languages until the Bureaus supply them). The tray sends the chosen SID on the pipe, and the
/// service accepts it only while it is unpaired. Mutants are named beside each row.
/// </summary>
public sealed class ChildAccountPage241Tests
{
    private const string ChildSid = "S-1-5-21-1000-2000-3000-1002";
    private const string AdminSid = "S-1-5-21-1000-2000-3000-1003";
    private const string MachinePrefix = "S-1-5-21-1000-2000-3000-";

    private static readonly CultureInfo En = new("en");

    private sealed class FakeDirectory : ILocalAccountDirectory
    {
        private readonly LocalUserRecord[] _users;
        public FakeDirectory(params LocalUserRecord[] users) => _users = users;
        public bool Fail { get; init; }
        public Dictionary<string, AccountAdministratorState> States { get; } = new(StringComparer.OrdinalIgnoreCase);
        public IReadOnlyList<LocalUserRecord>? Users() => Fail ? null : _users;
        public AccountAdministratorState AdministratorState(string sid) =>
            States.TryGetValue(sid, out var state) ? state : AccountAdministratorState.Standard;
    }

    private static FakeDirectory TwoAccounts()
    {
        var directory = new FakeDirectory(
            new LocalUserRecord("bilal", "Bilal Khan", true, AdminSid),
            new LocalUserRecord("zainab", null, true, ChildSid));
        directory.States[AdminSid] = AccountAdministratorState.Administrator;
        return directory;
    }

    [Fact]
    public void CandidatesLeaveOutBuiltInDisabledAndSidlessAccountsAndReadAdminBySid()
    {
        // Mutant: offering the built-in or a disabled account, or reading administrator state by account name.
        var directory = new FakeDirectory(
            new LocalUserRecord("Administrator", null, true, MachinePrefix + "500"),
            new LocalUserRecord("Guest", "Guest", true, MachinePrefix + "501"),
            new LocalUserRecord("DefaultAccount", null, true, MachinePrefix + "503"),
            new LocalUserRecord("WDAGUtilityAccount", null, true, MachinePrefix + "504"),
            new LocalUserRecord("old-kid", "Former Child", false, MachinePrefix + "1001"),
            new LocalUserRecord("zainab", null, true, ChildSid),
            new LocalUserRecord("bilal", "Bilal Khan", true, AdminSid),
            new LocalUserRecord("ghost", "No SID", true, null));
        directory.States[AdminSid] = AccountAdministratorState.Administrator;

        var list = LocalAccounts.Candidates(directory)!;

        Assert.Equal(new[] { "Bilal Khan", "zainab" }, list.Select(option => option.DisplayName));
        Assert.Equal(new[] { AdminSid, ChildSid }, list.Select(option => option.Sid));
        Assert.True(list[0].IsAdministrator);
        Assert.False(list[1].IsAdministrator);
        Assert.DoesNotContain(list, option => LocalAccounts.IsBuiltIn(option.Sid));
    }

    [Fact]
    public void AnUnknownAdministratorReadIsNotShownAsAdministrator()
    {
        // Mutant: treating Unknown as Administrator (or as an error that hides the account) mislabels the note.
        var directory = new FakeDirectory(new LocalUserRecord("zainab", null, true, ChildSid));
        directory.States[ChildSid] = AccountAdministratorState.Unknown;
        var option = Assert.Single(LocalAccounts.Candidates(directory)!);
        Assert.False(option.IsAdministrator);
    }

    [Fact]
    public void AnUnreadableListIsNilRatherThanAnEmptyOne()
    {
        // Mutant: returning an empty list hides "could not read" from the caller; the page still shows the hint.
        Assert.Null(LocalAccounts.Candidates(new FakeDirectory { Fail = true }));
        Assert.Empty(LocalAccounts.Candidates(new FakeDirectory())!);
    }

    [Fact]
    public void TheRealWindowsListIsReadableAndNeverOffersBuiltInAccounts()
    {
        if (!OperatingSystem.IsWindows()) return;
        // Mutant: a broken NetUserEnum / LookupAccountName interop returns nil here.
        var list = LocalAccounts.Candidates();
        Assert.NotNull(list);
        foreach (var option in list!)
        {
            Assert.False(LocalAccounts.IsBuiltIn(option.Sid));
            Assert.True(Guid.TryParse(option.Sid, out _) || option.Sid.StartsWith("S-1-", StringComparison.Ordinal));
            Assert.False(string.IsNullOrWhiteSpace(option.DisplayName));
        }
        Assert.Equal(list.Count, list.Select(option => option.Sid).Distinct(StringComparer.OrdinalIgnoreCase).Count());
    }

    [Fact]
    public void PageShowsTheFiveAgreedLinesAndNothingIsChosenBeforehand()
    {
        // Mutant: preselecting the first account, hard-coding different wording, or showing the admin note on a
        // standard account.
        var accounts = new[]
        {
            new LocalAccountOption(AdminSid, "Bilal Khan", IsAdministrator: true),
            new LocalAccountOption(ChildSid, "zainab", IsAdministrator: false),
        };
        using var form = new ChildAccountForm(accounts, En);

        Assert.Equal("Your child's account", form.Text);
        Assert.Equal("Your child's account", form.Heading.Text);
        Assert.Equal("Choose the Windows account your child uses on this computer.", form.Intro.Text);
        Assert.Equal("No account for your child yet? Add a standard account in Windows Settings, then come back.", form.Hint.Text);
        Assert.Equal("Continue", form.ContinueButton.Text);

        Assert.Equal(2, form.Options.Count);
        Assert.Equal(new[] { "Bilal Khan", "zainab" }, form.Options.Select(entry => entry.Option.Text));
        Assert.All(form.Options, entry => Assert.False(entry.Option.Checked));
        Assert.False(form.ContinueButton.Enabled);
        Assert.Null(form.ChosenSid);

        var note = Assert.Single(form.AdminNotes);
        Assert.Equal(AdminSid, note.Sid);
        Assert.Equal("Administrator. Your child needs a standard account.", note.Note.Text);
        Assert.Same(form.ContinueButton, form.AcceptButton);
    }

    [Fact]
    public void OneAccountIsStillNotChosenBeforehand()
    {
        // Mutant: auto-selecting when there is only one account enables Continue on open.
        using var form = new ChildAccountForm([new LocalAccountOption(ChildSid, "zainab", false)], En);
        var entry = Assert.Single(form.Options);
        Assert.False(entry.Option.Checked);
        Assert.False(form.ContinueButton.Enabled);
        Assert.Empty(form.AdminNotes);
    }

    [Fact]
    public void ChoosingAnAccountEnablesContinueAndRecordsItsSid()
    {
        // Mutant: enabling Continue before a choice, or recording the wrong account's SID.
        using var form = new ChildAccountForm(
        [
            new LocalAccountOption(AdminSid, "Bilal Khan", true),
            new LocalAccountOption(ChildSid, "zainab", false),
        ], En);

        form.Accept();
        Assert.Null(form.ChosenSid);

        form.Options[1].Option.Checked = true;
        Assert.True(form.ContinueButton.Enabled);
        form.Accept();
        Assert.Equal(ChildSid, form.ChosenSid);
    }

    [Fact]
    public void AnAdministratorAccountCanStillBeChosenAndCarriesTheNote()
    {
        // Mutant: disabling an administrator row leaves the parent unable to name an existing account.
        using var form = new ChildAccountForm([new LocalAccountOption(AdminSid, "Bilal Khan", true)], En);
        Assert.True(form.Options[0].Option.Enabled);
        form.Options[0].Option.Checked = true;
        Assert.True(form.ContinueButton.Enabled);
        form.Accept();
        Assert.Equal(AdminSid, form.ChosenSid);
        var note = Assert.Single(form.AdminNotes);
        Assert.Equal(AdminSid, note.Sid);
    }

    [Theory]
    [InlineData("ar", true)]
    [InlineData("ur", true)]
    [InlineData("fr", false)]
    [InlineData("id", false)]
    [InlineData("ms", false)]
    [InlineData("tr", false)]
    public void PageLinesStayEnglishUntilTheBureausSupplyThemAndFollowRtl(string lang, bool rtl)
    {
        // Mutant: showing the English placeholder from a locale catalog without the pending-language guard, or
        // dropping the RTL direction for ar/ur. Each pending language resolves the English lines from the base catalog.
        Assert.Contains(lang, AgentStrings.ChildAccountPendingLanguages);
        var culture = new CultureInfo(lang);
        Assert.Equal(AgentStrings.ChildAccountTitle(En), AgentStrings.ChildAccountTitle(culture));
        Assert.Equal(AgentStrings.ChildAccountIntro(En), AgentStrings.ChildAccountIntro(culture));
        Assert.Equal(AgentStrings.ChildAccountAdminNote(En), AgentStrings.ChildAccountAdminNote(culture));
        Assert.Equal(AgentStrings.ChildAccountNoAccountHint(En), AgentStrings.ChildAccountNoAccountHint(culture));
        Assert.Equal(AgentStrings.ChildAccountContinue(En), AgentStrings.ChildAccountContinue(culture));

        using var form = new ChildAccountForm(
        [
            new LocalAccountOption(AdminSid, "Bilal Khan", true),
            new LocalAccountOption(ChildSid, "zainab", false),
        ], culture);
        Assert.Equal(rtl, form.RightToLeft == RightToLeft.Yes);
        Assert.Equal(rtl, form.RightToLeftLayout);
        Assert.Equal("Your child's account", form.Heading.Text);
        Assert.Equal("Choose the Windows account your child uses on this computer.", form.Intro.Text);
        Assert.Equal("Administrator. Your child needs a standard account.", Assert.Single(form.AdminNotes).Note.Text);
        Assert.Equal("No account for your child yet? Add a standard account in Windows Settings, then come back.", form.Hint.Text);
        Assert.Equal("Continue", form.ContinueButton.Text);
    }

    [Fact]
    public async Task TheUnpairedServiceRemembersTheChosenSidAndAPairedOneIgnoresIt()
    {
        // Mutant: accepting child_account after pairing lets a later message change the named account.
        var directory = Path.Combine(Path.GetTempPath(), "osra-child-account-page-tests", Guid.NewGuid().ToString("N"));
        Directory.CreateDirectory(directory);
        var store = new LocalRuleStore(NullLogger<LocalRuleStore>.Instance,
            Path.Combine(directory, "rules.db"), Path.Combine(directory, "status.json"));
        try
        {
            var remembered = new List<string>();
            var events = new TrayServerEvents { ChildAccount = (sid, _) => { remembered.Add(sid); return Task.CompletedTask; } };
            var payload = System.Text.Json.JsonSerializer.SerializeToElement(new { sid = ChildSid });
            var handle = typeof(TrayServerWorker).GetMethod("HandleMessage", BindingFlags.Instance | BindingFlags.NonPublic)!;

            var unpairedConfig = new AgentConfig { ApiBase = AgentConfig.ProductionApiBase };
            using (var unpaired = new TrayServerWorker(
                       new FakeSessions([new InteractiveSession(7, "user", true)]), new FakeServerFactory(),
                       NullLogger<TrayServerWorker>.Instance, new ForegroundActivityAccumulator(store),
                       new ApiClient(new HttpClient(), unpairedConfig), unpairedConfig, events, new FakeProcessRegistry(),
                       new DesktopRestrictionState(), new FakeSessionFallback()))
            {
                await (Task<TrayMessage?>)handle.Invoke(unpaired, [7, "user", new TrayMessage(TrayMessageKind.child_account, payload), CancellationToken.None])!;
            }
            Assert.Equal(new[] { ChildSid }, remembered);

            remembered.Clear();
            var pairedConfig = new AgentConfig { ApiBase = AgentConfig.ProductionApiBase, DeviceJwt = "paired-jwt" };
            using (var paired = new TrayServerWorker(
                       new FakeSessions([new InteractiveSession(7, "user", true)]), new FakeServerFactory(),
                       NullLogger<TrayServerWorker>.Instance, new ForegroundActivityAccumulator(store),
                       new ApiClient(new HttpClient(), pairedConfig), pairedConfig, events, new FakeProcessRegistry(),
                       new DesktopRestrictionState(), new FakeSessionFallback()))
            {
                await (Task<TrayMessage?>)handle.Invoke(paired, [7, "user", new TrayMessage(TrayMessageKind.child_account, payload), CancellationToken.None])!;
            }
            Assert.Empty(remembered);
        }
        finally
        {
            store.Dispose();
            try { Directory.Delete(directory, recursive: true); } catch (Exception) { }
        }
    }

    [Fact]
    public async Task TheComposedServiceSavesTheChosenSidInTheChildAccountSource()
    {
        // Mutant: a TrayServerEvents.ChildAccount left unwired means the chosen SID never reaches the service's store.
        var services = new ServiceCollection().AddLogging();
        ServiceHostComposition.ConfigureServices(services, null);
        var registration = Assert.Single(services.Where(descriptor => descriptor.ServiceType == typeof(IChildAccountSource)));
        services.Remove(registration);
        var source = new FakeChildAccountSource();
        services.AddSingleton<IChildAccountSource>(source);
        await using var provider = services.BuildServiceProvider();

        var events = provider.GetRequiredService<TrayServerEvents>();
        await events.ChildAccount(ChildSid, CancellationToken.None);

        Assert.Equal(ChildSid, source.ChildSid);
        Assert.Equal(new[] { ChildSid }, source.Remembered);
    }

    private sealed class FakeChildAccountSource : IChildAccountSource
    {
        public List<string> Remembered { get; } = [];
        public string? ChildSid { get; private set; }
        public bool Remember(string? sid)
        {
            ChildSid = sid;
            if (sid is not null) Remembered.Add(sid);
            return true;
        }
    }

    private sealed class FakeSessions(IReadOnlyList<InteractiveSession> sessions) : IInteractiveSessionSource
    {
        public IReadOnlyList<InteractiveSession> List() => sessions;
    }

    private sealed class FakeProcessRegistry : ITrayProcessRegistry
    {
        public int? ProcessIdForSession(int sessionId) => 42;
    }

    private sealed class FakeServerFactory : ITrayServerFactory
    {
        public ITrayServer Create(int sessionId, string userSid, int expectedPid) => throw new NotSupportedException();
    }

    private sealed class FakeSessionFallback : IDesktopSessionFallback
    {
        public Task LockWorkstation(int sessionId) => Task.CompletedTask;
    }
}
