using System.Globalization;

namespace FamilyShield.Agent.Services;

internal enum DnsAction { Forward, Sink, NxDomain, Rewrite }

/// <summary>
/// What the resolver does with one name. <see cref="Target"/> is set for a rewrite only, <see cref="HelplineId"/> for a
/// helpline only. <see cref="Reason"/> is coarse on purpose: it never holds the name the child asked for.
/// </summary>
internal readonly record struct DnsDecision(
    DnsAction Action, string? Target = null, string Reason = "", string? HelplineId = null)
{
    public static readonly DnsDecision Forward = new(DnsAction.Forward);
}

/// <summary>
/// The family's web filter as one immutable table, read for every DNS question without touching the database (#624,
/// ADR-0083). The order is the one Android uses (<c>DnsFilterPolicy.kt</c>), highest first:
///  1. a helpline, always open (#1811);
///  2. the internet pause: nothing resolves except OSRA's own server;
///  3. a site the parent allows, and its subdomains;
///  4. a blocked site or a site in a blocked category;
///  5. the enforcement hosts themselves, so that a rewrite cannot loop;
///  6. SafeSearch and YouTube Restricted Mode, by answering with the engine's own enforcement host;
///  7. everything else goes to the network's own resolver.
/// </summary>
internal sealed class DnsFilterTable
{
    private const string GoogleSafe = "forcesafesearch.google.com";
    private const string BingSafe = "strict.bing.com";
    private const string DuckDuckGoSafe = "safe.duckduckgo.com";
    private const string YouTubeStrict = "restrict.youtube.com";
    private const string YouTubeModerate = "restrictmoderate.youtube.com";

    /// <summary>Firefox asks for this name; "does not exist" tells it to keep its own encrypted DNS off.</summary>
    private const string FirefoxCanary = "use-application-dns.net";

    private static readonly HashSet<string> YouTubeHosts = new(StringComparer.Ordinal)
    {
        "www.youtube.com", "m.youtube.com", "youtubei.googleapis.com", "youtube.googleapis.com", "www.youtube-nocookie.com",
    };
    private static readonly HashSet<string> BingHosts = new(StringComparer.Ordinal) { "www.bing.com", "bing.com" };
    private static readonly HashSet<string> DuckDuckGoHosts = new(StringComparer.Ordinal)
    {
        "duckduckgo.com", "www.duckduckgo.com", "start.duckduckgo.com",
    };
    private static readonly HashSet<string> EnforcementHosts = new(StringComparer.Ordinal)
    {
        GoogleSafe, BingSafe, DuckDuckGoSafe, YouTubeStrict, YouTubeModerate,
    };

    private readonly Dictionary<string, string> _helplines = new(StringComparer.Ordinal);
    private readonly Dictionary<string, string> _allowed = new(StringComparer.Ordinal);
    private readonly Dictionary<string, string> _blocked = new(StringComparer.Ordinal);
    private readonly Dictionary<string, string> _categories = new(StringComparer.Ordinal);
    private readonly string _apiHost;

    /// <summary>A table that filters nothing.</summary>
    public static readonly DnsFilterTable Open = new();

    public DnsFilterTable(
        bool paused = false,
        bool safeSearch = false,
        string? youtubeMode = null,
        IEnumerable<string>? allowed = null,
        IEnumerable<string>? blocked = null,
        IEnumerable<KeyValuePair<string, string>>? categoryDomains = null,
        IEnumerable<KeyValuePair<string, string>>? helplines = null,
        string? apiHost = null)
    {
        Paused = paused;
        SafeSearch = safeSearch;
        // The same default as before: SafeSearch without a YouTube choice means strict.
        YouTubeMode = (youtubeMode ?? (safeSearch ? "strict" : "off")).Trim().ToLowerInvariant();
        _apiHost = Normalize(apiHost);
        foreach (var name in allowed ?? []) Add(_allowed, name, "allowed");
        foreach (var name in blocked ?? []) Add(_blocked, name, "blocked_domain");
        foreach (var (name, category) in categoryDomains ?? []) Add(_categories, name, category.Trim().ToLowerInvariant());
        foreach (var (name, service) in helplines ?? []) Add(_helplines, name, service);
        Fingerprint = string.Join('|', paused, safeSearch, YouTubeMode,
            Mix(_allowed), Mix(_blocked), Mix(_categories), Mix(_helplines));
    }

    public bool Paused { get; }

    public bool SafeSearch { get; }

    /// <summary>
    /// Names that say nothing about the child: OSRA's own, the enforcement hosts and the connectivity checks. The same
    /// list as the server's <c>EXCLUDED_SITE_HOSTS</c> and Android's <c>SiteVisitGate</c>. They are never reported.
    /// </summary>
    internal static bool IsExcludedFromReports(string name) =>
        name.Length == 0 || name == "osratech.com" || name.EndsWith(".osratech.com", StringComparison.Ordinal)
        || EnforcementHosts.Contains(name) || SystemHosts.Contains(name);

