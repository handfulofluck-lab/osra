using System.Net;
using System.Reflection;
using System.Text;
using System.Text.Json;
using FamilyShield.Agent.Services;
using FamilyShield.Agent.Services.Update;
using Microsoft.Extensions.Logging.Abstractions;
using OSRA.Service;
using Xunit;

namespace FamilyShield.Agent.Tests;

/// <summary>
/// #241 (lead 8089801590, 8090257598, 8090328015; Ahmed 8089783684, 8090314234): "An update never opens a closed
/// computer": one question to the service — is the computer closed right now? — answered from the service's own state:
/// a parent's Lock or Pause, an internet pause, bedtime, the day used up, the wait after wrong PINs, an SOS that runs,
/// a ring that sounds; unreadable counts as closed; a paused plan or ended protection is not closed.
/// </summary>
public sealed class ClosedComputer241Tests : IDisposable
{
    private static readonly DateTimeOffset Now = new(2026, 12, 26, 10, 0, 0, TimeSpan.Zero);
    private const string Enrollment = "enrollment-241";

    private readonly string _dir = Path.Combine(Path.GetTempPath(), "osra-closed-241", Guid.NewGuid().ToString("N"));
    private readonly LocalRuleStore _store;
    private readonly ServicePairing _pairing;
    private readonly DesktopRestrictionState _restrictions = new();
    private readonly PinTries _tries;
    private readonly ClosedComputer _closed;
    private DateTimeOffset _now = Now;
    private string? _sosText;
    private bool _waiting;
    private long _running = 1_000_000;
    private bool _kept;

    public ClosedComputer241Tests()
    {
        Directory.CreateDirectory(_dir);
        _store = new LocalRuleStore(NullLogger<LocalRuleStore>.Instance, Path.Combine(_dir, "rules.db"), Path.Combine(_dir, "status.json"));
        _store.Initialize();
        _store.CommitEnrollmentBoundary(Enrollment, hasFractionalCarry: false);
        new AgentConfig
        {
            DeviceJwt = "made-up",
            DeviceId = "device-241",
            ChildId = "child-241",
            HmacSecret = "made-up",
            LocalEnrollmentId = Enrollment,
        }.Save(_dir);
        _tries = new PinTries(new ProtectedDataFile(Path.Combine(_dir, "pin-tries.json"), directoryIsTrusted: _ => true),
            () => _running, () => "this start", new PinCountMark(() => _kept, () => _kept = true), NullLogger.Instance);
        _pairing = new ServicePairing(_dir, allowEnvironmentOverrides: false, (_, _) => Task.CompletedTask, _tries,
            NullLogger<ServicePairing>.Instance);
        _closed = ClosedWith(new SosHold(() => _sosText, text => _sosText = text));
    }

    private ClosedComputer ClosedWith(SosHold sos, Func<bool>? pinWaiting = null) =>
        new(_restrictions, _store, _pairing, _tries, () => _now, sos, pinWaiting ?? (() => _waiting), runningMs: () => _running);

    // Mutants: a fresh computer reported closed; a source that throws taken as open.
    [Fact]
    public void NothingHoldsAFreshComputerClosed()
    {
        Assert.Equal(PageDue.none, _closed.PageDueNow());
        Assert.False(_closed.IsClosedNow());
    }

    // Mutants: a Lock, a Pause or a wind-down not counted; one session's unlock clearing another restriction; device lock lost.
    [Fact]
    public void ALockOrPauseOrWindDownClosesTheComputerUntilItIsLifted()
    {
        var utc = Now.UtcDateTime;
        _restrictions.ObserveDevice(new TrayMessage(TrayMessageKind.@lock), utc);
        Assert.True(_closed.IsClosedNow());
        _restrictions.ObserveDevice(new TrayMessage(TrayMessageKind.unlock), utc);
        Assert.False(_closed.IsClosedNow());

        _restrictions.Observe(7, new TrayMessage(TrayMessageKind.pause), utc);
        Assert.True(_closed.IsClosedNow());
        _restrictions.Observe(7, new TrayMessage(TrayMessageKind.resume), utc);
        Assert.False(_closed.IsClosedNow());

        _restrictions.Observe(7, new TrayMessage(TrayMessageKind.wind_down,
            JsonSerializer.SerializeToElement(new { minutes = 30 })), utc);
        Assert.True(_closed.IsClosedNow()); // the wind-down is counting: still closed
        _restrictions.Observe(7, new TrayMessage(TrayMessageKind.unlock), utc);
        Assert.False(_closed.IsClosedNow());
    }

