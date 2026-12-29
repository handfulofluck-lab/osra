using System.ComponentModel;
using System.Diagnostics;
using System.Runtime.InteropServices;
using System.Security.Principal;
using System.Text;

namespace OSRA.Service.LockScreen;

/// <summary>A program that was started here, by its own handle, so another one with the same number is never touched.</summary>
internal sealed class Started(IntPtr handle, int processId) : IDisposable
{
    public int ProcessId { get; } = processId;
    public IntPtr Handle { get; private set; } = handle;
    public bool HasExited => Handle == IntPtr.Zero || ScreenNative.WaitForSingleObject(Handle, 0) == 0;
    public bool Wait(int milliseconds) => Handle == IntPtr.Zero || ScreenNative.WaitForSingleObject(Handle, (uint)milliseconds) == 0;

    public void End()
    {
        if (HasExited) return;
        ScreenNative.TerminateProcess(Handle, 1);
        Wait(3000);
    }

    public void Dispose()
    {
        if (Handle != IntPtr.Zero) ScreenNative.CloseHandle(Handle);
        Handle = IntPtr.Zero;
    }
}

/// <summary>Starts the programs of the lock page: the helper as SYSTEM, the page and Windows' own three as the person.</summary>
internal static class SessionLauncher
{
    private const uint NoWindow = 0x08000000, UnicodeEnvironment = 0x00000400, Suspended = 0x00000004, MoreStartup = 0x00080000;
    private const int LimitedToken = 4; // LUA_TOKEN: the rights that every ordinary program of this person has

    // SYSTEM may do everything. The person's programs may see that it runs and wait for its end, and nothing else, not even
    // as its owner (OW). The label keeps out every program with an ordinary mark, whoever it belongs to.
    private static string Guard(string userSid) =>
        $"D:P(A;;GA;;;SY)(A;;0x101000;;;OW)(A;;0x101000;;;{userSid})S:(ML;;NWNRNX;;;HI)";

    // The same for a program's first thread, before its first step. Beside it nobody gets the right to let the program go on.
    private static string GuardOfThread(string guard) => guard.Replace("0x101000", "0x100800", StringComparison.Ordinal);

    /// <summary>The service's helper: this program as SYSTEM, in the person's session.</summary>
    public static Started StartHelper(int sessionId, string arguments)
    {
        AllowOurselves();
        using var own = Token.OfThisProgram();
        using var token = own.Copy();
        token.SetSession(sessionId);
        var program = Environment.ProcessPath!;
        return Create(token, $"\"{program}\" {arguments}", @"winsta0\default", null, inherit: true, forWindowsOwn: false, IntPtr.Zero);
    }

    /// <summary>
    /// Our page, with the few rights of the person's ordinary programs and a higher mark, so that those can't reach it. It
    /// gets our desktop and its pipes already open; the person isn't on the desktop's list.
    /// </summary>
    public static Started StartPage(int sessionId, string arguments)
    {
        AllowOurselves();
        using var person = Token.OfPerson(sessionId);
        using var limited = person.Limited();
        using var token = limited.Copy();
        token.SetHighMark();
        var program = Path.Combine(AppContext.BaseDirectory, "OSRA.exe");
        return Create(token, $"\"{program}\" {arguments}", @"winsta0\default", Guard(person.UserSid), inherit: true, forWindowsOwn: false, IntPtr.Zero);
    }

    /// <summary>The sign-in that this person has already, with the rights of their ordinary programs.</summary>
    public static Token OrdinaryRights(int sessionId)
    {
        AllowOurselves();
        using var person = Token.OfPerson(sessionId);
        return person.Limited();
    }

