using System.ComponentModel;
using System.Diagnostics;
using System.IO.Pipes;
using System.Runtime.InteropServices;
using System.Security.Cryptography;
using System.Text;
using FamilyShield.Agent.Services;
using Microsoft.Win32;
using Microsoft.Win32.SafeHandles;

namespace OSRA.Service.LockScreen;

/// <summary>
/// "OSRA.Service.exe --lock-screen in out": the service's hand in one person's session, as SYSTEM. It makes a desktop that
/// only the programs of the lock page may open, starts the page there, shows it, and brings it back when another desktop
/// comes to the front. It has no window. When the service is gone, or wants the page no longer, the ordinary desktop comes
/// back; when this helper is gone, the page itself does that.
/// </summary>
internal sealed class LockScreenHelper : IDisposable
{
    public const string Argument = "--lock-screen";

    /// <summary>Windows makes no desktop for the page here, so the tray's page stays.</summary>
    public const int NotPossible = 4;
    public const int PageFailed = 3;

    private const string Ordinary = "Default", WindowsOwn = "Winlogon";
    private const string Closed = "";
    private const int AccessDenied = 5;
    private const uint GenericAll = 0x10000000, MaySwitch = 0x0100;
    private static readonly TimeSpan PageStarts = TimeSpan.FromSeconds(20);
    private static readonly TimeSpan PageIsSilent = TimeSpan.FromSeconds(10);
    private static readonly TimeSpan PagesForgotten = TimeSpan.FromMinutes(10);
    private static readonly TimeSpan AidComes = TimeSpan.FromSeconds(20);
    private static readonly TimeSpan AidSettles = TimeSpan.FromSeconds(2);
    private const int MostPages = 3;

    private readonly Stream _fromService;
    private readonly Stream _toService;
    private readonly int _sessionId = Process.GetCurrentProcess().SessionId;
    private readonly AwayTime _away = new();
    private readonly object _gate = new();
    private readonly ManualResetEventSlim _over = new(false, 0);
    private readonly Dictionary<Aid, Started> _aids = [];
    private readonly string _name = "osra-" + Guid.NewGuid().ToString("N");
    private readonly long _note = BitConverter.ToInt64(RandomNumberGenerator.GetBytes(8)) & long.MaxValue | 1;

    private volatile ScreenMessage? _words;
    private IntPtr _desktop, _job;
    private SessionLauncher.Token? _person;

    // Set when Windows doesn't let its three programs onto our desktop. The page then speaks by itself and has number keys.
    private bool _pageHelps;
    private readonly HashSet<int> _arrived = [];
    private bool _speaks;
    private int _notesLeft = ReadNotesLeft();
    private volatile Page? _page;
    private bool _aidsStarted;
    private Thread? _hand;
    private int _openings;
    private readonly HashSet<Aid> _ranBefore = [];
    private readonly HashSet<Aid> _ours = [];

    private sealed class Page(Started program, Stream down, Stream up) : IDisposable
    {
        public Started Program { get; } = program;
        public Stream Down { get; } = down;
        public Stream Up { get; } = up;
        public volatile bool Ready;
        public volatile bool InFront;
        public volatile bool Heard;
        public volatile FrontTry? Try;

        /// <summary>Counted look by look, so the time in which the computer sleeps doesn't count.</summary>
        public TimeSpan Silent;

        /// <summary>Without its pipe the page ends by itself.</summary>
        public void Dispose()
        {
            Down.Dispose();
            if (!Program.Wait(2000)) Program.End();
            Up.Dispose();
            Program.Dispose();
        }
    }

    private LockScreenHelper(Stream fromService, Stream toService)
    {
        _fromService = fromService;
        _toService = toService;
    }

    public static int Run(string input, string output)
    {
        // No error window of Windows on our desktop, also not from a program that is started here.
        _ = ScreenNative.SetErrorMode(0x8003);
        using var incoming = Pipe(input, PipeDirection.In);
        using var outgoing = Pipe(output, PipeDirection.Out);
        // An earlier helper may have gone in the middle of a lock.
        if (InputDesktop() is { } name && name != Ordinary && name != WindowsOwn) Leave(name);
        using var helper = new LockScreenHelper(incoming, outgoing);
        return helper.Show();
    }

