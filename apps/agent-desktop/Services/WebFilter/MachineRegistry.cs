using Microsoft.Win32;

namespace FamilyShield.Agent.Services;

/// <summary>
/// The registry as the filter uses it; tests use a dictionary. Paths start with <c>HKLM\</c> or <c>HKU\</c>.
/// Values are <see cref="string"/>, <see cref="int"/> or <see cref="byte"/> arrays.
/// </summary>
internal interface IMachineRegistry
{
    object? Get(string path, string name);
    void Set(string path, string name, object value);
    void Delete(string path, string name);
    IReadOnlyList<string> Names(string path);
    IReadOnlyList<string> SubKeys(string path);
    void DeleteKey(string path);

    /// <summary>Removes the key when it holds nothing at all.</summary>
    void DeleteKeyIfEmpty(string path);
}

internal sealed class WindowsMachineRegistry : IMachineRegistry
{
    public object? Get(string path, string name)
    {
        using var key = Open(path, writable: false);
        return key?.GetValue(name, null, RegistryValueOptions.DoNotExpandEnvironmentNames);
    }

    public void Set(string path, string name, object value)
    {
        var (root, sub) = Split(path);
        using var hive = RegistryKey.OpenBaseKey(root, RegistryView.Registry64);
        using var key = hive.CreateSubKey(sub, writable: true);
        key.SetValue(name, value, value switch
        {
            int => RegistryValueKind.DWord,
            byte[] => RegistryValueKind.Binary,
            _ => RegistryValueKind.String,
        });
    }

    public void Delete(string path, string name)
    {
        using var key = Open(path, writable: true);
        key?.DeleteValue(name, throwOnMissingValue: false);
    }

    public IReadOnlyList<string> Names(string path)
    {
        using var key = Open(path, writable: false);
        return key?.GetValueNames() ?? [];
    }

    public IReadOnlyList<string> SubKeys(string path)
    {
        using var key = Open(path, writable: false);
        return key?.GetSubKeyNames() ?? [];
    }

    public void DeleteKey(string path)
    {
        var (root, sub) = Split(path);
        using var hive = RegistryKey.OpenBaseKey(root, RegistryView.Registry64);
        hive.DeleteSubKeyTree(sub, throwOnMissingSubKey: false);
    }

    public void DeleteKeyIfEmpty(string path)
    {
        using (var key = Open(path, writable: false))
        {
            if (key is null || key.ValueCount > 0 || key.SubKeyCount > 0) return;
        }
        var (root, sub) = Split(path);
        using var hive = RegistryKey.OpenBaseKey(root, RegistryView.Registry64);
        hive.DeleteSubKey(sub, throwOnMissingSubKey: false);
    }

    private static RegistryKey? Open(string path, bool writable)
    {
        var (root, sub) = Split(path);
        using var hive = RegistryKey.OpenBaseKey(root, RegistryView.Registry64);
        return hive.OpenSubKey(sub, writable);
    }

    private static (RegistryHive Root, string Sub) Split(string path)
    {
        var slash = path.IndexOf('\\');
        var root = slash < 0 ? path : path[..slash];
        return (root switch
        {
            "HKLM" => RegistryHive.LocalMachine,
            "HKU" => RegistryHive.Users,
            _ => throw new ArgumentException("Unknown registry root", nameof(path)),
        }, slash < 0 ? "" : path[(slash + 1)..]);
    }
}