    // #241 (lead 8090257598): "Pause" on the list. A parent's internet pause closes too, and resuming opens.
    [Fact]
    public void AParentsInternetPauseClosesAndResumingOpensIt()
    {
        _store.SetPaused(true);
        Assert.True(_closed.IsClosedNow());
        _store.SetPaused(false);
        Assert.False(_closed.IsClosedNow());
    }

    // #241 (lead 8090257598): bedtime and the daily limit are reasons in their own right; more time opens the day again.
    [Fact]
    public void BedtimeAndAUsedUpDayCloseTheComputerAndMoreTimeOpensTheDayAgain()
    {
        var local = _now.LocalDateTime;
        var from = local.AddHours(-1).ToString("HH:mm");
        var to = local.AddHours(1).ToString("HH:mm");
        _store.Sync(new RuleSetDto { ScreenTime = new ScreenTimeRuleDto { BedtimeStart = from, BedtimeEnd = to } });
        Assert.Equal(PageDue.bedtime, _closed.PageDueNow());
        Assert.True(_closed.IsClosedNow());

        _store.Sync(new RuleSetDto { ScreenTime = new ScreenTimeRuleDto { DailyLimitMinutes = 60 } });
        Assert.Equal(PageDue.none, _closed.PageDueNow());
        Assert.False(_closed.IsClosedNow());
        _store.AddAppMinutes("made-up", 61);
        Assert.Equal(PageDue.used_up, _closed.PageDueNow());
        Assert.True(_closed.IsClosedNow());

        // The day of the computer's own clock this row sets (_now), not the runner's DateTime.Now: otherwise the row
        // passes only while the runner's local date is still 26 Dec.
        _store.AddBonusMinutes(30, _now.LocalDateTime);
        Assert.Equal(PageDue.none, _closed.PageDueNow());
        Assert.False(_closed.IsClosedNow());
    }

    // #241 (lead 8090257598): "a paused plan or ended protection has no page" — `released` is not closed.
    [Fact]
    public void APausedPlanOrEndedProtectionIsNotClosed()
    {
        _store.Sync(new RuleSetDto { ScreenTime = new ScreenTimeRuleDto { DailyLimitMinutes = 60 }, Service = "running" });
        _store.AddAppMinutes("made-up", 61);
        Assert.True(_closed.IsClosedNow());

        _store.Sync(new RuleSetDto { Service = "paused", ServiceVersion = 1 });
        Assert.Equal(PageDue.released, _closed.PageDueNow());
        Assert.False(_closed.IsClosedNow());

        _store.Sync(new RuleSetDto { ScreenTime = new ScreenTimeRuleDto { DailyLimitMinutes = 60 }, Service = "running", ServiceVersion = 2 });
        Assert.True(_closed.IsClosedNow());
        _store.EndProtection();
        Assert.Equal(PageDue.released, _closed.PageDueNow());
        Assert.False(_closed.IsClosedNow());
    }

