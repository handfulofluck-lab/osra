using System.Text.Json;

namespace FamilyShield.Agent.Services;

public interface ITrayCommandSink
{
    Task SendAsync(TrayMessage message, CancellationToken cancellationToken = default);

    /// <summary>True when everybody who is signed in at the screen sees the lock page in front, as of the last moments.</summary>
    bool LockPageInFront => false;

    /// <summary>The same, and null while it says nothing about a lock: nobody is signed in, Windows shows its own page, or the PIN has opened ours.</summary>
    bool? LockPageHolds => LockPageInFront;

    /// <summary>Somebody's page is in front, but another program keeps taking it away.</summary>
    bool LockPageDisturbed => false;

    /// <summary>What the parent PIN has opened, with the reports that the server hasn't confirmed. Only the service has it.</summary>
    PinOpenings? Openings => null;
}

public static class TrayCommandRouter
{
    public static TrayMessage? Route(DeviceCommandDto command)
    {
        return command.Type switch
        {
            "lock" => new TrayMessage(TrayMessageKind.@lock),
            "unlock" => new TrayMessage(TrayMessageKind.unlock),
            "pause" => new TrayMessage(TrayMessageKind.pause),
            "resume" => new TrayMessage(TrayMessageKind.resume),
            "ring" => new TrayMessage(TrayMessageKind.ring),
            "wind_down" when ParseMinutes(command.Payload) > 0 =>
                new TrayMessage(TrayMessageKind.wind_down,
                    JsonSerializer.SerializeToElement(new { minutes = ParseMinutes(command.Payload) })),
            _ => null,
        };
    }

    public static int ParseMinutes(JsonElement? payload)
    {
        if (payload is not { ValueKind: JsonValueKind.Object } element ||
            !element.TryGetProperty("minutes", out var minutes)) return 0;
        return minutes.ValueKind switch
        {
            JsonValueKind.Number when minutes.TryGetInt32(out var n) => n,
            JsonValueKind.String when int.TryParse(minutes.GetString(), out var s) => s,
            _ => 0,
        };
    }
}

public sealed class TrayUserActions
{
    private readonly ServiceLink _service;
    private readonly LocalRuleStore _store;
    private readonly ILogger<TrayUserActions> _log;
    private CancellationTokenSource? _windDownCts;
    private bool _pinRefusalLogged;

    internal Action<string, string> ShowOverlay;
    internal Action HideOverlay = LockOverlay.HideAll;
    internal Action RingAction = Ring;
    internal Func<TimeSpan, CancellationToken, Task> Delay = Task.Delay;
    internal Action<bool> SosResult = _ => { };
    internal string? LastArmRefusal { get; private set; }

    public TrayUserActions(ServiceLink service, LocalRuleStore store, ILogger<TrayUserActions> log)
    {
        _service = service;
        ShowOverlay = (title, message) => LockOverlay.Show(LockReason.Parent, title, message, service.CheckPinAsync, service.OpenAsync);
        _store = store;
        _log = log;
    }

    public async Task HandleAsync(TrayMessage message, CancellationToken cancellationToken = default)
    {
        switch (message.Kind)
        {
            case TrayMessageKind.rules:
                var rules = message.Payload!.Value.Deserialize<RuleSetDto>();
                if (rules is not null) _store.Sync(rules);
                break;
            case TrayMessageKind.@lock:
                if (HasParentPin("lock"))
                    ShowOverlay(AgentStrings.OverlayLockedTitle(), AgentStrings.OverlayLockedMessage());
                break;
            case TrayMessageKind.pause:
                if (HasParentPin("pause"))
                    ShowOverlay(AgentStrings.OverlayPausedTitle(), AgentStrings.OverlayPausedMessage());
                break;
            case TrayMessageKind.unlock:
            case TrayMessageKind.resume:
                CancelWindDown();
                HideOverlay();
                break;
            case TrayMessageKind.ring:
                _ = Task.Run(RingAction, cancellationToken);
                break;
            case TrayMessageKind.sos_result:
                SosResult(message.Payload!.Value.GetProperty("accepted").GetBoolean());
                break;
            case TrayMessageKind.wind_down:
                var minutes = TrayCommandRouter.ParseMinutes(message.Payload);
                if (minutes <= 0) return;
                if (!HasParentPin("wind_down")) return;
                _windDownCts?.Cancel();
                _windDownCts?.Dispose();
                _windDownCts = CancellationTokenSource.CreateLinkedTokenSource(cancellationToken);
                _ = WindDownAfterAsync(minutes, _windDownCts.Token);
                break;
        }
        await Task.CompletedTask;
    }

    private bool HasParentPin(string action)
    {
        if (_service.PinSet)
        {
            LastArmRefusal = null;
            _pinRefusalLogged = false;
            return true;
        }
        LastArmRefusal = action;
        if (!_pinRefusalLogged)
        {
            _pinRefusalLogged = true;
            _log.LogError("Refusing to {Action}: the service has not said that a parent PIN is set.", action);
        }
        return false;
    }

    private void CancelWindDown()
    {
        _windDownCts?.Cancel();
        _windDownCts?.Dispose();
        _windDownCts = null;
    }

    private async Task WindDownAfterAsync(int minutes, CancellationToken cancellationToken)
    {
        try
        {
            await Delay(TimeSpan.FromMinutes(minutes), cancellationToken);
        }
        catch (OperationCanceledException)
        {
            return;
        }
        if (HasParentPin("wind_down")) ShowOverlay(AgentStrings.AppName(), AgentStrings.OverlayWindDownMessage());
    }

    private static void Ring()
    {
        for (var i = 0; i < 5; i++)
        {
            try { Console.Beep(880, 400); } catch (Exception) { }
            Thread.Sleep(600);
        }
    }
}
