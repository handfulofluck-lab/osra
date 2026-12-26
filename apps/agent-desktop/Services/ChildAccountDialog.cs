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
    /// <summary>Shows the page and blocks until it closes. Returns the chosen account's SID, or null when none was chosen.</summary>
    public static string? Show(IReadOnlyList<LocalAccountOption> accounts, CultureInfo? culture = null)
    {
        ChildAccountForm? shown = null;
        var thread = new Thread(() =>
        {
            shown = new ChildAccountForm(accounts, culture);
            Application.Run(shown);
        })
        {
            IsBackground = false,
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
/// or disabled account lists it; reading administrator state by name instead of SID mislabels the note.
/// </summary>
internal sealed class ChildAccountForm : Form
{
    private readonly List<(RadioButton Option, string Sid)> _options = [];
    private readonly List<(string Sid, Label Note)> _adminNotes = [];
    private readonly Label _heading;
    private readonly Label _intro;
    private readonly Label _hint;
    private readonly Button _continue;

    public ChildAccountForm(IReadOnlyList<LocalAccountOption> accounts, CultureInfo? culture = null)
    {
        Text = AgentStrings.ChildAccountTitle(culture);
        FormBorderStyle = FormBorderStyle.FixedDialog;
        MaximizeBox = false;
        MinimizeBox = false;
        StartPosition = FormStartPosition.CenterScreen;
        ClientSize = new Size(470, 356);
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
        var list = new Panel
        {
            Location = new Point(16, 94),
            Size = new Size(438, 150),
            AutoScroll = true,
            BorderStyle = BorderStyle.FixedSingle,
        };
        var y = 8;
        foreach (var account in accounts)
        {
            var option = new RadioButton
            {
                Text = account.DisplayName,
                Location = new Point(8, y),
                AutoSize = true,
                MaximumSize = new Size(170, 0),
                Checked = false,
            };
            option.CheckedChanged += OnOptionChanged;
            list.Controls.Add(option);
            _options.Add((option, account.Sid));
            if (account.IsAdministrator)
            {
                var note = new Label
                {
                    Text = AgentStrings.ChildAccountAdminNote(culture),
                    Location = new Point(190, y + 3),
                    Size = new Size(230, 40),
                };
                list.Controls.Add(note);
                _adminNotes.Add((account.Sid, note));
            }
            y += 44;
        }
        _hint = new Label
        {
            Text = AgentStrings.ChildAccountNoAccountHint(culture),
            Location = new Point(16, 256),
            Size = new Size(438, 40),
        };
        _continue = new Button
        {
            Text = AgentStrings.ChildAccountContinue(culture),
            Location = new Point(354, 310),
            Size = new Size(100, 30),
            Enabled = false,
        };
        _continue.Click += (_, _) => Accept();
        AcceptButton = _continue;

        Controls.Add(_heading);
        Controls.Add(_intro);
        Controls.Add(list);
        Controls.Add(_hint);
        Controls.Add(_continue);
    }

    /// <summary>The chosen account's SID once the parent pressed Continue; null before.</summary>
    public string? ChosenSid { get; private set; }

    internal IReadOnlyList<(RadioButton Option, string Sid)> Options => _options;
    internal IReadOnlyList<(string Sid, Label Note)> AdminNotes => _adminNotes;
    internal Label Heading => _heading;
    internal Label Intro => _intro;
    internal Label Hint => _hint;
    internal Button ContinueButton => _continue;

    /// <summary>Enables Continue only once one account is checked; started with nothing checked.</summary>
    private void OnOptionChanged(object? sender, EventArgs e) =>
        _continue.Enabled = _options.Any(entry => entry.Option.Checked);

    /// <summary>Records the checked account (none checked leaves the page open) and closes the page.</summary>
    internal void Accept()
    {
        var chosen = _options.FirstOrDefault(entry => entry.Option.Checked);
        if (chosen.Option is null) return;
        ChosenSid = chosen.Sid;
        Close();
    }
}
