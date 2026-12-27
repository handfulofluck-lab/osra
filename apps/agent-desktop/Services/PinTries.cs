using System.Text.Json;
using System.Text.Json.Serialization;
using Microsoft.Win32;

namespace FamilyShield.Agent.Services;

/// <summary>
/// The count of wrong PINs for this computer, shared by every page that asks for the PIN. The rule is Android's
/// <c>PinLockout.kt</c>: from the fifth wrong PIN on there is a wait of 1, 5, 15 and then 60 minutes, in which no PIN is
/// checked, and only the right PIN clears the count. A test keeps the numbers the same on both.
/// A file that is no count, or one that has gone, starts a new count with the longest wait: a family without internet has a
/// way in, and nobody gains a try. A file that cannot be opened or written is no such case: then no PIN is checked.
/// </summary>
public sealed class PinTries
{
    internal const int FreeTries = 4;
    internal static readonly TimeSpan[] Waits =
        [TimeSpan.FromMinutes(1), TimeSpan.FromMinutes(5), TimeSpan.FromMinutes(15), TimeSpan.FromMinutes(60)];
    private const int MaxOwed = 20;

    private static readonly JsonSerializerOptions Json = new(JsonSerializerDefaults.Web);
    private readonly ProtectedDataFile _file;
    private readonly Func<long> _runningMs;
    private readonly Func<string> _thisStart;
    private readonly PinCountMark _mark;
    private readonly ILogger _log;
    private readonly object _gate = new();
    private bool _idle;

    public PinTries(ILogger<PinTries> log)
        : this(new ProtectedDataFile(ProtectedDataFile.InDataFolder("pin-tries.json")), () => Environment.TickCount64, WindowsStart.Id, PinCountMark.InRegistry, log) { }

    /// <param name="runningMs">Windows' running clock. Setting the date or the time does not move it; sleep counts.</param>
    /// <param name="thisStart">Another value after each restart of Windows.</param>
    /// <param name="mark">Whether this computer has kept a count before.</param>
    internal PinTries(ProtectedDataFile file, Func<long> runningMs, Func<string> thisStart, PinCountMark mark, ILogger log)
    {
        _file = file;
        _runningMs = runningMs;
        _thisStart = thisStart;
        _mark = mark;
        _log = log;
    }

    /// <summary>A wait has begun, and the parents should hear about it.</summary>
    internal event Action? WaitBegan;

    /// <summary>
    /// Counts the try on the disk, and only then checks it: ending the program or the power in between saves no try. One
    /// after the other, so tries at the same moment count too. Without a count, nothing is checked.
    /// </summary>
    public PinReply Check(Func<bool> isRight)
    {
        PinReply reply;
        lock (_gate)
        {
            try
            {
                var stored = Load();
                var before = Now(stored);
                if (before.LeftMs > 0)
                {
                    // The first look after a restart of Windows: from here on the new running clock counts.
                    if (stored.Start != before.Start) Save(before);
                    return Wait(before);
                }
                var counted = Counted(before);
                Save(counted);
                if (isRight())
                {
                    // What the parents have not heard yet stays, without the wait that this try would have begun.
                    Save(new State { Owed = before.Owed });
                    return PinAnswer.Right;
                }
                reply = counted.LeftMs > 0 ? Wait(counted) : PinAnswer.Wrong;
            }
            catch (Exception ex)
            {
                _log.LogError(ex, "The count of PIN tries could not be read or written, so no PIN is checked");
                return PinAnswer.CannotCheck;
            }
        }
        if (reply.Answer == PinAnswer.Wait) WaitBegan?.Invoke();
        return reply;
    }

    /// <summary>
    /// #241: true while a wait after wrong PINs is still running. A count that cannot be read or written is not this
    /// question's to reset: it throws, and the caller counts an answer it cannot read as closed.
    /// </summary>
    public bool IsWaiting()
    {
        lock (_gate)
        {
            var state = Load();
            return Now(state).LeftMs > 0;
        }
    }

    /// <summary>A new pairing has a new PIN.</summary>
    public void Clear()
    {
        lock (_gate) Save(new State());
    }

    /// <summary>
    /// Writes down how much of a wait is left. After a restart of Windows the running clock begins at zero, and the wait goes
    /// on from what was written last. The date is never asked: a child may be able to change it.
    /// </summary>
    /// <returns>The waits that the parents have not heard about.</returns>
    internal IReadOnlyList<OwedAlert> KeepTime()
    {
        lock (_gate)
        {
            if (_idle) return [];
            var stored = Load();
            var now = Now(stored);
            if (stored.LeftMs > 0) Save(now);
            _idle = now.LeftMs == 0 && now.Owed.Length == 0;
            return now.Owed;
        }
    }