    // #241 (lead 8090328015; Ahmed 8090314234): an SOS begins with the press; accepted -> 10 more minutes; always over
    // 30 minutes after the last press. Mutants: counting from a server answer (offline SOS opens), no end, wrong lengths.
    [Fact]
    public void AnSosRunsFromThePressUntilItIsOver()
    {
        // Never accepted (no internet): runs until 30 minutes after the press.
        _closed.NoteSosPressed(Now);
        _now = Now + TimeSpan.FromMinutes(29) + TimeSpan.FromSeconds(59);
        Assert.True(_closed.IsClosedNow());
        _now = Now + TimeSpan.FromMinutes(30);
        Assert.False(_closed.IsClosedNow());

        // Accepted at once: ten more minutes.
        _now = Now + TimeSpan.FromHours(2);
        var press = _now;
        var gen = _closed.NoteSosPressed(press);
        _closed.NoteSosAccepted(press + TimeSpan.FromSeconds(2), gen);
        _now = press + TimeSpan.FromSeconds(2) + TimeSpan.FromMinutes(10) - TimeSpan.FromSeconds(1);
        Assert.True(_closed.IsClosedNow());
        _now = press + TimeSpan.FromSeconds(2) + TimeSpan.FromMinutes(10);
        Assert.False(_closed.IsClosedNow());

        // Accepted late: the end is still 30 minutes after the last press.
        _now = press + TimeSpan.FromHours(4);
        press = _now;
        gen = _closed.NoteSosPressed(press);
        _closed.NoteSosAccepted(press + TimeSpan.FromMinutes(25), gen);
        _now = press + TimeSpan.FromMinutes(29) + TimeSpan.FromSeconds(59);
        Assert.True(_closed.IsClosedNow());
        _now = press + TimeSpan.FromMinutes(30);
        Assert.False(_closed.IsClosedNow());

        // A second press starts the hold afresh.
        _now = press + TimeSpan.FromHours(6);
        gen = _closed.NoteSosPressed(_now);
        _closed.NoteSosAccepted(_now, gen);
        _now += TimeSpan.FromMinutes(20);
        _closed.NoteSosPressed(_now);
        _now += TimeSpan.FromMinutes(9);
        Assert.True(_closed.IsClosedNow());
    }

    // #241 (Ahmed 8090314234): "the service restarts in between and still knows it" — the hold is on disk.
    [Fact]
    public void AnSosHoldSurvivesARestartOfTheService()
    {
        var gen = _closed.NoteSosPressed(Now);
        _closed.NoteSosAccepted(Now + TimeSpan.FromMinutes(1), gen);
        Assert.False(string.IsNullOrWhiteSpace(_sosText));

        // A new service reads the same protected file.
        var restarted = ClosedWith(new SosHold(() => _sosText, text => _sosText = text));
        _now = Now + TimeSpan.FromMinutes(10) + TimeSpan.FromSeconds(59);
        Assert.True(restarted.IsClosedNow());
        _now = Now + TimeSpan.FromMinutes(11);
        Assert.False(restarted.IsClosedNow());
    }

    // #241 (Ahmed 8090314234): "If the state can't be read, it counts as running."
    [Fact]
    public void AnSosStateThatCannotBeReadCountsAsRunning()
    {
        _sosText = "{ not json";
        Assert.True(new SosHold(() => _sosText, text => _sosText = text).IsRunning(Now), "a damaged state counts as running");
        Assert.True(ClosedWith(new SosHold(() => _sosText, text => _sosText = text)).IsClosedNow());
        Assert.True(ClosedWith(new SosHold(() => throw new IOException("cannot read"), _ => { })).IsClosedNow());
    }

    // #241 (Ahmed 8091366037 point 1): a damaged note no longer holds the computer for good. It counts as running for 30
    // minutes from the moment the service finds it, then a fresh, empty note replaces it and the hold ends in time.
    // Mutants: unreadable = running forever; no fresh note written; the note read again after it was replaced.
    [Fact]
    public void ADamagedSosNoteRunsThirtyMinutesAtMostAndIsReplacedByAnEmptyOne()
    {
        _sosText = "{ not json";
        _now = Now;
        Assert.True(_closed.IsClosedNow(), "a damaged state counts as running");
        _now = Now + TimeSpan.FromMinutes(29) + TimeSpan.FromSeconds(59);
        Assert.True(_closed.IsClosedNow());
        _now = Now + TimeSpan.FromMinutes(30);
        Assert.False(_closed.IsClosedNow()); // 30 minutes from the moment the service found it
        Assert.Equal(string.Empty, _sosText); // a fresh, empty note
        var restarted = ClosedWith(new SosHold(() => _sosText, text => _sosText = text));
        _now += TimeSpan.FromDays(1);
        Assert.False(restarted.IsClosedNow()); // an empty note means nothing pressed: no second 30 minutes
    }

