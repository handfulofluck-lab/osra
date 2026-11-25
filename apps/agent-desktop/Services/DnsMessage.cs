namespace FamilyShield.Agent.Services;

public sealed record DnsQuestion(ushort Id, string Name, ushort Type, ushort Class, int QuestionEnd);

public sealed record DnsRecord(byte[]? Owner, ushort Type, int Ttl, byte[] RData);

public static class DnsMessage
{
    public const ushort TypeA = 1;
    public const ushort TypeCname = 5;
    public const ushort TypeAaaa = 28;
    public const ushort TypeSvcb = 64;
    public const ushort TypeHttps = 65;
    public const ushort ClassIn = 1;

    public static DnsQuestion? ParseQuestion(ReadOnlySpan<byte> buf) => throw new NotImplementedException();
    public static byte[] BuildQuery(ushort id, string name, ushort type) => throw new NotImplementedException();
    public static byte[] BuildSink(ReadOnlySpan<byte> query, DnsQuestion q, int ttl = 30) => throw new NotImplementedException();
    public static byte[] BuildNxDomain(ReadOnlySpan<byte> query, DnsQuestion q) => throw new NotImplementedException();
    public static byte[] BuildServFail(ReadOnlySpan<byte> query, DnsQuestion q) => throw new NotImplementedException();
    public static byte[] BuildRewrite(ReadOnlySpan<byte> query, DnsQuestion q, string target, IReadOnlyList<byte[]> addresses, int ttl = 60) => throw new NotImplementedException();
    public static IReadOnlyList<byte[]> ExtractAddresses(ReadOnlySpan<byte> response, ushort type) => throw new NotImplementedException();
    public static byte[] EncodeName(string name) => throw new NotImplementedException();
}
