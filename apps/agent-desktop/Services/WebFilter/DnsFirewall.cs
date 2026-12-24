using System.ComponentModel;
using System.Runtime.InteropServices;

namespace FamilyShield.Agent.Services;

/// <summary>Lets only the service reach a DNS server outside this computer; tests use a fake.</summary>
internal interface IFirewallBackend
{
    void Apply();

    /// <summary>True while every rule is still in place.</summary>
    bool IsActive();

    /// <summary>Takes the rules away. Safe from any thread at any time, and never waits for the filter's own lock.</summary>
    void Release();
}

/// <summary>
/// Windows Filtering Platform rules (#624, ADR-0083): ports 53 and 853 are closed for every program, IPv4 and IPv6,
/// except this one and traffic inside the computer.
/// <para>
/// The session is dynamic, so Windows itself deletes the rules when this process ends for any reason. Nothing is
/// written to disk and nothing is left to clean after a crash or a removal.
/// </para>
/// </summary>
internal sealed class WfpFirewall : IFirewallBackend
{
    private static readonly Guid Provider = new("6f1c7b52-0f5e-4b7f-9d0e-5a4f3c0a6241");
    private static readonly Guid SubLayer = new("6f1c7b52-0f5e-4b7f-9d0e-5a4f3c0a6242");
    private static readonly Guid ConnectV4 = new("c38d57d1-05a7-4c33-904f-7fbceee60e82");
    private static readonly Guid ConnectV6 = new("4a72393b-319f-44bc-84c3-ba54dcb3b6b4");
    private static readonly Guid RemotePort = new("c35a604d-d22b-4e1a-91b4-68f674ee674b");
    private static readonly Guid AppId = new("d78e1e87-8644-4ea5-9437-d809ecefc971");
    private static readonly Guid Flags = new("632ce23b-5167-435c-86d7-e903684aa80c");

    private const uint DynamicSession = 0x1;
    private const uint Block = 0x1001;
    private const uint Permit = 0x1002;
    private const uint TypeUInt8 = 1, TypeUInt16 = 2, TypeUInt32 = 3, TypeByteBlob = 12;
    private const uint MatchEqual = 0, MatchAllFlags = 6;
    private const uint IsLoopback = 0x1;

    private readonly List<Guid> _filters = [];
    private IntPtr _engine;

    public void Apply()
    {
        Release();
        var session = new Session { Display = new Display { Name = "OSRA web filter" }, Flags = DynamicSession };
        Check(FwpmEngineOpen0(null, uint.MaxValue, IntPtr.Zero, in session, out var engine), "open");
        var app = IntPtr.Zero;
        try
        {
            Check(FwpmGetAppIdFromFileName0(Environment.ProcessPath!, out app), "app id");
            Check(FwpmTransactionBegin0(engine, 0), "begin");
            var provider = new ProviderEntry { Key = Provider, Display = new Display { Name = "OSRA" } };
            Check(FwpmProviderAdd0(engine, in provider, IntPtr.Zero), "provider");
            var added = new List<Guid>();
            var providerKey = Marshal.AllocHGlobal(16);
            try
            {
                Marshal.StructureToPtr(Provider, providerKey, false);
                var layer = new SubLayerEntry
                {
                    Key = SubLayer, Display = new Display { Name = "OSRA web filter" }, ProviderKey = providerKey, Weight = 0xFFFF,
                };
                Check(FwpmSubLayerAdd0(engine, in layer, IntPtr.Zero), "sublayer");
                foreach (var where in new[] { ConnectV4, ConnectV6 })
                {
                    Add(where, 15, Permit, new Condition { Field = AppId, Match = MatchEqual, Type = TypeByteBlob, Value = (ulong)app });
                    Add(where, 14, Permit, new Condition { Field = Flags, Match = MatchAllFlags, Type = TypeUInt32, Value = IsLoopback });
                    Add(where, 8, Block, new Condition { Field = RemotePort, Match = MatchEqual, Type = TypeUInt16, Value = 53 });
                    Add(where, 8, Block, new Condition { Field = RemotePort, Match = MatchEqual, Type = TypeUInt16, Value = 853 });
                }
            }
            finally
            {
                Marshal.FreeHGlobal(providerKey);
            }
            Check(FwpmTransactionCommit0(engine), "commit");
            lock (_filters)
            {
                _filters.Clear();
                _filters.AddRange(added);
            }
            _engine = engine;

            void Add(Guid where, byte weight, uint action, Condition condition)
            {
                var memory = Marshal.AllocHGlobal(Marshal.SizeOf<Condition>());
                try
                {
                    Marshal.StructureToPtr(condition, memory, false);
                    var filter = new FilterEntry
                    {
                        Key = Guid.NewGuid(),
                        Display = new Display { Name = action == Block ? "OSRA: DNS only through the filter" : "OSRA: allowed DNS" },
                        ProviderKey = providerKey,
                        Layer = where,
                        SubLayer = SubLayer,
                        WeightType = TypeUInt8,
                        Weight = weight,
                        ConditionCount = 1,
                        Conditions = memory,
                        Action = action,
                    };
                    Check(FwpmFilterAdd0(engine, in filter, IntPtr.Zero, out _), "filter");
                    added.Add(filter.Key);
                }
                finally
                {
                    Marshal.FreeHGlobal(memory);
                }
            }
        }
        catch
        {
            FwpmEngineClose0(engine); // also drops an open transaction
            throw;
        }
        finally
        {
            if (app != IntPtr.Zero) FwpmFreeMemory0(ref app);
        }
    }

