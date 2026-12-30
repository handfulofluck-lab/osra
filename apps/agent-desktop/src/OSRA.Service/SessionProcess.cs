using FamilyShield.Agent.Services;
using OSRA.Service.LockScreen;
using System.ComponentModel;
using System.Diagnostics;
using System.Runtime.InteropServices;
using System.Security.Principal;

namespace OSRA.Service;

public interface INativeProcessLauncher
{
    ITrayProcess Launch(int sessionId, string applicationPath, string commandLine, string desktop, string workingDirectory);
}

public sealed class SessionProcess : ITrayLauncher, ITrayProcessDiscovery
{
    private readonly INativeProcessLauncher _native;
    private readonly string _baseDirectory;

    public SessionProcess(INativeProcessLauncher? native = null, string? baseDirectory = null)
    {
        _native = native ?? new NativeProcessLauncher();
        _baseDirectory = baseDirectory ?? AppContext.BaseDirectory;
    }

    public ITrayProcess StartInstalledTray(InteractiveSession session)
    {
        var root = Path.TrimEndingDirectorySeparator(Path.GetFullPath(_baseDirectory));
        var applicationPath = InstalledTrayPath();
        if (!File.Exists(applicationPath)) throw new FileNotFoundException("The co-located OSRA tray is missing.", applicationPath);
        if (applicationPath.Contains('"')) throw new InvalidOperationException("The tray path cannot contain a quote.");
        return _native.Launch(session.SessionId, applicationPath, $"\"{applicationPath}\"", "winsta0\\default", root);
    }

    public ITrayProcess? FindInstalledTray(InteractiveSession session)
    {
        var applicationPath = InstalledTrayPath();
        foreach (var process in Process.GetProcessesByName("OSRA"))
        {
            try
            {
                if (process.SessionId != session.SessionId || process.HasExited ||
                    !string.Equals(Path.GetFullPath(process.MainModule?.FileName ?? string.Empty),
                        applicationPath, StringComparison.OrdinalIgnoreCase) || IsLockPage(process.Id))
                {
                    process.Dispose();
                    continue;
                }
                return new DiscoveredTrayProcess(process);
            }
            catch (SystemException)
            {
                process.Dispose();
            }
        }
        return null;
    }

    /// <summary>The lock page on its own desktop is the same program, but no tray. Not readable: a tray, as before.</summary>
    private static bool IsLockPage(int processId) => CommandLine.Of(processId)?.Contains(LockPageProgram.Argument, StringComparison.Ordinal) == true;

    /// <summary>
    /// First the helpers of the lock pages, should one still run: then each page goes back to the ordinary desktop and ends.
    /// </summary>
    private static void CloseLockScreens()
    {
        var any = false;
        foreach (var process in Process.GetProcessesByName("OSRA.Service"))
        {
            using (process)
            {
                try
                {
                    if (process.Id == Environment.ProcessId ||
                        !string.Equals(process.MainModule?.FileName, Environment.ProcessPath, StringComparison.OrdinalIgnoreCase) ||
                        CommandLine.Of(process.Id)?.Contains(LockScreenHelper.Argument, StringComparison.Ordinal) != true) continue;
                    process.Kill();
                    process.WaitForExit(5000);
                    any = true;
                }
                catch (SystemException)
                {
                    // It ended by itself.
                }
            }
        }
        if (any) Thread.Sleep(1000);
    }

    /// <summary>Ends the installed tray for every signed-in person. Another program with the same name is left alone.</summary>
    public void CloseInstalledTrays()
    {
        CloseLockScreens();
        var applicationPath = InstalledTrayPath();
        foreach (var process in Process.GetProcessesByName(Path.GetFileNameWithoutExtension(applicationPath)))
        {
            using (process)
            {
                try
                {
                    if (!string.Equals(Path.GetFullPath(process.MainModule?.FileName ?? string.Empty),
                            applicationPath, StringComparison.OrdinalIgnoreCase)) continue;
                    process.Kill();
                    process.WaitForExit(5000);
                }
                catch (SystemException)
                {
                    // It ended by itself, or cannot be opened: the others are still closed.
                }
            }
        }
    }

