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

    // Mutants: let the family's rules through to an account; accept a page that nobody knows, or a page from the tray.
    [Fact]
    public async Task ATrayHearsWhichPageIsDueAndNeverTheRules()
    {
        await using var stream = new MemoryStream();
        await TrayProtocol.WriteAsync(stream, TrayMessages.Page(PageDue.used_up), TrayDirection.ToTray);
        stream.Position = 0;
        var message = await TrayProtocol.ReadAsync(stream, TrayDirection.ToTray);
        Assert.Equal("""{"due":"used_up"}""", message.Payload!.Value.GetRawText());

        await Assert.ThrowsAsync<UnauthorizedAccessException>(() => TrayProtocol.WriteAsync(
            new MemoryStream(), TrayMessages.Page(PageDue.none), TrayDirection.ToService));
        foreach (var refused in new[]
        {
            "{\"kind\":\"rules\",\"payload\":{\"screenTime\":{\"dailyLimitMinutes\":45}}}",
            "{\"kind\":\"page_due\",\"payload\":{\"due\":\"soon\"}}",
            "{\"kind\":\"page_due\",\"payload\":{\"due\":2}}",
            "{\"kind\":\"page_due\",\"payload\":{}}",
        })
        {
            await using var frame = Frame(refused);
            await Assert.ThrowsAsync<JsonException>(() => TrayProtocol.ReadAsync(frame, TrayDirection.ToTray));
        }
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

    // #1133. Mutants: allow a PIN towards the tray, or an answer towards the service; accept a missing or an extra field;
    // accept an entry that is no PIN; accept "no_answer", which only the tray itself may say.
    [Fact]
    public async Task QuestionsAboutThePairingFileAreStrictAndGoOneWay()
    {
        const string id = "0123456789abcdef0123456789abcdef";
        TrayMessage[] toService = [TrayMessages.PinCheck(id, "4821"), TrayMessages.Pair(id, "123456", "4821", administrator: true)];
        TrayMessage[] toTray =
        [
            TrayMessages.State(paired: true, pinSet: false), TrayMessages.PinResult(id, PinAnswer.Right), TrayMessages.PinResult(id, new PinReply(PinAnswer.Wait, 5)),
            TrayMessages.PairResult(id, new PairingAnswer(PairingStatus.failed, new string('x', 1000))),
        ];
        foreach (var (messages, there, back) in new[] { (toService, TrayDirection.ToService, TrayDirection.ToTray), (toTray, TrayDirection.ToTray, TrayDirection.ToService) })
        {
            foreach (var message in messages)
            {
                await using var stream = new MemoryStream();
                await TrayProtocol.WriteAsync(stream, message, there);
                stream.Position = 0;
                Assert.Equal(message.Kind, (await TrayProtocol.ReadAsync(stream, there)).Kind);
                await Assert.ThrowsAsync<UnauthorizedAccessException>(() => TrayProtocol.WriteAsync(new MemoryStream(), message, back));
            }
        }

        string[] refusedByTheService =
        [
            "{\"kind\":\"pin_check\"}",
            $"{{\"kind\":\"pin_check\",\"payload\":{{\"id\":\"{id}\"}}}}",
            $"{{\"kind\":\"pin_check\",\"payload\":{{\"id\":\"{id}\",\"entered\":\"12\"}}}}",
            $"{{\"kind\":\"pin_check\",\"payload\":{{\"id\":\"1\",\"entered\":\"4821\"}}}}",
            $"{{\"kind\":\"pin_check\",\"payload\":{{\"id\":\"{id}\",\"entered\":\"4821\",\"extra\":1}}}}",
            $"{{\"kind\":\"pair\",\"payload\":{{\"id\":\"{id}\",\"code\":\"123456\",\"entered\":\"4821\"}}}}",
            $"{{\"kind\":\"pair\",\"payload\":{{\"id\":\"{id}\",\"code\":\"\",\"entered\":\"4821\",\"administrator\":true}}}}",
        ];
        foreach (var json in refusedByTheService)
        {
            await using var frame = Frame(json);
            await Assert.ThrowsAnyAsync<Exception>(() => TrayProtocol.ReadAsync(frame, TrayDirection.ToService));
        }
        string[] refusedByTheTray =
        [
            "{\"kind\":\"state\",\"payload\":{\"paired\":true}}",
            $"{{\"kind\":\"pin_result\",\"payload\":{{\"id\":\"{id}\"}}}}",
            $"{{\"kind\":\"pin_result\",\"payload\":{{\"id\":\"{id}\",\"answer\":\"NoAnswer\",\"minutes\":0}}}}",
            $"{{\"kind\":\"pin_result\",\"payload\":{{\"id\":\"{id}\",\"answer\":\"Right\",\"minutes\":5}}}}",
            $"{{\"kind\":\"pin_result\",\"payload\":{{\"id\":\"{id}\",\"answer\":\"Wait\",\"minutes\":0}}}}",
            $"{{\"kind\":\"pair_result\",\"payload\":{{\"id\":\"{id}\"}}}}",
            $"{{\"kind\":\"pair_result\",\"payload\":{{\"id\":\"{id}\",\"status\":\"no_answer\"}}}}",
        ];
        foreach (var json in refusedByTheTray)
        {
            await using var frame = Frame(json);
            await Assert.ThrowsAnyAsync<Exception>(() => TrayProtocol.ReadAsync(frame, TrayDirection.ToTray));
        }
    }

    [Fact]
    public async Task ChildAccountSidIsStrictAndOnlyFlowsToTheService()
    {
        const string sid = "S-1-5-21-1000-2000-3000-1001";
        await using var stream = new MemoryStream();
        var message = new TrayMessage(TrayMessageKind.child_account, Payload("{\"sid\":\"" + sid + "\"}"));
        await TrayProtocol.WriteAsync(stream, message, TrayDirection.ToService);
        stream.Position = 0;
        var decoded = await TrayProtocol.ReadAsync(stream, TrayDirection.ToService);
        Assert.Equal(TrayMessageKind.child_account, decoded.Kind);
        Assert.Equal(sid, decoded.Payload!.Value.GetProperty("sid").GetString());

        // Mutant: allowing the message toward the tray, accepting a non-SID, an extra field or no payload.
        await Assert.ThrowsAsync<UnauthorizedAccessException>(() => TrayProtocol.WriteAsync(
            new MemoryStream(), message, TrayDirection.ToTray));
        await Assert.ThrowsAsync<InvalidDataException>(() => TrayProtocol.WriteAsync(new MemoryStream(),
            new TrayMessage(TrayMessageKind.child_account, Payload("{\"sid\":\"not-a-sid\"}")), TrayDirection.ToService));
        await Assert.ThrowsAsync<InvalidDataException>(() => TrayProtocol.WriteAsync(new MemoryStream(),
            new TrayMessage(TrayMessageKind.child_account), TrayDirection.ToService));
        await using var extra = Frame("{\"kind\":\"child_account\",\"payload\":{\"sid\":\"" + sid + "\",\"extra\":\"x\"}}");
        await Assert.ThrowsAsync<JsonException>(() => TrayProtocol.ReadAsync(extra, TrayDirection.ToService));
        await using var numeric = Frame("{\"kind\":\"child_account\",\"payload\":{\"sid\":123}}");
        await Assert.ThrowsAsync<JsonException>(() => TrayProtocol.ReadAsync(numeric, TrayDirection.ToService));
        await using var missing = Frame("{\"kind\":\"child_account\",\"payload\":{}}");
        await Assert.ThrowsAsync<JsonException>(() => TrayProtocol.ReadAsync(missing, TrayDirection.ToService));
        await using var nullSid = Frame("{\"kind\":\"child_account\",\"payload\":{\"sid\":null}}");
        await Assert.ThrowsAsync<InvalidDataException>(() => TrayProtocol.ReadAsync(nullSid, TrayDirection.ToService));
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
