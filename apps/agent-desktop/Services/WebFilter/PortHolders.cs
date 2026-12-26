using System.Diagnostics;
using System.Runtime.InteropServices;

namespace FamilyShield.Agent.Services;

/// <summary>Which programs on this computer listen on a port. For the service's own log, never for the parent's message.</summary>
internal static class PortHolders
{
    private const int V4 = 2, V6 = 23, UdpOwners = 1, TcpListeners = 3;

    /// <summary>For example "dns (1234)"; "unknown" when nobody is found. Never throws.</summary>
    public static string Names(int port)
    {
        try
        {
            var owners = Read(GetExtendedUdpTable, V4, UdpOwners, port, row: 12, portAt: 4, pidAt: 8)
                .Concat(Read(GetExtendedUdpTable, V6, UdpOwners, port, row: 28, portAt: 20, pidAt: 24))
                .Concat(Read(GetExtendedTcpTable, V4, TcpListeners, port, row: 24, portAt: 8, pidAt: 20))
                .Concat(Read(GetExtendedTcpTable, V6, TcpListeners, port, row: 56, portAt: 20, pidAt: 52));
            var names = owners.Distinct().Select(pid => $"{Name(pid)} ({pid})").ToArray();
            return names.Length == 0 ? "unknown" : string.Join(", ", names);
        }
        catch (Exception)
        {
            return "unknown";
        }
    }

    private static string Name(int pid)
    {
        try
        {
            using var process = Process.GetProcessById(pid);
            return process.ProcessName;
        }
        catch (Exception)
        {
            return "ended";
        }
    }

    private delegate uint Table(IntPtr table, ref int size, bool sorted, int family, int kind, int reserved);

    /// <summary>The rows of iprtrmib.h, tcpmib.h and udpmib.h: a count, then rows of a fixed size.</summary>
    private static List<int> Read(Table read, int family, int kind, int port, int row, int portAt, int pidAt)
    {
        var found = new List<int>();
        var size = 0;
        _ = read(IntPtr.Zero, ref size, false, family, kind, 0);
        size += 100 * row; // the table can grow between the two calls
        var memory = Marshal.AllocHGlobal(size);
        try
        {
            if (read(memory, ref size, false, family, kind, 0) != 0) return found;
            var count = Marshal.ReadInt32(memory);
            for (var i = 0; i < count; i++)
            {
                var at = 4 + i * row;
                var there = Marshal.ReadByte(memory, at + portAt) << 8 | Marshal.ReadByte(memory, at + portAt + 1);
                if (there == port) found.Add(Marshal.ReadInt32(memory, at + pidAt));
            }
            return found;
        }
        finally
        {
            Marshal.FreeHGlobal(memory);
        }
    }

    [DllImport("iphlpapi.dll")]
    private static extern uint GetExtendedUdpTable(IntPtr table, ref int size, bool sorted, int family, int kind, int reserved);

    [DllImport("iphlpapi.dll")]
    private static extern uint GetExtendedTcpTable(IntPtr table, ref int size, bool sorted, int family, int kind, int reserved);
}
