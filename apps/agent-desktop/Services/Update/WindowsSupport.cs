using Microsoft.Win32;

namespace FamilyShield.Agent.Services.Update;

/// <summary>
/// The oldest Windows OSRA Kids installs and updates on (#2287, #626): Windows 11 (build 22000 or later), or Windows 10
/// 22H2 (19045) with update revision 6456 or later. The installer keeps its own check in <c>installer/OSRA.wxs</c>
/// (the MSI Launch condition reads the same two registry numbers); a test compares that condition with these constants
/// so the limit is not written twice by hand. A missing or unreadable number is below the limit.
/// </summary>
public static class WindowsSupport
{
    public const int MinimumWindows11Build = 22000;
    public const int LastWindows10Build = 19045;
    public const int MinimumWindows10Update = 6456;

    public static bool IsSupported(int build, int update) =>
        build >= MinimumWindows11Build || (build == LastWindows10Build && update >= MinimumWindows10Update);

    /// <summary>Reads CurrentBuild and UBR from the registry; (-1, -1) when either cannot be read.</summary>
    public static (int Build, int Update) Read()
    {
        if (!OperatingSystem.IsWindows()) return (-1, -1);
        try
        {
            using var key = Registry.LocalMachine.OpenSubKey(@"SOFTWARE\Microsoft\Windows NT\CurrentVersion");
            if (key is null) return (-1, -1);
            var build = Parse(key.GetValue("CurrentBuild"));
            var update = key.GetValue("UBR") is int ubr ? ubr : Parse(key.GetValue("UBR"));
            return (build, update);
        }
        catch (Exception ex) when (ex is SystemException or UnauthorizedAccessException or System.Security.SecurityException)
        {
            return (-1, -1);
        }
    }

    /// <summary>True when this computer is below the installer's limit (an unreadable version counts as below it).</summary>
    public static bool ThisComputerIsTooOld()
    {
        var (build, update) = Read();
        return !IsSupported(build, update);
    }

    private static int Parse(object? value)
    {
        var text = value?.ToString();
        return int.TryParse(text, System.Globalization.NumberStyles.Integer, System.Globalization.CultureInfo.InvariantCulture,
            out var number) ? number : -1;
    }
}
