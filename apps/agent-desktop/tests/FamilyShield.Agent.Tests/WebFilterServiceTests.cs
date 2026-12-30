using FamilyShield.Agent.Services;
using Microsoft.Extensions.Logging;
using Microsoft.Extensions.Logging.Abstractions;
using Xunit;

namespace FamilyShield.Agent.Tests;

/// <summary>
/// #624: when the filter runs, when it lets go, and what the parent hears. A pause of the family's plan: ServicePauseProxyTests.
/// </summary>
public sealed class WebFilterServiceTests : IDisposable
{
    private static readonly DateTime Now = new(2026, 12, 24, 12, 0, 0, DateTimeKind.Utc);

    private readonly string _dir = Path.Combine(Path.GetTempPath(), "familyshield-tests", Guid.NewGuid().ToString("N"));
    private readonly LocalRuleStore _store;
    private readonly FakeApi _api = new();
    private readonly FakeFilter _filter = new();
    private readonly WebFilterService _service;

    public WebFilterServiceTests()
    {
        _store = new LocalRuleStore(NullLogger<LocalRuleStore>.Instance,
            Path.Combine(_dir, "agent.db"), Path.Combine(_dir, "status.json"));
        _service = Service(new AgentConfig { ChildId = "child-1", DeviceId = "device-1" });
    }

    private WebFilterService Service(AgentConfig config) => _filter.Service(_store, _api, config);

    // Mutants: keep the filter on while the plan is paused or after the end; do not come back; call our own step a bypass.
    [Fact]
    public void TheFilterFollowsThePlanAndTheEndOfProtection()
    {
        _service.Tick(Now);
        Assert.True(_filter.On);
        Assert.True(AgentStatus.Read(Path.Combine(_dir, "status.json"))!.FilterRunning);

        _store.Sync(new RuleSetDto { Service = "paused", ServiceVersion = 1 });
        _service.Tick(Now);
        Assert.True(_filter.Off);
        Assert.False(AgentStatus.Read(Path.Combine(_dir, "status.json"))!.FilterRunning);
        Assert.Null(_filter.Computer.Registry.Get(BrowserPolicies.Chrome, "DnsOverHttpsMode"));

        _store.Sync(new RuleSetDto { Service = "running", ServiceVersion = 2 });
        _service.Tick(Now);
        Assert.True(_filter.On);

        _store.EndProtection();
        _service.Tick(Now);
        Assert.True(_filter.Off);
        Assert.Empty(_api.Alerts);
    }

    // #624, an update. Mutants: end the hold with the old service; end it before the new filter answers; never end it.
    [Fact]
    public void TheHoldOfAnUpdateStaysUntilTheNextFilterAnswers()
    {
        _service.Tick(Now);
        _service.HoldForUpdate();
        _service.Tick(Now.AddSeconds(10)); // Windows Installer has not stopped the old service yet
        Assert.True(_filter.Firewall.Held);
        _filter.Controller.Suspend();
        Assert.True(_filter.Firewall.Held);

        using var next = new WebFilterService(NullLogger<WebFilterService>.Instance, _store, _api,
            new AgentConfig { ChildId = "child-1", DeviceId = "device-1" }, _filter.NewController(out _), () => { });
        _filter.Computer.Log.Clear();
        _filter.Firewall.EndsRefused = 1;
        next.Tick(Now.AddMinutes(1));
        Assert.True(_filter.On);
        Assert.True(_filter.Firewall.Held);
        next.Tick(Now.AddMinutes(1).AddSeconds(10));
        Assert.False(_filter.Firewall.Held);
        var log = _filter.Computer.Log;
        Assert.True(log.IndexOf("firewall on") >= 0 && log.IndexOf("firewall on") < log.IndexOf("hold off"));
        Assert.Empty(_api.Alerts);
    }

    // The updater is still there when the filter has stopped. Mutant: say nothing, and the update begins without a hold.
    [Fact]
    public async Task AFilterThatHasStoppedTakesNoHoldForAnUpdate()
    {
        await _service.StartAsync(CancellationToken.None);
        var watch = System.Diagnostics.Stopwatch.StartNew();
        while (!_filter.On && watch.Elapsed < TimeSpan.FromSeconds(10)) await Task.Delay(20);
        Assert.True(_filter.On);
        await _service.StopAsync(CancellationToken.None);

        Assert.Throws<InvalidOperationException>(_service.HoldForUpdate);
        Assert.False(_filter.Firewall.Held);
    }

