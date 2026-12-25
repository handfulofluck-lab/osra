using System.Security.AccessControl;
using System.Security.Principal;
using System.Text.Json;
using FamilyShield.Agent.Services;
using Xunit;

namespace FamilyShield.Agent.Tests;

/// <summary>
/// #2032 / #1507: the waiting SOS list file under the protected machine folder: atomic save, round trip,
/// deleted when nothing waits, unreadable content is not recovered, and the folder and file are readable
/// and writable by SYSTEM and Administrators only (Ahmed's fourth row).
/// </summary>
public sealed class SosPendingStoreTests
{
    private static SosPendingRecord Sample() => new()
    {
        DedupeKey = "sos:dev-1:1766000000000",
        SentAtMs = 1_766_000_000_000,
        TapTickMs = 123_456,
        RetryIndex = 2,
        NextAttemptTickMs = 128_456,
        Alert = SosHotkey.BuildAlert(new AgentConfig { DeviceId = "dev-1", ChildId = "child-1" },
            new SosFix(25.2769, 55.2962, 12.5, DateTimeOffset.FromUnixTimeMilliseconds(1_765_999_995_000)),
            DateTimeOffset.FromUnixTimeMilliseconds(1_766_000_000_000)),
    };

    private static string NewDirectory()
    {
        var directory = Path.Combine(Path.GetTempPath(), "osra-sos-store", Guid.NewGuid().ToString("N"));
        Directory.CreateDirectory(directory);
        return directory;
    }

    [Fact]
    public void SavedRecordsRoundTripAndTheFileIsDeletedWhenNothingWaits()
    {
        var directory = NewDirectory();
        try
        {
            var path = Path.Combine(directory, "sos-pending.json");
            var store = new FileSosPendingStore(path, protectDirectory: _ => { }, fileSecurity: TestFileSecurity);
            Assert.Empty(store.Load());

            store.Save([Sample()]);
            Assert.True(File.Exists(path));

            var loaded = store.Load();
            var record = Assert.Single(loaded);
            Assert.Equal("sos:dev-1:1766000000000", record.DedupeKey);
            Assert.Equal(1_766_000_000_000, record.SentAtMs);
            Assert.Equal(123_456, record.TapTickMs);
            Assert.Equal(2, record.RetryIndex);
            Assert.Equal(128_456, record.NextAttemptTickMs);
            Assert.Equal("sos", record.Alert.Category);
            Assert.Equal("dev-1", record.Alert.DeviceId);
            Assert.True(record.Alert.Metadata!.ContainsKey("lat"));
            Assert.True(record.Alert.Metadata!.ContainsKey("takenAt"));
            var json = JsonSerializer.Serialize(record.Alert, new JsonSerializerOptions(JsonSerializerDefaults.Web));
            var metadata = JsonDocument.Parse(json).RootElement.GetProperty("metadata");
            Assert.Equal(25.2769, metadata.GetProperty("lat").GetDouble(), 10);

            store.Save([]);
            Assert.False(File.Exists(path));
            Assert.Empty(store.Load());
        }
        finally
        {
            try { Directory.Delete(directory, recursive: true); } catch (Exception) { }
        }
    }

    [Fact]
    public void AnUnreadableFileIsTreatedAsNothingWaiting()
    {
        var directory = NewDirectory();
        try
        {
            var path = Path.Combine(directory, "sos-pending.json");
            File.WriteAllText(path, "{ not json");
            var store = new FileSosPendingStore(path, directoryIsTrusted: _ => true);
            Assert.Empty(store.Load());
            Assert.Empty(FileSosPendingStore.Deserialize("{\"unexpected\":true}"));
        }
        finally
        {
            try { Directory.Delete(directory, recursive: true); } catch (Exception) { }
        }
    }

