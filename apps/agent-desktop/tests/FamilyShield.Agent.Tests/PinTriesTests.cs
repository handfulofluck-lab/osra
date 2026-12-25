using System.Globalization;
using System.Runtime.CompilerServices;
using System.Text.RegularExpressions;
using FamilyShield.Agent.Services;
using Microsoft.Extensions.Logging.Abstractions;
using Xunit;

namespace FamilyShield.Agent.Tests;

/// <summary>The PIN pages share one count. The rule is Android's (<c>PinLockout.kt</c>).</summary>
public sealed class PinTriesTests : IDisposable
{
    private readonly string _dir = Path.Combine(Path.GetTempPath(), "osra-pin-tries", Guid.NewGuid().ToString("N"));
    private long _running = 1_000_000;
    private string _start = "first start";
    private bool _kept;

    public void Dispose()
    {
        try { Directory.Delete(_dir, recursive: true); } catch (Exception) { }
    }

    private string FilePath => Path.Combine(_dir, "pin-tries.json");

    private PinTries Tries(Action<string, string>? replace = null) => new(
        new ProtectedDataFile(FilePath, replace, directoryIsTrusted: _ => true), () => _running, () => _start,
        new PinCountMark(() => _kept, () => _kept = true), NullLogger.Instance);

    private void Pass(double minutes) => _running += (long)Math.Round(minutes * 60_000);

    private static PinReply Wait(int minutes) => new(PinAnswer.Wait, minutes);

    private static void Wrong(PinTries tries, int times)
    {
        for (var i = 0; i < times; i++) tries.Check(() => false);
    }

    // Mutants: another number of tries; another wait; check a PIN during a wait; start again at zero after a wait.
    [Fact]
    public void FromTheFifthWrongPinEachOneHasALongerWaitAndNothingIsCheckedInIt()
    {
        var tries = Tries();
        for (var i = 0; i < 4; i++) Assert.Equal(PinAnswer.Wrong, tries.Check(() => false));
        foreach (var minutes in new[] { 1, 5, 15, 60, 60 })
        {
            Assert.Equal(Wait(minutes), tries.Check(() => false));
            Pass(minutes - 0.01);
            Assert.Equal(Wait(1), tries.Check(() => throw new InvalidOperationException("Nothing is checked during a wait.")));
            Pass(0.01);
        }
        Assert.Equal(PinAnswer.Right, tries.Check(() => true));
        for (var i = 0; i < 4; i++) Assert.Equal(PinAnswer.Wrong, tries.Check(() => false));
    }

    [Fact]
    public void TheNumbersAreAndroids()
    {
        var kotlin = File.ReadAllText(AndroidSource());
        Assert.Contains($"const val MAX_ATTEMPTS: Int = {PinTries.FreeTries + 1}", kotlin);
        var windows = Regex.Match(kotlin, @"WINDOWS_MS: LongArray = longArrayOf\((.*?)\n    \)", RegexOptions.Singleline).Groups[1].Value;
        var milliseconds = windows.Split(',', StringSplitOptions.TrimEntries | StringSplitOptions.RemoveEmptyEntries)
            .Select(part => part.Replace("_", "").Replace("L", "").Split('*').Aggregate(1L, (all, n) => all * long.Parse(n, CultureInfo.InvariantCulture)));
        Assert.Equal(PinTries.Waits.Select(wait => (long)wait.TotalMilliseconds), milliseconds);
    }

    // Mutant: write after the check. Then the file would not know about the try while it is being checked.
    [Fact]
    public void TheTryIsOnTheDiskBeforeThePinIsChecked()
    {
        var tries = Tries();
        Wrong(tries, 4);
        string? during = null;
        tries.Check(() => { during = File.ReadAllText(FilePath); return true; });
        // What the disk held during the check is all that is left when the power goes then.
        File.WriteAllText(FilePath, during);
        Assert.Equal(Wait(1), Tries().Check(() => true));
    }

    // Mutant: take the lock away. Several would then read the same count.
    [Fact]
    public async Task TriesAtTheSameMomentAreCheckedOneAfterTheOther()
    {
        var tries = Tries();
        var checkedNow = 0;
        var most = 0;
        var checks = 0;
        await Task.WhenAll(Enumerable.Range(0, 20).Select(_ => Task.Run(() => tries.Check(() =>
        {
            most = Math.Max(most, Interlocked.Increment(ref checkedNow));
            Interlocked.Increment(ref checks);
            Thread.Sleep(5);
            Interlocked.Decrement(ref checkedNow);
            return false;
        }))));
        Assert.Equal(1, most);
        Assert.Equal(5, checks);
    }

