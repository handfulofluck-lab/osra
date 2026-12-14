using Microsoft.Win32;

namespace FamilyShield.Agent.Services;

/// <summary>One installed application, as the install detector sees it.</summary>
/// <param name="Id">A stable id: the uninstall key's product name for a classic app, the package family name for a Store app.</param>
/// <param name="Label">The display name to show the parent, never the id.</param>
/// <param name="InstallPath">
/// The executable the installer declared, when it declared one. Used only to seed first use at pairing:
/// an app already on the machine must not page the parent when it is opened for the first time. Null is
/// a normal answer — most installers declare an icon, not an executable — and an app with no path simply
/// cannot be seeded, which is reported rather than guessed (#1722 review, point 3).
/// </param>
public sealed record InstalledApp(string Id, string Label, string? InstallPath = null);

/// <summary>One pass over the inventory, and whether that pass can be trusted as the whole picture.</summary>
/// <param name="Apps">What the pass saw.</param>
/// <param name="Complete">
/// False when any hive or subtree could not be read. The caller must then never record the result as the
/// inventory, because "absent from a failed read" is not "removed" — that inference is how an unavailable
/// scan manufactures an install alert (#1722 review, point 1).
/// </param>
public sealed record InstalledInventory(IReadOnlyList<InstalledApp> Apps, bool Complete)
{
    /// <summary>An empty inventory that is known to be empty, not merely unread.</summary>
    public static InstalledInventory Empty { get; } = new(Array.Empty<InstalledApp>(), true);
}

/// <summary>
/// Where the installed inventory comes from. The seam exists so the reporter can be unit-tested with a
/// fake source: the real reader touches the registry, and a test that needed a registry would not be a
/// unit test.
/// </summary>
public interface IInstalledAppSource
{
    /// <summary>Every application installed in the hives this source was built for, with completeness.</summary>
    InstalledInventory Read();
}

/// <summary>
/// Which registry hives an inventory may read.
///
/// The split exists because a hive is read from the wrong user otherwise: in the LocalSystem service
/// host, <see cref="User"/> is the service account's hive, not the child's. So the service reads
/// <see cref="Machine"/> and the per-user tray reads <see cref="User"/>, and the two inventories are
/// merged where the decision is made (#1722 review, point 1).
/// </summary>
[Flags]
public enum InstallHives
{
    /// <summary>Read nothing. A source built with this answers with an empty inventory.</summary>
    None = 0,

    /// <summary>HKLM, the 64-bit view.</summary>
    Machine64 = 1,

    /// <summary>HKLM through WOW6432Node, the 32-bit view.</summary>
    Machine32 = 2,

    /// <summary>The current user's HKCU.</summary>
    User = 4,

    /// <summary>Both machine views, no per-user entries: what the service may read.</summary>
    Machine = Machine64 | Machine32,

    /// <summary>Everything: what a reader running in the user's own session may read.</summary>
    All = Machine | User,
}

/// <summary>
/// #1066 part C: classic installed applications from the registry.
///
/// Three registry roots hold them — HKLM 64-bit, HKLM 32-bit under WOW6432Node, and HKCU for per-user
/// installs — and each entry may be a patch rather than an app, so entries without a display name are
/// skipped: a nameless entry is not something a parent can be told about.
///
/// **What is deliberately not here:** Store (Appx) packages, which are the approved next slice of #1066.
/// </summary>
public sealed class RegistryInstalledApps : IInstalledAppSource
{
    private const string UninstallKey = @"SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall";
    private const string UninstallKey32 = @"SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall";

    private readonly InstallHives _hives;

    /// <summary>Creates a reader for the hives the caller is allowed to see.</summary>
    /// <param name="hives">
    /// Defaults to <see cref="InstallHives.All"/>, which is correct only when the caller runs in the
    /// user's session. A service host passes <see cref="InstallHives.Machine"/>.
    /// </param>
    public RegistryInstalledApps(InstallHives hives = InstallHives.All) => _hives = hives;

    /// <summary>Which hives this source reads. The composition root asserts the service's value.</summary>
    public InstallHives Hives => _hives;

    /// <inheritdoc />
    public InstalledInventory Read()
    {
        var apps = new Dictionary<string, InstalledApp>(StringComparer.OrdinalIgnoreCase);
        var complete = true;
        if (_hives.HasFlag(InstallHives.Machine64)) complete &= ReadRoot(Registry.LocalMachine, UninstallKey, apps);
        if (_hives.HasFlag(InstallHives.Machine32)) complete &= ReadRoot(Registry.LocalMachine, UninstallKey32, apps);
        if (_hives.HasFlag(InstallHives.User)) complete &= ReadRoot(Registry.CurrentUser, UninstallKey, apps);
        return new InstalledInventory(apps.Values.ToList(), complete);
    }

    /// <summary>
    /// The executable an uninstall entry points at, when it points at one.
    ///
    /// `DisplayIcon` is the only field that names a file, and installers write it in three shapes:
    /// a bare path, a quoted path, and a path with an icon index (`"…\foo.exe",0`). Anything that does
    /// not end in `.exe` — a `.ico`, a `.dll` resource, a URL — is not an executable and yields null
    /// rather than a path the seeder would trust.
    /// </summary>
    public static string? ExecutableFrom(string? displayIcon)
    {
        var raw = (displayIcon ?? string.Empty).Trim().Trim('"').Trim();
        if (raw.Length == 0) return null;
        // Drop an icon index: the last comma-separated part when it is numeric.
        var comma = raw.LastIndexOf(',');
        if (comma > 0)
        {
            var tail = raw[(comma + 1)..].Trim();
            if (tail.Length > 0 && tail.All(char.IsAsciiDigit)) raw = raw[..comma].Trim().Trim('"').Trim();
        }
        return raw.EndsWith(".exe", StringComparison.OrdinalIgnoreCase) ? raw : null;
    }

    private static bool ReadRoot(RegistryKey root, string path, Dictionary<string, InstalledApp> apps)
    {
        try
        {
            using var uninstall = root.OpenSubKey(path);
            // A missing key is not a failure: a 32-bit view may not exist on a 64-bit-only machine, and
            // "nothing is installed here" is a true answer.
            if (uninstall is null) return true;
            var complete = true;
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
                    apps.TryAdd(id, new InstalledApp(id, label.Trim(), ExecutableFrom(entry?.GetValue("DisplayIcon") as string)));
                }
                catch (Exception)
                {
                    // One unreadable key must not hide the rest of the inventory, but it does mean this
                    // pass cannot be recorded as the whole truth.
                    complete = false;
                }
            }
            return complete;
        }
        catch (Exception)
        {
            // A root that cannot be opened contributes nothing, and says that it contributed nothing.
            return false;
        }
    }
}
