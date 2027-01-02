using System.ComponentModel;
using System.Diagnostics;
using System.IO.Pipes;
using System.Runtime.InteropServices;
using System.Security.Principal;
using System.Text;
using System.Text.Json;

/// <summary>
/// #624, only for run-windows-lock-screen.ps1 on a disposable runner. "host" runs as SYSTEM from a scheduled task and starts
/// "serve" in the person's session, also as SYSTEM: only that account may look at the lock page's desktop. "serve" answers one
/// question a line through a pipe. "switch", "hear" and "try" are programs of the person on the ordinary desktop.
/// </summary>
internal static class Screen
{
    private const uint All = 0x10000000;

    public static int Run(string[] args) => args switch
    {
        ["host", var session, var pipe] => Host(int.Parse(session), pipe),
        ["serve", var pipe] => Serve(pipe),
        ["sas"] => SecureKeys(),
        ["said"] => StartupHook.OldWordsAreGone(),
        ["closed", var seconds] => ClosedDesktop(int.Parse(seconds)),
        ["switch", var every, var seconds] => SwitchAway(int.Parse(every), int.Parse(seconds)),
        ["hear", var file, var seconds] => Hear(file, int.Parse(seconds)),
        ["reach-low", .. var rest] => Reach.Start("low", string.Join(' ', rest.Select(part => $"\"{part}\""))),
        ["ask-box-low", var seconds, var title] => Reach.StartLow($"ask-box {seconds} {title}"),
        ["ask-box", var seconds, var title] => AskWindowsForBox(int.Parse(seconds), title),
        ["reach-numbers"] => Reach.Numbers(),
        ["reach", var level, var names, var file, var end, var others] => Reach.Run(level, names, file, end, others),
        ["try", var desktop, var page] => Try(desktop, int.Parse(page)),
        _ => 64,
    };

    private static int Host(int session, string pipe)
    {
        Check(OpenProcessToken(GetCurrentProcess(), 0xF01FF, out var own), "OpenProcessToken");
        var right = new Privilege { Count = 1, Attributes = 2 };
        foreach (var name in new[] { "SeTcbPrivilege", "SeAssignPrimaryTokenPrivilege", "SeIncreaseQuotaPrivilege" })
        {
            Check(LookupPrivilegeValue(null, name, out right.Id), name);
            Check(AdjustTokenPrivileges(own, false, ref right, 0, IntPtr.Zero, IntPtr.Zero), name);
        }
        Check(DuplicateTokenEx(own, 0xF01FF, IntPtr.Zero, 2, 1, out var token), "DuplicateTokenEx");
        Check(SetTokenInformation(token, 12, ref session, 4), "the session");
        var startup = new Startup { Size = Marshal.SizeOf<Startup>(), Desktop = @"winsta0\default" };
        Check(CreateProcessAsUser(token, null, new StringBuilder($"\"{Environment.ProcessPath}\" screen serve {pipe}"), IntPtr.Zero, IntPtr.Zero,
            false, 0x08000000, IntPtr.Zero, null, ref startup, out _), "CreateProcessAsUser");
        return 0;
    }

    private static int Serve(string name)
    {
        while (true)
        {
            using var pipe = new NamedPipeServerStream(name, PipeDirection.InOut, 1);
            pipe.WaitForConnection();
            try
            {
                using var reader = new StreamReader(pipe, leaveOpen: true);
                using var writer = new StreamWriter(pipe, leaveOpen: true) { AutoFlush = true };
                if (reader.ReadLine() is not { } line) continue;
                object answer;
                try
                {
                    answer = Do(line.Split(' '));
                }
                catch (Exception ex)
                {
                    answer = new { error = ex.Message };
                }
                writer.WriteLine(JsonSerializer.Serialize(answer));
                pipe.WaitForPipeDrain();
            }
            catch (IOException)
            {
                // The question's program has gone.
            }
        }
    }

    private static object Do(string[] words) => words switch
    {
        ["input"] => new { input = InputName() },
        ["look"] => OnInput(Look),
        ["on", var desktop] => On(OpenDesktop(desktop, 0, false, All), Look),
        // Like real keys: they go to whatever desktop is in front at that moment, one after the other.
        ["type", var pause, .. var keys] => Type(int.Parse(pause), keys),
        ["press", .. var name] => OnInput(() => PressButton(string.Join(' ', name))),
        ["away", var seconds] => Away(int.Parse(seconds)),
        ["until", var what, var seconds] => Until(what, int.Parse(seconds)),
        ["program", var pid] => Describe(int.Parse(pid)),
        ["freeze", var pid] => new { done = NtSuspendProcess(Process.GetProcessById(int.Parse(pid)).Handle) == 0 },
        ["picture", .. var file] => OnInput(() => TakePicture(string.Join(' ', file))),
        ["box", var seconds] => ErrorBox(int.Parse(seconds)),
        ["box-input", var seconds, var title] => OpenBox(int.Parse(seconds), title, withInput: true),
        ["box-watch", var page, var title] => OnInput(() => WatchBox(int.Parse(page), title)),
        ["box-close", .. var title] => OnInput(() => FindWindow(null, string.Join(' ', title)) is var box && box != IntPtr.Zero ? new { there = true, closed = CloseBox(box) } : (object)new { there = false, closed = true }),
        ["box-click", var page, .. var title] => OnInput(() => ClickBeside(int.Parse(page), string.Join(' ', title))),
        ["who", var pid] => WhoIs(int.Parse(pid)),
        ["with", var pid, var desktop] => WithRightsOf(int.Parse(pid), desktop),
        ["names", .. var file] => WriteNames(string.Join(' ', file)),
        ["thread", var pid] => new { list = ListOfFirstThread(int.Parse(pid)) },
        ["click", .. var name] => OnInput(() => ClickOn(string.Join(' ', name))),
        ["seen"] => OnInput(() => PageIsSeen(click: false)),
        ["field"] => OnInput(() => PageIsSeen(click: true)),
        ["focus"] => OnInput(Focus),
        ["watch"] => WatchForNote(),
        ["watched"] => Watched(),
        ["count"] => CountStarts(),
        ["counted"] => Counted(),
        ["small"] => OnInput(MakeSmall),
        ["size", var width, var height] => OnInput(() => ChangeSize(uint.Parse(width), uint.Parse(height))),
        // Several at once, as near to each other as it goes.
        ["end", .. var pids] => End([.. pids.Select(int.Parse)]),
        _ => throw new ArgumentException($"unknown: {words[0]}"),
    };

