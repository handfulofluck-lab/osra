using System.Runtime.ExceptionServices;
using FamilyShield.Agent.Services;
using Microsoft.Extensions.Logging.Abstractions;

namespace OSRA.Service;

internal sealed class RuntimeCoordinator : BackgroundService
{
    internal static readonly TimeSpan DefaultCleanupStopTimeout = TimeSpan.FromSeconds(10);

    private readonly AgentConfig _transportConfig;
    private readonly LocalRuleStore _store;
    private readonly ITrayCommandSink _sink;
    private readonly DesktopCapabilitiesStore _capabilities;
    private readonly Func<AgentConfig?> _load;
    private readonly Func<AgentConfig, IHost> _hostFactory;
    private readonly IEnrollmentActivityGate? _activity;
    private readonly Func<AgentConfig, bool, EnrollmentBoundaryResult>? _commit;
    private readonly Func<TimeSpan, CancellationToken, Task> _delay;
    private readonly TimeSpan _cleanupStopTimeout;
    private readonly ILogger<RuntimeCoordinator> _logger;
    private readonly SemaphoreSlim _transition = new(1, 1);
    private readonly object _gate = new();
    private CancellationTokenSource _lifetime = new();
    private CancellationToken _stoppingToken;
    private bool _shutdownRequested;
    private IHost? _runtime;
    // The one host that a transition is stopping at this moment. The end of the service and Dispose leave this host to it and take
    // every other. It ends under _gate in the same step in which the host leaves _runtime or its stop has failed.
    private IHost? _stoppedByChange;
    private PendingHostShutdown? _pendingShutdown;
    private IHost? _uncertainFaultedHost;
    private bool _cleanupUnconfirmed;
    private long _transitionVersion;
    private long _armedVersion;
    private bool _retryPending;
    private int _consecutiveFailures;
    private TaskCompletionSource _retrySignal = NewSignal();
    private TaskCompletionSource _idleParked = NewSignal();
    private CancellationTokenSource? _retryWaitCts;
    private int _executeLoopIterations;
    private int _disposed;

    public RuntimeCoordinator(AgentConfig transportConfig, LocalRuleStore store, ITrayCommandSink sink,
        DesktopCapabilitiesStore capabilities, Func<AgentConfig?>? load = null, Func<AgentConfig, IHost>? hostFactory = null,
        IEnrollmentActivityGate? activity = null, Func<AgentConfig, bool, EnrollmentBoundaryResult>? commit = null,
        Func<TimeSpan, CancellationToken, Task>? delay = null, TimeSpan? cleanupStopTimeout = null,
        ILogger<RuntimeCoordinator>? logger = null)
    {
        _transportConfig = transportConfig;
        _store = store;
        _sink = sink;
        _capabilities = capabilities;
        _load = load ?? LoadConfiguration;
        _hostFactory = hostFactory ?? CreatePairedHost;
        _activity = activity;
        _commit = commit ?? CommitConfiguration;
        _delay = delay ?? Task.Delay;
        _cleanupStopTimeout = cleanupStopTimeout ?? DefaultCleanupStopTimeout;
        _logger = logger ?? NullLogger<RuntimeCoordinator>.Instance;
    }

    public bool RuntimeStarted { get { lock (_gate) return _runtime is not null; } }

    internal bool HasPendingRetryForTests { get { lock (_gate) return _retryPending; } }
    internal int ExecuteLoopIterationsForTests => Volatile.Read(ref _executeLoopIterations);

    internal Task WaitForIdleForTests()
    {
        lock (_gate) return _idleParked.Task;
    }

    internal Task WaitForPendingCleanupForTests()
    {
        lock (_gate) return _pendingShutdown?.CleanupTask ?? Task.CompletedTask;
    }

