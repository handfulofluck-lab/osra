using FamilyShield.Agent.Services;
using Microsoft.Extensions.DependencyInjection;
using Microsoft.Extensions.Hosting;
using Microsoft.Extensions.Logging.Abstractions;
using OSRA.Service;
using Xunit;

namespace FamilyShield.Agent.Tests;

public sealed class DesktopCompositionTests
{
    [Fact]
    public async Task ServiceAndTrayResolveOneWorkerPerHost()
    {
        var directory = Path.Combine(Path.GetTempPath(), "osra-composition-tests", Guid.NewGuid().ToString("N"));
        Directory.CreateDirectory(directory);
        var store = new LocalRuleStore(NullLogger<LocalRuleStore>.Instance,
            Path.Combine(directory, "rules.db"), Path.Combine(directory, "status.json"));
        try
        {
            var services = new ServiceCollection().AddLogging();
            services.AddSingleton<IInteractiveSessionSource>(new FakeSessions([]));
            services.AddSingleton<ITrayProcessRegistry>(new FakeRegistry());
            DesktopRuntime.AddServiceTransport(services, new AgentConfig { ApiBase = AgentConfig.ProductionApiBase }, new TrayServerEvents());
            var storeRegistration = Assert.Single(services.Where(descriptor => descriptor.ServiceType == typeof(IRestrictionStore)));
            Assert.Equal(typeof(FileDesktopRestrictionStore), storeRegistration.ImplementationType);
            services.Remove(storeRegistration);
            services.AddSingleton<IRestrictionStore>(new FileDesktopRestrictionStore(
                Path.Combine(directory, "restrictions.json"), directoryIsTrusted: _ => true));
            UseStore(services, store);
            await using var provider = services.BuildServiceProvider();

            var sink = provider.GetRequiredService<ITrayCommandSink>();
            var worker = provider.GetRequiredService<IEnumerable<IHostedService>>().OfType<TrayServerWorker>().Single();
            Assert.Same(sink, worker);
            Assert.IsType<FileDesktopRestrictionStore>(provider.GetRequiredService<IRestrictionStore>());

            // The same kind of host as src/OSRA/Program.cs: it brings what TrayPairing needs to end the program.
            var trayBuilder = Host.CreateApplicationBuilder();
            var trayServices = trayBuilder.Services;
            DesktopRuntime.AddTray(trayServices, pairingFileExists: true, allowEnvironmentOverrides: false);
            var trayHost = trayBuilder.Build();
            await using var trayEnd = (IAsyncDisposable)trayHost;
            var trayProvider = trayHost.Services;
            var traySink = trayProvider.GetRequiredService<ITrayCommandSink>();
            var trayWorker = trayProvider.GetRequiredService<IEnumerable<IHostedService>>().OfType<TrayPipeClientWorker>().Single();
            Assert.Same(traySink, trayWorker);
        }
        finally
        {
            store.Dispose();
            try { Directory.Delete(directory, recursive: true); } catch (Exception) { }
        }
    }

    [Fact]
    public async Task PairedServiceAndCoordinatorAlsoResolveOneInstanceEach()
    {
        var directory = Path.Combine(Path.GetTempPath(), "osra-composition-tests", Guid.NewGuid().ToString("N"));
        Directory.CreateDirectory(directory);
        var store = new LocalRuleStore(NullLogger<LocalRuleStore>.Instance,
            Path.Combine(directory, "rules.db"), Path.Combine(directory, "status.json"));
        try
        {
            var paired = new ServiceCollection().AddLogging();
            paired.AddSingleton<IInteractiveSessionSource>(new FakeSessions([]));
            paired.AddSingleton<ITrayProcessRegistry>(new FakeRegistry());
            DesktopRuntime.AddService(paired, new AgentConfig { ApiBase = AgentConfig.ProductionApiBase });
            UseStore(paired, store);
            UseRestrictionStore(paired, directory);
            await using var pairedProvider = paired.BuildServiceProvider();
            var sink = pairedProvider.GetRequiredService<ITrayCommandSink>();
            var worker = pairedProvider.GetRequiredService<IEnumerable<IHostedService>>().OfType<TrayServerWorker>().Single();
            Assert.Same(sink, worker);
            // The last one is stopped first: no other worker may use up the time in which the DNS lists come back (#624).
            Assert.IsType<WebFilterService>(pairedProvider.GetRequiredService<IEnumerable<IHostedService>>().Last());

            var unpaired = new ServiceCollection().AddLogging();
            ServiceHostComposition.ConfigureServices(unpaired);
            var storeRegistration = Assert.Single(unpaired.Where(descriptor => descriptor.ServiceType == typeof(IRestrictionStore)));
            unpaired.Remove(storeRegistration);
            unpaired.AddSingleton<IRestrictionStore>(new FileDesktopRestrictionStore(
                Path.Combine(directory, "restrictions.json"), directoryIsTrusted: _ => true));
            UseStore(unpaired, store);
            await using var unpairedProvider = unpaired.BuildServiceProvider();
            var coordinator = unpairedProvider.GetRequiredService<RuntimeCoordinator>();
            var hostedCoordinator = unpairedProvider.GetRequiredService<IEnumerable<IHostedService>>()
                .OfType<RuntimeCoordinator>().Single();
            Assert.Same(coordinator, hostedCoordinator);
        }
        finally
        {
            store.Dispose();
            try { Directory.Delete(directory, recursive: true); } catch (Exception) { }
        }
    }

