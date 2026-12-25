using System.Globalization;

namespace FamilyShield.Agent.Services;

/// <summary>One fix from the Windows location service: degrees WGS-84, accuracy in metres when reported.</summary>
public sealed record SosFix(double Lat, double Lng, double? AccuracyM, DateTimeOffset TakenAt);

/// <summary>
/// #2032 (mirrors Android's SosLocationPolicy): what a Windows SOS alert says about where.
/// The five flat metadata keys are the server's contract (services/api/src/lib/alertLocation.ts):
/// lat, lng, accuracyM, takenAt (ISO-8601 UTC) and ageSeconds. A missing or unusable fix is never
/// an error: the map is empty and the alert goes anyway.
/// </summary>
public static class SosLocationPolicy
{
    public const string KeyLat = "lat";
    public const string KeyLng = "lng";
    public const string KeyAccuracyM = "accuracyM";
    public const string KeyTakenAt = "takenAt";
    public const string KeyAgeSeconds = "ageSeconds";

    /// <summary>The five keys for a fix that describes a real point, or an empty map for anything else.</summary>
    public static Dictionary<string, object> Metadata(SosFix? fix, DateTimeOffset now)
    {
        var map = new Dictionary<string, object>();
        if (fix is null) return map;
        if (!double.IsFinite(fix.Lat) || !double.IsFinite(fix.Lng)) return map;
        if (fix.Lat < -90.0 || fix.Lat > 90.0 || fix.Lng < -180.0 || fix.Lng > 180.0) return map;
        if (fix.TakenAt <= DateTimeOffset.UnixEpoch) return map;

        var age = now - fix.TakenAt;
        var ageSeconds = age <= TimeSpan.Zero ? 0L : (long)Math.Floor(age.TotalSeconds);
        map[KeyLat] = fix.Lat;
        map[KeyLng] = fix.Lng;
        map[KeyTakenAt] = fix.TakenAt.UtcDateTime.ToString("yyyy-MM-dd'T'HH:mm:ss.fff'Z'", CultureInfo.InvariantCulture);
        map[KeyAgeSeconds] = ageSeconds;
        // Accuracy is optional: a platform that did not report one leaves the key out rather than
        // claiming a precision it does not have.
        if (fix.AccuracyM is { } accuracy && double.IsFinite(accuracy) && accuracy >= 0)
            map[KeyAccuracyM] = accuracy;
        return map;
    }
}
