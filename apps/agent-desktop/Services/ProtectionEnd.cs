using System.Text.Json;

namespace FamilyShield.Agent.Services;

/// <summary>
/// What a 428 to the signed-in read of the rules or commands says (ADR-0008, amendment 2026-12-24). Only the server's
/// real mark means that protection has ended. <see cref="ReleaseCommands"/> are the parent's waiting safe commands,
/// with or without the mark.
/// </summary>
public sealed record PausedAnswer(bool ProtectionEnded, IReadOnlyList<DeviceCommandDto> ReleaseCommands)
{
    /// <summary>The kinds that only loosen, equal to the server's SAFE_DIRECTION_COMMANDS.</summary>
    private static readonly HashSet<string> SafeCommands = ["unlock", "resume", "resume_internet", "sos_clear", "stop_ring"];

    private static readonly PausedAnswer Plain = new(false, []);

    /// <summary>After the end an old lock, ring or pause must not run. A plain read of the rules still may.</summary>
    public static bool MayRun(bool ended, string? type) => !ended || type is "rules_updated" || SafeCommands.Contains(type ?? "");

    /// <summary>Null for any status but 428. An unreadable body is a plain pause and releases nothing.</summary>
    internal static PausedAnswer? Parse(int status, string? body)
    {
        if (status != 428) return null;
        try
        {
            using var document = JsonDocument.Parse(body ?? "");
            var root = document.RootElement;
            if (root.ValueKind != JsonValueKind.Object) return Plain;
            // A real true. The text "true" or the number 1 is not the server's mark.
            var ended = root.TryGetProperty("protectionEnded", out var mark) && mark.ValueKind == JsonValueKind.True;
            var commands = new List<DeviceCommandDto>();
            if (root.TryGetProperty("releaseCommands", out var list) && list.ValueKind == JsonValueKind.Array)
            {
                foreach (var row in list.EnumerateArray())
                {
                    // Only the type has to be right, so one odd field cannot cost the parent the Unlock.
                    if (row.ValueKind == JsonValueKind.Object && row.TryGetProperty("type", out var type) &&
                        type.ValueKind == JsonValueKind.String && SafeCommands.Contains(type.GetString()!))
                        commands.Add(new DeviceCommandDto
                        {
                            Type = type.GetString(),
                            Id = row.TryGetProperty("id", out var id) && id.ValueKind == JsonValueKind.String ? id.GetString() : null,
                        });
                }
            }
            return new PausedAnswer(ended, commands);
        }
        catch (JsonException)
        {
            return Plain;
        }
    }
}

/// <summary>One answer to a signed-in read: a value, a 428, or neither (no network, timeout, any other status).</summary>
public sealed record DeviceRead<T>(T? Value, PausedAnswer? Paused) where T : class;
