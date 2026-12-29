using System.ComponentModel;
using System.Runtime.InteropServices;
using System.Security.AccessControl;
using System.Security.Principal;

namespace FamilyShield.Agent.Services;

/// <summary>Lets only the service reach a DNS server outside this computer; tests use a fake.</summary>
internal interface IFirewallBackend
{
    void Apply();

    /// <summary>True while every rule is still in place.</summary>
    bool IsActive();

    /// <summary>Keeps port 53 of this computer for the service, also while it is not running. Never throws.</summary>
    void ReservePort();

    /// <summary>Gives the port back to everybody. Never throws.</summary>
    void FreePort();

    /// <summary>Takes the rules away. Safe from any thread at any time, and never waits for the filter's own lock.</summary>
    void Release();

    /// <summary>
    /// The same rules once more, and these stay without the service, also after a restart: for the seconds of an update.
    /// Throws when they are not all there afterwards, and then none of them is.
    /// </summary>
    void Hold();

    /// <summary>Takes the rules of <see cref="Hold"/> away. False when one may still be there. Never throws.</summary>
    bool EndHold();
}

/// <summary>
/// Windows Filtering Platform rules (#624, ADR-0083): ports 53 and 853 are closed for every program, IPv4 and IPv6,
/// except this one in the service's own account, and traffic inside the computer.
/// <para>
/// The session is dynamic, so Windows itself deletes these rules when this process ends for any reason. Nothing is
/// left that could keep the computer from its internet.
/// </para>
/// <para>
/// Two things can stay. The hold (#624) is there only while an update replaces the service: the new or the old service
/// takes it away once its own filter answers, and so does a removal. The reservation of the port is the other. It closes
/// no connection: it says who may listen on port 53 here, and looking a name up never needs that. The end of protection and the uninstaller remove it.
/// </para>
/// </summary>
internal sealed class WfpFirewall(ILogger log, string? program = null) : IFirewallBackend
{
    private static readonly Guid Provider = new("6f1c7b52-0f5e-4b7f-9d0e-5a4f3c0a6241");
    private static readonly Guid SubLayer = new("6f1c7b52-0f5e-4b7f-9d0e-5a4f3c0a6242");
    private static readonly Guid ConnectV4 = new("c38d57d1-05a7-4c33-904f-7fbceee60e82");
    private static readonly Guid ConnectV6 = new("4a72393b-319f-44bc-84c3-ba54dcb3b6b4");
    private static readonly Guid RemotePort = new("c35a604d-d22b-4e1a-91b4-68f674ee674b");
    private static readonly Guid AppId = new("d78e1e87-8644-4ea5-9437-d809ecefc971");
    private static readonly Guid Flags = new("632ce23b-5167-435c-86d7-e903684aa80c");

    private static readonly Guid UserId = new("af043a0a-b34d-4f86-979c-c90371af6e66");
    private static readonly Guid LocalPort = new("0c1ba1af-5765-453f-af22-a8f791ac775b");
    private static readonly Guid ListenV4 = new("1247d66d-0b60-4a15-8d44-7155d0f53a0c");
    private static readonly Guid ListenV6 = new("55a650e1-5f0a-4eca-a653-88f53b26aa8c");
    private static readonly (Guid Key, Guid Layer)[] Reservations =
    [
        (new("6f1c7b52-0f5e-4b7f-9d0e-5a4f3c0a6243"), ListenV4),
        (new("6f1c7b52-0f5e-4b7f-9d0e-5a4f3c0a6244"), ListenV6),
    ];

    /// <summary>Everybody but Windows' own service accounts, services and administrators. A deny means "not matched".</summary>
    private const string OrdinaryAccounts =
        "O:SYG:SYD:(D;;CC;;;SY)(D;;CC;;;LS)(D;;CC;;;NS)(D;;CC;;;SU)(D;;CC;;;BA)(A;;CC;;;WD)";

    private const uint Persistent = 0x1;
    private const uint AlreadyExists = 0x80320009, NotFound = 0x80320003, ProviderNotFound = 0x80320005, SubLayerNotFound = 0x80320007;
    private const uint DynamicSession = 0x1;
    private const uint Block = 0x1001;
    private const uint Permit = 0x1002;
    private const uint TypeUInt8 = 1, TypeUInt16 = 2, TypeUInt32 = 3, TypeByteBlob = 12, TypeSecurity = 14;
    private const uint MatchEqual = 0, MatchAllFlags = 6;
    private const uint IsLoopback = 0x1;