    // #241 (Ahmed 8091366037 point 1): if writing the fresh note fails, the 30 minutes still end in memory.
    // Mutant: the end depending on the successful write -> the computer stays closed.
    [Fact]
    public void ADamagedSosNoteEndsEvenWhenWritingTheFreshNoteFails()
    {
        _sosText = "{ not json";
        var writes = 0;
        var sos = new SosHold(() => _sosText, _ => { writes++; throw new IOException("disk full"); });
        var closed = new ClosedComputer(_restrictions, _store, _pairing, _tries, () => _now, sos, () => _waiting, runningMs: () => _running);
        _now = Now;
        Assert.True(closed.IsClosedNow());
        _now = Now + TimeSpan.FromMinutes(30);
        Assert.False(closed.IsClosedNow());
        Assert.Equal(1, writes); // the fresh note was tried once
        _now += TimeSpan.FromMinutes(1);
        Assert.False(closed.IsClosedNow()); // still open in memory
        Assert.Equal(1, writes);
    }

    // #241 (Ahmed 8091366037 point 2): the running clock for the ring, so a computer clock set back does not hold it.
    // Mutants: the ring counted on the wall clock (a clock back one day keeps the computer closed); the wrong length.
    [Fact]
    public void ARingClosesTheComputerWhileItSounds()
    {
        _closed.NoteRingStarted();
        _running += 5000;
        Assert.True(_closed.IsClosedNow());
        _running += 1000;
        Assert.False(_closed.IsClosedNow());

        _closed.NoteRingStarted();
        _now -= TimeSpan.FromDays(1); // the wall clock is set back one day while the ring sounds
        Assert.True(_closed.IsClosedNow());
        _running += 6000;
        Assert.False(_closed.IsClosedNow());
        _now += TimeSpan.FromDays(1);
    }

    // #241 (Ahmed 8091366037 point 2): the clock is set back. An SOS press or acceptance that lies in the future counts
    // from now, so the hold ends in time instead of running about a day longer.
    // Mutant: end = PressedAt + 30 min without the "counts from now" anchor -> still closed long after the clock goes back.
    [Fact]
    public void AnSosStillEndsInTimeWhenTheClockIsSetBack()
    {
        _closed.NoteSosPressed(Now);
        var back = Now - TimeSpan.FromDays(1);
        _now = back; // the clock is set back one day after the press
        Assert.True(_closed.IsClosedNow()); // a press in the future counts from now
        _now = back + TimeSpan.FromMinutes(29) + TimeSpan.FromSeconds(59);
        Assert.True(_closed.IsClosedNow());
        _now = back + TimeSpan.FromMinutes(30);
        Assert.False(_closed.IsClosedNow()); // ends 30 minutes after the clock went back

        // Accepted, then the clock goes back: ten more minutes from the moment it went back, not a day.
        _now = Now + TimeSpan.FromHours(3);
        var gen = _closed.NoteSosPressed(_now);
        _closed.NoteSosAccepted(_now + TimeSpan.FromMinutes(1), gen);
        back = _now - TimeSpan.FromDays(1);
        _now = back;
        Assert.True(_closed.IsClosedNow());
        _now = back + TimeSpan.FromMinutes(9) + TimeSpan.FromSeconds(59);
        Assert.True(_closed.IsClosedNow());
        _now = back + TimeSpan.FromMinutes(10);
        Assert.False(_closed.IsClosedNow());
    }

    // #241 (Ahmed 8091366037 point 3; Codex 8091258694): an acceptance belongs to its own press. Press A, press B, the
    // answer for A arrives late while B is unanswered: B still runs its 30 minutes and nothing is accepted on the note.
    // The other order too (B accepted, then A's late answer changes nothing), and a restart after the late answer.
    // Mutant: the acceptance applied to whichever press is current (B would end 10 minutes after A's answer, at 10 m 10 s).
    [Fact]
    public void AnAcceptanceBelongsToItsOwnPress()
    {
        var a = _closed.NoteSosPressed(Now);
        _now = Now + TimeSpan.FromSeconds(5);
        _closed.NoteSosPressed(_now); // B: second generation
        _now = Now + TimeSpan.FromSeconds(10);
        _closed.NoteSosAccepted(_now, a); // A's answer comes late
        Assert.Contains("\"acceptedAt\":null", _sosText!); // nothing accepted in the note
        _now = Now + TimeSpan.FromMinutes(11);
        Assert.True(_closed.IsClosedNow()); // B still runs: past 10 m 10 s after A's answer
        _now = Now + TimeSpan.FromMinutes(35);
        Assert.False(_closed.IsClosedNow()); // B ends 30 minutes after its own press

        _now = Now + TimeSpan.FromHours(2);
        var c = _closed.NoteSosPressed(_now);      // C
        _now += TimeSpan.FromSeconds(5);
        var d = _closed.NoteSosPressed(_now);      // D
        _now += TimeSpan.FromMinutes(1);
        _closed.NoteSosAccepted(_now, d);          // D accepted at press + 1 minute
        _closed.NoteSosAccepted(_now + TimeSpan.FromMinutes(2), c); // C's answer late: ignored
        _now += TimeSpan.FromMinutes(9);
        Assert.True(_closed.IsClosedNow());
        _now += TimeSpan.FromMinutes(2);
        Assert.False(_closed.IsClosedNow());       // ends 10 minutes after D's own acceptance

        // A restart after the late answer: the note keeps D's own acceptance (not C's late one).
        var restarted = ClosedWith(new SosHold(() => _sosText, text => _sosText = text));
        Assert.False(restarted.IsClosedNow());
    }