    // Mutants: open the computer at the first failure; keep it without internet when the new filter can't run at all; tell
    // the parent before the computer is open, or not again after that alert was lost.
    [Fact]
    public void AFilterThatCannotRunAfterAnUpdateOpensTheComputerAtTheSecondTry()
    {
        _filter.Firewall.Held = true;
        _filter.Server.Fails = new InvalidOperationException("made up");
        _api.HeldByUpdate = () => _filter.Firewall.Held;
        _service.Tick(Now);
        Assert.True(_filter.Firewall.Held);
        _api.Alerts.Clear(); // lost: nobody could reach the server
        _service.Tick(Now + WebFilterService.RetryAfterFailure);
        Assert.False(_filter.Firewall.Held);
        Assert.Equal("proxy_failed", Assert.Single(_api.Alerts).Metadata!["type"]);
        _service.Tick(Now + 2 * WebFilterService.RetryAfterFailure);
        Assert.Single(_api.Alerts); // that one arrived
    }

    // A new version that crashes at each start, before its second failure. Mutants: keep the count only in the process; give the
    // internet back at the first or second start; never; open the computer and tell nobody; count without an update.
    [Fact]
    public void ANewVersionThatCrashesAtEachStartGivesTheInternetBackAtTheThird()
    {
        var starts = new UpdateStarts(_filter.Computer.Registry);
        Assert.False(starts.Count());
        Assert.Null(_filter.Computer.Registry.Get(UpdateStarts.KeyPath, UpdateStarts.ValueName));

        _service.Tick(Now);
        _service.HoldForUpdate();
        _filter.Controller.Suspend();
        _filter.Server.Fails = new InvalidOperationException("made up");
        for (var start = 1; start <= 4; start++)
        {
            // As the program does it at its very start, and then a new process.
            if (starts.Count()) _filter.Firewall.EndHold();
            using var next = new WebFilterService(NullLogger<WebFilterService>.Instance, _store, _api,
                new AgentConfig { ChildId = "child-1", DeviceId = "device-1" }, _filter.NewController(out _), () => { });
            _api.Alerts.Clear();
            next.LookAtEarlierStarts(Now.AddMinutes(start));
            Assert.Equal(start < 3, _filter.Firewall.Held);
            Assert.Equal(start < 3 ? 0 : 1, _api.Alerts.Count);
            if (start == 4)
            {
                _filter.Server.Fails = null;
                next.Tick(Now.AddMinutes(start));
                Assert.True(_filter.On);
            }
        }
        // The filter answered, so nothing is counted any more.
        Assert.Null(_filter.Computer.Registry.Get(UpdateStarts.KeyPath, UpdateStarts.ValueName));
        Assert.False(starts.TooMany);
    }

    // Whoever reads the log can see whether the parent was told. Mutants: say nothing; say it at every try.
    [Fact]
    public void ANoticeThatDidNotArriveIsWrittenDownOnce()
    {
        var log = new Lines();
        _filter.Server.Fails = new InvalidOperationException("made up");
        using var service = new WebFilterService(log, _store, _api,
            new AgentConfig { ChildId = "child-1", DeviceId = "device-1" }, _filter.Controller, () => { });
        _api.Offline = true;
        service.Tick(Now);
        service.Tick(Now.AddMinutes(2));
        Assert.Equal(2, _api.Alerts.Count);
        Assert.Single(log.Written, line => line.StartsWith("A notice to the parent did not arrive", StringComparison.Ordinal));
        Assert.DoesNotContain("The notice to the parent has arrived now", log.Written);
        _api.Offline = false;
        service.Tick(Now.AddMinutes(4));
        Assert.Single(log.Written, line => line == "The notice to the parent has arrived now");
    }

    private sealed class Lines : ILogger<WebFilterService>
    {
        public System.Collections.Concurrent.ConcurrentQueue<string> Written { get; } = new();
        public IDisposable? BeginScope<TState>(TState state) where TState : notnull => null;
        public bool IsEnabled(LogLevel logLevel) => true;
        public void Log<TState>(LogLevel logLevel, EventId eventId, TState state, Exception? exception,
            Func<TState, Exception?, string> formatter) => Written.Enqueue(formatter(state, exception));
    }

