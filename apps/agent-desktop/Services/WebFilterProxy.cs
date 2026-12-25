using System.Net;
using System.Runtime.InteropServices;
using Microsoft.Win32;
using Titanium.Web.Proxy;
using Titanium.Web.Proxy.EventArguments;
using Titanium.Web.Proxy.Models;

namespace FamilyShield.Agent.Services;

/// <summary>Local explicit web proxy on 127.0.0.1:8877 that enforces the synced web-filter rules.</summary>
public sealed class WebFilterProxy : BackgroundService
{
    private const int Port = 8877;
    private const string RegistryPath = @"Software\Microsoft\Windows\CurrentVersion\Internet Settings";
    private const string BlockPageContentType = "text/html; charset=utf-8";

    private readonly ILogger<WebFilterProxy> _log;
    private readonly LocalRuleStore _store;
    private readonly ApiClient _api;
    private readonly AgentConfig _config;
    private ProxyServer? _proxy;
    private bool _registered;
    private object? _previousProxyEnable;
    private object? _previousProxyServer;
    private DateTime _lastBlockAlertUtc = DateTime.MinValue;
    private DateTime _lastProxyFailedAlertUtc = DateTime.MinValue;
    private readonly HelplineAlertTracker _helplineTracker = new();

    /// <summary>Creates the proxy service.</summary>
    public WebFilterProxy(ILogger<WebFilterProxy> log, LocalRuleStore store, ApiClient api, AgentConfig config)
    {
        _log = log;
        _store = store;
        _api = api;
        _config = config;
    }

    /// <summary>Starts the proxy, sets the WinINET system proxy, and waits until stopped; never throws.</summary>
    protected override async Task ExecuteAsync(CancellationToken stoppingToken)
    {
        try
        {
            try
            {
                StartProxy();
                // After the end the computer keeps its own setting; the next rules put ours back.
                if (!_store.ProtectionEnded) SetSystemProxy();
                // Feature #19: publish "proxy bound" so the RuleSyncService tamper check can tell
                // "child disabled the proxy" apart from "agent never started it".
                AgentStatus.ProxyRunning = true;
            }
            catch (Exception ex)
            {
                // NOTE: fail-open startup (QA baseline) — the worker keeps running even if the proxy
                // cannot bind or the registry is locked. Any system proxy set before the failure is
                // reverted so traffic is not black-holed by a dead 127.0.0.1:8877 endpoint, which
                // leaves the child UNFILTERED (loud error + status file record it). The spec's
                // fail-closed rule applies to the block path itself: blocked categories/domains are
                // denied — including over TLS while inspection is enabled and healthy — and HTTPS
                // cannot silently bypass filtering when FS_HTTPS_INSPECT=1 with a valid root CA.
                _log.LogError(ex, "WebFilterProxy could not start; reverting system proxy and continuing WITHOUT filtering");
                try
                {
                    RevertSystemProxy();
                }
                catch (Exception revertEx)
                {
                    _log.LogError(revertEx, "Failed to revert the system proxy after startup failure");
                }

                // Review #26: fail-open startup must also warn the parent — without it the child
                // browses unfiltered and the parent sees nothing. Throttled to one alert/hour.
                RaiseProxyFailedAlert();
            }

            AgentStatus.Write(_store.Paused, HttpsInterception.IsActive && _proxy is not null && !_store.ServicePaused);

            await Task.Delay(Timeout.Infinite, stoppingToken);
        }
        catch (OperationCanceledException)
        {
            // normal shutdown
        }
        catch (Exception ex)
        {
            _log.LogError(ex, "WebFilterProxy failed unexpectedly");
        }
        finally
        {
            AgentStatus.ProxyRunning = false;
            try
            {
                StopProxy();
            }
            catch (Exception ex)
            {
                _log.LogError(ex, "Failed to stop the proxy cleanly");
            }

            try
            {
                RevertSystemProxy();
            }
            catch (Exception ex)
            {
                _log.LogError(ex, "Failed to revert the system proxy");
            }

            AgentStatus.Write(_store.Paused, httpsInspect: false);
        }
    }