    // #241 (lead 8090257598): "the wait after wrong PINs". The seam stands in for PinTries here; the shared count itself is
    // read in ThePinWaitIsReadFromTheSharedCountAndCountsUnreadableAsClosed.
    [Fact]
    public void AWaitAfterWrongPinsClosesTheComputer()
    {
        _waiting = true;
        Assert.True(_closed.IsClosedNow());
        _waiting = false;
        Assert.False(_closed.IsClosedNow());
    }

    // #241: PinTries.IsWaiting reads the shared count (the same file every PIN page counts in), and a count that cannot
    // be read makes the question throw, which ClosedComputer counts as closed.
    [Fact]
    public void ThePinWaitIsReadFromTheSharedCountAndCountsUnreadableAsClosed()
    {
        var file = new ProtectedDataFile(Path.Combine(_dir, "shared-count", "pin-tries.json"), directoryIsTrusted: _ => true);
        var tries = new PinTries(file, () => _running, () => "this start", new PinCountMark(() => _kept, () => _kept = true), NullLogger.Instance);
        Assert.False(tries.IsWaiting());
        for (var i = 0; i < PinTries.FreeTries + 1; i++) tries.Check(() => false);
        Assert.True(tries.IsWaiting());
        _running += (long)TimeSpan.FromMinutes(1).TotalMilliseconds + 1;
        Assert.False(tries.IsWaiting());

        // A count that cannot be read: the question throws and ClosedComputer reports closed.
        var blocked = new PinTries(new ProtectedDataFile(Path.Combine(_dir, "blocked", "pin-tries.json"), directoryIsTrusted: _ => false),
            () => _running, () => "this start", new PinCountMark(() => _kept, () => _kept = true), NullLogger.Instance);
        var closedByUnreadableCount = new ClosedComputer(_restrictions, _store, _pairing, blocked, () => _now,
            new SosHold(() => _sosText, text => _sosText = text));
        Assert.True(closedByUnreadableCount.IsClosedNow());
    }

