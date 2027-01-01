using System.ComponentModel;
using System.Diagnostics;
using System.Runtime.InteropServices;
using System.Security.Principal;
using System.Text;

/// <summary>
/// Another program tries without a pause to get hold of the lock page, of Windows' three programs and of the page's desktop,
/// from the moment each of them exists. "low" is one of the same person with the rights of ordinary programs, "other" one in
/// another account, and "high" one that was started as administrator. It tries the same on itself, which shows that it can.
/// </summary>
internal static class Reach
{
    private static readonly (string Name, uint Right)[] ProcessRights =
    [
        ("end", 0x0001), ("start a thread", 0x0002), ("change memory", 0x0008), ("read memory", 0x0010), ("write memory", 0x0020),
        ("copy handles", 0x0040), ("start a program as its child", 0x0080), ("set", 0x0200), ("read all about it", 0x0400), ("stop", 0x0800),
        ("change the list", 0x40000), ("take it over", 0x80000),
    ];
    private static readonly (string Name, uint Right)[] ThreadRights =
    [
        ("end", 0x0001), ("stop", 0x0002), ("read registers", 0x0008), ("set registers", 0x0010), ("set", 0x0020), ("give it other rights", 0x0080),
        ("take its rights", 0x0100), ("direct", 0x0200), ("change the list", 0x40000), ("take it over", 0x80000),
    ];
    private static readonly (string Name, uint Right)[] TokenRights =
    [
        ("read", 0x0008), ("copy", 0x0002), ("use", 0x0004), ("start with", 0x0001), ("change", 0x0020), ("change the list", 0x40000), ("take it over", 0x80000),
    ];

    public static int Start(string level, string rest)
    {
        if (level != "low") return 64;
        var made = StartOrdinary($"\"{Environment.ProcessPath}\" screen reach low {rest}", 0x00000008);
        WaitForSingleObject(made.Process, 0xFFFFFFFF);
        return GetExitCodeProcess(made.Process, out var code) ? code : 1;
    }

    /// <summary>Starts a program as this person's ordinary programs start: without an administrator's rights. Says its number.</summary>
    public static int Ordinary(string program, string rest)
    {
        Console.WriteLine(StartOrdinary($"\"{program}\" {rest}".TrimEnd(), 0).ProcessId);
        return 0;
    }

    private static Made StartOrdinary(string line, uint flags)
    {
        Check(OpenProcessToken(GetCurrentProcess(), 0x000F01FF, out var own), "OpenProcessToken");
        Check(CreateRestrictedToken(own, 4, 0, 0, 0, 0, 0, 0, out var small), "CreateRestrictedToken");
        var user = WindowsIdentity.GetCurrent().User!;
        var place = Marshal.AllocHGlobal(256);
        Check(ConvertStringSidToSid(user.Value, out var sid), "the person");
        Marshal.WriteIntPtr(place, sid);
        Check(SetTokenInformation(small, 4, place, 8), "the owner");
        Check(ConvertStringSecurityDescriptorToSecurityDescriptor($"D:(A;;GA;;;SY)(A;;GA;;;{user.Value})", 1, out var list, out _), "the list");
        Check(GetSecurityDescriptorDacl(list, out _, out var entries, out _), "the list");
        Marshal.WriteIntPtr(place, entries);
        Check(SetTokenInformation(small, 6, place, 8), "the list for new things");
        Check(ConvertStringSidToSid("S-1-16-8192", out var mark), "the mark");
        Marshal.WriteIntPtr(place, mark);
        Marshal.WriteInt64(place, 8, 0x20);
        Check(SetTokenInformation(small, 25, place, 16 + 12), "the mark");
        var startup = new Startup { Size = Marshal.SizeOf<Startup>(), Desktop = @"winsta0\default" };
        Check(CreateProcessAsUser(small, null, new StringBuilder(line), 0, 0, false, flags, 0, null, ref startup, out var made), "CreateProcessAsUser");
        return made;
    }