    private static object Look()
    {
        var front = GetForegroundWindow();
        var windows = new List<object>();
        var listed = false;
        EnumDesktopWindows(IntPtr.Zero, Add, IntPtr.Zero);
        // Windows leaves an app that fills the screen out of its list, also while it is the one in front.
        if (front != IntPtr.Zero && !listed) Add(front, IntPtr.Zero);
        return new { input = InputName(), front = ProgramOf(PidOf(front)), windows };

        bool Add(IntPtr window, IntPtr _)
        {
            listed |= window == front;
            GetWindowRect(window, out var box);
            if (!IsWindowVisible(window) || box.Right - box.Left < 20 || box.Bottom - box.Top < 20) return true;
            GetWindowThreadProcessId(window, out var pid);
            var parts = new List<(string Kind, string? Text, bool On, bool Enabled)>();
            EnumChildWindows(window, (part, _) =>
            {
                var kind = new StringBuilder(256);
                GetClassName(part, kind, 256);
                parts.Add((kind.ToString().ToUpperInvariant(), Read(part), IsWindowVisible(part), IsWindowEnabled(part)));
                return true;
            }, IntPtr.Zero);
            string?[] Of(string kind, bool visible) =>
                [.. parts.Where(p => p.Kind.Contains($".{kind}.") && (p.On || !visible)).Select(p => p.Text)];
            windows.Add(new
            {
                pid, program = ProgramOf(pid), front = window == front, width = box.Right - box.Left, height = box.Bottom - box.Top,
                fields = Of("EDIT", true), words = string.Join(" | ", Of("STATIC", true)), buttons = Of("BUTTON", true),
                off = parts.Where(p => p.Kind.Contains(".BUTTON.") && p.On && !p.Enabled).Select(p => p.Text).ToArray(),
            });
            return true;
        }
    }