    [Fact]
    public void AnUntrustedDirectoryIsRefusedBeforeAnythingIsReadOrWritten()
    {
        var directory = NewDirectory();
        try
        {
            var path = Path.Combine(directory, "sos-pending.json");
            var store = new FileSosPendingStore(path, directoryIsTrusted: _ => false);
            Assert.Empty(store.Load());
            Assert.Throws<UnauthorizedAccessException>(() => store.Save([Sample()]));
            Assert.False(File.Exists(path));
        }
        finally
        {
            try { Directory.Delete(directory, recursive: true); } catch (Exception) { }
        }
    }

    [Fact]
    public void TheFolderAndTheSavedFileAllowOnlySystemAndAdministrators()
    {
        var directory = NewDirectory();
        try
        {
            var path = Path.Combine(directory, "sos-pending.json");
            var store = new FileSosPendingStore(path, directoryIsTrusted: _ => true);
            Assert.Empty(store.Load()); // protects the folder (no file yet)

            var dirSecurity = new DirectoryInfo(directory).GetAccessControl();
            Assert.True(dirSecurity.AreAccessRulesProtected, "folder inherits no rules from the parent");
            var dirRules = dirSecurity.GetAccessRules(true, true, typeof(SecurityIdentifier)).Cast<FileSystemAccessRule>().ToList();
            Assert.Contains(dirRules, r => r.IdentityReference.Value == "S-1-5-18" && r.FileSystemRights == FileSystemRights.FullControl);
            Assert.Contains(dirRules, r => r.IdentityReference.Value == "S-1-5-32-544" && r.FileSystemRights == FileSystemRights.FullControl);
            Assert.All(dirRules, r => Assert.True(r.IdentityReference.Value is "S-1-5-18" or "S-1-5-32-544"));

            // The saved file is created with this exact protected ACL (FileDesktopRestrictionStore.ProtectedFile).
            var fileSecurity = FileDesktopRestrictionStore.ProtectedFile();
            Assert.True(fileSecurity.AreAccessRulesProtected, "the saved file inherits no rules from its folder");
            Assert.Equal(2, fileSecurity.GetAccessRules(true, true, typeof(SecurityIdentifier)).Count);
            var fileRules = fileSecurity.GetAccessRules(true, true, typeof(SecurityIdentifier)).Cast<FileSystemAccessRule>().ToList();
            Assert.Contains(fileRules, r => r.IdentityReference.Value == "S-1-5-18" && r.FileSystemRights == FileSystemRights.FullControl);
            Assert.Contains(fileRules, r => r.IdentityReference.Value == "S-1-5-32-544" && r.FileSystemRights == FileSystemRights.FullControl);

            // On an elevated runner (CI) the real save is exercised on the protected folder; a filtered
            // administrator token cannot write there, which is the protection working.
            if (IsElevated())
            {
                store.Save([Sample()]);
                var actual = new FileInfo(path).GetAccessControl();
                Assert.True(actual.AreAccessRulesProtected);
                Assert.All(actual.GetAccessRules(true, true, typeof(SecurityIdentifier)).Cast<FileSystemAccessRule>(),
                    r => Assert.True(r.IdentityReference.Value is "S-1-5-18" or "S-1-5-32-544"));
                store.Save([]);
                Assert.False(File.Exists(path));
            }
        }
        finally
        {
            try { Directory.Delete(directory, recursive: true); } catch (Exception) { }
        }
    }

    private static bool IsElevated()
    {
        using var identity = WindowsIdentity.GetCurrent();
        return new WindowsPrincipal(identity).IsInRole(WindowsBuiltInRole.Administrator);
    }

    /// <summary>Test-only file ACL so the atomic save can run without elevation; production uses ProtectedFile().</summary>
    private static FileSecurity TestFileSecurity()
    {
        using var identity = WindowsIdentity.GetCurrent();
        var security = new FileSecurity();
        security.SetAccessRuleProtection(isProtected: false, preserveInheritance: false);
        security.AddAccessRule(new FileSystemAccessRule(identity.User!, FileSystemRights.FullControl, AccessControlType.Allow));
        return security;
    }
}