    internal static TimeSpan ComputeRetryDelay(int failureCount) => failureCount switch
    {
        <= 1 => TimeSpan.FromSeconds(2),
        2 => TimeSpan.FromSeconds(4),
        3 => TimeSpan.FromSeconds(8),
        4 => TimeSpan.FromSeconds(16),
        _ => TimeSpan.FromSeconds(30),
    };

    internal void CancelLifetimeForTests()
    {
        lock (_gate)
        {
            if (Volatile.Read(ref _disposed) == 0)
            {
                _lifetime.Cancel();
            }
        }
    }

    protected override async Task ExecuteAsync(CancellationToken stoppingToken)
    {
        lock (_gate)
        {
            _stoppingToken = stoppingToken;
            if (stoppingToken.IsCancellationRequested)
            {
                _shutdownRequested = true;
            }
        }

        using var shutdownRegistration = stoppingToken.Register(OnShutdownRequested);

        await TryRunBackgroundAttemptAsync(stoppingToken);

        while (!IsShuttingDown(stoppingToken))
        {
            Interlocked.Increment(ref _executeLoopIterations);
            bool retryPending;
            long armedVersion;
            int failures;
            Task waitSignal;
            TaskCompletionSource? idleParked = null;
            lock (_gate)
            {
                if (_retryPending && _armedVersion < _transitionVersion)
                {
                    // Stale retry superseded by a newer transition that did not arm a retry.
                    // Never clears a newer retry (which always has _armedVersion == _transitionVersion).
                    _retryPending = false;
                }
                retryPending = _retryPending;
                armedVersion = _armedVersion;
                failures = _consecutiveFailures;
                waitSignal = _retrySignal.Task;
                if (!retryPending)
                {
                    idleParked = _idleParked;
                }
            }

            if (!retryPending)
            {
                idleParked?.TrySetResult();
                try
                {
                    await waitSignal.WaitAsync(stoppingToken);
                }
                catch (OperationCanceledException) when (IsShuttingDown(stoppingToken))
                {
                    break;
                }
                continue;
            }

            var backoff = ComputeRetryDelay(failures);
            using var waitCts = CancellationTokenSource.CreateLinkedTokenSource(stoppingToken);
            lock (_gate)
            {
                if (IsShuttingDownLocked(stoppingToken))
                {
                    break;
                }
                if (!_retryPending)
                {
                    continue;
                }
                if (_armedVersion != armedVersion)
                {
                    // A newer retry was armed; loop back to await its backoff without clearing it.
                    continue;
                }
                if (_armedVersion < _transitionVersion)
                {
                    _retryPending = false;
                    continue;
                }
                _retryWaitCts = waitCts;
            }

            try
            {
                await _delay(backoff, waitCts.Token);
            }
            catch (OperationCanceledException) when (IsShuttingDown(stoppingToken))
            {
                break;
            }
            catch (OperationCanceledException)
            {
                continue;
            }
            finally
            {
                lock (_gate)
                {
                    if (ReferenceEquals(_retryWaitCts, waitCts))
                    {
                        _retryWaitCts = null;
                    }
                }
            }

            bool shouldRetry;
            lock (_gate)
            {
                if (_retryPending && _armedVersion == armedVersion && _armedVersion < _transitionVersion)
                {
                    _retryPending = false;
                }
                shouldRetry = _retryPending
                    && _armedVersion == armedVersion
                    && _transitionVersion == armedVersion
                    && !IsShuttingDownLocked(stoppingToken);
            }
            if (!shouldRetry)
            {
                continue;
            }

            await TryRunBackgroundAttemptAsync(stoppingToken);
        }

        OnShutdownRequested();
    }

