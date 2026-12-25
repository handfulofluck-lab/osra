using System.Globalization;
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
    public async Task PruneOldDaysOnlyDropsStrictlyOlderDatesAndPreservesNewerCompletedDay()
    {
        // #1827 / Codex 7667138035: an older request (Day A) completing after UTC midnight when
        // the map exceeds 256 entries must NEVER prune completed keys from a newer UTC day (Day B).
        // Mutant: pruning any key whose date differs from `utcNow` (instead of strictly older)
        // removes Day B's completed key when Day A finishes, causing the Day B retry to POST twice.
        var tracker = new HelplineAlertTracker();
        var priorDay = new DateTime(2026, 12, 11, 10, 0, 0, DateTimeKind.Utc);
        var dayA = new DateTime(2026, 12, 12, 23, 59, 50, DateTimeKind.Utc);
        var dayB = new DateTime(2026, 12, 13, 0, 0, 10, DateTimeKind.Utc);

        // Seed 254 distinct completed keys on a prior UTC day.
        for (var i = 0; i < 254; i++)
        {
            var ok = await tracker.TrySendOnceAsync($"prior_svc_{i}", priorDay, _ => Task.FromResult(true));
            Assert.True(ok);
        }

        // Hold the last Day A request open (count = 255).
        var dayAEntered = new TaskCompletionSource<bool>(TaskCreationOptions.RunContinuationsAsynchronously);
        var dayARelease = new TaskCompletionSource<bool>(TaskCreationOptions.RunContinuationsAsynchronously);
        var dayATask = tracker.TrySendOnceAsync("day_a_late", dayA, async _ =>
        {
            dayAEntered.TrySetResult(true);
            return await dayARelease.Task;
        });
        await dayAEntered.Task;

        // Complete a key on Day B (count = 256).
        var dayBCompletedCalls = 0;
        var dayBFirst = await tracker.TrySendOnceAsync("day_b_completed", dayB, _ =>
        {
            Interlocked.Increment(ref dayBCompletedCalls);
            return Task.FromResult(true);
        });
        Assert.True(dayBFirst);
        Assert.Equal(1, dayBCompletedCalls);

        // Hold one more Day B request open so total entries = 257 (> 256 pruning threshold).
        var dayBInFlightEntered = new TaskCompletionSource<bool>(TaskCreationOptions.RunContinuationsAsynchronously);
        var dayBInFlightRelease = new TaskCompletionSource<bool>(TaskCreationOptions.RunContinuationsAsynchronously);
        var dayBInFlightTask = tracker.TrySendOnceAsync("day_b_inflight", dayB, async _ =>
        {
            dayBInFlightEntered.TrySetResult(true);
            return await dayBInFlightRelease.Task;
        });
        await dayBInFlightEntered.Task;

        // Release Day A -> triggers PruneOldDays(dayA); must prune priorDay (2026-12-11) only,
        // NOT dayB (2026-12-13) and NOT day_b_inflight.
        dayARelease.SetResult(true);
        Assert.True(await dayATask);

        // Retry the already-completed Day B key -> MUST be deduped (still 1 total POST).
        var dayBRetry = await tracker.TrySendOnceAsync("day_b_completed", dayB.AddMinutes(1), _ =>
        {
            Interlocked.Increment(ref dayBCompletedCalls);
            return Task.FromResult(true);
        });
        Assert.False(dayBRetry);
        Assert.Equal(1, dayBCompletedCalls);

        // Also confirm the in-flight Day B key was not pruned while still open.
        var dayBConcurrent = await tracker.TrySendOnceAsync("day_b_inflight", dayB.AddMinutes(1), _ => Task.FromResult(true));
        Assert.False(dayBConcurrent);

        dayBInFlightRelease.SetResult(true);
        Assert.True(await dayBInFlightTask);
    }

    [Fact]
    public async Task DedupeKeyAndPruningStayInvariantUnderArSaCulture()
    {
        // #1827 / Codex 7667266832: under non-Gregorian Windows locales such as ar-SA (UmAlQuraCalendar),
        // DedupeKey and PruneOldDays must both use InvariantCulture Gregorian yyyy-MM-dd so a same-day key
        // formats as "2026-12-13" (never "1448-...") and is never pruned as older than today.
        var originalCulture = CultureInfo.CurrentCulture;
        var originalUiCulture = CultureInfo.CurrentUICulture;
        try
        {
            var arSa = new CultureInfo("ar-SA");
            CultureInfo.CurrentCulture = arSa;
            CultureInfo.CurrentUICulture = arSa;

            var day = new DateTime(2026, 12, 13, 10, 0, 0, DateTimeKind.Utc);
            Assert.Equal("helpline:childline_uk:2026-12-13", HelplinePolicy.DedupeKey("childline_uk", day));

            var tracker = new HelplineAlertTracker();
            var priorDay = new DateTime(2026, 12, 11, 10, 0, 0, DateTimeKind.Utc);
            for (var i = 0; i < 256; i++)
            {
                Assert.True(await tracker.TrySendOnceAsync($"prior_{i}", priorDay, _ => Task.FromResult(true)));
            }

            var todayCalls = 0;
            Assert.True(await tracker.TrySendOnceAsync("childline_uk", day, key =>
            {
                Assert.Equal("helpline:childline_uk:2026-12-13", key);
                todayCalls++;
                return Task.FromResult(true);
            }));
            // Completing another same-day key triggers PruneOldDays under ar-SA; childline_uk must survive.
            Assert.True(await tracker.TrySendOnceAsync("988lifeline", day, _ => Task.FromResult(true)));
            Assert.False(await tracker.TrySendOnceAsync("childline_uk", day.AddMinutes(5), _ =>
            {
                todayCalls++;
                return Task.FromResult(true);
            }));
            Assert.Equal(1, todayCalls);
        }
        finally
        {
            CultureInfo.CurrentCulture = originalCulture;
            CultureInfo.CurrentUICulture = originalUiCulture;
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

        // The blocked-site alert: the proxy sees a request, not a person opening a page, and its text carries no
        // address. Mutant: putting `Blocked website: {host}` or the url back in the title or body fails here.
        var start = source!.IndexOf("private void RaiseBlockAlert(", StringComparison.Ordinal);
        var end = source.IndexOf("internal void RaiseProxyFailedAlert(", StringComparison.Ordinal);
        Assert.True(start >= 0 && end > start);
        var blockAlert = source[start..end];
        Assert.Contains("Title = \"Blocked site\",", blockAlert, StringComparison.Ordinal);
        Assert.Contains("Body = \"This device tried to connect to a blocked site, and OSRA stopped it. This can happen in the background, even if nobody opened the page.\",", blockAlert, StringComparison.Ordinal);
    }
}
