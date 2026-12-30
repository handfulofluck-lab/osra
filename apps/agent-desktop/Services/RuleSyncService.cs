using System.Net.NetworkInformation;
using System.Text.Json;

namespace FamilyShield.Agent.Services;

/// <summary>
/// Reads the rules every 60 s and, in a loop of its own (#2354), the commands, which the server may hand over within seconds.
/// </summary>
public sealed class RuleSyncService : BackgroundService
{
    private static readonly TimeSpan PollInterval = TimeSpan.FromSeconds(60);

    private readonly ILogger<RuleSyncService> _log;
    private readonly LocalRuleStore _store;
    private readonly ApiClient _api;
    private readonly AgentConfig _config;

    private readonly ITrayCommandSink? _tray;
    private static readonly TimeSpan FirstRetry = TimeSpan.FromSeconds(10);
    private static readonly TimeSpan LastRetry = TimeSpan.FromMinutes(10);
    private readonly List<Receipt> _unconfirmed = [];
    private bool _confirming;
    private readonly ConfirmedLock _confirmed;
    private readonly CommandQuestions _questions;
    private readonly Lock _pausedGate = new();

    internal Func<TimeSpan, CancellationToken, Task> ConfirmDelay = Task.Delay;
    internal Task Confirming { get; private set; } = Task.CompletedTask;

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
        _confirmed = new ConfirmedLock(() => _store.ConfirmedLock, saved => _store.ConfirmedLock = saved);
        _questions = new CommandQuestions(ct => _api.GetCommands(_config.DeviceId!, ct), RunCommands, log, TellOfThePin);
    }

    /// <summary>Syncs rules and dispatches commands until the worker stops; failures are logged, never thrown.</summary>
    protected override async Task ExecuteAsync(CancellationToken stoppingToken)
    {
        using var timer = new PeriodicTimer(PollInterval);
        var watching = WatchThePage(stoppingToken);
        var asking = AskForCommands(stoppingToken);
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
        await watching;
        await asking;
    }

    private async Task AskForCommands(CancellationToken ct)
    {
        if (string.IsNullOrEmpty(_config.DeviceId))
        {
            _log.LogWarning("DeviceId not configured; no commands");
            return;
        }
        NetworkAddressChangedEventHandler changed = (_, _) => _questions.ConnectionChanged();
        NetworkChange.NetworkAddressChanged += changed;
        try
        {
            await _questions.Run(ct);
        }
        finally
        {
            NetworkChange.NetworkAddressChanged -= changed;
        }
    }

    private async Task WatchThePage(CancellationToken ct)
    {
        using var timer = new PeriodicTimer(TimeSpan.FromSeconds(1));
        var last = Environment.TickCount64;
        try
        {
            while (await timer.WaitForNextTickAsync(ct))
            {
                // A look every second that is ten seconds late: the computer was asleep.
                if (Environment.TickCount64 - last >= 10_000) _questions.ConnectionChanged();
                last = Environment.TickCount64;
                try
                {
                    await LookAtThePage(TimeSpan.FromMilliseconds(Environment.TickCount64), ct);
                }
                catch (Exception ex) when (ex is not OperationCanceledException)
                {
                    _log.LogError(ex, "The look at the lock page failed");
                }
            }
        }
        catch (OperationCanceledException)
        {
            // normal shutdown
        }
    }

    internal Task LookAtThePage(TimeSpan now, CancellationToken ct) =>
        _confirmed.Look(_tray?.LockPageHolds, now, (commandId, holds) =>
        {
            _log.LogInformation(holds ? "The lock page is in front again" : "The lock page is not in front, or not all the time");
            return _api.PostHolds(_config.DeviceId!, commandId, holds, ct);
        }, _tray?.LockPageDisturbed == true);

    internal async Task Tick(CancellationToken ct)
    {
        // Every time, also without a network: a lock that was kept for a tray must not come back.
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

    /// <summary>One question for commands, and what it brought. The only reader of commands there is.</summary>
    internal Task<TimeSpan> AskOnce(CancellationToken ct) => _questions.Once(ct);

    /// <summary>
    /// osra#2248: the server hears of the PIN before each question, so it doesn't answer with a Lock that is older. After ten
    /// seconds the question goes anyway, and <see cref="PinOpenings.Holds"/> leaves such a Lock for later.
    /// </summary>
    private async Task TellOfThePin(CancellationToken ct)
    {
        if (_tray?.Openings is not { } openings) return;
        using var limit = CancellationTokenSource.CreateLinkedTokenSource(ct);
        limit.CancelAfter(TimeSpan.FromSeconds(10));
        await openings.Send((report, waitedMs) => _api.PostPinReport(_config.DeviceId!, report, waitedMs, limit.Token), limit.Token);
    }

    private async Task RunCommands(CommandAnswer answer, CancellationToken ct)
    {
        var deviceId = _config.DeviceId!;
        OnPaused(answer.Read.Paused, ct);
        foreach (var command in answer.Read.Value ?? [])
        {
            // The rules can bring the end at any moment. A lock goes to the tray before it or not at all.
            lock (_pausedGate)
            {
                // An old lock or pause from before the end is thrown away. Bonus time isn't confirmed, so it stays waiting.
                if (!PausedAnswer.MayRun(_store.ProtectionEnded, command.Type)) continue;
                if (_tray?.Openings?.Holds(command.Type) == true) continue;
                if (command.Type == "bonus_time" && !string.IsNullOrEmpty(command.Id))
                {
                    var now = DateTime.Now;
                    _store.RecordBonusCommand(deviceId, command.Id, BonusMinutesFor(command.Payload, command.IssuedAt, now), now);
                }
                else
                {
                    Dispatch(command.Type, command.Payload, command.IssuedAt);
                    Confirm(deviceId, command, ct);
                }
            }
        }
        foreach (var (commandId, applied) in _store.PendingBonusReceipts(deviceId))
        {
            if (!await _api.PostReceipt(deviceId, commandId, applied, ct)) break;
            _store.CompleteBonusReceipt(deviceId, commandId, DateTime.Now);
        }
    }

    /// <summary>
    /// A Lock or a Pause is confirmed to the parent only when the page has been seen in front. Until then the parent reads
    /// that this computer has not confirmed it yet. What ends them is confirmed too: the Parent app shows the last confirmed one.
    /// </summary>
    private void Confirm(string deviceId, DeviceCommandDto command, CancellationToken ct)
    {
        if (string.IsNullOrEmpty(command.Id)) return;
        lock (_unconfirmed)
        {
            switch (command.Type)
            {
                case "lock" or "pause" when !_store.ServicePaused:
                    _unconfirmed.Add(new Receipt(command.Id, NeedsPage: true, command.Type));
                    break;
                case "unlock" or "resume":
                    _unconfirmed.RemoveAll(receipt => receipt.NeedsPage);
                    _confirmed.Ended();
                    _unconfirmed.Add(new Receipt(command.Id, NeedsPage: false, command.Type));
                    break;
                default:
                    return;
            }
            if (_confirming) return;
            _confirming = true;
        }
        Confirming = SendReceipts(deviceId, ct);
    }

    private async Task SendReceipts(string deviceId, CancellationToken ct)
    {
        var again = FirstRetry;
        try
        {
            while (true)
            {
                await ConfirmDelay(TimeSpan.FromSeconds(1), ct);
                var inFront = _tray?.LockPageInFront == true;
                Receipt? next;
                lock (_unconfirmed)
                {
                    if (_unconfirmed.Count == 0)
                    {
                        _confirming = false;
                        return;
                    }
                    next = _unconfirmed.Find(receipt => inFront || !receipt.NeedsPage);
                }
                if (next is null) continue;
                if (await _api.PostReceipt(deviceId, next.CommandId, true, ct))
                {
                    // False when an Unlock came while the confirmation was on its way.
                    lock (_unconfirmed) if (_unconfirmed.Remove(next) && next.NeedsPage) _confirmed.Confirmed(next.Type, next.CommandId);
                    again = FirstRetry;
                    continue;
                }
                // Without a network, or while the server refuses: less and less often, at least every ten minutes.
                await ConfirmDelay(again, ct);
                again = again * 2 < LastRetry ? again * 2 : LastRetry;
            }
        }
        catch (OperationCanceledException)
        {
            // normal shutdown
        }
    }

    private sealed record Receipt(string CommandId, bool NeedsPage, string Type);

    /// <summary>Reads the rules and applies the answer; false when there were none.</summary>
    private async Task<bool> SyncRules(string childId, CancellationToken ct)
    {
        var ended = _store.ProtectionEnded;
        var answer = await _api.GetRules(childId, ct);
        OnPaused(answer.Paused, ct);
        if (answer.Value is not { } rules) return false;
        lock (_pausedGate)
        {
            // The commands brought the end while these rules were on their way: they are from before it.
            if (!ended && _store.ProtectionEnded) return false;
            _store.Sync(rules);
        }
        return true;
    }

    /// <summary>
    /// A 428 to a signed-in read. The mark ends protection on this computer; the parent's waiting safe commands run
    /// with or without it. No network, a timeout or any other status never gets here with an answer.
    /// </summary>
    private void OnPaused(PausedAnswer? answer, CancellationToken ct)
    {
        if (answer is null) return;
        // The rules and the commands are read side by side, and both can bring this.
        lock (_pausedGate)
        {
            if (answer.ProtectionEnded && !_store.ProtectionEnded)
            {
                _log.LogInformation("Protection has ended; letting go of this computer");
                _store.EndProtection();
                LetGo();
            }
        }
        foreach (var command in answer.ReleaseCommands)
        {
            Dispatch(command.Type);
            if (_config.DeviceId is { Length: > 0 } deviceId) Confirm(deviceId, command, ct);
        }
    }

    /// <summary>
    /// The tray's part. Before an unlock it hears that no page is due any more, so its screen does not come back. The web
    /// filter lets go by itself as soon as the store says so.
    /// </summary>
    private void LetGo()
    {
        if (_tray is not null) _ = _tray.SendAsync(new TrayMessage(TrayMessageKind.unlock));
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
