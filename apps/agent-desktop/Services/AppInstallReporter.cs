namespace FamilyShield.Agent.Services;

/// <summary>
/// #1066 part C — turns one pass over the installed inventory into at most one alert per new app.
///
/// The decision itself is <see cref="AppInstallPolicy"/>; this class is the plumbing around it, kept
/// separate so the plumbing can be tested against a fake inventory and a fake API. It never invents an
/// app, never alerts twice for the same one inside the throttle window, and never lets an unseeded
/// agent page the parent about the whole machine.
///
/// Two inventories feed it, and they are deliberately not merged into one number: the machine-wide
/// registry the service can read, and the per-user registry only the child's own session can read
/// (#1722 review, point 1).
/// </summary>
public sealed class AppInstallReporter
{
    private const string Title = "New app installed";

    private readonly IInstalledAppSource _source;
    private readonly LocalRuleStore _store;
    private readonly ApiClient _api;
    private readonly AgentConfig _config;
    private readonly Func<DateTimeOffset> _now;

    /// <summary>
    /// How many installed apps could not be seeded for first use, because their uninstall entry declares
    /// no executable. Set by the seeding pass, read by the monitor's log line.
    /// </summary>
    public int UnresolvableFirstRunSeeds { get; private set; }

    /// <summary>Creates a reporter.</summary>
    /// <param name="now">Clock, so the throttle can be tested without waiting a day.</param>
    public AppInstallReporter(
        IInstalledAppSource source,
        LocalRuleStore store,
        ApiClient api,
        AgentConfig config,
        Func<DateTimeOffset>? now = null)
    {
        _source = source;
        _store = store;
        _api = api;
        _config = config;
        _now = now ?? (() => DateTimeOffset.UtcNow);
    }

    /// <summary>What one attempt ended as, so a caller can tell a retry from a silent decision.</summary>
    private enum Attempt
    {
        /// <summary>No alert was due: known, seeded, inside the throttle, or not the agent's business.</summary>
        Silent,

        /// <summary>An alert was accepted by the server.</summary>
        Sent,

        /// <summary>An alert was due and the POST failed, so the event stays pending.</summary>
        Failed,
    }