    /// <summary>
    /// One of Windows' own programs for this page, with the person's own sign-in: Narrator reads only programs of the same one.
    /// It finds our desktop by its name, so the desktop's list has to let it in. The list asks for the person and for a
    /// note that stands on this one program's rights and that only the system can write. The program can
    /// start no others, and ends with <paramref name="job"/>.
    /// </summary>
    public static Started StartAid(Token person, Action<Token> writeNote, string program, string desktop, IntPtr job)
    {
        using var token = person.Copy();
        token.SetAssistive();
        token.SetHighMark();
        writeNote(token);
        return Create(token, $"\"{program}\"", @"winsta0\" + desktop, Guard(person.UserSid), inherit: false, forWindowsOwn: true, job, StartsNoOther);
    }

    /// <summary>One of Windows' own programs on the ordinary desktop, with the person's own sign-in, as Windows starts it.</summary>
    public static Started StartAidOfPerson(int sessionId, string program)
    {
        AllowOurselves();
        using var person = Token.OfPerson(sessionId);
        using var limited = person.Limited();
        using var token = limited.Copy();
        token.SetAssistive();
        return Create(token, $"\"{program}\"", @"winsta0\default", null, inherit: false, forWindowsOwn: false, IntPtr.Zero);
    }

    /// <summary>Whether Windows has taken the rule that this program starts no other one. Not readable: no.</summary>
    internal static bool StartsNoOther(IntPtr process) =>
        ScreenNative.GetProcessMitigationPolicy(process, 13, out var rule, sizeof(uint)) && (rule & 1) != 0;

    /// <summary>With <paramref name="onlyIf"/> the program takes its first step only when that says yes; otherwise it is ended.</summary>
    internal static Started Create(Token token, string commandLine, string desktop, string? guard, bool inherit, bool forWindowsOwn, IntPtr job,
        Func<IntPtr, bool>? onlyIf = null)
    {
        var waits = job != IntPtr.Zero || onlyIf is not null;
        using var memory = new Memory();
        var environment = memory.Unicode(ScreenEnvironment.Block(token));
        var startup = new ScreenNative.StartupInfoEx();
        startup.Info.cb = Marshal.SizeOf<ScreenNative.StartupInfoEx>();
        startup.Info.lpDesktop = desktop;
        var flags = NoWindow | UnicodeEnvironment | MoreStartup | (waits ? Suspended : 0);
        var room = IntPtr.Zero;
        ScreenNative.InitializeProcThreadAttributeList(IntPtr.Zero, 2, 0, ref room);
        startup.Attributes = memory.Take((int)room);
        Require(ScreenNative.InitializeProcThreadAttributeList(startup.Attributes, 2, 0, ref room), "InitializeProcThreadAttributeList");
        try
        {
            if (forWindowsOwn)
            {
                // From its first moment on, Windows loads only libraries that Microsoft has signed into this program.
                var rule = memory.Take(8);
                Marshal.WriteInt64(rule, 1L << 44);
                Require(ScreenNative.UpdateProcThreadAttribute(startup.Attributes, 0, 0x20007, rule, 8, IntPtr.Zero, IntPtr.Zero), "UpdateProcThreadAttribute");
                // And it starts no other program, not even through one of Windows' services: that one would have our note too.
                var alone = memory.Take(4);
                Marshal.WriteInt32(alone, 1);
                Require(ScreenNative.UpdateProcThreadAttribute(startup.Attributes, 0, 0x2000E, alone, 4, IntPtr.Zero, IntPtr.Zero), "UpdateProcThreadAttribute");
            }
            var attributes = guard is null ? IntPtr.Zero : memory.Security(guard);
            var ofThread = guard is null ? IntPtr.Zero : memory.Security(GuardOfThread(guard));
            Require(ScreenNative.CreateProcessAsUser(token.Handle, null, new StringBuilder(commandLine), attributes, ofThread, inherit,
                flags, environment, Environment.SystemDirectory, ref startup, out var process), "CreateProcessAsUser");
            var started = new Started(process.ProcessHandle, process.ProcessId);
            try
            {
                if (job != IntPtr.Zero) Require(ScreenNative.AssignProcessToJobObject(job, process.ProcessHandle), "AssignProcessToJobObject");
                if (onlyIf?.Invoke(process.ProcessHandle) == false) throw new InvalidOperationException("Windows did not take a rule for this program.");
                if (waits) ScreenNative.ResumeThread(process.ThreadHandle);
                return started;
            }
            catch
            {
                started.End();
                started.Dispose();
                throw;
            }
            finally
            {
                ScreenNative.CloseHandle(process.ThreadHandle);
            }
        }
        finally
        {
            ScreenNative.DeleteProcThreadAttributeList(startup.Attributes);
        }
    }

    /// <summary>The service's account has these rights; they only have to be switched on.</summary>
    private static void AllowOurselves()
    {
        using var own = Token.OfThisProgram();
        foreach (var name in new[] { "SeTcbPrivilege", "SeAssignPrimaryTokenPrivilege", "SeIncreaseQuotaPrivilege" })
        {
            var privilege = new ScreenNative.TokenPrivilege { Count = 1, Attributes = 2 };
            Require(ScreenNative.LookupPrivilegeValue(null, name, out privilege.Id), name);
            Require(ScreenNative.AdjustTokenPrivileges(own.Handle, false, ref privilege, 0, IntPtr.Zero, IntPtr.Zero), name);
        }
    }

    internal static void Require(bool done, string step)
    {
        if (done) return;
        var error = Marshal.GetLastWin32Error();
        throw new Win32Exception(error, $"{step}: error {error}");
    }

    internal sealed class Token(IntPtr handle) : IDisposable
    {
        public const string NoteName = "OSRA://LOCKPAGE";
        private const uint All = 0x000F01FF;

        public IntPtr Handle { get; private set; } = handle;

        public static Token OfThisProgram()
        {
            Require(ScreenNative.OpenProcessToken(ScreenNative.GetCurrentProcess(), All, out var token), "OpenProcessToken");
            return new Token(token);
        }

        public static Token OfPerson(int sessionId)
        {
            Require(NativeMethods.WTSQueryUserToken(sessionId, out var token), "WTSQueryUserToken");
            return new Token(token);
        }

        public string UserSid { get { using var identity = new WindowsIdentity(Handle); return identity.User!.Value; } }
        public string UserName { get { using var identity = new WindowsIdentity(Handle); return identity.Name; } }

        /// <summary>The token of this person's ordinary programs: for an administrator, the one without those rights.</summary>
        public Token Limited()
        {
            using var memory = new Memory();
            var linked = memory.Take(IntPtr.Size);
            return ScreenNative.GetTokenInformation(Handle, 19, linked, IntPtr.Size, out _) ? new Token(Marshal.ReadIntPtr(linked)) : Restricted();
        }

        public Token Restricted()
        {
            Require(ScreenNative.CreateRestrictedToken(Handle, LimitedToken, 0, IntPtr.Zero, 0, IntPtr.Zero, 0, IntPtr.Zero, out var token), "CreateRestrictedToken");
            return new Token(token);
        }

        public Token Copy()
        {
            Require(ScreenNative.DuplicateTokenEx(Handle, All, IntPtr.Zero, 2, 1, out var token), "DuplicateTokenEx");
            return new Token(token);
        }

        public void SetSession(int sessionId) => Set(12, sessionId, "the session");
        public void SetAssistive() => Set(26, 1, "the right of assistive programs");

        private void Set(int kind, int value, string what)
        {
            using var memory = new Memory();
            var place = memory.Take(4);
            Marshal.WriteInt32(place, value);
            Require(ScreenNative.SetTokenInformation(Handle, kind, place, 4), what);
        }

        /// <summary>
        /// A number of our own on these rights, which a list can ask for (a "resource attribute"). Windows takes it only from
        /// the system. Its functions for this are not in Microsoft's public documentation, so a refusal is expected and has a
        /// way of its own.
        /// </summary>
        public void SetNote(long value)
        {
            using var memory = new Memory();
            var number = memory.Take(8);
            Marshal.WriteInt64(number, value);
            var note = memory.Take(40);
            Marshal.WriteInt16(note, 0, (short)(NoteName.Length * 2));
            Marshal.WriteInt16(note, 2, (short)(NoteName.Length * 2));
            Marshal.WriteIntPtr(note, 8, memory.Unicode(NoteName));
            Marshal.WriteInt16(note, 16, 1); // a whole number
            Marshal.WriteInt32(note, 24, 1); // one of them
            Marshal.WriteIntPtr(note, 32, number);
            var notes = memory.Take(16);
            Marshal.WriteInt16(notes, 0, 1); // the version of this form
            Marshal.WriteInt32(notes, 4, 1);
            Marshal.WriteIntPtr(notes, 8, note);
            var add = memory.Take(4);
            Marshal.WriteInt32(add, 2);
            var question = memory.Take(16);
            Marshal.WriteIntPtr(question, 0, notes);
            Marshal.WriteIntPtr(question, 8, add);
            Require(ScreenNative.SetTokenInformation(Handle, 39, question, 16), "the note");
        }

        public void SetHighMark()
        {
            using var memory = new Memory();
            var label = memory.Take(16);
            Marshal.WriteIntPtr(label, memory.Sid("S-1-16-12288"));
            Marshal.WriteInt32(label, 8, 0x20);
            Require(ScreenNative.SetTokenInformation(Handle, 25, label, 16 + 12), "the mark");
        }

        public void Dispose()
        {
            if (Handle != IntPtr.Zero) ScreenNative.CloseHandle(Handle);
            Handle = IntPtr.Zero;
        }
    }
}

/// <summary>
/// The fixed list of variables that the programs of the lock page get. Nothing in it comes from the person's settings but
/// the place of the profile, because a variable can make a program load a library.
/// </summary>
internal static class ScreenEnvironment
{
    public static string Block(SessionLauncher.Token token)
    {
        var size = 1024;
        var profile = new StringBuilder(size);
        SessionLauncher.Require(ScreenNative.GetUserProfileDirectory(token.Handle, profile, ref size), "GetUserProfileDirectory");
        return string.Join('\0', List(profile.ToString(), token.UserName).Select(pair => $"{pair.Key}={pair.Value}")) + "\0\0";
    }

