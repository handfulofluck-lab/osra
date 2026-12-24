using System.Text.Json;
using FamilyShield.Agent.Services;
using Xunit;

namespace FamilyShield.Agent.Tests;

public sealed class TrayProtocolTests
{
    [Fact]
    public void FrameAndTimeoutBoundsAreExplicit()
    {
        Assert.Equal(65_536, TrayProtocol.MaxFrameBytes);
        Assert.Equal(TimeSpan.FromSeconds(15), TrayProtocol.ReadTimeout);
    }

    [Theory]
    [InlineData(0)]
    [InlineData(-1)]
    public void PipeNamesRejectInvalidSessions(int sessionId)
    {
        Assert.Throws<ArgumentOutOfRangeException>(() => TrayPipeName.ForSession(sessionId));
    }

    [Fact]
    public void PipeNameContainsOnlyTheValidatedSession()
    {
        Assert.Equal("osra-tray-7", TrayPipeName.ForSession(7));
    }

    [Fact]
    public async Task OneByteOverTheBoundIsRejectedBeforeBodyAllocation()
    {
        await using var stream = new MemoryStream(BitConverter.GetBytes(TrayProtocol.MaxFrameBytes + 1));
        await Assert.ThrowsAsync<InvalidDataException>(() => TrayProtocol.ReadAsync(stream, TrayDirection.ToService));
    }

    [Fact]
    public async Task TruncatedFramesAreRejected()
    {
        await using var stream = new MemoryStream([20, 0, 0, 0, 1, 2, 3]);
        await Assert.ThrowsAsync<EndOfStreamException>(() => TrayProtocol.ReadAsync(stream, TrayDirection.ToService));
    }

    [Fact]
    public async Task MalformedJsonIsRejected()
    {
        await using var stream = Frame("{not-json");
        await Assert.ThrowsAsync<JsonException>(() => TrayProtocol.ReadAsync(stream, TrayDirection.ToService));
    }

    [Fact]
    public async Task UnknownFieldsAndKindsAreRejected()
    {
        await using var unknownField = Frame("{\"kind\":\"lock\",\"unexpected\":true}");
        await Assert.ThrowsAsync<JsonException>(() => TrayProtocol.ReadAsync(unknownField, TrayDirection.ToTray));
        await using var unknownKind = Frame("{\"kind\":\"reset_everything\"}");
        await Assert.ThrowsAsync<JsonException>(() => TrayProtocol.ReadAsync(unknownKind, TrayDirection.ToTray));
    }

    [Fact]
    public async Task ParentCommandsCannotBeInjectedByATray()
    {
        await using var stream = Frame("{\"kind\":\"unlock\"}");
        await Assert.ThrowsAsync<UnauthorizedAccessException>(() => TrayProtocol.ReadAsync(stream, TrayDirection.ToService));
    }

    [Fact]
    public async Task CredentialFieldsNeverEnterTheProtocol()
    {
        await using var stream = new MemoryStream();
        var message = new TrayMessage(TrayMessageKind.sos, Payload("{\"parentPin\":\"unused\"}"));
        await Assert.ThrowsAsync<InvalidDataException>(() => TrayProtocol.WriteAsync(stream, message, TrayDirection.ToService));
        Assert.Equal(0, stream.Length);
    }

    [Fact]
    public async Task PayloadShapesAreValidated()
    {
        await using var noPayload = new MemoryStream();
        await Assert.ThrowsAsync<InvalidDataException>(() => TrayProtocol.WriteAsync(
            noPayload, new TrayMessage(TrayMessageKind.hello, Payload("{}")), TrayDirection.ToService));
        await using var badMinutes = new MemoryStream();
        await Assert.ThrowsAsync<InvalidDataException>(() => TrayProtocol.WriteAsync(
            badMinutes, new TrayMessage(TrayMessageKind.wind_down, Payload("{\"minutes\":0}")), TrayDirection.ToTray));
        await using var badProcess = new MemoryStream();
        await Assert.ThrowsAsync<InvalidDataException>(() => TrayProtocol.WriteAsync(
            badProcess, new TrayMessage(TrayMessageKind.foreground_sample, Payload("{\"processName\":\"\"}")), TrayDirection.ToService));
    }

