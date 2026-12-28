using System.ComponentModel;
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
/// only when the service says that the parent PIN is right (#1133) and a parent has chosen for how long (osra#2248), or the
/// parent sends an unlock command.
/// </summary>
internal static class LockOverlay
{
    private static readonly OverlayController Instance = new();

    /// <summary>
    /// Shows the page for this reason across all screens (re-asserts when it is visible). The caller has made sure that a PIN is
    /// set: a lock that no PIN opens must not arm. <paramref name="check"/> asks the service about each entry,
    /// and <paramref name="open"/> hands it the time that the parent has chosen; true once the computer is open.
    /// </summary>
    public static void Show(LockReason reason, string title, string message, Func<string, Task<PinReply>> check,
        Func<PinOpenChoice, Task<bool>> open) => Instance.Show(reason, new Page(title, message, check, open));

    /// <summary>One reason is over. The page stays while there is another.</summary>
    public static void Hide(LockReason reason) => Instance.Hide(reason);

    /// <summary>Every reason is over.</summary>
    public static void HideAll() => Instance.CloseAll();

    /// <summary>The titles of the pages that are open now, for the tests.</summary>
    internal static string[] OpenTitles() => Instance.OpenTitles();

    /// <summary>True while a page is open.</summary>
    internal static bool IsOpen => Instance.IsOpen;

    /// <summary>A small window of this program that lies over the page: the answer to an SOS.</summary>
    internal static IntPtr Above;

    /// <summary>Set when this program is only the lock page, on a desktop of its own. It never closes by itself then: its helper ends it.</summary>
    internal static OwnScreen? Own;

    /// <summary>On the page's own thread, without waiting for it.</summary>
    internal static void Post(Action action) => Instance.Post(action);

    /// <summary>Another desktop was in front for a moment. What was typed may be incomplete, so the PIN starts anew.</summary>
    internal static void TypeAgain(bool byWindows) => Instance.Main?.TypeAgain(byWindows);

    /// <summary>Which of Windows' own programs run for this page.</summary>
    internal static void ShowAids(IReadOnlyCollection<Aid> running) => Instance.ShowAids(running);

    /// <summary>The screens to cover, the main one first. Tests connect and turn them here.</summary>
    internal static Func<IReadOnlyList<Rectangle>> Areas = ScreenFront.Areas;

    /// <summary>What a person sees at this moment. It waits for the page's own thread, so it never answers when that one hangs.</summary>
    internal static (bool Open, bool InFront) Look() => Instance.Look();

    /// <summary>For tests: looks at the windows of the page on their own thread.</summary>
    internal static T OnPages<T>(Func<IReadOnlyList<OverlayForm>, T> look) => Instance.OnPages(look);

    private sealed record Page(string Title, string Message, Func<string, Task<PinReply>> Check, Func<PinOpenChoice, Task<bool>> Open);

    /// <summary>
    /// When the page may close a menu that lies over it: at most once a second, and after ten tries once in three seconds. A
    /// menu that comes back at once goes on with the same count. It starts anew when the page was in front for five seconds.
    /// Meanwhile the page says that it isn't in front, so nobody reads "locked".
    /// </summary>
    internal sealed class MenuTries
    {
        private int _tries;
        private long _last = long.MinValue / 2;
        private long? _frontSince;

        /// <summary>The first try is a message to the menu. Only when that wasn't enough, it is the key.</summary>
        public bool ByKey => _tries > 0;

        public bool MayTry(long now)
        {
            _frontSince = null;
            return now - _last >= (_tries < 10 ? 1000 : 3000);
        }

        public void Tried(long now)
        {
            _tries++;
            _last = now;
        }

        public void InFront(long now)
        {
            _frontSince ??= now;
            if (now - _frontSince >= 5000) _tries = 0;
        }
    }

    private sealed class OverlayController : IDisposable
    {
        private readonly ManualResetEventSlim _ready = new();
        private readonly object _startGate = new();
        private readonly List<OverlayForm> _forms = new();
        private readonly SortedDictionary<LockReason, Page> _reasons = new();
        private (LockReason Reason, string Title, string Message) _shown;
        private System.Windows.Forms.Timer? _watch;
        private bool _inFront;
        private int _lost;
        private readonly MenuTries _menus = new();
        private volatile bool _open;

        public bool IsOpen => _open;
        private SynchronizationContext? _context;
        private bool _started;
        private IReadOnlyCollection<Aid>? _aids; // null: they are not possible here

