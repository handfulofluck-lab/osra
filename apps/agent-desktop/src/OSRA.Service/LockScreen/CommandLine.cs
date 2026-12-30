using System.Runtime.InteropServices;

namespace OSRA.Service.LockScreen;

/// <summary>With which words a program was started. Tells the lock page from the tray, which are the same program.</summary>
internal static class CommandLine
{
    public static string? Of(int processId)
    {
        var process = ScreenNative.OpenProcess(0x1000, false, processId);
        if (process == IntPtr.Zero) return null;
        try
        {
            using var memory = new Memory();
            _ = ScreenNative.NtQueryInformationProcess(process, 60, IntPtr.Zero, 0, out var size);
            if (size is <= 0 or > 70_000) return null;
            var answer = memory.Take(size);
            if (ScreenNative.NtQueryInformationProcess(process, 60, answer, size, out _) != 0) return null;
            var text = Marshal.PtrToStructure<ScreenNative.LsaText>(answer);
            return text.Buffer == IntPtr.Zero ? "" : Marshal.PtrToStringUni(text.Buffer, text.Length / 2);
        }
        finally
        {
            ScreenNative.CloseHandle(process);
        }
    }
}