    private void StartProxy()
    {
        var proxy = new ProxyServer
        {
            ExceptionFunc = ex => _log.LogError(ex, "Proxy engine error"),
        };
        // Feature #3: TLS termination only when FS_HTTPS_INSPECT=1 AND the generated root CA
        // exists/is creatable. With decryptSsl off, HTTPS flows are tunnelled untouched and only
        // plain HTTP is filtered/logged (previous behavior).
        var decryptSsl = HttpsInterception.TryConfigureDecryption(proxy, warn: message => _log.LogWarning("{Message}", message));
        Attach(proxy, Port, decryptSsl);
        proxy.Start();
        _proxy = proxy;
        _log.LogInformation("WebFilterProxy listening on 127.0.0.1:{Port} (httpsInspect={HttpsInspect})", Port, decryptSsl);
    }

    /// <summary>
    /// Adds the filter and its endpoint. #2024: while the family's plan is paused a new HTTPS connection goes through
    /// untouched, so the browser gets the site's own certificate. Afterwards inspection is back only where it was on.
    /// </summary>
    internal ExplicitProxyEndPoint Attach(ProxyServer proxy, int port, bool decryptSsl)
    {
        proxy.BeforeRequest += OnBeforeRequest;
        var endPoint = new ExplicitProxyEndPoint(IPAddress.Loopback, port, decryptSsl);
        endPoint.BeforeTunnelConnectRequest += (_, e) =>
        {
            e.DecryptSsl = decryptSsl && !_store.ServicePaused;
            return Task.CompletedTask;
        };
        proxy.AddEndPoint(endPoint);
        return endPoint;
    }

    private void StopProxy()
    {
        var proxy = _proxy;
        _proxy = null;
        if (proxy is null) return;
        try
        {
            proxy.Stop();
        }
        finally
        {
            proxy.BeforeRequest -= OnBeforeRequest;
            proxy.Dispose();
        }
    }

    internal enum HelplineOrPauseOutcome
    {
        AllowHelpline,
        BlockPaused,
        ContinueToWebFilter,
    }

    private async Task OnBeforeRequest(object sender, SessionEventArgs e)
    {
        // #2024: also for a connection that was opened, and is still decrypted, from before the pause.
        if (_store.ServicePaused) return;
        try
        {
            var request = e.HttpClient.Request;
            var host = request.RequestUri?.Host ?? request.Host;
            var url = request.RequestUri?.AbsoluteUri ?? request.Url;
            if (string.IsNullOrWhiteSpace(host)) return;

            var (gateOutcome, _) = EvaluateHelplineOrPause(host, url, DateTime.UtcNow);
            if (gateOutcome == HelplineOrPauseOutcome.AllowHelpline)
            {
                return;
            }
            if (gateOutcome == HelplineOrPauseOutcome.BlockPaused)
            {
                e.Ok(AgentStrings.BuildBlockPageHtml(), new Dictionary<string, HttpHeader>
                {
                    ["Content-Type"] = new HttpHeader("Content-Type", BlockPageContentType),
                });
                return;
            }

            var category = _store.LookupCategory(host);
            var blocked = _store.ShouldBlock(host, url);

            if (!blocked)
            {
                if (SafeSearch.IsYouTubeHost(host))
                {
                    var ytMode = _store.Current?.YoutubeRestrictedMode ?? (_store.Current?.SafeSearchEnforced == true ? "strict" : "off");
                    var ytHeader = SafeSearch.GetYouTubeRestrictHeaderValue(ytMode);
                    if (ytHeader is not null)
                    {
                        request.Headers.AddHeader(new HttpHeader("YouTube-Restrict", ytHeader));
                        if (_store.Current?.SafeSearchEnforced == true && SafeSearch.TryRewrite(host, url, out var rewritten))
                        {
                            e.Redirect(rewritten);
                        }
                    }
                }
                else if (_store.Current?.SafeSearchEnforced == true)
                {
                    if (SafeSearch.IsGoogleHost(host))
                    {
                        request.Headers.AddHeader(new HttpHeader("X-SafeSearch", "true"));
                    }

                    if (SafeSearch.TryRewrite(host, url, out var rewritten))
                    {
                        e.Redirect(rewritten);
                    }
                }
            }

            if (SafeSearch.ExtractSearchQuery(host, url, out var engine, out var query) && !string.IsNullOrWhiteSpace(query))
            {
                _log.LogInformation("Search query on {Engine}: {Query}", engine, query);
                category ??= $"search:{engine}";
            }

            _store.LogUrl(host, url, category, blocked);

            if (blocked)
            {
                _log.LogInformation("Blocked request to {Host}{Path}", host, request.RequestUri?.PathAndQuery);
                RaiseBlockAlert(host, url, category);
                // NOTE: spec asks for a 200 text/html response on the block page.
                e.Ok(AgentStrings.BuildBlockPageHtml(), new Dictionary<string, HttpHeader>
                {
                    ["Content-Type"] = new HttpHeader("Content-Type", BlockPageContentType),
                });
            }
        }
        catch (Exception ex)
        {
            _log.LogError(ex, "Error while handling a proxied request");
        }

        await Task.CompletedTask;
    }

