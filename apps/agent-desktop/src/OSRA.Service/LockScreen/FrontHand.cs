using System.Diagnostics;
using System.Runtime.InteropServices;
using FamilyShield.Agent.Services;

namespace OSRA.Service.LockScreen;

/// <summary>
/// The lock page comes back to the front by itself. When that takes long, the helper does the same for it. A thread of its own,
/// because it has to belong to the page's desktop.
/// </summary>
internal sealed class FrontHand(IntPtr desktop, Func<bool> ours, Func<(int ProcessId, FrontTry? Try)?> page, Action<string> say)
{
    private static readonly TimeSpan Worth = TimeSpan.FromSeconds(3), Between = TimeSpan.FromMinutes(1);

    public void Run(ManualResetEventSlim over)
    {
        if (!ScreenNative.SetThreadDesktop(desktop))
        {
            say($"Lock page front: no look ({Marshal.GetLastWin32Error()})");
            return;
        }
        var clock = Stopwatch.StartNew();
        var wait = new FrontWait();
        var saidAt = -Between;
        var story = "";
        while (!over.Wait(100))
        {
            var now = clock.Elapsed;
            var front = ScreenNative.GetForegroundWindow();
            _ = ScreenNative.GetWindowThreadProcessId(front, out var holder);
            var there = page();
            var away = there is { } open && holder != open.ProcessId && ours();
            if (!away && wait.Helped > 0 && (wait.Lasted(now) >= Worth || now - saidAt >= Between))
            {
                saidAt = now;
                say($"Lock page front: back after {(int)wait.Lasted(now).TotalMilliseconds} ms, {story}, tries {wait.Helped}");
            }
            if (!wait.Help(away, now)) continue;
            if (wait.Helped == 1) story = $"{Who(holder)}, page {Answers(there!.Value.Try)}";
            var answers = Take(there!.Value);
            if (wait.Helped == 1) story += $", helper {Answers(answers)}";
            if (wait.Helped != 10) continue;
            saidAt = now;
            say($"Lock page front: not back after {(int)wait.Lasted(now).TotalMilliseconds} ms, {story}, tries 10, now {Answers(answers)}");
        }
    }

    /// <summary>The page names its window. It belongs to the person, so only a window of the page itself counts.</summary>
    private static FrontTry? Take((int ProcessId, FrontTry? Try) page)
    {
        if (page.Try is not { } last) return null;
        var window = new IntPtr(last.Window);
        _ = ScreenNative.GetWindowThreadProcessId(window, out var owner);
        if (owner != page.ProcessId) return null;
        var (sent, allowed) = ScreenFront.TakeTheKeys(window);
        return new FrontTry(last.Window, sent, allowed);
    }

    private static string Who(int processId)
    {
        if (processId == 0) return "none";
        return Path.GetFileName(ProcessIdentityQuery.TryReadImagePath(processId)) ?? "unknown";
    }

    // The answers of SendInput and SetForegroundWindow.
    private static string Answers(FrontTry? last) => last is null ? "-" : $"{last.Sent}/{(last.Allowed ? "yes" : "no")}";
}

/// <summary>When the helper has to act: after the page has had time for its own tries, then twice a second, later once in two seconds.</summary>
internal sealed class FrontWait
{
    private static readonly TimeSpan First = TimeSpan.FromMilliseconds(600);
    private TimeSpan? _since;
    private TimeSpan _next;

    public int Helped { get; private set; }

    public TimeSpan Lasted(TimeSpan now) => _since is { } since ? now - since : TimeSpan.Zero;

    public bool Help(bool away, TimeSpan now)
    {
        if (!away)
        {
            _since = null;
            Helped = 0;
            return false;
        }
        if (_since is null)
        {
            _since = now;
            _next = now + First;
        }
        if (now < _next) return false;
        Helped++;
        _next = now + TimeSpan.FromMilliseconds(Helped < 10 ? 500 : 2000);
        return true;
    }
}
