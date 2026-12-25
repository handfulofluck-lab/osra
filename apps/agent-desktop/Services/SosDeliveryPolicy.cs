namespace FamilyShield.Agent.Services;

/// <summary>Result of one SOS post attempt: the HTTP status when there was an answer, null when there was none.</summary>
public sealed record SosPostResult(int? HttpStatus)
{
    public static SosPostResult NoAnswer { get; } = new((int?)null);

    public SosPostKind Kind => SosDeliveryPolicy.Classify(HttpStatus);
}

public enum SosPostKind
{
    delivered,
    retry,
    refused,
}

/// <summary>
/// What the child is told after a press: the server confirmed it, it is waiting, it was refused, or it was
/// given up after 24 hours (#2032: the expired body differs from the refused one).
/// </summary>
public enum SosOutcome
{
    sent,
    queued,
    refused,
    expired,
}

/// <summary>The service's answer to one press (#2032): the outcome, and for a waiting SOS whether the request got no HTTP answer at all (offline).</summary>
public sealed record SosFeedback(SosOutcome Outcome, bool Offline = false);

/// <summary>
/// #2032 / #1507: delivery rules for a Windows SOS, kept in step with Android's SosDeliveryPolicy and
/// SosTap rules so both platforms give up at the same 24 hours and retry at a similar pace.
/// </summary>
public static class SosDeliveryPolicy
{
    /// <summary>A waiting SOS is thrown away after this long; an SOS that old is no longer actionable.</summary>
    public const long GiveUpAfterMs = 24L * 60 * 60 * 1000;

    /// <summary>After this long since the tap the gaps widen to spare the computer.</summary>
    public const long FreshWindowMs = 30L * 60 * 1000;

    /// <summary>Gaps of the first retries, then doubling from <see cref="QueueFirstDelayMs"/> up to the cap.</summary>
    public const long FirstDelayMs = 2_000;
    public const long SecondDelayMs = 4_000;
    public const long QueueFirstDelayMs = 10_000;
    public const long MaxDelayMs = 60_000;
    public const long SlowDelayMs = 5 * 60_000;

    /// <summary>+/- share of each gap that is randomised, so computers that lost the same outage do not return in step.</summary>
    public const double JitterFraction = 0.2;

    /// <summary>60 seconds for a new press; a waiting SOS's retries go through by their own number.</summary>
    public const long TapThrottleMs = 60_000;

    /// <summary>A fresh fix that arrives later than this does not reach the open SOS.</summary>
    public const long FreshFixBudgetMs = 10_000;

    /// <summary>How long the alert may wait for the last known fix before going without one.</summary>
    public const long LastFixBudgetMs = 1_500;

    /// <summary>The alert's dedupe key: one press, one key, on every attempt and after every restart.</summary>
    public static string DedupeKey(string? deviceId, long sentAtMs)
    {
        var id = string.IsNullOrWhiteSpace(deviceId) ? "unknown" : deviceId.Trim();
        return $"sos:{id}:{sentAtMs.ToString(System.Globalization.CultureInfo.InvariantCulture)}";
    }

    /// <summary>
    /// 2xx delivered. No HTTP answer is retryable (offline, timeout, connection reset). 408, 429, 401, 403
    /// and 5xx are retryable, as on Android: a lapsed token can answer 401/403 and the queue retries it.
    /// Every other answer is a terminal refusal for this press.
    /// </summary>
    public static SosPostKind Classify(int? httpStatus) => httpStatus switch
    {
        >= 200 and < 300 => SosPostKind.delivered,
        null => SosPostKind.retry,
        408 or 429 or 401 or 403 => SosPostKind.retry,
        >= 500 => SosPostKind.retry,
        _ => SosPostKind.refused,
    };

    /// <summary>True while the SOS is still worth sending. A clock set backwards counts as fresh, never as expired.</summary>
    public static bool ShouldKeepRetrying(long ageMs) => ageMs < GiveUpAfterMs;

    /// <summary>
    /// Gap before retry <paramref name="retryIndex"/> (0 = first retry after the first attempt failed), given
    /// how long ago the child pressed. <paramref name="jitter"/> is a uniform value in [-1, 1].
    /// </summary>
    public static long DelayMs(int retryIndex, long ageMs, double jitter)
    {
        long baseMs;
        if (ageMs >= FreshWindowMs)
        {
            baseMs = SlowDelayMs;
        }
        else
        {
            var index = Math.Max(retryIndex, 0);
            if (index == 0) baseMs = FirstDelayMs;
            else if (index == 1) baseMs = SecondDelayMs;
            else baseMs = Math.Min(QueueFirstDelayMs << Math.Min(index - 2, 16), MaxDelayMs);
        }
        var spread = (long)(baseMs * JitterFraction * Math.Clamp(jitter, -1.0, 1.0));
        return Math.Max(baseMs + spread, 1_000);
    }
}
