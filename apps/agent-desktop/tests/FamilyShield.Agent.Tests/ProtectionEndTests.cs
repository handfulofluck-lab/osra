using System.Net;
using FamilyShield.Agent.Services;
using Microsoft.Extensions.Logging.Abstractions;
using Xunit;

namespace FamilyShield.Agent.Tests;

/// <summary>
/// Protection ends cleanly on this computer. The server's answers go through the real client, sync service, store and
/// saved restrictions; only the network, the tray and the registry are replaced. Not covered: that the screen of a real
/// computer opens and its proxy setting changes. Those are rows on a computer.
/// </summary>
public sealed class ProtectionEndTests : IDisposable
{
    private const string Mark = "\"protectionEnded\":true,\"endKind\":\"final\"";
    private const string Rules = """{"service":"running","serviceVersion":3,"webFilter":{"blockedDomains":["bad.example"]}}""";

    private readonly string _dir = Path.Combine(Path.GetTempPath(), "familyshield-tests", Guid.NewGuid().ToString("N"));
    private readonly Server _server = new();
    private readonly Tray _tray = new();
    private readonly SavedRestrictions _saved = new();
    private int _released;
    private int _enforced;

    private LocalRuleStore Store() =>
        new(NullLogger<LocalRuleStore>.Instance, Path.Combine(_dir, "agent.db"), Path.Combine(_dir, "status.json"));

    private RuleSyncService Sync(LocalRuleStore store)
    {
        var config = new AgentConfig { ApiBase = "http://127.0.0.1", ChildId = "child-1", DeviceId = "device-1", DeviceJwt = "synthetic" };
        var api = new ApiClient(new HttpClient(_server) { BaseAddress = new Uri("http://127.0.0.1") }, config);
        _tray.Restrictions = new DesktopRestrictionState(_saved);
        return new RuleSyncService(NullLogger<RuleSyncService>.Instance, store, api, config, _tray)
        {
            ReleaseProxy = () => _released++,
            EnsureProxyEnforced = () => _enforced++,
            ProxyRunningReader = () => true,
            ReadRegistryValue = name => name == "ProxyEnable" ? 1 : "127.0.0.1:8877",
            VpnInterfacesReader = () => [],
        };
    }

    /// <summary>Everything on at once: rules with a blocked site, a Lock and paused internet.</summary>
    private async Task<RuleSyncService> AllOn(LocalRuleStore store)
    {
        var sync = Sync(store);
        _server.RulesAnswer = (200, Rules);
        _server.CommandsAnswer = (200, """[{"id":"a","type":"lock"},{"id":"b","type":"pause_internet"}]""");
        await sync.Tick(CancellationToken.None);
        AssertHeld(store);
        _server.CommandsAnswer = (200, "[]");
        _tray.Sent.Clear();
        return sync;
    }

    private void AssertHeld(LocalRuleStore store)
    {
        Assert.False(store.ProtectionEnded);
        Assert.True(store.Paused);
        Assert.True(store.ShouldBlock("bad.example", "http://bad.example/"));
        Assert.Contains(_saved.Load(), r => r.Locked);
        Assert.Equal(0, _released);
    }

    private void AssertFree(LocalRuleStore store)
    {
        Assert.True(store.ProtectionEnded);
        Assert.False(store.Paused);
        Assert.Null(store.Current);
        Assert.False(store.ShouldBlock("bad.example", "http://bad.example/"));
        Assert.Empty(_saved.Load());
        Assert.True(_released > 0);
    }

    // Mutants: read a 428 as no answer; keep the internet pause; keep the saved Lock; leave the proxy setting in place.
    [Theory]
    [InlineData(true)]
    [InlineData(false)]
    public async Task TheMarkLetsGoOfEverything(bool onRules)
    {
        using var store = Store();
        var sync = await AllOn(store);
        var end = (428, $$"""{"error":"parental_consent_required",{{Mark}}}""");
        if (onRules) _server.RulesAnswer = end; else { _server.RulesAnswer = null; _server.CommandsAnswer = end; }
        await sync.Tick(CancellationToken.None);
        AssertFree(store);
        // The rules first: otherwise the tray's limit puts its screen back.
        Assert.Equal([TrayMessageKind.rules, TrayMessageKind.unlock], _tray.Sent.Select(m => m.Kind).Take(2));
        Assert.Equal(0, _enforced);
    }

