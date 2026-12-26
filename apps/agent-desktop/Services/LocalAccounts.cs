using System.ComponentModel;
using System.Runtime.InteropServices;
using System.Security.Principal;
using System.Text;

namespace FamilyShield.Agent.Services;

/// <summary>One local Windows account a parent can choose for a child (osra-security#241).</summary>
public sealed record LocalAccountOption(string Sid, string DisplayName, bool IsAdministrator);

/// <summary>One local account as Windows lists it; replaced in tests.</summary>
public sealed record LocalUserRecord(string Name, string? FullName, bool Enabled, string? Sid);

/// <summary>Reads the local user accounts and each account's administrator state; replaced in tests.</summary>
public interface ILocalAccountDirectory
{
    /// <summary>The local user accounts, or nil when Windows cannot list them.</summary>
    IReadOnlyList<LocalUserRecord>? Users();

    /// <summary>Whether the account with this SID is an administrator, standard, or Unknown.</summary>
    AccountAdministratorState AdministratorState(string sid);
}

/// <summary>
/// The accounts offered on the child-account page (osra-security#241): local, enabled accounts that are not
/// Windows' own built-in accounts (RIDs 500, 501, 503 and 504). A parent chooses from this list; built-in and
/// disabled accounts are left out. The display name is the account's full name when it has one, else its account
/// name; administrator state is read by SID from the local Administrators group, never by account name.
/// </summary>
public static class LocalAccounts
{
    private static readonly HashSet<int> BuiltInRids = [500, 501, 503, 504];

    /// <summary>The choosable accounts in display order, or nil when the list cannot be read.</summary>
    public static IReadOnlyList<LocalAccountOption>? Candidates(ILocalAccountDirectory? directory = null)
    {
        directory ??= new WindowsLocalAccountDirectory();
        IReadOnlyList<LocalUserRecord>? users;
        try
        {
            users = directory.Users();
        }
        catch (Exception ex) when (ex is Win32Exception or SystemException)
        {
            return null;
        }
        if (users is null) return null;
        var options = new List<LocalAccountOption>();
        var seen = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        foreach (var user in users)
        {
            if (!user.Enabled || string.IsNullOrWhiteSpace(user.Sid) || !seen.Add(user.Sid)) continue;
            if (IsBuiltIn(user.Sid)) continue;
            var display = string.IsNullOrWhiteSpace(user.FullName) ? user.Name : user.FullName;
            if (string.IsNullOrWhiteSpace(display)) continue;
            var administrator = directory.AdministratorState(user.Sid) == AccountAdministratorState.Administrator;
            options.Add(new LocalAccountOption(user.Sid, display.Trim(), administrator));
        }
        return options
            .OrderBy(option => option.DisplayName, StringComparer.CurrentCultureIgnoreCase)
            .ThenBy(option => option.Sid, StringComparer.Ordinal)
            .ToList();
    }

    /// <summary>True for one of Windows' own built-in accounts by its relative identifier (500/501/503/504).</summary>
    public static bool IsBuiltIn(string sid)
    {
        var dash = sid.LastIndexOf('-');
        return dash > 0 && int.TryParse(sid[(dash + 1)..], out var rid) && BuiltInRids.Contains(rid);
    }

    private sealed class WindowsLocalAccountDirectory : ILocalAccountDirectory
    {
        private const int FilterNormalAccount = 0x2;
        private const uint AccountDisable = 0x2;
        private const int ErrorMoreData = 234;
        private const int SidTypeUser = 1;

        public IReadOnlyList<LocalUserRecord>? Users()
        {
            if (!OperatingSystem.IsWindows()) return null;
            var users = new List<LocalUserRecord>();
            IntPtr buffer = IntPtr.Zero;
            var resume = 0;
            try
            {
                while (true)
                {
                    var result = NetUserEnum(null, 2, FilterNormalAccount, out buffer, -1, out var read, out _, ref resume);
                    if (result != 0 && result != ErrorMoreData) return null;
                    var size = Marshal.SizeOf<UserInfo2>();
                    for (var i = 0; i < read; i++)
                    {
                        var info = Marshal.PtrToStructure<UserInfo2>(buffer + i * size);
                        if (string.IsNullOrEmpty(info.Name)) continue;
                        var enabled = (info.Flags & AccountDisable) == 0;
                        users.Add(new LocalUserRecord(info.Name!, info.FullName, enabled, TryLocalSid(info.Name!)));
                    }
                    if (buffer != IntPtr.Zero)
                    {
                        NetApiBufferFree(buffer);
                        buffer = IntPtr.Zero;
                    }
                    if (result != ErrorMoreData) break;
                }
                return users;
            }
            catch (Exception ex) when (ex is Win32Exception or ArgumentException or SEHException)
            {
                return null;
            }
            finally
            {
                if (buffer != IntPtr.Zero) NetApiBufferFree(buffer);
            }
        }

        public AccountAdministratorState AdministratorState(string sid) => AdministratorsGroup.LocalState(sid);

        /// <summary>The SID of a local account name, or nil when the name is not a local user account.</summary>
        private static string? TryLocalSid(string name)
        {
            var binary = new byte[68];
            var capacity = (uint)binary.Length;
            var domain = new StringBuilder(256);
            var domainLength = (uint)domain.Capacity;
            if (!LookupAccountName(null, name, binary, ref capacity, domain, ref domainLength, out var type)) return null;
            if (type != SidTypeUser || !string.Equals(domain.ToString(), Environment.MachineName, StringComparison.OrdinalIgnoreCase))
                return null;
            return new SecurityIdentifier(binary, 0).Value;
        }
    }

    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    private struct UserInfo2
    {
        [MarshalAs(UnmanagedType.LPWStr)] public string? Name;
        [MarshalAs(UnmanagedType.LPWStr)] public string? Password;
        public uint PasswordAge;
        public uint Priv;
        [MarshalAs(UnmanagedType.LPWStr)] public string? HomeDir;
        [MarshalAs(UnmanagedType.LPWStr)] public string? Comment;
        public uint Flags;
        [MarshalAs(UnmanagedType.LPWStr)] public string? ScriptPath;
        public uint AuthFlags;
        [MarshalAs(UnmanagedType.LPWStr)] public string? FullName;
        [MarshalAs(UnmanagedType.LPWStr)] public string? UserComment;
        [MarshalAs(UnmanagedType.LPWStr)] public string? Parameters;
        [MarshalAs(UnmanagedType.LPWStr)] public string? Workstations;
        public uint LastLogon;
        public uint LastLogoff;
        public uint AccountExpires;
        public uint MaxStorage;
        public uint UnitsPerWeek;
        public IntPtr LogonHours;
        public uint BadPasswordCount;
        public uint LogonCount;
        [MarshalAs(UnmanagedType.LPWStr)] public string? LogonServer;
        public uint CountryCode;
    }

    [DllImport("netapi32.dll", CharSet = CharSet.Unicode)]
    private static extern int NetUserEnum(string? servername, int level, int filter, out IntPtr bufptr, int prefmaxlen,
        out int entriesread, out int totalentries, ref int resumeHandle);

    [DllImport("netapi32.dll")]
    private static extern int NetApiBufferFree(IntPtr buffer);

    [DllImport("advapi32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    private static extern bool LookupAccountName(string? systemName, string accountName, byte[] sid, ref uint sidLength,
        StringBuilder referencedDomainName, ref uint referencedDomainLength, out int sidType);
}
