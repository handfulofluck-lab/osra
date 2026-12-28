import re
p='apps/agent-desktop/tests/FamilyShield.Agent.Tests/RuntimeCoordinatorRecoveryTests.cs'
s=open(p,encoding='utf-8',newline='').read(); nl='\r\n' if '\r\n' in s else '\n'
i=s.index('public async Task PersistentFailureReaches'); a=s[i:]
old='            var handle = await retryDelays.WaitForNextDelayAsync(TestWatchdog);'
assert old in a
a=a.replace(old,nl.join(['            var clock = Stopwatch.StartNew();','            var handle = await retryDelays.WaitForNextDelayAsync(TimeSpan.FromSeconds(60));','            measured.Add($"{clock.ElapsedMilliseconds}/{ThreadPool.ThreadCount}/{ThreadPool.PendingWorkItemCount}");']),1)
a=a.replace('        var observedDelays = new List<TimeSpan>();','        var measured = new List<string>();'+nl+'        var observedDelays = new List<TimeSpan>();',1)
k='        await recovered.Task.WaitAsync(TestWatchdog);'
a=a.replace(k,'        File.AppendAllText(Environment.GetEnvironmentVariable("OSRA_T")!, string.Join(" ", measured) + Environment.NewLine);'+nl+k,1)
open(p,'w',encoding='utf-8',newline='').write(s[:i]+a)