    /// <summary>
    /// Runs one pass over the machine-wide inventory. Returns how many installs were alerted.
    ///
    /// **The first pass after pairing seeds and reports nothing.** That is the "seed at pairing" rule:
    /// the alternative — alerting on everything installed before the parent paired — would page them
    /// about their own machine. The cost is that an app installed between pairing and this first pass
    /// is treated as existing, which is the false-negative side of the trade and the safe one.
    /// </summary>
    public async Task<int> RunOnceAsync(string selfPackageId, CancellationToken ct = default)
    {
        var inventory = _source.Read();
        var installed = inventory.Apps;
        var present = installed.Select(app => app.Id).Where(id => !string.IsNullOrWhiteSpace(id)).ToList();

        if (!_store.InstallSeedRecorded())
        {
            // A partial read must not become the baseline: an app it happened to miss would then look
            // newly installed a minute later, and the parent would be told about software that was
            // always there. Wait for a complete pass.
            if (!inventory.Complete) return 0;
            _store.RecordInstallSeed(present);
            _store.RecordInstallScan(present);

            // #1722 review point 3: the first-use baseline is the same pairing moment, built from the
            // same inventory. #1066 requires that an app already on the machine is not news when it is
            // first opened, and seeding only the first foreground process misses every one of those.
            // An entry with no declared executable cannot be seeded — there is no path to key it on — so
            // it is counted and said out loud rather than guessed at.
            var seedable = installed.Where(app => !string.IsNullOrWhiteSpace(app.InstallPath)).ToList();
            _store.RecordFirstRunSeed(seedable.Select(app =>
                AppFirstRunPolicy.Identity(app.InstallPath, Path.GetFileName(app.InstallPath!))));
            UnresolvableFirstRunSeeds = installed.Count - seedable.Count;
            return 0;
        }

        // An install is an appearance, not a presence: an app in both pictures has not been installed, so
        // it is never news however long it stays. Codex's finding 2 on #1722 — without this, a
        // continuously present app alerts again once the throttle window expires.
        var previousScan = _store.InstallPreviousScan();
        // Every session's baseline: two can be live at once with fast user switching.
        var userSnapshots = _store.ReadUserInstallSnapshots();
        var userIds = new HashSet<string>(
            userSnapshots.Values.SelectMany(snapshot => snapshot.Ids), StringComparer.OrdinalIgnoreCase);

        var alerted = 0;
        var unsettled = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        foreach (var app in installed)
        {
            if (string.IsNullOrWhiteSpace(app.Id)) continue;
            // Present in either picture: not an appearance. A stale user snapshot still counts as
            // "was there", because that is evidence of the past, not a claim about now.
            if (previousScan.Contains(app.Id) || userIds.Contains(app.Id)) continue;
            // Seeded apps are never news. An app that alerted is *not* skipped here: the throttle below
            // decides whether its reinstall is a new event.
            if (_store.InstallSeededKnown(app.Id)) continue;
            // Defence in depth: the reader drops entries with no display name, but an id with a blank
            // label must never become a page that reads as a package id.
            if (string.IsNullOrWhiteSpace(app.Label)) continue;

            var attempt = await ReportIfNewsAsync(app, selfPackageId, ct).ConfigureAwait(false);
            if (attempt == Attempt.Failed) unsettled.Add(app.Id);
            else if (attempt == Attempt.Sent) alerted++;
        }

        // Recorded after the loop, minus anything whose POST failed: those must look new again on the
        // next pass so the alert is retried rather than silently dropped. A partial read records
        // nothing at all — absence from a failed read is not a removal (#1722 review, point 1).
        if (!inventory.Complete) return alerted;
        _store.RecordInstallScan(present.Where(id => !unsettled.Contains(id)));

        // An app that vanished after a failed POST is not a pending event any more; without this the
        // moment it was first seen would outlive the install. "Vanished" means gone from the machine
        // inventory AND from the user snapshot: a user-only app is never in the machine list, and a
        // machine-only scan must not clear its pending event (Codex, 7692493254).
        var presentIds = new HashSet<string>(present, StringComparer.OrdinalIgnoreCase);
        foreach (var userId in userIds) presentIds.Add(userId);
        foreach (var id in _store.InstallPendingIds())
        {
            if (!presentIds.Contains(id)) _store.ClearInstallPending(id);
        }
        return alerted;
    }

