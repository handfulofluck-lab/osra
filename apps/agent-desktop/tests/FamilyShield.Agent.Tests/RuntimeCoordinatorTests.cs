using FamilyShield.Agent.Services;
using OSRA.Service;
using Microsoft.Extensions.Hosting;
using Microsoft.Extensions.DependencyInjection;
using Microsoft.Extensions.Logging.Abstractions;
using Xunit;

namespace FamilyShield.Agent.Tests;

[Collection("Environment variables")]
public sealed class RuntimeCoordinatorTests
{
    [Fact]
    public async Task UnpairedServiceStartsRuntimeOnlyAfterPairingAndOnlyOnce()
    {
        var dir = Path.Combine(Path.GetTempPath(), "osra-runtime-tests", Guid.NewGuid().ToString("N"));
        var transport = new AgentConfig { ApiBase = AgentConfig.ProductionApiBase };
        var store = new LocalRuleStore(NullLogger<LocalRuleStore>.Instance,
            Path.Combine(dir, "agent.db"), Path.Combine(dir, "status.json"));
        var sink = new FakeSink();
        var capabilities = new DesktopCapabilitiesStore();
        AgentConfig? stored = null;
        var loadCalls = 0;
        var host = new FakeHost();
        var coordinator = new RuntimeCoordinator(transport, store, sink, capabilities,
            () => { loadCalls++; return stored; }, config => { host.Config = config; return host; });

        await coordinator.StartPairedRuntime(1, CancellationToken.None);
        Assert.Equal(1, loadCalls);
        Assert.False(coordinator.RuntimeStarted);

        stored = new AgentConfig
        {
            ApiBase = "https://untrusted.invalid",
            DeviceJwt = "identity-jwt",
            DeviceId = "device-1",
            LocalEnrollmentId = "enrollment-a",
            ChildId = "child-1",
            HmacSecret = "identity-hmac",
            ParentPin = "4821",
            EnforceWebFilter = false,
        };
        await coordinator.StartPairedRuntime(1, CancellationToken.None);
        await coordinator.StartPairedRuntime(1, CancellationToken.None);

        Assert.Equal(3, loadCalls);
        Assert.Equal(1, host.StartCalls);
        Assert.True(coordinator.RuntimeStarted);
        Assert.Equal("identity-jwt", transport.DeviceJwt);
        Assert.Equal("device-1", transport.DeviceId);
        Assert.Equal("child-1", transport.ChildId);
        Assert.Equal("identity-hmac", transport.HmacSecret);
        Assert.Equal(AgentConfig.ProductionApiBase, transport.ApiBase);
        Assert.Null(transport.ParentPin);
        Assert.True(transport.EnforceWebFilter);
        Assert.Equal("identity-jwt", host.Config!.DeviceJwt);
        Assert.Equal(AgentConfig.ProductionApiBase, host.Config.ApiBase);
        Assert.Null(host.Config.ParentPin);
        coordinator.Dispose();
        Assert.True(host.Disposed);
        store.Dispose();
        try { Directory.Delete(dir, recursive: true); } catch (Exception) { }
    }

    [Fact]
    public void UnpairedTransportResolvesItsWorker()
    {
        var dir = Path.Combine(Path.GetTempPath(), "osra-runtime-tests", Guid.NewGuid().ToString("N"));
        Directory.CreateDirectory(dir);
        var store = new LocalRuleStore(NullLogger<LocalRuleStore>.Instance,
            Path.Combine(dir, "agent.db"), Path.Combine(dir, "status.json"));
        try
        {
            var services = new ServiceCollection();
            services.AddLogging();
            ServiceHostComposition.ConfigureServices(services);
            services.Remove(services.Single(service => service.ServiceType == typeof(LocalRuleStore)));
            services.AddSingleton(store);
            using var provider = services.BuildServiceProvider();

            Assert.NotNull(provider.GetRequiredService<ITrayCommandSink>());
        }
        finally
        {
            store.Dispose();
            try { Directory.Delete(dir, recursive: true); } catch (Exception) { }
        }
    }

