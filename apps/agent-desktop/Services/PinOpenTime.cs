using System.Text.Json;
using System.Text.Json.Serialization;

namespace FamilyShield.Agent.Services;

/// <summary>The three buttons after the right PIN, in the order they are shown. None is chosen beforehand.</summary>
public enum PinOpenChoice { minutes_15, hour_1, until_locked }

/// <summary>What the PIN ended.</summary>
/// <param name="Bedtime">The bedtime of that night (<see cref="DuePage.Night"/>). Null outside a bedtime.</param>
/// <param name="UsedUpDay">The day whose time was used up. Null when it wasn't.</param>
public sealed record PinEnded(bool Lock, bool Pause, string? Bedtime = null, string? UsedUpDay = null)
{
    public static readonly PinEnded Nothing = new(false, false);

    /// <summary><c>locked</c> in the report to the server: false when nothing was left to come back.</summary>
    [JsonIgnore] public bool IsAnything => this != Nothing;

    internal PinEnded And(PinEnded newer) =>
        new(Lock || newer.Lock, Pause || newer.Pause, newer.Bedtime ?? Bedtime, newer.UsedUpDay ?? UsedUpDay);
}

/// <summary>One opening of this computer.</summary>
/// <param name="Id">The one of its reports to the server.</param>
/// <param name="Minutes">Null: until a parent locks it again.</param>
/// <param name="AtMs">Windows' running clock at the opening.</param>
/// <param name="Start">Which start of Windows that clock belongs to.</param>
/// <param name="Accounts">The Windows accounts in which the PIN was entered. Every other account stays locked.</param>
/// <param name="OnlyTimes">The parent's phone has had the last word about Lock and Pause. Only that night and that day stay ended.</param>
public sealed record PinOpening(string Id, int? Minutes, long AtMs, string Start, PinEnded Ended, IReadOnlyList<string> Accounts, bool OnlyTimes = false)
{
    public bool IsFor(string account) => Accounts.Contains(account, StringComparer.OrdinalIgnoreCase);
}

/// <summary>
/// osra#2248: after the right parent PIN the parent chooses how long the computer stays open. When the time is up, what the
/// PIN ended comes back, if it would still apply then. The rule is Android's <c>PinOpenTime.kt</c>, with two additions for a
/// computer: it knows in which accounts the PIN was entered, and "until a parent locks it again" is kept too, so that it
/// holds after a restart and in those accounts only.
/// <para>
/// Only the running clock counts, never the date, so changing the date gains nothing. That clock begins again with every
/// start of Windows: after a restart an opening with an end is over, and a record that can't be read is over too. A parent
/// can enter the PIN again; a computer that stays open by mistake is noticed by nobody.
/// </para>
/// </summary>
internal static class PinOpenTime
{
    public static int? MinutesOf(PinOpenChoice choice) => choice switch
    {
        PinOpenChoice.minutes_15 => 15,
        PinOpenChoice.hour_1 => 60,
        PinOpenChoice.until_locked => null,
        _ => throw new ArgumentOutOfRangeException(nameof(choice)),
    };

    /// <summary>
    /// The record to store before the computer opens. A PIN in a second account opens that one too, and its newer choice sets
    /// the end for all of them; what the first PIN ended isn't forgotten. An opening that is over adds nothing.
    /// </summary>
    public static PinOpening Open(PinOpenChoice choice, string id, PinEnded ended, string account, PinOpening? before, long nowMs, string start)
    {
        var goesOn = before is not null && !IsOver(before, nowMs, start) ? before : null;
        return new PinOpening(id, MinutesOf(choice), nowMs, start, goesOn?.Ended.And(ended) ?? ended,
            goesOn is null ? [account] : goesOn.IsFor(account) ? goesOn.Accounts : [.. goesOn.Accounts, account]);
    }

    /// <summary>True when the computer must go back to what the PIN ended.</summary>
    public static bool IsOver(PinOpening opening, long nowMs, string start, int secondsInAMinute = 60) =>
        opening.Minutes is { } minutes &&
        !(PassedMs(opening.AtMs, opening.Start, nowMs, start) is { } passed && passed < minutes * secondsInAMinute * 1000L);

    /// <summary>
    /// What to put back when the time is over. A bedtime comes back only while that same night still runs, and a used-up day
    /// only on that day: over stays over.
    /// </summary>
    public static PinEnded ComesBack(PinEnded ended, string? bedtimeNow, string? usedUpNow) => ended with
    {
        Bedtime = ended.Bedtime == bedtimeNow ? ended.Bedtime : null,
        UsedUpDay = ended.UsedUpDay == usedUpNow ? ended.UsedUpDay : null,
    };

    /// <summary>
    /// What is left after the parent's next word from the phone, or null. After an Unlock the computer stays open, for the rest
    /// of that night and that day too. After a Lock they count again.
    /// </summary>
    public static PinOpening? AfterCommand(PinOpening opening, TrayMessageKind kind)
    {
        var times = opening.Ended with { Lock = false, Pause = false };
        return kind is TrayMessageKind.@lock or TrayMessageKind.pause || !times.IsAnything
            ? null
            : opening with { Minutes = null, Ended = times, OnlyTimes = true };
    }

