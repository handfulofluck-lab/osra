using System.Diagnostics;
using System.Runtime.InteropServices;

namespace FamilyShield.Agent.Services;

/// <summary>
/// #1066 part C — watches the foreground window and hands each change to <see cref="AppFirstRunReporter"/>.
///
/// A separate hosted service rather than a hook inside <see cref="ProcessMonitor"/>: the monitor's tick
/// resolves a window *title*, not a process, and threading a path resolution through its enforcement
/// loop would couple two unrelated failure modes. This service does one thing and cannot kill anything.
///
/// The identity is resolved only when the foreground <em>process</em> changes, not on every tick: reading
/// <c>MainModule</c> is the expensive part, and a child switching windows within the same app is not a
/// new first use.
/// </summary>
public sealed class AppFirstRunMonitor : BackgroundService
{
    /// <summary>How often the foreground window is checked.</summary>
    public static readonly TimeSpan Tick = TimeSpan.FromSeconds(2);

    private readonly ILogger<AppFirstRunMonitor> _log;
    private readonly LocalRuleStore _store;
    private readonly ApiClient _api;
    private readonly AgentConfig _config;

    /// <summary>Creates the monitor.</summary>
    public AppFirstRunMonitor(
        ILogger<AppFirstRunMonitor> log,
        LocalRuleStore store,
        ApiClient api,
        AgentConfig config)
    {
        _log = log;
        _store = store;
        _api = api;
        _config = config;
    }

    /// <inheritdoc />
    protected override async Task ExecuteAsync(CancellationToken stoppingToken)
    {
        // Same settle as the install monitor: pairing writes the config this reads, and the first
        // observation seeds the baseline rather than reporting it.
        try
        {
            await Task.Delay(TimeSpan.FromSeconds(30), stoppingToken).ConfigureAwait(false);
        }
        catch (OperationCanceledException)
        {
            return;
        }

        var reporter = new AppFirstRunReporter(_store, _api, _config);
        uint lastPid = 0;

        while (!stoppingToken.IsCancellationRequested)
        {
            try
            {
                var hwnd = GetForegroundWindow();
                if (hwnd != IntPtr.Zero)
                {
                    GetWindowThreadProcessId(hwnd, out var pid);
                    if (pid != 0 && pid != lastPid && pid != (uint)Environment.ProcessId)
                    {
                        lastPid = pid;
                        if (await ObserveAsync(pid, reporter, stoppingToken).ConfigureAwait(false))
                        {
                            _log.LogInformation("reported a first use to the parent (pid {Pid})", pid);
                        }
                    }
                }
            }
            catch (OperationCanceledException) when (stoppingToken.IsCancellationRequested)
            {
                return;
            }
            catch (Exception ex)
            {
                // One unreadable process is not fatal; the next change tries again.
                _log.LogDebug(ex, "first-use observation failed");
            }

            try
            {
                await Task.Delay(Tick, stoppingToken).ConfigureAwait(false);
            }
            catch (OperationCanceledException)
            {
                return;
            }
        }
    }

    /// <summary>
    /// Resolves one process's path and display name and asks the reporter about it.
    ///
    /// Both reads are inside the try because <c>MainModule</c> throws for elevated and 32/64-bit-mismatched
    /// processes; a missing path is a supported case (the reporter falls back to the file name), a missing
    /// process is not, so the whole observation is best-effort.
    /// </summary>
    private static async Task<bool> ObserveAsync(uint pid, AppFirstRunReporter reporter, CancellationToken ct)
    {
        Process process;
        try
        {
            process = Process.GetProcessById((int)pid);
        }
        catch (ArgumentException)
        {
            return false; // the process died between the window query and here
        }

        using (process)
        {
            string? path = null;
            try
            {
                path = process.MainModule?.FileName;
            }
            catch (Exception)
            {
                // Protected or cross-bitness: no path, and the file name below is the fallback identity.
            }

            var fileName = path is null ? process.ProcessName + ".exe" : Path.GetFileName(path);
            if (string.IsNullOrWhiteSpace(fileName)) return false;

            string? display = null;
            try
            {
                var info = process.MainModule?.FileVersionInfo;
                display = string.IsNullOrWhiteSpace(info?.ProductName) ? info?.FileDescription : info!.ProductName;
            }
            catch (Exception)
            {
                // No version resource: the reporter uses the file name, as the Bureau's rule requires.
            }

            return await reporter.ObserveAsync(path, fileName, display, ct).ConfigureAwait(false);
        }
    }

    [DllImport("user32.dll")]
    private static extern IntPtr GetForegroundWindow();

    [DllImport("user32.dll")]
    private static extern uint GetWindowThreadProcessId(IntPtr hWnd, out uint processId);
}
