using System.Runtime.InteropServices;
using System.Security.Principal;

namespace FamilyShield.Agent.Services;

/// <summary>
/// Who is an administrator on this Windows computer (osra-security#241, finding 8056833308).
/// <see cref="WindowsPrincipal.IsInRole(WindowsBuiltInRole.Administrator)"/> answers false for an administrator whose
/// process runs with the filtered (standard-user) token that UAC gives every interactive logon. The Administrators
/// group is still in that token's group list as a deny-only entry, so membership is read from the token's groups
/// here, or from the local group's own members, and never from IsInRole.
/// </summary>
public static class AdministratorsGroup
{
    /// <summary>The well-known SID of the built-in Administrators group.</summary>
    public const string Sid = "S-1-5-32-544";

    /// <summary>True when the Administrators SID is among the given token or account group SIDs (deny-only entries count).</summary>
    public static bool Contains(IEnumerable<string> groupSids) =>
        groupSids.Any(sid => string.Equals(sid, Sid, StringComparison.OrdinalIgnoreCase));

    /// <summary>The group SIDs of the current process's token, elevated or filtered.</summary>
    public static IReadOnlyList<string> CurrentTokenGroupSids()
    {
        if (!OperatingSystem.IsWindows()) return [];
        using var identity = WindowsIdentity.GetCurrent();
        return identity.Groups?.Select(group => group.Value).ToArray() ?? [];
    }

    /// <summary>True when the current user's token names the Administrators group, whether or not the process is elevated.</summary>
    public static bool CurrentUserIsAdministrator(Func<IReadOnlyList<string>>? tokenGroups = null) =>
        Contains((tokenGroups ?? CurrentTokenGroupSids)());

    /// <summary>
    /// The SIDs of the local Administrators group's members, read by the service (LocalSystem) through the local
    /// group API — the service's own answer, not the tray's word. Nil when the group cannot be read.
    /// </summary>
    public static IReadOnlySet<string>? LocalMemberSids() => ReadLocalMemberSids();

    /// <summary>True when the service's own read of the local Administrators group names this account.</summary>
    public static bool LocalGroupContains(string? accountSid, Func<IReadOnlySet<string>?>? readers = null) =>
        accountSid is not null && (readers ?? LocalMemberSids)() is { } members && members.Contains(accountSid);

    private static IReadOnlySet<string>? ReadLocalMemberSids()
    {
        if (!OperatingSystem.IsWindows()) return null;
        var members = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        IntPtr buffer = IntPtr.Zero;
        try
        {
            var result = NetLocalGroupGetMembers(null, "Administrators", 0, out buffer, -1, out var entriesRead, out _, IntPtr.Zero);
            if (result != 0 || buffer == IntPtr.Zero) return null;
            var size = Marshal.SizeOf<LocalGroupMembersInfo0>();
            for (var i = 0; i < entriesRead; i++)
            {
                var entry = Marshal.PtrToStructure<LocalGroupMembersInfo0>(buffer + i * size);
                if (entry.Sid != IntPtr.Zero) members.Add(SidString(entry.Sid));
            }
            return members;
        }
        catch (Exception ex) when (ex is System.ComponentModel.Win32Exception or ArgumentException or SEHException)
        {
            return null;
        }
        finally
        {
            if (buffer != IntPtr.Zero) NetApiBufferFree(buffer);
        }
    }

    /// <summary>A binary SID is 8 bytes plus four per sub-authority; the second byte holds the count.</summary>
    internal static string SidString(IntPtr sidPointer)
    {
        var count = Marshal.ReadByte(sidPointer, 1);
        var bytes = new byte[8 + 4 * count];
        Marshal.Copy(sidPointer, bytes, 0, bytes.Length);
        return new SecurityIdentifier(bytes, 0).Value;
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct LocalGroupMembersInfo0
    {
        public IntPtr Sid;
    }

    [DllImport("netapi32.dll", CharSet = CharSet.Unicode)]
    private static extern int NetLocalGroupGetMembers(string? servername, string localgroupname, int level,
        out IntPtr bufptr, int prefmaxlen, out int entriesread, out int totalentries, IntPtr resumehandle);

    [DllImport("netapi32.dll")]
    private static extern int NetApiBufferFree(IntPtr buffer);
}