    /// <summary>
    /// The service ends. The paired host has to finish first: disposing it only tells its workers to end and waits for nobody, so
    /// the process was gone while the web filter was still putting the DNS lists back (#624).
    /// </summary>
    public override async Task StopAsync(CancellationToken cancellationToken)
    {
        await base.StopAsync(cancellationToken);
        OnShutdownRequested(); // also when the loop never ran
        // A start that somebody asked for just now has been cancelled above. It may still hand over its host.
        var alone = await _transition.WaitAsync(_cleanupStopTimeout, CancellationToken.None);
        try
        {
            IHost? runtime;
            lock (_gate)
            {
                // Still not alone: a transition that has begun to stop this host finishes that by itself. One that has not
                // begun sees the end of the service under the same lock and leaves the host to us.
                runtime = TakeRuntimeLocked();
            }
            if (runtime is not null) await StopForGoodAsync(runtime);
        }
        finally
        {
            if (alone) _transition.Release();
        }
    }

    private IHost? TakeRuntimeLocked()
    {
        if (_runtime is null || ReferenceEquals(_runtime, _stoppedByChange)) return null;
        var runtime = _runtime;
        _runtime = null;
        return runtime;
    }

    private async Task StopForGoodAsync(IHost host)
    {
        var stopResult = await StopHostBoundedAsync(host, disposeOnFault: true, logErrors: true);
        stopResult.Pending?.ObserveCompletion();
    }

    public async Task StartPairedRuntime(int sessionId, CancellationToken cancellationToken)
    {
        await _transition.WaitAsync(cancellationToken);
        long version;
        lock (_gate)
        {
            version = ++_transitionVersion;
        }
        try
        {
            _activity?.PauseEnrollmentSampling();
            if (IsShuttingDown())
            {
                throw new OperationCanceledException(_stoppingToken);
            }

            // Never start a replacement host while an unfinished stop or disposal is still in flight
            // or after a host disposal failed (cleanup unconfirmed; service restart required).
            await EnsureNoUncertainShutdownAsync();

            var loaded = _load();
            IHost? previous;
            lock (_gate) previous = _runtime;
            if (loaded is null)
            {
                if (previous is null)
                {
                    CompleteCleanTransition();
                    _activity?.ResumeEnrollmentSampling();
                    return;
                }

                // Absent configuration with a still-running host is unresolved: keep sampling paused
                // and back off under the current transition version so ExecuteAsync awaits cleanly.
                RecordUnresolvedAndArmRetry(version);
                return;
            }
            if (previous is not null && string.Equals(
                    _transportConfig.LocalEnrollmentId, loaded.LocalEnrollmentId, StringComparison.Ordinal))
            {
                CompleteCleanTransition();
                _activity?.ResumeEnrollmentSampling();
                return;
            }

            var attemptToken = GetLiveAttemptToken();

            if (previous is not null)
            {
                lock (_gate)
                {
                    if (IsShuttingDownLocked()) throw new OperationCanceledException(_stoppingToken);
                    _stoppedByChange = previous;
                }
                var stopResult = await StopHostBoundedAsync(
                    previous,
                    disposeOnFault: false,
                    logErrors: ShouldLogNextFailure());
                if (stopResult.Kind == StopResultKind.Clean)
                {
                    lock (_gate) _runtime = _stoppedByChange = null;
                }
                else if (stopResult.Kind == StopResultKind.DisposeFailed)
                {
                    lock (_gate)
                    {
                        _runtime = _stoppedByChange = null;
                        _cleanupUnconfirmed = true;
                    }
                    ExceptionDispatchInfo.Capture(stopResult.Exception!).Throw();
                }
                else if (stopResult.Kind == StopResultKind.TimedOut)
                {
                    lock (_gate)
                    {
                        _runtime = _stoppedByChange = null;
                        _pendingShutdown = stopResult.Pending;
                    }
                    stopResult.Pending!.ObserveCompletion();
                    throw new TimeoutException(
                        $"Timed out stopping active runtime host after {_cleanupStopTimeout}");
                }
                else
                {
                    // Running host stop threw synchronously/within bound: keep A in _runtime, hold B, rethrow exact error.
                    // When the service is ending, the end may have left A to us and gone, so A is stopped for good here.
                    IHost? left;
                    lock (_gate)
                    {
                        _stoppedByChange = null;
                        left = IsShuttingDownLocked() ? TakeRuntimeLocked() : null;
                    }
                    if (left is not null) await StopForGoodAsync(left);
                    ExceptionDispatchInfo.Capture(stopResult.Exception!).Throw();
                }
            }

            var hadFractionalCarry = _activity?.ResetEnrollmentCarry() ?? false;
            // osra-security#177: a Lock, a Pause or a wind-down of the earlier pairing is kept outside the database and by the trays.
            // It ends before the new number is written down, so a stop in between ends it again at the next start. The earlier
            // part has stopped and the new one hasn't started, so nothing of the new parent can be lost here.
            if (loaded.LocalEnrollmentId is { } number && _store.KindOfEnrollment(number) == EnrollmentBoundaryKind.FreshClaim)
                await _sink.SendAsync(new TrayMessage(TrayMessageKind.unlock), attemptToken);
            _commit!(loaded, hadFractionalCarry);
            _transportConfig.UpdateIdentityFrom(loaded);
            var next = _hostFactory(_transportConfig.ForService());
            try
            {
                await next.StartAsync(attemptToken);
                lock (_gate)
                {
                    // The service has ended meanwhile, and nobody waits for this host any more: it goes the way of a failed start.
                    if (IsShuttingDownLocked()) throw new OperationCanceledException(_stoppingToken);
                    _runtime = next;
                }
            }
            catch (Exception original)
            {
                var stopResult = await StopHostBoundedAsync(
                    next,
                    disposeOnFault: true,
                    logErrors: ShouldLogNextFailure());
                if (stopResult.Kind == StopResultKind.TimedOut)
                {
                    lock (_gate) _pendingShutdown = stopResult.Pending;
                    stopResult.Pending!.ObserveCompletion();
                }
                else if (stopResult.Kind == StopResultKind.DisposeFailed)
                {
                    lock (_gate) _cleanupUnconfirmed = true;
                }
                else if (stopResult.Kind == StopResultKind.Faulted)
                {
                    lock (_gate)
                    {
                        if (stopResult.DisposeFailed)
                        {
                            _cleanupUnconfirmed = true;
                        }
                        else
                        {
                            _uncertainFaultedHost = next;
                        }
                    }
                }
                ExceptionDispatchInfo.Capture(original).Throw();
            }

            CompleteCleanTransition();
            _activity?.ResumeEnrollmentSampling();
        }
        catch (OperationCanceledException) when (IsShuttingDown())
        {
            throw;
        }
        catch (Exception ex)
        {
            RecordFailureAndArmRetry(version, ex);
            throw;
        }
        finally
        {
            lock (_gate) _stoppedByChange = null; // only for an error that nobody expected; every way above has ended it
            _transition.Release();
        }
    }

