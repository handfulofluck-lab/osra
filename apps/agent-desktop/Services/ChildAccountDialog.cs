using System.Drawing;
using System.Globalization;
using System.Windows.Forms;

namespace FamilyShield.Agent.Services;

/// <summary>
/// The child-account page shown after pairing (osra-security#241): the parent picks the Windows account the child
/// uses on this computer from a list, nothing chosen beforehand. Its own step in its own file, shown after
/// <see cref="PairingDialog"/>; an STA thread runs the WinForms loop like the pairing dialog.
/// </summary>
internal static class ChildAccountDialog
{
    /// <summary>
    /// Shows the page and blocks until it closes. Returns the chosen account's SID, or null when none was chosen.
    /// <paramref name="refresh"/> reads the account list again when the window comes to the front (the parent may
    /// have just added the account in Windows Settings); nil leaves the page as it is.
    /// </summary>
    public static string? Show(IReadOnlyList<LocalAccountOption> accounts, Func<IReadOnlyList<LocalAccountOption>?>? refresh = null,
        CultureInfo? culture = null)
    {
        ChildAccountForm? shown = null;
        var thread = new Thread(() =>
        {
            shown = new ChildAccountForm(accounts, culture, refresh);
            Application.Run(shown);
        })
        {
            IsBackground = true, // the tray runs already, and an open page must not keep it from ending
            Name = "OSRAChildAccount",
        };
        thread.SetApartmentState(ApartmentState.STA);
        thread.Start();
        thread.Join();
        return shown?.ChosenSid;
    }
}

/// <summary>
/// The page itself, kept separate from the thread so tests can inspect it without a message loop. Mutants:
/// preselecting an account (even when there is only one) leaves Continue enabled on open; offering a built-in
/// or disabled account lists it; reading administrator state by name instead of SID mislabels the note; not
/// mirroring the list for RTL puts the round buttons in the middle; dropping the reload hides an account added
/// in Windows Settings, and rebuilding without the choice loses it.
/// </summary>
internal sealed class ChildAccountForm : Form
{
    private const int RowIndent = 8;
    private const int GlyphIndent = 20;
    private const int RowGap = 6;
    private const int NoteGap = 2;
    private const int TopPad = 3;

    private readonly List<(RadioButton Option, string Sid)> _options = [];
    private readonly List<(string Sid, Label Note)> _adminNotes = [];
    private readonly Label _heading;
    private readonly Label _intro;
    private readonly Label _hint;
    private readonly Button _continue;
    private readonly Panel _list;
    private readonly Func<IReadOnlyList<LocalAccountOption>?>? _refresh;
    private readonly CultureInfo? _culture;
    private readonly bool _rtl;
    private IReadOnlyList<LocalAccountOption> _accounts = [];
    private string? _selectedSid;

    public ChildAccountForm(IReadOnlyList<LocalAccountOption> accounts, CultureInfo? culture = null,
        Func<IReadOnlyList<LocalAccountOption>?>? refresh = null)
    {
        _culture = culture;
        _refresh = refresh;
        _rtl = AgentStrings.IsRtl(culture);
        Text = AgentStrings.ChildAccountTitle(culture);
        FormBorderStyle = FormBorderStyle.FixedDialog;
        MaximizeBox = false;
        MinimizeBox = false;
        StartPosition = FormStartPosition.CenterScreen;
        ClientSize = new Size(470, 372);
        AgentStrings.ApplyFormDirection(this, culture);

        _heading = new Label
        {
            Text = AgentStrings.ChildAccountTitle(culture),
            Font = new Font(Font, FontStyle.Bold),
            Location = new Point(16, 16),
            AutoSize = true,
        };
        _intro = new Label
        {
            Text = AgentStrings.ChildAccountIntro(culture),
            Location = new Point(16, 46),
            Size = new Size(438, 40),
        };
        _list = new Panel
        {
            Location = new Point(16, 94),
            Size = new Size(438, 178),
            AutoScroll = true,
            BorderStyle = BorderStyle.FixedSingle,
        };
        _hint = new Label
        {
            Text = AgentStrings.ChildAccountNoAccountHint(culture),
            Location = new Point(16, 282),
            Size = new Size(438, 40),
        };
        _continue = new Button
        {
            Text = AgentStrings.ChildAccountContinue(culture),
            Location = new Point(354, 334),
            Size = new Size(100, 30),
            Enabled = false,
        };
        _continue.Click += (_, _) => Accept();
        AcceptButton = _continue;

        Controls.Add(_heading);
        Controls.Add(_intro);
        Controls.Add(_list);
        Controls.Add(_hint);
        Controls.Add(_continue);

        Populate(accounts);
        Activated += (_, _) => ReloadAccounts();
    }

