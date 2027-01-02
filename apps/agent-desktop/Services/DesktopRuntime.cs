using FamilyShield.Agent.Services.Update;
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
            services.AddSingleton(serviceProvider => Events(serviceProvider));
            services.AddSingleton<ITrayServerFactory, TrayPipeServerFactory>();
            services.AddSingleton<TrayServerWorker>();
            services.AddSingleton<ITrayCommandSink>(provider => provider.GetRequiredService<TrayServerWorker>());
            services.AddHostedService(provider => provider.GetRequiredService<TrayServerWorker>());
        }
        else
        {
            services.AddSingleton(transport);
        }
        services.AddHostedService<ProcessMonitor>();
        services.AddHostedService<RuleSyncService>();
        services.AddSingleton<WindowsUpdateRunner>();
        services.AddSingleton<IUpdateReporter>(provider => provider.GetRequiredService<WindowsUpdateRunner>());
        services.AddHostedService(provider => provider.GetRequiredService<WindowsUpdateRunner>());
        services.AddHostedService<TelemetryUploader>();
        // Last, because a host stops its workers one after the other, the last one first. The end of the service has a limit,
        // and the DNS lists must be back before a slower worker has used it up (#624).
        services.AddHostedService<WebFilterService>();
        return services;
    }

    /// <summary>What the service does with the words of a tray.</summary>
    internal static TrayServerEvents Events(IServiceProvider provider, ServicePairing? pairing = null)
    {
        return new TrayServerEvents
        {
            Pairing = pairing,
            // osra-security#241: the named account belongs to one pairing, so the earlier one goes. The trays' worker lets only
            // the window that has just paired the computer name a new one, once.
            NewPairing = Adopt,
            ChildAccount = (sessionId, sid, _) =>
            {
                provider.GetRequiredService<IChildAccountSource>().Stage(sessionId, sid);
                Adopt(sessionId);
                return Task.CompletedTask;
            },
            Capabilities = (userSid, report, _) =>
            {
                // osra-security#241: the service decides from its own read of the local Administrators group.
                var child = provider.GetRequiredService<IChildAccountSource>();
                provider.GetRequiredService<DesktopCapabilitiesStore>().Update(report, userSid, child.ChildSid, sid => AdministratorsGroup.LocalState(sid));
                return Task.CompletedTask;
            },
        };

        void Adopt(int sessionId)
        {
            if (!provider.GetRequiredService<IChildAccountSource>().AdoptForPairing(sessionId))
                provider.GetService<ILogger<TrayServerWorker>>()?.LogWarning(
                    "Could not save the child's account choice for this pairing; the report stays not known");
        }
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
        services.AddHostedService<PageReporter>();
        services.AddHostedService<ForegroundActivityReporter>();
        services.AddHostedService<DesktopCapabilitiesReporter>();
        services.AddHostedService<ScreenTimeEnforcer>();
        if (!allowEnvironmentOverrides || SosHotkey.IsEnabled)
            services.AddHostedService<SosHotkey>();
        return services;
    }
}
