// NVIDIA Management Library (NVML) - ponte para PowerShell.
// Referência: NVML API Reference Guide (nvml.h), distribuída com o driver NVIDIA
// (C:\Windows\System32\nvml.dll nos drivers DCH; antigo: C:\Program Files\NVIDIA Corporation\NVSMI\nvml.dll).
//
// Somente funções PÚBLICAS e documentadas do nvml.h são usadas:
//   leitura : nome, UUID, PCI, temperatura, potência, limites de potência, clocks, utilização,
//             memória, ventoinhas, motivos de redução de clock (throttle), offsets V/F e seus limites.
//   escrita : nvmlDeviceSetPowerManagementLimit, nvmlDeviceSetGpcClkVfOffset, nvmlDeviceSetMemClkVfOffset,
//             nvmlDeviceSetGpuLockedClocks/ResetGpuLockedClocks, nvmlDeviceSetFanSpeed_v2/SetDefaultFanSpeed_v2,
//             nvmlDeviceSetTemperatureThreshold (limite acústico).
// NÃO há funções de tensão: NVML não expõe controle de tensão, e esta ferramenta nunca altera tensão.
// Cada função retorna o código nvmlReturn_t; funções ausentes em drivers antigos retornam 13
// (NVML_ERROR_FUNCTION_NOT_FOUND), permitindo detectar a capacidade real de leitura/escrita.
using System;
using System.Runtime.InteropServices;
using System.Text;

namespace WOWin32.NVIDIA
{
    public static class Nvml
    {
        public const int SUCCESS = 0, NOT_SUPPORTED = 3, NO_PERMISSION = 4, FUNCTION_NOT_FOUND = 13, LIBRARY_NOT_FOUND = 12;
        public const int CLOCK_GRAPHICS = 0, CLOCK_SM = 1, CLOCK_MEM = 2;
        public const int TEMP_THRESHOLD_SLOWDOWN = 1, TEMP_THRESHOLD_GPU_MAX = 3, TEMP_THRESHOLD_ACOUSTIC_MIN = 4, TEMP_THRESHOLD_ACOUSTIC_CURR = 5, TEMP_THRESHOLD_ACOUSTIC_MAX = 6;

        [StructLayout(LayoutKind.Sequential)] public struct Utilization { public uint Gpu; public uint Memory; }
        [StructLayout(LayoutKind.Sequential)] public struct Memory { public ulong Total; public ulong Free; public ulong Used; }

        [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)] private static extern IntPtr LoadLibrary(string path);