    private string InstalledTrayPath()
    {
        var root = Path.TrimEndingDirectorySeparator(Path.GetFullPath(_baseDirectory));
        var applicationPath = Path.GetFullPath(Path.Combine(root, "OSRA.exe"));
        if (!string.Equals(Path.GetDirectoryName(applicationPath), root, StringComparison.OrdinalIgnoreCase))
            throw new InvalidOperationException("The tray path must be directly beside the service.");
        return applicationPath;
    }
}

internal sealed class DiscoveredTrayProcess(Process process) : ITrayProcess
{
    public int ProcessId => process.Id;
    public bool HasExited => process.HasExited;
    public void End()
    {
        process.Kill();
        process.WaitForExit(5000);
    }
    public void Dispose() => process.Dispose();
}

internal sealed class NativeTrayProcess : ITrayProcess
{
    private IntPtr _handle;
    public NativeTrayProcess(IntPtr handle, int processId)
    {
        _handle = handle;
        ProcessId = processId;
    }
    public int ProcessId { get; }
    public bool HasExited => _handle == IntPtr.Zero || NativeMethods.WaitForSingleObject(_handle, 0) == 0;
    public void End()
    {
        if (HasExited) return;
        if (!NativeMethods.TerminateProcess(_handle, 1) && !HasExited) throw new Win32Exception(Marshal.GetLastWin32Error());
        _ = NativeMethods.WaitForSingleObject(_handle, 5000);
    }
    public void Dispose()
    {
        if (_handle != IntPtr.Zero) NativeMethods.CloseHandle(_handle);
        _handle = IntPtr.Zero;
    }
}

internal sealed class NativeProcessLauncher : INativeProcessLauncher
{
    public ITrayProcess Launch(int sessionId, string applicationPath, string commandLine, string desktop, string workingDirectory)
    {
        var token = IntPtr.Zero;
        var environment = IntPtr.Zero;
        try
        {
            if (!NativeMethods.WTSQueryUserToken(sessionId, out token))
                throw new Win32Exception(Marshal.GetLastWin32Error());
            if (!NativeMethods.CreateEnvironmentBlock(out environment, token, false))
                throw new Win32Exception(Marshal.GetLastWin32Error());
            var startup = new NativeMethods.StartupInfo
            {
                cb = Marshal.SizeOf<NativeMethods.StartupInfo>(),
                lpDesktop = desktop,
            };
            if (!NativeMethods.CreateProcessAsUser(
                    token, applicationPath, commandLine, IntPtr.Zero, IntPtr.Zero, false,
                    NativeMethods.CreateUnicodeEnvironment, environment, workingDirectory,
                    ref startup, out var process))
            {
                throw new Win32Exception(Marshal.GetLastWin32Error());
            }
            NativeMethods.CloseHandle(process.ThreadHandle);
            return new NativeTrayProcess(process.ProcessHandle, process.ProcessId);
        }
        finally
        {
            if (environment != IntPtr.Zero) NativeMethods.DestroyEnvironmentBlock(environment);
            if (token != IntPtr.Zero) NativeMethods.CloseHandle(token);
        }
    }
}

internal sealed class WtsInteractiveSessionSource : IInteractiveSessionSource
{
    private readonly Func<IReadOnlyList<InteractiveSession>> _listSessions;
    private readonly Func<int, string> _tokenUserSid;

    public WtsInteractiveSessionSource(
        Func<IReadOnlyList<InteractiveSession>>? listSessions = null,
        Func<int, string>? tokenUserSid = null)
    {
        _listSessions = listSessions ?? ListNativeSessions;
        _tokenUserSid = tokenUserSid ?? TokenUserSid;
    }

    public IReadOnlyList<InteractiveSession> List()
    {
        var sessions = new List<InteractiveSession>();
        foreach (var session in _listSessions().Where(session => session.SessionId > 0 && session.IsActive))
        {
            try
            {
                sessions.Add(session with { UserSid = _tokenUserSid(session.SessionId) });
            }
            catch (SystemException)
            {
                // A logoff can invalidate this session's token; the next pass will retry it.
            }
        }
        return sessions;
    }

