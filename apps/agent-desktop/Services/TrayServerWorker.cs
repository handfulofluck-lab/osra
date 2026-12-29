using System.IO.Pipes;
using System.Security.Principal;
using System.Text.Json;

namespace FamilyShield.Agent.Services;

public interface ITrayServerFactory
{
    ITrayServer Create(int sessionId, string userSid, int expectedPid);
}

public interface IPipeSquatProbe
{
    /// <summary>
    /// Best-effort probe returning only the bare executable image name (e.g. <c>powershell.exe</c>)
    /// of the process currently squatting on the session pipe, or null if unavailable.
    /// </summary>
    string? IdentifyHolderImageName(int sessionId);
}

internal sealed class WindowsPipeSquatProbe : IPipeSquatProbe
{
    private const int ProbeTimeoutMs = 250;

    public string? IdentifyHolderImageName(int sessionId)
    {
        try
        {
            // Anonymous impersonation prevents a hostile squatter from learning or impersonating
            // the connecting SYSTEM service token during the diagnostic probe.
            using var probe = new NamedPipeClientStream(
                ".", TrayPipeName.ForSession(sessionId), PipeDirection.InOut,
                PipeOptions.None, TokenImpersonationLevel.Anonymous);
            probe.Connect(ProbeTimeoutMs);
            var pid = TrayClientIdentity.ServerProcessId(probe);
            var imagePath = ProcessIdentityQuery.TryReadImagePath(pid);
            return TrayServerWorker.SanitizeImageName(imagePath);
        }
        catch (Exception)
        {
            return null;
        }
    }
}

public sealed class TrayPipeServerFactory : ITrayServerFactory
{
    public ITrayServer Create(int sessionId, string userSid, int expectedPid) => new TrayPipeServer(sessionId, userSid, expectedPid);
}

public sealed class TrayServerEvents
{
    public Func<string, JsonElement, CancellationToken, Task> Capabilities { get; init; } = (_, _, _) => Task.CompletedTask;

    /// <summary>#1133: answers for the pairing file. Without it no PIN is right and nothing can be paired.</summary>
    public ServicePairing? Pairing { get; init; }

    /// <summary>osra-security#241: this session has just paired the computer. The account that an earlier pairing named goes.</summary>
    public Action<int> NewPairing { get; init; } = _ => { };

    /// <summary>osra-security#241: the parent has named the child's Windows account, in the session that has just paired.</summary>
    public Func<int, string, CancellationToken, Task> ChildAccount { get; init; } = (_, _, _) => Task.CompletedTask;
}

public sealed class TrayServerWorker : BackgroundService, ITrayCommandSink
{
    private readonly IInteractiveSessionSource _sessions;
    private readonly ITrayServerFactory _factory;
    private readonly ILogger<TrayServerWorker> _log;
    private readonly ForegroundActivityAccumulator _activity;
    private readonly ApiClient _api;
    private readonly AgentConfig _config;
    private readonly TrayServerEvents _events;
    private readonly LocalRuleStore? _store;
    private DueTimes _times = DueTimes.None; // the last known ones
    private readonly Dictionary<int, PageDue> _told = [];
    private readonly ITrayProcessRegistry? _processRegistry;
    private readonly DesktopRestrictionState _restrictions;
    private readonly IDesktopSessionFallback _fallback;
    private readonly Func<DateTime> _clock;
    private readonly Func<TimeSpan, CancellationToken, Task> _delay;
    private readonly IPipeSquatProbe _squatProbe;
    private readonly IReadOnlyList<TimeSpan> _pipeRetryBackoff;
    private static readonly TimeSpan DisposeWaitTimeout = TimeSpan.FromSeconds(5);
    internal static readonly TimeSpan[] DefaultPipeRetryBackoff =
    [
        TimeSpan.FromSeconds(5),
        TimeSpan.FromSeconds(10),
        TimeSpan.FromSeconds(20),
        TimeSpan.FromSeconds(40),
        TimeSpan.FromSeconds(60),
    ];
    private DateTime? _lastSosUtc;
    private readonly SemaphoreSlim _oneSos = new(1, 1); // the page and the tray may both hear the keys, at the same moment
    private bool _openedWithPin;
    // osra#2248: a page that was left with its three buttons open for others must not still open the computer later.
    internal static readonly TimeSpan TimeToChoose = TimeSpan.FromMinutes(1);
    private readonly PinOpenings _openings;
    private readonly Dictionary<int, RightPin> _rightPins = new();

    /// <param name="Id">Known only to the page that asked.</param>
    private sealed record RightPin(string Id, CancellationToken Connection, TimeSpan At);
    // osra-security#241: a parent may be called away from the page, and the window may stay open for days.
    internal static readonly TimeSpan TimeToName = TimeSpan.FromMinutes(30);
    private (int SessionId, CancellationToken Connection, TimeSpan Since)? _mayName;
    private static readonly TimeSpan FirstRestartPause = TimeSpan.FromMinutes(1);
    private static readonly TimeSpan LastRestartPause = TimeSpan.FromMinutes(2);
    private static readonly TimeSpan RestartsForgotten = TimeSpan.FromMinutes(30);
    private readonly Dictionary<int, RestartState> _restarts = new();
    private sealed record RestartState(int Count, TimeSpan At, TimeSpan Pause);