    public bool IsActive()
    {
        var engine = _engine;
        if (engine == IntPtr.Zero) return false;
        Guid[] filters;
        lock (_filters) filters = [.. _filters];
        foreach (var key in filters)
        {
            if (FwpmFilterGetByKey0(engine, in key, out var found) != 0) return false;
            FwpmFreeMemory0(ref found);
        }
        return filters.Length > 0;
    }

    public void Release()
    {
        var engine = Interlocked.Exchange(ref _engine, IntPtr.Zero);
        if (engine != IntPtr.Zero) FwpmEngineClose0(engine);
    }

    private static void Check(uint error, string step)
    {
        if (error != 0) throw new Win32Exception(unchecked((int)error), $"Windows firewall rule step '{step}' failed with 0x{error:x8}");
    }

    // The 64-bit layouts of fwpmtypes.h. OSRA is built for x64 and ARM64 only.

    [StructLayout(LayoutKind.Sequential)]
    private struct Display
    {
        [MarshalAs(UnmanagedType.LPWStr)] public string? Name;
        [MarshalAs(UnmanagedType.LPWStr)] public string? Description;
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct Blob
    {
        public uint Size;
        public IntPtr Data;
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct Session
    {
        public Guid Key;
        public Display Display;
        public uint Flags;
        public uint TransactionWaitMilliseconds;
        public uint ProcessId;
        public IntPtr Sid;
        [MarshalAs(UnmanagedType.LPWStr)] public string? UserName;
        public int KernelMode;
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct ProviderEntry
    {
        public Guid Key;
        public Display Display;
        public uint Flags;
        public Blob Data;
        [MarshalAs(UnmanagedType.LPWStr)] public string? ServiceName;
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct SubLayerEntry
    {
        public Guid Key;
        public Display Display;
        public uint Flags;
        public IntPtr ProviderKey;
        public Blob Data;
        public ushort Weight;
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct Condition
    {
        public Guid Field;
        public uint Match;
        public uint Padding; // the value that follows is aligned to 8 bytes in C, its type included
        public uint Type;
        public ulong Value;
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct FilterEntry
    {
        public Guid Key;
        public Display Display;
        public uint Flags;
        public IntPtr ProviderKey;
        public Blob Data;
        public Guid Layer;
        public Guid SubLayer;
        public uint WeightType;
        public ulong Weight;
        public uint ConditionCount;
        public IntPtr Conditions;
        public uint Action;
        public Guid ActionKey;
        public ulong Context;
        public ulong ContextHigh;
        public IntPtr Reserved;
        public ulong Id;
        public uint EffectiveWeightType;
        public ulong EffectiveWeight;
    }

    [DllImport("fwpuclnt.dll", CharSet = CharSet.Unicode)]
    private static extern uint FwpmEngineOpen0(string? server, uint authentication, IntPtr identity, in Session session, out IntPtr engine);

    [DllImport("fwpuclnt.dll")]
    private static extern uint FwpmEngineClose0(IntPtr engine);

    [DllImport("fwpuclnt.dll")]
    private static extern uint FwpmTransactionBegin0(IntPtr engine, uint flags);

    [DllImport("fwpuclnt.dll")]
    private static extern uint FwpmTransactionCommit0(IntPtr engine);

    [DllImport("fwpuclnt.dll")]
    private static extern uint FwpmProviderAdd0(IntPtr engine, in ProviderEntry provider, IntPtr security);

    [DllImport("fwpuclnt.dll")]
    private static extern uint FwpmSubLayerAdd0(IntPtr engine, in SubLayerEntry subLayer, IntPtr security);

    [DllImport("fwpuclnt.dll")]
    private static extern uint FwpmFilterAdd0(IntPtr engine, in FilterEntry filter, IntPtr security, out ulong id);

    [DllImport("fwpuclnt.dll")]
    private static extern uint FwpmFilterGetByKey0(IntPtr engine, in Guid key, out IntPtr filter);

    [DllImport("fwpuclnt.dll", CharSet = CharSet.Unicode)]
    private static extern uint FwpmGetAppIdFromFileName0(string file, out IntPtr appId);

    [DllImport("fwpuclnt.dll")]
    private static extern void FwpmFreeMemory0(ref IntPtr memory);
}
