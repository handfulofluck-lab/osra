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
        services.AddSingleton<ITrayActivationGate>(serviceProvider => new ServiceTrayActivationGate(
            () => config is not null || serviceProvider.GetRequiredService<RuntimeCoordinator>().RuntimeStarted));
        services.AddSingleton<TraySupervisor>();
        services.AddSingleton<ITrayProcessRegistry>(provider => provider.GetRequiredService<TraySupervisor>());
        services.AddHostedService(provider => provider.GetRequiredService<TraySupervisor>());
        if (config is not null)
        {
            DesktopRuntime.AddService(services, config);
            return;
        }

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
            PairingComplete = (sessionId, ct) => serviceProvider.GetRequiredService<RuntimeCoordinator>().StartPairedRuntime(sessionId, ct),
            Capabilities = (report, ct) =>
            {
                serviceProvider.GetRequiredService<DesktopCapabilitiesStore>().Update(report);
                return Task.CompletedTask;
            },
        });
        DesktopRuntime.AddServiceTransport(services, transportConfig);
    }

    private sealed class ServiceTrayActivationGate(Func<bool> isReady) : ITrayActivationGate
    {
        public bool IsReady => isReady();
    }
}
