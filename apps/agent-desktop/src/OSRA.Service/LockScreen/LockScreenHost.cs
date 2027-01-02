using System.IO.Pipes;
using System.Text.Json;
using FamilyShield.Agent.Services;
using Microsoft.Win32;

namespace OSRA.Service.LockScreen;

/// <summary>One lock page on a desktop of its own, seen from the service.</summary>
internal interface ILockScreen : IDisposable
{
    /// <summary>The newest report of its helper, or null before the first one.</summary>
    ScreenMessage? Report { get; }
    TimeSpan ReportedAt { get; }

    /// <summary>The helper's exit code, or null while it runs.</summary>
    int? Ended { get; }
    void Tell(ScreenMessage message);
}

/// <summary>
/// #624: decides by the service's own record in which session a lock page lies on a desktop of its own, and starts and ends
/// the helper there. The tray's page stays on the ordinary desktop all the time: whenever this one can't be made, or has
/// gone, that one is in front.
/// </summary>
internal sealed class LockScreenHost : BackgroundService, ILockScreens
{
    /// <summary>Only an administrator can write there. 0 leaves the tray's page as the only one.</summary>
    internal const string SwitchKey = @"SOFTWARE\OSRA";
    internal const string SwitchName = "LockPageOnItsOwnDesktop";

    private static readonly TimeSpan Interval = TimeSpan.FromMilliseconds(200);
    private static readonly TimeSpan Fresh = TimeSpan.FromSeconds(3);
    private static readonly TimeSpan StartsForgotten = TimeSpan.FromMinutes(10);
    private const int MostStarts = 3;
    private static readonly TimeSpan CoveredTooLong = TimeSpan.FromSeconds(10);
    private static readonly TimeSpan BetweenRecords = TimeSpan.FromSeconds(1);

    private readonly TrayServerWorker _worker;
    private readonly IInteractiveSessionSource _sessions;
    private readonly ILogger<LockScreenHost> _log;
    private readonly Dictionary<int, Place> _places = [];
    private readonly object _gate = new();

    internal Func<int, ScreenMessage?, Action<int, ScreenMessage>, ILockScreen> Open;
    internal Func<bool> SwitchedOn = ReadSwitch;

    /// <summary>
    /// Which page each person sees, and whether it is in front: what the parent's phone goes by. For support, and for the
    /// tests, which must notice when the tray's page came instead of this one.
    /// </summary>
    internal Action<string> Record = new ProtectedDataFile(ProtectedDataFile.InDataFolder("lock-page.json")).Write;
    private string? _recorded;
    private TimeSpan _recordedAt;
    internal Func<TimeSpan> Uptime = () => TimeSpan.FromMilliseconds(Environment.TickCount64);

    /// <summary>One session, for as long as somebody is signed in there.</summary>
    private sealed class Place
    {
        public ILockScreen? Screen;
        public PageReason? Reason;
        public bool Wanted;
        public bool GivenUp;
        public bool NeverHere;
        public bool SendingSos;
        public List<TimeSpan> Starts { get; } = [];

        /// <summary>Windows' programs that ran before the lock, as long as their helper hasn't started them again.</summary>
        public Aid[] RanBefore = [];

        /// <summary>What the helper itself has started and not ended yet. After a crash they are still on Windows' list.</summary>
        public Aid[] Ours = [];

        public void Forget() => (RanBefore, Ours) = ([], []);

        /// <summary>How long something has been lying over the tray's page, without the time of Windows' own pages.</summary>
        public TimeSpan Covered;
        public TimeSpan LastLook;
    }

    public LockScreenHost(TrayServerWorker worker, IInteractiveSessionSource sessions, ILogger<LockScreenHost> log)
    {
        _worker = worker;
        _sessions = sessions;
        _log = log;
        Open = static (sessionId, words, heard) => new LockScreen(sessionId, words, heard);
        worker.Screens = this;
    }

