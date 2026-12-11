// AMD Display Library (ADL) - ponte SOMENTE LEITURA para PowerShell.
// Fonte da API: AMD GPUOpen ADL SDK (adl_sdk.h / adl_defines.h / adl_structures.h).
// Usa apenas funções públicas documentadas:
//   ADL2_Main_Control_Create / ADL2_Main_Control_Destroy
//   ADL2_Adapter_NumberOfAdapters_Get / ADL2_Adapter_AdapterInfo_Get
//   ADL2_New_QueryPMLogData_Get  (telemetria de sensores: clocks, temperaturas, energia, ventoinha)
// Nenhuma função de escrita (Overdrive) é exposta aqui: o ajuste de GPUs AMD é feito pelo
// AMD Software: Adrenalin Edition (ver README, classificação EXTERNAL TOOL REQUIRED).
using System;
using System.Collections.Generic;
using System.Runtime.InteropServices;
using System.Text;

namespace WOWin32.AMD
{
    public class AdlAdapter
    {
        public int Index;
        public int BusNumber;
        public int VendorId;
        public string Name;
        public string Udid;
        public bool PmLogSupported;
    }

    public static class Adl
    {
        private const int ADL_OK = 0;
        private const int AdapterInfoSize = 1572;   // sizeof(AdapterInfo) com strings de 256 bytes
        public const int PmLogMaxSensors = 256;

        [UnmanagedFunctionPointer(CallingConvention.StdCall)]
        private delegate IntPtr ADL_Main_Memory_Alloc(int size);

        private static readonly ADL_Main_Memory_Alloc AllocCallback = AllocImpl;
        private static IntPtr AllocImpl(int size) { return Marshal.AllocHGlobal(size); }

        [DllImport("atiadlxx.dll", CallingConvention = CallingConvention.Cdecl)]
        private static extern int ADL2_Main_Control_Create(ADL_Main_Memory_Alloc callback, int enumConnectedAdapters, out IntPtr context);

        [DllImport("atiadlxx.dll", CallingConvention = CallingConvention.Cdecl)]
        private static extern int ADL2_Main_Control_Destroy(IntPtr context);

        [DllImport("atiadlxx.dll", CallingConvention = CallingConvention.Cdecl)]
        private static extern int ADL2_Adapter_NumberOfAdapters_Get(IntPtr context, out int count);

        [DllImport("atiadlxx.dll", CallingConvention = CallingConvention.Cdecl)]
        private static extern int ADL2_Adapter_AdapterInfo_Get(IntPtr context, IntPtr info, int inputSize);

        [DllImport("atiadlxx.dll", CallingConvention = CallingConvention.Cdecl)]
        private static extern int ADL2_New_QueryPMLogData_Get(IntPtr context, int adapterIndex, IntPtr output);

        [DllImport("kernel32.dll", SetLastError = true, CharSet = CharSet.Unicode)]
        private static extern IntPtr LoadLibrary(string fileName);

        public static string LastError = "";

        public static bool IsAvailable()
        {
            try { return LoadLibrary("atiadlxx.dll") != IntPtr.Zero; } catch { return false; }
        }

        private static string ReadAnsi(IntPtr basePtr, int offset, int max)
        {
            byte[] b = new byte[max];
            Marshal.Copy(IntPtr.Add(basePtr, offset), b, 0, max);
            int n = Array.IndexOf(b, (byte)0);
            if (n < 0) n = max;
            return Encoding.Default.GetString(b, 0, n).Trim();
        }

