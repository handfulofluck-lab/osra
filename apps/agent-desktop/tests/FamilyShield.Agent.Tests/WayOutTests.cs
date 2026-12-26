using System.Text;
using FamilyShield.Agent.Services.WebFilter;
using OSRA.Service;
using OSRA.WayOut;
using Xunit;

namespace FamilyShield.Agent.Tests;

/// <summary>#624: the removal's own steps. The same source files lie in the installer (installer/WayOut).</summary>
public sealed class WayOutTests
{
    private const string Folder = @"C:\Program Files\OSRA";
    private const string Program = @"C:\Program Files\OSRA\OSRA.Service.exe";

    private sealed class FakeService : IWindowsServiceEntry
    {
        public ServiceEntry? Entry = new() { Command = $"\"{Program}\"", Account = "LocalSystem" };
        public bool Here = true, Safe, IsStopped;
        public ServiceStart StartGives = ServiceStart.Started;
        public Func<TimeSpan, bool> AnswersAt = _ => true;
        public TimeSpan Now;
        public int Starts, SwitchedOn, Asked;

        public ServiceEntry? Read() => Entry;
        public bool FileExists(string path) => Here && path == Program;
        public bool SafeMode() => Safe;
        public bool Stopped() => IsStopped;
        public void SwitchOn() { SwitchedOn++; Entry!.SwitchedOff = false; }
        public ServiceStart Start()
        {
            Starts++;
            // Windows doesn't start a service that is switched off.
            if (Entry!.SwitchedOff) return ServiceStart.TryAgain;
            if (StartGives == ServiceStart.Started) IsStopped = false;
            return StartGives;
        }
        public bool Answers(string program) { Asked++; return program == Program && AnswersAt(Now); }

        public CanRun Ask(List<string>? log = null) => ServiceCheck.Ask(Folder, this, () => Now, time => Now += time, line => log?.Add(line));
    }

    [Fact]
    public void AServiceThatRunsAndAnswersCanRun()
    {
        var service = new FakeService();
        Assert.Equal(CanRun.Yes, service.Ask());
        Assert.Equal(0, service.Starts);
    }

    // Mutant: count "stopped" or "switched off" as "can't run". Then stopping the service would skip the later question for the PIN.
    [Theory]
    [InlineData(false)]
    [InlineData(true)]
    public void AServiceThatSomebodyStoppedOrSwitchedOffIsStarted(bool off)
    {
        var service = new FakeService { IsStopped = true };
        service.Entry!.SwitchedOff = off;
        Assert.Equal(CanRun.Yes, service.Ask());
        Assert.Equal(off ? 1 : 0, service.SwitchedOn);
        Assert.Equal(1, service.Starts);
    }

    // Mutants: give up at the first silence; wait for ever.
    [Fact]
    public void TheAnswerMayTakeSixtySecondsAndNotLonger()
    {
        Assert.Equal(CanRun.Yes, new FakeService { AnswersAt = now => now >= TimeSpan.FromSeconds(59) }.Ask());
        var silent = new FakeService { AnswersAt = _ => false };
        Assert.Equal(CanRun.No, silent.Ask());
        Assert.Equal(TimeSpan.FromSeconds(60), silent.Now);
    }

    // Mutant: wait the full minute for a file that isn't there or isn't a program.
    [Fact]
    public void ABrokenProgramCannotRun()
    {
        var gone = new FakeService { Here = false, IsStopped = true };
        Assert.Equal(CanRun.No, gone.Ask());
        Assert.Equal(0, gone.Starts);
        var damaged = new FakeService { IsStopped = true, StartGives = ServiceStart.CannotStart };
        Assert.Equal(CanRun.No, damaged.Ask());
        Assert.Equal(TimeSpan.Zero, damaged.Now);
        Assert.Equal(CanRun.No, new FakeService { Entry = null }.Ask());
    }

    // Mutants: start or switch on what the entry names, whatever it is; ask it on the pipe.
    [Theory]
    [InlineData(@"C:\Users\Public\OSRA.Service.exe", "LocalSystem")]
    [InlineData(@"C:\Program Files\OSRA\..\Other\OSRA.Service.exe", "LocalSystem")]
    [InlineData("\"C:\\Program Files\\OSRA\\OSRA.Service.exe\" --another-word", "LocalSystem")]
    [InlineData("C:\\Windows\\System32\\cmd.exe /c \"C:\\Program Files\\OSRA\\OSRA.Service.exe\"", "LocalSystem")]
    [InlineData("\"C:\\Program Files\\OSRA\\OSRA.Service.exe\"", @".\child")]
    [InlineData("", "")]
    public void AnEntryThatNamesAnotherProgramOrAccountIsNotTouched(string command, string account)
    {
        var service = new FakeService { IsStopped = true, Entry = new ServiceEntry { Command = command, Account = account, SwitchedOff = true } };
        Assert.Equal(CanRun.No, service.Ask());
        Assert.Equal((0, 0, 0), (service.Starts, service.SwitchedOn, service.Asked));
    }

    // Mutant: "can't run" in Windows' safe mode, where no service starts. Then that mode would skip the later question for the PIN.
    [Fact]
    public void SafeModeAloneIsNotCannotRun()
    {
        var log = new List<string>();
        var service = new FakeService { Safe = true, IsStopped = true };
        Assert.Equal(CanRun.NotKnownInSafeMode, service.Ask(log));
        Assert.Equal(0, service.Starts);
        Assert.Contains(log, line => line.Contains("Start Windows normally first"));
    }

    // Mutants: forget a rule that OSRA sets; name one that isn't OSRA's.
    [Fact]
    public void TheStepTakesExactlyTheRulesThatOsraLeavesInWindows()
    {
        Assert.Equal(
            WfpFirewall.LastingRules.Order(),
            OurFirewallRules.Rules.Select(end => new Guid(OurFirewallRules.Mark + end)).Order());
        Assert.Equal(WfpFirewall.HoldLayer, new Guid(OurFirewallRules.Mark + OurFirewallRules.SubLayer));
        Assert.Equal(WfpFirewall.HoldProvider, new Guid(OurFirewallRules.Mark + OurFirewallRules.Provider));
    }

    // Mutants: another word on one of the two sides; hang up before the other side has read it.
    [Fact]
    public async Task TheServiceAnswersWhatTheRemovalExpects()
    {
        Assert.Equal(WindowsServiceEntry.Answer, RemovalPipe.Answer);
        Assert.Equal(WindowsServiceEntry.PipeValue, RemovalPipe.PipeValue);
        var name = $"OSRA.Test.{Guid.NewGuid():N}";
        await using var server = new System.IO.Pipes.NamedPipeServerStream(name, System.IO.Pipes.PipeDirection.InOut, 1,
            System.IO.Pipes.PipeTransmissionMode.Byte, System.IO.Pipes.PipeOptions.Asynchronous);
        await using var client = new System.IO.Pipes.NamedPipeClientStream(".", name, System.IO.Pipes.PipeDirection.InOut, System.IO.Pipes.PipeOptions.Asynchronous);
        var waiting = server.WaitForConnectionAsync();
        await client.ConnectAsync(5000);
        await waiting;
        using var limit = new CancellationTokenSource(TimeSpan.FromSeconds(10));
        var answer = RemovalPipe.AnswerAsync(server, limit.Token);
        var got = new byte[RemovalPipe.Answer.Length];
        await client.ReadExactlyAsync(got, limit.Token);
        Assert.Equal(RemovalPipe.Answer, Encoding.ASCII.GetString(got));
        Assert.False(answer.IsCompleted);
        client.Dispose();
        await answer;
    }
}