    private async Task EnsureNoUncertainShutdownAsync()
    {
        PendingHostShutdown? pending;
        IHost? faultedHost;
        bool cleanupUnconfirmed;
        lock (_gate)
        {
            pending = _pendingShutdown;
            faultedHost = _uncertainFaultedHost;
            cleanupUnconfirmed = _cleanupUnconfirmed;
        }

        if (cleanupUnconfirmed)
        {
            throw new InvalidOperationException(
                "Previous runtime host disposal failed; cleanup is unconfirmed until service restart");
        }

        if (pending is not null)
        {
            // Wait for BOTH StopTask terminal completion AND Host.Dispose() returning (CleanupTask),
            // never allowing a replacement host while Dispose() is blocked or before disposal completes.
            if (!pending.CleanupTask.IsCompleted)
            {
                using var waitCts = new CancellationTokenSource();
                var timeoutTask = _delay(_cleanupStopTimeout, waitCts.Token);
                var winner = await Task.WhenAny(pending.CleanupTask, timeoutTask);
                if (winner == pending.CleanupTask)
                {
                    waitCts.Cancel();
                    ObserveFault(timeoutTask);
                }
                else
                {
                    pending.CancelStop();
                    throw new TimeoutException(
                        $"Previous runtime host cleanup is still in flight after {_cleanupStopTimeout}");
                }
            }

            var disposeSucceeded = await pending.CleanupTask;
            if (!disposeSucceeded)
            {
                lock (_gate)
                {
                    _cleanupUnconfirmed = true;
                    if (ReferenceEquals(_pendingShutdown, pending))
                    {
                        _pendingShutdown = null;
                    }
                }
                throw new InvalidOperationException(
                    "Previous runtime host disposal failed; cleanup is unconfirmed until service restart");
            }

            lock (_gate)
            {
                if (ReferenceEquals(_pendingShutdown, pending))
                {
                    _pendingShutdown = null;
                }
            }
        }

        if (faultedHost is not null)
        {
            var retryStop = await StopHostBoundedAsync(
                faultedHost,
                disposeOnFault: true,
                logErrors: ShouldLogNextFailure());
            if (retryStop.Kind == StopResultKind.Clean)
            {
                lock (_gate)
                {
                    if (ReferenceEquals(_uncertainFaultedHost, faultedHost))
                    {
                        _uncertainFaultedHost = null;
                    }
                }
            }
            else if (retryStop.Kind == StopResultKind.DisposeFailed)
            {
                lock (_gate)
                {
                    if (ReferenceEquals(_uncertainFaultedHost, faultedHost))
                    {
                        _uncertainFaultedHost = null;
                    }
                    _cleanupUnconfirmed = true;
                }
                throw new InvalidOperationException(
                    "Previous failed runtime host disposal failed; cleanup is unconfirmed until service restart");
            }
            else if (retryStop.Kind == StopResultKind.TimedOut)
            {
                lock (_gate)
                {
                    if (ReferenceEquals(_uncertainFaultedHost, faultedHost))
                    {
                        _uncertainFaultedHost = null;
                    }
                    _pendingShutdown = retryStop.Pending;
                }
                retryStop.Pending!.ObserveCompletion();
                throw new TimeoutException(
                    $"Previous failed runtime host stop timed out after {_cleanupStopTimeout}");
            }
            else
            {
                if (retryStop.DisposeFailed)
                {
                    lock (_gate)
                    {
                        if (ReferenceEquals(_uncertainFaultedHost, faultedHost))
                        {
                            _uncertainFaultedHost = null;
                        }
                        _cleanupUnconfirmed = true;
                    }
                }
                throw new InvalidOperationException("Previous failed runtime host shutdown is still uncertain");
            }
        }
    }