    internal static bool ReadSwitch()
    {
        using var key = Registry.LocalMachine.OpenSubKey(SwitchKey);
        return key?.GetValue(SwitchName) is not 0;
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
                    Look();
                }
                catch (Exception ex)
                {
                    _log.LogError(ex, "Could not look after the lock pages");
                }
            }
        }
        catch (OperationCanceledException)
        {
            // normal shutdown
        }
        finally
        {
            // Without its pipe each helper goes back to the ordinary desktop, where the tray's page is.
            lock (_gate)
            {
                foreach (var place in _places.Values) place.Screen?.Dispose();
                _places.Clear();
            }
        }
    }

    internal void Look()
    {
        var people = _sessions.List().Where(s => s.SessionId > 0 && s.IsActive).DistinctBy(s => s.SessionId).ToArray();
        var active = people.Select(s => s.SessionId).ToArray();
        var pages = new List<object>();
        foreach (var (sessionId, userSid, _) in people)
        {
            LookAt(sessionId, userSid);
            if (LookAtTheTray(sessionId, userSid) is not { } tray) continue;
            pages.Add(new { session = sessionId, page = tray ? "tray" : "own", inFront = _worker.PageInFrontIn(sessionId) });
        }
        Write(JsonSerializer.Serialize(pages));
        lock (_gate)
        {
            // Somebody else is at the computer now. This person's page comes again with them.
            foreach (var gone in _places.Keys.Except(active).ToArray())
            {
                _places[gone].Screen?.Dispose();
                _places.Remove(gone);
            }
        }
    }

    /// <summary>
    /// Null without a lock, otherwise whether the tray's page is the one that counts. That one can be covered for longer, so
    /// after ten seconds the parent is told in the same way as for the other page.
    /// </summary>
    private bool? LookAtTheTray(int sessionId, string userSid)
    {
        var locked = _worker.PageFor(sessionId, userSid) is not null;
        var tray = StateOf(sessionId) == ScreenState.None;
        var covered = locked && tray ? _worker.TrayPageCovered(sessionId) : false;
        bool tooLong;
        lock (_gate)
        {
            if (!_places.TryGetValue(sessionId, out var place)) return locked ? tray : null;
            var now = Uptime();
            var passed = now - place.LastLook;
            place.LastLook = now;
            // After a sleep of the computer the first look counts for one second at most.
            if (covered == true) place.Covered += passed < BetweenRecords ? passed : BetweenRecords;
            if (covered == false) place.Covered = TimeSpan.Zero;
            tooLong = place.Covered > CoveredTooLong;
        }
        if (tooLong) _worker.ReportDisturbance();
        return locked ? tray : null;
    }

    private void Write(string pages)
    {
        var now = Uptime();
        if (pages == _recorded || _recorded is not null && now - _recordedAt < BetweenRecords) return;
        _recordedAt = now;
        try
        {
            Record(pages);
            _recorded = pages;
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException)
        {
            _log.LogDebug(ex, "Could not write down which lock page is in front");
        }
    }

    private void LookAt(int sessionId, string userSid)
    {
        var reason = _worker.PageFor(sessionId, userSid);
        // Never under the lock below: the worker asks for a page's state while it holds its own.
        if (IsDisturbed(sessionId)) _worker.ReportDisturbance();
        lock (_gate)
        {
            if (!_places.TryGetValue(sessionId, out var place)) _places[sessionId] = place = new Place();
            if (reason is null)
            {
                Finish(sessionId, place);
                (place.Wanted, place.GivenUp, place.NeverHere) = (false, false, false);
                place.Starts.Clear();
                return;
            }
            if (!SwitchedOn())
            {
                Finish(sessionId, place);
                place.Wanted = false;
                return;
            }
            place.Wanted = true;
            if (place.Screen is { Ended: { } code })
            {
                if (EndedInOrder(code)) place.Forget();
                Close(place);
                place.NeverHere |= code == LockScreenHelper.NotPossible;
                place.GivenUp |= code == LockScreenHelper.PageFailed;
                _log.LogWarning("The lock page's helper in session {SessionId} has ended ({Code})", sessionId, code);
            }
            if (place.Screen is { } screen && place.Reason != reason)
            {
                screen.Tell(Words(reason.Value, []));
                place.Reason = reason;
            }
            if (place.Screen is not null || place.NeverHere || place.GivenUp) return;
            var now = Uptime();
            place.Starts.RemoveAll(at => now - at > StartsForgotten);
            if (place.Starts.Count >= MostStarts)
            {
                _log.LogError("The lock page's helper in session {SessionId} ends again and again; the page on the ordinary desktop stays", sessionId);
                place.GivenUp = true;
                // Its first step is to go to the ordinary desktop, and without words for a page it opens none.
                Start(sessionId, place, StartAgain(place));
                place.Forget();
                Close(place);
                return;
            }
            place.Starts.Add(now);
            place.Reason = reason;
            Start(sessionId, place, Words(reason.Value, place.RanBefore, place.Ours));
        }
    }

    private void Start(int sessionId, Place place, ScreenMessage? words)
    {
        try
        {
            place.Screen = Open(sessionId, words, Heard);
        }
        catch (Exception ex)
        {
            _log.LogError(ex, "The lock page's helper did not start in session {SessionId}", sessionId);
        }
    }

    private static bool EndedInOrder(int code) => code is 0 or LockScreenHelper.NotPossible or LockScreenHelper.PageFailed;

    private static ScreenMessage? StartAgain(Place place) =>
        place.RanBefore.Length + place.Ours.Length == 0
            ? null
            : new ScreenMessage(ScreenMessageKind.aids) { Running = place.RanBefore, Ours = place.Ours };

    /// <summary>
    /// The page isn't wanted any more. Its helper starts what ran before the lock again; where it has crashed, a new one does
    /// only that.
    /// </summary>
    private void Finish(int sessionId, Place place)
    {
        if (place.Screen is { } screen && (screen.Ended is not { } code || EndedInOrder(code))) place.Forget();
        Close(place);
        if (StartAgain(place) is not { } words) return;
        Start(sessionId, place, words);
        place.Forget();
        Close(place);
    }

    private static void Close(Place place)
    {
        place.Screen?.Dispose();
        place.Screen = null;
    }

    /// <summary>Only the reason: the page chooses the words in the person's language.</summary>
    internal static ScreenMessage Words(PageReason reason, Aid[] ranBefore, Aid[]? ours = null) =>
        new(ScreenMessageKind.show) { Reason = reason, Running = ranBefore.Length == 0 ? null : ranBefore, Ours = ours is { Length: > 0 } ? ours : null };

    private ScreenState StateOf(Place place)
    {
        if (!place.Wanted || place.NeverHere || place.GivenUp) return ScreenState.None;
        if (place.Screen?.Report is not { } report) return ScreenState.Starting;
        if (Uptime() - place.Screen.ReportedAt > Fresh) return ScreenState.NotInFront;
        return report.WindowsOwn ? ScreenState.WindowsOwn : report.InFront ? ScreenState.InFront : ScreenState.NotInFront;
    }

    public ScreenState StateOf(int sessionId)
    {
        lock (_gate) return _places.TryGetValue(sessionId, out var place) ? StateOf(place) : ScreenState.None;
    }

    public bool IsDisturbed(int sessionId)
    {
        lock (_gate)
            return _places.TryGetValue(sessionId, out var place) && StateOf(place) != ScreenState.None && place.Screen?.Report?.Disturbed == true;
    }

    public void SosResult(int sessionId, bool accepted) =>
        Tell(sessionId, new ScreenMessage(ScreenMessageKind.sos_result) { Accepted = accepted });

    private void Tell(int sessionId, ScreenMessage message)
    {
        lock (_gate) if (_places.TryGetValue(sessionId, out var place)) place.Screen?.Tell(message);
    }

    /// <summary>A question from the page. Its answer takes a moment, and the reports go on meanwhile.</summary>
    internal void Heard(int sessionId, ScreenMessage message)
    {
        switch (message.Kind)
        {
            case ScreenMessageKind.aids:
                lock (_gate) if (_places.TryGetValue(sessionId, out var place)) (place.RanBefore, place.Ours) = (message.Running ?? [], message.Ours ?? []);
                break;
            case ScreenMessageKind.pin:
                _ = Task.Run(() => CheckPin(sessionId, message));
                break;
            case ScreenMessageKind.open:
                _ = Task.Run(() => OpenWithPin(sessionId, message));
                break;
            case ScreenMessageKind.sos:
                _ = Task.Run(() => SendSos(sessionId));
                break;
            case ScreenMessageKind.trouble:
                _log.LogWarning("Session {SessionId}: {Text}", sessionId, message.Text);
                break;
        }
    }

    internal async Task CheckPin(int sessionId, ScreenMessage question)
    {
        try
        {
            var answer = await _worker.FromScreen(sessionId, TrayMessages.PinCheck(question.Id!, question.Text!), CancellationToken.None);
            var result = TrayMessages.Read<TrayMessages.PinResultPayload>(answer!);
            Tell(sessionId, ScreenMessage.Result(question.Id!, new PinReply(result.Answer, result.Minutes)));
        }
        catch (Exception ex)
        {
            _log.LogError(ex, "Could not answer the lock page about a PIN");
        }
    }

    /// <summary>
    /// How long, after the right PIN. The page has nothing to do then: <see cref="Look"/> ends it. Only a "no" goes back.
    /// </summary>
    internal async Task OpenWithPin(int sessionId, ScreenMessage choice)
    {
        try
        {
            var answer = await _worker.FromScreen(sessionId, TrayMessages.PinOpen(choice.Id!, choice.Choice!.Value), CancellationToken.None);
            Tell(sessionId, new ScreenMessage(ScreenMessageKind.open_result)
            {
                Id = choice.Id, Accepted = TrayMessages.Read<TrayMessages.PinOpenResultPayload>(answer!).Opened,
            });
        }
        catch (Exception ex)
        {
            _log.LogError(ex, "Could not open the computer after a PIN on the lock page");
        }
    }

    /// <summary>Until it has gone out, as the tray does it, and also when the page has closed meanwhile. One at a time.</summary>
    internal async Task SendSos(int sessionId)
    {
        Place? place;
        lock (_gate)
        {
            if (!_places.TryGetValue(sessionId, out place) || place.SendingSos) return;
            place.SendingSos = true;
        }
        try
        {
            while (true)
            {
                try
                {
                    var answer = await _worker.FromScreen(sessionId, new TrayMessage(TrayMessageKind.sos), CancellationToken.None);
                    if (answer!.Payload!.Value.GetProperty("accepted").GetBoolean()) return;
                }
                catch (Exception ex)
                {
                    _log.LogError(ex, "An SOS from the lock page did not go out; trying again");
                }
                await Task.Delay(TimeSpan.FromSeconds(2));
            }
        }
        finally
        {
            lock (_gate) place.SendingSos = false;
        }
    }

    /// <summary>The real one: a helper as SYSTEM in the session, and two pipes without a name.</summary>
    private sealed class LockScreen : ILockScreen
    {
        private readonly AnonymousPipeServerStream _down = new(PipeDirection.Out, HandleInheritability.Inheritable);
        private readonly AnonymousPipeServerStream _up = new(PipeDirection.In, HandleInheritability.Inheritable);
        private readonly Started _helper;
        private volatile ScreenMessage? _report;
        private long _reportedAt;

        public LockScreen(int sessionId, ScreenMessage? words, Action<int, ScreenMessage> heard)
        {
            try
            {
                _helper = SessionLauncher.StartHelper(sessionId,
                    $"{LockScreenHelper.Argument} {_down.GetClientHandleAsString()} {_up.GetClientHandleAsString()}");
            }
            catch
            {
                _down.Dispose();
                _up.Dispose();
                throw;
            }
            _down.DisposeLocalCopyOfClientHandle();
            _up.DisposeLocalCopyOfClientHandle();
            if (words is not null) Tell(words);
            new Thread(() => Listen(sessionId, heard)) { IsBackground = true, Name = "OsraLockScreen" }.Start();
        }

        public ScreenMessage? Report => _report;
        public TimeSpan ReportedAt => TimeSpan.FromMilliseconds(Volatile.Read(ref _reportedAt));
        public int? Ended => !_helper.HasExited ? null : ScreenNative.GetExitCodeProcess(_helper.Handle, out var code) ? (int)code : -1;

        private void Listen(int sessionId, Action<int, ScreenMessage> heard)
        {
            try
            {
                while (ScreenChannel.Read(_up) is { } message)
                {
                    if (message.Kind == ScreenMessageKind.report)
                    {
                        Volatile.Write(ref _reportedAt, Environment.TickCount64);
                        _report = message;
                    }
                    else heard(sessionId, message);
                }
            }
            catch (InvalidDataException)
            {
                _helper.End();
            }
            finally
            {
                _up.Dispose();
            }
        }

        public void Tell(ScreenMessage message)
        {
            try
            {
                ScreenChannel.Write(_down, message);
            }
            catch (Exception ex) when (ex is IOException or ObjectDisposedException or InvalidOperationException)
            {
                // The helper has ended; the next look sees it.
            }
        }

        /// <summary>
        /// Without its pipe the helper ends by itself, the ordinary desktop first. Nobody waits for it here: while Windows
        /// shows its own page, it may take as long as that does.
        /// </summary>
        public void Dispose()
        {
            _down.Dispose();
            _helper.Dispose();
        }
    }
}