    /// <summary>
    /// Handles one per-user inventory the child's session sent over the pipe. Returns how many installs
    /// were alerted.
    ///
    /// The rules differ from the machine pass in one way only: the first snapshot after a session change
    /// **seeds instead of alerting**. A new Windows session means the inventory belongs to someone else,
    /// and paging the parent about every app that account already had would be noise, not news.
    /// </summary>
    /// <param name="apps">What the user's own registry held.</param>
    /// <param name="session">The Windows session id that sent it.</param>
    /// <param name="userSid">
    /// The authenticated SID of the session (from the tray pipe, not the payload), turned into a local
    /// opaque key that never leaves the device. Same session id after a different logon is a different
    /// baseline (Codex 7695455910).
    /// </param>
    /// <param name="at">When the sender read it.</param>
    /// <param name="complete">False when the sender's own read was partial.</param>
    /// <param name="selfPackageId">The agent's own id, never news.</param>
    /// <param name="ct">Cancellation.</param>
    public async Task<int> ObserveUserInventoryAsync(
        IReadOnlyList<InstalledApp> apps,
        int session,
        string userSid,
        DateTimeOffset at,
        bool complete,
        string selfPackageId,
        CancellationToken ct = default)
    {
        var ids = apps.Where(app => !string.IsNullOrWhiteSpace(app.Id))
            .Select(app => app.Id.Trim().ToLowerInvariant())
            .ToHashSet(StringComparer.OrdinalIgnoreCase);
        var userKey = AppInstallPolicy.UserKey(_store.FirstRunOpaqueSalt(), userSid);

        // Before pairing nothing is news, and nothing is remembered.
        if (!_store.InstallSeedRecorded())
        {
            if (complete) _store.RecordUserInstallSnapshot(ids, at, session, userKey);
            return 0;
        }

        // The baseline is per session and per user: another session or another logon on the same
        // numeric session must never replace this one's, or a live session swallows genuine new
        // installs and a new user inherits the previous user's picture (Codex 7694879160, 7695455910).
        var previous = _store.ReadUserInstallSnapshot(session, userKey);
        var newSession = previous is null;
        var previousIds = previous?.Ids ?? (IReadOnlySet<string>)new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        var machineScan = _store.InstallPreviousScan();

        var alerted = 0;
        if (!newSession)
        {
            foreach (var app in apps)
            {
                if (string.IsNullOrWhiteSpace(app.Id)) continue;
                if (machineScan.Contains(app.Id)) continue;
                // Known from the previous snapshot is not enough when the previous POST failed: its
                // pending event is still on disk, so it is retried with the original first-seen key
                // (Codex, 7692493254). A successful alert cleared the pending entry, so it stays quiet.
                var pending = _store.InstallPendingSince(app.Id) is not null;
                if (previousIds.Contains(app.Id) && !pending) continue;
                if (_store.InstallSeededKnown(app.Id)) continue;
                if (string.IsNullOrWhiteSpace(app.Label)) continue;
                var attempt = await ReportIfNewsAsync(app, selfPackageId, ct).ConfigureAwait(false);
                if (attempt == Attempt.Sent) alerted++;
            }
        }

        // A partial read never replaces the snapshot: the ids it missed would come back as appearances.
        if (complete) _store.RecordUserInstallSnapshot(ids, at, session, userKey);
        return alerted;
    }

    /// <summary>One decision, one POST. Shared by the machine pass and the per-user snapshot.</summary>
    private async Task<Attempt> ReportIfNewsAsync(InstalledApp app, string selfPackageId, CancellationToken ct)
    {
        // One event, one identity: a retry keeps the moment the appearance was first seen, so a POST
        // the server accepted whose response was lost lands on the same dedupe key, not a second row.
        var at = _store.InstallPendingSince(app.Id) ?? _now();
        _store.RecordInstallPending(app.Id, at);

        var action = AppInstallPolicy.Decide(
            app.Id,
            selfPackageId,
            seeded: true,
            alreadyKnown: false,
            lastAlertAt: _store.InstallLastAlert(app.Id),
            now: at);

        // Inside the throttle: nothing is written, because the last-alert moment already makes the next
        // pass reach the same decision, and writing here would make a reinstall never news again.
        if (action == AppInstallPolicy.InstallAction.RememberSilently) return Attempt.Silent;
        if (action != AppInstallPolicy.InstallAction.Alert) return Attempt.Silent;

        var sent = await _api.PostAlert(new AlertDto
        {
            ChildId = _config.ChildId,
            DeviceId = _config.DeviceId,
            Severity = "info",
            Category = "install_request",
            Title = Title,
            // The label is what a parent reads; the id is detail. The server rejects a label that is
            // only the id (the Bureau's rule), so an app whose label is missing never got here.
            Body = $"{app.Label} ({app.Id}) was installed on this device",
            Metadata = new Dictionary<string, object>
            {
                ["packageId"] = app.Id,
                ["appName"] = app.Label,
            },
            DedupeKey = AppInstallPolicy.DedupeKey(app.Id, at),
        }, ct).ConfigureAwait(false);

        if (!sent) return Attempt.Failed;

        _store.RememberInstall(app.Id, at);
        _store.ClearInstallPending(app.Id);
        return Attempt.Sent;
    }
}