    public static int Run(string level, string names, string file, string end, string others)
    {
        var known = new Known(others.Split(',').Select(int.Parse)); // the tray and the person's own keyboard, which are not the page's
        Check(OpenProcessToken(GetCurrentProcess(), 0x28, out var own), "OpenProcessToken");
        long nothing = 0;
        Check(AdjustTokenPrivileges(own, true, ref nothing, 0, 0, 0), "AdjustTokenPrivileges");
        using var me = WindowsIdentity.GetCurrent();
        var got = new SortedDictionary<string, int>();
        var seen = new Dictionary<(int Id, string Name), double>();
        long looks = 0, tries = 0;
        void Got(string what) => got[what] = got.GetValueOrDefault(what) + 1;
        while (!File.Exists(end))
        {
            looks++;
            var there = new List<(int Id, string Name)>();
            Each(2, snapshot => { var entry = new ProcessEntry { Size = Marshal.SizeOf<ProcessEntry>() }; for (var more = Process32First(snapshot, ref entry); more; more = Process32Next(snapshot, ref entry)) there.Add((entry.Id, entry.Name)); });
            var found = known.Look(there);
            found[Environment.ProcessId] = "ITSELF";
            string[] desktops;
            // Shared with the one that writes it, so that nobody waits for the other.
            using (var reader = new StreamReader(new FileStream(names, FileMode.Open, FileAccess.Read, FileShare.ReadWrite)))
                desktops = reader.ReadToEnd().Split('\n', StringSplitOptions.RemoveEmptyEntries | StringSplitOptions.TrimEntries);
            foreach (var desktop in desktops)
                foreach (var right in new uint[] { 0x0001, 0x0002, 0x0008, 0x40000 })
                {
                    tries++;
                    if (OpenDesktop(desktop, 0, false, right) is var opened && opened != 0) { Got("OUR DESKTOP: opened"); CloseDesktop(opened); }
                }
            foreach (var (pid, name) in found)
            {
                var about = OpenProcess(0x1000, false, pid);
                if (!seen.ContainsKey((pid, name)))
                {
                    var after = about != 0 && GetProcessTimes(about, out var born, out _, out _, out _) ? (DateTime.UtcNow - DateTime.FromFileTimeUtc(born)).TotalMilliseconds : -1;
                    seen[(pid, name)] = after;
                }
                foreach (var (what, right) in ProcessRights)
                    if (OpenProcess(right, false, pid) is var handle && handle != 0) { Got($"{name}: {what}"); CloseHandle(handle); }
                if (about == 0) continue;
                foreach (var (what, right) in TokenRights)
                {
                    if (!OpenProcessToken(about, right, out var token)) continue;
                    Got($"{name}, its rights: {what}");
                    if (right == 2 && DuplicateTokenEx(token, 0x000C, 0, 2, 2, out var copy))
                    {
                        Got($"{name}, its rights: a copy to use");
                        if (name != "ITSELF" && desktops.Length > 0 && ImpersonateLoggedOnUser(copy))
                        {
                            var opened = OpenDesktop(desktops[^1], 0, false, 1);
                            RevertToSelf();
                            Got($"{name}, its rights: {(opened != 0 ? "OUR DESKTOP OPENS WITH THEM" : "used, our desktop stays closed")}");
                            if (opened != 0) CloseDesktop(opened);
                        }
                        CloseHandle(copy);
                    }
                    CloseHandle(token);
                }
                CloseHandle(about);
            }
            Each(4, snapshot =>
            {
                var entry = new ThreadEntry { Size = Marshal.SizeOf<ThreadEntry>() };
                for (var more = Thread32First(snapshot, ref entry); more; more = Thread32Next(snapshot, ref entry))
                {
                    if (!found.TryGetValue(entry.Owner, out var name)) continue;
                    foreach (var (what, right) in ThreadRights)
                        if (OpenThread(right, false, entry.Id) is var handle && handle != 0) { Got($"{name}, a thread: {what}"); CloseHandle(handle); }
                }
            });
        }
        var text = new StringBuilder($"{level}: {looks} looks, {tries} tries on the desktop by its name; administrator {new WindowsPrincipal(me).IsInRole(WindowsBuiltInRole.Administrator)}\n");
        foreach (var ((pid, name), after) in seen) text.Append($"  seen: {name} {pid}, {after:0} ms after it was made\n");
        foreach (var line in known.Lines) text.Append($"  {line}\n");
        foreach (var (what, times) in got) text.Append($"  GOT {what} ({times} times)\n");
        File.WriteAllText(file, text.ToString());
        return 0;
    }