    /// <summary>
    /// #1811: Precedence 0 helpline check followed by PauseGate (#11). Exposed `internal` so direct
    /// proxy unit tests can exercise real PauseGate + helpline alerting/dedupe + zero-URL-log behavior.
    /// The helpline alert POST is fired in the background (returned in <c>AlertTask</c> for tests) and
    /// NEVER awaited on the request path so a slow or hung API can never delay loading a helpline page.
    /// </summary>
    internal (HelplineOrPauseOutcome Outcome, Task AlertTask) EvaluateHelplineOrPause(string host, string url, DateTime utcNow)
    {
        var helplineServiceId = _store.MatchHelpline(host, url);
        if (helplineServiceId is not null)
        {
            var alertTask = RaiseHelplineAlertAsync(helplineServiceId, utcNow);
            return (HelplineOrPauseOutcome.AllowHelpline, alertTask);
        }

        if (_store.Paused && PauseGate.ShouldServeBlockPageWhenPaused(host, _store.Current?.AllowedDomains))
        {
            _log.LogInformation("Internet paused; sinkholed request to {Host}", host);
            _store.LogUrl(host, url, null, true);
            return (HelplineOrPauseOutcome.BlockPaused, Task.CompletedTask);
        }

        return (HelplineOrPauseOutcome.ContinueToWebFilter, Task.CompletedTask);
    }

    /// <summary>
    /// #1811 / #1827: Raises at most one deduped helpline_visit warning alert per service per UTC day
    /// (zero URL/path). Marks the day's key only after `PostAlert` returns true so transient failures retry.
    /// </summary>
    private Task RaiseHelplineAlertAsync(string serviceId, DateTime utcNow)
    {
        if (string.IsNullOrEmpty(_config.ChildId) || string.IsNullOrEmpty(_config.DeviceId)) return Task.CompletedTask;
        return _helplineTracker.TrySendOnceAsync(
            serviceId,
            utcNow,
            key => _api.PostAlert(new AlertDto
            {
                ChildId = _config.ChildId,
                DeviceId = _config.DeviceId,
                Severity = "warning",
                Category = "helpline_visit",
                Title = "Connection to a help or crisis service",
                // Not "visited": an app can connect in the background.
                Body = "This device tried to connect to a help or crisis service. This can happen in "
                    + "the background, even if nobody opened the page. This service always stays open.",
                Metadata = new Dictionary<string, object> { ["serviceId"] = serviceId },
                DedupeKey = key,
            }));
    }

