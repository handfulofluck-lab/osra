using System.Runtime.InteropServices;
using System.Security.Principal;
using System.Text;

namespace FamilyShield.Agent.Services;

/// <summary>What the service knows about one Windows account's administrator state (osra-security#241).</summary>
public enum AccountAdministratorState
{
    /// <summary>Not known: no account named, the account no longer exists, or the local group could not be read.</summary>
    Unknown,
    Standard,
    Administrator,
}

/// <summary>How the service reads the local Administrators group; replaced in tests.</summary>
public interface ILocalAccountReader
{
    /// <summary>The localised name of the built-in Administrators group on this Windows installation.</summary>
    string? AdministratorsGroupName();

    /// <summary>The account name for a SID, or nil when no such account exists (deleted) or it cannot be resolved.</summary>
    string? AccountName(string sid);

    /// <summary>The SIDs that are direct members of the named local group; nil when it cannot be read.</summary>
    IReadOnlySet<string>? DirectMemberSids(string administratorsGroupName);

    /// <summary>Local groups the named account belongs to, directly or through another group; nil when it cannot be read.</summary>
    IReadOnlyList<string>? LocalGroupsOf(string accountName);
}

/// <summary>
/// Who is an administrator on this Windows computer (osra-security#241, finding 8056833308).
/// Membership is read from the token's group list (a filtered token still names the group as a deny-only entry),
/// or for a named account from its account name and local groups, never from IsInRole(Administrator). The service's
/// read is tri-state: a failed read or an account that no longer exists is <see cref="AccountAdministratorState.Unknown"/>,
/// never Standard.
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
    /// The service's own answer for one account by SID: Administrator when the account belongs to the local
    /// Administrators group directly or through another group, Standard when it does not, and Unknown when the
    /// account does not exist any more or anything cannot be read.
    /// </summary>
    public static AccountAdministratorState LocalState(string? accountSid, ILocalAccountReader? reader = null)
    {
        if (string.IsNullOrWhiteSpace(accountSid)) return AccountAdministratorState.Unknown;
        if (!IsValidSid(accountSid)) return AccountAdministratorState.Unknown;
        reader ??= new WindowsLocalAccountReader();
        var groupName = reader.AdministratorsGroupName();
        if (string.IsNullOrEmpty(groupName)) return AccountAdministratorState.Unknown;
        var accountName = reader.AccountName(accountSid);
        if (string.IsNullOrEmpty(accountName)) return AccountAdministratorState.Unknown;
        var direct = reader.DirectMemberSids(groupName);
        if (direct is null) return AccountAdministratorState.Unknown;
        if (direct.Contains(accountSid)) return AccountAdministratorState.Administrator;
        var groups = reader.LocalGroupsOf(accountName);
        if (groups is null) return AccountAdministratorState.Unknown;
        return groups.Any(name => string.Equals(name, groupName, StringComparison.OrdinalIgnoreCase))
            ? AccountAdministratorState.Administrator
            : AccountAdministratorState.Standard;
    }

    private static bool IsValidSid(string sid)
    {
        try
        {
            _ = new SecurityIdentifier(sid);
            return true;
        }
        catch (Exception ex) when (ex is ArgumentException or SystemException)
        {
            return false;
        }
    }

    /// <summary>
    /// Maps the NetUserGetLocalGroups answer to local group names (osra-security#241): any error result is nil
    /// ("not known"), also with nothing read. An empty list is only a successful read that found no groups.
    /// Mutant: returning an empty list on a non-zero result makes LocalState read a failed read as Standard.
    /// </summary>
    internal static IReadOnlyList<string>? LocalGroupsResult(int result, IntPtr buffer, int entriesRead)
    {
        if (result != 0) return null;
        if (buffer == IntPtr.Zero) return entriesRead == 0 ? [] : null;
        var names = new List<string>(entriesRead);
        var size = Marshal.SizeOf<LocalGroupUsersInfo0>();
        for (var i = 0; i < entriesRead; i++)
        {
            var entry = Marshal.PtrToStructure<LocalGroupUsersInfo0>(buffer + i * size);
            if (!string.IsNullOrEmpty(entry.Name)) names.Add(entry.Name!);
        }
        return names;
    }

    /// <summary>The real Windows reader: LookupAccountSid, NetLocalGroupGetMembers and NetUserGetLocalGroups (indirect).</summary>
    private sealed class WindowsLocalAccountReader : ILocalAccountReader
    {
        private const int LgIncludeIndirect = 1;

        public string? AdministratorsGroupName()
        {
            if (!OperatingSystem.IsWindows()) return null;
            try
            {
                var binary = new byte[68];
                new SecurityIdentifier(Sid).GetBinaryForm(binary, 0);
                return LookupAccountSidName(binary, out _);
            }
            catch (Exception ex) when (ex is SystemException or ArgumentException)
            {
                return null;
            }
        }

        public string? AccountName(string sid)
        {
            if (!OperatingSystem.IsWindows()) return null;
            try
            {
                var identifier = new SecurityIdentifier(sid);
                var binary = new byte[68];
                identifier.GetBinaryForm(binary, 0);
                var name = LookupAccountSidName(binary, out var domain);
                if (string.IsNullOrEmpty(name)) return null;
                return string.IsNullOrEmpty(domain) ||
                       string.Equals(domain, Environment.MachineName, StringComparison.OrdinalIgnoreCase)
                    ? name
                    : $"{domain}\\{name}";
            }
            catch (Exception ex) when (ex is SystemException or ArgumentException)
            {
                return null;
            }
        }

        public IReadOnlySet<string>? DirectMemberSids(string administratorsGroupName)
        {
            if (!OperatingSystem.IsWindows()) return null;
            var members = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
            IntPtr buffer = IntPtr.Zero;
            try
            {
                var result = NetLocalGroupGetMembers(null, administratorsGroupName, 0, out buffer, -1, out var entriesRead, out _, IntPtr.Zero);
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

        public IReadOnlyList<string>? LocalGroupsOf(string accountName)
        {
            if (!OperatingSystem.IsWindows()) return null;
            IntPtr buffer = IntPtr.Zero;
            try
            {
                var result = NetUserGetLocalGroups(null, accountName, 0, LgIncludeIndirect, out buffer, -1, out var entriesRead, out _);
                return LocalGroupsResult(result, buffer, entriesRead);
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

        private static string? LookupAccountSidName(byte[] sid, out string? domain)
        {
            domain = null;
            var nameLength = 256u;
            var domainLength = 256u;
            var name = new StringBuilder((int)nameLength);
            var domainName = new StringBuilder((int)domainLength);
            if (!LookupAccountSid(null, sid, name, ref nameLength, domainName, ref domainLength, out _)) return null;
            domain = domainName.ToString();
            return name.ToString();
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

    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    private struct LocalGroupUsersInfo0
    {
        [MarshalAs(UnmanagedType.LPWStr)] public string? Name;
    }

    [DllImport("netapi32.dll", CharSet = CharSet.Unicode)]
    private static extern int NetLocalGroupGetMembers(string? servername, string localgroupname, int level,
        out IntPtr bufptr, int prefmaxlen, out int entriesread, out int totalentries, IntPtr resumehandle);

    [DllImport("netapi32.dll", CharSet = CharSet.Unicode)]
    private static extern int NetUserGetLocalGroups(string? servername, string username, int level, int flags,
        out IntPtr bufptr, int prefmaxlen, out int entriesread, out int totalentries);

    [DllImport("netapi32.dll")]
    private static extern int NetApiBufferFree(IntPtr buffer);

    [DllImport("advapi32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    private static extern bool LookupAccountSid(string? systemName, byte[] sid, StringBuilder name, ref uint nameLength,
        StringBuilder referencedDomainName, ref uint referencedDomainLength, out int sidType);
}
