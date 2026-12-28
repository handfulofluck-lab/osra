namespace FamilyShield.Agent.Services;

/// <summary>
/// The computer-wide settings that keep a browser on the computer's own DNS and, while the parent has them on, force
/// SafeSearch and YouTube Restricted Mode (#624, ADR-0083). Earlier values are saved in HKLM first and put back later.
/// A value that somebody changed since is theirs and stays.
/// </summary>
internal sealed class BrowserPolicies(IMachineRegistry registry, ILogger log)
{
    internal const string JournalPath = @"HKLM\SOFTWARE\OSRA\WebFilter\Policies";
    internal const string Chrome = @"HKLM\SOFTWARE\Policies\Google\Chrome";
    internal const string Edge = @"HKLM\SOFTWARE\Policies\Microsoft\Edge";
    internal const string FirefoxDns = @"HKLM\SOFTWARE\Policies\Mozilla\Firefox\DNSOverHTTPS";
    internal const string WindowsDns = @"HKLM\SOFTWARE\Policies\Microsoft\Windows NT\DNSClient";

    private sealed record Policy(string Path, string Name, object Value);

    private static IEnumerable<Policy> Wanted(DnsFilterTable table)
    {
        yield return new Policy(Chrome, "DnsOverHttpsMode", "off");
        yield return new Policy(Edge, "DnsOverHttpsMode", "off");
        yield return new Policy(FirefoxDns, "Enabled", 0);
        yield return new Policy(FirefoxDns, "Locked", 1);
        yield return new Policy(WindowsDns, "DoHPolicy", 1); // 1: Windows itself does not use encrypted DNS
        if (table.SafeSearch)
        {
            yield return new Policy(Chrome, "ForceGoogleSafeSearch", 1);
            yield return new Policy(Edge, "ForceGoogleSafeSearch", 1);
            yield return new Policy(Edge, "ForceBingSafeSearch", 2);
        }
        if (table.YouTubeMode is "strict" or "moderate")
        {
            var level = table.YouTubeMode == "strict" ? 2 : 1;
            yield return new Policy(Chrome, "ForceYouTubeRestrict", level);
            yield return new Policy(Edge, "ForceYouTubeRestrict", level);
        }
    }

    /// <summary>True when a value that was ours had been changed or removed by somebody else.</summary>
    public bool Apply(DnsFilterTable table)
    {
        var tampered = false;
        var wanted = Wanted(table).ToDictionary(p => JournalName(p.Path, p.Name));
        foreach (var (key, policy) in wanted)
        {
            var current = registry.Get(policy.Path, policy.Name);
            var (known, earlier, written) = Saved(key);
            // A stricter level that was there before us stays: this filter never loosens anything.
            var value = earlier is int was && policy.Value is int level && IsLevel(policy.Name) ? Math.Max(was, level) : policy.Value;
            if (!known && current is int now && policy.Value is int ours && IsLevel(policy.Name)) value = Math.Max(now, ours);
            if (known && !Equals(current, written))
            {
                tampered = true;
                earlier = current;
            }
            if (!known) earlier = current;
            if (!known || !Equals(value, written) || !Equals(current, written))
                registry.Set(JournalPath, key, $"{Encode(earlier)}\n{Encode(value)}");
            if (!Equals(current, value)) registry.Set(policy.Path, policy.Name, value);
        }
        foreach (var key in registry.Names(JournalPath))
            if (!wanted.ContainsKey(key)) RestoreOne(key);
        return tampered;
    }

    public void Restore()
    {
        foreach (var key in registry.Names(JournalPath)) RestoreOne(key);
    }

    private void RestoreOne(string key)
    {
        try
        {
            if (key.Split('|') is [var path, var name])
            {
                var (known, earlier, written) = Saved(key);
                if (known && Equals(registry.Get(path, name), written))
                {
                    if (earlier is null) registry.Delete(path, name);
                    else registry.Set(path, name, earlier);
                }
                // Our own empty keys, up to but not including the shared Policies key.
                for (var p = path; p.Count(c => c == '\\') > 2; p = p[..p.LastIndexOf('\\')]) registry.DeleteKeyIfEmpty(p);
            }
            registry.Delete(JournalPath, key);
        }
        catch (Exception ex)
        {
            log.LogError("A browser setting could not be put back: {Error}", ex.Message);
        }
    }

    private static bool IsLevel(string name) => name is "ForceYouTubeRestrict" or "ForceBingSafeSearch";

    private static string JournalName(string path, string name) => $"{path}|{name}";

    private (bool Known, object? Earlier, object? Written) Saved(string key) =>
        (registry.Get(JournalPath, key) as string)?.Split('\n') is [var earlier, var written]
            ? (true, Decode(earlier), Decode(written))
            : (false, null, null);

    private static string Encode(object? value) => value switch
    {
        null => "-",
        int number => $"d{number}",
        _ => $"s{value}",
    };

    private static object? Decode(string text) => text[0] switch
    {
        'd' => int.Parse(text[1..], System.Globalization.CultureInfo.InvariantCulture),
        's' => text[1..],
        _ => null,
    };
}
