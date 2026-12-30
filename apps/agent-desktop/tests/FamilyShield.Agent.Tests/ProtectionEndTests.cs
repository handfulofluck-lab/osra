using System.Net;
using FamilyShield.Agent.Services;
using Microsoft.Extensions.Logging.Abstractions;
using Xunit;

namespace FamilyShield.Agent.Tests;

/// <summary>
/// Protection ends cleanly on this computer. The server's answers go through the real client, sync service, store and
/// saved restrictions; only the network, the tray and the registry are replaced. Not covered: that the screen of a real
/// computer opens and its DNS changes. Those are rows on a computer.
/// </summary>
public sealed class ProtectionEndTests : IDisposable
{
    private const string Mark = "\"protectionEnded\":true,\"endKind\":\"final\"";
    private const string Rules = """{"service":"running","serviceVersion":3,"webFilter":{"blockedDomains":["bad.example"]}}""";

    private readonly string _dir = Path.Combine(Path.GetTempPath(), "familyshield-tests", Guid.NewGuid().ToString("N"));
    private readonly Server _server = new();
    private readonly Tray _tray = new();
    private readonly SavedRestrictions _saved = new();
    private readonly FakeFilter _filter = new();
    private WebFilterService? _web;

    private LocalRuleStore Store() =>
        new(NullLogger<LocalRuleStore>.Instance, Path.Combine(_dir, "agent.db"), Path.Combine(_dir, "status.json"));

    private RuleSyncService Sync(LocalRuleStore store)
    {
        var config = new AgentConfig { ApiBase = "http://127.0.0.1", ChildId = "child-1", DeviceId = "device-1", DeviceJwt = "synthetic" };
        var api = new ApiClient(new HttpClient(_server) { BaseAddress = new Uri("http://127.0.0.1") }, config);
        _tray.Restrictions = new DesktopRestrictionState(_saved);
        _web = _filter.Service(store, api, config);
        return new RuleSyncService(NullLogger<RuleSyncService>.Instance, store, api, config, _tray)
        {
            VpnInterfacesReader = () => [],
        };
    }

    /// <summary>One read of the server's answers, then the web filter's next check.</summary>
    private async Task Tick(RuleSyncService sync)
    {
        await sync.Round();
        _web!.Tick(DateTime.UtcNow);
    }

    /// <summary>Everything on at once: rules with a blocked site, a Lock and paused internet.</summary>
    private async Task<RuleSyncService> AllOn(LocalRuleStore store)
    {
        var sync = Sync(store);
        _server.RulesAnswer = (200, Rules);
        _server.CommandsAnswer = (200, """[{"id":"a","type":"lock"},{"id":"b","type":"pause_internet"}]""");
        await Tick(sync);
        AssertHeld(store);
        _server.CommandsAnswer = (200, "[]");
        _tray.Sent.Clear();
        return sync;
    }

    private void AssertHeld(LocalRuleStore store)
    {
        Assert.False(store.ProtectionEnded);
        Assert.True(store.Paused);
        Assert.True(store.ShouldBlock("bad.example"));
        Assert.Contains(_saved.Load(), r => r.Locked);
        Assert.True(_filter.On);
    }

    private void AssertFree(LocalRuleStore store)
    {
        Assert.True(store.ProtectionEnded);
        Assert.False(store.Paused);
        Assert.Null(store.Current);
        Assert.False(store.ShouldBlock("bad.example"));
        Assert.Empty(_saved.Load());
        Assert.True(_filter.Off);
    }

