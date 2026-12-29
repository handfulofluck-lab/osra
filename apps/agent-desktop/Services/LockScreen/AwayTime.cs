namespace FamilyShield.Agent.Services;

/// <summary>
/// Counts how long another desktop was in front of the lock page. Each time is short, because the helper brings the page
/// back at once; this says when they are too many. Windows' own pages (sign-in, Ctrl+Alt+Del) don't count.
/// </summary>
internal sealed class AwayTime
{
    internal static readonly TimeSpan Window = TimeSpan.FromSeconds(10);
    internal static readonly TimeSpan MostInWindow = TimeSpan.FromSeconds(1);
    internal static readonly TimeSpan CountedFor = TimeSpan.FromMinutes(1);
    internal const int MostTimes = 3;

    // After its own page Windows may show the ordinary desktop for a moment. That isn't another program's doing.
    internal static readonly TimeSpan AfterWindows = TimeSpan.FromSeconds(1);

    // The page opens its field again after this time without a switch, so more switches in between are one closing.
    internal static readonly TimeSpan Quiet = TimeSpan.FromSeconds(2);

    private readonly Queue<(TimeSpan From, TimeSpan To)> _pieces = new();
    private readonly Queue<TimeSpan> _closings = new();
    private TimeSpan? _since;
    private TimeSpan? _lastSeen;
    private TimeSpan _shutSince;
    private TimeSpan? _windowsSeen;
    private bool _tooMuch;

    /// <summary>One look. Returns true at the start of each time away, when the page has to hear of it.</summary>
    public bool Look(bool away, TimeSpan now, bool windowsOwn = false)
    {
        if (windowsOwn) (away, _windowsSeen) = (false, now);
        if (away && _since is null && _windowsSeen is { } seen && now - seen < AfterWindows) away = false;
        var starts = away && _since is null;
        if (starts)
        {
            _since = now;
            if (_lastSeen is not { } last || now - last >= Quiet)
            {
                _closings.Enqueue(now);
                _shutSince = now;
            }
        }
        if (away) _lastSeen = now;
        if (!away && _since is { } since)
        {
            _pieces.Enqueue((since, now));
            _since = null;
        }
        while (_pieces.TryPeek(out var piece) && piece.To <= now - Window) _pieces.Dequeue();
        while (_closings.TryPeek(out var closing) && closing <= now - CountedFor) _closings.Dequeue();
        return starts;
    }

    /// <summary>
    /// More than one second in any ten; or the PIN field had to close three times in a minute; or it can't open for ten
    /// seconds, because the times away follow each other too closely, however short they are. Once it was too much, it is over
    /// only after a whole minute without any, so that the parent's phone doesn't change its word to and fro.
    /// </summary>
    public bool TooMuch(TimeSpan now)
    {
        var from = now - Window;
        var sum = _pieces.Aggregate(TimeSpan.Zero, (all, piece) => all + (piece.To - (piece.From > from ? piece.From : from)));
        if (_since is { } since) sum += now - (since > from ? since : from);
        var shut = _lastSeen is { } last && now - last < Quiet && now - _shutSince > Window;
        if (sum > MostInWindow || _closings.Count >= MostTimes || shut) _tooMuch = true;
        else if (_since is null && (_lastSeen is not { } end || now - end >= CountedFor)) _tooMuch = false;
        return _tooMuch;
    }
}
