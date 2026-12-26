using System.Net;
using System.Runtime.CompilerServices;
using System.Text.Json;
using System.Text;
using FamilyShield.Agent.Services;
using Xunit;

namespace FamilyShield.Agent.Tests;

/// <summary>
/// Plan 2.7: the parent approves each new device. The claim answers 202 and the token arrives on the
/// poll after Allow; these pin what <see cref="PairingService.ClaimAsync"/> does with every answer.
/// The server side is <c>services/api/test/pairing.test.ts</c>.
/// </summary>
public sealed class PairingServiceTests
{
    private const string Api = "http://api.test";
    private const string Pin = "4821";
    private const string Ticket = """{"claimId":"c-1","pollSecret":"s-1","expiresAt":"2026-10-27T21:00:00Z"}""";
    private const string Paired = """{"device":{"id":"dev-9"},"token":"jwt-9","childId":"child-1","familyId":"fam-1","hmacSecret":"ab12"}""";

    /// <summary>Answers each request with the next (status, body) and records the paths it was asked for.</summary>
    private sealed class ScriptedHandler(params (int Status, string Body)[] answers) : HttpMessageHandler
    {
        private readonly Queue<(int Status, string Body)> _answers = new(answers);
        public List<string> Paths { get; } = new();
        public List<string> Bodies { get; } = new();
        public List<string?> ClientHeaders { get; } = [];

        protected override async Task<HttpResponseMessage> SendAsync(HttpRequestMessage request, CancellationToken ct)
        {
            ClientHeaders.Add(request.Headers.TryGetValues("X-OSRA-Client", out var values) ? string.Join("", values) : null);
            Paths.Add(request.RequestUri!.AbsolutePath);
            Bodies.Add(request.Content is null ? "" : await request.Content.ReadAsStringAsync(ct));
            var (status, body) = _answers.Count > 0 ? _answers.Dequeue() : (202, """{"status":"pending"}""");
            return new HttpResponseMessage((HttpStatusCode)status) { Content = new StringContent(body, Encoding.UTF8, "application/json") };
        }
    }

    private static readonly Func<TimeSpan, CancellationToken, Task> NoDelay = (_, _) => Task.CompletedTask;

    [Fact]
    public async Task A_pairing_code_typed_with_Arabic_digits_is_sent_as_Western_digits()
    {
        var handler = new ScriptedHandler((202, Ticket), (201, Paired));
        var config = await PairingService.ClaimAsync(Api, "١٢٣٤٥٦", parentPin: Pin, handler: handler, delay: NoDelay);

        Assert.NotNull(config);
        Assert.Contains("\"code\":\"123456\"", handler.Bodies[0]);
        // Ordinal: xUnit v3's DoesNotContain is culture-aware and treats the Arabic-Indic digit as 1.
        Assert.False(handler.Bodies[0].Contains("١", StringComparison.Ordinal));
    }

    [Fact]
    public async Task Waits_for_the_parent_then_maps_the_polled_token_to_a_config()
    {
        var handler = new ScriptedHandler((202, Ticket), (202, """{"status":"pending"}"""), (201, Paired));
        var waited = false;
        var config = await PairingService.ClaimAsync(Api, "123456", parentPin: Pin,
            onWaiting: () => waited = true, handler: handler, delay: NoDelay, account: new TestAccountIdentity(true));

        Assert.True(waited);
        Assert.NotNull(config);
        Assert.Equal("jwt-9", config!.DeviceJwt);
        Assert.Equal("dev-9", config.DeviceId);
        Assert.True(Guid.TryParse(config.LocalEnrollmentId, out var enrollmentId));
        Assert.NotEqual(Guid.Empty, enrollmentId);
        Assert.Equal("child-1", config.ChildId);
        Assert.Equal("ab12", config.HmacSecret);
        Assert.True(ParentPinPolicy.IsStoredHash(config.ParentPin));
        Assert.True(ParentPinPolicy.Matches(config.ParentPin, Pin));
        Assert.DoesNotContain(Pin, config.ParentPin!, StringComparison.Ordinal);
        Assert.Equal(new[] { "/v1/devices/pair/claim", "/v1/devices/pair/claims/c-1/poll", "/v1/devices/pair/claims/c-1/poll" }, handler.Paths);
        Assert.Contains("\"pollSecret\":\"s-1\"", handler.Bodies[1]);
        Assert.All(handler.ClientHeaders, header => Assert.Equal("agent-desktop/0.1.0+1 (windows)", header));
        var claim = JsonDocument.Parse(handler.Bodies[0]);
        Assert.Equal("degraded", claim.RootElement.GetProperty("capabilities").GetProperty("features").GetProperty("child_account_admin").GetString());
        Assert.Equal("degraded", claim.RootElement.GetProperty("capabilities").GetProperty("features").GetProperty("lock_screen").GetString());
        Assert.DoesNotContain(Pin, handler.Bodies[0]);
        Assert.DoesNotContain("jwt-9", handler.Bodies[0]);
    }