    /// <summary>Another resolution of the screen, on the desktop in front. 0 means that Windows has done it.</summary>
    private static object ChangeSize(uint width, uint height)
    {
        var before = new[] { GetSystemMetrics(0), GetSystemMetrics(1) };
        var mode = new Mode { Size = (ushort)Marshal.SizeOf<Mode>() };
        if (!EnumDisplaySettings(null, -1, ref mode)) return new { result = -100, before, after = before };
        (mode.Width, mode.Height, mode.Fields) = (width, height, 0x180000);
        var result = ChangeDisplaySettings(ref mode, 0);
        return new { result, before, after = new[] { GetSystemMetrics(0), GetSystemMetrics(1) } };
    }

    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    private struct Mode
    {
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 32)] public string Device;
        public ushort Spec, Driver, Size, Extra;
        public uint Fields;
        public int X, Y;
        public uint Orientation, FixedOutput;
        public short Color, Duplex, YResolution, TTOption, Collate;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 32)] public string Form;
        public ushort LogPixels;
        public uint Bits, Width, Height, Flags, Frequency, IcmMethod, IcmIntent, Media, Dither, Reserved1, Reserved2, PanningWidth, PanningHeight;
    }

    [DllImport("user32.dll", CharSet = CharSet.Unicode, EntryPoint = "EnumDisplaySettingsW")]
    private static extern bool EnumDisplaySettings(string? device, int number, ref Mode mode);
    [DllImport("user32.dll", CharSet = CharSet.Unicode, EntryPoint = "ChangeDisplaySettingsW")]
    private static extern int ChangeDisplaySettings(ref Mode mode, uint flags);

    /// <summary>Asks Windows once to make the window in front small, if it is one of the frame for Windows' apps. Closes nothing.</summary>
    private static object MakeSmall()
    {
        var front = GetForegroundWindow();
        var kind = new StringBuilder(256);
        GetClassName(front, kind, 256);
        return new { asked = kind.ToString() == "ApplicationFrameWindow" && ShowWindowAsync(front, 6) };
    }

    private static object PressButton(string name)
    {
        var done = false;
        EnumDesktopWindows(IntPtr.Zero, (window, _) =>
        {
            EnumChildWindows(window, (part, _) =>
            {
                if (done || !IsWindowVisible(part) || Read(part) != name) return true;
                done = PostMessage(part, 0x00F5, IntPtr.Zero, IntPtr.Zero);
                return true;
            }, IntPtr.Zero);
            return true;
        }, IntPtr.Zero);
        return new { done };
    }

    private static object TakePicture(string file)
    {
        // The whole screen, so its size comes from Windows and not from a window.
        var (width, height) = (GetSystemMetrics(0), GetSystemMetrics(1));
        using var picture = new System.Drawing.Bitmap(width, height);
        using (var on = System.Drawing.Graphics.FromImage(picture)) on.CopyFromScreen(0, 0, 0, 0, picture.Size);
        picture.Save(file, System.Drawing.Imaging.ImageFormat.Png);
        return new { width, height };
    }

    /// <summary>A box like Windows' own for an error, on the desktop in front and above everything there. It ends by itself.</summary>
    private static object ErrorBox(int seconds)
    {
        OpenBox(seconds, "OSRA test box", withInput: false);
        var watch = Stopwatch.StartNew();
        while (watch.Elapsed.TotalSeconds < 5)
        {
            if ((bool)OnInput(() => (object)(FindWindow(null, "OSRA test box") != IntPtr.Zero))) return new { came = true };
            Thread.Sleep(20);
        }
        return new { came = false };
    }

    private static object OpenBox(int seconds, string title, bool withInput)
    {
        var desktop = OpenInputDesktop(0, false, All);
        Check(desktop != IntPtr.Zero, "the desktop");
        new Thread(() =>
        {
            if (SetThreadDesktop(desktop))
            {
                if (withInput) mouse_event(1, 0, 0, 0, UIntPtr.Zero); // a movement by nothing: only the program with the latest input may come to the front
                _ = MessageBoxTimeout(IntPtr.Zero, "A made-up error.", title, 0x00051010, 0, seconds * 1000);
            }
            CloseDesktop(desktop);
        }) { IsBackground = true }.Start();
        return new { title };
    }

    /// <summary>
    /// For a program with the rights of ordinary ones. It can't open our desktop, but any program may ask Windows to show an error,
    /// and then Windows itself makes the box, on the desktop that is in front.
    /// </summary>
    private static int AskWindowsForBox(int seconds, string title) =>
        MessageBoxTimeout(IntPtr.Zero, "A made-up error.", title, 0x00240010, 0, seconds * 1000) == 0 ? Math.Max(1, Marshal.GetLastWin32Error()) : 0;

    /// <summary>
    /// Whose box it is, which program was in front at each change, and when the page's own program was again while the box was open
    /// (-1: not within ten seconds from the moment the box was in front). Then the box is closed, so that the next one doesn't come beside it, and "after" says when the
    /// page was in front after that. Only "back" is a return without help.
    /// </summary>
    private static object WatchBox(int page, string title)
    {
        var watch = Stopwatch.StartNew();
        var seen = new List<string>();
        var box = IntPtr.Zero;
        long? had = null;
        long came = -1, back = -1, after = -1;
        var last = "";
        object? owner = null;
        // Five seconds to come, one more to be in front, and then ten seconds in which the page can come back.
        while (had is { } from ? watch.ElapsedMilliseconds - from < 10_000 : came < 0 ? watch.ElapsedMilliseconds < 5000 : watch.ElapsedMilliseconds - came < 1000)
        {
            if (box == IntPtr.Zero && (box = FindWindow(null, title)) != IntPtr.Zero) (came, owner) = (watch.ElapsedMilliseconds, WhoIs(PidOf(box)));
            var front = GetForegroundWindow();
            var who = front == IntPtr.Zero ? "none" : front == box ? "the box" : PidOf(front) == page ? "the page" : ProgramOf(PidOf(front));
            if (who != last && seen.Count < 60) seen.Add($"{watch.ElapsedMilliseconds} ms {who}");
            last = who;
            if (who == "the box") had ??= watch.ElapsedMilliseconds;
            if (had is { } since && who == "the page") { back = watch.ElapsedMilliseconds - since; break; }
            Thread.Sleep(2);
        }
        // A box that ended by itself before its time was watched to the end is no measurement.
        var stayed = came < 0 || IsWindow(box);
        var closed = came < 0 || CloseBox(box);
        for (var end = Stopwatch.StartNew(); after < 0 && end.ElapsedMilliseconds < 5000; Thread.Sleep(2))
            if (page == 0 || PidOf(GetForegroundWindow()) == page) after = end.ElapsedMilliseconds;
        return new { came = came >= 0, had = had is not null, back, owner, stayed, closed, after, seen };
    }

    /// <summary>
    /// One real click into the PIN field while a box is open. "before" is who was in front directly before the mouse button went
    /// down, and "digits" how many the field had then (-1: it didn't answer). Only with the box in front it says what a click does.
    /// </summary>
    private static object ClickBeside(int page, string title)
    {
        var box = IntPtr.Zero;
        for (var watch = Stopwatch.StartNew(); watch.ElapsedMilliseconds < 3000; Thread.Sleep(2))
        {
            if (box == IntPtr.Zero) box = FindWindow(null, title);
            if (box != IntPtr.Zero && GetForegroundWindow() == box) break;
        }
        string Who() => GetForegroundWindow() is var front && front == IntPtr.Zero ? "none" : front == box ? "the box" : PidOf(front) == page ? "the page" : ProgramOf(PidOf(front));
        var (before, digits) = ("not clicked", -1);
        PageIsSeen(click: true, field => (digits, before) = (Read(field)?.Length ?? -1, Who()));
        return new { there = box != IntPtr.Zero && IsWindow(box), before, digits, after = Who() };
    }

    /// <summary>The account, the session and the level of a program. Some of Windows' own don't tell everything, and nothing ends because of that.</summary>
    private static object WhoIs(int pid)
    {
        var (program, session, user, mark) = ("not readable", -1, "not readable", "not readable");
        IntPtr handle = IntPtr.Zero, token = IntPtr.Zero, buffer = Marshal.AllocHGlobal(256);
        try
        {
            using var process = Process.GetProcessById(pid);
            (program, session) = (process.ProcessName, process.SessionId);
            handle = OpenProcess(0x1000, false, pid);
            if (handle != IntPtr.Zero && OpenProcessToken(handle, 8, out token))
            {
                if (GetTokenInformation(token, 25, buffer, 256, out _)) mark = new SecurityIdentifier(Marshal.ReadIntPtr(buffer)).Value;
                using var identity = new WindowsIdentity(token);
                user = identity.Name;
            }
        }
        catch (Exception)
        {
            // What was read until then is the answer.
        }
        finally
        {
            Marshal.FreeHGlobal(buffer);
            if (token != IntPtr.Zero) CloseHandle(token);
            if (handle != IntPtr.Zero) CloseHandle(handle);
        }
        return new { program, session, user, mark };
    }

    private static bool CloseBox(IntPtr box)
    {
        for (var watch = Stopwatch.StartNew(); box != IntPtr.Zero && IsWindow(box) && watch.ElapsedMilliseconds < 5000; Thread.Sleep(20))
            PostMessage(box, 0x0010, IntPtr.Zero, IntPtr.Zero);
        return box == IntPtr.Zero || !IsWindow(box);
    }

    /// <summary>
    /// With exactly the rights of that program: may it start another one, and may it open the desktop? The third answer is
    /// the check of this check: a desktop that asks for this person and this note opens. The fourth: one that asks for another
    /// number doesn't.
    /// </summary>
    private static object WithRightsOf(int pid, string desktop)
    {
        using var process = Process.GetProcessById(pid);
        Check(OpenProcessToken(process.Handle, 0x000F01FF, out var token), "OpenProcessToken");
        Check(DuplicateTokenEx(token, 0xF01FF, IntPtr.Zero, 2, 1, out var copy), "DuplicateTokenEx");
        var startup = new Startup { Size = Marshal.SizeOf<Startup>(), Desktop = @"winsta0\default" };
        var refused = CreateProcessAsUser(copy, null, new StringBuilder($"\"{Environment.ProcessPath}\" screen open {desktop}"), IntPtr.Zero, IntPtr.Zero,
            false, 0x08000000, IntPtr.Zero, null, ref startup, out _) ? 0 : Marshal.GetLastWin32Error();

        var note = NoteOf(token) ?? throw new InvalidOperationException("it has no note");
        using var person = new WindowsIdentity(token);
        IntPtr Make(string name, long number)
        {
            Check(ConvertStringSecurityDescriptorToSecurityDescriptor($"D:P(A;;GA;;;SY)(XA;;GA;;;{person.User!.Value};({NoteName} == {number}))", 1, out var list, out _), "the list");
            var security = new Security { Size = Marshal.SizeOf<Security>(), Descriptor = list };
            var made = CreateDesktop(name, IntPtr.Zero, IntPtr.Zero, 0, All, ref security);
            Check(made != IntPtr.Zero, "CreateDesktop");
            return made;
        }
        var (same, different) = (Make("with-the-note", note), Make("with-another-note", note - 1));
        Check(ImpersonateLoggedOnUser(copy), "ImpersonateLoggedOnUser");
        int ours, noted, another;
        try
        {
            ours = OpenDesktop(desktop, 0, false, 0x0001) != IntPtr.Zero ? 0 : Marshal.GetLastWin32Error();
            noted = OpenDesktop("with-the-note", 0, false, 0x0001) != IntPtr.Zero ? 0 : Marshal.GetLastWin32Error();
            another = OpenDesktop("with-another-note", 0, false, 0x0001) != IntPtr.Zero ? 0 : Marshal.GetLastWin32Error();
        }
        finally
        {
            if (!RevertToSelf()) Environment.FailFast("RevertToSelf");
        }
        CloseDesktop(same);
        CloseDesktop(different);
        return new { refused, ours, noted, another };
    }

    private const string NoteName = "OSRA://LOCKPAGE";

    /// <summary>The number that the service has written on a program's rights, or null.</summary>
    private static long? NoteOf(IntPtr token)
    {
        _ = NtQuerySecurityAttributesToken(token, IntPtr.Zero, 0, IntPtr.Zero, 0, out var size);
        if (size < 16) return null;
        var all = Marshal.AllocHGlobal(size);
        try
        {
            if (NtQuerySecurityAttributesToken(token, IntPtr.Zero, 0, all, size, out _) != 0) return null;
            var first = Marshal.ReadIntPtr(all, 8);
            for (var i = 0; i < Marshal.ReadInt32(all, 4); i++)
            {
                var one = first + i * 40;
                if (Marshal.PtrToStringUni(Marshal.ReadIntPtr(one, 8), (ushort)Marshal.ReadInt16(one) / 2) == NoteName)
                    return Marshal.ReadInt64(Marshal.ReadIntPtr(one, 32));
            }
            return null;
        }
        finally
        {
            Marshal.FreeHGlobal(all);
        }
    }

    /// <summary>Who may do what with the program's first thread. It has a list of its own beside the program's.</summary>
    private static string ListOfFirstThread(int pid)
    {
        using var process = Process.GetProcessById(pid);
        var first = process.Threads.Cast<ProcessThread>().MinBy(thread => thread.StartTime)!.Id;
        var handle = OpenThread(0x20000, false, first);
        Check(handle != IntPtr.Zero, "OpenThread");
        var place = Marshal.AllocHGlobal(4096);
        Check(GetKernelObjectSecurity(handle, 0x14, place, 4096, out _), "GetKernelObjectSecurity");
        Check(ConvertSecurityDescriptorToStringSecurityDescriptor(place, 1, 0x14, out var text, out _), "the list as text");
        Marshal.FreeHGlobal(place);
        CloseHandle(handle);
        return Marshal.PtrToStringUni(text)!;
    }

    /// <summary>
    /// From now on the names of the lock page's desktops stand in this file as soon as each one exists. Nobody else can ask
    /// Windows for them, and a program that wants to open one has to know its name.
    /// </summary>
    private static object WriteNames(string file)
    {
        File.WriteAllText(file, "");
        new Thread(() =>
        {
            using var writer = new StreamWriter(new FileStream(file, FileMode.Append, FileAccess.Write, FileShare.ReadWrite)) { AutoFlush = true };
            var known = new HashSet<string>();
            while (true)
            {
                EnumDesktops(GetProcessWindowStation(), (name, _) =>
                {
                    if (name.StartsWith("osra-", StringComparison.Ordinal) && known.Add(name)) writer.WriteLine(name);
                    return true;
                }, IntPtr.Zero);
                Thread.Sleep(5);
            }
        }) { IsBackground = true }.Start();
        return new { done = true };
    }

    /// <summary>
    /// Whether a person sees the page at its middle, its corners, the middle of its lower edge and its PIN field, and which programs
    /// are there instead. A click goes to the field only when nothing lies over it.
    /// </summary>
    private static object PageIsSeen(bool click, Action<IntPtr>? justBefore = null)
    {
        var (page, field) = (IntPtr.Zero, IntPtr.Zero);
        EnumDesktopWindows(IntPtr.Zero, (window, _) =>
        {
            if (page != IntPtr.Zero || !IsWindowVisible(window) || ProgramOf(PidOf(window)) != "OSRA") return true;
            EnumChildWindows(window, (part, _) =>
            {
                var kind = new StringBuilder(256);
                GetClassName(part, kind, 256);
                if (!IsWindowVisible(part) || !kind.ToString().Contains(".EDIT.", StringComparison.OrdinalIgnoreCase)) return true;
                (page, field) = (window, part);
                return false;
            }, IntPtr.Zero);
            return true;
        }, IntPtr.Zero);
        if (page == IntPtr.Zero) return new { page = false, all = false, others = Array.Empty<string>(), clicked = false };
        GetWindowRect(page, out var box);
        GetWindowRect(field, out var pin);
        var middle = new Place { X = (pin.Left + pin.Right) / 2, Y = (pin.Top + pin.Bottom) / 2 };
        int across = (box.Left + box.Right) / 2, down = (box.Top + box.Bottom) / 2;
        var others = new[] { (across, down), (across, box.Bottom - 10), (box.Left + 10, box.Top + 10), (box.Right - 10, box.Top + 10),
                (box.Left + 10, box.Bottom - 10), (box.Right - 10, box.Bottom - 10), (middle.X, middle.Y) }
            .Select(at => PidOf(WindowFromPoint(new Place { X = at.Item1, Y = at.Item2 }))).Where(pid => pid != PidOf(page)).Select(ProgramOf).ToArray();
        var clicked = click && WindowFromPoint(middle) == field && SetCursorPos(middle.X, middle.Y);
        if (clicked)
        {
            Thread.Sleep(80);
            justBefore?.Invoke(field);
            mouse_event(2, 0, 0, 0, UIntPtr.Zero);
            Thread.Sleep(60);
            mouse_event(4, 0, 0, 0, UIntPtr.Zero);
            Thread.Sleep(200);
        }
        return new { page = true, all = others.Length == 0, others, clicked };
    }

    [StructLayout(LayoutKind.Sequential)] private struct Place { public int X, Y; }
    [DllImport("user32.dll")] private static extern IntPtr WindowFromPoint(Place at);

    /// <summary>A real click with the mouse, in the middle of the button with these words.</summary>
    private static object ClickOn(string name)
    {
        var (done, on) = (false, false);
        EnumDesktopWindows(IntPtr.Zero, (window, _) =>
        {
            EnumChildWindows(window, (part, _) =>
            {
                // Only a button: a PIN field with one digit in it has the same text as the key for that digit.
                if (done || !IsWindowVisible(part) || !IsButton(part) || Read(part) != name) return true;
                GetWindowRect(part, out var box);
                on = IsWindowEnabled(part);
                done = SetCursorPos((box.Left + box.Right) / 2, (box.Top + box.Bottom) / 2);
                return true;
            }, IntPtr.Zero);
            return true;
        }, IntPtr.Zero);
        if (!done) return new { done, on };
        Thread.Sleep(80);
        mouse_event(2, 0, 0, 0, UIntPtr.Zero);
        Thread.Sleep(60);
        mouse_event(4, 0, 0, 0, UIntPtr.Zero);
        Thread.Sleep(60);
        return new { done, on };
    }

    /// <summary>Which part of the window in front gets the keys.</summary>
    private static object Focus()
    {
        var state = new ThreadState { Size = Marshal.SizeOf<ThreadState>() };
        GetGUIThreadInfo(GetWindowThreadProcessId(GetForegroundWindow(), out _), ref state);
        var kind = new StringBuilder(256);
        GetClassName(state.Focus, kind, 256);
        var field = kind.ToString().Contains("EDIT", StringComparison.OrdinalIgnoreCase);
        return new { field, text = field ? "" : Read(state.Focus) };
    }

    private static readonly HashSet<string> Carriers = [];
    private static Thread? _watcher;
    private static volatile bool _watching;

    /// <summary>From now on: the name of every program that has the note.</summary>
    private static object WatchForNote()
    {
        lock (Carriers) Carriers.Clear();
        _watching = true;
        _watcher = new Thread(() =>
        {
            while (_watching)
            {
                foreach (var process in Process.GetProcesses())
                    using (process)
                    {
                        var handle = OpenProcess(0x1000, false, process.Id);
                        if (handle == IntPtr.Zero) continue;
                        if (OpenProcessToken(handle, 10, out var token))
                        {
                            if (NoteOf(token) is not null) lock (Carriers) Carriers.Add(process.ProcessName);
                            CloseHandle(token);
                        }
                        CloseHandle(handle);
                    }
                Thread.Sleep(20);
            }
        }) { IsBackground = true };
        _watcher.Start();
        return new { done = true };
    }

    private static object Watched()
    {
        _watching = false;
        _watcher?.Join(10_000);
        lock (Carriers) return new { programs = Carriers.Order().ToArray() };
    }

    private static readonly Dictionary<(int, DateTime), bool> Starts = [];

    /// <summary>
    /// From now on: every one of Windows' three programs that was started on the lock page's desktop, and whether Windows says
    /// that it may start no other one. Asked here from outside, so it doesn't rest on the helper's own check.
    /// </summary>
    private static object CountStarts()
    {
        new Thread(() =>
        {
            while (true)
            {
                foreach (var process in new[] { "osk", "Narrator", "Magnify" }.SelectMany(Process.GetProcessesByName))
                    using (process)
                    {
                        try
                        {
                            var key = (process.Id, process.StartTime);
                            lock (Starts) if (Starts.ContainsKey(key)) continue;
                            if (!DesktopOf(process.Handle).Contains("osra-", StringComparison.OrdinalIgnoreCase)) continue;
                            var alone = GetProcessMitigationPolicy(process.Handle, 13, out var rule, 4) && (rule & 1) != 0;
                            lock (Starts) Starts[key] = alone;
                        }
                        catch (Exception ex) when (ex is ArgumentException or InvalidOperationException or System.ComponentModel.Win32Exception)
                        {
                            // It has just ended.
                        }
                    }
                Thread.Sleep(20);
            }
        }) { IsBackground = true }.Start();
        return new { done = true };
    }

    private static object Counted()
    {
        lock (Starts) return new { starts = Starts.Count, alone = Starts.Values.Count(alone => alone) };
    }

    /// <summary>On which desktop it was started.</summary>
    private static string DesktopOf(IntPtr process)
    {
        var buffer = Marshal.AllocHGlobal(48);
        try
        {
            Check(NtQueryInformationProcess(process, 0, buffer, 48, out _) == 0, "NtQueryInformationProcess");
            var parameters = ReadPointer(process, Marshal.ReadIntPtr(buffer, 8) + 0x20);
            var bytes = new byte[(ushort)ReadPointer(process, parameters + 0xC0)];
            Check(ReadProcessMemory(process, ReadPointer(process, parameters + 0xC8), bytes, bytes.Length, out _), "its desktop");
            return Encoding.Unicode.GetString(bytes);
        }
        finally
        {
            Marshal.FreeHGlobal(buffer);
        }
    }

    private static object Type(int pause, string[] keys)
    {
        foreach (var chord in keys)
        {
            var codes = chord.Split('+').Select(code => Convert.ToByte(code, 16)).ToArray();
            OnInput(() =>
            {
                foreach (var code in codes) keybd_event(code, 0, 0, UIntPtr.Zero);
                foreach (var code in codes.Reverse()) keybd_event(code, 0, 2, UIntPtr.Zero);
                return codes;
            });
            Thread.Sleep(pause);
        }
        return new { keys = keys.Length };
    }

    /// <summary>For how long the lock page's desktop is not in front, looked at each few milliseconds.</summary>
    private static object Away(int seconds)
    {
        var watch = Stopwatch.StartNew();
        double last = 0, sum = 0, longest = 0, run = 0;
        var times = 0;
        while (watch.Elapsed.TotalSeconds < seconds)
        {
            var ours = InputName().StartsWith("osra-", StringComparison.Ordinal);
            var now = watch.Elapsed.TotalMilliseconds;
            if (!ours)
            {
                if (run == 0) times++;
                run += now - last;
                sum += now - last;
                longest = Math.Max(longest, run);
            }
            else run = 0;
            last = now;
            // Not longer: the page is back within some milliseconds.
            Thread.Sleep(0);
        }
        return new { times, sum = (int)sum, longest = (int)longest };
    }

    /// <summary>"Default", or the beginning of another name. How many milliseconds it took, or -1.</summary>
    private static object Until(string name, int seconds)
    {
        var watch = Stopwatch.StartNew();
        while (watch.Elapsed.TotalSeconds < seconds)
        {
            if (InputName().StartsWith(name, StringComparison.Ordinal)) return new { took = (int)watch.ElapsedMilliseconds };
            Thread.Sleep(5);
        }
        return new { took = -1 };
    }

    private static object End(int[] pids)
    {
        var programs = pids.Select(pid => Process.GetProcessById(pid)).ToArray();
        foreach (var program in programs) program.Kill();
        foreach (var program in programs) program.WaitForExit(5000);
        return Until("Default", 30);
    }

    /// <summary>With which rights and which variables a program runs, and what it has loaded.</summary>
    private static object Describe(int pid)
    {
        using var process = Process.GetProcessById(pid);
        Check(OpenProcessToken(process.Handle, 10, out var token), "OpenProcessToken");
        using var identity = new WindowsIdentity(token);
        var buffer = Marshal.AllocHGlobal(1024);
        Check(GetTokenInformation(token, 25, buffer, 1024, out _), "the mark");
        var mark = new SecurityIdentifier(Marshal.ReadIntPtr(buffer)).Value;
        Check(GetTokenInformation(token, 26, buffer, 1024, out _), "the right of assistive programs");
        var assistive = Marshal.ReadInt32(buffer) != 0;
        Check(GetProcessMitigationPolicy(process.Handle, 8, out var signed, 4), "GetProcessMitigationPolicy");
        // Both of this program's packages are 64-bit, and so are these places.
        Check(NtQueryInformationProcess(process.Handle, 0, buffer, 48, out _) == 0, "NtQueryInformationProcess");
        var parameters = ReadPointer(process.Handle, Marshal.ReadIntPtr(buffer, 8) + 0x20);
        var environment = ReadPointer(process.Handle, parameters + 0x80);
        var bytes = new byte[(int)ReadPointer(process.Handle, parameters + 0x3F0)];
        Check(ReadProcessMemory(process.Handle, environment, bytes, bytes.Length, out _), "its variables");
        Marshal.FreeHGlobal(buffer);
        return new
        {
            user = identity.Name, note = NoteOf(token) is not null, mark, assistive, onlyMicrosoft = (signed & 1) != 0,
            administrator = new WindowsPrincipal(identity).IsInRole(WindowsBuiltInRole.Administrator),
            variables = Encoding.Unicode.GetString(bytes).Split('\0', StringSplitOptions.RemoveEmptyEntries)
                .Where(line => line.IndexOf('=') > 0).Select(line => line[..line.IndexOf('=')]).ToArray(),
            libraries = process.Modules.Cast<ProcessModule>().Select(module => module.FileName).ToArray(),
        };
    }

    private static nint ReadPointer(IntPtr process, nint place)
    {
        var value = new byte[8];
        Check(ReadProcessMemory(process, place, value, 8, out _), "ReadProcessMemory");
        return (nint)BitConverter.ToInt64(value);
    }

    // ---- the person's own programs ----

    /// <summary>
    /// Ends with how often it came through. Windows refuses some switches, so each one is tried for up to two seconds; when
    /// none came through, it ends with 1000 and Windows' own number for the last refusal.
    /// </summary>
    private static int SwitchAway(int every, int seconds)
    {
        var ordinary = OpenDesktop("Default", 0, false, 0x0100);
        var watch = Stopwatch.StartNew();
        var (through, refused) = (0, 0);
        do
        {
            var tries = Stopwatch.StartNew();
            bool done;
            while (!(done = SwitchDesktop(ordinary)))
            {
                refused = Marshal.GetLastWin32Error();
                if (tries.ElapsedMilliseconds > Math.Min(every, 2000) && every > 1 || tries.ElapsedMilliseconds > 2000) break;
                Thread.Sleep(5);
            }
            if (done) through++;
            Thread.Sleep(every);
        }
        while (watch.Elapsed.TotalSeconds < seconds);
        return through > 0 ? through : 1000 + refused;
    }

    /// <summary>A desktop of the person's own that nobody else may open, not even SYSTEM, and it is in front.</summary>
    private static int ClosedDesktop(int seconds)
    {
        Check(ConvertStringSecurityDescriptorToSecurityDescriptor("D:P(D;;GA;;;SY)(A;;GA;;;WD)", 1, out var list, out _), "the list");
        var security = new Security { Size = Marshal.SizeOf<Security>(), Descriptor = list };
        var desktop = CreateDesktop("somebody-elses", IntPtr.Zero, IntPtr.Zero, 0, All, ref security);
        Check(desktop != IntPtr.Zero, "CreateDesktop");
        // The person may switch from the ordinary desktop, so that one comes first.
        var ordinary = OpenDesktop("Default", 0, false, 0x0100);
        var watch = Stopwatch.StartNew();
        var done = false;
        while (watch.Elapsed.TotalSeconds < seconds && !done)
        {
            SwitchDesktop(ordinary);
            done = SwitchDesktop(desktop);
        }
        Console.WriteLine($"switched {done}");
        Thread.Sleep(TimeSpan.FromSeconds(seconds) - watch.Elapsed is var rest && rest > TimeSpan.Zero ? rest : TimeSpan.Zero);
        // Where nobody has taken the front back meanwhile, the ordinary desktop comes again.
        if (InputName() == "somebody-elses") SwitchDesktop(ordinary);
        return done ? 0 : 1;
    }

    /// <summary>Ctrl+Alt+Del, which Windows takes only from a service or the like. From a scheduled task of SYSTEM.</summary>
    private static int SecureKeys()
    {
        SendSAS(false);
        return 0;
    }

    /// <summary>Writes a line for each key that Windows tells it of.</summary>
    private static int Hear(string file, int seconds)
    {
        Hook heard = (code, message, data) =>
        {
            if (code >= 0 && message == 0x100) File.AppendAllText(file, $"{Marshal.ReadInt32(data):X2}\n");
            return CallNextHookEx(IntPtr.Zero, code, message, data);
        };
        Check(SetWindowsHookEx(13, heard, GetModuleHandle(null), 0) != IntPtr.Zero, "SetWindowsHookEx");
        File.AppendAllText(file, "ready\n");
        var timer = SetTimer(IntPtr.Zero, 0, 200, IntPtr.Zero);
        var watch = Stopwatch.StartNew();
        while (watch.Elapsed.TotalSeconds < seconds && GetMessage(out var message, IntPtr.Zero, 0, 0) > 0) DispatchMessage(ref message);
        KillTimer(IntPtr.Zero, timer);
        GC.KeepAlive(heard);
        return 0;
    }

    /// <summary>What Windows allows another program of the same person. Each line has to be a no.</summary>
    private static int Try(string desktop, int page)
    {
        // PowerShell runs with an administrator's right to debug every program. Other programs don't.
        Check(OpenProcessToken(GetCurrentProcess(), 0x28, out var own), "OpenProcessToken");
        var none = default(Privilege);
        Check(AdjustTokenPrivileges(own, true, ref none, 0, IntPtr.Zero, IntPtr.Zero), "AdjustTokenPrivileges");
        Say("open the desktop to look at it", OpenDesktop(desktop, 0, false, 0x0001));
        Say("open the desktop to put a window on it", OpenDesktop(desktop, 0, false, 0x0002));
        Say("open the desktop to hear its keys", OpenDesktop(desktop, 0, false, 0x0008));
        Say("change who may open the desktop", OpenDesktop(desktop, 0, false, 0x40000));
        Say("read the page's memory", OpenProcess(0x0010, false, page));
        Say("write into the page", OpenProcess(0x0028, false, page));
        Say("end the page", OpenProcess(0x0001, false, page));
        Say("stop the page", OpenProcess(0x0800, false, page));
        Say("change who has these rights", OpenProcess(0x40000, false, page));
        return 0;

        static void Say(string what, IntPtr handle) =>
            Console.WriteLine($"{(handle == IntPtr.Zero ? "no" : "YES")}: {what}{(handle == IntPtr.Zero ? $" ({Marshal.GetLastWin32Error()})" : "")}");
    }

    // ---- Windows ----

    private static string InputName()
    {
        var input = OpenInputDesktop(0, false, 1);
        if (input == IntPtr.Zero) return "(Windows' own)";
        var name = new StringBuilder(256);
        GetUserObjectInformation(input, 2, name, 512, out _);
        CloseDesktop(input);
        return name.ToString();
    }

    private static object OnInput(Func<object> what) => On(OpenInputDesktop(0, false, All), what);

    private static object On(IntPtr desktop, Func<object> what)
    {
        Check(desktop != IntPtr.Zero, "the desktop");
        object? answer = null;
        Exception? wrong = null;
        var thread = new Thread(() =>
        {
            try
            {
                Check(SetThreadDesktop(desktop), "SetThreadDesktop");
                answer = what();
            }
            catch (Exception ex)
            {
                wrong = ex;
            }
        });
        thread.Start();
        thread.Join();
        CloseDesktop(desktop);
        return wrong is null ? answer! : throw wrong;
    }

    private static bool IsButton(IntPtr window)
    {
        var kind = new StringBuilder(256);
        GetClassName(window, kind, 256);
        return kind.ToString().Contains("BUTTON", StringComparison.OrdinalIgnoreCase);
    }

    private static string? Read(IntPtr window)
    {
        // With a limit, because a page that hangs must not hang the test. No answer is not the same as an empty field.
        var text = new StringBuilder(1000);
        return SendMessageTimeout(window, 0x000D, 1000, text, 2, 1000, out _) == 0 ? null : text.ToString();
    }

    private static int PidOf(IntPtr window)
    {
        GetWindowThreadProcessId(window, out var pid);
        return pid;
    }

    private static string ProgramOf(int pid)
    {
        try
        {
            using var process = Process.GetProcessById(pid);
            return process.ProcessName;
        }
        catch (ArgumentException)
        {
            return "";
        }
    }

    private static void Check(bool done, string what)
    {
        if (!done) throw new Win32Exception(Marshal.GetLastWin32Error(), $"{what}: {new Win32Exception(Marshal.GetLastWin32Error()).Message}");
    }

    private delegate bool Found(IntPtr window, IntPtr unused);
    private delegate IntPtr Hook(int code, nint message, IntPtr data);

    [StructLayout(LayoutKind.Sequential)] private struct Box { public int Left, Top, Right, Bottom; }
    [StructLayout(LayoutKind.Sequential)] private struct Message { public IntPtr Window; public uint Kind; public nint First, Second; public uint Time; public int X, Y; }
    [StructLayout(LayoutKind.Sequential, Pack = 4)] private struct Privilege { public int Count; public long Id; public int Attributes; }
    [StructLayout(LayoutKind.Sequential)] private struct Program { public IntPtr Process, Thread; public int ProcessId, ThreadId; }

    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    private struct Startup
    {
        public int Size;
        public string? Reserved, Desktop, Title;
        public int X, Y, Width, Height, WideChars, HighChars, Fill, Flags;
        public short Show, Reserved2;
        public IntPtr Reserved3, Input, Output, Error;
    }

    [StructLayout(LayoutKind.Sequential)] private struct Security { public int Size; public IntPtr Descriptor; public int Inherit; }

    [StructLayout(LayoutKind.Sequential)] private struct ThreadState { public int Size, Flags; public IntPtr Active, Focus, Capture, Menu, Move, Caret; public Box Place; }
    [UnmanagedFunctionPointer(CallingConvention.Winapi, CharSet = CharSet.Unicode)] private delegate bool Named(string name, IntPtr unused);
    [DllImport("user32.dll", CharSet = CharSet.Unicode, EntryPoint = "EnumDesktopsW")] private static extern bool EnumDesktops(IntPtr station, Named found, IntPtr unused);
    [DllImport("user32.dll")] private static extern IntPtr GetProcessWindowStation();
    [DllImport("user32.dll")] private static extern bool GetGUIThreadInfo(uint thread, ref ThreadState state);
    [DllImport("user32.dll")] private static extern bool SetCursorPos(int x, int y);
    [DllImport("user32.dll")] private static extern void mouse_event(uint flags, int x, int y, uint data, UIntPtr extra);
    [DllImport("ntdll.dll")]
    private static extern int NtQuerySecurityAttributesToken(IntPtr token, IntPtr names, int count, IntPtr value, int size, out int needed);
    [DllImport("kernel32.dll", SetLastError = true)] private static extern IntPtr OpenThread(uint access, bool inherit, int id);
    [DllImport("advapi32.dll", SetLastError = true)] private static extern bool GetKernelObjectSecurity(IntPtr handle, uint what, IntPtr value, int size, out int needed);
    [DllImport("advapi32.dll", SetLastError = true, CharSet = CharSet.Unicode, EntryPoint = "ConvertSecurityDescriptorToStringSecurityDescriptorW")]
    private static extern bool ConvertSecurityDescriptorToStringSecurityDescriptor(IntPtr descriptor, int revision, uint what, out IntPtr text, out int length);
    [DllImport("sas.dll")] private static extern void SendSAS(bool asUser);
    [DllImport("kernel32.dll")] private static extern bool CloseHandle(IntPtr handle);
    [DllImport("advapi32.dll", SetLastError = true, CharSet = CharSet.Unicode, EntryPoint = "ConvertStringSecurityDescriptorToSecurityDescriptorW")]
    private static extern bool ConvertStringSecurityDescriptorToSecurityDescriptor(string text, int revision, out IntPtr descriptor, out int size);
    [DllImport("user32.dll", SetLastError = true, CharSet = CharSet.Unicode, EntryPoint = "CreateDesktopW")]
    private static extern IntPtr CreateDesktop(string name, IntPtr device, IntPtr mode, uint flags, uint access, ref Security security);
    [DllImport("user32.dll", CharSet = CharSet.Unicode, EntryPoint = "MessageBoxTimeoutW", SetLastError = true)]
    private static extern int MessageBoxTimeout(IntPtr owner, string text, string title, uint kind, short language, int milliseconds);
    [DllImport("user32.dll")] private static extern bool IsWindow(IntPtr window);
    [DllImport("user32.dll", CharSet = CharSet.Unicode, EntryPoint = "FindWindowW")] private static extern IntPtr FindWindow(string? kind, string title);
    [DllImport("user32.dll")] private static extern int GetSystemMetrics(int what);
    [DllImport("advapi32.dll", SetLastError = true)] private static extern bool ImpersonateLoggedOnUser(IntPtr token);
    [DllImport("advapi32.dll")] private static extern bool RevertToSelf();
    [DllImport("kernel32.dll")] private static extern IntPtr GetCurrentProcess();
    [DllImport("kernel32.dll", SetLastError = true)] private static extern IntPtr OpenProcess(uint access, bool inherit, int pid);
    [DllImport("kernel32.dll", SetLastError = true)] private static extern bool ReadProcessMemory(IntPtr process, nint place, byte[] value, nint size, out nint read);
    [DllImport("kernel32.dll", SetLastError = true)] private static extern bool GetProcessMitigationPolicy(IntPtr process, int policy, out uint value, nint size);
    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, EntryPoint = "GetModuleHandleW")] private static extern IntPtr GetModuleHandle(string? name);
    [DllImport("ntdll.dll")] private static extern int NtSuspendProcess(IntPtr process);
    [DllImport("ntdll.dll")] private static extern int NtQueryInformationProcess(IntPtr process, int kind, IntPtr value, int size, out int needed);
    [DllImport("advapi32.dll", SetLastError = true)] private static extern bool OpenProcessToken(IntPtr process, uint access, out IntPtr token);
    [DllImport("advapi32.dll", SetLastError = true)] private static extern bool GetTokenInformation(IntPtr token, int kind, IntPtr value, int size, out int needed);
    [DllImport("advapi32.dll", SetLastError = true)] private static extern bool SetTokenInformation(IntPtr token, int kind, ref int value, int size);
    [DllImport("advapi32.dll", SetLastError = true)] private static extern bool DuplicateTokenEx(IntPtr token, uint access, IntPtr attributes, int level, int type, out IntPtr copy);
    [DllImport("advapi32.dll", SetLastError = true, CharSet = CharSet.Unicode, EntryPoint = "LookupPrivilegeValueW")] private static extern bool LookupPrivilegeValue(string? system, string name, out long id);
    [DllImport("advapi32.dll", SetLastError = true)] private static extern bool AdjustTokenPrivileges(IntPtr token, bool none, ref Privilege right, int size, IntPtr before, IntPtr needed);
    [DllImport("advapi32.dll", SetLastError = true, CharSet = CharSet.Unicode, EntryPoint = "CreateProcessAsUserW")]
    private static extern bool CreateProcessAsUser(IntPtr token, string? program, StringBuilder line, IntPtr processAttributes, IntPtr threadAttributes,
        bool inherit, uint flags, IntPtr environment, string? directory, ref Startup startup, out Program started);

    [DllImport("user32.dll", SetLastError = true, CharSet = CharSet.Unicode, EntryPoint = "OpenDesktopW")] private static extern IntPtr OpenDesktop(string name, uint flags, bool inherit, uint access);
    [DllImport("user32.dll", SetLastError = true)] private static extern IntPtr OpenInputDesktop(uint flags, bool inherit, uint access);
    [DllImport("user32.dll", SetLastError = true)] private static extern bool SwitchDesktop(IntPtr desktop);
    [DllImport("user32.dll", SetLastError = true)] private static extern bool SetThreadDesktop(IntPtr desktop);
    [DllImport("user32.dll")] private static extern bool CloseDesktop(IntPtr desktop);
    [DllImport("user32.dll", SetLastError = true, CharSet = CharSet.Unicode, EntryPoint = "GetUserObjectInformationW")] private static extern bool GetUserObjectInformation(IntPtr handle, int index, StringBuilder text, int bytes, out int needed);
    [DllImport("user32.dll")] private static extern bool ShowWindowAsync(IntPtr window, int how);
    [DllImport("user32.dll")] private static extern bool EnumDesktopWindows(IntPtr desktop, Found found, IntPtr unused);
    [DllImport("user32.dll")] private static extern bool EnumChildWindows(IntPtr parent, Found found, IntPtr unused);
    [DllImport("user32.dll")] private static extern bool GetWindowRect(IntPtr window, out Box box);
    [DllImport("user32.dll")] private static extern bool IsWindowVisible(IntPtr window);
    [DllImport("user32.dll")] private static extern bool IsWindowEnabled(IntPtr window);
    [DllImport("user32.dll")] private static extern uint GetWindowThreadProcessId(IntPtr window, out int pid);
    [DllImport("user32.dll")] private static extern IntPtr GetForegroundWindow();
    [DllImport("user32.dll", CharSet = CharSet.Unicode, EntryPoint = "GetClassNameW")] private static extern int GetClassName(IntPtr window, StringBuilder name, int length);
    [DllImport("user32.dll", CharSet = CharSet.Unicode, EntryPoint = "SendMessageTimeoutW")] private static extern IntPtr SendMessageTimeout(IntPtr window, uint message, nint first, StringBuilder text, uint flags, uint milliseconds, out nint result);
    [DllImport("user32.dll", EntryPoint = "PostMessageW")] private static extern bool PostMessage(IntPtr window, uint message, IntPtr first, IntPtr second);
    [DllImport("user32.dll")] private static extern void keybd_event(byte key, byte scan, uint flags, UIntPtr extra);
    [DllImport("user32.dll", SetLastError = true, EntryPoint = "SetWindowsHookExW")] private static extern IntPtr SetWindowsHookEx(int kind, Hook hook, IntPtr module, uint thread);
    [DllImport("user32.dll")] private static extern IntPtr CallNextHookEx(IntPtr hook, int code, nint message, IntPtr data);
    [DllImport("user32.dll", EntryPoint = "GetMessageW")] private static extern int GetMessage(out Message message, IntPtr window, uint first, uint last);
    [DllImport("user32.dll", EntryPoint = "DispatchMessageW")] private static extern IntPtr DispatchMessage(ref Message message);
    [DllImport("user32.dll")] private static extern nint SetTimer(IntPtr window, nint id, uint milliseconds, IntPtr unused);
    [DllImport("user32.dll")] private static extern bool KillTimer(IntPtr window, nint id);
}
