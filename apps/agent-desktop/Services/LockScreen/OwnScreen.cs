using System.IO.Pipes;
using System.Runtime.InteropServices;
using Microsoft.Win32.SafeHandles;

namespace FamilyShield.Agent.Services;

/// <summary>What the lock page needs to know when it lies on a desktop of its own.</summary>
internal sealed class OwnScreen
{
    /// <summary>Runs the page's message loop on a thread that belongs to that desktop.</summary>
    public required Action<Action> StartLoop { get; init; }
    public required Action<Aid> Toggle { get; init; }
    public required Action Sos { get; init; }
}

/// <summary>
/// The lock page as a program of its own: "OSRA.exe --lock-page desktop in out". The helper of the service starts it with
/// the person's own few rights, and gives it the desktop and the two pipes already open. It decides nothing: the service
/// checks the PIN and ends the page. When the helper is gone, the page goes back to the ordinary desktop and ends.
/// </summary>
internal static class LockPageProgram
{
    public const string Argument = "--lock-page";

    public static int Run(string desktop, string input, string output)
    {
        // The service starts it with .NET's own entry for debuggers closed. .NET has no setting in a file for that, so
        // without the variable there is no page here.
        if (Environment.GetEnvironmentVariable("DOTNET_EnableDiagnostics") != "0") return 5;
        // Our own words lie in a library of ours, so they are read before the next step.
        _ = AgentStrings.AppName();
        _ = AgentStrings.Get("OverlayUnlockButton");
        // From here on Windows loads only libraries that Microsoft has signed into this program.
        uint onlyMicrosoft = 1;
        if (!SetProcessMitigationPolicy(8, ref onlyMicrosoft, sizeof(uint))) return 5;

        using var incoming = new AnonymousPipeClientStream(PipeDirection.In, Handle(input));
        using var outgoing = new AnonymousPipeClientStream(PipeDirection.Out, Handle(output));
        var place = new IntPtr(long.Parse(desktop));
        var link = new Link(outgoing);
        LockOverlay.Own = new OwnScreen
        {
            StartLoop = loop => StartOn(place, loop),
            Toggle = aid => link.Say(new ScreenMessage(ScreenMessageKind.aid) { Aid = aid }),
            Sos = () => link.Say(new ScreenMessage(ScreenMessageKind.sos)),
        };
        using var report = new System.Threading.Timer(_ => link.Report(), null, Timeout.Infinite, Timeout.Infinite);
        // TRIAL: can this page make speech by itself, with only Microsoft's libraries?
        var speaker = new Thread(() =>
        {
            var said = "";
            try
            {
                dynamic voice = Activator.CreateInstance(Type.GetTypeFromProgID("SAPI.SpVoice", true)!)!;
                var voices = voice.GetVoices();
                said = $"{(int)voices.Count} voices:";
                for (var i = 0; i < (int)voices.Count; i++) said += $" {(string)voices.Item(i).GetDescription()};";
                dynamic memory = Activator.CreateInstance(Type.GetTypeFromProgID("SAPI.SpMemoryStream", true)!)!;
                voice.AudioOutputStream = memory;
                var watch = System.Diagnostics.Stopwatch.StartNew();
                voice.Speak(AgentStrings.OverlayLockedMessage(), 0);
                said += $" made {((byte[])memory.GetData()).Length} bytes of sound in {watch.ElapsedMilliseconds} ms";
            }
            catch (Exception ex)
            {
                said += $" stopped: {ex.GetType().Name} 0x{ex.HResult:X8} {ex.Message}";
            }
            try { System.IO.File.WriteAllText(@"C:\Windows\Temp\osra-said-" + Environment.ProcessId + ".txt", said); }
            catch (Exception) { }
        }) { IsBackground = true };
        speaker.SetApartmentState(ApartmentState.STA);
        speaker.Start();
        // TRIAL: does anything read this page aloud?
        using var heard = new System.Threading.Timer(_ =>
        {
            try { System.IO.File.WriteAllText(@"C:\Windows\Temp\osra-heard-" + Environment.ProcessId + ".txt", UiaClientsAreListening() + " " + (SystemParametersInfo(0x46, 0, out var on, 0) && on) + " " + CountedButton.Asked); }
            catch (Exception) { }
        }, null, 500, 500);
        try
        {
            while (ScreenChannel.Read(incoming) is { } message)
            {
                switch (message.Kind)
                {
                    case ScreenMessageKind.show:
                        var (title, text) = Words(message.Reason!.Value);
                        LockOverlay.Show(LockReason.Parent, title, text, link.Check);
                        report.Change(0, 250);
                        break;
                    case ScreenMessageKind.pin_result:
                        link.Answer(message);
                        break;
                    case ScreenMessageKind.sos_result:
                        LockOverlay.Post(() => SosHotkey.ShowAnswer(message.Accepted));
                        break;
                    case ScreenMessageKind.away:
                        LockOverlay.Post(() => LockOverlay.TypeAgain(byWindows: message.WindowsOwn));
                        break;
                    case ScreenMessageKind.aids:
                        LockOverlay.Post(() => LockOverlay.ShowAids(message.Running ?? []));
                        break;
                }
            }
            return 0;
        }
        catch (Exception)
        {
            return 6;
        }
        finally
        {
            ToTheOrdinaryDesktop();
        }
    }

