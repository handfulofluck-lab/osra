#nullable enable
using System;
using System.ComponentModel;
using System.IO;
using System.IO.Pipes;
using System.Runtime.InteropServices;
using System.Security.Principal;
using System.Text;
using Microsoft.Win32;

namespace OSRA.WayOut
{
    /// <summary>The real service, through Windows' own functions.</summary>
    internal sealed class WindowsServiceEntry : IWindowsServiceEntry, IDisposable
    {
        /// <summary>Where the service writes the name of its pipe. Only administrators and the system can read and write there.</summary>
        internal const string PipeKey = @"SOFTWARE\OSRA\Removal";
        internal const string PipeValue = "Pipe";
        internal const string Answer = "OSRA 1";

        /// <summary>The part of the installer that makes OSRA's folder (OSRA.wxs, InstallDirPermissions).</summary>
        internal const string FolderPart = "{8E51A1C4-43A2-4918-9A4C-52B1E13C1D01}";

        private const uint Query = 0x1 | 0x4, Change = 0x2, StartRight = 0x10, NoChange = 0xFFFFFFFF, Automatic = 2, Disabled = 4;
        private const int StateStopped = 1, StateRunning = 4;
        private static readonly TimeSpan AnswerTime = TimeSpan.FromSeconds(3);

        private readonly Action<string> _log;
        private readonly IntPtr _manager;
        private readonly IntPtr _service;
        private string _said = "";

        public WindowsServiceEntry(string name, Action<string> log)
        {
            _log = log;
            _manager = OpenSCManagerW(null, null, 0x1);
            if (_manager == IntPtr.Zero) throw new Win32Exception(Marshal.GetLastWin32Error());
            _service = OpenServiceW(_manager, name, Query | Change | StartRight);
            if (_service == IntPtr.Zero && Marshal.GetLastWin32Error() != 1060) // no such service
            {
                var error = Marshal.GetLastWin32Error();
                CloseServiceHandle(_manager);
                throw new Win32Exception(error);
            }
        }

        /// <summary>
        /// Where Windows Installer itself has written down that OSRA is. Not the installer's own name for the folder: the
        /// command line of a removal can change that. Null when it doesn't know.
        /// </summary>
        public static string? InstalledFolder(string product)
        {
            var path = new StringBuilder(1024);
            var length = path.Capacity;
            return MsiGetComponentPathW(product, FolderPart, path, ref length) == 3 && path.Length > 0 ? path.ToString() : null; // 3: on this computer
        }

        public ServiceEntry? Read()
        {
            if (_service == IntPtr.Zero) return null;
            QueryServiceConfigW(_service, IntPtr.Zero, 0, out var size);
            var memory = Marshal.AllocHGlobal(Math.Max(size, 1));
            try
            {
                if (!QueryServiceConfigW(_service, memory, size, out _)) throw new Win32Exception(Marshal.GetLastWin32Error());
                var found = Marshal.PtrToStructure<Configuration>(memory);
                return new ServiceEntry
                {
                    Command = Marshal.PtrToStringUni(found.Command) ?? "",
                    Account = Marshal.PtrToStringUni(found.Account) ?? "",
                    SwitchedOff = found.StartKind == Disabled,
                };
            }
            finally
            {
                Marshal.FreeHGlobal(memory);
            }
        }

        public bool FileExists(string path) => File.Exists(path);

        public bool SafeMode() => GetSystemMetrics(67) != 0;

        public bool Stopped() => Status().State == StateStopped;

        public void SwitchOn()
        {
            if (!ChangeServiceConfigW(_service, NoChange, Automatic, NoChange, null, null, IntPtr.Zero, null, null, null, null))
                Say("Windows did not switch the service on: " + new Win32Exception(Marshal.GetLastWin32Error()).Message);
        }

        public ServiceStart Start()
        {
            if (StartServiceW(_service, 0, IntPtr.Zero)) return ServiceStart.Started;
            var error = Marshal.GetLastWin32Error();
            if (error == 1056) return ServiceStart.Started; // it runs already
            Say("Windows did not start the service (error " + error + ").");
            // The file or its folder isn't there, or it isn't a program. Time doesn't change that.
            return error == 2 || error == 3 || error == 193 || error == 216 ? ServiceStart.CannotStart : ServiceStart.TryAgain;
        }

        public bool Answers(string program)
        {
            var status = Status();
            if (status.State != StateRunning || status.ProcessId == 0) return false;
            try
            {
                string? name;
                using (var machine = RegistryKey.OpenBaseKey(RegistryHive.LocalMachine, RegistryView.Registry64))
                using (var key = OurRecord.Open(machine, PipeKey, false, Say))
                    name = key?.GetValue(PipeValue) as string;
                if (string.IsNullOrEmpty(name)) return false;
                // Anonymous: whoever is there can't act for the system, also before the check.
                using (var pipe = new NamedPipeClientStream(".", name!, PipeDirection.InOut, PipeOptions.Asynchronous, TokenImpersonationLevel.Anonymous))
                {
                    pipe.Connect((int)AnswerTime.TotalMilliseconds);
                    if (!GetNamedPipeServerProcessId(pipe.SafePipeHandle.DangerousGetHandle(), out var other)) throw new Win32Exception(Marshal.GetLastWin32Error());
                    // Before anything is read or sent.
                    if (other != status.ProcessId || !IsOurProgram(other, program))
                    {
                        Say("Another program answers in place of the service. That doesn't count.");
                        return false;
                    }
                    var bytes = new byte[Answer.Length];
                    for (var got = 0; got < bytes.Length;)
                    {
                        var read = pipe.ReadAsync(bytes, got, bytes.Length - got);
                        if (!read.Wait(AnswerTime) || read.Result == 0) return false;
                        got += read.Result;
                    }
                    return Encoding.ASCII.GetString(bytes) == Answer;
                }
            }
            catch (Exception ex)
            {
                Say("No answer yet: " + (ex.InnerException ?? ex).Message);
                return false;
            }
        }

