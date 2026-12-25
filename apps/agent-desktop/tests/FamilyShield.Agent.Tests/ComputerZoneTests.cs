using FamilyShield.Agent.Services;
using Microsoft.Data.Sqlite;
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

    // Mutant: write Windows' zone over a name that it does not know at this moment.
    [Fact]
    public void AnUnknownNameStays()
    {
        using (Store()) { }
        Keep("No Such Time");
        using (var store = Store()) Assert.Equal(TimeZoneInfo.Local.Id, store.Zone.Id);
        Assert.Equal("No Such Time", Kept());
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
