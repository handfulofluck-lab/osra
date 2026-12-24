using System.Diagnostics;
using System.Text.Json;
using Microsoft.Extensions.Hosting;
using Microsoft.Extensions.Logging;

namespace FamilyShield.Agent.Services;

/// <summary>
/// #1066 part C — sends the child's own registry inventory to the service.
///
/// This runs only in the per-user tray (`DesktopRuntime.AddTray`), because `HKCU` means "the user running
/// this process": in the LocalSystem service host it is the service account's hive, and a per-user install
/// in the child's session would be invisible (#1722 review, point 1). The service keeps the machine-wide
/// picture; this keeps the user one, and the decision merges them where the alerts are sent.
///
/// **A partial read is sent as nothing at all, not as a shorter list.** That is the whole contract: a
/// shorter list would read as "these apps were uninstalled", and the next complete tick would page the
/// parent about each of them coming back.
/// </summary>
public sealed class UserInstallSender : BackgroundService
{
    /// <summary>How often the child's inventory is re-read. Two missed ticks make the service treat it as stale.</summary>
    public static readonly TimeSpan Interval = TimeSpan.FromMinutes(5);

    private readonly ITrayCommandSink _sink;
    private readonly ILogger<UserInstallSender> _log;
    private readonly IInstalledAppSource _source;
    private readonly Func<int> _sessionId;
    private readonly Func<DateTimeOffset> _now;

    /// <summary>Creates the sender.</summary>
    /// <param name="sink">The pipe to the service.</param>
    /// <param name="log">Logger.</param>
    /// <param name="source">The per-user inventory; `InstallHives.User` in production, a fake in tests.</param>
    /// <param name="sessionId">The Windows session id, so a user switch is visible to the service.</param>
    /// <param name="now">Clock, so a test can pin the timestamp it sends.</param>
    public UserInstallSender(
        ITrayCommandSink sink,
        ILogger<UserInstallSender> log,
        IInstalledAppSource? source = null,
        Func<int>? sessionId = null,
        Func<DateTimeOffset>? now = null)
    {
        _sink = sink;
        _log = log;
        _source = source ?? new RegistryInstalledApps(InstallHives.User);
        _sessionId = sessionId ?? (() => Process.GetCurrentProcess().SessionId);
        _now = now ?? (() => DateTimeOffset.UtcNow);
    }

    /// <inheritdoc />
    protected override async Task ExecuteAsync(CancellationToken stoppingToken)
    {
        while (!stoppingToken.IsCancellationRequested)
        {
            try
            {
                var inventory = _source.Read();
                if (inventory.Complete)
                {
                    // #1722 review: one snapshot may need several frames. One transfer id, numbered parts;
                    // the service applies nothing until every part of a transfer has arrived.
                    var chunks = UserInstallChunker.Split(inventory.Apps);
                    var transferId = Guid.NewGuid().ToString("N");
                    var at = _now().ToString("O");
                    var session = _sessionId();
                    for (var part = 0; part < chunks.Count; part++)
                    {
                        await _sink.SendAsync(new TrayMessage(TrayMessageKind.user_installs,
                            JsonSerializer.SerializeToElement(new
                            {
                                transferId,
                                part,
                                parts = chunks.Count,
                                apps = chunks[part].Select(app => new { id = app.Id, label = app.Label, exe = app.InstallPath }).ToList(),
                                at,
                                session,
                            })), stoppingToken).ConfigureAwait(false);
                    }
                }
                else
                {
                    // Count, not content: the review's rule that no registry value reaches a log line.
                    _log.LogInformation("user inventory read was partial; nothing sent this tick");
                }
            }
            catch (OperationCanceledException) when (stoppingToken.IsCancellationRequested)
            {
                return;
            }
            catch (Exception ex)
            {
                // The pipe is often not up yet (the service starts first); the next tick retries.
                _log.LogDebug(ex, "user inventory send failed; the next tick retries");
            }

            try
            {
                await Task.Delay(Interval, stoppingToken).ConfigureAwait(false);
            }
            catch (OperationCanceledException)
            {
                return;
            }
        }
    }
}
