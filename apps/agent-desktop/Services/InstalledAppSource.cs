using Microsoft.Win32;

namespace FamilyShield.Agent.Services;

/// <summary>One installed application, as the install detector sees it.</summary>
/// <param name="Id">A stable id: the uninstall key's product name for a classic app, the package family name for a Store app.</param>
/// <param name="Label">The display name to show the parent, never the id.</param>
public sealed record InstalledApp(string Id, string Label);

/// <summary>
/// Where the installed inventory comes from. The seam exists so the reporter can be unit-tested with a
/// fake source: the real reader touches the registry, and a test that needed a registry would not be a
/// unit test.
/// </summary>
public interface IInstalledAppSource
{
    /// <summary>Every application installed for any user on this machine.</summary>
    IReadOnlyList<InstalledApp> Read();
}

/// <summary>
/// #1066 part C: the machine's installed applications.
///
/// Three registry roots hold the classic apps — HKLM 64-bit, HKLM 32-bit under WOW6432Node, and HKCU
/// for per-user installs — and each entry may be a patch rather than an app, so entries without a
/// display name are skipped: a nameless entry is not something a parent can be told about.
///
/// **What is deliberately not here:** Store (Appx) packages. Enumerating them needs the Windows Runtime
/// package API, which is awkward to do honestly from a background service, and #1066's question 3
/// (whether Store apps feed both categories or installs only) is still open. Adding the registry half
/// first means the common installer-based install is covered and the harder half is a visible gap
/// rather than a hidden guess.
/// </summary>
public sealed class RegistryInstalledApps : IInstalledAppSource
{
    private const string UninstallKey = @"SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall";
    private const string UninstallKey32 = @"SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall";

    /// <inheritdoc />
    public IReadOnlyList<InstalledApp> Read()
    {
        var apps = new Dictionary<string, InstalledApp>(StringComparer.OrdinalIgnoreCase);
        ReadRoot(Registry.LocalMachine, UninstallKey, apps);
        ReadRoot(Registry.LocalMachine, UninstallKey32, apps);
        ReadRoot(Registry.CurrentUser, UninstallKey, apps);
        return apps.Values.ToList();
    }

    private static void ReadRoot(RegistryKey root, string path, Dictionary<string, InstalledApp> apps)
    {
        try
        {
            using var uninstall = root.OpenSubKey(path);
            if (uninstall is null) return;
            foreach (var subName in uninstall.GetSubKeyNames())
            {
                try
                {
                    using var entry = uninstall.OpenSubKey(subName);
                    var label = entry?.GetValue("DisplayName") as string;
                    // No display name: a patch, a redistributable or a half-removed entry. Not news.
                    if (string.IsNullOrWhiteSpace(label)) continue;
                    // Our own install is not the child's news. Filtered by label because the uninstall
                    // key name is assigned by the installer and is not settled yet (#927 / #625).
                    if (label.TrimStart().StartsWith("OSRA", StringComparison.OrdinalIgnoreCase)) continue;
                    var id = subName.Trim();
                    if (id.Length == 0) continue;
                    apps.TryAdd(id, new InstalledApp(id, label.Trim()));
                }
                catch (Exception)
                {
                    // One unreadable key must not hide the rest of the inventory.
                }
            }
        }
        catch (Exception)
        {
            // A root that cannot be opened (policy, 32-bit view) simply contributes nothing.
        }
    }
}
