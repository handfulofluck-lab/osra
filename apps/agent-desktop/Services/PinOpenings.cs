using System.Net;
using Microsoft.Win32;

namespace FamilyShield.Agent.Services;

/// <summary>
/// osra#2248: what the service does with <see cref="PinOpenTime"/>. It stores the parent's choice before anything opens, knows
/// for which accounts the computer is open, ends the time, and tells the server about both.
/// </summary>
public sealed class PinOpenings
{
    private readonly PinOpenStore _store;
    private readonly Func<long> _runningMs;
    private readonly string _start;
    private readonly ILogger _log;
    private readonly object _gate = new();
    private readonly SemaphoreSlim _oneSender = new(1, 1);
    private PinOpening? _opening;

    /// <summary>For the tests on a real Windows. Only an administrator can write there, and it can only make the time shorter.</summary>
    internal const string SecondsName = "PinOpenSecondsInAMinute";
    internal Func<int> SecondsInAMinute = () => 60;

    /// <summary>What is true here, but not on the disk yet. It is written again with the next look.</summary>
    private Func<PinOpenState, PinOpenState>? _notStored;

    /// <summary>Reports that the server has settled. A disk that can't be written must not bring them back.</summary>
    private readonly HashSet<PinOpenReport> _settled = [];

    /// <summary>An opening with an end is over when the service starts again. "Until a parent locks it again" goes on.</summary>
    private bool _firstLook = true;

    public PinOpenings(ILogger<PinOpenings> log)
        : this(new PinOpenStore(new ProtectedDataFile(ProtectedDataFile.InDataFolder("pin-open.json")), log),
            () => Environment.TickCount64, WindowsStart.Id, log) => SecondsInAMinute = () =>
        {
            using var key = Registry.LocalMachine.OpenSubKey(@"SOFTWARE\OSRA");
            return key?.GetValue(SecondsName) is int seconds ? Math.Clamp(seconds, 1, 60) : 60;
        };

    /// <param name="runningMs">Windows' running clock. Setting the date or the time does not move it; sleep counts.</param>
    /// <param name="thisStart">Another value after each restart of Windows.</param>
    internal PinOpenings(PinOpenStore store, Func<long> runningMs, Func<string> thisStart, ILogger log)
    {
        _store = store;
        _runningMs = runningMs;
        _log = log;
        try
        {
            _start = thisStart();
        }
        catch (Exception ex)
        {
            // Then this run of the service counts as a start of its own, and a time ends with it.
            _log.LogError(ex, "Could not tell this start of Windows from the last one");
            _start = Guid.NewGuid().ToString("N");
        }
        var state = _store.Now();
        _opening = state.Opening;
        // Then it counts as over, and it must not come back with a later start.
        if (state.Unreadable) _notStored = disk => disk with { Opening = null };
    }

    /// <summary>Keeps nothing. For a part of the program that has no protected folder.</summary>
    internal static PinOpenings InMemory(ILogger log)
    {
        string? text = null;
        return new PinOpenings(new PinOpenStore(() => text, written => text = written, log), () => Environment.TickCount64, () => "this start", log);
    }

    /// <summary>Whether a parent has opened the computer for this Windows account, and the time still runs.</summary>
    public bool IsFor(string account)
    {
        lock (_gate) return _opening is { OnlyTimes: false } opening && opening.IsFor(account) && !Over(opening);
    }

    /// <summary>What a parent's PIN has ended in this account and what stays ended now.</summary>
    internal PinEnded EndedFor(string account)
    {
        lock (_gate) return _opening is { } opening && opening.IsFor(account) && !Over(opening) ? opening.Ended : PinEnded.Nothing;
    }

    private bool Over(PinOpening opening) => _firstLook && opening.Minutes is not null ||
        PinOpenTime.IsOver(opening, _runningMs(), _start, SecondsInAMinute());

    /// <summary>The parent has chosen. False when it couldn't be stored: then nothing may open.</summary>
    public bool Open(PinOpenChoice choice, PinEnded ended, string account)
    {
        lock (_gate)
        {
            try
            {
                var now = _runningMs();
                var id = Guid.NewGuid().ToString();
                // Not the one on the disk: that one may have ended here without being written.
                var before = _opening is { OnlyTimes: false } running && !Over(running) ? running : null;
                var opening = PinOpenTime.Open(choice, id, ended, account, before, now, _start);
                _store.Change(disk =>
                {
                    var state = WithNotStored(disk);
                    return state with
                    {
                        Opening = opening,
                        Reports = [.. state.Reports, new PinOpenReport(id, opening.Minutes, Locked: null, now, _start)],
                    };
                });
                (_opening, _firstLook, _notStored) = (opening, false, null);
                return true;
            }
            catch (Exception ex)
            {
                _log.LogError(ex, "The chosen time could not be stored, so the computer stays locked");
                return false;
            }
        }
    }

