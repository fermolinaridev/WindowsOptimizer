// Leitura da memória compartilhada do HWiNFO ("Shared Memory Support"), SOMENTE LEITURA.
// O HWiNFO (ferramenta externa) acessa os sensores com seu próprio driver assinado; esta ponte
// apenas lê o bloco "Global\HWiNFO_SENS_SM2" publicado por ele, cujo layout é documentado pela
// REALiX (HWiNFO SDK / "HWiNFO Shared Memory Support"). Nenhum driver é instalado por esta ferramenta.
//
// Cabeçalho (packed, 1 byte):
//   DWORD signature; DWORD version; DWORD revision; __time64_t pollTime;
//   DWORD offsetOfSensorSection; DWORD sizeOfSensorElement; DWORD numSensorElements;
//   DWORD offsetOfReadingSection; DWORD sizeOfReadingElement; DWORD numReadingElements;
// Sensor : DWORD id; DWORD instance; char nameOrig[128]; char nameUser[128]; ...
// Leitura: DWORD type; DWORD sensorIndex; DWORD readingId; char labelOrig[128]; char labelUser[128];
//          char unit[16]; double value; double min; double max; double avg; ...
using System;
using System.Collections.Generic;
using System.IO.MemoryMappedFiles;
using System.Text;

namespace WOWin32.HWiNFO
{
    public class Reading
    {
        public string Type;
        public string Sensor;
        public string Label;
        public string Unit;
        public double Value, Min, Max, Avg;
    }

    public static class SharedMemory
    {
        public const string MapName = "Global\\HWiNFO_SENS_SM2";
        public static string LastError = "";
        private static readonly string[] Types = { "none", "temp", "volt", "fan", "current", "power", "clock", "usage", "other" };

        private static string Ansi(MemoryMappedViewAccessor v, long offset, int max)
        {
            byte[] b = new byte[max];
            v.ReadArray(offset, b, 0, max);
            int n = Array.IndexOf(b, (byte)0); if (n < 0) n = max;
            return Encoding.Default.GetString(b, 0, n).Trim();
        }

        public static bool IsAvailable()
        {
            try { using (MemoryMappedFile.OpenExisting(MapName, MemoryMappedFileRights.Read)) { return true; } }
            catch (Exception ex) { LastError = ex.Message; return false; }
        }

        public static Reading[] Read()
        {
            List<Reading> list = new List<Reading>();
            try
            {
                using (MemoryMappedFile mmf = MemoryMappedFile.OpenExisting(MapName, MemoryMappedFileRights.Read))
                using (MemoryMappedViewAccessor v = mmf.CreateViewAccessor(0, 0, MemoryMappedFileAccess.Read))
                {
                    uint sig = v.ReadUInt32(0);
                    string s = Encoding.ASCII.GetString(BitConverter.GetBytes(sig));
                    if (s == "DAED" || s == "DEAD") { LastError = "HWiNFO encerrou a memória compartilhada"; return list.ToArray(); }
                    if (s != "SiWH" && s != "HWiS") { LastError = "Assinatura inesperada: " + s; return list.ToArray(); }
                    uint sensorOff = v.ReadUInt32(20), sensorSize = v.ReadUInt32(24), sensorCount = v.ReadUInt32(28);
                    uint readOff = v.ReadUInt32(32), readSize = v.ReadUInt32(36), readCount = v.ReadUInt32(40);
                    string[] sensorNames = new string[sensorCount];
                    for (uint i = 0; i < sensorCount; i++)
                    {
                        long b = sensorOff + (long)i * sensorSize;
                        string user = Ansi(v, b + 136, 128);
                        sensorNames[i] = user.Length > 0 ? user : Ansi(v, b + 8, 128);
                    }
                    for (uint i = 0; i < readCount; i++)
                    {
                        long b = readOff + (long)i * readSize;
                        uint type = v.ReadUInt32(b);
                        uint sensorIndex = v.ReadUInt32(b + 4);
                        Reading r = new Reading();
                        r.Type = type < Types.Length ? Types[type] : "other";
                        r.Sensor = sensorIndex < sensorCount ? sensorNames[sensorIndex] : "";
                        string user = Ansi(v, b + 140, 128);
                        r.Label = user.Length > 0 ? user : Ansi(v, b + 12, 128);
                        r.Unit = Ansi(v, b + 268, 16);
                        r.Value = v.ReadDouble(b + 284); r.Min = v.ReadDouble(b + 292); r.Max = v.ReadDouble(b + 300); r.Avg = v.ReadDouble(b + 308);
                        list.Add(r);
                    }
                }
            }
            catch (Exception ex) { LastError = ex.Message; }
            return list.ToArray();
        }
    }
}
