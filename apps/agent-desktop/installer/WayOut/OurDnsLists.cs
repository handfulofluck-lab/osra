#nullable enable
using System;
using System.Linq;
using System.Runtime.InteropServices;
using Microsoft.Win32;

namespace OSRA.WayOut
{
    /// <summary>
    /// DNS lists that still start with this computer after the service crashed and can't clean up any more. Windows would go on
    /// to the next server in them, but they aren't the family's. The service does the same in Services/WebFilter/AdapterDns.cs.
    /// </summary>
    internal static class OurDnsLists
    {
        internal const string Journal = @"SOFTWARE\OSRA\WebFilter\Dns";
        private static readonly string[] Public4 = { "1.1.1.1", "8.8.8.8" };
        private static readonly string[] Public6 = { "2606:4700:4700::1111", "2001:4860:4860::8888" };

        /// <summary>Ours starts at the local resolver and ends with the two public servers. Any other list stays as it is.</summary>
        internal static bool IsOurs(string? servers, bool v6)
        {
            var list = (servers ?? "").Split(new[] { ' ', ',', ';' }, StringSplitOptions.RemoveEmptyEntries);
            return list.Length >= 3 && list[0] == (v6 ? "::1" : "127.0.0.1") && (v6 ? Public6 : Public4).All(list.Contains);
        }

        /// <summary>One by one, so that one that can't be changed doesn't keep the others. Says how many there were.</summary>
        public static int Remove(Action<string> log)
        {
            var gone = 0;
            using (var machine = RegistryKey.OpenBaseKey(RegistryHive.LocalMachine, RegistryView.Registry64))
            using (var journal = machine.OpenSubKey(Journal, true))
                foreach (var v6 in new[] { false, true })
                {
                    var place = @"SYSTEM\CurrentControlSet\Services\" + (v6 ? "Tcpip6" : "Tcpip") + @"\Parameters\Interfaces";
                    using (var all = machine.OpenSubKey(place))
                        foreach (var id in all?.GetSubKeyNames() ?? new string[0])
                            foreach (var profile in new[] { false, true })
                            {
                                try
                                {
                                    var value = profile ? "ProfileNameServer" : "NameServer";
                                    using (var connection = machine.OpenSubKey(place + "\\" + id, true))
                                    {
                                        if (connection == null || !IsOurs(connection.GetValue(value) as string, v6)) continue;
                                        // What was there before OSRA. Nothing means that the network says it.
                                        var name = id + "|" + (v6 ? "6" : "4") + (profile ? "p" : "");
                                        var earlier = journal?.GetValue(name) as string ?? "";
                                        var error = Set(id, v6, profile, earlier);
                                        if (IsOurs(connection.GetValue(value) as string, v6))
                                        {
                                            // A connection that isn't there now: Windows reads this when it comes back.
                                            log("Windows did not take a DNS list back (error " + error + "). It is written into its settings.");
                                            connection.SetValue(value, earlier);
                                        }
                                        journal?.DeleteValue(name, false);
                                        gone++;
                                    }
                                }
                                catch (Exception ex)
                                {
                                    log("A DNS list could not be put back: " + ex.Message);
                                }
                            }
                }
            if (gone > 0) DnsFlushResolverCache();
            return gone;
        }

        private static uint Set(string id, bool v6, bool profile, string servers)
        {
            if (!Guid.TryParse(id, out var adapter)) return uint.MaxValue;
            var settings = new DnsInterfaceSettings
            {
                Version = 1,
                Flags = (profile ? 0x200UL : 0x2UL) | (v6 ? 0x1UL : 0UL),
                NameServer = profile ? null : servers,
                ProfileNameServer = profile ? servers : null,
            };
            return SetInterfaceDnsSettings(adapter, ref settings);
        }

        [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
        private struct DnsInterfaceSettings
        {
            public uint Version;
            public ulong Flags;
            [MarshalAs(UnmanagedType.LPWStr)] public string? Domain;
            [MarshalAs(UnmanagedType.LPWStr)] public string? NameServer;
            [MarshalAs(UnmanagedType.LPWStr)] public string? SearchList;
            public uint RegistrationEnabled;
            public uint RegisterAdapterName;
            public uint EnableLlmnr;
            public uint QueryAdapterName;
            [MarshalAs(UnmanagedType.LPWStr)] public string? ProfileNameServer;
        }

        [DllImport("iphlpapi.dll")] private static extern uint SetInterfaceDnsSettings(Guid adapter, ref DnsInterfaceSettings settings);
        [DllImport("dnsapi.dll")] private static extern bool DnsFlushResolverCache();
    }
}