    // #241 (lead 8090328015; Ahmed 8090314234): the service, not the tray window, keeps the press — the alert is noted
    // before the server answers, so an offline SOS still holds the update away, and an accepted one holds 10 more minutes.
    [Fact]
    public async Task TheServiceKeepsTheSosPressBeforeTheServerAnswersAndTheRingWhileItSounds()
    {
        var handler = new AlertHandler { Results = new Queue<bool>([false, true]) };
        var config = new AgentConfig { DeviceId = "device-241", ChildId = "child-241", HmacSecret = "made-up" };
        using var worker = new TrayServerWorker(
            new FakeSessions([new InteractiveSession(7, "user", true)]), new FakeServerFactory(),
            NullLogger<TrayServerWorker>.Instance, new ForegroundActivityAccumulator(_store),
            new ApiClient(new HttpClient(handler) { BaseAddress = new Uri("https://unit.test") }, config), config,
            new TrayServerEvents(), new FakeProcessRegistry(), _restrictions,
            new FakeSessionFallback(), () => _now.UtcDateTime, closed: _closed);
        var handle = typeof(TrayServerWorker).GetMethod("HandleMessage", BindingFlags.Instance | BindingFlags.NonPublic)!;

        // Offline SOS: the server refuses the alert, the press still closed the computer.
        _now = Now;
        var refused = await (Task<TrayMessage?>)handle.Invoke(worker, [7, new TrayMessage(TrayMessageKind.sos), CancellationToken.None])!;
        Assert.False(refused!.Payload!.Value.GetProperty("accepted").GetBoolean());
        Assert.True(_closed.IsClosedNow());
        _now = Now + TimeSpan.FromMinutes(30);
        Assert.False(_closed.IsClosedNow()); // never accepted: over 30 minutes after the press

        // Accepted SOS: ten more minutes after the server took it.
        _now = Now + TimeSpan.FromHours(3);
        var acceptedAt = _now;
        var accepted = await (Task<TrayMessage?>)handle.Invoke(worker, [7, new TrayMessage(TrayMessageKind.sos), CancellationToken.None])!;
        Assert.True(accepted!.Payload!.Value.GetProperty("accepted").GetBoolean());
        _now = acceptedAt + TimeSpan.FromMinutes(9) + TimeSpan.FromSeconds(59);
        Assert.True(_closed.IsClosedNow());
        _now = acceptedAt + TimeSpan.FromMinutes(10);
        Assert.False(_closed.IsClosedNow());

        // Ring: the command reaches the service; the computer counts closed while the tray sounds it (running clock).
        _now = Now + TimeSpan.FromHours(5);
        await worker.SendAsync(new TrayMessage(TrayMessageKind.ring));
        _running += 5000;
        Assert.True(_closed.IsClosedNow());
        _running += 1000;
        Assert.False(_closed.IsClosedNow());
    }

    // #2369 / osra#241 (lead 8096863856; Codex 8098028160): "Lock, web filter and SOS work while the restart waits" —
    // the deterministic part. An update that answered 3010 waits in its own memory on disk; the protection answers come
    // from their own service state, so while it waits: a Lock still closes the computer (Unlock opens it), the filter
    // table still blocks the blocked name and leaves another one open, and an SOS press still holds. The live 3010
    // proof is the hosted installer run (run-windows-msi-lifecycle.ps1) or the laptop hand check.
    // Mutants: reading "closed" from the update memory; clearing the block or the SOS hold when an update waits.
    [Fact]
    public void LockWebFilterAndSosWorkWhileTheRestartWaits()
    {
        var marks = Path.Combine(_dir, "update");
        var updates = new FileUpdateStore(marks, replace: null, directoryIsTrusted: _ => true, protect: _ => { }, fileSecurity: () => null);
        Assert.True(updates.Save(new UpdateMemory { RebootPending = new UpdateMemory.RebootWaiting { Build = 5, Sha256 = "sha-5" } }));
        Assert.NotNull(updates.Load().RebootPending);

        _restrictions.ObserveDevice(new TrayMessage(TrayMessageKind.@lock), _now.UtcDateTime);
        Assert.True(_closed.IsClosedNow());
        _restrictions.ObserveDevice(new TrayMessage(TrayMessageKind.unlock), _now.UtcDateTime);
        Assert.False(_closed.IsClosedNow());

        _store.Sync(new RuleSetDto { WebFilter = new WebFilterRuleDto { BlockedDomains = ["blocked.example"] } });
        Assert.Equal(DnsAction.Sink, _store.FilterTable(null).Decide("blocked.example").Action);
        Assert.Equal(DnsAction.Forward, _store.FilterTable(null).Decide("open.example").Action);

        _closed.NoteSosPressed(_now);
        Assert.True(_closed.IsClosedNow());
        _now += TimeSpan.FromMinutes(30);
        Assert.False(_closed.IsClosedNow());
        Assert.NotNull(updates.Load().RebootPending);
    }

    // #626 / osra#241 (lead 8093386387 point 1; Windows thread 8093484448): "Is somebody signed in?" lives beside the
    // closed question; the holder passes it on and a throw counts as signed in.
    [Fact]
    public void SomebodySignedInIsPassedOnAndAThrowCountsAsSignedIn()
    {
        Assert.False(ClosedWith(new SosHold(() => _sosText, text => _sosText = text)).SomebodySignedIn());
        var yes = new ClosedComputer(_restrictions, _store, _pairing, _tries, () => _now,
            new SosHold(() => _sosText, text => _sosText = text), somebodySignedIn: () => true);
        Assert.True(yes.SomebodySignedIn());
        var throwing = new ClosedComputer(_restrictions, _store, _pairing, _tries, () => _now,
            new SosHold(() => _sosText, text => _sosText = text),
            somebodySignedIn: () => throw new InvalidOperationException("no answer"));
        Assert.True(throwing.SomebodySignedIn());
    }

