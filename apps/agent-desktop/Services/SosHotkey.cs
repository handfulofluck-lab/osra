using System.Drawing;
using System.Runtime.InteropServices;
using System.Windows.Forms;

namespace FamilyShield.Agent.Services;

/// <summary>
/// Feature #14 SOS hotkey: Shift+F11 posts a critical 'sos' alert to the parent and shows a
/// short topmost confirmation. The hotkey lives on a message-only window (HWND_MESSAGE) whose
/// thread runs a classic GetMessage loop in the per-user tray. Release always registers it;
/// Debug honors FS_SOS_HOTKEY for local development.
/// </summary>
public sealed class SosHotkey : BackgroundService
{
    /// <summary>Env gate: only "1" enables the SOS hotkey (Windows-integration).</summary>
    public const string EnvVar = "FS_SOS_HOTKEY";

    private const int HotkeyId = 0x4653; // 'FS'
    private const uint ModShift = 0x0004; // MOD_SHIFT
    private const uint VkF11 = 0x7A; // VK_F11
    private const uint WmQuit = 0x0012;
    private const uint WmHotkey = 0x0312;
    private const uint WmTimer = 0x0113;
    private static readonly IntPtr HwndMessage = new(-3); // HWND_MESSAGE

    private readonly ILogger<SosHotkey> _log;
    private readonly ITrayCommandSink? _sink;
    private readonly Action<bool?> _feedback;
    private readonly ServiceLink? _service;
    private HotkeyLoop? _loop;

    /// <summary>Creates the worker.</summary>
    public SosHotkey(ILogger<SosHotkey> log, ITrayCommandSink? sink = null,
        TrayUserActions? actions = null, Action<bool?>? feedback = null, ServiceLink? service = null)
    {
        _service = service;
        _log = log;
        _sink = sink;
        _feedback = feedback ?? ShowFeedback;
        if (actions is not null) actions.SosResult = accepted => _feedback(accepted);
    }

    /// <summary>True when FS_SOS_HOTKEY=1.</summary>
    public static bool IsEnabled =>
        string.Equals(Environment.GetEnvironmentVariable(EnvVar), "1", StringComparison.Ordinal);

    /// <summary>Builds the SOS alert payload; the pure seam the unit tests assert against.</summary>
    internal static AlertDto BuildAlert(AgentConfig config) => new()
    {
        DeviceId = config.DeviceId,
        ChildId = config.ChildId,
        Severity = "critical",
        Category = "sos",
        Title = $"SOS from {Environment.MachineName}",
        Body = "The SOS hotkey (Shift+F11) was pressed",
        Metadata = new Dictionary<string, object>
        {
            ["deviceId"] = config.DeviceId ?? "",
        },
    };

    /// <summary>Runs the hotkey loop until stopped; every failure is swallowed, never thrown.</summary>
    protected override async Task ExecuteAsync(CancellationToken stoppingToken)
    {
        if (_service is not null) await _service.WhenPaired(stoppingToken);
        _loop = new HotkeyLoop(_log, OnHotkeyPressed);
        try
        {
            _loop.Start();
            await Task.Delay(Timeout.InfiniteTimeSpan, stoppingToken);
        }
        catch (OperationCanceledException)
        {
            // normal shutdown
        }
        catch (Exception ex)
        {
            _log.LogError(ex, "SOS hotkey worker failed");
        }
        finally
        {
            _loop.Stop();
            _loop = null;
        }
    }

    internal void OnHotkeyPressed()
    {
        if (_sink is null)
        {
            _log.LogError("SOS alert was not sent: no service sink is registered.");
            _feedback(false);
            return;
        }
        _feedback(null);
        _ = SendSos();
    }

    private async Task SendSos()
    {
        try
        {
            await _sink!.SendAsync(new TrayMessage(TrayMessageKind.sos));
        }
        catch (Exception ex)
        {
            _log.LogError(ex, "SOS hotkey handling failed");
            _feedback(false);
        }
    }

    /// <summary>The answer to an SOS, on the thread of the lock page's own program.</summary>
    internal static void ShowAnswer(bool? accepted) => SosToast.Show(accepted);

    internal static bool TakeKeys(IntPtr window, int id) => HotkeyLoop.Take(window, id);

    private void ShowFeedback(bool? accepted) =>
        _loop?.Post(() => SosToast.Show(accepted));

    /// <summary>Does something on the thread of the key, where the answer window lives.</summary>
    internal void Post(Action action) => _loop?.Post(action);