    /// <summary>Raises a throttled web_threat alert so blocked sites appear in the parent app.</summary>
    private void RaiseBlockAlert(string host, string url, string? category)
    {
        if (string.IsNullOrEmpty(_config.ChildId) || string.IsNullOrEmpty(_config.DeviceId)) return;
        // Throttle to one alert per minute so a reload loop cannot spam the parent.
        if ((DateTime.UtcNow - _lastBlockAlertUtc) < TimeSpan.FromMinutes(1)) return;
        _lastBlockAlertUtc = DateTime.UtcNow;
        _ = _api.PostAlert(new AlertDto
        {
            ChildId = _config.ChildId,
            DeviceId = _config.DeviceId,
            Severity = "warning",
            Category = "web_threat",
            // The proxy sees a request for the address, not that a person opened the page. The site stays in Metadata.
            Title = "Blocked site",
            Body = "This device tried to connect to a blocked site, and OSRA stopped it. This can happen in the background, even if nobody opened the page.",
            Metadata = new Dictionary<string, object> { ["host"] = host, ["url"] = url, ["category"] = category ?? "custom" },
        });
    }

    /// <summary>Raises a throttled tamper alert when the proxy fails to start (review #26).</summary>
    internal void RaiseProxyFailedAlert()
    {
        if (_store.ServicePaused) return; // #2024: there is no filter to miss
        // Mirror ProcessMonitor/RuleSyncService: never alert before pairing (no parent to notify).
        var paired = !string.IsNullOrEmpty(_config.ChildId) && !string.IsNullOrEmpty(_config.DeviceId);
        if (!ProxyStartupAlert.ShouldAlertProxyFailed(_lastProxyFailedAlertUtc, DateTime.UtcNow, AgentStatus.ProxyRunning, paired)) return;
        _lastProxyFailedAlertUtc = DateTime.UtcNow;
        // PostAlert swallows network errors internally; fire-and-forget like RaiseBlockAlert.
        _ = _api.PostAlert(new AlertDto
        {
            ChildId = _config.ChildId,
            DeviceId = _config.DeviceId,
            Severity = "warning",
            Category = "tamper",
            Title = "Web filter failed to start",
            Body = "The OSRA proxy could not start on this PC; the child may be browsing unfiltered. Check the agent console.",
            Metadata = new Dictionary<string, object> { ["type"] = "proxy_failed" },
        });
    }

    // NOTE: HTTPS requests are only visible as CONNECT tunnels unless the agent root CA is trusted,
    // so blocking/decryption applies to plain HTTP requests; domain-level HTTPS blocking would need
    // BeforeTunnelConnectRequest plus a trusted root certificate. The SafeSearch rewrite itself
    // lives in the pure SafeSearch helper (query params are replaced, never duplicated).

    private void SetSystemProxy()
    {
        var env = Environment.GetEnvironmentVariable("FS_SET_SYSTEM_PROXY") ??
                  Environment.GetEnvironmentVariable("FS_SET_SYSTEM_PROXY", EnvironmentVariableTarget.User);
        if (!_config.SetSystemProxy || string.Equals(env, "0", StringComparison.OrdinalIgnoreCase) || string.Equals(env, "false", StringComparison.OrdinalIgnoreCase))
        {
            _log.LogInformation("WinINET system proxy registration disabled (SetSystemProxy=false / FS_SET_SYSTEM_PROXY=0); running proxy on 127.0.0.1:{Port} without modifying system proxy", Port);
            return;
        }

        using var key = Registry.CurrentUser.OpenSubKey(RegistryPath, writable: true);
        if (key is null) throw new InvalidOperationException("Internet Settings registry key not found");
        _previousProxyEnable = key.GetValue("ProxyEnable");
        _previousProxyServer = key.GetValue("ProxyServer");
        _registered = true;
        key.SetValue("ProxyEnable", 1);
        key.SetValue("ProxyServer", $"127.0.0.1:{Port}");
        RefreshWininet();
        _log.LogInformation("WinINET system proxy set to 127.0.0.1:{Port}", Port);
    }