    /// <summary>Time since the computer was started; a changed date doesn't touch it.</summary>
    internal Func<TimeSpan> Uptime = () => TimeSpan.FromMilliseconds(Environment.TickCount64);
    private readonly Dictionary<int, SessionSlot> _slots = new();
    private readonly Dictionary<int, PipeFailureState> _pipeFailures = new();
    private readonly object _gate = new();
    private bool _disposed;

    public TrayServerWorker(IInteractiveSessionSource sessions, ITrayServerFactory factory,
        ILogger<TrayServerWorker> log, ForegroundActivityAccumulator activity, ApiClient api,
        AgentConfig config, TrayServerEvents events, ITrayProcessRegistry? processRegistry = null,
        DesktopRestrictionState? restrictions = null, IDesktopSessionFallback? fallback = null,
        Func<DateTime>? clock = null, Func<TimeSpan, CancellationToken, Task>? delay = null,
        IPipeSquatProbe? squatProbe = null, IReadOnlyList<TimeSpan>? pipeRetryBackoff = null,
        LocalRuleStore? store = null, PinOpenings? openings = null)
    {
        _store = store;
        _openings = openings ?? PinOpenings.InMemory(log);
        _sessions = sessions;
        _factory = factory;
        _log = log;
        _activity = activity;
        _api = api;
        _config = config;
        _events = events;
        _processRegistry = processRegistry;
        _restrictions = restrictions ?? new DesktopRestrictionState();
        _restrictions.PersistenceFailed += ReportPersistenceFailure;
        _fallback = fallback ?? new WtsSessionFallback();
        _clock = clock ?? (() => DateTime.UtcNow);
        _delay = delay ?? Task.Delay;
        _squatProbe = squatProbe ?? new WindowsPipeSquatProbe();
        _pipeRetryBackoff = pipeRetryBackoff ?? DefaultPipeRetryBackoff;
    }

    public Task SendAsync(TrayMessage message, CancellationToken cancellationToken = default)
    {
        // First what is due now: a page that is over must not come back after an unlock.
        TellPageDue();
        var sessions = ListSessions();
        lock (_gate)
        {
            _openings.OnCommand(message.Kind);
            TellSlots(); // after a Lock the night and the day that a PIN had ended count again
            if (message.Kind is TrayMessageKind.@lock or TrayMessageKind.pause or TrayMessageKind.unlock or TrayMessageKind.resume
                or TrayMessageKind.wind_down) _rightPins.Clear();
            _restrictions.ObserveDevice(message, _clock());
            foreach (var session in sessions.Where(session => session.SessionId > 0 && session.IsActive))
                _restrictions.Observe(session.SessionId, message, _clock());
            foreach (var slot in _slots.Values)
            {
                if (message.Kind is TrayMessageKind.@lock or TrayMessageKind.pause or TrayMessageKind.unlock or TrayMessageKind.resume)
                    slot.ForgetPage();
                slot.Enqueue(message);
            }
            if (message.Kind is TrayMessageKind.@lock or TrayMessageKind.pause) _openedWithPin = false;
        }
        return Task.CompletedTask;
    }

    /// <summary>The pages on a desktop of their own. Where there is one, only it counts.</summary>
    internal ILockScreens? Screens { get; set; }

    /// <summary>What a person's lock page has to say now; null when nothing is locked, or when no PIN could open it.</summary>
    internal PageReason? PageFor(int sessionId, string? userSid = null)
    {
        if (_events.Pairing is not { } pairing || !pairing.PinIsSet()) return null;
        PageDue due;
        lock (_gate) due = DueFor(userSid);
        if (due == PageDue.released) return null;
        if (_restrictions.PageFor(sessionId, _clock()) is { } reason && !(userSid is not null && OpenStill(sessionId, userSid))) return reason;
        return due switch
        {
            PageDue.bedtime => PageReason.Bedtime,
            PageDue.used_up => PageReason.UsedUp,
            _ => null,
        };
    }

    /// <summary>Which page about the times is due in this account: what its parent has ended with the PIN isn't.</summary>
    private PageDue DueFor(string? userSid) => (userSid is null ? _times : _times.Without(_openings.EndedFor(userSid))).Page;

    /// <summary>
    /// The service has started again, or this person has signed in again, while the computer is open for this account. Asked
    /// before anything shows a lock.
    /// </summary>
    private bool OpenStill(int sessionId, string userSid)
    {
        lock (_gate)
        {
            if (!_openings.IsFor(userSid)) return false;
            _restrictions.OpenedWithPin(sessionId);
            _openedWithPin = true;
            return true;
        }
    }

    public PinOpenings Openings => _openings;

    /// <summary>What the PIN had ended comes back once the parent's time is over, on every page.</summary>
    internal void EndOpenTime()
    {
        lock (_gate)
        {
            if (_openings.TakeIfOver(_times) is null) return;
            _log.LogInformation("The open time after the parent PIN is over");
            _openedWithPin = false;
            TellSlots();
            foreach (var sessionId in _restrictions.CloseAgain(_clock()))
            {
                if (!_slots.TryGetValue(sessionId, out var slot)) continue;
                slot.ForgetPage();
                foreach (var message in _restrictions.MessagesFor(sessionId, _clock())) slot.Enqueue(message);
            }
        }
    }

    /// <summary>A PIN or an SOS from a page on a desktop of its own. It goes the same way as one from the tray.</summary>
    internal async Task<TrayMessage?> FromScreen(int sessionId, TrayMessage message, CancellationToken cancellationToken)
    {
        var userSid = ListSessions().FirstOrDefault(session => session.SessionId == sessionId)?.UserSid ?? "";
        var answer = await HandleMessage(sessionId, userSid, message, cancellationToken);
        return answer;
    }

