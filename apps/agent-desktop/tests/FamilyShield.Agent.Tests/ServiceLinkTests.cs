using FamilyShield.Agent.Services;
using Microsoft.Extensions.Hosting;
using Microsoft.Extensions.Logging.Abstractions;
using Xunit;

namespace FamilyShield.Agent.Tests;

/// <summary>#1133: what the tray does with the service's answers, and without them.</summary>
public sealed class ServiceLinkTests
{
    private const string Pin = "4821";

    private static (ServiceLink Link, List<TrayMessage> Sent) Connected()
    {
        var sent = new List<TrayMessage>();
        var link = ServiceLinks.Told(pinSet: true);
        link.Send = message => { sent.Add(message); return true; };
        return (link, sent);
    }

    private static string IdOf(TrayMessage message) => message.Payload!.Value.GetProperty("id").GetString()!;

    // Mutants: take silence, a broken connection or a late yes for a yes.
    [Fact]
    public async Task WithoutAnAnswerNothingOpensAndALateYesIsWorthless()
    {
        var alone = new ServiceLink(pairingFileExists: true);
        Assert.Equal(PinAnswer.NoAnswer, await alone.CheckPinAsync(Pin));

        var (link, sent) = Connected();
        Assert.Equal(PinAnswer.NoAnswer, await link.CheckPinAsync(Pin, TimeSpan.FromMilliseconds(50)));
        var late = IdOf(sent[0]);

        var next = link.CheckPinAsync("9999");
        link.Handle(TrayMessages.PinResult(late, PinAnswer.Right));
        Assert.False(next.IsCompleted);
        link.Handle(TrayMessages.PinResult(IdOf(sent[1]), PinAnswer.Wrong));
        Assert.Equal(PinAnswer.Wrong, await next);

        var broken = link.CheckPinAsync(Pin);
        link.Disconnected();
        Assert.Equal(PinAnswer.NoAnswer, await broken);
    }

    // Mutant: send whatever was typed. The service would close the connection over it.
    [Fact]
    public async Task WhatCannotBeAPinIsWrongWithoutAQuestion()
    {
        var (link, sent) = Connected();
        foreach (var typed in new[] { "", "12", "123456789", "48a1" })
            Assert.Equal(PinAnswer.Wrong, await link.CheckPinAsync(typed));
        Assert.Empty(sent);
    }

    [Fact]
    public async Task APairingWaitsForTheParentAndEndsWhenTheServiceGoesAway()
    {
        var (link, sent) = Connected();
        var waiting = 0;
        var pairing = link.PairAsync("123456", Pin, administrator: false, () => waiting++);
        link.Handle(TrayMessages.PairResult(IdOf(sent[0]), new PairingAnswer(PairingStatus.waiting)));
        Assert.Equal(1, waiting);
        Assert.False(pairing.IsCompleted);
        link.Disconnected();
        Assert.Equal(PairingStatus.no_answer, (await pairing).Status);
        Assert.Contains("isn't answering", PairingDialog.TextFor(await pairing));

        link.Send = _ => false;
        Assert.Equal(PairingStatus.no_answer, (await link.PairAsync("123456", Pin, false, () => { })).Status);
    }

    // Mutants: show the window on a paired computer; never show it when the service is silent; keep running after a cancel.
    [Fact]
    public async Task ThePairingWindowComesOnlyWithoutAPairing()
    {
        Assert.Equal((0, false), await Run(ServiceLinks.Told(pinSet: true, paired: true), result: false));
        Assert.Equal((1, false), await Run(ServiceLinks.Told(pinSet: false, paired: false), result: true));
        Assert.Equal((1, false), await Run(new ServiceLink(pairingFileExists: false), result: true)); // the service says nothing
        // The file is there, but the service cannot use it: the parent pairs again.
        var damaged = new ServiceLink(pairingFileExists: true);
        damaged.Handle(TrayMessages.State(paired: false, pinSet: false));
        Assert.Equal((1, false), await Run(damaged, result: true));
        var before = Environment.ExitCode;
        try
        {
            Assert.Equal((1, true), await Run(ServiceLinks.Told(pinSet: false, paired: false), result: false));
            Assert.Equal(TrayPairing.CancelledExitCode, Environment.ExitCode);
        }
        finally
        {
            Environment.ExitCode = before;
        }
    }

