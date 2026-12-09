# amnezia-ru-split — Windows core module
#
# Keeps Russian IPv4 subnets outside the AmneziaWG VPN on Windows:
#   * more-specific routes via the physical gateway;
#   * WFP permit filters that bypass Amnezia's kill-switch;
#   * optional DNS fallback.
#
# The native helpers below were validated against the Windows Filtering
# Platform and IP Helper APIs on Windows 11. They use the same exclusion
# route metric (0x5E72) and WFP sublayer/weight model as AmneziaVPN.

Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'

$script:RouteMetric = [uint32]24178            # Amnezia EXCLUSION_ROUTE_METRIC (0x5e72)
$script:WfpSubLayerKey = '6f9a2f6e-2d5a-4f3c-9d1b-7a1f5e8c4b21'
$script:WfpMarkerKey   = '6f9a2f6e-2d5a-4f3c-9d1b-7a1f5e8c4b22'
$script:CidrUrl = 'https://raw.githubusercontent.com/ipverse/rir-ip/master/country/ru/ipv4-aggregated.txt'
$script:TaskName = 'AmneziaRuSplit'
$script:CidrCache = @{}
$script:AmneziaConfRegKey = 'Software\AmneziaVPN.ORG\AmneziaVPN\Conf'
$script:AmneziaBackupName = 'amnezia-settings-backup.json'

$script:NativeSource = @'
using System;
using System.Collections.Generic;
using System.IO;
using System.Net;
using System.Net.Sockets;
using System.Runtime.InteropServices;
using System.Text;

namespace AmneziaRuSplit
{
    public sealed class WfpApplyResult
    {
        public bool Skipped;
        public int Filters;
        public int Ranges;
        public bool Inbound;
        public string TargetKey;
        public string TargetName;
        public bool UsedAmnezia;
    }

    public static class Native
    {
        public const uint FWP_ACTION_BLOCK  = 0x00001001;
        public const uint FWP_ACTION_PERMIT = 0x00001002;

        private const uint FWP_UINT8       = 1;
        private const uint FWP_UINT16      = 2;
        private const uint FWP_UINT32      = 3;
        private const uint FWP_MATCH_EQUAL = 0;
        private const uint FWP_MATCH_RANGE = 5;
        private const uint FWP_RANGE_TYPE  = 0x102;
        // User-mode WFP clamps sublayer weights to 0xFFE7. 0xFFE8..0xFFFF are
        // reserved for kernel-mode components (Amnezia's driver uses 0xFFFF),
        // so our own fallback sublayer can never outrank Amnezia's kill-switch.
        // When Amnezia's split-tunnel sublayer exists we install the permits
        // into that sublayer instead (see FindAmneziaSubLayer).
        private const ushort SubLayerWeight = 0xffe7;
        private const byte PermitWeight     = 15;
        private const byte MarkerWeight     = 1;
        private const string FilterNamePrefix = "AmneziaRU-Split";
        private const string OwnSubLayerName  = "Amnezia RU Split";

        private const uint FWP_E_FILTER_NOT_FOUND   = 0x80320003;
        private const uint FWP_E_SUBLAYER_NOT_FOUND = 0x80320007;
        private const uint FWP_E_ALREADY_EXISTS     = 0x80320009;
        private const uint ERROR_OBJECT_ALREADY_EXISTS = 5010;

        private static readonly Guid LayerConnectV4     = new Guid("c38d57d1-05a7-4c33-904f-7fbceee60e82");
        private static readonly Guid LayerRecvAcceptV4  = new Guid("e1cd9fe7-f4b5-4273-96c0-592e487b8650");
        private static readonly Guid CondRemoteAddress  = new Guid("b235ae9a-1d64-49b8-a44c-5ff3d9095045");
        private static readonly Guid CondRemotePort     = new Guid("c35a604d-d22b-4e1a-91b4-68f674ee674b");

        [StructLayout(LayoutKind.Explicit, Size = 16)]
        private struct FWP_VALUE0
        {
            [FieldOffset(0)] public uint type;
            [FieldOffset(8)] public uint uint32;
            [FieldOffset(8)] public ushort uint16;
            [FieldOffset(8)] public byte uint8;
            [FieldOffset(8)] public IntPtr ptr;
        }

        [StructLayout(LayoutKind.Explicit, Size = 16)]
        private struct FWP_CONDITION_VALUE0
        {
            [FieldOffset(0)] public uint type;
            [FieldOffset(8)] public uint uint32;
            [FieldOffset(8)] public ushort uint16;
            [FieldOffset(8)] public byte uint8;
            [FieldOffset(8)] public IntPtr ptr;
        }

        [StructLayout(LayoutKind.Explicit, Size = 32)]
        private struct FWP_RANGE0
        {
            [FieldOffset(0)] public FWP_VALUE0 valueLow;
            [FieldOffset(16)] public FWP_VALUE0 valueHigh;
        }

        [StructLayout(LayoutKind.Explicit, Size = 40)]
        private struct FWPM_FILTER_CONDITION0
        {
            [FieldOffset(0)] public Guid fieldKey;
            [FieldOffset(16)] public uint matchType;
            [FieldOffset(24)] public FWP_CONDITION_VALUE0 conditionValue;
        }

        [StructLayout(LayoutKind.Explicit, Size = 20)]
        private struct FWPM_ACTION0
        {
            [FieldOffset(0)] public uint type;
            [FieldOffset(4)] public Guid guid;
        }

        [StructLayout(LayoutKind.Explicit, Size = 192)]
        private struct FWPM_FILTER0
        {
            [FieldOffset(0)] public Guid filterKey;
            [FieldOffset(16)] public IntPtr displayName;
            [FieldOffset(24)] public IntPtr displayDescription;
            [FieldOffset(32)] public uint flags;
            [FieldOffset(40)] public IntPtr providerKey;
            [FieldOffset(48)] public uint providerDataSize;
            [FieldOffset(56)] public IntPtr providerData;
            [FieldOffset(64)] public Guid layerKey;
            [FieldOffset(80)] public Guid subLayerKey;
            [FieldOffset(96)] public FWP_VALUE0 weight;
            [FieldOffset(112)] public uint numFilterConditions;
            [FieldOffset(120)] public IntPtr filterCondition;
            [FieldOffset(128)] public FWPM_ACTION0 action;
            [FieldOffset(152)] public ulong rawContext;
            [FieldOffset(160)] public IntPtr reserved;
            [FieldOffset(168)] public ulong filterId;
            [FieldOffset(176)] public FWP_VALUE0 effectiveWeight;
        }

        [StructLayout(LayoutKind.Explicit, Size = 72)]
        private struct FWPM_SESSION0
        {
            [FieldOffset(0)] public Guid sessionKey;
            [FieldOffset(16)] public IntPtr displayName;
            [FieldOffset(24)] public IntPtr displayDescription;
            [FieldOffset(32)] public uint flags;
            [FieldOffset(36)] public uint txnWaitTimeoutInMSec;
            [FieldOffset(40)] public uint processId;
            [FieldOffset(48)] public IntPtr sid;
            [FieldOffset(56)] public IntPtr username;
            [FieldOffset(64)] public int kernelMode;
        }

        [StructLayout(LayoutKind.Explicit, Size = 72)]
        private struct FWPM_SUBLAYER0
        {
            [FieldOffset(0)] public Guid subLayerKey;
            [FieldOffset(16)] public IntPtr displayName;
            [FieldOffset(24)] public IntPtr displayDescription;
            [FieldOffset(32)] public uint flags;
            [FieldOffset(40)] public IntPtr providerKey;
            [FieldOffset(48)] public uint providerDataSize;
            [FieldOffset(56)] public IntPtr providerData;
            [FieldOffset(64)] public ushort weight;
        }

        [StructLayout(LayoutKind.Explicit, Size = 104)]
        private struct MIB_IPFORWARD_ROW2
        {
            [FieldOffset(0)] public ulong InterfaceLuid;
            [FieldOffset(8)] public uint InterfaceIndex;
            [FieldOffset(12)] public byte PrefixFamily;
            [FieldOffset(16)] public uint PrefixAddr;
            [FieldOffset(40)] public byte PrefixLength;
            [FieldOffset(44)] public byte NextHopFamily;
            [FieldOffset(48)] public uint NextHopAddr;
            [FieldOffset(72)] public byte SitePrefixLength;
            [FieldOffset(76)] public uint ValidLifetime;
            [FieldOffset(80)] public uint PreferredLifetime;
            [FieldOffset(84)] public uint Metric;
            [FieldOffset(88)] public uint Protocol;
            [FieldOffset(92)] public byte Loopback;
            [FieldOffset(93)] public byte AutoconfigureAddress;
            [FieldOffset(94)] public byte Publish;
            [FieldOffset(95)] public byte Immortal;
            [FieldOffset(96)] public uint Age;
            [FieldOffset(100)] public uint Origin;
        }

        [DllImport("fwpuclnt.dll")]
        private static extern uint FwpmEngineOpen0(IntPtr serverName, uint authnService, IntPtr authIdentity, ref FWPM_SESSION0 session, out IntPtr engineHandle);
        [DllImport("fwpuclnt.dll")]
        private static extern uint FwpmEngineClose0(IntPtr engineHandle);
        [DllImport("fwpuclnt.dll")]
        private static extern uint FwpmTransactionBegin0(IntPtr engineHandle, uint flags);
        [DllImport("fwpuclnt.dll")]
        private static extern uint FwpmTransactionCommit0(IntPtr engineHandle);
        [DllImport("fwpuclnt.dll")]
        private static extern uint FwpmTransactionAbort0(IntPtr engineHandle);
        [DllImport("fwpuclnt.dll")]
        private static extern uint FwpmSubLayerAdd0(IntPtr engineHandle, ref FWPM_SUBLAYER0 subLayer, IntPtr sd);
        [DllImport("fwpuclnt.dll")]
        private static extern uint FwpmSubLayerDeleteByKey0(IntPtr engineHandle, ref Guid key);
        [DllImport("fwpuclnt.dll")]
        private static extern uint FwpmSubLayerGetByKey0(IntPtr engineHandle, ref Guid key, out IntPtr subLayer);
        [DllImport("fwpuclnt.dll")]
        private static extern uint FwpmSubLayerCreateEnumHandle0(IntPtr engineHandle, IntPtr enumTemplate, out IntPtr enumHandle);
        [DllImport("fwpuclnt.dll")]
        private static extern uint FwpmSubLayerEnum0(IntPtr engineHandle, IntPtr enumHandle, uint numEntriesRequested, out IntPtr entries, out uint numEntriesReturned);
        [DllImport("fwpuclnt.dll")]
        private static extern uint FwpmSubLayerDestroyEnumHandle0(IntPtr engineHandle, IntPtr enumHandle);
        [DllImport("fwpuclnt.dll")]
        private static extern uint FwpmFilterAdd0(IntPtr engineHandle, ref FWPM_FILTER0 filter, IntPtr sd, out ulong id);
        [DllImport("fwpuclnt.dll")]
        private static extern uint FwpmFilterDeleteByKey0(IntPtr engineHandle, ref Guid key);
        [DllImport("fwpuclnt.dll")]
        private static extern uint FwpmFilterGetByKey0(IntPtr engineHandle, ref Guid key, out IntPtr filter);
        [DllImport("fwpuclnt.dll")]
        private static extern uint FwpmFilterCreateEnumHandle0(IntPtr engineHandle, IntPtr enumTemplate, out IntPtr enumHandle);
        [DllImport("fwpuclnt.dll")]
        private static extern uint FwpmFilterEnum0(IntPtr engineHandle, IntPtr enumHandle, uint numEntriesRequested, out IntPtr entries, out uint numEntriesReturned);
        [DllImport("fwpuclnt.dll")]
        private static extern uint FwpmFilterDestroyEnumHandle0(IntPtr engineHandle, IntPtr enumHandle);
        [DllImport("fwpuclnt.dll")]
        private static extern void FwpmFreeMemory0(ref IntPtr p);

        [DllImport("iphlpapi.dll")]
        private static extern uint ConvertInterfaceIndexToLuid(uint interfaceIndex, out ulong luid);
        [DllImport("iphlpapi.dll")]
        private static extern void InitializeIpForwardEntry(ref MIB_IPFORWARD_ROW2 row);
        [DllImport("iphlpapi.dll")]
        private static extern uint CreateIpForwardEntry2(ref MIB_IPFORWARD_ROW2 row);
        [DllImport("iphlpapi.dll")]
        private static extern uint DeleteIpForwardEntry2(ref MIB_IPFORWARD_ROW2 row);
        [DllImport("iphlpapi.dll")]
        private static extern uint GetIpForwardTable2(uint family, out IntPtr table);
        [DllImport("iphlpapi.dll")]
        private static extern void FreeMibTable(IntPtr table);

        private static Exception WfpError(string what, uint hr)
        {
            return new InvalidOperationException(what + " failed: 0x" + hr.ToString("X8"));
        }

