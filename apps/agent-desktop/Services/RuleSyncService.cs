using System.Text.Json;

namespace FamilyShield.Agent.Services;

/// <summary>Polls rule updates and pending device commands from the backend every 60 s.</summary>
public sealed class RuleSyncService : BackgroundService
{
    private static readonly TimeSpan PollInterval = TimeSpan.FromSeconds(60);

    private readonly ILogger<RuleSyncService> _log;
    private readonly LocalRuleStore _store;
    private readonly ApiClient _api;
    private readonly AgentConfig _config;

    private readonly ITrayCommandSink? _tray;

    // Feature #20 test seam: production reads the NIC table; tests substitute a fake.
    internal Func<IReadOnlyList<TamperChecks.VpnInterfaceInfo>> VpnInterfacesReader = TamperChecks.ListInterfaces;

    // Feature #20: throttled to one per hour so a tunnel that stays up cannot spam the parent; internal set so tests can rewind the throttle window.
    internal DateTime LastVpnAlertUtc { get; set; } = DateTime.MinValue;

    /// <summary>Creates the sync service.</summary>
    public RuleSyncService(ILogger<RuleSyncService> log, LocalRuleStore store, ApiClient api, AgentConfig config,
        ITrayCommandSink? tray = null)
    {
        _log = log;
        _store = store;
        _api = api;
        _config = config;
        _tray = tray;
    }

    /// <summary>Syncs rules and dispatches commands until the worker stops; failures are logged, never thrown.</summary>
    protected override async Task ExecuteAsync(CancellationToken stoppingToken)
    {
        using var timer = new PeriodicTimer(PollInterval);
        try
        {
            // The service may have stopped halfway through letting go.
            if (_store.ProtectionEnded) LetGo();
            while (await timer.WaitForNextTickAsync(stoppingToken))
            {
                try
                {
                    await Tick(stoppingToken);
                }
                catch (Exception ex)
                {
                    _log.LogError(ex, "RuleSyncService tick failed");
                }
            }
        }
        catch (OperationCanceledException)
        {
            // normal shutdown
        }
    }

    internal async Task Tick(CancellationToken ct)
    {
        // Every time, also without a network: a tray that starts later may still hold the old rules.
        if (_store.ProtectionEnded) LetGo();
        var childId = _config.ChildId;
        if (string.IsNullOrEmpty(childId))
        {
            _log.LogWarning("ChildId not configured; skipping rule sync");
        }
        else
        {
            if (await SyncRules(childId, ct))
            {
                _log.LogDebug("Rule set synced for child {ChildId}", childId);
            }
            else
            {
                _log.LogWarning("Rule sync returned no rule set for child {ChildId}", childId);
            }
        }

        // Feature #1: merge the real blocklist pack into the local block store every cycle,
        // right after the rule set. A failed fetch keeps the previously downloaded lists
        // (built-in starter domains remain the last-resort fallback).
        try
        {
            var pack = await _api.GetBlocklists(ct);
            if (pack is not null)
            {
                _store.SyncBlocklists(pack);
                _log.LogDebug("Blocklist pack v{Version} synced", pack.Version);
            }
            else
            {
                _log.LogWarning("Blocklist pack fetch failed; keeping existing lists");
            }
        }
        catch (Exception ex)
        {
            _log.LogError(ex, "Blocklist sync failed");
        }

        var deviceId = _config.DeviceId;
        if (string.IsNullOrEmpty(deviceId))
        {
            _log.LogWarning("DeviceId not configured; skipping command poll");
            return;
        }

        var commands = await _api.GetCommands(deviceId, ct);
        OnPaused(commands.Paused);
        foreach (var command in commands.Value ?? [])
        {
            // An old lock or pause from before the end is thrown away. Bonus time isn't confirmed, so it stays waiting.
            if (!PausedAnswer.MayRun(_store.ProtectionEnded, command.Type)) continue;
            if (command.Type == "bonus_time" && !string.IsNullOrEmpty(command.Id))
            {
                var now = DateTime.Now;
                _store.RecordBonusCommand(deviceId, command.Id, BonusMinutesFor(command.Payload, command.IssuedAt, now), now);
            }
            else
            {
                Dispatch(command.Type, command.Payload, command.IssuedAt);
            }
        }
        foreach (var (commandId, applied) in _store.PendingBonusReceipts(deviceId))
        {
            if (!await _api.PostBonusReceipt(deviceId, commandId, applied, ct)) break;
            _store.CompleteBonusReceipt(deviceId, commandId, DateTime.Now);
        }

        // Feature #20: VPN detection rides the same 60 s cadence.
        try
        {
            CheckVpn();
        }
        catch (Exception ex)
        {
            _log.LogError(ex, "VPN check failed");
        }
    }

    /// <summary>Reads the rules and applies the answer; false when there were none.</summary>
    private async Task<bool> SyncRules(string childId, CancellationToken ct)
    {
        var answer = await _api.GetRules(childId, ct);
        OnPaused(answer.Paused);
        if (answer.Value is not { } rules) return false;
        rules.LocalProtectionEnded = false;
        rules.LocalNoRules = false;
        rules.LocalPairing = null;
        if (!_store.Sync(rules)) return true;
        if (_tray is not null)
            _ = _tray.SendAsync(new TrayMessage(TrayMessageKind.rules, JsonSerializer.SerializeToElement(_store.RulesForTray())));
        return true;
    }

