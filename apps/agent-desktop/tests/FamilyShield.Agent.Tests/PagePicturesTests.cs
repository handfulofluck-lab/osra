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
                Take(window, Folder!, $"pairing-{language}");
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
                Take(form.Handle, Folder!, $"child-account-{language}");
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

    /// <summary>
    /// From the screen, because DrawToBitmap turns the letters round on a right-to-left page. Windows lets only the program with the
    /// latest input lay a window over the others, and an empty mouse movement counts as one. It doesn't move the keys. A picture
    /// that something still covers isn't kept, only a file that says so.
    /// </summary>
    internal static void Take(IntPtr window, string folder, string name)
    {
        Directory.CreateDirectory(folder);
        var (edges, seen) = (default(Edges), false);
        for (var i = 0; i < 10 && !seen; i++)
        {
            mouse_event(1, 0, 0, 0, 0);
            ScreenFront.Raise([window]);
            for (var wait = 0; wait < 10; wait++)
            {
                Application.DoEvents();
                Thread.Sleep(50);
            }
            Assert.True(GetWindowRect(window, out edges));
            seen = ScreenFront.IsSeenAt(Points(edges));
        }
        if (!seen)
        {
            File.WriteAllText(Path.Combine(folder, name + "-covered.txt"), "Another window lay over this page, so there is no picture.");
            return;
        }
        using var picture = new Bitmap(edges.Right - edges.Left, edges.Bottom - edges.Top);
        using (var graphics = Graphics.FromImage(picture)) graphics.CopyFromScreen(edges.Left, edges.Top, 0, 0, picture.Size);
        picture.Save(Path.Combine(folder, name + ".png"));
    }

    // Its middle and near its corners. The outermost line of a window belongs to its shadow.
    private static IEnumerable<Point> Points(Edges edges) =>
        [
            new((edges.Left + edges.Right) / 2, (edges.Top + edges.Bottom) / 2),
            new(edges.Left + 20, edges.Top + 20), new(edges.Right - 20, edges.Top + 20),
            new(edges.Left + 20, edges.Bottom - 20), new(edges.Right - 20, edges.Bottom - 20),
        ];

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
    private static extern void mouse_event(uint what, int x, int y, uint data, nuint extra);
}
