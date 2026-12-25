namespace FamilyShield.Agent.Services;

/// <summary>#1133: shows the pairing window when the service says that this computer is not paired.</summary>
public sealed class TrayPairing : BackgroundService
{
    /// <summary>What the tray returns when the window was closed without pairing.</summary>
    public const int CancelledExitCode = 2;

    // Without a pairing file the window comes even if the service says nothing; it then says that OSRA Kids isn't answering.
    internal TimeSpan WaitForService = TimeSpan.FromSeconds(3);
    internal Func<ServiceLink, Task<bool>> ShowDialog = PairingDialog.ShowAsync;

    private readonly ServiceLink _link;
    private readonly IHostApplicationLifetime _lifetime;
    private readonly ILogger<TrayPairing> _log;

    public TrayPairing(ServiceLink link, IHostApplicationLifetime lifetime, ILogger<TrayPairing> log)
    {
        _link = link;
        _lifetime = lifetime;
        _log = log;
    }

    protected override async Task ExecuteAsync(CancellationToken stoppingToken)
    {
        try
        {
            await _link.Known.WaitAsync(_link.PairingFileExists ? Timeout.InfiniteTimeSpan : WaitForService, stoppingToken);
        }
        catch (TimeoutException) { }
        catch (OperationCanceledException)
        {
            return;
        }
        if (_link.SaysPaired.IsCompleted || await ShowDialog(_link)) return;
        _log.LogWarning("Pairing cancelled; the tray will not run unpaired.");
        Environment.ExitCode = CancelledExitCode;
        _lifetime.StopApplication();
    }
}
