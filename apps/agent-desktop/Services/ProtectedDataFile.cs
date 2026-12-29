using System.Security.AccessControl;
using System.Security.Principal;

namespace FamilyShield.Agent.Services;

/// <summary>
/// One small file in OSRA's data folder that only SYSTEM and administrators may open. It is written beside the old one and
/// then put in its place, so a power cut leaves the old or the new content, never half of it.
/// </summary>
internal sealed class ProtectedDataFile
{
    private const string SystemSid = "S-1-5-18";
    private const string AdministratorsSid = "S-1-5-32-544";
    private const FileSystemRights WriteRights = FileSystemRights.FullControl | FileSystemRights.Modify |
        FileSystemRights.Write | FileSystemRights.Delete | FileSystemRights.DeleteSubdirectoriesAndFiles |
        FileSystemRights.CreateFiles | FileSystemRights.CreateDirectories;

    private readonly string _path;
    private readonly Action<string, string>? _replace;
    private readonly Func<DirectoryInfo, bool>? _directoryIsTrusted;
    private readonly Action? _beforeTemporaryCreate;

    public ProtectedDataFile(string path, Action<string, string>? replace = null,
        Func<DirectoryInfo, bool>? directoryIsTrusted = null, Action? beforeTemporaryCreate = null)
    {
        _path = path;
        _replace = replace;
        _directoryIsTrusted = directoryIsTrusted;
        _beforeTemporaryCreate = beforeTemporaryCreate;
    }

    public static string InDataFolder(string name) =>
        Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.CommonApplicationData), "OSRA", name);

    /// <summary>The content, or null when there is no file yet.</summary>
    public string? Read()
    {
        SecureDirectory();
        return File.Exists(_path) ? File.ReadAllText(_path) : null;
    }

    public void Write(string text)
    {
        SecureDirectory();
        var temporary = _path + ".tmp";
        File.Delete(temporary);
        _beforeTemporaryCreate?.Invoke();
        var security = Security();
        using (var stream = new FileInfo(temporary).Create(FileMode.CreateNew, FileSystemRights.FullControl,
                   FileShare.Read, bufferSize: 4096, FileOptions.SequentialScan, security))
        using (var writer = new StreamWriter(stream))
        {
            writer.Write(text);
            writer.Flush();
            stream.Flush(flushToDisk: true);
        }
        if (File.Exists(_path))
        {
            if (_replace is not null) _replace(temporary, _path);
            else File.Replace(temporary, _path, destinationBackupFileName: null);
        }
        else File.Move(temporary, _path);
    }

    private DirectoryInfo SecureDirectory()
    {
        var directory = new DirectoryInfo(Path.GetDirectoryName(_path)!);
        if (!directory.Exists) directory.Create(ProtectedDirectory());
        directory.Refresh();
        if (directory.Attributes.HasFlag(FileAttributes.ReparsePoint))
            throw new UnauthorizedAccessException("The restriction directory must not be a reparse point.");
        if (_directoryIsTrusted is not null)
        {
            if (!_directoryIsTrusted(directory))
                throw new UnauthorizedAccessException("The restriction directory is not trusted.");
        }
        else
        {
            var security = directory.GetAccessControl();
            var owner = security.GetOwner(typeof(SecurityIdentifier))?.Value;
            if (owner != SystemSid && owner != AdministratorsSid)
                throw new UnauthorizedAccessException("The restriction directory owner is not trusted.");
            foreach (var rule in security.GetAccessRules(true, false, typeof(SecurityIdentifier))
                         .Cast<FileSystemAccessRule>())
            {
                if (rule.AccessControlType == AccessControlType.Allow &&
                    rule.IdentityReference.Value != SystemSid && rule.IdentityReference.Value != AdministratorsSid &&
                    (rule.FileSystemRights & WriteRights) != 0)
                {
                    throw new UnauthorizedAccessException("Another principal can write the restriction directory.");
                }
            }
        }
        directory.SetAccessControl(ProtectedDirectory());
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

    internal static FileSecurity Security()
    {
        var security = new FileSecurity();
        security.SetAccessRuleProtection(isProtected: true, preserveInheritance: false);
        security.AddAccessRule(new FileSystemAccessRule(
            new SecurityIdentifier(SystemSid), FileSystemRights.FullControl, AccessControlType.Allow));
        security.AddAccessRule(new FileSystemAccessRule(
            new SecurityIdentifier(AdministratorsSid), FileSystemRights.FullControl, AccessControlType.Allow));
        return security;
    }
}
