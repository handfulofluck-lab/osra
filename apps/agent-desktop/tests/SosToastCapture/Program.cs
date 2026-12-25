using System.Drawing;
using System.Drawing.Imaging;
using System.Globalization;
using System.Reflection;
using System.Runtime.InteropServices;
using System.Windows.Forms;
using FamilyShield.Agent.Services;

// #2032 / UI/UX Bureau 8030141065: opens the SOS toast window (<language> <state> <out.png>), lets the
// desktop paint it, and captures the real screen region of the window. Fails when the capture is blank
// (a runner without a visible desktop) so a missing proof cannot pass as one.

Application.SetHighDpiMode(HighDpiMode.SystemAware);
Application.EnableVisualStyles();

var lang = args.Length > 0 ? args[0] : "en";
var state = args.Length > 1 ? args[1] : "sent";
var outPath = args.Length > 2 ? args[2] : Path.Combine("artifacts", "sos-toast-screenshots", $"{lang}-{state}.png");

var culture = new CultureInfo(lang);
CultureInfo.CurrentUICulture = culture;
CultureInfo.CurrentCulture = culture;
var outcome = state switch
{
    "sent" => SosOutcome.sent,
    "queued" => SosOutcome.queued,
    "refused" => SosOutcome.refused,
    "expired" => SosOutcome.expired,
    _ => SosOutcome.sent,
};
var feedback = new SosFeedback(outcome, Offline: state == "queued");

var type = typeof(SosHotkey).GetNestedType("SosToastForm", BindingFlags.NonPublic)
    ?? throw new InvalidOperationException("SosToastForm not found.");
var form = (Form)Activator.CreateInstance(type, BindingFlags.Instance | BindingFlags.Public | BindingFlags.NonPublic,
    binder: null, args: new object?[] { feedback }, culture: null)!;
form.StartPosition = FormStartPosition.Manual;
form.Location = new Point(60, 60);
form.TopMost = true;
form.ShowInTaskbar = true;
Exception? error = null;
form.Shown += (_, _) =>
{
    try
    {
        form.Activate();
        form.BringToFront();
        form.Refresh();
        Application.DoEvents();
        Thread.Sleep(700);
        Application.DoEvents();
        if (!GetWindowRect(form.Handle, out var rect)) throw new InvalidOperationException("GetWindowRect failed.");
        var width = rect.Right - rect.Left;
        var height = rect.Bottom - rect.Top;
        Directory.CreateDirectory(Path.GetDirectoryName(Path.GetFullPath(outPath))!);
        using var bitmap = new Bitmap(width, height);
        using (var graphics = Graphics.FromImage(bitmap))
            graphics.CopyFromScreen(rect.Left, rect.Top, 0, 0, new Size(width, height));
        if (IsBlank(bitmap))
            throw new InvalidOperationException("The screen capture is blank; the runner has no visible desktop.");
        bitmap.Save(outPath, ImageFormat.Png);
        Console.WriteLine($"Captured {lang} {state} {width}x{height} -> {outPath}");
    }
    catch (Exception ex)
    {
        error = ex;
    }
    finally
    {
        form.Close();
    }
};
var guard = new System.Windows.Forms.Timer { Interval = 12_000 };
guard.Tick += (_, _) =>
{
    guard.Stop();
    error ??= new TimeoutException("The toast window did not show.");
    form.Close();
};
guard.Start();
Application.Run(form);
if (error is not null)
{
    Console.Error.WriteLine(error.Message);
    return 1;
}
return 0;

static bool IsBlank(Bitmap bitmap)
{
    var distinct = new HashSet<int>();
    var stepY = Math.Max(1, bitmap.Height / 16);
    var stepX = Math.Max(1, bitmap.Width / 16);
    for (var y = 0; y < bitmap.Height; y += stepY)
    for (var x = 0; x < bitmap.Width; x += stepX)
        distinct.Add(bitmap.GetPixel(x, y).ToArgb());
    return distinct.Count < 3;
}

[DllImport("user32.dll")]
[return: MarshalAs(UnmanagedType.Bool)]
static extern bool GetWindowRect(IntPtr hwnd, out Rect lpRect);

struct Rect
{
    public int Left;
    public int Top;
    public int Right;
    public int Bottom;
}
