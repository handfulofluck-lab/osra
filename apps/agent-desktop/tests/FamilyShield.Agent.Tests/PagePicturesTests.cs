using System.Drawing;
using System.Globalization;
using System.Runtime.InteropServices;
using System.Windows.Forms;
using FamilyShield.Agent.Services;
using Xunit;

namespace FamilyShield.Agent.Tests;

/// <summary>
/// Pictures of the windows for the people who review them, only where the workflow sets OSRA_PICTURES. The lock page has its own
/// in <see cref="LockPageTests"/> and on its own desktop.
/// </summary>
[Collection("The lock page")]
public sealed class PagePicturesTests
{
    private static readonly string? Folder = Environment.GetEnvironmentVariable("OSRA_PICTURES");

    [Theory]
    [InlineData("en")]
    [InlineData("ar")]
    public async Task ThePairingWindow(string language)
    {
        if (string.IsNullOrEmpty(Folder)) return;
        var before = CultureInfo.CurrentUICulture;
        CultureInfo.CurrentUICulture = CultureInfo.GetCultureInfo(language);
        try
        {
            var title = AgentStrings.PairingTitle();
            var closed = PairingDialog.ShowAsync(new ServiceLink(false));
            var window = IntPtr.Zero;
            Assert.True(SpinWait.SpinUntil(() => (window = FindWindow(null, title)) != IntPtr.Zero, TimeSpan.FromSeconds(30)));
            try
            {
                Take(window, $"pairing-{language}");
            }
            finally
            {
                PostMessage(window, 0x0010, 0, 0);
            }
            Assert.Equal(PairingEnd.Cancelled, await closed.WaitAsync(TimeSpan.FromSeconds(10)));
        }
        finally
        {
            CultureInfo.CurrentUICulture = before;
        }
    }

    [Theory]
    [InlineData("en")]
    [InlineData("ar")]
    public void TheChildAccountWindow(string language)
    {
        if (string.IsNullOrEmpty(Folder)) return;
        Exception? failed = null;
        var thread = new Thread(() =>
        {
            try
            {
                using var form = new ChildAccountForm(
                    [new LocalAccountOption("S-1-5-21-1-1-1-1001", "Child", false), new LocalAccountOption("S-1-5-21-1-1-1-1002", "Parent", true)],
                    CultureInfo.GetCultureInfo(language));
                form.Show();
                Application.DoEvents();
                Take(form.Handle, $"child-account-{language}");
            }
            catch (Exception ex)
            {
                failed = ex;
            }
        });
        thread.SetApartmentState(ApartmentState.STA);
        thread.Start();
        thread.Join();
        Assert.Null(failed);
    }

    // From the screen: DrawToBitmap turns the letters round on a right-to-left page. Above everything, so no console covers it.
    private static void Take(IntPtr window, string name)
    {
        Directory.CreateDirectory(Folder!);
        Assert.True(SetWindowPos(window, new IntPtr(-1), 0, 0, 0, 0, 0x0001 | 0x0002 | 0x0010));
        for (var i = 0; i < 20; i++)
        {
            Application.DoEvents();
            Thread.Sleep(50);
        }
        Assert.True(GetWindowRect(window, out var edges));
        using var picture = new Bitmap(edges.Right - edges.Left, edges.Bottom - edges.Top);
        using (var graphics = Graphics.FromImage(picture)) graphics.CopyFromScreen(edges.Left, edges.Top, 0, 0, picture.Size);
        picture.Save(Path.Combine(Folder!, name + ".png"));
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct Edges
    {
        public int Left, Top, Right, Bottom;
    }

    [DllImport("user32.dll", CharSet = CharSet.Unicode, EntryPoint = "FindWindowW")]
    private static extern IntPtr FindWindow(string? kind, string title);

    [DllImport("user32.dll", EntryPoint = "PostMessageW")]
    private static extern bool PostMessage(IntPtr window, uint message, nint first, nint second);

    [DllImport("user32.dll")]
    private static extern bool GetWindowRect(IntPtr window, out Edges edges);

    [DllImport("user32.dll")]
    private static extern bool SetWindowPos(IntPtr window, IntPtr after, int x, int y, int width, int height, uint flags);
}