    // Mutants: read a 428 as no answer; keep the internet pause; keep the saved Lock; leave the web filter in place.
    [Theory]
    [InlineData(true)]
    [InlineData(false)]
    public async Task TheMarkLetsGoOfEverything(bool onRules)
    {
        using var store = Store();
        var sync = await AllOn(store);
        var end = (428, $$"""{"error":"parental_consent_required",{{Mark}}}""");
        if (onRules) _server.RulesAnswer = end; else { _server.RulesAnswer = null; _server.CommandsAnswer = end; }
        await Tick(sync);
        AssertFree(store);
        // That the tray hears first that no page is due any more: ServicePairingTests, over the real pipe.
        Assert.Equal(TrayMessageKind.unlock, _tray.Sent[0].Kind);
        Assert.Equal(PageDue.released, DuePage.At(store, DateTime.Now));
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
        await Tick(sync);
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
            await Tick(sync);
        }
        _server.RulesAnswer = _server.CommandsAnswer = null;
        // Stopped halfway: the Lock was not cleared yet.
        _saved.Save([new SessionRestriction { SessionId = 0, Locked = true }]);
        using var again = Store();
        await Tick(Sync(again));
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
        await Tick(sync);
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
        await Tick(sync);
        Assert.False(store.ProtectionEnded);
        Assert.Empty(_saved.Load());
        Assert.False(store.Paused);
        Assert.DoesNotContain(_tray.Sent, m => m.Kind == TrayMessageKind.@lock);
        // The rest of the protection stays.
        Assert.True(store.ShouldBlock("bad.example"));
    }

    // Mutants: let the commands bring protection back; bring the old Lock back; report the released filter as a bypass.
    [Fact]
    public async Task OnlyTheRulesBringProtectionBackAndTheOldLockStaysGone()
    {
        using var store = Store();
        var sync = await AllOn(store);
        _server.RulesAnswer = (428, $$"""{ {{Mark}} }""");
        await Tick(sync);
        _server.RulesAnswer = null;
        await Tick(sync);
        AssertFree(store);

        _server.RulesAnswer = (200, Rules);
        await Tick(sync);
        Assert.False(store.ProtectionEnded);
        Assert.True(store.ShouldBlock("bad.example"));
        Assert.False(store.Paused);
        Assert.Empty(_saved.Load());
        Assert.True(_filter.On);
        Assert.DoesNotContain(_server.Paths, p => p.Contains("/alerts/"));

        _server.CommandsAnswer = (200, """[{"id":"f","type":"lock"}]""");
        await Tick(sync);
        Assert.Contains(_saved.Load(), r => r.Locked);
    }

    // #2354: rules and commands are read side by side. Mutant: apply rules that were asked for before the end.
    [Fact]
    public async Task RulesThatWereOnTheirWayWhenProtectionEndedDoNotBringItBack()
    {
        using var store = Store();
        var sync = await AllOn(store);
        _server.CommandsAnswer = (428, $$"""{"error":"parental_consent_required",{{Mark}}}""");
        _server.BeforeRules = async () =>
        {
            _server.BeforeRules = null;
            await sync.AskOnce(CancellationToken.None);
        };
        await sync.Tick(CancellationToken.None);
        _web!.Tick(DateTime.UtcNow);
        AssertFree(store);
        // Rules that are asked for afterwards do.
        await sync.Tick(CancellationToken.None);
        Assert.False(store.ProtectionEnded);
    }

    // osra#2248 with #2354. Mutants: ask first and report the PIN afterwards; carry out a Lock that may be older than the PIN.
    [Fact]
    public async Task TheServerHearsOfThePinBeforeItIsAskedForCommands()
    {
        using var store = Store();
        var sync = Sync(store);
        _tray.Openings = PinOpenings.InMemory(NullLogger.Instance);
        Assert.True(_tray.Openings.Open(PinOpenChoice.hour_1, PinEnded.Nothing, "account"));
        _server.CommandsAnswer = (200, """[{"id":"c","type":"lock"}]""");
        _server.PinStatus = 503;
        await sync.AskOnce(CancellationToken.None);
        Assert.Collection(_server.Paths, p => Assert.EndsWith("/pin-unlock", p), p => Assert.Contains("/commands?", p));
        Assert.Empty(_tray.Sent);

        _server.Paths.Clear();
        _server.PinStatus = 200;
        await sync.AskOnce(CancellationToken.None);
        Assert.EndsWith("/pin-unlock", _server.Paths[0]);
        Assert.Equal([TrayMessageKind.@lock], _tray.Sent.Select(m => m.Kind));
    }

    // Mutant: look whether protection has ended, and send the lock a moment later without holding the end back.
    [Fact]
    public async Task ALockNeverReachesTheTrayAfterTheEnd()
    {
        using var store = Store();
        var sync = await AllOn(store);
        _server.RulesAnswer = (428, $$"""{"error":"parental_consent_required",{{Mark}}}""");
        _server.CommandsAnswer = (200, """[{"id":"c","type":"lock"}]""");
        var end = Task.CompletedTask;
        _tray.BeforeLock = () =>
        {
            _tray.BeforeLock = null;
            end = Task.Run(() => sync.Tick(CancellationToken.None));
            end.Wait(TimeSpan.FromSeconds(1)); // it gets every chance to come first
        };
        await sync.AskOnce(CancellationToken.None);
        await end;
        _web!.Tick(DateTime.UtcNow);
        Assert.Equal([TrayMessageKind.@lock, TrayMessageKind.unlock], _tray.Sent.Select(m => m.Kind));
        AssertFree(store);
    }

    // Mutant: leave the field for the tray open to the server's rules.
    [Fact]
    public async Task RulesFromTheServerCannotCarryTheTraysField()
    {
        using var store = Store();
        var sync = await AllOn(store);
        _server.RulesAnswer = (200, Rules.Replace("{\"service\"", "{\"localProtectionEnded\":true,\"service\""));
        await Tick(sync);
        AssertHeld(store);
    }

    // Mutant: drop release=1, and the server keeps the parent's Unlock waiting for ever.
    [Fact]
    public async Task TheCommandReadSaysThatThisBuildRunsTheSafeCommands()
    {
        using var store = Store();
        await AllOn(store);
        Assert.Contains(_server.Paths, p => p.EndsWith("/commands?ack=bonus_time&release=1&wait=1"));
    }

    [Fact]
    public async Task AnotherFamilyStartsWithProtection()
    {
        using var store = Store();
        var sync = await AllOn(store);
        _server.RulesAnswer = (428, $$"""{ {{Mark}} }""");
        await Tick(sync);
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
                await Tick(sync);
                Assert.True(store.ServicePaused);
                Assert.False(store.ProtectionEnded);
            }
            _server.RulesAnswer = (428, $$"""{ {{Mark}} }""");
            await Tick(sync);
            AssertFree(store);
            _server.RulesAnswer = (200, paused);
            await Tick(sync);
            store.SetPaused(true);
            _web!.Tick(DateTime.UtcNow);
            AssertFree(store);
        }
        using var again = Store();
        AssertFree(again);
        again.Sync(new RuleSetDto { Service = "running", ServiceVersion = 10, WebFilter = new WebFilterRuleDto { BlockedDomains = ["bad.example"] } });
        Assert.False(again.ProtectionEnded);
        Assert.False(again.ServicePaused);
        Assert.True(again.ShouldBlock("bad.example"));
    }

    // Mutants: say that the filter runs after the end; leave the status as it was when protection is back.
    [Fact]
    public void TheStatusFileSaysThatNoFilterRunsAfterTheEnd()
    {
        using var store = Store();
        Sync(store);
        bool Runs()
        {
            _web!.Tick(DateTime.UtcNow);
            return AgentStatus.Read(Path.Combine(_dir, "status.json"))!.FilterRunning;
        }
        Assert.True(Runs());
        store.EndProtection();
        Assert.False(Runs());
        store.SetPaused(false);
        Assert.False(Runs());
        store.Sync(new RuleSetDto { Service = "running", ServiceVersion = 1, WebFilter = new WebFilterRuleDto() });
        Assert.True(Runs());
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
        public int PinStatus { get; set; } = 404;
        public List<string> Paths { get; } = [];

        /// <summary>What happens while the rules are on their way.</summary>
        public Func<Task>? BeforeRules { get; set; }

        protected override async Task<HttpResponseMessage> SendAsync(HttpRequestMessage request, CancellationToken cancellationToken)
        {
            var path = request.RequestUri!.PathAndQuery;
            Paths.Add(path);
            if (path.StartsWith("/v1/rules/") && BeforeRules is { } meanwhile) await meanwhile();
            var answer = path.StartsWith("/v1/rules/") ? RulesAnswer : path.Contains("/commands") ? CommandsAnswer
                : (path.Contains("/pin-") ? PinStatus : 404, "");
            if (answer is not { } found) throw new HttpRequestException("no network");
            return new HttpResponseMessage((HttpStatusCode)found.Status)
            {
                Content = new StringContent(found.Body, System.Text.Encoding.UTF8, "application/json"),
            };
        }
    }

    /// <summary>Saves restrictions as the real tray worker does.</summary>
    private sealed class Tray : ITrayCommandSink
    {
        public DesktopRestrictionState Restrictions { get; set; } = new();
        public List<TrayMessage> Sent { get; } = [];
        public PinOpenings? Openings { get; set; }

        /// <summary>What happens at the moment in which a lock is on its way to the tray.</summary>
        public Action? BeforeLock { get; set; }

        public Task SendAsync(TrayMessage message, CancellationToken cancellationToken = default)
        {
            if (message.Kind == TrayMessageKind.@lock) BeforeLock?.Invoke();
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
