using System.Diagnostics;
using System.IO.Pipes;
using System.Text.Json;
using System.Security.AccessControl;
using System.Security.Principal;
using FamilyShield.Agent.Services;
using Xunit;

namespace FamilyShield.Agent.Tests;

public sealed class TrayPipeSecurityTests
{
    [Fact]
    public void AclAdmitsOnlySystemAndTheSpecifiedUser()
    {
        const string userSid = "S-1-5-21-1234";
        var security = TrayPipeSecurity.ForSessionUser(userSid);
        var rules = security.GetAccessRules(true, false, typeof(SecurityIdentifier)).Cast<PipeAccessRule>().ToArray();

        Assert.Equal(3, rules.Length);
        Assert.All(rules.Where(rule => rule.IdentityReference.Value != "S-1-5-2"),
            rule => Assert.Equal(AccessControlType.Allow, rule.AccessControlType));
        var system = Assert.Single(rules, rule => rule.IdentityReference.Value == "S-1-5-18");
        Assert.Equal(PipeAccessRights.FullControl, system.PipeAccessRights);
        var user = Assert.Single(rules, rule => rule.IdentityReference.Value == userSid);
        Assert.Equal(PipeAccessRights.ReadWrite | PipeAccessRights.Synchronize, user.PipeAccessRights);
        Assert.DoesNotContain(rules, rule => rule.IdentityReference.Value is "S-1-1-0" or "S-1-5-11");
    }

    // Mutants: no owner, which makes the administrators the owner; the signed-in person as the owner.
    [Fact]
    public void TheServiceIsTheOwnerOfItsPipe()
    {
        Assert.Equal("S-1-5-18", TrayPipeSecurity.ForSessionUser("S-1-5-21-1234", asSystem: true).GetOwner(typeof(SecurityIdentifier))?.Value);
        // Any other account may not name SYSTEM, and its pipe could not be made at all.
        Assert.Null(TrayPipeSecurity.ForSessionUser("S-1-5-21-1234", asSystem: false).GetOwner(typeof(SecurityIdentifier)));
    }

    [Fact]
    public void OsDerivedIdentityMustMatchBothSidAndSession()
    {
        var verifier = new TrayClientIdentity(new FakeIdentitySource(new ClientIdentity(7, "expected")));
        Assert.Null(Record.Exception(() => verifier.Verify(42, 7, "expected")));
        Assert.Throws<UnauthorizedAccessException>(() => verifier.Verify(42, 7, "other"));
        Assert.Throws<UnauthorizedAccessException>(() => verifier.Verify(42, 8, "expected"));
    }

    [Fact]
    public async Task FirstFrameMustBeHelloAndTheConnectionCloses()
    {
        var session = checked(Process.GetCurrentProcess().Id + 13000);
        var sid = WindowsIdentity.GetCurrent().User!.Value;
        var pid = Process.GetCurrentProcess().Id;
        var image = Process.GetCurrentProcess().MainModule!.FileName;
        await using var server = new TrayPipeServer(session, sid, pid,
            new FakeIdentitySource(new ClientIdentity(session, sid, pid, image)), image);
        var accepted = server.AcceptAsync(CancellationToken.None);
        await using var client = new NamedPipeClientStream(
            ".", TrayPipeName.ForSession(session), PipeDirection.InOut, PipeOptions.Asynchronous);
        await client.ConnectAsync(5000, CancellationToken.None);
        await TrayProtocol.WriteAsync(client, new TrayMessage(TrayMessageKind.sos), TrayDirection.ToService);

        await Assert.ThrowsAsync<InvalidDataException>(() => accepted);
        await server.DisposeAsync();
        var buffer = new byte[1];
        Assert.Equal(0, await client.ReadAsync(buffer, 0, buffer.Length, CancellationToken.None));
    }

    [Fact]
    public async Task SameUserSameSessionLoopbackUsesOsIdentityAndTypedMessages()
    {
        using var gate = TrayPipeTestGate.Acquire();
        var session = Process.GetCurrentProcess().SessionId;
        var sid = WindowsIdentity.GetCurrent().User!.Value;
        await using var server = CreateRealSessionServer(session, sid);
        var accepted = server.AcceptAsync(CancellationToken.None);
        await using var client = new TrayPipeClient(new AcceptingServiceIdentityVerifier());
        await using var clientConnection = await client.ConnectAsync(session, CancellationToken.None);
        await using var serverConnection = await accepted;

        var sample = new TrayMessage(TrayMessageKind.foreground_sample,
            JsonDocument.Parse("{\"processName\":\"demo\"}").RootElement.Clone());
        var receiving = TrayProtocol.ReadAsync(serverConnection.Stream, TrayDirection.ToService);
        await TrayProtocol.WriteAsync(clientConnection.Stream, sample, TrayDirection.ToService);
        var received = await receiving;
        Assert.Equal("demo", received.Payload!.Value.GetProperty("processName").GetString());

        var windDown = new TrayMessage(TrayMessageKind.wind_down,
            JsonDocument.Parse("{\"minutes\":15}").RootElement.Clone());
        var answering = TrayProtocol.ReadAsync(clientConnection.Stream, TrayDirection.ToTray);
        await TrayProtocol.WriteAsync(serverConnection.Stream, windDown, TrayDirection.ToTray);
        var answer = await answering;
        Assert.Equal(15, answer.Payload!.Value.GetProperty("minutes").GetInt32());
    }

    private static TrayPipeServer CreateRealSessionServer(int session, string sid)
    {
        try
        {
            return new TrayPipeServer(session, sid, Process.GetCurrentProcess().Id,
                expectedImagePath: Process.GetCurrentProcess().MainModule!.FileName);
        }
        catch (UnauthorizedAccessException ex)
        {
            var owner = "unidentified";
            try
            {
                using var client = new NamedPipeClientStream(
                    ".", TrayPipeName.ForSession(session), PipeDirection.InOut, PipeOptions.Asynchronous);
                client.Connect(500);
                var pid = TrayClientIdentity.ServerProcessId(client);
                using var process = Process.GetProcessById(pid);
                owner = $"{process.ProcessName} ({pid})";
            }
            catch (Exception)
            {
                // The creation exception is the useful evidence even if the owner exits before inspection.
            }
            throw new IOException($"The genuine session pipe is already owned by {owner}.", ex);
        }
    }

    private sealed class AcceptingServiceIdentityVerifier : IServiceIdentityVerifier
    {
        public bool Verify(PipeStream stream) => true;
    }

    private sealed class FakeIdentitySource(ClientIdentity identity) : IClientIdentitySource
    {
        public ClientIdentity Read(int clientPid) => identity;
    }
}
