using FamilyShield.Agent.Services;
using Microsoft.Extensions.Logging.Abstractions;
using Xunit;

namespace FamilyShield.Agent.Tests;

public sealed class DnsFilterPolicyTests
{
    public static IEnumerable<object[]> SharedVectors()
    {
        var path = FindRepoFile("docs", "test-vectors", "dns-filter.tsv");
        foreach (var rawLine in File.ReadAllLines(path))
        {
            var line = rawLine.Trim();
            if (line.Length == 0 || line.StartsWith('#')) continue;
            var cols = line.Split('\t');
            Assert.Equal(12, cols.Length);
            yield return [cols[0], cols[1], cols[2], cols[3], cols[4], cols[5], cols[6], cols[7], cols[8], cols[9], cols[10], cols[11]];
        }
    }

    [Theory]
    [MemberData(nameof(SharedVectors))]
    public void SharedDnsFilterVectorsMatchAndroidSemantics(
        string caseId,
        string paused,
        string safeSearch,
        string youtubeMode,
        string apiHost,
        string allowed,
        string blocked,
        string categories,
        string qname,
        string expectedAction,
        string expectedTarget,
        string expectedReason)
    {
        var config = new DnsFilterConfig
        {
            PausedInternet = bool.Parse(paused),
            SafeSearch = bool.Parse(safeSearch),
            YoutubeMode = youtubeMode,
            ExemptApiHost = EmptyToNull(apiHost),
            AllowedDomains = ParseList(allowed),
            BlockedDomains = ParseList(blocked),
            CategoryDomains = ParseCategories(categories),
        };

        var decision = DnsFilterPolicy.Decide(EmptyToNull(qname) ?? "", config);

        Assert.Equal(Enum.Parse<DnsFilterAction>(expectedAction, ignoreCase: true), decision.Action);
        Assert.Equal(EmptyToNull(expectedTarget), decision.Target);
        Assert.Equal(EmptyToNull(expectedReason) ?? "", decision.Reason);
        Assert.False(string.IsNullOrWhiteSpace(caseId));
    }

    [Fact]
    public void FromStoreBuildsSnapshotIncludingPausedCategoriesAndApiHost()
    {
        var dir = Path.Combine(Path.GetTempPath(), "osra-dns-policy-store", Guid.NewGuid().ToString("N"));
        Directory.CreateDirectory(dir);
        var store = new LocalRuleStore(NullLogger<LocalRuleStore>.Instance,
            Path.Combine(dir, "agent.db"), Path.Combine(dir, "status.json"));
        try
        {
            store.Sync(new RuleSetDto
            {
                WebFilter = new WebFilterRuleDto
                {
                    AllowedDomains = ["school.edu"],
                    BlockedDomains = ["bad.example"],
                    BlockedCategories = ["gambling"],
                    SafeSearchEnforced = true,
                    YoutubeRestrictedMode = "strict",
                },
            });
            store.SetPaused(false);

            var config = DnsFilterPolicy.FromStore(store, "https://api.osratech.com");

            Assert.False(config.PausedInternet);
            Assert.True(config.SafeSearch);
            Assert.Equal("strict", config.YoutubeMode);
            Assert.Equal("api.osratech.com", config.ExemptApiHost);
            Assert.Equal(DnsFilterAction.Sink, DnsFilterPolicy.Decide("bet365.com", config).Action);
            Assert.Equal(DnsFilterAction.Rewrite, DnsFilterPolicy.Decide("www.youtube.com", config).Action);
            Assert.Equal(DnsFilterAction.Forward, DnsFilterPolicy.Decide("school.edu", config).Action);

            store.SetPaused(true);
            var pausedConfig = DnsFilterPolicy.FromStore(store, "https://api.osratech.com");
            Assert.Equal(DnsFilterAction.Sink, DnsFilterPolicy.Decide("school.edu", pausedConfig).Action);
            Assert.Equal(DnsFilterAction.Forward, DnsFilterPolicy.Decide("api.osratech.com", pausedConfig).Action);
        }
        finally
        {
            store.Dispose();
            try { Directory.Delete(dir, recursive: true); } catch (Exception) { }
        }
    }

    private static string? EmptyToNull(string value) => value == "<empty>" ? null : value;

    private static IReadOnlyList<string> ParseList(string value) =>
        value == "<empty>" ? [] : value.Split(',', StringSplitOptions.RemoveEmptyEntries | StringSplitOptions.TrimEntries);

    private static IReadOnlyDictionary<string, string> ParseCategories(string value)
    {
        var map = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase);
        if (value == "<empty>") return map;
        foreach (var pair in value.Split(',', StringSplitOptions.RemoveEmptyEntries | StringSplitOptions.TrimEntries))
        {
            var parts = pair.Split('=', 2);
            map[parts[0]] = parts[1];
        }
        return map;
    }

    private static string FindRepoFile(params string[] segments)
    {
        var dir = new DirectoryInfo(AppContext.BaseDirectory);
        while (dir is not null)
        {
            var candidate = Path.Combine([dir.FullName, .. segments]);
            if (File.Exists(candidate)) return candidate;
            dir = dir.Parent;
        }
        throw new FileNotFoundException($"Could not locate repo file: {Path.Combine(segments)}");
    }
}
