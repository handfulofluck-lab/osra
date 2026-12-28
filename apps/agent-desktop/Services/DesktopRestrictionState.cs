using System.Text.Json;

namespace FamilyShield.Agent.Services;

public sealed class DesktopRestrictionState
{
    private static readonly TimeSpan OfflineGrace = TimeSpan.FromSeconds(20);
    private readonly Dictionary<int, Entry> _entries = new();
    private readonly IRestrictionStore? _store;
    private readonly ILogger<DesktopRestrictionState>? _log;
    private readonly object _gate = new();
    private bool _persistenceFailed;

    internal bool RestoredUnreadable { get; }
    internal event Action? PersistenceFailed;

    public DesktopRestrictionState(IRestrictionStore? store = null, ILogger<DesktopRestrictionState>? log = null,
        Func<DateTime>? clock = null)
    {
        _store = store;
        _log = log;
        if (_store is null) return;
        var restoredAt = clock?.Invoke() ?? DateTime.UtcNow;
        foreach (var saved in _store.Load())
        {
            RestoredUnreadable |= saved.Unreadable;
            _entries[saved.SessionId] = new Entry
            {
                Locked = saved.Locked,
                Paused = saved.Paused,
                WindDownAt = saved.WindDownAt,
                ObservedAt = restoredAt,
                Unreadable = saved.Unreadable,
            };
        }
    }

    public void ObserveDevice(TrayMessage message, DateTime utcNow)
    {
        if (message.Kind is not (TrayMessageKind.unlock or TrayMessageKind.resume))
        {
            Observe(0, message, utcNow);
            return;
        }
        lock (_gate)
        {
            foreach (var sessionId in _entries.Keys.ToArray()) EndRestriction(sessionId);
            Persist();
        }
    }

    /// <summary>
    /// The lock is over, but the tray is still connected and doesn't connect again for the next one. Forgotten here, the
    /// next lock would look like one without a tray, and 20 seconds later the service would close the session on the screen.
    /// </summary>
    private void EndRestriction(int sessionId)
    {
        if (_entries.Remove(sessionId, out var entry) && entry.Connected) _entries[sessionId] = new Entry { Connected = true };
    }

    public void Observe(int sessionId, TrayMessage message, DateTime utcNow)
    {
        lock (_gate)
        {
            if (message.Kind is TrayMessageKind.unlock or TrayMessageKind.resume)
            {
                EndRestriction(sessionId);
                Persist();
                return;
            }
            var minutes = message.Kind == TrayMessageKind.wind_down
                ? TrayCommandRouter.ParseMinutes(message.Payload) : 0;
            var isRestriction = message.Kind is TrayMessageKind.@lock or TrayMessageKind.pause ||
                                message.Kind == TrayMessageKind.wind_down && minutes > 0;
            if (!isRestriction) return;
            var entry = EntryFor(sessionId, utcNow);
            // What was before an opening with the PIN is over; for the whole computer when everybody's page was opened.
            var sessions = _entries.Where(pair => pair.Key > 0).Select(pair => pair.Value).ToArray();
            if (sessionId == 0 && sessions.Length > 0 && sessions.All(session => session.Opened)) StartAnew(entry);
            foreach (var opened in sessionId == 0 ? sessions : [entry])
                if (opened.Opened) StartAnew(opened);
            // Nothing was locked, so an end of the tray from before this lock doesn't count: it has its 20 seconds again.
            foreach (var open in sessionId == 0 ? sessions.Append(entry) : [entry])
                if (!open.Locked && !open.Paused && open.WindDownAt is null)
                    (open.ObservedAt, open.DisconnectedAt, open.FallbackAt) = (utcNow, null, null);
            switch (message.Kind)
            {
                case TrayMessageKind.@lock:
                    entry.Locked = true;
                    entry.WoundDown = false;
                    break;
                case TrayMessageKind.pause:
                    entry.Paused = true;
                    break;
                case TrayMessageKind.wind_down:
                    entry.WindDownAt = utcNow.AddMinutes(minutes);
                    break;
            }
            Persist();
        }
    }