    internal static SortedDictionary<string, string> List(string profile, string account)
    {
        static string Folder(Environment.SpecialFolder folder) => Environment.GetFolderPath(folder);
        var windows = Folder(Environment.SpecialFolder.Windows);
        var system = Environment.SystemDirectory;
        var parts = account.Split('\\', 2);
        var drive = Path.GetPathRoot(profile)!.TrimEnd('\\');
        return new SortedDictionary<string, string>(StringComparer.OrdinalIgnoreCase)
        {
            ["SystemRoot"] = windows, ["windir"] = windows, ["SystemDrive"] = Path.GetPathRoot(windows)!.TrimEnd('\\'),
            ["ComSpec"] = Path.Combine(system, "cmd.exe"), ["PATH"] = $"{system};{windows}", ["PATHEXT"] = ".COM;.EXE",
            ["TEMP"] = Path.Combine(windows, "Temp"), ["TMP"] = Path.Combine(windows, "Temp"),
            ["ProgramData"] = Folder(Environment.SpecialFolder.CommonApplicationData),
            ["ALLUSERSPROFILE"] = Folder(Environment.SpecialFolder.CommonApplicationData),
            ["ProgramFiles"] = Folder(Environment.SpecialFolder.ProgramFiles), ["ProgramW6432"] = Folder(Environment.SpecialFolder.ProgramFiles),
            ["ProgramFiles(x86)"] = Folder(Environment.SpecialFolder.ProgramFilesX86),
            ["CommonProgramFiles"] = Folder(Environment.SpecialFolder.CommonProgramFiles),
            ["PUBLIC"] = Path.GetDirectoryName(Folder(Environment.SpecialFolder.CommonDocuments)) ?? "",
            ["OS"] = "Windows_NT", ["COMPUTERNAME"] = Environment.MachineName,
            ["USERPROFILE"] = profile, ["HOMEDRIVE"] = drive, ["HOMEPATH"] = profile[drive.Length..],
            ["APPDATA"] = Path.Combine(profile, "AppData", "Roaming"), ["LOCALAPPDATA"] = Path.Combine(profile, "AppData", "Local"),
            ["USERNAME"] = parts[^1], ["USERDOMAIN"] = parts.Length == 2 ? parts[0] : Environment.MachineName,
            // Otherwise .NET opens a pipe through which this person's other programs may give the page orders.
            ["DOTNET_EnableDiagnostics"] = "0",
        };
    }
}

/// <summary>Memory for Windows' functions, given back all at once.</summary>
internal sealed class Memory : IDisposable
{
    private readonly List<IntPtr> _taken = [];
    private readonly List<IntPtr> _local = [];

