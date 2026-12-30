using System.Drawing;
using System.Runtime.InteropServices;
using System.Text;

namespace FamilyShield.Agent.Services;

/// <summary>What Windows says about the screens and about the window that a person sees at a point. For the lock page.</summary>
internal static class ScreenFront
{
    private const uint NoSizeNoMoveNoActivate = 0x0001 | 0x0002 | 0x0010;
    private const int CloakedByShell = 2;
    private static readonly IntPtr Topmost = new(-1);

    // A parent may need them to type the PIN or to read the page. They lie over every page and never take the front.
    private static readonly string[] Helpers = ["osk.exe", "Narrator.exe", "Magnify.exe"];
    private const string TouchKeyboard = "TextInputHost.exe";
    private static readonly string[] Menus = ["StartMenuExperienceHost.exe", "SearchHost.exe"];

    /// <summary>Every screen, the main one first. Asked anew each time: a screen may be connected, turned or changed at any moment.</summary>
    public static IReadOnlyList<Rectangle> Areas()
    {
        var areas = new List<Rectangle>();
        EnumDisplayMonitors(IntPtr.Zero, IntPtr.Zero, (monitor, _, _, _) =>
        {
            var info = new MonitorInfo { Size = Marshal.SizeOf<MonitorInfo>() };
            if (GetMonitorInfo(monitor, ref info))
            {
                var area = Rectangle.FromLTRB(info.Monitor.Left, info.Monitor.Top, info.Monitor.Right, info.Monitor.Bottom);
                if ((info.Flags & 1) != 0) areas.Insert(0, area);
                else areas.Add(area);
            }
            return true;
        }, IntPtr.Zero);
        return areas;
    }

    /// <summary>False while Windows shows its own page: sign-in, Ctrl+Alt+Del, or a question about administrator rights.</summary>
    public static bool IsOurDesktop()
    {
        var input = OpenInputDesktop(0, false, 0x0001);
        if (input == IntPtr.Zero) return false;
        try
        {
            return Name(input) is { } name && name == Name(GetThreadDesktop(GetCurrentThreadId()));
        }
        finally
        {
            CloseDesktop(input);
        }

        static string? Name(IntPtr desktop)
        {
            var name = new StringBuilder(256);
            return GetUserObjectInformation(desktop, 2, name, name.Capacity * 2, out _) ? name.ToString() : null;
        }
    }

    /// <summary>
    /// True when this program may not even look at the desktop in front. Windows' own pages are such; another program's
    /// desktop can be one too, so only the service can say which it is.
    /// </summary>
    public static bool IsClosedToUs()
    {
        var input = OpenInputDesktop(0, false, 0x0001);
        if (input == IntPtr.Zero) return true;
        CloseDesktop(input);
        return false;
    }

    /// <summary>Puts the windows above all others, in this order and without touching where the keys go.</summary>
    public static void Raise(IEnumerable<IntPtr> windows)
    {
        var above = Topmost;
        foreach (var window in windows)
        {
            if (SetWindowPos(window, above, 0, 0, 0, 0, NoSizeNoMoveNoActivate)) above = window;
        }
    }

    /// <summary>One of these windows is in front, and not another window of this program.</summary>
    public static bool IsInFront(IEnumerable<IntPtr> windows) => windows.Contains(GetForegroundWindow());

    /// <summary>True when a window of this program is in front. That doesn't say that one of its parts gets the keys.</summary>
    public static bool HasTheKeys() => ProcessOf(GetForegroundWindow()) == Environment.ProcessId;

    /// <summary>For the window that Windows names when one of ours loses the front. It names none when it isn't one of the same thread.</summary>
    public static bool IsAnotherProgram(IntPtr window) => ProcessOf(window) != Environment.ProcessId;

    /// <summary>What Windows answered to both calls.</summary>
    public static (uint Sent, bool Allowed) TakeTheKeys(IntPtr window)
    {
        // Windows lets only the program with the latest input take the front. An empty mouse movement counts as one.
        var nothing = new[] { new Input() };
        var sent = SendInput(1, nothing, Marshal.SizeOf<Input>());
        return (sent, SetForegroundWindow(window));
    }

    /// <summary>True when a person sees this program, or a helper over it, at each of these points.</summary>
    public static bool IsSeenAt(IEnumerable<Point> points) => points.All(point =>
    {
        var process = ProcessOf(WindowFromPoint(point));
        return process == Environment.ProcessId || IsHelper(process);
    });

    /// <summary>True for a window on a virtual desktop that nobody sees at the moment.</summary>
    public static bool IsOnAnotherDesktop(IntPtr window) =>
        DwmGetWindowAttribute(window, 14, out var cloaked, sizeof(int)) == 0 && (cloaked & CloakedByShell) != 0;

    private static bool IsHelper(int process)
    {
        return process != 0 && ProcessIdentityQuery.TryReadImagePath(process) is { } path && IsHelper(path);
    }

    /// <summary>
    /// Only Windows' own, by the whole path: another program may have the same name, and a person may write to some folders
    /// below Windows' own. Three lie in System32 itself. The touch keyboard has a folder of its own below SystemApps, whose
    /// name isn't the same in every Windows.
    /// </summary>
    internal static bool IsHelper(string path)
    {
        var system = Environment.GetFolderPath(Environment.SpecialFolder.System);
        if (Helpers.Any(name => path.Equals(Path.Combine(system, name), StringComparison.OrdinalIgnoreCase))) return true;
        return IsWindowsApp(path) && Path.GetFileName(path).Equals(TouchKeyboard, StringComparison.OrdinalIgnoreCase);
    }

