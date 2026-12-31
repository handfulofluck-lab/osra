using System.Security.AccessControl;
using Microsoft.Win32;

namespace FamilyShield.Agent.Services;

/// <summary>
/// #624: places in the registry that belong to the system and the administrators alone: an ordinary account neither reads nor
/// writes there. The removal's own steps (installer/WayOut) look at these rights before they believe what is written there.
/// </summary>
internal static class ProtectedKey
{
    /// <summary>Nothing inherited; the system and the administrators, everything, also for the keys below.</summary>
    internal const string Rights = "D:P(A;CI;KA;;;SY)(A;CI;KA;;;BA)";

    /// <summary>Makes the key, or takes away the rights that an existing one has given to others.</summary>
    public static void Ensure(RegistryKey hive, string path)
    {
        var security = new RegistrySecurity();
        security.SetSecurityDescriptorSddlForm(Rights, AccessControlSections.Access);
        using (hive.CreateSubKey(path, RegistryKeyPermissionCheck.ReadWriteSubTree, security))
        {
            // made now, or there before
        }
        using var key = hive.OpenSubKey(path, RegistryKeyPermissionCheck.ReadWriteSubTree, RegistryRights.FullControl)
            ?? throw new IOException("The key is gone again");
        key.SetAccessControl(security);
    }
}
