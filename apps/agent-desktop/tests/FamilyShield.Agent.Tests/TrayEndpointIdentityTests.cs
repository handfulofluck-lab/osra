using System.Diagnostics;
using System.IO.Pipes;
using System.Security.AccessControl;
using System.Security.Principal;
using FamilyShield.Agent.Services;
using Microsoft.Extensions.Logging.Abstractions;
using OSRA.Service;
using Xunit;

namespace FamilyShield.Agent.Tests;

public sealed class TrayEndpointIdentityTests
{
    [Fact]
    public void ClientMustBeTheLaunchedPidAndCoLocatedImage()
    {
        const string image = @"C:\agent\OSRA.exe";
        var verifier = new TrayClientIdentity(new FakeIdentitySource(
            new ClientIdentity(7, "user", 42, image)));

        Assert.Null(Record.Exception(() => verifier.Verify(42, 7, "user", 42, image)));
        Assert.Throws<UnauthorizedAccessException>(() => verifier.Verify(42, 7, "user", 41, image));
        Assert.Throws<UnauthorizedAccessException>(() => verifier.Verify(42, 7, "user", 42, @"C:\agent\other.exe"));
        Assert.Throws<UnauthorizedAccessException>(() => verifier.Verify(42, 7, "other", 42, image));
        Assert.Throws<UnauthorizedAccessException>(() => verifier.Verify(42, 8, "user", 42, image));
    }

    [Fact]
    public async Task ClientRefusesANonSystemServerBeforeHello()
    {
        var session = checked(Process.GetCurrentProcess().Id + 10000);
        await using var server = new NamedPipeServerStream(
            TrayPipeName.ForSession(session), PipeDirection.InOut, 1,
            PipeTransmissionMode.Byte, PipeOptions.Asynchronous);
        var connecting = server.WaitForConnectionAsync();
        var verifier = new FakeServiceIdentityVerifier(false);
        await using var client = new TrayPipeClient(verifier);

        await Assert.ThrowsAsync<UnauthorizedAccessException>(() =>
            client.ConnectAsync(session, CancellationToken.None).WaitAsync(TimeSpan.FromSeconds(5)));
        await connecting.WaitAsync(TimeSpan.FromSeconds(5));
        Assert.Equal(Process.GetCurrentProcess().Id, verifier.ServerPid);
    }

    [Fact]
    public void NetworkIsExplicitlyDenied()
    {
        var rules = TrayPipeSecurity.ForSessionUser("S-1-5-21-1234")
            .GetAccessRules(true, false, typeof(SecurityIdentifier)).Cast<PipeAccessRule>().ToArray();

        var network = Assert.Single(rules, rule => rule.IdentityReference.Value == "S-1-5-2");
        Assert.Equal(AccessControlType.Deny, network.AccessControlType);
        Assert.True(network.PipeAccessRights.HasFlag(PipeAccessRights.ReadWrite));
    }

    [Fact]
    public void TokenSidNotAccountNameControlsTheAcl()
    {
        const string tokenSid = "S-1-5-21-1111111111";
        var source = new WtsInteractiveSessionSource(
            () => [new InteractiveSession(7, "name-that-maps-to-another-user", true)],
            _ => tokenSid);

        var session = Assert.Single(source.List());
        var rules = TrayPipeSecurity.ForSessionUser(session.UserSid)
            .GetAccessRules(true, false, typeof(SecurityIdentifier)).Cast<PipeAccessRule>().ToArray();

        Assert.Equal(tokenSid, session.UserSid);
        Assert.Contains(rules, rule => rule.IdentityReference.Value == tokenSid && rule.AccessControlType == AccessControlType.Allow);
        Assert.DoesNotContain(rules, rule => rule.IdentityReference.Value == "S-1-5-21-other-user");
    }