        private static IntPtr OpenEngine()
        {
            FWPM_SESSION0 session = new FWPM_SESSION0();
            session.flags = 0;
            session.txnWaitTimeoutInMSec = 5000;
            IntPtr engine;
            uint hr = FwpmEngineOpen0(IntPtr.Zero, 10, IntPtr.Zero, ref session, out engine);
            if (hr != 0) throw WfpError("FwpmEngineOpen0", hr);
            return engine;
        }

        private static bool SubLayerExistsInternal(IntPtr engine, Guid key)
        {
            IntPtr tmp;
            uint hr = FwpmSubLayerGetByKey0(engine, ref key, out tmp);
            if (hr == 0)
            {
                FwpmFreeMemory0(ref tmp);
                return true;
            }
            if (hr == FWP_E_SUBLAYER_NOT_FOUND) return false;
            throw WfpError("FwpmSubLayerGetByKey0", hr);
        }

        private static bool FilterExistsInternal(IntPtr engine, Guid key)
        {
            IntPtr tmp;
            uint hr = FwpmFilterGetByKey0(engine, ref key, out tmp);
            if (hr == 0)
            {
                FwpmFreeMemory0(ref tmp);
                return true;
            }
            if (hr == FWP_E_FILTER_NOT_FOUND) return false;
            throw WfpError("FwpmFilterGetByKey0", hr);
        }

        private static void EnsureSubLayer(IntPtr engine, Guid key, string name)
        {
            if (SubLayerExistsInternal(engine, key)) return;
            IntPtr n = Marshal.StringToHGlobalUni(name);
            try
            {
                FWPM_SUBLAYER0 sl = new FWPM_SUBLAYER0();
                sl.subLayerKey = key;
                sl.displayName = n;
                sl.weight = SubLayerWeight;
                uint hr = FwpmSubLayerAdd0(engine, ref sl, IntPtr.Zero);
                if (hr != 0 && hr != FWP_E_ALREADY_EXISTS) throw WfpError("FwpmSubLayerAdd0", hr);
            }
            finally
            {
                Marshal.FreeHGlobal(n);
            }
        }

        private static void AddPermitFilter(IntPtr engine, Guid layerKey, Guid subLayerKey, Guid filterKey,
                                            byte weight, FWP_RANGE0 range)
        {
            IntPtr rangePtr = Marshal.AllocHGlobal(Marshal.SizeOf(typeof(FWP_RANGE0)));
            IntPtr condPtr = Marshal.AllocHGlobal(Marshal.SizeOf(typeof(FWPM_FILTER_CONDITION0)));
            IntPtr namePtr = Marshal.StringToHGlobalUni("AmneziaRU-Split permit");
            try
            {
                Marshal.StructureToPtr(range, rangePtr, false);
                FWPM_FILTER_CONDITION0 cond = new FWPM_FILTER_CONDITION0();
                cond.fieldKey = CondRemoteAddress;
                cond.matchType = FWP_MATCH_RANGE;
                cond.conditionValue.type = FWP_RANGE_TYPE;
                cond.conditionValue.ptr = rangePtr;
                Marshal.StructureToPtr(cond, condPtr, false);

                FWPM_FILTER0 f = new FWPM_FILTER0();
                f.filterKey = filterKey;
                f.displayName = namePtr;
                f.layerKey = layerKey;
                f.subLayerKey = subLayerKey;
                f.weight.type = FWP_UINT8;
                f.weight.uint8 = weight;
                f.numFilterConditions = 1;
                f.filterCondition = condPtr;
                f.action.type = FWP_ACTION_PERMIT;

                ulong id;
                uint hr = FwpmFilterAdd0(engine, ref f, IntPtr.Zero, out id);
                if (hr != 0) throw WfpError("FwpmFilterAdd0", hr);
            }
            finally
            {
                Marshal.FreeHGlobal(rangePtr);
                Marshal.FreeHGlobal(condPtr);
                Marshal.FreeHGlobal(namePtr);
            }
        }

        private static void AddDnsFilter(IntPtr engine, Guid subLayerKey, uint address, ushort port, byte weight)
        {
            IntPtr condPtr = Marshal.AllocHGlobal(Marshal.SizeOf(typeof(FWPM_FILTER_CONDITION0)) * 2);
            IntPtr namePtr = Marshal.StringToHGlobalUni("AmneziaRU-Split DNS permit");
            try
            {
                FWPM_FILTER_CONDITION0 addr = new FWPM_FILTER_CONDITION0();
                addr.fieldKey = CondRemoteAddress;
                addr.matchType = FWP_MATCH_EQUAL;
                addr.conditionValue.type = FWP_UINT32;
                addr.conditionValue.uint32 = address;

                FWPM_FILTER_CONDITION0 dport = new FWPM_FILTER_CONDITION0();
                dport.fieldKey = CondRemotePort;
                dport.matchType = FWP_MATCH_EQUAL;
                dport.conditionValue.type = FWP_UINT16;
                dport.conditionValue.uint16 = port;

                Marshal.StructureToPtr(addr, condPtr, false);
                Marshal.StructureToPtr(dport, IntPtr.Add(condPtr, Marshal.SizeOf(typeof(FWPM_FILTER_CONDITION0))), false);

                FWPM_FILTER0 f = new FWPM_FILTER0();
                f.layerKey = LayerConnectV4;
                f.subLayerKey = subLayerKey;
                f.displayName = namePtr;
                f.weight.type = FWP_UINT8;
                f.weight.uint8 = weight;
                f.numFilterConditions = 2;
                f.filterCondition = condPtr;
                f.action.type = FWP_ACTION_PERMIT;

                ulong id;
                uint hr = FwpmFilterAdd0(engine, ref f, IntPtr.Zero, out id);
                if (hr != 0) throw WfpError("FwpmFilterAdd0 (DNS)", hr);
            }
            finally
            {
                Marshal.FreeHGlobal(condPtr);
                Marshal.FreeHGlobal(namePtr);
            }
        }

        private static string ReadStringAt(IntPtr p, int offset)
        {
            IntPtr s = Marshal.ReadIntPtr(p, offset);
            return s == IntPtr.Zero ? null : Marshal.PtrToStringUni(s);
        }

        private static bool IsOurFilterName(string name)
        {
            return name != null && name.StartsWith(FilterNamePrefix, StringComparison.OrdinalIgnoreCase);
        }

        // True when the filter exists and lives in the given sublayer.
        private static bool FilterExistsInSubLayer(IntPtr engine, Guid filterKey, Guid subLayerKey)
        {
            IntPtr p;
            uint hr = FwpmFilterGetByKey0(engine, ref filterKey, out p);
            if (hr != 0)
            {
                if (hr == FWP_E_FILTER_NOT_FOUND) return false;
                throw WfpError("FwpmFilterGetByKey0", hr);
            }
            try
            {
                Guid sl = (Guid)Marshal.PtrToStructure(IntPtr.Add(p, 80), typeof(Guid));
                return sl == subLayerKey;
            }
            finally
            {
                FwpmFreeMemory0(ref p);
            }
        }

        // Amnezia's Windows kill-switch lives in a sublayer created by its
        // driver with weight 0xFFFF, which user-mode callers cannot reach.
        // Returns that sublayer (preferring the non-DNS one) or null.
        private static Guid? FindAmneziaSubLayer(IntPtr engine)
        {
            IntPtr enumHandle;
            uint hr = FwpmSubLayerCreateEnumHandle0(engine, IntPtr.Zero, out enumHandle);
            if (hr != 0) return null;

            Guid? best = null;
            ushort bestWeight = 0;
            try
            {
                while (true)
                {
                    IntPtr entries;
                    uint count;
                    hr = FwpmSubLayerEnum0(engine, enumHandle, 100, out entries, out count);
                    if (hr != 0) break;
                    if (count == 0)
                    {
                        FwpmFreeMemory0(ref entries);
                        break;
                    }
                    for (int i = 0; i < count; i++)
                    {
                        IntPtr sp = Marshal.ReadIntPtr(entries, i * IntPtr.Size);
                        string name = ReadStringAt(sp, 16);
                        if (string.IsNullOrEmpty(name)) continue;
                        if (name.IndexOf("Amnezia", StringComparison.OrdinalIgnoreCase) < 0) continue;
                        if (name.IndexOf("DNS", StringComparison.OrdinalIgnoreCase) >= 0) continue;
                        ushort weight = (ushort)Marshal.ReadInt16(sp, 64);
                        Guid key = (Guid)Marshal.PtrToStructure(sp, typeof(Guid));
                        if (best == null || weight > bestWeight)
                        {
                            best = key;
                            bestWeight = weight;
                        }
                    }
                    FwpmFreeMemory0(ref entries);
                }
            }
            finally
            {
                FwpmSubLayerDestroyEnumHandle0(engine, enumHandle);
            }
            return best;
        }

        private static List<Guid> FindOurFilterKeys(IntPtr engine)
        {
            List<Guid> keys = new List<Guid>();
            IntPtr enumHandle;
            uint hr = FwpmFilterCreateEnumHandle0(engine, IntPtr.Zero, out enumHandle);
            if (hr != 0) throw WfpError("FwpmFilterCreateEnumHandle0", hr);
            try
            {
                while (true)
                {
                    IntPtr entries;
                    uint count;
                    hr = FwpmFilterEnum0(engine, enumHandle, 200, out entries, out count);
                    if (hr != 0) throw WfpError("FwpmFilterEnum0", hr);
                    if (count == 0)
                    {
                        FwpmFreeMemory0(ref entries);
                        break;
                    }
                    for (int i = 0; i < count; i++)
                    {
                        IntPtr fp = Marshal.ReadIntPtr(entries, i * IntPtr.Size);
                        if (IsOurFilterName(ReadStringAt(fp, 16)))
                        {
                            keys.Add((Guid)Marshal.PtrToStructure(fp, typeof(Guid)));
                        }
                    }
                    FwpmFreeMemory0(ref entries);
                }
            }
            finally
            {
                FwpmFilterDestroyEnumHandle0(engine, enumHandle);
            }
            return keys;
        }

        private static int CleanupInternal(IntPtr engine, Guid ownSubLayerKey)
        {
            List<Guid> keys = FindOurFilterKeys(engine);

            int inBatch = 0;
            uint hr = FwpmTransactionBegin0(engine, 0);
            if (hr != 0) throw WfpError("FwpmTransactionBegin0", hr);
            try
            {
                foreach (Guid key in keys)
                {
                    Guid k = key;
                    uint dr = FwpmFilterDeleteByKey0(engine, ref k);
                    if (dr != 0 && dr != FWP_E_FILTER_NOT_FOUND) throw WfpError("FwpmFilterDeleteByKey0", dr);
                    inBatch++;
                    if (inBatch >= 250)
                    {
                        uint ch = FwpmTransactionCommit0(engine);
                        if (ch != 0) throw WfpError("FwpmTransactionCommit0", ch);
                        inBatch = 0;
                        uint bh = FwpmTransactionBegin0(engine, 0);
                        if (bh != 0) throw WfpError("FwpmTransactionBegin0", bh);
                    }
                }
                hr = FwpmTransactionCommit0(engine);
                if (hr != 0) throw WfpError("FwpmTransactionCommit0", hr);
            }
            catch
            {
                FwpmTransactionAbort0(engine);
                throw;
            }

            // Never delete Amnezia's sublayer: only our own fallback one.
            uint sr = FwpmSubLayerDeleteByKey0(engine, ref ownSubLayerKey);
            if (sr != 0 && sr != FWP_E_SUBLAYER_NOT_FOUND) throw WfpError("FwpmSubLayerDeleteByKey0", sr);
            return keys.Count;
        }