    public IReadOnlyList<TrayMessage> MessagesFor(int sessionId, DateTime utcNow)
    {
        lock (_gate)
        {
            if (!TryGet(sessionId, out var entry)) return [];
            if (entry.WindDownAt is not null && entry.WindDownAt <= utcNow)
            {
                BecomeDue(entry);
            }
            var messages = new List<TrayMessage>();
            if (entry.Locked) messages.Add(new TrayMessage(TrayMessageKind.@lock));
            if (entry.Paused) messages.Add(new TrayMessage(TrayMessageKind.pause));
            if (entry.WindDownAt is { } deadline)
            {
                var minutes = Math.Clamp((int)Math.Ceiling((deadline - utcNow).TotalMinutes), 1, 1440);
                messages.Add(new TrayMessage(TrayMessageKind.wind_down,
                    JsonSerializer.SerializeToElement(new { minutes })));
            }
            return messages;
        }
    }

    /// <summary>What the lock page has to say now, by the service's own record; null when nothing is locked.</summary>
    internal PageReason? PageFor(int sessionId, DateTime utcNow)
    {
        lock (_gate)
        {
            if (!TryGet(sessionId, out var entry)) return null;
            if (entry.WindDownAt is not null && entry.WindDownAt <= utcNow) BecomeDue(entry);
            return entry.Paused ? PageReason.Paused : !entry.Locked ? null : entry.WoundDown ? PageReason.WoundDown : PageReason.Locked;
        }
    }

    private static void StartAnew(Entry entry)
    {
        entry.Opened = entry.Locked = entry.Paused = entry.WoundDown = false;
        entry.WindDownAt = null;
    }

    private void BecomeDue(Entry entry)
    {
        entry.Locked = true;
        entry.WoundDown = true;
        entry.WindDownAt = null;
        Persist();
    }

    /// <summary>What stands in this session, for the record of an opening. A parent's PIN is about to end it.</summary>
    internal PinEnded Standing(int sessionId, DateTime utcNow) => PageFor(sessionId, utcNow) switch
    {
        null => PinEnded.Nothing,
        PageReason.Paused => new PinEnded(Lock: IsLocked(sessionId), Pause: true),
        _ => new PinEnded(Lock: true, Pause: false),
    };

    private bool IsLocked(int sessionId)
    {
        lock (_gate) return TryGet(sessionId, out var entry) && entry.Locked;
    }

    /// <summary>
    /// The time that a parent chose with the PIN is over (osra#2248): what the PIN had ended stands again, in every session
    /// that a PIN had opened, so none can be forgotten. Returns the sessions with something to show. An end of the tray from
    /// the open time doesn't count: it has its 20 seconds again.
    /// </summary>
    internal IReadOnlyList<int> CloseAgain(DateTime utcNow)
    {
        lock (_gate)
        {
            var back = new List<int>();
            var opened = _entries.Where(pair => pair.Value.Opened).ToArray();
            foreach (var (sessionId, own) in opened)
            {
                own.Opened = false;
                if (!TryGet(sessionId, out var entry) || !(entry.Locked || entry.Paused || entry.WindDownAt is not null)) continue;
                foreach (var each in _entries.TryGetValue(0, out var device) ? new[] { own, entry, device } : [own, entry])
                    (each.ObservedAt, each.DisconnectedAt, each.FallbackAt) = (utcNow, null, null);
                back.Add(sessionId);
            }
            if (opened.Length > 0) Persist();
            return back;
        }
    }

    /// <summary>
    /// A parent has opened this session with the PIN. It stays open until the next Lock, Pause or wind-down, or until
    /// <see cref="CloseAgain"/>. How long is in the record of <see cref="PinOpenings"/>.
    /// </summary>
    internal void OpenedWithPin(int sessionId)
    {
        lock (_gate)
        {
            var entry = EntryFor(sessionId, null);
            entry.Opened = true;
        }
    }

    public void MarkConnected(int sessionId, DateTime utcNow)
    {
        lock (_gate)
        {
            var entry = EntryFor(sessionId, null);
            entry.Connected = true;
            entry.DisconnectedAt = null;
            entry.FallbackAt = null;
            entry.TamperAlerted = false;
            Persist();
        }
    }

    public void MarkDisconnected(int sessionId, DateTime utcNow)
    {
        lock (_gate)
        {
            if (!_entries.TryGetValue(sessionId, out var entry) || !entry.Connected) return;
            entry.Connected = false;
            entry.DisconnectedAt = utcNow;
            Persist();
        }
    }

    public bool NeedsFallback(int sessionId, DateTime utcNow)
    {
        lock (_gate)
        {
            if (!TryGet(sessionId, out var entry)) return false;
            if (entry.Unreadable) return true;
            if (entry.Connected) return false;
            if (!entry.Locked && !entry.Paused && entry.WindDownAt is null) return false;
            var since = entry.FallbackAt ?? entry.DisconnectedAt ?? entry.ObservedAt;
            return since is not null && utcNow - since >= OfflineGrace;
        }
    }