    internal static readonly Guid HoldProvider = new("6f1c7b52-0f5e-4b7f-9d0e-5a4f3c0a6250");
    internal static readonly Guid HoldLayer = new("6f1c7b52-0f5e-4b7f-9d0e-5a4f3c0a6251");
    private static readonly Guid[] HoldRules =
        [.. Enumerable.Range(0x6252, 8).Select(last => new Guid($"6f1c7b52-0f5e-4b7f-9d0e-5a4f3c0a{last:x4}"))];

    /// <summary>Every rule that can outlast the service. The removal knows the same numbers (installer/WayOut).</summary>
    internal static IEnumerable<Guid> LastingRules => Reservations.Select(rule => rule.Key).Concat(HoldRules);

    private readonly List<Guid> _filters = [];
    private IntPtr _engine;

    public void Apply()
    {
        Release();
        var session = new Session { Display = new Display { Name = "OSRA web filter" }, Flags = DynamicSession };
        Check(FwpmEngineOpen0(null, uint.MaxValue, IntPtr.Zero, in session, out var engine), "open");
        try
        {
            using var me = WindowsIdentity.GetCurrent();
            var added = AddRules(engine, Provider, SubLayer, me.User!.Value, 0, null);
            lock (_filters)
            {
                _filters.Clear();
                _filters.AddRange(added);
            }
            _engine = engine;
        }
        catch
        {
            FwpmEngineClose0(engine); // also drops an open transaction
            throw;
        }
    }