    /// <summary>The parent has chosen how long. It counts once, and only from the page that gave the right PIN a moment ago.</summary>
    private TrayMessage OpenWithPin(int sessionId, string userSid, TrayMessages.PinOpenPayload choice, CancellationToken connection)
    {
        lock (_gate)
        {
            var may = _rightPins.Remove(sessionId, out var right) && right.Id == choice.Id && right.Connection == connection &&
                      Uptime() - right.At < TimeToChoose;
            if (!may) _log.LogWarning("A choice of the open time was refused: no right PIN came right before it");
            // First on the disk, then open.
            var ended = _restrictions.Standing(sessionId, _clock()) with { Bedtime = _times.Bedtime, UsedUpDay = _times.UsedUpDay };
            if (!may || userSid.Length == 0 || !_openings.Open(choice.Choice, ended, userSid))
                return TrayMessages.PinOpenResult(choice.Id!, opened: false);
            _restrictions.OpenedWithPin(sessionId);
            _openedWithPin = true;
            TellSlots(); // first, so that a page about the times doesn't come back after the unlock
            // One person can have two pages, the tray's and the one on its own desktop. The choice opens both.
            if (_slots.TryGetValue(sessionId, out var slot)) slot.Enqueue(new TrayMessage(TrayMessageKind.unlock));
            return TrayMessages.PinOpenResult(choice.Id!, opened: true);
        }
    }

    /// <summary>What the parent's phone goes by: true, false, or null for a page of Windows itself.</summary>
    internal bool? PageInFrontIn(int sessionId)
    {
        lock (_gate) return InFrontFor(sessionId);
    }

    /// <summary>Whether something lies over the tray's own page; null when there is nothing to say.</summary>
    internal bool? TrayPageCovered(int sessionId)
    {
        lock (_gate) return _slots.TryGetValue(sessionId, out var slot) ? slot.PageCovered : null;
    }

    /// <summary>The tray can't tell whose desktop is in front, so its word for a page of Windows counts only together with this.</summary>
    internal Func<int, bool> WindowsShowsItsOwnPage = ProcessIdentityQuery.WindowsShowsItsOwnPage;

    /// <summary>Known words, and at most once an hour: another program keeps taking the lock page away.</summary>
    internal void ReportDisturbance()
    {
        lock (_gate)
        {
            var now = Uptime();
            if (_disturbanceSaid is { } last && now - last < BetweenDisturbances) return;
            _disturbanceSaid = now;
        }
        _ = PostTamperAlert("lock_page_disturbed", "Protection on the computer was interrupted",
            "Another program on the computer keeps getting in the way of the lock screen. OSRA keeps bringing the lock screen back.");
    }

    private static readonly TimeSpan BetweenDisturbances = TimeSpan.FromHours(1);
    private TimeSpan? _disturbanceSaid;

    private int[] ActiveSessions() =>
        [.. ListSessions().Where(s => s.SessionId > 0 && s.IsActive).Select(s => s.SessionId).Distinct()];

    /// <summary>True, false, or null for a page of Windows itself.</summary>
    private bool? InFrontFor(int sessionId) => (Screens?.StateOf(sessionId) ?? ScreenState.None) switch
    {
        ScreenState.InFront => true,
        ScreenState.Starting or ScreenState.NotInFront => false,
        ScreenState.WindowsOwn => null,
        _ => !_slots.TryGetValue(sessionId, out var slot) ? false : slot.WindowsOwnPage ? (bool?)null : slot.PageInFront,
    };

    public bool LockPageDisturbed => Screens is { } screens && ActiveSessions().Any(screens.IsDisturbed);

    public bool LockPageInFront
    {
        get
        {
            var active = ActiveSessions();
            lock (_gate) return active.Length > 0 && active.All(id => InFrontFor(id) == true && Screens?.IsDisturbed(id) != true);
        }
    }

    public bool? LockPageHolds
    {
        get
        {
            var active = ActiveSessions();
            lock (_gate)
            {
                if (_openedWithPin) return null;
                var seen = active.Select(InFrontFor).Where(inFront => inFront is not null).ToArray();
                return seen.Length == 0 ? null : seen.All(inFront => inFront == true);
            }
        }
    }

    /// <summary>
    /// A tray whose page's thread says nothing in four looks, so for 15 to 20 seconds, is ended and started again. After the
    /// second time there is a pause of one minute, then of two and never more, because SOS waits as well: on a slow computer the page would only flicker, and
    /// nobody could reach SOS.
    /// </summary>
    internal void RestartSilentTrays()
    {
        int[] silent;
        lock (_gate) silent = _slots.Where(slot => slot.Value.IsSilent()).Select(slot => slot.Key).ToArray();
        foreach (var sessionId in silent)
        {
            var now = Uptime();
            if (!_restarts.TryGetValue(sessionId, out var last) || now - last.At > RestartsForgotten)
                last = new RestartState(0, now, TimeSpan.Zero);
            if (now - last.At < last.Pause) continue;
            var pause = last.Count == 0 ? TimeSpan.Zero : last.Pause == TimeSpan.Zero ? FirstRestartPause : last.Pause * 2;
            if (pause > LastRestartPause) pause = LastRestartPause;
            _restarts[sessionId] = new RestartState(last.Count + 1, now, pause);
            _log.LogWarning("The tray in session {SessionId} does not answer; starting it again (restart {Count}, the next one not before {Pause} seconds)",
                sessionId, last.Count + 1, (int)pause.TotalSeconds);
            try
            {
                _processRegistry?.Restart(sessionId);
            }
            catch (Exception ex)
            {
                _log.LogError(ex, "Could not start the tray in session {SessionId} again", sessionId);
            }
        }
    }

