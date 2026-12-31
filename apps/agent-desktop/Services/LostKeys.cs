namespace FamilyShield.Agent.Services;

/// <summary>
/// #1133: when a digit of the PIN may be missing, the entry is neither sent nor counted, and the page asks for the PIN again, at
/// most three times in a row. All windows of the page share one of these. Used only on the page's own thread.
/// </summary>
/// <param name="clock">Milliseconds that only go forward, never the time of day.</param>
internal sealed class LostKeys(Func<long>? clock = null)
{
    private const int MostInARow = 3;
    private const long Quiet = 10_000;
    private readonly Func<long> _clock = clock ?? (() => Environment.TickCount64);
    private bool _away;
    private long _backAt;
    private bool _begun;
    private bool _doubtful;
    private bool _asking;
    private int _refused;
    private int _missed;

    /// <summary>What is typed now doesn't come to the page. An entry that was sent already is complete.</summary>
    public void Gone()
    {
        _away = true;
        if (!_asking) _doubtful = true;
    }

    public void Back()
    {
        if (!_away) return;
        _away = false;
        _backAt = _clock();
    }

    /// <summary>
    /// The page's look, five times a second: another program can have the keys from the moment the page opens, and then Windows
    /// tells the page nothing. One look without them may fall into the opening itself, when nobody can have typed yet.
    /// </summary>
    public void Look(bool here)
    {
        _missed = here ? 0 : _missed + 1;
        if (here) Back();
        else if (_missed > 1) Gone();
    }

    /// <summary>
    /// A digit has come into the field. Only the first one of an entry is asked: when the keys were here for the ten seconds
    /// before it without a break, nobody was typing when they were lost, and nothing is missing.
    /// </summary>
    public void Digit()
    {
        Back();
        if (_begun) return;
        _begun = true;
        if (_clock() - _backAt >= Quiet) _doubtful = false;
    }

    /// <summary>The field is empty, so the next digit begins a new entry.</summary>
    public void Emptied()
    {
        _begun = false;
        _doubtful = _away;
    }

    /// <summary>
    /// Asked once for each entry, before it is sent. True: it isn't sent. An empty field has nothing to send, so it uses up none
    /// of the three.
    /// </summary>
    public bool Refuses(bool empty = false)
    {
        if (!_doubtful || (!empty && _refused >= MostInARow)) return false;
        if (!empty) _refused++;
        _doubtful = _away;
        return true;
    }

    public void Sent()
    {
        _asking = true;
        _doubtful = false;
    }

    /// <param name="looked">
    /// Whether the service looked at the entry. Only then there are three times anew: otherwise a program that takes digits away
    /// could keep a parent out for ever, with an entry in between that no service has seen.
    /// </param>
    public void Answered(bool looked)
    {
        _asking = false;
        if (looked) _refused = 0;
    }
}
