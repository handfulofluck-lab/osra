using System.Collections.Concurrent;
using System.Diagnostics;
using FamilyShield.Agent.Services;
using Microsoft.Extensions.Hosting;
using Microsoft.Extensions.Logging;
using Microsoft.Extensions.Logging.Abstractions;
using OSRA.Service;
using Xunit;

namespace FamilyShield.Agent.Tests;

/// <summary>
/// Synthetic recovery and lifecycle controls for <see cref="RuntimeCoordinator"/>.
/// All timing uses deterministic injected delays driven by <see cref="TaskCompletionSource"/>
/// with zero wall-clock sleeps.
/// </summary>
public sealed class RuntimeCoordinatorRecoveryTests : IDisposable
{
    // Hang guard for deterministic fake-clock waits; not a wall-clock measurement.
    private static readonly TimeSpan TestWatchdog = TimeSpan.FromSeconds(30);
    private readonly string _dir;
    private readonly LocalRuleStore _store;
    private readonly ConcurrentQueue<string> _steps = new();
    private readonly long _began = Stopwatch.GetTimestamp();

    public RuntimeCoordinatorRecoveryTests()
    {
        _dir = Path.Combine(Path.GetTempPath(), "osra-runtime-recovery-tests", Guid.NewGuid().ToString("N"));
        Directory.CreateDirectory(_dir);
        _store = new LocalRuleStore(NullLogger<LocalRuleStore>.Instance,
            Path.Combine(_dir, "agent.db"), Path.Combine(_dir, "status.json"));
        _store.Initialize();
    }

    // Row 1 — Mutants killed:
    // 1. Removing Dispose() on failed next.StartAsync leaves hosts[1].Disposed == false.
    // 2. Resuming sampling on failure clears EnrollmentSamplingPaused before B #2 starts.
    // 3. Omitting coordinator retry loop leaves RuntimeStarted == false after backoff yields.
    [Fact]
    public async Task FailedStartAsyncStopsAndDisposesPartialHostThenRecoversViaBoundedRetry()
    {
        var stored = Config("enroll-a", "device-a");
        var activity = new FakeActivityGate();
        var hosts = new List<FakeHost>();
        var commitResults = new List<(string EnrollmentId, EnrollmentBoundaryKind Kind)>();
        var retryDelays = new DeterministicDelayController();
        var aStarted = new TaskCompletionSource<long>(TaskCreationOptions.RunContinuationsAsynchronously);
        var bRecovered = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
        var loadEntered = new TaskCompletionSource<long>(TaskCreationOptions.RunContinuationsAsynchronously);
        var bHostAttempts = 0;
        var log = new RecordingLogger();

        using var coordinator = CreateCoordinator(
            () => { loadEntered.TrySetResult(Stopwatch.GetTimestamp()); return stored; },
            hosts,
            activity,
            (config, carry) =>
            {
                var result = _store.CommitEnrollmentBoundary(config.LocalEnrollmentId!, carry);
                commitResults.Add((config.LocalEnrollmentId!, result.Kind));
                return result;
            },
            retryDelays.DelayAsync,
            logger: log,
            hostFactoryHook: host =>
            {
                if (host.Config.LocalEnrollmentId == "enroll-a")
                {
                    host.OnStartSucceeded = () => aStarted.TrySetResult(Stopwatch.GetTimestamp());
                }
                else if (host.Config.LocalEnrollmentId == "enroll-b")
                {
                    if (++bHostAttempts == 1)
                    {
                        host.StartException = new InvalidOperationException("injected start failure");
                    }
                    else
                    {
                        host.OnStartSucceeded = () => bRecovered.TrySetResult();
                    }
                }
            });

        await coordinator.StartAsync(CancellationToken.None);
        // #626 (run 51930398172; Codex 8090253666/8090684702; lead 8090800210): a first-start timeout, cause not
        // confirmed. The boundary: up to 30 s until the background attempt enters the injected load callback, then the
        // original TestWatchdog from that entry to host A's start signal, so a slow load or commit still turns
        // this row red. A timeout reports what became of the coordinator (its log, hosts, loop iterations).
        await WaitForFirstHostAsync(loadEntered.Task, aStarted.Task, coordinator, hosts, log);

        stored = Config("enroll-b", "device-b");
        var ex = await Assert.ThrowsAsync<InvalidOperationException>(() =>
            coordinator.StartPairedRuntime(1, CancellationToken.None));
        Assert.Equal("injected start failure", ex.Message);

        Assert.Equal(2, hosts.Count);
        Assert.Equal(1, hosts[0].StopCalls);
        Assert.True(hosts[0].Disposed);
        Assert.Equal(1, hosts[1].StopCalls);
        Assert.True(hosts[1].Disposed);
        Assert.False(coordinator.RuntimeStarted);
        Assert.True(activity.EnrollmentSamplingPaused);

        var firstBackoff = await retryDelays.WaitForNextDelayAsync(TestWatchdog);
        Assert.Equal(TimeSpan.FromSeconds(2), firstBackoff.Delay);
        Assert.True(activity.EnrollmentSamplingPaused);

        firstBackoff.Release();
        await bRecovered.Task.WaitAsync(TestWatchdog);
        await activity.WaitForResumeAsync(TestWatchdog);

        Assert.Equal(3, hosts.Count);
        Assert.Equal("enroll-b", hosts[2].Config.LocalEnrollmentId);
        Assert.Equal(1, hosts[2].StartCalls);
        Assert.Equal(0, hosts[2].StopCalls);
        Assert.False(hosts[2].Disposed);
        Assert.True(coordinator.RuntimeStarted);
        Assert.False(activity.EnrollmentSamplingPaused);
        Assert.Equal("enroll-b", _store.CommittedEnrollmentId());
        Assert.Equal(EnrollmentBoundaryKind.SameEnrollment, commitResults[^1].Kind);
        Assert.Single(retryDelays.RecordedDelays);

        await coordinator.StopAsync(CancellationToken.None).WaitAsync(TestWatchdog);
    }

    // Row 2 — Mutants killed:
    // 1. Constructing host B before commit throws fails hosts.Count == 1 after failed commit.
    // 2. Failing to arm coordinator retry on commit failure leaves RuntimeStarted == false.
    [Fact]
    public async Task FailedCommitKeepsSamplingPausedAndRecoversWithoutRedundantHost()
    {
        var stored = Config("enroll-a", "device-a");
        var activity = new FakeActivityGate();
        var hosts = new List<FakeHost>();
        var retryDelays = new DeterministicDelayController();
        var aStarted = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
        var bStarted = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
        var bCommitAttempts = 0;

        using var coordinator = CreateCoordinator(
            () => stored,
            hosts,
            activity,
            (config, carry) =>
            {
                if (config.LocalEnrollmentId == "enroll-b" && ++bCommitAttempts == 1)
                {
                    throw new IOException("transient commit failure");
                }
                return _store.CommitEnrollmentBoundary(config.LocalEnrollmentId!, carry);
            },
            retryDelays.DelayAsync,
            hostFactoryHook: host =>
            {
                if (host.Config.LocalEnrollmentId == "enroll-a")
                {
                    host.OnStartSucceeded = () => aStarted.TrySetResult();
                }
                else if (host.Config.LocalEnrollmentId == "enroll-b")
                {
                    host.OnStartSucceeded = () => bStarted.TrySetResult();
                }
            });

        await coordinator.StartAsync(CancellationToken.None);
        await aStarted.Task.WaitAsync(TestWatchdog);

        stored = Config("enroll-b", "device-b");
        await Assert.ThrowsAsync<IOException>(() =>
            coordinator.StartPairedRuntime(1, CancellationToken.None));

        Assert.Single(hosts);
        Assert.Equal(1, hosts[0].StopCalls);
        Assert.True(hosts[0].Disposed);
        Assert.False(coordinator.RuntimeStarted);
        Assert.True(activity.EnrollmentSamplingPaused);

        var backoff = await retryDelays.WaitForNextDelayAsync(TestWatchdog);
        Assert.Equal(TimeSpan.FromSeconds(2), backoff.Delay);
        await StartsAfter(backoff, bStarted.Task);
        await activity.WaitForResumeAsync(TestWatchdog);

        Assert.Equal(2, hosts.Count);
        Assert.Equal("enroll-b", hosts[1].Config.LocalEnrollmentId);
        Assert.Equal(1, hosts[1].StartCalls);
        Assert.True(coordinator.RuntimeStarted);
        Assert.False(activity.EnrollmentSamplingPaused);

        await coordinator.StopAsync(CancellationToken.None).WaitAsync(TestWatchdog);
    }

    // Row 3 (R3 bullet 5) — Mutants killed:
    // 1. Clearing _runtime before previous.StopAsync succeeds would start B while A is still running.
    // 2. Failing to arm retry on failed stop of running host A would leave B wedged forever.
    [Fact]
    public async Task FailedRunningHostStopHoldsBAndRetryReattemptsSameReferenceUntilCleanStop()
    {
        var stored = Config("enroll-a", "device-a");
        var activity = new FakeActivityGate();
        var hosts = new List<FakeHost>();
        var retryDelays = new DeterministicDelayController();
        var aStarted = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
        var bStarted = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
        var aStopAttempts = 0;

        using var coordinator = CreateCoordinator(
            () => stored,
            hosts,
            activity,
            (config, carry) => _store.CommitEnrollmentBoundary(config.LocalEnrollmentId!, carry),
            retryDelays.DelayAsync,
            hostFactoryHook: host =>
            {
                if (host.Config.LocalEnrollmentId == "enroll-a")
                {
                    host.OnStartSucceeded = () => aStarted.TrySetResult();
                    host.StopTaskOverride = _ =>
                    {
                        if (++aStopAttempts == 1)
                        {
                            throw new IOException("injected running stop failure");
                        }
                        return Task.CompletedTask;
                    };
                }
                else if (host.Config.LocalEnrollmentId == "enroll-b")
                {
                    host.OnStartSucceeded = () => bStarted.TrySetResult();
                }
            });

        await coordinator.StartAsync(CancellationToken.None);
        await aStarted.Task.WaitAsync(TestWatchdog);

        stored = Config("enroll-b", "device-b");
        await Assert.ThrowsAsync<IOException>(() =>
            coordinator.StartPairedRuntime(1, CancellationToken.None));

        Assert.Single(hosts);
        Assert.Equal(1, hosts[0].StopCalls);
        Assert.False(hosts[0].Disposed);
        Assert.Equal("enroll-a", _store.CommittedEnrollmentId());
        Assert.True(activity.EnrollmentSamplingPaused);

        var backoff = await retryDelays.WaitForNextDelayAsync(TestWatchdog);
        Assert.Equal(TimeSpan.FromSeconds(2), backoff.Delay);
        await StartsAfter(backoff, bStarted.Task);
        await activity.WaitForResumeAsync(TestWatchdog);

        Assert.Equal(2, hosts.Count);
        Assert.Equal(2, hosts[0].StopCalls);
        Assert.True(hosts[0].Disposed);
        Assert.Equal("enroll-b", hosts[1].Config.LocalEnrollmentId);
        Assert.Equal(1, hosts[1].StartCalls);
        Assert.Equal("enroll-b", _store.CommittedEnrollmentId());
        Assert.False(activity.EnrollmentSamplingPaused);

        await coordinator.StopAsync(CancellationToken.None).WaitAsync(TestWatchdog);
    }

