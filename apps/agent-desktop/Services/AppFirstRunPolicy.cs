namespace FamilyShield.Agent.Services;

/// <summary>
/// #1066 part C — "a new app was opened for the first time" on Windows, as a decision rather than a
/// scan.
///
/// <see cref="ProcessMonitor"/> already resolves the foreground executable, so this policy only has to
/// answer three questions: what counts as the same app across an update, when is a first launch news,
/// and when must it stay silent. Claude's 04:10 ruling on #1066 fixes all three, and they differ from
/// the Android half in one important way — an app's identity here is a path, not a package id, and a
/// browser that updates itself moves that path without being a new app.
///
/// Kept Windows-free so every rule below is a unit row instead of a machine.
/// </summary>
public static class AppFirstRunPolicy
{
    /// <summary>What to do with one foreground executable.</summary>
    public enum FirstRunAction
    {
        /// <summary>Raise one first-use alert for this app.</summary>
        Alert,

        /// <summary>Mark it seen without alerting: a system surface, or its own process.</summary>
        RememberSilently,

        /// <summary>Do nothing and remember nothing.</summary>
        Ignore,
    }

    /// <summary>
    /// Folders whose executables are never news: Windows itself and the program-files trees a parent did
    /// not install by hand. Compared case-insensitively on the normalised path.
    /// </summary>
    private static readonly string[] SystemRoots =
    [
        @"c:\windows\",
        @"c:\program files\windowsapps\",
    ];

    /// <summary>
    /// The identity of an executable for first-use purposes.
    ///
    /// The normalised full path, lower-cased and with forward slashes, because a path is what the
    /// process monitor can read reliably. When the path is unreadable (an elevated or protected
    /// process), it falls back to the file name alone — a coarser identity, but the alternative is
    /// treating every launch of that process as news.
    /// </summary>
    public static string Identity(string? fullPath, string? fileName)
    {
        var path = (fullPath ?? string.Empty).Trim().Replace('/', '\\');
        if (path.Length > 0)
        {
            return path.ToLowerInvariant();
        }
        var name = (fileName ?? string.Empty).Trim();
        return name.Length == 0 ? string.Empty : "name:" + name.ToLowerInvariant();
    }

    /// <summary>True when the identity is a bare file name, i.e. the path could not be read.</summary>
    public static bool IsPathless(string identity) => identity.StartsWith("name:", StringComparison.Ordinal);

    /// <summary>
    /// Whether an executable is a system surface that must be remembered silently rather than alerted.
    ///
    /// The analogue of the Android rule Fable QA forced into #1662: a surface the child did not install
    /// is not "an app the child opened". Windows itself and the Store's framework tree are the two roots
    /// that produce those surfaces in practice.
    /// </summary>
    public static bool IsSystemSurface(string? fullPath)
    {
        var path = (fullPath ?? string.Empty).Trim().Replace('/', '\\').ToLowerInvariant();
        if (path.Length == 0) return false;
        foreach (var root in SystemRoots)
        {
            if (path.StartsWith(root, StringComparison.Ordinal)) return true;
        }
        return false;
    }

    /// <summary>
    /// Whether a moved path is the *same* app: the file name matches and the folder is inside the same
    /// install root. This is what keeps a browser update from being reported as a new app — its versioned
    /// folder changes under a stable root, and the executable keeps its name.
    /// </summary>
    public static bool IsSameAppAfterMove(string? previousPath, string? currentPath, string? installRoot)
    {
        var previous = (previousPath ?? string.Empty).Trim().Replace('/', '\\');
        var current = (currentPath ?? string.Empty).Trim().Replace('/', '\\');
        var root = (installRoot ?? string.Empty).Trim().Replace('/', '\\');
        if (previous.Length == 0 || current.Length == 0 || root.Length == 0) return false;
        if (!string.Equals(Path.GetFileName(previous), Path.GetFileName(current), StringComparison.OrdinalIgnoreCase))
        {
            return false;
        }
        return IsInside(previous, root) && IsInside(current, root);
    }

