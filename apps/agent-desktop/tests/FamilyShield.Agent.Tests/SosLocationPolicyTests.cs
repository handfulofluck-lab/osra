using System.Text.Json;
using FamilyShield.Agent.Services;
using Xunit;

namespace FamilyShield.Agent.Tests;

/// <summary>
/// #2032 (mirrors Android's SosLocationPolicy / #672): the five flat location keys for a Windows SOS,
/// or none when the fix is absent or cannot be a place. A missing fix is never an error.
/// </summary>
public sealed class SosLocationPolicyTests
{
    private static readonly DateTimeOffset Now = new(2026, 12, 24, 9, 0, 0, TimeSpan.Zero);

    [Fact]
    public void AUsableFixBecomesTheFiveFlatKeysWithHonestAge()
    {
        var fix = new SosFix(25.2769, 55.2962, 12.5, Now.AddSeconds(-30));
        var map = SosLocationPolicy.Metadata(fix, Now);

        Assert.Equal(25.2769, Assert.IsType<double>(map["lat"]), 10);
        Assert.Equal(55.2962, Assert.IsType<double>(map["lng"]), 10);
        Assert.Equal(12.5, Assert.IsType<double>(map["accuracyM"]), 6);
        Assert.Equal("2026-12-24T08:59:30.000Z", map["takenAt"]);
        Assert.Equal(30L, Assert.IsType<long>(map["ageSeconds"]));
    }

    [Fact]
    public void NoFixGivesAnEmptyMap()
    {
        Assert.Empty(SosLocationPolicy.Metadata(null, Now));
    }

    [Theory]
    [InlineData(double.NaN, 0.0)]
    [InlineData(91.0, 0.0)]
    [InlineData(-90.1, 0.0)]
    [InlineData(0.0, 181.0)]
    [InlineData(0.0, -180.1)]
    [InlineData(double.PositiveInfinity, 0.0)]
    public void ACoordinateOutsideTheWorldIsNotALocation(double lat, double lng)
    {
        Assert.Empty(SosLocationPolicy.Metadata(new SosFix(lat, lng, 5.0, Now.AddSeconds(-10)), Now));
    }

    [Fact]
    public void AFixWithNoTimeToAgeIsNotALocation()
    {
        Assert.Empty(SosLocationPolicy.Metadata(new SosFix(25.0, 55.0, 5.0, DateTimeOffset.UnixEpoch), Now));
    }

    [Theory]
    [InlineData(null)]
    [InlineData(double.NaN)]
    [InlineData(-3.0)]
    [InlineData(double.PositiveInfinity)]
    public void AccuracyIsLeftOutWhenThePlatformDidNotReportAUsableOne(double? accuracy)
    {
        var map = SosLocationPolicy.Metadata(new SosFix(25.0, 55.0, accuracy, Now.AddSeconds(-10)), Now);
        Assert.False(map.ContainsKey("accuracyM"));
        Assert.Equal(25.0, Assert.IsType<double>(map["lat"]), 10);
    }

    [Fact]
    public void AFutureFixCountsAsZeroSecondsOldNotNegative()
    {
        var map = SosLocationPolicy.Metadata(new SosFix(25.0, 55.0, 5.0, Now.AddSeconds(20)), Now);
        Assert.Equal(0L, Assert.IsType<long>(map["ageSeconds"]));
    }

    [Fact]
    public void TheKeysTravelAsNumbersAndAnIsoTimeInTheAlertJson()
    {
        var alert = SosHotkey.BuildAlert(new AgentConfig { DeviceId = "dev-1", ChildId = "child-9" },
            new SosFix(25.2769, 55.2962, 12.5, Now.AddSeconds(-30)), Now);
        var json = JsonSerializer.SerializeToElement(alert, new JsonSerializerOptions(JsonSerializerDefaults.Web));
        var metadata = json.GetProperty("metadata");

        Assert.Equal("dev-1", metadata.GetProperty("deviceId").GetString());
        Assert.Equal(JsonValueKind.Number, metadata.GetProperty("lat").ValueKind);
        Assert.Equal(JsonValueKind.Number, metadata.GetProperty("lng").ValueKind);
        Assert.Equal(JsonValueKind.Number, metadata.GetProperty("accuracyM").ValueKind);
        Assert.Equal("2026-12-24T08:59:30.000Z", metadata.GetProperty("takenAt").GetString());
        Assert.Equal(30, metadata.GetProperty("ageSeconds").GetInt64());
    }

    [Fact]
    public void WithoutAFixTheAlertCarriesOnlyTheDeviceIdAsBefore()
    {
        var alert = SosHotkey.BuildAlert(new AgentConfig { DeviceId = "dev-1", ChildId = "child-9" }, null, Now);
        var key = Assert.Single(alert.Metadata!.Keys);
        Assert.Equal("deviceId", key);
        Assert.Equal(alert.Category, SosHotkey.BuildAlert(new AgentConfig { DeviceId = "dev-1" }).Category);
    }
}