    [Fact]
    public async Task DebugUnpairedCompositionHonorsApiBaseAndFilterOverrideWithoutRestart()
    {
        var savedApiBase = Environment.GetEnvironmentVariable("API_BASE");
        var savedWebFilter = Environment.GetEnvironmentVariable("FS_WEB_FILTER");
        var dir = Path.Combine(Path.GetTempPath(), "osra-runtime-tests", Guid.NewGuid().ToString("N"));
        Directory.CreateDirectory(dir);
        var store = new LocalRuleStore(NullLogger<LocalRuleStore>.Instance,
            Path.Combine(dir, "agent.db"), Path.Combine(dir, "status.json"));
        try
        {
            Environment.SetEnvironmentVariable("API_BASE", "https://api.staging.osratech.com");
            Environment.SetEnvironmentVariable("FS_WEB_FILTER", "0");

            var services = new ServiceCollection();
            services.AddLogging();
            ServiceHostComposition.ConfigureServices(services);
            services.Remove(services.Single(service => service.ServiceType == typeof(LocalRuleStore)));
            services.AddSingleton(store);
            using var provider = services.BuildServiceProvider();

            var transport = provider.GetRequiredService<AgentConfig>();
            var host = new FakeHost();
            var stored = new AgentConfig
            {
                ApiBase = "https://untrusted.invalid",
                DeviceJwt = "identity-jwt",
                DeviceId = "device-1",
                LocalEnrollmentId = "enrollment-a",
                ChildId = "child-1",
                HmacSecret = "identity-hmac",
                ParentPin = "4821",
                EnforceWebFilter = true,
            };
            var coordinator = new RuntimeCoordinator(
                transport,
                store,
                new FakeSink(),
                new DesktopCapabilitiesStore(),
                () => stored,
                config => { host.Config = config; return host; });

            await coordinator.StartPairedRuntime(1, CancellationToken.None);

            Assert.True(coordinator.RuntimeStarted);
            Assert.Equal("identity-jwt", host.Config!.DeviceJwt);
            Assert.Null(host.Config.ParentPin);
#if DEBUG
            Assert.True(transport.AllowEnvironmentOverrides);
            Assert.Equal("https://api.staging.osratech.com", host.Config.ApiBase);
            Assert.False(host.Config.EnforceWebFilter);
#else
            Assert.False(transport.AllowEnvironmentOverrides);
            Assert.Equal(AgentConfig.ProductionApiBase, host.Config.ApiBase);
            Assert.True(host.Config.EnforceWebFilter);
#endif
            coordinator.Dispose();
        }
        finally
        {
            Environment.SetEnvironmentVariable("API_BASE", savedApiBase);
            Environment.SetEnvironmentVariable("FS_WEB_FILTER", savedWebFilter);
            store.Dispose();
            try { Directory.Delete(dir, recursive: true); } catch (Exception) { }
        }
    }

    // As the service composes itself, in the build that this test runs in. Mutant: read the address from outside in Release.
    [Fact]
    public void AReleaseBuildPairsOnlyWithTheLiveServer()
    {
        var saved = Environment.GetEnvironmentVariable("API_BASE");
        try
        {
            Environment.SetEnvironmentVariable("API_BASE", "https://api.staging.osratech.com");
            var services = new ServiceCollection();
            services.AddLogging();
            ServiceHostComposition.ConfigureServices(services);
            using var provider = services.BuildServiceProvider();
#if DEBUG
            const string expected = "https://api.staging.osratech.com";
#else
            const string expected = AgentConfig.ProductionApiBase;
#endif
            Assert.Equal(expected, provider.GetRequiredService<ServicePairing>().ApiBase);
        }
        finally
        {
            Environment.SetEnvironmentVariable("API_BASE", saved);
        }
    }