        public static WfpApplyResult Apply(Guid ownSubLayerKey, Guid markerKey, uint[] lows, uint[] highs,
                                           uint[] dnsAddresses, bool includeInbound, bool force, bool ownOnly)
        {
            if (lows == null || highs == null || lows.Length != highs.Length)
                throw new ArgumentException("low/high range arrays must be non-null and equal length");

            IntPtr engine = OpenEngine();
            WfpApplyResult result = new WfpApplyResult();
            result.Ranges = lows.Length;
            result.Inbound = includeInbound;
            try
            {
                Guid? amnezia = ownOnly ? (Guid?)null : FindAmneziaSubLayer(engine);
                bool usedAmnezia = amnezia.HasValue;
                Guid target = usedAmnezia ? amnezia.Value : ownSubLayerKey;
                result.UsedAmnezia = usedAmnezia;
                result.TargetKey = target.ToString("D");
                result.TargetName = usedAmnezia ? "Amnezia-SplitTunnel-Sublayer" : OwnSubLayerName;

                if (!force && FilterExistsInSubLayer(engine, markerKey, target))
                {
                    result.Skipped = true;
                    return result;
                }

                CleanupInternal(engine, ownSubLayerKey);

                // Amnezia may have torn down its sublayer between enumeration
                // and cleanup. Fall back to our own sublayer in that case.
                if (usedAmnezia && !SubLayerExistsInternal(engine, target))
                {
                    usedAmnezia = false;
                    target = ownSubLayerKey;
                    result.UsedAmnezia = false;
                    result.TargetKey = target.ToString("D");
                    result.TargetName = OwnSubLayerName;
                }
                if (!usedAmnezia)
                {
                    EnsureSubLayer(engine, ownSubLayerKey, OwnSubLayerName);
                }

                int filters = 0;
                int inBatch = 0;
                uint hr = FwpmTransactionBegin0(engine, 0);
                if (hr != 0) throw WfpError("FwpmTransactionBegin0", hr);
                try
                {
                    for (int i = 0; i < lows.Length; i++)
                    {
                        FWP_RANGE0 range = new FWP_RANGE0();
                        range.valueLow.type = FWP_UINT32;
                        range.valueLow.uint32 = lows[i];
                        range.valueHigh.type = FWP_UINT32;
                        range.valueHigh.uint32 = highs[i];

                        AddPermitFilter(engine, LayerConnectV4, target, Guid.Empty, PermitWeight, range);
                        filters++;
                        inBatch++;
                        if (includeInbound)
                        {
                            AddPermitFilter(engine, LayerRecvAcceptV4, target, Guid.Empty, PermitWeight, range);
                            filters++;
                            inBatch++;
                        }
                        if (inBatch >= 250)
                        {
                            hr = FwpmTransactionCommit0(engine);
                            if (hr != 0) throw WfpError("FwpmTransactionCommit0", hr);
                            inBatch = 0;
                            hr = FwpmTransactionBegin0(engine, 0);
                            if (hr != 0) throw WfpError("FwpmTransactionBegin0", hr);
                        }
                    }

                    if (dnsAddresses != null)
                    {
                        foreach (uint address in dnsAddresses)
                        {
                            AddDnsFilter(engine, target, address, 53, PermitWeight);
                            filters++;
                            inBatch++;
                            if (inBatch >= 250)
                            {
                                hr = FwpmTransactionCommit0(engine);
                                if (hr != 0) throw WfpError("FwpmTransactionCommit0", hr);
                                inBatch = 0;
                                hr = FwpmTransactionBegin0(engine, 0);
                                if (hr != 0) throw WfpError("FwpmTransactionBegin0", hr);
                            }
                        }
                    }

                    FWP_RANGE0 marker = new FWP_RANGE0();
                    marker.valueLow.type = FWP_UINT32;
                    marker.valueLow.uint32 = 0;
                    marker.valueHigh.type = FWP_UINT32;
                    marker.valueHigh.uint32 = 0;
                    AddPermitFilter(engine, LayerConnectV4, target, markerKey, MarkerWeight, marker);
                    filters++;

                    hr = FwpmTransactionCommit0(engine);
                    if (hr != 0) throw WfpError("FwpmTransactionCommit0", hr);
                }
                catch
                {
                    FwpmTransactionAbort0(engine);
                    throw;
                }

                result.Filters = filters;
                return result;
            }
            catch
            {
                try { CleanupInternal(engine, ownSubLayerKey); } catch { }
                throw;
            }
            finally
            {
                FwpmEngineClose0(engine);
            }
        }

        public static int Cleanup(Guid ownSubLayerKey)
        {
            IntPtr engine = OpenEngine();
            try
            {
                return CleanupInternal(engine, ownSubLayerKey);
            }
            finally
            {
                FwpmEngineClose0(engine);
            }
        }

        public static bool MarkerExists(Guid markerKey)
        {
            IntPtr engine = OpenEngine();
            try
            {
                return FilterExistsInternal(engine, markerKey);
            }
            finally
            {
                FwpmEngineClose0(engine);
            }
        }

        public static bool SubLayerExists(Guid subLayerKey)
        {
            IntPtr engine = OpenEngine();
            try
            {
                return SubLayerExistsInternal(engine, subLayerKey);
            }
            finally
            {
                FwpmEngineClose0(engine);
            }
        }

        public static int CountFilters(Guid ownSubLayerKey)
        {
            IntPtr engine = OpenEngine();
            try
            {
                return FindOurFilterKeys(engine).Count;
            }
            finally
            {
                FwpmEngineClose0(engine);
            }
        }

        public static string FindAmneziaSubLayerKey()
        {
            IntPtr engine = OpenEngine();
            try
            {
                Guid? key = FindAmneziaSubLayer(engine);
                return key.HasValue ? key.Value.ToString("D") : null;
            }
            finally
            {
                FwpmEngineClose0(engine);
            }
        }

        public static uint TestAddFilter(Guid subLayerKey, ushort subLayerWeight, Guid layerKey,
                                         Guid filterKey, uint action, byte weight, uint low, uint high)
        {
            IntPtr engine = OpenEngine();
            try
            {
                EnsureSubLayer(engine, subLayerKey, "Amnezia RU Split test");
                FWP_RANGE0 range = new FWP_RANGE0();
                range.valueLow.type = FWP_UINT32;
                range.valueLow.uint32 = low;
                range.valueHigh.type = FWP_UINT32;
                range.valueHigh.uint32 = high;

                IntPtr rangePtr = Marshal.AllocHGlobal(Marshal.SizeOf(typeof(FWP_RANGE0)));
                IntPtr condPtr = Marshal.AllocHGlobal(Marshal.SizeOf(typeof(FWPM_FILTER_CONDITION0)));
                IntPtr namePtr = Marshal.StringToHGlobalUni("AmneziaRU-Split test");
                try
                {
                    Marshal.StructureToPtr(range, rangePtr, false);
                    FWPM_FILTER_CONDITION0 cond = new FWPM_FILTER_CONDITION0();
                    cond.fieldKey = CondRemoteAddress;
                    cond.matchType = FWP_MATCH_RANGE;
                    cond.conditionValue.type = FWP_RANGE_TYPE;
                    cond.conditionValue.ptr = rangePtr;
                    Marshal.StructureToPtr(cond, condPtr, false);

                    FWPM_FILTER0 f = new FWPM_FILTER0();
                    f.filterKey = filterKey;
                    f.displayName = namePtr;
                    f.layerKey = layerKey;
                    f.subLayerKey = subLayerKey;
                    f.weight.type = FWP_UINT8;
                    f.weight.uint8 = weight;
                    f.numFilterConditions = 1;
                    f.filterCondition = condPtr;
                    f.action.type = action;

                    ulong id;
                    return FwpmFilterAdd0(engine, ref f, IntPtr.Zero, out id);
                }
                finally
                {
                    Marshal.FreeHGlobal(rangePtr);
                    Marshal.FreeHGlobal(condPtr);
                    Marshal.FreeHGlobal(namePtr);
                }
            }
            finally
            {
                FwpmEngineClose0(engine);
            }
        }

        private static string FormatPrefix(IntPtr row, int addrOffset, int length)
        {
            return string.Format("{0}.{1}.{2}.{3}/{4}",
                Marshal.ReadByte(row, addrOffset),
                Marshal.ReadByte(row, addrOffset + 1),
                Marshal.ReadByte(row, addrOffset + 2),
                Marshal.ReadByte(row, addrOffset + 3),
                length);
        }

        // Fast, CIM-free inventory of default-like routes (prefix /0 or /1).
        // Format: "interfaceIndex|nextHop|metric|prefix".
        public static string[] GetDefaultRoutes()
        {
            IntPtr table;
            uint hr = GetIpForwardTable2(2, out table);
            if (hr != 0) throw new InvalidOperationException("GetIpForwardTable2 failed: " + hr);
            try
            {
                uint count = (uint)Marshal.ReadInt32(table);
                IntPtr row = IntPtr.Add(table, 8);
                List<string> rows = new List<string>();
                for (uint i = 0; i < count; i++, row = IntPtr.Add(row, 104))
                {
                    if (Marshal.ReadByte(row, 12) != 2) continue;
                    int length = Marshal.ReadByte(row, 40);
                    if (length > 1) continue;
                    uint ifIndex = (uint)Marshal.ReadInt32(row, 8);
                    uint metric = (uint)Marshal.ReadInt32(row, 84);
                    string prefix = FormatPrefix(row, 16, length);
                    string nextHop = string.Format("{0}.{1}.{2}.{3}",
                        Marshal.ReadByte(row, 48), Marshal.ReadByte(row, 49),
                        Marshal.ReadByte(row, 50), Marshal.ReadByte(row, 51));
                    rows.Add(ifIndex + "|" + nextHop + "|" + metric + "|" + prefix);
                }
                return rows.ToArray();
            }
            finally
            {
                FreeMibTable(table);
            }
        }

        // Counts our split routes (metric 24178, NETMGMT via the given
        // interface and next hop) whose prefixes are in the supplied list.
        // Much faster than Get-NetRoute + PowerShell loops.
        public static int CountOurRoutes(string[] prefixes, uint interfaceIndex, string nextHop)
        {
            if (prefixes == null) return 0;
            byte[] hop = System.Net.IPAddress.Parse(nextHop).GetAddressBytes();
            HashSet<string> wanted = new HashSet<string>(prefixes, StringComparer.OrdinalIgnoreCase);
            IntPtr table;
            uint hr = GetIpForwardTable2(2, out table);
            if (hr != 0) throw new InvalidOperationException("GetIpForwardTable2 failed: " + hr);
            try
            {
                uint count = (uint)Marshal.ReadInt32(table);
                IntPtr row = IntPtr.Add(table, 8);
                int found = 0;
                for (uint i = 0; i < count; i++, row = IntPtr.Add(row, 104))
                {
                    if (Marshal.ReadByte(row, 12) != 2) continue;
                    if ((uint)Marshal.ReadInt32(row, 8) != interfaceIndex) continue;
                    if ((uint)Marshal.ReadInt32(row, 84) != 24178) continue;
                    if ((uint)Marshal.ReadInt32(row, 88) != 3) continue;
                    if (Marshal.ReadByte(row, 48) != hop[0] || Marshal.ReadByte(row, 49) != hop[1] ||
                        Marshal.ReadByte(row, 50) != hop[2] || Marshal.ReadByte(row, 51) != hop[3]) continue;
                    int length = Marshal.ReadByte(row, 40);
                    if (wanted.Contains(FormatPrefix(row, 16, length))) found++;
                }
                return found;
            }
            finally
            {
                FreeMibTable(table);
            }
        }

        private static void WriteUInt32BE(Stream stream, uint value)
        {
            stream.WriteByte((byte)(value >> 24));
            stream.WriteByte((byte)(value >> 16));
            stream.WriteByte((byte)(value >> 8));
            stream.WriteByte((byte)value);
        }

        // Builds the QSettings string QSettings uses on Windows for a
        // QVariantMap<QString, QStringList> (QDataStream Qt_4_0 payload wrapped
        // in "@Variant(...)"). Each key is a CIDR with an empty IP list, which
        // is exactly how Amnezia stores IP/subnet split-tunneling entries.
        public static string EncodeAmneziaSites(string[] sites)
        {
            string[] sorted = sites == null ? new string[0] : (string[])sites.Clone();
            Array.Sort(sorted, StringComparer.Ordinal);

            using (MemoryStream ms = new MemoryStream())
            {
                WriteUInt32BE(ms, 8);                    // QMetaType::QVariantMap
                WriteUInt32BE(ms, (uint)sorted.Length);  // map size
                foreach (string site in sorted)
                {
                    byte[] utf16 = Encoding.BigEndianUnicode.GetBytes(site);
                    WriteUInt32BE(ms, (uint)utf16.Length); // writeBytes: byte count
                    ms.Write(utf16, 0, utf16.Length);
                    WriteUInt32BE(ms, 11);               // QMetaType::QStringList
                    WriteUInt32BE(ms, 0);                // empty list
                }

                byte[] data = ms.ToArray();
                StringBuilder sb = new StringBuilder("@Variant(", data.Length + 16);
                foreach (byte b in data) sb.Append((char)b);
                sb.Append(')');
                return sb.ToString();
            }
        }

        public static uint AddRoute(string prefix, string nextHop, uint interfaceIndex, uint metric)
        {
            MIB_IPFORWARD_ROW2 row = MakeRouteRow(prefix, nextHop, interfaceIndex, metric);
            return CreateIpForwardEntry2(ref row);
        }

        public static uint DeleteRoute(string prefix, string nextHop, uint interfaceIndex, uint metric)
        {
            MIB_IPFORWARD_ROW2 row = MakeRouteRow(prefix, nextHop, interfaceIndex, metric);
            return DeleteIpForwardEntry2(ref row);
        }