    /// <summary>Nobody reaches a DNS server but this program in this one account. All rules come together or not at all.</summary>
    private List<Guid> AddRules(IntPtr engine, Guid providerId, Guid layerId, string account, uint lasting, Guid[]? keys)
    {
        var app = IntPtr.Zero;
        var service = IntPtr.Zero;
        try
        {
            Check(FwpmGetAppIdFromFileName0(program ?? Environment.ProcessPath!, out app), "app id");
            service = Accounts($"O:SYG:SYD:(A;;CC;;;{account})");
            Check(FwpmTransactionBegin0(engine, 0), "begin");
            var provider = new ProviderEntry { Key = providerId, Display = new Display { Name = "OSRA" }, Flags = lasting };
            Check(FwpmProviderAdd0(engine, in provider, IntPtr.Zero), "provider");
            var added = new List<Guid>();
            var providerKey = Marshal.AllocHGlobal(16);
            try
            {
                Marshal.StructureToPtr(providerId, providerKey, false);
                var layer = new SubLayerEntry
                {
                    Key = layerId, Display = new Display { Name = "OSRA web filter" }, Flags = lasting, ProviderKey = providerKey, Weight = 0xFFFF,
                };
                Check(FwpmSubLayerAdd0(engine, in layer, IntPtr.Zero), "sublayer");
                foreach (var where in new[] { ConnectV4, ConnectV6 })
                {
                    Add(where, 15, Permit, new Condition { Field = AppId, Match = MatchEqual, Type = TypeByteBlob, Value = (ulong)app },
                        new Condition { Field = UserId, Match = MatchEqual, Type = TypeSecurity, Value = (ulong)service });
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
            return added;

            void Add(Guid where, byte weight, uint action, params Condition[] conditions)
            {
                var filter = new FilterEntry
                {
                    Key = keys is null ? Guid.NewGuid() : keys[added.Count],
                    Flags = lasting,
                    Display = new Display { Name = action == Block ? "OSRA: DNS only through the filter" : "OSRA: allowed DNS" },
                    ProviderKey = providerKey,
                    Layer = where,
                    SubLayer = layerId,
                    WeightType = TypeUInt8,
                    Weight = weight,
                    Action = action,
                };
                Check(AddFilter(engine, filter, conditions), "filter");
                added.Add(filter.Key);
            }
        }
        finally
        {
            if (app != IntPtr.Zero) FwpmFreeMemory0(ref app);
            Marshal.FreeHGlobal(service);
        }
    }

    private static uint AddFilter(IntPtr engine, FilterEntry filter, params Condition[] conditions)
    {
        var size = Marshal.SizeOf<Condition>();
        var memory = Marshal.AllocHGlobal(size * conditions.Length);
        try
        {
            for (var i = 0; i < conditions.Length; i++) Marshal.StructureToPtr(conditions[i], memory + i * size, false);
            filter.ConditionCount = (uint)conditions.Length;
            filter.Conditions = memory;
            return FwpmFilterAdd0(engine, in filter, IntPtr.Zero, out _);
        }
        finally
        {
            Marshal.FreeHGlobal(memory);
        }
    }

    /// <summary>The accounts a rule is for, as Windows wants them: a blob that points to a security descriptor. The caller frees it.</summary>
    private static IntPtr Accounts(string sddl)
    {
        var descriptor = new RawSecurityDescriptor(sddl);
        var header = Marshal.SizeOf<Blob>();
        var bytes = new byte[descriptor.BinaryLength];
        descriptor.GetBinaryForm(bytes, 0);
        var memory = Marshal.AllocHGlobal(header + bytes.Length);
        Marshal.StructureToPtr(new Blob { Size = (uint)bytes.Length, Data = memory + header }, memory, false);
        Marshal.Copy(bytes, 0, memory + header, bytes.Length);
        return memory;
    }

    public void ReservePort() => Reservation("kept", engine =>
    {
        var ordinary = Accounts(OrdinaryAccounts);
        try
        {
            foreach (var (key, layer) in Reservations)
            {
                var error = AddFilter(engine, new FilterEntry
                {
                    Key = key,
                    Display = new Display { Name = "OSRA: port 53 on this computer is for the web filter" },
                    Flags = Persistent,
                    Layer = layer,
                    WeightType = TypeUInt8,
                    Weight = 15,
                    Action = Block,
                },
                new Condition { Field = LocalPort, Match = MatchEqual, Type = TypeUInt16, Value = 53 },
                new Condition { Field = UserId, Match = MatchEqual, Type = TypeSecurity, Value = (ulong)ordinary });
                if (error != AlreadyExists) Check(error, "port");
            }
        }
        finally
        {
            Marshal.FreeHGlobal(ordinary);
        }
    });

    public void FreePort() => Reservation("given back", engine =>
    {
        foreach (var (key, _) in Reservations)
        {
            var error = FwpmFilterDeleteByKey0(engine, in key);
            if (error != NotFound) Check(error, "free port");
        }
    });

    public void Hold()
    {
        if (!EndHold()) throw new InvalidOperationException("Rules of an earlier update are still there");
        // The two marks of FWPM_*_FLAG_PERSISTENT are the same number for the provider, the sublayer and the rules.
        WithEngine("OSRA update", engine => AddRules(engine, HoldProvider, HoldLayer, "SY", Persistent, HoldRules));
        try
        {
            WithEngine("OSRA update", engine =>
            {
                foreach (var key in HoldRules)
                {
                    Check(FwpmFilterGetByKey0(engine, in key, out var found), "hold");
                    FwpmFreeMemory0(ref found);
                }
            });
        }
        catch
        {
            EndHold();
            throw;
        }
    }

    public bool EndHold()
    {
        try
        {
            WithEngine("OSRA update", engine =>
            {
                // One by one, so that one that can't be deleted doesn't keep the others.
                uint failed = 0;
                foreach (var key in HoldRules) Note(FwpmFilterDeleteByKey0(engine, in key));
                Note(FwpmSubLayerDeleteByKey0(engine, in HoldLayer));
                Note(FwpmProviderDeleteByKey0(engine, in HoldProvider));
                Check(failed, "end of the hold");

                void Note(uint error)
                {
                    if (error is not (0 or NotFound or SubLayerNotFound or ProviderNotFound)) failed = error;
                }
            });
            return true;
        }
        catch (Exception ex)
        {
            log.LogError("The rules for an update could not be taken away: {Error}", ex.Message);
            return false;
        }
    }

    private static void WithEngine(string name, Action<IntPtr> work)
    {
        var session = new Session { Display = new Display { Name = name } };
        Check(FwpmEngineOpen0(null, uint.MaxValue, IntPtr.Zero, in session, out var engine), "open");
        try
        {
            work(engine);
        }
        finally
        {
            FwpmEngineClose0(engine); // also drops an open transaction
        }
    }

    private void Reservation(string what, Action<IntPtr> change)
    {
        try
        {
            WithEngine("OSRA web filter port", change);
        }
        catch (Exception ex)
        {
            log.LogWarning("Port 53 could not be {What}: {Error}", what, ex.Message);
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
    private static extern uint FwpmFilterDeleteByKey0(IntPtr engine, in Guid key);

    [DllImport("fwpuclnt.dll")]
    private static extern uint FwpmSubLayerDeleteByKey0(IntPtr engine, in Guid key);

    [DllImport("fwpuclnt.dll")]
    private static extern uint FwpmProviderDeleteByKey0(IntPtr engine, in Guid key);

    [DllImport("fwpuclnt.dll")]
    private static extern uint FwpmFilterGetByKey0(IntPtr engine, in Guid key, out IntPtr filter);

    [DllImport("fwpuclnt.dll", CharSet = CharSet.Unicode)]
    private static extern uint FwpmGetAppIdFromFileName0(string file, out IntPtr appId);

    [DllImport("fwpuclnt.dll")]
    private static extern void FwpmFreeMemory0(ref IntPtr memory);
}