    private static AnonymousPipeClientStream Pipe(string number, PipeDirection direction)
    {
        var handle = new IntPtr(long.Parse(number));
        // The page must not get the line to the service.
        SessionLauncher.Require(ScreenNative.SetHandleInformation(handle, 1, 0), "SetHandleInformation");
        return new AnonymousPipeClientStream(direction, new SafePipeHandle(handle, ownsHandle: true));
    }

    private int Show()
    {
        _words = ScreenChannel.Read(_fromService);
        if (_words is null) return 0;
        // An earlier helper has crashed. What ran before the lock is still for us to start again.
        if (_words.Running is { } ran) _ranBefore.UnionWith(ran);
        // Windows has ended its programs together with it.
        if (_words.Ours is { } ours) TakeOffTheList([.. ours.Where(aid => !Runs(aid))]);
        if (_words.Kind != ScreenMessageKind.show) return 0;
        new Thread(FromService) { IsBackground = true }.Start();
        try
        {
            _person = SessionLauncher.OrdinaryRights(_sessionId);
            _desktop = MakeDesktop();
            _job = MakeJob();
        }
        catch (Exception ex)
        {
            Trouble("There is no desktop of its own for the lock page", ex);
            return NotPossible;
        }

        var hand = new FrontHand(_desktop, () => InputDesktop() == _name,
            () => _page is { Ready: true } page ? (page.Program.ProcessId, page.Try) : null, text => Trouble(text, null));
        _hand = new Thread(() => hand.Run(_over)) { IsBackground = true };
        _hand.Start();

        // Asked before the page comes, so it never shows buttons that lead to nothing.
        try
        {
            using var copy = _person.Copy();
            WriteNote(copy, counts: false);
        }
        catch (Exception ex)
        {
            LetThePageHelp(ex);
        }

        for (var tries = 0; tries < MostPages && !_over.IsSet; tries++)
        {
            try
            {
                if (!OpenPage())
                {
                    if (!_over.IsSet) Trouble("The lock page did not open", null);
                    continue;
                }
                if (!_aidsStarted) StartWhatRan();
                lock (_gate) SayAids();
                var since = Stopwatch.StartNew();
                if (ShowUntilItEnds()) return 0;
                Trouble("The lock page has ended or hangs", null);
                if (since.Elapsed > PagesForgotten) tries = 0;
            }
            catch (Exception ex)
            {
                Trouble("The lock page did not come", ex);
            }
            finally
            {
                // The page has ended, hangs or isn't wanted any more: first the ordinary desktop, then the rest.
                Leave(_name);
                var page = _page;
                _page = null;
                page?.Dispose();
            }
        }
        return _over.IsSet ? 0 : PageFailed;
    }

    /// <summary>
    /// Only for the tests, so that every run has the way without the note: how many of the three get theirs before "Windows"
    /// refuses. Only an administrator can write there, and without the value there is no limit.
    /// </summary>
    private static int ReadNotesLeft()
    {
        using var key = Registry.LocalMachine.OpenSubKey(LockScreenHost.SwitchKey);
        return key?.GetValue("LockPageNotes") as int? ?? int.MaxValue;
    }

    private void WriteNote(SessionLauncher.Token rights, bool counts)
    {
        if (_notesLeft <= 0) throw new Win32Exception(50); // not supported
        rights.SetNote(_note);
        if (counts) _notesLeft--;
    }

    /// <summary>
    /// Never half: also those that run already end, and the page takes over. What ran before the lock comes back after it.
    /// Never the ordinary desktop, for nobody.
    /// </summary>
    private void LetThePageHelp(Exception? ex)
    {
        lock (_gate)
        {
            if (_pageHelps) return;
            _pageHelps = true;
            Trouble("Windows' programs for accessibility can't come to the lock page, so it helps by itself", ex);
            // Whoever had Narrator, or has just chosen it, hears the page without a further key.
            _speaks = IsNeeded(Aid.narrator) || _ours.Contains(Aid.narrator);
            foreach (var (_, aid) in _aids)
            {
                aid.End();
                aid.Dispose();
            }
            _aids.Clear();
            TakeOffTheList([.. _ours]);
            _ours.Clear();
            SayWhatToKeep();
        }
    }