        public OverlayForm? Main => _forms.FirstOrDefault(f => !f.IsDisposed);

        public void EnsureStarted()
        {
            // NOTE: Show can race from several worker threads; only one STA message loop may start.
            lock (_startGate)
            {
                if (_started) return;
                _started = true;
                if (Own is { } own)
                {
                    own.StartLoop(RunMessageLoop);
                    _ready.Wait();
                    return;
                }
                var thread = new Thread(RunMessageLoop)
                {
                    IsBackground = true,
                    Name = "FamilyShieldOverlay",
                };
                thread.SetApartmentState(ApartmentState.STA);
                thread.Start();
                _ready.Wait();
            }
        }

        public void Post(Action action)
        {
            EnsureStarted();
            _context!.Post(_ => action(), null);
        }

        public void ShowAids(IReadOnlyCollection<Aid> running)
        {
            _aids = running;
            Main?.ShowAids(running);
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

        public T OnPages<T>(Func<IReadOnlyList<OverlayForm>, T> look)
        {
            EnsureStarted();
            T seen = default!;
            _context!.Send(_ => seen = look(_forms), null);
            return seen;
        }

        public (bool Open, bool InFront) Look()
        {
            EnsureStarted();
            var seen = (false, false);
            _context!.Send(_ => seen = (_open, _open && _inFront), null);
            return seen;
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
                _open = _inFront = false;
                _watch!.Stop();
                Close(_forms);
                _forms.Clear();
                return;
            }
            _open = true;
            _watch!.Start();
            var (reason, page) = _reasons.First();
            var words = (reason, page.Title, page.Message);
            if (_shown == words && _forms.Count > 0 && _forms.All(f => !f.IsDisposed))
            {
                Watch();
                return;
            }

            // The same reason with other words, such as a Lock after a Pause: the PIN that somebody types stays in its field.
            var typed = _shown.Reason == reason && Main is { } main ? main.Typed : "";
            _shown = words;
            Open(page, Areas(), typed);
        }

        /// <summary>New windows for the page, one for each screen. The first one has the PIN field.</summary>
        private void Open(Page page, IReadOnlyList<Rectangle> areas, string typed)
        {
            if (areas.Count == 0) return;
            var before = _forms.ToList();
            _forms.Clear();
            try
            {
                foreach (var area in areas) Add(page, area);
                _forms[0].Typed = typed;
                if (_aids is not null) _forms[0].ShowAids(_aids);
                _lost = 0;
                Watch();
            }
            finally
            {
                Close(before);
            }
        }

        private void Add(Page page, Rectangle area)
        {
            var form = new OverlayForm(Own is null ? CloseAll : () => { }, page.Check, page.Open, page.Title, page.Message, area, showPinInput: _forms.Count == 0);
            form.Deactivate += (_, _) =>
            {
                if (form.IsHandleCreated && !form.IsDisposed) form.BeginInvoke(Watch);
            };
            _forms.Add(form);
            form.Show();
        }

        /// <summary>
        /// Five times a second, and at once when the page loses the keys: the page covers every screen and is in front. The
        /// PIN that somebody types stays in its field. Windows' own pages (sign-in, Ctrl+Alt+Del) are left alone.
        /// </summary>
        private void Watch()
        {
            try
            {
                lock (_forms) KeepInFront();
            }
            catch (Exception)
            {
                // Such as a screen that goes away at this moment. The next look is a fifth of a second away.
                _inFront = false;
            }
        }

        private void KeepInFront()
        {
            if (_reasons.Count == 0) return;
            if (Own is null && !ScreenFront.IsOurDesktop())
            {
                _inFront = false;
                return;
            }
            if (_forms.Count == 0 || _forms.Any(f => f.IsDisposed))
            {
                Open(_reasons.First().Value, Areas(), "");
                return;
            }
            Cover();
            var main = _forms[0];
            ScreenFront.Raise([.. new[] { Above }.Where(w => w != IntPtr.Zero), .. _forms.Select(f => f.Handle)]);
            _inFront = ScreenFront.HasTheKeys() && ScreenFront.IsSeenAt(_forms.SelectMany(f => f.Points()));
            if (_inFront)
            {
                _lost = 0;
                _menus.InFront(Environment.TickCount64);
                return;
            }
            // After five seconds without success it goes on once in two seconds, so it doesn't keep the computer busy.
            if (_lost++ > 25 && _lost % 10 != 0) return;
            if (_lost % 5 == 0 && ScreenFront.IsOnAnotherDesktop(main.Handle))
            {
                Open(_reasons.First().Value, [.. _forms.Select(f => f.Bounds)], main.Typed);
                return;
            }
            if (!ScreenFront.HasTheKeys()) ScreenFront.TakeTheKeys(main.Handle);
            // On its own desktop there are no menus.
            var now = Environment.TickCount64;
            if (Own is null && _lost > 1 && !ScreenFront.HasTheKeys() && _menus.MayTry(now) && ScreenFront.CloseMenu(_menus.ByKey))
                _menus.Tried(now);
        }