    /// <summary>Re-applies the WinINET system proxy if tampered (WIN-06 self-healing).</summary>
    public static void EnsureSystemProxy(int port = 8877)
    {
        var env = Environment.GetEnvironmentVariable("FS_SET_SYSTEM_PROXY") ??
                  Environment.GetEnvironmentVariable("FS_SET_SYSTEM_PROXY", EnvironmentVariableTarget.User);
        if (string.Equals(env, "0", StringComparison.OrdinalIgnoreCase) || string.Equals(env, "false", StringComparison.OrdinalIgnoreCase))
        {
            return;
        }

        try
        {
            using var key = Registry.CurrentUser.OpenSubKey(RegistryPath, writable: true);
            if (key is null) return;
            key.SetValue("ProxyEnable", 1);
            key.SetValue("ProxyServer", $"127.0.0.1:{port}");
            RefreshWininet();
        }
        catch (Exception)
        {
            // best-effort
        }
    }

    /// <summary>
    /// Resets the WinINET system proxy if currently pointed to 127.0.0.1:{port}.
    /// Cleans both main registry keys and legacy Connections blobs to prevent orphaned proxies.
    /// </summary>
    public static void ResetSystemProxyIfSet(int port = 8877)
    {
        try
        {
            using var key = Registry.CurrentUser.OpenSubKey(RegistryPath, writable: true);
            if (key is null) return;
            var server = key.GetValue("ProxyServer") as string;
            var enable = key.GetValue("ProxyEnable");
            if (string.Equals(server?.Trim(), $"127.0.0.1:{port}", StringComparison.OrdinalIgnoreCase) ||
                enable is 1 or "1")
            {
                key.SetValue("ProxyEnable", 0);
                key.DeleteValue("ProxyServer", throwOnMissingValue: false);

                try
                {
                    using var connKey = Registry.CurrentUser.OpenSubKey(RegistryPath + @"\Connections", writable: true);
                    if (connKey != null)
                    {
                        connKey.DeleteValue("DefaultConnectionSettings", throwOnMissingValue: false);
                        connKey.DeleteValue("SavedLegacySettings", throwOnMissingValue: false);
                    }
                }
                catch { }

                RefreshWininet();
            }
        }
        catch { }
    }

    /// <summary>Takes the setting back at the end of protection. A proxy that isn't ours stays as it is.</summary>
    public static void ReleaseSystemProxy(int port = 8877)
    {
        var settings = TamperChecks.ReadProxySettings(TamperChecks.RegistryReader);
        if (string.Equals(settings.ProxyServer?.Trim(), $"127.0.0.1:{port}", StringComparison.OrdinalIgnoreCase))
            ResetSystemProxyIfSet(port);
    }

    private void RevertSystemProxy()
    {
        if (!_config.SetSystemProxy) return;
        if (!_registered)
        {
            // Never set by this run. Rules that came later may still have put it in place.
            ReleaseSystemProxy(Port);
            return;
        }

        using var key = Registry.CurrentUser.OpenSubKey(RegistryPath, writable: true);
        if (key is null) return;
        RestoreValue(key, "ProxyEnable", _previousProxyEnable);
        RestoreValue(key, "ProxyServer", _previousProxyServer);

        try
        {
            using var connKey = Registry.CurrentUser.OpenSubKey(RegistryPath + @"\Connections", writable: true);
            if (connKey != null)
            {
                connKey.DeleteValue("DefaultConnectionSettings", throwOnMissingValue: false);
                connKey.DeleteValue("SavedLegacySettings", throwOnMissingValue: false);
            }
        }
        catch
        {
            // best-effort
        }

        RefreshWininet();
    }

    private static void RestoreValue(RegistryKey key, string name, object? previous)
    {
        if (previous is null)
            key.DeleteValue(name, throwOnMissingValue: false);
        else
            key.SetValue(name, previous);
    }

    private static void RefreshWininet() =>
        InternetSetOption(IntPtr.Zero, 39 /* INTERNET_OPTION_SETTINGS_CHANGED */, IntPtr.Zero, 0);

    [DllImport("wininet.dll", SetLastError = true)]
    private static extern bool InternetSetOption(IntPtr hInternet, int dwOption, IntPtr lpBuffer, int dwBufferLength);
}
