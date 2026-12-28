using FamilyShield.Agent.Services;
using Microsoft.Extensions.DependencyInjection;
using Microsoft.Extensions.Hosting;

#if DEBUG
const bool allowEnvironmentOverrides = true;
#else
const bool allowEnvironmentOverrides = false;
#endif

try
{
    DesktopRuntime.MigrateDataFolder();
}
catch (Exception ex)
{
    Console.Error.WriteLine($"OSRA: could not migrate the legacy data folder: {ex.Message}");
    return 3;
}

var config = AgentConfig.Load(AppContext.BaseDirectory, allowEnvironmentOverrides);
var wasPaired = config is not null;
string? childAccountSid = null;
if (config is null)
{
    config = PairingDialog.Show();
    if (config is null)
    {
        Console.Error.WriteLine("Pairing cancelled; the tray will not start unpaired.");
        return 2;
    }
    // osra-security#241: after pairing, the parent names the child's Windows account on its own page.
    childAccountSid = ChildAccountDialog.Show(LocalAccounts.Candidates() ?? [], refresh: () => LocalAccounts.Candidates());
}

var builder = Host.CreateApplicationBuilder(new HostApplicationBuilderSettings
{
    Args = args,
    ContentRootPath = AppContext.BaseDirectory,
});
DesktopRuntime.AddTray(builder.Services, config);
SteadyLog.Use(builder.Services);
var host = builder.Build();
if (!wasPaired)
{
    var sink = host.Services.GetRequiredService<ITrayCommandSink>();
    if (childAccountSid is not null)
        await sink.SendAsync(new TrayMessage(TrayMessageKind.child_account,
            System.Text.Json.JsonSerializer.SerializeToElement(new { sid = childAccountSid })));
    await sink.SendAsync(new TrayMessage(TrayMessageKind.pairing_complete));
}
await host.RunAsync();
return 0;
