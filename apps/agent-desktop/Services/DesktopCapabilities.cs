using System.Security.Principal;
using System.Text.Json;
using System.Text.Json.Nodes;

namespace FamilyShield.Agent.Services;

public interface IAccountIdentity
{
    string UserSid { get; }
    bool IsAdministrator { get; }
}

public sealed record RuntimeFacts(bool HasParentPin, bool TrayConnected, bool ProcessBlocking, bool WebFiltering);

internal sealed class WindowsAccountIdentity : IAccountIdentity
{
    public WindowsAccountIdentity()
    {
        using var identity = WindowsIdentity.GetCurrent();
        UserSid = identity.User!.Value;
        // osra-security#241: the token's group list names Administrators even when UAC gives the process the
        // filtered standard-user token, where IsInRole(Administrator) answers false.
        IsAdministrator = AdministratorsGroup.CurrentUserIsAdministrator();
    }

    public string UserSid { get; }
    public bool IsAdministrator { get; }
}

public sealed class TrayConnectionState
{
    public bool IsConnected { get; set; }
}

public static class DesktopCapabilities
{
    public static JsonElement Create(IAccountIdentity user, RuntimeFacts facts)
    {
        var client = DesktopClientIdentity.CapabilityClient()
            ?? throw new InvalidDataException("The desktop build cannot be named truthfully.");
        var grants = new Dictionary<string, string>();
        var interactive = !facts.HasParentPin ? "unavailable" : facts.TrayConnected ? "ready" : "degraded";
        var features = new Dictionary<string, string>
        {
            ["lock_screen"] = interactive,
            ["pause_screen"] = interactive,
            ["app_blocking"] = facts.ProcessBlocking ? "ready" : "unavailable",
            ["screen_time"] = interactive,
            ["web_filter"] = facts.WebFiltering ? "degraded" : "unavailable",
            ["pause_internet"] = facts.WebFiltering ? "degraded" : "unavailable",
            ["child_account_admin"] = user.IsAdministrator ? "degraded" : "ready",
        };
        return JsonSerializer.SerializeToElement(new { client, grants, features, source = "tray" });
    }

    public static RuntimeFacts CurrentFacts(bool pinSet, TrayConnectionState? state = null) => new(
        HasParentPin: pinSet,
        TrayConnected: state?.IsConnected == true,
        ProcessBlocking: true,
        WebFiltering: true);
}

public sealed class DesktopCapabilitiesStore
{
    private static readonly HashSet<string> FeatureKeys = new()
    {
        "lock_screen", "pause_screen", "app_blocking", "screen_time", "web_filter", "pause_internet", "child_account_admin",
    };

    private JsonElement? _current;
    private string? _childSidSeen;
    private bool? _signInAdministrator;
    private string? _lastVerdict;

    /// <summary>
    /// The tray's report. The tray cannot know whether the filter runs, but the service does, so the parent never sees a
    /// web filter that is off as working. "pause_internet" stays: the server refuses a command for a feature that is
    /// "unavailable", and this report may be five minutes old by then.
    /// </summary>
    public JsonElement? Current(bool filterRunning)
    {
        if (_current is not { } report || filterRunning) return _current?.Clone();
        var changed = JsonNode.Parse(report.GetRawText())!;
        changed["features"]!["web_filter"] = "unavailable";
        return JsonSerializer.SerializeToElement(changed);
    }

    public void Update(JsonElement report) => Update(report, reporterSid: null, childSid: null, accountState: null);

