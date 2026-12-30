namespace FamilyShield.Agent.Services;

/// <summary>
/// One answer to "is there a command for this computer?". <paramref name="Again"/>: the server waited and wants to be asked
/// once more at once. <paramref name="After"/>: when it wants the next question otherwise.
/// </summary>
public sealed record CommandAnswer(DeviceRead<List<DeviceCommandDto>> Read, bool Again = false, TimeSpan? After = null);

/// <summary>
/// #2354: asks the server for commands, one question at a time, apart from the round for the rules. The question may wait at
/// the server until a parent taps something, so a Lock arrives within seconds. A server that doesn't let it wait is asked
/// once a minute, as before.
/// </summary>
internal sealed class CommandQuestions(Func<CancellationToken, Task<CommandAnswer>> ask, Func<CommandAnswer, CancellationToken, Task> run, ILogger log,
    Func<CancellationToken, Task>? before = null)
{
    /// <summary>The server answers within 50 seconds. After this the connection has died without a word.</summary>
    internal static readonly TimeSpan GiveUp = TimeSpan.FromSeconds(60);
    internal static readonly TimeSpan Usual = TimeSpan.FromSeconds(60);
    private static readonly TimeSpan Soonest = TimeSpan.FromSeconds(10);
    /// <summary>At the start of Windows the tray program needs a moment, and it is what rings and shows the page.</summary>
    internal static readonly TimeSpan BeforeTheFirst = TimeSpan.FromSeconds(10);
    /// <summary>Older than this, a question waits at the server and carries no command, so it can be dropped without losing one.</summary>
    internal static readonly TimeSpan SafeToDrop = TimeSpan.FromSeconds(5);
    /// <summary>Whatever the server says: from here on once a minute.</summary>
    internal const int MostInAMinute = 20;

    internal Func<TimeSpan> Clock = () => TimeSpan.FromMilliseconds(Environment.TickCount64);
    internal Func<TimeSpan, CancellationToken, Task> Wait = Task.Delay;
    /// <summary>Up to five seconds, so that not all computers come back in the same second.</summary>
    internal Func<TimeSpan> Shift = () => TimeSpan.FromMilliseconds(Random.Shared.Next(5000));

    private readonly SemaphoreSlim _changed = new(0, 1);
    private readonly Queue<TimeSpan> _asked = new();

    /// <summary>The network has changed or the computer was asleep, so the open question may never get its answer.</summary>
    public void ConnectionChanged()
    {
        try
        {
            _changed.Release();
        }
        catch (SemaphoreFullException)
        {
            // It is on its way already.
        }
    }

    public async Task Run(CancellationToken stop)
    {
        try
        {
            await Wait(BeforeTheFirst, stop);
            while (true) await Pause(await Once(stop), stop);
        }
        catch (OperationCanceledException) when (stop.IsCancellationRequested)
        {
            // normal shutdown
        }
    }

    /// <summary>One question and what it brought. Says how long to wait before the next.</summary>
    internal async Task<TimeSpan> Once(CancellationToken stop)
    {
        // Not part of the question's time: SafeToDrop counts from when the server was asked.
        if (before is not null) await Tell(before, stop);
        var began = Clock();
        var answer = await Ask(began, stop);
        stop.ThrowIfCancellationRequested();
        try
        {
            if (answer is not null) await run(answer, stop);
        }
        catch (Exception ex) when (!stop.IsCancellationRequested)
        {
            log.LogError(ex, "A command could not be carried out");
            answer = null;
        }
        while (_asked.TryPeek(out var first) && began - first >= TimeSpan.FromMinutes(1)) _asked.Dequeue();
        _asked.Enqueue(began);
        var mayBeSoon = _asked.Count < MostInAMinute;
        if (answer?.Again == true && mayBeSoon) return TimeSpan.Zero;

        var next = mayBeSoon && answer?.After is { } after ? (after < Soonest ? Soonest : after > Usual ? Usual : after) : Usual;
        // From the start of the question: one that died without a word has already cost its minute.
        var left = next - (Clock() - began);
        return (left > TimeSpan.Zero ? left : TimeSpan.Zero) + Shift();
    }

    /// <summary>What the server has to know first. Whatever happens to it, the question is asked.</summary>
    private async Task Tell(Func<CancellationToken, Task> before, CancellationToken stop)
    {
        try
        {
            await before(stop);
        }
        catch (Exception ex)
        {
            if (!stop.IsCancellationRequested) log.LogWarning("The server could not be told before the question: {Error}", ex.Message);
        }
        stop.ThrowIfCancellationRequested();
    }

    /// <summary>Null when there was no answer.</summary>
    private async Task<CommandAnswer?> Ask(TimeSpan began, CancellationToken stop)
    {
        using var limit = CancellationTokenSource.CreateLinkedTokenSource(stop);
        using var asked = CancellationTokenSource.CreateLinkedTokenSource(stop);
        var question = ask(limit.Token);
        var tooLong = Wait(GiveUp, asked.Token);
        var changed = _changed.WaitAsync(asked.Token);
        CommandAnswer? answer = null;
        try
        {
            var first = await Task.WhenAny(question, tooLong, changed);
            if (first == changed && changed.IsCompletedSuccessfully)
            {
                var left = SafeToDrop - (Clock() - began);
                if (left > TimeSpan.Zero) await Task.WhenAny(question, Wait(left, asked.Token));
            }
            if (!question.IsCompleted) limit.Cancel();
            answer = await question;
        }
        catch (OperationCanceledException)
        {
            // no answer
        }
        catch (Exception ex)
        {
            log.LogWarning("The question for commands failed: {Error}", ex.Message);
        }
        finally
        {
            asked.Cancel();
            await Quietly(tooLong);
            // Without an answer the change still counts: the pause ends early. An answer shows that the connection works.
            if (await Quietly(changed) && answer?.Read is not ({ Value: not null } or { Paused: not null })) ConnectionChanged();
        }
        return answer;
    }

    /// <summary>A change of the network ends it, once the network has had two seconds to come up.</summary>
    private async Task Pause(TimeSpan time, CancellationToken stop)
    {
        if (time <= TimeSpan.Zero) return;
        using var over = CancellationTokenSource.CreateLinkedTokenSource(stop);
        var changed = _changed.WaitAsync(over.Token);
        var done = Wait(time, over.Token);
        await Task.WhenAny(changed, done);
        over.Cancel();
        await Quietly(done);
        if (!await Quietly(changed)) return;
        await Wait(TimeSpan.FromSeconds(2), stop);
        _changed.Wait(0, CancellationToken.None); // several changes in a row are one
    }

    private static async Task<bool> Quietly(Task task)
    {
        await task.ConfigureAwait(ConfigureAwaitOptions.SuppressThrowing);
        return task.IsCompletedSuccessfully;
    }
}