    // Mutant: a count that somebody damaged counts as none, and the computer stays without internet.
    [Fact]
    public void ADamagedCountGivesTheInternetBack()
    {
        var starts = new UpdateStarts(_filter.Computer.Registry);
        _filter.Computer.Registry.Set(UpdateStarts.KeyPath, UpdateStarts.ValueName, "made up");
        Assert.True(starts.TooMany);
        Assert.True(starts.Count());
    }

    // Mutant: wait for the updater's word for ever, and an update that never came leaves its rules in Windows.
    [Fact]
    public void AnUpdateThatNeverComesEndsAfterTenMinutes()
    {
        var time = TimeSpan.FromHours(3);
        _service.Uptime = () => time;
        _service.Tick(Now);
        _service.HoldForUpdate();
        time += WebFilterService.LongestUpdate - TimeSpan.FromSeconds(1);
        _service.Tick(Now.AddMinutes(1));
        Assert.True(_filter.Firewall.Held);
        time += TimeSpan.FromSeconds(1);
        _service.Tick(Now.AddMinutes(2));
        Assert.False(_filter.Firewall.Held);
        Assert.True(_filter.On);
    }

    // Mutants: update without a hold; hold a computer that has no filter; keep the hold when the update hasn't come.
    [Fact]
    public void WithoutAHoldThereIsNoUpdateAndWithoutAnUpdateNoHold()
    {
        _service.HoldForUpdate();
        Assert.False(_filter.Firewall.Held);

        _service.Tick(Now);
        _filter.Firewall.HoldFails = true;
        Assert.Throws<InvalidOperationException>(_service.HoldForUpdate);
        _filter.Firewall.HoldFails = false;
        _service.HoldForUpdate();
        _service.UpdateIsOver();
        _service.Tick(Now.AddSeconds(10));
        Assert.False(_filter.Firewall.Held);

        // The plan is paused while the update runs, or an unpaired service cleans up.
        _service.HoldForUpdate();
        _store.Sync(new RuleSetDto { Service = "paused", ServiceVersion = 1 });
        _service.Tick(Now.AddSeconds(20));
        Assert.False(_filter.Firewall.Held);
    }

    // Mutant: skip the event, and a pause waits for the next check.
    [Fact]
    public void EveryRuleChangeWakesTheFilterWithTheNewRules()
    {
        var woken = 0;
        _store.FilterChanged += () => woken++;
        _store.Sync(new RuleSetDto { WebFilter = new WebFilterRuleDto { BlockedDomains = ["bad.example"] } });
        Assert.Equal(DnsAction.Sink, _store.FilterTable(null).Decide("bad.example").Action);
        _store.SetPaused(true);
        Assert.Equal(DnsAction.NxDomain, _store.FilterTable(null).Decide("other.example").Action);
        _store.SetPaused(false);
        _store.SyncBlocklists(new BlocklistPackDto { Version = 1, Categories = [] });
        _store.EndProtection();
        Assert.Equal(DnsAction.Forward, _store.FilterTable(null).Decide("bad.example").Action);
        Assert.Equal(5, woken);
    }

    // Mutants: block a category the parent did not choose; miss one that is chosen.
    [Fact]
    public void OnlyChosenCategoriesAreInTheTable()
    {
        _store.Sync(new RuleSetDto { WebFilter = new WebFilterRuleDto { BlockedCategories = ["gambling"] } });
        _store.SyncBlocklists(new BlocklistPackDto
        {
            Version = 1,
            Categories =
            [
                new BlocklistCategoryDto { Category = "gambling", Domains = ["casino.example"] },
                new BlocklistCategoryDto { Category = "dating", Domains = ["dating.example"] },
            ],
        });
        Assert.Equal("category:gambling", _store.FilterTable(null).Decide("casino.example").Reason);
        Assert.Equal(DnsAction.Forward, _store.FilterTable(null).Decide("dating.example").Action);
    }