    [DllImport("uiautomationcore.dll")] private static extern bool UiaClientsAreListening();
    [DllImport("user32.dll", EntryPoint = "SystemParametersInfoW")] private static extern bool SystemParametersInfo(uint what, uint size, out bool value, uint flags);

    /// <summary>The same as on the tray's page.</summary>
    private static (string Title, string Text) Words(PageReason reason) => reason switch
    {
        PageReason.Paused => (AgentStrings.OverlayPausedTitle(), AgentStrings.OverlayPausedMessage()),
        PageReason.WoundDown => (AgentStrings.AppName(), AgentStrings.OverlayWindDownMessage()),
        _ => (AgentStrings.OverlayLockedTitle(), AgentStrings.OverlayLockedMessage()),
    };

    /// <summary>
    /// Mostly the helper has done it already. Windows refuses it while its own page is in front (sign-in, Ctrl+Alt+Del), so
    /// the program waits for the end of that.
    /// </summary>
    private static void ToTheOrdinaryDesktop()
    {
        var ordinary = OpenDesktop("Default", 0, false, 0x0100);
        if (ordinary == IntPtr.Zero) return;
        for (var i = 0; i < 300 && !SwitchDesktop(ordinary); i++) Thread.Sleep(200);
        CloseDesktop(ordinary);
    }

    private static SafePipeHandle Handle(string number) => new(new IntPtr(long.Parse(number)), ownsHandle: true);

    private delegate uint NativeStart(IntPtr unused);
    private static NativeStart? _start;

    /// <summary>
    /// .NET makes a hidden window for a thread of this kind before our code runs, and then Windows refuses to move it to
    /// another desktop. So Windows makes the thread, and the desktop comes first.
    /// </summary>
    private static void StartOn(IntPtr desktop, Action loop)
    {
        _start = _ =>
        {
            try
            {
                if (!SetThreadDesktop(desktop)) Environment.Exit(7);
                _ = OleInitialize(IntPtr.Zero);
                loop();
            }
            catch (Exception)
            {
                Environment.Exit(8); // the helper sees it and shows the ordinary desktop
            }
            return 0;
        };
        var thread = CreateThread(IntPtr.Zero, IntPtr.Zero, _start, IntPtr.Zero, 0, out _);
        if (thread == IntPtr.Zero) Environment.Exit(9);
        CloseHandle(thread);
    }

    private sealed class Link(Stream outgoing)
    {
        private readonly object _gate = new();
        private (string Id, TaskCompletionSource<PinReply> Reply)? _question;
        private int _looking;

        public void Say(ScreenMessage message)
        {
            try
            {
                ScreenChannel.Write(outgoing, message);
            }
            catch (Exception ex) when (ex is IOException or ObjectDisposedException)
            {
                // The helper is gone. The reader sees it too and ends the page.
            }
        }

        /// <summary>The look goes through the page's own thread, so a page that hangs says nothing.</summary>
        public void Report()
        {
            if (Interlocked.Exchange(ref _looking, 1) == 1) return;
            var (open, inFront) = LockOverlay.Look();
            if (open) Say(new ScreenMessage(ScreenMessageKind.report) { InFront = inFront });
            Volatile.Write(ref _looking, 0);
        }

        public async Task<PinReply> Check(string entered)
        {
            var digits = ParentPinPolicy.NormalizeDigits(entered);
            if (!ParentPinPolicy.IsWellFormed(digits)) return PinAnswer.Wrong;
            var id = Guid.NewGuid().ToString("N");
            var reply = new TaskCompletionSource<PinReply>(TaskCreationOptions.RunContinuationsAsynchronously);
            lock (_gate) _question = (id, reply);
            Say(new ScreenMessage(ScreenMessageKind.pin) { Id = id, Text = digits });
            try
            {
                return await reply.Task.WaitAsync(ServiceLink.PinTimeout);
            }
            catch (TimeoutException)
            {
                return PinAnswer.NoAnswer;
            }
        }

        public void Answer(ScreenMessage message)
        {
            lock (_gate)
                if (_question?.Id == message.Id) _question?.Reply.TrySetResult(new PinReply(message.Answer!.Value, message.Minutes));
        }
    }

    [DllImport("kernel32.dll", SetLastError = true)]
    private static extern bool SetProcessMitigationPolicy(int policy, ref uint value, nint size);

    [DllImport("kernel32.dll", SetLastError = true)]
    private static extern IntPtr CreateThread(IntPtr attributes, IntPtr stack, NativeStart start, IntPtr parameter, uint flags, out uint id);

    [DllImport("kernel32.dll")]
    private static extern bool CloseHandle(IntPtr handle);

    [DllImport("ole32.dll")]
    private static extern int OleInitialize(IntPtr reserved);

    [DllImport("user32.dll", SetLastError = true)]
    private static extern bool SetThreadDesktop(IntPtr desktop);

    [DllImport("user32.dll", SetLastError = true, CharSet = CharSet.Unicode, EntryPoint = "OpenDesktopW")]
    private static extern IntPtr OpenDesktop(string name, uint flags, bool inherit, uint access);

    [DllImport("user32.dll", SetLastError = true)]
    private static extern bool SwitchDesktop(IntPtr desktop);

    [DllImport("user32.dll")]
    private static extern bool CloseDesktop(IntPtr desktop);
}