    /// <summary>
    /// <c>waitedMs</c> of a report: how long ago something happened, or null when the running clock can't tell because Windows
    /// started again since. Null is left out of the report, never sent as 0.
    /// </summary>
    public static long? PassedMs(long thenMs, string? thenStart, long nowMs, string nowStart) =>
        !string.IsNullOrEmpty(thenStart) && thenStart == nowStart && nowMs >= thenMs ? nowMs - thenMs : null;
}

/// <summary>A report that the server has not confirmed yet.</summary>
/// <param name="Locked">Null for the opening itself; otherwise whether something came back when it ended.</param>
internal sealed record PinOpenReport(string Id, int? OpenMinutes, bool? Locked, long AtMs, string Start)
{
    [JsonIgnore] public bool IsOpening => Locked is null;
}

/// <summary>What is known about the opening.</summary>
/// <param name="Unreadable">The record could not be read. Then nothing is open.</param>
internal sealed record PinOpenState(PinOpening? Opening, IReadOnlyList<PinOpenReport> Reports, bool Unreadable = false)
{
    public static readonly PinOpenState Empty = new(null, []);
}

/// <summary>
/// Keeps the opening and its reports in one protected file, like the count of PIN tries. Reading, deciding and writing are one
/// step for everybody: two answers at the same moment can't overwrite each other. A change holds only once it is on the disk.
/// </summary>
internal sealed class PinOpenStore
{
    /// <summary>More than this many reports wait only when the server is away for long; then the oldest ones go.</summary>
    internal const int MaxReports = 40;
    private static readonly JsonSerializerOptions Json = new(JsonSerializerDefaults.Web);
    private readonly Func<string?> _read;
    private readonly Action<string> _write;
    private readonly ILogger _log;
    private readonly object _gate = new();

    public PinOpenStore(ProtectedDataFile file, ILogger log) : this(file.Read, file.Write, log) { }

    internal PinOpenStore(Func<string?> read, Action<string> write, ILogger log)
    {
        _read = read;
        _write = write;
        _log = log;
    }

    public PinOpenState Now()
    {
        lock (_gate) return Load();
    }

    /// <summary>
    /// Changes the record in one step. <paramref name="change"/> gets what is on the disk now, and returns what is to be there.
    /// Throws when it can't be opened or written: a file that another program holds may be a good record and is never replaced. Then nothing has changed, and the caller must not open anything.
    /// </summary>
    public PinOpenState Change(Func<PinOpenState, PinOpenState> change)
    {
        lock (_gate)
        {
            var before = Load(mayFail: true);
            var after = change(before);
            if (ReferenceEquals(before, after)) return before;
            // An opening goes only together with its own later report, never the later one alone.
            if (after.Reports.Count > MaxReports)
            {
                var ids = after.Reports.Select(report => report.Id).Distinct().ToList();
                while (after.Reports.Count > MaxReports && ids.Count > 1)
                {
                    var oldest = ids[0];
                    ids.RemoveAt(0);
                    after = after with { Reports = [.. after.Reports.Where(report => report.Id != oldest)] };
                }
            }
            _write(JsonSerializer.Serialize(after with { Unreadable = false }, Json));
            return after with { Unreadable = false };
        }
    }

    private PinOpenState Load(bool mayFail = false)
    {
        string? text;
        try { text = _read(); }
        catch (Exception ex) when (!mayFail)
        {
            _log.LogError(ex, "The record of the open time could not be opened, so nothing counts as open");
            return PinOpenState.Empty with { Unreadable = true };
        }
        if (text is null) return PinOpenState.Empty;
        if (Parse(text) is { } state) return state;
        _log.LogWarning("The record of the open time was damaged, so nothing counts as open");
        return PinOpenState.Empty with { Unreadable = true };
    }

    internal static PinOpenState? Parse(string text)
    {
        try
        {
            var state = JsonSerializer.Deserialize<PinOpenState>(text, Json);
            return state is { Reports: not null } && state.Reports.All(Whole) && (state.Opening is null || Whole(state.Opening))
                ? state with { Unreadable = false } : null;
        }
        catch (JsonException) { return null; }
    }

    private static bool Whole(PinOpening opening) =>
        !string.IsNullOrEmpty(opening.Id) && opening.Minutes is null or 15 or 60 && opening.AtMs >= 0 && !string.IsNullOrEmpty(opening.Start) &&
        opening.Ended is not null && opening.Accounts is { Count: > 0 } && opening.Accounts.All(account => !string.IsNullOrEmpty(account));

    private static bool Whole(PinOpenReport report) =>
        report is not null && !string.IsNullOrEmpty(report.Id) && report.OpenMinutes is null or 15 or 60 && report.AtMs >= 0;
}