    public void Synchronize()
    {
        var active = ListSessions().Where(s => s.SessionId > 0 && s.IsActive).GroupBy(s => s.SessionId);
        foreach (var group in active)
        {
            var session = group.First();
            lock (_gate)
            {
                if (_disposed) return;
                try
                {
                    if (_processRegistry?.ProcessIdForSession(session.SessionId) is not int expectedPid) continue;
                    IReadOnlyList<TrayMessage>? pending = null;
                    _slots.TryGetValue(session.SessionId, out var existing);
                    if (existing is not null)
                    {
                        if (!existing.IsCompleted) continue;
                        pending = existing.PendingMessages();
                    }
                    var now = _clock();
                    if (_pipeFailures.TryGetValue(session.SessionId, out var failureState) && now < failureState.NextRetryUtc)
                        continue;

                    ITrayServer server;
                    try
                    {
                        server = _factory.Create(session.SessionId, session.UserSid, expectedPid);
                        _pipeFailures.Remove(session.SessionId);
                    }
                    catch (Exception ex)
                    {
                        var failureCount = (failureState?.Count ?? 0) + 1;
                        var backoff = _pipeRetryBackoff.Count == 0
                            ? TimeSpan.Zero
                            : _pipeRetryBackoff[Math.Min(failureCount - 1, _pipeRetryBackoff.Count - 1)];
                        _pipeFailures[session.SessionId] = new PipeFailureState(failureCount, now + backoff);

                        var squatterImage = SanitizeImageName(_squatProbe.IdentifyHolderImageName(session.SessionId));
                        _log.LogError(ex,
                            "Could not create the tray pipe for session {SessionId} (failure {FailureCount}, holder {SquatterImage})",
                            session.SessionId, failureCount, squatterImage ?? "unknown");
                        if (_restrictions.RecordPipeFailure(session.SessionId))
                        {
                            var metadata = new Dictionary<string, object>
                            {
                                ["type"] = "tray_pipe_create_failed",
                                ["failureCount"] = failureCount,
                            };
                            if (squatterImage is not null) metadata["squatterImage"] = squatterImage;
                            _ = PostTamperAlert("tray_pipe_create_failed", "Part of OSRA couldn't start on the computer",
                                "Part of OSRA could not start on the computer. If a lock or limit is active and this continues, OSRA will lock the computer to keep it protected.",
                                extraMetadata: metadata);
                        }
                        continue;
                    }
                    if (existing is not null)
                    {
                        existing.Dispose();
                        _slots.Remove(session.SessionId);
                    }
                    OpenStill(session.SessionId, session.UserSid);
                    var slot = new SessionSlot(session, server, HandleMessage, _log, _restrictions, _clock,
                        _events.Pairing is { } pairing ? () => Greeting(pairing, session) : null, () => WindowsShowsItsOwnPage(session.SessionId));
                    if (pending is not null)
                    {
                        foreach (var message in pending) slot.Enqueue(message);
                    }
                    _slots.Add(session.SessionId, slot);
                    _ = slot.RunAsync();
                }
                catch (Exception ex)
                {
                    _log.LogError(ex, "Could not supervise tray pipe session {SessionId}", session.SessionId);
                }
            }
        }
    }

    protected override async Task ExecuteAsync(CancellationToken stoppingToken)
    {
        while (!stoppingToken.IsCancellationRequested)
        {
            try
            {
                Synchronize();
            }
            catch (Exception ex)
            {
                _log.LogError(ex, "Could not supervise tray pipe sessions");
            }
            TellPageDue();
            RestartSilentTrays();
            try
            {
                EndOpenTime();
            }
            catch (Exception ex)
            {
                _log.LogError(ex, "Could not end the open time after the parent PIN");
            }
            try
            {
                await EnforceFallback(stoppingToken);
            }
            catch (OperationCanceledException) when (stoppingToken.IsCancellationRequested) { }
            catch (Exception ex)
            {
                _log.LogError(ex, "Could not enforce the offline fallback");
            }
            try
            {
                await _delay(TimeSpan.FromSeconds(5), stoppingToken);
            }
            catch (OperationCanceledException)
            {
                break;
            }
        }
    }

    /// <summary>What every connection begins with: the state, then the page that is due. Null: the pairing is not known yet.</summary>
    private IReadOnlyList<TrayMessage>? Greeting(ServicePairing pairing, InteractiveSession session)
    {
        if (pairing.State() is not { } state) return null;
        if (TimesNow(pairing) is not { } times) return [state];
        lock (_gate)
        {
            _times = times;
            return [state, TrayMessages.Page(_told[session.SessionId] = DueFor(session.UserSid))];
        }
    }