    // #626 / osra#241 (lead 8093386387 point 1; Windows thread 8093484448; Ahmed 8093641876): "AnybodySignedIn()" reads
    // every session Windows lists — not List(), which keeps active sessions only and drops one whose user cannot be
    // read. Counts as signed in: every session with a user, whatever its state (in front, locked, in the background,
    // over Remote Desktop). Session 0 and the empty sign-in page (WTSQueryUserToken error 1008, no token) do not. Any
    // other error — a session that ends between the list and the question, for one — counts as signed in.
    [Theory]
    [InlineData("nobody: the empty sign-in page only", new[] { 1 }, new[] { 1008 }, false)]
    [InlineData("one person in front", new[] { 1 }, new[] { 0 }, true)]
    [InlineData("one person, locked session", new[] { 1 }, new[] { 0 }, true)]
    [InlineData("one person, session in the background", new[] { 1, 2 }, new[] { 1008, 0 }, true)]
    [InlineData("a user who switched away without signing out, sign-in page in front", new[] { 1, 2 }, new[] { 1008, 0 }, true)]
    [InlineData("a user gone and the sign-in page in front", new[] { 1 }, new[] { 1008 }, false)]
    [InlineData("a session that ends between the list and the question (error 87)", new[] { 1, 2 }, new[] { 87, 1008 }, true)]
    [InlineData("another error while reading a session (error 5)", new[] { 1 }, new[] { 5 }, true)]
    [InlineData("session 0 is the services, not a person", new[] { 0 }, new[] { 0 }, false)]
    public void AnybodySignedInReadsEverySession(string what, int[] sessions, int[] answers, bool signedIn)
    {
        var bySession = new Dictionary<int, int>();
        for (var i = 0; i < sessions.Length; i++) bySession[sessions[i]] = answers[i];
        var source = new WtsInteractiveSessionSource(allSessions: () => sessions, userTokenResult: id => bySession[id]);
        Assert.True(signedIn == source.AnybodySignedIn(), what);
    }

    [Fact]
    public void AnybodySignedInCountsAReadingThatFailsAsSignedIn()
    {
        var failing = new WtsInteractiveSessionSource(allSessions: () => throw new System.ComponentModel.Win32Exception(5));
        Assert.True(failing.AnybodySignedIn());
        Assert.False(new WtsInteractiveSessionSource(allSessions: () => Array.Empty<int>()).AnybodySignedIn());
    }

    public void Dispose()
    {
        _store.Dispose();
        try { Directory.Delete(_dir, recursive: true); } catch (Exception) { }
    }

    private sealed class FakeSessions(IReadOnlyList<InteractiveSession> sessions) : IInteractiveSessionSource
    {
        public IReadOnlyList<InteractiveSession> List() => sessions;
        public bool AnybodySignedIn() => sessions.Any(session => session.SessionId > 0 && !string.IsNullOrEmpty(session.UserSid));
    }

    private sealed class FakeProcessRegistry : ITrayProcessRegistry
    {
        public int? ProcessIdForSession(int sessionId) => 42;
    }

    private sealed class FakeServerFactory : ITrayServerFactory
    {
        public ITrayServer Create(int sessionId, string userSid, int expectedPid) => throw new NotSupportedException();
    }

    private sealed class FakeSessionFallback : IDesktopSessionFallback
    {
        public Task LockWorkstation(int sessionId) => Task.CompletedTask;
    }

    private sealed class AlertHandler : HttpMessageHandler
    {
        public Queue<bool>? Results { get; init; }

        protected override Task<HttpResponseMessage> SendAsync(HttpRequestMessage request, CancellationToken cancellationToken)
        {
            var success = Results is null || Results.Count == 0 || Results.Dequeue();
            return Task.FromResult(new HttpResponseMessage(success ? HttpStatusCode.Created : HttpStatusCode.ServiceUnavailable)
            {
                Content = new StringContent("{}", Encoding.UTF8, "application/json"),
            });
        }
    }
}