    [Fact]
    public async Task CurrentServerRuleFieldsSurviveWithoutWeakeningTheFrame()
    {
        const string rules = "{\"screenTime\":{\"dailyLimitMinutes\":45,\"schoolHoursStart\":\"08:00\",\"schoolHoursEnd\":\"15:00\",\"schoolDays\":[1,2,3,4,5]},\"appGroupRules\":[],\"socialMonitoring\":{},\"contactAllowlist\":[]}";
        await using var stream = new MemoryStream();
        await TrayProtocol.WriteAsync(stream, new TrayMessage(TrayMessageKind.rules, Payload(rules)), TrayDirection.ToTray);
        stream.Position = 0;
        var message = await TrayProtocol.ReadAsync(stream, TrayDirection.ToTray);
        var screenTime = message.Payload!.Value.GetProperty("screenTime");
        Assert.Equal(45, screenTime.GetProperty("dailyLimitMinutes").GetInt32());
        Assert.Equal("08:00", screenTime.GetProperty("schoolHoursStart").GetString());
        Assert.Equal("15:00", screenTime.GetProperty("schoolHoursEnd").GetString());
        Assert.Equal(5, screenTime.GetProperty("schoolDays").GetArrayLength());
    }

    [Fact]
    public async Task SosResultIsStrictAndOnlyFlowsToTheTray()
    {
        await using var stream = new MemoryStream();
        var message = new TrayMessage(TrayMessageKind.sos_result, Payload("{\"accepted\":true}"));
        await TrayProtocol.WriteAsync(stream, message, TrayDirection.ToTray);
        stream.Position = 0;
        var decoded = await TrayProtocol.ReadAsync(stream, TrayDirection.ToTray);
        Assert.True(decoded.Payload!.Value.GetProperty("accepted").GetBoolean());

        await Assert.ThrowsAsync<UnauthorizedAccessException>(() => TrayProtocol.WriteAsync(
            new MemoryStream(), message, TrayDirection.ToService));
        await using var missing = Frame("{\"kind\":\"sos_result\",\"payload\":{}}");
        await Assert.ThrowsAsync<JsonException>(() => TrayProtocol.ReadAsync(missing, TrayDirection.ToTray));
        await using var extra = Frame("{\"kind\":\"sos_result\",\"payload\":{\"accepted\":true,\"extra\":1}}");
        await Assert.ThrowsAsync<JsonException>(() => TrayProtocol.ReadAsync(extra, TrayDirection.ToTray));
    }