    // Mutants: ask the date; begin the whole wait again after a restart; let a restart end it.
    [Fact]
    public void ARestartOfWindowsGoesOnWithTheWaitThatWasLeft()
    {
        var tries = Tries();
        Wrong(tries, 4);
        for (var i = 0; i < 3; i++) { tries.Check(() => false); Pass(20); }
        Assert.Equal(Wait(60), tries.Check(() => false));
        Pass(25);
        tries.KeepTime();

        _start = "second start";
        _running = 5_000_000_000; // even when the running clock is further than before
        var after = Tries();
        Assert.Equal(Wait(35), after.Check(() => true));
        Pass(34);
        Assert.Equal(Wait(1), after.Check(() => true));
        Pass(1);
        Assert.Equal(PinAnswer.Right, after.Check(() => true));
    }

    [Fact]
    public void ARestartOfTheServiceChangesNothing()
    {
        Wrong(Tries(), 5);
        Pass(0.5);
        Assert.Equal(Wait(1), Tries().Check(() => true));
        Pass(0.5);
        Assert.Equal(PinAnswer.Right, Tries().Check(() => true));
    }

    // Mutants: count from zero; check nothing until a new pairing; give the ordinary waits after it; keep it in memory only.
    // The rows: a half-written file, an empty file, and what else is no count.
    [Theory]
    [InlineData("""{"failures":2,"leftMs":0,"atMs":12""")]
    [InlineData("")]
    [InlineData("null")]
    [InlineData("{}")]
    [InlineData("""{"failures":-1}""")]
    [InlineData("""{"failures":9,"leftMs":-5}""")]
    [InlineData("""{"failures":9,"leftMs":999999999999}""")]
    [InlineData("""{"failures":1,"owed":null}""")]
    [InlineData("""{"failures":1,"owed":[null]}""")]
    public void ADamagedCountStartsWithTheLongestWait(string damaged)
    {
        Wrong(Tries(), 1);
        File.WriteAllText(FilePath, damaged);
        AssertTheHour(Tries());
    }

    // Mutant: a file that has gone is a first start.
    [Fact]
    public void ACountThatHasGoneIsADamagedOne()
    {
        Wrong(Tries(), 1);
        File.Delete(FilePath);
        AssertTheHour(Tries());
    }

    // Mutant: a missing file is always a damaged one.
    [Fact]
    public void TheFirstStartAfterAnUpdateFromAVersionWithoutACountBeginsAtZero()
    {
        var tries = Tries();
        Assert.Empty(tries.KeepTime());
        Assert.Equal(PinAnswer.Right, tries.Check(() => true));
        Assert.True(_kept);
    }

    private void AssertTheHour(PinTries tries)
    {
        Assert.Equal(Wait(60), tries.Check(NothingIsChecked));
        Pass(20);
        tries.KeepTime();
        // A restart in the middle goes on, and does not begin another hour.
        _start = "after a restart";
        _running = 7_000;
        var after = Tries();
        Assert.Equal(Wait(40), after.Check(NothingIsChecked));
        Pass(40);
        Assert.Equal(Wait(60), after.Check(() => false));
        Pass(60);
        Assert.Equal(PinAnswer.Right, after.Check(() => true));
        for (var i = 0; i < 4; i++) Assert.Equal(PinAnswer.Wrong, after.Check(() => false));
    }

    // Mutant: take a file that another program holds for a damaged one.
    [Fact]
    public void ACountThatAnotherProgramHoldsIsKept()
    {
        Wrong(Tries(), 2);
        var before = File.ReadAllText(FilePath);
        var tries = Tries();
        using (new FileStream(FilePath, FileMode.Open, FileAccess.Read, FileShare.None))
            Assert.Equal(PinAnswer.CannotCheck, tries.Check(NothingIsChecked));
        Assert.Equal(before, File.ReadAllText(FilePath));
        Assert.Equal(PinAnswer.Right, tries.Check(() => true));
    }

    // Mutant: answer although the new count is not on the disk.
    [Fact]
    public void WithoutANewCountOnTheDiskNothingIsAnswered()
    {
        Wrong(Tries(), 1);
        File.WriteAllText(FilePath, "");
        Assert.Equal(PinAnswer.CannotCheck, Tries(replace: (_, _) => throw new IOException("The disk is full.")).Check(NothingIsChecked));
    }