    private static IReadOnlyList<InteractiveSession> ListNativeSessions()
    {
        var sessions = new List<InteractiveSession>();
        if (!NativeMethods.WTSEnumerateSessions(IntPtr.Zero, 0, 1, out var buffer, out var count))
            throw new Win32Exception(Marshal.GetLastWin32Error());
        try
        {
            var size = Marshal.SizeOf<NativeMethods.SessionInfo>();
            for (var i = 0; i < count; i++)
            {
                var info = Marshal.PtrToStructure<NativeMethods.SessionInfo>(buffer + i * size);
                if (info.SessionId <= 0 || info.State != NativeMethods.WtsActive) continue;
                sessions.Add(new InteractiveSession(info.SessionId, string.Empty, true));
            }
        }
        finally
        {
            NativeMethods.WTSFreeMemory(buffer);
        }
        return sessions;
    }

    private static string TokenUserSid(int sessionId)
    {
        if (!NativeMethods.WTSQueryUserToken(sessionId, out var token))
            throw new Win32Exception(Marshal.GetLastWin32Error());
        try
        {
            using var identity = new WindowsIdentity(token);
            return identity.User!.Value;
        }
        finally
        {
            NativeMethods.CloseHandle(token);
        }
    }
}

internal static class NativeMethods
{
    public const uint CreateUnicodeEnvironment = 0x00000400;
    public const int WtsActive = 0;

    [StructLayout(LayoutKind.Sequential)]
    public struct SessionInfo
    {
        public int SessionId;
        public IntPtr WinStationName;
        public int State;
    }

    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    public struct StartupInfo
    {
        public int cb;
        public string? lpReserved;
        public string? lpDesktop;
        public string? lpTitle;
        public int dwX;
        public int dwY;
        public int dwXSize;
        public int dwYSize;
        public int dwXCountChars;
        public int dwYCountChars;
        public int dwFillAttribute;
        public int dwFlags;
        public short wShowWindow;
        public short cbReserved2;
        public IntPtr lpReserved2;
        public IntPtr hStdInput;
        public IntPtr hStdOutput;
        public IntPtr hStdError;
    }

    [StructLayout(LayoutKind.Sequential)]
    public struct ProcessInformation
    {
        public IntPtr ProcessHandle;
        public IntPtr ThreadHandle;
        public int ProcessId;
        public int ThreadId;
    }

    [DllImport("wtsapi32.dll", SetLastError = true)]
    public static extern bool WTSEnumerateSessions(IntPtr server, int reserved, int version, out IntPtr sessions, out int count);

    [DllImport("wtsapi32.dll", SetLastError = true)]
    public static extern bool WTSQueryUserToken(int sessionId, out IntPtr token);

    [DllImport("wtsapi32.dll")]
    public static extern void WTSFreeMemory(IntPtr memory);

    [DllImport("userenv.dll", SetLastError = true)]
    public static extern bool CreateEnvironmentBlock(out IntPtr environment, IntPtr token, bool inheritFromParent);

    [DllImport("userenv.dll")]
    public static extern bool DestroyEnvironmentBlock(IntPtr environment);

    [DllImport("advapi32.dll", SetLastError = true, CharSet = CharSet.Unicode)]
    public static extern bool CreateProcessAsUser(
        IntPtr token, string applicationName, string commandLine,
        IntPtr processAttributes, IntPtr threadAttributes, bool inheritHandles,
        uint creationFlags, IntPtr environment, string currentDirectory,
        ref StartupInfo startupInfo, out ProcessInformation processInformation);

    [DllImport("kernel32.dll", SetLastError = true)]
    public static extern bool CloseHandle(IntPtr handle);

    [DllImport("kernel32.dll", SetLastError = true)]
    public static extern uint WaitForSingleObject(IntPtr handle, uint milliseconds);

    [DllImport("kernel32.dll", SetLastError = true)]
    public static extern bool TerminateProcess(IntPtr handle, uint exitCode);
}