        [DllImport("nvml.dll")] private static extern int nvmlInit_v2();
        [DllImport("nvml.dll")] private static extern int nvmlShutdown();
        [DllImport("nvml.dll")] private static extern IntPtr nvmlErrorString(int result);
        [DllImport("nvml.dll")] private static extern int nvmlSystemGetDriverVersion(byte[] version, uint length);
        [DllImport("nvml.dll")] private static extern int nvmlDeviceGetCount_v2(out uint count);
        [DllImport("nvml.dll")] private static extern int nvmlDeviceGetHandleByIndex_v2(uint index, out IntPtr device);
        [DllImport("nvml.dll")] private static extern int nvmlDeviceGetName(IntPtr device, byte[] name, uint length);
        [DllImport("nvml.dll")] private static extern int nvmlDeviceGetUUID(IntPtr device, byte[] uuid, uint length);
        [DllImport("nvml.dll")] private static extern int nvmlDeviceGetPciInfo_v3(IntPtr device, byte[] pci);
        [DllImport("nvml.dll")] private static extern int nvmlDeviceGetTemperature(IntPtr device, int sensor, out uint temp);
        [DllImport("nvml.dll")] private static extern int nvmlDeviceGetTemperatureThreshold(IntPtr device, int type, out uint temp);
        [DllImport("nvml.dll")] private static extern int nvmlDeviceSetTemperatureThreshold(IntPtr device, int type, ref int temp);
        [DllImport("nvml.dll")] private static extern int nvmlDeviceGetPowerUsage(IntPtr device, out uint milliwatts);
        [DllImport("nvml.dll")] private static extern int nvmlDeviceGetPowerManagementLimit(IntPtr device, out uint milliwatts);
        [DllImport("nvml.dll")] private static extern int nvmlDeviceGetPowerManagementDefaultLimit(IntPtr device, out uint milliwatts);
        [DllImport("nvml.dll")] private static extern int nvmlDeviceGetPowerManagementLimitConstraints(IntPtr device, out uint minMw, out uint maxMw);
        [DllImport("nvml.dll")] private static extern int nvmlDeviceSetPowerManagementLimit(IntPtr device, uint milliwatts);
        [DllImport("nvml.dll")] private static extern int nvmlDeviceGetClockInfo(IntPtr device, int type, out uint mhz);
        [DllImport("nvml.dll")] private static extern int nvmlDeviceGetMaxClockInfo(IntPtr device, int type, out uint mhz);
        [DllImport("nvml.dll")] private static extern int nvmlDeviceGetUtilizationRates(IntPtr device, out Utilization util);
        [DllImport("nvml.dll")] private static extern int nvmlDeviceGetMemoryInfo(IntPtr device, out Memory mem);
        [DllImport("nvml.dll")] private static extern int nvmlDeviceGetCurrentClocksEventReasons(IntPtr device, out ulong reasons);
        [DllImport("nvml.dll")] private static extern int nvmlDeviceGetCurrentClocksThrottleReasons(IntPtr device, out ulong reasons);
        [DllImport("nvml.dll")] private static extern int nvmlDeviceGetGpcClkVfOffset(IntPtr device, out int offset);
        [DllImport("nvml.dll")] private static extern int nvmlDeviceSetGpcClkVfOffset(IntPtr device, int offset);
        [DllImport("nvml.dll")] private static extern int nvmlDeviceGetMemClkVfOffset(IntPtr device, out int offset);
        [DllImport("nvml.dll")] private static extern int nvmlDeviceSetMemClkVfOffset(IntPtr device, int offset);
        [DllImport("nvml.dll")] private static extern int nvmlDeviceGetGpcClkMinMaxVfOffset(IntPtr device, out int min, out int max);
        [DllImport("nvml.dll")] private static extern int nvmlDeviceGetMemClkMinMaxVfOffset(IntPtr device, out int min, out int max);
        [DllImport("nvml.dll")] private static extern int nvmlDeviceSetGpuLockedClocks(IntPtr device, uint minMhz, uint maxMhz);
        [DllImport("nvml.dll")] private static extern int nvmlDeviceResetGpuLockedClocks(IntPtr device);
        [DllImport("nvml.dll")] private static extern int nvmlDeviceGetNumFans(IntPtr device, out uint count);
        [DllImport("nvml.dll")] private static extern int nvmlDeviceGetFanSpeed_v2(IntPtr device, uint fan, out uint percent);
        [DllImport("nvml.dll")] private static extern int nvmlDeviceSetFanSpeed_v2(IntPtr device, uint fan, uint percent);
        [DllImport("nvml.dll")] private static extern int nvmlDeviceSetDefaultFanSpeed_v2(IntPtr device, uint fan);
        [DllImport("nvml.dll")] private static extern int nvmlDeviceGetMinMaxFanSpeed(IntPtr device, out uint min, out uint max);

        private static bool initialized;
        public static string LastError = "";

        private delegate int Call();
        private static int Guard(Call c)
        {
            try { return c(); }
            catch (EntryPointNotFoundException) { return FUNCTION_NOT_FOUND; }
            catch (DllNotFoundException) { return LIBRARY_NOT_FOUND; }
        }

        private static string Ansi(byte[] b)
        {
            int n = Array.IndexOf(b, (byte)0); if (n < 0) n = b.Length;
            return Encoding.ASCII.GetString(b, 0, n).Trim();
        }