    /// <summary>
    /// A 428 to a signed-in read. The mark ends protection on this computer; the parent's waiting safe commands run
    /// with or without it. No network, a timeout or any other status never gets here with an answer.
    /// </summary>
    private void OnPaused(PausedAnswer? answer)
    {
        if (answer is null) return;
        if (answer.ProtectionEnded && !_store.ProtectionEnded)
        {
            _log.LogInformation("Protection has ended; letting go of this computer");
            _store.EndProtection();
            LetGo();
        }
        foreach (var command in answer.ReleaseCommands) Dispatch(command.Type);
    }

    /// <summary>
    /// The tray's part. The rules go first, so it has no limit left when its screen closes. The web filter lets go by
    /// itself as soon as the store says so.
    /// </summary>
    private void LetGo()
    {
        if (_tray is not null)
        {
            _ = _tray.SendAsync(new TrayMessage(TrayMessageKind.rules,
                JsonSerializer.SerializeToElement(_store.RulesForTray())));
            _ = _tray.SendAsync(new TrayMessage(TrayMessageKind.unlock));
        }
    }

    /// <summary>One pass of the Feature #20 VPN check; internal so it is testable without a 60 s timer.</summary>
    internal void CheckVpn()
    {
        if (string.IsNullOrEmpty(_config.ChildId) || string.IsNullOrEmpty(_config.DeviceId)) return;
        if (_store.ServicePaused) return; // #2024: the filter is off, so there is nothing to bypass

        // Feature #20: an up tap/tun/wireguard interface means a VPN tunnel may route traffic
        // around the filter.
        try
        {
            foreach (var ni in VpnInterfacesReader())
            {
                if (!ni.IsUp || !TamperChecks.LooksLikeVpn(ni.Name, ni.Description)) continue;
                if ((DateTime.UtcNow - LastVpnAlertUtc) < TimeSpan.FromHours(1)) break;
                LastVpnAlertUtc = DateTime.UtcNow;
                _log.LogWarning("VPN tunnel interface active: {Name}; raising vpn_detected alert", ni.Name);
                _ = _api.PostAlert(new AlertDto
                {
                    ChildId = _config.ChildId,
                    DeviceId = _config.DeviceId,
                    Severity = "warning",
                    Category = "vpn_detected",
                    Title = "VPN active",
                    Body = "A VPN tunnel may be routing traffic around the filter",
                    Metadata = new Dictionary<string, object> { ["type"] = "vpn_interface", ["interface"] = ni.Name },
                });
                break;
            }
        }
        catch (Exception ex)
        {
            _log.LogError(ex, "VPN detection check failed");
        }
    }

    // NOTE: acking is handled server-side (commands are consumed by this GET), so no ack call is made here.
    // internal so the command→action mapping (Feature #11 pause/resume, #10 bonus_time, #22 wind_down)
    // is unit-testable.
    private static int BonusMinutesFor(JsonElement? payload, DateTimeOffset? issuedAt, DateTime observedAt) =>
        issuedAt is { } issued && issued.LocalDateTime.Date != observedAt.Date
            ? 0
            : TrayCommandRouter.ParseMinutes(payload);

    internal void Dispatch(string? type, JsonElement? payload = null, DateTimeOffset? issuedAt = null)
    {
        // #2024: a command that waited since before the pause. The ones that release, ring or refresh go on.
        if (_store.ServicePaused && type is ("lock" or "pause" or "wind_down" or "pause_internet"))
        {
            _log.LogInformation("Command: {Type} dropped, the family's plan is paused", type);
            return;
        }
        var routed = TrayCommandRouter.Route(new DeviceCommandDto { Type = type, Payload = payload });
        if (routed is not null)
        {
            if (_tray is not null) _ = _tray.SendAsync(routed);
            return;
        }
        switch (type)
        {
            case "pause_internet":
                // Feature #11: from now on no website resolves.
                _log.LogInformation("Command: pause_internet");
                _store.SetPaused(true);
                break;
            case "resume_internet":
                _log.LogInformation("Command: resume_internet");
                _store.SetPaused(false);
                break;
            case "sos_clear":
                // NOTE: SOS state lives server-side; there is no local SOS UI to clear on desktop.
                _log.LogInformation("Command: sos_clear (no-op locally)");
                break;
            case "stop_ring":
                // The ring stops by itself after five tones.
                _log.LogInformation("Command: stop_ring (no-op locally)");
                break;
            case "bonus_time":
            {
                var now = DateTime.Now;
                _store.AddBonusMinutes(BonusMinutesFor(payload, issuedAt, now), now);
                break;
            }
            case "rules_updated":
                _log.LogInformation("Command: rules_updated; re-syncing");
                _ = RefreshRulesAsync();
                break;
            default:
                _log.LogWarning("Unknown device command: {Type}", type);
                break;
        }
    }

    private async Task RefreshRulesAsync()
    {
        try
        {
            var childId = _config.ChildId;
            if (string.IsNullOrEmpty(childId)) return;
            await SyncRules(childId, CancellationToken.None);
            var pack = await _api.GetBlocklists();
            if (pack is not null) _store.SyncBlocklists(pack);
            else _log.LogWarning("Blocklist pack fetch failed during rules_updated; keeping existing lists");
        }
        catch (Exception ex)
        {
            _log.LogError(ex, "rules_updated re-sync failed");
        }
    }
}
