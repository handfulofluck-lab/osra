using System.Runtime.InteropServices;

namespace FamilyShield.Agent.Services;

/// <summary>Shows the page that the service says is due: the used-up day (topmost overlay) or bedtime (workstation lock too).</summary>
public sealed class ScreenTimeEnforcer : BackgroundService
{
    private static readonly TimeSpan CheckInterval = TimeSpan.FromSeconds(60);

    private readonly ILogger<ScreenTimeEnforcer> _log;
    private readonly ServiceLink _service;
    private bool _pinRefusalLogged;

    // Test seams: production shows/hides the real overlay; tests capture the calls instead of
    // starting the WinForms message loop.
    internal Action<string, string> ShowOverlay;
    internal Action HideOverlay = LockOverlay.HideAll;
    internal Action HideOwnPage = () => LockOverlay.Hide(LockReason.ScreenTime);

    // Test seam: tests must never lock the developer's real Windows session.
    internal Action LockWorkstationAction = () => LockWorkStation();

    /// <summary>The last action refused for want of a parent PIN, or null.</summary>
    internal string? LastArmRefusal { get; private set; }

    /// <summary>Creates the enforcer.</summary>
    public ScreenTimeEnforcer(ILogger<ScreenTimeEnforcer> log, ServiceLink service)
    {
        _log = log;
        _service = service;
        ShowOverlay = (title, message) => LockOverlay.Show(LockReason.ScreenTime, title, message, service.CheckPinAsync, service.OpenAsync);
    }

    /// <summary>Asks what is due every 60 s until the worker stops; failures are logged, never thrown.</summary>
    protected override async Task ExecuteAsync(CancellationToken stoppingToken)
    {
        try
        {
            using var timer = new PeriodicTimer(CheckInterval);
            while (await timer.WaitForNextTickAsync(stoppingToken))
            {
                try
                {
                    Evaluate();
                }
                catch (Exception ex)
                {
                    _log.LogError(ex, "ScreenTimeEnforcer evaluation failed");
                }
            }
        }
        catch (OperationCanceledException)
        {
            // normal shutdown
        }
        catch (Exception ex)
        {
            _log.LogError(ex, "ScreenTimeEnforcer failed unexpectedly");
        }
    }

    /// <summary>One pass; internal so it is testable without waiting for the timer.</summary>
    internal void Evaluate()
    {
        var due = _service.PageDue;
        if (due == PageDue.released)
        {
            HideOverlay(); // #2024
            return;
        }

        if (!HasParentPin())
        {
            // Audit finding 1: with no PIN there is nothing that only a parent can dismiss, so a
            // bedtime/screen-time lock must not arm. Clear any overlay left from an earlier PIN.
            HideOverlay();
            return;
        }

        switch (due)
        {
            case null:
                break; // the service has not said anything yet, so the page stays as it is
            case PageDue.bedtime:
                _log.LogInformation("Bedtime; locking workstation and asserting PIN overlay");
                LockWorkstationAction();
                ShowOverlay(AgentStrings.AppName(), AgentStrings.OverlayBedtimeMessage());
                break;
            case PageDue.used_up:
                _log.LogInformation("The time of the day is used up; showing PIN overlay");
                ShowOverlay(AgentStrings.AppName(), AgentStrings.OverlayScreenTimeMessage());
                break;
            default:
                HideOwnPage();
                break;
        }
    }

    /// <summary>
    /// Asks whether the service has a parent PIN; a missing PIN refuses to arm and is logged once per
    /// run (not once per 60 s tick) so the reason is visible without flooding the console.
    /// </summary>
    private bool HasParentPin()
    {
        if (_service.PinSet)
        {
            LastArmRefusal = null;
            _pinRefusalLogged = false;
            return true;
        }

        LastArmRefusal = "screen_time";
        if (!_pinRefusalLogged)
        {
            _pinRefusalLogged = true;
            _log.LogError(
                "Refusing to arm bedtime/screen-time: the service has not said that a parent PIN is set; " +
                "pair the device to establish a {Min}-{Max} digit parent PIN.",
                ParentPinPolicy.MinLength, ParentPinPolicy.MaxLength);
        }
        return false;
    }

    [DllImport("user32.dll")]
    private static extern bool LockWorkStation();
}