        private static MIB_IPFORWARD_ROW2 MakeRouteRow(string prefix, string nextHop, uint interfaceIndex, uint metric)
        {
            string[] parts = prefix.Split('/');
            if (parts.Length != 2) throw new ArgumentException("invalid prefix: " + prefix);

            ulong luid;
            uint lr = ConvertInterfaceIndexToLuid(interfaceIndex, out luid);
            if (lr != 0) throw new InvalidOperationException("ConvertInterfaceIndexToLuid failed: " + lr);

            MIB_IPFORWARD_ROW2 row = new MIB_IPFORWARD_ROW2();
            InitializeIpForwardEntry(ref row);
            row.InterfaceLuid = luid;
            row.InterfaceIndex = interfaceIndex;
            row.PrefixFamily = 2;
            row.PrefixAddr = SockAddrAddress(parts[0]);
            row.PrefixLength = byte.Parse(parts[1]);
            row.NextHopFamily = 2;
            row.NextHopAddr = SockAddrAddress(nextHop);
            row.ValidLifetime = 0xffffffff;
            row.PreferredLifetime = 0xffffffff;
            row.Metric = metric;
            row.Protocol = 3; // MIB_IPPROTO_NETMGMT
            return row;
        }

        private static uint SockAddrAddress(string ip)
        {
            byte[] bytes = IPAddress.Parse(ip).GetAddressBytes();
            return BitConverter.ToUInt32(bytes, 0);
        }

        public static uint ToHostUInt(string ip)
        {
            byte[] b = IPAddress.Parse(ip).GetAddressBytes();
            return (uint)((b[0] << 24) | (b[1] << 16) | (b[2] << 8) | b[3]);
        }

        public static string TryTcpConnect(string ip, int port, int timeoutMs)
        {
            System.Diagnostics.Stopwatch sw = System.Diagnostics.Stopwatch.StartNew();
            try
            {
                using (TcpClient client = new TcpClient())
                {
                    IAsyncResult ar = client.BeginConnect(ip, port, null, null);
                    if (!ar.AsyncWaitHandle.WaitOne(timeoutMs))
                        return "timeout " + sw.ElapsedMilliseconds + "ms";
                    client.EndConnect(ar);
                    return "connected " + sw.ElapsedMilliseconds + "ms";
                }
            }
            catch (Exception ex)
            {
                return "error " + ex.GetType().Name + " " + sw.ElapsedMilliseconds + "ms: " + ex.Message;
            }
        }
    }
}
'@

function Initialize-Native {
    if (-not ('AmneziaRuSplit.Native' -as [type])) {
        Add-Type -TypeDefinition $script:NativeSource
    }
}

function Get-RuSplitPaths {
    param(
        [string]$InstallDir = (Join-Path $env:ProgramFiles 'amnezia-ru-split'),
        [string]$DataDir = (Join-Path $env:ProgramData 'amnezia-ru-split')
    )
    [pscustomobject]@{
        InstallDir = $InstallDir
        DataDir    = $DataDir
        DataFile   = Join-Path $DataDir 'ru_cidrs.txt'
        StateFile  = Join-Path $DataDir 'state.json'
        LogFile    = Join-Path $DataDir 'amnezia-ru-direct.log'
        Module     = Join-Path $InstallDir 'AmneziaRuSplit.psm1'
        Helper     = Join-Path $InstallDir 'amnezia-ru-direct.ps1'
    }
}

function Write-RuSplitLog {
    param(
        [string]$Message,
        [ValidateSet('INFO', 'WARN', 'ERROR')][string]$Level = 'INFO',
        [string]$LogFile,
        [switch]$Console
    )
    $line = '{0:yyyy-MM-dd HH:mm:ss} [{1}] {2}' -f (Get-Date), $Level, $Message
    if ($Console) { Write-Host $line }

    if (-not $LogFile) {
        try { $LogFile = (Get-RuSplitPaths).LogFile } catch { return }
    }
    try {
        $dir = Split-Path -Parent $LogFile
        if ($dir -and -not (Test-Path -LiteralPath $dir)) {
            New-Item -ItemType Directory -Path $dir -Force | Out-Null
        }
        if (Test-Path -LiteralPath $LogFile) {
            $size = (Get-Item -LiteralPath $LogFile).Length
            if ($size -gt 1MB) {
                $old = "$LogFile.1"
                if (Test-Path -LiteralPath $old) { Remove-Item -LiteralPath $old -Force -ErrorAction SilentlyContinue }
                Move-Item -LiteralPath $LogFile -Destination $old -Force -ErrorAction SilentlyContinue
            }
        }
        Add-Content -LiteralPath $LogFile -Value $line -Encoding UTF8
    } catch {
        # Logging must never break routing.
    }
}

function Send-RuSplitProgress {
    param(
        $Progress,
        [string]$Message
    )
    if (-not $Progress) { return }
    try { & $Progress $Message } catch { }
}

function ConvertTo-IPv4Number {
    param([Parameter(Mandatory)][string]$Address)
    $bytes = [System.Net.IPAddress]::Parse($Address).GetAddressBytes()
    if ($bytes.Length -ne 4) { throw "Not an IPv4 address: $Address" }
    return [uint32]((([uint32]$bytes[0]) -shl 24) -bor (([uint32]$bytes[1]) -shl 16) -bor (([uint32]$bytes[2]) -shl 8) -bor [uint32]$bytes[3])
}

function ConvertFrom-IPv4Number {
    param([Parameter(Mandatory)][uint32]$Number)
    return '{0}.{1}.{2}.{3}' -f (($Number -shr 24) -band 255), (($Number -shr 16) -band 255), (($Number -shr 8) -band 255), ($Number -band 255)
}

function ConvertTo-NormalCidr {
    param([Parameter(Mandatory)][string]$Cidr)
    $Cidr = $Cidr.Trim()
    if ($Cidr -notmatch '^(\d{1,3})\.(\d{1,3})\.(\d{1,3})\.(\d{1,3})/(\d{1,2})$') {
        throw "Invalid IPv4 CIDR: $Cidr"
    }
    $prefix = [int]$Matches[5]
    if ($prefix -lt 0 -or $prefix -gt 32) { throw "Invalid prefix length in $Cidr" }
    $octets = @([int]$Matches[1], [int]$Matches[2], [int]$Matches[3], [int]$Matches[4])
    foreach ($o in $octets) { if ($o -lt 0 -or $o -gt 255) { throw "Invalid IPv4 address: $Cidr" } }
    $ip = [uint32]((([uint32]$octets[0]) -shl 24) -bor (([uint32]$octets[1]) -shl 16) -bor (([uint32]$octets[2]) -shl 8) -bor [uint32]$octets[3])
    if ($prefix -eq 0) {
        $mask = [uint32]0
    } else {
        $mask = [uint32]((([uint64]1 -shl $prefix) - 1) -shl (32 - $prefix))
    }
    $network = $ip -band $mask
    return '{0}/{1}' -f (ConvertFrom-IPv4Number -Number $network), $prefix
}

function Read-CidrList {
    param([Parameter(Mandatory)][string]$Path)
    if (-not (Test-Path -LiteralPath $Path)) { throw "CIDR list not found: $Path" }

    # The watcher calls this every tick; reuse the parsed list until the file
    # changes (checking the file stamp is a few milliseconds).
    $item = Get-Item -LiteralPath $Path
    $stamp = '{0}|{1}' -f $item.LastWriteTimeUtc.Ticks, $item.Length
    $key = $item.FullName
    if ($script:CidrCache.ContainsKey($key) -and $script:CidrCache[$key].Stamp -eq $stamp) {
        return $script:CidrCache[$key].Cidrs
    }

    $result = New-Object System.Collections.Generic.List[string]
    $seen = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::OrdinalIgnoreCase)
    $lineNo = 0
    foreach ($raw in [System.IO.File]::ReadLines($Path)) {
        $lineNo++
        $line = $raw.Trim()
        if (-not $line -or $line.StartsWith('#')) { continue }
        try {
            $cidr = ConvertTo-NormalCidr -Cidr $line
        } catch {
            throw "line ${lineNo}: $line ($($_.Exception.Message))"
        }
        if ($seen.Add($cidr)) { $result.Add($cidr) }
    }
    if ($result.Count -eq 0) { throw "CIDR list is empty: $Path" }

    $cidrs = $result.ToArray()
    $script:CidrCache[$key] = [pscustomobject]@{ Stamp = $stamp; Cidrs = $cidrs }
    return $cidrs
}

function Get-CidrHash {
    param([Parameter(Mandatory)][AllowEmptyCollection()][string[]]$Cidrs)
    $sorted = @($Cidrs | Sort-Object -Unique)
    $text = ($sorted -join "`n") + "`n"
    $sha = [System.Security.Cryptography.SHA256]::Create()
    try {
        $bytes = [System.Text.Encoding]::UTF8.GetBytes($text)
        $hash = $sha.ComputeHash($bytes)
        return ([System.BitConverter]::ToString($hash) -replace '-', '').ToLowerInvariant()
    } finally {
        $sha.Dispose()
    }
}

function Get-MergedIPv4Ranges {
    param([Parameter(Mandatory)][string[]]$Cidrs)
    $items = New-Object System.Collections.Generic.List[object]
    foreach ($cidr in $Cidrs) {
        $parts = $cidr.Split('/')
        $prefix = [int]$parts[1]
        $start = [uint64](ConvertTo-IPv4Number -Address $parts[0])
        if ($prefix -eq 0) {
            $size = [uint64]4294967296
        } else {
            $size = [uint64][math]::Pow(2, (32 - $prefix))
        }
        $end = [uint64]($start + $size - 1)
        $items.Add([pscustomobject]@{ Start = $start; End = $end })
    }
    $sorted = @($items | Sort-Object -Property Start, End)
    $merged = New-Object System.Collections.Generic.List[object]
    foreach ($item in $sorted) {
        if ($merged.Count -gt 0 -and $item.Start -le ($merged[$merged.Count - 1].End + 1)) {
            if ($item.End -gt $merged[$merged.Count - 1].End) {
                $merged[$merged.Count - 1].End = $item.End
            }
        } else {
            $merged.Add([pscustomobject]@{ Start = $item.Start; End = $item.End })
        }
    }
    return $merged.ToArray()
}

function Test-IsVpnAdapter {
    param([Parameter(Mandatory)]$Adapter)
    $text = '{0} {1}' -f $Adapter.Name, $Adapter.InterfaceDescription
    return ($text -match '(?i)\b(amnezia|wintun|wireguard|tap-windows|openvpn|mullvad|tailscale|zerotier|vpn)\b') -or
           ($text -match '(?i)(amnezia|wintun|wireguard|tap-windows|openvpn|mullvad|tailscale|zerotier)')
}

function Get-AmneziaVpn {
    param(
        $Adapters,
        $Routes,
        $Services
    )
    if (-not $PSBoundParameters.ContainsKey('Adapters')) {
        $Adapters = @(Get-NetAdapter -ErrorAction SilentlyContinue)
    }
    if (-not $PSBoundParameters.ContainsKey('Routes')) {
        $Routes = @(Get-NetRoute -AddressFamily IPv4 -ErrorAction SilentlyContinue)
    }
    if (-not $PSBoundParameters.ContainsKey('Services')) {
        $Services = @(Get-Service -Name 'AmneziaWGTunnel$*' -ErrorAction SilentlyContinue)
    }

    $serviceRunning = @($Services | Where-Object { $_.Status -eq 'Running' }).Count -gt 0
    $candidates = @($Adapters | Where-Object {
        $_.Status -eq 'Up' -and
        -not ($_.Name -match '^(Loopback|Loopback Pseudo-Interface)') -and
        (($_.Name -eq 'AmneziaVPN') -or ($_.Name -match '(?i)amnezia') -or ($_.InterfaceDescription -match '(?i)wintun'))
    })
    if ($candidates.Count -eq 0) { return $null }

    $scored = foreach ($adapter in $candidates) {
        $adapterRoutes = @($Routes | Where-Object { $_.InterfaceIndex -eq $adapter.ifIndex })
        $splitRoutes = @($adapterRoutes | Where-Object {
            $_.DestinationPrefix -in @('0.0.0.0/0', '0.0.0.0/1', '128.0.0.0/1')
        })
        $score = 0
        if ($adapter.Name -eq 'AmneziaVPN') { $score += 100 }
        if ($adapter.InterfaceDescription -match '(?i)wintun') { $score += 50 }
        if ($splitRoutes.Count -gt 0) { $score += 20 }
        if ($serviceRunning) { $score += 10 }
        [pscustomobject]@{
            InterfaceIndex      = [int]$adapter.ifIndex
            InterfaceAlias      = [string]$adapter.Name
            InterfaceDescription= [string]$adapter.InterfaceDescription
            Score               = $score
            SplitRoutes         = $splitRoutes
        }
    }

    $best = @($scored | Sort-Object -Property Score -Descending | Select-Object -First 1)[0]
    if ($best.Score -eq 0) { return $null }
    return $best
}

function Get-InterfaceMetrics {
    $metrics = @{}
    try {
        foreach ($ipif in @(Get-NetIPInterface -AddressFamily IPv4 -ErrorAction SilentlyContinue)) {
            $metrics[[int]$ipif.InterfaceIndex] = [int]$ipif.InterfaceMetric
        }
    } catch { }
    return $metrics
}

