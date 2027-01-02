using System.IO.Pipes;
using System.Security.AccessControl;
using System.Security.Principal;

namespace FamilyShield.Agent.Services;

public interface ITrayServer : IAsyncDisposable
{
    Task<TrayPipeConnection> AcceptAsync(CancellationToken cancellationToken = default);
}

public sealed class TrayPipeConnection : IAsyncDisposable
{
    internal TrayPipeConnection(Stream stream, int sessionId, string userSid)
    {
        Stream = stream;
        SessionId = sessionId;
        UserSid = userSid;
    }

    public Stream Stream { get; }
    public int SessionId { get; }
    public string UserSid { get; }

    public async ValueTask DisposeAsync() => await Stream.DisposeAsync();
}

public sealed class TrayPipeServer : ITrayServer
{
    private readonly NamedPipeServerStream _stream;
    private readonly TrayClientIdentity _identity;
    private readonly int _sessionId;
    private readonly string _userSid;
    private readonly int _expectedPid;
    private readonly string _expectedImagePath;
    private bool _accepted;

    public TrayPipeServer(int sessionId, string userSid, int expectedPid,
        IClientIdentitySource? identity = null, string? expectedImagePath = null)
    {
        _sessionId = sessionId;
        _userSid = userSid;
        _expectedPid = expectedPid;
        _expectedImagePath = expectedImagePath ?? Path.GetFullPath(Path.Combine(AppContext.BaseDirectory, "OSRA.exe"));
        _identity = new TrayClientIdentity(identity);
        _stream = NamedPipeServerStreamAcl.Create(
            TrayPipeName.ForSession(sessionId), PipeDirection.InOut, 1, PipeTransmissionMode.Byte,
            PipeOptions.Asynchronous | PipeOptions.FirstPipeInstance, inBufferSize: 0, outBufferSize: 0,
            TrayPipeSecurity.ForSessionUser(userSid));
    }

    public async Task<TrayPipeConnection> AcceptAsync(CancellationToken cancellationToken = default)
    {
        try
        {
            await _stream.WaitForConnectionAsync(cancellationToken);
            var clientPid = TrayClientIdentity.ClientProcessId(_stream);
            _identity.Verify(clientPid, _sessionId, _userSid, _expectedPid, _expectedImagePath);
            var hello = await TrayProtocol.ReadAsync(_stream, TrayDirection.ToService, cancellationToken: cancellationToken);
            if (hello.Kind != TrayMessageKind.hello) throw new InvalidDataException("The first tray message must be hello.");
            _accepted = true;
            return new TrayPipeConnection(_stream, _sessionId, _userSid);
        }
        catch
        {
            if (_stream.IsConnected) _stream.Disconnect();
            throw;
        }
    }

    public async ValueTask DisposeAsync()
    {
        if (!_accepted) await _stream.DisposeAsync();
    }
}

internal static class TrayPipeSecurity
{
    /// <param name="asSystem">Whether the service's own account makes the pipe. Nobody else may name SYSTEM as the owner.</param>
    public static PipeSecurity ForSessionUser(string userSid, bool? asSystem = null)
    {
        var security = new PipeSecurity();
        // Without this, what SYSTEM makes belongs to the administrators. A tray without administrator rights can't open the
        // service's process, so the owner is all it has to recognise the service by (ServiceIdentityVerifier).
        if (asSystem ?? WindowsIdentity.GetCurrent().IsSystem) security.SetOwner(new SecurityIdentifier(WindowsServiceIdentityVerifier.SystemSid));
        security.SetAccessRule(new PipeAccessRule(
            new SecurityIdentifier("S-1-5-18"), PipeAccessRights.FullControl, AccessControlType.Allow));
        security.SetAccessRule(new PipeAccessRule(
            new SecurityIdentifier(userSid), PipeAccessRights.ReadWrite, AccessControlType.Allow));
        security.AddAccessRule(new PipeAccessRule(
            new SecurityIdentifier("S-1-5-2"), PipeAccessRights.ReadWrite, AccessControlType.Deny));
        return security;
    }
}
