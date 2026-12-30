namespace FamilyShield.Agent.Services;

/// <summary>
/// #1133: when a digit of the PIN may be missing, the entry is neither sent nor counted, and the page asks for the PIN again, at
/// most three times in a row. All windows of the page share one of these. Used only on the page's own thread.
/// </summary>
internal sealed class LostKeys
{
    private const int MostInARow = 3;
    private bool _away;
    private bool _doubtful;
    private bool _asking;
    private int _refused;

    /// <summary>What is typed now doesn't come to the page. An entry that was sent already is complete.</summary>
    public void Gone()
    {
        _away = true;
        if (!_asking) _doubtful = true;
    }

    public void Back() => _away = false;

    /// <summary>The field is empty, so the next digit begins a new entry.</summary>
    public void Emptied() => _doubtful = _away;

    /// <summary>Asked once for each entry, before it is sent. True: it isn't sent.</summary>
    public bool Refuses()
    {
        if (!_doubtful || _refused >= MostInARow) return false;
        _refused++;
        _doubtful = _away;
        return true;
    }

    public void Sent()
    {
        _asking = true;
        _doubtful = false;
        _refused = 0;
    }

    public void Answered() => _asking = false;
}