    // Row 5 (Bounded failed-start cleanup, deferred non-overlapping disposal, and late completion recovery)
    // Note on superseded timing assumption: calling Dispose() immediately in finally after a timed-out
    // StopAsync overlapped disposal with an in-flight stop. Disposal is deferred to the single completion
    // handler once StopAsync finishes (clean synchronous stops still dispose immediately; see Rows 1 and 5b).
    // Mutants killed:
    // 1. Awaiting next.StopAsync without a bounded wait hangs past TestWatchdog.
    // 2. Overlapping StopAsync or premature Dispose while in-flight fails StopCalls == 1 / DisposeCalls == 0.
    // 3. Starting a host while an unfinished stop is pending fails hosts.Count == 2 during retry #1.
    // 4. Failing to observe late completion, dispose once, and recover prevents starting exactly one host on retry #2.
    [Fact]
    public async Task HungFailedStartCleanupBoundsWaitDisposesPreservesOriginalBlocksSecondHostThenRecoversOnCleanStop()
    {
        var cleanupTimeout = TimeSpan.FromMilliseconds(123);
        var stored = Config("enroll-a", "device-a");
        var activity = new FakeActivityGate();
        var hosts = new List<FakeHost>();
        var retryDelays = new DeterministicDelayController(completeImmediatelyFor: d => d == cleanupTimeout);
        var aStarted = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
        var bRecovered = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
        var hungStop = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
        var bHostCount = 0;

        using var coordinator = CreateCoordinator(
            () => stored,
            hosts,
            activity,
            (config, carry) => _store.CommitEnrollmentBoundary(config.LocalEnrollmentId!, carry),
            retryDelays.DelayAsync,
            cleanupStopTimeout: cleanupTimeout,
            hostFactoryHook: host =>
            {
                if (host.Config.LocalEnrollmentId == "enroll-a")
                {
                    host.OnStartSucceeded = () => aStarted.TrySetResult();
                }
                else if (host.Config.LocalEnrollmentId == "enroll-b")
                {
                    if (++bHostCount == 1)
                    {
                        host.StartException = new InvalidOperationException("original start failure");
                        host.StopTaskOverride = _ => hungStop.Task;
                    }
                    else
                    {
                        host.OnStartSucceeded = () => bRecovered.TrySetResult();
                    }
                }
            });

        await coordinator.StartAsync(CancellationToken.None);
        await aStarted.Task.WaitAsync(TestWatchdog);

        stored = Config("enroll-b", "device-b");
        var ex = await Assert.ThrowsAsync<InvalidOperationException>(() =>
            coordinator.StartPairedRuntime(1, CancellationToken.None).WaitAsync(TestWatchdog));
        Assert.Equal("original start failure", ex.Message);

        Assert.Equal(2, hosts.Count);
        Assert.Equal(1, hosts[1].StopCalls);
        Assert.Equal(0, hosts[1].DisposeCalls);
        Assert.False(coordinator.RuntimeStarted);
        Assert.True(activity.EnrollmentSamplingPaused);

        // Retry #1: unfinished stop still in-flight -> single owner waits boundedly, zero overlapping stop/dispose, NO second host starts.
        var retry1 = await retryDelays.WaitForNextDelayAsync(TestWatchdog);
        Assert.Equal(TimeSpan.FromSeconds(2), retry1.Delay);
        retry1.Release();

        var retry2 = await retryDelays.WaitForNextDelayAsync(TestWatchdog);
        Assert.Equal(TimeSpan.FromSeconds(4), retry2.Delay);
        Assert.Equal(2, hosts.Count);
        Assert.Equal(1, hosts[1].StopCalls);
        Assert.Equal(0, hosts[1].DisposeCalls);
        Assert.False(coordinator.RuntimeStarted);
        Assert.True(activity.EnrollmentSamplingPaused);

        // Late completion of the single in-flight stop -> disposes once -> retry #2 starts exactly one replacement host B.
        hungStop.SetResult();
        await coordinator.WaitForPendingCleanupForTests().WaitAsync(TestWatchdog);
        Assert.Equal(1, hosts[1].DisposeCalls);

        retry2.Release();
        await bRecovered.Task.WaitAsync(TestWatchdog);
        await activity.WaitForResumeAsync(TestWatchdog);

        Assert.Equal(3, hosts.Count);
        Assert.Equal(1, hosts[1].StopCalls);
        Assert.Equal(1, hosts[1].DisposeCalls);
        Assert.Equal("enroll-b", hosts[2].Config.LocalEnrollmentId);
        Assert.Equal(1, hosts[2].StartCalls);
        Assert.True(coordinator.RuntimeStarted);
        Assert.False(activity.EnrollmentSamplingPaused);

        await coordinator.StopAsync(CancellationToken.None).WaitAsync(TestWatchdog);
    }

    // Row 5b (Secondary cleanup error isolation) — Mutants killed:
    // 1. Letting a secondary StopAsync or Dispose exception replace the original StartAsync exception.
    [Fact]
    public async Task SecondaryStopAndDisposeErrorsNeverReplaceOriginalStartException()
    {
        var stored = Config("enroll-a", "device-a");
        var activity = new FakeActivityGate();
        var hosts = new List<FakeHost>();
        var logger = new RecordingLogger<RuntimeCoordinator>();
        var retryDelays = new DeterministicDelayController();

        using var coordinator = CreateCoordinator(
            () => stored,
            hosts,
            activity,
            (config, carry) => _store.CommitEnrollmentBoundary(config.LocalEnrollmentId!, carry),
            retryDelays.DelayAsync,
            logger: logger,
            hostFactoryHook: host =>
            {
                host.StartException = new InvalidOperationException("original start boom");
                host.StopTaskOverride = _ => throw new IOException("secondary stop boom");
                host.DisposeException = new ObjectDisposedException("secondary dispose boom");
            });

        var ex = await Assert.ThrowsAsync<InvalidOperationException>(() =>
            coordinator.StartPairedRuntime(1, CancellationToken.None).WaitAsync(TestWatchdog));

        Assert.Equal("original start boom", ex.Message);
        var host = Assert.Single(hosts);
        Assert.Equal(1, host.StopCalls);
        Assert.True(host.Disposed);
        Assert.False(coordinator.RuntimeStarted);
        Assert.True(activity.EnrollmentSamplingPaused);
        Assert.Contains(logger.Entries, e => e.Exception is IOException && e.Exception.Message == "secondary stop boom");
        Assert.Contains(logger.Entries, e => e.Exception is ObjectDisposedException);
    }

    // Row 6a (Clean service shutdown during backoff) — Mutants killed:
    // 1. Treating shutdown cancellation as transient or failing to pass stoppingToken to retry delay.
    // 2. Starting a host or resuming sampling during shutdown cancellation.
    [Fact]
    public async Task ShutdownDuringBackoffExitsCleanlyWithoutStartingHostOrResumingSampling()
    {
        var stored = Config("enroll-a", "device-a");
        var activity = new FakeActivityGate();
        var hosts = new List<FakeHost>();
        var retryDelays = new DeterministicDelayController();

        using var coordinator = CreateCoordinator(
            () => stored,
            hosts,
            activity,
            (config, carry) => _store.CommitEnrollmentBoundary(config.LocalEnrollmentId!, carry),
            retryDelays.DelayAsync,
            hostFactoryHook: host =>
            {
                host.StartException = new InvalidOperationException("startup failure");
            });

        await coordinator.StartAsync(CancellationToken.None);

        var backoff = await retryDelays.WaitForNextDelayAsync(TestWatchdog);
        Assert.Equal(TimeSpan.FromSeconds(2), backoff.Delay);
        Assert.Single(hosts);
        Assert.False(coordinator.RuntimeStarted);
        Assert.True(activity.EnrollmentSamplingPaused);

        await coordinator.StopAsync(CancellationToken.None).WaitAsync(TestWatchdog);

        Assert.True(backoff.WasCancelled);
        Assert.Single(hosts);
        Assert.False(coordinator.RuntimeStarted);
        Assert.True(activity.EnrollmentSamplingPaused);
    }