    internal void Told(string wait)
    {
        lock (_gate)
        {
            var state = Now(Load());
            Save(state with { Owed = [.. state.Owed.Where(owed => owed.Wait != wait)] });
        }
    }

    internal static TimeSpan WaitAfter(int wrongPins) =>
        wrongPins <= FreeTries ? TimeSpan.Zero : Waits[Math.Min(wrongPins - FreeTries, Waits.Length) - 1];

    private State Counted(State before)
    {
        var failures = before.Failures == int.MaxValue ? before.Failures : before.Failures + 1;
        var wait = WaitAfter((int)Math.Min(int.MaxValue, (long)failures + before.HeadStart));
        return before with
        {
            Failures = failures,
            LeftMs = (long)wait.TotalMilliseconds,
            Owed = wait > TimeSpan.Zero ? [.. before.Owed.Append(new OwedAlert(Guid.NewGuid().ToString("N"), failures, (int)wait.TotalMinutes)).TakeLast(MaxOwed)] : before.Owed,
        };
    }

    private State Now(State state)
    {
        var running = _runningMs();
        var start = _thisStart();
        var passed = start == state.Start && running >= state.AtMs ? running - state.AtMs : 0;
        return state with { LeftMs = Math.Max(0, state.LeftMs - passed), AtMs = running, Start = start };
    }

    private static PinReply Wait(State state) => new(PinAnswer.Wait, (int)Math.Max(1, (state.LeftMs + 59_999) / 60_000));

    private State Load()
    {
        // An error here means that the file could not be opened, for example because another program holds it: it may be a good
        // count, so it is tried again and never replaced.
        var text = _file.Read();
        if (text is null && !_mark.Read()) return new State();
        if (text is not null && Count(text) is { } state)
        {
            if (!_mark.Read()) _mark.Write();
            return state;
        }
        _log.LogWarning("The count of PIN tries was {What}; a new one starts with a wait", text is null ? "gone" : "damaged");
        return Save(new State
        {
            HeadStart = FreeTries + Waits.Length - 1,
            LeftMs = (long)Waits[^1].TotalMilliseconds,
            Owed = [new OwedAlert(Guid.NewGuid().ToString("N"), 0, (int)Waits[^1].TotalMinutes)],
        });
    }

    private static State? Count(string text)
    {
        State? state;
        try { state = JsonSerializer.Deserialize<State>(text, Json); }
        catch (JsonException) { return null; }
        return state is { Failures: >= 0, HeadStart: >= 0, LeftMs: >= 0, Owed: not null } && state.LeftMs <= Waits[^1].TotalMilliseconds &&
            state.Owed.All(owed => owed is { WrongPins: >= 0, Minutes: > 0 } && !string.IsNullOrEmpty(owed.Wait)) ? state : null;
    }

    private State Save(State state)
    {
        _idle = false;
        // Always with the moment it is written, so that no caller can leave the time out.
        var saved = state with { AtMs = _runningMs(), Start = _thisStart() };
        _file.Write(JsonSerializer.Serialize(saved, Json));
        _mark.Write();
        return saved;
    }

    private sealed record State
    {
        /// <summary>Only wrong PINs that somebody entered, because the parents read this number.</summary>
        [JsonRequired] public int Failures { get; init; }
        /// <summary>After a damaged count: the next wrong PIN has the longest wait again.</summary>
        public int HeadStart { get; init; }
        public long LeftMs { get; init; }
        public long AtMs { get; init; }
        public string? Start { get; init; }
        public OwedAlert[] Owed { get; init; } = [];
    }
}

/// <summary>A wait that the parents have not heard about yet.</summary>
/// <param name="Wait">Its own name, written with the count: the server takes a repeated alert for the same one, and never another wait.</param>
/// <param name="WrongPins">Zero when the wait comes from a damaged count and not from a wrong PIN.</param>
internal sealed record OwedAlert(string Wait, int WrongPins, int Minutes);

/// <summary>
/// Whether this computer has kept a count before. It is kept apart from the file, so that a file that has gone can be told from
/// the first start of a version that counts.
/// </summary>
internal sealed record PinCountMark(Func<bool> Read, Action Write)
{
    private const string Key = @"SOFTWARE\OSRA";
    private const string Name = "PinCountKept";

