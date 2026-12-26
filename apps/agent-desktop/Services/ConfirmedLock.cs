namespace FamilyShield.Agent.Services;

/// <summary>
/// A confirmed Lock or Pause is taken back when its page has not been in front for more than ten seconds, and confirmed
/// again when it is back. The parent then reads what is true at that moment. At most one change in ten seconds is sent:
/// faster ones are left out, and the last state is sent at the end.
/// </summary>
internal sealed class ConfirmedLock
{
    private static readonly TimeSpan Away = TimeSpan.FromSeconds(10);
    private static readonly TimeSpan BetweenChanges = TimeSpan.FromSeconds(10);
    private static readonly TimeSpan LastRetry = TimeSpan.FromMinutes(10);

    private readonly object _gate = new();
    private readonly Dictionary<string, string> _commands = [];
    private TimeSpan? _awaySince;
    private TimeSpan _notBefore;
    private TimeSpan _retry = BetweenChanges;
    private bool _takenBack;

    /// <summary>The server has the confirmation of this command. Only the newest of its type counts there.</summary>
    public void Confirmed(string type, string commandId)
    {
        lock (_gate) _commands[type] = commandId;
    }

    /// <summary>The parent has ended the lock.</summary>
    public void Ended()
    {
        lock (_gate)
        {
            _commands.Clear();
            _awaySince = null;
            _takenBack = false;
        }
    }

    /// <summary>
    /// One look. <paramref name="inFront"/> is null while there is nothing to say: nobody is signed in, or a parent has
    /// opened the page with the PIN. <paramref name="send"/> gets the command and whether it holds, and says whether the server answered.
    /// </summary>
    public async Task Look(bool? inFront, TimeSpan now, Func<string, bool, Task<bool>> send)
    {
        string[] commands;
        bool takeBack;
        lock (_gate)
        {
            if (inFront is null || _commands.Count == 0)
            {
                _awaySince = null;
                return;
            }
            if (inFront.Value) _awaySince = null;
            else _awaySince ??= now;
            takeBack = _awaySince is { } since && (_takenBack || now - since > Away);
            if (takeBack == _takenBack || now < _notBefore) return;
            commands = [.. _commands.Values];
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
            if (_commands.Count > 0) _takenBack = takeBack;
        }
    }
}