    internal static string FeedbackText(bool? accepted, System.Globalization.CultureInfo? culture = null) => accepted switch
    {
        true => AgentStrings.SosFeedbackSent(culture),
        false => AgentStrings.SosFeedbackFailed(culture),
        null => AgentStrings.SosFeedbackSending(culture),
    };

    /// <summary>Message-only window + GetMessage loop on a dedicated STA thread.</summary>
    private sealed class HotkeyLoop
    {
        private readonly ILogger _log;
        private readonly Action _onHotkey;
        private readonly ManualResetEventSlim _ready = new();
        private Thread? _thread;
        private IntPtr _hwnd;
        private SynchronizationContext? _context;

        public HotkeyLoop(ILogger log, Action onHotkey)
        {
            _log = log;
            _onHotkey = onHotkey;
        }

        public void Start()
        {
            _thread = new Thread(Run)
            {
                IsBackground = true,
                Name = "FamilyShieldSosHotkey",
            };
            _thread.SetApartmentState(ApartmentState.STA);
            _thread.Start();
            _ready.Wait(); // released even when registration fails, so Start never hangs
        }

        public void Stop()
        {
            try
            {
                // WM_QUIT makes GetMessage return 0; the loop's finally unregisters the hotkey.
                if (_hwnd != IntPtr.Zero) PostMessage(_hwnd, WmQuit, IntPtr.Zero, IntPtr.Zero);
                _thread?.Join(millisecondsTimeout: 2000);
            }
            catch (Exception)
            {
                // the thread is background and dies with the process
            }
        }

        public static bool Take(IntPtr window, int id) => RegisterHotKey(window, id, ModShift, VkF11);

        public void Post(Action action) => _context?.Post(_ => action(), null);

        private void Run()
        {
            IntPtr hwnd = IntPtr.Zero;
            SynchronizationContext.SetSynchronizationContext(new WindowsFormsSynchronizationContext());
            _context = SynchronizationContext.Current;
            // An error in the answer window must never end this loop: the SOS key would be dead until the next start. Without
            // this line Windows Forms keeps such an error to itself and opens a dialog of its own, with a button to quit.
            Application.ThreadException += (_, error) => _log.LogError(error.Exception, "The answer to an SOS failed");
            try
            {
                hwnd = CreateWindowEx(0, "Message", "FamilyShieldSOS", 0, 0, 0, 0, 0,
                    HwndMessage, IntPtr.Zero, IntPtr.Zero, IntPtr.Zero);
                _hwnd = hwnd;
                if (hwnd == IntPtr.Zero)
                {
                    _log.LogWarning("SOS hotkey has no window (win32 {Error}); SOS hotkey disabled", Marshal.GetLastWin32Error());
                    return;
                }
                if (Take(hwnd, HotkeyId))
                {
                    _log.LogInformation("SOS hotkey registered: Shift+F11");
                }
                else
                {
                    // Such as the lock page on its own desktop, which sends the SOS itself. When it has gone, the keys must work here.
                    _log.LogWarning("SOS hotkey registration failed (win32 {Error}); another program has it, so it is tried again each second",
                        Marshal.GetLastWin32Error());
                    SetTimer(hwnd, HotkeyId, 1000, IntPtr.Zero);
                }
                _ready.Set();
                while (GetMessage(out var msg, IntPtr.Zero, 0, 0))
                {
                    if (msg.Message == WmTimer && msg.Hwnd == hwnd)
                    {
                        if (!Take(hwnd, HotkeyId)) continue;
                        KillTimer(hwnd, HotkeyId);
                        _log.LogInformation("SOS hotkey registered: Shift+F11");
                    }
                    else if (msg.Message == WmHotkey)
                    {
                        try
                        {
                            _onHotkey();
                        }
                        catch (Exception ex)
                        {
                            _log.LogError(ex, "SOS hotkey callback failed");
                        }
                    }
                    // Everything else belongs to a window of this thread: the answer to the SOS, and the call that opens it.
                    else
                    {
                        try
                        {
                            DispatchMessage(ref msg);
                        }
                        catch (Exception ex)
                        {
                            _log.LogError(ex, "A message for the answer to an SOS failed");
                        }
                    }
                }
            }
            catch (Exception ex)
            {
                _log.LogError(ex, "SOS hotkey message loop crashed");
            }
            finally
            {
                try
                {
                    if (hwnd != IntPtr.Zero)
                    {
                        UnregisterHotKey(hwnd, HotkeyId);
                        DestroyWindow(hwnd);
                    }
                }
                catch (Exception)
                {
                    // best-effort cleanup
                }
                _ready.Set();
            }
        }