    public IntPtr Take(int size)
    {
        var place = Marshal.AllocHGlobal(size);
        _taken.Add(place);
        for (var i = 0; i < size; i++) Marshal.WriteByte(place, i, 0);
        return place;
    }

    public IntPtr Unicode(string text)
    {
        var place = Marshal.StringToHGlobalUni(text);
        _taken.Add(place);
        return place;
    }

    public IntPtr Sid(string text)
    {
        SessionLauncher.Require(ScreenNative.ConvertStringSidToSid(text, out var sid), "ConvertStringSidToSid");
        _local.Add(sid);
        return sid;
    }

    /// <summary>SECURITY_ATTRIBUTES whose handle isn't inherited.</summary>
    public IntPtr Security(string text)
    {
        SessionLauncher.Require(ScreenNative.ConvertStringSecurityDescriptorToSecurityDescriptor(text, 1, out var descriptor, out _),
            "ConvertStringSecurityDescriptorToSecurityDescriptor");
        _local.Add(descriptor);
        var place = Take(24);
        Marshal.WriteInt32(place, 24);
        Marshal.WriteIntPtr(place, 8, descriptor);
        return place;
    }

    public void Dispose()
    {
        foreach (var place in _taken) Marshal.FreeHGlobal(place);
        foreach (var place in _local) ScreenNative.LocalFree(place);
        _taken.Clear();
        _local.Clear();
    }
}
