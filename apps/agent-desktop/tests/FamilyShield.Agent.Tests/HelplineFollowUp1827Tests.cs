using FamilyShield.Agent.Services;
using Xunit;

namespace FamilyShield.Agent.Tests;

/// <summary>
/// #1827: Regression tests for Windows helpline alert post-success dedupe tracking.
///
/// Mutants:
/// - Mark `_sentByDay` before `postAsync` completes → `FailedPostDoesNotConsumeDayFlagAndRetriesOnNextVisit` fails.
/// - Omit `finally { _inFlight.TryRemove }` → `ThrowingPostReleasesInFlightAndRetries` fails.
/// - Revert `WebFilterProxy.RaiseHelplineAlert` to pre-POST `_sentHelplinesByDay.TryAdd` → wiring test fails.
/// </summary>
public sealed class HelplineFollowUp1827Tests
{
    [Fact]
    public async Task FailedPostDoesNotConsumeDayFlagAndRetriesOnNextVisit()
    {
        var tracker = new HelplineAlertTracker();
        var day = new DateTime(2026, 12, 13, 10, 0, 0, DateTimeKind.Utc);
        var calls = 0;

        // First attempt fails (returns false) -> must NOT mark the day as sent.
        var first = await tracker.TrySendOnceAsync("childline_uk", day, _ =>
        {
            calls++;
            return Task.FromResult(false);
        });
        Assert.False(first);
        Assert.Equal(1, calls);

        // Second attempt on the same UTC day retries and succeeds -> marks day as sent.
        var second = await tracker.TrySendOnceAsync("childline_uk", day.AddMinutes(5), key =>
        {
            calls++;
            Assert.Equal("helpline:childline_uk:2026-12-13", key);
            return Task.FromResult(true);
        });
        Assert.True(second);
        Assert.Equal(2, calls);

        // Third attempt on the same UTC day is deduped -> no additional POST.
        var third = await tracker.TrySendOnceAsync("childline_uk", day.AddHours(2), _ =>
        {
            calls++;
            return Task.FromResult(true);
        });
        Assert.False(third);
        Assert.Equal(2, calls);

        // Next UTC day sends again.
        var nextDay = await tracker.TrySendOnceAsync("childline_uk", day.AddDays(1), key =>
        {
            calls++;
            Assert.Equal("helpline:childline_uk:2026-12-14", key);
            return Task.FromResult(true);
        });
        Assert.True(nextDay);
        Assert.Equal(3, calls);
    }

    [Fact]
    public async Task ThrowingPostReleasesInFlightAndRetries()
    {
        var tracker = new HelplineAlertTracker();
        var day = new DateTime(2026, 12, 13, 11, 0, 0, DateTimeKind.Utc);
        var calls = 0;

        var first = await tracker.TrySendOnceAsync("988lifeline", day, _ =>
        {
            calls++;
            throw new HttpRequestException("transient timeout");
        });
        Assert.False(first);
        Assert.Equal(1, calls);

        var second = await tracker.TrySendOnceAsync("988lifeline", day.AddMinutes(1), _ =>
        {
            calls++;
            return Task.FromResult(true);
        });
        Assert.True(second);
        Assert.Equal(2, calls);
    }

    [Fact]
    public async Task ConcurrentRequestsForSameServiceCoalesceWhileInFlight()
    {
        var tracker = new HelplineAlertTracker();
        var day = new DateTime(2026, 12, 13, 12, 0, 0, DateTimeKind.Utc);
        var gate = new TaskCompletionSource<bool>(TaskCreationOptions.RunContinuationsAsynchronously);
        var calls = 0;

        var firstTask = tracker.TrySendOnceAsync("988lifeline", day, async _ =>
        {
            Interlocked.Increment(ref calls);
            return await gate.Task;
        });
        var secondResult = await tracker.TrySendOnceAsync("988lifeline", day, _ =>
        {
            Interlocked.Increment(ref calls);
            return Task.FromResult(true);
        });

        Assert.False(secondResult);
        gate.SetResult(true);
        Assert.True(await firstTask);
        Assert.Equal(1, calls);
    }

    [Fact]
    public async Task CompletionInterleavingAcrossConcurrentCallersNeverDoublePosts()
    {
        // #1827 / Codex 7666757082: hammer the exact completion boundary where caller A succeeds
        // and transitions in-flight -> sent while concurrent callers race TrySendOnceAsync for
        // the same service+day. With a single atomic state map, exactly one POST fires per key.
        var tracker = new HelplineAlertTracker();
        var day = new DateTime(2026, 12, 13, 13, 0, 0, DateTimeKind.Utc);

        for (var round = 0; round < 50; round++)
        {
            var serviceId = $"childline_round_{round}";
            var release = new TaskCompletionSource<bool>(TaskCreationOptions.RunContinuationsAsynchronously);
            var entered = new TaskCompletionSource<bool>(TaskCreationOptions.RunContinuationsAsynchronously);
            var calls = 0;

            var first = Task.Run(() => tracker.TrySendOnceAsync(serviceId, day, async _ =>
            {
                Interlocked.Increment(ref calls);
                entered.TrySetResult(true);
                return await release.Task;
            }));
            await entered.Task;

            var startBarrier = new ManualResetEventSlim(false);
            var racers = Enumerable.Range(0, 8).Select(_ => Task.Run(async () =>
            {
                startBarrier.Wait();
                return await tracker.TrySendOnceAsync(serviceId, day, _ =>
                {
                    Interlocked.Increment(ref calls);
                    return Task.FromResult(true);
                });
            })).ToArray();

            startBarrier.Set();
            release.SetResult(true);

            var firstResult = await first;
            var racerResults = await Task.WhenAll(racers);
            Assert.True(firstResult);
            Assert.All(racerResults, r => Assert.False(r));
            Assert.Equal(1, calls);
        }
    }

    [Fact]
    public void WebFilterProxyWiresRaiseHelplineAlertThroughHelplineAlertTracker()
    {
        var dir = new DirectoryInfo(AppContext.BaseDirectory);
        string? source = null;
        while (dir is not null)
        {
            var candidate = Path.Combine(dir.FullName, "Services", "WebFilterProxy.cs");
            if (File.Exists(candidate))
            {
                source = File.ReadAllText(candidate);
                break;
            }
            dir = dir.Parent;
        }
        Assert.NotNull(source);
        Assert.Contains("_helplineTracker.TrySendOnceAsync(", source, StringComparison.Ordinal);
        Assert.DoesNotContain("_sentHelplinesByDay", source, StringComparison.Ordinal);
    }
}
