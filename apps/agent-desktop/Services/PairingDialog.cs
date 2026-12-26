using System.Drawing;
using System.Windows.Forms;

namespace FamilyShield.Agent.Services;

/// <summary>
/// First-run pairing dialog. It asks the service to pair (#1133): the code and the PIN go to the service, and what the
/// server answers stays there. A dedicated STA thread runs a WinForms loop, as in <see cref="LockOverlay"/>.
/// </summary>
internal static class PairingDialog
{
    /// <summary>
    /// Shows the dialog until it closes, with or without a pairing.
    /// </summary>
    public static Task<PairingEnd> ShowAsync(ServiceLink service)
    {
        var closed = new TaskCompletionSource<PairingEnd>(TaskCreationOptions.RunContinuationsAsynchronously);
        var thread = new Thread(() =>
        {
            try
            {
                using var form = new PairingForm(service);
                Application.Run(form);
                closed.TrySetResult(form.End);
            }
            catch (Exception ex)
            {
                closed.TrySetException(ex);
            }
        })
        {
            IsBackground = true,
            Name = "FamilyShieldPairing",
        };
        thread.SetApartmentState(ApartmentState.STA);
        thread.Start();
        return closed.Task;
    }

    /// <summary>The words for an answer that ended without a pairing.</summary>
    internal static string TextFor(PairingAnswer answer) => answer.Status switch
    {
        PairingStatus.no_answer => AgentStrings.ServiceNotAnswering(),
        PairingStatus.rejected => AgentStrings.PairingErrorRejected(),
        PairingStatus.code_in_use => AgentStrings.PairingRefusedCodeInUse(),
        PairingStatus.consent_required => AgentStrings.PairingRefusedConsentRequired(),
        PairingStatus.declined => AgentStrings.PairingRefusedDeclined(),
        PairingStatus.expired => AgentStrings.PairingRefusedExpired(),
        _ => AgentStrings.PairingErrorFailed(answer.Detail ?? ""),
    };

    private sealed class PairingForm : Form
    {
        private readonly TextBox _codeBox;
        private readonly TextBox _pinBox;
        private readonly TextBox _pinConfirmBox;
        private readonly Label _status;
        private readonly Button _pairButton;
        private readonly ServiceLink _service;

        public PairingEnd End { get; private set; }
        private bool _asking;

        public PairingForm(ServiceLink service)
        {
            _service = service;
            Shown += CloseWhenPaired;
            Text = AgentStrings.PairingTitle();
            FormBorderStyle = FormBorderStyle.FixedDialog;
            MaximizeBox = false;
            MinimizeBox = false;
            StartPosition = FormStartPosition.CenterScreen;
            ClientSize = new Size(460, 215);
            AgentStrings.ApplyFormDirection(this);

            var codeLabel = new Label { Text = AgentStrings.PairingCodeLabel(), Location = new Point(12, 15), AutoSize = true };
            _codeBox = new TextBox { Location = new Point(165, 12), Width = 140, MaxLength = 32 };
            var pinLabel = new Label { Text = AgentStrings.PairingPinLabel(), Location = new Point(12, 45), AutoSize = true };
            _pinBox = new TextBox { Location = new Point(165, 42), Width = 140, PasswordChar = '*' };
            var pinConfirmLabel = new Label { Text = AgentStrings.PairingPinRepeatLabel(), Location = new Point(12, 75), AutoSize = true };
            _pinConfirmBox = new TextBox { Location = new Point(165, 72), Width = 140, PasswordChar = '*' };
            _status = new Label { Location = new Point(12, 105), Size = new Size(436, 48), ForeColor = Color.Firebrick, Text = "" };
            _pairButton = new Button { Text = AgentStrings.PairingButtonPair(), Location = new Point(252, 165), Width = 95, AutoSize = true, MinimumSize = new Size(90, 28) };
            var cancelButton = new Button { Text = AgentStrings.PairingButtonCancel(), Location = new Point(355, 165), Width = 95, AutoSize = true, MinimumSize = new Size(90, 28) };

            _pairButton.Click += OnPair;
            cancelButton.Click += (_, __) => Close();
            AcceptButton = _pairButton;
            CancelButton = cancelButton;

            Controls.Add(codeLabel);
            Controls.Add(_codeBox);
            Controls.Add(pinLabel);
            Controls.Add(_pinBox);
            Controls.Add(pinConfirmLabel);
            Controls.Add(_pinConfirmBox);
            Controls.Add(_status);
            Controls.Add(_pairButton);
            Controls.Add(cancelButton);
        }

        private async void CloseWhenPaired(object? sender, EventArgs e)
        {
            await _service.SaysPaired;
            if (IsDisposed || End != PairingEnd.Cancelled) return;
            // While this window has a question open, it is its own pairing. The answer comes when the protection has started.
            End = _asking ? PairingEnd.PairedHere : PairingEnd.PairedElsewhere;
            Close();
        }

        private async void OnPair(object? sender, EventArgs e)
        {
            var code = _codeBox.Text.Trim();
            var pinError = ParentPinPolicy.Validate(_pinBox.Text);
            if (code.Length == 0)
            {
                _status.Text = AgentStrings.PairingErrorCodeEmpty();
                return;
            }

            if (pinError is not null)
            {
                _status.Text = AgentStrings.PairingErrorPinInvalid(ParentPinPolicy.MinLength, ParentPinPolicy.MaxLength);
                return;
            }

            var pin = ParentPinPolicy.Normalize(_pinBox.Text)!;

            if (!ParentPinPolicy.SamePin(pin, _pinConfirmBox.Text))
            {
                _status.Text = AgentStrings.PairingErrorPinMismatch();
                return;
            }

            _pairButton.Enabled = false;
            _asking = true;
            _status.ForeColor = Color.DarkSlateGray;
            _status.Text = AgentStrings.PairingStatusPairing();
            try
            {
                var answer = await _service.PairAsync(code, pin, new WindowsAccountIdentity().IsAdministrator,
                    onWaiting: () => { if (IsHandleCreated) BeginInvoke(() => _status.Text = AgentStrings.PairingStatusWaiting()); });
                if (IsDisposed) return;
                if (answer.Status == PairingStatus.paired)
                {
                    End = PairingEnd.PairedHere;
                    Close();
                    return;
                }
                _status.ForeColor = Color.Firebrick;
                _status.Text = TextFor(answer);
            }
            catch (Exception ex)
            {
                _status.ForeColor = Color.Firebrick;
                _status.Text = AgentStrings.PairingErrorFailed(ex.Message);
            }
            finally
            {
                _asking = false;
                if (!IsDisposed) _pairButton.Enabled = true;
            }
        }
    }
}
