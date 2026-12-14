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

    private sealed class CapturingApiClient : ApiClient
    {
        public List<AlertDto> PostedAlerts { get; } = [];

        public CapturingApiClient(AgentConfig config)
            : base(new HttpClient { BaseAddress = new Uri("https://api.test.invalid") }, config)
        {
        }

        public override Task<bool> PostAlert(AlertDto alert, CancellationToken ct = default)
        {
            PostedAlerts.Add(alert);
            return Task.FromResult(true);
        }
    }

    // Mutants (#1811 / #617 7690918085):
    // - Check MatchHelpline before PauseGate → helpline returns AllowHelpline and posts alert while paused.
    // - Log helpline URL via _store.LogUrl during PauseGate → unuploaded telemetry contains helpline URL.
    [Fact]
    public async Task WebFilterProxyBlocksHelplinesDuringPauseInternetWithZeroAlertsAndZeroUrlLog()
    {
        var dbPath = Path.Combine(_tempDir, "proxy-paused-blocks-helplines.db");
        var statusPath = Path.Combine(_tempDir, "proxy-paused-status.json");
        using var store = new LocalRuleStore(NullLogger<LocalRuleStore>.Instance, dbPath, statusPath);
        store.SetPaused(true);
        store.SyncBlocklists(new BlocklistPackDto
        {
            Version = 2,
            UpdatedAt = "2026-12-13T00:00:00.000Z",
            Categories = [],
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
            ],
        });

        var config = new AgentConfig
        {
            ChildId = "child-1",
            DeviceId = "dev-1",
            DeviceJwt = "test-token",
        };
        var fakeApi = new CapturingApiClient(config);
        var proxy = new WebFilterProxy(NullLogger<WebFilterProxy>.Instance, store, fakeApi, config);
        var day1 = new DateTime(2026, 12, 14, 10, 0, 0, DateTimeKind.Utc);

        // 1. Helpline websites are BLOCKED during Pause Internet with 0 helpline alerts and 0 URL log.
        var (rCrisis, tCrisis) = proxy.EvaluateHelplineOrPause(
            "chat.988lifeline.org",
            "https://chat.988lifeline.org/private-room?session=secret",
            day1);
        await tCrisis;
        Assert.Equal(WebFilterProxy.HelplineOrPauseOutcome.BlockPaused, rCrisis);

        var (rAbuse, tAbuse) = proxy.EvaluateHelplineOrPause(
            "www.childline.org.uk",
            "https://www.childline.org.uk/get-support/counsellor",
            day1.AddMinutes(1));
        await tAbuse;
        Assert.Equal(WebFilterProxy.HelplineOrPauseOutcome.BlockPaused, rAbuse);
        Assert.Empty(fakeApi.PostedAlerts);
        Assert.Empty(store.GetUnuploadedTelemetry().Urls);

        // 2. Control: ordinary site during Pause Internet is also blocked and logged.
        var (rOrdinary, tOrdinary) = proxy.EvaluateHelplineOrPause(
            "example.com",
            "https://example.com/page",
            day1.AddMinutes(2));
        await tOrdinary;
        Assert.Equal(WebFilterProxy.HelplineOrPauseOutcome.BlockPaused, rOrdinary);
        Assert.Single(store.GetUnuploadedTelemetry().Urls);

        // 3. Once Pause Internet ends, helpline stays open and sends its deduped alert.
        store.SetPaused(false);
        var (rResumed, tResumed) = proxy.EvaluateHelplineOrPause(
            "988lifeline.org",
            "https://988lifeline.org/help",
            day1.AddMinutes(5));
        await tResumed;
        Assert.Equal(WebFilterProxy.HelplineOrPauseOutcome.AllowHelpline, rResumed);
        Assert.Single(fakeApi.PostedAlerts);
        Assert.Equal("helpline:988lifeline:2026-12-14", fakeApi.PostedAlerts[0].DedupeKey);
    }

    // Mutants (Kimi Code #1825 review 7664778870 #2):
    // - Log helpline URLs via _store.LogUrl → unuploaded telemetry contains helpline URL.
    // - Include host/url/path in helpline alert metadata → metadata privacy assertions fail.
    // - Omit per-service/UTC-day dedupe → duplicate visit posts 2 alerts instead of 1.
    [Fact]
    public async Task WebFilterProxyAllowsHelplinesWhenNotPausedWithoutUrlLogAndPostsDedupedPrivacySafeAlerts()
    {
        var dbPath = Path.Combine(_tempDir, "proxy-unpaused.db");
        var statusPath = Path.Combine(_tempDir, "proxy-status.json");
        using var store = new LocalRuleStore(NullLogger<LocalRuleStore>.Instance, dbPath, statusPath);
        store.SetPaused(false);
        store.Sync(new RuleSetDto
        {
            WebFilter = new WebFilterRuleDto
            {
                BlockedCategories = ["self_harm"],
                BlockedDomains = ["988lifeline.org", "childline.org.uk"],
            },
        });
        store.SyncBlocklists(new BlocklistPackDto
        {
            Version = 2,
            UpdatedAt = "2026-12-13T00:00:00.000Z",
            Categories = [],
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
            ],
        });

        var config = new AgentConfig
        {
            ChildId = "child-1",
            DeviceId = "dev-1",
            DeviceJwt = "test-token",
        };
        var fakeApi = new CapturingApiClient(config);
        var proxy = new WebFilterProxy(NullLogger<WebFilterProxy>.Instance, store, fakeApi, config);

        var day1 = new DateTime(2026, 12, 13, 14, 0, 0, DateTimeKind.Utc);
        var day2 = new DateTime(2026, 12, 14, 0, 5, 0, DateTimeKind.Utc);

        // 1. Helpline outside PauseGate: allowed even over blocked domains, zero URL log, 1 alert with serviceId only.
        var (r1, t1) = proxy.EvaluateHelplineOrPause(
            "chat.988lifeline.org",
            "https://chat.988lifeline.org/private-room?session=secret",
            day1);
        await t1;
        Assert.Equal(WebFilterProxy.HelplineOrPauseOutcome.AllowHelpline, r1);
        Assert.Empty(store.GetUnuploadedTelemetry().Urls);
        Assert.Single(fakeApi.PostedAlerts);

        // 2. Repeat same service on same UTC day: allowed, still 1 alert total.
        var (r2, t2) = proxy.EvaluateHelplineOrPause(
            "988lifeline.org",
            "https://988lifeline.org/chat",
            day1.AddMinutes(5));
        await t2;
        Assert.Equal(WebFilterProxy.HelplineOrPauseOutcome.AllowHelpline, r2);
        Assert.Single(fakeApi.PostedAlerts);

        // 3. Different service on same UTC day: allowed, raises a second distinct alert.
        var (r3, t3) = proxy.EvaluateHelplineOrPause(
            "www.childline.org.uk",
            "https://www.childline.org.uk/get-support/1-2-1-counsellor-chat",
            day1.AddMinutes(10));
        await t3;
        Assert.Equal(WebFilterProxy.HelplineOrPauseOutcome.AllowHelpline, r3);
        Assert.Equal(2, fakeApi.PostedAlerts.Count);

        // 4. First service on next UTC day: allowed, raises a fresh alert for day 2.
        var (r4, t4) = proxy.EvaluateHelplineOrPause(
            "988lifeline.org",
            "https://988lifeline.org/help",
            day2);
        await t4;
        Assert.Equal(WebFilterProxy.HelplineOrPauseOutcome.AllowHelpline, r4);
        Assert.Equal(3, fakeApi.PostedAlerts.Count);

        // Verify metadata on every posted helpline alert carries ONLY serviceId (zero host/url/path).
        Assert.Equal(
            new List<string?> { "helpline:988lifeline:2026-12-13", "helpline:childline_uk:2026-12-13", "helpline:988lifeline:2026-12-14" },
            fakeApi.PostedAlerts.Select(a => a.DedupeKey).ToList());
        foreach (var alert in fakeApi.PostedAlerts)
        {
            Assert.Equal("helpline_visit", alert.Category);
            Assert.Equal("warning", alert.Severity);
            Assert.NotNull(alert.Metadata);
            Assert.Equal(new[] { "serviceId" }, alert.Metadata!.Keys.ToArray());
            Assert.False(alert.Metadata.ContainsKey("host"));
            Assert.False(alert.Metadata.ContainsKey("url"));
            Assert.False(alert.Metadata.ContainsKey("path"));
            Assert.DoesNotContain("private-room", alert.Body, StringComparison.OrdinalIgnoreCase);
            Assert.DoesNotContain("counsellor", alert.Body, StringComparison.OrdinalIgnoreCase);
        }

        // Control: ordinary site when not paused continues to web filter.
        var (rContinue, tContinue) = proxy.EvaluateHelplineOrPause(
            "example.com",
            "https://example.com/page",
            day2);
        await tContinue;
        Assert.Equal(WebFilterProxy.HelplineOrPauseOutcome.ContinueToWebFilter, rContinue);
    }

    private sealed class HangingApiClient : ApiClient
    {
        public TaskCompletionSource<bool> Pending { get; } = new(TaskCreationOptions.RunContinuationsAsynchronously);
        public int Calls { get; private set; }

        public HangingApiClient(AgentConfig config)
            : base(new HttpClient { BaseAddress = new Uri("https://api.test.invalid") }, config)
        {
        }

        public override Task<bool> PostAlert(AlertDto alert, CancellationToken ct = default)
        {
            Calls += 1;
            return Pending.Task;
        }
    }

    // Mutant (Ahmed #1825 R3 review 7665186721): awaiting `_api.PostAlert` inside the proxy request
    // path blocks the helpline request indefinitely (up to HttpClient's 100 s timeout) on a hung API.
    [Fact]
    public void WebFilterProxyReturnsAllowHelplinePromptlyWhenPostAlertNeverCompletes()
    {
        var dbPath = Path.Combine(_tempDir, "proxy-hanging.db");
        var statusPath = Path.Combine(_tempDir, "proxy-hanging-status.json");
        using var store = new LocalRuleStore(NullLogger<LocalRuleStore>.Instance, dbPath, statusPath);
        store.SetPaused(false);
        store.SyncBlocklists(new BlocklistPackDto
        {
            Version = 2,
            UpdatedAt = "2026-12-13T00:00:00.000Z",
            Categories = [],
            Helplines =
            [
                new HelplineEntryDto
                {
                    Id = "988lifeline",
                    Name = "988 Suicide & Crisis Lifeline",
                    Topic = "crisis",
                    Domains = ["988lifeline.org"],
                },
            ],
        });

        var config = new AgentConfig
        {
            ChildId = "child-1",
            DeviceId = "dev-1",
            DeviceJwt = "test-token",
        };
        var hangingApi = new HangingApiClient(config);
        var proxy = new WebFilterProxy(NullLogger<WebFilterProxy>.Instance, store, hangingApi, config);

        var (outcome, alertTask) = proxy.EvaluateHelplineOrPause(
            "988lifeline.org",
            "https://988lifeline.org/help",
            new DateTime(2026, 12, 13, 15, 0, 0, DateTimeKind.Utc));

        Assert.Equal(WebFilterProxy.HelplineOrPauseOutcome.AllowHelpline, outcome);
        Assert.Equal(1, hangingApi.Calls);
        Assert.False(alertTask.IsCompleted);
        Assert.Empty(store.GetUnuploadedTelemetry().Urls);
    }
}
