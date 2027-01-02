using System.Net.NetworkInformation;

namespace FamilyShield.Agent.Services;

/// <summary>
/// Runs the whole-computer web filter while this computer is paired (#624, ADR-0083). It replaces the proxy that only
/// reached the service's own account. It follows the family's rules at once, repairs what somebody changes, and opens
/// the computer when the filter itself cannot work.
/// </summary>
internal sealed class WebFilterService : BackgroundService
{
    internal static readonly TimeSpan CheckInterval = TimeSpan.FromSeconds(10);
    internal static readonly TimeSpan RetryAfterFailure = TimeSpan.FromMinutes(1);
    private static readonly TimeSpan OldSettingsInterval = TimeSpan.FromMinutes(1);
    private static readonly TimeSpan AlertInterval = TimeSpan.FromHours(1);
    private static readonly TimeSpan BlockedSiteQuiet = TimeSpan.FromMinutes(10);
    private const int MissedProbesBeforeOpening = 3;
    /// <summary>An update that hasn't stopped this service by then doesn't come any more.</summary>
    internal static readonly TimeSpan LongestUpdate = TimeSpan.FromMinutes(10);
    // The running clock, so that a changed date neither ends nor keeps it.
    internal Func<TimeSpan> Uptime = () => TimeSpan.FromMilliseconds(Environment.TickCount64);
    private readonly object _updateGate = new();
    private TimeSpan? _updateSince;
    private bool _ending;

    private readonly ILogger<WebFilterService> _log;
    private readonly LocalRuleStore _store;
    private readonly ApiClient _api;
    private readonly AgentConfig _config;
    private readonly WebFilterController _controller;
    private readonly Action _cleanOldSettings;
    private readonly HelplineAlertTracker _helplines = new();
    private readonly Dictionary<string, DateTime> _blockedReported = new(StringComparer.Ordinal);
    private readonly SemaphoreSlim _noticing = new(32);
    private readonly SemaphoreSlim _wake = new(0, 1);
    private DateTime _retryAtUtc = DateTime.MinValue;
    private readonly HourlyAlert _bypassed;
    private readonly HourlyAlert _cannotRun;
    private volatile bool _stoppedAnswering;
    private volatile bool _noticeLost;
    private int _failures;

    public WebFilterService(ILogger<WebFilterService> log, LocalRuleStore store, ApiClient api, AgentConfig config)
        : this(log, store, api, config, null, null)
    {
    }

    internal WebFilterService(ILogger<WebFilterService> log, LocalRuleStore store, ApiClient api, AgentConfig config,
        WebFilterController? controller, Action? cleanOldSettings)
    {
        _log = log;
        _store = store;
        _api = api;
        _config = config;
        _controller = controller ?? WebFilterController.ForWindows(log, Notice);
        _cleanOldSettings = cleanOldSettings ?? new OldProxyCleanup(new WindowsMachineRegistry(), log).Run;
        _bypassed = new HourlyAlert(() => PostTamper("critical", "Web filter was bypassed",
            "The web filter's settings were changed on this computer. OSRA has put them back.", "proxy_disabled"));
        _cannotRun = new HourlyAlert(() => PostTamper("warning", "Web filter failed to start",
            "The web filter could not run on this computer, so websites are not filtered until it can.", "proxy_failed"));
    }

