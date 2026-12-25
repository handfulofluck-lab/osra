namespace FamilyShield.Agent.Services;

/// <summary>
/// The moment of a press: wall clock (milliseconds since the Unix epoch) and the clock that counts from
/// boot including sleep (Windows <c>GetTickCount64</c> / <see cref="Environment.TickCount64"/>). The two
/// together say whether a wait happened inside one start of the computer.
/// </summary>
public sealed record SosTapMoment(long TappedAtMs, long TapTickMs);

/// <summary>
/// #2032 (mirrors Android's SosTap): how long a waiting SOS has waited, and how old it is for the 24-hour
/// rule. An SOS must never look older than it is, so a wait that is not certain is left out rather than guessed.
/// </summary>
public static class SosClockPolicy
{
    /// <summary>
    /// Largest difference allowed between the boot time estimated at the tap and at the attempt before
    /// the wait is treated as uncertain. A restart moves that estimate by the time the computer was off;
    /// a normal clock sync moves it by milliseconds.
    /// </summary>
    public const long BootDriftToleranceMs = 20_000;

    /// <summary>
    /// How long the SOS has waited, or null when that is not certain: after a restart (the boot clock
    /// restarted), or when the wall clock was stepped by more than the tolerance since the tap.
    /// </summary>
    public static long? WaitedMs(SosTapMoment tap, long nowWallMs, long nowTickMs)
    {
        if (nowTickMs < tap.TapTickMs) return null;
        var elapsed = nowTickMs - tap.TapTickMs;
        var bootDrift = (nowWallMs - nowTickMs) - (tap.TappedAtMs - tap.TapTickMs);
        return Math.Abs(bootDrift) <= BootDriftToleranceMs ? elapsed : null;
    }

    /// <summary>
    /// How old a waiting SOS is for the 24-hour rule and the pace of retries. Within one start of the
    /// computer the sleep-counting clock decides and the wall clock plays no part; after a restart, or
    /// when the wait is not certain, only the wall clock since the tap is left. A wall clock set backwards
    /// counts as fresh, never as expired.
    /// </summary>
    public static long AgeMs(SosTapMoment tap, long nowWallMs, long nowTickMs) =>
        WaitedMs(tap, nowWallMs, nowTickMs) ?? (nowWallMs - tap.TappedAtMs);
}
