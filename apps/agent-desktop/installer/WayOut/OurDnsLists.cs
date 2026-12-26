#nullable enable
using System;
using System.Linq;
using System.Net;
using System.Net.Sockets;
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
        private static readonly string[] Public4 = { "1.1.1.1", "8.8.8.8" };
        private static readonly string[] Public6 = { "2606:4700:4700::1111", "2001:4860:4860::8888" };

        /// <summary>
        /// The list to write, or null when this one stays. An empty one means "automatic".
        /// With our own record it is the list from before OSRA. Without one only this computer's address goes, and the others keep
        /// their order; but where a DNS program answers on this computer, the address belongs to that program.
        /// </summary>
        internal static string? Instead(string? current, string? saved, bool v6, Func<bool> somebodyAnswers, Action<string> log)
        {
            var list = Split(current);
            var here = v6 ? "::1" : "127.0.0.1";
            if (!list.Contains(here)) return null;
            if (saved != null && IsOurs(current, v6)) return saved;
            if (saved == null && somebodyAnswers())
            {
                log("A DNS list names this computer, OSRA has no record of it, and a DNS program runs here. It stays.");
                return null;
            }
            if (saved == null) log("A DNS list names this computer without a record of OSRA. Nobody answers there, so the address is taken out.");
            return string.Join(",", list.Where(server => server != here));
        }

        private static string[] Split(string? servers) => (servers ?? "").Split(new[] { ' ', ',', ';' }, StringSplitOptions.RemoveEmptyEntries);

        /// <summary>Ours starts at the local resolver and ends with the two public servers.</summary>
        internal static bool IsOurs(string? servers, bool v6)
        {
            var list = Split(servers);
            return list.Length >= 3 && list[0] == (v6 ? "::1" : "127.0.0.1") && (v6 ? Public6 : Public4).All(list.Contains);
        }

        /// <summary>One by one, so that one that can't be changed doesn't keep the others. Says how many there were.</summary>
        public static int Remove(Action<string> log)
        {
            var gone = 0;
            using (var machine = RegistryKey.OpenBaseKey(RegistryHive.LocalMachine, RegistryView.Registry64))
            using (var journal = OurRecord.Open(machine, OurRecord.Lists, true, log))
                foreach (var v6 in new[] { false, true })
                {
                    // Asked once and only when it matters. Our service has stopped, so it would be somebody else.
                    var answers = new Lazy<bool>(() => SomebodyAnswers(v6 ? IPAddress.IPv6Loopback : IPAddress.Loopback));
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
                                        if (connection == null) continue;
                                        var name = id + "|" + (v6 ? "6" : "4") + (profile ? "p" : "");
                                        var current = connection.GetValue(value) as string;
                                        var instead = Instead(current, journal?.GetValue(name) as string, v6, () => answers.Value, log);
                                        if (instead == null) continue;
                                        var error = Set(id, v6, profile, instead);
                                        if (connection.GetValue(value) as string == current)
                                        {
                                            // A connection that isn't there now: Windows reads this when it comes back.
                                            log("Windows did not take a DNS list back (error " + error + "). It is written into its settings.");
                                            connection.SetValue(value, instead);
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

        /// <summary>
        /// Whether a DNS program answers there. A program that only has the port doesn't count: Windows' own connection sharing
        /// can have it for all addresses and says nothing here.
        /// </summary>
        internal static bool SomebodyAnswers(IPAddress here, int port = 53)
        {
            // One question for the servers of the root: it has a number, asks for recursion and holds one name of no letters.
            var question = new byte[] { 0x4F, 0x53, 1, 0, 0, 1, 0, 0, 0, 0, 0, 0, 0, 0, 2, 0, 1 };
            for (var attempt = 0; attempt < 2; attempt++)
            {
                try
                {
                    using (var socket = new Socket(here.AddressFamily, SocketType.Dgram, ProtocolType.Udp) { ReceiveTimeout = 1000 })
                    {
                        socket.Connect(here, port);
                        socket.Send(question);
                        var answer = new byte[4096];
                        if (socket.Receive(answer) >= 12 && answer[0] == question[0] && answer[1] == question[1] && (answer[2] & 0x80) != 0) return true;
                    }
                }
                catch (SocketException)
                {
                    // nobody there, or no answer in a second
                }
            }
            return false;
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
