using System.Drawing;
using System.Windows.Forms;

namespace FamilyShield.Agent.Services;

/// <summary>Why the lock page is there. With two reasons, the first one's page is shown.</summary>
internal enum LockReason
{
    /// <summary>A parent locked or paused the computer, or the time that a parent gave is over.</summary>
    Parent,

    /// <summary>Bedtime or the daily screen time.</summary>
    ScreenTime,
}

/// <summary>
/// Process-wide topmost full-screen PIN overlay used for parent-initiated locks, bedtime, and the
/// screen-time limit. Covers all monitors (WIN-01), suppresses Alt+F4 / SC_CLOSE, and unlocks
/// only when the service says that the parent PIN is right (#1133) or the parent sends an unlock command.
/// </summary>
internal static class LockOverlay
{
    private static readonly OverlayController Instance = new();

    /// <summary>
    /// Shows the page for this reason across all screens (re-asserts when it is visible). The caller has made sure that a PIN is
    /// set: a lock that no PIN opens must not arm. <paramref name="check"/> asks the service about each entry.
    /// </summary>
    public static void Show(LockReason reason, string title, string message, Func<string, Task<PinReply>> check) =>
        Instance.Show(reason, new Page(title, message, check));

    /// <summary>One reason is over. The page stays while there is another.</summary>
    public static void Hide(LockReason reason) => Instance.Hide(reason);

    /// <summary>Every reason is over.</summary>
    public static void HideAll() => Instance.CloseAll();

    /// <summary>The titles of the pages that are open now, for the tests.</summary>
    internal static string[] OpenTitles() => Instance.OpenTitles();

    private sealed record Page(string Title, string Message, Func<string, Task<PinReply>> Check);

    private sealed class OverlayController : IDisposable
    {
        private readonly ManualResetEventSlim _ready = new();
        private readonly object _startGate = new();
        private readonly List<OverlayForm> _forms = new();
        private readonly SortedDictionary<LockReason, Page> _reasons = new();
        private LockReason _shown;
        private SynchronizationContext? _context;
        private Thread? _thread;

        public void EnsureStarted()
        {
            // NOTE: Show can race from several worker threads; only one STA message loop may start.
            lock (_startGate)
            {
                if (_thread is not null) return;
                _thread = new Thread(RunMessageLoop)
                {
                    IsBackground = true,
                    Name = "FamilyShieldOverlay",
                };
                _thread.SetApartmentState(ApartmentState.STA);
                _thread.Start();
                _ready.Wait();
            }
        }

        public void Show(LockReason reason, Page page)
        {
            EnsureStarted();
            Change(() => _reasons[reason] = page);
        }

        public void Hide(LockReason reason) => Change(() => _reasons.Remove(reason));

        public void CloseAll() => Change(_reasons.Clear);

        public string[] OpenTitles()
        {
            string[] titles = [];
            _context?.Send(_ => { lock (_forms) titles = [.. _forms.Where(f => !f.IsDisposed).Select(f => f.Text)]; }, null);
            return titles;
        }

        private void Change(Action change)
        {
            if (_context is null) return;
            _context.Send(_ =>
            {
                lock (_forms)
                {
                    change();
                    Present();
                }
            }, null);
        }

        /// <summary>The page of the first reason. Another one opens before the old one closes, so the desktop is never free in between.</summary>
        private void Present()
        {
            if (_reasons.Count == 0)
            {
                Close(_forms);
                return;
            }
            var (reason, page) = _reasons.First();
            if (_shown == reason && _forms.Count > 0 && _forms.All(f => !f.IsDisposed))
            {
                foreach (var f in _forms)
                {
                    f.TopMost = true;
                    f.BringToFront();
                }
                return;
            }

            var screens = Screen.AllScreens;
            if (screens.Length == 0) return;
            var before = _forms.ToList();
            _forms.Clear();
            _shown = reason;
            foreach (var screen in screens)
            {
                var form = new OverlayForm(CloseAll, page.Check, page.Title, page.Message, screen,
                    showPinInput: screen.Primary || screens.Length == 1);
                _forms.Add(form);
                form.Show();
            }
            Close(before);
        }

        private static void Close(List<OverlayForm> forms)
        {
            foreach (var f in forms)
            {
                try
                {
                    f.AllowCloseAndClose();
                }
                catch (Exception)
                {
                    // already closed
                }
            }
            forms.Clear();
        }