    // Mutants: accept any 428; accept "true" as text; read the body of another status.
    [Theory]
    [InlineData(0, "")]
    [InlineData(503, "{\"protectionEnded\":true}")]
    [InlineData(403, "{\"protectionEnded\":true}")]
    [InlineData(428, "{\"error\":\"something_new\"}")]
    [InlineData(428, "{\"protectionEnded\":\"true\"}")]
    [InlineData(428, "{\"protectionEnded\":1}")]
    [InlineData(428, "not json")]
    [InlineData(428, "")]
    public async Task AnyOtherAnswerChangesNothing(int status, string body)
    {
        using var store = Store();
        var sync = await AllOn(store);
        _server.RulesAnswer = _server.CommandsAnswer = status == 0 ? null : (status, body);
        await sync.Tick(CancellationToken.None);
        AssertHeld(store);
        Assert.DoesNotContain(_tray.Sent, m => m.Kind == TrayMessageKind.unlock);
    }

    // Mutant: keep the end in memory only.
    [Fact]
    public async Task ARestartWithoutANetworkStaysFree()
    {
        using (var store = Store())
        {
            var sync = await AllOn(store);
            _server.RulesAnswer = (428, $$"""{ {{Mark}} }""");
            await sync.Tick(CancellationToken.None);
        }
        _server.RulesAnswer = _server.CommandsAnswer = null;
        _released = 0;
        // Stopped halfway: the Lock was not cleared yet.
        _saved.Save([new SessionRestriction { SessionId = 0, Locked = true }]);
        using var again = Store();
        await Sync(again).Tick(CancellationToken.None);
        AssertFree(again);
    }

    // Mutant: run every command after the end.
    [Fact]
    public async Task AnOldCommandDoesNotLockAfterwards()
    {
        using var store = Store();
        var sync = await AllOn(store);
        _server.RulesAnswer = (428, $$"""{ {{Mark}} }""");
        _server.CommandsAnswer = (200, """[{"id":"c","type":"lock"},{"id":"d","type":"pause_internet"},{"id":"e","type":"wind_down","payload":{"minutes":5}}]""");
        await sync.Tick(CancellationToken.None);
        AssertFree(store);
        Assert.DoesNotContain(_tray.Sent, m => m.Kind is TrayMessageKind.@lock or TrayMessageKind.wind_down);
    }

    // Mutants: ignore releaseCommands without the mark; run a Lock from the list.
    [Fact]
    public async Task TheParentsUnlockInAPlainRefusalOpensTheComputer()
    {
        using var store = Store();
        var sync = await AllOn(store);
        _server.RulesAnswer = (428, "{}");
        _server.CommandsAnswer = (428, """{"releaseCommands":[{"id":7,"type":"unlock"},{"type":"resume_internet"},{"type":"lock"}]}""");
        await sync.Tick(CancellationToken.None);
        Assert.False(store.ProtectionEnded);
        Assert.Empty(_saved.Load());
        Assert.False(store.Paused);
        Assert.DoesNotContain(_tray.Sent, m => m.Kind == TrayMessageKind.@lock);
        // The rest of the protection stays.
        Assert.True(store.ShouldBlock("bad.example", "http://bad.example/"));
    }

    // Mutants: let the commands bring protection back; bring the old Lock back; report the released proxy as a bypass.
    [Fact]
    public async Task OnlyTheRulesBringProtectionBackAndTheOldLockStaysGone()
    {
        using var store = Store();
        var sync = await AllOn(store);
        _server.RulesAnswer = (428, $$"""{ {{Mark}} }""");
        await sync.Tick(CancellationToken.None);
        _server.RulesAnswer = null;
        await sync.Tick(CancellationToken.None);
        AssertFree(store);

        _server.RulesAnswer = (200, Rules);
        await sync.Tick(CancellationToken.None);
        Assert.False(store.ProtectionEnded);
        Assert.True(store.ShouldBlock("bad.example", "http://bad.example/"));
        Assert.False(store.Paused);
        Assert.Empty(_saved.Load());
        Assert.Equal(1, _enforced);
        Assert.DoesNotContain(_server.Paths, p => p.Contains("/alerts/"));

        _server.CommandsAnswer = (200, """[{"id":"f","type":"lock"}]""");
        await sync.Tick(CancellationToken.None);
        Assert.Contains(_saved.Load(), r => r.Locked);
    }

    // Mutant: leave the field for the tray open to the server's rules.
    [Fact]
    public async Task RulesFromTheServerCannotCarryTheTraysField()
    {
        using var store = Store();
        var sync = await AllOn(store);
        _server.RulesAnswer = (200, Rules.Replace("{\"service\"", "{\"localProtectionEnded\":true,\"service\""));
        await sync.Tick(CancellationToken.None);
        AssertHeld(store);
    }