        /// <summary>A screen was connected, removed, turned or changed. The window with the PIN field stays the same one.</summary>
        private void Cover()
        {
            var areas = Areas();
            if (areas.Count == 0 || areas.SequenceEqual(_forms.Select(f => f.Bounds))) return;
            Close(_forms.Skip(areas.Count).ToList());
            if (_forms.Count > areas.Count) _forms.RemoveRange(areas.Count, _forms.Count - areas.Count);
            for (var i = 0; i < areas.Count; i++)
            {
                if (i < _forms.Count) _forms[i].Bounds = areas[i];
                else Add(_reasons.First().Value, areas[i]);
            }
        }

        private static void Close(IEnumerable<OverlayForm> forms)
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
            // An error in one window must not put another one over the page. Windows Forms would open a dialog of its own.
            Application.ThreadException += (_, _) => { };
            _watch = new System.Windows.Forms.Timer { Interval = 200 };
            _watch.Tick += (_, _) => Watch();
            _ready.Set();
            Application.Run(new ApplicationContext());
        }
    }

    internal sealed class OverlayForm : Form
    {
        private const int WM_SYSCOMMAND = 0x0112;
        private const int SC_CLOSE = 0xF060;

        private bool _allowClose;
        private const int WM_HOTKEY = 0x0312;
        private const int SosKeys = 0x4653;
        private static readonly TimeSpan Quiet = AwayTime.Quiet;

        private readonly Dictionary<Aid, CheckBox> _aids = [];
        private Button? _aidsButton;
        private TextBox? _pinBox;
        private Button? _unlock;
        private Label? _note;
        private System.Windows.Forms.Timer? _quiet;
        private bool _sosKeysTaken;
        private readonly Heading _heading;
        private readonly string _message;
        private readonly List<Button> _choices = [];
        private System.Windows.Forms.Timer? _choosing;

        /// <summary>A little less than the service's minute, so that no button is there that the service refuses.</summary>
        internal static TimeSpan TimeToChoose = TrayServerWorker.TimeToChoose - TimeSpan.FromSeconds(5);

        /// <summary>The words in the middle. It can take the keys, so that a held Enter key presses no button after the PIN.</summary>
        private sealed class Heading : Label
        {
            public Heading() => SetStyle(ControlStyles.Selectable, true);
        }

        public OverlayForm(Action closeAll, Func<string, Task<PinReply>> check, Func<PinOpenChoice, Task<bool>> open, string title, string message, Rectangle area, bool showPinInput)
        {
            Text = title;
            FormBorderStyle = FormBorderStyle.None;
            StartPosition = FormStartPosition.Manual;
            Bounds = area;
            TopMost = true;
            ShowInTaskbar = false;
            BackColor = Color.FromArgb(0x1F, 0x2A, 0x44);
            AgentStrings.ApplyFormDirection(this);

            _message = message;
            _heading = new Heading
            {
                Dock = DockStyle.Fill,
                TextAlign = ContentAlignment.MiddleCenter,
                ForeColor = Color.White,
                Font = new Font(FontFamily.GenericSansSerif, 20f, FontStyle.Bold),
                Text = message,
            };
            Controls.Add(_heading);

            if (showPinInput)
            {
                var pinBox = new TextBox
                {
                    PasswordChar = '*',
                    Width = 180,
                    AccessibleName = AgentStrings.PairingPinLabel().TrimEnd(':', ' ', '\u00A0'),
                };
                var unlockButton = new Button { Text = AgentStrings.OverlayUnlockButton(), AutoSize = true, BackColor = SystemColors.Control };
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
                    if (pinBox.ReadOnly) return; // see TypeAgain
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
                            pinBox.Clear();
                            AskHowLong();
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
                AddChoices(inputPanel, open, closeAll);
                if (Own is { } own) AddAids(inputPanel, own);
                Controls.Add(inputPanel);
                _pinBox = pinBox;
                _unlock = unlockButton;
                _note = note;
                ActiveControl = pinBox;
            }
        }

        /// <summary>osra#2248: the three times after the right PIN. The computer opens with one of them, never before.</summary>
        private void AddChoices(Control panel, Func<PinOpenChoice, Task<bool>> open, Action closeAll)
        {
            foreach (var (choice, name) in new[]
                     {
                         (PinOpenChoice.minutes_15, AgentStrings.PinOpen15Minutes()), (PinOpenChoice.hour_1, AgentStrings.PinOpen1Hour()),
                         (PinOpenChoice.until_locked, AgentStrings.PinOpenUntilLocked()),
                     })
            {
                var button = new Button { Text = name, AutoSize = true, BackColor = SystemColors.Control, Visible = false };
                button.Click += async (_, _) =>
                {
                    foreach (var each in _choices) each.Enabled = false; // one choice
                    bool opened;
                    try
                    {
                        opened = await open(choice);
                    }
                    catch (Exception)
                    {
                        opened = false;
                    }
                    if (IsDisposed) return;
                    if (opened) closeAll();
                    else BackToThePin(AgentStrings.ServiceNotAnswering());
                };
                _choices.Add(button);
                panel.Controls.Add(button);
            }
            var choosing = new System.Windows.Forms.Timer { Interval = (int)TimeToChoose.TotalMilliseconds };
            choosing.Tick += (_, _) => BackToThePin("");
            Disposed += (_, _) => choosing.Dispose();
            _choosing = choosing;
        }

        internal bool IsChoosing { get; private set; }

        private void AskHowLong()
        {
            IsChoosing = true;
            _pinBox!.Visible = _unlock!.Visible = false;
            foreach (var button in _choices) button.Visible = button.Enabled = true;
            _heading.Text = AgentStrings.PinOpenTitle();
            _note!.Text = AgentStrings.PinOpenNote();
            _heading.AccessibleName = $"{_heading.Text} {_note.Text}";
            _heading.TabStop = true;
            ActiveControl = _heading; // no time is chosen beforehand
            FitPanel();
            _choosing!.Start();
        }

        private void BackToThePin(string note)
        {
            IsChoosing = false;
            _choosing!.Stop();
            foreach (var button in _choices) button.Visible = false;
            _pinBox!.Visible = _unlock!.Visible = true;
            _heading.Text = _message;
            _heading.AccessibleName = null;
            _heading.TabStop = false;
            _note!.Text = note;
            ActiveControl = _pinBox;
            FitPanel();
        }

        /// <summary>Three long buttons may need a second line.</summary>
        private void FitPanel()
        {
            var panel = _pinBox!.Parent!;
            panel.Height = Math.Max(60, panel.GetPreferredSize(new Size(panel.Width, 0)).Height);
        }

        /// <summary>
        /// The last stops of the Tab key: one button that shows three more. Each starts a program of Windows for this page, and
        /// a second press ends it.
        /// </summary>
        private void AddAids(Control panel, OwnScreen own)
        {
            var open = new Button { Text = AgentStrings.Accessibility(), AutoSize = true, BackColor = SystemColors.Control, Visible = false };
            panel.Controls.Add(open);
            _aidsButton = open;
            foreach (var (aid, name) in new[]
                     {
                         (Aid.narrator, AgentStrings.AidNarrator()), (Aid.magnifier, AgentStrings.AidMagnifier()),
                         (Aid.keyboard, AgentStrings.AidKeyboard()),
                     })
            {
                var choice = new CheckBox
                {
                    Text = name, Appearance = Appearance.Button, AutoCheck = false, AutoSize = true, Visible = false,
                    BackColor = SystemColors.Control,
                };
                choice.Click += (_, _) => own.Toggle(aid);
                _aids[aid] = choice;
                panel.Controls.Add(choice);
            }
            open.Click += (_, _) =>
            {
                // Somebody who presses it while one runs wants to end that one, so then the buttons stay.
                var show = _aids.Values.Any(choice => choice.Checked || !choice.Visible);
                foreach (var choice in _aids.Values) choice.Visible = show;
            };
        }

        public void ShowAids(IReadOnlyCollection<Aid> running)
        {
            if (_aidsButton is not null) _aidsButton.Visible = true;
            foreach (var (aid, choice) in _aids)
            {
                choice.Checked = running.Contains(aid);
                choice.BackColor = choice.Checked ? Color.LightSkyBlue : SystemColors.Control;
                if (choice.Checked) choice.Visible = true; // one that ran before the lock can be ended here too
            }
            // Windows' keyboard comes up in the lower half of the screen, so the PIN field goes to the upper one.
            if (_aids.Count == 0 || _pinBox?.Parent is not { } panel || _note is null) return;
            var side = running.Contains(Aid.keyboard) ? DockStyle.Top : DockStyle.Bottom;
            if (panel.Dock == side) return;
            panel.Dock = side;
            _note.Dock = side;
        }

        /// <summary>Empties the PIN field and keeps it shut until no other desktop has come for two seconds.</summary>
        public void TypeAgain(bool byWindows)
        {
            if (_pinBox is null || _note is null || IsChoosing) return;
            _pinBox.Clear();
            _pinBox.ReadOnly = true;
            if (!byWindows) _note.Text = AgentStrings.PinTypeAgain();
            if (_quiet is null)
            {
                var (quiet, field, note) = (new System.Windows.Forms.Timer { Interval = (int)Quiet.TotalMilliseconds }, _pinBox, _note);
                quiet.Tick += (_, _) =>
                {
                    quiet.Stop();
                    field.ReadOnly = false;
                    if (note.Text == AgentStrings.PinTypeAgain()) note.Text = "";
                };
                Disposed += (_, _) => quiet.Dispose();
                _quiet = quiet;
            }
            _quiet.Stop();
            _quiet.Start();
        }

        // The keys for SOS. The tray has them on the ordinary desktop, and Windows may then refuse them to a second program:
        // the page has the front, so it sees them as ordinary keys as well.
        protected override void OnHandleCreated(EventArgs e)
        {
            base.OnHandleCreated(e);
            if (Own is not null && _pinBox is not null) _sosKeysTaken = SosHotkey.TakeKeys(Handle, SosKeys);
        }

        protected override bool ProcessCmdKey(ref Message msg, Keys keyData)
        {
            if (Own is { } own && !_sosKeysTaken && keyData == (Keys.Shift | Keys.F11))
            {
                AskForHelp(own);
                return true;
            }
            return base.ProcessCmdKey(ref msg, keyData);
        }

        private static void AskForHelp(OwnScreen own)
        {
            SosHotkey.ShowAnswer(null);
            own.Sos();
        }

        /// <summary>What is in the PIN field, for a new window of the same page.</summary>
        [DesignerSerializationVisibility(DesignerSerializationVisibility.Hidden)]
        public string Typed
        {
            get => _pinBox?.Text ?? "";
            set
            {
                if (_pinBox is null) return;
                _pinBox.Text = value;
                _pinBox.SelectionStart = value.Length;
            }
        }

        /// <summary>Where the page has to be seen: the middle, the corners, both places of the Start button, the PIN field and the button.</summary>
        public IEnumerable<Point> Points()
        {
            var area = Bounds;
            yield return new Point(area.Left + area.Width / 2, area.Top + area.Height / 2);
            yield return new Point(area.Left + area.Width / 2, area.Bottom - 10);
            yield return new Point(area.Left + 10, area.Top + 10);
            yield return new Point(area.Right - 10, area.Top + 10);
            yield return new Point(area.Left + 10, area.Bottom - 10);
            yield return new Point(area.Right - 10, area.Bottom - 10);
            foreach (var part in IsChoosing ? [.. _choices] : new Control?[] { _pinBox, _unlock })
            {
                if (part is not null) yield return part.PointToScreen(new Point(part.Width / 2, part.Height / 2));
            }
        }

        // Not in Alt+Tab, and Windows shows it on every virtual desktop.
        protected override CreateParams CreateParams
        {
            get
            {
                var parameters = base.CreateParams;
                parameters.ExStyle |= 0x00000080; // WS_EX_TOOLWINDOW
                return parameters;
            }
        }

        public void AllowCloseAndClose()
        {
            _allowClose = true;
            Close();
        }

        protected override void OnFormClosing(FormClosingEventArgs e)
        {
            // Intercept Alt+F4 and close requests by child (WIN-01), also from another program such as the Task Manager
            if (!_allowClose && e.CloseReason is (CloseReason.UserClosing or CloseReason.TaskManagerClosing))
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
            if (m.Msg == WM_HOTKEY && m.WParam == SosKeys && Own is { } own) AskForHelp(own);
            base.WndProc(ref m);
        }
    }
}
