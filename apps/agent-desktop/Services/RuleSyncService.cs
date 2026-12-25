using System.Runtime.InteropServices;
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

    // Feature #19/#20 test seams (same pattern as Delay): production defaults touch the registry /
    // status flag / NIC table; tests substitute fakes.
    internal Func<string, object?> ReadRegistryValue = TamperChecks.RegistryReader;
    internal Func<bool> ProxyRunningReader = () => AgentStatus.ProxyRunning;
    internal Func<IReadOnlyList<TamperChecks.VpnInterfaceInfo>> VpnInterfacesReader = TamperChecks.ListInterfaces;
    internal Action EnsureProxyEnforced = () => WebFilterProxy.EnsureSystemProxy();
    internal Action ReleaseProxy = () => WebFilterProxy.ReleaseSystemProxy();

    // Feature #19/#20: each alert family is throttled to one per hour so a persistent tamper
    // state cannot spam the parent; internal set so tests can rewind the throttle window.
    internal DateTime LastTamperAlertUtc { get; set; } = DateTime.MinValue;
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

        // Feature #19/#20: tamper (proxy disabled) + VPN detection ride the same 60 s cadence.
        try
        {
            CheckTamperAndVpn();
        }
        catch (Exception ex)
        {
            _log.LogError(ex, "Tamper/VPN check failed");
        }
    }

    /// <summary>Reads the rules and applies the answer; false when there were none.</summary>
    private async Task<bool> SyncRules(string childId, CancellationToken ct)
    {
        var answer = await _api.GetRules(childId, ct);
        OnPaused(answer.Paused);
        if (answer.Value is not { } rules) return false;
        rules.LocalProtectionEnded = false;
        var wasEnded = _store.ProtectionEnded;
        if (!_store.Sync(rules)) return true;
        // Protection is back: the filter goes on again here, so the check below doesn't report a bypass.
        if (wasEnded && _config.SetSystemProxy && ProxyRunningReader()) EnsureProxyEnforced();
        if (_tray is not null)
            _ = _tray.SendAsync(new TrayMessage(TrayMessageKind.rules, JsonSerializer.SerializeToElement(rules)));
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

    /// <summary>Everything outside the store. The rules go first, so the tray has no limit left when its screen closes.</summary>
    private void LetGo()
    {
        if (_tray is not null)
        {
            _ = _tray.SendAsync(new TrayMessage(TrayMessageKind.rules,
                JsonSerializer.SerializeToElement(new RuleSetDto { LocalProtectionEnded = true })));
            _ = _tray.SendAsync(new TrayMessage(TrayMessageKind.unlock));
        }
        if (_config.SetSystemProxy) ReleaseProxy();
    }

    /// <summary>
    /// One cadence pass of the Feature #19 tamper check and the Feature #20 VPN check; internal so
    /// the wiring (decision → throttled alert) is unit-testable without a 60 s timer.
    /// </summary>
    internal void CheckTamperAndVpn()
    {
        if (string.IsNullOrEmpty(_config.ChildId) || string.IsNullOrEmpty(_config.DeviceId)) return;
        if (_store.ServicePaused) return; // #2024: the filter is off, so there is nothing to bypass

        // Feature #19: the agent proxy is running but the WinINET proxy is off or repointed —
        // the child disabled it in Windows settings.
        try
        {
            if (_config.SetSystemProxy)
            {
                var settings = TamperChecks.ReadProxySettings(ReadRegistryValue);
                if (TamperChecks.ShouldAlertProxyDisabled(ProxyRunningReader(), settings))
                {
                    // Re-enforce proxy automatically if disabled by child (WIN-06 self-healing)
                    EnsureProxyEnforced();

                    if ((DateTime.UtcNow - LastTamperAlertUtc) >= TimeSpan.FromHours(1))
                    {
                        LastTamperAlertUtc = DateTime.UtcNow;
                        _log.LogWarning("OSRA proxy disabled in Windows settings; re-enforced and raising tamper alert");
                        _ = _api.PostAlert(new AlertDto
                        {
                            ChildId = _config.ChildId,
                            DeviceId = _config.DeviceId,
                            Severity = "critical",
                            Category = "tamper",
                            Title = "Web filter was bypassed",
                            Body = "The OSRA proxy was disabled in Windows settings",
                            Metadata = new Dictionary<string, object> { ["type"] = "proxy_disabled" },
                        });
                    }
                }
            }
        }
        catch (Exception ex)
        {
            _log.LogError(ex, "Proxy tamper check failed");
        }

        // Feature #20: an up tap/tun/wireguard interface means a VPN tunnel may route traffic
        // around the filter (HTTPS would then bypass the proxy entirely).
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
                // Feature #11: sinkhole all web traffic at the proxy except allowedDomains.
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
