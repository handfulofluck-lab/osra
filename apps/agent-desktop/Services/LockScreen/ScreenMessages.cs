using System.Text.Json;
using System.Text.Json.Serialization;

namespace FamilyShield.Agent.Services;

/// <summary>Windows' own programs that a person can start on the lock page.</summary>
public enum Aid
{
    narrator,
    magnifier,
    keyboard,
}

/// <summary>What the three parts of the lock page say to each other: the service, its helper in the person's session, and the page.</summary>
internal enum ScreenMessageKind
{
    /// <summary>Down. Why the page is there; the page has the words in the person's language.</summary>
    show,

    /// <summary>Up. How the page is at this moment; also the sign that it lives.</summary>
    report,

    /// <summary>Up. A PIN that somebody has typed.</summary>
    pin,

    /// <summary>Down. The service's answer to it.</summary>
    pin_result,

    /// <summary>Up. How long the computer stays open, after the right PIN (osra#2248).</summary>
    open,

    /// <summary>Down. Whether it is open now.</summary>
    open_result,

    /// <summary>Up. Somebody pressed the keys for SOS.</summary>
    sos,

    /// <summary>Down. Whether the SOS has gone out.</summary>
    sos_result,

    /// <summary>Down, to the page. Another desktop was in front, so what was typed may be incomplete.</summary>
    away,

    /// <summary>Up, from the page. Start this program of Windows, or end it.</summary>
    aid,

    /// <summary>
    /// Down, to the page: which of them run. Up, from the helper: which ran before the lock, and which it has started. Down,
    /// to a new helper after a crash: start the first ones again, take the others off Windows' list, and nothing else.
    /// </summary>
    aids,

    /// <summary>Down, to the page. Windows doesn't let its programs come here, so the page speaks by itself and has number keys.</summary>
    help,

    /// <summary>Up, from the helper. Something that did not work, for the service's log.</summary>
    trouble,
}

internal sealed record ScreenMessage([property: JsonIgnore(Condition = JsonIgnoreCondition.Never)] ScreenMessageKind Kind)
{
    public string? Id { get; init; }
    public PageReason? Reason { get; init; }
    public string? Text { get; init; }
    public PinAnswer? Answer { get; init; }
    public int Minutes { get; init; }
    public PinOpenChoice? Choice { get; init; }
    public bool InFront { get; init; }
    public bool WindowsOwn { get; init; }
    public bool Disturbed { get; init; }
    public bool Accepted { get; init; }
    public bool Speaks { get; init; }
    public Aid? Aid { get; init; }
    public Aid[]? Running { get; init; }

    /// <summary>The ones that the lock page's helper has started itself.</summary>
    public Aid[]? Ours { get; init; }

    public static ScreenMessage Result(string id, PinReply reply) =>
        new(ScreenMessageKind.pin_result) { Id = id, Answer = reply.Answer, Minutes = reply.Minutes };
}

/// <summary>
/// One direction of a pipe without a name, which only the two programs at its ends have. When the program at the other end
/// is gone, reading ends, and that is the sign to go back to the ordinary desktop.
/// </summary>
internal static class ScreenChannel
{
    private const int MaxBytes = 8192;

    private static readonly JsonSerializerOptions Options = new(JsonSerializerDefaults.Web)
    {
        UnmappedMemberHandling = JsonUnmappedMemberHandling.Disallow,
        DefaultIgnoreCondition = JsonIgnoreCondition.WhenWritingDefault,
        Converters =
        {
            new JsonStringEnumConverter<ScreenMessageKind>(allowIntegerValues: false),
            new JsonStringEnumConverter<PinAnswer>(allowIntegerValues: false),
            new JsonStringEnumConverter<Aid>(allowIntegerValues: false),
            new JsonStringEnumConverter<PinOpenChoice>(allowIntegerValues: false),
            new JsonStringEnumConverter<PageReason>(allowIntegerValues: false),
        },
    };

    public static void Write(Stream stream, ScreenMessage message)
    {
        var body = JsonSerializer.SerializeToUtf8Bytes(message, Options);
        if (body.Length > MaxBytes) throw new InvalidDataException("A message of the lock page is too long.");
        var frame = new byte[4 + body.Length];
        BitConverter.TryWriteBytes(frame, body.Length);
        body.CopyTo(frame, 4);
        lock (stream)
        {
            stream.Write(frame);
            stream.Flush();
        }
    }

    /// <summary>The next message, or null when the other end is gone.</summary>
    public static ScreenMessage? Read(Stream stream)
    {
        try
        {
            var prefix = new byte[4];
            stream.ReadExactly(prefix);
            var length = BitConverter.ToInt32(prefix);
            if (length is <= 0 or > MaxBytes) throw new InvalidDataException("A message of the lock page has a wrong length.");
            var body = new byte[length];
            stream.ReadExactly(body);
            return Checked(JsonSerializer.Deserialize<ScreenMessage>(body, Options));
        }
        catch (Exception ex) when (ex is IOException or ObjectDisposedException or OperationCanceledException)
        {
            return null; // EndOfStreamException is an IOException
        }
        catch (JsonException ex)
        {
            throw new InvalidDataException("A message of the lock page is not readable.", ex);
        }
    }

    private static ScreenMessage Checked(ScreenMessage? message)
    {
        var good = message?.Kind switch
        {
            null => false,
            ScreenMessageKind.show => message.Reason is not null,
            ScreenMessageKind.pin => IsId(message.Id) && ParentPinPolicy.IsWellFormed(message.Text ?? ""),
            ScreenMessageKind.pin_result => IsId(message.Id) && message.Answer is not null,
            ScreenMessageKind.open => IsId(message.Id) && message.Choice is not null,
            ScreenMessageKind.open_result => IsId(message.Id),
            ScreenMessageKind.aid => message.Aid is not null,
            ScreenMessageKind.trouble => message.Text is not null,
            _ => true,
        };
        return good ? message! : throw new InvalidDataException("A message of the lock page is not complete.");
    }

    private static bool IsId(string? id) => Guid.TryParseExact(id, "N", out _);
}
