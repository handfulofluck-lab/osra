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

    /// <summary>
    /// The person once more, without a password and with one private mark that no other program has. Only that mark opens our
    /// desktop, and only while one of Windows' own three programs comes: they find it by its name, so they need the mark.
    /// </summary>
    public static Token SignInAgain(int sessionId, string mark)
    {
        AllowOurselves();
        using var person = Token.OfPerson(sessionId);
        return SignInAgain(person.UserName, person.SessionSid(), mark);
    }

    /// <summary>One of Windows' own programs for this page. It can start no others, and ends with <paramref name="job"/>.</summary>
    public static Started StartAid(Token marked, int sessionId, string program, string desktop, IntPtr job, long note)
    {
        using var limited = marked.Restricted();
        using var token = limited.Copy();
        token.SetSession(sessionId);
        token.SetAssistive();
        token.SetHighMark();
        if (note != 0) token.SetNote(note);
        return Create(token, $"\"{program}\"", @"winsta0\" + desktop, Guard(marked.UserSid), inherit: false, forWindowsOwn: true, job, StartsNoOther);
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

    /// <summary>TRIAL: Windows' own small account for services, with our mark. It needs no answer about the person's account.</summary>
    public static Token SmallAccount(int sessionId, string mark)
    {
        AllowOurselves();
        using var person = Token.OfPerson(sessionId);
        using var memory = new Memory();
        var sids = new (IntPtr Sid, long Attributes)[] { (memory.Sid(mark), 7), (memory.Sid("S-1-5-4"), 7), (person.SessionSid(), 0xC0000007L) };
        var groups = memory.Take(8 + sids.Length * 16);
        Marshal.WriteInt32(groups, sids.Length);
        for (var i = 0; i < sids.Length; i++)
        {
            Marshal.WriteIntPtr(groups, 8 + i * 16, sids[i].Sid);
            Marshal.WriteInt64(groups, 16 + i * 16, sids[i].Attributes);
        }
        Require(ScreenNative.LogonUserExExW("LocalService", "NT AUTHORITY", null, 5, 0, groups, out var token, IntPtr.Zero, IntPtr.Zero, IntPtr.Zero, IntPtr.Zero), "LogonUserExExW");
        return new Token(token);
    }

    /// <summary>TRIAL: the sign-in that the person has already.</summary>
    public static Token First(int sessionId)
    {
        AllowOurselves();
        using var person = Token.OfPerson(sessionId);
        return person.Limited();
    }

    internal static Token SignInAgain(string account, IntPtr sessionSid, string mark)
    {
        var parts = account.Split('\\', 2);
        var (user, domain) = parts.Length == 2 ? (parts[1], parts[0]) : (parts[0], Environment.MachineName);
        using var memory = new Memory();
        var name = memory.Ansi("OSRA");
        Check(ScreenNative.LsaRegisterLogonProcess(ref name, out var lsa, out _), "LsaRegisterLogonProcess");
        try
        {
            var package = memory.Ansi("MICROSOFT_AUTHENTICATION_PACKAGE_V1_0");
            Check(ScreenNative.LsaLookupAuthenticationPackage(lsa, ref package, out var packageId), "LsaLookupAuthenticationPackage");
            // MSV1_0_S4U_LOGON: the kind of question, its flags, the user and the domain; their letters lie behind it.
            byte[] userBytes = Encoding.Unicode.GetBytes(user), domainBytes = Encoding.Unicode.GetBytes(domain);
            var size = 40 + userBytes.Length + domainBytes.Length;
            var question = memory.Take(size);
            Marshal.WriteInt32(question, 0, 12); // MsV1_0S4ULogon
            Marshal.StructureToPtr(ScreenNative.LsaText.Of(question + 40, userBytes.Length), question + 8, false);
            Marshal.StructureToPtr(ScreenNative.LsaText.Of(question + 40 + userBytes.Length, domainBytes.Length), question + 24, false);
            Marshal.Copy(userBytes, 0, question + 40, userBytes.Length);
            Marshal.Copy(domainBytes, 0, question + 40 + userBytes.Length, domainBytes.Length);
            // Beside our mark: "somebody at the computer", and the sign-in of this session, for which the screen asks.
            var sids = new List<(IntPtr Sid, long Attributes)> { (memory.Sid(mark), 7), (memory.Sid("S-1-5-4"), 7) };
            if (sessionSid != IntPtr.Zero) sids.Add((sessionSid, 0xC0000007L));
            var groups = memory.Take(8 + sids.Count * 16);
            Marshal.WriteInt32(groups, sids.Count);
            for (var i = 0; i < sids.Count; i++)
            {
                Marshal.WriteIntPtr(groups, 8 + i * 16, sids[i].Sid);
                Marshal.WriteInt64(groups, 16 + i * 16, sids[i].Attributes);
            }
            var source = new ScreenNative.TokenSource { Name = Encoding.ASCII.GetBytes("OsraLock") };
            var result = ScreenNative.LsaLogonUser(lsa, ref name, 3, packageId, question, size, groups, ref source,
                out var profile, out _, out _, out var token, memory.Take(64), out _);
            Check(result, "LsaLogonUser");
            if (profile != IntPtr.Zero) _ = ScreenNative.LsaFreeReturnBuffer(profile);
            return new Token(token);
        }
        finally
        {
            _ = ScreenNative.LsaDeregisterLogonProcess(lsa);
        }

        static void Check(int status, string step)
        {
            if (status != 0) throw new Win32Exception(ScreenNative.LsaNtStatusToWinError(status), $"{step}: 0x{status:X8}");
        }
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
                // And it starts no other program, not even through one of Windows' services: that one would have our mark too.
                var alone = memory.Take(4);
                Marshal.WriteInt32(alone, 1);
                Require(ScreenNative.UpdateProcThreadAttribute(startup.Attributes, 0, 0x2000E, alone, 4, IntPtr.Zero, IntPtr.Zero), "UpdateProcThreadAttribute");
            }
            var attributes = guard is null ? IntPtr.Zero : memory.Security(guard);
            Require(ScreenNative.CreateProcessAsUser(token.Handle, null, new StringBuilder(commandLine), attributes, IntPtr.Zero, inherit,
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
        private const uint All = 0x000F01FF;
        private IntPtr _groups;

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

        /// <summary>Lives as long as this token object.</summary>
        public IntPtr SessionSid()
        {
            ScreenNative.GetTokenInformation(Handle, 28, IntPtr.Zero, 0, out var size);
            if (_groups == IntPtr.Zero) _groups = Marshal.AllocHGlobal(Math.Max(size, 1));
            Require(ScreenNative.GetTokenInformation(Handle, 28, _groups, size, out _), "GetTokenInformation");
            return Marshal.ReadIntPtr(_groups, 8);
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

        /// <summary>TRIAL: a private note on this one token. Only the system can write it, and a list can ask for it.</summary>
        public void SetNote(long value)
        {
            using var memory = new Memory();
            const string name = "OSRA://LOCKPAGE";
            var number = memory.Take(8);
            Marshal.WriteInt64(number, value);
            var note = memory.Take(40);
            Marshal.WriteInt16(note, 0, (short)(name.Length * 2));
            Marshal.WriteInt16(note, 2, (short)(name.Length * 2));
            Marshal.WriteIntPtr(note, 8, memory.Unicode(name));
            Marshal.WriteInt16(note, 16, 1); // a whole number
            Marshal.WriteInt32(note, 24, 1);
            Marshal.WriteIntPtr(note, 32, number);
            var all = memory.Take(16);
            Marshal.WriteInt16(all, 0, 1);
            Marshal.WriteInt32(all, 4, 1);
            Marshal.WriteIntPtr(all, 8, note);
            var add = memory.Take(4);
            Marshal.WriteInt32(add, 2);
            var question = memory.Take(16);
            Marshal.WriteIntPtr(question, 0, all);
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
            Marshal.FreeHGlobal(_groups);
            _groups = IntPtr.Zero;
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

    public ScreenNative.LsaText Ansi(string text)
    {
        var place = Marshal.StringToHGlobalAnsi(text);
        _taken.Add(place);
        return new ScreenNative.LsaText { Length = (ushort)text.Length, Maximum = (ushort)(text.Length + 1), Buffer = place };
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
