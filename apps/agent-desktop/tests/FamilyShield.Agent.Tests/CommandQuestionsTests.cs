using System.Net;
using System.Net.Http.Headers;
using FamilyShield.Agent.Services;
using Microsoft.Extensions.Logging.Abstractions;
using Xunit;

namespace FamilyShield.Agent.Tests;

internal static class SyncRounds
{
    /// <summary>The rules and then the commands, one after the other.</summary>
    public static async Task Round(this RuleSyncService sync)
    {
        await sync.Tick(CancellationToken.None);
        await sync.AskOnce(CancellationToken.None);
    }
}

/// <summary>#2354: when the computer asks for commands, and how often.</summary>
public sealed class CommandQuestionsTests
{
    private static readonly TimeSpan Limit = TimeSpan.FromSeconds(20);

    /// <summary>A clock that only the test moves. The server's side is a list of answers, or a question that stays open.</summary>
    private sealed class World
    {
        private readonly object _gate = new();
        private readonly List<(TimeSpan Due, TaskCompletionSource Done)> _waiting = [];
        private TimeSpan _now;
        public readonly List<double> AskedAt = [];
        public readonly List<string> Ran = [];
        public int Open, MostOpen;
        public Func<int, CancellationToken, Task<CommandAnswer>> Server = (_, _) => Task.FromResult(Empty(false));
        public readonly CommandQuestions Questions;
        public Exception? Trouble;
        public Func<Func<TimeSpan, CancellationToken, Task>, CancellationToken, Task> Before = (_, _) => Task.CompletedTask;

        public World() => Questions = new CommandQuestions(Ask, (answer, _) =>
        {
            foreach (var command in answer.Read.Value ?? []) Ran.Add(command.Type!);
            return Trouble is null ? Task.CompletedTask : Task.FromException(Trouble);
        }, NullLogger.Instance, ct => Before(Wait, ct))
        { Clock = () => { lock (_gate) return _now; }, Wait = Wait, Shift = () => TimeSpan.FromSeconds(1) };

        private async Task<CommandAnswer> Ask(CancellationToken ct)
        {
            int number;
            lock (_gate)
            {
                AskedAt.Add(_now.TotalSeconds);
                number = AskedAt.Count;
                MostOpen = Math.Max(MostOpen, ++Open);
            }
            try { return await Server(number, ct); }
            finally { lock (_gate) Open--; }
        }

        private Task Wait(TimeSpan time, CancellationToken ct)
        {
            var done = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
            lock (_gate) _waiting.Add((_now + time, done));
            ct.Register(() => done.TrySetCanceled(ct));
            return done.Task;
        }

        /// <summary>One second after the other, with a moment for everything that is due.</summary>
        public async Task Pass(int seconds)
        {
            for (var i = 0; i < seconds; i++)
            {
                await Settle();
                TaskCompletionSource[] due;
                lock (_gate)
                {
                    _now += TimeSpan.FromSeconds(1);
                    due = [.. _waiting.Where(w => w.Due <= _now).Select(w => w.Done)];
                    _waiting.RemoveAll(w => w.Due <= _now);
                }
                foreach (var one in due) one.TrySetResult();
            }
            await Settle();
        }

        public static async Task Settle()
        {
            for (var i = 0; i < 5; i++) await Task.Delay(1);
        }
    }

    private static CommandAnswer Empty(bool again, int? after = null) =>
        new(new([], null), again, after is { } seconds ? TimeSpan.FromSeconds(seconds) : null);
    private static CommandAnswer With(string type, bool again) => new(new([new DeviceCommandDto { Id = "one", Type = type }], null), again);
    private static readonly CommandAnswer Nothing = new(new(null, null));
    private static async Task<CommandAnswer> Never(CancellationToken ct)
    {
        try { await Task.Delay(Timeout.Infinite, ct); } catch (OperationCanceledException) { }
        return Nothing; // as ApiClient does it
    }

    private static async Task In(World world, Func<Task> test)
    {
        using var stop = new CancellationTokenSource();
        var running = world.Questions.Run(stop.Token);
        await test();
        stop.Cancel();
        await running.WaitAsync(Limit);
        Assert.Equal(1, world.MostOpen);
    }

    // Mutants: ask at once however the server answers; ask an older server less often than today.
    [Fact]
    public async Task AServerThatDoesNotWaitIsAskedOnceAMinute()
    {
        var world = new World();
        await In(world, async () =>
        {
            await world.Pass(200);
            Assert.Equal([10, 71, 132, 193], world.AskedAt);
        });
    }

    // Mutants: no question when what comes before it fails; count its seconds as part of the question, which is then dropped
    // while the server's answer may still be on its way.
    [Fact]
    public async Task WhatComesBeforeTheQuestionNeitherStopsNorShortensIt()
    {
        var failing = new World { Before = (_, _) => Task.FromException(new InvalidOperationException("made up")) };
        await In(failing, async () =>
        {
            await failing.Pass(11);
            Assert.Equal([10], failing.AskedAt);
        });

        var world = new World { Before = (wait, ct) => wait(TimeSpan.FromSeconds(8), ct), Server = (_, ct) => Never(ct) };
        await In(world, async () =>
        {
            await world.Pass(19);
            Assert.Equal([18], world.AskedAt);
            world.Questions.ConnectionChanged();
            await world.Pass(3);
            Assert.Equal(1, world.Open);
            await world.Pass(2);
            Assert.Equal(0, world.Open);
        });
    }