    /// <summary>Windows' Start menu or its search, by name and by its place in Windows' own folder. Nothing else is closed.</summary>
    internal static bool IsMenu(string path) =>
        IsWindowsApp(path) && Menus.Contains(Path.GetFileName(path), StringComparer.OrdinalIgnoreCase);

    private static bool IsWindowsApp(string path)
    {
        var apps = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.Windows), "SystemApps") + Path.DirectorySeparatorChar;
        return path.StartsWith(apps, StringComparison.OrdinalIgnoreCase) && !path.Contains("..");
    }

    /// <summary>
    /// Closes one of <see cref="Menus"/> when it is in front, and does nothing for any other window. First with a message that
    /// only this window can get. <paramref name="byKey"/> presses Escape instead, for a menu that doesn't listen to it. What
    /// remains then: Windows gives a key to the window in front at that moment, and that can change between the last look, one
    /// line before, and the key. Another program would get one Escape. True when something was sent.
    /// </summary>
    public static bool CloseMenu(bool byKey)
    {
        const ushort shift = 0x10, control = 0x11, alt = 0x12, escape = 0x1B, leftWindows = 0x5B, rightWindows = 0x5C;
        const uint up = 0x0002;
        var menu = GetForegroundWindow();
        var process = ProcessOf(menu);
        if (process == 0 || ProcessIdentityQuery.TryReadImagePath(process) is not { } path || !IsMenu(path)) return false;
        if (!byKey) return PostMessage(menu, 0x0100, escape, 0x00010001) && PostMessage(menu, 0x0101, escape, unchecked((int)0xC0010001));
        // Escape has another meaning together with these. The Windows key can't be released here without a meaning of its own.
        if (GetAsyncKeyState(leftWindows) < 0 || GetAsyncKeyState(rightWindows) < 0) return false;
        KeyInput[] keys =
        [
            .. new[] { shift, control, alt }.Where(key => GetAsyncKeyState(key) < 0).Select(key => new KeyInput { Type = 1, Key = key, Flags = up }),
            new KeyInput { Type = 1, Key = escape },
            new KeyInput { Type = 1, Key = escape, Flags = up },
        ];
        return GetForegroundWindow() == menu && SendInput((uint)keys.Length, keys, Marshal.SizeOf<KeyInput>()) != 0;
    }

    private static int ProcessOf(IntPtr window)
    {
        if (window == IntPtr.Zero) return 0;
        _ = GetWindowThreadProcessId(window, out var process);
        return (int)process;
    }

    private delegate bool MonitorFound(IntPtr monitor, IntPtr context, IntPtr area, IntPtr data);

    [StructLayout(LayoutKind.Sequential)]
    private struct Rect
    {
        public int Left, Top, Right, Bottom;
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct MonitorInfo
    {
        public int Size;
        public Rect Monitor, Work;
        public uint Flags;
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct MouseInput
    {
        public int X, Y;
        public uint Data, Flags, Time;
        public UIntPtr Extra;
    }

    /// <summary>All zero: a mouse that has not moved.</summary>
    [StructLayout(LayoutKind.Sequential)]
    private struct Input
    {
        public uint Type;
        public MouseInput Mouse;
    }

    /// <summary>The same for a key. OSRA runs only on 64-bit Windows.</summary>
    [StructLayout(LayoutKind.Explicit, Size = 40)]
    private struct KeyInput
    {
        [FieldOffset(0)] public uint Type;
        [FieldOffset(8)] public ushort Key;
        [FieldOffset(12)] public uint Flags;
    }

    [DllImport("user32.dll", SetLastError = true)]
    private static extern uint SendInput(uint count, KeyInput[] inputs, int size);

    [DllImport("user32.dll")]
    private static extern short GetAsyncKeyState(int key);

    [DllImport("user32.dll", EntryPoint = "PostMessageW")]
    private static extern bool PostMessage(IntPtr window, uint message, nint first, nint second);

    [DllImport("user32.dll")]
    private static extern bool EnumDisplayMonitors(IntPtr context, IntPtr clip, MonitorFound found, IntPtr data);

    [DllImport("user32.dll")]
    private static extern bool GetMonitorInfo(IntPtr monitor, ref MonitorInfo info);

    [DllImport("user32.dll", SetLastError = true)]
    private static extern IntPtr OpenInputDesktop(uint flags, bool inherit, uint access);

    [DllImport("user32.dll")]
    private static extern bool CloseDesktop(IntPtr desktop);

    [DllImport("user32.dll")]
    private static extern IntPtr GetThreadDesktop(uint thread);

    [DllImport("kernel32.dll")]
    private static extern uint GetCurrentThreadId();

    [DllImport("user32.dll", CharSet = CharSet.Unicode, EntryPoint = "GetUserObjectInformationW")]
    private static extern bool GetUserObjectInformation(IntPtr handle, int index, StringBuilder text, int bytes, out int needed);

    [DllImport("user32.dll")]
    private static extern bool SetWindowPos(IntPtr window, IntPtr after, int x, int y, int width, int height, uint flags);

    [DllImport("user32.dll")]
    private static extern IntPtr GetForegroundWindow();

    [DllImport("user32.dll")]
    private static extern bool SetForegroundWindow(IntPtr window);

    [DllImport("user32.dll")]
    private static extern uint GetWindowThreadProcessId(IntPtr window, out uint process);

    [DllImport("user32.dll")]
    private static extern IntPtr WindowFromPoint(Point point);

    [DllImport("user32.dll")]
    private static extern uint SendInput(uint count, Input[] inputs, int size);

    [DllImport("dwmapi.dll")]
    private static extern int DwmGetWindowAttribute(IntPtr window, int attribute, out int value, int size);
}