function Get-DefaultRouteSummary {
    Initialize-Native
    foreach ($line in [AmneziaRuSplit.Native]::GetDefaultRoutes()) {
        $parts = [string]$line -split '\|'
        if ($parts.Count -ne 4) { continue }
        [pscustomobject]@{
            InterfaceIndex    = [int]$parts[0]
            NextHop           = [string]$parts[1]
            RouteMetric       = [int]$parts[2]
            DestinationPrefix = [string]$parts[3]
        }
    }
}

function Get-PhysicalGateway {
    param(
        $Adapters,
        $Routes,
        $Configs,
        $Metrics
    )
    if (-not $PSBoundParameters.ContainsKey('Adapters')) {
        $Adapters = @(Get-NetAdapter -ErrorAction SilentlyContinue)
    }
    if (-not $PSBoundParameters.ContainsKey('Routes')) {
        $Routes = @(Get-NetRoute -AddressFamily IPv4 -ErrorAction SilentlyContinue)
    }
    if (-not $PSBoundParameters.ContainsKey('Configs')) {
        $Configs = @(Get-NetIPConfiguration -ErrorAction SilentlyContinue)
    }
    if (-not $PSBoundParameters.ContainsKey('Metrics')) {
        $Metrics = Get-InterfaceMetrics
    }

    $physical = @{}
    foreach ($adapter in $Adapters) {
        if ($adapter.Status -ne 'Up') { continue }
        if ($adapter.Name -match '^(Loopback|Loopback Pseudo-Interface)') { continue }
        if (Test-IsVpnAdapter -Adapter $adapter) { continue }
        $physical[[int]$adapter.ifIndex] = $adapter
    }

    $candidates = New-Object System.Collections.Generic.List[object]
    foreach ($route in $Routes) {
        if ($route.DestinationPrefix -ne '0.0.0.0/0') { continue }
        if ($route.NextHop -eq '0.0.0.0' -or -not $route.NextHop) { continue }
        if (-not $physical.ContainsKey([int]$route.InterfaceIndex)) { continue }
        $adapter = $physical[[int]$route.InterfaceIndex]
        $idx = [int]$route.InterfaceIndex
        $ifMetric = 0
        if ($Metrics.ContainsKey($idx)) { $ifMetric = [int]$Metrics[$idx] }
        $candidates.Add([pscustomobject]@{
            InterfaceIndex = $idx
            InterfaceAlias = [string]$adapter.Name
            Gateway        = [string]$route.NextHop
            InterfaceMetric= $ifMetric
            RouteMetric    = [int]$route.RouteMetric
            EffectiveMetric= $ifMetric + [int]$route.RouteMetric
        })
    }

    if ($candidates.Count -eq 0) {
        foreach ($cfg in $Configs) {
            if (-not $cfg.IPv4DefaultGateway -or -not $cfg.IPv4DefaultGateway.NextHop) { continue }
            $idx = [int]$cfg.InterfaceIndex
            if (-not $physical.ContainsKey($idx)) { continue }
            $adapter = $physical[$idx]
            $ifMetric = 0
            if ($Metrics.ContainsKey($idx)) { $ifMetric = [int]$Metrics[$idx] }
            $candidates.Add([pscustomobject]@{
                InterfaceIndex = $idx
                InterfaceAlias = [string]$adapter.Name
                Gateway        = [string]$cfg.IPv4DefaultGateway.NextHop
                InterfaceMetric= $ifMetric
                RouteMetric    = 0
                EffectiveMetric= $ifMetric
            })
        }
    }

    if ($candidates.Count -eq 0) { return $null }
    return @($candidates | Sort-Object -Property EffectiveMetric | Select-Object -First 1)[0]
}

function Get-RoutePlan {
    param(
        [Parameter(Mandatory)][AllowEmptyCollection()][string[]]$DesiredPrefixes,
        [Parameter(Mandatory)]$ExistingRoutes,
        [Parameter(Mandatory)][string]$Gateway,
        [Parameter(Mandatory)][int]$InterfaceIndex,
        [uint32]$Metric = $script:RouteMetric,
        [AllowEmptyCollection()][string[]]$PreviousRoutes = @(),
        [string]$PreviousGateway,
        [int]$PreviousInterfaceIndex = -1,
        [switch]$SkipNormalize
    )

    $desired = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::OrdinalIgnoreCase)
    foreach ($p in $DesiredPrefixes) {
        $cidr = if ($SkipNormalize) { [string]$p } else { ConvertTo-NormalCidr -Cidr $p }
        [void]$desired.Add($cidr)
    }

    $byPrefix = @{}
    foreach ($route in $ExistingRoutes) {
        $prefix = [string]$route.DestinationPrefix
        if (-not $byPrefix.ContainsKey($prefix)) { $byPrefix[$prefix] = New-Object System.Collections.Generic.List[object] }
        $byPrefix[$prefix].Add($route)
    }

    $toAdd = New-Object System.Collections.Generic.List[string]
    $toRemove = New-Object System.Collections.Generic.List[object]
    $removeKeys = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::OrdinalIgnoreCase)
    $present = 0

    foreach ($prefix in $desired) {
        $matches = @()
        if ($byPrefix.ContainsKey($prefix)) { $matches = $byPrefix[$prefix].ToArray() }
        $oursFound = $false
        foreach ($route in $matches) {
            if (([string]$route.NextHop -eq $Gateway) -and
                ([int]$route.InterfaceIndex -eq $InterfaceIndex) -and
                ([uint32]$route.RouteMetric -eq $Metric) -and
                ([string]$route.Protocol -eq 'NetMgmt')) {
                $oursFound = $true
                break
            }
        }
        if ($oursFound) {
            $present++
            continue
        }
        $toAdd.Add($prefix)
        foreach ($route in $matches) {
            $key = '{0}|{1}|{2}|{3}' -f $route.DestinationPrefix, $route.NextHop, $route.InterfaceIndex, $route.RouteMetric
            if ($removeKeys.Add($key)) { $toRemove.Add($route) }
        }
    }

    foreach ($prefix in $PreviousRoutes) {
        if ($desired.Contains($prefix)) { continue }
        if (-not $byPrefix.ContainsKey($prefix)) { continue }
        foreach ($route in $byPrefix[$prefix]) {
            if ([int]$route.InterfaceIndex -ne $PreviousInterfaceIndex) { continue }
            if ($PreviousGateway -and [string]$route.NextHop -ne $PreviousGateway) { continue }
            if ([uint32]$route.RouteMetric -ne $Metric) { continue }
            $key = '{0}|{1}|{2}|{3}' -f $route.DestinationPrefix, $route.NextHop, $route.InterfaceIndex, $route.RouteMetric
            if ($removeKeys.Add($key)) { $toRemove.Add($route) }
        }
    }

    [pscustomobject]@{
        Desired        = @($desired)
        AlreadyPresent = $present
        ToAdd          = $toAdd.ToArray()
        ToRemove       = $toRemove.ToArray()
        HasChanges     = (($toAdd.Count + $toRemove.Count) -gt 0)
    }
}

function Remove-RouteObject {
    param([Parameter(Mandatory)]$Route)
    Initialize-Native
    $prefix = [string]$Route.DestinationPrefix
    $metric = [uint32]$Route.RouteMetric
    $ifIndex = [uint32]$Route.InterfaceIndex
    if ([string]$Route.Protocol -eq 'NetMgmt') {
        $hr = [AmneziaRuSplit.Native]::DeleteRoute($prefix, [string]$Route.NextHop, $ifIndex, $metric)
        if ($hr -eq 0 -or $hr -eq 1168) { return $true } # 1168 = ERROR_NOT_FOUND
        return $false
    }
    try {
        Remove-NetRoute -DestinationPrefix $prefix -InterfaceIndex ([int]$ifIndex) -NextHop ([string]$Route.NextHop) -Confirm:$false -ErrorAction Stop | Out-Null
        return $true
    } catch {
        return $false
    }
}

function Invoke-RouteApply {
    param(
        [Parameter(Mandatory)][string[]]$Cidrs,
        [Parameter(Mandatory)]$Gateway,
        [Parameter(Mandatory)][int]$InterfaceIndex,
        [AllowEmptyCollection()][string[]]$PreviousRoutes = @(),
        [string]$PreviousGateway,
        [int]$PreviousInterfaceIndex = -1,
        $ExistingRoutes
    )
    Initialize-Native
    if ($PSBoundParameters.ContainsKey('ExistingRoutes')) {
        $existing = @($ExistingRoutes)
    } else {
        $existing = @(Get-NetRoute -AddressFamily IPv4 -ErrorAction SilentlyContinue)
    }
    $plan = Get-RoutePlan -DesiredPrefixes $Cidrs -ExistingRoutes $existing -Gateway $Gateway.Gateway -InterfaceIndex $InterfaceIndex -Metric $script:RouteMetric -PreviousRoutes $PreviousRoutes -PreviousGateway $PreviousGateway -PreviousInterfaceIndex $PreviousInterfaceIndex -SkipNormalize

    $removed = 0
    foreach ($route in $plan.ToRemove) {
        if (Remove-RouteObject -Route $route) { $removed++ }
    }

    $added = 0
    $errors = New-Object System.Collections.Generic.List[string]
    foreach ($prefix in $plan.ToAdd) {
        $hr = [AmneziaRuSplit.Native]::AddRoute($prefix, $Gateway.Gateway, [uint32]$InterfaceIndex, $script:RouteMetric)
        if ($hr -eq 0 -or $hr -eq 5010) {
            $added++
        } else {
            $errors.Add("$prefix -> 0x{0:X8}" -f $hr)
        }
    }

    [pscustomobject]@{
        Added          = $added
        Removed        = $removed
        AlreadyPresent = $plan.AlreadyPresent
        ToAdd          = $plan.ToAdd.Count
        ToRemove       = $plan.ToRemove.Count
        Errors         = $errors.ToArray()
        HasChanges     = (($added + $removed) -gt 0)
    }
}

function Invoke-FirewallApply {
    param(
        [Parameter(Mandatory)]$Ranges,
        [Parameter(Mandatory)][string]$Hash,
        [string]$SublayerKey = $script:WfpSubLayerKey,
        [string]$MarkerKey = $script:WfpMarkerKey,
        [bool]$IncludeInbound = $true,
        [uint32[]]$DnsAddresses = @(),
        [switch]$Force,
        # Testing/verification: never install into Amnezia's own sublayer.
        [switch]$OwnOnly
    )
    Initialize-Native
    $lows = New-Object 'System.Collections.Generic.List[uint32]'
    $highs = New-Object 'System.Collections.Generic.List[uint32]'
    foreach ($r in $Ranges) {
        $lows.Add([uint32]$r.Start)
        $highs.Add([uint32]$r.End)
    }
    $result = [AmneziaRuSplit.Native]::Apply(
        [Guid]$SublayerKey,
        [Guid]$MarkerKey,
        $lows.ToArray(),
        $highs.ToArray(),
        $DnsAddresses,
        $IncludeInbound,
        [bool]$Force,
        [bool]$OwnOnly
    )
    [pscustomobject]@{
        Skipped     = $result.Skipped
        Filters     = if ($result.Skipped) { [AmneziaRuSplit.Native]::CountFilters([Guid]$SublayerKey) } else { $result.Filters }
        Ranges      = $result.Ranges
        Inbound     = $result.Inbound
        Changed     = (-not $result.Skipped)
        Hash        = $Hash
        TargetKey   = $result.TargetKey
        TargetName  = $result.TargetName
        UsedAmnezia = $result.UsedAmnezia
    }
}

function Invoke-FirewallCleanup {
    param([string]$SublayerKey = $script:WfpSubLayerKey)
    Initialize-Native
    $deleted = [AmneziaRuSplit.Native]::Cleanup([Guid]$SublayerKey)
    [pscustomobject]@{ Deleted = $deleted }
}

function Get-FirewallFilterCount {
    param([string]$SublayerKey = $script:WfpSubLayerKey)
    Initialize-Native
    return [AmneziaRuSplit.Native]::CountFilters([Guid]$SublayerKey)
}

function Test-FirewallMarker {
    param([string]$MarkerKey = $script:WfpMarkerKey)
    Initialize-Native
    return [AmneziaRuSplit.Native]::MarkerExists([Guid]$MarkerKey)
}

function Read-RuSplitState {
    param([string]$StateFile)
    if (-not $StateFile) { $StateFile = (Get-RuSplitPaths).StateFile }
    if (-not (Test-Path -LiteralPath $StateFile)) {
        return [pscustomobject]@{
            Version = 1
            CidrHash = $null
            Routes = @()
            Physical = $null
            Firewall = $null
            Dns = $null
        }
    }
    try {
        $state = Get-Content -LiteralPath $StateFile -Raw -Encoding UTF8 | ConvertFrom-Json
        foreach ($name in @('Version', 'CidrHash', 'Routes', 'Physical', 'Firewall', 'Dns', 'AppliedAt', 'Gateway', 'AmneziaSync')) {
            if (-not $state.PSObject.Properties[$name]) {
                $default = if ($name -eq 'Version') { 1 } elseif ($name -eq 'Routes') { @() } else { $null }
                $state | Add-Member -NotePropertyName $name -NotePropertyValue $default
            }
        }
        return $state
    } catch {
        return [pscustomobject]@{
            Version = 1
            CidrHash = $null
            Routes = @()
            Physical = $null
            Firewall = $null
            Dns = $null
        }
    }
}

