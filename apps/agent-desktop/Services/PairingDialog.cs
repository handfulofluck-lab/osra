using System.Drawing;
using System.Windows.Forms;

namespace FamilyShield.Agent.Services;

/// <summary>
/// First-run pairing dialog shown when no agent.config.json exists. Mirrors the overlay-thread
/// pattern used by <see cref="ScreenTimeEnforcer"/>: a dedicated STA thread runs a WinForms loop.
/// </summary>
internal static class PairingDialog
{
    /// <summary>
    /// Shows the dialog and blocks until it closes. Returns the paired config on success,
    /// or null when the user cancels or dismisses the dialog without pairing.
    /// </summary>
    public static AgentConfig? Show()
    {
        AgentConfig? result = null;
        var thread = new Thread(() =>
        {
            var form = new PairingForm();
            form.PairCompleted += config => result = config;
            Application.Run(form);
        })
        {
            IsBackground = false,
            Name = "FamilyShieldPairing",
        };
        thread.SetApartmentState(ApartmentState.STA);
        thread.Start();
        thread.Join();
        return result;
    }

    private sealed class PairingForm : Form
    {
        private readonly TextBox _codeBox;
        private readonly TextBox _pinBox;
        private readonly TextBox _pinConfirmBox;
        private readonly Label _status;
        private readonly Button _pairButton;

        /// <summary>Raised on the UI thread with the claimed config, before the form closes.</summary>
        public event Action<AgentConfig>? PairCompleted;

        public PairingForm()
        {
            Text = AgentStrings.PairingTitle();
            FormBorderStyle = FormBorderStyle.FixedDialog;
            MaximizeBox = false;
            MinimizeBox = false;
            StartPosition = FormStartPosition.CenterScreen;
            ClientSize = new Size(460, 215);
            AgentStrings.ApplyFormDirection(this);

            var codeLabel = new Label { Text = AgentStrings.PairingCodeLabel(), Location = new Point(12, 15), AutoSize = true };
            _codeBox = new TextBox { Location = new Point(165, 12), Width = 140 };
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

        private async void OnPair(object? sender, EventArgs e)
        {
            var code = _codeBox.Text.Trim();
            var pin = ParentPinPolicy.Normalize(_pinBox.Text);
            if (code.Length == 0)
            {
                _status.Text = AgentStrings.PairingErrorCodeEmpty();
                return;
            }

            if (pin is null)
            {
                _status.Text = AgentStrings.PairingErrorPinInvalid(ParentPinPolicy.MinLength, ParentPinPolicy.MaxLength);
                return;
            }

            if (!ParentPinPolicy.SamePin(pin, _pinConfirmBox.Text))
            {
                _status.Text = AgentStrings.PairingErrorPinMismatch();
                return;
            }

            if (!AgentConfig.CanPersist(AppContext.BaseDirectory))
            {
                _status.ForeColor = Color.Firebrick;
                _status.Text = "Administrator permission is required to save pairing settings. Open OSRA as administrator and try again.";
                return;
            }

            _pairButton.Enabled = false;
            _status.ForeColor = Color.DarkSlateGray;
            _status.Text = AgentStrings.PairingStatusPairing();
            try
            {
                var config = await PairingService.ClaimAsync(AgentConfig.ProductionApiBase, code, platform: "windows", parentPin: pin,
                    onWaiting: () => _status.Text = AgentStrings.PairingStatusWaiting());
                if (config is null)
                {
                    _status.ForeColor = Color.Firebrick;
                    _status.Text = AgentStrings.PairingErrorRejected();
                    return;
                }

                PairingService.Save(config);
                PairCompleted?.Invoke(config);
                Close();
            }
            catch (PairingRefusedException ex)
            {
                _status.ForeColor = Color.Firebrick;
                _status.Text = ex.Message;
            }
            catch (Exception ex)
            {
                // NOTE: network errors (server unreachable, bad URL scheme) land here with a message.
                _status.ForeColor = Color.Firebrick;
                _status.Text = AgentStrings.PairingErrorFailed(ex.Message);
            }
            finally
            {
                _pairButton.Enabled = true;
            }
        }
    }
}
