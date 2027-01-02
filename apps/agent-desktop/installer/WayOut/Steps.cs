#nullable enable
using System;
using System.Diagnostics;
using System.Threading;
using Microsoft.Win32;
using WixToolset.Dtf.WindowsInstaller;

namespace OSRA.WayOut
{
    /// <summary>
    /// #624: Windows Installer runs these as SYSTEM, only when OSRA is removed and not when an update replaces it. They have no
    /// window and take no words from outside, also not the folder: whoever starts a removal can name another one. None of them ever stops a removal.
    /// </summary>
    public static class Steps
    {
        private const string OurKey = @"SOFTWARE\OSRA";

        /// <summary>Before anything is stopped. The parent PIN before a removal (#1133) will ask here.</summary>
        [CustomAction]
        public static ActionResult CheckService(Session session)
        {
            try
            {
                var folder = WindowsServiceEntry.InstalledFolder(session["ProductCode"]);
                if (folder == null)
                {
                    Say(session, "Windows Installer doesn't say where OSRA is installed, so the service was not asked.");
                    return ActionResult.Success;
                }
                var clock = Stopwatch.StartNew();
                using (var service = new WindowsServiceEntry("OSRA Service", ours => Say(session, ours)))
                {
                    var answer = ServiceCheck.Ask(folder.TrimEnd('\\'), service, () => clock.Elapsed, Thread.Sleep, line => Say(session, line));
                    Say(session, "Can the service run: " + answer);
                }
            }
            catch (Exception ex)
            {
                Say(session, "The service could not be asked: " + ex.Message);
            }
            return ActionResult.Success;
        }

        /// <summary>Early, so that the computer has its internet also when a later step fails.</summary>
        [CustomAction]
        public static ActionResult GiveInternetBack(Session session)
        {
            try
            {
                Say(session, OurFirewallRules.Remove(line => Say(session, line)) + " rules of OSRA taken out of Windows' firewall.");
            }
            catch (Exception ex)
            {
                Say(session, "The rules in Windows' firewall could not be taken away: " + ex.Message);
            }
            WithMachine(session, machine => OurRecord.KeepCopy(machine, line => Say(session, line)));
            return ActionResult.Success;
        }

        /// <summary>Between the stop of the service and its clean-up, which works from the record.</summary>
        [CustomAction]
        public static ActionResult PutRecordBack(Session session)
        {
            WithMachine(session, machine => OurRecord.PutBack(machine, line => Say(session, line)));
            return ActionResult.Success;
        }

        private static void WithMachine(Session session, Action<RegistryKey> work)
        {
            try
            {
                using (var machine = RegistryKey.OpenBaseKey(RegistryHive.LocalMachine, RegistryView.Registry64)) work(machine);
            }
            catch (Exception ex)
            {
                Say(session, "The record of the DNS lists: " + ex.Message);
            }
        }

        /// <summary>
        /// After the service has stopped and after its own clean-up, which can't run when its file is damaged. A service that was
        /// still running at the earlier step can have set its rules again, so they are looked for once more.
        /// </summary>
        [CustomAction]
        public static ActionResult SayWhatStays(Session session)
        {
            try
            {
                Say(session, OurFirewallRules.Remove(line => Say(session, line)) + " rules of OSRA were there again.");
            }
            catch (Exception ex)
            {
                Say(session, "The rules in Windows' firewall could not be taken away: " + ex.Message);
            }
            try
            {
                Say(session, OurDnsLists.Remove(line => Say(session, line)) + " DNS lists of OSRA replaced by the earlier ones.");
            }
            catch (Exception ex)
            {
                Say(session, "The DNS lists could not be looked at: " + ex.Message);
            }
            try
            {
                using (var machine = RegistryKey.OpenBaseKey(RegistryHive.LocalMachine, RegistryView.Registry64))
                using (var key = machine.OpenSubKey(OurKey, true))
                {
                    if (key == null) return ActionResult.Success;
                    OurRecord.DropCopy(machine);
                    OurRecord.DropLast(machine);
                    OurRecord.DropCount(machine);
                    key.DeleteSubKey("Removal", false);
                    key.DeleteSubKey("ThisStart", false); // the service makes a new one at its next start
                    using (var filter = key.OpenSubKey("WebFilter"))
                        if (filter != null)
                        {
                            Say(session, "The clean-up of the OSRA service did not run. Some settings stay: the browsers stay without encrypted DNS. "
                                + "That blocks no website.");
                            return ActionResult.Success;
                        }
                    if (key.SubKeyCount > 0 || key.ValueCount > 0) return ActionResult.Success;
                }
                using (var machine = RegistryKey.OpenBaseKey(RegistryHive.LocalMachine, RegistryView.Registry64)) machine.DeleteSubKey(OurKey, false);
            }
            catch (Exception ex)
            {
                Say(session, "It could not be looked up what stays: " + ex.Message);
            }
            return ActionResult.Success;
        }

        private static void Say(Session session, string line) => session.Log("OSRA: " + line);
    }
}