    /// <summary>Only SYSTEM and administrators may write here.</summary>
    public static readonly PinCountMark InRegistry = new(
        () =>
        {
            using var key = Registry.LocalMachine.OpenSubKey(Key);
            return key?.GetValue(Name) is 1;
        },
        () =>
        {
            using var key = Registry.LocalMachine.CreateSubKey(Key, writable: true);
            if (key.GetValue(Name) is not 1) key.SetValue(Name, 1, RegistryValueKind.DWord);
        });
}

/// <summary>Tells one start of Windows from the next.</summary>
internal static class WindowsStart
{
    /// <summary>Windows itself forgets a volatile key when it shuts down. Only SYSTEM and administrators may write here.</summary>
    public static string Id()
    {
        using var key = Registry.LocalMachine.CreateSubKey(@"SOFTWARE\OSRA\ThisStart", writable: true, RegistryOptions.Volatile);
        if (key.GetValue("Id") is string { Length: > 0 } id) return id;
        id = Guid.NewGuid().ToString("N");
        key.SetValue("Id", id);
        return id;
    }
}

/// <summary>Keeps the time of a wait, and tells the parents once about each.</summary>
internal sealed class PinTriesService : BackgroundService
{
    private static readonly TimeSpan Every = TimeSpan.FromSeconds(15);
    private readonly PinTries _tries;
    private readonly Func<OwedAlert, CancellationToken, Task<bool>> _tell;
    private readonly ILogger<PinTriesService> _log;
    private readonly SemaphoreSlim _wake = new(0, 1);

    public PinTriesService(PinTries tries, ApiClient api, AgentConfig config, ILogger<PinTriesService> log)
        : this(tries, (owed, ct) => api.PostAlert(Alert(config, owed), ct), log) { }

    internal PinTriesService(PinTries tries, Func<OwedAlert, CancellationToken, Task<bool>> tell, ILogger<PinTriesService> log)
    {
        _tries = tries;
        _tell = tell;
        _log = log;
    }

    /// <summary>The words and the type of a wait are Android's, so the parents' app shows both the same way.</summary>
    internal static AlertDto Alert(AgentConfig config, OwedAlert owed)
    {
        var damaged = owed.WrongPins == 0;
        var type = damaged ? "parent_pin_count_reset" : "parent_pin_locked";
        return new AlertDto
        {
            DeviceId = config.DeviceId,
            ChildId = config.ChildId,
            Severity = "critical",
            Category = "tamper",
            Title = damaged ? "The parent PIN is paused on this computer" : "Too many wrong parent-PIN tries",
            Body = damaged
                ? "OSRA Kids couldn't read its count of PIN tries. To be safe, the parent PIN works again in 1 hour. You can unlock the computer from your phone at any time."
                : $"Parent PIN locked for {owed.Minutes} minute(s) after {owed.WrongPins} wrong {(owed.WrongPins == 1 ? "try" : "tries")}.",
            Metadata = new Dictionary<string, object> { ["type"] = type },
            AttemptCount = damaged ? null : owed.WrongPins,
            DedupeKey = $"{config.DeviceId}|{type}|{owed.Wait}",
        };
    }

    protected override async Task ExecuteAsync(CancellationToken stoppingToken)
    {
        _tries.WaitBegan += Wake;
        try
        {
            while (!stoppingToken.IsCancellationRequested)
            {
                await Tick(stoppingToken);
                await _wake.WaitAsync(Every, stoppingToken);
            }
        }
        catch (OperationCanceledException)
        {
            // normal shutdown
        }
        finally
        {
            _tries.WaitBegan -= Wake;
            try { _tries.KeepTime(); }
            catch (Exception ex) { _log.LogError(ex, "The time of a PIN wait could not be written"); }
        }
    }

    internal async Task Tick(CancellationToken cancellationToken)
    {
        try
        {
            foreach (var owed in _tries.KeepTime())
            {
                if (!await _tell(owed, cancellationToken)) return; // no network: again in a moment
                _tries.Told(owed.Wait);
            }
        }
        catch (Exception ex) when (ex is not OperationCanceledException)
        {
            _log.LogError(ex, "The count of PIN tries could not be read or written");
        }
    }

    private void Wake()
    {
        try { _wake.Release(); }
        catch (SemaphoreFullException) { } // it is awake already
    }
}
