namespace FamilyShield.Agent.Services;

/// <summary>
/// #241 (lead 8089801590, 8090257598, 8090328015; Ahmed 8089783684, 8090314234): one question to the service — is the
/// computer closed right now? Closed means any of: a parent's Lock or Pause on a session or the computer, an internet
/// pause (<see cref="LocalRuleStore.Paused"/>), bedtime or the day used up (<see cref="DuePage"/>), the wait after wrong
/// PINs, an SOS that runs (<see cref="SosHold"/>), a ring that sounds, or a page that is really in front. A paused plan
/// or ended protection (<see cref="PageDue.released"/>) is not closed. Anything that cannot be read counts as closed.
/// The updater asks this before the tray is closed and passes it on so the installer asks once more right before it starts.
/// </summary>
public sealed class ClosedComputer
{
    /// <summary>The tray rings five tones of a second each (<c>TrayUserActions.Ring</c>); one second to spare.</summary>
    public static readonly TimeSpan RingSounding = TimeSpan.FromSeconds(6);

    private readonly DesktopRestrictionState _restrictions;
    private readonly LocalRuleStore _store;
    private readonly ServicePairing _pairing;
    private readonly Func<bool> _pinWaiting;
    private readonly SosHold _sos;
    private readonly Func<bool> _signedIn;
    private readonly Func<DateTimeOffset> _clock;
    private readonly Func<long> _runningMs;
    private readonly object _gate = new();
    private long? _ringStartedMs;

    public ClosedComputer(DesktopRestrictionState restrictions, LocalRuleStore store, ServicePairing pairing, PinTries tries,
        Func<DateTimeOffset>? clock = null, SosHold? sos = null, Func<bool>? pinWaiting = null, Func<bool>? somebodySignedIn = null,
        Func<long>? runningMs = null)
    {
        _restrictions = restrictions;
        _store = store;
        _pairing = pairing;
        _pinWaiting = pinWaiting ?? (() => tries.IsWaiting());
        _clock = clock ?? (() => DateTimeOffset.UtcNow);
        _sos = sos ?? new SosHold();
        _signedIn = somebodySignedIn ?? (() => false);
        _runningMs = runningMs ?? (() => Environment.TickCount64);
    }

    /// <summary>
    /// #626 / osra#241 (lead 8092905813, 8093386387 point 1; Ahmed 8093641876; Windows thread 8093484448): is somebody
    /// signed in at the computer right now? No update runs while anybody is signed in — a locked session, one in the
    /// background and one switched away from count. The answer comes from <see cref="IInteractiveSessionSource.AnybodySignedIn"/>;
    /// a throw counts as signed in.
    /// </summary>
    public bool SomebodySignedIn()
    {
        try
        {
            return _signedIn();
        }
        catch (Exception)
        {
            return true;
        }
    }

    /// <summary>The one answer. A source that throws counts as closed.</summary>
    public bool IsClosedNow()
    {
        try
        {
            var now = _clock();
            if (_restrictions.AnyRestriction()) return true;       // a parent's Lock, Pause, wind-down; unreadable state
            if (_store.Paused) return true;                        // the internet is paused by a parent
            if (PageDueNow() is PageDue.bedtime or PageDue.used_up) return true;
            if (_pinWaiting()) return true;                        // the wait after wrong PINs
            if (_sos.IsRunning(now)) return true;                  // an SOS from the press until it is over
            if (RingIsSounding(now)) return true;                  // a ring, while it sounds
            return false;
        }
        catch (Exception)
        {
            return true;
        }
    }

    /// <summary>The service's own answer to which page about the times is due, as <c>TrayServerWorker</c> tells the tray.</summary>
    public PageDue PageDueNow()
    {
        if (_pairing.Pairing is null) _pairing.State();
        // Same as TrayServerWorker: bedtime is in the computer's local time of day.
        return _pairing.Pairing is { } id && _store.EnrollmentMatches(id) ? DuePage.At(_store, _clock().LocalDateTime) : PageDue.none;
    }

    /// <summary>The SOS key or button was pressed in the tray: the alert is not accepted yet. The answer is this press's generation.</summary>
    internal long NoteSosPressed(DateTimeOffset now) => _sos.Pressed(now);

    /// <summary>The server took the SOS alert of the press with this generation (a late answer for an earlier press changes nothing).</summary>
    internal void NoteSosAccepted(DateTimeOffset now, long press) => _sos.Accepted(now, press);

    /// <summary>A ring command reached the service; the tray sounds it for a few seconds.</summary>
    internal void NoteRingStarted()
    {
        lock (_gate) _ringStartedMs = _runningMs();
    }

    /// <summary>#241 (Ahmed 8091366037 point 2): the ring runs on the running clock, so a computer clock set back does not hold it.</summary>
    private bool RingIsSounding(DateTimeOffset now)
    {
        lock (_gate) return _ringStartedMs is { } started && _runningMs() - started < (long)RingSounding.TotalMilliseconds;
    }
}