    [Fact]
    public async Task A_Deny_ends_the_wait_with_a_message()
    {
        var handler = new ScriptedHandler((202, Ticket), (410, """{"error":"claim_denied"}"""));
        var ex = await Assert.ThrowsAsync<PairingRefusedException>(() =>
            PairingService.ClaimAsync(Api, "123456", parentPin: Pin, handler: handler, delay: NoDelay));
        Assert.Equal(PairingStatus.declined, ex.Reason);
        Assert.Contains("declined", PairingDialog.TextFor(new PairingAnswer(ex.Reason)));
        Assert.Equal(2, handler.Paths.Count);
    }

    [Fact]
    public async Task An_expired_claim_and_a_code_already_in_use_say_what_to_do()
    {
        var expired = await Assert.ThrowsAsync<PairingRefusedException>(() =>
            PairingService.ClaimAsync(Api, "123456", parentPin: Pin, handler: new ScriptedHandler((202, Ticket), (404, "{}")), delay: NoDelay));
        Assert.Equal(PairingStatus.expired, expired.Reason);
        Assert.Contains("expired", PairingDialog.TextFor(new PairingAnswer(expired.Reason)));

        var inUse = await Assert.ThrowsAsync<PairingRefusedException>(() =>
            PairingService.ClaimAsync(Api, "123456", parentPin: Pin, handler: new ScriptedHandler((409, """{"error":"claim_pending"}""")), delay: NoDelay));
        Assert.Equal(PairingStatus.code_in_use, inUse.Reason);
        Assert.Contains("already being used", PairingDialog.TextFor(new PairingAnswer(inUse.Reason)));
    }

    [Fact]
    public async Task An_unknown_code_is_null_and_never_polls()
    {
        var handler = new ScriptedHandler((404, """{"error":"invalid_or_expired_code"}"""));
        Assert.Null(await PairingService.ClaimAsync(Api, "123456", parentPin: Pin, handler: handler, delay: NoDelay));
        Assert.Single(handler.Paths);
    }

    [Fact]
    public async Task The_old_201_from_the_claim_itself_is_not_a_pairing()
    {
        var handler = new ScriptedHandler((201, Paired));
        await Assert.ThrowsAsync<InvalidOperationException>(() =>
            PairingService.ClaimAsync(Api, "123456", parentPin: Pin, handler: handler, delay: NoDelay));
    }

    // Mutant: end the wait, although the parent may still be deciding.
    [Fact]
    public async Task A_fault_on_the_server_while_the_parent_decides_is_a_missed_poll()
    {
        var handler = new ScriptedHandler((202, Ticket), (503, "{}"), (500, "<html>"), (201, Paired));
        var config = await PairingService.ClaimAsync(Api, "123456", parentPin: Pin, handler: handler, delay: NoDelay);
        Assert.Equal("jwt-9", config!.DeviceJwt);
        Assert.Equal(4, handler.Paths.Count);
    }

    [Fact]
    public void PairingDialogHasOnlyCodeAndTwoPinFieldsWithTheProductionServer()
    {
        var source = ReadDesktopSource("PairingDialog.cs");
        Assert.DoesNotContain("_serverBox", source);
        Assert.DoesNotContain("Server URL:", source);
        Assert.Equal(3, source.Split("new TextBox").Length - 1);
        // #1133: the service claims and keeps the answer. Mutant: let the window claim, or read or write the pairing file.
        Assert.DoesNotContain("ClaimAsync", source);
        Assert.DoesNotContain("AgentConfig", source);
        Assert.Contains("PairingService.ClaimAsync(AgentConfig.ProductionApiBase", ReadDesktopSource("ServicePairing.cs"));
        Assert.DoesNotContain("check the code and server URL", source);
    }

