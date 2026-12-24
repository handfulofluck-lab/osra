using System.Drawing;
using System.Runtime.InteropServices;
using System.Text.Json;
using System.Windows.Forms;

namespace FamilyShield.Agent.Services;

/// <summary>
/// Feature #14 SOS hotkey: Shift+F11 posts a critical 'sos' alert to the parent and shows a
/// short topmost confirmation. The hotkey lives on a message-only window (HWND_MESSAGE) whose
/// thread runs a classic GetMessage loop in the per-user tray. Release always registers it;
/// Debug honors FS_SOS_HOTKEY for local development.
/// #2032: the tray asks the Windows location service for the last known fix (at most 1.5 s) before
/// sending the press to the service, and for a fresh fix within 10 s afterwards; neither ever delays
/// or blocks the alert.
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
    private static readonly IntPtr HwndMessage = new(-3); // HWND_MESSAGE

    // #2032 UI/UX Bureau (8030141065): the toast card is one fixed dark palette; the OK button is white
    // text on the card colour (contrast well over 4.5 : 1) with a visible white frame, thicker while it has
    // the keyboard focus. A test row checks the two colours.
    internal static readonly Color ToastCardColor = Color.FromArgb(0x1F, 0x2A, 0x44);
    internal static readonly Color ToastButtonColor = Color.FromArgb(0x1F, 0x2A, 0x44);
    internal static readonly Color ToastButtonTextColor = Color.White;
    internal static readonly Color ToastButtonBorderColor = Color.White;

    private readonly ILogger<SosHotkey> _log;
    private readonly ITrayCommandSink? _sink;
    private readonly ITrayLocationSource? _location;
    private readonly Action<SosFeedback?> _feedback;
    private HotkeyLoop? _loop;

    /// <summary>Creates the worker.</summary>
    public SosHotkey(ILogger<SosHotkey> log, ITrayCommandSink? sink = null,
        TrayUserActions? actions = null, Action<SosFeedback?>? feedback = null, ITrayLocationSource? location = null)
    {
        _log = log;
        _sink = sink;
        _location = location;
        _feedback = feedback ?? ShowFeedback;
        if (actions is not null) actions.SosResult = result => _feedback(result);
    }

    /// <summary>True when FS_SOS_HOTKEY=1.</summary>
    public static bool IsEnabled =>
        string.Equals(Environment.GetEnvironmentVariable(EnvVar), "1", StringComparison.Ordinal);

    /// <summary>Builds the SOS alert payload; the pure seam the unit tests assert against.</summary>
    internal static AlertDto BuildAlert(AgentConfig config) => BuildAlert(config, fix: null, now: DateTimeOffset.UtcNow);

    /// <summary>
    /// Builds the SOS alert payload with the five location keys when there is a usable fix captured at
    /// the tap (#2032); without one the metadata carries only the device id, as before.
    /// </summary>
    internal static AlertDto BuildAlert(AgentConfig config, SosFix? fix, DateTimeOffset now)
    {
        var metadata = new Dictionary<string, object>
        {
            ["deviceId"] = config.DeviceId ?? "",
        };
        foreach (var pair in SosLocationPolicy.Metadata(fix, now)) metadata[pair.Key] = pair.Value;
        return new AlertDto
        {
            DeviceId = config.DeviceId,
            ChildId = config.ChildId,
            Severity = "critical",
            Category = "sos",
            Title = $"SOS from {Environment.MachineName}",
            Body = "The SOS hotkey (Shift+F11) was pressed",
            Metadata = metadata,
        };
    }

    /// <summary>Runs the hotkey loop until stopped; every failure is swallowed, never thrown.</summary>
    protected override async Task ExecuteAsync(CancellationToken stoppingToken)
    {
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
            _feedback(new SosFeedback(SosOutcome.refused));
            return;
        }
        _feedback(null);
        _ = SendSosAsync(DateTimeOffset.UtcNow, Environment.TickCount64);
    }

    private async Task SendSosAsync(DateTimeOffset tappedAt, long tapTickMs)
    {
        try
        {
            var fix = await AcquireFixAsync(
                _location is null ? null : (wait, ct) => _location.TryGetLastKnownAsync(wait, ct),
                TimeSpan.FromMilliseconds(SosDeliveryPolicy.LastFixBudgetMs)).ConfigureAwait(false);
            var payload = new SosTapWire
            {
                TappedAtMs = tappedAt.ToUnixTimeMilliseconds(),
                TapTickMs = tapTickMs,
                Location = SosFixWire.From(fix),
            };
            await _sink!.SendAsync(new TrayMessage(TrayMessageKind.sos, JsonSerializer.SerializeToElement(payload)));
            _ = FollowUpFreshFixAsync(tappedAt);
        }
        catch (Exception ex)
        {
            _log.LogError(ex, "SOS hotkey handling failed");
            _feedback(new SosFeedback(SosOutcome.refused));
        }
    }

    /// <summary>
    /// Waits for a Windows fix at most <paramref name="budget"/> — also when the Windows location call
    /// itself hangs and never answers (#2032, Ahmed's first row). A fix that arrives late is dropped.
    /// </summary>
    private async Task<SosFix?> AcquireFixAsync(Func<TimeSpan, CancellationToken, Task<SosFix?>>? get, TimeSpan budget)
    {
        if (get is null || budget <= TimeSpan.Zero) return null;
        Task<SosFix?> task;
        try
        {
            task = get(budget, CancellationToken.None);
        }
        catch (Exception ex)
        {
            _log.LogDebug("Windows location was not available: {Kind}", ex.GetType().Name);
            return null;
        }
        var finished = await Task.WhenAny(task, Task.Delay(budget)).ConfigureAwait(false);
        if (finished != task)
        {
            _ = task.ContinueWith(t => _ = t.Exception, TaskContinuationOptions.OnlyOnFaulted);
            return null;
        }
        try
        {
            return await task.ConfigureAwait(false);
        }
        catch (Exception ex)
        {
            _log.LogDebug("Windows location was not available: {Kind}", ex.GetType().Name);
            return null;
        }
    }

    /// <summary>
    /// A fresh fix that arrives within 10 s of the press goes to the service as a location ping so it
    /// reaches the open SOS (#2032). Best effort: it never makes a second alert and never changes the first.
    /// </summary>
    private async Task FollowUpFreshFixAsync(DateTimeOffset tappedAt)
    {
        if (_location is null || _sink is null) return;
        try
        {
            var remaining = TimeSpan.FromMilliseconds(SosDeliveryPolicy.FreshFixBudgetMs) - (DateTimeOffset.UtcNow - tappedAt);
            if (remaining <= TimeSpan.Zero) return;
            var fresh = await AcquireFixAsync(_location.TryGetFreshAsync, remaining).ConfigureAwait(false);
            if (fresh is null) return;
            if (DateTimeOffset.UtcNow - tappedAt > TimeSpan.FromMilliseconds(SosDeliveryPolicy.FreshFixBudgetMs)) return;
            await _sink.SendAsync(new TrayMessage(TrayMessageKind.sos_location, JsonSerializer.SerializeToElement(SosFixWire.From(fresh))));
        }
        catch (Exception ex)
        {
            _log.LogDebug("SOS fresh fix follow-up did not complete: {Kind}", ex.GetType().Name);
        }
    }

    private void ShowFeedback(SosFeedback? result) =>
        _loop?.Post(() => SosToast.Show(result));

    /// <summary>
    /// The toast title for each state (#2032): Sending while in flight, then the words agreed for the
    /// computer — "Alert sent" only after the server confirmed it, "Not sent yet" when it is waiting,
    /// "Alert not sent" when it was refused or given up after 24 hours. No countdown line on Windows;
    /// the key press sends at once.
    /// </summary>
    internal static string FeedbackTitle(SosFeedback? result, System.Globalization.CultureInfo? culture = null) => result?.Outcome switch
    {
        null => AgentStrings.SosFeedbackSending(culture),
        SosOutcome.sent => AgentStrings.SosFeedbackSent(culture),
        SosOutcome.queued => AgentStrings.SosNotSentTitle(culture),
        _ => AgentStrings.SosFeedbackFailed(culture),
    };

    /// <summary>
    /// The body under the title, from Claude's table of 24 Dec (the English and Neon's French, Turkish and
    /// Urdu are applied; Arabic, Indonesian and Malay keep the short title only until their Bureaus' lines
    /// arrive). Sending and an older service result without a body show no body at all.
    /// </summary>
    internal static string FeedbackBody(SosFeedback? result, System.Globalization.CultureInfo? culture = null)
    {
        if (result is null || !AgentStrings.SosBodySupplied(culture)) return string.Empty;
        return result.Outcome switch
        {
            SosOutcome.sent => AgentStrings.SosSentBody(culture),
            SosOutcome.queued => AgentStrings.SosNotSentBody(culture),
            SosOutcome.refused => AgentStrings.SosFailedBody(culture),
            SosOutcome.expired => AgentStrings.SosExpiredBody(culture),
            _ => string.Empty,
        };
    }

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

        public void Post(Action action) => _context?.Post(_ => action(), null);

        private void Run()
        {
            IntPtr hwnd = IntPtr.Zero;
            SynchronizationContext.SetSynchronizationContext(new WindowsFormsSynchronizationContext());
            _context = SynchronizationContext.Current;
            try
            {
                hwnd = CreateWindowEx(0, "Message", "FamilyShieldSOS", 0, 0, 0, 0, 0,
                    HwndMessage, IntPtr.Zero, IntPtr.Zero, IntPtr.Zero);
                _hwnd = hwnd;
                if (hwnd == IntPtr.Zero || !RegisterHotKey(hwnd, HotkeyId, ModShift, VkF11))
                {
                    _log.LogWarning("SOS hotkey registration failed (win32 {Error}); SOS hotkey disabled",
                        Marshal.GetLastWin32Error());
                    return;
                }
                _log.LogInformation("SOS hotkey registered: Shift+F11");
                _ready.Set();
                while (GetMessage(out var msg, IntPtr.Zero, 0, 0))
                {
                    if (msg.Message == WmHotkey)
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
    /// <summary>
    /// #2032 UI/UX Bureau (8030801634): the window grows with the text. At 150 % and 200 % Windows text
    /// size the fonts, width, title and body heights and the button grow, and the title and body are
    /// measured with the real font at that width so nothing is cut off — for every language, including the
    /// longer Arabic, Indonesian and Malay texts.
    /// </summary>
    internal static ToastMetrics MeasureToast(string title, string body, float textScale, bool rtl)
    {
        var scale = Math.Clamp(textScale, 1f, 3f);
        var titleFontSize = 14f * scale;
        var bodyFontSize = 10.5f * scale;
        var buttonFontSize = 10f * scale;
        var width = (int)Math.Ceiling(380 * scale);
        var padding = (int)Math.Ceiling(20 * scale);
        var buttonHeight = (int)Math.Ceiling(34 * scale);
        var flags = TextFormatFlags.WordBreak | TextFormatFlags.TextBoxControl | TextFormatFlags.NoPadding;
        var textWidth = Math.Max(40, width - padding * 2);
        using var titleFont = new Font(FontFamily.GenericSansSerif, titleFontSize, FontStyle.Bold, GraphicsUnit.Point);
        using var bodyFont = new Font(FontFamily.GenericSansSerif, bodyFontSize, FontStyle.Regular, GraphicsUnit.Point);
        var titleTextHeight = TextRenderer.MeasureText(title, titleFont, new Size(textWidth, int.MaxValue), flags).Height;
        var bodyTextHeight = string.IsNullOrEmpty(body)
            ? 0
            : TextRenderer.MeasureText(body, bodyFont, new Size(textWidth, int.MaxValue), flags).Height;
        var titleHeight = titleTextHeight + padding;
        var bodyHeight = string.IsNullOrEmpty(body) ? 0 : bodyTextHeight + padding;
        var contentHeight = titleHeight + bodyHeight + buttonHeight;
        return new ToastMetrics(width, contentHeight, titleHeight, bodyHeight, buttonHeight,
            titleFontSize, bodyFontSize, buttonFontSize, padding, titleTextHeight, bodyTextHeight);
    }

    /// <summary>
    /// The Windows text-size factor: the system message font grows with Settings → Accessibility → Text
    /// size (9 pt at 100 %, 13.5 pt at 150 %, 18 pt at 200 %). Never below 100 %.
    /// </summary>
    internal static float WindowsTextScale()
    {
        try
        {
            var size = SystemFonts.MessageBoxFont?.Size ?? 9f;
            return Math.Clamp(size / 9f, 1f, 3f);
        }
        catch (Exception)
        {
            return 1f;
        }
    }

    internal sealed record ToastMetrics(int Width, int ContentHeight, int TitleHeight, int BodyHeight, int ButtonHeight,
        float TitleFontSize, float BodyFontSize, float ButtonFontSize, int Padding, int TitleTextHeight, int BodyTextHeight);

    /// Topmost confirmation shown after an SOS; auto-dismisses after 10 s so the child is never
    /// left with a stuck topmost window. Pipe results are posted back to the hotkey message loop.
    /// </summary>
    private static class SosToast
    {
        private static SosToastForm? _open;

        public static void Show(SosFeedback? result)
        {
            try
            {
                _open?.Close();
                _open = new SosToastForm(result);
                _open.FormClosed += (_, __) => _open = null;
                _open.Show();
            }
            catch (Exception)
            {
                // never break the hotkey loop over a confirmation window
            }
        }
    }

    private sealed class SosToastForm : Form
    {
        public SosToastForm(SosFeedback? result)
        {
            Text = AgentStrings.SosToastTitle();
            FormBorderStyle = FormBorderStyle.FixedDialog;
            StartPosition = FormStartPosition.CenterScreen;
            TopMost = true;
            ShowInTaskbar = false;
            MaximizeBox = false;
            MinimizeBox = false;
            AutoScaleMode = AutoScaleMode.None;
            var title = FeedbackTitle(result);
            var body = FeedbackBody(result);
            var rtl = AgentStrings.IsRtl();
            var metrics = MeasureToast(title, body, WindowsTextScale(), rtl);
            ClientSize = new Size(metrics.Width, metrics.ContentHeight);
            BackColor = ToastCardColor;
            AgentStrings.ApplyFormDirection(this);

            var titleLabel = new Label
            {
                Dock = DockStyle.Top,
                Height = metrics.TitleHeight,
                TextAlign = ContentAlignment.MiddleCenter,
                ForeColor = Color.White,
                Font = new Font(FontFamily.GenericSansSerif, metrics.TitleFontSize, FontStyle.Bold, GraphicsUnit.Point),
                Text = title,
            };
            var bodyLabel = new Label
            {
                Dock = DockStyle.Fill,
                TextAlign = ContentAlignment.MiddleCenter,
                ForeColor = Color.White,
                Font = new Font(FontFamily.GenericSansSerif, metrics.BodyFontSize, FontStyle.Regular, GraphicsUnit.Point),
                Text = body,
                Visible = !string.IsNullOrEmpty(body),
            };
            var okButton = new Button
            {
                Text = AgentStrings.SosToastOk(),
                Dock = DockStyle.Bottom,
                Height = metrics.ButtonHeight,
                Font = new Font(FontFamily.GenericSansSerif, metrics.ButtonFontSize, FontStyle.Bold, GraphicsUnit.Point),
                FlatStyle = FlatStyle.Flat,
                BackColor = ToastButtonColor,
                ForeColor = ToastButtonTextColor,
            };
            okButton.FlatAppearance.BorderColor = ToastButtonBorderColor;
            okButton.FlatAppearance.BorderSize = 1;
            okButton.FlatAppearance.MouseOverBackColor = Color.FromArgb(0x2E, 0x3B, 0x5A);
            okButton.FlatAppearance.MouseDownBackColor = Color.FromArgb(0x14, 0x1D, 0x30);
            okButton.GotFocus += (_, _) => okButton.FlatAppearance.BorderSize = 2;
            okButton.LostFocus += (_, _) => okButton.FlatAppearance.BorderSize = 1;
            okButton.Click += (_, __) => Close();

            Controls.Add(bodyLabel);
            Controls.Add(titleLabel);
            Controls.Add(okButton);

            // WinForms Timer ticks on this thread's message loop; auto-dismiss after 10 s.
            var autoClose = new System.Windows.Forms.Timer { Interval = 10_000 };
            autoClose.Tick += (_, __) => { autoClose.Stop(); Close(); };
            FormClosed += (_, __) => autoClose.Dispose();
            autoClose.Start();
        }
    }
}
