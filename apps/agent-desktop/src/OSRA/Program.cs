using FamilyShield.Agent.Services;
using Microsoft.Extensions.DependencyInjection;
using Microsoft.Extensions.Hosting;

#if DEBUG
const bool allowEnvironmentOverrides = true;
#else
const bool allowEnvironmentOverrides = false;
#endif

// #624: the lock page on its own desktop. The service's helper starts it, and it does nothing else.
if (args is [LockPageProgram.Argument, var desktop, var input, var output]) return LockPageProgram.Run(desktop, input, output);

try
{
    DesktopRuntime.MigrateDataFolder();
}
catch (Exception ex)
{
    Console.Error.WriteLine($"OSRA: could not migrate the legacy data folder: {ex.Message}");
    return 3;
}

// A developer runs both programs in one account, and there the file is the service's own.
if (!allowEnvironmentOverrides) DataFolder.RemoveAccountsStore();

var builder = Host.CreateApplicationBuilder(new HostApplicationBuilderSettings
{
    Args = args,
    ContentRootPath = AppContext.BaseDirectory,
});
// #1133: the tray never reads the pairing file. It only sees that there is one, which every account may.
DesktopRuntime.AddTray(builder.Services, File.Exists(Path.Combine(AppContext.BaseDirectory, AgentConfig.FileName)), allowEnvironmentOverrides);
SteadyLog.Use(builder.Services);
await builder.Build().RunAsync();
return Environment.ExitCode; // TrayPairing sets it when the pairing window was closed
