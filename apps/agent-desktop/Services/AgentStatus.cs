using System.Text.Json;
using System.Text.Json.Serialization;

namespace FamilyShield.Agent.Services;

/// <summary>
/// Small status file (%LOCALAPPDATA%\OSRA\status.json) the parent-facing UI/tests read:
/// { paused, filterRunning, updatedAt }. Best-effort — never throws.
/// </summary>
public static class AgentStatus
{
    private static readonly JsonSerializerOptions JsonOptions = new(JsonSerializerDefaults.Web);

    /// <summary>
    /// True while the whole-computer web filter is in place. <see cref="WebFilterService"/> sets it and
    /// every status write carries it.
    /// </summary>
    internal static volatile bool FilterRunning;

    /// <summary>Default status path beside the agent database.</summary>
    public static string DefaultPath => Path.Combine(DataFolder.DefaultPath, "status.json");

    /// <summary>Serializes the current flags to the status file (temp-file + move so readers never see a torn file).</summary>
    public static void Write(bool paused, string? path = null)
    {
        var target = string.IsNullOrWhiteSpace(path) ? DefaultPath : path;
        try
        {
            Directory.CreateDirectory(Path.GetDirectoryName(target)!);
            var json = JsonSerializer.Serialize(new StatusDto
            {
                Paused = paused,
                FilterRunning = FilterRunning,
                UpdatedAt = DateTime.UtcNow.ToString("O"),
            }, JsonOptions);
            var tmp = target + ".tmp";
            File.WriteAllText(tmp, json);
            File.Move(tmp, target, overwrite: true);
        }
        catch (Exception)
        {
            // status file is observability only; a failed write must never break the agent
        }
    }

    /// <summary>Reads the status file back; null when missing/corrupt.</summary>
    public static StatusDto? Read(string? path = null)
    {
        var target = string.IsNullOrWhiteSpace(path) ? DefaultPath : path;
        try
        {
            return File.Exists(target)
                ? JsonSerializer.Deserialize<StatusDto>(File.ReadAllText(target), JsonOptions)
                : null;
        }
        catch (Exception)
        {
            return null;
        }
    }

    /// <summary>Wire shape of status.json.</summary>
    public sealed class StatusDto
    {
        /// <summary>True while the internet is paused (Feature #11).</summary>
        [JsonPropertyName("paused")] public bool Paused { get; set; }

        /// <summary>True while the web filter is in place for the whole computer (#624).</summary>
        [JsonPropertyName("filterRunning")] public bool FilterRunning { get; set; }

        /// <summary>UTC ISO-8601 timestamp of the last write.</summary>
        [JsonPropertyName("updatedAt")] public string? UpdatedAt { get; set; }
    }
}