    /// <summary>Also the end of the service: then its pipe ends.</summary>
    private void FromService()
    {
        try
        {
            while (ScreenChannel.Read(_fromService) is { } message)
            {
                if (message.Kind == ScreenMessageKind.show) _words = message;
                if (message.Kind is ScreenMessageKind.show or ScreenMessageKind.pin_result or ScreenMessageKind.sos_result)
                    Tell(_page, message);
            }
        }
        catch (InvalidDataException)
        {
            // Not from our service.
        }
        _over.Set();
    }

    private bool OpenPage()
    {
        var down = new AnonymousPipeServerStream(PipeDirection.Out, HandleInheritability.Inheritable);
        var up = new AnonymousPipeServerStream(PipeDirection.In, HandleInheritability.Inheritable);
        var place = IntPtr.Zero;
        Page? page = null;
        try
        {
            place = ScreenNative.OpenDesktop(_name, 0, true, GenericAll);
            SessionLauncher.Require(place != IntPtr.Zero, "OpenDesktop");
            page = new Page(SessionLauncher.StartPage(_sessionId,
                $"{LockPageProgram.Argument} {place} {down.GetClientHandleAsString()} {up.GetClientHandleAsString()}"), down, up);
        }
        catch
        {
            down.Dispose();
            up.Dispose();
            throw;
        }
        finally
        {
            // The page has its own copies now. While ours are open, neither side sees the end of the other.
            if (place != IntPtr.Zero) ScreenNative.CloseDesktop(place);
            if (page is not null)
            {
                down.DisposeLocalCopyOfClientHandle();
                up.DisposeLocalCopyOfClientHandle();
            }
        }
        _page = page;
        new Thread(() => FromPage(page)) { IsBackground = true }.Start();
        Tell(page, _words!);
        var watch = Stopwatch.StartNew();
        while (!page.Ready && watch.Elapsed < PageStarts && !page.Program.HasExited && !_over.IsSet) Thread.Sleep(20);
        return page.Ready;
    }

    /// <summary>The page belongs to the person, so what it says is checked, and anything else ends it.</summary>
    private void FromPage(Page page)
    {
        try
        {
            while (ScreenChannel.Read(page.Up) is { } message)
            {
                switch (message.Kind)
                {
                    case ScreenMessageKind.report:
                        page.InFront = message.InFront;
                        page.Try = message.Try;
                        page.Heard = true;
                        page.Ready = true;
                        break;
                    case ScreenMessageKind.pin or ScreenMessageKind.sos:
                        Tell(_toService, message);
                        break;
                    case ScreenMessageKind.aid:
                        // Not here: it may take seconds, and the page's signs of life go on.
                        ThreadPool.QueueUserWorkItem(_ => Toggle(message.Aid!.Value));
                        break;
                }
            }
        }
        catch (InvalidDataException)
        {
            page.Program.End();
        }
    }