    [Fact]
    public async Task SosTapPayloadFollowUpFixAndOutcomeRoundTripAndKeepTheirDirection()
    {
        await using var tap = new MemoryStream();
        await TrayProtocol.WriteAsync(tap, new TrayMessage(TrayMessageKind.sos, Payload(
            "{\"tappedAtMs\":1766000000000,\"tapTickMs\":5000,\"location\":{\"lat\":25.2769,\"lng\":55.2962,\"accuracyM\":12.5,\"takenAt\":\"2026-12-24T08:59:30+00:00\"}}")),
            TrayDirection.ToService);
        tap.Position = 0;
        var decodedTap = await TrayProtocol.ReadAsync(tap, TrayDirection.ToService);
        Assert.Equal(TrayMessageKind.sos, decodedTap.Kind);
        Assert.Equal(1_766_000_000_000, decodedTap.Payload!.Value.GetProperty("tappedAtMs").GetInt64());
        Assert.Equal(5_000, decodedTap.Payload!.Value.GetProperty("tapTickMs").GetInt64());
        Assert.Equal(25.2769, decodedTap.Payload!.Value.GetProperty("location").GetProperty("lat").GetDouble(), 10);

        // The press without a fix carries location: null, and a press without payload is still accepted.
        await using var bare = new MemoryStream();
        await TrayProtocol.WriteAsync(bare, new TrayMessage(TrayMessageKind.sos, Payload(
            "{\"tappedAtMs\":1766000000000,\"tapTickMs\":5000,\"location\":null}")), TrayDirection.ToService);
        await using var noPayload = new MemoryStream();
        await TrayProtocol.WriteAsync(noPayload, new TrayMessage(TrayMessageKind.sos), TrayDirection.ToService);

        await using var follow = new MemoryStream();
        await TrayProtocol.WriteAsync(follow, new TrayMessage(TrayMessageKind.sos_location,
            Payload("{\"lat\":25.28,\"lng\":55.30,\"accuracyM\":8.0,\"takenAt\":\"2026-12-24T09:00:00+00:00\"}")), TrayDirection.ToService);
        follow.Position = 0;
        Assert.Equal(TrayMessageKind.sos_location, (await TrayProtocol.ReadAsync(follow, TrayDirection.ToService)).Kind);

        await Assert.ThrowsAsync<UnauthorizedAccessException>(() => TrayProtocol.WriteAsync(new MemoryStream(),
            new TrayMessage(TrayMessageKind.sos_location,
                Payload("{\"lat\":25.28,\"lng\":55.30,\"takenAt\":\"2026-12-24T09:00:00+00:00\"}")), TrayDirection.ToTray));
        await Assert.ThrowsAsync<UnauthorizedAccessException>(() => TrayProtocol.WriteAsync(new MemoryStream(),
            new TrayMessage(TrayMessageKind.sos, Payload("{\"tappedAtMs\":1,\"tapTickMs\":2}")), TrayDirection.ToTray));

        await using var result = new MemoryStream();
        await TrayProtocol.WriteAsync(result, new TrayMessage(TrayMessageKind.sos_result,
            Payload("{\"accepted\":false,\"outcome\":\"queued\",\"offline\":true}")), TrayDirection.ToTray);
        result.Position = 0;
        var decoded = await TrayProtocol.ReadAsync(result, TrayDirection.ToTray);
        Assert.Equal("queued", decoded.Payload!.Value.GetProperty("outcome").GetString());
        Assert.True(decoded.Payload!.Value.GetProperty("offline").GetBoolean());
    }

    [Fact]
    public async Task ValidWindDownRoundTripsExactly()
    {
        await using var stream = new MemoryStream();
        await TrayProtocol.WriteAsync(stream,
            new TrayMessage(TrayMessageKind.wind_down, Payload("{\"minutes\":15}")), TrayDirection.ToTray);
        stream.Position = 0;
        var message = await TrayProtocol.ReadAsync(stream, TrayDirection.ToTray);
        Assert.Equal(TrayMessageKind.wind_down, message.Kind);
        Assert.Equal(15, message.Payload!.Value.GetProperty("minutes").GetInt32());
    }

    [Fact]
    public async Task ReadTimeoutIsEnforced()
    {
        await using var stream = new HangingReadStream();
        await Assert.ThrowsAnyAsync<OperationCanceledException>(() => TrayProtocol.ReadAsync(
            stream, TrayDirection.ToService, TimeSpan.FromMilliseconds(20)));
    }

    private static JsonElement Payload(string json) => JsonDocument.Parse(json).RootElement.Clone();

    private static MemoryStream Frame(string json)
    {
        var body = System.Text.Encoding.UTF8.GetBytes(json);
        var stream = new MemoryStream();
        stream.Write(BitConverter.GetBytes(body.Length));
        stream.Write(body);
        stream.Position = 0;
        return stream;
    }

    private sealed class HangingReadStream : Stream
    {
        public override bool CanRead => true;
        public override bool CanSeek => false;
        public override bool CanWrite => false;
        public override long Length => 0;
        public override long Position { get; set; }
        public override void Flush() { }
        public override int Read(byte[] buffer, int offset, int count) => throw new NotSupportedException();
        public override async Task<int> ReadAsync(byte[] buffer, int offset, int count, CancellationToken cancellationToken)
        {
            await Task.Delay(Timeout.Infinite, cancellationToken);
            return 0;
        }
        public override long Seek(long offset, SeekOrigin origin) => throw new NotSupportedException();
        public override void SetLength(long value) => throw new NotSupportedException();
        public override void Write(byte[] buffer, int offset, int count) => throw new NotSupportedException();
    }
}
