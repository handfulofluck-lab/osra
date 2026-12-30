using System.Security.AccessControl;
using System.Security.Principal;
using System.Text.Json;

namespace FamilyShield.Agent.Services;

public sealed class SessionRestriction
{
    public int SessionId { get; set; }
    public bool Locked { get; set; }
    public bool Paused { get; set; }
    public DateTime? WindDownAt { get; set; }
    public DateTime? ObservedAt { get; set; }
    public DateTime? DisconnectedAt { get; set; }
    public DateTime? FallbackAt { get; set; }
    public bool TamperAlerted { get; set; }
    public bool Unreadable { get; set; }
}

public interface IRestrictionStore
{
    IReadOnlyList<SessionRestriction> Load();
    void Save(IReadOnlyList<SessionRestriction> restrictions);
}

public sealed class FileDesktopRestrictionStore : IRestrictionStore
{
    private static readonly JsonSerializerOptions JsonOptions = new(JsonSerializerDefaults.Web) { WriteIndented = true };
    private readonly ProtectedDataFile _file;

    public FileDesktopRestrictionStore(string? path = null, Action<string, string>? replace = null,
        Func<DirectoryInfo, bool>? directoryIsTrusted = null, Action? beforeTemporaryCreate = null)
    {
        _file = new ProtectedDataFile(path ?? ProtectedDataFile.InDataFolder("restrictions.json"), replace, directoryIsTrusted, beforeTemporaryCreate);
    }

    public IReadOnlyList<SessionRestriction> Load()
    {
        try
        {
            return _file.Read() is { } json ? Deserialize(json) : [];
        }
        catch (SystemException)
        {
            return UnreadableState();
        }
    }

    internal static IReadOnlyList<SessionRestriction> Deserialize(string json)
    {
        try
        {
            return JsonSerializer.Deserialize<List<SessionRestriction>>(json, JsonOptions) ?? [];
        }
        catch (JsonException)
        {
            return UnreadableState();
        }
    }

    public void Save(IReadOnlyList<SessionRestriction> restrictions) =>
        _file.Write(JsonSerializer.Serialize(restrictions, JsonOptions));

    internal static FileSecurity ProtectedFile() => ProtectedDataFile.Security();

    private static SessionRestriction[] UnreadableState() =>
    [
        new SessionRestriction
        {
            SessionId = 0,
            Locked = true,
            Unreadable = true,
            ObservedAt = DateTime.UtcNow,
        },
    ];
}