        // Lista adaptadores físicos AMD (sem duplicatas por saída de vídeo).
        public static AdlAdapter[] GetAdapters()
        {
            List<AdlAdapter> list = new List<AdlAdapter>();
            IntPtr ctx = IntPtr.Zero;
            try
            {
                int r = ADL2_Main_Control_Create(AllocCallback, 1, out ctx);
                if (r != ADL_OK) { LastError = "ADL2_Main_Control_Create=" + r; return list.ToArray(); }
                int count;
                r = ADL2_Adapter_NumberOfAdapters_Get(ctx, out count);
                if (r != ADL_OK || count <= 0) { LastError = "NumberOfAdapters=" + r; return list.ToArray(); }
                IntPtr buf = Marshal.AllocHGlobal(AdapterInfoSize * count);
                try
                {
                    for (int i = 0; i < AdapterInfoSize * count; i++) Marshal.WriteByte(buf, i, 0);
                    r = ADL2_Adapter_AdapterInfo_Get(ctx, buf, AdapterInfoSize * count);
                    if (r != ADL_OK) { LastError = "AdapterInfo_Get=" + r; return list.ToArray(); }
                    HashSet<int> seenBus = new HashSet<int>();
                    for (int i = 0; i < count; i++)
                    {
                        IntPtr p = IntPtr.Add(buf, i * AdapterInfoSize);
                        int index = Marshal.ReadInt32(p, 4);
                        int bus = Marshal.ReadInt32(p, 264);
                        int vendor = Marshal.ReadInt32(p, 276);
                        string name = ReadAnsi(p, 280, 256);
                        if (vendor != 1002 && vendor != 0x1002) continue;
                        if (seenBus.Contains(bus)) continue;
                        seenBus.Add(bus);
                        AdlAdapter a = new AdlAdapter();
                        a.Index = index; a.BusNumber = bus; a.VendorId = vendor; a.Name = name; a.Udid = ReadAnsi(p, 8, 256);
                        int[][] s = QueryPmLog(ctx, index);
                        a.PmLogSupported = s != null;
                        list.Add(a);
                    }
                }
                finally { Marshal.FreeHGlobal(buf); }
            }
            catch (Exception ex) { LastError = ex.GetType().Name + ": " + ex.Message; }
            finally { if (ctx != IntPtr.Zero) ADL2_Main_Control_Destroy(ctx); }
            return list.ToArray();
        }

        private static int[][] QueryPmLog(IntPtr ctx, int adapterIndex)
        {
            int size = 4 + PmLogMaxSensors * 8;   // ADLPMLogDataOutput { int size; ADLSingleSensorData sensors[256]; }
            IntPtr buf = Marshal.AllocHGlobal(size);
            try
            {
                for (int i = 0; i < size; i++) Marshal.WriteByte(buf, i, 0);
                Marshal.WriteInt32(buf, 0, size);
                int r;
                try { r = ADL2_New_QueryPMLogData_Get(ctx, adapterIndex, buf); }
                catch (EntryPointNotFoundException) { LastError = "ADL2_New_QueryPMLogData_Get ausente no driver"; return null; }
                if (r != ADL_OK) { LastError = "QueryPMLogData=" + r; return null; }
                int[][] result = new int[PmLogMaxSensors][];
                for (int i = 0; i < PmLogMaxSensors; i++)
                {
                    int supported = Marshal.ReadInt32(buf, 4 + i * 8);
                    int value = Marshal.ReadInt32(buf, 4 + i * 8 + 4);
                    result[i] = new int[] { supported, value };
                }
                return result;
            }
            finally { Marshal.FreeHGlobal(buf); }
        }

        // Retorna pares [suportado, valor] indexados pelo enum ADL_PMLOG_SENSORS, ou null.
        public static int[][] ReadSensors(int adapterIndex)
        {
            IntPtr ctx = IntPtr.Zero;
            try
            {
                int r = ADL2_Main_Control_Create(AllocCallback, 1, out ctx);
                if (r != ADL_OK) { LastError = "ADL2_Main_Control_Create=" + r; return null; }
                return QueryPmLog(ctx, adapterIndex);
            }
            catch (Exception ex) { LastError = ex.GetType().Name + ": " + ex.Message; return null; }
            finally { if (ctx != IntPtr.Zero) ADL2_Main_Control_Destroy(ctx); }
        }
    }
}
