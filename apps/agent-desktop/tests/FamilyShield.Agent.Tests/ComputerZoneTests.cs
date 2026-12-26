using System.Net;
using System.Text;
using System.Text.Json;
using FamilyShield.Agent.Services;
using Microsoft.Data.Sqlite;
using Microsoft.Extensions.Logging;
using Microsoft.Extensions.Logging.Abstractions;
using Xunit;

namespace FamilyShield.Agent.Tests;

/// <summary>#1133: bedtime and the minutes of a day go by the time zone of the pairing.</summary>
public sealed class ComputerZoneTests : IDisposable
{
    private readonly string _dir = Path.Combine(Path.GetTempPath(), "osra-computer-zone", Guid.NewGuid().ToString("N"));

    public ComputerZoneTests() => Directory.CreateDirectory(_dir);

    private string DbPath => Path.Combine(_dir, "agent.db");

    // One that is never the zone of the machine that runs this.
    private static string Other => TimeZoneInfo.Local.Id == "Tokyo Standard Time" ? "Arabian Standard Time" : "Tokyo Standard Time";

    private LocalRuleStore Store(Func<DateTime>? clock = null) =>
        new(NullLogger<LocalRuleStore>.Instance, DbPath, Path.Combine(_dir, "status.json"), clock);

    // Mutants: ask Windows at each start; write the zone again at each start.
    [Fact]
    public void AnotherZoneInWindowsChangesNothing()
    {
        using (var first = Store()) Assert.Equal(TimeZoneInfo.Local.Id, first.Zone.Id);
        Assert.Equal(TimeZoneInfo.Local.Id, Kept());
        Keep(Other); // as if Windows had been in this zone at the pairing
        for (var start = 0; start < 2; start++)
        {
            using var store = Store();
            Assert.Equal(Other, store.Zone.Id);
        }
        Assert.Equal(Other, Kept());
    }

    // Mutant: let one of the places ask Windows' own clock.
    [Fact]
    public void BedtimeAndTheDayGoByTheKeptZone()
    {
        using (Store()) { }
        Keep("Tokyo Standard Time");
        // 21:30 on the 16th in Tokyo.
        var now = new DateTime(2026, 7, 16, 12, 30, 0, DateTimeKind.Utc);
        using var store = Store(() => now);
        Assert.Equal(new DateTime(2026, 7, 16, 21, 30, 0), store.LocalNow);
        store.Sync(new RuleSetDto { ScreenTime = new ScreenTimeRuleDto { BedtimeStart = "21:00", BedtimeEnd = "07:00" } });
        Assert.Equal(PageDue.bedtime, DuePage.At(store, store.LocalNow));

        var accumulator = new ForegroundActivityAccumulator(store);
        for (var i = 0; i <= 12; i++) accumulator.AddSample(1, "demo", now.AddSeconds(i * 5));
        Assert.Equal(1, store.MinutesUsedToday());
        now = now.AddHours(3); // half past midnight in Tokyo
        Assert.Equal(0, store.MinutesUsedToday());
    }

    // Mutant: keep the hours instead of the name.
    [Fact]
    public void SummerTimeStillComesByItself()
    {
        using (Store()) { }
        Keep("Romance Standard Time");
        var now = new DateTime(2026, 1, 15, 12, 0, 0, DateTimeKind.Utc);
        using var store = Store(() => now);
        Assert.Equal(13, store.LocalNow.Hour);
        now = new DateTime(2026, 7, 15, 12, 0, 0, DateTimeKind.Utc);
        Assert.Equal(14, store.LocalNow.Hour);
    }

    // Mutants: keep the zone of the family before; take a new one when it is the same pairing.
    [Fact]
    public void OnlyANewPairingTakesTheZoneOfThatMoment()
    {
        using (var first = Store()) first.CommitEnrollmentBoundary("family-one", hasFractionalCarry: false);
        Keep(Other);
        using (var store = Store())
        {
            store.CommitEnrollmentBoundary("family-one", hasFractionalCarry: false);
            Assert.Equal(Other, store.Zone.Id);
            store.CommitEnrollmentBoundary("family-two", hasFractionalCarry: false);
            Assert.Equal(TimeZoneInfo.Local.Id, store.Zone.Id);
        }
        Assert.Equal(TimeZoneInfo.Local.Id, Kept());
    }