    private async Task<StopResult> StopHostBoundedAsync(IHost host, bool disposeOnFault, bool logErrors)
    {
        var stopCts = new CancellationTokenSource();
        Task stopTask;
        try
        {
            stopTask = host.StopAsync(stopCts.Token);
        }
        catch (Exception ex)
        {
            if (logErrors) _logger.LogWarning(ex, "Failed to initiate bounded stop on runtime host");
            stopCts.Dispose();
            var disposeFailed = disposeOnFault && TryDisposeHost(host, logErrors) is not null;
            return StopResult.FaultedResult(ex, disposeFailed);
        }

        if (stopTask.IsCompleted)
        {
            try
            {
                await stopTask;
                stopCts.Dispose();
                var disposeEx = TryDisposeHost(host, logErrors);
                return disposeEx is null ? StopResult.CleanResult : StopResult.DisposeFailedResult(disposeEx);
            }
            catch (Exception ex)
            {
                if (logErrors) _logger.LogWarning(ex, "Bounded stop on runtime host failed");
                stopCts.Dispose();
                var disposeFailed = disposeOnFault && TryDisposeHost(host, logErrors) is not null;
                return StopResult.FaultedResult(ex, disposeFailed);
            }
        }

        using var timeoutCts = new CancellationTokenSource();
        var timeoutTask = _delay(_cleanupStopTimeout, timeoutCts.Token);
        var winner = await Task.WhenAny(stopTask, timeoutTask);
        if (winner == stopTask)
        {
            timeoutCts.Cancel();
            ObserveFault(timeoutTask);
            try
            {
                await stopTask;
                stopCts.Dispose();
                var disposeEx = TryDisposeHost(host, logErrors);
                return disposeEx is null ? StopResult.CleanResult : StopResult.DisposeFailedResult(disposeEx);
            }
            catch (Exception ex)
            {
                if (logErrors) _logger.LogWarning(ex, "Bounded stop on runtime host failed");
                stopCts.Dispose();
                var disposeFailed = disposeOnFault && TryDisposeHost(host, logErrors) is not null;
                return StopResult.FaultedResult(ex, disposeFailed);
            }
        }

        if (logErrors)
        {
            _logger.LogWarning(
                "Bounded stop on runtime host timed out after {Timeout}; deferring disposal until stop completes",
                _cleanupStopTimeout);
        }

        var pending = new PendingHostShutdown(
            host,
            stopCts,
            stopTask,
            _logger,
            logErrors,
            OnPendingShutdownCleanupCompleted);
        pending.CancelStop();
        return StopResult.TimedOutResult(pending);
    }

