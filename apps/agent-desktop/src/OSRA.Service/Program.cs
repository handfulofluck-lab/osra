using FamilyShield.Agent.Services;
using OSRA.Service;
using OSRA.Service.LockScreen;

#if DEBUG
const bool allowEnvironmentOverrides = true;
#else
const bool allowEnvironmentOverrides = false;
#endif

// #624: the uninstaller runs this as SYSTEM after the service has stopped and before the files go.
if (args is ["--uninstall-cleanup"])
{
    ServiceEnd.WaitUntilGone();
    WebFilterCleanup.Run();
    return 0;
}

// #624: the installer runs this as SYSTEM while the service is stopped, so the service does not start the tray again.
if (args is ["--close-tray"])
{
    new SessionProcess().CloseInstalledTrays();
    return 0;
}

// #624: the lock page's helper in one person's session.
if (args is [LockScreenHelper.Argument, var input, var output]) return LockScreenHelper.Run(input, output);

// #624: before everything that can fail.
WebFilterCleanup.CountStart();

try
{
    DesktopRuntime.MigrateDataFolder();
}
catch (Exception ex)
{
    Console.Error.WriteLine($"OSRA: could not migrate the legacy data folder: {ex.Message}");
    return 3;
}

if (!allowEnvironmentOverrides)
{
    try
    {
        AgentConfig.Protect(AppContext.BaseDirectory);
    }
    catch (Exception ex)
    {
        // The rules still apply. The next start tries again.
        Console.Error.WriteLine($"OSRA: could not protect the pairing file: {ex.Message}");
    }
}

AgentConfig? config = null;
try
{
    config = AgentConfig.Load(AppContext.BaseDirectory, allowEnvironmentOverrides)?.ForService();
}
catch (PairingFileException ex)
{
    // The coordinator tries again soon, and starts the protection when the file can be read.
    Console.Error.WriteLine($"OSRA: {ex.Message}");
}
var builder = Host.CreateApplicationBuilder(new HostApplicationBuilderSettings
{
    Args = args,
    ContentRootPath = AppContext.BaseDirectory,
});
builder.Services.AddWindowsService(options => options.ServiceName = "OSRA Service");
ServiceHostComposition.ConfigureServices(builder.Services);
SteadyLog.Use(builder.Services);
// Not paired: whatever an earlier pairing or a crash left behind goes away. Paired: the filter takes it over.
// Not known: it goes away too, because the computer must not wait without internet; the filter comes back with the pairing.
if (config is null) WebFilterCleanup.Run();
builder.Services.Configure<HostOptions>(options => options.ShutdownTimeout = ServiceEnd.Limit);
var host = builder.Build();
ServiceEnd.AskForTime(host);
await host.RunAsync();
return 0;
