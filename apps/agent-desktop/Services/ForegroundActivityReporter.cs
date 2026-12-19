using System.Diagnostics;
using System.Runtime.InteropServices;
using System.Text.Json;

namespace FamilyShield.Agent.Services;

public sealed class ForegroundActivityReporter : BackgroundService
{
    private static readonly TimeSpan SampleInterval = TimeSpan.FromSeconds(5);
    private readonly ITrayCommandSink _sink;
    private readonly ILogger<ForegroundActivityReporter> _log;
    private readonly Func<ForegroundSample> _sample;

    public ForegroundActivityReporter(ITrayCommandSink sink, ILogger<ForegroundActivityReporter> log,
        Func<ForegroundSample>? sample = null)
    {
        _sink = sink;
        _log = log;
        _sample = sample ?? ForegroundWindowReader.Sample;
    }

    protected override async Task ExecuteAsync(CancellationToken stoppingToken)
    {
        using var timer = new PeriodicTimer(SampleInterval);
        while (await timer.WaitForNextTickAsync(stoppingToken))
        {
            try
            {
                var sample = _sample();
                if (!string.IsNullOrWhiteSpace(sample.ProcessName))
                {
                    // #1066 part C: the path and label travel with the name, because the service host
                    // cannot read the user's foreground window itself — it only ever sees this session.
                    await _sink.SendAsync(new TrayMessage(TrayMessageKind.foreground_sample,
                        JsonSerializer.SerializeToElement(new
                        {
                            processName = sample.ProcessName,
                            appPath = sample.AppPath,
                            appDisplay = sample.AppDisplay,
                        })), stoppingToken);
                }
            }
            catch (OperationCanceledException)
            {
                break;
            }
            catch (Exception ex)
            {
                _log.LogDebug(ex, "Could not sample the foreground process");
            }
        }
    }
}

/// <summary>One foreground observation, resolved in the user's session.</summary>
/// <param name="ProcessName">The process name, always present when the window resolved.</param>
/// <param name="AppPath">The executable's full path, or null when it could not be read.</param>
/// <param name="AppDisplay">Product name or file description, or null when the binary has neither.</param>
public sealed record ForegroundSample(string? ProcessName, string? AppPath, string? AppDisplay);

internal static class ForegroundWindowReader
{
    /// <summary>
    /// Reads the foreground window's process, its path and its display name.
    ///
    /// Runs only in the user's session (`AddTray`): a service-hosted caller would observe the service
    /// desktop and never see the child's apps, which is why the sample travels to the service over the
    /// pipe instead of being read there.
    /// </summary>
    public static ForegroundSample Sample()
    {
        try
        {
            var handle = GetForegroundWindow();
            if (handle == IntPtr.Zero) return new ForegroundSample(null, null, null);
            _ = GetWindowThreadProcessId(handle, out var pid);
            if (pid == 0) return new ForegroundSample(null, null, null);
            using var process = Process.GetProcessById((int)pid);

            string? path = null;
            try
            {
                path = process.MainModule?.FileName;
            }
            catch (Exception)
            {
                // Elevated or cross-bitness: no path, the service falls back to the file name.
            }

            string? display = null;
            if (path is not null)
            {
                try
                {
                    var info = System.Diagnostics.FileVersionInfo.GetVersionInfo(path);
                    display = string.IsNullOrWhiteSpace(info.ProductName) ? info.FileDescription : info.ProductName;
                }
                catch (Exception)
                {
                    // No version resource: the label falls back to the file name.
                }
            }

            return new ForegroundSample(process.ProcessName, path, display);
        }
        catch (Exception)
        {
            return new ForegroundSample(null, null, null);
        }
    }

    [DllImport("user32.dll")]
    private static extern IntPtr GetForegroundWindow();

    [DllImport("user32.dll")]
    private static extern uint GetWindowThreadProcessId(IntPtr hWnd, out uint processId);
}