    /// <summary>True when the service wants the page no longer, false when the page has to be made anew.</summary>
    private bool ShowUntilItEnds()
    {
        var clock = Stopwatch.StartNew();
        var said = (InFront: false, WindowsOwn: false, Disturbed: false);
        var saidAt = TimeSpan.FromSeconds(-10);
        TimeSpan last = default, looked = default;
        bool shown = false, wasElsewhere = false, byWindows = false;
        while (!_over.Wait(10))
        {
            var page = _page!;
            var now = clock.Elapsed;
            page.Silent = page.Heard ? TimeSpan.Zero : page.Silent + TimeSpan.FromMilliseconds(Math.Min(100, (now - last).TotalMilliseconds));
            page.Heard = false;
            last = now;
            if (page.Program.HasExited || page.Silent > PageIsSilent) return false;

            var input = InputDesktop();
            // When it isn't clear whose desktop it is, it isn't Windows' own.
            var windowsOwn = input == WindowsOwn;
            var ours = input == _name;
            shown |= ours;
            // Windows' own page (sign-in, Ctrl+Alt+Del) is left alone. Everything else goes back at once.
            if (!ours && !windowsOwn) ScreenNative.SwitchDesktop(_desktop);
            if (shown)
            {
                _away.Look(!ours, now, windowsOwn);
                // At its start and at its end: what was typed meanwhile may be incomplete.
                if (!ours) byWindows = windowsOwn;
                if (ours == wasElsewhere) Tell(page, new ScreenMessage(ScreenMessageKind.away) { WindowsOwn = byWindows });
                wasElsewhere = !ours;
            }
            var state = (InFront: ours && page.InFront, WindowsOwn: windowsOwn, Disturbed: _away.TooMuch(now));
            if (state != said || now - saidAt > TimeSpan.FromSeconds(1))
            {
                said = state;
                saidAt = now;
                Tell(_toService, new ScreenMessage(ScreenMessageKind.report)
                    { InFront = state.InFront, WindowsOwn = state.WindowsOwn, Disturbed = state.Disturbed });
            }
            if (now - looked > TimeSpan.FromMilliseconds(500))
            {
                looked = now;
                ForgetEndedAids();
            }
        }
        return true;
    }

    /// <summary>Null when Windows doesn't say, and <see cref="Closed"/> for one that even SYSTEM may not open: never one of Windows' own.</summary>
    private static string? InputDesktop()
    {
        var input = ScreenNative.OpenInputDesktop(0, false, 1);
        if (input == IntPtr.Zero) return Marshal.GetLastWin32Error() == AccessDenied ? Closed : null;
        var name = new StringBuilder(256);
        var read = ScreenNative.GetUserObjectInformation(input, 2, name, name.Capacity * 2, out _);
        ScreenNative.CloseDesktop(input);
        return read ? name.ToString() : null;
    }

    /// <summary>
    /// Every way out goes through here: from this desktop to the ordinary one. While Windows shows its own page it is left
    /// alone; Windows would go back to this desktop afterwards, so this waits for its end.
    /// </summary>
    private static void Leave(string desktop)
    {
        var ordinary = ScreenNative.OpenDesktop(Ordinary, 0, false, MaySwitch);
        if (ordinary == IntPtr.Zero) return;
        while (InputDesktop() is var name && (name is null or WindowsOwn || name == desktop))
        {
            if (name == desktop) ScreenNative.SwitchDesktop(ordinary);
            Thread.Sleep(20);
        }
        ScreenNative.CloseDesktop(ordinary);
    }

    /// <summary>Only SYSTEM is on its list, and for some seconds one of Windows' three programs. The person's other programs never are.</summary>
    private IntPtr MakeDesktop()
    {
        using var memory = new Memory();
        var desktop = ScreenNative.CreateDesktop(_name, IntPtr.Zero, IntPtr.Zero, 0, GenericAll,
            memory.Security(List(open: false) + "S:(ML;;NWNRNX;;;HI)"));
        SessionLauncher.Require(desktop != IntPtr.Zero, "CreateDesktop");
        return desktop;
    }

    /// <summary>Windows ends everything in it together with this helper. The page isn't in it, because it has a last thing to do.</summary>
    private static IntPtr MakeJob()
    {
        var job = ScreenNative.CreateJobObject(IntPtr.Zero, null);
        SessionLauncher.Require(job != IntPtr.Zero, "CreateJobObject");
        var limits = new ScreenNative.JobLimits { Flags = 0x2000 };
        SessionLauncher.Require(ScreenNative.SetInformationJobObject(job, 9, ref limits, Marshal.SizeOf<ScreenNative.JobLimits>()), "SetInformationJobObject");
        return job;
    }

    internal static string ProgramOf(Aid aid) => Path.Combine(Environment.SystemDirectory, aid switch
    {
        Aid.narrator => "Narrator.exe",
        Aid.magnifier => "Magnify.exe",
        _ => "osk.exe",
    });