    // Mutant: a new pairing inherits what a parent of the earlier one has answered.
    [Fact]
    public void ANewPairingDoesNotInheritAParentsEarlierAnswer()
    {
        using var store = Store();
        store.CommitEnrollmentBoundary("family-one", hasFractionalCarry: false);
        store.FollowZone("Asia/Tokyo");
        Assert.Equal("Tokyo Standard Time", store.Zone.Id);
        store.WindowsZone = () => TimeZoneInfo.FindSystemTimeZoneById("Romance Standard Time");
        store.CommitEnrollmentBoundary("family-two", hasFractionalCarry: false);
        Assert.Equal("Romance Standard Time", store.Zone.Id);
        Assert.Equal("Romance Standard Time", Kept());
    }

    // The server forgets the zone when protection ends. Mutants: keep the old one when it starts again; report it
    // meanwhile, so the parents are asked at once; take a new one with every set of rules.
    [Fact]
    public void AfterProtectionHasEndedItStartsAgainWithTheZoneOfThatMoment()
    {
        using var store = Store();
        store.FollowZone("Asia/Tokyo");
        store.WindowsZone = () => TimeZoneInfo.FindSystemTimeZoneById("Romance Standard Time");
        store.Sync(new RuleSetDto());
        Assert.Equal("Tokyo Standard Time", store.Zone.Id);
        Assert.NotNull(store.ZoneReport());

        store.EndProtection();
        Assert.Null(store.ZoneReport());
        store.Sync(new RuleSetDto());
        Assert.Equal("Romance Standard Time", store.Zone.Id);
        Assert.Equal("Romance Standard Time", Kept());
        Assert.Equal(new ComputerZoneDto("Europe/Paris", "Europe/Paris"), store.ZoneReport());
    }

    // The server's `TODAYS_NAME`. Windows itself may know only the older name. Mutant: drop an
    // answer whose name this Windows doesn't list.
    [Theory]
    [InlineData("Asia/Kolkata", "India Standard Time")]
    [InlineData("Asia/Kathmandu", "Nepal Standard Time")]
    [InlineData("Asia/Yangon", "Myanmar Standard Time")]
    [InlineData("Asia/Ho_Chi_Minh", "SE Asia Standard Time")]
    [InlineData("Europe/Kyiv", "FLE Standard Time")]
    [InlineData("America/Argentina/Buenos_Aires", "Argentina Standard Time")]
    public void AnAnswerWithTodaysNameOfAZoneArrives(string name, string windows)
    {
        using var store = Store();
        store.FollowZone(name);
        Assert.Equal(windows, store.Zone.Id);
    }

    // Mutant: a line in the log each minute.
    [Fact]
    public void AnAnswerThatWindowsDoesNotKnowIsLoggedOnce()
    {
        var log = new Lines();
        using var store = new LocalRuleStore(log, DbPath, Path.Combine(_dir, "status.json"));
        foreach (var name in new[] { "Mars/Base", "Mars/Base", "Mars/Base", "Mars/Other", "Mars/Other" }) store.FollowZone(name);
        Assert.Equal(2, log.Said.Count(line => line.Contains("Mars/")));
    }

    // Mutants: write Windows' zone over a name that it does not know at this moment; ask the parents meanwhile; go on with the
    // zone that Windows had at the start.
    [Fact]
    public void AnUnknownNameStays()
    {
        using (Store()) { }
        Keep("No Such Time");
        var log = new Lines();
        using (var store = new LocalRuleStore(log, DbPath, Path.Combine(_dir, "status.json")))
        {
            Assert.Equal(TimeZoneInfo.Local.Id, store.Zone.Id);
            Assert.Null(store.ZoneReport());
            store.WindowsZone = () => TimeZoneInfo.FindSystemTimeZoneById(Other);
            Assert.Equal(Other, store.Zone.Id);
            Assert.Null(store.ZoneReport());
        }
        Assert.Contains(log.Said, line => line.Contains("No Such Time"));
        Assert.Equal("No Such Time", Kept());
        // A name that Windows knows again counts again.
        Keep(Other);
        using var known = Store();
        Assert.Equal(Other, known.Zone.Id);
    }

    // Mutants: follow Windows as soon as it says another zone; report the kept zone twice.
    [Fact]
    public async Task TheCheckInSaysBothZonesAndChangesNothing()
    {
        using (Store()) { }
        Keep("Arabian Standard Time");
        using var store = Store();
        store.WindowsZone = () => TimeZoneInfo.FindSystemTimeZoneById("Tokyo Standard Time");
        var api = new FakeApi();
        var uploader = new TelemetryUploader(NullLogger<TelemetryUploader>.Instance, store, api, new AgentConfig { DeviceId = "device-1" });
        await uploader.UploadOnce(CancellationToken.None);
        Assert.Equal(new ComputerZoneDto("Asia/Tokyo", "Asia/Dubai"), api.Batch!.ComputerZone);
        Assert.Contains("\"computerZone\":{\"now\":\"Asia/Tokyo\",\"follows\":\"Asia/Dubai\"}", JsonSerializer.Serialize(api.Batch));
        Assert.Equal("Arabian Standard Time", store.Zone.Id);
        Assert.Equal("Arabian Standard Time", Kept());
    }