    private void OnPendingShutdownCleanupCompleted(PendingHostShutdown pending, bool disposeSucceeded)
    {
        lock (_gate)
        {
            if (!disposeSucceeded)
            {
                _cleanupUnconfirmed = true;
            }
            if (ReferenceEquals(_pendingShutdown, pending))
            {
                _pendingShutdown = null;
            }
        }
    }

    private Exception? TryDisposeHost(IHost host, bool logErrors)
    {
        try
        {
            host.Dispose();
            return null;
        }
        catch (Exception ex)
        {
            if (logErrors)
            {
                _logger.LogWarning(ex, "Dispose failed during runtime host cleanup; cleanup unconfirmed");
            }
            return ex;
        }
    }

    private async Task TryRunBackgroundAttemptAsync(CancellationToken stoppingToken)
    {
        try
        {
            await StartPairedRuntime(0, stoppingToken);
        }
        catch (OperationCanceledException) when (IsShuttingDown(stoppingToken))
        {
        }
        catch (Exception)
        {
        }
    }

    private CancellationToken GetLiveAttemptToken()
    {
        lock (_gate)
        {
            if (_lifetime.IsCancellationRequested && !IsShuttingDownLocked())
            {
                _lifetime.Dispose();
                _lifetime = new CancellationTokenSource();
            }
            return _lifetime.Token;
        }
    }

    private bool ShouldLogNextFailure()
    {
        lock (_gate)
        {
            var next = _consecutiveFailures + 1;
            return next == 1 || next % 10 == 0;
        }
    }

    private void RecordFailureAndArmRetry(long version, Exception ex)
    {
        var (attempt, shouldLog) = ArmRetryLocked(version);
        if (shouldLog)
        {
            _logger.LogWarning(ex, "Paired runtime transition failed (attempt {Attempt}); scheduling retry", attempt);
        }
    }

    private void RecordUnresolvedAndArmRetry(long version)
    {
        var (attempt, shouldLog) = ArmRetryLocked(version);
        if (shouldLog)
        {
            _logger.LogWarning(
                "Paired configuration unavailable while runtime host is still active (attempt {Attempt}); scheduling retry",
                attempt);
        }
    }