    // Mutants: clean up before the filter starts; clean up in the same loop, so that new rules wait for it.
    [Fact]
    public async Task ACleanUpThatTakesForeverHoldsNothingUp()
    {
        using var cleaning = new ManualResetEventSlim();
        using var finish = new ManualResetEventSlim();
        var onBeforeCleaning = false;
        using var service = _filter.Service(_store, _api, new AgentConfig { ChildId = "child-1", DeviceId = "device-1" }, () =>
        {
            onBeforeCleaning = _filter.On;
            cleaning.Set();
            finish.Wait();
        });
        await service.StartAsync(CancellationToken.None);
        try
        {
            Assert.True(cleaning.Wait(TimeSpan.FromSeconds(20)));
            Assert.True(onBeforeCleaning);
            _store.Sync(new RuleSetDto { Service = "paused", ServiceVersion = 1 });
            Assert.True(SpinWait.SpinUntil(() => _filter.Off, TimeSpan.FromSeconds(5)));
        }
        finally
        {
            finish.Set();
            await service.StopAsync(CancellationToken.None);
        }
    }

    // Mutants: stay half on after a failure; retry at every check; tell the parent nothing, or every minute.
    [Theory]
    [InlineData("port")]
    [InlineData("silent")]
    [InlineData("firewall")]
    [InlineData("dns")]
    public void WhenTheFilterCannotRunTheComputerStaysOpenAndTheParentIsTold(string part)
    {
        if (part == "port") _filter.Server.Fails = new InvalidOperationException("in use");
        if (part == "silent") _filter.Server.Silent = true;
        if (part == "firewall") _filter.Firewall.Fails = new InvalidOperationException("refused");
        if (part == "dns") _filter.Computer.Refuses = _ => true;
        _service.Tick(Now);
        Assert.True(_filter.Off);
        var alert = Assert.Single(_api.Alerts);
        Assert.Equal(("tamper", "warning", "proxy_failed"), (alert.Category, alert.Severity, alert.Metadata!["type"]));

        _filter.Server.Fails = _filter.Firewall.Fails = null;
        _filter.Server.Silent = false;
        _filter.Computer.Refuses = _ => false;
        _service.Tick(Now.AddSeconds(30));
        Assert.True(_filter.Off);
        _service.Tick(Now.AddSeconds(61));
        Assert.True(_filter.On);
        Assert.Single(_api.Alerts);
    }

    // Another program can hold the port at the first start, when there may be no network either. Mutants: count an alert
    // that did not arrive; send it again after it did.
    [Fact]
    public void AnAlertThatDidNotArriveIsSentAgainAtTheNextTry()
    {
        _filter.Server.Fails = new InvalidOperationException("in use");
        _api.Offline = true;
        _service.Tick(Now);
        _service.Tick(Now.AddMinutes(2));
        Assert.Equal(2, _api.Alerts.Count);
        _api.Offline = false;
        _service.Tick(Now.AddMinutes(4));
        Assert.Equal(3, _api.Alerts.Count);
        _service.Tick(Now.AddMinutes(6));
        Assert.Equal(3, _api.Alerts.Count);
        Assert.All(_api.Alerts, alert => Assert.Equal("proxy_failed", alert.Metadata!["type"]));
    }

    // Mutants: no alert; an alert at every check; the words of the old proxy.
    [Fact]
    public void ABypassIsRepairedAndToldOnceAnHour()
    {
        _service.Tick(Now);
        for (var minute = 1; minute <= 3; minute++)
        {
            _filter.Firewall.Active = false;
            _service.Tick(Now.AddMinutes(minute));
            Assert.True(_filter.On);
        }
        var alert = Assert.Single(_api.Alerts);
        Assert.Equal(("tamper", "critical", "proxy_disabled"), (alert.Category, alert.Severity, alert.Metadata!["type"]));
        Assert.Equal("Web filter was bypassed", alert.Title);
        Assert.DoesNotContain("proxy", alert.Body);
        _filter.Firewall.Active = false;
        _service.Tick(Now.AddMinutes(62));
        Assert.Equal(2, _api.Alerts.Count);
    }