    protected override async Task ExecuteAsync(CancellationToken stoppingToken)
    {
        // Everything below talks to Windows and may take a moment. The other workers start meanwhile.
        await Task.Yield();
        var watchdog = new Thread(() => Watch(stoppingToken)) { IsBackground = true, Name = "OSRA web filter check" };
        NetworkAddressChangedEventHandler onNetwork = (_, _) => Wake();
        _store.FilterChanged += Wake;
        NetworkChange.NetworkAddressChanged += onNetwork;
        try
        {
            watchdog.Start();
            LookAtEarlierStarts(DateTime.UtcNow);
            Tick(DateTime.UtcNow);
            // After the filter and beside it: what it reads is written by the accounts on this computer, and may be a lot.
            new Thread(() => CleanOldSettings(stoppingToken))
            {
                IsBackground = true, Name = "OSRA old filter clean-up", Priority = ThreadPriority.BelowNormal,
            }.Start();
            while (!stoppingToken.IsCancellationRequested)
            {
                Tick(DateTime.UtcNow);
                await _wake.WaitAsync(CheckInterval, stoppingToken);
            }
        }
        catch (OperationCanceledException)
        {
            // normal shutdown
        }
        finally
        {
            _store.FilterChanged -= Wake;
            NetworkChange.NetworkAddressChanged -= onNetwork;
            lock (_updateGate) _ending = true;
            Quietly(_controller.Suspend);
            _store.FilterRunning = false;
        }
    }

    /// <summary>A new version that crashed again and again could tell nobody. The start that gave the internet back does.</summary>
    internal void LookAtEarlierStarts(DateTime now)
    {
        if (!_config.EnforceWebFilter || _store.ServicePaused) return; // the first check takes everything away
        var many = true;
        Quietly(() => many = _controller.EndHoldAfterCrashes());
        if (!many) return;
        _log.LogError("After an update the web filter did not come on at the first starts. The rules of the update are gone");
        _cannotRun.Raise(now);
    }

    /// <summary>One check. Internal so that the whole decision can be tested without a computer's real settings.</summary>
    internal void Tick(DateTime now)
    {
        lock (_updateGate)
            if (_updateSince is { } since && Uptime() - since >= LongestUpdate) ForgetUpdate();
        // #2024 and the end of protection: nothing of the filter stays on the computer.
        if (!_config.EnforceWebFilter || _store.ServicePaused)
        {
            Quietly(_controller.Release);
            _store.FilterRunning = false;
            _stoppedAnswering = false;
            _retryAtUtc = DateTime.MinValue;
            _bypassed.Forget();
            _cannotRun.Forget();
            return;
        }

        if (_stoppedAnswering)
        {
            _stoppedAnswering = false;
            Fail(now, "the resolver stopped answering");
            return;
        }
        if (now < _retryAtUtc) return;

        try
        {
            var host = Uri.TryCreate(_config.ApiBase ?? AgentConfig.ProductionApiBase, UriKind.Absolute, out var api) ? api.Host : null;
            var tampered = _controller.Enforce(_store.FilterTable(host));
            _store.FilterRunning = true;
            _failures = 0;
            if (!tampered) _bypassed.SendAgainIfLost(now);
            else if (_bypassed.Raise(now)) _log.LogWarning("The web filter's settings were changed; they are back in place");
        }
        catch (Exception ex)
        {
            Fail(now, ex.Message);
        }
    }

    /// <summary>For the updater, directly before it hands over to Windows Installer. When it throws, there may be no update.</summary>
    internal void HoldForUpdate()
    {
        lock (_updateGate)
        {
            // The updater stops after the filter (DesktopRuntime.AddService). The rules of a hold would stay with nobody to end them.
            if (_ending) throw new InvalidOperationException("The web filter has begun to stop");
            _controller.HoldForUpdate();
            _updateSince = Uptime();
        }
    }

    /// <summary>For the updater, when this service still runs after its try.</summary>
    internal void UpdateIsOver()
    {
        lock (_updateGate) ForgetUpdate();
        Wake();
    }

    private void ForgetUpdate()
    {
        _updateSince = null;
        _controller.UpdateIsOver();
    }

    /// <summary>The computer keeps its internet without a filter, the parent is told, and it tries again later.</summary>
    private void Fail(DateTime now, string why)
    {
        _log.LogError("The web filter cannot run; this computer is open until it can: {Reason}", why);
        Quietly(_controller.Suspend);
        // After an update nobody can look a name up until the filter runs. One failure can be a slow start; the second one
        // opens the computer, and only then the parent can be told.
        if (++_failures >= 2) Quietly(_controller.EndHold);
        _store.FilterRunning = false;
        _retryAtUtc = now + RetryAfterFailure;
        _cannotRun.Raise(now);
    }

