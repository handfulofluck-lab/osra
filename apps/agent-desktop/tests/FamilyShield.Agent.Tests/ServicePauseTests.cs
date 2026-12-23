using FamilyShield.Agent.Services;
using Microsoft.Extensions.Logging.Abstractions;
using Xunit;

namespace FamilyShield.Agent.Tests;

/// <summary>
/// #2024: the computer stops and starts with the family's plan. Not covered: that a real computer unlocks or sends an
/// SOS during a pause; those are rows on a computer.
/// Mutants: accept a late "paused"; ignore "running" with a lower version; read a missing field as "running"; keep
/// blocking, logging or counting in a pause; forget it at a restart; keep it, or an internet pause, for another family.
/// </summary>
public sealed class ServicePauseTests : IDisposable
{
    private readonly string _dir = Path.Combine(Path.GetTempPath(), "familyshield-tests", Guid.NewGuid().ToString("N"));

    private LocalRuleStore Open() =>
        new(NullLogger<LocalRuleStore>.Instance, Path.Combine(_dir, "agent.db"), Path.Combine(_dir, "status.json"));

    /// <summary>The family's own rules. A paused answer has none, so these show that the pause itself holds.</summary>
    private static RuleSetDto Rules(string? service = null, int? version = null) => new()
    {
        Service = service,
        ServiceVersion = version,
        WebFilter = new WebFilterRuleDto { BlockedDomains = ["bad.example"] },
    };

    private static RuleSetDto Empty(int version) => new() { Service = "paused", ServiceVersion = version, WebFilter = new WebFilterRuleDto() };

    [Fact]
    public void AnswersCountByTheirVersion()
    {
        using var store = Open();
        Assert.True(store.Sync(Rules()));
        Assert.False(store.ServicePaused);
        Assert.True(store.Sync(Empty(1)));
        Assert.True(store.ServicePaused);
        Assert.True(store.Sync(Rules()));
        Assert.True(store.Sync(Rules("something_new", 9)));
        Assert.True(store.ServicePaused);
        Assert.True(store.Sync(Rules("running", 2)));
        Assert.False(store.ServicePaused);
    }

    [Fact]
    public void ALatePausedAnswerIsThrownAwayWithItsEmptyRules()
    {
        using var store = Open();
        store.Sync(Rules("running", 6));
        Assert.False(store.Sync(Empty(5)));
        Assert.False(store.Sync(Empty(6)));
        Assert.False(store.Sync(new RuleSetDto { Service = "paused" }));
        Assert.False(store.ServicePaused);
        Assert.True(store.ShouldBlock("bad.example", "http://bad.example/"));
    }

    [Fact]
    public void ALateRunningAnswerDoesNotHideThePauseForGood()
    {
        using var store = Open();
        store.Sync(Empty(5));
        store.Sync(Rules("running", 4));
        Assert.False(store.ServicePaused);
        store.Sync(Empty(5));
        Assert.True(store.ServicePaused);
    }

    [Fact]
    public void NothingIsBlockedLoggedOrCountedDuringAPause()
    {
        using var store = Open();
        store.SyncBlocklists(new BlocklistPackDto { Helplines = [new HelplineEntryDto { Id = "help", Domains = ["help.example"] }] });
        void Use()
        {
            store.LogUrl("a.example", "http://a.example/", null, false);
            store.AddAppMinutes("minecraft", 5);
        }

        store.Sync(Rules("paused", 1));
        Use();
        Assert.False(store.ShouldBlock("bad.example", "http://bad.example/"));
        Assert.Null(store.MatchHelpline("help.example", null));
        Assert.Empty(store.GetUnuploadedTelemetry().Urls);
        Assert.Equal(0, store.MinutesUsedToday());

        store.Sync(Rules("running", 2));
        Use();
        Assert.True(store.ShouldBlock("bad.example", "http://bad.example/"));
        Assert.NotNull(store.MatchHelpline("help.example", null));
        Assert.Single(store.GetUnuploadedTelemetry().Urls);
        Assert.Equal(5, store.MinutesUsedToday());
    }

    [Fact]
    public void AnInternetPauseEndsWithTheServiceAndDoesNotComeBack()
    {
        using (var store = Open())
        {
            store.SetPaused(true);
            store.Sync(Empty(1));
            Assert.False(store.Paused);
            Assert.False(AgentStatus.Read(Path.Combine(_dir, "status.json"))!.Paused);
        }
        using var again = Open();
        Assert.False(again.Paused);
    }

    [Fact]
    public void ARestartKeepsThePauseAndItsVersion()
    {
        using (var store = Open()) store.Sync(Empty(7));
        using (var again = Open())
        {
            Assert.True(again.ServicePaused);
            again.Sync(Rules("running", 8));
        }
        using var third = Open();
        Assert.False(third.ServicePaused);
        Assert.False(third.Sync(Empty(8)));
    }

    [Fact]
    public void AnotherFamilyStartsWithoutThePause()
    {
        using (var store = Open())
        {
            store.Sync(Empty(7));
            Assert.Equal(EnrollmentBoundaryKind.FreshClaim, store.CommitEnrollmentBoundary("fresh", hasFractionalCarry: false).Kind);
            Assert.False(store.ServicePaused);
        }
        using var again = Open();
        Assert.False(again.ServicePaused);
        Assert.True(again.Sync(Empty(1)));
    }

    [Fact]
    public void SosAsksNothingAboutThePause()
    {
        var dir = new DirectoryInfo(AppContext.BaseDirectory);
        while (dir is not null && !File.Exists(Path.Combine(dir.FullName, "Services", "SosHotkey.cs"))) dir = dir.Parent;
        Assert.NotNull(dir);
        foreach (var file in new[] { "SosHotkey.cs", "TrayServerWorker.cs", "ApiClient.cs" })
            Assert.DoesNotContain("ServicePaused", File.ReadAllText(Path.Combine(dir!.FullName, "Services", file)));
    }

    public void Dispose()
    {
        try
        {
            Directory.Delete(_dir, recursive: true);
        }
        catch (Exception)
        {
            // temp cleanup is best-effort
        }
    }
}