    // Row 6b (Transient lifetime cancellation while service is live) — Mutants killed:
    // 1. Bare `catch (OperationCanceledException)` in ExecuteAsync treats a transient _lifetime
    //    cancellation while the service is still live as shutdown and exits without arming retry.
    // 2. Reusing a cancelled _lifetime CTS on retry causes subsequent StartAsync calls to fail forever.
    [Fact]
    public async Task TransientLifetimeCancellationWhileLiveArmsRetryUnlikeServiceShutdown()
    {
        var stored = Config("enroll-a", "device-a");
        var activity = new FakeActivityGate();
        var hosts = new List<FakeHost>();
        var retryDelays = new DeterministicDelayController();
        var firstStartEntered = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
        var secondStarted = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
        var attempts = 0;

        using var coordinator = CreateCoordinator(
            () => stored,
            hosts,
            activity,
            (config, carry) => _store.CommitEnrollmentBoundary(config.LocalEnrollmentId!, carry),
            retryDelays.DelayAsync,
            hostFactoryHook: host =>
            {
                if (++attempts == 1)
                {
                    host.StartTaskOverride = ct =>
                    {
                        firstStartEntered.TrySetResult();
                        var cancelled = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
                        ct.Register(() => cancelled.TrySetCanceled(ct));
                        return cancelled.Task;
                    };
                }
                else
                {
                    host.OnStartSucceeded = () => secondStarted.TrySetResult();
                }
            });

        await coordinator.StartAsync(CancellationToken.None);
        await firstStartEntered.Task.WaitAsync(TestWatchdog);

        // Simulate a transient _lifetime cancellation while the service itself (stoppingToken) is still live.
        coordinator.CancelLifetimeForTests();

        var backoff = await retryDelays.WaitForNextDelayAsync(TestWatchdog);
        Assert.Equal(TimeSpan.FromSeconds(2), backoff.Delay);
        Assert.Single(hosts);
        Assert.Equal(1, hosts[0].StopCalls);
        Assert.True(hosts[0].Disposed);
        Assert.False(coordinator.RuntimeStarted);
        Assert.True(activity.EnrollmentSamplingPaused);

        backoff.Release();
        await secondStarted.Task.WaitAsync(TestWatchdog);
        await activity.WaitForResumeAsync(TestWatchdog);

        Assert.Equal(2, hosts.Count);
        Assert.Equal(1, hosts[1].StartCalls);
        Assert.False(hosts[1].LastStartTokenCancelled);
        Assert.True(coordinator.RuntimeStarted);
        Assert.False(activity.EnrollmentSamplingPaused);

        await coordinator.StopAsync(CancellationToken.None).WaitAsync(TestWatchdog);
    }

    // Row 7 (Newer transition superseding waiting retry) — Mutants killed:
    // 1. Failing to bump/check transition counter when a newer pairing_complete succeeds during
    //    retry backoff causes redundant commits or extra host setup or revives an older identity.
    [Fact]
    public async Task NewerPairingCompleteSucceedingDuringRetryBackoffMakesRetryNoOpAndKeepsNewerHost()
    {
        var stored = Config("enroll-a", "device-a");
        var activity = new FakeActivityGate();
        var hosts = new List<FakeHost>();
        var commitCount = 0;
        var retryDelays = new DeterministicDelayController();
        var aStarted = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);

        using var coordinator = CreateCoordinator(
            () => stored,
            hosts,
            activity,
            (config, carry) =>
            {
                Interlocked.Increment(ref commitCount);
                return _store.CommitEnrollmentBoundary(config.LocalEnrollmentId!, carry);
            },
            retryDelays.DelayAsync,
            hostFactoryHook: host =>
            {
                if (host.Config.LocalEnrollmentId == "enroll-a")
                {
                    host.OnStartSucceeded = () => aStarted.TrySetResult();
                }
                else if (host.Config.LocalEnrollmentId == "enroll-b")
                {
                    host.StartException = new InvalidOperationException("b failed");
                }
            });

        await coordinator.StartAsync(CancellationToken.None);
        await aStarted.Task.WaitAsync(TestWatchdog);

        stored = Config("enroll-b", "device-b");
        await Assert.ThrowsAsync<InvalidOperationException>(() =>
            coordinator.StartPairedRuntime(1, CancellationToken.None));

        var backoff = await retryDelays.WaitForNextDelayAsync(TestWatchdog);
        Assert.Equal(2, hosts.Count);
        Assert.False(coordinator.RuntimeStarted);

        // Newer enrollment C succeeds directly via pairing_complete while retry for B is waiting.
        stored = Config("enroll-c", "device-c");
        await coordinator.StartPairedRuntime(1, CancellationToken.None);

        Assert.Equal(3, hosts.Count);
        Assert.Equal("enroll-c", hosts[2].Config.LocalEnrollmentId);
        Assert.Equal(1, hosts[2].StartCalls);
        Assert.True(coordinator.RuntimeStarted);
        Assert.False(activity.EnrollmentSamplingPaused);
        Assert.False(coordinator.HasPendingRetryForTests);
        var commitsAfterC = Volatile.Read(ref commitCount);

        backoff.Release();
        await coordinator.WaitForIdleForTests().WaitAsync(TestWatchdog);
        Assert.True(coordinator.ExecuteLoopIterationsForTests <= 10);
        Assert.Equal(0, hosts[2].StopCalls); // the retry left C alone
        await coordinator.StopAsync(CancellationToken.None).WaitAsync(TestWatchdog);

