using System.Net;
using System.Reflection;
using System.Runtime.CompilerServices;
using System.Text.Json;
using FamilyShield.Agent.Services;
using Microsoft.Extensions.Logging.Abstractions;
using Xunit;

namespace FamilyShield.Agent.Tests;

/// <summary>
/// osra-security#231, the Windows half: a Windows alert carries only what the parent needs. No window title is
/// collected, sent or logged, and the local URL log keeps the domain only. Each row fails on `main`.
/// </summary>
public sealed class WindowAlertPrivacy231Tests : IDisposable
{
    private readonly string _dir = Path.Combine(Path.GetTempPath(), "osra-window-alert-231", Guid.NewGuid().ToString("N"));
    private readonly string _dbPath;
    private readonly LocalRuleStore _store;

    public WindowAlertPrivacy231Tests()
    {
        Directory.CreateDirectory(_dir);
        _dbPath = Path.Combine(_dir, "rules.db");
        _store = new LocalRuleStore(NullLogger<LocalRuleStore>.Instance, _dbPath, Path.Combine(_dir, "status.json"));
        _store.Initialize();
    }

    // osra-security#231 row 1 (ProcessMonitor.cs:62, :421 on main): the alert for a closed app carried the title of
    // the window in front as `windowTitle`. Now the alert's metadata holds the process only.
    // Fails on main: the method took a windowTitle parameter and the posted metadata had the key.
    [Fact]
    public async Task AnAppAlertCarriesNoWindowTitle()
    {
        var posted = new RecordingHandler();
        var config = new AgentConfig { ApiBase = "https://unit.test", DeviceId = "device-231", ChildId = "child-231" };
        var api = new ApiClient(new HttpClient(posted) { BaseAddress = new Uri(config.ApiBase) }, config);
        using var monitor = new ProcessMonitor(NullLogger<ProcessMonitor>.Instance, _store, api, config);
        var send = typeof(ProcessMonitor).GetMethod("SendAlertAsync", BindingFlags.Instance | BindingFlags.NonPublic)!;
        Assert.Equal(4, send.GetParameters().Length); // process, category, title, body — no window title
        await ((Task)send.Invoke(monitor, ["notepad", "app_blocked", "Blocked app started: Notepad", "OSRA terminated 'notepad'."])!)
            .WaitAsync(TimeSpan.FromSeconds(5));

        var body = await posted.Body.Task.WaitAsync(TimeSpan.FromSeconds(5));
        using var json = JsonDocument.Parse(body);
        var metadata = json.RootElement.GetProperty("metadata");
        Assert.Equal("notepad", metadata.GetProperty("process").GetString());
        Assert.False(metadata.TryGetProperty("windowTitle", out _)); // main sent it
        Assert.DoesNotContain("windowTitle", body, StringComparison.OrdinalIgnoreCase);
    }

    // osra-security#231 row 1 and row 3 (ProcessMonitor.cs:65, :161-164 on main): the window title is no longer read
    // (its helper and the two user32 imports are gone) and no trace line "Foreground window: ..." is written.
    // A source guard beside the alert row: main has all three strings.
    [Fact]
    public void ProcessMonitorCollectsNoWindowTitleAndLogsNone()
    {
        var source = File.ReadAllText(Path.Combine(Path.GetDirectoryName(Here())!, "..", "..", "Services", "ProcessMonitor.cs"));
        Assert.DoesNotContain("windowTitle", source, StringComparison.Ordinal);
        Assert.DoesNotContain("GetForegroundWindowTitle", source, StringComparison.Ordinal);
        Assert.DoesNotContain("Foreground window:", source, StringComparison.Ordinal);
        Assert.DoesNotContain("GetWindowText", source, StringComparison.Ordinal);
    }

