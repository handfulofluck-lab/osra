using System.Drawing;
using System.Globalization;
using System.Runtime.InteropServices;
using FamilyShield.Agent.Services;
using Xunit;

namespace FamilyShield.Agent.Tests;

/// <summary>#1133: the window that asks for a parent.</summary>
public sealed class NeedsParentWindowTests
{
    // Mutants: a window over everything; one that cannot be closed. With OSRA_PICTURES the run keeps a picture of each.
    [Theory]
    [InlineData("en")]
    [InlineData("ar")]
    public void ItIsAnOrdinaryWindowThatCloses(string language)
    {
        var culture = CultureInfo.GetCultureInfo(language);
        var thread = new Thread(() =>
        {
            CultureInfo.CurrentUICulture = culture;
            NeedsParentWindow.Open();
        })
        { IsBackground = true };
        thread.SetApartmentState(ApartmentState.STA);
        thread.Start();

        var window = IntPtr.Zero;
        Assert.True(SpinWait.SpinUntil(() => (window = FindWindow(null, AgentStrings.NeedsParentTitle(culture))) != IntPtr.Zero,
            TimeSpan.FromSeconds(30)));
        try
        {
            const int extendedStyle = -20, topMost = 0x8;
            Assert.Equal(0, GetWindowLong(window, extendedStyle) & topMost);
            Picture(window, $"needs-parent-{language}");
        }
        finally
        {
            const uint close = 0x10;
            PostMessage(window, close, IntPtr.Zero, IntPtr.Zero);
        }
        Assert.True(thread.Join(TimeSpan.FromSeconds(10)));
    }

    private static void Picture(IntPtr window, string name)
    {
        if (Environment.GetEnvironmentVariable("OSRA_PICTURES") is not { Length: > 0 } folder) return;
        Directory.CreateDirectory(folder);
        SetForegroundWindow(window);
        Thread.Sleep(1000);
        Assert.True(GetWindowRect(window, out var edges));
        using var picture = new Bitmap(edges.Right - edges.Left, edges.Bottom - edges.Top);
        using (var graphics = Graphics.FromImage(picture)) graphics.CopyFromScreen(edges.Left, edges.Top, 0, 0, picture.Size);
        picture.Save(Path.Combine(folder, name + ".png"));
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct Edges
    {
        public int Left, Top, Right, Bottom;
    }

    [DllImport("user32.dll", CharSet = CharSet.Unicode)]
    private static extern IntPtr FindWindow(string? className, string title);

    [DllImport("user32.dll")]
    private static extern int GetWindowLong(IntPtr window, int index);

    [DllImport("user32.dll")]
    private static extern bool GetWindowRect(IntPtr window, out Edges edges);

    [DllImport("user32.dll")]
    private static extern bool SetForegroundWindow(IntPtr window);

    [DllImport("user32.dll")]
    private static extern bool PostMessage(IntPtr window, uint message, IntPtr first, IntPtr second);
}