    // The settings are back at once, so nothing else would send it later. Mutants: count an alert that did not arrive; try
    // at every check; send it again after it did arrive; keep it over a pause of the plan (#2024).
    [Theory]
    [InlineData(false)]
    [InlineData(true)]
    public void ABypassAlertThatDidNotArriveIsSentAgain(bool pausedMeanwhile)
    {
        _service.Tick(Now);
        _api.Offline = true;
        _filter.Firewall.Active = false;
        _service.Tick(Now.AddMinutes(1));
        _service.Tick(Now.AddMinutes(1).AddSeconds(30));
        Assert.Single(_api.Alerts);
        if (pausedMeanwhile)
        {
            _store.Sync(new RuleSetDto { Service = "paused", ServiceVersion = 1 });
            _service.Tick(Now.AddMinutes(2));
            _store.Sync(new RuleSetDto { Service = "running", ServiceVersion = 2 });
        }
        _api.Offline = false;
        _service.Tick(Now.AddMinutes(3));
        _service.Tick(Now.AddMinutes(5));
        Assert.Equal(pausedMeanwhile ? 1 : 2, _api.Alerts.Count);
        Assert.All(_api.Alerts, alert => Assert.Equal("proxy_disabled", alert.Metadata!["type"]));
    }

    // The same alert, but the server's answer comes late (#2024). The last row shows that a held answer does reach the
    // filter. Mutants: let an answer from before the pause count after it, or count it as a failure;
    // keep a failure from before the pause; never send again.
    [Theory]
    [InlineData("pause, failed", 1)]
    [InlineData("failed, pause", 1)]
    [InlineData("pause, arrived", 1)]
    [InlineData("failed", 2)]
    public void AnAnswerThatComesAfterAPauseChangesNothing(string order, int attempts)
    {
        var context = SynchronizationContext.Current;
        // Without a context the filter's own code runs inside SetResult, so it is done when SetResult returns.
        SynchronizationContext.SetSynchronizationContext(null);
        try
        {
            _service.Tick(Now);
            var answer = _api.Held = new TaskCompletionSource<bool>();
            _filter.Firewall.Active = false;
            _service.Tick(Now.AddMinutes(1));
            Assert.Single(_api.Alerts);
            _api.Held = null;
            foreach (var step in order.Split(", "))
            {
                if (step != "pause")
                {
                    answer.SetResult(step == "arrived");
                    continue;
                }
                _store.Sync(new RuleSetDto { Service = "paused", ServiceVersion = 1 });
                _service.Tick(Now.AddMinutes(2));
                Assert.True(_filter.Off);
            }
            _store.Sync(new RuleSetDto { Service = "running", ServiceVersion = 2 });
            _service.Tick(Now.AddMinutes(3));
            _service.Tick(Now.AddMinutes(5));
            Assert.True(_filter.On);
            Assert.Equal(attempts, _api.Alerts.Count);
            Assert.All(_api.Alerts, alert => Assert.Equal("proxy_disabled", alert.Metadata!["type"]));
        }
        finally
        {
            SynchronizationContext.SetSynchronizationContext(context);
        }
    }

    // Something new of the same kind within the hour, after a pause (#2024). Mutants: keep the hour for an alert that never
    // arrived; forget it for one that did; let the second check of the same pause forget that it arrived.
    [Theory]
    [InlineData("failed, pause", 2, false)]
    [InlineData("arrived, pause", 1, false)]
    [InlineData("pause", 2, false)]
    [InlineData("pause, failed", 2, false)]
    [InlineData("pause, arrived", 2, false)]
    [InlineData("failed, pause", 2, true)]
    [InlineData("arrived, pause", 1, true)]
    [InlineData("pause", 2, true)]
    [InlineData("pause, failed", 2, true)]
    [InlineData("pause, arrived", 2, true)]
    public void OnlyAnAlertThatArrivedUsesUpTheHour(string order, int alerts, bool cannotRun) => WithoutAContext(() =>
    {
        _service.Tick(Now);
        var answer = _api.Held = new TaskCompletionSource<bool>();
        Trouble(cannotRun, Now.AddMinutes(1));
        _api.Held = null;
        foreach (var step in order.Split(", "))
        {
            if (step == "pause") Pause(Now.AddMinutes(2));
            else answer.SetResult(step == "arrived");
        }
        Resume(Now.AddMinutes(3));
        Assert.Single(_api.Alerts); // nothing new has happened yet
        Trouble(cannotRun, Now.AddMinutes(4));
        Assert.Equal(alerts, _api.Alerts.Count);
        Trouble(cannotRun, Now.AddMinutes(6));
        Assert.Equal(alerts, _api.Alerts.Count);
        Assert.All(_api.Alerts, alert => Assert.Equal(cannotRun ? "proxy_failed" : "proxy_disabled", alert.Metadata!["type"]));
    });

