using System.Globalization;
using Microsoft.Extensions.Logging;

namespace FamilyShield.Agent.Services;

/// <summary>What one press tells the queue: the press time on the wall and boot clocks, and the fix captured at the tap (if any).</summary>
public sealed record SosTapInput(long TappedAtMs, long TapTickMs, SosFix? Fix = null);

/// <summary>The queue's answer to one press: the outcome and, for a waiting SOS, whether there was no HTTP answer at all (offline).</summary>
public sealed record SosTapReply(SosOutcome Outcome, bool Offline = false);

/// <summary>One pass over the waiting list: how many SOS the server confirmed and how many were given up after 24 hours.</summary>
public sealed record SosProcessResult(int Delivered, int Expired);

/// <summary>
/// #2032 / #1507: the service's SOS delivery state. Each press becomes one pending record with a stable
/// dedupe key <c>sos:&lt;deviceId&gt;:&lt;sentAtMs&gt;</c>, written to the protected store before the first
/// attempt, retried with bounded backoff until the server confirms it or 24 hours pass, and re-sent with
/// the same key after a service or computer restart so the server stores and pages once.
///
/// Rules from the issue and Claude's answers (8027356514, 8025718477):
/// - the SOS never waits for a position: the alert is built from the fix captured at the tap;
/// - 60 seconds' throttle for a new press; a waiting SOS's retries go through by their own number;
/// - a new press while one is waiting makes a second alert after the 60 seconds, never replaces the first;
/// - <c>waitedMs</c> travels only while the wait is certain (same start of the computer); after a restart it is left out.
/// </summary>
public sealed class SosQueue
{
    public const string KeyWaitedMs = "waitedMs";
    public const string KeyTappedAt = "tappedAt";

    private readonly ISosPendingStore _store;
    private readonly Func<AlertDto, CancellationToken, Task<SosPostResult>> _post;
    private readonly Func<long> _wallMs;
    private readonly Func<long> _tickMs;
    private readonly Func<double> _jitter;
    private readonly ILogger? _log;
    private readonly object _gate = new();
    private readonly SemaphoreSlim _sendGate = new(1, 1);
    private readonly List<SosPendingRecord> _records = new();
    private long? _lastTapWallMs;
    private SosOutcome? _lastOutcome;

    public SosQueue(ISosPendingStore store, Func<AlertDto, CancellationToken, Task<SosPostResult>> post,
        Func<long>? wallMs = null, Func<long>? tickMs = null, Func<double>? jitter = null, ILogger? log = null)
    {
        _store = store;
        _post = post;
        _wallMs = wallMs ?? (() => DateTimeOffset.UtcNow.ToUnixTimeMilliseconds());
        _tickMs = tickMs ?? (() => Environment.TickCount64);
        _jitter = jitter ?? (() => Random.Shared.NextDouble() * 2.0 - 1.0);
        _log = log;
        try
        {
            var loaded = _store.Load();
            foreach (var record in loaded)
            {
                if (string.IsNullOrEmpty(record.DedupeKey)) continue;
                // A service start (with or without a computer restart) resends every waiting SOS at once,
                // with the same dedupe key: the server stores and pages once.
                record.NextAttemptTickMs = 0;
                _records.Add(record);
            }
        }
        catch (Exception ex)
        {
            _log?.LogError(ex, "Could not load the waiting SOS list");
        }
    }

    /// <summary>True while at least one SOS is waiting for the server to confirm it.</summary>
    public bool HasPending
    {
        get { lock (_gate) return _records.Count > 0; }
    }

    /// <summary>Copies of the waiting records, oldest press first.</summary>
    public IReadOnlyList<SosPendingRecord> Snapshot()
    {
        lock (_gate) return _records.OrderBy(r => r.SentAtMs).Select(Clone).ToList();
    }

    /// <summary>When the next retry or throttled first attempt is due on the boot clock, or null when nothing is waiting.</summary>
    public long? NextDueTickMs
    {
        get { lock (_gate) return _records.Count == 0 ? null : _records.Min(r => r.NextAttemptTickMs); }
    }

    /// <summary>
    /// Drops waiting records that belong to another pairing (an old device or child) so a re-paired
    /// computer never sends the previous family's SOS.
    /// </summary>
    public void RetainFor(string? deviceId, string? childId)
    {
        lock (_gate)
        {
            var before = _records.Count;
            _records.RemoveAll(r =>
                !string.Equals(r.Alert.DeviceId ?? "", deviceId ?? "", StringComparison.Ordinal) ||
                !string.Equals(r.Alert.ChildId ?? "", childId ?? "", StringComparison.Ordinal));
            if (_records.Count != before) SaveBestEffort();
        }
    }