    /// <summary>
    /// The opening whose time is over, once: the caller puts back what the PIN had ended. Also writes again what could not be
    /// written before.
    /// </summary>
    /// <param name="now">What the times say now, so that the parent hears whether the computer is locked again.</param>
    internal PinOpening? TakeIfOver(DueTimes now)
    {
        lock (_gate)
        {
            var over = _opening is { } opening && Over(opening) ? opening : null;
            _firstLook = false;
            if (over is not null) End(new PinOpenReport(over.Id, null, PinOpenTime.ComesBack(over.Ended, now.Bedtime, now.UsedUpDay).IsAnything, _runningMs(), _start));
            else if (_notStored is not null) Keep(state => state);
            return over;
        }
    }

    /// <summary>
    /// The parent's last word from the phone counts. The server knows of its own Lock, Pause, Unlock and Resume. It counts no
    /// "lock in N minutes", so it hears from here that the chosen time is over.
    /// </summary>
    public void OnCommand(TrayMessageKind kind)
    {
        if (kind is not (TrayMessageKind.@lock or TrayMessageKind.pause or TrayMessageKind.unlock or TrayMessageKind.resume or TrayMessageKind.wind_down)) return;
        lock (_gate)
        {
            if (_opening is not { } opening) return;
            End(kind == TrayMessageKind.wind_down && !opening.OnlyTimes ? new PinOpenReport(opening.Id, null, Locked: false, _runningMs(), _start) : null,
                Over(opening) ? null : PinOpenTime.AfterCommand(opening, kind));
        }
    }

    /// <summary>Another family's opening and its reports are nobody's business after a new pairing.</summary>
    public void NewPairing()
    {
        lock (_gate)
        {
            _opening = null;
            Keep(_ => PinOpenState.Empty);
        }
    }

    /// <summary>Over is over here at once, whether or not the disk takes it now.</summary>
    private void End(PinOpenReport? report, PinOpening? left = null)
    {
        _opening = left;
        Keep(state => state with { Opening = left, Reports = report is null ? state.Reports : [.. state.Reports, report] });
    }

    private PinOpenState WithNotStored(PinOpenState disk) => _notStored?.Invoke(disk) ?? disk;

    private void Keep(Func<PinOpenState, PinOpenState> change)
    {
        var earlier = _notStored;
        PinOpenState All(PinOpenState disk) => change(earlier?.Invoke(disk) ?? disk);
        try
        {
            _store.Change(All);
            _notStored = null;
        }
        catch (Exception ex)
        {
            if (earlier is null) _log.LogError(ex, "The end of the open time could not be stored; trying again");
            _notStored = All;
        }
    }

    private List<PinOpenReport> Waiting()
    {
        lock (_gate) return [.. WithNotStored(_store.Now()).Reports.Where(report => !_settled.Contains(report))];
    }

    /// <summary>
    /// Until the server knows of the PIN, a Lock in its queue may be older than the PIN. It stays unanswered, and the server
    /// offers it again if it is newer.
    /// </summary>
    public bool Holds(string? command) =>
        command is "lock" or "pause" or "pause_internet" && Waiting().Any(report => report.IsOpening);

    /// <summary>Oldest first, before every question for commands. It stops at the first one that has to wait.</summary>
    internal async Task Send(Func<PinOpenReport, long?, Task<HttpStatusCode?>> post, CancellationToken cancellationToken)
    {
        await _oneSender.WaitAsync(cancellationToken);
        try
        {
            foreach (var report in Waiting())
            {
                var waited = PinOpenTime.PassedMs(report.AtMs, report.Start, _runningMs(), _start);
                if (await post(report, waited) is not { } status || !IsSettled(status)) return;
                lock (_gate)
                {
                    _settled.Add(report);
                    _store.Change(state => state with { Reports = [.. state.Reports.Where(other => !_settled.Contains(other))] });
                    _settled.Clear();
                }
            }
        }
        catch (Exception ex) when (ex is not OperationCanceledException)
        {
            _log.LogError(ex, "A report about the parent PIN waits");
        }
        finally
        {
            _oneSender.Release();
        }
    }

    /// <summary>Stored, or refused for good: a report that the server never takes must not keep every Lock away.</summary>
    internal static bool IsSettled(HttpStatusCode status) =>
        (int)status is >= 200 and < 300 || (int)status is >= 400 and < 500 and not (401 or 403 or 408 or 428 or 429);
}