    // #2024. An alert waits to be sent again, and a pause begins during the very check that would send it. Mutants: take the
    // skipped one for one that arrived, and the hour is used up; take it for one that failed, and it goes after the pause.
    [Theory]
    [InlineData(true)]
    [InlineData(false)]
    public void AnAlertThatIsSkippedForAPauseNeitherUsesUpTheHourNorGoesLater(bool checkedDuringThePause)
    {
        _service.Tick(Now.AddMinutes(-1));
        _api.Offline = true;
        Trouble(cannotRun: false, Now);
        Assert.Single(_api.Alerts);
        _api.Offline = false;

        _filter.Firewall.Checked = () => _store.Sync(new RuleSetDto { Service = "paused", ServiceVersion = 1 });
        _service.Tick(Now.AddMinutes(1));
        _filter.Firewall.Checked = null;
        Assert.True(_store.ServicePaused);
        Assert.Single(_api.Alerts);

        if (checkedDuringThePause) Pause(Now.AddMinutes(2));
        Resume(Now.AddMinutes(3));
        Assert.Single(_api.Alerts);
        Trouble(cannotRun: false, Now.AddMinutes(3).AddSeconds(10));
        Assert.Equal(2, _api.Alerts.Count);
        Assert.All(_api.Alerts, alert => Assert.Equal("proxy_disabled", alert.Metadata!["type"]));
    }

    // #2024. Mutant: keep the hour for the alert that never arrived, and the parent does not hear of it after the pause.
    [Fact]
    public void AFilterThatStillCannotRunAfterAPauseIsToldAtOnce()
    {
        _filter.Firewall.Fails = new InvalidOperationException("refused");
        _api.Offline = true;
        _service.Tick(Now);
        Assert.Single(_api.Alerts);
        Pause(Now.AddMinutes(1));
        _api.Offline = false;
        _store.Sync(new RuleSetDto { Service = "running", ServiceVersion = 2 });
        _service.Tick(Now.AddMinutes(2));
        Assert.Equal(2, _api.Alerts.Count);
        _service.Tick(Now.AddMinutes(4));
        Assert.Equal(2, _api.Alerts.Count);
        Assert.All(_api.Alerts, alert => Assert.Equal("proxy_failed", alert.Metadata!["type"]));
    }

    // The new alert is answered first and the one from before the pause after it, the other way round. Mutant: let any
    // answer speak for the latest alert.
    [Theory]
    [InlineData(true, false)]
    [InlineData(false, false)]
    [InlineData(true, true)]
    [InlineData(false, true)]
    public void AnOldAnswerNeverSpeaksForANewAlert(bool newArrives, bool cannotRun) => WithoutAContext(() =>
    {
        _service.Tick(Now);
        var old = _api.Held = new TaskCompletionSource<bool>();
        Trouble(cannotRun, Now.AddMinutes(1));
        Pause(Now.AddMinutes(2));
        Resume(Now.AddMinutes(3));
        var fresh = _api.Held = new TaskCompletionSource<bool>();
        Trouble(cannotRun, Now.AddMinutes(4));
        Assert.Equal(2, _api.Alerts.Count);
        _api.Held = null;
        fresh.SetResult(newArrives);
        old.SetResult(!newArrives);

        // One that failed goes again after a minute; one that arrived keeps its whole hour.
        Trouble(cannotRun, Now.AddMinutes(6));
        Assert.Equal(newArrives ? 2 : 3, _api.Alerts.Count);
        if (!newArrives) return;
        Trouble(cannotRun, Now.AddMinutes(63));
        Assert.Equal(2, _api.Alerts.Count);
        Trouble(cannotRun, Now.AddMinutes(65));
        Assert.Equal(3, _api.Alerts.Count);
    });

    /// <summary>Somebody takes the rule away. It comes back, or it cannot and the filter does not run.</summary>
    private void Trouble(bool cannotRun, DateTime at)
    {
        _filter.Firewall.Active = false;
        _filter.Firewall.Fails = cannotRun ? new InvalidOperationException("refused") : null;
        _service.Tick(at);
        _filter.Firewall.Fails = null;
    }