        public string? Process()
        {
            var id = Status().ProcessId;
            if (id == 0) return null;
            var handle = OpenProcess(0x1000, false, id);
            if (handle == IntPtr.Zero) return null;
            try
            {
                return GetProcessTimes(handle, out var made, out _, out _, out _) ? id + " " + made : null;
            }
            finally
            {
                CloseHandle(handle);
            }
        }

        public void End(string program)
        {
            var id = Status().ProcessId;
            if (id == 0 || !IsOurProgram(id, program)) return;
            var handle = OpenProcess(0x1, false, id);
            if (handle == IntPtr.Zero || !TerminateProcess(handle, 1)) Say("It could not be ended: " + new Win32Exception(Marshal.GetLastWin32Error()).Message);
            if (handle != IntPtr.Zero) CloseHandle(handle);
        }

        private static bool IsOurProgram(uint process, string program)
        {
            var handle = OpenProcess(0x1000, false, process);
            if (handle == IntPtr.Zero) return false;
            try
            {
                var path = new StringBuilder(1024);
                var length = path.Capacity;
                if (!QueryFullProcessImageNameW(handle, 0, path, ref length) || !string.Equals(path.ToString(), program, StringComparison.OrdinalIgnoreCase)) return false;
                if (!OpenProcessToken(handle, 0x8, out var token)) return false;
                try
                {
                    using (var identity = new WindowsIdentity(token)) return identity.IsSystem;
                }
                finally
                {
                    CloseHandle(token);
                }
            }
            finally
            {
                CloseHandle(handle);
            }
        }

        /// <summary>Each line once in a row: the same thing can happen every second for a minute.</summary>
        private void Say(string line)
        {
            if (line != _said) _log(line);
            _said = line;
        }

        private ServiceStatus Status()
        {
            if (!QueryServiceStatusEx(_service, 0, out var status, Marshal.SizeOf(typeof(ServiceStatus)), out _)) throw new Win32Exception(Marshal.GetLastWin32Error());
            return status;
        }

        public void Dispose()
        {
            if (_service != IntPtr.Zero) CloseServiceHandle(_service);
            CloseServiceHandle(_manager);
        }

        [StructLayout(LayoutKind.Sequential)]
        private struct ServiceStatus
        {
            public int Kind, State, Accepts, ExitCode, OwnExitCode, CheckPoint, WaitHint;
            public uint ProcessId;
            public int Flags;
        }

        [StructLayout(LayoutKind.Sequential)]
        private struct Configuration
        {
            public uint Kind, StartKind, ErrorControl;
            public IntPtr Command, Group;
            public uint Tag;
            public IntPtr Needs, Account, DisplayName;
        }

        [DllImport("advapi32.dll", SetLastError = true, CharSet = CharSet.Unicode)] private static extern IntPtr OpenSCManagerW(string? machine, string? database, uint access);
        [DllImport("advapi32.dll", SetLastError = true, CharSet = CharSet.Unicode)] private static extern IntPtr OpenServiceW(IntPtr manager, string name, uint access);
        [DllImport("advapi32.dll")] private static extern bool CloseServiceHandle(IntPtr handle);
        [DllImport("advapi32.dll", SetLastError = true)] private static extern bool QueryServiceConfigW(IntPtr service, IntPtr memory, int size, out int needed);
        [DllImport("advapi32.dll", SetLastError = true)] private static extern bool QueryServiceStatusEx(IntPtr service, int kind, out ServiceStatus status, int size, out int needed);
        [DllImport("advapi32.dll", SetLastError = true)] private static extern bool StartServiceW(IntPtr service, int count, IntPtr words);
        [DllImport("advapi32.dll", SetLastError = true, CharSet = CharSet.Unicode)]
        private static extern bool ChangeServiceConfigW(IntPtr service, uint kind, uint start, uint errorControl, string? command, string? group, IntPtr tag,
            string? needs, string? account, string? password, string? displayName);
        [DllImport("advapi32.dll", SetLastError = true)] private static extern bool OpenProcessToken(IntPtr process, uint access, out IntPtr token);
        [DllImport("kernel32.dll", SetLastError = true)] private static extern IntPtr OpenProcess(uint access, bool inherit, uint process);
        [DllImport("kernel32.dll", SetLastError = true)] private static extern bool GetProcessTimes(IntPtr process, out long made, out long ended, out long kernel, out long user);
        [DllImport("kernel32.dll", SetLastError = true)] private static extern bool TerminateProcess(IntPtr process, uint exitCode);
        [DllImport("kernel32.dll")] private static extern bool CloseHandle(IntPtr handle);
        [DllImport("kernel32.dll", SetLastError = true, CharSet = CharSet.Unicode)]
        private static extern bool QueryFullProcessImageNameW(IntPtr process, int flags, StringBuilder path, ref int length);
        [DllImport("kernel32.dll", SetLastError = true)] private static extern bool GetNamedPipeServerProcessId(IntPtr pipe, out uint process);
        [DllImport("msi.dll", CharSet = CharSet.Unicode)] private static extern int MsiGetComponentPathW(string product, string component, StringBuilder path, ref int length);
        [DllImport("user32.dll")] private static extern int GetSystemMetrics(int what);
    }
}