    // The waiting question ends empty, the next one brings the Lock. Mutants: wait a minute after "again"; two questions at a time.
    [Fact]
    public async Task ALockThatComesDuringTheWaitRunsAtOnce()
    {
        var signal = new TaskCompletionSource();
        var world = new World();
        world.Server = async (number, ct) =>
        {
            if (number == 2) return With("lock", again: true);
            if (number > 2) return await Never(ct);
            await signal.Task;
            return Empty(true);
        };
        await In(world, async () =>
        {
            await world.Pass(30);
            Assert.Empty(world.Ran);
            signal.SetResult();
            await world.Pass(1);
            Assert.Equal(["lock"], world.Ran);
            Assert.Equal([10, 30, 30], world.AskedAt);
        });
    }

    // Mutants: a faulty server that always says "again" gets thousands of questions; its "after" counts beyond the limit too.
    [Theory]
    [InlineData(null)]
    [InlineData(0)]
    public async Task AServerThatAlwaysSaysAgainIsNotAskedWithoutEnd(int? after)
    {
        var world = new World { Server = (_, _) => Task.FromResult(Empty(true, after)) };
        await In(world, async () =>
        {
            await world.Pass(60);
            Assert.Equal(CommandQuestions.MostInAMinute, world.AskedAt.Count);
        });
    }

    // Mutants: wait for ever; start another whole minute after the minute that a dead connection has cost.
    [Fact]
    public async Task ADeadConnectionCostsAMinuteAndNotTwo()
    {
        var world = new World { Server = (_, ct) => Never(ct) };
        await In(world, async () =>
        {
            await world.Pass(135);
            Assert.Equal([10, 71, 132], world.AskedAt);
        });
    }

    // Mutants: take a value from the server as it is; ask at once after an error.
    [Theory]
    [InlineData(600, 71)]
    [InlineData(30, 41)]
    [InlineData(0, 21)]
    public async Task TheServerMayChooseTheNextQuestionWithinLimits(int after, int next)
    {
        var world = new World { Server = (_, _) => Task.FromResult(Empty(false, after)) };
        await In(world, async () =>
        {
            await world.Pass(75);
            Assert.Equal([10, next], world.AskedAt.Take(2));
        });
    }

    // Mutants: keep the old question open after a sleep or another network; ask once for each of many changes.
    [Fact]
    public async Task AfterAChangeOfTheNetworkItAsksAnew()
    {
        var world = new World { Server = (_, ct) => Never(ct) };
        await In(world, async () =>
        {
            await world.Pass(30);
            for (var i = 0; i < 5; i++) world.Questions.ConnectionChanged();
            await world.Pass(10);
            Assert.Equal(2, world.AskedAt.Count);
            Assert.InRange(world.AskedAt[1], 32, 33);
        });
    }

    // A question that has just begun can carry a command that the server counts as handed over. Mutant: drop it at once.
    [Fact]
    public async Task AChangeDoesNotDropAQuestionThatMayCarryACommand()
    {
        var world = new World();
        world.Server = async (number, ct) =>
        {
            if (number > 1) return await Never(ct);
            while (world.Questions.Clock() < TimeSpan.FromSeconds(13)) await Task.Delay(1, CancellationToken.None);
            return ct.IsCancellationRequested ? Nothing : With("unlock", again: true);
        };
        await In(world, async () =>
        {
            await world.Pass(11);
            world.Questions.ConnectionChanged();
            await world.Pass(6);
            Assert.Equal(["unlock"], world.Ran);
        });
    }

    // Mutant: one command that fails ends the loop, or is followed by the next question at once.
    [Fact]
    public async Task ACommandThatFailsDoesNotEndTheQuestions()
    {
        var world = new World { Server = (_, _) => Task.FromResult(With("lock", again: true)), Trouble = new InvalidOperationException("no") };
        await In(world, async () =>
        {
            await world.Pass(75);
            Assert.Equal([10, 71], world.AskedAt);
        });
    }

    // Mutants: leave out the word; read the headers of an answer that isn't a 200.
    [Theory]
    [InlineData(200, "again", true)]
    [InlineData(200, "off", false)]
    [InlineData(200, null, false)]
    [InlineData(428, "again", false)]
    [InlineData(503, "again", false)]
    public async Task TheRequestMayWaitAndOnlyAGoodAnswerSaysAgain(int status, string? word, bool again)
    {
        var server = new Server((HttpStatusCode)status, word);
        var api = new ApiClient(new HttpClient(server) { BaseAddress = new Uri("https://unit.test") }, new AgentConfig { DeviceId = "device-1" });
        var answer = await api.GetCommands("device-1");
        Assert.Equal("/v1/devices/device-1/commands?ack=bonus_time&release=1&wait=1", server.Asked);
        Assert.Equal(again, answer.Again);
        Assert.Equal(status == 200 ? TimeSpan.FromSeconds(45) : null, answer.After);
    }

    private sealed class Server(HttpStatusCode status, string? word) : HttpMessageHandler
    {
        public string? Asked;

        protected override Task<HttpResponseMessage> SendAsync(HttpRequestMessage request, CancellationToken cancellationToken)
        {
            Asked = request.RequestUri!.PathAndQuery;
            var response = new HttpResponseMessage(status) { Content = new StringContent("[]", new MediaTypeHeaderValue("application/json")) };
            response.Headers.Add("X-Poll-After", "45");
            if (word is not null) response.Headers.Add("X-Command-Wait", word);
            return Task.FromResult(response);
        }
    }
}