    /// <summary>Null when the service does not know it; then the page in the account stays as it is.</summary>
    private DueTimes? TimesNow(ServicePairing pairing)
    {
        if (_store is null) return null;
        try
        {
            // A file from an earlier version gets its name for the pairing only after the start, so ask again.
            if (pairing.Pairing is null) pairing.State();
            // Without a pairing, or just after one, the store still holds the family before.
            return pairing.Pairing is { } id && _store.EnrollmentMatches(id) ? DuePage.Times(_store, DateTime.Now) : DueTimes.None;
        }
        catch (Exception ex)
        {
            _log.LogError(ex, "Could not find out which page is due");
            lock (_gate) _told.Clear(); // so that every tray hears the next answer
            return null;
        }
    }

    internal void TellPageDue()
    {
        if (_events.Pairing is not { } pairing || TimesNow(pairing) is not { } times) return;
        lock (_gate)
        {
            _times = times;
            TellSlots();
        }
    }

    /// <summary>Every tray hears what is due in its own account, and only when that has changed.</summary>
    private void TellSlots()
    {
        foreach (var (sessionId, slot) in _slots)
        {
            var due = DueFor(slot.UserSid);
            if (_told.TryGetValue(sessionId, out var told) && told == due) continue;
            if (slot.TellIfGreeted(TrayMessages.Page(due))) _told[sessionId] = due;
        }
    }

    internal async Task EnforceFallback(CancellationToken cancellationToken = default)
    {
        foreach (var session in ListSessions().Where(s => s.SessionId > 0 && s.IsActive))
        {
            try
            {
                if (!_restrictions.NeedsFallback(session.SessionId, _clock())) continue;
                await _fallback.LockWorkstation(session.SessionId);
                if (_restrictions.MarkFallback(session.SessionId, _clock()))
                {
                    // Not awaited: with a slow network this loop would stand still for a minute. No tray would get its
                    // connection meanwhile, and the service could not stop.
                    _ = PostTamperAlert("tray_offline_fallback", "OSRA locked the computer",
                        "Part of OSRA stopped running on the computer while a lock or limit was active, so OSRA locked the computer. This can happen by itself or if someone closed it.");
                }
            }
            catch (Exception ex)
            {
                _log.LogError(ex, "Could not enforce the offline fallback for session {SessionId}", session.SessionId);
            }
        }
    }

    private IReadOnlyList<InteractiveSession> ListSessions()
    {
        try
        {
            return _sessions.List();
        }
        catch (Exception ex)
        {
            _log.LogError(ex, "Could not enumerate interactive sessions");
            return [];
        }
    }

    private void ReportPersistenceFailure() => _ = PostTamperAlert("restriction_store_write_failed",
        "A lock or limit couldn't be saved on the computer",
        "OSRA could not save the current lock or limit on the computer. It is still applied, and OSRA keeps trying to save it.",
        _restrictions.RestoredUnreadable ? "critical" : "warning");

    private Task PostTamperAlert(string type, string title, string body, string severity = "critical",
        Dictionary<string, object>? extraMetadata = null)
    {
        var metadata = extraMetadata ?? new Dictionary<string, object> { ["type"] = type };
        metadata["type"] = type;
        return _api.PostAlert(new AlertDto
        {
            DeviceId = _config.DeviceId,
            ChildId = _config.ChildId,
            Severity = severity,
            Category = "tamper",
            Title = title,
            Body = body,
            Metadata = metadata,
        });
    }

    /// <summary>
    /// Strips any directory path (preventing username/PII leakage) and clamps to a safe bare
    /// executable name for count-only squat diagnostics (#1115).
    /// </summary>
    internal static string? SanitizeImageName(string? imagePath)
    {
        if (string.IsNullOrWhiteSpace(imagePath)) return null;
        var trimmed = imagePath.Trim();
        var sep = trimmed.LastIndexOfAny(['\\', '/']);
        var fileName = sep >= 0 ? trimmed[(sep + 1)..] : trimmed;
        if (fileName.Length == 0) return null;
        Span<char> clean = stackalloc char[Math.Min(fileName.Length, 64)];
        var len = 0;
        foreach (var ch in fileName)
        {
            if (len == clean.Length) break;
            if (char.IsAsciiLetterOrDigit(ch) || ch is '.' or '-' or '_' or ' ')
                clean[len++] = ch;
        }
        var result = new string(clean[..len]).Trim();
        return result.Length == 0 ? null : result;
    }

    private sealed record PipeFailureState(int Count, DateTime NextRetryUtc);

    /// <summary>Two people can be signed in, but only one uses the computer, so a minute counts once.</summary>
    internal void CountSample(int sessionId, string processName, DateTime utcNow)
    {
        if (ListSessions().Any(session => session.SessionId == sessionId && session.IsActive))
            _activity.AddSample(sessionId, processName, utcNow);
    }

    private async Task<TrayMessage> SendSos(int sessionId, CancellationToken cancellationToken)
    {
        var now = _clock();
        if (_lastSosUtc is { } lastSos && now - lastSos < TimeSpan.FromSeconds(60))
        {
            _log.LogInformation("SOS ignored inside the per-device 60-second window");
            Screens?.SosResult(sessionId, true);
            return new TrayMessage(TrayMessageKind.sos_result,
                JsonSerializer.SerializeToElement(new { accepted = true }));
        }
        var accepted = await _api.PostAlert(SosHotkey.BuildAlert(_config), cancellationToken);
        if (accepted) _lastSosUtc = now;
        Screens?.SosResult(sessionId, accepted);
        return new TrayMessage(TrayMessageKind.sos_result,
            JsonSerializer.SerializeToElement(new { accepted }));
    }