    /// <summary>The check runs again and again during a pause, so here it runs twice.</summary>
    private void Pause(DateTime at)
    {
        _store.Sync(new RuleSetDto { Service = "paused", ServiceVersion = 1 });
        _service.Tick(at);
        _service.Tick(at.AddSeconds(30));
        Assert.True(_filter.Off);
    }

    private void Resume(DateTime at)
    {
        _store.Sync(new RuleSetDto { Service = "running", ServiceVersion = 2 });
        _service.Tick(at);
        Assert.True(_filter.On);
    }

    /// <summary>The filter's own code then runs inside SetResult, so it is done when SetResult returns.</summary>
    private static void WithoutAContext(Action test)
    {
        var context = SynchronizationContext.Current;
        SynchronizationContext.SetSynchronizationContext(null);
        try
        {
            test();
        }
        finally
        {
            SynchronizationContext.SetSynchronizationContext(context);
        }
    }

    // #2024. Mutant: count a bypass that nobody was told, because the pause began during the check, as this hour's.
    [Fact]
    public void ABypassFoundWhileThePauseBeginsDoesNotUseUpTheHour()
    {
        _service.Tick(Now);
        _filter.Computer.Registry.Set(FakeComputer.Key4 + FakeComputer.Wifi, "NameServer", "");
        _filter.Computer.Refuses = _ =>
        {
            _store.Sync(new RuleSetDto { Service = "paused", ServiceVersion = 1 });
            return false;
        };
        _service.Tick(Now.AddMinutes(1));
        Assert.True(_store.ServicePaused);
        Assert.Empty(_api.Alerts);

        _filter.Computer.Refuses = _ => false;
        _store.Sync(new RuleSetDto { Service = "running", ServiceVersion = 2 });
        _service.Tick(Now.AddMinutes(2));
        Assert.Empty(_api.Alerts);
        _filter.Firewall.Active = false;
        _service.Tick(Now.AddMinutes(3));
        Assert.Equal("proxy_disabled", Assert.Single(_api.Alerts).Metadata!["type"]);
    }

    [Fact]
    public void AComputerWithTheFilterSwitchedOffForTestsIsNotTouched()
    {
        Service(new AgentConfig { ChildId = "child-1", DeviceId = "device-1", EnforceWebFilter = false }).Tick(Now);
        Assert.Empty(_filter.Computer.Log);
        Assert.Empty(_filter.Computer.Registry.Writes);
        Assert.Empty(_api.Alerts);
    }

    private Task Visit(string host, DateTime now) => _service.ObserveAsync(_store.FilterTable(null).Decide(host), host, now);

    private void Rules(bool siteNames) => _store.Sync(new RuleSetDto
    {
        SiteNames = siteNames,
        WebFilter = new WebFilterRuleDto { BlockedDomains = ["bad.example", "worse.example", "strict.bing.com", "osratech.com"] },
    });

    // #1218, #1222. Mutants: send the name in the child's spelling; one alert a day; one alert for each question; a count
    // for all sites together; a count that starts again.
    [Fact]
    public async Task WithTheSwitchOnEachNewAttemptIsReportedWithTheSite()
    {
        Rules(siteNames: true);
        await Visit("WWW.Bad.Example.", Now);
        await Visit("www.bad.example", Now.AddMinutes(9));
        await Visit("worse.example", Now.AddMinutes(9));
        await Visit("www.bad.example", Now.AddMinutes(10));
        Assert.Equal([("www.bad.example", 1), ("worse.example", 1), ("www.bad.example", 2)],
            _api.Alerts.Select(a => ((string)a.Metadata!["domain"], a.AttemptCount!.Value)));
        Assert.All(_api.Alerts, a => Assert.Equal(("web_threat", "info"), (a.Category, a.Severity)));
        Assert.All(_api.Alerts, AssertBlockedSiteWords);
        Assert.Equal("domain:www.bad.example:2026-12-24", _api.Alerts[2].DedupeKey);
        await Visit("www.bad.example", Now.AddDays(1));
        Assert.Equal(1, _api.Alerts[3].AttemptCount);
    }