    private (int Attempt, bool ShouldLog) ArmRetryLocked(long version)
    {
        int attempt;
        bool shouldLog;
        TaskCompletionSource? signalToTrigger;
        CancellationTokenSource? oldWaitCts;
        lock (_gate)
        {
            if (IsShuttingDownLocked())
            {
                return (0, false);
            }
            attempt = ++_consecutiveFailures;
            shouldLog = attempt == 1 || attempt % 10 == 0;
            _retryPending = true;
            _armedVersion = version;
            oldWaitCts = _retryWaitCts;
            signalToTrigger = _retrySignal;
            _retrySignal = NewSignal();
            if (_idleParked.Task.IsCompleted)
            {
                _idleParked = NewSignal();
            }
        }
        try { oldWaitCts?.Cancel(); } catch (ObjectDisposedException) { }
        signalToTrigger.TrySetResult();
        return (attempt, shouldLog);
    }

    private void CompleteCleanTransition()
    {
        int previousFailures;
        CancellationTokenSource? waitCts;
        lock (_gate)
        {
            previousFailures = _consecutiveFailures;
            _consecutiveFailures = 0;
            _retryPending = false;
            waitCts = _retryWaitCts;
        }
        try { waitCts?.Cancel(); } catch (ObjectDisposedException) { }
        if (previousFailures > 0)
        {
            _logger.LogInformation("Paired runtime transition recovered after {Attempts} failed attempt(s)",
                previousFailures);
        }
    }

    private void OnShutdownRequested()
    {
        CancellationTokenSource lifetime;
        CancellationTokenSource? waitCts;
        PendingHostShutdown? pending;
        TaskCompletionSource signal;
        lock (_gate)
        {
            _shutdownRequested = true;
            _retryPending = false;
            lifetime = _lifetime;
            waitCts = _retryWaitCts;
            pending = _pendingShutdown;
            signal = _retrySignal;
            _retrySignal = NewSignal();
        }
        try { lifetime.Cancel(); } catch (ObjectDisposedException) { }
        try { waitCts?.Cancel(); } catch (ObjectDisposedException) { }
        pending?.CancelStop();
        signal.TrySetResult();
    }

    private bool IsShuttingDown(CancellationToken stoppingToken = default)
    {
        lock (_gate) return IsShuttingDownLocked(stoppingToken);
    }

    private bool IsShuttingDownLocked(CancellationToken stoppingToken = default) =>
        _shutdownRequested
        || Volatile.Read(ref _disposed) != 0
        || _stoppingToken.IsCancellationRequested
        || stoppingToken.IsCancellationRequested;

    private static TaskCompletionSource NewSignal() =>
        new(TaskCreationOptions.RunContinuationsAsynchronously);