    /// <summary>
    /// Validates the tray's report and stores it. When the service can read the local Administrators group, the
    /// <c>child_account_admin</c> value is the service's own answer for the named child's account, never the tray's
    /// word. The strictest of two answers counts: the service's read of the account (Administrators directly or
    /// through another group) and the last answer seen from the child's own sign-in (the reporting session's
    /// authenticated SID). <c>degraded</c> if either says administrator; <c>ready</c> only if both say standard and
    /// both have been seen; otherwise <c>unavailable</c> ("not known"). A known <c>degraded</c> stays through a failed
    /// read. A different user's later session cannot change the child's answer (osra-security#241).
    /// The stored report also carries <c>childAccountNamed</c> (yes or no, never the account's name or SID): true
    /// when a child's account is named, false otherwise — the tray cannot know it, the service holds the SID.
    /// </summary>
    public void Update(JsonElement report, string? reporterSid, string? childSid, Func<string, AccountAdministratorState>? accountState)
    {
        if (report.ValueKind != JsonValueKind.Object ||
            report.EnumerateObject().Select(p => p.Name).ToHashSet() is not { Count: 4 } top ||
            !top.SetEquals(["client", "grants", "features", "source"])) throw new InvalidDataException("Invalid capability envelope.");
        if (report.GetProperty("source").GetString() != "tray")
            throw new InvalidDataException("Unexpected desktop report source.");
        if (report.GetProperty("client").GetProperty("app").GetString() != "agent-desktop")
            throw new InvalidDataException("Unexpected desktop client.");
        if (report.GetProperty("grants").ValueKind != JsonValueKind.Object || report.GetProperty("grants").EnumerateObject().Any())
            throw new InvalidDataException("Unexpected grant vocabulary.");
        foreach (var feature in report.GetProperty("features").EnumerateObject())
        {
            if (!FeatureKeys.Contains(feature.Name) || feature.Value.GetString() is not ("ready" or "degraded" or "unavailable"))
                throw new InvalidDataException("Unexpected desktop feature state.");
        }
        if (!report.GetProperty("features").TryGetProperty("child_account_admin", out var adminProp) ||
            adminProp.GetString() is not ("ready" or "degraded"))
            throw new InvalidDataException("Missing or invalid desktop account state.");
        if (accountState is null)
        {
            _current = report.Clone();
            return;
        }
        if (!string.Equals(childSid, _childSidSeen, StringComparison.Ordinal))
        {
            _childSidSeen = childSid;
            _signInAdministrator = null;
            _lastVerdict = null;
        }
        // The child's own sign-in answer is recorded only when the authenticated session is the child's account.
        if (childSid is not null && string.Equals(reporterSid, childSid, StringComparison.Ordinal))
            _signInAdministrator = adminProp.GetString() == "degraded";
        var list = childSid is null ? AccountAdministratorState.Unknown : accountState(childSid);
        // Strictest first: an administrator answer from either source is degraded at once, even while the other
        // answer is missing; only when neither says administrator does a missing answer make it Unknown (Ahmed,
        // osra-security#241).
        AccountAdministratorState strictest;
        if (list == AccountAdministratorState.Administrator || _signInAdministrator == true)
            strictest = AccountAdministratorState.Administrator;
        else if (list == AccountAdministratorState.Unknown || _signInAdministrator is null)
            strictest = AccountAdministratorState.Unknown;
        else
            strictest = AccountAdministratorState.Standard;
        var value = strictest switch
        {
            AccountAdministratorState.Administrator => "degraded",
            AccountAdministratorState.Standard => "ready",
            // osra-security#241 (lead, 26 Dec): a deleted account and a failed read are not told apart here.
            // LookupAccountSid answers ERROR_NONE_MAPPED (1332) both for a SID whose account is gone and when the
            // mapping cannot be done (a domain lookup failing), so "clearly deleted" cannot be claimed safely;
            // the old answer stays and every later report reads the account again.
            _ => _lastVerdict == "degraded" ? "degraded" : "unavailable",
        };
        _lastVerdict = value;
        var node = System.Text.Json.Nodes.JsonNode.Parse(report.GetRawText())!.AsObject();
        node["features"]!["child_account_admin"] = value;
        node["childAccountNamed"] = childSid is not null;
        _current = JsonSerializer.SerializeToElement(node);
    }
}

public sealed class DesktopCapabilitiesReporter : BackgroundService
{
    private static readonly TimeSpan ReportInterval = TimeSpan.FromMinutes(5);
    private readonly ITrayCommandSink _sink;
    private readonly ServiceLink _service;
    private readonly IAccountIdentity _account;
    private readonly TrayConnectionState? _state;
    private readonly ILogger<DesktopCapabilitiesReporter> _log;

    public DesktopCapabilitiesReporter(ITrayCommandSink sink, ServiceLink service, ILogger<DesktopCapabilitiesReporter> log,
        TrayConnectionState? state = null, IAccountIdentity? account = null)
    {
        _sink = sink;
        _service = service;
        _log = log;
        _state = state;
        _account = account ?? new WindowsAccountIdentity();
    }

    protected override async Task ExecuteAsync(CancellationToken stoppingToken)
    {
        // Not before the service has said whether a PIN is set: a report without it calls the lock unavailable for five minutes.
        await _service.WhenPaired(stoppingToken);
        await _service.Known.WaitAsync(stoppingToken);
        await Report(stoppingToken);
        using var timer = new PeriodicTimer(ReportInterval);
        while (await timer.WaitForNextTickAsync(stoppingToken)) await Report(stoppingToken);
    }

    private async Task Report(CancellationToken cancellationToken)
    {
        try
        {
            var report = DesktopCapabilities.Create(_account, DesktopCapabilities.CurrentFacts(_service.PinSet, _state));
            await _sink.SendAsync(new TrayMessage(TrayMessageKind.capabilities, report), cancellationToken);
        }
        catch (OperationCanceledException)
        {
            throw;
        }
        catch (Exception ex)
        {
            _log.LogDebug(ex, "Could not report desktop capabilities");
        }
    }
}