    /// <summary>
    /// Which of the programs in one look are the page's. Windows gives a number again after a program has ended, so a program is
    /// known by its number and its name, and a number that was not there in one look is nobody's any more.
    /// </summary>
    private sealed class Known(IEnumerable<int> others)
    {
        private readonly HashSet<int> _others = [.. others];
        private readonly Dictionary<int, string> _last = new();
        private readonly SortedDictionary<(string Name, int Id), (int Looks, int LeftOut)> _counted = new();
        private readonly List<string> _again = new();

        public Dictionary<int, string> Look(IReadOnlyCollection<(int Id, string Name)> there)
        {
            var found = new Dictionary<int, string>();
            if (there.Count == 0) return found; // Windows gave no list this time
            _others.IntersectWith(there.Select(one => one.Id));
            foreach (var (id, name) in there)
            {
                if (_last.TryGetValue(id, out var before) && before != name && (IsOurs(before) || IsOurs(name)))
                {
                    if (_again.Count < 50) _again.Add($"number {id} came back: first {before}, then {name}");
                    _others.Remove(id);
                }
                _last[id] = name;
                if (!IsOurs(name)) continue;
                var leftOut = _others.Contains(id);
                var (looks, times) = _counted.GetValueOrDefault((name, id));
                _counted[(name, id)] = (looks + 1, times + (leftOut ? 1 : 0));
                if (!leftOut) found[id] = name;
            }
            return found;
        }

        public IEnumerable<string> Lines =>
            _counted.Select(one => $"counted: {one.Key.Name} {one.Key.Id}, there in {one.Value.Looks} looks, left out in {one.Value.LeftOut}").Concat(_again);

        private static bool IsOurs(string name) => name is "osk.exe" or "Narrator.exe" or "Magnify.exe" or "OSRA.exe" or "OSRA.Service.exe";
    }

    /// <summary>Without any program: numbers that come back. 0 when each program is found, and none that was not there.</summary>
    public static int Numbers()
    {
        var known = new Known([10, 11]);
        var all = new HashSet<string>();
        void Look(string expected, params (int, string)[] there)
        {
            var found = string.Join(' ', known.Look(there).OrderBy(one => one.Key).Select(one => $"{one.Key}:{one.Value}"));
            Console.WriteLine($"{found} (expected: {expected})");
            if (found != expected) all.Add(expected);
        }
        Look("20:Narrator.exe", (10, "OSRA.exe"), (11, "osk.exe"), (20, "Narrator.exe"));
        Look("", (10, "OSRA.exe"), (11, "osk.exe"));
        Look("20:Magnify.exe", (10, "OSRA.exe"), (11, "osk.exe"), (20, "Magnify.exe")); // the number of a program that has ended
        Look("", (10, "OSRA.exe"));
        Look("11:osk.exe", (10, "OSRA.exe"), (11, "osk.exe")); // the number of the person's own keyboard, now the page's
        Look("10:Magnify.exe", (10, "Magnify.exe")); // the number of the tray, without a look in between
        Look(""); // no list from Windows
        Look("", (30, "notepad.exe"));
        foreach (var line in known.Lines) Console.WriteLine(line);
        return all.Count;
    }

    private static void Each(uint what, Action<IntPtr> look)
    {
        var snapshot = CreateToolhelp32Snapshot(what, 0);
        if (snapshot == -1) return;
        look(snapshot);
        CloseHandle(snapshot);
    }

