#nullable enable
using System;
using System.ComponentModel;
using System.Runtime.InteropServices;

namespace OSRA.WayOut
{
    /// <summary>
    /// The rules that OSRA can leave in Windows' firewall. Each has a fixed number, and only these numbers are taken away. They
    /// are the ones of Services/WebFilter/DnsFirewall.cs; a unit test compares the two.
    /// </summary>
    internal static class OurFirewallRules
    {
        internal const string Mark = "6f1c7b52-0f5e-4b7f-9d0e-5a4f3c0a";
        internal static readonly string[] Rules = { "6243", "6244", "6252", "6253", "6254", "6255", "6256", "6257", "6258", "6259" };
        internal const string SubLayer = "6251";
        internal const string Provider = "6250";

        private const uint NotFound = 0x80320003, ProviderNotFound = 0x80320005, SubLayerNotFound = 0x80320007;

        /// <summary>One by one, so that one that can't be deleted doesn't keep the others. Says how many there were.</summary>
        public static int Remove(Action<string> log)
        {
            var error = FwpmEngineOpen0(null, uint.MaxValue, IntPtr.Zero, IntPtr.Zero, out var engine);
            if (error != 0) throw new Win32Exception(unchecked((int)error), $"Windows' firewall can't be opened (0x{error:x8})");
            try
            {
                var gone = 0;
                foreach (var rule in Rules)
                {
                    var key = new Guid(Mark + rule);
                    if (Done(FwpmFilterDeleteByKey0(engine, ref key), "rule " + rule)) gone++;
                }
                var layer = new Guid(Mark + SubLayer);
                Done(FwpmSubLayerDeleteByKey0(engine, ref layer), "group");
                var provider = new Guid(Mark + Provider);
                Done(FwpmProviderDeleteByKey0(engine, ref provider), "owner");
                return gone;
            }
            finally
            {
                FwpmEngineClose0(engine);
            }

            bool Done(uint result, string what)
            {
                if (result != 0 && result != NotFound && result != SubLayerNotFound && result != ProviderNotFound)
                    log($"Windows did not take the {what} away (0x{result:x8}).");
                return result == 0;
            }
        }

        [DllImport("fwpuclnt.dll", CharSet = CharSet.Unicode)]
        private static extern uint FwpmEngineOpen0(string? server, uint authentication, IntPtr identity, IntPtr session, out IntPtr engine);
        [DllImport("fwpuclnt.dll")] private static extern uint FwpmEngineClose0(IntPtr engine);
        [DllImport("fwpuclnt.dll")] private static extern uint FwpmFilterDeleteByKey0(IntPtr engine, ref Guid key);
        [DllImport("fwpuclnt.dll")] private static extern uint FwpmSubLayerDeleteByKey0(IntPtr engine, ref Guid key);
        [DllImport("fwpuclnt.dll")] private static extern uint FwpmProviderDeleteByKey0(IntPtr engine, ref Guid key);
    }
}
