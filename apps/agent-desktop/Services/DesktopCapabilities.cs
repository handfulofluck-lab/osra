using System.Security.Principal;
using System.Text.Json;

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

    public static RuntimeFacts CurrentFacts(AgentConfig config, TrayConnectionState? state = null) => new(
        HasParentPin: ParentPinPolicy.Normalize(config.ParentPin) is not null,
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

    public JsonElement? Current() => _current?.Clone();

    public void Update(JsonElement report) => Update(report, childSid: null, accountState: null);

    /// <summary>
    /// Validates the tray's report and stores it. When the service can read the local Administrators group, the
    /// <c>child_account_admin</c> value is the service's own answer for the named child's account, never the tray's
    /// word: <c>degraded</c> for an administrator, <c>ready</c> for a standard account, <c>unavailable</c> ("not
    /// known") when no account is named, the account no longer exists, or the group cannot be read. A different
    /// user's later session cannot change the child's answer (osra-security#241).
    /// </summary>
    public void Update(JsonElement report, string? childSid, Func<string, AccountAdministratorState>? accountState)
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
        var verdict = childSid is null ? AccountAdministratorState.Unknown : accountState(childSid);
        var node = System.Text.Json.Nodes.JsonNode.Parse(report.GetRawText())!.AsObject();
        node["features"]!["child_account_admin"] = verdict switch
        {
            AccountAdministratorState.Administrator => "degraded",
            AccountAdministratorState.Standard => "ready",
            _ => "unavailable",
        };
        _current = JsonSerializer.SerializeToElement(node);
    }
}

public sealed class DesktopCapabilitiesReporter : BackgroundService
{
    private static readonly TimeSpan ReportInterval = TimeSpan.FromMinutes(5);
    private readonly ITrayCommandSink _sink;
    private readonly AgentConfig _config;
    private readonly IAccountIdentity _account;
    private readonly TrayConnectionState? _state;
    private readonly ILogger<DesktopCapabilitiesReporter> _log;

    public DesktopCapabilitiesReporter(ITrayCommandSink sink, AgentConfig config, ILogger<DesktopCapabilitiesReporter> log,
        TrayConnectionState? state = null, IAccountIdentity? account = null)
    {
        _sink = sink;
        _config = config;
        _log = log;
        _state = state;
        _account = account ?? new WindowsAccountIdentity();
    }

    protected override async Task ExecuteAsync(CancellationToken stoppingToken)
    {
        await Report(stoppingToken);
        using var timer = new PeriodicTimer(ReportInterval);
        while (await timer.WaitForNextTickAsync(stoppingToken)) await Report(stoppingToken);
    }

    private async Task Report(CancellationToken cancellationToken)
    {
        try
        {
            var report = DesktopCapabilities.Create(_account, DesktopCapabilities.CurrentFacts(_config, _state));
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
