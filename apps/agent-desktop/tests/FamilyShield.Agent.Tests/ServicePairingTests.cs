using System.Diagnostics;
using System.IO.Pipes;
using System.Net;
using System.Security.AccessControl;
using System.Security.Principal;
using FamilyShield.Agent.Services;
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

    private static (bool Paired, bool PinSet) Said(TrayMessage state)
    {
        var said = TrayMessages.Read<TrayMessages.StatePayload>(state);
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
        Assert.Equal("""{"paired":true,"pinSet":true}""", Service().State().Payload!.Value.GetRawText());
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
        // Written again over the old file.
        Assert.True(Config("7391").Save(_dir, (temp, path) => File.Move(temp, path, overwrite: true), protect: true));
        AssertProtected();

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

    private void AssertProtected()
    {
        var security = new FileInfo(FilePath).GetAccessControl();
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
        var config = new AgentConfig { ApiBase = "https://unit.test" };
        var link = new ServiceLink(pairingFileExists: false);
        var actions = new TrayUserActions(link, store, NullLogger<TrayUserActions>.Instance);
        var shown = new TaskCompletionSource<string>(TaskCreationOptions.RunContinuationsAsynchronously);
        actions.ShowOverlay = (title, _) => shown.TrySetResult(title);
        var pairing = Service((_, _, _, onWaiting, _) => { onWaiting(); return Task.FromResult<AgentConfig?>(Config()); });
        var limit = TimeSpan.FromSeconds(15);
        try
        {
            using var client = new TrayPipeClientWorker(new TrayPipeClient(new AcceptingVerifier()), actions,
                NullLogger<TrayPipeClientWorker>.Instance, link: link);
            Assert.Equal(PinAnswer.NoAnswer, await link.CheckPinAsync(Pin));
            await client.StartAsync(CancellationToken.None);
            var restrictions = new DesktopRestrictionState();
            var server = Server(restrictions);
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
            var newActions = new TrayUserActions(newLink, store, NullLogger<TrayUserActions>.Instance);
            newActions.ShowOverlay = (title, _) => shown.TrySetResult(title);
            using var newClient = new TrayPipeClientWorker(new TrayPipeClient(new AcceptingVerifier()), newActions,
                NullLogger<TrayPipeClientWorker>.Instance, link: newLink);
            using var newServer = Server(restrictions);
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

        TrayServerWorker Server(DesktopRestrictionState restrictions) => new(
            new FakeSessions(process.SessionId, WindowsIdentity.GetCurrent().User!.Value), new RealServerFactory(),
            NullLogger<TrayServerWorker>.Instance, new ForegroundActivityAccumulator(store),
            new ApiClient(new HttpClient(new SuccessHandler()) { BaseAddress = new Uri(config.ApiBase!) }, config), config,
            new TrayServerEvents { Pairing = pairing }, new FakeRegistry(process.Id), restrictions, new FakeFallback());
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