    private static void ObserveFault(Task task) =>
        _ = task.ContinueWith(
            static t => _ = t.Exception,
            CancellationToken.None,
            TaskContinuationOptions.OnlyOnFaulted | TaskContinuationOptions.ExecuteSynchronously,
            TaskScheduler.Default);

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
        SteadyLog.Use(builder.Services);
        return builder.Build();
    }

    public override void Dispose()
    {
        if (Interlocked.Exchange(ref _disposed, 1) != 0) return;
        IHost? runtime;
        PendingHostShutdown? pending;
        CancellationTokenSource lifetime;
        CancellationTokenSource? waitCts;
        TaskCompletionSource signal;
        lock (_gate)
        {
            _shutdownRequested = true;
            _retryPending = false;
            runtime = TakeRuntimeLocked();
            pending = _pendingShutdown;
            _uncertainFaultedHost = null;
            lifetime = _lifetime;
            waitCts = _retryWaitCts;
            _retryWaitCts = null;
            signal = _retrySignal;
        }
        try { lifetime.Cancel(); } catch (ObjectDisposedException) { }
        try { waitCts?.Cancel(); } catch (ObjectDisposedException) { }
        // Non-overlap rule: if a stop/disposal is still in flight, cancel its stop token and
        // leave its single completion handler responsible for completing disposal once StopAsync finishes.
        pending?.CancelStop();
        signal.TrySetResult();
        try { runtime?.Dispose(); } catch (Exception) { }
        lifetime.Dispose();
        base.Dispose();
    }

    private enum StopResultKind
    {
        Clean,
        TimedOut,
        Faulted,
        DisposeFailed,
    }

    private readonly record struct StopResult(
        StopResultKind Kind,
        PendingHostShutdown? Pending,
        Exception? Exception,
        bool DisposeFailed = false)
    {
        public static StopResult CleanResult => new(StopResultKind.Clean, null, null);
        public static StopResult TimedOutResult(PendingHostShutdown pending) => new(StopResultKind.TimedOut, pending, null);
        public static StopResult FaultedResult(Exception ex, bool disposeFailed) =>
            new(StopResultKind.Faulted, null, ex, disposeFailed);
        public static StopResult DisposeFailedResult(Exception ex) => new(StopResultKind.DisposeFailed, null, ex, true);
    }

    private sealed class PendingHostShutdown
    {
        private readonly ILogger<RuntimeCoordinator> _logger;
        private readonly bool _logErrors;
        private readonly Action<PendingHostShutdown, bool> _onCleanupCompleted;
        private readonly TaskCompletionSource<bool> _cleanupCompleted =
            new(TaskCreationOptions.RunContinuationsAsynchronously);
        private int _disposeStarted;
        private int _stopCtsDisposed;

        public PendingHostShutdown(
            IHost host,
            CancellationTokenSource stopCts,
            Task stopTask,
            ILogger<RuntimeCoordinator> logger,
            bool logErrors,
            Action<PendingHostShutdown, bool> onCleanupCompleted)
        {
            Host = host;
            StopCts = stopCts;
            StopTask = stopTask;
            _logger = logger;
            _logErrors = logErrors;
            _onCleanupCompleted = onCleanupCompleted;
        }

        public IHost Host { get; }
        public CancellationTokenSource StopCts { get; }
        public Task StopTask { get; }

        /// <summary>
        /// Completes only after StopTask has reached a terminal state AND Host.Dispose() has returned.
        /// Result is true iff Host.Dispose() returned without throwing.
        /// </summary>
        public Task<bool> CleanupTask => _cleanupCompleted.Task;

        public void CancelStop()
        {
            try { StopCts.Cancel(); } catch (ObjectDisposedException) { }
        }

        public void ObserveCompletion()
        {
            _ = StopTask.ContinueWith(
                static (t, state) =>
                {
                    var self = (PendingHostShutdown)state!;
                    if (t.IsFaulted)
                    {
                        if (self._logErrors)
                        {
                            self._logger.LogWarning(t.Exception?.GetBaseException(),
                                "In-flight runtime host stop faulted after timeout");
                        }
                        else
                        {
                            _ = t.Exception;
                        }
                    }
                    else if (t.IsCanceled && self._logErrors)
                    {
                        self._logger.LogWarning("In-flight runtime host stop completed as canceled after timeout");
                    }

                    // Host.Dispose() must return before CleanupTask signals completion to any waiter.
                    var disposeSucceeded = self.DisposeHostOnce();
                    self.DisposeStopCtsOnce();
                    self._onCleanupCompleted(self, disposeSucceeded);
                    self._cleanupCompleted.TrySetResult(disposeSucceeded);
                },
                this,
                CancellationToken.None,
                TaskContinuationOptions.RunContinuationsAsynchronously,
                TaskScheduler.Default);
        }

        private bool DisposeHostOnce()
        {
            if (Interlocked.Exchange(ref _disposeStarted, 1) != 0)
            {
                return false;
            }
            try
            {
                Host.Dispose();
                return true;
            }
            catch (Exception ex)
            {
                if (_logErrors)
                {
                    _logger.LogWarning(ex, "Dispose failed during runtime host cleanup; cleanup unconfirmed");
                }
                return false;
            }
        }

        private void DisposeStopCtsOnce()
        {
            if (Interlocked.Exchange(ref _stopCtsDisposed, 1) != 0) return;
            try { StopCts.Dispose(); } catch (ObjectDisposedException) { }
        }
    }
}
