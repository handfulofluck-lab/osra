using System.Text.Json;

namespace FamilyShield.Agent.Services;

/// <summary>
/// A confirmed Lock or Pause is taken back when its page has not been in front for more than ten seconds, and confirmed
/// again when it is back. The parent then reads what is true at that moment. At most one change in ten seconds is sent:
/// faster ones are left out, and the last state is sent at the end. A restart of the computer forgets nothing.
/// </summary>
internal sealed class ConfirmedLock(Func<string?>? load = null, Action<string>? save = null)
{
    private static readonly TimeSpan Away = TimeSpan.FromSeconds(10);
    private static readonly TimeSpan BetweenChanges = TimeSpan.FromSeconds(10);
    private static readonly TimeSpan LastRetry = TimeSpan.FromMinutes(10);

    private readonly object _gate = new();
    private Saved? _state;
    private TimeSpan? _awaySince;
    private TimeSpan _lastLook;
    private TimeSpan _notBefore;
    private TimeSpan _retry = BetweenChanges;

    /// <summary>The newest confirmed command of each type, and whether the server has heard that they don't hold.</summary>
    private sealed record Saved(Dictionary<string, string> Commands, bool TakenBack);

    private Saved State => _state ??= Load();

    private Saved Load()
    {
        try
        {
            if (load?.Invoke() is { Length: > 0 } text && JsonSerializer.Deserialize<Saved>(text) is { Commands: not null } saved) return saved;
        }
        catch (JsonException)
        {
            // Not readable: nothing to take back until the next lock.
        }
        return new Saved([], false);
    }

    private void Keep(Saved state)
    {
        _state = state;
        save?.Invoke(JsonSerializer.Serialize(state));
    }

    /// <summary>The server has the confirmation of this command. Only the newest of its type counts there.</summary>
    public void Confirmed(string type, string commandId)
    {
        lock (_gate) Keep(State with { Commands = new Dictionary<string, string>(State.Commands) { [type] = commandId } });
    }

    /// <summary>The parent has ended the lock.</summary>
    public void Ended()
    {
        lock (_gate)
        {
            _awaySince = null;
            if (State.Commands.Count > 0) Keep(new Saved([], false));
        }
    }

    /// <summary>
    /// One look. <paramref name="inFront"/> is null while there is nothing to say: nobody is signed in, Windows shows its own
    /// page, or a parent has opened ours with the PIN. That time doesn't count, and it doesn't set the clock back either.
    /// <paramref name="disturbed"/>: it is in front, but another program keeps taking it away; then it is taken back at once.
    /// <paramref name="send"/> gets the command and whether it holds, and says whether the server answered.
    /// </summary>
    public async Task Look(bool? inFront, TimeSpan now, Func<string, bool, Task<bool>> send, bool disturbed = false)
    {
        string[] commands;
        bool takeBack;
        lock (_gate)
        {
            var passed = now - _lastLook;
            _lastLook = now;
            if (State.Commands.Count == 0)
            {
                _awaySince = null;
                return;
            }
            if (inFront is null)
            {
                _awaySince += passed;
                return;
            }
            if (inFront.Value) _awaySince = null;
            else _awaySince ??= now;
            takeBack = disturbed || _awaySince is { } since && (State.TakenBack || now - since > Away);
            if (takeBack == State.TakenBack || now < _notBefore) return;
            commands = [.. State.Commands.Values];
        }
        var answered = true;
        foreach (var command in commands) answered &= await send(command, !takeBack);
        lock (_gate)
        {
            if (!answered)
            {
                _notBefore = now + _retry;
                _retry = _retry * 2 < LastRetry ? _retry * 2 : LastRetry;
                return;
            }
            _notBefore = now + BetweenChanges;
            _retry = BetweenChanges;
            // An Unlock meanwhile has emptied the list. The server lets the newer command win.
            if (State.Commands.Count > 0) Keep(State with { TakenBack = takeBack });
        }
    }
}
