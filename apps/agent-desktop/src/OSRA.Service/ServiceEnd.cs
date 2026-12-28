using System.Diagnostics;
using System.ServiceProcess;

namespace OSRA.Service;

/// <summary>The end of the service needs a moment, because the web filter puts the DNS lists back first (#624).</summary>
internal static class ServiceEnd
{
    /// <summary>What .NET gives the service to end. Windows is told the same.</summary>
    internal static readonly TimeSpan Limit = TimeSpan.FromSeconds(30);

    /// <summary>
    /// Tells Windows that the stop takes longer. It helps when somebody stops the service. When the computer shuts down, Windows
    /// has a limit of its own and refuses this; what is left then is put right by the next start.
    /// </summary>
    public static void AskForTime(IHost host)
    {
        if (host.Services.GetService<IHostLifetime>() is not ServiceBase service) return; // not started by Windows
        var log = host.Services.GetRequiredService<ILoggerFactory>().CreateLogger(typeof(ServiceEnd).FullName!);
        host.Services.GetRequiredService<IHostApplicationLifetime>().ApplicationStopping.Register(() =>
        {
            try
            {
                service.RequestAdditionalTime((int)Limit.TotalMilliseconds);
            }
            catch (Exception ex)
            {
                log.LogInformation("Windows gives no more time for the end: {Reason}", ex.Message);
            }
        });
    }

    /// <summary>
    /// The clean-up of a removal comes after the service. Windows can call the service stopped, or give up waiting for it, while
    /// its process still changes the DNS lists; so this waits until the process is gone, but never for ever.
    /// </summary>
    public static bool WaitUntilGone() => WaitUntilGone(OurServices, Thread.Sleep, Limit);

    internal static bool WaitUntilGone(Func<int> running, Action<TimeSpan> wait, TimeSpan limit)
    {
        var step = TimeSpan.FromMilliseconds(100);
        for (var waited = TimeSpan.Zero; ; waited += step)
        {
            if (running() == 0) return true;
            if (waited >= limit) return false;
            wait(step);
        }
    }

    // Services run in session 0. A person can start the same file, but only in their own session, and that must not hold this up.
    private static int OurServices()
    {
        using var own = Process.GetCurrentProcess();
        var count = 0;
        foreach (var process in Process.GetProcessesByName(own.ProcessName))
        {
            using (process)
            {
                try
                {
                    if (process.Id != own.Id && process.SessionId == 0) count++;
                }
                catch (InvalidOperationException)
                {
                    // It has ended just now.
                }
            }
        }
        return count;
    }
}
