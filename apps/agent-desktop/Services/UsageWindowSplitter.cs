using System.Globalization;

namespace FamilyShield.Agent.Services;

/// <summary>
/// Pure DST-safe local-day midnight splitter and expiry filter for Windows dated usage telemetry
/// windows (#1729). Mirrors the API (`usageWindows.ts`) and Android (`UsageWindowSplitter.kt`)
/// contracts without database or HTTP dependencies.
/// </summary>
public static class UsageWindowSplitter
{
    /// <summary>Maximum number of dated usage windows carried in one telemetry POST (#1729).</summary>
    public const int MaxUsageWindowsPerBatch = 14;

    /// <summary>
    /// Client-side eligibility horizon matching the server's 30-day window age limit
    /// (`MAX_WINDOW_AGE_MS`), minus a 60-second clock-skew margin so an expired sealed batch
    /// never wedges newer usage behind repeated `400 stale_window_timestamp` rejections.
    /// </summary>
    public static readonly TimeSpan MaxClientUsageWindowAge =
        TimeSpan.FromDays(30) - TimeSpan.FromSeconds(60);

    /// <summary>Maximum minutes allowed per window/app by the API telemetry schema.</summary>
    public const int MaxMinutesPerDay = 1440;

    /// <summary>Normalizes any <see cref="DateTime"/> to UTC (treating Unspecified as UTC).</summary>
    public static DateTime EnsureUtc(DateTime value) => value.Kind switch
    {
        DateTimeKind.Utc => value,
        DateTimeKind.Local => value.ToUniversalTime(),
        _ => DateTime.SpecifyKind(value, DateTimeKind.Utc),
    };

    /// <summary>Formats <paramref name="utcInstant"/> as the local calendar date `yyyy-MM-dd` in <paramref name="timeZone"/>.</summary>
    public static string FormatLocalDate(DateTime utcInstant, TimeZoneInfo timeZone)
    {
        var utc = EnsureUtc(utcInstant);
        var local = TimeZoneInfo.ConvertTimeFromUtc(utc, timeZone);
        return local.ToString("yyyy-MM-dd", CultureInfo.InvariantCulture);
    }

    /// <summary>
    /// Exact UTC epoch millisecond of the first instant strictly after <paramref name="utcInstant"/>
    /// whose local calendar date in <paramref name="timeZone"/> differs from <paramref name="utcInstant"/>'s
    /// local calendar date. Handles 23h spring-forward, 25h fall-back, half-hour offsets, and
    /// midnight DST transitions without calling `ConvertTimeToUtc` on ambiguous/invalid local wall times.
    /// </summary>
    public static DateTime NextLocalMidnightUtc(DateTime utcInstant, TimeZoneInfo timeZone)
    {
        var startMs = new DateTimeOffset(EnsureUtc(utcInstant)).ToUnixTimeMilliseconds();
        var curDate = FormatLocalDateFromMs(startMs, timeZone);
        if (timeZone.Equals(TimeZoneInfo.Utc))
        {
            var utcDayStart = new DateTimeOffset(
                DateTime.SpecifyKind(DateTimeOffset.FromUnixTimeMilliseconds(startMs).UtcDateTime.Date, DateTimeKind.Utc))
                .ToUnixTimeMilliseconds();
            return DateTimeOffset.FromUnixTimeMilliseconds(utcDayStart + 86_400_000L).UtcDateTime;
        }

        const long HourMs = 3_600_000L;
        var lo = startMs;
        var hi = startMs + HourMs;
        var steps = 0;
        while (FormatLocalDateFromMs(hi, timeZone) == curDate && steps < 36)
        {
            lo = hi;
            hi += HourMs;
            steps++;
        }

        while (lo + 1 < hi)
        {
            var mid = lo + (hi - lo) / 2;
            if (FormatLocalDateFromMs(mid, timeZone) == curDate)
            {
                lo = mid;
            }
            else
            {
                hi = mid;
            }
        }

        return DateTimeOffset.FromUnixTimeMilliseconds(hi).UtcDateTime;
    }

    /// <summary>
    /// Splits half-open UTC interval `[startUtc, endUtc)` along every local midnight boundary in
    /// <paramref name="timeZone"/>. Returns empty if <paramref name="endUtc"/> &lt;= <paramref name="startUtc"/>.
    /// </summary>
    public static IReadOnlyList<(string LocalDate, DateTime StartUtc, DateTime EndUtc)> SplitAcrossLocalMidnights(
        DateTime startUtc,
        DateTime endUtc,
        TimeZoneInfo timeZone)
    {
        var cur = EnsureUtc(startUtc);
        var end = EnsureUtc(endUtc);
        if (end <= cur) return [];

        var slices = new List<(string, DateTime, DateTime)>();
        var guard = 0;
        while (cur < end && guard < 400)
        {
            var day = FormatLocalDate(cur, timeZone);
            var nextMidnight = NextLocalMidnightUtc(cur, timeZone);
            var sliceEnd = nextMidnight < end ? nextMidnight : end;
            if (sliceEnd > cur)
            {
                slices.Add((day, cur, sliceEnd));
            }
            if (sliceEnd <= cur) break;
            cur = sliceEnd;
            guard++;
        }

        return slices;
    }

    /// <summary>Deterministic window identifier matching the API's `UsageWindowSchema` bounds.</summary>
    public static string BuildWindowId(long startedAtMs, long endedAtMs) =>
        $"windows:{startedAtMs}-{endedAtMs}";

    /// <summary>
    /// Drops any sealed windows whose `startedAt` is older than `nowUtc - MaxClientUsageWindowAge`
    /// (or malformed) so an expired offline batch cannot wedge fresh usage behind repeated `400` rejections.
    /// </summary>
    public static List<UsageWindowDto> PruneExpiredWindows(
        IEnumerable<UsageWindowDto> windows,
        DateTime nowUtc)
    {
        var cutoffMs = new DateTimeOffset(EnsureUtc(nowUtc) - MaxClientUsageWindowAge)
            .ToUnixTimeMilliseconds();
        var kept = new List<UsageWindowDto>();
        foreach (var w in windows)
        {
            if (DateTimeOffset.TryParse(
                    w.StartedAt,
                    CultureInfo.InvariantCulture,
                    DateTimeStyles.AssumeUniversal | DateTimeStyles.AdjustToUniversal,
                    out var parsedStart) &&
                parsedStart.ToUnixTimeMilliseconds() >= cutoffMs)
            {
                kept.Add(w);
            }
        }
        return kept;
    }

    private static string FormatLocalDateFromMs(long epochMs, TimeZoneInfo timeZone)
    {
        var utc = DateTimeOffset.FromUnixTimeMilliseconds(epochMs).UtcDateTime;
        return TimeZoneInfo.ConvertTimeFromUtc(utc, timeZone)
            .ToString("yyyy-MM-dd", CultureInfo.InvariantCulture);
    }
}
