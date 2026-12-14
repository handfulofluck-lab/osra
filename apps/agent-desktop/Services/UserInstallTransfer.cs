using System.Text.Json;

namespace FamilyShield.Agent.Services;

/// <summary>
/// #1722 review (Codex 7692332593, 7692493254): a per-user inventory is larger than one pipe frame.
///
/// 2,000 entries at the contract's bounds serialise to well over the 65,536-byte frame bound, so the
/// snapshot travels as several bounded parts under one transfer id. Only a complete set is applied:
/// the receiver keeps the previous snapshot until every part of a transfer has arrived, and an
/// interrupted transfer is simply dropped when the next one starts.
/// </summary>
public static class UserInstallChunker
{
    /// <summary>
    /// Serialised-bytes budget for the <c>apps</c> array of one part. The frame bound is 65,536 bytes and
    /// the envelope, timestamp and escalation add a few hundred, so this leaves wide headroom.
    /// </summary>
    public const int MaxAppsBytesPerPart = 48_000;

    /// <summary>Cap on entries per part, so a transfer stays a few frames even with tiny entries.</summary>
    public const int MaxAppsPerPart = 400;

    /// <summary>
    /// Splits an inventory into parts that each fit a frame. An empty inventory is one empty part, not
    /// zero parts: "nothing is installed" is a complete snapshot that must replace the previous one.
    /// </summary>
    public static IReadOnlyList<IReadOnlyList<InstalledApp>> Split(IReadOnlyList<InstalledApp> apps)
    {
        var parts = new List<IReadOnlyList<InstalledApp>>();
        var current = new List<InstalledApp>();
        var bytes = 2; // the [] brackets
        foreach (var app in apps)
        {
            var size = JsonSerializer.SerializeToUtf8Bytes(new Entry(app.Id, app.Label, app.InstallPath)).Length + 1;
            if (current.Count > 0 && (current.Count >= MaxAppsPerPart || bytes + size > MaxAppsBytesPerPart))
            {
                parts.Add(current);
                current = new List<InstalledApp>();
                bytes = 2;
            }
            current.Add(app);
            bytes += size;
        }
        if (current.Count > 0 || parts.Count == 0) parts.Add(current);
        return parts;
    }

    internal sealed record Entry(string Id, string Label, string? Exe);
}

/// <summary>A per-user inventory that arrived complete: every part of one transfer was received.</summary>
public sealed record UserInstallsComplete(IReadOnlyList<InstalledApp> Apps, int Session, DateTimeOffset At);

/// <summary>
/// Reassembles one <c>user_installs</c> transfer. A part that belongs to a different transfer id, part
/// count or session restarts assembly, so an interrupted transfer can never be applied partially or
/// spliced with a later one (Codex 7692332593: "No partial list should establish absence").
/// </summary>
public sealed class UserInstallAssembler
{
    private string? _transferId;
    private int _parts;
    private int _session;
    private DateTimeOffset _at;
    private Dictionary<int, IReadOnlyList<InstalledApp>> _received = new();

    /// <summary>
    /// Adds one part. Returns the complete inventory when this part completes the transfer, else null.
    /// </summary>
    public UserInstallsComplete? Add(
        string? transferId,
        int part,
        int parts,
        int session,
        DateTimeOffset at,
        IReadOnlyList<InstalledApp> apps)
    {
        if (string.IsNullOrWhiteSpace(transferId) || parts < 1 || part < 0 || part >= parts) return null;
        if (transferId != _transferId || parts != _parts || session != _session)
        {
            // A new transfer — or the same id after a restart of it. Whatever was half-received is
            // dropped rather than spliced into this one.
            _transferId = transferId;
            _parts = parts;
            _session = session;
            _received = new Dictionary<int, IReadOnlyList<InstalledApp>>();
        }
        _at = at;
        _received[part] = apps;
        if (_received.Count != _parts) return null;
        var all = new List<InstalledApp>();
        for (var i = 0; i < _parts; i++)
        {
            if (!_received.TryGetValue(i, out var chunk)) return null;
            all.AddRange(chunk);
        }
        _received.Clear();
        _transferId = null;
        return new UserInstallsComplete(all, session, _at);
    }
}
