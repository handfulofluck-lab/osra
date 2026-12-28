using System.Diagnostics;
using System.IO.Pipes;
using System.Net;
using System.Security.AccessControl;
using System.Security.Principal;
using FamilyShield.Agent.Services;
using Microsoft.Extensions.Logging;
using Microsoft.Extensions.Logging.Abstractions;
using Xunit;

namespace FamilyShield.Agent.Tests;

/// <summary>#1133: the pairing file belongs to the service. The tray asks, and learns only yes or no.</summary>
public sealed class ServicePairingTests : IDisposable
{
    private const string Pin = "4821";
    private readonly string _dir = Path.Combine(Path.GetTempPath(), "osra-service-pairing", Guid.NewGuid().ToString("N"));
    private readonly List<int> _started = [];

    public ServicePairingTests() => Directory.CreateDirectory(_dir);

    public void Dispose()
    {
        try { Directory.Delete(_dir, recursive: true); } catch (Exception) { }
    }

    private PinTries Tries() => new(new ProtectedDataFile(Path.Combine(_dir, "tries", "pin-tries.json"), directoryIsTrusted: _ => true),
        () => Environment.TickCount64, () => "this start",
        new PinCountMark(() => false, () => { }), NullLogger.Instance);

    private string FilePath => Path.Combine(_dir, AgentConfig.FileName);

    private static AgentConfig Config(string? pin = Pin) => new()
    {
        DeviceJwt = "made-up",
        DeviceId = "device-1",
        ChildId = "child-1",
        HmacSecret = "made-up",
        LocalEnrollmentId = "enrollment-1",
        ParentPin = pin is null ? null : ParentPinPolicy.Hash(pin),
    };

    private ServicePairing Service(ServicePairing.Claim? claim = null) => new(_dir, allowEnvironmentOverrides: false,
        (session, _) => { _started.Add(session); return Task.CompletedTask; }, Tries(), NullLogger.Instance,
        claim ?? ((_, _, _, _, _) => throw new InvalidOperationException("Nothing may be claimed here.")));

    private static (bool Paired, bool PinSet) Said(TrayMessage? state)
    {
        var said = TrayMessages.Read<TrayMessages.StatePayload>(state!);
        return (said.Paired, said.PinSet);
    }

    // Mutants: say yes without a file, without a PIN, or to a hash with too few iterations.
    [Fact]
    public void TheServiceAnswersFromTheFileAndSaysNoWithoutOne()
    {
        var service = Service();
        Assert.Equal((false, false), Said(service.State()));
        Assert.Equal(PinAnswer.Wrong, service.CheckPin(Pin));

        Config(pin: null).Save(_dir);
        Assert.Equal((true, false), Said(service.State()));
        Assert.Equal(PinAnswer.Wrong, service.CheckPin(Pin));

        Config().Save(_dir);
        Assert.Equal((true, true), Said(service.State()));
        Assert.Equal(PinAnswer.Right, service.CheckPin(Pin));
        Assert.Equal(PinAnswer.Wrong, service.CheckPin("4822"));

        var weak = ParentPinPolicy.HashWithSalt(Pin, new byte[16], 1000);
        File.WriteAllText(FilePath, $$"""{"deviceJwt":"made-up","parentPin":"{{weak}}"}""");
        Assert.Equal((true, false), Said(service.State()));
        Assert.Equal(PinAnswer.Wrong, service.CheckPin(Pin));
    }

    // Mutant: put a field of the file into the state.
    [Fact]
    public void TheStateHoldsTwoYesOrNoAndNothingElse()
    {
        Config().Save(_dir);
        Assert.Equal("""{"paired":true,"pinSet":true}""", Service().State()!.Payload!.Value.GetRawText());
    }

    private string CopyPath => Path.Combine(_dir, AgentConfig.CopyName);