        public void Dispose()
        {
            try
            {
                _context?.Post(_ => Application.ExitThread(), null);
            }
            catch (Exception)
            {
                // message loop already gone; the thread is background and dies with the process
            }
        }

        private void RunMessageLoop()
        {
            _context = new WindowsFormsSynchronizationContext();
            _ready.Set();
            Application.Run(new ApplicationContext());
        }
    }

    internal sealed class OverlayForm : Form
    {
        private const int WM_SYSCOMMAND = 0x0112;
        private const int SC_CLOSE = 0xF060;

        private bool _allowClose;

        public OverlayForm(Action closeAll, Func<string, Task<PinReply>> check, string title, string message, Screen screen, bool showPinInput)
        {
            Text = title;
            FormBorderStyle = FormBorderStyle.None;
            StartPosition = FormStartPosition.Manual;
            Bounds = screen.Bounds;
            TopMost = true;
            ShowInTaskbar = false;
            BackColor = Color.FromArgb(0x1F, 0x2A, 0x44);
            AgentStrings.ApplyFormDirection(this);

            var messageLabel = new Label
            {
                Dock = DockStyle.Fill,
                TextAlign = ContentAlignment.MiddleCenter,
                ForeColor = Color.White,
                Font = new Font(FontFamily.GenericSansSerif, 20f, FontStyle.Bold),
                Text = message,
            };
            Controls.Add(messageLabel);

            if (showPinInput)
            {
                var pinBox = new TextBox { PasswordChar = '*', Width = 180 };
                var unlockButton = new Button { Text = AgentStrings.OverlayUnlockButton(), AutoSize = true };
                var note = new Label
                {
                    Dock = DockStyle.Bottom,
                    Height = 70,
                    TextAlign = ContentAlignment.MiddleCenter,
                    ForeColor = Color.White,
                    Font = new Font(FontFamily.GenericSansSerif, 12f),
                };
                Controls.Add(note);
                unlockButton.Click += async (_, __) =>
                {
                    unlockButton.Enabled = false; // one question at a time
                    note.Text = "";
                    PinReply reply;
                    try
                    {
                        reply = await check(pinBox.Text);
                    }
                    catch (Exception)
                    {
                        reply = PinAnswer.NoAnswer;
                    }
                    // The parent may have unlocked meanwhile, and a new lock would be another window.
                    if (IsDisposed) return;
                    unlockButton.Enabled = true;
                    switch (reply.Answer)
                    {
                        case PinAnswer.Right:
                            closeAll();
                            break;
                        case PinAnswer.Wrong:
                            pinBox.Clear();
                            System.Media.SystemSounds.Beep.Play();
                            break;
                        case PinAnswer.Wait:
                            pinBox.Clear();
                            note.Text = AgentStrings.PinWait(reply.Minutes);
                            break;
                        case PinAnswer.CannotCheck:
                            note.Text = AgentStrings.PinCannotCheck();
                            break;
                        default:
                            note.Text = AgentStrings.ServiceNotAnswering();
                            break;
                    }
                };
                pinBox.KeyDown += (_, e) =>
                {
                    if (e.KeyCode == Keys.Enter) unlockButton.PerformClick();
                };

                var inputPanel = new FlowLayoutPanel
                {
                    Dock = DockStyle.Bottom,
                    Height = 60,
                    FlowDirection = FlowDirection.LeftToRight,
                    Padding = new Padding(0, 10, 0, 10),
                };
                inputPanel.Controls.Add(pinBox);
                inputPanel.Controls.Add(unlockButton);
                Controls.Add(inputPanel);
            }
        }

        public void AllowCloseAndClose()
        {
            _allowClose = true;
            Close();
        }

        protected override void OnFormClosing(FormClosingEventArgs e)
        {
            // Intercept Alt+F4 and close requests by child (WIN-01)
            if (!_allowClose && e.CloseReason == CloseReason.UserClosing)
            {
                e.Cancel = true;
                return;
            }
            base.OnFormClosing(e);
        }

        protected override void WndProc(ref Message m)
        {
            // Suppress Alt+F4 / SC_CLOSE command
            if (m.Msg == WM_SYSCOMMAND && (m.WParam.ToInt32() & 0xFFF0) == SC_CLOSE && !_allowClose)
            {
                return;
            }
            base.WndProc(ref m);
        }
    }
}