    /// <summary>What became of an alert. Skipped: the family's plan was paused at that moment, so it was not sent (#2024).</summary>
    private enum Sent
    {
        Arrived,
        Failed,
        Skipped,
    }

    /// <summary>
    /// At most once an hour. One that did not arrive does not count, and goes again after a minute: right after a start
    /// there may be no network yet.
    /// </summary>
    private sealed class HourlyAlert(Func<Task<Sent>> send)
    {
        private readonly object _gate = new();
        private DateTime _lastUtc = DateTime.MinValue;
        private bool _lost;
        private bool _arrived;
        private int _attempt;

        public bool Raise(DateTime now)
        {
            int attempt;
            lock (_gate)
            {
                if (now - _lastUtc < (_lost ? RetryAfterFailure : AlertInterval)) return false;
                _lastUtc = now;
                _lost = false;
                _arrived = false;
                attempt = ++_attempt;
            }
            _ = Send(attempt);
            return true;
        }

        public void SendAgainIfLost(DateTime now)
        {
            bool lost;
            lock (_gate) lost = _lost;
            if (lost) Raise(now);
        }

        /// <summary>
        /// #2024: what happened before a pause of the plan is not told after it. That includes an alert that is still on
        /// its way: its attempt ends here, so an answer that comes later changes nothing. An alert that has not arrived told
        /// nobody, so it does not use up the hour for what happens after the pause.
        /// </summary>
        public void Forget()
        {
            lock (_gate)
            {
                if (!_arrived) _lastUtc = DateTime.MinValue;
                _lost = false;
                _attempt++;
            }
        }

        private async Task Send(int attempt)
        {
            var sent = await send();
            lock (_gate)
            {
                if (attempt != _attempt) return;
                _arrived = sent == Sent.Arrived;
                _lost = sent == Sent.Failed;
                // Nobody was told, so the next one goes at once. This one does not go again: it is from before the pause.
                if (sent == Sent.Skipped) _lastUtc = DateTime.MinValue;
            }
        }
    }

    /// <summary>
    /// On its own thread, so it still works when everything else in the service has stopped. After three missed answers
    /// it takes the firewall rule away, and Windows uses the next DNS server.
    /// </summary>
    private void Watch(CancellationToken stop)
    {
        var missed = 0;
        while (!stop.WaitHandle.WaitOne(CheckInterval))
        {
            missed = _controller.Answers() ? 0 : missed + 1;
            if (missed < MissedProbesBeforeOpening) continue;
            missed = 0;
            _controller.OpenNow();
            _stoppedAnswering = true;
            Wake();
        }
    }

    private void CleanOldSettings(CancellationToken stop)
    {
        do Quietly(_cleanOldSettings);
        while (!stop.WaitHandle.WaitOne(OldSettingsInterval));
    }

    /// <summary>Called while a question is being answered, so it only starts the work, and not without end.</summary>
    private void Notice(DnsDecision decision, string asked)
    {
        if (!_noticing.Wait(0)) return;
        _ = Task.Run(async () =>
        {
            try
            {
                await ObserveAsync(decision, asked, DateTime.UtcNow);
            }
            catch (Exception ex)
            {
                _log.LogWarning("An alert from the web filter failed: {Error}", ex.GetType().Name);
            }
            finally
            {
                _noticing.Release();
            }
        });
    }

