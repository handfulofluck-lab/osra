using System.Runtime.InteropServices;
using FamilyShield.Agent.Services;
using Windows.Devices.Geolocation;

namespace OSRA;

/// <summary>
/// #2032: the Windows location service from the tray app — the only source used (no other source, no lookup
/// by internet address; a wrong place is worse than none).
///
/// Every call is bounded twice: the Windows call's own timeout and the caller's budget in SosHotkey, so a
/// desktop location service that hangs never delays the SOS. When Windows refuses (location off, or OSRA Kids
/// not allowed under "Let desktop apps access your location"), the calls throw and are answered with null.
/// Nothing here logs a position.
/// </summary>
public sealed class WindowsLocationSource : ITrayLocationSource
{
    /// <summary>Last known: a cached fix up to a day old may be returned; older waits for the next change.</summary>
    public static readonly TimeSpan LastKnownMaxAge = TimeSpan.FromHours(24);

    /// <summary>Fresh: a fix older than this is not a fresh fix for the follow-up.</summary>
    public static readonly TimeSpan FreshMaxAge = TimeSpan.FromSeconds(30);

    private const int AccessDenied = unchecked((int)0x80070005);

    public bool IsAvailable
    {
        get
        {
            try
            {
                var status = new Geolocator().LocationStatus;
                return status is PositionStatus.Ready or PositionStatus.Initializing or PositionStatus.NoData;
            }
            catch (Exception)
            {
                return false;
            }
        }
    }

    public async Task<bool> CheckAvailableAsync(TimeSpan maxWait, CancellationToken ct = default)
    {
        try
        {
            var locator = new Geolocator { DesiredAccuracy = PositionAccuracy.Default };
            var status = locator.LocationStatus;
            if (status is PositionStatus.Disabled or PositionStatus.NotAvailable) return false;
            if (status is PositionStatus.Ready) return true;
            // Initializing or NoData: one short bounded ask tells whether Windows refuses this app.
            var timeout = maxWait <= TimeSpan.Zero ? TimeSpan.FromMilliseconds(500) : maxWait;
            try
            {
                await locator.GetGeopositionAsync(LastKnownMaxAge, timeout).AsTask(ct).ConfigureAwait(false);
                return true;
            }
            catch (Exception ex) when (IsAccessDenied(ex))
            {
                return false;
            }
            catch (OperationCanceledException)
            {
                return false;
            }
            catch (Exception)
            {
                // A timeout or no data is not a refusal: report what the location service says.
                return locator.LocationStatus is PositionStatus.Ready or PositionStatus.Initializing or PositionStatus.NoData;
            }
        }
        catch (Exception)
        {
            return false;
        }
    }

    public async Task<SosFix?> TryGetLastKnownAsync(TimeSpan maxWait, CancellationToken ct = default)
    {
        if (maxWait <= TimeSpan.Zero) return null;
        try
        {
            var locator = new Geolocator { DesiredAccuracy = PositionAccuracy.Default };
            var position = await locator.GetGeopositionAsync(LastKnownMaxAge, maxWait).AsTask(ct).ConfigureAwait(false);
            return ToFix(position);
        }
        catch (Exception)
        {
            return null;
        }
    }

    public async Task<SosFix?> TryGetFreshAsync(TimeSpan maxWait, CancellationToken ct = default)
    {
        if (maxWait <= TimeSpan.Zero) return null;
        try
        {
            var locator = new Geolocator { DesiredAccuracy = PositionAccuracy.High };
            var position = await locator.GetGeopositionAsync(FreshMaxAge, maxWait).AsTask(ct).ConfigureAwait(false);
            return ToFix(position);
        }
        catch (Exception)
        {
            return null;
        }
    }

    internal static bool IsAccessDenied(Exception ex) =>
        ex is UnauthorizedAccessException ||
        (ex is COMException com && com.HResult == AccessDenied) ||
        ex.HResult == AccessDenied;

    private static SosFix? ToFix(Geoposition position)
    {
        var coordinate = position.Coordinate;
        if (coordinate is null) return null;
        var point = coordinate.Point.Position;
        var accuracy = coordinate.Accuracy;
        return new SosFix(point.Latitude, point.Longitude,
            double.IsNaN(accuracy) ? null : accuracy,
            coordinate.Timestamp);
    }
}