    // Mutant: drop release=1, and the server keeps the parent's Unlock waiting for ever.
    [Fact]
    public async Task TheCommandReadSaysThatThisBuildRunsTheSafeCommands()
    {
        using var store = Store();
        await AllOn(store);
        Assert.Contains(_server.Paths, p => p.EndsWith("/commands?ack=bonus_time&release=1"));
    }

    [Fact]
    public async Task AnotherFamilyStartsWithProtection()
    {
        using var store = Store();
        var sync = await AllOn(store);
        _server.RulesAnswer = (428, $$"""{ {{Mark}} }""");
        await sync.Tick(CancellationToken.None);
        store.CommitEnrollmentBoundary("fresh", hasFractionalCarry: false);
        Assert.False(store.ProtectionEnded);
    }

    // Mutants: let a plan pause replace the end; let a waiting internet pause start after the end.
    [Theory]
    [InlineData(false)]
    [InlineData(true)]
    public async Task TheEndWinsOverAPlanPause(bool pausedBefore)
    {
        const string paused = """{"service":"paused","serviceVersion":9,"webFilter":{}}""";
        using (var store = Store())
        {
            var sync = await AllOn(store);
            if (pausedBefore)
            {
                _server.RulesAnswer = (200, paused);
                await sync.Tick(CancellationToken.None);
                Assert.True(store.ServicePaused);
                Assert.False(store.ProtectionEnded);
            }
            _server.RulesAnswer = (428, $$"""{ {{Mark}} }""");
            await sync.Tick(CancellationToken.None);
            AssertFree(store);
            _server.RulesAnswer = (200, paused);
            await sync.Tick(CancellationToken.None);
            store.SetPaused(true);
            AssertFree(store);
            Assert.Equal(0, _enforced);
        }
        using var again = Store();
        AssertFree(again);
        again.Sync(new RuleSetDto { Service = "running", ServiceVersion = 10, WebFilter = new WebFilterRuleDto { BlockedDomains = ["bad.example"] } });
        Assert.False(again.ProtectionEnded);
        Assert.False(again.ServicePaused);
        Assert.True(again.ShouldBlock("bad.example", "http://bad.example/"));
    }

    // Mutants: say "inspected" after the end; leave the status as it was when protection is back.
    [Fact]
    public void TheStatusFileSaysThatNothingIsInspectedAfterTheEnd()
    {
        using var store = Store();
        store.HttpsInspectConfigured = () => true;
        bool Inspected() => AgentStatus.Read(Path.Combine(_dir, "status.json"))!.HttpsInspect;
        store.SetPaused(false);
        Assert.True(Inspected());
        store.EndProtection();
        Assert.False(Inspected());
        store.SetPaused(false);
        Assert.False(Inspected());
        store.Sync(new RuleSetDto { Service = "running", ServiceVersion = 1, WebFilter = new WebFilterRuleDto() });
        Assert.True(Inspected());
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

    private sealed class Server : HttpMessageHandler
    {
        /// <summary>Null means that the computer has no network.</summary>
        public (int Status, string Body)? RulesAnswer { get; set; }
        public (int Status, string Body)? CommandsAnswer { get; set; }
        public List<string> Paths { get; } = [];

        protected override Task<HttpResponseMessage> SendAsync(HttpRequestMessage request, CancellationToken cancellationToken)
        {
            var path = request.RequestUri!.PathAndQuery;
            Paths.Add(path);
            var answer = path.StartsWith("/v1/rules/") ? RulesAnswer : path.Contains("/commands") ? CommandsAnswer : (404, "");
            if (answer is not { } found) throw new HttpRequestException("no network");
            return Task.FromResult(new HttpResponseMessage((HttpStatusCode)found.Status)
            {
                Content = new StringContent(found.Body, System.Text.Encoding.UTF8, "application/json"),
            });
        }
    }

    /// <summary>Saves restrictions as the real tray worker does.</summary>
    private sealed class Tray : ITrayCommandSink
    {
        public DesktopRestrictionState Restrictions { get; set; } = new();
        public List<TrayMessage> Sent { get; } = [];

        public Task SendAsync(TrayMessage message, CancellationToken cancellationToken = default)
        {
            Restrictions.ObserveDevice(message, DateTime.UtcNow);
            Sent.Add(message);
            return Task.CompletedTask;
        }
    }

    private sealed class SavedRestrictions : IRestrictionStore
    {
        private IReadOnlyList<SessionRestriction> _rows = [];
        public IReadOnlyList<SessionRestriction> Load() => _rows;
        public void Save(IReadOnlyList<SessionRestriction> restrictions) => _rows = restrictions;
    }
}
