using FamilyShield.Agent.Services.Update;
namespace FamilyShield.Agent.Services;

/// <summary>Dependency registration for the two OSRA hosts, with UI confined to the tray.</summary>
public static class DesktopRuntime
{
    public static void MigrateDataFolder() => DataFolder.MigrateOnce();

    public static IServiceCollection AddServiceTransport(IServiceCollection services, AgentConfig config, TrayServerEvents? events = null)
    {
        AddRestrictionState(services);
        services.AddSingleton(config);
        services.AddHttpClient<ApiClient>(client => client.BaseAddress = new Uri(config.ApiBase ?? AgentConfig.ProductionApiBase));
        services.AddSingleton<LocalRuleStore>();
        services.AddSingleton<ForegroundActivityAccumulator>();
        services.AddSingleton<IEnrollmentActivityGate>(provider =>
            provider.GetRequiredService<ForegroundActivityAccumulator>());
        services.AddSingleton<DesktopCapabilitiesStore>();
        if (events is not null) services.AddSingleton(events);
        services.AddSingleton<ITrayServerFactory, TrayPipeServerFactory>();
        services.AddSingleton<TrayServerWorker>();
        services.AddSingleton<ITrayCommandSink>(provider => provider.GetRequiredService<TrayServerWorker>());
        services.AddHostedService(provider => provider.GetRequiredService<TrayServerWorker>());
        return services;
    }

    public static IServiceCollection AddService(IServiceCollection services, AgentConfig config,
        ITrayCommandSink? transport = null, LocalRuleStore? store = null, DesktopCapabilitiesStore? capabilityStore = null,
        ClosedComputer? closed = null)
    {
        AddRestrictionState(services);
        // #241: the one question the updater asks ("is the computer closed right now?") is answered by the service's own
        // state, held in the service host; the paired host gets the same object.
        if (closed is not null) services.AddSingleton(closed);
        services.AddSingleton(config);
        services.AddHttpClient<ApiClient>(client => client.BaseAddress = new Uri(config.ApiBase ?? AgentConfig.ProductionApiBase));
        if (store is null) services.AddSingleton<LocalRuleStore>();
        else services.AddSingleton(store);
        if (capabilityStore is null) services.AddSingleton<DesktopCapabilitiesStore>();
        else services.AddSingleton(capabilityStore);
        if (transport is null)
        {
            services.AddSingleton<ForegroundActivityAccumulator>();
            services.AddSingleton(serviceProvider => new TrayServerEvents
            {
                Capabilities = (report, ct) =>
                {
                    serviceProvider.GetRequiredService<DesktopCapabilitiesStore>().Update(report);
                    return Task.CompletedTask;
                },
            });
            services.AddSingleton<ITrayServerFactory, TrayPipeServerFactory>();
            services.AddSingleton<TrayServerWorker>();
            services.AddSingleton<ITrayCommandSink>(provider => provider.GetRequiredService<TrayServerWorker>());
            services.AddHostedService(provider => provider.GetRequiredService<TrayServerWorker>());
        }
        else
        {
            services.AddSingleton(transport);
        }
        services.AddHostedService<WebFilterService>();
        services.AddHostedService<ProcessMonitor>();
        services.AddHostedService<RuleSyncService>();
        services.AddSingleton<WindowsUpdateRunner>();
        services.AddSingleton<IUpdateReporter>(provider => provider.GetRequiredService<WindowsUpdateRunner>());
        services.AddHostedService(provider => provider.GetRequiredService<WindowsUpdateRunner>());
        services.AddHostedService<TelemetryUploader>();
        return services;
    }

    /// <summary>Once for the computer, beside the pipe that every page's question comes through.</summary>
    public static void AddPinTries(IServiceCollection services)
    {
        services.AddSingleton<PinTries>();
        services.AddHostedService(provider => new PinTriesService(provider.GetRequiredService<PinTries>(),
            provider.GetRequiredService<ApiClient>(), provider.GetRequiredService<AgentConfig>(),
            provider.GetRequiredService<ILogger<PinTriesService>>()));
    }

    private static void AddRestrictionState(IServiceCollection services)
    {
        if (services.Any(descriptor => descriptor.ServiceType == typeof(IRestrictionStore))) return;
        services.AddSingleton<IRestrictionStore, FileDesktopRestrictionStore>();
        services.AddSingleton<DesktopRestrictionState>();
    }

    /// <summary>#1133: no <see cref="AgentConfig"/>, no <see cref="ApiClient"/> and no <see cref="LocalRuleStore"/> here. The tray asks the service.</summary>
    public static IServiceCollection AddTray(IServiceCollection services, bool pairingFileExists, bool allowEnvironmentOverrides)
    {
        services.AddSingleton(new ServiceLink(pairingFileExists));
        services.AddSingleton<TrayConnectionState>();
        services.AddSingleton<TrayUserActions>();
        services.AddSingleton<ITrayClient, TrayPipeClient>();
        services.AddSingleton<TrayPipeClientWorker>();
        services.AddSingleton<ITrayCommandSink>(provider => provider.GetRequiredService<TrayPipeClientWorker>());
        services.AddHostedService(provider => provider.GetRequiredService<TrayPipeClientWorker>());
        services.AddHostedService<TrayPairing>();
        services.AddHostedService<ForegroundActivityReporter>();
        services.AddHostedService<DesktopCapabilitiesReporter>();
        services.AddHostedService<ScreenTimeEnforcer>();
        if (!allowEnvironmentOverrides || SosHotkey.IsEnabled)
            services.AddHostedService<SosHotkey>();
        return services;
    }
}