    [Fact]
    public void WorkerPassesTheLaunchedPidToThePipeFactory()
    {
        var directory = Path.Combine(Path.GetTempPath(), "osra-endpoint-tests", Guid.NewGuid().ToString("N"));
        Directory.CreateDirectory(directory);
        var store = new LocalRuleStore(NullLogger<LocalRuleStore>.Instance,
            Path.Combine(directory, "rules.db"), Path.Combine(directory, "status.json"));
        try
        {
            var factory = new FakeServerFactory();
            using var worker = new TrayServerWorker(
                new FakeSessions([new InteractiveSession(7, "user", true)]), factory,
                NullLogger<TrayServerWorker>.Instance, new ForegroundActivityAccumulator(store),
                new ApiClient(new HttpClient(), new AgentConfig()), new AgentConfig(), new TrayServerEvents(),
                new FakeProcessRegistry(42));

            worker.Synchronize();

            Assert.Equal([42], factory.ExpectedPids);
        }
        finally
        {
            store.Dispose();
            try { Directory.Delete(directory, recursive: true); } catch (Exception) { }
        }
    }

    [Fact]
    public async Task ServiceCheckUsesSessionZeroWithoutOpeningTheProcess()
    {
        var session = checked(Process.GetCurrentProcess().Id + 11000);
        await using var server = new NamedPipeServerStream(
            TrayPipeName.ForSession(session), PipeDirection.InOut, 1,
            PipeTransmissionMode.Byte, PipeOptions.Asynchronous);
        var connecting = server.WaitForConnectionAsync();
        await using var client = new NamedPipeClientStream(
            ".", TrayPipeName.ForSession(session), PipeDirection.InOut, PipeOptions.Asynchronous);
        await client.ConnectAsync(5000, CancellationToken.None);
        await connecting;
        var verifier = new WindowsServiceIdentityVerifier();

        Assert.False(verifier.Verify(client));
    }

    [Fact]
    public void ServiceIdentityRequiresSessionZeroSystemSidAndInstalledServiceImage()
    {
        const string expectedImage = @"C:\Program Files\OSRA\OSRA.Service.exe";
        var verifier = new WindowsServiceIdentityVerifier(expectedServiceImagePath: expectedImage);

        Assert.True(verifier.IsExpectedService(new ServerIdentity(0, "S-1-5-18", 400, expectedImage)));
        Assert.True(verifier.IsExpectedService(new ServerIdentity(0, "S-1-5-18", 400, @"c:\program files\osra\osra.service.exe")));

        // Wrong session id
        Assert.False(verifier.IsExpectedService(new ServerIdentity(1, "S-1-5-18", 400, expectedImage)));
        // Non-SYSTEM token in session 0 (e.g., LocalService or NetworkService)
        Assert.False(verifier.IsExpectedService(new ServerIdentity(0, "S-1-5-19", 400, expectedImage)));
        Assert.False(verifier.IsExpectedService(new ServerIdentity(0, null, 400, expectedImage)));
        // Different image running as SYSTEM in session 0
        Assert.False(verifier.IsExpectedService(new ServerIdentity(0, "S-1-5-18", 400, @"C:\Windows\System32\svchost.exe")));
        Assert.False(verifier.IsExpectedService(new ServerIdentity(0, "S-1-5-18", 400, @"C:\Temp\OSRA.Service.exe")));
        Assert.False(verifier.IsExpectedService(new ServerIdentity(0, "S-1-5-18", 400, null)));
    }

    [Fact]
    public void ServiceIdentityVerifierFailsClosedWhenIdentityReadThrows()
    {
        var verifier = new WindowsServiceIdentityVerifier(
            new ThrowingServerIdentitySource(), @"C:\Program Files\OSRA\OSRA.Service.exe");
        Assert.False(verifier.Verify(null!));
    }

