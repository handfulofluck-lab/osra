namespace FamilyShield.Agent.Services;

/// <summary>
/// #1066 part C — runs <see cref="AppInstallReporter"/> on a timer so a new install reaches the parent
/// without waiting for a rule sync or a telemetry tick.
///
/// The cadence is deliberately slower than <see cref="ProcessMonitor"/>'s: an inventory read walks three
/// registry roots, and an install that is noticed within a few minutes is indistinguishable to a parent
/// from one noticed in five seconds.
/// </summary>
public sealed class AppInstallMonitor : BackgroundService
{
    /// <summary>How often the inventory is diffed.</summary>
    public static readonly TimeSpan Tick = TimeSpan.FromMinutes(5);

    private readonly ILogger<AppInstallMonitor> _log;
    private readonly LocalRuleStore _store;
    private readonly ApiClient _api;
    private readonly AgentConfig _config;
    private readonly IInstalledAppSource _source;

    /// <summary>Creates the monitor.</summary>
    /// <param name="source">The inventory; the registry reader in production, a fake in tests.</param>
    public AppInstallMonitor(
        ILogger<AppInstallMonitor> log,
        LocalRuleStore store,
        ApiClient api,
        AgentConfig config,
        IInstalledAppSource? source = null)
    {
        _log = log;
        _store = store;
        _api = api;
        _config = config;
        _source = source ?? new RegistryInstalledApps(InstallHives.Machine);
    }

    /// <inheritdoc />
    protected override async Task ExecuteAsync(CancellationToken stoppingToken)
    {
        // A short settle delay: pairing writes the config this reads, and the first pass seeds the
        // inventory. Starting before pairing would seed the machine and then see nothing as new.
        try
        {
            await Task.Delay(TimeSpan.FromSeconds(30), stoppingToken).ConfigureAwait(false);
        }
        catch (OperationCanceledException)
        {
            return;
        }

        var reporter = new AppInstallReporter(_source, _store, _api, _config);
        while (!stoppingToken.IsCancellationRequested)
        {
            try
            {
                // The agent's own install is filtered by label in the reader rather than by id here:
                // its uninstall key name is assigned by the installer, which is not settled yet
                // (#927 / #625), and a wrong constant would silently stop the filter working.
                var alerted = await reporter.RunOnceAsync(string.Empty, stoppingToken).ConfigureAwait(false);
                if (alerted > 0)
                {
                    _log.LogInformation("reported {Count} new install(s) to the parent", alerted);
                }
            }
            catch (OperationCanceledException) when (stoppingToken.IsCancellationRequested)
            {
                return;
            }
            catch (Exception ex)
            {
                // One failed pass is not fatal: the next one retries, and nothing was remembered.
                _log.LogWarning(ex, "install check failed; the next pass retries");
            }

            try
            {
                await Task.Delay(Tick, stoppingToken).ConfigureAwait(false);
            }
            catch (OperationCanceledException)
            {
                return;
            }
        }
    }
}
