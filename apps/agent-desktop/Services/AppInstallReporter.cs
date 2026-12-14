namespace FamilyShield.Agent.Services;

/// <summary>
/// #1066 part C — turns one pass over the installed inventory into at most one alert per new app.
///
/// The decision itself is <see cref="AppInstallPolicy"/>; this class is the plumbing around it, kept
/// separate so the plumbing can be tested against a fake inventory and a fake API. It never invents an
/// app, never alerts twice for the same one inside the throttle window, and never lets an unseeded
/// agent page the parent about the whole machine.
/// </summary>
public sealed class AppInstallReporter
{
    private const string Title = "New app installed";

    private readonly IInstalledAppSource _source;
    private readonly LocalRuleStore _store;
    private readonly ApiClient _api;
    private readonly AgentConfig _config;
    private readonly Func<DateTimeOffset> _now;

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

    /// <summary>
    /// Runs one pass. Returns how many installs were alerted.
    ///
    /// **The first pass after pairing seeds and reports nothing.** That is the "seed at pairing" rule:
    /// the alternative — alerting on everything installed before the parent paired — would page them
    /// about their own machine. The cost is that an app installed between pairing and this first pass
    /// is treated as existing, which is the false-negative side of the trade and the safe one.
    /// </summary>
    public async Task<int> RunOnceAsync(string selfPackageId, CancellationToken ct = default)
    {
        var installed = _source.Read();
        var present = installed.Select(app => app.Id).Where(id => !string.IsNullOrWhiteSpace(id)).ToList();

        if (!_store.InstallSeedRecorded())
        {
            _store.RecordInstallSeed(present);
            _store.RecordInstallScan(present);
            return 0;
        }

        // An install is an appearance, not a presence: an app in both scans has not been installed, so it
        // is never news however long it stays. Codex's finding 2 on #1722 — without this, a continuously
        // present app alerts again once the throttle window expires.
        var previousScan = _store.InstallPreviousScan();

        var alerted = 0;
        var unsettled = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        foreach (var app in installed)
        {
            if (string.IsNullOrWhiteSpace(app.Id)) continue;
            if (previousScan.Contains(app.Id)) continue;
            // Seeded apps are never news. An app that alerted is *not* skipped here: the throttle below
            // decides whether its reinstall is a new event.
            if (_store.InstallSeededKnown(app.Id)) continue;
            // Defence in depth: the reader drops entries with no display name, but an id with a blank
            // label must never become a page that reads as a package id.
            if (string.IsNullOrWhiteSpace(app.Label)) continue;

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

            if (action == AppInstallPolicy.InstallAction.RememberSilently)
            {
                // Inside the throttle. Nothing is written: the last-alert moment already makes the next
                // pass reach the same decision, and writing here would make a reinstall never news again.
                continue;
            }

            if (action != AppInstallPolicy.InstallAction.Alert) continue;

            var sent = await _api.PostAlert(new AlertDto
            {
                ChildId = _config.ChildId,
                DeviceId = _config.DeviceId,
                Severity = "info",
                Category = "install_request",
                Title = Title,
                // The label is what a parent reads; the id is detail. The server rejects a label that
                // is only the id (the Bureau's rule), so an app whose label is missing never got here.
                Body = $"{app.Label} ({app.Id}) was installed on this device",
                Metadata = new Dictionary<string, object>
                {
                    ["packageId"] = app.Id,
                    ["appName"] = app.Label,
                },
                DedupeKey = AppInstallPolicy.DedupeKey(app.Id, at),
            }, ct).ConfigureAwait(false);

            if (!sent)
            {
                // Not remembered, and not recorded as seen in this scan either: a failed POST is retried
                // on the next pass rather than lost.
                unsettled.Add(app.Id);
                continue;
            }

            _store.RememberInstall(app.Id, at);
            _store.ClearInstallPending(app.Id);
            alerted++;
        }

        // Recorded after the loop, minus anything whose POST failed: those must look new again on the
        // next pass so the alert is retried rather than silently dropped.
        _store.RecordInstallScan(present.Where(id => !unsettled.Contains(id)));

        // An app that vanished after a failed POST is not a pending event any more; without this the
        // moment it was first seen would outlive the install.
        var presentIds = new HashSet<string>(present, StringComparer.OrdinalIgnoreCase);
        foreach (var id in _store.InstallPendingIds())
        {
            if (!presentIds.Contains(id)) _store.ClearInstallPending(id);
        }
        return alerted;
    }
}