    /// <summary>What the person had running goes on for the page, before it is shown.</summary>
    private void StartWhatRan()
    {
        _aidsStarted = true;
        foreach (var aid in Enum.GetValues<Aid>())
        {
            if (!_pageHelps && IsNeeded(aid)) Toggle(aid);
        }
    }

    private bool IsNeeded(Aid aid) => _ranBefore.Contains(aid) || Runs(aid);

    private bool Runs(Aid aid)
    {
        var running = Running(aid);
        foreach (var process in running) process.Dispose();
        return running.Count > 0;
    }

    private List<Process> Running(Aid aid)
    {
        var program = ProgramOf(aid);
        var all = new List<Process>();
        foreach (var process in Process.GetProcessesByName(Path.GetFileNameWithoutExtension(program)))
        {
            if (process.SessionId == _sessionId &&
                string.Equals(ProcessIdentityQuery.TryReadImagePath(process.Id), program, StringComparison.OrdinalIgnoreCase)) all.Add(process);
            else process.Dispose();
        }
        return all;
    }

    /// <summary>
    /// Windows lets each of the three run only once for a person, so the one on the ordinary desktop makes room. After the
    /// lock it is started there again.
    /// </summary>
    private void MakeRoom(Aid aid)
    {
        foreach (var process in Running(aid))
        {
            using (process)
            {
                if (_ranBefore.Add(aid)) SayWhatToKeep();
                process.Kill();
                process.WaitForExit(3000);
            }
        }
    }

    /// <summary>The service keeps it too, for the case that this helper crashes.</summary>
    private void SayWhatToKeep() =>
        Tell(_toService, new ScreenMessage(ScreenMessageKind.aids) { Running = [.. _ranBefore], Ours = [.. _ours] });

    private void TakeOffTheList(IReadOnlyCollection<Aid> ended)
    {
        try
        {
            WindowsAidList.TakeOff(_sessionId, ended);
        }
        catch (Exception ex)
        {
            Trouble("Windows' list of its programs for accessibility did not change", ex);
        }
    }

    /// <summary>One of ours has ended, by itself or by us.</summary>
    private void Forget(Aid aid)
    {
        TakeOffTheList([aid]);
        if (_ours.Remove(aid)) SayWhatToKeep();
    }

    private void StartAgain()
    {
        foreach (var aid in _ranBefore)
        {
            try
            {
                if (Runs(aid)) continue;
                SessionLauncher.StartAidOfPerson(_sessionId, ProgramOf(aid)).Dispose();
            }
            catch (Exception ex)
            {
                Trouble($"The {aid} did not start again after the lock", ex);
            }
        }
        _ranBefore.Clear();
    }

    private void Toggle(Aid aid)
    {
        lock (_gate)
        {
            if (_over.IsSet) return;
            if (_pageHelps)
            {
                // The page has only its own voice then. Another page after a crash goes on with it.
                if (aid == Aid.narrator) _speaks = !_speaks;
                SayAids();
                return;
            }
            try
            {
                if (_aids.Remove(aid, out var running))
                {
                    running.End();
                    running.Dispose();
                    Forget(aid);
                }
                else
                {
                    MakeRoom(aid);
                    if (_ours.Add(aid)) SayWhatToKeep();
                    SetList(open: true);
                    var opening = ++_openings;
                    var processId = 0;
                    try
                    {
                        _aids[aid] = SessionLauncher.StartAid(_person!, rights => WriteNote(rights, counts: true), ProgramOf(aid), _name, _job);
                        processId = _aids[aid].ProcessId;
                    }
                    finally
                    {
                        new Thread(() => ShutWhenItIsThere(processId, opening)) { IsBackground = true }.Start();
                    }
                }
            }
            catch (Exception ex)
            {
                Trouble($"The {aid} did not start for the lock page", ex);
                LetThePageHelp(ex);
            }
            SayAids();
        }
    }