    // Mutants: tell the parents about wrong PINs that nobody entered; tell them again after a restart or for the next question.
    [Fact]
    public async Task TheParentsHearOnceAboutADamagedCountAndNoNumberThatIsNotTrue()
    {
        Wrong(Tries(), 1);
        File.WriteAllText(FilePath, "{");
        var network = false;
        var told = new List<(string Type, string Body, int? Tries)>();
        Task<bool> Tell(OwedAlert owed, CancellationToken _)
        {
            var alert = PinTriesService.Alert(new AgentConfig { DeviceId = "device-1", ChildId = "child-1" }, owed);
            if (network) told.Add(((string)alert.Metadata!["type"], alert.Body!, alert.AttemptCount));
            return Task.FromResult(network);
        }
        using (var offline = new PinTriesService(Tries(), Tell, NullLogger<PinTriesService>.Instance)) await offline.Tick(CancellationToken.None);
        network = true;
        var tries = Tries();
        using var service = new PinTriesService(tries, Tell, NullLogger<PinTriesService>.Instance);
        await service.Tick(CancellationToken.None);
        tries.Check(NothingIsChecked);
        await service.Tick(CancellationToken.None);
        var (type, body, number) = Assert.Single(told);
        Assert.Equal(("parent_pin_count_reset", null), (type, number));
        Assert.Contains("works again in 1 hour", body);

        Pass(60);
        Wrong(tries, 1);
        await service.Tick(CancellationToken.None);
        Assert.Equal(("parent_pin_locked", "Parent PIN locked for 60 minute(s) after 1 wrong try.", 1), told[1]);
    }

    [Fact]
    public void ATryThatCannotBeWrittenIsNotChecked()
    {
        Wrong(Tries(), 1);
        var tries = Tries(replace: (_, _) => throw new IOException("The disk is full."));
        Assert.Equal(PinAnswer.CannotCheck, tries.Check(NothingIsChecked));
    }

    private static bool NothingIsChecked() => throw new InvalidOperationException("Nothing may be checked.");

    // Mutants: tell the parents for each try; forget a wait that began without a network; tell it twice.
    [Fact]
    public async Task TheParentsHearOnceAboutEachWaitAlsoWhenTheNetworkComesLater()
    {
        var tries = Tries();
        var network = false;
        var told = new List<int>();
        var names = new List<string>();
        using var service = new PinTriesService(tries, (owed, _) =>
        {
            names.Add(owed.Wait);
            if (network) told.Add(owed.WrongPins);
            return Task.FromResult(network);
        }, NullLogger<PinTriesService>.Instance);

        Wrong(tries, 5);
        Wrong(tries, 3); // during the wait
        await service.Tick(CancellationToken.None);
        Pass(1);
        Wrong(tries, 1);
        Pass(5);
        Assert.Equal(PinAnswer.Right, tries.Check(() => true));
        await service.Tick(CancellationToken.None);
        Assert.Empty(told);

        network = true;
        await service.Tick(CancellationToken.None);
        await service.Tick(CancellationToken.None);
        Assert.Equal([5, 6], told);
        // Mutant: a new name for each time it is sent. The same alert has the same name, another wait has another.
        Assert.Equal(2, names.Distinct().Count());

        // The fifth try was the right one: no wait, and nothing to tell.
        Wrong(tries, 4);
        Assert.Equal(PinAnswer.Right, tries.Check(() => true));
        await service.Tick(CancellationToken.None);
        Assert.Equal([5, 6], told);

        // Mutant: name a wait by its number only. This is the fifth wrong PIN again, and another wait.
        Wrong(tries, 5);
        await service.Tick(CancellationToken.None);
        Assert.Equal([5, 6, 5], told);
        Assert.Equal(3, names.Distinct().Count());
    }

    [Fact]
    public void TheAlertIsAndroids()
    {
        var alert = PinTriesService.Alert(new AgentConfig { DeviceId = "device-1", ChildId = "child-1" }, new OwedAlert("wait-a", 6, 5));
        Assert.Equal(("tamper", "critical", "parent_pin_locked"), (alert.Category, alert.Severity, alert.Metadata!["type"]));
        Assert.Equal("Parent PIN locked for 5 minute(s) after 6 wrong tries.", alert.Body);
        Assert.Equal("device-1|parent_pin_locked|wait-a", alert.DedupeKey);
        var android = File.ReadAllText(Path.Combine(Path.GetDirectoryName(AndroidSource())!, "TamperAlertWorker.kt"));
        Assert.Contains($"TYPE_PIN_LOCKOUT to \"{alert.Title}\"", android);
        Assert.Contains("const val TYPE_PIN_LOCKOUT = \"parent_pin_locked\"", android);
    }

    [Fact]
    public void ArabicCountsMinutesInItsOwnWords()
    {
        var arabic = CultureInfo.GetCultureInfo("ar");
        Assert.Contains("دقيقة واحدة", AgentStrings.PinWait(1, arabic));
        Assert.Contains("دقيقتين", AgentStrings.PinWait(2, arabic));
        Assert.Contains("5 دقائق", AgentStrings.PinWait(5, arabic));
        Assert.Contains("60 دقيقة", AgentStrings.PinWait(60, arabic));
        Assert.Equal("Too many tries. Try again in 15 minutes, or ask your parent.", AgentStrings.PinWait(15, CultureInfo.GetCultureInfo("en")));
    }

    private static string AndroidSource([CallerFilePath] string sourceFile = "") => Path.GetFullPath(Path.Combine(
        Path.GetDirectoryName(sourceFile)!, "../../../child-android/app/src/main/java/com/familyshield/agent/security/PinLockout.kt"));
}