    [Fact]
    public void NtDevicePathTranslatesToWin32DrivePath()
    {
        var map = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase)
        {
            [@"\Device\HarddiskVolume3"] = "C:",
        };
        var translated = ProcessIdentityQuery.TranslateNtDevicePathToWin32(
            @"\Device\HarddiskVolume3\Program Files\OSRA\OSRA.Service.exe", map);
        Assert.Equal(@"C:\Program Files\OSRA\OSRA.Service.exe", translated);
        Assert.Null(ProcessIdentityQuery.TranslateNtDevicePathToWin32(@"\Device\HarddiskVolume9\other.exe", map));
    }

    // Mutants: write the SID or the path as it is; write the whole path of a program in a folder below ours.
    [Theory]
    [InlineData("S-1-5-18", @"C:\Program Files\OSRA\other.exe", @"session 0, account SYSTEM, program C:\Program Files\OSRA\other.exe")]
    [InlineData("S-1-5-18", @"C:\Program Files\OSRA\somebody\other.exe", "session 0, account SYSTEM, program a program in a folder below OSRA's")]
    [InlineData("S-1-5-32-544", null, "session 0, account Administrators, program not readable")]
    [InlineData("S-1-5-21-1-2-3-1001", @"C:\Users\somebody\a.exe", "session 0, account another account, program another program")]
    [InlineData(null, @"C:\Program Files\OSRA\..\somebody\a.exe", "session 0, account not readable, program another program")]
    public void ARefusalNamesNobody(string? sid, string? path, string words)
    {
        var verifier = new WindowsServiceIdentityVerifier(expectedServiceImagePath: @"C:\Program Files\OSRA\OSRA.Service.exe");
        Assert.Equal(words, verifier.Describe(new ServerIdentity(0, sid, 1, path)));
    }

    // Where Windows refuses the list of letters, the drive is still found. Mutant: give no device for a root folder.
    [Fact]
    public void ADriveIsFoundByItsRootFolderToo()
    {
        var root = Path.GetPathRoot(Environment.SystemDirectory)!;
        var device = ProcessIdentityQuery.DeviceOfRoot(root);
        Assert.StartsWith(@"\Device\", device);
        Assert.True(ProcessIdentityQuery.IsFixed(root));
        Assert.False(ProcessIdentityQuery.IsFixed(@"1:\"));
        // The same answer as Windows' own list gives, which this test may read.
        Assert.Equal(Path.Combine(root, "a.exe"), ProcessIdentityQuery.TranslateNtDevicePathToWin32(device + @"\a.exe"), ignoreCase: true);
        Assert.Null(ProcessIdentityQuery.DeviceOfRoot(@"\\?\Volume{00000000-0000-0000-0000-000000000000}\"));
    }

    [Fact]
    public async Task OnlyTheFirstServerCanOwnTheSessionPipeName()
    {
        var session = checked(Process.GetCurrentProcess().Id + 20000);
        var sid = WindowsIdentity.GetCurrent().User!.Value;
        var pid = Process.GetCurrentProcess().Id;
        var image = Process.GetCurrentProcess().MainModule!.FileName;
        await using var first = new TrayPipeServer(session, sid, pid, expectedImagePath: image);
        TrayPipeServer? duplicate = null;

        var failure = Record.Exception(() => duplicate = new TrayPipeServer(session, sid, pid, expectedImagePath: image));
        if (duplicate is not null) await duplicate.DisposeAsync();

        Assert.True(failure is IOException or UnauthorizedAccessException,
            $"A second pipe owner must be refused, got {failure?.GetType().FullName ?? "no exception"}.");
    }

    private sealed class FakeIdentitySource(ClientIdentity identity) : IClientIdentitySource
    {
        public ClientIdentity Read(int clientPid) => identity;
    }

    private sealed class FakeServiceIdentityVerifier(bool accepted) : IServiceIdentityVerifier
    {
        public int ServerPid { get; private set; }
        public bool Verify(PipeStream stream)
        {
            ServerPid = TrayClientIdentity.ServerProcessId(stream);
            return accepted;
        }
    }

    private sealed class FakeProcessRegistry(int pid) : ITrayProcessRegistry
    {
        public int? ProcessIdForSession(int sessionId) => pid;
    }

    private sealed class FakeSessions(IReadOnlyList<InteractiveSession> sessions) : IInteractiveSessionSource
    {
        public IReadOnlyList<InteractiveSession> List() => sessions;
    }

    private sealed class FakeServerFactory : ITrayServerFactory
    {
        public List<int> ExpectedPids { get; } = [];

        public ITrayServer Create(int sessionId, string userSid, int expectedPid)
        {
            ExpectedPids.Add(expectedPid);
            return new FakeServer(sessionId, userSid);
        }
    }

    private sealed class ThrowingServerIdentitySource : IServerIdentitySource
    {
        public ServerIdentity Read(PipeStream stream) => throw new UnauthorizedAccessException("Access denied.");
    }

    private sealed class FakeServer(int sessionId, string userSid) : ITrayServer
    {
        public Task<TrayPipeConnection> AcceptAsync(CancellationToken cancellationToken = default) =>
            Task.FromResult(new TrayPipeConnection(new MemoryStream(), sessionId, userSid));
        public ValueTask DisposeAsync() => ValueTask.CompletedTask;
    }
}