    /// <summary>
    /// The alerts for one DNS question. A helpline tells the parent which service, once a day each (#1811). A blocked
    /// site is reported as Android's <c>reportBlockedSite</c> does (#830, #1218, #1222).
    /// </summary>
    internal async Task ObserveAsync(DnsDecision decision, string asked, DateTime now)
    {
        if (_store.ServicePaused) return; // #2024: also for a question from just before the pause
        if (string.IsNullOrEmpty(_config.ChildId) || string.IsNullOrEmpty(_config.DeviceId)) return;
        if (decision.HelplineId is { } service)
        {
            await _helplines.TrySendOnceAsync(service, now, key => _api.PostAlert(new AlertDto
            {
                ChildId = _config.ChildId,
                DeviceId = _config.DeviceId,
                Severity = "warning",
                Category = "helpline_visit",
                Title = "Connection to a help or crisis service",
                // Not "visited": an app can connect in the background.
                Body = "This device tried to connect to a help or crisis service. This can happen in "
                    + "the background, even if nobody opened the page. This service always stays open.",
                Metadata = new Dictionary<string, object> { ["serviceId"] = service },
                DedupeKey = key,
            }));
        }
        else if (decision.Action == DnsAction.Sink && BlockedSite(decision, asked, now) is { } alert)
        {
            await _api.PostAlert(alert);
        }
    }

    /// <summary>
    /// One page is many DNS questions, so a site counts again only after ten minutes. The server alerts the parent for
    /// the first attempts and groups the later ones by the count. The site's name goes along only while the server's
    /// switch is on; otherwise all sites share one count and nothing names a site.
    /// </summary>
    private AlertDto? BlockedSite(DnsDecision decision, string asked, DateTime now)
    {
        var name = DnsFilterTable.Normalize(asked);
        if (DnsFilterTable.IsExcludedFromReports(name)) return null;
        // Read once, so that one alert is never half in each state.
        var named = _store.Current?.SiteNames ?? false;
        var key = named ? name : "";
        lock (_blockedReported)
        {
            if (_blockedReported.TryGetValue(key, out var last) && now - last < BlockedSiteQuiet) return null;
            foreach (var old in _blockedReported.Where(r => now - r.Value >= BlockedSiteQuiet).Select(r => r.Key).ToArray())
                _blockedReported.Remove(old);
            _blockedReported[key] = now;
        }
        var day = HelplinePolicy.FormatUtcDay(now);
        return new AlertDto
        {
            ChildId = _config.ChildId,
            DeviceId = _config.DeviceId,
            Severity = "info",
            Category = "web_threat",
            // The filter sees a question for a name, not that a person opened the page.
            Title = "Blocked site",
            Body = "This device tried to connect to a blocked site, and OSRA stopped it. This can happen in "
                + "the background, even if nobody opened the page.",
            Metadata = named
                ? new Dictionary<string, object> { ["domain"] = name, ["reason"] = decision.Reason }
                : new Dictionary<string, object> { ["reason"] = decision.Reason.Split(':')[0] },
            DedupeKey = named ? $"domain:{name}:{day}" : $"web:{day}",
            AttemptCount = _store.NextBlockedAttempt(key, day),
        };
    }

    private async Task<Sent> PostTamper(string severity, string title, string body, string type)
    {
        if (_store.ServicePaused) return Sent.Skipped; // #2024: the pause can begin while a check runs
        if (string.IsNullOrEmpty(_config.ChildId) || string.IsNullOrEmpty(_config.DeviceId)) return Sent.Arrived; // nobody to tell
        var arrived = await _api.PostAlert(new AlertDto
        {
            ChildId = _config.ChildId,
            DeviceId = _config.DeviceId,
            Severity = severity,
            Category = "tamper",
            Title = title,
            Body = body,
            Metadata = new Dictionary<string, object> { ["type"] = type },
        });
        // Once, and not at every try: a computer can be without a network for days.
        if (!arrived && !_noticeLost) _log.LogWarning("A notice to the parent did not arrive. It goes again at a later check");
        if (arrived && _noticeLost) _log.LogWarning("The notice to the parent has arrived now");
        _noticeLost = !arrived;
        return arrived ? Sent.Arrived : Sent.Failed;
    }

    private void Wake()
    {
        try
        {
            _wake.Release();
        }
        catch (SemaphoreFullException)
        {
            // A check is already on its way.
        }
    }

    private void Quietly(Action action)
    {
        try
        {
            action();
        }
        catch (Exception ex)
        {
            _log.LogError("A web filter step failed: {Error}", ex.Message);
        }
    }
}