    [Fact]
    public async Task Polls_every_two_seconds()
    {
        var handler = new ScriptedHandler((202, Ticket), (202, "{}"), (202, "{}"), (201, Paired));
        var delays = new List<TimeSpan>();
        await PairingService.ClaimAsync(Api, "123456", parentPin: Pin, handler: handler,
            delay: (d, _) => { delays.Add(d); return Task.CompletedTask; });
        Assert.Equal(new[] { TimeSpan.FromSeconds(2), TimeSpan.FromSeconds(2) }, delays);
    }

    // Mutant: no limit of its own, so a claim that nobody answers holds the window for 100 seconds.
    [Fact]
    public async Task A_claim_that_nobody_answers_ends_by_its_own_limit()
    {
        Assert.Equal(TimeSpan.FromSeconds(15), PairingService.RequestLimit);
        var handler = new SilentHandler(answerFrom: int.MaxValue);
        await Assert.ThrowsAsync<TaskCanceledException>(() => PairingService.ClaimAsync(Api, "123456", parentPin: Pin,
            handler: handler, delay: NoDelay, requestLimit: TimeSpan.FromMilliseconds(200)).WaitAsync(TimeSpan.FromSeconds(30)));
    }

    // Mutants: catch only a broken connection; count a slow poll like a quick one.
    [Fact]
    public async Task A_poll_without_an_answer_in_time_is_a_missed_poll()
    {
        var handler = new SilentHandler(answerFrom: 3);
        var config = await PairingService.ClaimAsync(Api, "123456", parentPin: Pin,
            handler: handler, delay: NoDelay, requestLimit: TimeSpan.FromMilliseconds(200));
        Assert.Equal("jwt-9", config!.DeviceJwt);
        Assert.Equal(4, handler.Asked); // the claim, two polls without an answer, the answer

        var never = new SilentHandler(answerFrom: int.MaxValue, claimAnswered: true);
        var ended = await Assert.ThrowsAsync<PairingRefusedException>(() => PairingService.ClaimAsync(Api, "123456", parentPin: Pin,
            handler: never, delay: NoDelay, requestLimit: TimeSpan.FromMilliseconds(100)));
        Assert.Equal(PairingStatus.expired, ended.Reason);
        Assert.Equal(1 + 42, never.Asked); // each took the time of eight polls
    }

    // Mutant: take the end of the service for a missed poll, and go on.
    [Fact]
    public async Task The_end_of_the_service_ends_the_wait()
    {
        using var stop = new CancellationTokenSource();
        var handler = new SilentHandler(answerFrom: int.MaxValue, claimAnswered: true);
        var claim = PairingService.ClaimAsync(Api, "123456", parentPin: Pin, onWaiting: () => stop.CancelAfter(100),
            ct: stop.Token, handler: handler, delay: NoDelay);
        await Assert.ThrowsAnyAsync<OperationCanceledException>(() => claim.WaitAsync(TimeSpan.FromSeconds(10)));
        Assert.Equal(2, handler.Asked);
    }

    /// <summary>A server that takes a request and says nothing, up to the poll with this number.</summary>
    private sealed class SilentHandler(int answerFrom, bool claimAnswered = false) : HttpMessageHandler
    {
        public int Asked { get; private set; }

        protected override async Task<HttpResponseMessage> SendAsync(HttpRequestMessage request, CancellationToken ct)
        {
            var poll = Asked++;
            if (poll == 0 ? !claimAnswered && answerFrom == int.MaxValue : poll < answerFrom)
                await Task.Delay(Timeout.InfiniteTimeSpan, ct);
            return new HttpResponseMessage(poll == 0 ? HttpStatusCode.Accepted : HttpStatusCode.Created)
            {
                Content = new StringContent(poll == 0 ? Ticket : Paired, Encoding.UTF8, "application/json"),
            };
        }
    }

    private static string ReadDesktopSource(string fileName)
    {
        var directory = Path.GetDirectoryName(GetSourceFile());
        return File.ReadAllText(Path.Combine(directory!, "..", "..", "Services", fileName));
    }

    private static string GetSourceFile([CallerFilePath] string path = "") => path;
}