    /// <summary>
    /// The stable folder an executable sits under, or null when its layout is not versioned.
    ///
    /// Only a folder whose name starts with a digit is read as a version segment (`…\Application\128.0\`),
    /// because that is the one layout where the path moves without the app changing. Without the guard,
    /// `C:\Program Files\A\app.exe` and `C:\Program Files\B\app.exe` would both sit "under
    /// `C:\Program Files`" and two vendors' apps would be merged.
    /// </summary>
    public static string? InstallRoot(string? fullPath)
    {
        var path = (fullPath ?? string.Empty).Trim().Replace('/', '\\');
        if (path.Length == 0) return null;
        var folder = Path.GetDirectoryName(path);
        if (string.IsNullOrEmpty(folder)) return null;
        var leaf = Path.GetFileName(folder);
        if (leaf.Length == 0 || !char.IsAsciiDigit(leaf[0])) return null;
        var parent = Path.GetDirectoryName(folder);
        return string.IsNullOrEmpty(parent) ? null : parent;
    }

    private static bool IsInside(string path, string root)
    {
        var trimmed = root.EndsWith('\\') ? root : root + "\\";
        return path.StartsWith(trimmed, StringComparison.OrdinalIgnoreCase);
    }

    /// <summary>
    /// Decides one foreground executable.
    /// </summary>
    /// <param name="identity">From <see cref="Identity"/>.</param>
    /// <param name="selfExecutable">The agent's own executable file name.</param>
    /// <param name="seeded">False until the pairing baseline has been recorded.</param>
    /// <param name="alreadySeen">True when this identity has been recorded before.</param>
    /// <param name="systemSurface">From <see cref="IsSystemSurface"/>.</param>
    public static FirstRunAction Decide(
        string identity,
        string selfExecutable,
        bool seeded,
        bool alreadySeen,
        bool systemSurface)
    {
        if (string.IsNullOrWhiteSpace(identity)) return FirstRunAction.Ignore;
        if (!seeded) return FirstRunAction.Ignore;
        if (alreadySeen) return FirstRunAction.Ignore;

        var self = (selfExecutable ?? string.Empty).Trim().ToLowerInvariant();
        // Case-insensitive on purpose: the caller may pass a raw MainModule path, and Windows does not
        // promise the casing. The first version used Ordinal and my own row caught it.
        if (self.Length > 0 && (identity.Equals("name:" + self, StringComparison.OrdinalIgnoreCase) ||
                                identity.EndsWith("\\" + self, StringComparison.OrdinalIgnoreCase)))
        {
            return FirstRunAction.Ignore;
        }

        return systemSurface ? FirstRunAction.RememberSilently : FirstRunAction.Alert;
    }

    /// <summary>
    /// The opaque, installation-scoped identifier for one local identity: HMAC-SHA256 of the identity
    /// under a per-installation random salt, truncated to 128 bits and prefixed <c>fr_</c>.
    ///
    /// It exists so the path never leaves the device (osra-security#159): the identifier is stable for
    /// this installation across restarts (the salt is on disk), differs between installations (each salt
    /// is random), and cannot be turned back into the local path it names.
    /// </summary>
    public static string OpaqueId(byte[] salt, string identity)
    {
        using var hmac = new System.Security.Cryptography.HMACSHA256(salt);
        var mac = hmac.ComputeHash(System.Text.Encoding.UTF8.GetBytes(identity));
        return "fr_" + Convert.ToHexString(mac, 0, 16).ToLowerInvariant();
    }

    /// <summary>
    /// One alert per app, ever — so a retried POST and a relaunch land on one server row, whose key is
    /// the identity rather than the moment.
    /// </summary>
    public static string DedupeKey(string identity) => "first-run:v1:" + identity;
}
