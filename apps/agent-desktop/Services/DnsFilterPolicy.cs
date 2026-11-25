namespace FamilyShield.Agent.Services;

public enum DnsFilterAction { Forward, Sink, Rewrite }

public sealed record DnsFilterDecision(DnsFilterAction Action, string? Target = null, string Reason = "")
{
    public static readonly DnsFilterDecision Forward = new(DnsFilterAction.Forward);
}

public sealed class DnsFilterConfig
{
    public bool PausedInternet { get; init; }
    public bool SafeSearch { get; init; }
    public string YoutubeMode { get; init; } = "off";
    public string? ExemptApiHost { get; init; }
    public IReadOnlyList<string> AllowedDomains { get; init; } = [];
    public IReadOnlyList<string> BlockedDomains { get; init; } = [];
    public IReadOnlyDictionary<string, string> CategoryDomains { get; init; } = new Dictionary<string, string>();
}

public static class DnsFilterPolicy
{
    public static DnsFilterDecision Decide(string qname, DnsFilterConfig config) =>
        throw new NotImplementedException();

    public static DnsFilterConfig FromStore(LocalRuleStore store, string? apiBase) =>
        throw new NotImplementedException();

    internal static string Normalize(string raw) =>
        throw new NotImplementedException();
}