    /// <summary>
    /// The note is on our desktop's list only while one of the three comes. Who is there stays there; afterwards nobody else
    /// can open it, whatever they carry.
    /// </summary>
    private void ShutWhenItIsThere(int processId, int opening)
    {
        var watch = Stopwatch.StartNew();
        while (processId != 0 && watch.Elapsed < AidComes && !_over.Wait(50))
        {
            if (!HasWindow(processId)) continue;
            lock (_gate) _arrived.Add(processId);
            break;
        }
        if (processId != 0) _over.Wait(AidSettles);
        lock (_gate)
        {
            // A later one comes at this moment, and shuts it itself.
            if (_over.IsSet || opening != _openings) return;
            try
            {
                SetList(open: false);
            }
            catch (Exception ex)
            {
                // With an open list the page isn't safe. The tray's page is.
                Trouble("The desktop's list did not close", ex);
                _page?.Program.End();
            }
        }
    }

    private bool HasWindow(int processId)
    {
        var there = false;
        ScreenNative.EnumDesktopWindows(_desktop, (window, _) =>
        {
            ScreenNative.GetWindowThreadProcessId(window, out var owner);
            there |= owner == processId;
            return !there;
        }, IntPtr.Zero);
        return there;
    }

    private void SetList(bool open)
    {
        using var memory = new Memory();
        uint list = 4; // DACL_SECURITY_INFORMATION; the label stays as it was made
        SessionLauncher.Require(ScreenNative.SetUserObjectSecurity(_desktop, ref list, Marshal.ReadIntPtr(memory.Security(List(open)), 8)), "SetUserObjectSecurity");
    }

    private string List(bool open) => ListWith(open ? _person!.UserSid : null, _note);

    internal static string ListWith(string? person, long note) =>
        "D:P(A;;GA;;;SY)" + (person is null ? "" : $"(XA;;GA;;;{person};({SessionLauncher.Token.NoteName} == {note}))");

    private void ForgetEndedAids()
    {
        if (!Monitor.TryEnter(_gate)) return;
        try
        {
            var ended = _aids.Where(pair => pair.Value.HasExited).Select(pair => pair.Key).ToArray();
            foreach (var late in _aids.Values.Where(aid => !aid.HasExited && !_arrived.Contains(aid.ProcessId) && HasWindow(aid.ProcessId)))
                _arrived.Add(late.ProcessId);
            // Windows has started one and then kept it off our desktop.
            if (ended.Any(aid => !_arrived.Contains(_aids[aid].ProcessId)))
            {
                LetThePageHelp(new InvalidOperationException($"it ended before it came ({string.Join(", ", ended)})"));
                SayAids();
                return;
            }
            foreach (var aid in ended)
            {
                _aids[aid].Dispose();
                _aids.Remove(aid);
                Forget(aid);
            }
            if (ended.Length > 0) SayAids();
        }
        finally
        {
            Monitor.Exit(_gate);
        }
    }

    /// <summary>With this the page shows its button for them, or its own help.</summary>
    private void SayAids() => Tell(_page, _pageHelps
        ? new ScreenMessage(ScreenMessageKind.help) { Speaks = _speaks }
        : new ScreenMessage(ScreenMessageKind.aids) { Running = [.. _aids.Keys] });

    private static void Tell(Page? page, ScreenMessage message)
    {
        if (page is not null) Tell(page.Down, message);
    }

    private static void Tell(Stream stream, ScreenMessage message)
    {
        try
        {
            ScreenChannel.Write(stream, message);
        }
        catch (Exception ex) when (ex is IOException or ObjectDisposedException or InvalidOperationException)
        {
            // The other end is gone. Whoever watches it notices that too.
        }
    }

    private void Trouble(string what, Exception? ex) =>
        Tell(_toService, new ScreenMessage(ScreenMessageKind.trouble) { Text = ex is null ? what : $"{what}: {ex.Message}" });

    public void Dispose()
    {
        _over.Set();
        _hand?.Join(1000); // it belongs to the desktop that is closed below
        lock (_gate)
        {
            foreach (var aid in _aids.Values)
            {
                aid.End();
                aid.Dispose();
            }
            TakeOffTheList(_aids.Keys);
            _aids.Clear();
            StartAgain();
        }
        _person?.Dispose();
        if (_job != IntPtr.Zero) ScreenNative.CloseHandle(_job);
        if (_desktop != IntPtr.Zero) ScreenNative.CloseDesktop(_desktop);
    }
}