    /// <summary>
    /// One press. Returns at once when the press is throttled; otherwise persists the record and tries
    /// the server once, answering what the child should be told.
    /// </summary>
    public async Task<SosTapReply> TapAsync(AgentConfig config, SosTapInput input, CancellationToken cancellationToken = default)
    {
        string dedupeKey;
        bool attemptNow;
        lock (_gate)
        {
            var nowWall = _wallMs();
            var nowTick = _tickMs();
            if (input.TappedAtMs <= 0) input = new SosTapInput(nowWall, nowTick, input.Fix);
            var waiting = _records.Count > 0;
            var sinceLast = _lastTapWallMs is { } last ? input.TappedAtMs - last : long.MaxValue;
            var insideWindow = sinceLast >= 0 && sinceLast < SosDeliveryPolicy.TapThrottleMs;
            if (insideWindow && !waiting)
            {
                // A second press after an alert that is no longer waiting: same SOS, nothing new to send.
                return new SosTapReply(_lastOutcome ?? SosOutcome.sent);
            }

            dedupeKey = SosDeliveryPolicy.DedupeKey(config.DeviceId, input.TappedAtMs);
            if (_records.Any(r => string.Equals(r.DedupeKey, dedupeKey, StringComparison.Ordinal)))
            {
                // The tray resent the same press after a reconnect; it is already waiting.
                return new SosTapReply(SosOutcome.queued);
            }

            // A new press while one is waiting makes a second alert after the 60 seconds, never replaces the first.
            var delayToWindowMs = insideWindow && _lastTapWallMs is { } lastTap
                ? Math.Max(0, lastTap + SosDeliveryPolicy.TapThrottleMs - input.TappedAtMs)
                : 0;
            var firstAttemptTickMs = nowTick + delayToWindowMs;
            var alert = SosHotkey.BuildAlert(config, input.Fix, DateTimeOffset.FromUnixTimeMilliseconds(input.TappedAtMs));
            var record = new SosPendingRecord
            {
                DedupeKey = dedupeKey,
                SentAtMs = input.TappedAtMs,
                TapTickMs = input.TapTickMs,
                Alert = alert,
                NextAttemptTickMs = firstAttemptTickMs,
            };
            _records.Add(record);
            _lastTapWallMs = input.TappedAtMs;
            attemptNow = firstAttemptTickMs <= nowTick;
            SaveBestEffort();
        }
        if (!attemptNow) return new SosTapReply(SosOutcome.queued);
        return await AttemptAsync(dedupeKey, cancellationToken);
    }

    /// <summary>Attempts every waiting record whose time has come; counts what the server confirmed and what was given up.</summary>
    public async Task<SosProcessResult> ProcessDueAsync(CancellationToken cancellationToken = default)
    {
        List<string> due;
        lock (_gate)
        {
            var nowTick = _tickMs();
            due = _records.Where(r => r.NextAttemptTickMs <= nowTick).OrderBy(r => r.SentAtMs)
                .Select(r => r.DedupeKey).ToList();
        }
        var delivered = 0;
        var expired = 0;
        foreach (var key in due)
        {
            cancellationToken.ThrowIfCancellationRequested();
            var reply = await AttemptAsync(key, cancellationToken);
            if (reply.Outcome == SosOutcome.sent) delivered++;
            else if (reply.Outcome == SosOutcome.expired) expired++;
        }
        return new SosProcessResult(delivered, expired);
    }

