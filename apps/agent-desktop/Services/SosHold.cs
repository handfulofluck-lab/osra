using System.Text.Json;

namespace FamilyShield.Agent.Services;

/// <summary>
/// #241 (lead 8090328015; Ahmed 8090314234): an SOS runs from the key press or the button until it is over, and the
/// service keeps it in the same protected folder as the lock, so it survives the tray being closed and a restart of the
/// service:
///  - while the alert is not accepted yet it runs; it always ends 30 minutes after the last press;
///  - once accepted it runs 10 more minutes, and never past 30 minutes after the last press.
/// A state that cannot be read counts as running. <c>sos_clear</c> does nothing on the computer, as before.
/// </summary>
public sealed class SosHold
{
    public static readonly TimeSpan AfterAccepted = TimeSpan.FromMinutes(10);
    public static readonly TimeSpan FromLastPress = TimeSpan.FromMinutes(30);
    private static readonly JsonSerializerOptions JsonOptions = new(JsonSerializerDefaults.Web) { WriteIndented = false };

    private readonly Func<string?> _read;
    private readonly Action<string> _write;
    private readonly object _gate = new();
    private bool _unreadable;
    private Started? _state;

    /// <summary>The service keeps the hold beside the lock, in the protected data folder.</summary>
    public SosHold() : this(new ProtectedDataFile(ProtectedDataFile.InDataFolder("sos-hold.json"))) { }

    internal SosHold(ProtectedDataFile file) : this(file.Read, file.Write) { }

    internal SosHold(Func<string?> read, Action<string> write)
    {
        _read = read;
        _write = write;
    }

    /// <summary>A press of the SOS key or button. The alert is not accepted yet, and the press starts the hold afresh.</summary>
    public void Pressed(DateTimeOffset now)
    {
        lock (_gate) Keep(new Started(now, null));
    }

    /// <summary>The server took the alert: ten more minutes, unless the 30 minutes from the last press end earlier.</summary>
    public void Accepted(DateTimeOffset now)
    {
        lock (_gate)
        {
            // Nothing written down (an unreadable state): start from now, so the hold is never shorter than 10 minutes.
            var state = State() ?? new Started(now, null);
            Keep(state with { AcceptedAt = now });
        }
    }

    /// <summary>True while an SOS runs. A state that cannot be read counts as running.</summary>
    public bool IsRunning(DateTimeOffset now)
    {
        lock (_gate)
        {
            var state = State();
            if (_unreadable) return true; // also after State() has just found the state unreadable
            if (state is null) return false;
            var end = state.PressedAt + FromLastPress;
            if (state.AcceptedAt is { } accepted && accepted + AfterAccepted < end) end = accepted + AfterAccepted;
            return now < end;
        }
    }

    private Started? State()
    {
        if (_state is not null || _unreadable) return _state;
        try
        {
            var text = _read();
            if (string.IsNullOrWhiteSpace(text)) return null; // nothing pressed yet
            var state = JsonSerializer.Deserialize<Started>(text, JsonOptions);
            if (state is null || state.PressedAt == default)
            {
                _unreadable = true;
                return null;
            }
            _state = state;
            return state;
        }
        catch (Exception ex) when (ex is SystemException or JsonException)
        {
            _unreadable = true;
            return null;
        }
    }

    private void Keep(Started state)
    {
        _state = state;
        _unreadable = false;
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
