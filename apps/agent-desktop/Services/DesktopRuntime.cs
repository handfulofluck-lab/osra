using Microsoft.Extensions.DependencyInjection.Extensions;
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
        services.TryAddSingleton<IChildAccountSource, FileChildAccountSource>();
        if (events is not null) services.AddSingleton(events);
        services.AddSingleton<ITrayServerFactory, TrayPipeServerFactory>();
        services.AddSingleton<TrayServerWorker>();
        services.AddSingleton<ITrayCommandSink>(provider => provider.GetRequiredService<TrayServerWorker>());
        services.AddHostedService(provider => provider.GetRequiredService<TrayServerWorker>());
        return services;
    }

    public static IServiceCollection AddService(IServiceCollection services, AgentConfig config,
        ITrayCommandSink? transport = null, LocalRuleStore? store = null, DesktopCapabilitiesStore? capabilityStore = null)
    {
        AddRestrictionState(services);
        services.AddSingleton(config);
        services.AddHttpClient<ApiClient>(client => client.BaseAddress = new Uri(config.ApiBase ?? AgentConfig.ProductionApiBase));
        if (store is null) services.AddSingleton<LocalRuleStore>();
        else services.AddSingleton(store);
        if (capabilityStore is null) services.AddSingleton<DesktopCapabilitiesStore>();
        else services.AddSingleton(capabilityStore);
        services.TryAddSingleton<IChildAccountSource, FileChildAccountSource>();
        if (transport is null)
        {
            services.AddSingleton<ForegroundActivityAccumulator>();
            services.AddSingleton(serviceProvider => new TrayServerEvents
            {
                PairingComplete = (sessionId, ct) =>
                {
                    var child = serviceProvider.GetRequiredService<IChildAccountSource>();
                    if (!child.AdoptForPairing(sessionId))
                        serviceProvider.GetService<ILogger<TrayServerWorker>>()?.LogWarning(
                            "Could not save the child's account choice for this pairing; the report stays not known");
                    return Task.CompletedTask;
                },
                ChildAccount = (sessionId, sid, ct) =>
                {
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
        services.AddHostedService<TelemetryUploader>();
        return services;
    }

    private static void AddRestrictionState(IServiceCollection services)
    {
        if (services.Any(descriptor => descriptor.ServiceType == typeof(IRestrictionStore))) return;
        services.AddSingleton<IRestrictionStore, FileDesktopRestrictionStore>();
        services.AddSingleton<DesktopRestrictionState>();
    }

    public static IServiceCollection AddTray(IServiceCollection services, AgentConfig config)
    {
        services.AddSingleton(config);
        services.AddHttpClient<ApiClient>(client => client.BaseAddress = new Uri(config.ApiBase ?? AgentConfig.ProductionApiBase));
        services.AddSingleton<LocalRuleStore>();
        services.AddSingleton<TrayConnectionState>();
        services.AddSingleton<TrayUserActions>();
        services.AddSingleton<ITrayClient, TrayPipeClient>();
        services.AddSingleton<TrayPipeClientWorker>();
        services.AddSingleton<ITrayCommandSink>(provider => provider.GetRequiredService<TrayPipeClientWorker>());
        services.AddHostedService(provider => provider.GetRequiredService<TrayPipeClientWorker>());
        services.AddHostedService<ForegroundActivityReporter>();
        services.AddHostedService<DesktopCapabilitiesReporter>();
        services.AddHostedService<ScreenTimeEnforcer>();
        if (!config.AllowEnvironmentOverrides || SosHotkey.IsEnabled)
            services.AddHostedService<SosHotkey>();
        return services;
    }
}
