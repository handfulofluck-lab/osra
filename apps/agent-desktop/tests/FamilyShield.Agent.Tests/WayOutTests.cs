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
        public int Ended;
        public Func<TimeSpan, string?> ProcessAt = _ => "7 100";
        public string? Process() => IsStopped ? null : ProcessAt(Now);
        public void End(string program) => Ended++;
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
        Assert.Equal(CanRun.RunsButDoesNotAnswer, silent.Ask());
        Assert.Equal(TimeSpan.FromSeconds(60), silent.Now);
        Assert.Equal(1, silent.Ended);
    }

    // Mutants: count silence as "can't run", so that a service that hangs skips the later question for the PIN; count a program
    // that ends again and again as one that hangs.
    [Fact]
    public void SilenceIsNotCannotRunButEndingAgainAndAgainIs()
    {
        var crashes = new FakeService { IsStopped = true, StartGives = ServiceStart.TryAgain };
        Assert.Equal(CanRun.No, crashes.Ask());
        Assert.Equal(0, crashes.Ended);
        Assert.True(crashes.Starts > 10);
    }

    // It crashes and Windows starts it again, so at every look it "runs". Mutants: compare only the number, which Windows gives
    // out again; look only at the end.
    [Theory]
    [InlineData("7 100", "8 200")]
    [InlineData("7 100", "7 200")]
    [InlineData("7 100", null)]
    public void AServiceThatIsStartedAnewDuringTheMinuteCannotRun(string before, string? later)
    {
        var service = new FakeService { AnswersAt = _ => false, ProcessAt = now => now < TimeSpan.FromSeconds(30) ? before : later };
        Assert.Equal(CanRun.No, service.Ask());
        Assert.Equal(0, service.Ended);
        // And back to the first look: a change in the middle counts too.
        service = new FakeService { AnswersAt = _ => false, ProcessAt = now => now.TotalSeconds is > 20 and < 30 ? later : before };
        Assert.Equal(CanRun.No, service.Ask());
    }

    // The removal believes a record only when nobody else could write or read it. Mutants: look at the rights to write only; pass
    // over the owner; take "no list of rights" for "no rights".
    [Theory]
    [InlineData("O:SYD:P(A;CI;KA;;;SY)(A;CI;KA;;;BA)", true)]
    [InlineData("O:BAD:AI(A;CIID;KA;;;SY)(A;CIID;KA;;;BA)", true)]
    [InlineData("O:SYD:P(A;CI;KA;;;SY)(A;CI;KR;;;BU)", false)]
    [InlineData("O:SYD:P(A;CI;KA;;;SY)(A;;KW;;;S-1-5-21-1-2-3-1001)", false)]
    [InlineData("O:SYD:P(A;CI;KA;;;SY)(A;CI;KR;;;AC)", false)]
    [InlineData("O:S-1-5-21-1-2-3-1001D:P(A;CI;KA;;;SY)", false)]
    [InlineData("O:SY", false)]
    public void ARecordWithOtherRightsCountsAsNotThere(string rights, bool believed)
    {
        Assert.Equal(believed, OurRecord.OnlyForAdministrators(rights));
        Assert.Equal(ProtectedKey.Rights, OurRecord.Rights);
        Assert.True(OurRecord.OnlyForAdministrators("O:SY" + ProtectedKey.Rights));
    }

    // Mutants: take a program that only has the port for one that answers; take an answer with another number.
    [Fact]
    public async Task OnlyAProgramThatAnswersCountsAsADnsProgram()
    {
        using var program = new System.Net.Sockets.UdpClient(new System.Net.IPEndPoint(System.Net.IPAddress.Loopback, 0));
        var port = ((System.Net.IPEndPoint)program.Client.LocalEndPoint!).Port;
        Assert.False(OurDnsLists.SomebodyAnswers(System.Net.IPAddress.Loopback, port));
        foreach (var right in new[] { false, true })
        {
            var asked = Task.Run(() => OurDnsLists.SomebodyAnswers(System.Net.IPAddress.Loopback, port));
            while (!asked.IsCompleted)
            {
                using var limit = new CancellationTokenSource(200);
                try
                {
                    var question = await program.ReceiveAsync(limit.Token);
                    var answer = question.Buffer.ToArray();
                    answer[2] |= 0x80;
                    if (!right) answer[0]++;
                    await program.SendAsync(answer, question.RemoteEndPoint);
                }
                catch (OperationCanceledException)
                {
                    // no more questions
                }
                catch (System.Net.Sockets.SocketException)
                {
                    // Windows tells that a socket from before is closed
                }
            }
            Assert.Equal(right, await asked);
        }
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
        Assert.Equal(CanRun.NamesAnotherProgram, service.Ask());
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
        Assert.Equal(instead, OurDnsLists.Instead(current, saved, v6: false, () => somebodyAnswers, log.Add));
        // "No record" is written down.
        Assert.Equal(saved is null && current!.Contains("127.0.0.1"), log.Count == 1);
        string? Six(string? list) => list?.Replace("127.0.0.1", "::1").Replace("1.1.1.1", "2606:4700:4700::1111").Replace("8.8.8.8", "2001:4860:4860::8888");
        Assert.Equal(Six(instead), OurDnsLists.Instead(Six(current), Six(saved), v6: true, () => somebodyAnswers, _ => { }));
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
        Assert.Equal(AdapterDns.JournalPath, @"HKLM\" + OurRecord.Lists);
        Assert.Equal(AdapterDns.LastPath, @"HKLM\" + OurRecord.Last);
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