    // osra-security#231 row 4 (LocalRuleStore.cs:560 on main): url_log stored the full address. Now it keeps the
    // domain only — no path, no query, no search words — in the row and in the upload batch.
    // Fails on main: the stored url was the full address passed in.
    [Fact]
    public void TheUrlLogRowKeepsOnlyTheDomain()
    {
        _store.LogUrl("bad.example", "https://bad.example/private/page?q=my%20secret%20search#part", "custom", true);
        _store.LogUrl("", "https://other.example/another/path?token=abc", null, false); // no host given: taken from the address

        var batch = _store.GetUnuploadedTelemetry();
        Assert.Equal(2, batch.Urls.Count);
        Assert.Equal("bad.example", batch.Urls[0].Host);
        Assert.Equal("https://bad.example/", batch.Urls[0].Url);
        Assert.Equal("other.example", batch.Urls[1].Host);
        Assert.Equal("https://other.example/", batch.Urls[1].Url);
        var text = string.Join("\n", batch.Urls.Select(u => $"{u.Host} {u.Url}"));
        Assert.DoesNotContain("secret", text, StringComparison.OrdinalIgnoreCase);
        Assert.DoesNotContain("private", text, StringComparison.OrdinalIgnoreCase);
        Assert.DoesNotContain("token", text, StringComparison.OrdinalIgnoreCase);
        Assert.DoesNotContain("q=", text, StringComparison.Ordinal);
    }

    // osra-security#231 row 4, the storage contract: an address with no usable host is dropped before the insert —
    // the input never lands in host or url, and no empty domain goes to the activity batch. Valid rows still store.
    // Fails on the parent tree: the unparseable input was stored, lower-cased, in both fields.
    [Fact]
    public void TheUrlLogDropsAnAddressWithNoUsableDomain()
    {
        _store.LogUrl("not an address (no host)", "just words, no scheme or host", "custom", true);
        _store.LogUrl("", "", null, false);
        _store.LogUrl("good.example", "https://good.example/private/page?q=secret", "custom", true);

        var batch = _store.GetUnuploadedTelemetry();
        var row = Assert.Single(batch.Urls);
        Assert.Equal("good.example", row.Host);
        Assert.Equal("https://good.example/", row.Url);
        Assert.True(row.Blocked);
        Assert.Equal("custom", row.Category);

        using var conn = new Microsoft.Data.Sqlite.SqliteConnection($"Data Source={_dbPath}");
        conn.Open();
        using var cmd = conn.CreateCommand();
        cmd.CommandText = "SELECT host, url, category FROM url_log";
        var stored = new List<string>();
        using (var reader = cmd.ExecuteReader())
            while (reader.Read())
                stored.Add($"{reader.GetString(0)}|{reader.GetString(1)}|{(reader.IsDBNull(2) ? "" : reader.GetString(2))}");

        var only = Assert.Single(stored);
        Assert.Equal("good.example|https://good.example/|custom", only);
        Assert.DoesNotContain(stored, r => r.Contains("not an address", StringComparison.OrdinalIgnoreCase));
        Assert.DoesNotContain(stored, r => r.Contains("just words", StringComparison.OrdinalIgnoreCase));
        Assert.DoesNotContain(stored, r => r.StartsWith('|') || r.Contains("||", StringComparison.Ordinal));
        Assert.DoesNotContain(batch.Urls, u => string.IsNullOrEmpty(u.Host) || string.IsNullOrEmpty(u.Url));
    }

    public void Dispose()
    {
        _store.Dispose();
        try { Directory.Delete(_dir, recursive: true); } catch (Exception) { }
    }

    private static string Here([CallerFilePath] string path = "") => path;

    private sealed class RecordingHandler : HttpMessageHandler
    {
        public TaskCompletionSource<string> Body { get; } = new(TaskCreationOptions.RunContinuationsAsynchronously);

        protected override async Task<HttpResponseMessage> SendAsync(HttpRequestMessage request, CancellationToken cancellationToken)
        {
            Body.TrySetResult(await request.Content!.ReadAsStringAsync(cancellationToken));
            return new HttpResponseMessage(HttpStatusCode.Created);
        }
    }
}