    private async Task<TrayMessage?> HandleMessage(int sessionId, string userSid, TrayMessage message, CancellationToken cancellationToken)
    {
        switch (message.Kind)
        {
            case TrayMessageKind.foreground_sample:
                CountSample(sessionId, message.Payload!.Value.GetProperty("processName").GetString()!, DateTime.UtcNow);
                break;
            case TrayMessageKind.sos:
                await _oneSos.WaitAsync(cancellationToken);
                try
                {
                    return await SendSos(sessionId, cancellationToken);
                }
                finally
                {
                    _oneSos.Release();
                }
            case TrayMessageKind.pin_check:
                var check = TrayMessages.Read<TrayMessages.PinCheckPayload>(message);
                var reply = _events.Pairing?.CheckPin(check.Entered!) ?? PinAnswer.Wrong;
                lock (_gate)
                {
                    // Nothing opens yet: the parent chooses how long first (osra#2248).
                    if (reply.Answer == PinAnswer.Right) _rightPins[sessionId] = new RightPin(check.Id!, cancellationToken, Uptime());
                    else _rightPins.Remove(sessionId);
                }
                return TrayMessages.PinResult(check.Id!, reply);
            case TrayMessageKind.pin_open:
                return OpenWithPin(sessionId, userSid, TrayMessages.Read<TrayMessages.PinOpenPayload>(message), cancellationToken);
            case TrayMessageKind.pair:
                // The parent may take minutes to decide, and the pipe goes on meanwhile.
                _ = Pair(sessionId, TrayMessages.Read<TrayMessages.PairPayload>(message), cancellationToken);
                break;
            case TrayMessageKind.capabilities:
                await _events.Capabilities(userSid, message.Payload!.Value, cancellationToken);
                break;
            case TrayMessageKind.child_account:
                // osra-security#241: a paired computer ignores it, with one exception: the window that has just paired it, on
                // the same connection, may name the account once within 30 minutes.
                lock (_gate)
                {
                    if (_mayName is not { } may || may.SessionId != sessionId || may.Connection != cancellationToken ||
                        Uptime() - may.Since >= TimeToName)
                    {
                        _log.LogWarning("child_account ignored: this window has not just paired the computer");
                        break;
                    }
                    _mayName = null;
                }
                await _events.ChildAccount(sessionId, message.Payload!.Value.GetProperty("sid").GetString()!, cancellationToken);
                break;
            case TrayMessageKind.child_account_skipped:
                // Another window's word ends nothing here.
                lock (_gate)
                    if (_mayName is { } open && open.SessionId == sessionId && open.Connection == cancellationToken) _mayName = null;
                break;
        }
        return null;
    }

    private async Task Pair(int sessionId, TrayMessages.PairPayload request, CancellationToken cancellationToken)
    {
        PairingAnswer answer;
        Exception? trouble = null;
        var told = false;
        try
        {
            answer = _events.Pairing is { } pairing
                ? await pairing.PairAsync(sessionId, request.Code!, request.Entered!, request.Administrator,
                    () => Reply(new PairingAnswer(PairingStatus.waiting)), cancellationToken, Stored)
                : new PairingAnswer(PairingStatus.failed);
        }
        catch (Exception ex)
        {
            // Whatever went wrong, the window that waits gets its one answer.
            trouble = ex;
            answer = new PairingAnswer(PairingStatus.failed);
        }
        if (cancellationToken.IsCancellationRequested) return; // the tray has gone, and with it the window that waited
        try
        {
            // First the state: the PIN is set by then. A computer that was paired before has not said it yet.
            if (answer.Status == PairingStatus.paired && !told) TellEverybody();
        }
        catch (Exception ex)
        {
            trouble = ex;
        }
        Reply(answer);
        // Last, so that nothing about the log stands between the window and its answer.
        if (trouble is not null) _log.LogError(trouble, "A pairing request ended with an error");

        void Stored()
        {
            _openings.NewPairing();
            _events.NewPairing(sessionId);
            lock (_gate) _mayName = (sessionId, cancellationToken, Uptime());
            TellEverybody();
        }

        // Everybody's tray learns it, so a second pairing window closes too.
        void TellEverybody()
        {
            if (_events.Pairing is not { } pairing) return;
            SessionSlot[] slots;
            lock (_gate) slots = [.. _slots.Values];
            foreach (var slot in slots)
            {
                if (Greeting(pairing, slot.Session) is not { } greeting) return;
                foreach (var message in greeting) slot.Enqueue(message);
            }
            told = true;
        }

        void Reply(PairingAnswer answer)
        {
            if (cancellationToken.IsCancellationRequested) return;
            lock (_gate)
                if (_slots.TryGetValue(sessionId, out var slot)) slot.Enqueue(TrayMessages.PairResult(request.Id!, answer));
        }
    }

    public override async Task StopAsync(CancellationToken cancellationToken)
    {
        await base.StopAsync(cancellationToken);
        var slots = DetachSlots();
        foreach (var slot in slots) slot.RequestStop();
        await Task.WhenAll(slots.Select(slot => slot.StopAsync(cancellationToken)));
    }

    public override void Dispose()
    {
        _restrictions.PersistenceFailed -= ReportPersistenceFailure;
        var slots = DetachSlots(markDisposed: true);
        foreach (var slot in slots) slot.RequestStop();
        foreach (var slot in slots) slot.Dispose();
        base.Dispose();
    }