function Save-RuSplitState {
    param([Parameter(Mandatory)]$State, [string]$StateFile)
    if (-not $StateFile) { $StateFile = (Get-RuSplitPaths).StateFile }
    $dir = Split-Path -Parent $StateFile
    if ($dir -and -not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
    $tmp = "$StateFile.tmp"
    $json = $State | ConvertTo-Json -Depth 8
    [System.IO.File]::WriteAllText($tmp, $json, (New-Object System.Text.UTF8Encoding($false)))
    Move-Item -LiteralPath $tmp -Destination $StateFile -Force
}

function Get-AmneziaRegistrySnapshot {
    $snapshot = [pscustomobject]@{
        ConfExisted     = $false
        RouteMode       = $null
        RouteModeKind   = $null
        Enabled         = $null
        EnabledKind     = $null
        HasExceptSites  = $false
        ExceptSitesKind = $null
        ExceptSitesRaw  = $null
    }
    $key = [Microsoft.Win32.Registry]::CurrentUser.OpenSubKey($script:AmneziaConfRegKey)
    if (-not $key) { return $snapshot }
    $snapshot.ConfExisted = $true
    try {
        $names = @($key.GetValueNames())
        if ($names -contains 'routeMode') {
            $snapshot.RouteMode = $key.GetValue('routeMode')
            $snapshot.RouteModeKind = [string]$key.GetValueKind('routeMode')
        }
        if ($names -contains 'sitesSplitTunnelingEnabled') {
            $snapshot.Enabled = $key.GetValue('sitesSplitTunnelingEnabled')
            $snapshot.EnabledKind = [string]$key.GetValueKind('sitesSplitTunnelingEnabled')
        }
        if ($names -contains 'ExceptSites') {
            $snapshot.HasExceptSites = $true
            $snapshot.ExceptSitesKind = [string]$key.GetValueKind('ExceptSites')
            $snapshot.ExceptSitesRaw = $key.GetValue('ExceptSites')
        }
    } finally {
        $key.Close()
    }
    return $snapshot
}

function ConvertTo-AmneziaRawBase64 {
    param([string]$Text)
    if ($null -eq $Text) { return $null }
    return [Convert]::ToBase64String([System.Text.Encoding]::Unicode.GetBytes($Text))
}

function ConvertFrom-AmneziaRawBase64 {
    param([string]$Base64)
    if (-not $Base64) { return $null }
    return [System.Text.Encoding]::Unicode.GetString([Convert]::FromBase64String($Base64))
}

function Get-AmneziaExceptSitesBytes {
    param($Snapshot)
    if (-not $Snapshot.HasExceptSites -or $null -eq $Snapshot.ExceptSitesRaw) { return $null }
    if ($Snapshot.ExceptSitesKind -eq 'Binary') { return [byte[]]$Snapshot.ExceptSitesRaw }
    return [System.Text.Encoding]::Unicode.GetBytes([string]$Snapshot.ExceptSitesRaw)
}

function Get-AmneziaBackupPath {
    return Join-Path (Get-RuSplitPaths).DataDir $script:AmneziaBackupName
}

function Sync-AmneziaSplitSettings {
    param(
        [Parameter(Mandatory)][string[]]$Cidrs,
        [string]$StateFile,
        [switch]$Force,
        [scriptblock]$Progress
    )
    Initialize-Native
    if (-not $StateFile) { $StateFile = (Get-RuSplitPaths).StateFile }
    $paths = Get-RuSplitPaths
    $backupPath = Join-Path $paths.DataDir $script:AmneziaBackupName

    if (-not (Test-Path -LiteralPath (Join-Path $env:ProgramFiles 'AmneziaVPN\AmneziaVPN.exe'))) {
        return [pscustomobject]@{ Changed = $false; Count = 0; Length = 0; Hash = $null; Running = $false; Reason = 'not-installed'; BackupPath = $backupPath }
    }

    $hash = Get-CidrHash -Cidrs $Cidrs
    Send-RuSplitProgress -Progress $Progress -Message 'Запись адресов в AmneziaVPN…'
    $snapshot = Get-AmneziaRegistrySnapshot
    $state = Read-RuSplitState -StateFile $StateFile
    $synced = $state.AmneziaSync
    $currentBytes = Get-AmneziaExceptSitesBytes -Snapshot $snapshot
    $currentLength = if ($currentBytes) { $currentBytes.Length } else { -1 }
    $modeOk = ($snapshot.RouteMode -eq 2)
    $enabledOk = ([string]$snapshot.Enabled -eq 'false')

    if (-not $Force -and $synced -and $synced.Hash -eq $hash -and [int]$synced.Length -eq $currentLength -and $modeOk -and $enabledOk) {
        Send-RuSplitProgress -Progress $Progress -Message ("AmneziaVPN: адреса уже записаны ({0})." -f $Cidrs.Count)
        return [pscustomobject]@{
            Changed = $false; Count = $Cidrs.Count; Length = $currentLength; Hash = $hash
            Running = [bool](@(Get-Process -Name 'AmneziaVPN' -ErrorAction SilentlyContinue).Count -gt 0)
            Reason = 'up-to-date'; BackupPath = $backupPath
        }
    }

    $encoded = [AmneziaRuSplit.Native]::EncodeAmneziaSites([string[]]$Cidrs)

    $backupDir = Split-Path -Parent $backupPath
    if ($backupDir -and -not (Test-Path -LiteralPath $backupDir)) {
        New-Item -ItemType Directory -Path $backupDir -Force | Out-Null
    }
    if (-not (Test-Path -LiteralPath $backupPath)) {
        $backup = [pscustomobject]@{
            Version           = 1
            Created           = (Get-Date).ToString('o')
            ConfExisted       = [bool]$snapshot.ConfExisted
            RouteMode         = $snapshot.RouteMode
            RouteModeKind     = $snapshot.RouteModeKind
            Enabled           = $snapshot.Enabled
            EnabledKind       = $snapshot.EnabledKind
            HasExceptSites    = [bool]$snapshot.HasExceptSites
            ExceptSitesKind   = $snapshot.ExceptSitesKind
            ExceptSitesBase64 = if ($currentBytes) { [Convert]::ToBase64String($currentBytes) } else { $null }
        }
        $json = $backup | ConvertTo-Json -Depth 5
        [System.IO.File]::WriteAllText($backupPath, $json, (New-Object System.Text.UTF8Encoding($false)))
    }

    $encodedBytes = [System.Text.Encoding]::Unicode.GetBytes($encoded)
    $key = [Microsoft.Win32.Registry]::CurrentUser.CreateSubKey($script:AmneziaConfRegKey)
    try {
        $key.SetValue('ExceptSites', $encodedBytes, [Microsoft.Win32.RegistryValueKind]::Binary)
        $key.SetValue('routeMode', 2, [Microsoft.Win32.RegistryValueKind]::DWord)
        # Keep the list visible in Amnezia's UI, but do not let Amnezia apply
        # thousands of exclusions itself (it becomes unresponsive). Our own
        # routes and WFP permits do the actual work.
        $key.SetValue('sitesSplitTunnelingEnabled', 'false', [Microsoft.Win32.RegistryValueKind]::String)
    } finally {
        $key.Close()
    }

    $running = [bool](@(Get-Process -Name 'AmneziaVPN' -ErrorAction SilentlyContinue).Count -gt 0)
    Send-RuSplitProgress -Progress $Progress -Message ("AmneziaVPN: {0} адресов записано в раздельное туннелирование (встроенное применение отключено)." -f $Cidrs.Count)
    if ($running) {
        Send-RuSplitProgress -Progress $Progress -Message 'AmneziaVPN запущена: перезапустите её, чтобы увидеть список адресов.'
    }

    [pscustomobject]@{
        Changed = $true; Count = $Cidrs.Count; Length = $encodedBytes.Length; Hash = $hash
        Running = $running; Reason = 'written'; BackupPath = $backupPath
    }
}

function Restore-AmneziaSplitSettings {
    param([string]$StateFile)
    $paths = Get-RuSplitPaths
    $backupPath = Join-Path $paths.DataDir $script:AmneziaBackupName
    if (-not (Test-Path -LiteralPath $backupPath)) {
        return [pscustomobject]@{ Changed = $false; Reason = 'no-backup' }
    }
    try {
        $backup = Get-Content -LiteralPath $backupPath -Raw -Encoding UTF8 | ConvertFrom-Json
    } catch {
        return [pscustomobject]@{ Changed = $false; Reason = 'bad-backup' }
    }

    $key = [Microsoft.Win32.Registry]::CurrentUser.OpenSubKey($script:AmneziaConfRegKey, $true)
    if (-not $key) {
        Remove-Item -LiteralPath $backupPath -Force -ErrorAction SilentlyContinue
        return [pscustomobject]@{ Changed = $false; Reason = 'missing-key' }
    }
    try {
        if ($backup.HasExceptSites) {
            $bytes = [Convert]::FromBase64String([string]$backup.ExceptSitesBase64)
            if ($backup.ExceptSitesKind -eq 'String') {
                $key.SetValue('ExceptSites', [System.Text.Encoding]::Unicode.GetString($bytes), [Microsoft.Win32.RegistryValueKind]::String)
            } else {
                $key.SetValue('ExceptSites', $bytes, [Microsoft.Win32.RegistryValueKind]::Binary)
            }
        } else {
            $key.DeleteValue('ExceptSites', $false)
        }

        if ($null -ne $backup.RouteMode) {
            $key.SetValue('routeMode', [int]$backup.RouteMode, [Microsoft.Win32.RegistryValueKind]::DWord)
        } else {
            $key.DeleteValue('routeMode', $false)
        }

        if ($null -ne $backup.Enabled) {
            $kind = if ($backup.EnabledKind -eq 'DWord') { [Microsoft.Win32.RegistryValueKind]::DWord } else { [Microsoft.Win32.RegistryValueKind]::String }
            $key.SetValue('sitesSplitTunnelingEnabled', $backup.Enabled, $kind)
        } else {
            $key.DeleteValue('sitesSplitTunnelingEnabled', $false)
        }
    } finally {
        $key.Close()
    }

    if (-not $backup.ConfExisted) {
        try {
            $conf = [Microsoft.Win32.Registry]::CurrentUser.OpenSubKey($script:AmneziaConfRegKey, $true)
            if ($conf) {
                if ($conf.SubKeyCount -eq 0 -and $conf.ValueCount -eq 0) {
                    $conf.Close()
                    [Microsoft.Win32.Registry]::CurrentUser.DeleteSubKey($script:AmneziaConfRegKey, $false)
                } else {
                    $conf.Close()
                }
            }
        } catch { }
    }

    Remove-Item -LiteralPath $backupPath -Force -ErrorAction SilentlyContinue
    [pscustomobject]@{ Changed = $true; Reason = 'restored' }
}

function Get-PhysicalDnsServers {
    param([Parameter(Mandatory)][int]$InterfaceIndex)
    try {
        $items = @(Get-DnsClientServerAddress -InterfaceIndex $InterfaceIndex -AddressFamily IPv4 -ErrorAction Stop)
        $servers = @()
        foreach ($item in $items) { $servers += @($item.ServerAddresses) }
        return @($servers | Where-Object { $_ -and $_ -notmatch '^127\.' } | Select-Object -Unique)
    } catch {
        return @()
    }
}

function Test-DnsResolution {
    param([string]$Server)
    try {
        if ($Server) {
            Resolve-DnsName -Name 'example.com' -Type A -Server $Server -DnsOnly -QuickTimeout -ErrorAction Stop | Out-Null
        } else {
            Resolve-DnsName -Name 'example.com' -Type A -DnsOnly -QuickTimeout -ErrorAction Stop | Out-Null
        }
        return $true
    } catch {
        return $false
    }
}

function Invoke-DnsFallback {
    param(
        [Parameter(Mandatory)]$Physical,
        $State,
        [string]$StateFile,
        [switch]$SkipDns
    )
    if ($SkipDns) { return [pscustomobject]@{ Changed = $false; Applied = $false; Restored = $false } }

    $idx = [int]$Physical.InterfaceIndex
    $fallback = @('1.1.1.1', '1.0.0.1')

    if ($State.Dns -and $State.Dns.Changed) {
        # DNS was already switched by us. Keep it while the VPN is up; it is
        # restored by Invoke-RuSplitCleanup when the VPN goes down or on uninstall.
        return [pscustomobject]@{ Changed = $false; Applied = $false; Restored = $false }
    }

    if (Test-DnsResolution) { return [pscustomobject]@{ Changed = $false; Applied = $false; Restored = $false } }
    if (-not (Test-DnsResolution -Server '1.1.1.1')) { return [pscustomobject]@{ Changed = $false; Applied = $false; Restored = $false } }

    $original = @(Get-PhysicalDnsServers -InterfaceIndex $idx)
    try {
        Set-DnsClientServerAddress -InterfaceIndex $idx -ServerAddresses $fallback -ErrorAction Stop
        Clear-DnsClientCache -ErrorAction SilentlyContinue
        if (Test-DnsResolution) {
            return [pscustomobject]@{ Changed = $true; Applied = $true; Restored = $false; Original = $original }
        }
        if ($original.Count -gt 0) {
            Set-DnsClientServerAddress -InterfaceIndex $idx -ServerAddresses $original -ErrorAction SilentlyContinue
        }
        Clear-DnsClientCache -ErrorAction SilentlyContinue
    } catch { }
    return [pscustomobject]@{ Changed = $false; Applied = $false; Restored = $false }
}

function Invoke-RuSplitCleanup {
    param(
        [string]$StateFile,
        [string]$LogFile,
        [switch]$KeepDns,
        [switch]$RestoreAmnezia,
        [scriptblock]$Progress
    )
    $state = Read-RuSplitState -StateFile $StateFile
    $changed = $false

    Send-RuSplitProgress -Progress $Progress -Message 'Удаление маршрутов…'
    if ($state.Routes -and $state.Routes.Count -gt 0 -and $state.Physical) {
        $existing = @(Get-NetRoute -AddressFamily IPv4 -ErrorAction SilentlyContinue)
        $previous = @($state.Routes)
        $plan = Get-RoutePlan -DesiredPrefixes @() -ExistingRoutes $existing -Gateway $state.Physical.Gateway -InterfaceIndex ([int]$state.Physical.InterfaceIndex) -Metric $script:RouteMetric -PreviousRoutes $previous -PreviousGateway $state.Physical.Gateway -PreviousInterfaceIndex ([int]$state.Physical.InterfaceIndex)
        foreach ($route in $plan.ToRemove) {
            if (Remove-RouteObject -Route $route) { $changed = $true }
        }
        Send-RuSplitProgress -Progress $Progress -Message ("Маршруты удалены: {0}." -f $plan.ToRemove.Count)
    }

    Send-RuSplitProgress -Progress $Progress -Message 'Удаление WFP-фильтров…'
    if ($state.Firewall -and $state.Firewall.Installed) {
        $sub = if ($state.Firewall.SublayerKey) { [string]$state.Firewall.SublayerKey } else { $script:WfpSubLayerKey }
        try {
            $r = Invoke-FirewallCleanup -SublayerKey $sub
            if ($r.Deleted -gt 0) { $changed = $true }
            Send-RuSplitProgress -Progress $Progress -Message ("WFP-фильтры удалены: {0}." -f $r.Deleted)
        } catch {
            Write-RuSplitLog -Message "Firewall cleanup failed: $($_.Exception.Message)" -Level WARN -LogFile $LogFile
        }
    }

    if (-not $KeepDns -and $state.Dns -and $state.Dns.Changed) {
        $idx = [int]$state.Dns.InterfaceIndex
        $fallback = @('1.1.1.1', '1.0.0.1')
        $current = @(Get-PhysicalDnsServers -InterfaceIndex $idx)
        $isOurs = ($current.Count -gt 0) -and -not (@($current | Where-Object { $_ -notin $fallback }).Count -gt 0)
        if ($isOurs -and $state.Dns.Original.Count -gt 0) {
            try {
                Set-DnsClientServerAddress -InterfaceIndex $idx -ServerAddresses $state.Dns.Original -ErrorAction Stop
                Clear-DnsClientCache -ErrorAction SilentlyContinue
                $changed = $true
            } catch { }
        }
    }

    if ($RestoreAmnezia -and ($state.AmneziaSync -or (Test-Path -LiteralPath (Get-AmneziaBackupPath)))) {
        Send-RuSplitProgress -Progress $Progress -Message 'Восстановление настроек AmneziaVPN…'
        try {
            $restored = Restore-AmneziaSplitSettings -StateFile $StateFile
            if ($restored.Changed) {
                $changed = $true
                $state.AmneziaSync = $null
                Send-RuSplitProgress -Progress $Progress -Message 'AmneziaVPN: предыдущие настройки раздельного туннелирования восстановлены.'
            }
        } catch {
            Write-RuSplitLog -Message "AmneziaVPN settings restore failed: $($_.Exception.Message)" -Level WARN -LogFile $LogFile
        }
    }

    if ($changed) {
        $state.Routes = @()
        if ($state.Firewall) { $state.Firewall.Installed = $false }
        if ($state.Dns) { $state.Dns.Changed = $false }
        if ($state.AmneziaSync) { $state.AmneziaSync = $null }
        Save-RuSplitState -State $state -StateFile $StateFile
    }
    [pscustomobject]@{ Changed = $changed }
}

function Invoke-RuSplitOnce {
    param(
        [string]$CidrFile,
        [string]$StateFile,
        [string]$LogFile,
        [switch]$Force,
        [switch]$SkipDns,
        [switch]$SkipFirewall,
        [switch]$AllowSmallList,
        [int]$VpnInterfaceIndex = -1,
        [string]$PhysicalGateway,
        [int]$PhysicalInterfaceIndex = -1,
        [string]$SublayerKey,
        [string]$MarkerKey,
        [scriptblock]$Progress,
        [switch]$SkipAmneziaSync
    )
    $paths = Get-RuSplitPaths
    if (-not $CidrFile) { $CidrFile = $paths.DataFile }
    if (-not $StateFile) { $StateFile = $paths.StateFile }
    if (-not $LogFile) { $LogFile = $paths.LogFile }
    if (-not $SublayerKey) { $SublayerKey = $script:WfpSubLayerKey }
    if (-not $MarkerKey) { $MarkerKey = $script:WfpMarkerKey }

    $state = Read-RuSplitState -StateFile $StateFile
    $cidrs = @(Read-CidrList -Path $CidrFile)
    if (-not $AllowSmallList -and $cidrs.Count -lt 1000) {
        throw "Suspiciously few CIDRs: $($cidrs.Count)"
    }
    $hash = Get-CidrHash -Cidrs $cidrs

    Send-RuSplitProgress -Progress $Progress -Message 'Проверка подключения AmneziaVPN…'
    $vpn = $null
    $adapters = $null
    $routeSummary = $null
    $interfaceMetrics = $null
    if ($VpnInterfaceIndex -ge 0) {
        $vpn = [pscustomobject]@{ InterfaceIndex = $VpnInterfaceIndex; InterfaceAlias = 'override'; InterfaceDescription = 'override'; Score = 100 }
    } elseif (-not $Force) {
        Initialize-Native
        $adapters = @(Get-NetAdapter -ErrorAction SilentlyContinue)
        $routeSummary = @(Get-DefaultRouteSummary)
        $services = @(Get-Service -Name 'AmneziaWGTunnel$*' -ErrorAction SilentlyContinue)
        $interfaceMetrics = Get-InterfaceMetrics
        $vpn = Get-AmneziaVpn -Adapters $adapters -Routes $routeSummary -Services $services
    }

    if (-not $vpn -and -not $Force) {
        Send-RuSplitProgress -Progress $Progress -Message 'VPN не подключён: применять маршруты нечего.'

        # The split-tunneling list in AmneziaVPN is useful even while the VPN is
        # down (the user can see the addresses). Keep it in sync here too.
        if (-not $SkipAmneziaSync) {
            try {
                $idleSync = Sync-AmneziaSplitSettings -Cidrs $cidrs -StateFile $StateFile -Progress $Progress
                if ($idleSync -and $idleSync.Changed) {
                    $state.AmneziaSync = [pscustomobject]@{
                        Hash = $idleSync.Hash
                        Count = [int]$idleSync.Count
                        Length = [int]$idleSync.Length
                    }
                    Save-RuSplitState -State $state -StateFile $StateFile
                }
            } catch {
                Write-RuSplitLog -Message "AmneziaVPN settings sync failed: $($_.Exception.Message)" -Level WARN -LogFile $LogFile
            }
        }

        $wasActive = ($state.Routes -and $state.Routes.Count -gt 0) -or ($state.Firewall -and $state.Firewall.Installed) -or ($state.Dns -and $state.Dns.Changed)
        if ($wasActive) {
            Invoke-RuSplitCleanup -StateFile $StateFile -LogFile $LogFile -Progress $Progress | Out-Null
            Write-RuSplitLog -Message 'VPN is down: removed split routes and firewall filters.' -LogFile $LogFile
            return [pscustomobject]@{ Vpn = $false; Changed = $true; Reason = 'cleanup'; Routes = 0; Filters = 0 }
        }
        return [pscustomobject]@{ Vpn = $false; Changed = $false; Reason = 'vpn-down'; Routes = 0; Filters = 0 }
    }
    if ($vpn) {
        Send-RuSplitProgress -Progress $Progress -Message ("VPN подключён: {0} (интерфейс {1})." -f $vpn.InterfaceAlias, $vpn.InterfaceIndex)
    }

    Send-RuSplitProgress -Progress $Progress -Message 'Поиск физического шлюза…'
    $physical = $null
    if ($PhysicalGateway -and $PhysicalInterfaceIndex -ge 0) {
        $physical = [pscustomobject]@{
            InterfaceIndex = $PhysicalInterfaceIndex
            InterfaceAlias = 'override'
            Gateway = $PhysicalGateway
            InterfaceMetric = 0
            RouteMetric = 0
            EffectiveMetric = 0
        }
    } else {
        Initialize-Native
        if ($null -eq $adapters) { $adapters = @(Get-NetAdapter -ErrorAction SilentlyContinue) }
        if ($null -eq $routeSummary) { $routeSummary = @(Get-DefaultRouteSummary) }
        if ($null -eq $interfaceMetrics) { $interfaceMetrics = Get-InterfaceMetrics }
        $physical = Get-PhysicalGateway -Adapters $adapters -Routes $routeSummary -Configs @() -Metrics $interfaceMetrics
        if (-not $physical) {
            # Rare: no default route in the table, fall back to CIM configuration.
            $physical = Get-PhysicalGateway -Adapters $adapters -Routes $routeSummary -Metrics $interfaceMetrics
        }
    }
    if (-not $physical) {
        Send-RuSplitProgress -Progress $Progress -Message 'Физический шлюз не найден.'
        Write-RuSplitLog -Message 'No physical default gateway found; cannot install split routes.' -Level WARN -LogFile $LogFile
        return [pscustomobject]@{ Vpn = [bool]$vpn; Changed = $false; Reason = 'no-gateway'; Routes = 0; Filters = 0 }
    }
    Send-RuSplitProgress -Progress $Progress -Message ("Физический шлюз: {0} ({1})." -f $physical.Gateway, $physical.InterfaceAlias)

    $previousRoutes = @()
    $previousGateway = $null
    $previousIndex = -1
    if ($state.Routes) { $previousRoutes = @($state.Routes) }
    if ($state.Physical) {
        $previousGateway = [string]$state.Physical.Gateway
        $previousIndex = [int]$state.Physical.InterfaceIndex
    }

    Send-RuSplitProgress -Progress $Progress -Message 'Применение маршрутов…'
    $routeResult = $null
    $fastRouteCheck = ($state.CidrHash -eq $hash) -and
        $state.Physical -and
        ([int]$state.Physical.InterfaceIndex -eq [int]$physical.InterfaceIndex) -and
        ([string]$state.Physical.Gateway -eq [string]$physical.Gateway) -and
        ($previousRoutes.Count -eq $cidrs.Count)
    $presentCount = -1
    if ($fastRouteCheck) {
        $presentCount = [AmneziaRuSplit.Native]::CountOurRoutes([string[]]$cidrs, [uint32]$physical.InterfaceIndex, [string]$physical.Gateway)
    }
    if ($presentCount -eq $cidrs.Count) {
        $routeResult = [pscustomobject]@{
            Added = 0; Removed = 0; AlreadyPresent = $cidrs.Count
            ToAdd = 0; ToRemove = 0; Errors = @(); HasChanges = $false
        }
    } else {
        $existingRoutes = @(Get-NetRoute -AddressFamily IPv4 -ErrorAction SilentlyContinue)
        $routeResult = Invoke-RouteApply -Cidrs $cidrs -Gateway $physical -InterfaceIndex ([int]$physical.InterfaceIndex) -PreviousRoutes $previousRoutes -PreviousGateway $previousGateway -PreviousInterfaceIndex $previousIndex -ExistingRoutes $existingRoutes
    }
    if ($routeResult.Errors.Count -gt 0) {
        Write-RuSplitLog -Message ("Route errors: " + ($routeResult.Errors -join '; ')) -Level WARN -LogFile $LogFile
    }
    if ($routeResult.HasChanges) {
        Send-RuSplitProgress -Progress $Progress -Message ("Маршруты: добавлено {0}, удалено {1}." -f $routeResult.Added, $routeResult.Removed)
    } else {
        Send-RuSplitProgress -Progress $Progress -Message ("Маршруты уже на месте: {0}." -f $routeResult.AlreadyPresent)
    }

    $ranges = @(Get-MergedIPv4Ranges -Cidrs $cidrs)
    $dnsAddresses = New-Object System.Collections.Generic.List[uint32]
    foreach ($ip in @('1.1.1.1', '1.0.0.1')) {
        $dnsAddresses.Add((ConvertTo-IPv4Number -Address $ip))
    }
    $physicalDns = @(Get-PhysicalDnsServers -InterfaceIndex ([int]$physical.InterfaceIndex))
    foreach ($ip in $physicalDns) {
        if ($ip -match '^\d{1,3}(\.\d{1,3}){3}$') { $dnsAddresses.Add((ConvertTo-IPv4Number -Address $ip)) }
    }
    $rangeKeys = @($ranges | ForEach-Object { '{0}-{1}' -f $_.Start, $_.End })
    $fwComponents = @($rangeKeys)
    $fwComponents += 'dns=' + (($dnsAddresses | Sort-Object) -join ',')
    $fwComponents += 'inbound=true'
    $firewallHash = Get-CidrHash -Cidrs $fwComponents
    $firewallResult = [pscustomobject]@{ Changed = $false; Filters = 0; Skipped = $true; Hash = $firewallHash }
    if (-not $SkipFirewall) {
        Send-RuSplitProgress -Progress $Progress -Message 'Применение WFP-фильтров…'
        $forceRebuild = $true
        if ($state.Firewall -and $state.Firewall.Installed -and $state.Firewall.Hash -eq $firewallHash) { $forceRebuild = $false }
        try {
            $firewallResult = Invoke-FirewallApply -Ranges $ranges -Hash $firewallHash -SublayerKey $SublayerKey -MarkerKey $MarkerKey -DnsAddresses $dnsAddresses.ToArray() -Force:$forceRebuild
        } catch {
            Write-RuSplitLog -Message "Firewall apply failed: $($_.Exception.Message)" -Level ERROR -LogFile $LogFile
            throw
        }
        if ($firewallResult.Changed) {
            Send-RuSplitProgress -Progress $Progress -Message ("WFP: {0} фильтров в слое {1}." -f $firewallResult.Filters, $firewallResult.TargetName)
        } else {
            Send-RuSplitProgress -Progress $Progress -Message ("WFP: без изменений ({0} фильтров)." -f $firewallResult.Filters)
        }
    }

    Send-RuSplitProgress -Progress $Progress -Message 'Проверка DNS…'
    $dnsResult = [pscustomobject]@{ Changed = $false; Applied = $false; Restored = $false }
    if (-not $SkipDns) {
        $dnsResult = Invoke-DnsFallback -Physical $physical -State $state -StateFile $StateFile -SkipDns:$false
    }
    if ($dnsResult.Applied) {
        Send-RuSplitProgress -Progress $Progress -Message 'DNS: переключён на 1.1.1.1 / 1.0.0.1.'
    } else {
        Send-RuSplitProgress -Progress $Progress -Message 'DNS в порядке.'
    }

    $amneziaSync = $null
    if (-not $SkipAmneziaSync) {
        try {
            $amneziaSync = Sync-AmneziaSplitSettings -Cidrs $cidrs -StateFile $StateFile -Progress $Progress
        } catch {
            Write-RuSplitLog -Message "AmneziaVPN settings sync failed: $($_.Exception.Message)" -Level WARN -LogFile $LogFile
            Send-RuSplitProgress -Progress $Progress -Message ('AmneziaVPN: не удалось записать настройки: ' + $_.Exception.Message)
        }
    }

    $newState = [pscustomobject]@{
        Version = 1
        CidrHash = $hash
        AppliedAt = (Get-Date).ToString('o')
        Python = $null
        Gateway = $physical.Gateway
        Physical = [pscustomobject]@{
            InterfaceIndex = [int]$physical.InterfaceIndex
            InterfaceAlias = [string]$physical.InterfaceAlias
            Gateway = [string]$physical.Gateway
        }
        Routes = @($cidrs)
        Firewall = if ($SkipFirewall) {
            $state.Firewall
        } else {
            [pscustomobject]@{
                Installed = (-not $firewallResult.Skipped)
                Hash = $firewallHash
                Filters = [int]$firewallResult.Filters
                Ranges = $ranges.Count
                SublayerKey = $firewallResult.TargetKey
                TargetName = $firewallResult.TargetName
                UsedAmnezia = [bool]$firewallResult.UsedAmnezia
                MarkerKey = $MarkerKey
                IncludeInbound = $true
            }
        }
        Dns = if ($dnsResult.Applied) {
            [pscustomobject]@{
                Changed = $true
                InterfaceIndex = [int]$physical.InterfaceIndex
                Original = @($dnsResult.Original)
                Applied = @('1.1.1.1', '1.0.0.1')
            }
        } elseif ($state.Dns) {
            $state.Dns
        } else {
            $null
        }
        AmneziaSync = if ($amneziaSync) {
            [pscustomobject]@{
                Hash = $amneziaSync.Hash
                Count = [int]$amneziaSync.Count
                Length = [int]$amneziaSync.Length
            }
        } elseif ($state.AmneziaSync) {
            $state.AmneziaSync
        } else {
            $null
        }
    }

    $changed = $routeResult.HasChanges -or $firewallResult.Changed -or $dnsResult.Changed -or [bool]($amneziaSync -and $amneziaSync.Changed)
    if ($changed -or -not (Test-Path -LiteralPath $StateFile)) {
        Save-RuSplitState -State $newState -StateFile $StateFile
    }
    if ($routeResult.HasChanges) {
        Write-RuSplitLog -Message ("Routes: {0} added, {1} removed, {2} already present (gateway {3})." -f $routeResult.Added, $routeResult.Removed, $routeResult.AlreadyPresent, $physical.Gateway) -LogFile $LogFile
    }
    if ($firewallResult.Changed) {
        Write-RuSplitLog -Message ("Firewall: {0} WFP permits installed into {1} ({2} ranges)." -f $firewallResult.Filters, $firewallResult.TargetName, $firewallResult.Ranges) -LogFile $LogFile
    }
    if ($dnsResult.Applied) {
        Write-RuSplitLog -Message 'DNS: switched the physical adapter to 1.1.1.1/1.0.0.1.' -LogFile $LogFile
    }
    if ($amneziaSync -and $amneziaSync.Changed) {
        Write-RuSplitLog -Message ("AmneziaVPN: {0} split-tunneling addresses written to the registry." -f $amneziaSync.Count) -LogFile $LogFile
    }

    [pscustomobject]@{
        Vpn = [bool]$vpn
        Changed = $changed
        Reason = 'applied'
        Gateway = $physical.Gateway
        InterfaceIndex = [int]$physical.InterfaceIndex
        Routes = $cidrs.Count
        Ranges = $ranges.Count
        Filters = [int]$firewallResult.Filters
        RouteAdded = [int]$routeResult.Added
        RouteRemoved = [int]$routeResult.Removed
        RoutePresent = [int]$routeResult.AlreadyPresent
        DnsApplied = [bool]$dnsResult.Applied
        AmneziaSynced = [bool]($amneziaSync -and $amneziaSync.Changed)
        AmneziaCount = if ($amneziaSync) { [int]$amneziaSync.Count } else { 0 }
        AmneziaRunning = [bool]($amneziaSync -and $amneziaSync.Running)
    }
}

function Watch-RuSplit {
    param(
        [string]$CidrFile,
        [string]$StateFile,
        [string]$LogFile,
        [int]$IntervalSeconds = 10,
        [switch]$SkipDns,
        [switch]$SkipFirewall,
        [switch]$SkipAmneziaSync
    )
    if ($IntervalSeconds -lt 1) { $IntervalSeconds = 10 }
    Write-RuSplitLog -Message "Watcher started (interval ${IntervalSeconds}s)." -LogFile $LogFile
    while ($true) {
        try {
            Invoke-RuSplitOnce -CidrFile $CidrFile -StateFile $StateFile -LogFile $LogFile -SkipDns:$SkipDns -SkipFirewall:$SkipFirewall -SkipAmneziaSync:$SkipAmneziaSync | Out-Null
        } catch {
            Write-RuSplitLog -Message "Apply failed: $($_.Exception.Message)" -Level ERROR -LogFile $LogFile
        }
        Start-Sleep -Seconds $IntervalSeconds
    }
}

function Test-RuSplitStatus {
    param(
        [string]$CidrFile,
        [string]$StateFile,
        [string]$LogFile,
        [string]$SublayerKey = $script:WfpSubLayerKey,
        [string]$MarkerKey = $script:WfpMarkerKey
    )
    $paths = Get-RuSplitPaths
    if (-not $CidrFile) { $CidrFile = $paths.DataFile }
    if (-not $StateFile) { $StateFile = $paths.StateFile }
    if (-not $LogFile) { $LogFile = $paths.LogFile }

    $vpn = Get-AmneziaVpn
    $physical = Get-PhysicalGateway
    $cidrs = @()
    if (Test-Path -LiteralPath $CidrFile) { $cidrs = @(Read-CidrList -Path $CidrFile) }
    $filterCount = 0
    $marker = $false
    try {
        $filterCount = Get-FirewallFilterCount -SublayerKey $SublayerKey
        $marker = Test-FirewallMarker -MarkerKey $MarkerKey
    } catch { }
    [pscustomobject]@{
        Vpn            = $vpn
        Physical       = $physical
        Cidrs          = $cidrs.Count
        CidrHash       = if ($cidrs.Count -gt 0) { Get-CidrHash -Cidrs $cidrs } else { $null }
        FirewallFilters= $filterCount
        FirewallMarker = $marker
        State          = (Read-RuSplitState -StateFile $StateFile)
        Dns            = if ($physical) { @(Get-PhysicalDnsServers -InterfaceIndex ([int]$physical.InterfaceIndex)) } else { @() }
        DnsWorks       = (Test-DnsResolution)
    }
}

function Get-RuSplitSnapshot {
    param(
        [string]$CidrFile,
        [string]$StateFile
    )
    Initialize-Native
    $paths = Get-RuSplitPaths
    if (-not $CidrFile) { $CidrFile = $paths.DataFile }
    if (-not $StateFile) { $StateFile = $paths.StateFile }

    $state = Read-RuSplitState -StateFile $StateFile
    $adapters = @(Get-NetAdapter -ErrorAction SilentlyContinue)
    $summary = @(Get-DefaultRouteSummary)
    $services = @(Get-Service -Name 'AmneziaWGTunnel$*' -ErrorAction SilentlyContinue)
    $metrics = Get-InterfaceMetrics
    $vpn = Get-AmneziaVpn -Adapters $adapters -Routes $summary -Services $services
    $physical = Get-PhysicalGateway -Adapters $adapters -Routes $summary -Configs @() -Metrics $metrics

    $cidrs = @()
    if (Test-Path -LiteralPath $CidrFile) { $cidrs = @(Read-CidrList -Path $CidrFile) }
    $present = 0
    if ($physical -and $cidrs.Count -gt 0) {
        $present = [AmneziaRuSplit.Native]::CountOurRoutes([string[]]$cidrs, [uint32]$physical.InterfaceIndex, [string]$physical.Gateway)
    }

    [pscustomobject]@{
        Vpn           = $vpn
        Physical      = $physical
        Cidrs         = $cidrs.Count
        RoutesPresent = $present
        Filters       = (Get-FirewallFilterCount)
        Marker        = (Test-FirewallMarker)
        TargetName    = if ($state.Firewall) { [string]$state.Firewall.TargetName } else { $null }
        State         = $state
    }
}

Export-ModuleMember -Function `
    Initialize-Native, Get-RuSplitPaths, Write-RuSplitLog, ConvertTo-IPv4Number, ConvertFrom-IPv4Number, `
    ConvertTo-NormalCidr, Read-CidrList, Get-CidrHash, Get-MergedIPv4Ranges, Test-IsVpnAdapter, `
    Get-AmneziaVpn, Get-PhysicalGateway, Get-DefaultRouteSummary, Get-RoutePlan, Invoke-RouteApply, Invoke-FirewallApply, `
    Invoke-FirewallCleanup, Get-FirewallFilterCount, Test-FirewallMarker, Read-RuSplitState, `
    Save-RuSplitState, Get-PhysicalDnsServers, Test-DnsResolution, Invoke-DnsFallback, `
    Invoke-RuSplitCleanup, Invoke-RuSplitOnce, Watch-RuSplit, Test-RuSplitStatus, Get-RuSplitSnapshot
