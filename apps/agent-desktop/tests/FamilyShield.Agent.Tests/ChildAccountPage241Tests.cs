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
/// service accepts it only from the window that has just paired the computer, once. Mutants are named beside each row.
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
    [InlineData("id", false)]
    [InlineData("ms", false)]
    public void TheBureauLinesAreUsedVerbatimInEachLanguageAndRtlFollows(string lang, bool rtl)
    {
        // Bureau lines applied word for word: Arabic Bureau (8085552084), French/Turkish/Urdu Neon (8083491730),
        // Indonesian/Malay Antigravity (8085197432). Mutant: any English placeholder left in a locale, a changed
        // word, or an RTL language laid out left to right.
        var culture = new CultureInfo(lang);
        var lines = BureauLines[lang];
        Assert.Equal(lines[0], AgentStrings.ChildAccountTitle(culture));
        Assert.Equal(lines[1], AgentStrings.ChildAccountIntro(culture));
        Assert.Equal(lines[2], AgentStrings.ChildAccountAdminNote(culture));
        Assert.Equal(lines[3], AgentStrings.ChildAccountNoAccountHint(culture));
        Assert.Equal(lines[4], AgentStrings.ChildAccountContinue(culture));

        using var form = new ChildAccountForm(
        [
            new LocalAccountOption(AdminSid, "Bilal Khan", IsAdministrator: true),
            new LocalAccountOption(ChildSid, "zainab", IsAdministrator: false),
        ], culture);
        Assert.Equal(rtl, form.RightToLeft == RightToLeft.Yes);
        Assert.Equal(rtl, form.RightToLeftLayout);
        Assert.Equal(lines[0], form.Heading.Text);
        Assert.Equal(lines[1], form.Intro.Text);
        Assert.Equal(lines[2], Assert.Single(form.AdminNotes).Note.Text);
        Assert.Equal(lines[3], form.Hint.Text);
        Assert.Equal(lines[4], form.ContinueButton.Text);
    }

    private static readonly Dictionary<string, string[]> BureauLines = new()
    {
        ["ar"] = ["حساب طفلك", "اختر حساب Windows الذي يستخدمه طفلك على هذا الكمبيوتر.", "حساب مسؤول. يحتاج طفلك إلى حساب قياسي.", "ليس لطفلك حساب بعد؟ أضف حسابًا قياسيًا في إعدادات Windows، ثم ارجع إلى هنا.", "متابعة"],
        ["fr"] = ["Le compte de votre enfant", "Choisissez le compte Windows que votre enfant utilise sur cet ordinateur.", "Administrateur. Votre enfant a besoin d’un compte standard.", "Pas encore de compte pour votre enfant ? Ajoutez un compte standard dans les Paramètres Windows, puis revenez ici.", "Continuer"],
        ["tr"] = ["Çocuğunuzun hesabı", "Çocuğunuzun bu bilgisayarda kullandığı Windows hesabını seçin.", "Yönetici. Çocuğunuzun standart bir hesaba ihtiyacı var.", "Çocuğunuz için henüz bir hesap yok mu? Windows Ayarları’nda standart bir hesap ekleyin, ardından buraya dönün.", "Devam et"],
        ["ur"] = ["آپ کے بچے کا اکاؤنٹ", "وہ Windows اکاؤنٹ منتخب کریں جو آپ کا بچہ اس کمپیوٹر پر استعمال کرتا ہے۔", "ایڈمنسٹریٹر۔ آپ کے بچے کو معیاری اکاؤنٹ کی ضرورت ہے۔", "ابھی آپ کے بچے کا اکاؤنٹ نہیں ہے؟ Windows سیٹنگز میں معیاری اکاؤنٹ شامل کریں، پھر واپس آئیں۔", "جاری رکھیں"],
        ["id"] = ["Akun anak Anda", "Pilih akun Windows yang digunakan anak Anda di komputer ini.", "Administrator. Anak Anda memerlukan akun standar.", "Belum ada akun untuk anak Anda? Tambahkan akun standar di Pengaturan Windows, lalu kembali ke sini.", "Lanjutkan"],
        ["ms"] = ["Akaun anak anda", "Pilih akaun Windows yang digunakan oleh anak anda pada komputer ini.", "Pentadbir. Anak anda memerlukan akaun standard.", "Belum ada akaun untuk anak anda? Tambah akaun standard dalam Tetapan Windows, kemudian kembali semula.", "Teruskan"],
    };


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

    // Ahmed (osra-security#241, 26 Dec): a paired service ignores child_account. Since #1133 the service pairs the computer
    // itself, so there is one exception: the window that has just paired it, on the same connection, once. Mutants: take it
    // before a pairing; from another session; from another connection of the same session; a second time; after 30 minutes;
    // after the page was closed without a choice.
    [Theory]
    [InlineData(29.9, false, true)]
    [InlineData(30.0, false, false)]
    [InlineData(0.0, true, false)]
    public async Task OnlyTheWindowThatHasJustPairedNamesTheAccountAndOnlyOnce(double minutes, bool closed, bool named)
    {
        var directory = Path.Combine(Path.GetTempPath(), "osra-child-account-page-tests", Guid.NewGuid().ToString("N"));
        Directory.CreateDirectory(directory);
        var store = new LocalRuleStore(NullLogger<LocalRuleStore>.Instance,
            Path.Combine(directory, "rules.db"), Path.Combine(directory, "status.json"));
        try
        {
            var seen = new List<string>();
            var started = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
            var tries = new PinTries(new ProtectedDataFile(Path.Combine(directory, "tries", "pin-tries.json"), directoryIsTrusted: _ => true),
                () => Environment.TickCount64, () => "this start", new PinCountMark(() => false, () => { }), NullLogger.Instance);
            var events = new TrayServerEvents
            {
                Pairing = new ServicePairing(directory, false, (_, _) => { started.TrySetResult(); return Task.CompletedTask; }, tries,
                    NullLogger.Instance, (_, _, _, _, _) => Task.FromResult<AgentConfig?>(new AgentConfig
                    {
                        DeviceJwt = "made-up", DeviceId = "device-1", ChildId = "child-1", HmacSecret = "made-up",
                        LocalEnrollmentId = "enrollment-1", ParentPin = ParentPinPolicy.Hash("4821"),
                    })),
                NewPairing = session => seen.Add($"{session}: new"),
                ChildAccount = (session, sid, _) => { seen.Add($"{session}: {sid}"); return Task.CompletedTask; },
            };
            var config = new AgentConfig { ApiBase = AgentConfig.ProductionApiBase };
            using var connection = new CancellationTokenSource();
            using var later = new CancellationTokenSource();
            using var worker = new TrayServerWorker(
                new FakeSessions([new InteractiveSession(7, "user", true)]), new FakeServerFactory(),
                NullLogger<TrayServerWorker>.Instance, new ForegroundActivityAccumulator(store),
                new ApiClient(new HttpClient(), config), config, events, new FakeProcessRegistry(),
                new DesktopRestrictionState(), new FakeSessionFallback());
            var time = TimeSpan.FromHours(5);
            worker.Uptime = () => time;
            var handle = typeof(TrayServerWorker).GetMethod("HandleMessage", BindingFlags.Instance | BindingFlags.NonPublic)!;
            Task Say(int session, TrayMessage message, CancellationTokenSource from) =>
                (Task<TrayMessage?>)handle.Invoke(worker, [session, "user", message, from.Token])!;

            var name = TrayMessages.ChildAccount(ChildSid);
            await Say(7, name, connection);
            Assert.Empty(seen);

            await Say(7, TrayMessages.Pair("0123456789abcdef0123456789abcdef", "123456", "4821", administrator: false), connection);
            await started.Task.WaitAsync(TimeSpan.FromSeconds(15));
            await Say(8, name, connection);
            await Say(7, name, later);
            await Say(8, new TrayMessage(TrayMessageKind.child_account_skipped), connection);
            Assert.Equal(new[] { "7: new" }, seen);
            if (closed) await Say(7, new TrayMessage(TrayMessageKind.child_account_skipped), connection);
            time += TimeSpan.FromMinutes(minutes);
            await Say(7, name, connection);
            await Say(7, TrayMessages.ChildAccount(AdminSid), connection);
            Assert.Equal(named ? ["7: new", $"7: {ChildSid}"] : new[] { "7: new" }, seen);
        }
        finally
        {
            store.Dispose();
            try { Directory.Delete(directory, recursive: true); } catch (Exception) { }
        }
    }

    // Mutants: keep the account of an earlier pairing when nobody names one; hold the choice only in memory.
    [Fact]
    public async Task TheComposedServiceForgetsTheEarlierAccountAndStoresTheNewOne()
    {
        var dir = Path.Combine(Path.GetTempPath(), "osra-child-composed-" + Guid.NewGuid().ToString("N"));
        Directory.CreateDirectory(dir);
        var store = new LocalRuleStore(NullLogger<LocalRuleStore>.Instance,
            Path.Combine(dir, "rules.db"), Path.Combine(dir, "status.json"));
        try
        {
            var path = Path.Combine(dir, "child-account.json");
            FileChildAccountSource Open() => new(path, directoryIsTrusted: _ => true, protect: _ => { }, fileSecurity: () => null);

            var (provider, source) = ComposeWithChildSource(Open(), dir, store);
            await using (provider)
            {
                var events = provider.GetRequiredService<TrayServerEvents>();
                events.NewPairing(7);
                await events.ChildAccount(7, ChildSid, CancellationToken.None);
                Assert.Equal(ChildSid, source.ChildSid);
                Assert.Equal(ChildSid, Open().ChildSid);

                events.NewPairing(8); // paired again, and the window for the account is closed without a choice
                Assert.Null(source.ChildSid);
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
        ServiceHostComposition.ConfigureServices(services, coordinator);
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