    private List<SessionSlot> DetachSlots(bool markDisposed = false)
    {
        lock (_gate)
        {
            if (markDisposed) _disposed = true;
            var slots = _slots.Values.ToList();
            _slots.Clear();
            return slots;
        }
    }

    internal sealed class SessionSlot
    {
        private readonly InteractiveSession _session;
        private readonly ITrayServer _server;
        private readonly Func<int, string, TrayMessage, CancellationToken, Task<TrayMessage?>> _handle;
        private readonly ILogger<TrayServerWorker> _log;
        private readonly DesktopRestrictionState _restrictions;
        private readonly Func<DateTime> _clock;
        private readonly Func<IReadOnlyList<TrayMessage>?>? _greeting;
        private volatile bool _greeted;
        private readonly Queue<TrayMessage> _responses = new();
        private readonly Queue<TrayMessage> _pending = new();
        private readonly object _gate = new();
        private readonly object _stopGate = new();
        private readonly CancellationTokenSource _stop = new();
        private Task? _runTask;
        private bool _stopDisposed;
        private volatile bool _completed;
        private bool _connected;
        private bool _busy;
        private bool _heard;
        private int _silentLooks;
        private bool _inFront;
        private bool _windowsOwn;
        private bool _covered;
        private readonly Func<bool> _windowsShowsItsOwnPage;
        private bool _skipReport;
        private long _reportedAt;

        public int SessionId => _session.SessionId;
        public string UserSid => _session.UserSid;
        public InteractiveSession Session => _session;
        public bool IsCompleted => _completed;

        public SessionSlot(InteractiveSession session, ITrayServer server,
            Func<int, string, TrayMessage, CancellationToken, Task<TrayMessage?>> handle, ILogger<TrayServerWorker> log,
            DesktopRestrictionState? restrictions = null, Func<DateTime>? clock = null, Func<IReadOnlyList<TrayMessage>?>? greeting = null,
            Func<bool>? windowsShowsItsOwnPage = null)
        {
            _windowsShowsItsOwnPage = windowsShowsItsOwnPage ?? (() => false);
            _greeting = greeting;
            _session = session;
            _server = server;
            _handle = handle;
            _log = log;
            _restrictions = restrictions ?? new DesktopRestrictionState();
            _clock = clock ?? (() => DateTime.UtcNow);
        }

        /// <summary>The tray reports once a second. An older report than three seconds says nothing about now.</summary>
        public bool PageInFront
        {
            get
            {
                lock (_gate) return _connected && !_completed && _inFront && Environment.TickCount64 - _reportedAt < 3000;
            }
        }

        /// <summary>The same for a page of Windows itself, such as the sign-in.</summary>
        public bool WindowsOwnPage
        {
            get
            {
                lock (_gate) return _connected && !_completed && _windowsOwn && Environment.TickCount64 - _reportedAt < 3000;
            }
        }

        /// <summary>True when the page is open and something lies over it. Null: no page, no news, or a page of Windows itself.</summary>
        public bool? PageCovered
        {
            get
            {
                lock (_gate)
                {
                    if (!_connected || _completed || _windowsOwn || Environment.TickCount64 - _reportedAt >= 3000) return null;
                    return _inFront ? false : _covered ? true : null;
                }
            }
        }

        /// <summary>The next report may have been on its way already, so it doesn't count.</summary>
        public void ForgetPage()
        {
            lock (_gate)
            {
                _inFront = false;
                _skipReport = true;
            }
        }

        /// <summary>One look of the service's loop. Time in which the computer sleeps has no looks, so it doesn't count.</summary>
        public bool IsSilent()
        {
            lock (_gate)
            {
                // While an SOS goes out over a slow network nobody reads the reports.
                if (!_connected || _completed || _busy || _heard) _silentLooks = 0;
                else _silentLooks++;
                _heard = false;
                return _silentLooks >= 4;
            }
        }

        private void NotePage(JsonElement report)
        {
            var windowsOwn = report.TryGetProperty("windowsOwn", out var own) && own.GetBoolean() && _windowsShowsItsOwnPage();
            lock (_gate)
            {
                _heard = true;
                _reportedAt = Environment.TickCount64;
                _inFront = !_skipReport && report.GetProperty("open").GetBoolean() && report.GetProperty("inFront").GetBoolean();
                _windowsOwn = windowsOwn;
                _covered = !_skipReport && !_inFront && report.GetProperty("open").GetBoolean();
                _skipReport = false;
            }
        }

        public void Enqueue(TrayMessage message)
        {
            lock (_gate)
            {
                if (message.Kind is TrayMessageKind.sos_result or TrayMessageKind.state or TrayMessageKind.pin_result
                    or TrayMessageKind.pin_open_result or TrayMessageKind.pair_result or TrayMessageKind.page_due)
                {
                    _responses.Enqueue(message);
                    return;
                }
                if (_pending.Count >= 32) _pending.Dequeue();
                _pending.Enqueue(message);
            }
        }

        /// <summary>For what the greeting says anyway, so that nothing piles up for a tray that never comes.</summary>
        public bool TellIfGreeted(TrayMessage message)
        {
            if (_greeted) Enqueue(message);
            return _greeted;
        }

        public Task RunAsync(CancellationToken cancellationToken = default)
        {
            lock (_gate)
            {
                _runTask ??= RunCoreAsync(cancellationToken);
                return _runTask;
            }
        }

