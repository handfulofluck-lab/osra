# Trial only, in Windows PowerShell: writes the text of every visible window, and takes a picture of the screen.
param([string]$Picture, [string]$Press)
Add-Type -ReferencedAssemblies System.Windows.Forms, System.Drawing @"
using System; using System.Text; using System.Runtime.InteropServices;
public static class Seen {
  delegate bool Each(IntPtr window, IntPtr data);
  [DllImport("user32.dll")] static extern bool EnumWindows(Each each, IntPtr data);
  [DllImport("user32.dll")] static extern bool EnumChildWindows(IntPtr parent, Each each, IntPtr data);
  [DllImport("user32.dll")] static extern bool IsWindowVisible(IntPtr window);
  [DllImport("user32.dll")] static extern uint GetWindowThreadProcessId(IntPtr window, out uint process);
  [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern int GetClassName(IntPtr window, StringBuilder text, int size);
  [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern IntPtr SendMessageTimeout(IntPtr window, uint message, IntPtr size, StringBuilder text, uint flags, uint wait, out IntPtr result);
  static string Text(IntPtr window) { var t = new StringBuilder(2000); IntPtr r; SendMessageTimeout(window, 0x000D, (IntPtr)2000, t, 2, 1000, out r); return t.ToString(); }
  static string Kind(IntPtr window) { var t = new StringBuilder(200); GetClassName(window, t, 200); return t.ToString(); }
  [DllImport("user32.dll")] static extern bool PostMessage(IntPtr window, uint message, IntPtr a, IntPtr b);
  public static bool Press(string label) {
    bool done = false;
    EnumWindows((window, data) => {
      IntPtr target = IntPtr.Zero; bool question = false;
      if (!IsWindowVisible(window) || Kind(window) != "#32770") return true;
      EnumChildWindows(window, (child, d) => { if (Text(child).StartsWith("The following applications")) question = true; if (Kind(child) == "Button" && Text(child) == label) target = child; return true; }, IntPtr.Zero);
      if (question && target != IntPtr.Zero) { done = true; PostMessage(target, 0x00F5, IntPtr.Zero, IntPtr.Zero); }
      return true;
    }, IntPtr.Zero);
    return done;
  }
  public static string All() {
    var all = new StringBuilder();
    EnumWindows((window, data) => {
      if (!IsWindowVisible(window)) return true;
      uint process; GetWindowThreadProcessId(window, out process);
      string name; try { name = System.Diagnostics.Process.GetProcessById((int)process).ProcessName; } catch { name = "?"; }
      all.AppendLine("WINDOW " + name + " [" + Kind(window) + "] '" + Text(window) + "'");
      if (name == "msiexec") EnumChildWindows(window, (child, d) => { all.AppendLine("   " + (IsWindowVisible(child) ? "" : "(hidden) ") + "[" + Kind(child) + "] '" + Text(child) + "'"); return true; }, IntPtr.Zero);
      return true;
    }, IntPtr.Zero);
    return all.ToString();
  }
}
"@
if ($Press) { "pressed ${Press}: $([Seen]::Press($Press))"; return }
[Seen]::All()
Add-Type -AssemblyName System.Windows.Forms, System.Drawing
$screen = [Windows.Forms.Screen]::PrimaryScreen.Bounds
$bitmap = New-Object Drawing.Bitmap $screen.Width, $screen.Height
$graphics = [Drawing.Graphics]::FromImage($bitmap)
try { $graphics.CopyFromScreen($screen.Location, [Drawing.Point]::Empty, $screen.Size); $bitmap.Save($Picture) } catch { "No picture: $($_.Exception.Message)" }
