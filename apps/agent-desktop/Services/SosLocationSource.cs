using System.Text.Json.Serialization;

namespace FamilyShield.Agent.Services;

/// <summary>
/// #2032: where the tray gets the Windows position. The tray's Windows location service implements it;
/// tests and any host without Windows location use <see cref="NullTrayLocationSource"/>.
/// </summary>
public interface ITrayLocationSource
{
    /// <summary>Cheap synchronous hint: location is not switched off for this computer. The capability report uses <see cref="CheckAvailableAsync"/>.</summary>
    bool IsAvailable { get; }

    /// <summary>
    /// Whether Windows gives OSRA Kids the position right now, learned with at most <paramref name="maxWait"/>
    /// of waiting: false when location is off or desktop-app access is refused (the capability report's
    /// "location: unavailable"), true when Windows allows it.
    /// </summary>
    Task<bool> CheckAvailableAsync(TimeSpan maxWait, CancellationToken ct = default);

    /// <summary>The last known fix if Windows can give one within <paramref name="maxWait"/>; null otherwise.</summary>
    Task<SosFix?> TryGetLastKnownAsync(TimeSpan maxWait, CancellationToken ct = default);

    /// <summary>A fresh fix if one arrives within <paramref name="maxWait"/>; null otherwise.</summary>
    Task<SosFix?> TryGetFreshAsync(TimeSpan maxWait, CancellationToken ct = default);
}

/// <summary>No Windows location available: never blocks, never returns a fix.</summary>
public sealed class NullTrayLocationSource : ITrayLocationSource
{
    public bool IsAvailable => false;
    public Task<bool> CheckAvailableAsync(TimeSpan maxWait, CancellationToken ct = default) => Task.FromResult(false);
    public Task<SosFix?> TryGetLastKnownAsync(TimeSpan maxWait, CancellationToken ct = default) => Task.FromResult<SosFix?>(null);
    public Task<SosFix?> TryGetFreshAsync(TimeSpan maxWait, CancellationToken ct = default) => Task.FromResult<SosFix?>(null);
}

/// <summary>Wire shape of one fix on the tray pipe (#2032): degrees WGS-84, accuracy in metres, when the fix was taken.</summary>
public sealed class SosFixWire
{
    [JsonPropertyName("lat")] public double Lat { get; set; }
    [JsonPropertyName("lng")] public double Lng { get; set; }
    [JsonPropertyName("accuracyM")] public double? AccuracyM { get; set; }
    [JsonPropertyName("takenAt")] public DateTimeOffset TakenAt { get; set; }

    public static SosFixWire? From(SosFix? fix) =>
        fix is null ? null : new SosFixWire { Lat = fix.Lat, Lng = fix.Lng, AccuracyM = fix.AccuracyM, TakenAt = fix.TakenAt };

    public SosFix? ToFix() => new(Lat, Lng, AccuracyM, TakenAt);
}

/// <summary>
/// Wire shape of the <c>sos</c> message payload (#2032): the press on the wall clock and on the boot clock
/// (so the wait can be measured after a reconnect), and the fix captured at the tap when there is one.
/// </summary>
public sealed class SosTapWire
{
    [JsonPropertyName("tappedAtMs")] public long TappedAtMs { get; set; }
    [JsonPropertyName("tapTickMs")] public long TapTickMs { get; set; }
    [JsonPropertyName("location")] public SosFixWire? Location { get; set; }
}
