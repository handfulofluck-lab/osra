namespace FamilyShield.Agent.Services;

/// <summary>
/// Accumulates foreground process samples into whole minutes per child local calendar day (#1729).
///
/// - Intervals straddling local midnight (including 23h/25h DST days) are split at exact
///   `00:00:00.000` local time so pre-midnight seconds stay on day D and post-midnight seconds
///   start fresh on day D+1.
/// - Sub-minute remainders reset at local midnight (Claude #1729 Q4 ruling) so a partial minute
///   before midnight never bleeds into the new day.
/// </summary>
public sealed class ForegroundActivityAccumulator : IEnrollmentActivityGate
{
    /// <summary>A sample comes every five seconds. After a longer gap the computer slept, or somebody else was using it.</summary>
    internal static readonly TimeSpan LongestGap = TimeSpan.FromMinutes(1);

    private readonly LocalRuleStore _store;
    private readonly TimeZoneInfo? _givenZone;
    private TimeZoneInfo Zone => _givenZone ?? _store.Zone;
    private readonly object _sampleGate = new();
    private bool _enrollmentSamplingPaused;
    private readonly Dictionary<(int SessionId, string ProcessName), double> _seconds = new();
    private readonly Dictionary<(int SessionId, string ProcessName), DateTime> _accrualStartUtc = new();
    private readonly Dictionary<int, DateTime> _lastSampleUtc = new();
    private readonly Dictionary<int, string> _sessionLocalDay = new();

    public ForegroundActivityAccumulator(LocalRuleStore store, TimeZoneInfo? timeZone = null)
    {
        _store = store;
        _givenZone = timeZone;
    }

    public bool EnrollmentSamplingPaused { get { lock (_sampleGate) return _enrollmentSamplingPaused; } }

    public void PauseEnrollmentSampling()
    {
        lock (_sampleGate) _enrollmentSamplingPaused = true;
    }

    public bool ResetEnrollmentCarry()
    {
        lock (_sampleGate)
        {
            var hadCarry = _seconds.Count > 0 || _accrualStartUtc.Count > 0 ||
                           _lastSampleUtc.Count > 0 || _sessionLocalDay.Count > 0;
            _seconds.Clear();
            _accrualStartUtc.Clear();
            _lastSampleUtc.Clear();
            _sessionLocalDay.Clear();
            return hadCarry;
        }
    }

    public void ResumeEnrollmentSampling()
    {
        lock (_sampleGate) _enrollmentSamplingPaused = false;
    }

    public void AddSample(int sessionId, string processName, DateTime utcNow)
    {
        lock (_sampleGate)
        {
            if (_enrollmentSamplingPaused) return;
            if (_store.ServicePaused)
            {
                // #2024: no second of the pause, nor one from just before it, may count when the service is back.
                ResetEnrollmentCarry();
                return;
            }
            AddSampleCore(sessionId, processName, utcNow);
        }
    }

    private void AddSampleCore(int sessionId, string processName, DateTime utcNow)
    {
        var nowUtc = UsageWindowSplitter.EnsureUtc(utcNow);
        if (string.IsNullOrWhiteSpace(processName) || processName.Length > 260 ||
            processName.Equals("LockApp", StringComparison.OrdinalIgnoreCase) ||
            processName.Equals("LogonUI", StringComparison.OrdinalIgnoreCase) ||
            processName.Equals("idle", StringComparison.OrdinalIgnoreCase))
        {
            _lastSampleUtc.Remove(sessionId);
            return;
        }

        var normalized = RuleSetMapper.NormalizeProcessName(processName);
        var currentDay = UsageWindowSplitter.FormatLocalDate(nowUtc, Zone);
        if (!_lastSampleUtc.TryGetValue(sessionId, out var previous))
        {
            ResetSessionIfDayChanged(sessionId, currentDay);
            _lastSampleUtc[sessionId] = nowUtc;
            return;
        }

        _lastSampleUtc[sessionId] = nowUtc;
        if (nowUtc <= previous) return;
        if (nowUtc - previous > LongestGap)
        {
            ResetSessionIfDayChanged(sessionId, currentDay);
            return;
        }

        var slices = UsageWindowSplitter.SplitAcrossLocalMidnights(previous, nowUtc, Zone);
        foreach (var (sliceDay, sliceStartUtc, sliceEndUtc) in slices)
        {
            ResetSessionIfDayChanged(sessionId, sliceDay);
            var elapsed = (sliceEndUtc - sliceStartUtc).TotalSeconds;
            if (elapsed <= 0) continue;

            var key = (sessionId, normalized);
            if (!_accrualStartUtc.ContainsKey(key))
            {
                _accrualStartUtc[key] = sliceStartUtc;
            }

            var seconds = _seconds.GetValueOrDefault(key) + elapsed;
            var minutes = (int)(seconds / 60.0);
            if (minutes > 0)
            {
                var windowStart = _accrualStartUtc[key];
                if (windowStart >= sliceEndUtc) windowStart = sliceStartUtc;
                _store.AddAppMinutes(normalized, minutes, sliceDay, windowStart, sliceEndUtc);
                seconds -= minutes * 60.0;
                if (seconds > 0)
                {
                    _accrualStartUtc[key] = sliceEndUtc;
                }
                else
                {
                    _accrualStartUtc.Remove(key);
                }
            }
            _seconds[key] = seconds;
        }
    }

    private void ResetSessionIfDayChanged(int sessionId, string localDay)
    {
        if (_sessionLocalDay.TryGetValue(sessionId, out var prevDay) && prevDay == localDay)
        {
            return;
        }

        _sessionLocalDay[sessionId] = localDay;
        var staleKeys = _seconds.Keys.Where(k => k.SessionId == sessionId).ToList();
        foreach (var k in staleKeys)
        {
            _seconds.Remove(k);
            _accrualStartUtc.Remove(k);
        }
    }
}