        private async Task RunCoreAsync(CancellationToken cancellationToken)
        {
            CancellationTokenSource? linked = null;
            TrayPipeConnection? connection = null;
            try
            {
                lock (_stopGate)
                {
                    if (_stopDisposed) return;
                    linked = CancellationTokenSource.CreateLinkedTokenSource(cancellationToken, _stop.Token);
                }
                connection = await _server.AcceptAsync(linked.Token);
                // First of all: a lock that follows can only be shown when the tray knows that a PIN is set. While the service
                // does not know it, the tray does not count as connected, so a lock comes as the lock screen of Windows.
                if (_greeting is not null)
                {
                    _greeted = true; // before the greeting is made: a change from now on follows it
                    IReadOnlyList<TrayMessage>? greeting;
                    while ((greeting = _greeting()) is null) await Task.Delay(TimeSpan.FromSeconds(1), linked.Token);
                    foreach (var message in greeting)
                        await TrayProtocol.WriteAsync(connection.Stream, message, TrayDirection.ToTray, linked.Token);
                }
                _restrictions.MarkConnected(_session.SessionId, _clock());
                foreach (var message in _restrictions.MessagesFor(_session.SessionId, _clock()))
                    await TrayProtocol.WriteAsync(connection.Stream, message, TrayDirection.ToTray, linked.Token);
                lock (_gate) _connected = true;
                var incoming = ReadIncoming(connection, linked.Token);
                var outgoing = WriteOutgoing(connection, linked.Token);
                var completed = await Task.WhenAny(incoming, outgoing);
                await completed;
            }
            catch (EndOfStreamException) { }
            catch (OperationCanceledException) { }
            catch (Exception ex)
            {
                _log.LogDebug(ex, "Tray pipe session ended");
            }
            finally
            {
                try
                {
                    RequestStop();
                    try { linked?.Cancel(); } catch (ObjectDisposedException) { }
                    if (connection is not null)
                    {
                        _restrictions.MarkDisconnected(_session.SessionId, _clock());
                        await connection.DisposeAsync();
                    }
                    await _server.DisposeAsync();
                    linked?.Dispose();
                }
                finally
                {
                    _completed = true;
                }
            }
        }

        private async Task ReadIncoming(TrayPipeConnection connection, CancellationToken cancellationToken)
        {
            while (true)
            {
                var message = await TrayProtocol.ReadAsync(connection.Stream, TrayDirection.ToService,
                    Timeout.InfiniteTimeSpan, cancellationToken);
                if (message.Kind == TrayMessageKind.page)
                {
                    NotePage(message.Payload!.Value);
                    continue;
                }
                lock (_gate) _busy = true;
                try
                {
                    if (await _handle(_session.SessionId, _session.UserSid, message, cancellationToken) is { } response)
                        Enqueue(response);
                }
                finally
                {
                    lock (_gate)
                    {
                        _busy = false;
                        _heard = true;
                    }
                }
            }
        }

        private async Task WriteOutgoing(TrayPipeConnection connection, CancellationToken cancellationToken)
        {
            while (true)
            {
                TrayMessage? pending;
                bool response;
                lock (_gate)
                {
                    response = _responses.Count > 0;
                    pending = response ? _responses.Peek() : _pending.Count > 0 ? _pending.Peek() : null;
                }
                if (pending is null)
                {
                    await Task.Delay(TimeSpan.FromMilliseconds(50), cancellationToken);
                    continue;
                }
                await TrayProtocol.WriteAsync(connection.Stream, pending, TrayDirection.ToTray, cancellationToken);
                lock (_gate)
                {
                    var queue = response ? _responses : _pending;
                    if (queue.Count > 0 && ReferenceEquals(queue.Peek(), pending)) queue.Dequeue();
                }
            }
        }

        public IReadOnlyList<TrayMessage> PendingMessages()
        {
            // An answer belongs to the tray that asked, not to the next one.
            lock (_gate) return _responses.Where(m => m.Kind == TrayMessageKind.sos_result).Concat(_pending).ToArray();
        }

        public void RequestStop()
        {
            lock (_stopGate)
            {
                if (_stopDisposed) return;
                _stop.Cancel();
            }
        }

        public async Task StopAsync(CancellationToken cancellationToken = default)
        {
            RequestStop();
            Task? runTask;
            lock (_gate) runTask = _runTask;
            if (runTask is not null)
            {
                await runTask.WaitAsync(cancellationToken);
                DisposeStop();
                return;
            }
            if (TryBeginStopDispose())
                await _server.DisposeAsync();
        }

        public void Dispose()
        {
            RequestStop();
            Task? runTask;
            lock (_gate) runTask = _runTask;
            if (runTask is not null)
            {
                try
                {
                    if (runTask.Wait(DisposeWaitTimeout))
                        DisposeStop();
                }
                catch (AggregateException)
                {
                    DisposeStop();
                }
                return;
            }
            if (TryBeginStopDispose())
            {
                try { _server.DisposeAsync().AsTask().Wait(DisposeWaitTimeout); }
                catch (AggregateException) { }
            }
        }

        private void DisposeStop()
        {
            lock (_stopGate)
            {
                if (_stopDisposed) return;
                _stopDisposed = true;
                _stop.Dispose();
            }
        }

        private bool TryBeginStopDispose()
        {
            lock (_stopGate)
            {
                if (_stopDisposed) return false;
                _stopDisposed = true;
                _stop.Dispose();
                return true;
            }
        }
    }
}
