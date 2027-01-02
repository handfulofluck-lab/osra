#nullable enable
using System;
using System.Linq;
using System.Security.AccessControl;
using System.Security.Principal;
using Microsoft.Win32;

namespace OSRA.WayOut
{
    /// <summary>
    /// The service's record of the DNS lists from before OSRA, and of the lists after its last stop. Windows can bring our list
    /// back when the service no longer looks. So the removal copies the record before it stops the service, and hands the copy to
    /// the service's own clean-up. A list that the family typed in is then never lost.
    /// </summary>
    internal static class OurRecord
    {
        internal const string Root = @"SOFTWARE\OSRA\WebFilter";
        internal const string Lists = Root + @"\Dns";
        internal const string Last = Root + @"\LastDns";
        internal const string UpdateStarts = "UpdateStarts";
        internal const string Copy = @"SOFTWARE\OSRA\RemovalDns";
        internal const string Rights = "D:P(A;CI;KA;;;SY)(A;CI;KA;;;BA)";

        public static void KeepCopy(RegistryKey machine, Action<string> log)
        {
            DropCopy(machine);
            // The one from before OSRA goes last, because it counts more.
            foreach (var place in new[] { Last, Lists })
                using (var record = Open(machine, place, false, log))
                {
                    if (record == null || record.ValueCount == 0) continue;
                    using (var copy = Create(machine, Copy))
                        foreach (var name in record.GetValueNames())
                            if (record.GetValue(name) is string list) copy.SetValue(name, list);
                }
        }

        /// <summary>Only what the record no longer has. What it has is newer.</summary>
        public static void PutBack(RegistryKey machine, Action<string> log)
        {
            using (var copy = Open(machine, Copy, false, log))
            {
                if (copy == null) return;
                Create(machine, Root).Dispose();
                using (var record = Create(machine, Lists))
                    foreach (var name in copy.GetValueNames())
                        if (record.GetValue(name) == null && copy.GetValue(name) is string list) record.SetValue(name, list);
            }
        }

        public static void DropCopy(RegistryKey machine) => machine.DeleteSubKeyTree(Copy, false);

        /// <summary>The very last: nobody comes after the removal who could need it.</summary>
        public static void DropLast(RegistryKey machine) => machine.DeleteSubKeyTree(Last, false);

        /// <summary>How often a service has started after an update. When nothing else is left beside it, the key goes too.</summary>
        public static void DropCount(RegistryKey machine)
        {
            using (var key = machine.OpenSubKey(Root, true))
            {
                if (key == null) return;
                key.DeleteValue(UpdateStarts, false);
                if (key.SubKeyCount > 0 || key.ValueCount > 0) return;
            }
            machine.DeleteSubKey(Root, false);
        }

        /// <summary>Null when it isn't there, or when an ordinary account could read or write it: then it counts as not there.</summary>
        internal static RegistryKey? Open(RegistryKey machine, string path, bool write, Action<string> log)
        {
            var key = machine.OpenSubKey(path, write);
            if (key == null) return null;
            if (OnlyForAdministrators(key.GetAccessControl(AccessControlSections.Access | AccessControlSections.Owner)
                    .GetSecurityDescriptorSddlForm(AccessControlSections.Access | AccessControlSections.Owner))) return key;
            log("Others than the system and the administrators have rights on " + path + ". It counts as not there.");
            key.Dispose();
            return null;
        }

        internal static bool OnlyForAdministrators(string sddl)
        {
            var rights = new RawSecurityDescriptor(sddl);
            return rights.Owner != null && Trusted(rights.Owner)
                && rights.DiscretionaryAcl != null // without a list everybody may do everything
                && rights.DiscretionaryAcl.Cast<GenericAce>().All(ace =>
                    ace is QualifiedAce one && (one.AceQualifier == AceQualifier.AccessDenied || one.AceQualifier == AceQualifier.AccessAllowed && Trusted(one.SecurityIdentifier)));
        }

        private static bool Trusted(SecurityIdentifier who) =>
            who.IsWellKnown(WellKnownSidType.LocalSystemSid) || who.IsWellKnown(WellKnownSidType.BuiltinAdministratorsSid);

        private static RegistryKey Create(RegistryKey machine, string path)
        {
            var security = new RegistrySecurity();
            security.SetSecurityDescriptorSddlForm(Rights, AccessControlSections.Access);
            return machine.CreateSubKey(path, RegistryKeyPermissionCheck.ReadWriteSubTree, security)
                ?? throw new InvalidOperationException("Windows did not make " + path);
        }
    }
}
