using FamilyShield.Agent.Services;

namespace OSRA.Service;

internal sealed class RuntimeCoordinator : BackgroundService
{
    private readonly AgentConfig _transportConfig;
    private readonly LocalRuleStore _store;
    private readonly ITrayCommandSink _sink;
    private readonly DesktopCapabilitiesStore _capabilities;
    private readonly Func<AgentConfig?> _load;
    private readonly Func<AgentConfig, IHost> _hostFactory;
    private readonly IEnrollmentActivityGate? _activity;
    private readonly Func<AgentConfig, bool, EnrollmentBoundaryResult>? _commit;
    private readonly CancellationTokenSource _lifetime = new();
    private readonly SemaphoreSlim _transition = new(1, 1);
    private readonly object _gate = new();
    private IHost? _runtime;
    private int _disposed;

    public RuntimeCoordinator(AgentConfig transportConfig, LocalRuleStore store, ITrayCommandSink sink,
        DesktopCapabilitiesStore capabilities, Func<AgentConfig?>? load = null, Func<AgentConfig, IHost>? hostFactory = null,
        IEnrollmentActivityGate? activity = null, Func<AgentConfig, bool, EnrollmentBoundaryResult>? commit = null)
    {
        _transportConfig = transportConfig;
        _store = store;
        _sink = sink;
        _capabilities = capabilities;
        _load = load ?? LoadConfiguration;
        _hostFactory = hostFactory ?? CreatePairedHost;
        _activity = activity;
        _commit = commit ?? CommitConfiguration;
    }

    public bool RuntimeStarted { get { lock (_gate) return _runtime is not null; } }

    protected override async Task ExecuteAsync(CancellationToken stoppingToken)
    {
        try
        {
            await StartPairedRuntime(0, stoppingToken);
            await Task.Delay(Timeout.InfiniteTimeSpan, stoppingToken);
        }
        catch (OperationCanceledException)
        {
        }
    }

    public async Task StartPairedRuntime(int sessionId, CancellationToken cancellationToken)
    {
        await _transition.WaitAsync(cancellationToken);
        try
        {
            _activity?.PauseEnrollmentSampling();
            var loaded = _load();
            IHost? previous;
            lock (_gate) previous = _runtime;
            if (loaded is null)
            {
                if (previous is null) _activity?.ResumeEnrollmentSampling();
                return;
            }
            if (previous is not null && string.Equals(
                    _transportConfig.LocalEnrollmentId, loaded.LocalEnrollmentId, StringComparison.Ordinal))
            {
                _activity?.ResumeEnrollmentSampling();
                return;
            }

            if (previous is not null)
            {
                await previous.StopAsync(_lifetime.Token);
                lock (_gate) _runtime = null;
                previous.Dispose();
            }
            var hadFractionalCarry = _activity?.ResetEnrollmentCarry() ?? false;
            _commit!(loaded, hadFractionalCarry);
            _transportConfig.UpdateIdentityFrom(loaded);
            var next = _hostFactory(_transportConfig.ForService());
            await next.StartAsync(_lifetime.Token);
            lock (_gate) _runtime = next;
            _activity?.ResumeEnrollmentSampling();
        }
        finally
        {
            _transition.Release();
        }
    }

    private AgentConfig? LoadConfiguration()
    {
#if DEBUG
        const bool allowEnvironmentOverrides = true;
#else
        const bool allowEnvironmentOverrides = false;
#endif
        return new EnrollmentStartupGate(_store, AppContext.BaseDirectory, allowEnvironmentOverrides)
            .LoadForTransition()?.ForService();
    }

    private EnrollmentBoundaryResult CommitConfiguration(AgentConfig config, bool hasFractionalCarry)
    {
#if DEBUG
        const bool allowEnvironmentOverrides = true;
#else
        const bool allowEnvironmentOverrides = false;
#endif
        return new EnrollmentStartupGate(_store, AppContext.BaseDirectory, allowEnvironmentOverrides)
            .Commit(config, hasFractionalCarry);
    }

    private IHost CreatePairedHost(AgentConfig config)
    {
        var builder = Host.CreateApplicationBuilder(new HostApplicationBuilderSettings
        {
            ContentRootPath = AppContext.BaseDirectory,
        });
        DesktopRuntime.AddService(builder.Services, config, _sink, _store, _capabilities);
        return builder.Build();
    }

    public override void Dispose()
    {
        if (Interlocked.Exchange(ref _disposed, 1) != 0) return;
        _lifetime.Cancel();
        _runtime?.Dispose();
        _lifetime.Dispose();
        base.Dispose();
    }
}
