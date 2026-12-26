using FamilyShield.Agent.Services;

namespace OSRA.Service;

internal static class ServiceHostComposition
{
#if DEBUG
    internal const bool DefaultAllowEnvironmentOverrides = true;
#else
    internal const bool DefaultAllowEnvironmentOverrides = false;
#endif

    public static void ConfigureServices(
        IServiceCollection services,
        AgentConfig? config,
        RuntimeCoordinator? coordinator = null,
        bool allowEnvironmentOverrides = DefaultAllowEnvironmentOverrides)
    {
        services.AddSingleton<IInteractiveSessionSource, WtsInteractiveSessionSource>();
        services.AddSingleton<INativeProcessLauncher, NativeProcessLauncher>();
        services.AddSingleton<SessionProcess>();
        services.AddSingleton<ITrayLauncher>(provider => provider.GetRequiredService<SessionProcess>());
        services.AddSingleton<ITrayProcessDiscovery>(provider => provider.GetRequiredService<SessionProcess>());
        services.AddSingleton<TraySupervisor>();
        services.AddSingleton<ITrayProcessRegistry>(provider => provider.GetRequiredService<TraySupervisor>());
        services.AddHostedService(provider => provider.GetRequiredService<TraySupervisor>());

        var transportConfig = AgentConfig.CreateUnpairedTransport(allowEnvironmentOverrides);
        services.AddSingleton(transportConfig);
        if (coordinator is null)
        {
            services.AddSingleton<RuntimeCoordinator>();
            services.AddHostedService(provider => provider.GetRequiredService<RuntimeCoordinator>());
        }
        else
        {
            services.AddSingleton(coordinator);
            services.AddHostedService<RuntimeCoordinator>(_ => coordinator);
        }
        services.AddSingleton(serviceProvider => new ServicePairing(AppContext.BaseDirectory, allowEnvironmentOverrides,
            (sessionId, ct) => serviceProvider.GetRequiredService<RuntimeCoordinator>().StartPairedRuntime(sessionId, ct),
            serviceProvider.GetRequiredService<PinTries>(), serviceProvider.GetRequiredService<ILogger<ServicePairing>>()));
        services.AddSingleton(serviceProvider => new TrayServerEvents
        {
            Pairing = serviceProvider.GetRequiredService<ServicePairing>(),
            Capabilities = (report, ct) =>
            {
                serviceProvider.GetRequiredService<DesktopCapabilitiesStore>().Update(report);
                return Task.CompletedTask;
            },
        });
        DesktopRuntime.AddServiceTransport(services, transportConfig);
        DesktopRuntime.AddPinTries(services);
        // #241: the closed question ("is the computer closed right now?"): the service's own restrictions, internet
        // pause, due page, PIN wait, SOS hold and ring; given to the paired host's updater through RuntimeCoordinator.
        // Beside it the signed-in question (#626, lead 8093386387 point 1): IInteractiveSessionSource.AnybodySignedIn.
        services.AddSingleton(provider => new ClosedComputer(
            provider.GetRequiredService<DesktopRestrictionState>(),
            provider.GetRequiredService<LocalRuleStore>(),
            provider.GetRequiredService<ServicePairing>(),
            provider.GetRequiredService<PinTries>(),
            somebodySignedIn: provider.GetRequiredService<IInteractiveSessionSource>().AnybodySignedIn));
    }
}
