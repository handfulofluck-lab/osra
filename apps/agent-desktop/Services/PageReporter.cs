using System.Text.Json;

namespace FamilyShield.Agent.Services;

/// <summary>
/// Tells the service once a second whether a lock page is open and in front. The question goes through the page's own
/// thread, so a page that hangs sends nothing, and the service notices the silence.
/// </summary>
public sealed class PageReporter : BackgroundService
{
    private static readonly TimeSpan Interval = TimeSpan.FromSeconds(1);
    private readonly ITrayCommandSink _sink;
    private readonly ILogger<PageReporter> _log;

    internal Func<(bool Open, bool InFront)> Look = LockOverlay.Look;
    internal Func<bool> WindowsOwn = ScreenFront.IsClosedToUs;

    public PageReporter(ITrayCommandSink sink, ILogger<PageReporter> log)
    {
        _sink = sink;
        _log = log;
        LockOverlay.KeysWereLost = line => _log.LogWarning("{Line}", line);
    }

    protected override async Task ExecuteAsync(CancellationToken stoppingToken)
    {
        using var timer = new PeriodicTimer(Interval);
        try
        {
            while (await timer.WaitForNextTickAsync(stoppingToken))
            {
                try
                {
                    await Report(stoppingToken);
                }
                catch (Exception ex) when (ex is not OperationCanceledException)
                {
                    _log.LogDebug(ex, "Could not look at the lock page");
                }
            }
        }
        catch (OperationCanceledException)
        {
            // normal shutdown
        }
    }

    internal async Task Report(CancellationToken cancellationToken)
    {
        var (open, inFront) = await Task.Run(Look, cancellationToken).WaitAsync(cancellationToken);
        var windowsOwn = !inFront && WindowsOwn();
        await _sink.SendAsync(new TrayMessage(TrayMessageKind.page,
            JsonSerializer.SerializeToElement(new { open, inFront, windowsOwn })), cancellationToken);
    }
}
