using FamilyShield.Agent.Services;
using OSRA.Service;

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

try
{
    DesktopRuntime.MigrateDataFolder();
}
catch (Exception ex)
{
    Console.Error.WriteLine($"OSRA: could not migrate the legacy data folder: {ex.Message}");
    return 3;
}

var config = AgentConfig.Load(AppContext.BaseDirectory, allowEnvironmentOverrides)?.ForService();
var builder = Host.CreateApplicationBuilder(new HostApplicationBuilderSettings
{
    Args = args,
    ContentRootPath = AppContext.BaseDirectory,
});
builder.Services.AddWindowsService(options => options.ServiceName = "OSRA Service");
ServiceHostComposition.ConfigureServices(builder.Services, config);
SteadyLog.Use(builder.Services);
// Not paired: whatever an earlier pairing or a crash left behind goes away. Paired: the filter takes it over.
if (config is null) WebFilterCleanup.Run();
builder.Services.Configure<HostOptions>(options => options.ShutdownTimeout = ServiceEnd.Limit);
var host = builder.Build();
ServiceEnd.AskForTime(host);
await host.RunAsync();
return 0;
