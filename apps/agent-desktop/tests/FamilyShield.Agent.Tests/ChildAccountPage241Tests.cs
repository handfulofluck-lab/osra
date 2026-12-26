using System.Globalization;
using System.Reflection;
using System.Windows.Forms;
using FamilyShield.Agent.Services;
using Microsoft.Extensions.DependencyInjection;
using Microsoft.Extensions.Hosting;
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
    public void TheIndonesianAndMalayLinesAreTheAgreedBureauTextVerbatim()
    {
        // Indonesian & Malay Language Bureau, 26 Dec (8085197432): final lines, applied verbatim. Mutants: leaving
        // English in id/ms, keeping them in the pending list, or a different word than the Bureau sent.
        Assert.DoesNotContain("id", AgentStrings.ChildAccountPendingLanguages);
        Assert.DoesNotContain("ms", AgentStrings.ChildAccountPendingLanguages);
        var id = new CultureInfo("id-ID");
        Assert.Equal("Akun anak Anda", AgentStrings.ChildAccountTitle(id));
        Assert.Equal("Pilih akun Windows yang digunakan anak Anda di komputer ini.", AgentStrings.ChildAccountIntro(id));
        Assert.Equal("Administrator. Anak Anda memerlukan akun standar.", AgentStrings.ChildAccountAdminNote(id));
        Assert.Equal("Belum ada akun untuk anak Anda? Tambahkan akun standar di Pengaturan Windows, lalu kembali ke sini.", AgentStrings.ChildAccountNoAccountHint(id));
        Assert.Equal("Lanjutkan", AgentStrings.ChildAccountContinue(id));
        var ms = new CultureInfo("ms-MY");
        Assert.Equal("Akaun anak anda", AgentStrings.ChildAccountTitle(ms));
        Assert.Equal("Pilih akaun Windows yang digunakan oleh anak anda pada komputer ini.", AgentStrings.ChildAccountIntro(ms));
        Assert.Equal("Pentadbir. Anak anda memerlukan akaun standard.", AgentStrings.ChildAccountAdminNote(ms));
        Assert.Equal("Belum ada akaun untuk anak anda? Tambah akaun standard dalam Tetapan Windows, kemudian kembali semula.", AgentStrings.ChildAccountNoAccountHint(ms));
        Assert.Equal("Teruskan", AgentStrings.ChildAccountContinue(ms));

        using var idForm = new ChildAccountForm(
        [
            new LocalAccountOption(AdminSid, "Bilal Khan", IsAdministrator: true),
            new LocalAccountOption(ChildSid, "zainab", IsAdministrator: false),
        ], id);
        Assert.NotEqual(RightToLeft.Yes, idForm.RightToLeft);
        Assert.Equal("Akun anak Anda", idForm.Heading.Text);
        Assert.Equal("Lanjutkan", idForm.ContinueButton.Text);
        Assert.Equal("Administrator. Anak Anda memerlukan akun standar.", Assert.Single(idForm.AdminNotes).Note.Text);
    }

    [Fact]
    public void TheListMirrorsForRtlAndTheAdminNoteSitsUnderTheName()
    {
        // UI/UX Bureau (8083179897): right to left the round buttons belong at the right edge with the name to
        // their left; the administrator note goes under the name, in line with it, not in a second column.
        // Mutant: fixed left-hand coordinates in both directions put the buttons in the middle and the note beside.
        var accounts = new[]
        {
            new LocalAccountOption(AdminSid, "Bilal Khan", IsAdministrator: true),
            new LocalAccountOption(ChildSid, "zainab", IsAdministrator: false),
        };

        using var ltr = new ChildAccountForm(accounts, En);
        var ltrWidth = ltr.List.ClientSize.Width - SystemInformation.VerticalScrollBarWidth;
        var ltrAdmin = ltr.Options[0].Option;
        var ltrNote = Assert.Single(ltr.AdminNotes).Note;
        Assert.InRange(ltrAdmin.Left, 4, 12);
        Assert.True(ltr.Options[1].Option.Left < ltrWidth / 2);
        Assert.True(ltrNote.Top >= ltrAdmin.Bottom, "note must sit under the name, not beside it");
        Assert.InRange(ltrNote.Left, ltrAdmin.Left + 12, ltrAdmin.Left + 28);
        Assert.True(ltrNote.Right <= ltrWidth);

        using var rtl = new ChildAccountForm(accounts, new CultureInfo("ar"));
        var rtlWidth = rtl.List.ClientSize.Width - SystemInformation.VerticalScrollBarWidth;
        var rtlAdmin = rtl.Options[0].Option;
        var rtlNote = Assert.Single(rtl.AdminNotes).Note;
        Assert.Equal(RightToLeft.Yes, rtlAdmin.RightToLeft);
        Assert.InRange(rtlAdmin.Right, rtlWidth - 12, rtlWidth - 4);
        Assert.True(rtlAdmin.Left > rtlWidth / 2, "in RTL the radio button sits at the right edge");
        Assert.True(rtl.Options[1].Option.Left > rtlWidth / 2);
        Assert.True(rtlNote.Top >= rtlAdmin.Bottom, "note must sit under the name, not beside it");
        Assert.InRange(rtlNote.Right, rtlWidth - 32, rtlWidth - 16);
        Assert.True(rtlNote.Left >= 0);
    }

    [Fact]
    public void TheListIsReadAgainWhenThePageComesToTheFrontAndAChoiceIsKept()
    {
        // UI/UX Bureau (8083179897) point 3: back from Windows Settings the new account is in the list without a
        // restart, and a choice already made is kept. Mutant: reading the list only once hides the new account;
        // rebuilding without the chosen SID clears the choice; a failed read must not empty the list.
        var initial = new[]
        {
            new LocalAccountOption(AdminSid, "Bilal Khan", IsAdministrator: true),
            new LocalAccountOption(ChildSid, "zainab", IsAdministrator: false),
        };
        IReadOnlyList<LocalAccountOption>? next = initial;
        var reads = 0;
        using var form = new ChildAccountForm(initial, En, () => { reads++; return next; });
        form.Options[1].Option.Checked = true;
        Assert.True(form.ContinueButton.Enabled);
        Assert.Null(form.ChosenSid);

        var onActivated = typeof(Form).GetMethod("OnActivated", BindingFlags.Instance | BindingFlags.NonPublic)!;

        // Back from Windows Settings with a new standard account: it is listed, the choice stays.
        next = [.. initial, new LocalAccountOption("S-1-5-21-1000-2000-3000-1004", "Yusuf", false)];
        onActivated.Invoke(form, [EventArgs.Empty]);
        Assert.Equal(1, reads);
        Assert.Equal(new[] { "Bilal Khan", "zainab", "Yusuf" }, form.Options.Select(entry => entry.Option.Text));
        Assert.True(form.Options[1].Option.Checked);
        Assert.False(form.Options[0].Option.Checked);
        Assert.True(form.ContinueButton.Enabled);
        Assert.Null(form.ChosenSid);

        // A failed read (nil) leaves the list and the choice as they are.
        next = null;
        onActivated.Invoke(form, [EventArgs.Empty]);
        Assert.Equal(2, reads);
        Assert.Equal(3, form.Options.Count);
        Assert.True(form.Options[1].Option.Checked);
        Assert.True(form.ContinueButton.Enabled);

        // The chosen account is gone: nothing is checked and Continue waits for a new choice.
        next = [initial[0], new LocalAccountOption("S-1-5-21-1000-2000-3000-1004", "Yusuf", false)];
        onActivated.Invoke(form, [EventArgs.Empty]);
        Assert.Equal(2, form.Options.Count);
        Assert.All(form.Options, entry => Assert.False(entry.Option.Checked));
        Assert.False(form.ContinueButton.Enabled);
    }

    [Fact]
    public void ChoosingASecondAccountClearsTheFirstChoice()
    {
        // The radios share the list panel, so WinForms keeps exactly one checked.
        using var form = new ChildAccountForm(
        [
            new LocalAccountOption(AdminSid, "Bilal Khan", true),
            new LocalAccountOption(ChildSid, "zainab", false),
        ], En);
        form.Options[0].Option.Checked = true;
        form.Options[1].Option.Checked = true;
        Assert.False(form.Options[0].Option.Checked);
        Assert.True(form.Options[1].Option.Checked);
        form.Accept();
        Assert.Equal(ChildSid, form.ChosenSid);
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
            var events = new TrayServerEvents { ChildAccount = (sessionId, sid, _) => { remembered.Add($"{sessionId}:{sid}"); return Task.CompletedTask; } };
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
            Assert.Equal(new[] { $"7:{ChildSid}" }, remembered);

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
    public async Task TheComposedServiceStagesTheChoiceAndAdoptsItOnlyForTheSameSessionsPairing()
    {
        // Ahmed (osra-security#241, 26 Dec): the composed service stages child_account in memory and adopts it at
        // pairing completion only when the same sign-in session paired; another session's pairing drops it.
        // Mutant: remembering child_account directly, or adopting a choice staged from another session.
        var dir = Path.Combine(Path.GetTempPath(), "osra-child-composed-" + Guid.NewGuid().ToString("N"));
        Directory.CreateDirectory(dir);
        var store = new LocalRuleStore(NullLogger<LocalRuleStore>.Instance,
            Path.Combine(dir, "rules.db"), Path.Combine(dir, "status.json"));
        try
        {
            var path = Path.Combine(dir, "child-account.json");
            FileChildAccountSource Open() => new(path, directoryIsTrusted: _ => true, protect: _ => { }, fileSecurity: () => null);

            var (same, sameSource) = ComposeWithChildSource(Open(), dir, store);
            await using (same)
            {
                var sameEvents = same.GetRequiredService<TrayServerEvents>();
                await sameEvents.ChildAccount(7, ChildSid, CancellationToken.None);
                Assert.Null(Open().ChildSid);
                await sameEvents.PairingComplete(7, CancellationToken.None);
                Assert.Equal(ChildSid, sameSource.ChildSid);
                Assert.Equal(ChildSid, Open().ChildSid);
            }

            var (other, otherSource) = ComposeWithChildSource(Open(), dir, store);
            await using (other)
            {
                var otherEvents = other.GetRequiredService<TrayServerEvents>();
                await otherEvents.ChildAccount(7, ChildSid, CancellationToken.None);
                await otherEvents.PairingComplete(8, CancellationToken.None);
                Assert.Null(otherSource.ChildSid);
                Assert.Null(Open().ChildSid);
            }
        }
        finally
        {
            store.Dispose();
            try { Directory.Delete(dir, recursive: true); } catch (Exception) { }
        }
    }

    private static (ServiceProvider Provider, FileChildAccountSource Source) ComposeWithChildSource(
        FileChildAccountSource childSource, string directory, LocalRuleStore store)
    {
        var transport = new AgentConfig { ApiBase = AgentConfig.ProductionApiBase };
        var coordinator = new RuntimeCoordinator(transport, store, new FakeSink(), new DesktopCapabilitiesStore(),
            () => new AgentConfig
            {
                DeviceJwt = "jwt",
                DeviceId = "device-1",
                LocalEnrollmentId = Guid.NewGuid().ToString(),
                ChildId = "child-1",
                HmacSecret = "hmac-test",
            }, _ => new FakeHost());
        var services = new ServiceCollection().AddLogging();
        ServiceHostComposition.ConfigureServices(services, null, coordinator);
        foreach (var descriptor in services.Where(d => d.ServiceType == typeof(LocalRuleStore)).ToArray()) services.Remove(descriptor);
        services.AddSingleton(store);
        foreach (var descriptor in services.Where(d => d.ServiceType == typeof(IRestrictionStore)).ToArray()) services.Remove(descriptor);
        services.AddSingleton<IRestrictionStore>(new FileDesktopRestrictionStore(
            Path.Combine(directory, "restrictions-" + Guid.NewGuid().ToString("N") + ".json"), directoryIsTrusted: _ => true));
        foreach (var descriptor in services.Where(d => d.ServiceType == typeof(IChildAccountSource)).ToArray()) services.Remove(descriptor);
        services.AddSingleton<IChildAccountSource>(childSource);
        return (services.BuildServiceProvider(), childSource);
    }

    private sealed class FakeSink : ITrayCommandSink
    {
        public Task SendAsync(TrayMessage message, CancellationToken cancellationToken = default) => Task.CompletedTask;
    }

    private sealed class FakeHost : IHost
    {
        public IServiceProvider Services => throw new NotSupportedException();
        public Task StartAsync(CancellationToken cancellationToken = default) => Task.CompletedTask;
        public Task StopAsync(CancellationToken cancellationToken = default) => Task.CompletedTask;
        public void Dispose() { }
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
