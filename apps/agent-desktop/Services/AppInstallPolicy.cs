namespace FamilyShield.Agent.Services;

/// <summary>
/// #1066 part C — "a new app was installed" on Windows, as a decision rather than a scan.
///
/// The agent already ticks every few seconds and can read the machine's installed inventory (the
/// Uninstall registry keys plus the Store packages). What it cannot do safely is turn that raw diff
/// into alerts on its own: the first tick after pairing sees the whole inventory as "new", a
/// reinstall inside a day must not page the parent twice, and a package the parent already knows
/// about must never become news again. Those three rules live here, Android-free and
/// Windows-free, so they are unit rows instead of a machine.
///
/// The caller owns two pieces of state that this type reads but never writes: whether the pairing
/// seed has been recorded, and which package ids are already known (the seed plus everything already
/// alerted). It records a package **after** the alert was accepted, so a failed POST is retried on
/// the next tick instead of being lost — the same shape as the Android agent's first-use policy.
/// </summary>
public static class AppInstallPolicy
{
    /// <summary>What to do with one package that is present now but was not present at the last tick.</summary>
    public enum InstallAction
    {
        /// <summary>Raise one install alert for this package.</summary>
        Alert,

        /// <summary>Mark it known without alerting: inside the throttle window, or not an app at all.</summary>
        RememberSilently,

        /// <summary>Do nothing at all, and remember nothing.</summary>
        Ignore,
    }

    /// <summary>How long one package stays quiet after an install alert.</summary>
    public static readonly TimeSpan Throttle = TimeSpan.FromHours(24);

    /// <summary>
    /// The packages a pairing seed marks as known: everything installed at that moment.
    ///
    /// Blank ids are dropped (a stored blank is a key nothing can match) and so is the agent's own
    /// package id — our own install is not the child's news, and alerting on it would page the parent
    /// every time the agent itself updates.
    /// </summary>
    public static IReadOnlySet<string> SeedSet(IEnumerable<string> installed, string selfPackageId)
    {
        var set = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        foreach (var id in installed)
        {
            if (string.IsNullOrWhiteSpace(id)) continue;
            if (string.Equals(id.Trim(), selfPackageId, StringComparison.OrdinalIgnoreCase)) continue;
            set.Add(id.Trim());
        }
        return set;
    }

    /// <summary>
    /// Decides one package that is present now and was not present at the previous tick.
    /// </summary>
    /// <param name="packageId">The package's stable id: the registry display key's product code, or a Store package family name.</param>
    /// <param name="selfPackageId">The agent's own package id.</param>
    /// <param name="seeded">False until the pairing inventory has been recorded.</param>
    /// <param name="alreadyKnown">True when the package is in the persisted known set (seeded or already alerted).</param>
    /// <param name="lastAlertAt">
    /// When this package last raised an install alert, or null if it never has. A reinstall inside
    /// <see cref="Throttle"/> updates the known set without a second page.
    /// </param>
    /// <param name="now">The current time, passed in so the throttle is testable.</param>
    public static InstallAction Decide(
        string packageId,
        string selfPackageId,
        bool seeded,
        bool alreadyKnown,
        DateTimeOffset? lastAlertAt,
        DateTimeOffset now)
    {
        if (string.IsNullOrWhiteSpace(packageId)) return InstallAction.Ignore;
        if (!seeded) return InstallAction.Ignore;
        if (alreadyKnown) return InstallAction.Ignore;
        if (string.Equals(packageId.Trim(), selfPackageId, StringComparison.OrdinalIgnoreCase))
        {
            return InstallAction.Ignore;
        }
        if (lastAlertAt is { } last && now - last < Throttle)
        {
            // Seen inside the window: quiet, but remembered — so closing and reopening the window
            // does not turn one install into a second page.
            return InstallAction.RememberSilently;
        }
        return InstallAction.Alert;
    }

    /// <summary>
    /// One alert per install event, so a retried POST and a genuine reinstall land on one server row.
    ///
    /// Unlike the Android first-use key, this one carries the first-seen moment: the parent asked to be
    /// told about an *install*, and two installs on different days are two events they may want to see.
    /// </summary>
    public static string DedupeKey(string packageId, DateTimeOffset firstSeenAt) =>
        $"install:v1:{packageId.Trim().ToLowerInvariant()}:{firstSeenAt.ToUnixTimeSeconds()}";

    /// <summary>
    /// The local, opaque key of a signed-in user, from the authenticated SID the tray pipe carries
    /// (Codex 7695455910). Never sent and never logged: it only keys this installation's stored
    /// baselines, so the same numeric session id reused after a different logon cannot inherit the
    /// previous user's baseline, while a reconnect by the same user keeps its own.
    /// </summary>
    public static string UserKey(byte[] salt, string? userSid)
    {
        var sid = (userSid ?? string.Empty).Trim();
        using var hmac = new System.Security.Cryptography.HMACSHA256(salt);
        var mac = hmac.ComputeHash(System.Text.Encoding.UTF8.GetBytes("user:" + sid));
        return "u_" + Convert.ToHexString(mac, 0, 16).ToLowerInvariant();
    }
}
