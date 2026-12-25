using System.Windows.Forms;

namespace FamilyShield.Agent.Services;

/// <summary>
/// The pairing file and its copy are both damaged, and only a new installation helps. An ordinary window that everybody may
/// close, never a page over everything.
/// </summary>
internal static class NeedsParentWindow
{
    private static int _open;

    public static void Show()
    {
        if (Interlocked.Exchange(ref _open, 1) == 1) return;
        var thread = new Thread(() =>
        {
            try
            {
                var direction = AgentStrings.IsRtl() ? MessageBoxOptions.RtlReading | MessageBoxOptions.RightAlign : 0;
                MessageBox.Show(AgentStrings.NeedsParentText(), AgentStrings.NeedsParentTitle(), MessageBoxButtons.OK,
                    MessageBoxIcon.Warning, MessageBoxDefaultButton.Button1, direction);
            }
            finally
            {
                Volatile.Write(ref _open, 0);
            }
        })
        { IsBackground = true, Name = "OsraNeedsParent" };
        thread.SetApartmentState(ApartmentState.STA);
        thread.Start();
    }
}