    private static async Task<(int Shown, bool Stopped)> Run(ServiceLink link, bool result)
    {
        var shown = 0;
        var lifetime = new FakeLifetime();
        using var worker = new TrayPairing(link, lifetime, NullLogger<TrayPairing>.Instance)
        {
            WaitForService = TimeSpan.FromMilliseconds(50),
            ShowDialog = _ => { shown++; return Task.FromResult(result ? PairingEnd.PairedElsewhere : PairingEnd.Cancelled); },
            AskForChildAccount = () => throw new InvalidOperationException("Only the window that has paired may ask."),
        };
        await worker.StartAsync(CancellationToken.None);
        await worker.ExecuteTask!.WaitAsync(TimeSpan.FromSeconds(10));
        return (shown, lifetime.Stopped);
    }

    // osra-security#241. Mutants: don't ask; send a choice that nobody made; end the tray after the page.
    [Theory]
    [InlineData("S-1-5-21-1-2-3-1001")]
    [InlineData(null)]
    public async Task TheWindowThatPairsAsksForTheChildsAccount(string? chosen)
    {
        var link = ServiceLinks.Told(pinSet: false, paired: false);
        var sent = new List<TrayMessage>();
        link.Send = message => { sent.Add(message); return true; };
        var lifetime = new FakeLifetime();
        using var worker = new TrayPairing(link, lifetime, NullLogger<TrayPairing>.Instance)
        {
            ShowDialog = _ => Task.FromResult(PairingEnd.PairedHere),
            AskForChildAccount = () => chosen,
        };
        await worker.StartAsync(CancellationToken.None);
        await worker.ExecuteTask!.WaitAsync(TimeSpan.FromSeconds(10));
        Assert.False(lifetime.Stopped);
        if (chosen is null) Assert.Empty(sent);
        else
        {
            var message = Assert.Single(sent);
            Assert.Equal(TrayMessageKind.child_account, message.Kind);
            Assert.Equal(chosen, message.Payload!.Value.GetProperty("sid").GetString());
        }
    }

    // Mutant: report before the service has spoken. The parent would read "unavailable" for five minutes.
    [Fact]
    public async Task TheFirstReportWaitsUntilTheServiceHasSaidWhetherAPinIsSet()
    {
        var link = new ServiceLink(pairingFileExists: true);
        var sink = new RecordingSink();
        using var reporter = new DesktopCapabilitiesReporter(sink, link, NullLogger<DesktopCapabilitiesReporter>.Instance,
            new TrayConnectionState { IsConnected = true }, new TestAccountIdentity(false));
        await reporter.StartAsync(CancellationToken.None);
        await Task.Delay(200);
        Assert.False(sink.First.Task.IsCompleted);

        link.Handle(TrayMessages.State(paired: true, pinSet: true));
        var report = await sink.First.Task.WaitAsync(TimeSpan.FromSeconds(10));
        Assert.Equal("ready", report.Payload!.Value.GetProperty("features").GetProperty("lock_screen").GetString());
        await reporter.StopAsync(CancellationToken.None);
    }

    private sealed class RecordingSink : ITrayCommandSink
    {
        public TaskCompletionSource<TrayMessage> First { get; } = new(TaskCreationOptions.RunContinuationsAsynchronously);
        public Task SendAsync(TrayMessage message, CancellationToken cancellationToken = default)
        {
            First.TrySetResult(message);
            return Task.CompletedTask;
        }
    }

    private sealed class FakeLifetime : IHostApplicationLifetime
    {
        public bool Stopped { get; private set; }
        public CancellationToken ApplicationStarted => CancellationToken.None;
        public CancellationToken ApplicationStopping => CancellationToken.None;
        public CancellationToken ApplicationStopped => CancellationToken.None;
        public void StopApplication() => Stopped = true;
    }
}
