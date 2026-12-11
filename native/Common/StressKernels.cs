// Kernels de carga com VERIFICAÇÃO de resultados (detectam erros de cálculo/memória, não apenas geram calor).
// CpuStressRun : cada thread executa repetidamente uma carga determinística (inteiros + ponto flutuante IEEE)
//                e compara o resultado com a referência calculada antes do teste. Divergência = erro de
//                cálculo (sinal clássico de instabilidade de clock/tensão, como no Prime95).
// MemoryTestRun: teste de padrões em modo usuário (endereço-como-dado, padrões alternados, aleatório
//                com semente) em blocos alocados na RAM. Complementar: não substitui MemTest86/TestMem5,
//                pois não alcança a memória reservada pelo sistema.
// Ambos rodam em threads de segundo plano e são controlados/observados pelo PowerShell (Start/Stop/contadores),
// permitindo que o watchdog interrompa o teste a qualquer momento.
using System;
using System.Threading;

namespace WOWin32.Stress
{
    public class CpuStressRun
    {
        private Thread[] threads;
        private volatile bool stop;
        private long operations;
        private long errors;
        private double reference;
        private ulong referenceInt;
        public int ThreadCount { get; private set; }
        public long Operations { get { return Interlocked.Read(ref operations); } }
        public long Errors { get { return Interlocked.Read(ref errors); } }
        public bool Running { get { if (threads == null) return false; foreach (Thread t in threads) if (t.IsAlive) return true; return false; } }

        private const int Size = 4096;

        private static void Kernel(double[] data, out double fp, out ulong integer)
        {
            double acc = 0.0;
            ulong h = 1469598103934665603UL;   // FNV-1a
            for (int pass = 0; pass < 8; pass++)
            {
                for (int i = 0; i < data.Length; i++)
                {
                    double x = data[i];
                    double y = ((x * 1.0000001 + 0.5) * x - 0.25) * x + 0.125;   // polinômio (FMA/MUL/ADD)
                    acc += y / (1.0 + Math.Abs(x));
                    data[i] = y - Math.Floor(y);
                    ulong bits = (ulong)BitConverter.DoubleToInt64Bits(data[i]);
                    h ^= bits; h *= 1099511628211UL;
                    h = (h << 13) | (h >> 51);
                }
            }
            fp = acc; integer = h;
        }

        private static double[] Seed()
        {
            double[] d = new double[Size];
            for (int i = 0; i < Size; i++) d[i] = ((i * 2654435761u) % 10007) / 10007.0;
            return d;
        }

        public void Start(int threadCount)
        {
            if (Running) return;
            if (threadCount < 1) threadCount = 1;
            ThreadCount = threadCount;
            Kernel(Seed(), out reference, out referenceInt);
            stop = false; operations = 0; errors = 0;
            threads = new Thread[threadCount];
            for (int t = 0; t < threadCount; t++)
            {
                threads[t] = new Thread(Worker);
                threads[t].IsBackground = true;
                threads[t].Priority = ThreadPriority.BelowNormal;   // mantém o sistema/terminal responsivo
                threads[t].Start();
            }
        }

        private void Worker()
        {
            while (!stop)
            {
                double fp; ulong integer;
                Kernel(Seed(), out fp, out integer);
                if (fp != reference || integer != referenceInt) Interlocked.Increment(ref errors);
                Interlocked.Increment(ref operations);
            }
        }

        public void Stop()
        {
            stop = true;
            if (threads == null) return;
            foreach (Thread t in threads) t.Join(5000);
        }

        // Execução síncrona curta (usada em benchmarks e testes unitários).
        public static long[] RunFor(int threadCount, int milliseconds)
        {
            CpuStressRun r = new CpuStressRun();
            r.Start(threadCount);
            Thread.Sleep(milliseconds);
            r.Stop();
            return new long[] { r.Operations, r.Errors };
        }
    }

    public class MemoryTestRun
    {
        private Thread worker;
        private volatile bool stop;
        private long errors, bytesVerified;
        private int passesDone;
        public int SizeMB { get; private set; }
        public int Passes { get; private set; }
        public string Phase = "";
        public long Errors { get { return Interlocked.Read(ref errors); } }
        public long BytesVerified { get { return Interlocked.Read(ref bytesVerified); } }
        public int PassesDone { get { return passesDone; } }
        public bool Running { get { return worker != null && worker.IsAlive; } }
        public string LastError = "";

        public void Start(int sizeMB, int passes)
        {
            if (Running) return;
            SizeMB = Math.Max(1, sizeMB); Passes = Math.Max(1, passes);
            stop = false; errors = 0; bytesVerified = 0; passesDone = 0;
            worker = new Thread(Run); worker.IsBackground = true; worker.Priority = ThreadPriority.BelowNormal; worker.Start();
        }

        public void Stop() { stop = true; if (worker != null) worker.Join(10000); }

        private void Run()
        {
            const int chunkLongs = 16 * 1024 * 1024 / 8;   // blocos de 16 MB
            int chunks = Math.Max(1, SizeMB / 16);
            long[][] mem = new long[chunks][];
            try
            {
                for (int c = 0; c < chunks && !stop; c++) mem[c] = new long[SizeMB < 16 ? SizeMB * 1024 * 1024 / 8 : chunkLongs];
            }
            catch (OutOfMemoryException) { LastError = "Memória insuficiente para o tamanho solicitado."; return; }
            ulong seed = 0x9E3779B97F4A7C15UL;
            for (int pass = 0; pass < Passes && !stop; pass++)
            {
                for (int pattern = 0; pattern < 4 && !stop; pattern++)
                {
                    Phase = "Passo " + (pass + 1) + " padrão " + (pattern + 1);
                    ulong rnd = seed + (ulong)pass * 7919UL;
                    for (int c = 0; c < chunks && !stop; c++)
                    {
                        long[] a = mem[c];
                        ulong r = rnd ^ (ulong)c;
                        for (int i = 0; i < a.Length; i++) a[i] = Expected(pattern, c, i, ref r);
                    }
                    for (int c = 0; c < chunks && !stop; c++)
                    {
                        long[] a = mem[c];
                        ulong r = rnd ^ (ulong)c;
                        long localErr = 0;
                        for (int i = 0; i < a.Length; i++) if (a[i] != Expected(pattern, c, i, ref r)) localErr++;
                        if (localErr > 0) Interlocked.Add(ref errors, localErr);
                        Interlocked.Add(ref bytesVerified, (long)a.Length * 8);
                    }
                }
                passesDone = pass + 1;
            }
            Phase = stop ? "Interrompido" : "Concluído";
        }

        private static long Expected(int pattern, int chunk, int index, ref ulong rnd)
        {
            switch (pattern)
            {
                case 0: return ((long)chunk << 32) | (uint)index;                 // endereço como dado
                case 1: return ~(((long)chunk << 32) | (uint)index);              // inverso
                case 2: return (index & 1) == 0 ? 0x5555555555555555L : unchecked((long)0xAAAAAAAAAAAAAAAAUL);
                default:
                    rnd ^= rnd << 13; rnd ^= rnd >> 7; rnd ^= rnd << 17;           // xorshift64 determinístico
                    return unchecked((long)rnd);
            }
        }

        public static long[] RunSync(int sizeMB, int passes)
        {
            MemoryTestRun m = new MemoryTestRun();
            m.Start(sizeMB, passes);
            m.worker.Join();
            return new long[] { m.Errors, m.BytesVerified, m.PassesDone };
        }
    }
}