        [DllImport("user32.dll", SetLastError = true, CharSet = CharSet.Unicode)]
        private static extern IntPtr CreateWindowEx(int dwExStyle, string lpClassName, string lpWindowName,
            int dwStyle, int x, int y, int nWidth, int nHeight, IntPtr hWndParent, IntPtr hMenu,
            IntPtr hInstance, IntPtr lpParam);

        [DllImport("user32.dll", SetLastError = true)]
        [return: MarshalAs(UnmanagedType.Bool)]
        private static extern bool RegisterHotKey(IntPtr hWnd, int id, uint fsModifiers, uint vk);

        [DllImport("user32.dll", SetLastError = true)]
        private static extern nint SetTimer(IntPtr hWnd, nint id, uint milliseconds, IntPtr callback);

        [DllImport("user32.dll", SetLastError = true)]
        [return: MarshalAs(UnmanagedType.Bool)]
        private static extern bool KillTimer(IntPtr hWnd, nint id);

        [DllImport("user32.dll", SetLastError = true)]
        [return: MarshalAs(UnmanagedType.Bool)]
        private static extern bool UnregisterHotKey(IntPtr hWnd, int id);

        [DllImport("user32.dll", SetLastError = true)]
        [return: MarshalAs(UnmanagedType.Bool)]
        private static extern bool DestroyWindow(IntPtr hWnd);

        [DllImport("user32.dll", SetLastError = true)]
        [return: MarshalAs(UnmanagedType.Bool)]
        private static extern bool PostMessage(IntPtr hWnd, uint msg, IntPtr wParam, IntPtr lParam);

        [DllImport("user32.dll")]
        [return: MarshalAs(UnmanagedType.Bool)]
        private static extern bool GetMessage(out NativeMessage lpMsg, IntPtr hWnd, uint wMsgFilterMin, uint wMsgFilterMax);

        [DllImport("user32.dll", EntryPoint = "DispatchMessageW")]
        private static extern IntPtr DispatchMessage(ref NativeMessage lpMsg);

        [StructLayout(LayoutKind.Sequential)]
        private struct NativeMessage
        {
            public IntPtr Hwnd;
            public uint Message;
            public IntPtr WParam;
            public IntPtr LParam;
            public uint Time;
            public int PtX;
            public int PtY;
        }
    }

    /// <summary>
    /// Topmost confirmation shown after an SOS; auto-dismisses after 10 s so the child is never
    /// left with a stuck topmost window. Pipe results are posted back to the hotkey message loop.
    /// </summary>
    private static class SosToast
    {
        private static SosToastForm? _open;

        public static void Show(bool? accepted)
        {
            try
            {
                _open?.Close();
                _open = new SosToastForm(accepted);
                _open.FormClosed += (_, __) =>
                {
                    _open = null;
                    LockOverlay.Above = IntPtr.Zero;
                };
                _open.Show();
                LockOverlay.Above = _open.Handle;
            }
            catch (Exception)
            {
                // never break the hotkey loop over a confirmation window
            }
        }
    }

    private sealed class SosToastForm : Form
    {
        // Over the lock page it must not take the keys from somebody who types the PIN.
        protected override bool ShowWithoutActivation => LockOverlay.IsOpen;

        public SosToastForm(bool? accepted)
        {
            Text = AgentStrings.SosToastTitle();
            FormBorderStyle = FormBorderStyle.FixedDialog;
            StartPosition = FormStartPosition.CenterScreen;
            TopMost = true;
            ShowInTaskbar = false;
            MaximizeBox = false;
            MinimizeBox = false;
            Width = 380;
            Height = 150;
            BackColor = Color.FromArgb(0x1F, 0x2A, 0x44);
            AgentStrings.ApplyFormDirection(this);

            var messageLabel = new Label
            {
                Dock = DockStyle.Fill,
                TextAlign = ContentAlignment.MiddleCenter,
                ForeColor = Color.White,
                Font = new Font(FontFamily.GenericSansSerif, 14f, FontStyle.Bold),
                Text = FeedbackText(accepted),
            };
            var okButton = new Button { Text = AgentStrings.SosToastOk(), Dock = DockStyle.Bottom, Height = 34, BackColor = SystemColors.Control };
            okButton.Click += (_, __) => Close();

            Controls.Add(messageLabel);
            Controls.Add(okButton);

            // WinForms Timer ticks on this thread's message loop; auto-dismiss after 10 s.
            var autoClose = new System.Windows.Forms.Timer { Interval = 10_000 };
            autoClose.Tick += (_, __) => { autoClose.Stop(); Close(); };
            FormClosed += (_, __) => autoClose.Dispose();
            autoClose.Start();
        }
    }
}
