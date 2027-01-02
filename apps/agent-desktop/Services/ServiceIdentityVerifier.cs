using System.IO.Pipes;

namespace FamilyShield.Agent.Services;

public sealed record ServerIdentity(int SessionId, string? UserSid, int ProcessId, string? ImagePath);

public interface IServerIdentitySource
{
    ServerIdentity Read(PipeStream stream);
}

public interface IServiceIdentityVerifier
{
    bool Verify(PipeStream stream);

    /// <summary>What the last refusal went by, for the log.</summary>
    string Seen => "";
}

internal sealed class WindowsServerIdentitySource : IServerIdentitySource
{
    public ServerIdentity Read(PipeStream stream)
    {
        var sessionId = TrayClientIdentity.ServerSessionId(stream);
        var serverPid = TrayClientIdentity.ServerProcessId(stream);
        var userSid = ProcessIdentityQuery.TryReadProcessUserSid(serverPid)
            ?? ProcessIdentityQuery.TryReadPipeOwnerSid(stream);
        var imagePath = ProcessIdentityQuery.TryReadImagePath(serverPid);
        return new ServerIdentity(sessionId, userSid, serverPid, imagePath);
    }
}

/// <summary>
/// Verifies that the connected tray-pipe server is the installed <c>OSRA.Service.exe</c> running as
/// <c>NT AUTHORITY\SYSTEM</c> (<c>S-1-5-18</c>) in Session 0 (#1115). Fails closed on any missing
/// claim or Win32 error so no other Session 0 process can impersonate the service to the tray.
/// </summary>
public sealed class WindowsServiceIdentityVerifier : IServiceIdentityVerifier
{
    public const string SystemSid = "S-1-5-18";

    private readonly IServerIdentitySource _source;
    private readonly string _expectedServiceImagePath;

    public WindowsServiceIdentityVerifier(IServerIdentitySource? source = null, string? expectedServiceImagePath = null)
    {
        _source = source ?? new WindowsServerIdentitySource();
        _expectedServiceImagePath = Path.GetFullPath(
            expectedServiceImagePath ?? Path.Combine(AppContext.BaseDirectory, "OSRA.Service.exe"));
    }

    public string Seen { get; private set; } = "";

    public bool Verify(PipeStream stream)
    {
        try
        {
            var identity = _source.Read(stream);
            Seen = Describe(identity);
            return IsExpectedService(identity);
        }
        catch (Exception ex)
        {
            Seen = $"{ex.GetType().Name} {ex.HResult:X8}";
            return false;
        }
    }

    /// <summary>In words that name no person: another program's account and path can hold somebody's name.</summary>
    internal string Describe(ServerIdentity identity)
    {
        var account = identity.UserSid switch
        {
            null => "not readable",
            SystemSid => "SYSTEM",
            "S-1-5-32-544" => "Administrators",
            _ => "another account",
        };
        var ours = Path.GetDirectoryName(_expectedServiceImagePath)!.TrimEnd('\\') + '\\';
        var program = identity.ImagePath switch
        {
            null => "not readable",
            var path when !path.StartsWith(ours, StringComparison.OrdinalIgnoreCase) || path.Contains("..") => "another program",
            var path when path.IndexOf('\\', ours.Length) >= 0 => "a program in a folder below OSRA's",
            var path => path,
        };
        return $"session {identity.SessionId}, account {account}, program {program}";
    }

    internal bool IsExpectedService(ServerIdentity identity)
    {
        if (identity.SessionId != 0) return false;
        if (!string.Equals(identity.UserSid, SystemSid, StringComparison.Ordinal)) return false;
        if (string.IsNullOrWhiteSpace(identity.ImagePath)) return false;
        try
        {
            return string.Equals(
                Path.GetFullPath(identity.ImagePath),
                _expectedServiceImagePath,
                StringComparison.OrdinalIgnoreCase);
        }
        catch (Exception)
        {
            return false;
        }
    }
}
