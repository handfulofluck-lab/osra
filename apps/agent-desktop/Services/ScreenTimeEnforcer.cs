using System.Runtime.InteropServices;

namespace FamilyShield.Agent.Services;

/// <summary>Enforces the daily screen-time budget (topmost overlay) and the bedtime window (workstation lock).</summary>
public sealed class ScreenTimeEnforcer : BackgroundService
{
    private static readonly TimeSpan CheckInterval = TimeSpan.FromSeconds(60);

    private readonly ILogger<ScreenTimeEnforcer> _log;
    private readonly LocalRuleStore _store;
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
    public ScreenTimeEnforcer(ILogger<ScreenTimeEnforcer> log, LocalRuleStore store, ServiceLink service)
    {
        _log = log;
        _store = store;
        _service = service;
        ShowOverlay = (title, message) => LockOverlay.Show(LockReason.ScreenTime, title, message, service.CheckPinAsync);
    }

    /// <summary>Evaluates the rule set every 60 s until the worker stops; failures are logged, never thrown.</summary>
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

    private void Evaluate() => Evaluate(DateTime.Now);

    /// <summary>
    /// One enforcement pass at <paramref name="now"/>; internal so the gate is testable without
    /// waiting for the 60 s timer.
    /// </summary>
    internal void Evaluate(DateTime now)
    {
        if (_store.ServicePaused)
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

        var rules = _store.Current;
        if (rules is null) return;

        // Bedtime enforcement (WIN-02): lock workstation AND assert agent-owned PIN overlay
        var inBedtime = rules.BedtimeStart is { } bedtimeStart && rules.BedtimeEnd is { } bedtimeEnd &&
            TimeWindows.IsInWindow(TimeOnly.FromDateTime(now), bedtimeStart, bedtimeEnd);

        if (inBedtime)
        {
            _log.LogInformation("Bedtime window active ({Start}-{End}); locking workstation and asserting PIN overlay",
                rules.BedtimeStart, rules.BedtimeEnd);
            LockWorkstationAction();
            ShowOverlay(AgentStrings.AppName(), AgentStrings.OverlayBedtimeMessage());
            return;
        }

        // The service counts for the whole computer. This account's own store has no minutes in it.
        var counted = _service.ScreenTime is { } time && time.Day == DateOnly.FromDateTime(now) ? time : null;
        var limit = EffectiveLimit(rules, now.DayOfWeek, counted?.Bonus ?? _store.BonusMinutesOn(now));
        if (limit <= 0 || limit >= RuleSetSnapshot.NoDailyLimitMinutes)
        {
            HideOwnPage();
            return; // NOTE: <= 0 or >= 1440 (#1577) means no daily cap for today (bedtime above still applies).
        }

        var used = counted?.Used ?? _store.MinutesUsedToday();
        if (used >= limit)
        {
            _log.LogInformation("Screen-time limit reached: {Used}/{Limit} minutes; showing PIN overlay", used, limit);
            ShowOverlay(AgentStrings.AppName(), AgentStrings.OverlayScreenTimeMessage());
        }
        else
        {
            HideOwnPage();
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

    /// <summary>
    /// Effective cap for <paramref name="day"/>, including grants recorded for that day.
    /// </summary>
    internal static int EffectiveLimit(RuleSetSnapshot rules, DayOfWeek day, int bonusMinutes)
    {
        var baseline = rules.EffectiveDailyLimit(day);
        if (baseline <= 0) return 0;
        return (int)Math.Min(RuleSetSnapshot.NoDailyLimitMinutes, (long)baseline + Math.Max(0, bonusMinutes));
    }

    [DllImport("user32.dll")]
    private static extern bool LockWorkStation();
}