    private async Task<SosTapReply> AttemptAsync(string dedupeKey, CancellationToken cancellationToken)
    {
        await _sendGate.WaitAsync(cancellationToken);
        try
        {
            AlertDto outgoing;
            lock (_gate)
            {
                var record = _records.FirstOrDefault(r => string.Equals(r.DedupeKey, dedupeKey, StringComparison.Ordinal));
                if (record is null) return new SosTapReply(_lastOutcome ?? SosOutcome.queued);
                var nowWall = _wallMs();
                var nowTick = _tickMs();
                outgoing = BuildOutgoing(record, nowWall, nowTick);
            }

            SosPostResult result;
            try
            {
                result = await _post(outgoing, cancellationToken);
            }
            catch (OperationCanceledException) when (cancellationToken.IsCancellationRequested)
            {
                throw;
            }
            catch (Exception ex)
            {
                _log?.LogWarning("SOS post attempt did not complete: {Kind}", ex.GetType().Name);
                result = SosPostResult.NoAnswer;
            }

            SosTapReply reply;
            lock (_gate)
            {
                var record = _records.FirstOrDefault(r => string.Equals(r.DedupeKey, dedupeKey, StringComparison.Ordinal));
                if (record is null) return new SosTapReply(_lastOutcome ?? SosOutcome.queued);
                switch (result.Kind)
                {
                    case SosPostKind.delivered:
                        _records.Remove(record);
                        _lastOutcome = SosOutcome.sent;
                        reply = new SosTapReply(SosOutcome.sent);
                        break;
                    case SosPostKind.refused:
                        _records.Remove(record);
                        _lastOutcome = SosOutcome.refused;
                        reply = new SosTapReply(SosOutcome.refused);
                        break;
                    default:
                        var nowWall = _wallMs();
                        var nowTick = _tickMs();
                        var ageMs = SosClockPolicy.AgeMs(record.Tap, nowWall, nowTick);
                        if (!SosDeliveryPolicy.ShouldKeepRetrying(ageMs))
                        {
                            _records.Remove(record);
                            _lastOutcome = SosOutcome.expired;
                            reply = new SosTapReply(SosOutcome.expired);
                            _log?.LogInformation("A waiting SOS was given up after 24 hours");
                        }
                        else
                        {
                            record.NextAttemptTickMs = nowTick + SosDeliveryPolicy.DelayMs(record.RetryIndex, ageMs, _jitter());
                            record.RetryIndex += 1;
                            reply = new SosTapReply(SosOutcome.queued, Offline: result.HttpStatus is null);
                        }
                        break;
                }
                SaveBestEffort();
            }
            return reply;
        }
        finally
        {
            _sendGate.Release();
        }
    }

    /// <summary>The alert as it goes out now: same identity, same dedupe key, the press time, and how long it waited when certain.</summary>
    private static AlertDto BuildOutgoing(SosPendingRecord record, long nowWall, long nowTick)
    {
        var metadata = new Dictionary<string, object>();
        if (record.Alert.Metadata is not null)
        {
            foreach (var pair in record.Alert.Metadata) metadata[pair.Key] = pair.Value;
        }
        metadata[KeyTappedAt] = DateTimeOffset.FromUnixTimeMilliseconds(record.SentAtMs).UtcDateTime
            .ToString("yyyy-MM-dd'T'HH:mm:ss.fff'Z'", CultureInfo.InvariantCulture);
        if (SosClockPolicy.WaitedMs(record.Tap, nowWall, nowTick) is { } waited)
            metadata[KeyWaitedMs] = waited.ToString(CultureInfo.InvariantCulture);
        else
            metadata.Remove(KeyWaitedMs); // after a restart the wait is not certain: leave it out
        return new AlertDto
        {
            DeviceId = record.Alert.DeviceId,
            ChildId = record.Alert.ChildId,
            Severity = record.Alert.Severity,
            Category = record.Alert.Category,
            Title = record.Alert.Title,
            Body = record.Alert.Body,
            Metadata = metadata,
            DedupeKey = record.DedupeKey,
        };
    }

    private void SaveBestEffort()
    {
        try
        {
            _store.Save(_records.Select(Clone).ToList());
        }
        catch (Exception ex)
        {
            // The list stays in memory for this run; the store is tried again on the next change.
            _log?.LogError("Could not save the waiting SOS list: {Kind}", ex.GetType().Name);
        }
    }

    private static SosPendingRecord Clone(SosPendingRecord record) => new()
    {
        DedupeKey = record.DedupeKey,
        SentAtMs = record.SentAtMs,
        TapTickMs = record.TapTickMs,
        RetryIndex = record.RetryIndex,
        NextAttemptTickMs = record.NextAttemptTickMs,
        Alert = new AlertDto
        {
            DeviceId = record.Alert.DeviceId,
            ChildId = record.Alert.ChildId,
            Severity = record.Alert.Severity,
            Category = record.Alert.Category,
            Title = record.Alert.Title,
            Body = record.Alert.Body,
            Metadata = record.Alert.Metadata is null ? null : new Dictionary<string, object>(record.Alert.Metadata),
            DedupeKey = record.Alert.DedupeKey,
        },
    };
}
