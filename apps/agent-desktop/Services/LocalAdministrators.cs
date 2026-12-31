using System.ComponentModel;
using System.Runtime.InteropServices;
using System.Security.Principal;

namespace FamilyShield.Agent.Services;

/// <summary>
/// Whether an account may change this computer, asked from Windows' own list at that moment. The rights of a sign-in say less:
/// an administrator signs in with reduced ones. A group inside the group is not looked into, so such an account counts as a
/// standard one.
/// </summary>
internal static class LocalAdministrators
{
    public static bool Contains(string userSid) => Lists(Members(), userSid);

    /// <summary>Only an entry for the account itself counts, never one for a group or a role that it has.</summary>
    internal static bool Lists(IEnumerable<SecurityIdentifier> members, string userSid) =>
        members.Contains(new SecurityIdentifier(userSid));

    private static List<SecurityIdentifier> Members()
    {
        // Its name depends on the language of Windows.
        var name = new SecurityIdentifier(WellKnownSidType.BuiltinAdministratorsSid, null).Translate(typeof(NTAccount)).Value;
        var status = NetLocalGroupGetMembers(null, name[(name.LastIndexOf('\\') + 1)..], 0, out var members, -1, out var count, out _, IntPtr.Zero);
        try
        {
            if (status != 0) throw new Win32Exception(status);
            var list = new List<SecurityIdentifier>();
            for (var i = 0; i < count; i++) list.Add(new SecurityIdentifier(Marshal.ReadIntPtr(members, i * IntPtr.Size)));
            return list;
        }
        finally
        {
            if (members != IntPtr.Zero) _ = NetApiBufferFree(members);
        }
    }

    [DllImport("netapi32.dll", CharSet = CharSet.Unicode)]
    private static extern int NetLocalGroupGetMembers(string? server, string group, int level, out IntPtr members, int preferredLength,
        out int read, out int total, IntPtr resume);

    [DllImport("netapi32.dll")]
    private static extern int NetApiBufferFree(IntPtr buffer);
}
