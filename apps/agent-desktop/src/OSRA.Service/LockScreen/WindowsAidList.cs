using FamilyShield.Agent.Services;
using Microsoft.Win32;

namespace OSRA.Service.LockScreen;

/// <summary>
/// Windows keeps a list for each sign-in of its programs for accessibility that are switched on, and brings back one that
/// is on the list but doesn't run. A program that is closed takes itself off the list, one that is ended doesn't. So the
/// lock page takes off what it has started and ended itself, and only that: the rest is the person's own choice.
/// </summary>
internal static class WindowsAidList
{
    private const string Place = @"SOFTWARE\Microsoft\Windows NT\CurrentVersion\Accessibility\Session";

    private static string NameOf(Aid aid) => aid switch
    {
        Aid.narrator => "narrator",
        Aid.magnifier => "magnifierpane",
        _ => "osk",
    };

    public static void TakeOff(int sessionId, IReadOnlyCollection<Aid> ended)
    {
        if (ended.Count == 0) return;
        using var key = Registry.LocalMachine.OpenSubKey(Place + sessionId, writable: true);
        if (key?.GetValue("Configuration") is not string list) return;
        var rest = Without(list, ended);
        if (rest != list) key.SetValue("Configuration", rest, RegistryValueKind.String);
    }

    internal static string Without(string list, IReadOnlyCollection<Aid> ended)
    {
        var names = ended.Select(NameOf).ToArray();
        var all = list.Split(',');
        var rest = all.Where(name => !names.Contains(name.Trim(), StringComparer.OrdinalIgnoreCase)).ToArray();
        return rest.Length == all.Length ? list : string.Join(',', rest);
    }
}
