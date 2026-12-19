namespace FamilyShield.Agent.Services;

/// <summary>
/// #1066 part C — turns one foreground executable into at most one first-use alert.
///
/// The rules live in <see cref="AppFirstRunPolicy"/>; this is the plumbing, kept separate so it can be
/// driven by a fake clock and a fake API. It seeds on the first observation after pairing and reports
/// nothing then, for the same reason the install reporter does: everything running before the parent
/// paired is their own machine, not news.
/// </summary>
public sealed class AppFirstRunReporter
{
    private const string Title = "New app used for the first time";

    private readonly LocalRuleStore _store;
    private readonly ApiClient _api;
    private readonly AgentConfig _config;
    private readonly Func<DateTimeOffset> _now;

    /// <summary>Creates a reporter.</summary>
    public AppFirstRunReporter(
        LocalRuleStore store,
        ApiClient api,
        AgentConfig config,
        Func<DateTimeOffset>? now = null)
    {
        _store = store;
        _api = api;
        _config = config;
        _now = now ?? (() => DateTimeOffset.UtcNow);
    }

    /// <summary>
    /// Observes one foreground executable. Returns true when a first-use alert was sent.
    /// </summary>
    /// <param name="fullPath">From <c>Process.MainModule.FileName</c>; null when it cannot be read.</param>
    /// <param name="fileName">The executable's file name, always available.</param>
    /// <param name="displayName">Product name or file description, falling back to the file name.</param>
    /// <param name="ct">Cancellation.</param>
    public async Task<bool> ObserveAsync(
        string? fullPath,
        string fileName,
        string? displayName,
        CancellationToken ct = default)
    {
        var identity = AppFirstRunPolicy.Identity(fullPath, fileName);
        if (identity.Length == 0) return false;

        // The baseline is the set of things running when the family paired. One pass seeds it and
        // reports nothing; a baseline built later would page the parent about their own desktop.
        if (!_store.FirstRunSeedRecorded())
        {
            _store.RecordFirstRunSeed(new[] { identity });
            return false;
        }

        if (_store.FirstRunSeen(identity)) return false;

        // An update moves the path without changing the app: the same executable name under the same
        // install root is not news. Codex's review (finding 3) — the rule existed but nothing called it,
        // so every browser update would have paged the parent once per version.
        if (IsKnownAfterMove(identity, fullPath))
        {
            _store.RememberFirstRun(identity);
            return false;
        }

        var action = AppFirstRunPolicy.Decide(
            identity,
            Path.GetFileName(Environment.ProcessPath ?? string.Empty),
            seeded: true,
            alreadySeen: false,
            systemSurface: AppFirstRunPolicy.IsSystemSurface(fullPath));

        if (action == AppFirstRunPolicy.FirstRunAction.RememberSilently)
        {
            _store.RememberFirstRun(identity);
            return false;
        }

        if (action != AppFirstRunPolicy.FirstRunAction.Alert) return false;

        // The parent must never get an alert with no name: product name or description first, the file
        // name as the floor. The identity stays in metadata so the server can treat a package id or a
        // bare path as "no name" and send the NoName line.
        var label = (displayName ?? string.Empty).Trim();
        if (label.Length == 0) label = Path.GetFileNameWithoutExtension(fileName);

        // osra-security#159: the path stays on this device. The outbound metadata and the dedupe key use
        // an opaque, installation-scoped id derived from it, so no local path or account name leaves the
        // machine, while a retry still maps to the same server row (the salt is on disk).
        var opaque = AppFirstRunPolicy.OpaqueId(_store.FirstRunOpaqueSalt(), identity);

        var sent = await _api.PostAlert(new AlertDto
        {
            ChildId = _config.ChildId,
            DeviceId = _config.DeviceId,
            Severity = "info",
            Category = "app_first_used",
            Title = Title,
            Body = $"{label} was opened for the first time on this device",
            Metadata = new Dictionary<string, object>
            {
                ["packageId"] = opaque,
                ["appName"] = label,
            },
            DedupeKey = AppFirstRunPolicy.DedupeKey(opaque),
        }, ct).ConfigureAwait(false);

        // Remembered only after the POST was accepted, so a failure is retried on the next foreground
        // observation rather than lost.
        if (!sent) return false;
        _store.RememberFirstRun(identity);
        return true;
    }

    /// <summary>
    /// True when this path is an executable already known under another path in the same install root —
    /// an update, not a new app.
    /// </summary>
    private bool IsKnownAfterMove(string identity, string? fullPath)
    {
        var root = AppFirstRunPolicy.InstallRoot(fullPath);
        if (root is null) return false;
        foreach (var seen in _store.FirstRunIdentitySnapshot())
        {
            if (AppFirstRunPolicy.IsSameAppAfterMove(seen, identity, root)) return true;
        }
        return false;
    }
}
