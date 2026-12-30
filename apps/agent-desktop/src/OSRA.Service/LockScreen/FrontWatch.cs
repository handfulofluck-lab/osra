using System.Diagnostics;
using System.Runtime.InteropServices;
using FamilyShield.Agent.Services;

namespace OSRA.Service.LockScreen;

/// <summary>
/// Writes to the log when the lock page wasn't in front for long: after how long, which program was, and what Windows answered to
/// the page's own try. It only looks and changes nothing. A thread of its own, because it has to belong to the page's desktop.
/// </summary>
internal static class FrontWatch
{
    public static void Run(IntPtr desktop, Func<bool> ours, Func<(int ProcessId, FrontTry? Try)?> page, Action<string> say, ManualResetEventSlim over)
    {
        if (!ScreenNative.SetThreadDesktop(desktop))
        {
            say($"Lock page front: no look ({Marshal.GetLastWin32Error()})");
            return;
        }
        var clock = Stopwatch.StartNew();
        var time = new FrontTime();
        while (!over.Wait(100))
        {
            _ = ScreenNative.GetWindowThreadProcessId(ScreenNative.GetForegroundWindow(), out var holder);
            var there = page();
            var away = there is { } open && holder != open.ProcessId && ours();
            if (time.Look(away, clock.Elapsed, () => $"{Who(holder)}, page {Answers(there!.Value.Try)}") is { } line) say($"Lock page front: {line}");
        }
    }

    private static string Who(int processId) =>
        processId == 0 ? "none" : Path.GetFileName(ProcessIdentityQuery.TryReadImagePath(processId)) ?? "unknown";

    // The answers of SendInput and SetForegroundWindow.
    private static string Answers(FrontTry? last) => last is null ? "-" : $"{last.Sent}/{(last.Allowed ? "yes" : "no")}";
}

/// <summary>What is worth a line: three seconds away, and the end of such a time. A new one begins at most once a minute.</summary>
internal sealed class FrontTime
{
    private static readonly TimeSpan Long = TimeSpan.FromSeconds(3), Between = TimeSpan.FromMinutes(1);
    private TimeSpan? _since, _said;
    private bool _open;

    public string? Look(bool away, TimeSpan now, Func<string> story)
    {
        if (away)
        {
            _since ??= now;
            if (_open || now - _since < Long || now - _said < Between) return null;
            _open = true;
            _said = now;
            return $"not there after {(int)(now - _since.Value).TotalMilliseconds} ms, {story()}";
        }
        var line = _open ? $"back after {(int)(now - _since!.Value).TotalMilliseconds} ms" : null;
        _since = null;
        _open = false;
        return line;
    }
}