    /// <summary>Another program holds the file and its copy.</summary>
    private Held Hold() => new([.. new[] { FilePath, CopyPath }.Select(path => new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.None))]);

    private sealed class Held(FileStream[] files) : IDisposable
    {
        public void Dispose()
        {
            foreach (var file in files) file.Dispose();
        }
    }

    // Mutants: say "not paired" or "no PIN" while the file cannot be read; count a try; claim; forget what was known.
    [Fact]
    public async Task AFileThatCannotBeReadIsNeitherAYesNorANo()
    {
        Config().Save(_dir);
        var before = File.ReadAllText(FilePath);
        var known = Service();
        Assert.Equal((true, true), Said(known.State()));
        var justStarted = Service();
        using (Hold())
        {
            Assert.Equal((true, true), Said(known.State()));
            Assert.Null(justStarted.State());
            foreach (var service in new[] { known, justStarted })
            {
                Assert.Equal(PinAnswer.CannotCheck, service.CheckPin(Pin));
                Assert.Equal(new PairingAnswer(PairingStatus.failed),
                    await service.PairAsync(7, "123456", "7391", administrator: true, () => { }, CancellationToken.None));
            }
        }
        Assert.Equal(before, File.ReadAllText(FilePath));
        Assert.Equal((true, true), Said(justStarted.State()));
        Assert.Equal(PinAnswer.Right, justStarted.CheckPin(Pin));
        Assert.Empty(_started);
    }

    // Mutant: whoever sits at the computer may pair it when the file is damaged.
    [Theory]
    [InlineData("")]
    [InlineData("{\"deviceJwt\":\"ma")]
    [InlineData("{}")]
    public async Task ADamagedFileIsNeverReplacedFromTheWindow(string damaged)
    {
        File.WriteAllText(FilePath, damaged);
        var service = Service();
        Assert.Null(service.State());
        Assert.Equal(new PairingAnswer(PairingStatus.failed),
            await service.PairAsync(7, "123456", Pin, administrator: true, () => { }, CancellationToken.None));
        Assert.Equal(damaged, File.ReadAllText(FilePath));
    }

    // Mutants: turn any one of the answers below round; say it while another program only holds the files.
    [Theory]
    [InlineData(false, false, "needs_parent")]
    [InlineData(true, false, "state")]
    [InlineData(false, true, "needs_parent")]
    [InlineData(true, true, "needs_parent")]
    public async Task AParentIsToldWhenNeitherFileCanBeRead(bool locked, bool administrator, string expected)
    {
        using var process = Process.GetCurrentProcess();
        using var store = new LocalRuleStore(NullLogger<LocalRuleStore>.Instance, Path.Combine(_dir, "rules.db"), Path.Combine(_dir, "status.json"));
        Config().Save(_dir);
        var restrictions = new DesktopRestrictionState();
        if (locked) restrictions.ObserveDevice(new TrayMessage(TrayMessageKind.@lock), DateTime.UtcNow.AddMinutes(-5));
        var pairing = Service();
        var fallback = new CountingFallback();
        using var server = Server(restrictions, pairing, store, process, administrator: administrator, fallback: fallback);
        var session = new InteractiveSession(process.SessionId, WindowsIdentity.GetCurrent().User!.Value, IsActive: true);
        using (Hold()) Assert.Null(server.Greeting(pairing, session));

        File.WriteAllText(FilePath, "{");
        File.WriteAllText(CopyPath, "");
        Assert.Equal(expected, Assert.Single(server.Greeting(pairing, session)!).Kind.ToString());
        await server.EnforceFallback();
        Assert.Equal(locked && !administrator && process.SessionId > 0 ? 1 : 0, fallback.Locks);
        Assert.Equal(PinAnswer.CannotCheck, pairing.CheckPin(Pin));
    }

    // Mutant: ask the rights of this sign-in instead of the group's own list.
    [Fact]
    public void WindowsItselfSaysWhoIsAnAdministrator()
    {
        Assert.False(LocalAdministrators.Contains("S-1-5-32-546"));
        if (Environment.GetEnvironmentVariable("GITHUB_ACTIONS") == "true") // the build machine's account is one
            Assert.True(LocalAdministrators.Contains(WindowsIdentity.GetCurrent().User!.Value));
    }

    // Mutant: let a group of this account count. This process has the group in its rights, the list has no entry for the account.
    [Fact]
    public void AnAccountThatIsListedOnlyThroughAGroupCountsAsStandard()
    {
        using var me = WindowsIdentity.GetCurrent();
        var everybody = new SecurityIdentifier(WellKnownSidType.WorldSid, null);
        Assert.Contains(everybody, me.Groups!.Cast<SecurityIdentifier>());
        Assert.False(LocalAdministrators.Lists([everybody], me.User!.Value));
        Assert.True(LocalAdministrators.Lists([everybody, me.User], me.User.Value));
    }

    private sealed class CountingFallback : IDesktopSessionFallback
    {
        public int Locks { get; private set; }

        public Task LockWorkstation(int sessionId)
        {
            Locks++;
            return Task.CompletedTask;
        }
    }

    // The real pipe. Mutants: greet with "no PIN"; send the lock without a greeting; count the tray as connected meanwhile.
    [Fact]
    public async Task ALockComesWhenTheFileCanBeReadAgain()
    {
        using var gate = TrayPipeTestGate.Acquire();
        using var process = Process.GetCurrentProcess();
        var store = new LocalRuleStore(NullLogger<LocalRuleStore>.Instance, Path.Combine(_dir, "rules.db"), Path.Combine(_dir, "status.json"));
        var limit = TimeSpan.FromSeconds(15);
        Config().Save(_dir);
        var restrictions = new DesktopRestrictionState();
        restrictions.ObserveDevice(new TrayMessage(TrayMessageKind.@lock), DateTime.UtcNow);
        var pairing = Service();
        try
        {
            using var server = Server(restrictions, pairing, store, process);
            var held = Hold();
            try
            {
                await server.StartAsync(CancellationToken.None);
                var (link, shown, client) = Tray();
                using (client)
                {
                    await client.StartAsync(CancellationToken.None);
                    await Task.Delay(TimeSpan.FromSeconds(3));
                    Assert.False(link.Known.IsCompleted);
                    Assert.False(shown.Task.IsCompleted);
                    Assert.True(restrictions.NeedsFallback(process.SessionId, DateTime.UtcNow.AddMinutes(1)));
                    held.Dispose();
                    Assert.Equal(AgentStrings.OverlayLockedTitle(), await shown.Task.WaitAsync(limit));
                    Assert.False(restrictions.NeedsFallback(process.SessionId, DateTime.UtcNow.AddMinutes(1)));
                    await client.StopAsync(CancellationToken.None);
                }

                // Held again, for a tray that starts now: the service knows the pairing already.
                held = Hold();
                var (_, shownAgain, next) = Tray();
                using (next)
                {
                    await next.StartAsync(CancellationToken.None);
                    Assert.Equal(AgentStrings.OverlayLockedTitle(), await shownAgain.Task.WaitAsync(limit));
                    await next.StopAsync(CancellationToken.None);
                }
            }
            finally
            {
                held.Dispose();
            }
            await server.StopAsync(CancellationToken.None);
        }
        finally
        {
            store.Dispose();
        }

        (ServiceLink, TaskCompletionSource<string>, TrayPipeClientWorker) Tray()
        {
            var link = new ServiceLink(pairingFileExists: true);
            var shown = new TaskCompletionSource<string>(TaskCreationOptions.RunContinuationsAsynchronously);
            var actions = new TrayUserActions(link, NullLogger<TrayUserActions>.Instance)
            {
                ShowOverlay = (title, _) => shown.TrySetResult(title),
                HideOverlay = () => { },
            };
            return (link, shown, new TrayPipeClientWorker(new TrayPipeClient(new AcceptingVerifier()), actions,
                NullLogger<TrayPipeClientWorker>.Instance, link: link));
        }
    }

    // The real pipe, without internet. Mutants: say nothing with the connection, or nothing when it changes; decide from the
    // rules of another pairing; close the page before the account has heard that none is due.
    [Fact]
    public async Task ANewConnectionHearsWhichPageIsDue()
    {
        using var gate = TrayPipeTestGate.Acquire();
        using var process = Process.GetCurrentProcess();
        using var service = new LocalRuleStore(NullLogger<LocalRuleStore>.Instance, Path.Combine(_dir, "service.db"), Path.Combine(_dir, "status.json"));
        var limit = TimeSpan.FromSeconds(20);
        Config().Save(_dir);
        service.CommitEnrollmentBoundary("an earlier pairing", hasFractionalCarry: false);
        service.Sync(new RuleSetDto { ScreenTime = new ScreenTimeRuleDto { DailyLimitMinutes = 1 } });
        service.AddAppMinutes("made-up", 5);
        var link = new ServiceLink(pairingFileExists: true);
        PageDue? whenUnlocked = null;
        var actions = new TrayUserActions(link, NullLogger<TrayUserActions>.Instance) { HideOverlay = () => whenUnlocked = link.PageDue };
        using var client = new TrayPipeClientWorker(new TrayPipeClient(new AcceptingVerifier()), actions,
            NullLogger<TrayPipeClientWorker>.Instance, link: link);
        using var server = Server(new DesktopRestrictionState(), Service(), service, process);
        await server.StartAsync(CancellationToken.None);
        await client.StartAsync(CancellationToken.None);

        await Until(() => link.PageDue is not null);
        Assert.Equal(PageDue.none, link.PageDue);
        service.CommitEnrollmentBoundary("enrollment-1", hasFractionalCarry: false);
        service.Sync(new RuleSetDto { ScreenTime = new ScreenTimeRuleDto { DailyLimitMinutes = 1 } });
        service.AddAppMinutes("made-up", 5);
        await Until(() => link.PageDue == PageDue.used_up);
        service.AddBonusMinutes(10);
        await Until(() => link.PageDue == PageDue.none);

        service.EndProtection();
        await server.SendAsync(new TrayMessage(TrayMessageKind.unlock));
        await Until(() => whenUnlocked is not null);
        Assert.Equal(PageDue.released, whenUnlocked);
        await client.StopAsync(CancellationToken.None);
        await server.StopAsync(CancellationToken.None);

        async Task Until(Func<bool> done)
        {
            var watch = Stopwatch.StartNew();
            while (!done())
            {
                Assert.True(watch.Elapsed < limit);
                await Task.Delay(100);
            }
        }
    }

    // Mutants: start before the file is written; pass the tray's own cancellation on; forget which account asked.
    [Fact]
    public async Task PairingWritesTheFileAndThenStartsTheProtection()
    {
        IAccountIdentity? asked = null;
        var waiting = 0;
        var service = new ServicePairing(_dir, false, (session, ct) =>
        {
            Assert.True(File.Exists(FilePath));
            Assert.False(ct.CanBeCanceled);
            _started.Add(session);
            return Task.CompletedTask;
        }, Tries(), NullLogger.Instance, (code, pin, account, onWaiting, _) =>
        {
            Assert.Equal(("123456", Pin), (code, pin));
            asked = account;
            onWaiting();
            return Task.FromResult<AgentConfig?>(Config());
        });
        using var tray = new CancellationTokenSource();

        var answer = await service.PairAsync(7, "123456", Pin, administrator: true, () => waiting++, tray.Token);

        Assert.Equal(new PairingAnswer(PairingStatus.paired), answer);
        Assert.Equal([7], _started);
        Assert.Equal(1, waiting);
        Assert.True(asked!.IsAdministrator);
        Assert.Equal(PinAnswer.Right, service.CheckPin(Pin));
    }

    // Mutant: leave the look at the file out. Whoever sits at the computer could then connect it to another family.
    [Fact]
    public async Task APairedComputerIsNeverPairedAgainFromTheWindow()
    {
        Config().Save(_dir);
        var before = File.ReadAllText(FilePath);

        var answer = await Service().PairAsync(7, "123456", "7391", administrator: true, () => { }, CancellationToken.None);

        Assert.Equal(PairingStatus.paired, answer.Status);
        Assert.Equal(before, File.ReadAllText(FilePath));
        Assert.Empty(_started);
    }

    // Mutants: claim twice at the same time; hold the turn after an answer.
    [Fact]
    public async Task OnlyOnePairingRunsAtATimeAndARefusalFreesTheTurn()
    {
        var parent = new TaskCompletionSource<AgentConfig?>(TaskCreationOptions.RunContinuationsAsynchronously);
        var claims = 0;
        var service = Service((_, _, _, _, _) => { claims++; return parent.Task; });

        var first = service.PairAsync(1, "123456", Pin, false, () => { }, CancellationToken.None);
        Assert.Equal(PairingStatus.code_in_use, (await service.PairAsync(2, "123456", Pin, false, () => { }, CancellationToken.None)).Status);
        Assert.Equal(1, claims);

        parent.SetException(new PairingRefusedException(PairingStatus.declined));
        Assert.Equal(new PairingAnswer(PairingStatus.declined), await first);
        Assert.Equal(new PairingAnswer(PairingStatus.declined), await service.PairAsync(2, "123456", Pin, false, () => { }, CancellationToken.None));
        Assert.False(File.Exists(FilePath));
        Assert.Empty(_started);
    }

    // Mutant: keep the old count for the new PIN.
    [Fact]
    public async Task ANewPairingBeginsWithANewCount()
    {
        Config().Save(_dir);
        var service = Service((_, _, _, _, _) => Task.FromResult<AgentConfig?>(Config("7391")));
        for (var i = 0; i < 5; i++) service.CheckPin("4822");
        Assert.Equal(new PinReply(PinAnswer.Wait, 1), service.CheckPin(Pin));

        File.Delete(FilePath);
        File.Delete(CopyPath);
        Assert.Equal(PairingStatus.paired, (await service.PairAsync(1, "123456", "7391", false, () => { }, CancellationToken.None)).Status);
        Assert.Equal(PinAnswer.Right, service.CheckPin("7391"));
    }

    [Fact]
    public async Task EveryOtherEndOfAPairingIsAnAnswer()
    {
        Assert.Equal(PairingStatus.rejected,
            (await Service((_, _, _, _, _) => Task.FromResult<AgentConfig?>(null)).PairAsync(1, "1", Pin, false, () => { }, CancellationToken.None)).Status);
        Assert.Equal(new PairingAnswer(PairingStatus.failed, "no network"),
            await Service((_, _, _, _, _) => throw new HttpRequestException("no network")).PairAsync(1, "1", Pin, false, () => { }, CancellationToken.None));
        // A request that takes too long is a failure; a tray that went away is not.
        Assert.Equal(PairingStatus.failed,
            (await Service((_, _, _, _, _) => throw new TaskCanceledException("too slow")).PairAsync(1, "1", Pin, false, () => { }, CancellationToken.None)).Status);
        using var gone = new CancellationTokenSource();
        await Assert.ThrowsAnyAsync<OperationCanceledException>(() => Service(async (_, _, _, _, ct) =>
        {
            await gone.CancelAsync();
            ct.ThrowIfCancellationRequested();
            return Config();
        }).PairAsync(1, "1", Pin, false, () => { }, gone.Token));
        Assert.False(File.Exists(FilePath));
    }

    // Mutants: leave the protection out of Save, or out of Protect; let the new file inherit; keep the person as the owner.
    [Fact]
    public void OnlyTheSystemAndAdministratorsMayReadTheFile()
    {
        using var me = WindowsIdentity.GetCurrent();
        var elevated = new WindowsPrincipal(me).IsInRole(WindowsBuiltInRole.Administrator);
        // The build machine always has these rights, so there it is never skipped.
        if (!elevated && Environment.GetEnvironmentVariable("GITHUB_ACTIONS") != "true")
            return;

        Assert.True(Config().Save(_dir, (temp, path) => File.Move(temp, path, overwrite: true), protect: true));
        AssertProtected();
        AssertProtected(CopyPath);
        // Written again over the old file.
        Assert.True(Config("7391").Save(_dir, (temp, path) => File.Move(temp, path, overwrite: true), protect: true));
        AssertProtected();
        AssertProtected(CopyPath);

        // A file as an earlier version left it.
        File.Delete(FilePath);
        File.WriteAllText(FilePath, "{}");
        var open = new FileInfo(FilePath).GetAccessControl();
        open.AddAccessRule(new FileSystemAccessRule(new SecurityIdentifier(WellKnownSidType.BuiltinUsersSid, null),
            FileSystemRights.Read, AccessControlType.Allow));
        new FileInfo(FilePath).SetAccessControl(open);
        AgentConfig.Protect(_dir);
        AssertProtected();
        Assert.Equal("{}", File.ReadAllText(FilePath));

        File.Delete(FilePath);
        AgentConfig.Protect(_dir); // not paired: nothing to protect, and nothing is made
        Assert.False(File.Exists(FilePath));
    }

    private void AssertProtected(string? path = null)
    {
        var security = new FileInfo(path ?? FilePath).GetAccessControl();
        Assert.True(security.AreAccessRulesProtected);
        Assert.Equal("S-1-5-32-544", security.GetOwner(typeof(SecurityIdentifier))!.Value);
        var allowed = security.GetAccessRules(true, true, typeof(SecurityIdentifier)).Cast<FileSystemAccessRule>()
            .Select(rule => (rule.IdentityReference.Value, rule.AccessControlType, rule.FileSystemRights)).OrderBy(rule => rule.Value);
        Assert.Equal([("S-1-5-18", AccessControlType.Allow, FileSystemRights.FullControl),
            ("S-1-5-32-544", AccessControlType.Allow, FileSystemRights.FullControl)], allowed);
    }

    // The real pipe with both real ends. Mutants: send the lock before the state; send no state after the pairing;
    // let the wrong PIN through; let a question wait for the next connection.
    [Fact]
    public async Task ATrayPairsAndChecksThePinOverTheRealPipe()
    {
        using var gate = TrayPipeTestGate.Acquire();
        var store = new LocalRuleStore(NullLogger<LocalRuleStore>.Instance, Path.Combine(_dir, "rules.db"), Path.Combine(_dir, "status.json"));
        using var process = Process.GetCurrentProcess();
        var link = new ServiceLink(pairingFileExists: false);
        var actions = new TrayUserActions(link, NullLogger<TrayUserActions>.Instance);
        var shown = new TaskCompletionSource<string>(TaskCreationOptions.RunContinuationsAsynchronously);
        actions.ShowOverlay = (title, _) => shown.TrySetResult(title);
        actions.HideOverlay = () => { };
        var pairing = Service((_, _, _, onWaiting, _) => { onWaiting(); return Task.FromResult<AgentConfig?>(Config()); });
        var limit = TimeSpan.FromSeconds(15);
        try
        {
            using var client = new TrayPipeClientWorker(new TrayPipeClient(new AcceptingVerifier()), actions,
                NullLogger<TrayPipeClientWorker>.Instance, link: link);
            Assert.Equal(PinAnswer.NoAnswer, await link.CheckPinAsync(Pin));
            await client.StartAsync(CancellationToken.None);
            var restrictions = new DesktopRestrictionState();
            var server = Server(restrictions, pairing, store, process);
            await server.StartAsync(CancellationToken.None);

            await link.Known.WaitAsync(limit);
            Assert.False(link.SaysPaired.IsCompleted);
            var waiting = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
            var answer = await link.PairAsync("123456", Pin, administrator: false, () => waiting.TrySetResult()).WaitAsync(limit);
            Assert.Equal(PairingStatus.paired, answer.Status);
            await waiting.Task.WaitAsync(limit);
            await link.SaysPaired.WaitAsync(limit);
            Assert.True(link.PinSet);
            Assert.Equal(PinAnswer.Wrong, await link.CheckPinAsync("4822"));
            Assert.Equal(PinAnswer.Right, await link.CheckPinAsync(Pin));
            Assert.Equal(PinAnswer.Right, await link.CheckPinAsync("٤٨٢١"));

            await server.StopAsync(CancellationToken.None);
            server.Dispose();
            var watch = Stopwatch.StartNew();
            while (await link.CheckPinAsync(Pin, TimeSpan.FromSeconds(1)) != PinAnswer.NoAnswer) Assert.True(watch.Elapsed < limit);
            Assert.True(link.PinSet); // a lock still arms while the service is away

            // A new service that still has a lock to show, and a tray that has just started and knows nothing.
            restrictions.ObserveDevice(new TrayMessage(TrayMessageKind.@lock), DateTime.UtcNow);
            await client.StopAsync(CancellationToken.None);
            var newLink = new ServiceLink(pairingFileExists: true);
            var newActions = new TrayUserActions(newLink, NullLogger<TrayUserActions>.Instance);
            newActions.ShowOverlay = (title, _) => shown.TrySetResult(title);
            newActions.HideOverlay = () => { };
            using var newClient = new TrayPipeClientWorker(new TrayPipeClient(new AcceptingVerifier()), newActions,
                NullLogger<TrayPipeClientWorker>.Instance, link: newLink);
            using var newServer = Server(restrictions, pairing, store, process);
            await newServer.StartAsync(CancellationToken.None);
            await newClient.StartAsync(CancellationToken.None);
            Assert.Equal(AgentStrings.OverlayLockedTitle(), await shown.Task.WaitAsync(limit));
            await newClient.StopAsync(CancellationToken.None);
            await newServer.StopAsync(CancellationToken.None);
        }
        finally
        {
            store.Dispose();
        }
    }

    // The parent locks while the paired part is still starting. Mutant: tell the trays only when it has started.
    [Fact]
    public async Task ALockDuringTheStartAfterThePairingIsShown()
    {
        using var gate = TrayPipeTestGate.Acquire();
        var store = new LocalRuleStore(NullLogger<LocalRuleStore>.Instance, Path.Combine(_dir, "rules.db"), Path.Combine(_dir, "status.json"));
        using var process = Process.GetCurrentProcess();
        var link = new ServiceLink(pairingFileExists: false);
        var shown = new TaskCompletionSource<string>(TaskCreationOptions.RunContinuationsAsynchronously);
        var actions = new TrayUserActions(link, NullLogger<TrayUserActions>.Instance) { ShowOverlay = (title, _) => shown.TrySetResult(title), HideOverlay = () => { } };
        var started = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
        var limit = TimeSpan.FromSeconds(15);
        TrayServerWorker? server = null;
        var pairing = new ServicePairing(_dir, false, async (_, _) =>
        {
            await server!.SendAsync(new TrayMessage(TrayMessageKind.@lock));
            await started.Task;
        }, Tries(), NullLogger.Instance, (_, _, _, _, _) => Task.FromResult<AgentConfig?>(Config()));
        try
        {
            using var client = new TrayPipeClientWorker(new TrayPipeClient(new AcceptingVerifier()), actions,
                NullLogger<TrayPipeClientWorker>.Instance, link: link);
            using (server = Server(new DesktopRestrictionState(), pairing, store, process))
            {
                await client.StartAsync(CancellationToken.None);
                await server.StartAsync(CancellationToken.None);
                await link.Known.WaitAsync(limit);
                Assert.False(link.PinSet);
                var answer = link.PairAsync("123456", Pin, administrator: false, () => { });
                Assert.Equal(AgentStrings.OverlayLockedTitle(), await shown.Task.WaitAsync(limit));
                Assert.False(answer.IsCompleted);
                started.SetResult();
                Assert.Equal(PairingStatus.paired, (await answer.WaitAsync(limit)).Status);
                await client.StopAsync(CancellationToken.None);
                await server.StopAsync(CancellationToken.None);
            }
        }
        finally
        {
            started.TrySetResult();
            store.Dispose();
        }
    }

    // An error that nobody expects, after "waiting", over the real pipe. Mutants: only write it down; write it down first;
    // answer without the number of the question.
    [Fact]
    public async Task AWindowThatWaitsGetsItsAnswerAlsoAfterAnUnexpectedError()
    {
        using var gate = TrayPipeTestGate.Acquire();
        var store = new LocalRuleStore(NullLogger<LocalRuleStore>.Instance, Path.Combine(_dir, "rules.db"), Path.Combine(_dir, "status.json"));
        using var process = Process.GetCurrentProcess();
        var link = new ServiceLink(pairingFileExists: false);
        var tries = 0;
        // Each log entry throws, so PairAsync ends with an exception instead of its answer.
        var pairing = new ServicePairing(_dir, false, (_, _) => Task.CompletedTask, Tries(), new ThrowingLog<ServicePairing>(),
            (_, _, _, onWaiting, _) =>
            {
                onWaiting();
                return ++tries == 1 ? throw new HttpRequestException("no network") : Task.FromResult<AgentConfig?>(Config());
            });
        await Assert.ThrowsAsync<IOException>(() => pairing.PairAsync(1, "123456", Pin, false, () => { }, CancellationToken.None));
        tries = 0;
        var limit = TimeSpan.FromSeconds(15);
        try
        {
            using var client = new TrayPipeClientWorker(new TrayPipeClient(new AcceptingVerifier()),
                new TrayUserActions(link, NullLogger<TrayUserActions>.Instance), NullLogger<TrayPipeClientWorker>.Instance, link: link);
            using var server = Server(new DesktopRestrictionState(), pairing, store, process, new ThrowingLog<TrayServerWorker>());
            await client.StartAsync(CancellationToken.None);
            await server.StartAsync(CancellationToken.None);
            await link.Known.WaitAsync(limit);
            var waited = 0;
            var answer = await link.PairAsync("123456", Pin, administrator: false, () => waited++).WaitAsync(limit);
            Assert.Equal(new PairingAnswer(PairingStatus.failed), answer);
            Assert.Equal(1, waited);
            // The turn is free again, and the first answer doesn't end the second question.
            Assert.Equal(PairingStatus.paired, (await link.PairAsync("123456", Pin, administrator: false, () => { }).WaitAsync(limit)).Status);
            await client.StopAsync(CancellationToken.None);
            await server.StopAsync(CancellationToken.None);
        }
        finally
        {
            store.Dispose();
        }
    }

    /// <summary>As Windows' event log at a moment when it refuses an entry. Only warnings and errors.</summary>
    private sealed class ThrowingLog<T> : ILogger<T>
    {
        public IDisposable? BeginScope<TState>(TState state) where TState : notnull => null;
        public bool IsEnabled(LogLevel logLevel) => true;

        public void Log<TState>(LogLevel logLevel, EventId eventId, TState state, Exception? exception,
            Func<TState, Exception?, string> formatter)
        {
            if (logLevel >= LogLevel.Error || (logLevel == LogLevel.Warning && typeof(T) == typeof(ServicePairing)))
                throw new IOException("Cannot open the log");
        }
    }

    private static TrayServerWorker Server(DesktopRestrictionState restrictions, ServicePairing pairing, LocalRuleStore store, Process process,
        ILogger<TrayServerWorker>? log = null, bool administrator = false, IDesktopSessionFallback? fallback = null)
    {
        var config = new AgentConfig { ApiBase = "https://unit.test" };
        return new TrayServerWorker(
            new FakeSessions(process.SessionId, WindowsIdentity.GetCurrent().User!.Value), new RealServerFactory(),
            log ?? NullLogger<TrayServerWorker>.Instance, new ForegroundActivityAccumulator(store),
            new ApiClient(new HttpClient(new SuccessHandler()) { BaseAddress = new Uri(config.ApiBase!) }, config), config,
            new TrayServerEvents { Pairing = pairing }, new FakeRegistry(process.Id), restrictions, fallback ?? new FakeFallback(), store: store,
            isAdministrator: _ => administrator);
    }

    private sealed class RealServerFactory : ITrayServerFactory
    {
        public ITrayServer Create(int sessionId, string userSid, int expectedPid) =>
            new TrayPipeServer(sessionId, userSid, expectedPid, expectedImagePath: Environment.ProcessPath);
    }

    private sealed class FakeSessions(int sessionId, string sid) : IInteractiveSessionSource
    {
        public IReadOnlyList<InteractiveSession> List() => [new InteractiveSession(sessionId, sid, true)];
    }

    private sealed class FakeRegistry(int pid) : ITrayProcessRegistry
    {
        public int? ProcessIdForSession(int sessionId) => pid;
    }

    private sealed class FakeFallback : IDesktopSessionFallback
    {
        public Task LockWorkstation(int sessionId) => Task.CompletedTask;
    }

    private sealed class AcceptingVerifier : IServiceIdentityVerifier
    {
        public bool Verify(PipeStream stream) => true;
    }

    private sealed class SuccessHandler : HttpMessageHandler
    {
        protected override Task<HttpResponseMessage> SendAsync(HttpRequestMessage request, CancellationToken cancellationToken) =>
            Task.FromResult(new HttpResponseMessage(HttpStatusCode.Created));
    }
}