    [Theory]
    [InlineData(true, "https://api.staging.osratech.com", false)]
    [InlineData(false, AgentConfig.ProductionApiBase, true)]
    public async Task UnpairedTransportModeControlsApiBaseAndFilterOverrideOnFirstPairing(
        bool allowEnvironmentOverrides,
        string expectedApiBase,
        bool expectedEnforceWebFilter)
    {
        var savedApiBase = Environment.GetEnvironmentVariable("API_BASE");
        var savedWebFilter = Environment.GetEnvironmentVariable("FS_WEB_FILTER");
        var dir = Path.Combine(Path.GetTempPath(), "osra-runtime-tests", Guid.NewGuid().ToString("N"));
        Directory.CreateDirectory(dir);
        var store = new LocalRuleStore(NullLogger<LocalRuleStore>.Instance,
            Path.Combine(dir, "agent.db"), Path.Combine(dir, "status.json"));
        try
        {
            Environment.SetEnvironmentVariable("API_BASE", "https://api.staging.osratech.com");
            Environment.SetEnvironmentVariable("FS_WEB_FILTER", "0");

            var services = new ServiceCollection();
            services.AddLogging();
            ServiceHostComposition.ConfigureServices(services, allowEnvironmentOverrides: allowEnvironmentOverrides);
            services.Remove(services.Single(service => service.ServiceType == typeof(LocalRuleStore)));
            services.AddSingleton(store);
            using var provider = services.BuildServiceProvider();

            var transport = provider.GetRequiredService<AgentConfig>();
            var host = new FakeHost();
            var stored = new AgentConfig
            {
                ApiBase = "https://untrusted.invalid",
                DeviceJwt = "identity-jwt",
                DeviceId = "device-1",
                LocalEnrollmentId = "enrollment-a",
                ChildId = "child-1",
                HmacSecret = "identity-hmac",
                ParentPin = "4821",
                EnforceWebFilter = !expectedEnforceWebFilter,
            };
            var coordinator = new RuntimeCoordinator(
                transport,
                store,
                new FakeSink(),
                new DesktopCapabilitiesStore(),
                () => stored,
                config => { host.Config = config; return host; });

            await coordinator.StartPairedRuntime(1, CancellationToken.None);

            Assert.True(coordinator.RuntimeStarted);
            Assert.Equal(allowEnvironmentOverrides, transport.AllowEnvironmentOverrides);
            Assert.Equal(expectedApiBase, transport.ApiBase);
            // Mutant: one fixed address for the pairing window in every build, or the environment's in Release.
            Assert.Equal(expectedApiBase, new ServicePairing(dir, allowEnvironmentOverrides, (_, _) => Task.CompletedTask,
                null!, NullLogger.Instance, null).ApiBase);
            Assert.Equal(expectedEnforceWebFilter, transport.EnforceWebFilter);
            Assert.Equal(expectedApiBase, host.Config!.ApiBase);
            Assert.Equal(expectedEnforceWebFilter, host.Config.EnforceWebFilter);
            Assert.Equal("identity-jwt", host.Config.DeviceJwt);
            Assert.Null(host.Config.ParentPin);
            coordinator.Dispose();
        }
        finally
        {
            Environment.SetEnvironmentVariable("API_BASE", savedApiBase);
            Environment.SetEnvironmentVariable("FS_WEB_FILTER", savedWebFilter);
            store.Dispose();
            try { Directory.Delete(dir, recursive: true); } catch (Exception) { }
        }
    }

    private sealed class FakeSink : ITrayCommandSink
    {
        public Task SendAsync(TrayMessage message, CancellationToken cancellationToken = default) => Task.CompletedTask;
    }

    private sealed class FakeHost : IHost
    {
        public int StartCalls { get; private set; }
        public bool Disposed { get; private set; }
        public AgentConfig? Config { get; set; }
        public IServiceProvider Services => throw new NotSupportedException();
        public Task StartAsync(CancellationToken cancellationToken = default)
        {
            StartCalls++;
            return Task.CompletedTask;
        }
        public Task StopAsync(CancellationToken cancellationToken = default) => Task.CompletedTask;
        public void Dispose() => Disposed = true;
    }
}