    [Fact]
    public async Task PairingEventStartsTheComposedRuntimeCoordinator()
    {
        var directory = Path.Combine(Path.GetTempPath(), "osra-composition-tests", Guid.NewGuid().ToString("N"));
        Directory.CreateDirectory(directory);
        var store = new LocalRuleStore(NullLogger<LocalRuleStore>.Instance,
            Path.Combine(directory, "rules.db"), Path.Combine(directory, "status.json"));
        try
        {
            var transport = new AgentConfig { ApiBase = AgentConfig.ProductionApiBase };
            var sink = new FakeSink();
            var capabilities = new DesktopCapabilitiesStore();
            var host = new FakeHost();
            var coordinator = new RuntimeCoordinator(transport, store, sink, capabilities,
                () => new AgentConfig
                {
                    DeviceJwt = "identity-jwt",
                    DeviceId = "device-1",
                    LocalEnrollmentId = "enrollment-a",
                    ChildId = "child-1",
                    HmacSecret = "identity-hmac",
                    ParentPin = "4821",
                }, _ => host);
            var services = new ServiceCollection().AddLogging();
            ServiceHostComposition.ConfigureServices(services, coordinator);
            services.Remove(services.Last(descriptor => descriptor.ServiceType == typeof(LocalRuleStore)));
            services.AddSingleton(store);
            services.AddSingleton<IRestrictionStore>(new FileDesktopRestrictionStore(
                Path.Combine(directory, "restrictions.json"), directoryIsTrusted: _ => true));
            await using var provider = services.BuildServiceProvider();

            var events = provider.GetRequiredService<TrayServerEvents>();
            await events.Pairing!.Paired(1, CancellationToken.None);

            Assert.True(coordinator.RuntimeStarted);
            Assert.Equal(1, host.StartCalls);
            Assert.Equal(AgentConfig.ProductionApiBase, transport.ApiBase);
            Assert.True(transport.EnforceWebFilter);
        }
        finally
        {
            store.Dispose();
            try { Directory.Delete(directory, recursive: true); } catch (Exception) { }
        }
    }

    private static void UseStore(IServiceCollection services, LocalRuleStore store)
    {
        foreach (var descriptor in services.Where(descriptor => descriptor.ServiceType == typeof(LocalRuleStore)).ToArray())
            services.Remove(descriptor);
        services.AddSingleton(store);
    }

    private static void UseRestrictionStore(IServiceCollection services, string directory)
    {
        var registration = Assert.Single(services.Where(descriptor => descriptor.ServiceType == typeof(IRestrictionStore)));
        Assert.Equal(typeof(FileDesktopRestrictionStore), registration.ImplementationType);
        services.Remove(registration);
        services.AddSingleton<IRestrictionStore>(new FileDesktopRestrictionStore(
            Path.Combine(directory, "restrictions.json"), directoryIsTrusted: _ => true));
    }

    private sealed class FakeSessions(IReadOnlyList<InteractiveSession> sessions) : IInteractiveSessionSource
    {
        public IReadOnlyList<InteractiveSession> List() => sessions;
    }

    private sealed class FakeRegistry : ITrayProcessRegistry
    {
        public int? ProcessIdForSession(int sessionId) => 42;
    }

    private sealed class FakeSink : ITrayCommandSink
    {
        public Task SendAsync(TrayMessage message, CancellationToken cancellationToken = default) => Task.CompletedTask;
    }

    private sealed class FakeHost : IHost
    {
        public int StartCalls { get; private set; }
        public IServiceProvider Services => throw new NotSupportedException();
        public Task StartAsync(CancellationToken cancellationToken = default)
        {
            StartCalls++;
            return Task.CompletedTask;
        }
        public Task StopAsync(CancellationToken cancellationToken = default) => Task.CompletedTask;
        public void Dispose() { }
    }
}