    public bool MarkFallback(int sessionId, DateTime utcNow)
    {
        lock (_gate)
        {
            var entry = EntryFor(sessionId, utcNow);
            entry.Locked = true;
            entry.WindDownAt = null;
            entry.FallbackAt = utcNow;
            foreach (var recovered in _entries.Values) recovered.Unreadable = false;
            if (entry.TamperAlerted)
            {
                Persist();
                return false;
            }
            entry.TamperAlerted = true;
            Persist();
            return true;
        }
    }

    public bool RecordPipeFailure(int sessionId)
    {
        lock (_gate)
        {
            var entry = EntryFor(sessionId, null);
            entry.Connected = false;
            if (entry.TamperAlerted)
            {
                Persist();
                return false;
            }
            entry.TamperAlerted = true;
            Persist();
            return true;
        }
    }

    private Entry EntryFor(int sessionId, DateTime? utcNow)
    {
        if (!_entries.TryGetValue(sessionId, out var entry))
        {
            entry = sessionId > 0 && _entries.TryGetValue(0, out var device) ? Clone(device) : new Entry();
            _entries[sessionId] = entry;
        }
        entry.ObservedAt ??= utcNow;
        return entry;
    }

    private bool TryGet(int sessionId, out Entry entry)
    {
        var hasSession = _entries.TryGetValue(sessionId, out entry!);
        if (hasSession && entry.Opened)
        {
            entry = null!;
            return false;
        }
        if (sessionId <= 0 || !_entries.TryGetValue(0, out var device))
        {
            if (hasSession) return true;
            entry = null!;
            return false;
        }
        if (!hasSession)
        {
            entry = device;
            return true;
        }
        entry.Locked |= device.Locked;
        entry.Paused |= device.Paused;
        entry.WindDownAt = Earlier(entry.WindDownAt, device.WindDownAt);
        if (entry.Locked) entry.WindDownAt = null;
        entry.ObservedAt = Earlier(entry.ObservedAt, device.ObservedAt);
        entry.DisconnectedAt = Earlier(entry.DisconnectedAt, device.DisconnectedAt);
        entry.FallbackAt = Earlier(entry.FallbackAt, device.FallbackAt);
        entry.TamperAlerted |= device.TamperAlerted;
        entry.Unreadable |= device.Unreadable;
        return true;
    }

    private static DateTime? Earlier(DateTime? first, DateTime? second) =>
        first is null ? second : second is null ? first : first <= second ? first : second;

    private void Persist()
    {
        if (_store is null) return;
        try
        {
            _store.Save(_entries.Select(pair => new SessionRestriction
            {
                SessionId = pair.Key,
                Locked = pair.Value.Locked,
                Paused = pair.Value.Paused,
                WindDownAt = pair.Value.WindDownAt,
                ObservedAt = pair.Value.ObservedAt,
                DisconnectedAt = pair.Value.DisconnectedAt,
                FallbackAt = pair.Value.FallbackAt,
                TamperAlerted = pair.Value.TamperAlerted,
                Unreadable = pair.Value.Unreadable,
            }).ToArray());
            _persistenceFailed = false;
        }
        catch (SystemException ex)
        {
            if (_persistenceFailed) return;
            _persistenceFailed = true;
            _log?.LogError(ex, "Could not save desktop restriction state; keeping it in memory and retrying");
            PersistenceFailed?.Invoke();
        }
    }

    private static Entry Clone(Entry source) => new()
    {
        Locked = source.Locked,
        Paused = source.Paused,
        WindDownAt = source.WindDownAt,
        ObservedAt = source.ObservedAt,
        DisconnectedAt = source.DisconnectedAt,
        FallbackAt = source.FallbackAt,
        TamperAlerted = source.TamperAlerted,
        Unreadable = source.Unreadable,
    };

    private sealed class Entry
    {
        public bool Locked;
        public bool Paused;
        public DateTime? WindDownAt;
        public DateTime? ObservedAt;
        public DateTime? DisconnectedAt;
        public DateTime? FallbackAt;
        public bool Connected;
        public bool TamperAlerted;
        public bool Unreadable;
        public bool WoundDown;
        public bool Opened;
    }
}