        Assert.Equal(3, hosts.Count);
        Assert.Equal(commitsAfterC, Volatile.Read(ref commitCount));
        Assert.Equal(1, hosts[2].StopCalls); // only the end of the service stopped it
        Assert.Equal("enroll-c", _store.CommittedEnrollmentId());
        Assert.Single(retryDelays.RecordedDelays);
    }

    // Row 10 (Absent configuration while active host is running) — Mutants killed:
    // 1. Leaving a stale retry spinning when loaded == null with a running host explodes ExecuteLoopIterationsForTests
    //    and never requests the next deterministic backoff delay.
    // 2. Resuming sampling or silently dropping recovery on absent config with an active host violates the unresolved-state rule.
    [Fact]
    public async Task NullLoadWithRunningHostRemainsUnresolvedBacksOffWithoutSpinningThenRecovers()
    {
        AgentConfig? stored = Config("enroll-a", "device-a");
        var activity = new FakeActivityGate();
        var hosts = new List<FakeHost>();
        var retryDelays = new DeterministicDelayController();
        var aStarted = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);

        using var coordinator = CreateCoordinator(
            () => stored,
            hosts,
            activity,
            (config, carry) => _store.CommitEnrollmentBoundary(config.LocalEnrollmentId!, carry),
            retryDelays.DelayAsync,
            hostFactoryHook: host =>
            {
                if (host.Config.LocalEnrollmentId == "enroll-a")
                {
                    host.OnStartSucceeded = () => aStarted.TrySetResult();
                    host.StopTaskOverride = _ => throw new IOException("transient running stop failure");
                }
            });

        await coordinator.StartAsync(CancellationToken.None);
        await aStarted.Task.WaitAsync(TestWatchdog);

        stored = Config("enroll-b", "device-b");
        await Assert.ThrowsAsync<IOException>(() =>
            coordinator.StartPairedRuntime(1, CancellationToken.None));

        var backoff1 = await retryDelays.WaitForNextDelayAsync(TestWatchdog);
        Assert.Equal(TimeSpan.FromSeconds(2), backoff1.Delay);

        // Config is absent while host A is still running -> unresolved: keep sampling paused and back off cleanly.
        stored = null;
        backoff1.Release();

        var backoff2 = await retryDelays.WaitForNextDelayAsync(TestWatchdog);
        Assert.Equal(TimeSpan.FromSeconds(4), backoff2.Delay);
        Assert.True(coordinator.HasPendingRetryForTests);
        Assert.True(coordinator.ExecuteLoopIterationsForTests <= 10);
        Assert.True(coordinator.RuntimeStarted);
        Assert.True(activity.EnrollmentSamplingPaused);
        Assert.Single(hosts);

        // Once config is readable again (still enroll-a), backoff recovers cleanly, resumes sampling, and parks idle.
        stored = Config("enroll-a", "device-a");
        backoff2.Release();
        await activity.WaitForResumeAsync(TestWatchdog);
        await coordinator.WaitForIdleForTests().WaitAsync(TestWatchdog);

        Assert.False(coordinator.HasPendingRetryForTests);
        Assert.True(coordinator.ExecuteLoopIterationsForTests <= 12);
        Assert.Equal(2, retryDelays.RecordedDelays.Count);
        Assert.True(coordinator.RuntimeStarted);
        Assert.False(activity.EnrollmentSamplingPaused);
        Assert.Single(hosts);

        await coordinator.StopAsync(CancellationToken.None).WaitAsync(TestWatchdog);
    }

    // Row 11 (Never-completing running host stop + service shutdown) — Mutants killed:
    // 1. Awaiting previous.StopAsync without a bounded wait hangs _transition past TestWatchdog.
    // 2. Issuing overlapping StopAsync or premature Dispose calls while stop is in-flight fails StopCalls == 1 / DisposeCalls == 0.
    // 3. Starting replacement host B while A's stop has not confirmed fails hosts.Count == 1.
    [Fact]
    public async Task HungRunningHostStopNeverCompletingBlocksReplacementAndCleansUpOnShutdown()
    {
        var cleanupTimeout = TimeSpan.FromMilliseconds(123);
        var stored = Config("enroll-a", "device-a");
        var activity = new FakeActivityGate();
        var hosts = new List<FakeHost>();
        var retryDelays = new DeterministicDelayController(completeImmediatelyFor: d => d == cleanupTimeout);
        var aStarted = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
        var neverCompletingStop = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);

        var coordinator = CreateCoordinator(
            () => stored,
            hosts,
            activity,
            (config, carry) => _store.CommitEnrollmentBoundary(config.LocalEnrollmentId!, carry),
            retryDelays.DelayAsync,
            cleanupStopTimeout: cleanupTimeout,
            hostFactoryHook: host =>
            {
                if (host.Config.LocalEnrollmentId == "enroll-a")
                {
                    host.OnStartSucceeded = () => aStarted.TrySetResult();
                    host.StopTaskOverride = _ => neverCompletingStop.Task;
                }
            });

        try
        {
            await coordinator.StartAsync(CancellationToken.None);
            await aStarted.Task.WaitAsync(TestWatchdog);

            stored = Config("enroll-b", "device-b");
            await Assert.ThrowsAsync<TimeoutException>(() =>
                coordinator.StartPairedRuntime(1, CancellationToken.None).WaitAsync(TestWatchdog));

            Assert.Single(hosts);
            Assert.Equal(1, hosts[0].StopCalls);
            Assert.Equal(0, hosts[0].DisposeCalls);
            Assert.False(coordinator.RuntimeStarted);
            Assert.Equal("enroll-a", _store.CommittedEnrollmentId());
            Assert.True(activity.EnrollmentSamplingPaused);
            Assert.Contains(cleanupTimeout, retryDelays.RecordedDelays);

            // Retry #1: single owner observes the same unfinished stop; no overlapping StopAsync or Dispose; B stays blocked.
            var retry1 = await retryDelays.WaitForNextDelayAsync(TestWatchdog);
            Assert.Equal(TimeSpan.FromSeconds(2), retry1.Delay);
            retry1.Release();

            var retry2 = await retryDelays.WaitForNextDelayAsync(TestWatchdog);
            Assert.Equal(TimeSpan.FromSeconds(4), retry2.Delay);
            Assert.Single(hosts);
            Assert.Equal(1, hosts[0].StopCalls);
            Assert.Equal(0, hosts[0].DisposeCalls);
            Assert.Equal("enroll-a", _store.CommittedEnrollmentId());
            Assert.False(coordinator.RuntimeStarted);
            Assert.True(activity.EnrollmentSamplingPaused);

            // Service shutdown during backoff exits promptly with no replacement host and no sampling resume.
            await coordinator.StopAsync(CancellationToken.None).WaitAsync(TestWatchdog);
            Assert.True(retry2.WasCancelled);
            Assert.Single(hosts);
            Assert.Equal(1, hosts[0].StopCalls);
            Assert.Equal(0, hosts[0].DisposeCalls);
            Assert.False(coordinator.RuntimeStarted);
            Assert.True(activity.EnrollmentSamplingPaused);
        }
        finally
        {
            coordinator.Dispose();
        }

        // Non-overlap rule even when shutdown wins: while StopAsync is still in-flight,
        // coordinator Dispose must NOT issue a second stop or dispose concurrently.
        coordinator.Dispose();
        Assert.Equal(1, hosts[0].StopCalls);
        Assert.Equal(0, hosts[0].DisposeCalls);

        // When the in-flight stop eventually finishes after shutdown, its single completion handler disposes once.
        neverCompletingStop.SetResult();
        await hosts[0].WaitForDisposeAsync(TestWatchdog);
        Assert.Equal(1, hosts[0].StopCalls);
        Assert.Equal(1, hosts[0].DisposeCalls);
    }

    // Row 12 (Running host stop late completion) — Mutants killed:
    // 1. Overlapping StopAsync or double Dispose on late completion fails StopCalls == 1 / DisposeCalls == 1.
    // 2. Failing to observe late completion leaves replacement host B permanently blocked.
    [Fact]
    public async Task HungRunningHostStopLateCompletionDisposesOnceThenStartsReplacementHost()
    {
        var cleanupTimeout = TimeSpan.FromMilliseconds(123);
        var stored = Config("enroll-a", "device-a");
        var activity = new FakeActivityGate();
        var hosts = new List<FakeHost>();
        var retryDelays = new DeterministicDelayController(completeImmediatelyFor: d => d == cleanupTimeout);
        var aStarted = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
        var bStarted = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
        var hungStop = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);

        using var coordinator = CreateCoordinator(
            () => stored,
            hosts,
            activity,
            (config, carry) => _store.CommitEnrollmentBoundary(config.LocalEnrollmentId!, carry),
            retryDelays.DelayAsync,
            cleanupStopTimeout: cleanupTimeout,
            hostFactoryHook: host =>
            {
                if (host.Config.LocalEnrollmentId == "enroll-a")
                {
                    host.OnStartSucceeded = () => aStarted.TrySetResult();
                    host.StopTaskOverride = _ => hungStop.Task;
                }
                else if (host.Config.LocalEnrollmentId == "enroll-b")
                {
                    host.OnStartSucceeded = () => bStarted.TrySetResult();
                }
            });

        await coordinator.StartAsync(CancellationToken.None);
        await aStarted.Task.WaitAsync(TestWatchdog);

        stored = Config("enroll-b", "device-b");
        await Assert.ThrowsAsync<TimeoutException>(() =>
            coordinator.StartPairedRuntime(1, CancellationToken.None).WaitAsync(TestWatchdog));

        // Retry #1 while A's stop is still in-flight: no overlap, no replacement.
        var retry1 = await retryDelays.WaitForNextDelayAsync(TestWatchdog);
        Assert.Equal(TimeSpan.FromSeconds(2), retry1.Delay);
        retry1.Release();

        var retry2 = await retryDelays.WaitForNextDelayAsync(TestWatchdog);
        Assert.Equal(TimeSpan.FromSeconds(4), retry2.Delay);
        Assert.Single(hosts);
        Assert.Equal(1, hosts[0].StopCalls);
        Assert.Equal(0, hosts[0].DisposeCalls);

        // Late completion: single owner observes completion and disposes A exactly once.
        hungStop.SetResult();
        await coordinator.WaitForPendingCleanupForTests().WaitAsync(TestWatchdog);
        Assert.Equal(1, hosts[0].DisposeCalls);
        Assert.Equal(1, hosts[0].StopCalls);

        // Retry #2 now sees shutdown confirmed -> commits and starts exactly one host B.
        await StartsAfter(retry2, bStarted.Task);
        await activity.WaitForResumeAsync(TestWatchdog);

        Assert.Equal(2, hosts.Count);
        Assert.Equal(1, hosts[0].StopCalls);
        Assert.Equal(1, hosts[0].DisposeCalls);
        Assert.Equal("enroll-b", hosts[1].Config.LocalEnrollmentId);
        Assert.Equal(1, hosts[1].StartCalls);
        Assert.Equal("enroll-b", _store.CommittedEnrollmentId());
        Assert.True(coordinator.RuntimeStarted);
        Assert.False(activity.EnrollmentSamplingPaused);

        await coordinator.StopAsync(CancellationToken.None).WaitAsync(TestWatchdog);
    }

    // Row 13 (Running host stop completing late as Canceled) — Mutants killed:
    // 1. Keeping _pendingShutdown wedged when a token-honouring StopAsync completes as Canceled after timeout
    //    blocks replacement host B forever and fails bStarted.Task.WaitAsync.
    [Fact]
    public async Task HungRunningHostStopCompletingCanceledDisposesOnceThenStartsReplacementHost()
    {
        var cleanupTimeout = TimeSpan.FromMilliseconds(123);
        var stored = Config("enroll-a", "device-a");
        var activity = new FakeActivityGate();
        var hosts = new List<FakeHost>();
        var logger = new RecordingLogger<RuntimeCoordinator>();
        var retryDelays = new DeterministicDelayController(completeImmediatelyFor: d => d == cleanupTimeout);
        var aStarted = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
        var bStarted = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
        var cancelObserved = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
        var lateCancel = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
        CancellationToken capturedStopToken = default;

        using var coordinator = CreateCoordinator(
            () => stored,
            hosts,
            activity,
            (config, carry) => _store.CommitEnrollmentBoundary(config.LocalEnrollmentId!, carry),
            retryDelays.DelayAsync,
            cleanupStopTimeout: cleanupTimeout,
            logger: logger,
            hostFactoryHook: host =>
            {
                if (host.Config.LocalEnrollmentId == "enroll-a")
                {
                    host.OnStartSucceeded = () => aStarted.TrySetResult();
                    host.StopTaskOverride = ct =>
                    {
                        capturedStopToken = ct;
                        ct.Register(() => cancelObserved.TrySetResult());
                        return lateCancel.Task;
                    };
                }
                else if (host.Config.LocalEnrollmentId == "enroll-b")
                {
                    host.OnStartSucceeded = () => bStarted.TrySetResult();
                }
            });

        await coordinator.StartAsync(CancellationToken.None);
        await aStarted.Task.WaitAsync(TestWatchdog);

        stored = Config("enroll-b", "device-b");
        await Assert.ThrowsAsync<TimeoutException>(() =>
            coordinator.StartPairedRuntime(1, CancellationToken.None).WaitAsync(TestWatchdog));

        await cancelObserved.Task.WaitAsync(TestWatchdog);
        Assert.True(capturedStopToken.IsCancellationRequested);
        Assert.Single(hosts);
        Assert.Equal(1, hosts[0].StopCalls);
        Assert.Equal(0, hosts[0].DisposeCalls);

        var retry1 = await retryDelays.WaitForNextDelayAsync(TestWatchdog);
        Assert.Equal(TimeSpan.FromSeconds(2), retry1.Delay);

        // Token-honouring host finishes late as Canceled -> disposed once, pending entry cleared.
        lateCancel.SetCanceled(capturedStopToken);
        await coordinator.WaitForPendingCleanupForTests().WaitAsync(TestWatchdog);
        Assert.Equal(1, hosts[0].DisposeCalls);
        Assert.Equal(1, hosts[0].StopCalls);

        await StartsAfter(retry1, bStarted.Task);
        await activity.WaitForResumeAsync(TestWatchdog);

        Assert.Equal(2, hosts.Count);
        Assert.Equal(1, hosts[0].StopCalls);
        Assert.Equal(1, hosts[0].DisposeCalls);
        Assert.Equal("enroll-b", hosts[1].Config.LocalEnrollmentId);
        Assert.Equal(1, hosts[1].StartCalls);
        Assert.Equal("enroll-b", _store.CommittedEnrollmentId());
        Assert.True(coordinator.RuntimeStarted);
        Assert.False(activity.EnrollmentSamplingPaused);

        await coordinator.StopAsync(CancellationToken.None).WaitAsync(TestWatchdog);
    }

    // Row 14 (Running host stop completing late as Faulted) — Mutants killed:
    // 1. Keeping _pendingShutdown wedged when a timed-out StopAsync finishes Faulted blocks replacement host B forever.
    [Fact]
    public async Task HungRunningHostStopCompletingFaultedDisposesOnceThenStartsReplacementHost()
    {
        var cleanupTimeout = TimeSpan.FromMilliseconds(123);
        var stored = Config("enroll-a", "device-a");
        var activity = new FakeActivityGate();
        var hosts = new List<FakeHost>();
        var logger = new RecordingLogger<RuntimeCoordinator>();
        var retryDelays = new DeterministicDelayController(completeImmediatelyFor: d => d == cleanupTimeout);
        var aStarted = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
        var bStarted = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
        var lateFault = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);

        using var coordinator = CreateCoordinator(
            () => stored,
            hosts,
            activity,
            (config, carry) => _store.CommitEnrollmentBoundary(config.LocalEnrollmentId!, carry),
            retryDelays.DelayAsync,
            cleanupStopTimeout: cleanupTimeout,
            logger: logger,
            hostFactoryHook: host =>
            {
                if (host.Config.LocalEnrollmentId == "enroll-a")
                {
                    host.OnStartSucceeded = () => aStarted.TrySetResult();
                    host.StopTaskOverride = _ => lateFault.Task;
                }
                else if (host.Config.LocalEnrollmentId == "enroll-b")
                {
                    host.OnStartSucceeded = () => bStarted.TrySetResult();
                }
            });

        await coordinator.StartAsync(CancellationToken.None);
        await aStarted.Task.WaitAsync(TestWatchdog);

        stored = Config("enroll-b", "device-b");
        await Assert.ThrowsAsync<TimeoutException>(() =>
            coordinator.StartPairedRuntime(1, CancellationToken.None).WaitAsync(TestWatchdog));

        Assert.Single(hosts);
        Assert.Equal(1, hosts[0].StopCalls);
        Assert.Equal(0, hosts[0].DisposeCalls);

        var retry1 = await retryDelays.WaitForNextDelayAsync(TestWatchdog);
        Assert.Equal(TimeSpan.FromSeconds(2), retry1.Delay);

        // Timed-out stop faults late -> observed & logged, disposed once, pending entry cleared.
        lateFault.SetException(new IOException("late stop fault"));
        await coordinator.WaitForPendingCleanupForTests().WaitAsync(TestWatchdog);
        Assert.Equal(1, hosts[0].DisposeCalls);
        Assert.Equal(1, hosts[0].StopCalls);
        Assert.Contains(logger.Entries, e => e.Exception is IOException && e.Exception.Message == "late stop fault");

        await StartsAfter(retry1, bStarted.Task);
        await activity.WaitForResumeAsync(TestWatchdog);

        Assert.Equal(2, hosts.Count);
        Assert.Equal(1, hosts[0].StopCalls);
        Assert.Equal(1, hosts[0].DisposeCalls);
        Assert.Equal("enroll-b", hosts[1].Config.LocalEnrollmentId);
        Assert.Equal(1, hosts[1].StartCalls);
        Assert.Equal("enroll-b", _store.CommittedEnrollmentId());
        Assert.True(coordinator.RuntimeStarted);
        Assert.False(activity.EnrollmentSamplingPaused);

        await coordinator.StopAsync(CancellationToken.None).WaitAsync(TestWatchdog);
    }

    // Row 15 (Standalone clean-transition pending-retry reset) — Mutants killed:
    // 1. Deleting `_retryPending = false` inside CompleteCleanTransition() leaves HasPendingRetryForTests == true
    //    when StartPairedRuntime runs without the background loop's stale-retry guard masking it.
    [Fact]
    public async Task CleanTransitionSynchronouslyClearsPendingRetryWithoutBackgroundLoop()
    {
        var stored = Config("enroll-b", "device-b");
        var activity = new FakeActivityGate();
        var hosts = new List<FakeHost>();
        var retryDelays = new DeterministicDelayController();

        using var coordinator = CreateCoordinator(
            () => stored,
            hosts,
            activity,
            (config, carry) => _store.CommitEnrollmentBoundary(config.LocalEnrollmentId!, carry),
            retryDelays.DelayAsync,
            hostFactoryHook: host =>
            {
                if (host.Config.LocalEnrollmentId == "enroll-b")
                {
                    host.StartException = new InvalidOperationException("b failed");
                }
            });

        await Assert.ThrowsAsync<InvalidOperationException>(() =>
            coordinator.StartPairedRuntime(1, CancellationToken.None));
        Assert.True(coordinator.HasPendingRetryForTests);

        stored = Config("enroll-c", "device-c");
        await coordinator.StartPairedRuntime(1, CancellationToken.None);

        Assert.False(coordinator.HasPendingRetryForTests);
        Assert.True(coordinator.RuntimeStarted);
        Assert.False(activity.EnrollmentSamplingPaused);
        Assert.Equal(2, hosts.Count);
        Assert.Equal("enroll-c", hosts[1].Config.LocalEnrollmentId);
    }

    // Row 16 (Blocked late Dispose barrier) — Mutants killed:
    // 1. Completing cleanup or clearing _pendingShutdown before Host.Dispose() actually returns lets a second
    //    waiter start host C concurrently while host A's Dispose() is still blocked.
    [Fact]
    public async Task SecondWaiterCannotStartReplacementWhileLateDisposeIsBlockedThenRecoversWhenDisposeReturns()
    {
        var cleanupTimeout = TimeSpan.FromMilliseconds(123);
        var stored = Config("enroll-a", "device-a");
        var activity = new FakeActivityGate();
        var hosts = new List<FakeHost>();
        var retryDelays = new DeterministicDelayController(completeImmediatelyFor: d => d == cleanupTimeout);
        var aStarted = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
        var hungStop = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
        var disposeEntered = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
        using var allowDisposeExit = new ManualResetEventSlim(false);

        using var coordinator = CreateCoordinator(
            () => stored,
            hosts,
            activity,
            (config, carry) => _store.CommitEnrollmentBoundary(config.LocalEnrollmentId!, carry),
            retryDelays.DelayAsync,
            cleanupStopTimeout: cleanupTimeout,
            hostFactoryHook: host =>
            {
                if (host.Config.LocalEnrollmentId == "enroll-a")
                {
                    host.OnStartSucceeded = () => aStarted.TrySetResult();
                    host.StopTaskOverride = _ => hungStop.Task;
                    host.OnDispose = () =>
                    {
                        disposeEntered.TrySetResult();
                        allowDisposeExit.Wait(TestWatchdog * 5); // longer than the second waiter waits below
                    };
                }
            });

        try
        {
            await coordinator.StartAsync(CancellationToken.None);
            await aStarted.Task.WaitAsync(TestWatchdog);

            stored = Config("enroll-b", "device-b");
            await Assert.ThrowsAsync<TimeoutException>(() =>
                coordinator.StartPairedRuntime(1, CancellationToken.None).WaitAsync(TestWatchdog));

            _ = await retryDelays.WaitForNextDelayAsync(TestWatchdog);
            var cleanupTask = coordinator.WaitForPendingCleanupForTests();

            // Stop finishes late and enters Host.Dispose(), which blocks on the deterministic barrier.
            var resumed = hungStop.Task.ContinueWith(_ => { }, TaskScheduler.Default);
            hungStop.SetResult();
            await InTime(disposeEntered.Task, () => $"stop resumed: {resumed.IsCompleted}, clean-up done: "
                + $"{cleanupTask.IsCompleted}, disposed: {hosts[0].DisposeCalls}, hosts made: {hosts.Count}");

            // Second waiter arrives while Dispose() is still blocked: MUST NOT start replacement host C or call Dispose again.
            stored = Config("enroll-c", "device-c");
            await Assert.ThrowsAsync<TimeoutException>(() =>
                coordinator.StartPairedRuntime(1, CancellationToken.None).WaitAsync(TestWatchdog));

            Assert.Single(hosts);
            Assert.Equal(1, hosts[0].StopCalls);
            Assert.Equal(1, hosts[0].DisposeCalls);
            Assert.False(coordinator.RuntimeStarted);
            Assert.True(activity.EnrollmentSamplingPaused);

            // Release Dispose() barrier -> cleanup completes cleanly -> replacement host C starts once.
            allowDisposeExit.Set();
            await cleanupTask.WaitAsync(TestWatchdog);

            await coordinator.StartPairedRuntime(1, CancellationToken.None).WaitAsync(TestWatchdog);

            Assert.Equal(2, hosts.Count);
            Assert.Equal(1, hosts[0].StopCalls);
            Assert.Equal(1, hosts[0].DisposeCalls);
            Assert.Equal("enroll-c", hosts[1].Config.LocalEnrollmentId);
            Assert.Equal(1, hosts[1].StartCalls);
            Assert.Equal("enroll-c", _store.CommittedEnrollmentId());
            Assert.True(coordinator.RuntimeStarted);
            Assert.False(activity.EnrollmentSamplingPaused);

            await coordinator.StopAsync(CancellationToken.None).WaitAsync(TestWatchdog);
        }
        finally
        {
            allowDisposeExit.Set();
        }
    }

    // Row 17 (Throwing late Dispose fail-closed guard) — Mutants killed:
    // 1. Swallowing Host.Dispose() failure and clearing _pendingShutdown reports cleanup clean and starts
    //    host B even though disposal failed.
    [Fact]
    public async Task ThrowingLateDisposeCannotBeReportedCleanBlocksReplacementAndKeepsSamplingPaused()
    {
        var cleanupTimeout = TimeSpan.FromMilliseconds(123);
        var stored = Config("enroll-a", "device-a");
        var activity = new FakeActivityGate();
        var hosts = new List<FakeHost>();
        var logger = new RecordingLogger<RuntimeCoordinator>();
        var retryDelays = new DeterministicDelayController(completeImmediatelyFor: d => d == cleanupTimeout);
        var aStarted = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
        var hungStop = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);

        using var coordinator = CreateCoordinator(
            () => stored,
            hosts,
            activity,
            (config, carry) => _store.CommitEnrollmentBoundary(config.LocalEnrollmentId!, carry),
            retryDelays.DelayAsync,
            cleanupStopTimeout: cleanupTimeout,
            logger: logger,
            hostFactoryHook: host =>
            {
                if (host.Config.LocalEnrollmentId == "enroll-a")
                {
                    host.OnStartSucceeded = () => aStarted.TrySetResult();
                    host.StopTaskOverride = _ => hungStop.Task;
                    host.DisposeException = new InvalidOperationException("late dispose boom");
                }
            });

        await coordinator.StartAsync(CancellationToken.None);
        await aStarted.Task.WaitAsync(TestWatchdog);

        stored = Config("enroll-b", "device-b");
        await Assert.ThrowsAsync<TimeoutException>(() =>
            coordinator.StartPairedRuntime(1, CancellationToken.None).WaitAsync(TestWatchdog));

        var retry1 = await retryDelays.WaitForNextDelayAsync(TestWatchdog);
        var cleanupTask = coordinator.WaitForPendingCleanupForTests();

        // Stop completes late, then Dispose() throws -> cleanup is UNCONFIRMED (fail closed).
        hungStop.SetResult();
        await cleanupTask.WaitAsync(TestWatchdog);

        Assert.Equal(1, hosts[0].DisposeCalls);
        Assert.Contains(logger.Entries, e => e.Exception is InvalidOperationException && e.Exception.Message == "late dispose boom");

        // Subsequent direct transition MUST fail closed: no replacement host, no second Dispose, sampling stays paused.
        await Assert.ThrowsAsync<InvalidOperationException>(() =>
            coordinator.StartPairedRuntime(1, CancellationToken.None).WaitAsync(TestWatchdog));

        Assert.Single(hosts);
        Assert.Equal(1, hosts[0].StopCalls);
        Assert.Equal(1, hosts[0].DisposeCalls);
        Assert.Equal("enroll-a", _store.CommittedEnrollmentId());
        Assert.False(coordinator.RuntimeStarted);
        Assert.True(activity.EnrollmentSamplingPaused);

        // Even after releasing retry1, coordinator remains fail-closed without starting B or resuming sampling.
        retry1.Release();
        await coordinator.StopAsync(CancellationToken.None).WaitAsync(TestWatchdog);

        Assert.Single(hosts);
        Assert.Equal(1, hosts[0].DisposeCalls);
        Assert.False(coordinator.RuntimeStarted);
        Assert.True(activity.EnrollmentSamplingPaused);
    }

    // The service ends, and the paired host needs a moment to put the computer's settings back (#624). Mutants: only dispose the
    // host at the end, as before; ask it to stop without waiting; dispose it before it has finished.
    [Fact]
    public async Task TheEndOfTheServiceWaitsUntilThePairedHostHasFinished()
    {
        var hosts = new List<FakeHost>();
        var finished = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
        using var coordinator = CreateCoordinator(() => Config("enroll-a", "device-a"), hosts, new FakeActivityGate(),
            (config, carry) => _store.CommitEnrollmentBoundary(config.LocalEnrollmentId!, carry),
            new DeterministicDelayController().DelayAsync, hostFactoryHook: host => host.StopTaskOverride = _ => finished.Task);
        await coordinator.StartPairedRuntime(1, CancellationToken.None);

        var stop = coordinator.StopAsync(CancellationToken.None);
        var waitStop = Stopwatch.StartNew();
        while (hosts[0].StopCalls == 0 && waitStop.Elapsed < TestWatchdog) await Task.Delay(10);
        Assert.Equal(1, hosts[0].StopCalls);
        Assert.False(stop.IsCompleted);
        Assert.Equal(0, hosts[0].DisposeCalls);

        finished.SetResult();
        await stop.WaitAsync(TestWatchdog);
        Assert.Equal((1, 1), (hosts[0].StopCalls, hosts[0].DisposeCalls));
        await Assert.ThrowsAnyAsync<OperationCanceledException>(() => coordinator.StartPairedRuntime(1, CancellationToken.None));
        Assert.Single(hosts);
    }

    // One that never finishes must not hold up Windows. Mutant: wait for it without an end.
    [Fact]
    public async Task APairedHostThatNeverFinishesDoesNotHoldUpTheEnd()
    {
        var limit = TimeSpan.FromMilliseconds(123);
        var hosts = new List<FakeHost>();
        var delays = new DeterministicDelayController(completeImmediatelyFor: d => d == limit);
        using var coordinator = CreateCoordinator(() => Config("enroll-a", "device-a"), hosts, new FakeActivityGate(),
            (config, carry) => _store.CommitEnrollmentBoundary(config.LocalEnrollmentId!, carry), delays.DelayAsync,
            cleanupStopTimeout: limit, hostFactoryHook: host => host.StopTaskOverride = _ => new TaskCompletionSource().Task);
        await coordinator.StartPairedRuntime(1, CancellationToken.None);
        await coordinator.StopAsync(CancellationToken.None).WaitAsync(TestWatchdog);
        Assert.Equal((1, 0), (hosts[0].StopCalls, hosts[0].DisposeCalls));
    }

    [Fact] // without the look at the end of the service in the hand-over: (0, 0), and sampling goes on
    public async Task AStartThatFinishesAfterTheEndIsStoppedAgain()
    {
        var hosts = new List<FakeHost>();
        var activity = new FakeActivityGate();
        var entered = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
        var release = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
        using var coordinator = CreateCoordinator(() => Config("enroll-a", "device-a"), hosts, activity,
            (config, carry) => _store.CommitEnrollmentBoundary(config.LocalEnrollmentId!, carry),
            new DeterministicDelayController().DelayAsync, TimeSpan.FromMilliseconds(100),
            hostFactoryHook: host => host.StartTaskOverride = _ =>
            {
                entered.TrySetResult();
                return release.Task;
            });

        var start = coordinator.StartPairedRuntime(1, CancellationToken.None);
        try
        {
            await entered.Task.WaitAsync(TestWatchdog);
            await coordinator.StopAsync(CancellationToken.None).WaitAsync(TestWatchdog);
            Assert.Equal((0, 0), (hosts[0].StopCalls, hosts[0].DisposeCalls)); // its start still owns it
        }
        finally
        {
            release.TrySetResult();
        }
        var outcome = await Record.ExceptionAsync(() => start.WaitAsync(TestWatchdog));

        var late = Assert.Single(hosts);
        Assert.Equal((1, 1), (late.StopCalls, late.DisposeCalls));
        Assert.IsAssignableFrom<OperationCanceledException>(outcome);
        Assert.False(coordinator.RuntimeStarted);
        Assert.True(activity.EnrollmentSamplingPaused);
    }

    [Fact] // without the mark that a change is stopping the host: the end asks it to stop a second time
    public async Task TheEndDoesNotStopAHostThatAChangeIsAlreadyStopping()
    {
        var hosts = new List<FakeHost>();
        var loaded = Config("enroll-a", "device-a");
        var stopping = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
        var release = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
        using var coordinator = CreateCoordinator(() => loaded, hosts, new FakeActivityGate(),
            (config, carry) => _store.CommitEnrollmentBoundary(config.LocalEnrollmentId!, carry),
            new DeterministicDelayController().DelayAsync, TimeSpan.FromMilliseconds(100),
            hostFactoryHook: host => host.StopTaskOverride = _ =>
            {
                stopping.TrySetResult();
                return release.Task;
            });
        await coordinator.StartPairedRuntime(1, CancellationToken.None);
        loaded = Config("enroll-b", "device-b");
        var change = coordinator.StartPairedRuntime(1, CancellationToken.None);
        try
        {
            await stopping.Task.WaitAsync(TestWatchdog);
            await coordinator.StopAsync(CancellationToken.None).WaitAsync(TestWatchdog);
            Assert.Equal((1, 0), (hosts[0].StopCalls, hosts[0].DisposeCalls));
        }
        finally
        {
            release.TrySetResult();
        }
        await Record.ExceptionAsync(() => change.WaitAsync(TestWatchdog));
        Assert.All(hosts, host => Assert.Equal((1, 1), (host.StopCalls, host.DisposeCalls)));
        Assert.False(coordinator.RuntimeStarted);
    }

    [Fact] // with a mark that says only "a change is stopping something": the new host stays, (0, 0)
    public async Task TheEndStopsANewHostWhoseChangeHasNotFinished()
    {
        var hosts = new List<FakeHost>();
        var activity = new FakeActivityGate();
        var loaded = Config("enroll-a", "device-a");
        var handedOver = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
        using var release = new ManualResetEventSlim();
        var barrierExpired = false;
        using var coordinator = CreateCoordinator(() => loaded, hosts, activity,
            (config, carry) => _store.CommitEnrollmentBoundary(config.LocalEnrollmentId!, carry),
            new DeterministicDelayController().DelayAsync, TimeSpan.FromMilliseconds(100));
        await coordinator.StartPairedRuntime(1, CancellationToken.None);
        loaded = Config("enroll-b", "device-b");
        activity.OnResume = () =>
        {
            handedOver.TrySetResult();
            // Longer than TestWatchdog (same 5x margin as Row 16); the assertions below also verify the barrier
            // stayed closed before release.Set(), so a StopAsync waiting on the change cannot slip past.
            if (!release.Wait(TestWatchdog * 5)) Volatile.Write(ref barrierExpired, true);
        };
        var change = Task.Run(() => coordinator.StartPairedRuntime(1, CancellationToken.None));
        try
        {
            await handedOver.Task.WaitAsync(TestWatchdog);
            await coordinator.StopAsync(CancellationToken.None).WaitAsync(TestWatchdog);
            Assert.False(Volatile.Read(ref barrierExpired));
            Assert.False(change.IsCompleted);
            Assert.Equal(2, hosts.Count);
            Assert.All(hosts, host => Assert.Equal((1, 1), (host.StopCalls, host.DisposeCalls)));
            Assert.False(coordinator.RuntimeStarted);
        }
        finally
        {
            release.Set();
        }
        await Record.ExceptionAsync(() => change.WaitAsync(TestWatchdog));
        Assert.All(hosts, host => Assert.Equal((1, 1), (host.StopCalls, host.DisposeCalls)));
        Assert.False(coordinator.RuntimeStarted);
    }

    [Fact] // when Dispose takes every host: A is disposed in the middle of its stop, and once more after it
    public async Task DisposeLeavesAHostToTheChangeThatIsStoppingIt()
    {
        var hosts = new List<FakeHost>();
        var loaded = Config("enroll-a", "device-a");
        var stopping = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
        var release = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
        using var coordinator = CreateCoordinator(() => loaded, hosts, new FakeActivityGate(),
            (config, carry) => _store.CommitEnrollmentBoundary(config.LocalEnrollmentId!, carry),
            new DeterministicDelayController().DelayAsync, TimeSpan.FromMilliseconds(100),
            hostFactoryHook: host => host.StopTaskOverride = _ =>
            {
                stopping.TrySetResult();
                return release.Task;
            });
        await coordinator.StartPairedRuntime(1, CancellationToken.None);
        loaded = Config("enroll-b", "device-b");
        var change = coordinator.StartPairedRuntime(1, CancellationToken.None);
        try
        {
            await stopping.Task.WaitAsync(TestWatchdog);
            coordinator.Dispose();
            Assert.Equal((1, 0), (hosts[0].StopCalls, hosts[0].DisposeCalls));
        }
        finally
        {
            release.TrySetResult();
        }
        await Record.ExceptionAsync(() => change.WaitAsync(TestWatchdog));
        Assert.All(hosts, host => Assert.Equal((1, 1), (host.StopCalls, host.DisposeCalls)));
        Assert.False(coordinator.RuntimeStarted);
    }

    [Theory] // when a change whose stop failed only gives the host back: after the end nobody asks it again, (1, 0)
    [InlineData(true)]
    [InlineData(false)]
    public async Task AHostWhoseStopFailedIsStoppedOnceMoreAtTheEnd(bool endComesFirst)
    {
        var hosts = new List<FakeHost>();
        var loaded = Config("enroll-a", "device-a");
        var stopping = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
        var firstStop = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
        using var coordinator = CreateCoordinator(() => loaded, hosts, new FakeActivityGate(),
            (config, carry) => _store.CommitEnrollmentBoundary(config.LocalEnrollmentId!, carry),
            new DeterministicDelayController().DelayAsync, TimeSpan.FromMilliseconds(100),
            hostFactoryHook: host => host.StopTaskOverride = _ =>
            {
                stopping.TrySetResult();
                return host.StopCalls == 1 ? firstStop.Task : Task.CompletedTask;
            });
        await coordinator.StartPairedRuntime(1, CancellationToken.None);
        loaded = Config("enroll-b", "device-b");
        var change = coordinator.StartPairedRuntime(1, CancellationToken.None);
        try
        {
            await stopping.Task.WaitAsync(TestWatchdog);
            if (endComesFirst) await coordinator.StopAsync(CancellationToken.None).WaitAsync(TestWatchdog);
            Assert.Equal((1, 0), (hosts[0].StopCalls, hosts[0].DisposeCalls));
        }
        finally
        {
            firstStop.TrySetException(new InvalidOperationException("the first stop failed"));
        }
        Assert.IsType<InvalidOperationException>(await Record.ExceptionAsync(() => change.WaitAsync(TestWatchdog)));
        if (!endComesFirst) await coordinator.StopAsync(CancellationToken.None).WaitAsync(TestWatchdog);
        var only = Assert.Single(hosts);
        Assert.Equal((2, 1), (only.StopCalls, only.DisposeCalls));
        Assert.False(coordinator.RuntimeStarted);
    }

    // Row 8 (Persistent failure backoff cap and bounded logging) — Mutants killed:
    // 1. Uncapped exponential backoff exceeds 30 s.
    // 2. Stopping retries after a finite count wedges the service instead of retrying indefinitely at 30 s.
    // 3. Logging every retry floods the log instead of logging attempt 1, every 10th attempt, and recovery.
    [Fact]
    public async Task PersistentFailureReachesThirtySecondCapAndBoundsFailureLogsThenLogsRecovery()
    {
        var stored = Config("enroll-a", "device-a");
        var activity = new FakeActivityGate();
        var hosts = new List<FakeHost>();
        var logger = new RecordingLogger<RuntimeCoordinator>();
        var retryDelays = new DeterministicDelayController();
        var recovered = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
        var attempts = 0;

        using var coordinator = CreateCoordinator(
            () => stored,
            hosts,
            activity,
            (config, carry) => _store.CommitEnrollmentBoundary(config.LocalEnrollmentId!, carry),
            retryDelays.DelayAsync,
            logger: logger,
            hostFactoryHook: host =>
            {
                if (++attempts <= 20)
                {
                    host.StartException = new InvalidOperationException($"persistent failure #{attempts}");
                }
                else
                {
                    host.OnStartSucceeded = () => recovered.TrySetResult();
                }
            });

        await coordinator.StartAsync(CancellationToken.None);

        var observedDelays = new List<TimeSpan>();
        for (var i = 0; i < 20; i++)
        {
            var handle = await retryDelays.WaitForNextDelayAsync(TestWatchdog);
            observedDelays.Add(handle.Delay);
            handle.Release();
        }

        await recovered.Task.WaitAsync(TestWatchdog);
        await activity.WaitForResumeAsync(TestWatchdog);

        Assert.Equal(TimeSpan.FromSeconds(2), observedDelays[0]);
        Assert.Equal(TimeSpan.FromSeconds(4), observedDelays[1]);
        Assert.Equal(TimeSpan.FromSeconds(8), observedDelays[2]);
        Assert.Equal(TimeSpan.FromSeconds(16), observedDelays[3]);
        Assert.All(observedDelays.Skip(4), d => Assert.Equal(TimeSpan.FromSeconds(30), d));

        // 20 consecutive failures -> bounded failure logs at attempt 1, 10, 20 (3 warning logs) + 1 recovery log.
        var warningLogs = logger.Entries.Where(e => e.Level == LogLevel.Warning).ToList();
        var recoveryLogs = logger.Entries.Where(e => e.Level == LogLevel.Information).ToList();
        Assert.Equal(3, warningLogs.Count);
        Assert.Single(recoveryLogs);
        Assert.True(coordinator.RuntimeStarted);
        Assert.False(activity.EnrollmentSamplingPaused);

        // Verify backoff resets to 2 s after a clean recovery on a subsequent failure.
        stored = Config("enroll-b", "device-b");
        var bFailed = false;
        hosts[^1].StopTaskOverride = _ =>
        {
            if (!bFailed)
            {
                bFailed = true;
                throw new IOException("later transient stop failure");
            }
            return Task.CompletedTask;
        };
        await Assert.ThrowsAsync<IOException>(() =>
            coordinator.StartPairedRuntime(1, CancellationToken.None));
        var resetBackoff = await retryDelays.WaitForNextDelayAsync(TestWatchdog);
        Assert.Equal(TimeSpan.FromSeconds(2), resetBackoff.Delay);

        await coordinator.StopAsync(CancellationToken.None).WaitAsync(TestWatchdog);
    }

    /// <summary>
    /// #626 (run 51930398172; Codex 8090253666/8090684702/8091603024; lead 8090800210): a first-start timeout, cause not
    /// confirmed. Up to <see cref="FirstAttemptWatchdog"/> until the background attempt enters the injected load
    /// callback, then the original <see cref="TestWatchdog"/> from that entry to host A's start signal, so a slow load
    /// or commit still turns the row red. The interval is read from the instants the two signals recorded (a monotonic
    /// timestamp each), not from when a late observer wakes up: a delayed continuation cannot hide a slow start. A
    /// timeout says what became of the coordinator: its log holds a fault or a backoff, and the host start counts say
    /// whether a host was made at all.
    /// </summary>
    private static readonly TimeSpan FirstAttemptWatchdog = TimeSpan.FromSeconds(30);

    internal static bool StartedWithin(long loadEnteredTimestamp, long hostStartedTimestamp, TimeSpan limit) =>
        Stopwatch.GetElapsedTime(loadEnteredTimestamp, hostStartedTimestamp) <= limit;

    private static async Task WaitForFirstHostAsync(Task<long> loadEntered, Task<long> started, RuntimeCoordinator coordinator,
        List<FakeHost> hosts, RecordingLogger log)
    {
        long enteredAt;
        try
        {
            enteredAt = await loadEntered.WaitAsync(FirstAttemptWatchdog);
        }
        catch (TimeoutException)
        {
            throw new TimeoutException(
                $"the background attempt did not enter its first load within {FirstAttemptWatchdog.TotalSeconds:0} s " +
                $"(a first-start timeout, cause not confirmed): {CoordinatorState(coordinator, hosts, log)}");
        }
        long startedAt;
        try
        {
            startedAt = await started.WaitAsync(TestWatchdog);
        }
        catch (TimeoutException)
        {
            throw new TimeoutException(
                $"host A did not start within {TestWatchdog.TotalSeconds:0} s of the load entry " +
                $"(a first-start timeout, cause not confirmed): {CoordinatorState(coordinator, hosts, log)}");
        }
        Assert.True(StartedWithin(enteredAt, startedAt, TestWatchdog),
            $"host A started {Stopwatch.GetElapsedTime(enteredAt, startedAt).TotalMilliseconds:0} ms after the load entry " +
            $"(limit {TestWatchdog.TotalSeconds:0} s of recorded instants; a first-start timeout, cause not confirmed): " +
            CoordinatorState(coordinator, hosts, log));
    }

    // #626 (Codex 8091603024): the boundary is read from the recorded instants, never from when the observer
    // wakes. No sleeps: the load is entered at 0 ms, host A starts exactly at the limit or 1 ms after it, and the observer
    // only looks a second after the limit, when both signals are long complete. A fast start (500 ms) with the same late
    // observer passes. The limit is TestWatchdog itself, which #2495 changed.
    [Theory]
    [InlineData(0, true)]
    [InlineData(1, false)]
    public void TheBoundaryIsReadFromTheRecordedInstantsNotFromWhenTheObserverWakes(int millisecondsAfterTheLimit, bool within)
    {
        var limit = (int)TestWatchdog.TotalMilliseconds;
        var milliseconds = limit + millisecondsAfterTheLimit;
        var frequency = Stopwatch.Frequency;
        long Ticks(int ms) => (long)ms * frequency / 1000;
        var loadEntered = new TaskCompletionSource<long>(TaskCreationOptions.RunContinuationsAsynchronously);
        var started = new TaskCompletionSource<long>(TaskCreationOptions.RunContinuationsAsynchronously);
        loadEntered.SetResult(Ticks(0));
        started.SetResult(Ticks(milliseconds));
        var observedAt = Ticks(limit + 1_000); // the late observer: both tasks were complete before it looked
        Assert.True(observedAt > Ticks(milliseconds));

        Assert.Equal(within, StartedWithin(loadEntered.Task.Result, started.Task.Result, TestWatchdog));
        Assert.True(StartedWithin(Ticks(0), Ticks(500), TestWatchdog), "a fast start with a late observer passes");
    }

    private static string CoordinatorState(RuntimeCoordinator coordinator, List<FakeHost> hosts, RecordingLogger log)
    {
        var told = string.Join(" | ", log.Entries.Select(e =>
            $"{e.Level}: {e.Message}{(e.Exception is null ? "" : $" :: {e.Exception.GetType().Name}: {e.Exception.Message}")}"));
        var calls = string.Join(",", hosts.Select(h => $"{h.Config.LocalEnrollmentId}:start{h.StartCalls}"));
        return $"RuntimeStarted={coordinator.RuntimeStarted}, loop iterations={coordinator.ExecuteLoopIterationsForTests}, " +
               $"hosts=[{calls}], log=[{told}]";
    }

    private void Note(string step) => _steps.Enqueue($"{Stopwatch.GetElapsedTime(_began).TotalMilliseconds:0} ms: {step}");

    /// <summary>
    /// Lets the retry go on and waits for the host after it, as long as before. On 26 Dec 2026 this wait ran out once on main
    /// (job 160621609440) and nothing said why. So a wait that runs out is still a red row, and now it says how far the retry came,
    /// how busy .NET's threads were, and whether the host came later or not at all.
    /// </summary>
    private async Task StartsAfter(DelayHandle retry, Task started)
    {
        Note("the retry is let go");
        retry.Release();
        try
        {
            await started.WaitAsync(TestWatchdog);
        }
        catch (TimeoutException)
        {
            Note($"the wait is over; threads: {ThreadPool.ThreadCount}, work that waits for one: {ThreadPool.PendingWorkItemCount}");
            var later = await Task.WhenAny(started, Task.Delay(TimeSpan.FromSeconds(10))) == started;
            Note(later ? "the host has started now, too late" : "the host has not started in ten more seconds either");
            Assert.Fail($"The host did not start within {TestWatchdog.TotalSeconds:0} s after the retry.{Environment.NewLine}{string.Join(Environment.NewLine, _steps)}");
        }
    }

    private RuntimeCoordinator CreateCoordinator(
        Func<AgentConfig?> load,
        List<FakeHost> hosts,
        FakeActivityGate activity,
        Func<AgentConfig, bool, EnrollmentBoundaryResult> commit,
        Func<TimeSpan, CancellationToken, Task> delay,
        TimeSpan? cleanupStopTimeout = null,
        ILogger<RuntimeCoordinator>? logger = null,
        Action<FakeHost>? hostFactoryHook = null)
    {
        var transport = AgentConfig.CreateUnpairedTransport(allowEnvironmentOverrides: false);
        return new RuntimeCoordinator(
            transport,
            _store,
            new FakeSink(),
            new DesktopCapabilitiesStore(),
            () =>
            {
                Note("a round reads the pairing");
                return load();
            },
            config =>
            {
                Note($"a host for {config.LocalEnrollmentId} is made");
                var host = new FakeHost(config);
                hostFactoryHook?.Invoke(host);
                hosts.Add(host);
                return host;
            },
            activity,
            (config, carry) =>
            {
                var result = commit(config, carry);
                Note($"the store answers {result.Kind} for {config.LocalEnrollmentId}");
                return result;
            },
            delay,
            cleanupStopTimeout,
            logger);
    }

    private static AgentConfig Config(string enrollmentId, string deviceId) => new()
    {
        DeviceJwt = $"jwt-{deviceId}",
        DeviceId = deviceId,
        ChildId = "child-a",
        LocalEnrollmentId = enrollmentId,
    };

    private sealed class DeterministicDelayController
    {
        private readonly Func<TimeSpan, bool>? _completeImmediatelyFor;
        private readonly object _gate = new();
        private readonly List<TimeSpan> _recorded = [];
        private readonly Queue<DelayHandle> _pending = new();
        private readonly Queue<TaskCompletionSource<DelayHandle>> _waiters = new();

        public DeterministicDelayController(Func<TimeSpan, bool>? completeImmediatelyFor = null)
        {
            _completeImmediatelyFor = completeImmediatelyFor;
        }

        public IReadOnlyList<TimeSpan> RecordedDelays
        {
            get { lock (_gate) return _recorded.ToArray(); }
        }

        public Task DelayAsync(TimeSpan delay, CancellationToken ct)
        {
            lock (_gate) _recorded.Add(delay);
            if (_completeImmediatelyFor?.Invoke(delay) == true)
            {
                return ct.IsCancellationRequested ? Task.FromCanceled(ct) : Task.CompletedTask;
            }

            var handle = new DelayHandle(delay, ct);
            TaskCompletionSource<DelayHandle>? waiter = null;
            lock (_gate)
            {
                if (_waiters.Count > 0) waiter = _waiters.Dequeue();
                else _pending.Enqueue(handle);
            }
            waiter?.TrySetResult(handle);
            return handle.Task;
        }

        public Task<DelayHandle> WaitForNextDelayAsync(TimeSpan timeout)
        {
            TaskCompletionSource<DelayHandle> waiter;
            lock (_gate)
            {
                if (_pending.Count > 0) return Task.FromResult(_pending.Dequeue());
                waiter = new TaskCompletionSource<DelayHandle>(TaskCreationOptions.RunContinuationsAsynchronously);
                _waiters.Enqueue(waiter);
            }
            return waiter.Task.WaitAsync(timeout);
        }
    }

    private sealed class DelayHandle
    {
        private readonly TaskCompletionSource _tcs = new(TaskCreationOptions.RunContinuationsAsynchronously);
        private readonly CancellationTokenRegistration _registration;

        public DelayHandle(TimeSpan delay, CancellationToken ct)
        {
            Delay = delay;
            _registration = ct.Register(() =>
            {
                WasCancelled = true;
                _tcs.TrySetCanceled(ct);
            });
        }

        public TimeSpan Delay { get; }
        public bool WasCancelled { get; private set; }
        public Task Task => _tcs.Task;

        public void Release()
        {
            _registration.Dispose();
            _tcs.TrySetResult();
        }
    }

    private sealed class RecordingLogger<T> : ILogger<T>
    {
        private readonly object _gate = new();
        private readonly List<(LogLevel Level, string Message, Exception? Exception)> _entries = [];

        public IReadOnlyList<(LogLevel Level, string Message, Exception? Exception)> Entries
        {
            get { lock (_gate) return _entries.ToArray(); }
        }

        public IDisposable? BeginScope<TState>(TState state) where TState : notnull => null;
        public bool IsEnabled(LogLevel logLevel) => true;

        public void Log<TState>(LogLevel logLevel, EventId eventId, TState state, Exception? exception,
            Func<TState, Exception?, string> formatter)
        {
            lock (_gate) _entries.Add((logLevel, formatter(state, exception), exception));
        }
    }

    private sealed class FakeSink : ITrayCommandSink
    {
        public Task SendAsync(TrayMessage message, CancellationToken cancellationToken = default) => Task.CompletedTask;
    }

    /// <summary>Keeps what the coordinator logged, so a watchdog timeout can say fault, backoff or not scheduled.</summary>
    private sealed class RecordingLogger : ILogger<RuntimeCoordinator>
    {
        private readonly object _gate = new();
        private readonly List<(LogLevel Level, string Message, Exception? Exception)> _entries = new();

        public IReadOnlyList<(LogLevel Level, string Message, Exception? Exception)> Entries
        {
            get { lock (_gate) return _entries.ToArray(); }
        }

        public IDisposable BeginScope<TState>(TState state) where TState : notnull => NullScope.Instance;

        public bool IsEnabled(LogLevel logLevel) => true;

        public void Log<TState>(LogLevel logLevel, EventId eventId, TState state, Exception? exception,
            Func<TState, Exception?, string> formatter)
        {
            lock (_gate) _entries.Add((logLevel, formatter(state, exception), exception));
        }

        private sealed class NullScope : IDisposable
        {
            public static readonly NullScope Instance = new();
            public void Dispose() { }
        }
    }

    private sealed class FakeActivityGate : IEnrollmentActivityGate
    {
        private readonly object _gate = new();
        private TaskCompletionSource _resumed = new(TaskCreationOptions.RunContinuationsAsynchronously);
        public bool EnrollmentSamplingPaused { get; private set; }
        public Action? OnResume { get; set; }

        public void PauseEnrollmentSampling()
        {
            lock (_gate)
            {
                EnrollmentSamplingPaused = true;
                if (_resumed.Task.IsCompleted)
                {
                    _resumed = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
                }
            }
        }

        public bool ResetEnrollmentCarry() => false;

        public void ResumeEnrollmentSampling()
        {
            OnResume?.Invoke();
            lock (_gate)
            {
                EnrollmentSamplingPaused = false;
                _resumed.TrySetResult();
            }
        }

        public Task WaitForResumeAsync(TimeSpan timeout)
        {
            Task wait;
            lock (_gate)
            {
                wait = EnrollmentSamplingPaused ? _resumed.Task : Task.CompletedTask;
            }
            return wait.WaitAsync(timeout);
        }
    }

    /// <summary>
    /// Waits as long as every other wait here. When it ends without a result, the failure says how far the work had come and
    /// how quickly this process ran an empty piece of work at that moment, so a slow test process isn't taken for a fault.
    /// </summary>
    private static async Task InTime(Task what, Func<string> state)
    {
        try
        {
            await what.WaitAsync(TestWatchdog);
        }
        catch (TimeoutException)
        {
            var then = state();
            var (threads, waiting) = (ThreadPool.ThreadCount, ThreadPool.PendingWorkItemCount);
            var watch = System.Diagnostics.Stopwatch.StartNew();
            await Task.Run(() => { });
            throw new TimeoutException($"Not within {TestWatchdog.TotalSeconds} s. {then}. Pool: {threads} threads, {waiting} waiting, "
                + $"an empty Task.Run took {watch.ElapsedMilliseconds} ms. Now: {state()}");
        }
    }

    private sealed class FakeHost(AgentConfig config) : IHost
    {
        private readonly TaskCompletionSource _disposedSignal = new(TaskCreationOptions.RunContinuationsAsynchronously);
        private int _disposeCalls;

        public AgentConfig Config { get; } = config;
        public int StartCalls { get; private set; }
        public int StopCalls { get; private set; }
        public int DisposeCalls => Volatile.Read(ref _disposeCalls);
        public bool Disposed => DisposeCalls > 0;
        public bool LastStartTokenCancelled { get; private set; }
        public Exception? StartException { get; set; }
        public Func<CancellationToken, Task>? StartTaskOverride { get; set; }
        public Func<CancellationToken, Task>? StopTaskOverride { get; set; }
        public Exception? DisposeException { get; set; }
        public Action? OnDispose { get; set; }
        public Action? OnStartSucceeded { get; set; }
        public IServiceProvider Services => throw new NotSupportedException();

        public Task WaitForDisposeAsync(TimeSpan timeout) => _disposedSignal.Task.WaitAsync(timeout);

        public Task StartAsync(CancellationToken cancellationToken = default)
        {
            StartCalls++;
            LastStartTokenCancelled = cancellationToken.IsCancellationRequested;
            if (StartTaskOverride is not null) return StartTaskOverride(cancellationToken);
            if (StartException is not null) throw StartException;
            OnStartSucceeded?.Invoke();
            return Task.CompletedTask;
        }

        public Task StopAsync(CancellationToken cancellationToken = default)
        {
            StopCalls++;
            return StopTaskOverride is not null ? StopTaskOverride(cancellationToken) : Task.CompletedTask;
        }

        public void Dispose()
        {
            Interlocked.Increment(ref _disposeCalls);
            OnDispose?.Invoke();
            _disposedSignal.TrySetResult();
            if (DisposeException is not null) throw DisposeException;
        }
    }

    public void Dispose()
    {
        _store.Dispose();
        try { Directory.Delete(_dir, recursive: true); } catch (Exception) { }
    }
}
