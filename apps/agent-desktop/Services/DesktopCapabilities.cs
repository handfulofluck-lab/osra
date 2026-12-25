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
        IsAdministrator = new WindowsPrincipal(identity).IsInRole(WindowsBuiltInRole.Administrator);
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

    public void Update(JsonElement report)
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
        _current = report.Clone();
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
