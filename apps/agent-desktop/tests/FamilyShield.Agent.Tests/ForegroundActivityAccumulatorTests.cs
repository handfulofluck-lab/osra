using FamilyShield.Agent.Services;
using Microsoft.Extensions.Logging.Abstractions;
using Xunit;

namespace FamilyShield.Agent.Tests;

public sealed class ForegroundActivityAccumulatorTests : IDisposable
{
    private readonly string _dir;
    private readonly LocalRuleStore _store;
    private readonly ForegroundActivityAccumulator _accumulator;

    public ForegroundActivityAccumulatorTests()
    {
        _dir = Path.Combine(Path.GetTempPath(), "osra-foreground-tests", Guid.NewGuid().ToString("N"));
        _store = new LocalRuleStore(NullLogger<LocalRuleStore>.Instance, Path.Combine(_dir, "agent.db"), Path.Combine(_dir, "status.json"));
        _accumulator = new ForegroundActivityAccumulator(_store);
    }

    [Fact]
    public void ValidSamplesAccumulateWholeMinutesAndIdleDoesNotCount()
    {
        var start = new DateTime(2026, 11, 13, 12, 0, 0, DateTimeKind.Utc);
        for (var i = 0; i < 13; i++) _accumulator.AddSample(7, "demo", start.AddSeconds(i * 5));
        _accumulator.AddSample(7, "LockApp", start.AddSeconds(80));
        _accumulator.AddSample(7, "LogonUI", start.AddSeconds(100));

        var batch = _store.GetUnuploadedTelemetry();
        var row = Assert.Single(batch.AppUsage);
        Assert.Equal("demo", row.Process);
        Assert.Equal(1, row.Minutes);
    }

    [Fact]
    public void IdleAndUnknownSamplesAccumulateNothing()
    {
        var start = new DateTime(2026, 11, 13, 12, 0, 0, DateTimeKind.Utc);
        for (var i = 0; i < 12; i++) _accumulator.AddSample(7, "LockApp", start.AddSeconds(i * 5));
        _accumulator.AddSample(7, "", start.AddSeconds(100));
        _accumulator.AddSample(7, "LogonUI", start.AddSeconds(105));
        Assert.Empty(_store.GetUnuploadedTelemetry().AppUsage);
    }

    [Fact]
    public void EnrollmentPauseResetAndResumeDropOldFractionalAndLastSampleCarry()
    {
        var start = new DateTime(2026, 11, 13, 12, 0, 0, DateTimeKind.Utc);
        _accumulator.AddSample(7, "demo", start);
        _accumulator.AddSample(7, "demo", start.AddSeconds(45));
        _accumulator.PauseEnrollmentSampling();
        _accumulator.AddSample(7, "demo", start.AddSeconds(75));
        Assert.Empty(_store.GetUnuploadedTelemetry().AppUsage);
        _accumulator.ResetEnrollmentCarry();
        _accumulator.ResumeEnrollmentSampling();
        _accumulator.AddSample(7, "demo", start.AddSeconds(90));
        _accumulator.AddSample(7, "demo", start.AddSeconds(120));

        Assert.Empty(_store.GetUnuploadedTelemetry().AppUsage);
        _accumulator.AddSample(7, "demo", start.AddSeconds(150));
        var row = Assert.Single(_store.GetUnuploadedTelemetry().AppUsage);
        Assert.Equal(1, row.Minutes);
        Assert.Equal("demo", row.Process);
    }

    // Mutant: count the time between two samples whatever it is. A night asleep would use up the next day.
    [Fact]
    public void ALongGapIsNotUse()
    {
        var start = new DateTime(2026, 7, 16, 12, 0, 0, DateTimeKind.Utc);
        _accumulator.AddSample(7, "demo", start);
        _accumulator.AddSample(7, "demo", start.AddHours(3));
        Assert.Empty(_store.GetUnuploadedTelemetry().AppUsage);
        for (var i = 1; i <= 12; i++) _accumulator.AddSample(7, "demo", start.AddHours(3).AddSeconds(i * 5));
        Assert.Equal(1, Assert.Single(_store.GetUnuploadedTelemetry().AppUsage).Minutes);
    }

    // Mutants: count the hours of sleep; forget what was used before them.
    [Fact]
    public void TenMinutesThenSleepThenTenMinutesAreTwenty()
    {
        var start = new DateTime(2026, 7, 16, 12, 0, 0, DateTimeKind.Utc);
        foreach (var from in new[] { start, start.AddHours(3) })
            for (var i = 0; i <= 120; i++) _accumulator.AddSample(7, "demo", from.AddSeconds(i * 5));
        Assert.Equal(20, _store.GetUnuploadedTelemetry().AppUsage.Sum(row => row.Minutes));
    }

    public void Dispose()
    {
        _store.Dispose();
        try { Directory.Delete(_dir, recursive: true); } catch (Exception) { }
    }
}
