using System.Buffers.Binary;
using System.Text;

namespace FamilyShield.Agent.Services;

/// <summary>
/// The small part of the DNS format (RFC 1035) that the resolver writes itself, ported from Android's
/// <c>DnsMessage.kt</c>. Everything else is passed on byte for byte.
/// </summary>
internal static class DnsMessage
{
    public const int TypeA = 1;
    public const int TypeCname = 5;
    public const int TypeAaaa = 28;
    public const int TypeHttps = 65;
    public const int NoError = 0;
    public const int ServerFailure = 2;
    public const int NameError = 3;

    /// <summary>RFC 1035: a whole name, with the length bytes and the final zero.</summary>
    private const int LongestName = 255;

    /// <summary>#1439: short, so a site opens soon after the parent unblocks it.</summary>
    public const uint SinkTtlSeconds = 5;

    /// <summary><see cref="End"/> is the offset just behind the first question.</summary>
    public sealed record Question(int Id, string Name, int Type, int End);

    /// <summary>Null for anything but a plain query with a readable first question.</summary>
    public static Question? ParseQuestion(ReadOnlySpan<byte> message)
    {
        if (message.Length < 12) return null;
        // QR set is an answer; an opcode other than 0 is not a lookup.
        if ((message[2] & 0xF8) != 0 || U16(message, 4) < 1) return null;
        var p = 12;
        var name = new StringBuilder();
        while (true)
        {
            if (p >= message.Length) return null;
            int length = message[p++];
            if (length == 0) break;
            if ((length & 0xC0) != 0 || p + length > message.Length) return null;
            if (p + length + 1 - 12 > LongestName) return null; // the zero is still to come
            if (name.Length > 0) name.Append('.');
            name.Append(Encoding.ASCII.GetString(message.Slice(p, length)));
            p += length;
        }
        if (p + 4 > message.Length) return null;
        return new Question(U16(message, 0), name.ToString(), U16(message, p), p + 4);
    }

    /// <summary>"Resolved to nowhere" for an address question, an empty answer for any other type.</summary>
    public static byte[] Sink(ReadOnlySpan<byte> query, Question q) => q.Type switch
    {
        TypeA => Respond(query, q, NoError, [(null, TypeA, SinkTtlSeconds, new byte[4])]),
        TypeAaaa => Respond(query, q, NoError, [(null, TypeAaaa, SinkTtlSeconds, new byte[16])]),
        _ => Respond(query, q, NoError, []),
    };

    public static byte[] Empty(ReadOnlySpan<byte> query, Question q, int rcode) => Respond(query, q, rcode, []);

    /// <summary>The asked name as a CNAME of <paramref name="target"/>, then the target's real addresses.</summary>
    public static byte[] Rewrite(ReadOnlySpan<byte> query, Question q, string target, IReadOnlyList<byte[]> addresses)
    {
        var name = EncodeName(target);
        var answers = new List<(byte[]? Owner, int Type, uint Ttl, byte[] Data)> { (null, TypeCname, 60, name) };
        answers.AddRange(addresses.Select(address => ((byte[]?)name, q.Type, 60u, address)));
        return Respond(query, q, NoError, answers);
    }

    public static byte[] Query(int id, string name, int type)
    {
        var encoded = EncodeName(name);
        var message = new byte[12 + encoded.Length + 4];
        W16(message, 0, id);
        W16(message, 2, 0x0100); // recursion desired
        W16(message, 4, 1);
        encoded.CopyTo(message, 12);
        W16(message, 12 + encoded.Length, type);
        W16(message, 14 + encoded.Length, 1);
        return message;
    }

    public static int ResponseCode(ReadOnlySpan<byte> message) => message.Length < 12 ? ServerFailure : message[3] & 0x0F;

    /// <summary>True when <paramref name="answer"/> has the same id and the same question as <paramref name="query"/>.</summary>
    public static bool Answers(ReadOnlySpan<byte> answer, ReadOnlySpan<byte> query, Question q)
    {
        if (answer.Length < 12 || (answer[2] & 0x80) == 0 || U16(answer, 0) != q.Id) return false;
        // Some servers leave the question out when they refuse.
        if (U16(answer, 4) == 0) return ResponseCode(answer) != NoError;
        if (answer.Length < q.End) return false;
        for (var i = 12; i < q.End; i++)
            if (Lower(answer[i]) != Lower(query[i])) return false;
        return true;
    }

    public static IReadOnlyList<byte[]> Addresses(ReadOnlySpan<byte> response, int type)
    {
        var found = new List<byte[]>();
        if (response.Length < 12) return found;
        int questions = U16(response, 4), answers = U16(response, 6), p = 12;
        for (var i = 0; i < questions; i++)
        {
            p = SkipName(response, p);
            if (p < 0) return found;
            p += 4;
        }
        for (var i = 0; i < answers; i++)
        {
            p = SkipName(response, p);
            if (p < 0 || p + 10 > response.Length) return found;
            int recordType = U16(response, p), length = U16(response, p + 8);
            p += 10;
            if (p + length > response.Length) return found;
            if (recordType == type && length == (type == TypeA ? 4 : 16)) found.Add(response.Slice(p, length).ToArray());
            p += length;
        }
        return found;
    }

    private static byte[] Respond(ReadOnlySpan<byte> query, Question q, int rcode,
        IReadOnlyList<(byte[]? Owner, int Type, uint Ttl, byte[] Data)> answers)
    {
        var length = q.End + answers.Sum(a => (a.Owner?.Length ?? 2) + 10 + a.Data.Length);
        var message = new byte[length];
        W16(message, 0, q.Id);
        W16(message, 2, 0x8080 | (query[2] & 0x01) << 8 | rcode); // answer, recursion available, RD copied
        W16(message, 4, 1);
        W16(message, 6, answers.Count);
        query[12..q.End].CopyTo(message.AsSpan(12));
        var p = q.End;
        foreach (var (owner, type, ttl, data) in answers)
        {
            if (owner is null)
            {
                W16(message, p, 0xC00C); // the asked name
                p += 2;
            }
            else
            {
                owner.CopyTo(message, p);
                p += owner.Length;
            }
            W16(message, p, type);
            W16(message, p + 2, 1);
            BinaryPrimitives.WriteUInt32BigEndian(message.AsSpan(p + 4), ttl);
            W16(message, p + 8, data.Length);
            data.CopyTo(message, p + 10);
            p += 10 + data.Length;
        }
        return message;
    }

    private static int SkipName(ReadOnlySpan<byte> message, int p)
    {
        while (p < message.Length)
        {
            int length = message[p];
            if (length == 0) return p + 1;
            if ((length & 0xC0) == 0xC0) return p + 2;
            p += 1 + length;
        }
        return -1;
    }

    private static byte[] EncodeName(string name)
    {
        var bytes = new List<byte>();
        foreach (var label in name.TrimEnd('.').Split('.'))
        {
            bytes.Add((byte)label.Length);
            bytes.AddRange(Encoding.ASCII.GetBytes(label));
        }
        bytes.Add(0);
        return [.. bytes];
    }

    private static byte Lower(byte b) => b is >= (byte)'A' and <= (byte)'Z' ? (byte)(b + 32) : b;
    private static int U16(ReadOnlySpan<byte> b, int o) => BinaryPrimitives.ReadUInt16BigEndian(b[o..]);
    private static void W16(byte[] b, int o, int v) => BinaryPrimitives.WriteUInt16BigEndian(b.AsSpan(o), (ushort)v);
}