    // Mutants: keep the answer only until the next start; take a missing or unknown name for an answer.
    [Fact]
    public async Task AParentsAnswerComesWithTheRulesAndStays()
    {
        using (Store()) { }
        Keep("Arabian Standard Time");
        var now = new DateTime(2026, 7, 16, 12, 30, 0, DateTimeKind.Utc);
        var server = new RulesServer();
        var config = new AgentConfig { ApiBase = "http://127.0.0.1", ChildId = "child-1", DeviceId = "device-1", DeviceJwt = "synthetic" };
        var api = new ApiClient(new HttpClient(server) { BaseAddress = new Uri("http://127.0.0.1") }, config);
        using (var store = Store(() => now))
        {
            var sync = new RuleSyncService(NullLogger<RuleSyncService>.Instance, store, api, config) { VpnInterfacesReader = () => [] };
            foreach (var (answer, zone) in new (string?, string)[]
            {
                (null, "Arabian Standard Time"),
                ("Mars/Base", "Arabian Standard Time"),
                ("Asia/Tokyo", "Tokyo Standard Time"),
                (null, "Tokyo Standard Time"),
            })
            {
                server.Rules = answer is null ? "{}" : $"{{\"computerTimeZone\":\"{answer}\"}}";
                await sync.Tick(CancellationToken.None);
                Assert.Equal(zone, store.Zone.Id);
            }
            Assert.Equal(21, store.LocalNow.Hour);
        }
        using var later = Store(() => now);
        Assert.Equal("Tokyo Standard Time", later.Zone.Id);
        // The last answer counts, also when it is the old zone again.
        later.FollowZone("Asia/Dubai");
        Assert.Equal("Arabian Standard Time", Kept());
    }

    private sealed class Lines : ILogger<LocalRuleStore>
    {
        public List<string> Said { get; } = [];
        public IDisposable? BeginScope<TState>(TState state) where TState : notnull => null;
        public bool IsEnabled(LogLevel logLevel) => true;
        public void Log<TState>(LogLevel logLevel, EventId eventId, TState state, Exception? exception, Func<TState, Exception?, string> formatter) =>
            Said.Add(formatter(state, exception));
    }

    private sealed class FakeApi() : ApiClient(new HttpClient(), new AgentConfig())
    {
        public TelemetryBatchDto? Batch { get; private set; }

        internal override Task<bool> PostTelemetry(string deviceId, TelemetryBatchDto payload, CancellationToken ct = default)
        {
            Batch = payload;
            return Task.FromResult(true);
        }

        internal override Task<bool> PostActivityEvents(string deviceId, ActivityEventBatchDto batch, CancellationToken ct = default) =>
            Task.FromResult(true);
    }

    private sealed class RulesServer : HttpMessageHandler
    {
        public string Rules { get; set; } = "{}";

        protected override Task<HttpResponseMessage> SendAsync(HttpRequestMessage request, CancellationToken cancellationToken)
        {
            var rules = request.RequestUri!.AbsolutePath.StartsWith("/v1/rules/", StringComparison.Ordinal);
            return Task.FromResult(new HttpResponseMessage(rules ? HttpStatusCode.OK : HttpStatusCode.NotFound)
            {
                Content = new StringContent(rules ? Rules : "", Encoding.UTF8, "application/json"),
            });
        }
    }

    private void Keep(string name) => Ask("UPDATE agent_state SET value = $v WHERE key = 'time_zone'", name);

    private string? Kept() => Ask("SELECT value FROM agent_state WHERE key = 'time_zone'", null);

    private string? Ask(string sql, string? value)
    {
        using var db = new SqliteConnection($"Data Source={DbPath};Pooling=False");
        db.Open();
        using var command = db.CreateCommand();
        command.CommandText = sql;
        if (value is not null) command.Parameters.AddWithValue("$v", value);
        return command.ExecuteScalar() as string;
    }

    public void Dispose()
    {
        SqliteConnection.ClearAllPools();
        try { Directory.Delete(_dir, recursive: true); } catch (Exception) { }
    }
}