    // Mutants: treat a missing switch as on; name the site in the key, the reason or the text; count per site.
    [Theory]
    [InlineData("""{"siteNames":false,"webFilter":{"blockedDomains":["bad.example","worse.example"]}}""")]
    [InlineData("""{"webFilter":{"blockedDomains":["bad.example","worse.example"]}}""")]
    public async Task WithTheSwitchOffOrMissingNoNameLeavesTheComputer(string rules)
    {
        _store.Sync(System.Text.Json.JsonSerializer.Deserialize<RuleSetDto>(rules)!);
        await Visit("bad.example", Now);
        await Visit("worse.example", Now.AddMinutes(1));
        await Visit("worse.example", Now.AddMinutes(10));
        Assert.Equal([1, 2], _api.Alerts.Select(a => a.AttemptCount!.Value));
        Assert.All(_api.Alerts, a => Assert.Equal("web:2026-12-24", a.DedupeKey));
        Assert.All(_api.Alerts, AssertBlockedSiteWords);
        Assert.All(_api.Alerts, a => Assert.DoesNotContain("example", System.Text.Json.JsonSerializer.Serialize(a)));
    }

    // Mutants: words that say the child opened the page; the site's name in the title or the text.
    private static void AssertBlockedSiteWords(AlertDto alert)
    {
        Assert.Equal("Blocked site", alert.Title);
        Assert.Equal("This device tried to connect to a blocked site, and OSRA stopped it. This can happen in the background, even if nobody opened the page.", alert.Body);
    }

    // Mutant: report OSRA's own names or an enforcement host that a family's rule happens to block.
    [Theory]
    [InlineData(true)]
    [InlineData(false)]
    public async Task ANameThatSaysNothingAboutTheChildIsNeverReported(bool siteNames)
    {
        Rules(siteNames);
        await Visit("strict.bing.com", Now);
        await Visit("www.osratech.com", Now);
        Assert.Empty(_api.Alerts);
        Assert.True(DnsFilterTable.IsExcludedFromReports("connectivitycheck.gstatic.com"));
        Assert.False(DnsFilterTable.IsExcludedFromReports("notosratech.com"));
    }

    // The server ignores a count that is not higher than the last one. Mutants: keep the count in memory only; save the
    // name; carry the count over to another child.
    [Fact]
    public async Task TheCountOutlivesARestartWithoutTheNameInTheFile()
    {
        Rules(siteNames: true);
        await Visit("www.bad.example", Now);
        _store.Dispose();
        await using (var file = new FileStream(Path.Combine(_dir, "agent.db"), FileMode.Open, FileAccess.Read, FileShare.ReadWrite))
        {
            var bytes = new byte[file.Length];
            await file.ReadExactlyAsync(bytes);
            Assert.DoesNotContain("www.bad.example", System.Text.Encoding.UTF8.GetString(bytes));
        }
        using var again = new LocalRuleStore(NullLogger<LocalRuleStore>.Instance,
            Path.Combine(_dir, "agent.db"), Path.Combine(_dir, "status.json"));
        Assert.Equal(2, again.NextBlockedAttempt("www.bad.example", "2026-12-24"));
        again.CommitEnrollmentBoundary("another-child", hasFractionalCarry: false);
        Assert.Equal(1, again.NextBlockedAttempt("www.bad.example", "2026-12-24"));
    }

    // A closed internet is the parent's own choice. Mutant: report every name during a pause.
    [Fact]
    public async Task APauseIsNotReported()
    {
        await _service.ObserveAsync(new DnsFilterTable(paused: true).Decide("other.example"), "other.example", Now);
        Assert.Empty(_api.Alerts);
    }

    public void Dispose()
    {
        _store.Dispose();
        try
        {
            Directory.Delete(_dir, recursive: true);
        }
        catch (Exception)
        {
            // temp cleanup is best-effort
        }
    }

    private sealed class FakeApi() : ApiClient(new HttpClient(), new AgentConfig())
    {
        public List<AlertDto> Alerts { get; } = [];
        public bool Offline { get; set; }
        /// <summary>During the hold of an update Windows finds no server by its name.</summary>
        public Func<bool> HeldByUpdate { get; set; } = () => false;

        /// <summary>While set, the answer waits until the test gives it.</summary>
        public TaskCompletionSource<bool>? Held { get; set; }

        public override Task<bool> PostAlert(AlertDto alert, CancellationToken ct = default)
        {
            Alerts.Add(alert);
            return Held?.Task ?? Task.FromResult(!Offline && !HeldByUpdate());
        }
    }
}