    /// <summary>The chosen account's SID once the parent pressed Continue; null before.</summary>
    public string? ChosenSid { get; private set; }

    internal IReadOnlyList<(RadioButton Option, string Sid)> Options => _options;
    internal IReadOnlyList<(string Sid, Label Note)> AdminNotes => _adminNotes;
    internal Label Heading => _heading;
    internal Label Intro => _intro;
    internal Label Hint => _hint;
    internal Button ContinueButton => _continue;
    internal Panel List => _list;

    /// <summary>
    /// Rebuilds the list in display order. Each radio carries the account name; an administrator account's note
    /// sits under its name, in line with it, in both directions. For RTL the radio sits at the right edge (its
    /// round button on the right, the name to its left) and the note is right-aligned under the name. A choice
    /// already made is kept when its account is still in the list.
    /// </summary>
    private void Populate(IReadOnlyList<LocalAccountOption> accounts)
    {
        _accounts = accounts;
        _options.Clear();
        _adminNotes.Clear();
        _list.SuspendLayout();
        foreach (Control old in _list.Controls.Cast<Control>().ToArray()) old.Dispose();
        _list.Controls.Clear();

        var rowWidth = _list.ClientSize.Width - SystemInformation.VerticalScrollBarWidth;
        var maxNameWidth = rowWidth - RowIndent * 2 - GlyphIndent;
        var noteWidth = rowWidth - RowIndent - GlyphIndent - 4;
        var y = TopPad;
        foreach (var account in accounts)
        {
            var option = new RadioButton
            {
                Text = account.DisplayName,
                AutoSize = true,
                MaximumSize = new Size(maxNameWidth, 0),
                Checked = _selectedSid is not null && string.Equals(account.Sid, _selectedSid, StringComparison.OrdinalIgnoreCase),
            };
            option.CheckedChanged += OnOptionChanged;
            _list.Controls.Add(option);
            var optionSize = option.PreferredSize;
            option.Location = _rtl
                ? new Point(rowWidth - RowIndent - optionSize.Width, y)
                : new Point(RowIndent, y);
            _options.Add((option, account.Sid));
            y += optionSize.Height;

            if (account.IsAdministrator)
            {
                var note = new Label
                {
                    Text = AgentStrings.ChildAccountAdminNote(_culture),
                    AutoSize = true,
                    MaximumSize = new Size(noteWidth, 0),
                };
                _list.Controls.Add(note);
                var noteSize = note.PreferredSize;
                y += NoteGap;
                note.Location = _rtl
                    ? new Point(rowWidth - RowIndent - GlyphIndent - noteSize.Width, y)
                    : new Point(RowIndent + GlyphIndent, y);
                _adminNotes.Add((account.Sid, note));
                y += noteSize.Height;
            }
            y += RowGap;
        }
        _list.AutoScrollMinSize = new Size(0, y);
        _list.ResumeLayout(performLayout: true);
        _continue.Enabled = _options.Any(entry => entry.Option.Checked);
    }

    /// <summary>Reads the accounts again; a failed read or an unchanged list leaves the page as it is.</summary>
    private void ReloadAccounts()
    {
        if (_refresh is null) return;
        IReadOnlyList<LocalAccountOption>? latest;
        try
        {
            latest = _refresh();
        }
        catch (Exception ex) when (ex is System.ComponentModel.Win32Exception or SystemException)
        {
            return;
        }
        if (latest is null) return;
        if (latest.Count == _accounts.Count && latest.SequenceEqual(_accounts)) return;
        Populate(latest);
    }

    /// <summary>Keeps the chosen SID and enables Continue only while one account is checked.</summary>
    private void OnOptionChanged(object? sender, EventArgs e)
    {
        if (sender is RadioButton radio && radio.Checked)
        {
            var chosen = _options.FirstOrDefault(entry => ReferenceEquals(entry.Option, radio));
            if (chosen.Option is not null) _selectedSid = chosen.Sid;
        }
        _continue.Enabled = _options.Any(entry => entry.Option.Checked);
    }

    /// <summary>Records the checked account (none checked leaves the page open) and closes the page.</summary>
    internal void Accept()
    {
        var chosen = _options.FirstOrDefault(entry => entry.Option.Checked);
        if (chosen.Option is null) return;
        ChosenSid = chosen.Sid;
        Close();
    }
}