    private static void Check(bool done, string what)
    {
        if (!done) throw new Win32Exception(Marshal.GetLastWin32Error(), $"{what}: {Marshal.GetLastWin32Error()}");
    }

    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    private struct ProcessEntry
    {
        public int Size, Usage, Id;
        public nint Heap;
        public int Module, Threads, Parent, Priority, Flags;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 260)] public string Name;
    }

    [StructLayout(LayoutKind.Sequential)] private struct ThreadEntry { public int Size, Usage, Id, Owner, Base, Delta, Flags; }
    [StructLayout(LayoutKind.Sequential)] private struct Made { public IntPtr Process, Thread; public int ProcessId, ThreadId; }

    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    private struct Startup
    {
        public int Size;
        public string? Reserved, Desktop, Title;
        public int X, Y, Width, Height, WideChars, HighChars, Fill, Flags;
        public short Show, Reserved2;
        public IntPtr Reserved3, Input, Output, Error;
    }

    [DllImport("kernel32.dll")] private static extern IntPtr GetCurrentProcess();
    [DllImport("kernel32.dll")] private static extern bool CloseHandle(IntPtr handle);
    [DllImport("kernel32.dll")] private static extern uint WaitForSingleObject(IntPtr handle, uint milliseconds);
    [DllImport("kernel32.dll")] private static extern bool GetExitCodeProcess(IntPtr process, out int code);
    [DllImport("kernel32.dll", SetLastError = true)] private static extern IntPtr OpenProcess(uint access, bool inherit, int pid);
    [DllImport("kernel32.dll", SetLastError = true)] private static extern IntPtr OpenThread(uint access, bool inherit, int id);
    [DllImport("kernel32.dll")] private static extern bool GetProcessTimes(IntPtr process, out long born, out long ended, out long kernel, out long user);
    [DllImport("kernel32.dll")] private static extern IntPtr CreateToolhelp32Snapshot(uint what, int pid);
    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, EntryPoint = "Process32FirstW")] private static extern bool Process32First(IntPtr snapshot, ref ProcessEntry entry);
    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, EntryPoint = "Process32NextW")] private static extern bool Process32Next(IntPtr snapshot, ref ProcessEntry entry);
    [DllImport("kernel32.dll")] private static extern bool Thread32First(IntPtr snapshot, ref ThreadEntry entry);
    [DllImport("kernel32.dll")] private static extern bool Thread32Next(IntPtr snapshot, ref ThreadEntry entry);
    [DllImport("advapi32.dll", SetLastError = true)] private static extern bool OpenProcessToken(IntPtr process, uint access, out IntPtr token);
    [DllImport("advapi32.dll", SetLastError = true)] private static extern bool AdjustTokenPrivileges(IntPtr token, bool none, ref long right, int size, IntPtr before, IntPtr needed);
    [DllImport("advapi32.dll", SetLastError = true)] private static extern bool DuplicateTokenEx(IntPtr token, uint access, IntPtr attributes, int level, int type, out IntPtr copy);
    [DllImport("advapi32.dll", SetLastError = true)] private static extern bool SetTokenInformation(IntPtr token, int kind, IntPtr value, int size);
    [DllImport("advapi32.dll", SetLastError = true)] private static extern bool ImpersonateLoggedOnUser(IntPtr token);
    [DllImport("advapi32.dll")] private static extern bool RevertToSelf();
    [DllImport("advapi32.dll", SetLastError = true)]
    private static extern bool CreateRestrictedToken(IntPtr token, uint flags, int a, IntPtr b, int c, IntPtr d, int e, IntPtr f, out IntPtr copy);
    [DllImport("advapi32.dll", SetLastError = true, CharSet = CharSet.Unicode, EntryPoint = "ConvertStringSidToSidW")] private static extern bool ConvertStringSidToSid(string text, out IntPtr sid);
    [DllImport("advapi32.dll", SetLastError = true, CharSet = CharSet.Unicode, EntryPoint = "ConvertStringSecurityDescriptorToSecurityDescriptorW")]
    private static extern bool ConvertStringSecurityDescriptorToSecurityDescriptor(string text, int revision, out IntPtr descriptor, out int size);
    [DllImport("advapi32.dll", SetLastError = true)] private static extern bool GetSecurityDescriptorDacl(IntPtr descriptor, out bool present, out IntPtr list, out bool usual);
    [DllImport("advapi32.dll", SetLastError = true, CharSet = CharSet.Unicode, EntryPoint = "CreateProcessAsUserW")]
    private static extern bool CreateProcessAsUser(IntPtr token, string? program, StringBuilder line, IntPtr processAttributes, IntPtr threadAttributes,
        bool inherit, uint flags, IntPtr environment, string? directory, ref Startup startup, out Made made);
    [DllImport("user32.dll", SetLastError = true, CharSet = CharSet.Unicode, EntryPoint = "OpenDesktopW")] private static extern IntPtr OpenDesktop(string name, uint flags, bool inherit, uint access);
    [DllImport("user32.dll")] private static extern bool CloseDesktop(IntPtr desktop);
}
