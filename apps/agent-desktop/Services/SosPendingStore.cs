using System.Security.AccessControl;
using System.Security.Principal;
using System.Text.Json;
using System.Text.Json.Serialization;

namespace FamilyShield.Agent.Services;

/// <summary>
/// One SOS waiting for the server to confirm it (#2032 / #1507). It carries everything needed to re-send
/// the same alert after a service or computer restart: the alert (with the fix captured at the tap), the
/// press time, the press on the boot clock, and the dedupe key <c>sos:&lt;deviceId&gt;:&lt;sentAtMs&gt;</c>.
/// </summary>
public sealed class SosPendingRecord
{
    [JsonPropertyName("dedupeKey")] public string DedupeKey { get; set; } = "";
    [JsonPropertyName("sentAtMs")] public long SentAtMs { get; set; }
    [JsonPropertyName("tapTickMs")] public long TapTickMs { get; set; }
    [JsonPropertyName("retryIndex")] public int RetryIndex { get; set; }
    /// <summary>When the next attempt is due, on the clock that counts from boot including sleep; a wall-clock step never stalls a retry.</summary>
    [JsonPropertyName("nextAttemptTickMs")] public long NextAttemptTickMs { get; set; }
    [JsonPropertyName("alert")] public AlertDto Alert { get; set; } = new();

    [JsonIgnore]
    public SosTapMoment Tap => new(SentAtMs, TapTickMs);
}

public interface ISosPendingStore
{
    IReadOnlyList<SosPendingRecord> Load();
    void Save(IReadOnlyList<SosPendingRecord> records);
}

/// <summary>
/// #2032: the waiting SOS list for the service, in the protected machine folder under
/// <c>%ProgramData%\OSRA</c> beside the restriction store (SYSTEM and Administrators only, so a child's
/// standard account can neither read nor change it). The list is written atomically before the first
/// attempt and deleted when the last waiting SOS is confirmed or given up.
/// </summary>
public sealed class FileSosPendingStore : ISosPendingStore
{
    private const string SystemSid = "S-1-5-18";
    private const string AdministratorsSid = "S-1-5-32-544";
    private static readonly JsonSerializerOptions JsonOptions = new(JsonSerializerDefaults.Web) { WriteIndented = false };
    private readonly string _path;
    private readonly Func<DirectoryInfo, bool>? _directoryIsTrusted;
    private readonly Action<DirectoryInfo>? _protectDirectory;
    private readonly Func<FileSecurity>? _fileSecurity;

    public FileSosPendingStore(string? path = null, Func<DirectoryInfo, bool>? directoryIsTrusted = null,
        Action<DirectoryInfo>? protectDirectory = null, Func<FileSecurity>? fileSecurity = null)
    {
        _path = path ?? Path.Combine(
            Environment.GetFolderPath(Environment.SpecialFolder.CommonApplicationData), "OSRA", "sos-pending.json");
        _directoryIsTrusted = directoryIsTrusted;
        // Test seams only: the production default protects the folder and file with SYSTEM and Administrators only.
        _protectDirectory = protectDirectory;
        _fileSecurity = fileSecurity;
    }

    public IReadOnlyList<SosPendingRecord> Load()
    {
        try
        {
            SecureDirectory();
            if (!File.Exists(_path)) return [];
            return Deserialize(File.ReadAllText(_path));
        }
        catch (SystemException)
        {
            // An unreadable or untrusted store is not a reason to lose the service; the SOS that was in it cannot be recovered.
            return [];
        }
    }

    internal static IReadOnlyList<SosPendingRecord> Deserialize(string json)
    {
        try
        {
            return JsonSerializer.Deserialize<List<SosPendingRecord>>(json, JsonOptions) ?? [];
        }
        catch (JsonException)
        {
            return [];
        }
    }

    public void Save(IReadOnlyList<SosPendingRecord> records)
    {
        SecureDirectory();
        if (records.Count == 0)
        {
            if (File.Exists(_path)) File.Delete(_path);
            return;
        }
        var temporary = _path + ".tmp";
        File.Delete(temporary);
        var security = _fileSecurity is null ? FileDesktopRestrictionStore.ProtectedFile() : _fileSecurity();
        using (var stream = new FileInfo(temporary).Create(FileMode.CreateNew, FileSystemRights.FullControl,
                   FileShare.Read, bufferSize: 4096, FileOptions.SequentialScan, security))
        using (var writer = new StreamWriter(stream))
        {
            writer.Write(JsonSerializer.Serialize(records, JsonOptions));
            writer.Flush();
            stream.Flush(flushToDisk: true);
        }
        if (File.Exists(_path)) File.Replace(temporary, _path, destinationBackupFileName: null);
        else File.Move(temporary, _path);
    }

    private DirectoryInfo SecureDirectory()
    {
        var directory = new DirectoryInfo(Path.GetDirectoryName(_path)!);
        if (_protectDirectory is not null)
        {
            if (!directory.Exists) directory.Create();
            _protectDirectory(directory);
            return directory;
        }
        if (!directory.Exists) directory.Create(ProtectedDirectory());
        directory.Refresh();
        if (directory.Attributes.HasFlag(FileAttributes.ReparsePoint))
            throw new UnauthorizedAccessException("The OSRA data directory must not be a reparse point.");
        var security = directory.GetAccessControl();
        if (_directoryIsTrusted is not null)
        {
            if (!_directoryIsTrusted(directory))
                throw new UnauthorizedAccessException("The OSRA data directory is not trusted.");
        }
        else
        {
            var owner = security.GetOwner(typeof(SecurityIdentifier))?.Value;
            if (owner != SystemSid && owner != AdministratorsSid)
                throw new UnauthorizedAccessException("The OSRA data directory owner is not trusted.");
            foreach (var rule in security.GetAccessRules(true, false, typeof(SecurityIdentifier)).Cast<FileSystemAccessRule>())
            {
                if (rule.AccessControlType != AccessControlType.Allow) continue;
                if (rule.IdentityReference.Value == SystemSid || rule.IdentityReference.Value == AdministratorsSid) continue;
                if ((rule.FileSystemRights & (FileSystemRights.Write | FileSystemRights.Modify | FileSystemRights.FullControl |
                        FileSystemRights.CreateFiles | FileSystemRights.Delete | FileSystemRights.DeleteSubdirectoriesAndFiles)) != 0)
                    throw new UnauthorizedAccessException("Another principal can write the OSRA data directory.");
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
}
