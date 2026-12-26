using System.Text;
using FamilyShield.Agent.Services;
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

    // Windows shows everybody the names of open pipes. Mutants: open the first one although somebody has that name; allow only one
    // at a time, and with it a moment in which the name is free; let another account add one.
    [Fact]
    public async Task NobodyElseCanTakeThePlaceOfThePipe()
    {
        var name = $"OSRA.Test.{Guid.NewGuid():N}";
        using var me = System.Security.Principal.WindowsIdentity.GetCurrent();
        await using var taken = RemovalPipe.Open(name, first: true, me.User);
        await using var next = RemovalPipe.Open(name, first: false, me.User);
        Assert.ThrowsAny<Exception>(() => RemovalPipe.Open(name, first: true, me.User));

        var other = $"OSRA.Test.{Guid.NewGuid():N}";
        await using var systems = RemovalPipe.Open(other, first: true); // for the system alone, and this test isn't the system
        Assert.ThrowsAny<UnauthorizedAccessException>(() => RemovalPipe.Open(other, first: false, me.User));
        Assert.DoesNotContain(";;;BU)", RemovalPipe.OnlyAdministrators);
        Assert.StartsWith("D:P(", RemovalPipe.OnlyAdministrators);
    }

    // Mutants: leave a list because the record is gone; change the order of the others; put OSRA's servers in place of the
    // family's; take the address of another DNS program away; touch a list that doesn't name this computer.
    [Theory]
    [InlineData("127.0.0.1,192.168.1.1,1.1.1.1,8.8.8.8", "9.9.9.9,192.168.1.1", false, "9.9.9.9,192.168.1.1")]
    [InlineData("127.0.0.1,192.168.1.1,1.1.1.1,8.8.8.8", "", false, "")]
    [InlineData("127.0.0.1,192.168.1.1,1.1.1.1,8.8.8.8", "", true, "")]
    [InlineData("127.0.0.1,192.168.1.1,9.9.9.9", null, false, "192.168.1.1,9.9.9.9")]
    [InlineData("127.0.0.1,192.168.1.1,9.9.9.9", null, true, null)]
    [InlineData("192.168.1.1,127.0.0.1", "9.9.9.9", true, "192.168.1.1")]
    [InlineData("127.0.0.1", null, false, "")]
    [InlineData("127.0.0.1", null, true, null)]
    [InlineData("9.9.9.9,1.1.1.1", "192.168.1.1", false, null)]
    [InlineData("", null, false, null)]
    public void WhatComesInPlaceOfAListThatNamesThisComputer(string? current, string? saved, bool somebodyAnswers, string? instead)
    {
        var log = new List<string>();
        Assert.Equal(instead, OurDnsLists.Instead(current, saved, v6: false, somebodyAnswers, log.Add));
        // "No record" is written down.
        Assert.Equal(saved is null && current!.Contains("127.0.0.1"), log.Count == 1);
        string? Six(string? list) => list?.Replace("127.0.0.1", "::1").Replace("1.1.1.1", "2606:4700:4700::1111").Replace("8.8.8.8", "2001:4860:4860::8888");
        Assert.Equal(Six(instead), OurDnsLists.Instead(Six(current), Six(saved), v6: true, somebodyAnswers, _ => { }));
    }

    // Mutants: take every list that starts with this computer, also one of another DNS program; know other servers than the service.
    [Theory]
    [InlineData("127.0.0.1,192.168.1.1,1.1.1.1,8.8.8.8", false, true)]
    [InlineData("127.0.0.1,1.1.1.1,8.8.8.8", false, true)]
    [InlineData("::1,2606:4700:4700::1111,2001:4860:4860::8888", true, true)]
    [InlineData("127.0.0.1", false, false)]
    [InlineData("127.0.0.1,1.1.1.1", false, false)]
    [InlineData("1.1.1.1,8.8.8.8,127.0.0.1", false, false)]
    [InlineData("::1,2606:4700:4700::1111,2001:4860:4860::8888", false, false)]
    [InlineData("9.9.9.9,149.112.112.112", false, false)]
    [InlineData("", false, false)]
    [InlineData(null, true, false)]
    public void TheRemovalKnowsOurListAsTheServiceDoes(string? servers, bool v6, bool ours)
    {
        Assert.Equal(ours, OurDnsLists.IsOurs(servers, v6));
        Assert.Equal(AdapterDns.IsOurs(servers, v6), OurDnsLists.IsOurs(servers, v6));
        Assert.Equal(AdapterDns.JournalPath, @"HKLM\" + OurDnsLists.Journal);
    }

    // Mutants: another word on one of the two sides; hang up before the other side has read it.
    [Fact]
    public async Task TheServiceAnswersWhatTheRemovalExpects()
    {
        Assert.Equal(WindowsServiceEntry.Answer, RemovalPipe.Answer);
        Assert.Equal((WindowsServiceEntry.PipeKey, WindowsServiceEntry.PipeValue), (RemovalPipe.PipeKey, RemovalPipe.PipeValue));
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
