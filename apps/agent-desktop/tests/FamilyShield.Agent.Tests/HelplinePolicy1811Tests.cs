using System.Text.Json;
using FamilyShield.Agent.Services;
using Microsoft.Extensions.Logging.Abstractions;
using Xunit;

namespace FamilyShield.Agent.Tests;

/// <summary>
/// #1811: Regression tests for Windows alert-only helplines.
/// Mutants:
/// - Remove the `MatchHelpline` Precedence-0 check from `LocalRuleStore.ShouldBlock` → `HelplineIsNeverBlockedEvenWhenInBlockedDomains` fails.
/// - Insert helplines into `blocklist_domains` during `SyncBlocklists` → `SyncBlocklistsKeepsHelplinesSeparateFromBlockedDomains` fails.
/// </summary>
public sealed class HelplinePolicy1811Tests : IDisposable
{
    private readonly string _tempDir = Path.Combine(Path.GetTempPath(), $"osra-1811-{Guid.NewGuid():N}");

    public HelplinePolicy1811Tests() => Directory.CreateDirectory(_tempDir);

    public void Dispose()
    {
        try { Directory.Delete(_tempDir, recursive: true); } catch { }
    }

    [Fact]
    public void SyncBlocklistsKeepsHelplinesSeparateAndNeverBlocksThem()
    {
        var dbPath = Path.Combine(_tempDir, "agent.db");
        var statusPath = Path.Combine(_tempDir, "status.json");
        using var store = new LocalRuleStore(NullLogger<LocalRuleStore>.Instance, dbPath, statusPath);

        store.Sync(new RuleSetDto
        {
            WebFilter = new WebFilterRuleDto
            {
                BlockedCategories = ["lgbt", "self_harm"],
                BlockedDomains = ["988lifeline.org", "childline.org.uk"],
            },
        });

        store.SyncBlocklists(new BlocklistPackDto
        {
            Version = 2,
            UpdatedAt = "2026-12-13T00:00:00.000Z",
            Categories =
            [
                new BlocklistCategoryDto
                {
                    Category = "lgbt",
                    Domains = ["thetrevorproject.org"],
                },
            ],
            Helplines =
            [
                new HelplineEntryDto
                {
                    Id = "988lifeline",
                    Name = "988 Suicide & Crisis Lifeline",
                    Topic = "crisis",
                    Domains = ["988lifeline.org"],
                },
                new HelplineEntryDto
                {
                    Id = "childline_uk",
                    Name = "Childline",
                    Topic = "abuse",
                    Domains = ["childline.org.uk"],
                },
                new HelplineEntryDto
                {
                    Id = "reddit_suicidewatch",
                    Name = "SuicideWatch (Reddit)",
                    Topic = "crisis",
                    Domains = [],
                    Paths = ["reddit.com/r/suicidewatch"],
                },
            ],
        });

        Assert.Equal("988lifeline", store.MatchHelpline("chat.988lifeline.org", "https://chat.988lifeline.org/help"));
        Assert.Equal("childline_uk", store.MatchHelpline("childline.org.uk", "https://childline.org.uk/get-support"));
        Assert.Equal("reddit_suicidewatch", store.MatchHelpline("www.reddit.com", "https://www.reddit.com/r/SuicideWatch/comments/123"));
        Assert.Null(store.MatchHelpline("www.reddit.com", "https://www.reddit.com/r/suicidewatch_other"));
        Assert.Null(store.MatchHelpline("not988lifeline.org", "https://not988lifeline.org/"));

        // Precedence 0: never blocked even when manually added to BlockedDomains.
        Assert.False(store.ShouldBlock("988lifeline.org", "https://988lifeline.org/"));
        Assert.False(store.ShouldBlock("www.childline.org.uk", "https://www.childline.org.uk/"));
        // LGBT category helpline from #1810 stays blocked when lgbt category is on.
        Assert.True(store.ShouldBlock("thetrevorproject.org", "https://thetrevorproject.org/"));
    }

    [Fact]
    public void DedupeKeyMatchesUtcDayContract()
    {
        var key = HelplinePolicy.DedupeKey("Childline_UK", new DateTime(2026, 12, 13, 21, 5, 0, DateTimeKind.Utc));
        Assert.Equal("helpline:childline_uk:2026-12-13", key);
    }

    // Mutant: remove `[JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingNull)]` from
    // `AlertDto.DedupeKey` → JSON contains `"dedupeKey":null` and fails the assertion.
    [Fact]
    public void AlertDtoOmitsNullDedupeKeyWhenSerializedWithWebDefaults()
    {
        var opts = new JsonSerializerOptions(JsonSerializerDefaults.Web);
        var withoutKey = new AlertDto
        {
            DeviceId = "dev-1",
            ChildId = "child-1",
            Severity = "warning",
            Category = "tamper",
            Title = "Proxy disabled",
            Body = "System proxy was disabled.",
        };

        var jsonWithoutKey = JsonSerializer.Serialize(withoutKey, opts);
        Assert.DoesNotContain("dedupeKey", jsonWithoutKey, StringComparison.OrdinalIgnoreCase);

        var withKey = new AlertDto
        {
            DeviceId = "dev-1",
            ChildId = "child-1",
            Severity = "warning",
            Category = "helpline_visit",
            Title = "Help or crisis service visited",
            Body = "A help or crisis service was visited.",
            DedupeKey = "helpline:childline_uk:2026-12-13",
        };

        var jsonWithKey = JsonSerializer.Serialize(withKey, opts);
        Assert.Contains("\"dedupeKey\":\"helpline:childline_uk:2026-12-13\"", jsonWithKey, StringComparison.Ordinal);
    }
}
