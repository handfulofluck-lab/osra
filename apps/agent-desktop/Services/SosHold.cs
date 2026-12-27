using System.Text.Json;

namespace FamilyShield.Agent.Services;

/// <summary>
/// #241 (lead 8090328015; Ahmed 8090314234, 8091366037; Codex 8091258694): an SOS runs from the key press or the button
/// until it is over, and the service keeps it in the same protected folder as the lock, so it survives the tray being
/// closed and a restart of the service:
///  - while the alert is not accepted yet it runs; it always ends 30 minutes after the last press;
///  - once accepted it runs 10 more minutes, and never past 30 minutes after the last press;
///  - an acceptance belongs to its own press (a late answer to an earlier press changes nothing);
///  - a press (or an acceptance) that lies in the future, because the clock was set back, counts from now;
///  - a note that cannot be read counts as running for 30 minutes from the moment it is found, then a fresh, empty
///    note replaces it; if that write fails the 30 minutes still end in memory.
/// <c>sos_clear</c> does nothing on the computer, as before.
/// </summary>
public sealed class SosHold
{
    public static readonly TimeSpan AfterAccepted = TimeSpan.FromMinutes(10);
    public static readonly TimeSpan FromLastPress = TimeSpan.FromMinutes(30);
    private static readonly JsonSerializerOptions JsonOptions = new(JsonSerializerDefaults.Web) { WriteIndented = false };

    private readonly Func<string?> _read;
    private readonly Action<string> _write;
    private readonly object _gate = new();
    private bool _known;            // the state below is the one to use (read from the note, pressed, or an unreadable note ended)
    private Started? _state;
    private DateTimeOffset? _unreadableUntil;
    private DateTimeOffset? _pressAnchor;     // when a press (or acceptance) lying in the future was first seen: counts from then
    private DateTimeOffset? _acceptedAnchor;
    private long _generation;

    /// <summary>The service keeps the hold beside the lock, in the protected data folder.</summary>
    public SosHold() : this(new ProtectedDataFile(ProtectedDataFile.InDataFolder("sos-hold.json"))) { }

    internal SosHold(ProtectedDataFile file) : this(file.Read, file.Write) { }

    internal SosHold(Func<string?> read, Action<string> write)
    {
        _read = read;
        _write = write;
    }

    /// <summary>
    /// A press of the SOS key or button. The alert is not accepted yet, and the press starts the hold afresh. The returned
    /// generation belongs to this press: an acceptance that belongs to another one changes nothing.
    /// </summary>
    public long Pressed(DateTimeOffset now)
    {
        lock (_gate)
        {
            _generation++;
            Keep(new Started(now, null));
            return _generation;
        }
    }

    /// <summary>
    /// The server took the alert of the press with this generation: ten more minutes, unless the 30 minutes from the
    /// last press end earlier. A late answer for an earlier press changes nothing.
    /// </summary>
    public void Accepted(DateTimeOffset now, long press)
    {
        lock (_gate)
        {
            if (press != _generation || _state is null) return;
            Keep(_state with { AcceptedAt = now });
        }
    }

    /// <summary>
    /// True while an SOS runs. A note that cannot be read counts as running for 30 minutes from the moment it is
    /// found; then it is replaced by a fresh, empty note and the hold ends, also in memory when that write fails.
    /// </summary>
    public bool IsRunning(DateTimeOffset now)
    {
        lock (_gate)
        {
            Load(now);
            if (_unreadableUntil is { } until)
            {
                if (now < until) return true;
                _unreadableUntil = null;
                _state = null;
                _known = true; // the damaged note is not read again until a new press writes one
                try
                {
                    _write(string.Empty);
                }
                catch (Exception ex) when (ex is SystemException)
                {
                    // The end still holds in memory; the next write tries again.
                }
                return false;
            }
            if (_state is null) return false;
            // #241 (Ahmed 8091366037 point 2): a press or an acceptance that lies in the future because the clock was
            // set back counts from the moment it was first seen like that, so the hold ends in time and does not run
            // on with every look.
            var pressedAt = Anchor(_state.PressedAt, now, ref _pressAnchor);
            var end = pressedAt + FromLastPress;
            if (_state.AcceptedAt is { } accepted)
            {
                var acceptedAt = Anchor(accepted, now, ref _acceptedAnchor);
                if (acceptedAt + AfterAccepted < end) end = acceptedAt + AfterAccepted;
            }
            return now < end;
        }
    }

    private static DateTimeOffset Anchor(DateTimeOffset value, DateTimeOffset now, ref DateTimeOffset? anchor)
    {
        if (value <= now) return value;
        anchor ??= now;
        return anchor.Value < value ? anchor.Value : value;
    }

    private void Load(DateTimeOffset now)
    {
        if (_known) return;
        _known = true;
        try
        {
            var text = _read();
            if (string.IsNullOrWhiteSpace(text)) return; // nothing pressed yet
            var state = JsonSerializer.Deserialize<Started>(text, JsonOptions);
            if (state is null || state.PressedAt == default)
            {
                _unreadableUntil = now + FromLastPress;
                return;
            }
            _state = state;
        }
        catch (Exception ex) when (ex is SystemException or JsonException)
        {
            _unreadableUntil = now + FromLastPress;
        }
    }

    private void Keep(Started state)
    {
        _state = state;
        _known = true;
        _unreadableUntil = null;
        _pressAnchor = null;
        _acceptedAnchor = null;
        try
        {
            _write(JsonSerializer.Serialize(state, JsonOptions));
        }
        catch (Exception ex) when (ex is SystemException)
        {
            // Kept in memory only: the hold still applies until the service ends, and the next write tries again.
        }
    }

    private sealed record Started
    {
        public DateTimeOffset PressedAt { get; init; }
        public DateTimeOffset? AcceptedAt { get; init; }

        public Started(DateTimeOffset pressedAt, DateTimeOffset? acceptedAt)
        {
            PressedAt = pressedAt;
            AcceptedAt = acceptedAt;
        }

        public Started() { }
    }
}