        public static string ErrorString(int code)
        {
            try { return Marshal.PtrToStringAnsi(nvmlErrorString(code)); } catch { return "nvml " + code; }
        }

        public static bool Init()
        {
            if (initialized) return true;
            string sys = Environment.GetFolderPath(Environment.SpecialFolder.System);
            string[] candidates = { System.IO.Path.Combine(sys, "nvml.dll"),
                System.IO.Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.ProgramFiles), @"NVIDIA Corporation\NVSMI\nvml.dll") };
            bool loaded = false;
            foreach (string p in candidates) { if (System.IO.File.Exists(p) && LoadLibrary(p) != IntPtr.Zero) { loaded = true; break; } }
            if (!loaded) { LastError = "nvml.dll não encontrado (driver NVIDIA ausente)"; return false; }
            int r = Guard(() => nvmlInit_v2());
            if (r != SUCCESS) { LastError = "nvmlInit_v2: " + ErrorString(r); return false; }
            initialized = true;
            return true;
        }

        public static void Shutdown() { if (initialized) { Guard(() => nvmlShutdown()); initialized = false; } }

        public static string DriverVersion()
        {
            byte[] b = new byte[96]; int r = Guard(() => nvmlSystemGetDriverVersion(b, 96)); return r == SUCCESS ? Ansi(b) : null;
        }

        public static int DeviceCount(out uint count) { uint c = 0; int r = Guard(() => nvmlDeviceGetCount_v2(out c)); count = c; return r; }
        public static int Handle(uint index, out IntPtr device) { IntPtr d = IntPtr.Zero; int r = Guard(() => nvmlDeviceGetHandleByIndex_v2(index, out d)); device = d; return r; }
        public static string Name(IntPtr d) { byte[] b = new byte[96]; return Guard(() => nvmlDeviceGetName(d, b, 96)) == SUCCESS ? Ansi(b) : null; }
        public static string Uuid(IntPtr d) { byte[] b = new byte[96]; return Guard(() => nvmlDeviceGetUUID(d, b, 96)) == SUCCESS ? Ansi(b) : null; }
        public static int PciBus(IntPtr d)
        {
            byte[] b = new byte[68];   // nvmlPciInfo_t: busIdLegacy[16], domain, bus, device, pciDeviceId, pciSubSystemId, busId[32]
            if (Guard(() => nvmlDeviceGetPciInfo_v3(d, b)) != SUCCESS) return -1;
            return BitConverter.ToInt32(b, 20);
        }

        public static int Temperature(IntPtr d, out uint v) { uint x = 0; int r = Guard(() => nvmlDeviceGetTemperature(d, 0, out x)); v = x; return r; }
        public static int TempThreshold(IntPtr d, int type, out uint v) { uint x = 0; int r = Guard(() => nvmlDeviceGetTemperatureThreshold(d, type, out x)); v = x; return r; }
        public static int SetTempThreshold(IntPtr d, int type, int value) { int x = value; return Guard(() => nvmlDeviceSetTemperatureThreshold(d, type, ref x)); }
        public static int Power(IntPtr d, out uint mw) { uint x = 0; int r = Guard(() => nvmlDeviceGetPowerUsage(d, out x)); mw = x; return r; }
        public static int PowerLimit(IntPtr d, out uint mw) { uint x = 0; int r = Guard(() => nvmlDeviceGetPowerManagementLimit(d, out x)); mw = x; return r; }
        public static int PowerDefault(IntPtr d, out uint mw) { uint x = 0; int r = Guard(() => nvmlDeviceGetPowerManagementDefaultLimit(d, out x)); mw = x; return r; }
        public static int PowerConstraints(IntPtr d, out uint min, out uint max) { uint a = 0, b = 0; int r = Guard(() => nvmlDeviceGetPowerManagementLimitConstraints(d, out a, out b)); min = a; max = b; return r; }
        public static int SetPowerLimit(IntPtr d, uint mw) { return Guard(() => nvmlDeviceSetPowerManagementLimit(d, mw)); }
        public static int Clock(IntPtr d, int type, out uint mhz) { uint x = 0; int r = Guard(() => nvmlDeviceGetClockInfo(d, type, out x)); mhz = x; return r; }
        public static int MaxClock(IntPtr d, int type, out uint mhz) { uint x = 0; int r = Guard(() => nvmlDeviceGetMaxClockInfo(d, type, out x)); mhz = x; return r; }
        public static int Util(IntPtr d, out uint gpu, out uint mem) { Utilization u = new Utilization(); int r = Guard(() => nvmlDeviceGetUtilizationRates(d, out u)); gpu = u.Gpu; mem = u.Memory; return r; }
        public static int MemoryInfo(IntPtr d, out ulong total, out ulong used) { Memory m = new Memory(); int r = Guard(() => nvmlDeviceGetMemoryInfo(d, out m)); total = m.Total; used = m.Used; return r; }

        public static int ClockReasons(IntPtr d, out ulong reasons)
        {
            ulong x = 0;
            int r = Guard(() => nvmlDeviceGetCurrentClocksEventReasons(d, out x));
            if (r == FUNCTION_NOT_FOUND) r = Guard(() => nvmlDeviceGetCurrentClocksThrottleReasons(d, out x));
            reasons = x; return r;
        }

        public static int CoreOffset(IntPtr d, out int v) { int x = 0; int r = Guard(() => nvmlDeviceGetGpcClkVfOffset(d, out x)); v = x; return r; }
        public static int SetCoreOffset(IntPtr d, int v) { return Guard(() => nvmlDeviceSetGpcClkVfOffset(d, v)); }
        public static int MemOffset(IntPtr d, out int v) { int x = 0; int r = Guard(() => nvmlDeviceGetMemClkVfOffset(d, out x)); v = x; return r; }
        public static int SetMemOffset(IntPtr d, int v) { return Guard(() => nvmlDeviceSetMemClkVfOffset(d, v)); }
        public static int CoreOffsetRange(IntPtr d, out int min, out int max) { int a = 0, b = 0; int r = Guard(() => nvmlDeviceGetGpcClkMinMaxVfOffset(d, out a, out b)); min = a; max = b; return r; }
        public static int MemOffsetRange(IntPtr d, out int min, out int max) { int a = 0, b = 0; int r = Guard(() => nvmlDeviceGetMemClkMinMaxVfOffset(d, out a, out b)); min = a; max = b; return r; }
        public static int LockClocks(IntPtr d, uint minMhz, uint maxMhz) { return Guard(() => nvmlDeviceSetGpuLockedClocks(d, minMhz, maxMhz)); }
        public static int ResetClocks(IntPtr d) { return Guard(() => nvmlDeviceResetGpuLockedClocks(d)); }

        public static int FanCount(IntPtr d, out uint n) { uint x = 0; int r = Guard(() => nvmlDeviceGetNumFans(d, out x)); n = x; return r; }
        public static int FanSpeed(IntPtr d, uint fan, out uint pct) { uint x = 0; int r = Guard(() => nvmlDeviceGetFanSpeed_v2(d, fan, out x)); pct = x; return r; }
        public static int SetFanSpeed(IntPtr d, uint fan, uint pct) { return Guard(() => nvmlDeviceSetFanSpeed_v2(d, fan, pct)); }
        public static int SetFanDefault(IntPtr d, uint fan) { return Guard(() => nvmlDeviceSetDefaultFanSpeed_v2(d, fan)); }
        public static int FanRange(IntPtr d, out uint min, out uint max) { uint a = 0, b = 0; int r = Guard(() => nvmlDeviceGetMinMaxFanSpeed(d, out a, out b)); min = a; max = b; return r; }
    }
}
