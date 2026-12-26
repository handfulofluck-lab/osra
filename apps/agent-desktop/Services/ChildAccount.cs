using System.Security.AccessControl;
using System.Security.Principal;

namespace FamilyShield.Agent.Services;

/// <summary>The account the administrator report speaks about (osra-security#241).</summary>
public interface IChildAccountSource
{
    /// <summary>The child's account SID, or nil while no account has been named.</summary>
    string? ChildSid { get; }

    /// <summary>Records the child's account SID (nil clears it). False when the SID is malformed or cannot be saved.</summary>
    bool Remember(string? sid);

    /// <summary>
    /// Holds the choice a sign-in session sent on the tray pipe, in memory only, until a pairing completes
    /// (osra-security#241). A malformed SID is ignored.
    /// </summary>
    void Stage(int sessionId, string sid);

    /// <summary>
    /// Called when a pairing completes in <paramref name="sessionId"/>: the previous pairing's choice is removed
    /// first, then the choice staged from that same session (if any) becomes the named account. A choice staged
    /// from another session is dropped and never counts. False when the new state could not be saved.
    /// </summary>
    bool AdoptForPairing(int sessionId);
}

/// <summary>
/// Protected service state holding the child's Windows account SID: %ProgramData%\OSRA\child-account.json, SYSTEM and
/// Administrators only. Nil until a child's account is named (osra-security#241, point 3); the capabilities store then
/// uses the service's own read of the reporting session's account instead of a tray's word.
/// </summary>
public sealed class FileChildAccountSource : IChildAccountSource
{
    private const string SystemSid = "S-1-5-18";
    private const string AdministratorsSid = "S-1-5-32-544";

    private readonly string _path;
    private readonly Func<DirectoryInfo, bool>? _directoryIsTrusted;
    private readonly Action<DirectoryInfo> _protect;
    private readonly Func<FileSecurity?> _fileSecurity;

    public FileChildAccountSource(string? path = null, Func<DirectoryInfo, bool>? directoryIsTrusted = null,
        Action<DirectoryInfo>? protect = null, Func<FileSecurity?>? fileSecurity = null)
    {
        _path = path ?? Path.Combine(
            Environment.GetFolderPath(Environment.SpecialFolder.CommonApplicationData), "OSRA", "child-account.json");
        _directoryIsTrusted = directoryIsTrusted;
        _protect = protect ?? (d => d.SetAccessControl(ProtectedDirectory()));
        _fileSecurity = fileSecurity ?? FileDesktopRestrictionStore.ProtectedFile;
        _childSid = Read();
    }

    private readonly object _gate = new();
    private (int SessionId, string Sid)? _staged;
    private string? _childSid;

    public string? ChildSid
    {
        get { lock (_gate) return _childSid; }
    }

    /// <summary>Records the child's account SID (nil clears it). False when the SID is malformed or cannot be saved.</summary>
    public bool Remember(string? sid)
    {
        if (sid is not null && !IsValidSid(sid)) return false;
        lock (_gate) return Write(sid);
    }

    public void Stage(int sessionId, string sid)
    {
        if (sessionId <= 0 || string.IsNullOrWhiteSpace(sid) || !IsValidSid(sid)) return;
        lock (_gate) _staged = (sessionId, sid);
    }

    public bool AdoptForPairing(int sessionId)
    {
        lock (_gate)
        {
            var adopted = _staged is { } staged && staged.SessionId == sessionId ? staged.Sid : null;
            _staged = null;
            // The choice belongs to one pairing: the previous pairing's account is removed first, and this
            // pairing names an account only when its own sign-in session sent one.
            return Write(adopted);
        }
    }

    private bool Write(string? sid)
    {
        try
        {
            if (sid is null)
            {
                if (File.Exists(_path)) File.Delete(_path);
            }
            else
            {
                SecureDirectory();
                var temporary = _path + ".tmp";
                File.Delete(temporary);
                var security = _fileSecurity();
                using (var stream = security is null
                           ? new FileStream(temporary, FileMode.CreateNew, FileAccess.Write, FileShare.Read, 4096, FileOptions.SequentialScan)
                           : new FileInfo(temporary).Create(FileMode.CreateNew, FileSystemRights.FullControl, FileShare.Read, 4096,
                               FileOptions.SequentialScan, security))
                using (var writer = new StreamWriter(stream))
                {
                    writer.Write(sid);
                    writer.Flush();
                    stream.Flush(flushToDisk: true);
                }
                if (File.Exists(_path)) File.Replace(temporary, _path, destinationBackupFileName: null);
                else File.Move(temporary, _path);
            }
            _childSid = sid;
            return true;
        }
        catch (Exception ex) when (ex is IOException or SystemException or UnauthorizedAccessException)
        {
            // A save that fails never leaves an old account named in this run of the service (osra-security#241).
            _childSid = null;
            return false;
        }
    }

    private string? Read()
    {
        try
        {
            if (!File.Exists(_path)) return null;
            var sid = File.ReadAllText(_path).Trim();
            return IsValidSid(sid) ? sid : null;
        }
        catch (Exception ex) when (ex is IOException or SystemException or UnauthorizedAccessException)
        {
            return null;
        }
    }

    private static bool IsValidSid(string sid)
    {
        try
        {
            _ = new SecurityIdentifier(sid);
            return true;
        }
        catch (Exception ex) when (ex is ArgumentException or SystemException)
        {
            return false;
        }
    }

    private DirectoryInfo SecureDirectory()
    {
        var directory = new DirectoryInfo(Path.GetDirectoryName(_path)!);
        if (!directory.Exists) System.IO.Directory.CreateDirectory(directory.FullName);
        directory.Refresh();
        if (directory.Attributes.HasFlag(FileAttributes.ReparsePoint))
            throw new UnauthorizedAccessException("The child-account directory must not be a reparse point.");
        if (_directoryIsTrusted is not null)
        {
            if (!_directoryIsTrusted(directory)) throw new UnauthorizedAccessException("The child-account directory is not trusted.");
        }
        else
        {
            var security = directory.GetAccessControl();
            var owner = security.GetOwner(typeof(SecurityIdentifier))?.Value;
            if (owner != SystemSid && owner != AdministratorsSid)
                throw new UnauthorizedAccessException("The child-account directory owner is not trusted.");
            foreach (var rule in security.GetAccessRules(true, false, typeof(SecurityIdentifier))
                         .Cast<FileSystemAccessRule>())
            {
                if (rule.AccessControlType == AccessControlType.Allow &&
                    rule.IdentityReference.Value != SystemSid && rule.IdentityReference.Value != AdministratorsSid &&
                    (rule.FileSystemRights & (FileSystemRights.Write | FileSystemRights.Modify | FileSystemRights.FullControl |
                        FileSystemRights.Delete | FileSystemRights.CreateFiles | FileSystemRights.CreateDirectories)) != 0)
                    throw new UnauthorizedAccessException("Another principal can write the child-account directory.");
            }
        }
        _protect(directory);
        return directory;
    }

    private static DirectorySecurity ProtectedDirectory()
    {
        var security = new DirectorySecurity();
        security.SetAccessRuleProtection(isProtected: true, preserveInheritance: false);
        security.AddAccessRule(new FileSystemAccessRule(
            new SecurityIdentifier(SystemSid), FileSystemRights.FullControl, AccessControlType.Allow));
        security.AddAccessRule(new FileSystemAccessRule(
            new SecurityIdentifier(AdministratorsSid), FileSystemRights.FullControl, AccessControlType.Allow));
        return security;
    }
}
