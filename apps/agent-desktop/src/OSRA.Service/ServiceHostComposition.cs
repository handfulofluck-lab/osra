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
        services.AddSingleton(serviceProvider => new TrayServerEvents
        {
            PairingComplete = (sessionId, ct) =>
            {
                // osra-security#241: the named account belongs to one pairing — the previous choice goes, and
                // only a choice staged from this same sign-in session is adopted.
                var child = serviceProvider.GetRequiredService<IChildAccountSource>();
                if (!child.AdoptForPairing(sessionId))
                    serviceProvider.GetService<ILogger<TrayServerWorker>>()?.LogWarning(
                        "Could not save the child's account choice for this pairing; the report stays not known");
                return serviceProvider.GetRequiredService<RuntimeCoordinator>().StartPairedRuntime(sessionId, ct);
            },
            ChildAccount = (sessionId, sid, ct) =>
            {
                // Staged in memory only; it becomes the named account when this session's pairing completes.
                serviceProvider.GetRequiredService<IChildAccountSource>().Stage(sessionId, sid);
                return Task.CompletedTask;
            },
            Capabilities = (userSid, report, ct) =>
            {
                // osra-security#241: the service decides from its own read of the local Administrators group.
                var child = serviceProvider.GetRequiredService<IChildAccountSource>();
                serviceProvider.GetRequiredService<DesktopCapabilitiesStore>().Update(report, userSid, child.ChildSid, sid => AdministratorsGroup.LocalState(sid));
                return Task.CompletedTask;
            },
        });
        DesktopRuntime.AddServiceTransport(services, transportConfig);
    }
}