    private static readonly HashSet<string> SystemHosts = new(StringComparer.Ordinal)
    {
        "connectivitycheck.gstatic.com", "connectivitycheck.android.com", "clients3.google.com", "time.android.com",
        "time.google.com", "android.clients.google.com",
    };

    /// <summary>"strict", "moderate", or anything else for off.</summary>
    public string YouTubeMode { get; }

    /// <summary>Changes when an answer could change. Windows' saved answers are dropped only then.</summary>
    public string Fingerprint { get; }

    public bool IsOsraServer(string? question) => _apiHost.Length > 0 && Normalize(question) == _apiHost;

    public DnsDecision Decide(string? question)
    {
        var name = Normalize(question);
        if (name.Length == 0) return DnsDecision.Forward;
        if (name == FirefoxCanary) return new DnsDecision(DnsAction.NxDomain, Reason: "canary");
        if (name == _apiHost) return DnsDecision.Forward;
        // Before the helplines: their websites close during a pause too (Karim, 14 Dec, #617). Phone calls stay open.
        if (Paused) return new DnsDecision(DnsAction.NxDomain, Reason: "paused_internet");
        if (TryMatch(_helplines, name, out var service))
            return new DnsDecision(DnsAction.Forward, Reason: "helpline", HelplineId: service);
        if (TryMatch(_allowed, name, out _)) return DnsDecision.Forward;
        if (TryMatch(_blocked, name, out var why)) return new DnsDecision(DnsAction.Sink, Reason: why);
        if (TryMatch(_categories, name, out var category))
            return new DnsDecision(DnsAction.Sink, Reason: $"category:{category}");
        // After the block, so a blocked youtube.com also closes restrict.youtube.com (#825).
        if (EnforcementHosts.Contains(name)) return DnsDecision.Forward;
        if (SafeSearch)
        {
            if (IsGoogleSearchHost(name)) return Rewrite(GoogleSafe, "safesearch");
            if (BingHosts.Contains(name)) return Rewrite(BingSafe, "safesearch");
            if (DuckDuckGoHosts.Contains(name)) return Rewrite(DuckDuckGoSafe, "safesearch");
        }
        if (YouTubeHosts.Contains(name))
        {
            if (YouTubeMode == "strict") return Rewrite(YouTubeStrict, "youtube_strict");
            if (YouTubeMode == "moderate") return Rewrite(YouTubeModerate, "youtube_moderate");
        }
        return DnsDecision.Forward;
    }

    /// <summary><c>google.com</c>, <c>www.google.co.uk</c>, but not <c>mail.google.com</c>.</summary>
    internal static bool IsGoogleSearchHost(string name)
    {
        var host = name.StartsWith("www.", StringComparison.Ordinal) ? name[4..] : name;
        if (!host.StartsWith("google.", StringComparison.Ordinal)) return false;
        var labels = host["google.".Length..].Split('.');
        return labels.Length is 1 or 2 && labels.All(l => l.Length is 2 or 3 && l.All(char.IsAsciiLetterLower));
    }

    /// <summary>Lower case, no trailing dot, no "*.", and the xn-- form that a DNS question carries.</summary>
    internal static string Normalize(string? raw)
    {
        var name = HelplinePolicy.NormalizeDomain(raw);
        if (name.Length == 0 || name.All(char.IsAscii)) return name;
        try
        {
            return new IdnMapping().GetAscii(name).ToLowerInvariant();
        }
        catch (ArgumentException)
        {
            return name;
        }
    }

    private static DnsDecision Rewrite(string target, string reason) => new(DnsAction.Rewrite, target, reason);

    private static void Add(Dictionary<string, string> map, string raw, string value)
    {
        var name = Normalize(raw);
        if (name.Length > 0) map.TryAdd(name, value);
    }

    /// <summary>Whole labels only: <c>bad.example</c> covers <c>www.bad.example</c>, not <c>notbad.example</c>.</summary>
    private static bool TryMatch(Dictionary<string, string> map, string name, out string value)
    {
        while (true)
        {
            if (map.TryGetValue(name, out value!)) return true;
            var dot = name.IndexOf('.');
            if (dot < 0) return false;
            name = name[(dot + 1)..];
        }
    }

    private static string Mix(Dictionary<string, string> map)
    {
        // Without an order, because the rows come from a set.
        long sum = 0;
        foreach (var (key, value) in map) sum = unchecked(sum + ((long)key.GetHashCode() * 31 + value.GetHashCode()) * 0x9E3779B1L);
        return $"{map.Count}:{sum}";
    }
}
