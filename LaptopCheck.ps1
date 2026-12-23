<#
.SYNOPSIS
    LaptopCheck - complete hardware check for Windows laptops.

.DESCRIPTION
    Tests the battery, processor, memory, storage, graphics, display, audio,
    camera, Wi-Fi, Bluetooth and USB of a Windows laptop, checks the Windows
    license, and prints a health percentage for every component.

    Runs in Windows PowerShell 5.1 or PowerShell 7. Nothing is installed.
    Run it as Administrator for the complete result.

.PARAMETER Full
    Extended run: 10 minute processor stress test, 4 memory passes, a 4 GB
    storage test file and a read scan of the whole surface of every drive.

.PARAMETER Unattended
    No questions and no interactive tests. Tests that need a person are
    reported as SKIPPED.

.PARAMETER SkipDisplay
    Skip the full-screen display test.

.PARAMETER HideKey
    Do not show, copy or save the Windows product key.

.PARAMETER NoReport
    Do not save the report or the product key file.

.PARAMETER PassThru
    Return the result as an object.

.PARAMETER ReportPath
    File path for the text report. Default: the Desktop.

.PARAMETER CpuSeconds
    Length of the processor stress test in seconds.

.PARAMETER ScanMinutes
    Time limit, per drive, for the surface scan of -Full. 0 = whole drive.

.EXAMPLE
    irm https://raw.githubusercontent.com/CDAVIO/LaptopCheck/main/LaptopCheck.ps1 | iex

.EXAMPLE
    .\LaptopCheck.ps1 -Full

.NOTES
    Copyright (c) 2026 CDAV.IO. MIT License.
#>
[CmdletBinding()]
param(
    [switch]$Full,
    [switch]$Unattended,
    [switch]$SkipDisplay,
    [switch]$HideKey,
    [switch]$NoReport,
    [switch]$PassThru,
    [string]$ReportPath,
    [int]$CpuSeconds = 0,
    [int]$ScanMinutes = 0
)

$script:LCVersion = '1.0.0'
$script:LCUrl = 'https://raw.githubusercontent.com/CDAVIO/LaptopCheck/main/LaptopCheck.ps1'
$script:LCOpt = @{
    Full        = [bool]$Full
    Unattended  = [bool]$Unattended
    SkipDisplay = [bool]$SkipDisplay
    HideKey     = [bool]$HideKey
    NoReport    = [bool]$NoReport
    PassThru    = [bool]$PassThru
    ReportPath  = $ReportPath
    CpuSeconds  = $CpuSeconds
    ScanMinutes = $ScanMinutes
    Interactive = $false
}

# ---------------------------------------------------------------------------
# Test engine (C#): processor, memory, storage and audio workloads
# ---------------------------------------------------------------------------
$script:LCEngineSource = @'
using System;
using System.Collections.Generic;
using System.ComponentModel;
using System.Diagnostics;
using System.IO;
using System.Runtime.InteropServices;
using System.Text;
using System.Threading;
using System.Threading.Tasks;
using Microsoft.Win32.SafeHandles;

namespace LaptopCheckEngineV2
{
    public static class Cpu
    {
        public static long Iterations;
        public static long Errors;
        public static int Running;
        private static volatile bool stop;

        public static void Stop() { stop = true; }

        public static ulong WorkUnit()
        {
            unchecked
            {
                ulong x = 0x9E3779B97F4A7C15UL;
                double f = 0.0;
                for (int i = 1; i <= 200000; i++)
                {
                    x ^= x << 13;
                    x ^= x >> 7;
                    x ^= x << 17;
                    x += (ulong)i * 0xBF58476D1CE4E5B9UL;
                    f += Math.Sqrt((double)(x & 0xFFFFFUL) + (double)i) * 1.0000001;
                }
                return x ^ (ulong)BitConverter.DoubleToInt64Bits(f);
            }
        }

        public static void Start(int threads, int seconds)
        {
            Iterations = 0;
            Errors = 0;
            stop = false;
            ulong reference = WorkUnit();
            Running = threads;
            for (int t = 0; t < threads; t++)
            {
                Thread th = new Thread(delegate()
                {
                    try
                    {
                        Stopwatch sw = Stopwatch.StartNew();
                        while (!stop && sw.Elapsed.TotalSeconds < seconds)
                        {
                            if (WorkUnit() != reference) Interlocked.Increment(ref Errors);
                            Interlocked.Increment(ref Iterations);
                        }
                    }
                    finally { Interlocked.Decrement(ref Running); }
                });
                th.IsBackground = true;
                th.Start();
            }
        }
    }

    public static class Mem
    {
        public static long TestedBytes;
        public static long Errors;
        public static int Percent;
        public static int Done;
        public static string Failure;
        private static volatile bool stop;
        private const int ChunkWords = 8 * 1024 * 1024;

        public static void Stop() { stop = true; }

        public static void Start(long targetBytes, int passes)
        {
            TestedBytes = 0;
            Errors = 0;
            Percent = 0;
            Done = 0;
            Failure = null;
            stop = false;
            Thread th = new Thread(delegate()
            {
                try { Run(targetBytes, passes); }
                catch (Exception ex) { Failure = ex.Message; }
                finally { Done = 1; }
            });
            th.IsBackground = true;
            th.Start();
        }

        private static ulong Value(int mode, int chunk, int index)
        {
            unchecked
            {
                if (mode == 0) return ((((ulong)(uint)chunk) << 32) | (ulong)(uint)index) * 0x9E3779B97F4A7C15UL + 0x632BE59BD9B4E019UL;
                if (mode == 1) return 0xAAAAAAAAAAAAAAAAUL;
                return 0UL;
            }
        }

        private static void Fill(List<ulong[]> chunks, int mode, bool invert)
        {
            Parallel.For(0, chunks.Count, delegate(int c)
            {
                ulong[] a = chunks[c];
                for (int i = 0; i < a.Length; i++)
                {
                    ulong v = Value(mode, c, i);
                    a[i] = invert ? ~v : v;
                }
            });
        }

        private static void Verify(List<ulong[]> chunks, int mode, bool invert)
        {
            Parallel.For(0, chunks.Count, delegate(int c)
            {
                ulong[] a = chunks[c];
                long bad = 0;
                for (int i = 0; i < a.Length; i++)
                {
                    ulong v = Value(mode, c, i);
                    if (invert) v = ~v;
                    if (a[i] != v) bad++;
                }
                if (bad != 0) Interlocked.Add(ref Errors, bad);
            });
        }

        private static void Run(long targetBytes, int passes)
        {
            List<ulong[]> chunks = new List<ulong[]>();
            long want = targetBytes / ((long)ChunkWords * 8L);
            try
            {
                for (long i = 0; i < want && !stop; i++) chunks.Add(new ulong[ChunkWords]);
            }
            catch (OutOfMemoryException) { }
            if (chunks.Count == 0)
            {
                Failure = "Could not allocate memory for the test.";
                return;
            }
            TestedBytes = (long)chunks.Count * (long)ChunkWords * 8L;
            const int modes = 3;
            int total = passes * modes * 4;
            int step = 0;
            for (int pass = 0; pass < passes && !stop; pass++)
            {
                for (int mode = 0; mode < modes && !stop; mode++)
                {
                    for (int inv = 0; inv < 2 && !stop; inv++)
                    {
                        Fill(chunks, mode, inv == 1);
                        step++;
                        Percent = step * 100 / total;
                        Verify(chunks, mode, inv == 1);
                        step++;
                        Percent = step * 100 / total;
                    }
                }
            }
            chunks.Clear();
            GC.Collect();
        }
    }

    public static class Disk
    {
        public static int Percent;
        public static int Done;
        public static string Failure;
        public static long BytesDone;
        public static long TotalBytes;
        public static long BadBlocks;
        public static long VerifyErrors;
        public static long FirstBadOffset;
        public static int LastError;
        public static double WriteMBps;
        public static double ReadMBps;
        private static volatile bool stop;

        private const int Block = 4 * 1024 * 1024;
        private const uint GENERIC_READ = 0x80000000;
        private const uint GENERIC_WRITE = 0x40000000;
        private const uint FILE_SHARE_READ = 1;
        private const uint FILE_SHARE_WRITE = 2;
        private const uint CREATE_ALWAYS = 2;
        private const uint OPEN_EXISTING = 3;
        private const uint FILE_FLAG_NO_BUFFERING = 0x20000000;
        private const uint FILE_FLAG_SEQUENTIAL_SCAN = 0x08000000;

        [DllImport("kernel32.dll", SetLastError = true, CharSet = CharSet.Unicode)]
        private static extern SafeFileHandle CreateFileW(string fileName, uint access, uint share, IntPtr security, uint disposition, uint flags, IntPtr template);

        [DllImport("kernel32.dll", SetLastError = true)]
        [return: MarshalAs(UnmanagedType.Bool)]
        private static extern bool ReadFile(SafeFileHandle handle, IntPtr buffer, uint count, out uint done, IntPtr overlapped);

        [DllImport("kernel32.dll", SetLastError = true)]
        [return: MarshalAs(UnmanagedType.Bool)]
        private static extern bool WriteFile(SafeFileHandle handle, IntPtr buffer, uint count, out uint done, IntPtr overlapped);

        [DllImport("kernel32.dll", SetLastError = true)]
        [return: MarshalAs(UnmanagedType.Bool)]
        private static extern bool SetFilePointerEx(SafeFileHandle handle, long distance, out long position, uint method);

        [DllImport("kernel32.dll", SetLastError = true)]
        [return: MarshalAs(UnmanagedType.Bool)]
        private static extern bool FlushFileBuffers(SafeFileHandle handle);

        public static void Stop() { stop = true; }

        private static void Reset()
        {
            Percent = 0;
            Done = 0;
            Failure = null;
            BytesDone = 0;
            TotalBytes = 0;
            BadBlocks = 0;
            VerifyErrors = 0;
            FirstBadOffset = -1;
            LastError = 0;
            WriteMBps = 0;
            ReadMBps = 0;
            stop = false;
        }

        private static void Pattern(long[] buffer, long block)
        {
            unchecked
            {
                ulong x = (ulong)(block + 1) * 0x9E3779B97F4A7C15UL;
                for (int i = 0; i < buffer.Length; i++)
                {
                    x ^= x << 13;
                    x ^= x >> 7;
                    x ^= x << 17;
                    buffer[i] = (long)x;
                }
            }
        }

        public static void StartFileTest(string path, long bytes)
        {
            Reset();
            Thread th = new Thread(delegate()
            {
                try { FileTest(path, bytes); }
                catch (Exception ex) { Failure = ex.Message; }
                finally
                {
                    try { File.Delete(path); } catch { }
                    Done = 1;
                }
            });
            th.IsBackground = true;
            th.Start();
        }

        public static void StartSurfaceScan(string device, long bytes, int maxSeconds)
        {
            Reset();
            Thread th = new Thread(delegate()
            {
                try { SurfaceScan(device, bytes, maxSeconds); }
                catch (Exception ex) { Failure = ex.Message; }
                finally { Done = 1; }
            });
            th.IsBackground = true;
            th.Start();
        }

        private static void FileTest(string path, long bytes)
        {
            long blocks = bytes / Block;
            if (blocks < 1) throw new ArgumentException("The test size is too small.");
            TotalBytes = blocks * Block;
            int words = Block / 8;
            long[] pattern = new long[words];
            long[] actual = new long[words];
            byte[] raw = new byte[Block + 8192];
            GCHandle pin = GCHandle.Alloc(raw, GCHandleType.Pinned);
            try
            {
                long address = pin.AddrOfPinnedObject().ToInt64();
                IntPtr buffer = new IntPtr((address + 4095L) & ~4095L);
                Stopwatch io = new Stopwatch();
                long written = 0;
                using (SafeFileHandle h = CreateFileW(path, GENERIC_WRITE, 0, IntPtr.Zero, CREATE_ALWAYS, FILE_FLAG_NO_BUFFERING | FILE_FLAG_SEQUENTIAL_SCAN, IntPtr.Zero))
                {
                    if (h.IsInvalid)
                    {
                        LastError = Marshal.GetLastWin32Error();
                        throw new Win32Exception(LastError);
                    }
                    for (long b = 0; b < blocks && !stop; b++)
                    {
                        Pattern(pattern, b);
                        Marshal.Copy(pattern, 0, buffer, words);
                        uint done;
                        io.Start();
                        bool ok = WriteFile(h, buffer, (uint)Block, out done, IntPtr.Zero);
                        int err = ok ? 0 : Marshal.GetLastWin32Error();
                        io.Stop();
                        if (!ok)
                        {
                            LastError = err;
                            throw new Win32Exception(err);
                        }
                        if (done != (uint)Block) throw new IOException("Short write to the test file.");
                        written++;
                        BytesDone = written * Block;
                        Percent = (int)(written * 50 / blocks);
                    }
                    io.Start();
                    FlushFileBuffers(h);
                    io.Stop();
                }
                if (written == 0) return;
                WriteMBps = (written * (double)Block / 1048576.0) / Math.Max(io.Elapsed.TotalSeconds, 0.001);

                io.Reset();
                long readBlocks = 0;
                using (SafeFileHandle h = CreateFileW(path, GENERIC_READ, FILE_SHARE_READ, IntPtr.Zero, OPEN_EXISTING, FILE_FLAG_NO_BUFFERING | FILE_FLAG_SEQUENTIAL_SCAN, IntPtr.Zero))
                {
                    if (h.IsInvalid)
                    {
                        LastError = Marshal.GetLastWin32Error();
                        throw new Win32Exception(LastError);
                    }
                    for (long b = 0; b < written && !stop; b++)
                    {
                        uint done;
                        io.Start();
                        bool ok = ReadFile(h, buffer, (uint)Block, out done, IntPtr.Zero);
                        int err = ok ? 0 : Marshal.GetLastWin32Error();
                        io.Stop();
                        if (!ok)
                        {
                            LastError = err;
                            throw new Win32Exception(err);
                        }
                        if (done != (uint)Block) throw new IOException("Short read from the test file.");
                        Marshal.Copy(buffer, actual, 0, words);
                        Pattern(pattern, b);
                        bool same = true;
                        for (int i = 0; i < words; i++)
                        {
                            if (actual[i] != pattern[i]) { same = false; break; }
                        }
                        if (!same) VerifyErrors++;
                        readBlocks++;
                        Percent = 50 + (int)(readBlocks * 50 / written);
                    }
                }
                if (readBlocks > 0)
                    ReadMBps = (readBlocks * (double)Block / 1048576.0) / Math.Max(io.Elapsed.TotalSeconds, 0.001);
            }
            finally { pin.Free(); }
        }

        private static void SurfaceScan(string device, long bytes, int maxSeconds)
        {
            TotalBytes = bytes;
            byte[] raw = new byte[Block + 8192];
            GCHandle pin = GCHandle.Alloc(raw, GCHandleType.Pinned);
            try
            {
                long address = pin.AddrOfPinnedObject().ToInt64();
                IntPtr buffer = new IntPtr((address + 4095L) & ~4095L);
                using (SafeFileHandle h = CreateFileW(device, GENERIC_READ, FILE_SHARE_READ | FILE_SHARE_WRITE, IntPtr.Zero, OPEN_EXISTING, FILE_FLAG_NO_BUFFERING | FILE_FLAG_SEQUENTIAL_SCAN, IntPtr.Zero))
                {
                    if (h.IsInvalid)
                    {
                        LastError = Marshal.GetLastWin32Error();
                        throw new Win32Exception(LastError);
                    }
                    Stopwatch sw = Stopwatch.StartNew();
                    long offset = 0;
                    while (offset < bytes && !stop)
                    {
                        if (maxSeconds > 0 && sw.Elapsed.TotalSeconds >= maxSeconds) break;
                        long remain = bytes - offset;
                        uint want = (uint)Math.Min((long)Block, remain - (remain % 4096L));
                        if (want == 0) break;
                        uint got;
                        bool ok = ReadFile(h, buffer, want, out got, IntPtr.Zero);
                        if (!ok)
                        {
                            int err = Marshal.GetLastWin32Error();
                            LastError = err;
                            if (offset == 0) throw new Win32Exception(err);
                            BadBlocks++;
                            if (FirstBadOffset < 0) FirstBadOffset = offset;
                            offset += want;
                            long position;
                            if (!SetFilePointerEx(h, offset, out position, 0)) throw new Win32Exception(Marshal.GetLastWin32Error());
                            if (BadBlocks >= 200)
                            {
                                Failure = "The scan stopped after 200 unreadable blocks.";
                                break;
                            }
                        }
                        else if (got == 0) break;
                        else offset += got;
                        BytesDone = offset;
                        Percent = (int)(offset * 100 / bytes);
                    }
                    ReadMBps = (offset / 1048576.0) / Math.Max(sw.Elapsed.TotalSeconds, 0.001);
                }
            }
            finally { pin.Free(); }
        }
    }

    public static class Audio
    {
        public static string Failure;

        [DllImport("winmm.dll", CharSet = CharSet.Unicode)]
        private static extern int mciSendStringW(string command, StringBuilder buffer, int bufferSize, IntPtr callback);

        private static void Tone(List<short> samples, int rate, double seconds, double f0, double f1, bool left, bool right)
        {
            int n = (int)(rate * seconds);
            int fade = rate / 50;
            double phase = 0.0;
            for (int i = 0; i < n; i++)
            {
                double t = (double)i / n;
                double f = f0 * Math.Pow(f1 / f0, t);
                phase += 2.0 * Math.PI * f / rate;
                double env = 1.0;
                if (i < fade) env = (double)i / fade;
                else if (i > n - fade) env = (double)(n - i) / fade;
                short s = (short)(Math.Sin(phase) * env * 0.45 * 32767.0);
                samples.Add(left ? s : (short)0);
                samples.Add(right ? s : (short)0);
            }
        }

        private static void Silence(List<short> samples, int rate, double seconds)
        {
            int n = (int)(rate * seconds);
            for (int i = 0; i < n; i++)
            {
                samples.Add(0);
                samples.Add(0);
            }
        }

        // Left speaker, right speaker, then a 120 Hz to 4 kHz sweep on both.
        public static byte[] BuildTestTone()
        {
            const int rate = 44100;
            List<short> s = new List<short>();
            Silence(s, rate, 0.25);
            Tone(s, rate, 1.2, 440.0, 440.0, true, false);
            Silence(s, rate, 0.35);
            Tone(s, rate, 1.2, 660.0, 660.0, false, true);
            Silence(s, rate, 0.35);
            Tone(s, rate, 3.0, 120.0, 4000.0, true, true);
            Silence(s, rate, 0.25);
            int dataBytes = s.Count * 2;
            using (MemoryStream ms = new MemoryStream())
            using (BinaryWriter w = new BinaryWriter(ms))
            {
                w.Write(Encoding.ASCII.GetBytes("RIFF"));
                w.Write(36 + dataBytes);
                w.Write(Encoding.ASCII.GetBytes("WAVE"));
                w.Write(Encoding.ASCII.GetBytes("fmt "));
                w.Write(16);
                w.Write((short)1);
                w.Write((short)2);
                w.Write(rate);
                w.Write(rate * 4);
                w.Write((short)4);
                w.Write((short)16);
                w.Write(Encoding.ASCII.GetBytes("data"));
                w.Write(dataBytes);
                for (int i = 0; i < s.Count; i++) w.Write(s[i]);
                w.Flush();
                return ms.ToArray();
            }
        }

        // Records from the default microphone and returns the peak level in
        // hundredths of a percent (0 to 10000), or -1.
        public static int RecordPeak(string path, int milliseconds)
        {
            Failure = null;
            const string alias = "laptopcheckrec";
            int rc = mciSendStringW("open new type waveaudio alias " + alias, null, 0, IntPtr.Zero);
            if (rc != 0)
            {
                Failure = "No recording device is available (MCI error " + rc + ").";
                return -1;
            }
            try
            {
                // 16-bit gives a usable noise floor; the 8-bit default stays if this is refused.
                mciSendStringW("set " + alias + " time format ms bitspersample 16 channels 1 samplespersec 44100 bytespersec 88200 alignment 2", null, 0, IntPtr.Zero);
                rc = mciSendStringW("record " + alias, null, 0, IntPtr.Zero);
                if (rc != 0)
                {
                    Failure = "Recording could not start (MCI error " + rc + ").";
                    return -1;
                }
                Thread.Sleep(milliseconds);
                mciSendStringW("stop " + alias, null, 0, IntPtr.Zero);
                rc = mciSendStringW("save " + alias + " \"" + path + "\" wait", null, 0, IntPtr.Zero);
                if (rc != 0)
                {
                    Failure = "The recording could not be saved (MCI error " + rc + ").";
                    return -1;
                }
            }
            finally { mciSendStringW("close " + alias, null, 0, IntPtr.Zero); }

            byte[] d = File.ReadAllBytes(path);
            try { File.Delete(path); } catch { }
            int bits = 8;
            int pos = 12;
            while (pos + 8 <= d.Length)
            {
                string id = Encoding.ASCII.GetString(d, pos, 4);
                int size = BitConverter.ToInt32(d, pos + 4);
                int body = pos + 8;
                if (size < 0 || body + size > d.Length) size = d.Length - body;
                if (id == "fmt " && size >= 16) bits = BitConverter.ToInt16(d, body + 14);
                if (id == "data")
                {
                    double peak = 0.0;
                    if (bits == 16)
                    {
                        for (int i = body; i + 1 < body + size; i += 2)
                        {
                            double v = Math.Abs((double)BitConverter.ToInt16(d, i)) / 32768.0;
                            if (v > peak) peak = v;
                        }
                    }
                    else
                    {
                        for (int i = body; i < body + size; i++)
                        {
                            double v = Math.Abs((double)d[i] - 128.0) / 128.0;
                            if (v > peak) peak = v;
                        }
                    }
                    return (int)Math.Round(peak * 10000.0);
                }
                pos = body + size + (size % 2);
            }
            Failure = "The recording contained no audio data.";
            return -1;
        }
    }
}
'@

# ---------------------------------------------------------------------------
# Output and result helpers
# ---------------------------------------------------------------------------
function Out-LC {
    param([string]$Text = '', [string]$Color = 'Gray', [string]$ReportText)
    Write-Host $Text -ForegroundColor $Color
    if ($PSBoundParameters.ContainsKey('ReportText')) { [void]$script:LC.Lines.Add($ReportText) }
    else { [void]$script:LC.Lines.Add($Text) }
}

function Start-LCSection {
    param([string]$Name, [string]$Title, [bool]$Scored = $true)
    $script:LC.Index++
    $s = @{ Name = $Name; Ok = 0; Warn = 0; Err = 0; Skip = 0; Score = $null; Detail = ''; Scored = $Scored; Status = '' }
    $script:LC.Current = $s
    [void]$script:LC.Sections.Add($s)
    Out-LC ''
    Out-LC ('=' * 70) 'DarkGray'
    Out-LC (' {0}/{1}  {2}' -f $script:LC.Index, $script:LC.Total, $Title) 'White'
    Out-LC ('=' * 70) 'DarkGray'
}

function Add-LCInfo {
    param([string]$Label, $Value, [string]$ReportValue)
    if ($null -eq $Value -or "$Value" -eq '') { return }
    $line = '  {0,-24} {1}' -f $Label, $Value
    if ($PSBoundParameters.ContainsKey('ReportValue')) {
        Out-LC $line -ReportText ('  {0,-24} {1}' -f $Label, $ReportValue)
    }
    else { Out-LC $line }
}

function Add-LCCheck {
    param(
        [ValidateSet('OK', 'WARN', 'ERROR', 'SKIP', 'INFO')][string]$Status,
        [string]$Title,
        [string]$Detail
    )
    $s = $script:LC.Current
    switch ($Status) {
        'OK'    { $tag = '[  OK  ]'; $color = 'Green';    $s.Ok++ }
        'WARN'  { $tag = '[ WARN ]'; $color = 'Yellow';   $s.Warn++ }
        'ERROR' { $tag = '[ERROR ]'; $color = 'Red';      $s.Err++ }
        'SKIP'  { $tag = '[ SKIP ]'; $color = 'DarkGray'; $s.Skip++ }
        default { $tag = '[ INFO ]'; $color = 'Cyan' }
    }
    $text = $Title
    if ($Detail) { $text = '{0} - {1}' -f $Title, $Detail }
    Write-Host ('  {0} ' -f $tag) -ForegroundColor $color -NoNewline
    Write-Host $text
    [void]$script:LC.Lines.Add(('  {0} {1}' -f $tag, $text))
}

function Complete-LCSection {
    param($Score = $null, [string]$Detail = '')
    $s = $script:LC.Current
    if ($s.Err -gt 0) { $s.Status = 'ERROR'; $color = 'Red' }
    elseif ($s.Warn -gt 0) { $s.Status = 'WARNING'; $color = 'Yellow' }
    elseif ($s.Ok -eq 0 -and $s.Skip -gt 0) { $s.Status = 'SKIPPED'; $color = 'DarkGray' }
    else { $s.Status = 'COMPLETED'; $color = 'Green' }
    $byStatus = [math]::Max(0, 100 - (10 * $s.Warn) - (40 * $s.Err))
    if (-not $s.Scored -or $s.Status -eq 'SKIPPED') { $Score = $null }
    elseif ($null -eq $Score) { $Score = $byStatus }
    else { $Score = [math]::Min([double]$Score, $byStatus) }
    if ($null -ne $Score) { $Score = [int][math]::Max(0, [math]::Min(100, [math]::Round([double]$Score))) }
    $s.Score = $Score
    $s.Detail = $Detail
    $line = '  Result: {0}' -f $s.Status
    if ($null -ne $Score) { $line += '   Health: {0} %' -f $Score }
    Out-LC ''
    Out-LC $line $color
}

function Show-LCProgress {
    param([string]$Text)
    if (-not $script:LCOpt.Interactive) { return }
    if ($Text.Length -gt 76) { $Text = $Text.Substring(0, 76) }
    Write-Host ("`r  " + $Text.PadRight(76)) -NoNewline
}

function Clear-LCProgress {
    if (-not $script:LCOpt.Interactive) { return }
    Write-Host ("`r" + (' ' * 79) + "`r") -NoNewline
}

function Test-LCConsoleKeys {
    try { $null = [Console]::KeyAvailable; return $true } catch { return $false }
}

function Test-LCKey {
    param([ConsoleKey[]]$Keys)
    try {
        while ([Console]::KeyAvailable) {
            $k = [Console]::ReadKey($true)
            if ($Keys -contains $k.Key) { return $true }
        }
    }
    catch { }
    return $false
}

function Clear-LCKeys {
    try { while ([Console]::KeyAvailable) { $null = [Console]::ReadKey($true) } } catch { }
}

function Read-LCChoice {
    param([string]$Question)
    if (-not $script:LCOpt.Interactive) { return 'S' }
    Clear-LCKeys
    while ($true) {
        $a = Read-Host ('  {0}  [Y] Yes  [N] No  [S] Skip' -f $Question)
        $r = $null
        if ($a -match '^\s*[yYdD]') { $r = 'Y' }
        elseif ($a -match '^\s*[nN]') { $r = 'N' }
        elseif ($a -match '^\s*[sS]') { $r = 'S' }
        if ($r) {
            [void]$script:LC.Lines.Add(('  {0}  Answer: {1}' -f $Question, $r))
            return $r
        }
    }
}

function Get-LCCim {
    param([string]$Class, [string]$Namespace = 'root\cimv2', [string]$Filter)
    try {
        $p = @{ ClassName = $Class; Namespace = $Namespace; ErrorAction = 'Stop' }
        if ($Filter) { $p.Filter = $Filter }
        return @(Get-CimInstance @p)
    }
    catch { return @() }
}

function Get-LCEvents {
    param([hashtable]$Filter)
    try { return @(Get-WinEvent -FilterHashtable $Filter -MaxEvents 500 -ErrorAction Stop) }
    catch { return @() }
}

function ConvertFrom-LCChars {
    param($Data)
    if ($null -eq $Data) { return '' }
    $chars = foreach ($c in @($Data)) { if ([int]$c -gt 0) { [char][int]$c } }
    return (-join $chars).Trim()
}

function Format-LCBytes {
    param([double]$Bytes)
    if ($Bytes -ge 1TB) { return '{0:N1} TB' -f ($Bytes / 1TB) }
    if ($Bytes -ge 1GB) { return '{0:N1} GB' -f ($Bytes / 1GB) }
    return '{0:N0} MB' -f ($Bytes / 1MB)
}

function Format-LCCapacity {
    param([double]$Bytes)
    if ($Bytes -ge 1e12) { return '{0:N1} TB' -f ($Bytes / 1e12) }
    return '{0:N0} GB' -f ($Bytes / 1e9)
}

function Get-LCDeviceError {
    param([int]$Code)
    switch ($Code) {
        1  { 'not configured correctly (code 1)' }
        10 { 'cannot start (code 10)' }
        12 { 'not enough free resources (code 12)' }
        14 { 'needs a restart (code 14)' }
        18 { 'driver must be reinstalled (code 18)' }
        19 { 'registry configuration damaged (code 19)' }
        22 { 'disabled (code 22)' }
        24 { 'not present or not working (code 24)' }
        28 { 'driver not installed (code 28)' }
        31 { 'driver could not be loaded (code 31)' }
        32 { 'driver disabled (code 32)' }
        39 { 'driver missing or corrupted (code 39)' }
        43 { 'stopped because it reported a hardware problem (code 43)' }
        45 { 'not connected (code 45)' }
        52 { 'driver signature not valid (code 52)' }
        default { 'problem code {0}' -f $Code }
    }
}

# Reports a list of PnP devices; returns the number that work.
function Add-LCDeviceChecks {
    param([object[]]$Devices, [string]$Kind)
    $working = 0
    foreach ($d in @($Devices)) {
        if ($null -eq $d) { continue }
        $code = [int]$d.ConfigManagerErrorCode
        $name = [string]$d.Name
        if (-not $name) { $name = [string]$d.Caption }
        if ($code -eq 0) {
            $working++
            Add-LCCheck OK ('{0} working' -f $Kind) $name
        }
        elseif ($code -eq 22) {
            Add-LCCheck WARN ('{0} disabled' -f $Kind) ('{0} is disabled in Device Manager' -f $name)
            [void]$script:LC.Reported.Add([string]$d.DeviceID)
        }
        else {
            Add-LCCheck ERROR ('{0} problem' -f $Kind) ('{0}: {1}' -f $name, (Get-LCDeviceError $code))
            [void]$script:LC.Reported.Add([string]$d.DeviceID)
        }
    }
    return $working
}

function Add-LCMissing {
    param([string]$Title, [string]$Detail)
    if ($script:LC.IsLaptop) { Add-LCCheck ERROR $Title $Detail }
    else { Add-LCCheck SKIP $Title ('{0} (this computer is not a laptop)' -f $Detail) }
}

function Initialize-LCEngine {
    if ('LaptopCheckEngineV2.Cpu' -as [type]) { return $true }
    try {
        Add-Type -TypeDefinition $script:LCEngineSource -Language CSharp -ErrorAction Stop
        return $true
    }
    catch {
        $script:LC.EngineError = $_.Exception.Message
        return $false
    }
}

# Runs a script block on a separate STA thread (needed for windows).
function Invoke-LCSta {
    param([scriptblock]$Script, [object[]]$Arguments, [int]$TimeoutSeconds = 120, [scriptblock]$Tick)
    $rs = [runspacefactory]::CreateRunspace()
    try { $rs.ApartmentState = [System.Threading.ApartmentState]::STA } catch { }
    try { $rs.ThreadOptions = 'ReuseThread' } catch { }
    $rs.Open()
    $ps = [powershell]::Create()
    $ps.Runspace = $rs
    [void]$ps.AddScript($Script.ToString())
    foreach ($a in @($Arguments)) { [void]$ps.AddArgument($a) }
    $handle = $ps.BeginInvoke()
    $sw = [System.Diagnostics.Stopwatch]::StartNew()
    $timedOut = $false
    while (-not $handle.IsCompleted) {
        if ($Tick) { & $Tick } else { Start-Sleep -Milliseconds 200 }
        if ($sw.Elapsed.TotalSeconds -gt $TimeoutSeconds) { $timedOut = $true; break }
    }
    if ($timedOut) {
        try { [void]$ps.BeginStop($null, $null) } catch { }
        return @{ Ok = $false; Error = 'The test window did not respond in time.' }
    }
    $out = $null
    try { $out = $ps.EndInvoke($handle) }
    catch { $out = @(@{ Ok = $false; Error = $_.Exception.Message }) }
    try { $ps.Dispose(); $rs.Dispose() } catch { }
    if ($out -and $out.Count -gt 0) { return $out[$out.Count - 1] }
    return @{ Ok = $false; Error = 'The test returned no result.' }
}

# ---------------------------------------------------------------------------
# 1. Model
# ---------------------------------------------------------------------------
function Test-LCModel {
    Start-LCSection 'Model' 'MODEL' $false
    $cs = @(Get-LCCim Win32_ComputerSystem)[0]
    $csp = @(Get-LCCim Win32_ComputerSystemProduct)[0]
    $bios = @(Get-LCCim Win32_BIOS)[0]
    $os = @(Get-LCCim Win32_OperatingSystem)[0]
    $enc = @(Get-LCCim Win32_SystemEnclosure)[0]
    $script:LC.OS = $os

    $laptopTypes = 8, 9, 10, 11, 12, 14, 18, 21, 30, 31, 32
    $isLaptop = $false
    if ($enc) { foreach ($t in @($enc.ChassisTypes)) { if ($laptopTypes -contains [int]$t) { $isLaptop = $true } } }
    if (@(Get-LCCim Win32_Battery).Count -gt 0) { $isLaptop = $true }
    $script:LC.IsLaptop = $isLaptop

    $maker = ([string]$cs.Manufacturer).Trim()
    $model = ([string]$cs.Model).Trim()
    $machine = ''
    if ($maker -match 'LENOVO' -and $csp -and $csp.Version -and ([string]$csp.Version) -notmatch '^(Lenovo Product|None|Not Available|INVALID)?$') {
        $machine = $model
        $model = ([string]$csp.Version).Trim()
    }
    $serial = ([string]$bios.SerialNumber).Trim()
    $script:LC.Model = ('{0} {1}' -f $maker, $model).Trim()
    $script:LC.Serial = $serial

    Add-LCInfo 'Manufacturer' $maker
    Add-LCInfo 'Model' $model
    Add-LCInfo 'Machine type' $machine
    Add-LCInfo 'Serial number' $serial
    if ($bios) {
        $biosText = [string]$bios.SMBIOSBIOSVersion
        if ($bios.ReleaseDate) { $biosText += ', released {0}' -f ([datetime]$bios.ReleaseDate).ToString('yyyy-MM-dd') }
        Add-LCInfo 'BIOS' $biosText
    }
    if ($isLaptop) { Add-LCInfo 'Type' 'Laptop' } else { Add-LCInfo 'Type' 'Desktop or virtual machine' }
    if ($os) {
        Add-LCInfo 'Windows' ('{0}, {1}' -f (([string]$os.Caption) -replace '^Microsoft\s+', ''), $os.OSArchitecture)
        if ($os.InstallDate) {
            $days = [int]((Get-Date) - [datetime]$os.InstallDate).TotalDays
            $script:LC.InstallDays = $days
            Add-LCInfo 'Windows installed' ('{0} ({1} days ago)' -f ([datetime]$os.InstallDate).ToString('yyyy-MM-dd'), $days)
        }
    }

    if ($maker -and $model) { Add-LCCheck OK 'Computer identified' $script:LC.Model }
    else { Add-LCCheck WARN 'Computer not fully identified' 'The firmware does not report the manufacturer or the model' }
    if (-not $serial -or $serial -match '^(0+|To be filled.*|Default string|System Serial Number|None|INVALID)$') {
        Add-LCCheck WARN 'Serial number missing' 'The firmware has no valid serial number (the mainboard may have been replaced)'
    }
    elseif ($maker -match 'LENOVO') {
        Add-LCCheck INFO 'Warranty' ('Check serial {0} at https://pcsupport.lenovo.com/warrantylookup' -f $serial)
    }
    Complete-LCSection
}

# ---------------------------------------------------------------------------
# 2. Windows license
# ---------------------------------------------------------------------------
function Get-LCInstalledKey {
    try {
        $id = (Get-ItemProperty -LiteralPath 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion' -Name DigitalProductId -ErrorAction Stop).DigitalProductId
        if (-not $id -or $id.Length -lt 67) { return $null }
        $key = New-Object 'int[]' 15
        for ($i = 0; $i -lt 15; $i++) { $key[$i] = [int]$id[52 + $i] }
        $isNew = ([int][math]::Floor($key[14] / 6)) -band 1
        $key[14] = ($key[14] -band 0xF7) -bor (($isNew -band 2) * 4)
        $chars = 'BCDFGHJKMPQRTVWXY2346789'
        $out = ''
        $last = 0
        for ($i = 24; $i -ge 0; $i--) {
            $cur = 0
            for ($j = 14; $j -ge 0; $j--) {
                $cur = ($cur * 256) + $key[$j]
                $key[$j] = [int][math]::Floor($cur / 24)
                $cur = $cur % 24
            }
            $out = $chars[$cur] + $out
            $last = $cur
        }
        if ($isNew -eq 1) { $out = $out.Substring(1, $last) + 'N' + $out.Substring($last + 1) }
        if ($out.Length -ne 25 -or $out -match '^B{20}') { return $null }
        return ('{0}-{1}-{2}-{3}-{4}' -f $out.Substring(0, 5), $out.Substring(5, 5), $out.Substring(10, 5), $out.Substring(15, 5), $out.Substring(20, 5))
    }
    catch { return $null }
}

function Get-LCMaskedKey {
    param([string]$Key)
    if (-not $Key -or $Key.Length -lt 5) { return '' }
    return 'XXXXX-XXXXX-XXXXX-XXXXX-' + $Key.Substring($Key.Length - 5)
}

function Test-LCWindows {
    Start-LCSection 'Windows' 'WINDOWS LICENSE' $false
    $os = $script:LC.OS
    $edition = ''
    if ($os) { $edition = ([string]$os.Caption) -replace '^Microsoft\s+', '' }
    Add-LCInfo 'Edition' $edition
    try {
        $cv = Get-ItemProperty -LiteralPath 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion' -ErrorAction Stop
        $ver = [string]$cv.DisplayVersion
        if (-not $ver) { $ver = [string]$cv.ReleaseId }
        if ($os) { Add-LCInfo 'Version' ('{0} (build {1})' -f $ver, $os.BuildNumber) }
    }
    catch { }

    $products = @(Get-LCCim SoftwareLicensingProduct -Filter "ApplicationID='55c92734-d682-4d71-983e-d6ec3f16059f' AND PartialProductKey IS NOT NULL")
    $lic = @($products | Where-Object { [int]$_.LicenseStatus -eq 1 })[0]
    if (-not $lic) { $lic = $products[0] }
    $svc = @(Get-LCCim SoftwareLicensingService)[0]

    if (-not $lic) {
        Add-LCCheck ERROR 'Windows is not licensed' 'No product key is installed'
        Complete-LCSection -Detail 'no product key installed'
        return
    }

    $statusNames = @{ 0 = 'Unlicensed'; 1 = 'Licensed'; 2 = 'Initial grace period'; 3 = 'Additional grace period'; 4 = 'Non-genuine grace period'; 5 = 'Notification mode'; 6 = 'Extended grace period' }
    $status = [int]$lic.LicenseStatus
    $channel = ('{0} {1}' -f $lic.ProductKeyChannel, $lic.Description).Trim()
    $graceDays = [int][math]::Ceiling([double]$lic.GracePeriodRemaining / 1440)
    Add-LCInfo 'License status' $statusNames[$status]
    Add-LCInfo 'License channel' ([string]$lic.ProductKeyChannel)
    Add-LCInfo 'License description' ([string]$lic.Description)

    $verdict = 'ORIGINAL'
    $verdictWhy = ''

    if ($status -eq 1) { Add-LCCheck OK 'Windows is activated' $edition }
    else {
        Add-LCCheck ERROR 'Windows is not activated' ('Status: {0}' -f $statusNames[$status])
        $verdict = 'NOT ACTIVATED'
    }

    $kind = 'other'
    if ($channel -match 'KMS|GVLK') {
        $kind = 'kms'
        $server = [string]$lic.DiscoveredKeyManagementServiceMachineName
        if (-not $server) { $server = [string]$lic.KeyManagementServiceMachine }
        if (-not $server -and $svc) { $server = [string]$svc.KeyManagementServiceMachine }
        $text = 'Volume license activated through a KMS server'
        if ($server) { $text += ' ({0})' -f $server }
        $text += '. Company computers and unauthorised activators work this way. It is not a personal license and it must renew every 180 days.'
        Add-LCCheck WARN 'License type: Volume (KMS)' $text
        if ($verdict -eq 'ORIGINAL') { $verdict = 'NOT A PERSONAL LICENSE'; $verdictWhy = 'KMS volume activation' }
    }
    elseif ($channel -match 'MAK') {
        $kind = 'mak'
        Add-LCCheck WARN 'License type: Volume (MAK)' 'Volume key intended for organisations. Valid only when supplied by the company that owns it or by an authorised refurbisher.'
        if ($verdict -eq 'ORIGINAL') { $verdict = 'NOT A PERSONAL LICENSE'; $verdictWhy = 'volume (MAK) key' }
    }
    elseif ($channel -match 'EVAL') {
        $kind = 'eval'
        Add-LCCheck WARN 'License type: Evaluation' 'Time-limited evaluation copy of Windows'
        if ($verdict -eq 'ORIGINAL') { $verdict = 'EVALUATION COPY'; $verdictWhy = 'evaluation license' }
    }
    elseif ($channel -match 'OEM') {
        $kind = 'oem'
        if ($channel -match 'OEM[:_]DM') { Add-LCCheck OK 'License type: OEM' 'License supplied by the manufacturer, key stored in the firmware' }
        else { Add-LCCheck OK 'License type: OEM' 'License supplied with the computer' }
        $verdictWhy = 'OEM license from the manufacturer'
    }
    elseif ($channel -match 'RETAIL') {
        $kind = 'retail'
        Add-LCCheck OK 'License type: Retail' 'Retail or digital license'
        $verdictWhy = 'retail or digital license'
    }
    else { Add-LCCheck INFO 'License type' $channel }

    if ($status -eq 1) {
        if ([double]$lic.GracePeriodRemaining -eq 0) { Add-LCCheck OK 'Activation is permanent' 'No expiry date' }
        elseif ($kind -eq 'kms') { Add-LCCheck INFO 'Activation expires' ('in {0} days unless the KMS server renews it' -f $graceDays) }
        else { Add-LCCheck WARN 'Activation expires' ('in {0} days' -f $graceDays) }
    }

    if ($null -ne $lic.GenuineStatus) {
        if ([int]$lic.GenuineStatus -eq 0) { Add-LCCheck OK 'Genuine validation passed' 'Windows reports the installation as genuine' }
        else {
            Add-LCCheck ERROR 'Genuine validation failed' ('Windows genuine status code {0}' -f [int]$lic.GenuineStatus)
            $verdict = 'NOT GENUINE'
        }
    }

    $firmwareKey = ''
    $firmwareEdition = ''
    if ($svc) {
        $firmwareKey = ([string]$svc.OA3xOriginalProductKey).Trim()
        $firmwareEdition = ([string]$svc.OA3xOriginalProductKeyDescription).Trim()
    }
    $installedKey = Get-LCInstalledKey
    $partial = [string]$lic.PartialProductKey

    if ($firmwareKey) {
        $text = 'The manufacturer stored a Windows license key in this laptop'
        if ($firmwareEdition) { $text += ' ({0})' -f $firmwareEdition }
        Add-LCCheck OK 'Firmware license key found' $text
        if ($partial -and $firmwareKey.EndsWith($partial)) { Add-LCCheck OK 'Installed key matches the firmware key' 'Windows is activated with the original key of this laptop' }
        else { Add-LCCheck INFO 'Installed key differs from the firmware key' 'The edition was changed or another key was entered after purchase' }
        if ($firmwareEdition -match 'Core' -and $edition -match '\bPro\b') {
            Add-LCCheck INFO 'Edition upgrade' 'The laptop was sold with Windows Home; Pro comes from a later upgrade key'
        }
    }
    else {
        Add-LCCheck INFO 'No license key in the firmware' 'The laptop was sold without Windows, or the mainboard was replaced'
    }

    $generic = @{
        'VK7JG-NPHTM-C97JM-9MPGT-3V66T' = 'generic Windows Pro key: the real license is a digital license tied to this hardware'
        'YTMG3-N6DKC-DKB77-7M9GH-8HVX7' = 'generic Windows Home key: the real license is a digital license tied to this hardware'
        'BT79Q-G7N6G-PGBYW-4YWX6-6F4BT' = 'generic Windows Home Single Language key: the real license is a digital license tied to this hardware'
        'W269N-WFGWX-YVC9B-4J6C9-T83GX' = 'public KMS client key for Windows Pro, not a purchased key'
        'TX9XD-98N7V-6WMQ6-BX7FG-H8Q99' = 'public KMS client key for Windows Home, not a purchased key'
        'NPPR9-FWDCX-D2C8J-H872K-2YT43' = 'public KMS client key for Windows Enterprise, not a purchased key'
    }

    Out-LC ''
    if ($script:LCOpt.HideKey) {
        Add-LCInfo 'Product key' 'hidden (-HideKey)'
    }
    else {
        if ($firmwareKey) { Add-LCInfo 'Firmware key (OEM)' $firmwareKey -ReportValue (Get-LCMaskedKey $firmwareKey) }
        if ($installedKey) { Add-LCInfo 'Installed key' $installedKey -ReportValue (Get-LCMaskedKey $installedKey) }
        elseif ($partial) { Add-LCInfo 'Installed key' ('XXXXX-XXXXX-XXXXX-XXXXX-{0}' -f $partial) }
        if ($installedKey -and $generic.ContainsKey($installedKey)) { Add-LCCheck INFO 'Installed key is generic' $generic[$installedKey] }

        $mainKey = $firmwareKey
        if (-not $mainKey) { $mainKey = $installedKey }
        if ($mainKey) {
            $script:LC.KeyFound = $true
            if ($script:LCOpt.Interactive) {
                try {
                    Set-Clipboard -Value $mainKey -ErrorAction Stop
                    Out-LC '  The product key was copied to the clipboard.' 'Cyan'
                }
                catch { Out-LC '  The product key could not be copied to the clipboard.' 'DarkGray' }
            }
            if (-not $script:LCOpt.NoReport) {
                try {
                    $dir = [Environment]::GetFolderPath('Desktop')
                    if (-not $dir -or -not (Test-Path -LiteralPath $dir)) { $dir = $env:TEMP }
                    $keyFile = Join-Path $dir 'LaptopCheck-WindowsKey.txt'
                    $content = @(
                        'Windows product key',
                        ('Saved by LaptopCheck on {0}' -f (Get-Date).ToString('yyyy-MM-dd HH:mm')),
                        '',
                        ('Computer:           {0}' -f $script:LC.Model),
                        ('Serial number:      {0}' -f $script:LC.Serial),
                        ('Edition:            {0}' -f $edition),
                        ('License channel:    {0}' -f $lic.ProductKeyChannel),
                        ('License status:     {0}' -f $statusNames[$status]),
                        ('Firmware key (OEM): {0}' -f $firmwareKey),
                        ('Installed key:      {0}' -f $installedKey),
                        '',
                        'Keep this file private.'
                    )
                    Set-Content -LiteralPath $keyFile -Value $content -Encoding UTF8 -ErrorAction Stop
                    $script:LC.KeyFile = $keyFile
                    Out-LC ('  The product key was saved to {0}' -f $keyFile) 'Cyan' -ReportText ('  The product key was saved to {0}' -f $keyFile)
                }
                catch { Out-LC ('  The product key file could not be saved: {0}' -f $_.Exception.Message) 'DarkGray' }
            }
        }
        else { Add-LCCheck INFO 'Product key not readable' 'Windows does not expose the full key on this installation' }
    }

    $line = '  License verdict: {0}' -f $verdict
    if ($verdictWhy) { $line += ' ({0})' -f $verdictWhy }
    $color = 'Green'
    if ($verdict -ne 'ORIGINAL') { $color = 'Yellow' }
    Out-LC ''
    Out-LC $line $color
    $detail = '{0}, {1}' -f $edition, $verdict.ToLower()
    Complete-LCSection -Detail $detail
}

# ---------------------------------------------------------------------------
# 3. Battery
# ---------------------------------------------------------------------------
function Test-LCBattery {
    Start-LCSection 'Battery' 'BATTERY'
    $wb = @(Get-LCCim Win32_Battery)
    $packs = @()

    $xmlPath = Join-Path $env:TEMP ('laptopcheck-battery-{0}.xml' -f $PID)
    try {
        $null = & powercfg.exe /batteryreport /xml /output $xmlPath 2>&1
        if (Test-Path -LiteralPath $xmlPath) {
            [xml]$doc = Get-Content -LiteralPath $xmlPath -Raw -ErrorAction Stop
            foreach ($b in @($doc.BatteryReport.Batteries.Battery)) {
                if ($null -eq $b) { continue }
                $packs += [pscustomobject]@{
                    Name         = ([string]$b.Id).Trim()
                    Manufacturer = ([string]$b.Manufacturer).Trim()
                    Chemistry    = ([string]$b.Chemistry).Trim()
                    Design       = [double]$b.DesignCapacity
                    Full         = [double]$b.FullChargeCapacity
                    Cycles       = [int]$b.CycleCount
                }
            }
        }
    }
    catch { }
    finally { Remove-Item -LiteralPath $xmlPath -Force -ErrorAction SilentlyContinue }

    if (@($packs | Where-Object { $_.Design -gt 0 -and $_.Full -gt 0 }).Count -eq 0) {
        $packs = @()
        $static = @(Get-LCCim BatteryStaticData 'root\wmi')
        $fullCap = @(Get-LCCim BatteryFullChargedCapacity 'root\wmi')
        $cycles = @(Get-LCCim BatteryCycleCount 'root\wmi')
        foreach ($f in $fullCap) {
            $inst = [string]$f.InstanceName
            $s = @($static | Where-Object { $_.InstanceName -eq $inst })[0]
            $c = @($cycles | Where-Object { $_.InstanceName -eq $inst })[0]
            $design = 0.0
            if ($s) { $design = [double]$s.DesignedCapacity }
            if ($design -le 0 -and $wb.Count -gt 0 -and $wb[0].DesignCapacity) { $design = [double]$wb[0].DesignCapacity }
            $cyc = 0
            if ($c) { $cyc = [int]$c.CycleCount }
            $name = ''
            if ($s) { $name = ([string]$s.DeviceName).Trim() }
            $packs += [pscustomobject]@{ Name = $name; Manufacturer = ''; Chemistry = ''; Design = $design; Full = [double]$f.FullChargedCapacity; Cycles = $cyc }
        }
    }
    $packs = @($packs | Where-Object { $_.Full -gt 0 })

    if ($wb.Count -eq 0 -and $packs.Count -eq 0) {
        Add-LCMissing 'No battery detected' 'The battery is missing, disconnected or dead'
        Complete-LCSection -Detail 'no battery'
        return
    }

    if ($wb.Count -gt 0) {
        $state = [int]$wb[0].BatteryStatus
        $script:LC.OnBattery = ($state -eq 1 -or $state -eq 4 -or $state -eq 5)
        $power = 'On AC power'
        if ($script:LC.OnBattery) { $power = 'On battery power' }
        Add-LCInfo 'Power source' $power
        if ($null -ne $wb[0].EstimatedChargeRemaining) { Add-LCInfo 'Charge level' ('{0} %' -f $wb[0].EstimatedChargeRemaining) }
    }

    $totalDesign = 0.0
    $totalFull = 0.0
    $maxCycles = 0
    $n = 0
    foreach ($p in $packs) {
        $n++
        $label = 'Battery'
        if ($packs.Count -gt 1) { $label = 'Battery {0}' -f $n }
        $desc = (@($p.Name, $p.Manufacturer, $p.Chemistry) | Where-Object { $_ }) -join ', '
        Add-LCInfo $label $desc
        if ($p.Design -gt 0) { Add-LCInfo '  Design capacity' ('{0:N1} Wh' -f ($p.Design / 1000)) }
        Add-LCInfo '  Full charge capacity' ('{0:N1} Wh' -f ($p.Full / 1000))
        if ($p.Cycles -gt 0) { Add-LCInfo '  Cycle count' $p.Cycles } else { Add-LCInfo '  Cycle count' 'not reported by this battery' }
        if ($p.Design -gt 0) {
            Add-LCInfo '  Health' ('{0} %' -f [int][math]::Min(100, [math]::Round(100 * $p.Full / $p.Design)))
            $totalDesign += $p.Design
            $totalFull += [math]::Min($p.Full, $p.Design)
        }
        if ($p.Cycles -gt $maxCycles) { $maxCycles = $p.Cycles }
    }
    if ($maxCycles -gt 0) { $script:LC.BatteryCycles = $maxCycles }

    if ($totalDesign -le 0) {
        Add-LCCheck WARN 'Battery health unknown' 'The battery does not report its design capacity'
        Complete-LCSection -Detail 'capacity not reported'
        return
    }

    $health = [int][math]::Round(100 * $totalFull / $totalDesign)
    $capText = '{0:N1} of {1:N1} Wh' -f ($totalFull / 1000), ($totalDesign / 1000)
    if ($health -ge 80) { Add-LCCheck OK ('Battery health {0} %' -f $health) ('Good, holds {0}' -f $capText) }
    elseif ($health -ge 50) { Add-LCCheck WARN ('Battery health {0} %' -f $health) ('Worn, holds {0}; expect a shorter runtime' -f $capText) }
    else { Add-LCCheck ERROR ('Battery health {0} %' -f $health) ('Heavily worn, holds {0}; replace the battery' -f $capText) }

    $detail = $capText
    if ($maxCycles -gt 0) {
        if ($maxCycles -lt 300) { $wear = 'low use' }
        elseif ($maxCycles -lt 800) { $wear = 'moderate use' }
        else { $wear = 'heavy use' }
        Add-LCCheck INFO ('Charge cycles: {0}' -f $maxCycles) ('The battery has been through {0} full charge cycles ({1})' -f $maxCycles, $wear)
        $detail = '{0} charge cycles, {1}' -f $maxCycles, $capText
    }
    else {
        Add-LCCheck INFO 'Charge cycles: not reported' 'This battery does not report its cycle count to Windows'
        $script:LC.BatteryCyclesMissing = $true
    }
    Complete-LCSection -Score $health -Detail $detail
}

# ---------------------------------------------------------------------------
# 4. Processor
# ---------------------------------------------------------------------------
function Get-LCTemperature {
    $max = $null
    foreach ($z in @(Get-LCCim MSAcpi_ThermalZoneTemperature 'root\wmi')) {
        $c = ([double]$z.CurrentTemperature / 10) - 273.15
        if ($c -gt 5 -and $c -lt 130 -and ($null -eq $max -or $c -gt $max)) { $max = $c }
    }
    if ($null -ne $max) { return [int][math]::Round($max) }
    return $null
}

function Test-LCProcessor {
    Start-LCSection 'Processor' 'PROCESSOR'
    $cpus = @(Get-LCCim Win32_Processor)
    $cpu = $cpus[0]
    $threads = [Environment]::ProcessorCount
    $nominal = 0
    if ($cpu) {
        $cores = ($cpus | Measure-Object -Property NumberOfCores -Sum).Sum
        $nominal = [int]$cpu.MaxClockSpeed
        Add-LCInfo 'Processor' (([string]$cpu.Name).Trim() -replace '\s+', ' ')
        Add-LCInfo 'Cores / threads' ('{0} / {1}' -f $cores, $threads)
        if ($nominal -gt 0) { Add-LCInfo 'Nominal speed' ('{0:N2} GHz' -f ($nominal / 1000)) }
    }
    $idleTemp = Get-LCTemperature
    if ($null -ne $idleTemp) { Add-LCInfo 'Temperature (idle)' ('{0} C' -f $idleTemp) }

    $whea = @(Get-LCEvents @{ LogName = 'System'; ProviderName = 'Microsoft-Windows-WHEA-Logger'; StartTime = (Get-Date).AddDays(-90) })
    $fatal = @($whea | Where-Object { $_.Level -eq 1 -or $_.Level -eq 2 }).Count
    $corrected = @($whea | Where-Object { $_.Level -eq 3 }).Count
    if ($fatal -gt 0) { Add-LCCheck ERROR 'Hardware errors in the Windows log' ('{0} fatal hardware error(s) in the last 90 days (WHEA)' -f $fatal) }
    elseif ($corrected -gt 0) { Add-LCCheck WARN 'Corrected hardware errors in the Windows log' ('{0} corrected hardware error(s) in the last 90 days (WHEA)' -f $corrected) }
    else { Add-LCCheck OK 'No hardware errors in the Windows log' 'No WHEA events in the last 90 days' }

    if (-not $script:LC.Engine) {
        Add-LCCheck SKIP 'Stress test' ('The test engine could not be loaded: {0}' -f $script:LC.EngineError)
        Complete-LCSection -Detail 'stress test skipped'
        return
    }

    $seconds = 60
    if ($script:LCOpt.Full) { $seconds = 600 }
    if ($script:LCOpt.CpuSeconds -gt 0) { $seconds = $script:LCOpt.CpuSeconds }
    Out-LC ('  Running the stress test on {0} threads for {1} seconds...' -f $threads, $seconds) 'DarkGray'

    $perf = New-Object System.Collections.ArrayList
    $maxTemp = $idleTemp
    [LaptopCheckEngineV2.Cpu]::Start($threads, $seconds)
    $sw = [System.Diagnostics.Stopwatch]::StartNew()
    while ([LaptopCheckEngineV2.Cpu]::Running -gt 0) {
        Start-Sleep -Milliseconds 900
        $p = @(Get-LCCim Win32_PerfFormattedData_Counters_ProcessorInformation -Filter "Name='_Total'")[0]
        $pp = 0
        if ($p) { $pp = [double]$p.PercentProcessorPerformance }
        if ($pp -gt 0) { [void]$perf.Add($pp) }
        $t = Get-LCTemperature
        if ($null -ne $t -and ($null -eq $maxTemp -or $t -gt $maxTemp)) { $maxTemp = $t }
        $text = 'Stress test {0:N0} / {1} s' -f [math]::Min($sw.Elapsed.TotalSeconds, $seconds), $seconds
        if ($pp -gt 0 -and $nominal -gt 0) { $text += '   {0:N2} GHz' -f ($nominal * $pp / 100000) }
        if ($null -ne $t) { $text += '   {0} C' -f $t }
        Show-LCProgress $text
        if ($sw.Elapsed.TotalSeconds -gt ($seconds + 45)) { [LaptopCheckEngineV2.Cpu]::Stop(); Start-Sleep -Seconds 2; break }
    }
    Clear-LCProgress
    $errors = [LaptopCheckEngineV2.Cpu]::Errors
    $iterations = [LaptopCheckEngineV2.Cpu]::Iterations
    $elapsed = [math]::Max(1, $sw.Elapsed.TotalSeconds)

    if ($errors -gt 0) {
        Add-LCCheck ERROR 'Stress test failed' ('{0} wrong calculation result(s) in {1:N0} s. The processor is unstable (overheating, failing or overclocked).' -f $errors, $elapsed)
    }
    elseif ($iterations -le 0) { Add-LCCheck WARN 'Stress test did not run' 'No work was completed' }
    else { Add-LCCheck OK 'Stress test passed' ('{0} threads at full load for {1:N0} s, every result correct' -f $threads, $elapsed) }

    if ($perf.Count -ge 6 -and $nominal -gt 0) {
        $avg = ($perf | Measure-Object -Average).Average
        $tailCount = [int][math]::Max(3, [math]::Floor($perf.Count / 3))
        $tail = @($perf | Select-Object -Last $tailCount)
        $tailAvg = ($tail | Measure-Object -Average).Average
        Add-LCInfo 'Speed under load' ('{0:N2} GHz average, {1:N2} GHz at the end ({2:N0} % of nominal)' -f ($nominal * $avg / 100000), ($nominal * $tailAvg / 100000), $tailAvg)
        if ($tailAvg -lt 65) {
            $why = 'Check the fan, the vents and the thermal paste.'
            if ($script:LC.OnBattery) { $why = 'The laptop is on battery power, which limits speed. Repeat the test on the charger.' }
            Add-LCCheck WARN 'Processor slows down under load' ('Speed dropped to {0:N0} % of nominal. {1}' -f $tailAvg, $why)
        }
        else { Add-LCCheck OK 'No throttling below nominal speed' ('Held {0:N0} % of nominal speed at the end of the test' -f $tailAvg) }
    }
    if ($null -ne $maxTemp) {
        Add-LCInfo 'Temperature (peak)' ('{0} C' -f $maxTemp)
        if ($maxTemp -ge 95) { Add-LCCheck WARN 'High temperature' ('Thermal sensor reached {0} C under load' -f $maxTemp) }
    }
    elseif (-not $script:LC.IsAdmin) { Add-LCInfo 'Temperature' 'not available without Administrator rights' }
    else { Add-LCInfo 'Temperature' 'this model does not expose a thermal sensor to Windows' }

    $detail = 'stress test passed'
    if ($errors -gt 0) { $detail = '{0} calculation errors' -f $errors }
    Complete-LCSection -Detail $detail
}

# ---------------------------------------------------------------------------
# 5. Memory
# ---------------------------------------------------------------------------
function Test-LCMemory {
    Start-LCSection 'Memory' 'MEMORY (RAM)'
    $types = @{ 20 = 'DDR'; 21 = 'DDR2'; 24 = 'DDR3'; 26 = 'DDR4'; 27 = 'LPDDR'; 28 = 'LPDDR2'; 29 = 'LPDDR3'; 30 = 'LPDDR4'; 34 = 'DDR5'; 35 = 'LPDDR5' }
    $modules = @(Get-LCCim Win32_PhysicalMemory)
    $arrays = @(Get-LCCim Win32_PhysicalMemoryArray)
    $installed = 0.0
    foreach ($m in $modules) {
        $installed += [double]$m.Capacity
        $type = $types[[int]$m.SMBIOSMemoryType]
        $speed = [int]$m.ConfiguredClockSpeed
        if ($speed -le 0) { $speed = [int]$m.Speed }
        $parts = @((Format-LCBytes ([double]$m.Capacity)))
        if ($type) { $parts += $type }
        if ($speed -gt 0) { $parts += ('{0} MHz' -f $speed) }
        $maker = ([string]$m.Manufacturer).Trim()
        $part = ([string]$m.PartNumber).Trim()
        if ($maker -and $maker -notmatch '^(Unknown|Undefined|0+)$') { $parts += $maker }
        if ($part -and $part -notmatch '^(None|Unknown|Undefined)$') { $parts += $part }
        $slot = ([string]$m.DeviceLocator).Trim()
        if (-not $slot) { $slot = 'Module' }
        Add-LCInfo $slot ($parts -join ', ')
    }
    $slots = ($arrays | Measure-Object -Property MemoryDevices -Sum).Sum
    if ($installed -gt 0) { Add-LCInfo 'Installed' (Format-LCBytes $installed) }
    if ($slots -gt 0) { Add-LCInfo 'Slots used' ('{0} of {1}' -f $modules.Count, $slots) }

    $diag = @(Get-LCEvents @{ LogName = 'System'; ProviderName = 'Microsoft-Windows-MemoryDiagnostics-Results' })
    if ($diag.Count -gt 0) {
        $last = $diag[0]
        $when = $last.TimeCreated.ToString('yyyy-MM-dd')
        if ($last.Id -eq 1102 -or $last.Id -eq 1202) { Add-LCCheck ERROR 'Windows Memory Diagnostic found errors' ('Last run on {0} reported faulty memory' -f $when) }
        elseif ($last.Id -eq 1101 -or $last.Id -eq 1201) { Add-LCCheck OK 'Windows Memory Diagnostic passed' ('Last run on {0} found no errors' -f $when) }
    }

    if (-not $script:LC.Engine) {
        Add-LCCheck SKIP 'Memory test' ('The test engine could not be loaded: {0}' -f $script:LC.EngineError)
        Complete-LCSection -Detail 'test skipped'
        return
    }

    $os = @(Get-LCCim Win32_OperatingSystem)[0]
    $available = 0.0
    if ($os) { $available = [double]$os.FreePhysicalMemory * 1024 }
    $target = [math]::Min($available * 0.7, $available - 1GB)
    if (-not [Environment]::Is64BitProcess) { $target = [math]::Min($target, 1GB) }
    $target = [math]::Floor($target / 64MB) * 64MB
    if ($target -lt 256MB) {
        Add-LCCheck SKIP 'Memory test' 'Not enough free memory. Close other programs and run again.'
        Complete-LCSection -Detail 'not enough free memory'
        return
    }
    $passes = 1
    if ($script:LCOpt.Full) { $passes = 4 }
    Out-LC ('  Testing {0} of free memory, {1} pass(es), 6 patterns per pass...' -f (Format-LCBytes $target), $passes) 'DarkGray'

    [LaptopCheckEngineV2.Mem]::Start([int64]$target, $passes)
    $sw = [System.Diagnostics.Stopwatch]::StartNew()
    while ([LaptopCheckEngineV2.Mem]::Done -eq 0) {
        Start-Sleep -Milliseconds 400
        Show-LCProgress ('Memory test {0} %' -f [LaptopCheckEngineV2.Mem]::Percent)
        if ($sw.Elapsed.TotalMinutes -gt 60) { [LaptopCheckEngineV2.Mem]::Stop() }
    }
    Clear-LCProgress
    $tested = [LaptopCheckEngineV2.Mem]::TestedBytes
    $errors = [LaptopCheckEngineV2.Mem]::Errors
    $failure = [LaptopCheckEngineV2.Mem]::Failure
    [GC]::Collect()

    if ($errors -gt 0) {
        Add-LCCheck ERROR 'Memory test failed' ('{0} memory error(s) in {1} tested. A memory module is faulty.' -f $errors, (Format-LCBytes $tested))
    }
    elseif ($failure) { Add-LCCheck WARN 'Memory test did not finish' $failure }
    else { Add-LCCheck OK 'Memory test passed' ('{0} written and verified, no errors' -f (Format-LCBytes $tested)) }
    Add-LCCheck INFO 'Coverage' 'This test covers the memory that is free while Windows runs. For every byte, run mdsched.exe (Windows Memory Diagnostic) and restart.'

    $detail = '{0} tested, {1} errors' -f (Format-LCBytes $tested), $errors
    Complete-LCSection -Detail $detail
}

# ---------------------------------------------------------------------------
# 6. Storage
# ---------------------------------------------------------------------------
function ConvertFrom-LCSmart {
    param($Data)
    $attrs = @{}
    if ($null -eq $Data -or $Data.Count -lt 362) { return $attrs }
    for ($i = 2; $i -le 350; $i += 12) {
        $id = [int]$Data[$i]
        if ($id -eq 0) { continue }
        $raw = New-Object 'byte[]' 8
        for ($k = 0; $k -lt 6; $k++) { $raw[$k] = [byte]$Data[$i + 5 + $k] }
        $attrs[$id] = [pscustomobject]@{
            Value = [int]$Data[$i + 3]
            Worst = [int]$Data[$i + 4]
            Raw32 = [double][BitConverter]::ToUInt32($raw, 0)
            Raw16 = [int][BitConverter]::ToUInt16($raw, 0)
            Raw8  = [int]$raw[0]
        }
    }
    return $attrs
}

function Test-LCStorage {
    Start-LCSection 'Storage' 'STORAGE (SSD / HDD)'
    $disks = @()
    try { $disks = @(Get-PhysicalDisk -ErrorAction Stop | Sort-Object DeviceId) } catch { }
    $drives = @(Get-LCCim Win32_DiskDrive)

    $smart = @{}
    $predict = @{}
    if ($script:LC.IsAdmin) {
        foreach ($s in @(Get-LCCim MSStorageDriver_FailurePredictData 'root\wmi')) {
            $inst = ([string]$s.InstanceName) -replace '_0$', ''
            $d = @($drives | Where-Object { $_.PNPDeviceID -eq $inst })[0]
            if ($d) { $smart[[string]$d.Index] = ConvertFrom-LCSmart $s.VendorSpecific }
        }
        foreach ($s in @(Get-LCCim MSStorageDriver_FailurePredictStatus 'root\wmi')) {
            $inst = ([string]$s.InstanceName) -replace '_0$', ''
            $d = @($drives | Where-Object { $_.PNPDeviceID -eq $inst })[0]
            if ($d) { $predict[[string]$d.Index] = [bool]$s.PredictFailure }
        }
    }

    $worst = $null
    $internal = @()
    $maxHours = 0
    $n = 0

    if ($disks.Count -eq 0) {
        foreach ($d in $drives) {
            $n++
            Add-LCInfo ('Drive {0}' -f $n) ('{0}, {1}' -f ([string]$d.Model).Trim(), (Format-LCCapacity ([double]$d.Size)))
            if ([string]$d.Status -eq 'OK') { Add-LCCheck OK ('Drive {0} status' -f $n) 'Windows reports the drive as OK' }
            else { Add-LCCheck ERROR ('Drive {0} status' -f $n) ('Windows reports: {0}' -f $d.Status) }
        }
        if ($drives.Count -eq 0) { Add-LCCheck ERROR 'No drive detected' 'Windows does not list any storage drive' }
    }

    foreach ($pd in $disks) {
        $n++
        $bus = [string]$pd.BusType
        $media = [string]$pd.MediaType
        $id = [string]$pd.DeviceId
        $kind = '{0} drive' -f $bus
        if ($bus -eq 'NVMe') { $kind = 'NVMe SSD' }
        elseif ($media -eq 'SSD') { $kind = 'SSD ({0})' -f $bus }
        elseif ($media -eq 'HDD') { $kind = 'HDD ({0})' -f $bus }
        $isSsd = ($bus -eq 'NVMe' -or $media -eq 'SSD')
        $external = ($bus -eq 'USB' -or $bus -eq '1394')
        $virtual = ($bus -match 'Virtual|Spaces|iSCSI')

        Out-LC ''
        Add-LCInfo ('Drive {0}' -f $n) ('{0}, {1}, {2}' -f ([string]$pd.FriendlyName).Trim(), $kind, (Format-LCCapacity ([double]$pd.Size)))
        $serial = ([string]$pd.SerialNumber).Trim()
        if ($serial) { Add-LCInfo '  Serial / firmware' ('{0} / {1}' -f $serial, ([string]$pd.FirmwareVersion).Trim()) }
        if ($external) {
            Add-LCCheck INFO ('Drive {0} is external' -f $n) 'USB drives are listed but not scored'
            continue
        }
        if (-not $virtual) { $internal += $pd }

        $rel = $null
        try { $rel = $pd | Get-StorageReliabilityCounter -ErrorAction Stop } catch { }
        $attrs = $smart[$id]
        $health = 100.0
        $source = ''

        if ($rel -and $null -ne $rel.Wear -and [int]$rel.Wear -gt 0) {
            $health = 100 - [int]$rel.Wear
            $source = 'wear reported by the drive'
            Add-LCInfo '  Life used' ('{0} %' -f [int]$rel.Wear)
        }
        elseif ($isSsd -and $attrs) {
            foreach ($a in 177, 231, 233, 202, 169) {
                if ($attrs.ContainsKey($a) -and $attrs[$a].Value -ge 1 -and $attrs[$a].Value -le 100) {
                    $health = $attrs[$a].Value
                    $source = 'SMART attribute {0}' -f $a
                    Add-LCInfo '  Life remaining' ('{0} % (SMART attribute {1})' -f $attrs[$a].Value, $a)
                    break
                }
            }
        }
        elseif ($rel -and $null -ne $rel.Wear) { Add-LCInfo '  Life used' '0 %' }

        $hours = 0
        if ($rel -and $rel.PowerOnHours) { $hours = [double]$rel.PowerOnHours }
        elseif ($attrs -and $attrs.ContainsKey(9)) { $hours = $attrs[9].Raw32 }
        if ($hours -gt 0 -and $hours -lt 500000) {
            Add-LCInfo '  Power-on time' ('{0:N0} hours ({1:N0} days)' -f $hours, ($hours / 24))
            if ($hours -gt $maxHours) { $maxHours = $hours }
        }
        $cyclesOn = 0
        if ($rel -and $rel.StartStopCycleCount) { $cyclesOn = [double]$rel.StartStopCycleCount }
        elseif ($attrs -and $attrs.ContainsKey(12)) { $cyclesOn = $attrs[12].Raw32 }
        if ($cyclesOn -gt 0) { Add-LCInfo '  Power cycles' ('{0:N0}' -f $cyclesOn) }
        $temp = 0
        if ($rel -and $rel.Temperature) { $temp = [int]$rel.Temperature }
        elseif ($attrs -and $attrs.ContainsKey(194)) { $temp = $attrs[194].Raw8 }
        if ($temp -gt 0 -and $temp -lt 120) { Add-LCInfo '  Temperature' ('{0} C' -f $temp) }

        $bad = $false
        $status = [string]$pd.HealthStatus
        if ($predict.ContainsKey($id) -and $predict[$id]) {
            Add-LCCheck ERROR ('Drive {0} is failing' -f $n) 'SMART predicts that this drive will fail. Back up the data and replace it.'
            $health = 0; $bad = $true
        }
        if ($status -eq 'Unhealthy') {
            Add-LCCheck ERROR ('Drive {0} is unhealthy' -f $n) 'Windows reports the drive as unhealthy. Back up the data and replace it.'
            $health = 0; $bad = $true
        }
        elseif ($status -eq 'Warning') {
            Add-LCCheck WARN ('Drive {0} health warning' -f $n) 'Windows reports a health warning for this drive'
            $health = [math]::Min($health, 50); $bad = $true
        }
        if ($attrs) {
            if ($attrs.ContainsKey(198) -and $attrs[198].Raw32 -gt 0) {
                Add-LCCheck ERROR ('Drive {0} has unreadable sectors' -f $n) ('{0:N0} uncorrectable sector(s) (SMART 198)' -f $attrs[198].Raw32)
                $health -= 40; $bad = $true
            }
            if ($attrs.ContainsKey(197) -and $attrs[197].Raw32 -gt 0) {
                Add-LCCheck WARN ('Drive {0} has unstable sectors' -f $n) ('{0:N0} sector(s) waiting to be remapped (SMART 197)' -f $attrs[197].Raw32)
                $health -= 30; $bad = $true
            }
            if ($attrs.ContainsKey(5) -and $attrs[5].Raw32 -gt 0) {
                if ($attrs[5].Raw32 -ge 100) {
                    Add-LCCheck ERROR ('Drive {0} has many reallocated sectors' -f $n) ('{0:N0} reallocated sector(s) (SMART 5)' -f $attrs[5].Raw32)
                    $health -= 50
                }
                else {
                    Add-LCCheck WARN ('Drive {0} has reallocated sectors' -f $n) ('{0:N0} reallocated sector(s) (SMART 5)' -f $attrs[5].Raw32)
                    $health -= 20
                }
                $bad = $true
            }
        }
        if ($bus -eq 'NVMe' -and $rel -and [double]$rel.ReadErrorsUncorrected -gt 0) {
            Add-LCCheck WARN ('Drive {0} reported media errors' -f $n) ('{0:N0} uncorrected read error(s)' -f [double]$rel.ReadErrorsUncorrected)
            $health -= 20; $bad = $true
        }
        $hot = 70
        if ($bus -eq 'NVMe') { $hot = 80 }
        if ($temp -ge $hot -and $temp -lt 120) {
            Add-LCCheck WARN ('Drive {0} runs hot' -f $n) ('{0} C' -f $temp)
            $bad = $true
        }
        $health = [math]::Max(0, [math]::Min(100, $health))
        if (-not $bad) {
            if ($health -lt 10) { Add-LCCheck ERROR ('Drive {0} is at the end of its rated life' -f $n) ('{0:N0} % life remaining' -f $health) }
            elseif ($health -lt 30) { Add-LCCheck WARN ('Drive {0} is heavily worn' -f $n) ('{0:N0} % life remaining' -f $health) }
            elseif ($source) { Add-LCCheck OK ('Drive {0} health {1:N0} %' -f $n, $health) ('Healthy, based on {0}' -f $source) }
            else { Add-LCCheck OK ('Drive {0} healthy' -f $n) 'Windows reports the drive as healthy' }
        }
        if (-not $rel -and -not $attrs) {
            if ($script:LC.IsAdmin) { Add-LCCheck INFO ('Drive {0} SMART details' -f $n) 'This drive or its controller does not expose wear and SMART counters to Windows' }
            else { Add-LCCheck SKIP ('Drive {0} SMART details' -f $n) 'Run as Administrator to read wear, power-on hours and SMART attributes' }
        }
        if (-not $virtual -and ($null -eq $worst -or $health -lt $worst)) { $worst = $health }
    }
    if ($maxHours -gt 0) { $script:LC.DriveHours = $maxHours }

    # System volume
    Out-LC ''
    $sysDrive = $env:SystemDrive
    $ld = @(Get-LCCim Win32_LogicalDisk -Filter ("DeviceID='{0}'" -f $sysDrive))[0]
    if ($ld -and [double]$ld.Size -gt 0) {
        $freePct = 100 * [double]$ld.FreeSpace / [double]$ld.Size
        Add-LCInfo ('Volume {0}' -f $sysDrive) ('{0} free of {1} ({2:N0} %)' -f (Format-LCBytes ([double]$ld.FreeSpace)), (Format-LCBytes ([double]$ld.Size)), $freePct)
        if ($freePct -lt 10) { Add-LCCheck WARN 'Low free space' ('Only {0:N0} % free on {1}' -f $freePct, $sysDrive) }
    }
    $diskEvents = @(Get-LCEvents @{ LogName = 'System'; ProviderName = 'disk'; Id = 7, 11, 51; StartTime = (Get-Date).AddDays(-30) })
    if ($diskEvents.Count -gt 0) { Add-LCCheck WARN 'Disk errors in the Windows log' ('{0} disk error event(s) in the last 30 days' -f $diskEvents.Count) }

    # Write / read / verify test
    if (-not $script:LC.Engine) {
        Add-LCCheck SKIP 'Read/write test' ('The test engine could not be loaded: {0}' -f $script:LC.EngineError)
    }
    else {
        $dir = $env:TEMP
        $free = 0.0
        try { $free = [double](New-Object System.IO.DriveInfo ([System.IO.Path]::GetPathRoot($dir))).AvailableFreeSpace } catch { }
        $size = 1GB
        if ($script:LCOpt.Full) { $size = 4GB }
        if ($free -lt ($size * 2 + 2GB)) { $size = 256MB }
        if ($free -lt 1GB) { Add-LCCheck SKIP 'Read/write test' 'Less than 1 GB free on the system drive' }
        else {
            $testBus = ''
            $testMedia = ''
            try {
                $letter = ([System.IO.Path]::GetPathRoot($dir)).Substring(0, 1)
                $num = (Get-Partition -DriveLetter $letter -ErrorAction Stop | Select-Object -First 1).DiskNumber
                $tp = @($disks | Where-Object { [string]$_.DeviceId -eq [string]$num })[0]
                if ($tp) { $testBus = [string]$tp.BusType; $testMedia = [string]$tp.MediaType }
            }
            catch { }
            $file = Join-Path $dir ('LaptopCheck-{0}.tmp' -f [guid]::NewGuid().ToString('N'))
            Out-LC ('  Writing, reading and verifying a {0} test file...' -f (Format-LCBytes $size)) 'DarkGray'
            try {
                [LaptopCheckEngineV2.Disk]::StartFileTest($file, [int64]$size)
                $sw = [System.Diagnostics.Stopwatch]::StartNew()
                while ([LaptopCheckEngineV2.Disk]::Done -eq 0) {
                    Start-Sleep -Milliseconds 400
                    Show-LCProgress ('Read/write test {0} %' -f [LaptopCheckEngineV2.Disk]::Percent)
                    if ($sw.Elapsed.TotalMinutes -gt 30) { [LaptopCheckEngineV2.Disk]::Stop() }
                }
                Clear-LCProgress
            }
            finally { Remove-Item -LiteralPath $file -Force -ErrorAction SilentlyContinue }
            $failure = [LaptopCheckEngineV2.Disk]::Failure
            $verify = [LaptopCheckEngineV2.Disk]::VerifyErrors
            $w = [LaptopCheckEngineV2.Disk]::WriteMBps
            $r = [LaptopCheckEngineV2.Disk]::ReadMBps
            $code = [LaptopCheckEngineV2.Disk]::LastError
            if ($verify -gt 0) {
                Add-LCCheck ERROR 'Read/write test failed' ('{0} block(s) read back with different data. The drive corrupts data.' -f $verify)
                $worst = 0
            }
            elseif ($failure) {
                if ($code -eq 23 -or $code -eq 1117 -or $code -eq 27) {
                    Add-LCCheck ERROR 'Read/write test failed' ('Drive I/O error: {0}' -f $failure)
                    $worst = 0
                }
                else { Add-LCCheck WARN 'Read/write test did not finish' $failure }
            }
            else {
                Add-LCInfo 'Sequential write' ('{0:N0} MB/s' -f $w)
                Add-LCInfo 'Sequential read' ('{0:N0} MB/s' -f $r)
                $limit = 0
                if ($testBus -eq 'NVMe') { $limit = 150 }
                elseif ($testMedia -eq 'SSD' -and $testBus -eq 'SATA') { $limit = 80 }
                elseif ($testMedia -eq 'HDD') { $limit = 30 }
                if ($limit -gt 0 -and ($r -lt $limit -or $w -lt ($limit / 2))) {
                    Add-LCCheck WARN 'Drive is slow' ('Read {0:N0} MB/s, write {1:N0} MB/s is below normal for this type of drive' -f $r, $w)
                }
                else { Add-LCCheck OK 'Read/write test passed' ('{0} written, read back and verified' -f (Format-LCBytes $size)) }
            }
        }
    }

    # Surface scan
    if ($script:LCOpt.Full -and $script:LC.Engine) {
        if (-not $script:LC.IsAdmin) { Add-LCCheck SKIP 'Surface scan' 'Run as Administrator to scan the drive surface' }
        else {
            $m = 0
            foreach ($pd in $internal) {
                $m++
                $device = '\\.\PhysicalDrive{0}' -f $pd.DeviceId
                $bytes = [int64]$pd.Size
                $limit = [int]($script:LCOpt.ScanMinutes * 60)
                Out-LC ('  Surface scan of {0} ({1}). Press Esc to skip.' -f ([string]$pd.FriendlyName).Trim(), (Format-LCCapacity $bytes)) 'DarkGray'
                Clear-LCKeys
                [LaptopCheckEngineV2.Disk]::StartSurfaceScan($device, $bytes, $limit)
                $skipped = $false
                while ([LaptopCheckEngineV2.Disk]::Done -eq 0) {
                    Start-Sleep -Milliseconds 500
                    Show-LCProgress ('Surface scan {0} %   {1} read   {2:N0} MB/s   bad blocks: {3}' -f [LaptopCheckEngineV2.Disk]::Percent, (Format-LCCapacity ([LaptopCheckEngineV2.Disk]::BytesDone)), [LaptopCheckEngineV2.Disk]::ReadMBps, [LaptopCheckEngineV2.Disk]::BadBlocks)
                    if ($script:LCOpt.Interactive -and (Test-LCKey Escape)) { $skipped = $true; [LaptopCheckEngineV2.Disk]::Stop() }
                }
                Clear-LCProgress
                $done = [LaptopCheckEngineV2.Disk]::BytesDone
                $badBlocks = [LaptopCheckEngineV2.Disk]::BadBlocks
                $failure = [LaptopCheckEngineV2.Disk]::Failure
                $speed = [LaptopCheckEngineV2.Disk]::ReadMBps
                $title = 'Surface scan'
                if ($internal.Count -gt 1) { $title = 'Surface scan, drive {0}' -f $m }
                if ($badBlocks -gt 0) {
                    Add-LCCheck ERROR ('{0} found unreadable areas' -f $title) ('{0} unreadable block(s) of 4 MB, first at {1}' -f $badBlocks, (Format-LCCapacity ([LaptopCheckEngineV2.Disk]::FirstBadOffset)))
                    $worst = 0
                }
                elseif ($failure) { Add-LCCheck WARN ('{0} could not run' -f $title) $failure }
                elseif ($done -ge ($bytes - 8MB)) { Add-LCCheck OK ('{0} passed' -f $title) ('Every block readable, {0} at {1:N0} MB/s' -f (Format-LCCapacity $done), $speed) }
                else {
                    $why = 'time limit reached'
                    if ($skipped) { $why = 'skipped by user' }
                    Add-LCCheck OK ('{0} partial' -f $title) ('{0} of {1} read without errors ({2})' -f (Format-LCCapacity $done), (Format-LCCapacity $bytes), $why)
                }
            }
        }
    }

    $detail = '{0} drive(s)' -f $n
    if ($null -ne $worst) { Complete-LCSection -Score $worst -Detail $detail }
    else { Complete-LCSection -Detail $detail }
}

# ---------------------------------------------------------------------------
# 7. Graphics
# ---------------------------------------------------------------------------
$script:LCRenderScript = {
    param([int]$Seconds)
    $r = @{ Ok = $false; Frames = 0; Seconds = 0.0; Tier = -1; Error = $null; Aborted = $false }
    try {
        Add-Type -AssemblyName PresentationCore, PresentationFramework, WindowsBase -ErrorAction Stop
        $r.Tier = [System.Windows.Media.RenderCapability]::Tier -shr 16

        $mesh = New-Object System.Windows.Media.Media3D.MeshGeometry3D
        $positions = New-Object System.Windows.Media.Media3D.Point3DCollection
        $normals = New-Object System.Windows.Media.Media3D.Vector3DCollection
        $indices = New-Object System.Windows.Media.Int32Collection
        $stacks = 70
        $slices = 140
        for ($i = 0; $i -le $stacks; $i++) {
            $phi = [math]::PI * $i / $stacks
            $y = [math]::Cos($phi)
            $ring = [math]::Sin($phi)
            for ($j = 0; $j -le $slices; $j++) {
                $theta = 2 * [math]::PI * $j / $slices
                $x = $ring * [math]::Cos($theta)
                $z = $ring * [math]::Sin($theta)
                $positions.Add([System.Windows.Media.Media3D.Point3D]::new($x, $y, $z))
                $normals.Add([System.Windows.Media.Media3D.Vector3D]::new($x, $y, $z))
            }
        }
        $w = $slices + 1
        for ($i = 0; $i -lt $stacks; $i++) {
            for ($j = 0; $j -lt $slices; $j++) {
                $a = $i * $w + $j
                $b = $a + $w
                $indices.Add($a); $indices.Add($a + 1); $indices.Add($b)
                $indices.Add($b); $indices.Add($a + 1); $indices.Add($b + 1)
            }
        }
        $mesh.Positions = $positions
        $mesh.Normals = $normals
        $mesh.TriangleIndices = $indices
        $mesh.Freeze()

        $group = New-Object System.Windows.Media.Media3D.Model3DGroup
        $group.Children.Add((New-Object System.Windows.Media.Media3D.AmbientLight ([System.Windows.Media.Color]::FromRgb(45, 45, 45))))
        $group.Children.Add((New-Object System.Windows.Media.Media3D.DirectionalLight ([System.Windows.Media.Colors]::White), ([System.Windows.Media.Media3D.Vector3D]::new(-1, -1, -2))))
        $group.Children.Add((New-Object System.Windows.Media.Media3D.DirectionalLight ([System.Windows.Media.Color]::FromRgb(90, 110, 160)), ([System.Windows.Media.Media3D.Vector3D]::new(1, 0.5, -1))))
        $spheres = New-Object System.Windows.Media.Media3D.Model3DGroup
        $white = New-Object System.Windows.Media.SolidColorBrush ([System.Windows.Media.Colors]::White)
        $white.Freeze()
        $k = 0
        for ($row = 0; $row -lt 6; $row++) {
            for ($col = 0; $col -lt 8; $col++) {
                $red = [byte](60 + (($k * 37) % 190))
                $green = [byte](60 + (($k * 71) % 190))
                $blue = [byte](60 + (($k * 113) % 190))
                $brush = New-Object System.Windows.Media.SolidColorBrush ([System.Windows.Media.Color]::FromRgb($red, $green, $blue))
                $brush.Freeze()
                $material = New-Object System.Windows.Media.Media3D.MaterialGroup
                $material.Children.Add((New-Object System.Windows.Media.Media3D.DiffuseMaterial $brush))
                $material.Children.Add((New-Object System.Windows.Media.Media3D.SpecularMaterial $white, 60))
                $model = New-Object System.Windows.Media.Media3D.GeometryModel3D $mesh, $material
                $model.BackMaterial = $material
                $tg = New-Object System.Windows.Media.Media3D.Transform3DGroup
                $tg.Children.Add((New-Object System.Windows.Media.Media3D.ScaleTransform3D 0.55, 0.55, 0.55))
                $tg.Children.Add((New-Object System.Windows.Media.Media3D.TranslateTransform3D (($col - 3.5) * 1.25), (($row - 2.5) * 1.1), 0))
                $model.Transform = $tg
                $spheres.Children.Add($model)
                $k++
            }
        }
        $rotation = New-Object System.Windows.Media.Media3D.AxisAngleRotation3D ([System.Windows.Media.Media3D.Vector3D]::new(0.3, 1, 0.2)), 0
        $spheres.Transform = New-Object System.Windows.Media.Media3D.RotateTransform3D $rotation
        $group.Children.Add($spheres)

        $visual = New-Object System.Windows.Media.Media3D.ModelVisual3D
        $visual.Content = $group
        $camera = New-Object System.Windows.Media.Media3D.PerspectiveCamera
        $camera.Position = [System.Windows.Media.Media3D.Point3D]::new(0, 0, 11)
        $camera.LookDirection = [System.Windows.Media.Media3D.Vector3D]::new(0, 0, -1)
        $camera.UpDirection = [System.Windows.Media.Media3D.Vector3D]::new(0, 1, 0)
        $camera.FieldOfView = 50
        $viewport = New-Object System.Windows.Controls.Viewport3D
        $viewport.Camera = $camera
        $viewport.Children.Add($visual)

        $caption = New-Object System.Windows.Controls.TextBlock
        $caption.Text = 'LaptopCheck - graphics render test. Press Esc to stop.'
        $caption.Foreground = [System.Windows.Media.Brushes]::White
        $caption.FontSize = 16
        $caption.Margin = New-Object System.Windows.Thickness 16
        $caption.VerticalAlignment = 'Bottom'
        $caption.HorizontalAlignment = 'Left'
        $grid = New-Object System.Windows.Controls.Grid
        [void]$grid.Children.Add($viewport)
        [void]$grid.Children.Add($caption)

        $window = New-Object System.Windows.Window
        $window.Title = 'LaptopCheck render test'
        $window.WindowStyle = 'None'
        $window.ResizeMode = 'NoResize'
        $window.WindowState = 'Maximized'
        $window.Topmost = $true
        $window.ShowInTaskbar = $false
        $window.Background = [System.Windows.Media.Brushes]::Black
        $window.Content = $grid

        $state = @{ Frames = 0; Closing = $false; Aborted = $false }
        $watch = New-Object System.Diagnostics.Stopwatch
        $frame = {
            if (-not $watch.IsRunning) { $watch.Start() }
            $state.Frames++
            $rotation.Angle = ($watch.Elapsed.TotalSeconds * 40) % 360
            if ($watch.Elapsed.TotalSeconds -ge $Seconds -and -not $state.Closing) {
                $state.Closing = $true
                $window.Close()
            }
        }.GetNewClosure()
        $handler = [System.EventHandler]$frame
        $keys = {
            param($sender, $e)
            if ($e.Key -eq [System.Windows.Input.Key]::Escape -and -not $state.Closing) {
                $state.Closing = $true
                $state.Aborted = $true
                $window.Close()
            }
        }.GetNewClosure()
        $window.Add_KeyDown($keys)
        $timer = New-Object System.Windows.Threading.DispatcherTimer
        $timer.Interval = [TimeSpan]::FromSeconds($Seconds + 20)
        $guard = {
            if (-not $state.Closing) {
                $state.Closing = $true
                $window.Close()
            }
        }.GetNewClosure()
        $timer.Add_Tick($guard)
        $timer.Start()

        [System.Windows.Media.CompositionTarget]::add_Rendering($handler)
        try { [void]$window.ShowDialog() }
        finally {
            [System.Windows.Media.CompositionTarget]::remove_Rendering($handler)
            $timer.Stop()
            $watch.Stop()
        }
        $r.Frames = $state.Frames
        $r.Seconds = $watch.Elapsed.TotalSeconds
        $r.Aborted = $state.Aborted
        $r.Ok = $true
    }
    catch { $r.Error = $_.Exception.Message }
    $r
}

function Test-LCGraphics {
    Start-LCSection 'Graphics' 'GRAPHICS'
    $adapters = @(Get-LCCim Win32_VideoController)
    $vram = @{}
    try {
        Get-ChildItem -LiteralPath 'HKLM:\SYSTEM\CurrentControlSet\Control\Class\{4d36e968-e325-11ce-bfc1-08002be10318}' -ErrorAction SilentlyContinue | ForEach-Object {
            $p = Get-ItemProperty -LiteralPath $_.PSPath -ErrorAction SilentlyContinue
            if ($p -and $p.DriverDesc) {
                $q = $p.'HardwareInformation.qwMemorySize'
                $bytes = 0
                if ($q -is [byte[]] -and $q.Length -ge 8) { $bytes = [BitConverter]::ToInt64($q, 0) }
                elseif ($null -ne $q -and $q -isnot [byte[]]) { $bytes = [int64]$q }
                if ($bytes -gt 0) { $vram[[string]$p.DriverDesc] = $bytes }
            }
        }
    }
    catch { }

    if ($adapters.Count -eq 0) {
        Add-LCCheck ERROR 'No graphics adapter detected' 'Windows does not list any display adapter'
        Complete-LCSection -Detail 'no adapter'
        return
    }

    $real = 0
    $n = 0
    foreach ($a in $adapters) {
        $n++
        $name = ([string]$a.Name).Trim()
        Add-LCInfo ('Adapter {0}' -f $n) $name
        $memory = 0
        if ($vram.ContainsKey($name)) { $memory = $vram[$name] }
        elseif ($a.AdapterRAM) { $memory = [double]$a.AdapterRAM }
        if ($memory -gt 0) { Add-LCInfo '  Video memory' (Format-LCBytes $memory) }
        $driver = [string]$a.DriverVersion
        if ($a.DriverDate) { $driver += ', {0}' -f ([datetime]$a.DriverDate).ToString('yyyy-MM-dd') }
        Add-LCInfo '  Driver' $driver
        if ($a.CurrentHorizontalResolution) {
            Add-LCInfo '  Current mode' ('{0} x {1} at {2} Hz' -f $a.CurrentHorizontalResolution, $a.CurrentVerticalResolution, $a.CurrentRefreshRate)
        }
        $code = [int]$a.ConfigManagerErrorCode
        if ($code -ne 0) {
            Add-LCCheck ERROR ('Adapter {0} problem' -f $n) ('{0}: {1}' -f $name, (Get-LCDeviceError $code))
            [void]$script:LC.Reported.Add([string]$a.PNPDeviceID)
        }
        elseif ($name -match 'Basic Display|Basic Render') {
            Add-LCCheck WARN ('Adapter {0} has no driver' -f $n) 'Windows uses the basic display driver. Install the graphics driver from the manufacturer.'
        }
        else {
            Add-LCCheck OK ('Adapter {0} working' -f $n) $name
            if ($name -notmatch 'Remote|Virtual|Hyper-V|Mirror|DisplayLink') { $real++ }
        }
    }

    $crashes = @(Get-LCEvents @{ LogName = 'System'; ProviderName = 'Display'; Id = 4101; StartTime = (Get-Date).AddDays(-30) })
    if ($crashes.Count -gt 0) { Add-LCCheck WARN 'Graphics driver crashes in the Windows log' ('The display driver stopped responding {0} time(s) in the last 30 days' -f $crashes.Count) }
    else { Add-LCCheck OK 'No graphics driver crashes in the Windows log' 'No display driver resets in the last 30 days' }

    $seconds = 30
    if ($script:LCOpt.Full) { $seconds = 90 }
    if ($script:LCOpt.Unattended) { $seconds = 8 }
    Out-LC ('  Running the full-screen 3D render test for {0} seconds...' -f $seconds) 'DarkGray'
    $started = Get-Date
    $gpu = @{ Peak = 0.0 }
    $tick = {
        Start-Sleep -Milliseconds 1200
        $sum = @{}
        foreach ($e in @(Get-LCCim Win32_PerfFormattedData_GPUPerformanceCounters_GPUEngine)) {
            if ([string]$e.Name -match 'luid_(0x[0-9A-Fa-f]+_0x[0-9A-Fa-f]+)_phys_\d+_eng_\d+_engtype_3D') {
                $sum[$Matches[1]] += [double]$e.UtilizationPercentage
            }
        }
        foreach ($v in $sum.Values) { if ($v -gt $gpu.Peak) { $gpu.Peak = $v } }
    }
    $res = Invoke-LCSta -Script $script:LCRenderScript -Arguments @($seconds) -TimeoutSeconds ($seconds + 90) -Tick $tick

    if (-not $res -or -not $res.Ok) {
        $why = 'unknown error'
        if ($res -and $res.Error) { $why = [string]$res.Error }
        Add-LCCheck WARN 'Render test could not run' $why
    }
    else {
        $fps = 0.0
        if ($res.Seconds -gt 0) { $fps = $res.Frames / $res.Seconds }
        $peak = [math]::Min(100, $gpu.Peak)
        $text = '{0:N0} s, {1} frames, {2:N0} frames per second' -f $res.Seconds, $res.Frames, $fps
        if ($peak -gt 0) { $text += ', peak GPU load {0:N0} %' -f $peak }
        $after = @(Get-LCEvents @{ LogName = 'System'; ProviderName = 'Display'; Id = 4101; StartTime = $started })
        if ($after.Count -gt 0) { Add-LCCheck ERROR 'Graphics driver crashed during the render test' 'The display driver stopped responding under load' }
        elseif ([int]$res.Tier -lt 1) { Add-LCCheck WARN 'No hardware acceleration' ('Rendering ran in software ({0}). Install the graphics driver.' -f $text) }
        elseif ($res.Frames -lt 2) { Add-LCCheck WARN 'Render test produced no frames' $text }
        else { Add-LCCheck OK 'Render test passed' $text }
    }

    $smi = Get-Command nvidia-smi.exe -ErrorAction SilentlyContinue
    if ($smi) {
        try {
            $line = @(& $smi.Source --query-gpu=name,temperature.gpu --format=csv,noheader 2>$null)[0]
            if ($line -match '^(.*),\s*(\d+)\s*$') {
                Add-LCInfo 'NVIDIA GPU temperature' ('{0} C ({1})' -f $Matches[2], $Matches[1].Trim())
                if ([int]$Matches[2] -ge 90) { Add-LCCheck WARN 'High GPU temperature' ('{0} C' -f $Matches[2]) }
            }
        }
        catch { }
    }
    if ($real -gt 1) { Add-LCCheck INFO 'Two graphics adapters' 'The render test runs on the adapter that drives the screen. The second adapter is checked through its driver state.' }
    Complete-LCSection -Detail ('{0} adapter(s)' -f $adapters.Count)
}

# ---------------------------------------------------------------------------
# 8. Display
# ---------------------------------------------------------------------------
$script:LCDisplayScript = {
    param([bool]$Auto)
    $r = @{ Ok = $false; Shown = 0; Aborted = $false; Error = $null }
    try {
        Add-Type -AssemblyName System.Windows.Forms, System.Drawing -ErrorAction Stop
        $steps = @(
            'intro',
            [System.Drawing.Color]::Black,
            [System.Drawing.Color]::White,
            [System.Drawing.Color]::Red,
            [System.Drawing.Color]::Lime,
            [System.Drawing.Color]::Blue,
            [System.Drawing.Color]::FromArgb(128, 128, 128),
            'gradient'
        )
        $form = New-Object System.Windows.Forms.Form
        $form.Text = 'LaptopCheck display test'
        $form.FormBorderStyle = 'None'
        $form.StartPosition = 'Manual'
        $form.Bounds = [System.Windows.Forms.Screen]::PrimaryScreen.Bounds
        $form.TopMost = $true
        $form.ShowInTaskbar = $false
        $form.KeyPreview = $true
        $form.BackColor = [System.Drawing.Color]::Black

        $label = New-Object System.Windows.Forms.Label
        $label.Dock = 'Fill'
        $label.TextAlign = 'MiddleCenter'
        $label.ForeColor = [System.Drawing.Color]::White
        $label.Font = New-Object System.Drawing.Font 'Segoe UI', 16
        $label.Text = "DISPLAY TEST`n`nThe screen will show black, white, red, green, blue, gray and a gradient.`nOn every screen look for dead or stuck pixels, lines, flicker and dark or bright patches.`n`nPress SPACE or click for the next screen. Press ESC to cancel."
        $form.Controls.Add($label)

        $state = @{ Index = 0; Gradient = $false; Aborted = $false; Closed = $false }
        $advance = {
            if ($state.Closed) { return }
            $state.Index++
            if ($state.Index -ge $steps.Count) {
                $state.Closed = $true
                $form.Close()
                return
            }
            $label.Visible = $false
            $step = $steps[$state.Index]
            if ($step -is [System.Drawing.Color]) {
                $state.Gradient = $false
                $form.BackColor = $step
            }
            else { $state.Gradient = $true }
            $form.Invalidate()
        }.GetNewClosure()
        $paint = {
            param($sender, $e)
            if ($state.Gradient) {
                $rect = $form.ClientRectangle
                if ($rect.Width -gt 0 -and $rect.Height -gt 0) {
                    $brush = New-Object System.Drawing.Drawing2D.LinearGradientBrush $rect, ([System.Drawing.Color]::Black), ([System.Drawing.Color]::White), ([single]0)
                    $e.Graphics.FillRectangle($brush, $rect)
                    $brush.Dispose()
                }
            }
        }.GetNewClosure()
        $keys = {
            param($sender, $e)
            if ($e.KeyCode -eq [System.Windows.Forms.Keys]::Escape) {
                $state.Aborted = $true
                $state.Closed = $true
                $form.Close()
            }
            else { & $advance }
        }.GetNewClosure()
        $click = { & $advance }.GetNewClosure()
        $shown = { $form.Activate() }.GetNewClosure()
        $form.Add_Paint($paint)
        $form.Add_KeyDown($keys)
        $form.Add_MouseDown($click)
        $label.Add_MouseDown($click)
        $form.Add_Shown($shown)

        $timer = $null
        if ($Auto) {
            $timer = New-Object System.Windows.Forms.Timer
            $timer.Interval = 350
            $timer.Add_Tick($click)
            $timer.Start()
        }
        [void]$form.ShowDialog()
        if ($timer) { $timer.Stop(); $timer.Dispose() }
        $form.Dispose()
        $r.Shown = $state.Index
        $r.Aborted = $state.Aborted
        $r.Ok = $true
    }
    catch { $r.Error = $_.Exception.Message }
    $r
}

function Test-LCDisplay {
    Start-LCSection 'Display' 'DISPLAY'
    $ids = @(Get-LCCim WmiMonitorID 'root\wmi')
    $basic = @(Get-LCCim WmiMonitorBasicDisplayParams 'root\wmi')
    $conn = @(Get-LCCim WmiMonitorConnectionParams 'root\wmi')
    $n = 0
    foreach ($m in $ids) {
        $n++
        $inst = [string]$m.InstanceName
        $maker = ConvertFrom-LCChars $m.ManufacturerName
        $name = ConvertFrom-LCChars $m.UserFriendlyName
        $code = ConvertFrom-LCChars $m.ProductCodeID
        $c = @($conn | Where-Object { $_.InstanceName -eq $inst })[0]
        $b = @($basic | Where-Object { $_.InstanceName -eq $inst })[0]
        $internal = $false
        if ($c) {
            $tech = [int64]$c.VideoOutputTechnology
            $internal = ($tech -eq 2147483648 -or $tech -eq 11 -or $tech -eq 13 -or $tech -eq 6)
        }
        $parts = @()
        if ($internal) { $parts += 'Built-in panel' } else { $parts += 'External monitor' }
        $title = (@($maker, $name, $code) | Where-Object { $_ }) -join ' '
        if ($title) { $parts += $title }
        if ($b -and [int]$b.MaxHorizontalImageSize -gt 0) {
            $wcm = [double]$b.MaxHorizontalImageSize
            $hcm = [double]$b.MaxVerticalImageSize
            $parts += ('{0:N1} inch' -f ([math]::Sqrt($wcm * $wcm + $hcm * $hcm) / 2.54))
        }
        if ([int]$m.YearOfManufacture -gt 1990) { $parts += ('made in {0}' -f $m.YearOfManufacture) }
        Add-LCInfo ('Screen {0}' -f $n) ($parts -join ', ')
    }
    $mode = @(Get-LCCim Win32_VideoController | Where-Object { $_.CurrentHorizontalResolution })[0]
    if ($mode) { Add-LCInfo 'Resolution' ('{0} x {1} at {2} Hz' -f $mode.CurrentHorizontalResolution, $mode.CurrentVerticalResolution, $mode.CurrentRefreshRate) }

    if ($ids.Count -gt 0) { Add-LCCheck OK 'Screen detected' ('{0} screen(s) connected' -f $ids.Count) }
    elseif (-not $mode) { Add-LCCheck WARN 'No screen detected' 'Windows does not report any active screen' }

    $brightness = @(Get-LCCim WmiMonitorBrightness 'root\wmi')[0]
    if ($brightness) { Add-LCCheck OK 'Brightness control available' ('Backlight at {0} %' -f $brightness.CurrentBrightness) }
    elseif ($script:LC.IsLaptop -and $ids.Count -gt 0) { Add-LCCheck INFO 'Brightness control' 'Windows cannot read the backlight level on this model' }

    if ($script:LCOpt.SkipDisplay) {
        Add-LCCheck SKIP 'Visual test' 'Skipped (-SkipDisplay)'
    }
    else {
        if ($script:LCOpt.Interactive) {
            Out-LC ''
            Out-LC '  Visual test: the screen shows solid colors. Look for dead pixels, lines and uneven light.' 'Cyan'
            Out-LC '  Press SPACE or click to change the color, ESC to cancel.' 'Cyan'
            $null = Read-Host '  Press ENTER to start'
        }
        $res = Invoke-LCSta -Script $script:LCDisplayScript -Arguments @((-not $script:LCOpt.Interactive)) -TimeoutSeconds 600
        if (-not $res -or -not $res.Ok) {
            $why = 'unknown error'
            if ($res -and $res.Error) { $why = [string]$res.Error }
            Add-LCCheck WARN 'Visual test could not run' $why
        }
        elseif (-not $script:LCOpt.Interactive) {
            Add-LCCheck SKIP 'Visual test' 'The color screens were shown, but nobody confirmed the result (unattended run)'
        }
        elseif ($res.Aborted) { Add-LCCheck SKIP 'Visual test' 'Cancelled with ESC' }
        else {
            $answer = Read-LCChoice 'Did every screen look correct, with no dead pixels, lines, flicker or patches?'
            if ($answer -eq 'Y') { Add-LCCheck OK 'Visual test passed' 'Confirmed by the user: no defects on any color screen' }
            elseif ($answer -eq 'N') { Add-LCCheck ERROR 'Display defect' 'The user saw a defect during the visual test' }
            else { Add-LCCheck SKIP 'Visual test' 'Not confirmed' }
        }
    }
    Complete-LCSection -Detail ('{0} screen(s)' -f $ids.Count)
}

# ---------------------------------------------------------------------------
# 9. Audio
# ---------------------------------------------------------------------------
function Test-LCAudio {
    Start-LCSection 'Audio' 'AUDIO (SPEAKERS / MICROPHONE)'
    $cards = @(Get-LCCim Win32_SoundDevice)
    $endpoints = @(Get-LCCim Win32_PnPEntity -Filter "PNPClass='AudioEndpoint'")
    $outputs = @($endpoints | Where-Object { [string]$_.DeviceID -match '\{0\.0\.0\.00000000\}' })
    $inputs = @($endpoints | Where-Object { [string]$_.DeviceID -match '\{0\.0\.1\.00000000\}' })

    if ($cards.Count -eq 0) {
        Add-LCMissing 'No audio device detected' 'The sound card is missing, disabled in the BIOS or has no driver'
        Complete-LCSection -Detail 'no audio device'
        return
    }
    $working = Add-LCDeviceChecks $cards 'Audio device'

    $service = Get-Service -Name Audiosrv -ErrorAction SilentlyContinue
    if ($service -and $service.Status -ne 'Running') { Add-LCCheck WARN 'Windows Audio service is not running' ('Service state: {0}' -f $service.Status) }

    if ($outputs.Count -gt 0) { Add-LCCheck OK 'Playback device available' ((@($outputs | ForEach-Object { $_.Name }) | Select-Object -First 3) -join '; ') }
    else { Add-LCCheck WARN 'No playback device' 'Windows has no active speaker or headphone output' }
    if ($inputs.Count -gt 0) { Add-LCCheck OK 'Microphone available' ((@($inputs | ForEach-Object { $_.Name }) | Select-Object -First 3) -join '; ') }
    else { Add-LCCheck WARN 'No microphone' 'Windows has no active recording device' }

    # Speaker test
    if (-not $script:LCOpt.Interactive) { Add-LCCheck SKIP 'Speaker test' 'Needs a person to listen (unattended run)' }
    elseif ($outputs.Count -eq 0 -or $working -eq 0) { Add-LCCheck SKIP 'Speaker test' 'No working playback device' }
    else {
        Out-LC ''
        Out-LC '  Speaker test: a tone plays on the LEFT speaker, then the RIGHT speaker, then a sweep on both.' 'Cyan'
        Out-LC '  Unplug headphones and turn the volume up.' 'Cyan'
        $null = Read-Host '  Press ENTER to play the sound'
        $played = $false
        try {
            try { Add-Type -AssemblyName System.Windows.Extensions -ErrorAction Stop } catch { }
            $player = New-Object System.Media.SoundPlayer
            if ($script:LC.Engine) {
                $bytes = [LaptopCheckEngineV2.Audio]::BuildTestTone()
                $player.Stream = New-Object System.IO.MemoryStream (, $bytes)
            }
            else { $player.SoundLocation = Join-Path $env:WINDIR 'Media\Alarm01.wav' }
            $player.PlaySync()
            $player.Dispose()
            $played = $true
        }
        catch { Add-LCCheck WARN 'Speaker test could not play' $_.Exception.Message }
        if ($played) {
            $answer = Read-LCChoice 'Did you hear a clear sound from the left speaker and from the right speaker, with no crackling?'
            if ($answer -eq 'Y') { Add-LCCheck OK 'Speaker test passed' 'Confirmed by the user: both speakers play clearly' }
            elseif ($answer -eq 'N') { Add-LCCheck ERROR 'Speaker defect' 'The user did not hear clear sound from both speakers' }
            else { Add-LCCheck SKIP 'Speaker test' 'Not confirmed' }
        }
    }

    # Microphone test
    if (-not $script:LCOpt.Interactive) { Add-LCCheck SKIP 'Microphone test' 'Needs a person to make a sound (unattended run)' }
    elseif (-not $script:LC.Engine) { Add-LCCheck SKIP 'Microphone test' 'The test engine could not be loaded' }
    elseif ($inputs.Count -eq 0) { Add-LCCheck SKIP 'Microphone test' 'No recording device' }
    else {
        Out-LC ''
        Out-LC '  Microphone test: speak or clap for 4 seconds after you press ENTER.' 'Cyan'
        $null = Read-Host '  Press ENTER to record'
        Out-LC '  Recording...' 'DarkGray'
        $wav = Join-Path $env:TEMP ('LaptopCheck-mic-{0}.wav' -f $PID)
        $peak = -1
        try { $peak = [LaptopCheckEngineV2.Audio]::RecordPeak($wav, 4000) } catch { }
        Remove-Item -LiteralPath $wav -Force -ErrorAction SilentlyContinue
        if ($peak -lt 0) {
            $why = [string][LaptopCheckEngineV2.Audio]::Failure
            if (-not $why) { $why = 'The recording failed' }
            Add-LCCheck WARN 'Microphone test could not record' $why
        }
        elseif ($peak -ge 200) { Add-LCCheck OK 'Microphone test passed' ('Sound recorded, peak level {0:N0} %' -f ($peak / 100)) }
        elseif ($peak -ge 1) { Add-LCCheck OK 'Microphone works' ('The microphone is live; only quiet background sound was recorded (peak level {0:N2} %)' -f ($peak / 100)) }
        else { Add-LCCheck WARN 'Microphone recorded silence' 'The recording is completely silent. The microphone is muted or blocked in Settings > Privacy > Microphone.' }
    }
    Complete-LCSection -Detail ('{0} output(s), {1} microphone(s)' -f $outputs.Count, $inputs.Count)
}

# ---------------------------------------------------------------------------
# 10. Camera
# ---------------------------------------------------------------------------
function Test-LCCamera {
    Start-LCSection 'Camera' 'CAMERA'
    $cams = @(Get-LCCim Win32_PnPEntity -Filter "PNPClass='Camera' OR PNPClass='Image'")
    if ($cams.Count -eq 0) {
        Add-LCMissing 'No camera detected' 'The camera is missing, disabled in the BIOS, switched off by a privacy key or has no driver'
        Complete-LCSection -Detail 'no camera'
        return
    }
    $working = Add-LCDeviceChecks $cams 'Camera'

    if (-not $script:LCOpt.Interactive) { Add-LCCheck SKIP 'Live image test' 'Needs a person to look at the image (unattended run)' }
    elseif ($working -eq 0) { Add-LCCheck SKIP 'Live image test' 'No working camera' }
    else {
        Out-LC ''
        Out-LC '  Live image test: the Windows Camera app opens. Open the privacy shutter if the laptop has one.' 'Cyan'
        $null = Read-Host '  Press ENTER to open the camera'
        $before = @(Get-Process -Name WindowsCamera -ErrorAction SilentlyContinue).Count
        $opened = $false
        try { Start-Process 'microsoft.windows.camera:' -ErrorAction Stop; $opened = $true }
        catch { Add-LCCheck WARN 'Camera app could not open' 'The Windows Camera app is not installed. Test the camera in another app.' }
        if ($opened) {
            Start-Sleep -Seconds 3
            $answer = Read-LCChoice 'Do you see a clear live image from the camera?'
            if ($before -eq 0) { Get-Process -Name WindowsCamera -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue }
            if ($answer -eq 'Y') { Add-LCCheck OK 'Live image test passed' 'Confirmed by the user: the camera shows a clear image' }
            elseif ($answer -eq 'N') { Add-LCCheck ERROR 'Camera defect' 'The user did not get a clear image from the camera' }
            else { Add-LCCheck SKIP 'Live image test' 'Not confirmed' }
        }
    }
    Complete-LCSection -Detail ('{0} camera(s)' -f $cams.Count)
}

# ---------------------------------------------------------------------------
# 11. Wi-Fi and Bluetooth
# ---------------------------------------------------------------------------
function Test-LCWireless {
    Start-LCSection 'Wireless' 'WI-FI AND BLUETOOTH'
    $adapters = @()
    try { $adapters = @(Get-NetAdapter -Physical -ErrorAction Stop) } catch { }
    $wifi = @($adapters | Where-Object { ([string]$_.PhysicalMediaType -match '802\.11') -or (([string]$_.InterfaceDescription -match 'Wi-?Fi|Wireless|WLAN|802\.11') -and ([string]$_.PhysicalMediaType -notmatch 'WAN')) })
    $wired = @($adapters | Where-Object { [string]$_.PhysicalMediaType -match '802\.3' })

    if ($wifi.Count -eq 0) {
        Add-LCMissing 'Wi-Fi not working' 'No Wi-Fi adapter detected (driver missing, disabled in the BIOS or hardware fault)'
    }
    foreach ($w in $wifi) {
        $name = [string]$w.InterfaceDescription
        Add-LCInfo 'Wi-Fi adapter' $name
        $state = [string]$w.Status
        if ($state -eq 'Up') {
            $signal = ''
            try {
                $info = @(& netsh.exe wlan show interfaces 2>$null)
                $pct = @($info | Where-Object { $_ -match ':\s*(\d{1,3})%\s*$' })[0]
                if ($pct -and $pct -match '(\d{1,3})%') { $signal = ', signal {0} %' -f $Matches[1] }
            }
            catch { }
            Add-LCCheck OK 'Wi-Fi working' ('Connected at {0}{1}' -f $w.LinkSpeed, $signal)
        }
        elseif ($state -eq 'Disabled') { Add-LCCheck WARN 'Wi-Fi disabled' ('{0} is disabled in Windows' -f $name) }
        elseif ($state -eq 'Not Present') { Add-LCCheck ERROR 'Wi-Fi not working' ('{0} is not responding' -f $name) }
        else {
            $count = 0
            try {
                $scan = @(& netsh.exe wlan show networks 2>$null)
                $count = @($scan | Where-Object { $_ -match '^SSID\s+\d+\s*:' }).Count
            }
            catch { }
            if ($count -gt 0) { Add-LCCheck OK 'Wi-Fi working' ('The radio sees {0} network(s). Not connected to any of them.' -f $count) }
            else { Add-LCCheck WARN 'Wi-Fi not confirmed' 'The adapter is present but no network is visible. Turn Wi-Fi on, turn airplane mode off and run again.' }
        }
    }
    foreach ($e in $wired) { Add-LCInfo 'Ethernet adapter' ('{0} ({1})' -f $e.InterfaceDescription, $e.Status) }

    $online = $false
    try {
        $client = New-Object System.Net.Sockets.TcpClient
        $task = $client.BeginConnect('www.msftconnecttest.com', 80, $null, $null)
        if ($task.AsyncWaitHandle.WaitOne(4000) -and $client.Connected) { $online = $true }
        $client.Close()
    }
    catch { }
    if ($online) { Add-LCCheck OK 'Internet connection working' 'The Microsoft connectivity test server is reachable' }
    else { Add-LCCheck INFO 'Internet connection' 'Not connected to the internet right now' }

    $bluetooth = @(Get-LCCim Win32_PnPEntity -Filter "PNPClass='Bluetooth'" | Where-Object { [string]$_.DeviceID -notmatch '^BTH' })
    if ($bluetooth.Count -eq 0) {
        Add-LCMissing 'Bluetooth not working' 'No Bluetooth adapter detected (driver missing, disabled in the BIOS or hardware fault)'
    }
    else {
        $radios = @($bluetooth | Where-Object { [string]$_.DeviceID -match '^(USB|PCI|ACPI|UART|SDIO)' })
        if ($radios.Count -eq 0) { $radios = $bluetooth }
        $null = Add-LCDeviceChecks $radios 'Bluetooth adapter'
        $paired = @(Get-LCCim Win32_PnPEntity -Filter "PNPClass='Bluetooth'" | Where-Object { [string]$_.DeviceID -match '^BTHENUM\\DEV_|^BTHLE\\DEV_' })
        if ($paired.Count -gt 0) { Add-LCInfo 'Paired devices' $paired.Count }
    }
    Complete-LCSection -Detail ('Wi-Fi adapters: {0}, Bluetooth adapters: {1}' -f $wifi.Count, $bluetooth.Count)
}

# ---------------------------------------------------------------------------
# 12. USB
# ---------------------------------------------------------------------------
function Get-LCUsbDevices {
    return @(Get-LCCim Win32_PnPEntity -Filter "DeviceID LIKE 'USB\\%'")
}

function Test-LCUsb {
    Start-LCSection 'USB' 'USB PORTS'
    $controllers = @(Get-LCCim Win32_USBController)
    if ($controllers.Count -eq 0) {
        Add-LCMissing 'No USB controller detected' 'Windows does not list any USB controller'
        Complete-LCSection -Detail 'no controller'
        return
    }
    $null = Add-LCDeviceChecks $controllers 'USB controller'
    if (@($controllers | Where-Object { [string]$_.Name -match 'xHCI|eXtensible|3\.\d' }).Count -gt 0) { Add-LCInfo 'USB 3 support' 'Yes' }

    $devices = Get-LCUsbDevices
    $faulty = @($devices | Where-Object { [int]$_.ConfigManagerErrorCode -ne 0 -and [int]$_.ConfigManagerErrorCode -ne 22 })
    foreach ($f in $faulty) {
        Add-LCCheck ERROR 'USB device problem' ('{0}: {1}. A connected device or a port is faulty.' -f $f.Name, (Get-LCDeviceError ([int]$f.ConfigManagerErrorCode)))
        [void]$script:LC.Reported.Add([string]$f.DeviceID)
    }
    $top = @($devices | Where-Object { [string]$_.DeviceID -notmatch '&MI_' -and [string]$_.Name -notmatch 'Root Hub|Generic.*Hub|Hub$' })
    if ($faulty.Count -eq 0) { Add-LCCheck OK 'No faulty USB devices' ('{0} USB device(s) connected, all working' -f $top.Count) }

    if (-not $script:LCOpt.Interactive -or -not (Test-LCConsoleKeys)) {
        Add-LCCheck SKIP 'Port test' 'Needs a person to plug a device into each port'
    }
    else {
        Out-LC ''
        Out-LC '  Port test: plug a USB device (mouse, flash drive, phone cable) into every USB port, one at a time.' 'Cyan'
        Out-LC '  Each detection is listed below. Press ENTER when you have tried every port.' 'Cyan'
        Clear-LCKeys
        $known = @{}
        foreach ($d in $devices) { $known[[string]$d.DeviceID] = $true }
        $events = 0
        $sw = [System.Diagnostics.Stopwatch]::StartNew()
        while ($sw.Elapsed.TotalMinutes -lt 10) {
            if (Test-LCKey Enter) { break }
            Start-Sleep -Milliseconds 600
            $now = Get-LCUsbDevices
            $current = @{}
            foreach ($d in $now) {
                $id = [string]$d.DeviceID
                $current[$id] = $true
                if (-not $known.ContainsKey($id)) {
                    $known[$id] = $true
                    if ($id -notmatch '&MI_') {
                        $events++
                        $code = [int]$d.ConfigManagerErrorCode
                        if ($code -eq 0) { Out-LC ('    Detected {0}: {1}' -f $events, $d.Name) 'Green' }
                        else { Out-LC ('    Detected {0}: {1} - {2}' -f $events, $d.Name, (Get-LCDeviceError $code)) 'Red' }
                    }
                }
            }
            foreach ($id in @($known.Keys)) { if (-not $current.ContainsKey($id)) { $known.Remove($id) } }
        }
        if ($events -eq 0) { Add-LCCheck SKIP 'Port test' 'No device was plugged in' }
        else {
            $answer = Read-LCChoice ('{0} connection(s) detected. Was the device detected in every port you tried?' -f $events)
            if ($answer -eq 'Y') { Add-LCCheck OK 'Port test passed' ('Confirmed by the user: every tested port works ({0} connection(s) detected)' -f $events) }
            elseif ($answer -eq 'N') { Add-LCCheck ERROR 'USB port defect' 'The user found a port that does not detect devices' }
            else { Add-LCCheck SKIP 'Port test' 'Not confirmed' }
        }
    }
    Complete-LCSection -Detail ('{0} controller(s), {1} device(s)' -f $controllers.Count, $top.Count)
}

# ---------------------------------------------------------------------------
# 13. System
# ---------------------------------------------------------------------------
function Test-LCSystem {
    Start-LCSection 'System' 'SYSTEM (DEVICES, LOCKS, STABILITY)'

    # Device Manager
    $problems = @(Get-LCCim Win32_PnPEntity -Filter 'ConfigManagerErrorCode <> 0' | Where-Object { -not $script:LC.Reported.Contains([string]$_.DeviceID) })
    $shown = 0
    foreach ($p in $problems) {
        $code = [int]$p.ConfigManagerErrorCode
        if ($code -eq 45) { continue }
        $name = [string]$p.Name
        if (-not $name) { $name = [string]$p.DeviceID }
        $shown++
        if ($code -eq 22) { Add-LCCheck INFO 'Device disabled' $name }
        elseif ($code -eq 10 -or $code -eq 43) { Add-LCCheck ERROR 'Device failure' ('{0}: {1}' -f $name, (Get-LCDeviceError $code)) }
        else { Add-LCCheck WARN 'Device problem' ('{0}: {1}' -f $name, (Get-LCDeviceError $code)) }
    }
    if ($shown -eq 0) { Add-LCCheck OK 'Device Manager is clean' 'No other device reports a problem' }

    $keyboards = @(Get-LCCim Win32_Keyboard)
    $pointers = @(Get-LCCim Win32_PointingDevice)
    if ($keyboards.Count -gt 0) { Add-LCCheck OK 'Keyboard detected' ([string]$keyboards[0].Description) }
    else { Add-LCMissing 'No keyboard detected' 'Windows does not list a keyboard' }
    if ($pointers.Count -gt 0) { Add-LCCheck OK 'Touchpad or mouse detected' ((@($pointers | ForEach-Object { $_.Name }) | Select-Object -Unique -First 2) -join '; ') }
    else { Add-LCMissing 'No touchpad detected' 'Windows does not list a pointing device' }
    $finger = @(Get-LCCim Win32_PnPEntity -Filter "PNPClass='Biometric'")
    if ($finger.Count -gt 0) { Add-LCInfo 'Fingerprint reader' ([string]$finger[0].Name) }

    # Locks that matter on a second-hand laptop
    $lenovo = @(Get-LCCim Lenovo_BiosPasswordSettings 'root\wmi')[0]
    if ($lenovo) {
        $state = [int]$lenovo.PasswordState
        if ($state -eq 0) { Add-LCCheck OK 'No BIOS password' 'No supervisor, power-on or drive password is set' }
        else {
            $set = @()
            if ($state -band 1) { $set += 'power-on' }
            if ($state -band 2) { $set += 'supervisor' }
            if ($state -band 4) { $set += 'drive' }
            if ($set.Count -eq 0) { $set += 'state {0}' -f $state }
            Add-LCCheck WARN 'BIOS password is set' ('Password(s): {0}. Ask the seller for them; a lost supervisor password cannot be removed.' -f ($set -join ', '))
        }
    }
    $cs = @(Get-LCCim Win32_ComputerSystem)[0]
    if ($cs -and $cs.PartOfDomain) { Add-LCCheck WARN 'Joined to a company domain' ('This computer belongs to the domain {0}' -f $cs.Domain) }
    $joined = $false
    try {
        $ds = @(& dsregcmd.exe /status 2>$null)
        if (@($ds | Where-Object { $_ -match 'AzureAdJoined\s*:\s*YES' }).Count -gt 0) { $joined = $true }
    }
    catch { }
    if ($joined) { Add-LCCheck WARN 'Joined to an organisation' 'This computer is joined to a Microsoft Entra ID (Azure AD) organisation' }
    $autopilot = $null
    try { $autopilot = Get-ItemProperty -LiteralPath 'HKLM:\SOFTWARE\Microsoft\Provisioning\Diagnostics\AutoPilot' -ErrorAction Stop } catch { }
    if ($autopilot -and ($autopilot.CloudAssignedTenantId -or $autopilot.CloudAssignedTenantDomain)) {
        Add-LCCheck WARN 'Registered to an organisation' ('Windows Autopilot profile of {0}. The laptop can lock itself to that organisation after a reset.' -f $autopilot.CloudAssignedTenantDomain)
    }
    $managed = $false
    try {
        Get-ChildItem -LiteralPath 'HKLM:\SOFTWARE\Microsoft\Enrollments' -ErrorAction Stop | ForEach-Object {
            $e = Get-ItemProperty -LiteralPath $_.PSPath -ErrorAction SilentlyContinue
            if ($e -and $e.ProviderID -and $e.DiscoveryServiceFullURL) { $managed = $true }
        }
    }
    catch { }
    if ($managed) { Add-LCCheck WARN 'Managed by an organisation' 'This computer is enrolled in device management (MDM)' }
    if (-not ($cs -and $cs.PartOfDomain) -and -not $joined -and -not $managed -and -not ($autopilot -and $autopilot.CloudAssignedTenantId)) {
        Add-LCCheck OK 'No organisation lock' 'Not joined to a domain, not enrolled in device management'
    }

    # Security hardware
    try {
        if (Confirm-SecureBootUEFI -ErrorAction Stop) { Add-LCInfo 'Secure Boot' 'On' } else { Add-LCInfo 'Secure Boot' 'Off' }
    }
    catch { }
    $tpm = @(Get-LCCim Win32_Tpm 'root\cimv2\Security\MicrosoftTpm')[0]
    if ($tpm) { Add-LCInfo 'TPM' ('version {0}' -f (([string]$tpm.SpecVersion) -split ',')[0]) }

    # Stability
    $since = (Get-Date).AddDays(-30)
    $crashes = @(Get-LCEvents @{ LogName = 'System'; ProviderName = 'Microsoft-Windows-WER-SystemErrorReporting'; Id = 1001; StartTime = $since })
    $power = @(Get-LCEvents @{ LogName = 'System'; ProviderName = 'Microsoft-Windows-Kernel-Power'; Id = 41; StartTime = $since })
    if ($crashes.Count -gt 0) { Add-LCCheck WARN 'Blue screen crashes' ('{0} system crash(es) in the last 30 days' -f $crashes.Count) }
    if ($power.Count -ge 3) { Add-LCCheck WARN 'Unexpected shutdowns' ('{0} shutdown(s) without a clean power-off in the last 30 days' -f $power.Count) }
    elseif ($power.Count -gt 0) { Add-LCCheck INFO 'Unexpected shutdowns' ('{0} in the last 30 days' -f $power.Count) }
    if ($crashes.Count -eq 0 -and $power.Count -lt 3) { Add-LCCheck OK 'No crashes in the Windows log' 'No blue screens in the last 30 days' }
    if ($null -ne $script:LC.InstallDays -and $script:LC.InstallDays -lt 30) {
        Add-LCCheck INFO 'Short history' ('Windows was installed {0} day(s) ago, so the Windows log covers only that period' -f $script:LC.InstallDays)
    }
    Complete-LCSection -Detail ('{0} device problem(s)' -f $shown)
}

# ---------------------------------------------------------------------------
# Summary
# ---------------------------------------------------------------------------
function Write-LCSummary {
    Out-LC ''
    Out-LC ('=' * 70) 'DarkGray'
    Out-LC ' SUMMARY' 'White'
    Out-LC ('=' * 70) 'DarkGray'
    Out-LC ('  Model          {0}' -f $script:LC.Model)
    Out-LC ('  Serial number  {0}' -f $script:LC.Serial)
    Out-LC ''
    Out-LC ('  {0,-10} {1,-10} {2,-7} {3}' -f 'Test', 'Result', 'Health', 'Details') 'White'
    Out-LC ('  {0,-10} {1,-10} {2,-7} {3}' -f '----', '------', '------', '-------') 'DarkGray'

    $errors = 0
    $warnings = 0
    $scores = @()
    foreach ($s in $script:LC.Sections) {
        $errors += $s.Err
        $warnings += $s.Warn
        $result = $s.Status
        if ($result -eq 'COMPLETED') { $color = 'Green' }
        elseif ($result -eq 'WARNING') { $color = 'Yellow' }
        elseif ($result -eq 'ERROR') { $color = 'Red' }
        else { $color = 'DarkGray' }
        $health = '-'
        if ($null -ne $s.Score) {
            $health = '{0} %' -f $s.Score
            $scores += $s.Score
        }
        Out-LC ('  {0,-10} {1,-10} {2,-7} {3}' -f $s.Name, $result, $health, $s.Detail) $color
    }

    $overall = $null
    if ($scores.Count -gt 0) { $overall = [int][math]::Round(($scores | Measure-Object -Average).Average) }
    if ($errors -gt 0) { $verdict = 'PROBLEMS FOUND'; $color = 'Red' }
    elseif ($null -eq $overall) { $verdict = 'NOT RATED'; $color = 'DarkGray' }
    elseif ($overall -ge 90) { $verdict = 'EXCELLENT'; $color = 'Green' }
    elseif ($overall -ge 75) { $verdict = 'GOOD'; $color = 'Green' }
    elseif ($overall -ge 60) { $verdict = 'FAIR'; $color = 'Yellow' }
    else { $verdict = 'POOR'; $color = 'Red' }

    $cycles = $script:LC.BatteryCycles
    $hours = $script:LC.DriveHours
    $usage = 'Unknown (the battery and the drive do not report usage counters)'
    if ($null -ne $cycles -or $null -ne $hours) {
        $c = 0; if ($null -ne $cycles) { $c = $cycles }
        $h = 0; if ($null -ne $hours) { $h = $hours }
        if ($c -lt 30 -and $h -lt 200) { $level = 'Like new' }
        elseif ($c -lt 300 -and $h -lt 3000) { $level = 'Lightly used' }
        elseif ($c -lt 800 -and $h -lt 10000) { $level = 'Used' }
        else { $level = 'Heavily used' }
        $facts = @()
        if ($null -ne $cycles) { $facts += ('battery {0} cycles' -f $cycles) }
        if ($null -ne $hours) { $facts += ('drive {0:N0} power-on hours' -f $hours) }
        $usage = '{0} ({1})' -f $level, ($facts -join ', ')
    }

    Out-LC ''
    if ($null -ne $overall) { Out-LC ('  OVERALL HEALTH   {0} %   {1}' -f $overall, $verdict) $color }
    else { Out-LC ('  OVERALL HEALTH   {0}' -f $verdict) $color }
    if ($null -ne $cycles) { Out-LC ('  Charge cycles    {0}' -f $cycles) }
    elseif ($script:LC.BatteryCyclesMissing) { Out-LC '  Charge cycles    not reported by the battery' }
    Out-LC ('  Usage level      {0}' -f $usage)
    Out-LC ('  Errors: {0}   Warnings: {1}' -f $errors, $warnings)
    Out-LC ''
    Out-LC '  Check by hand (software cannot test these): every key of the keyboard, touchpad' 'DarkGray'
    Out-LC '  buttons, hinges, charger and charging port, HDMI and headphone jack, fan noise,' 'DarkGray'
    Out-LC '  cracks or liquid marks on the case.' 'DarkGray'

    return [pscustomobject]@{
        Model         = $script:LC.Model
        Serial        = $script:LC.Serial
        OverallHealth = $overall
        Verdict       = $verdict
        BatteryCycles = $cycles
        UsageLevel    = $usage
        Errors        = $errors
        Warnings      = $warnings
        KeyFound      = [bool]$script:LC.KeyFound
        ReportPath    = $null
        Sections      = @($script:LC.Sections | ForEach-Object { [pscustomobject]@{ Name = $_.Name; Result = $_.Status; Health = $_.Score; Details = $_.Detail; Errors = $_.Err; Warnings = $_.Warn } })
    }
}

# ---------------------------------------------------------------------------
# Main
# ---------------------------------------------------------------------------
function Invoke-LaptopCheck {
    if ($env:OS -ne 'Windows_NT') {
        Write-Host 'LaptopCheck runs on Windows only.' -ForegroundColor Red
        return
    }
    if ($PSVersionTable.PSVersion.Major -lt 5) {
        Write-Host 'LaptopCheck needs Windows PowerShell 5.1 or newer.' -ForegroundColor Red
        return
    }

    $isAdmin = $false
    try {
        $principal = New-Object System.Security.Principal.WindowsPrincipal ([System.Security.Principal.WindowsIdentity]::GetCurrent())
        $isAdmin = $principal.IsInRole([System.Security.Principal.WindowsBuiltInRole]::Administrator)
    }
    catch { }
    $redirected = $false
    try { $redirected = [Console]::IsInputRedirected } catch { }
    $script:LCOpt.Interactive = (-not $script:LCOpt.Unattended) -and [Environment]::UserInteractive -and (-not $redirected)

    $script:LC = @{
        Lines         = New-Object 'System.Collections.Generic.List[string]'
        Sections      = New-Object System.Collections.ArrayList
        Reported      = New-Object 'System.Collections.Generic.List[string]'
        Current       = $null
        Index         = 0
        Total         = 13
        IsAdmin       = $isAdmin
        IsLaptop      = $false
        OnBattery     = $false
        Engine        = $false
        EngineError   = ''
        OS            = $null
        Model         = ''
        Serial        = ''
        InstallDays   = $null
        BatteryCycles = $null
        BatteryCyclesMissing = $false
        DriveHours    = $null
        KeyFound      = $false
        KeyFile       = $null
    }

    $mode = 'Standard (about 5 minutes)'
    if ($script:LCOpt.Full) { $mode = 'Full (15 minutes plus the drive surface scan)' }
    $adminText = 'No'
    if ($isAdmin) { $adminText = 'Yes' }

    Out-LC ''
    Out-LC ('=' * 70) 'DarkGray'
    Out-LC (' LaptopCheck {0} - complete hardware check for Windows laptops' -f $script:LCVersion) 'White'
    Out-LC ' Copyright (c) 2026 CDAV.IO' 'DarkGray'
    Out-LC ('=' * 70) 'DarkGray'
    Out-LC (' Date           {0}' -f (Get-Date).ToString('yyyy-MM-dd HH:mm'))
    Out-LC (' Mode           {0}' -f $mode)
    Out-LC (' Administrator  {0}' -f $adminText)

    if (-not $isAdmin) {
        Out-LC ''
        Out-LC ' Not running as Administrator: drive wear, SMART data, temperature and the' 'Yellow'
        Out-LC ' surface scan are not available.' 'Yellow'
        if ($script:LCOpt.Interactive) {
            $answer = Read-Host ' Restart as Administrator for the complete check? [Y] Yes  [N] No'
            if ($answer -notmatch '^\s*[nN]') {
                try {
                    $switches = @()
                    if ($script:LCOpt.Full) { $switches += '-Full' }
                    if ($script:LCOpt.SkipDisplay) { $switches += '-SkipDisplay' }
                    if ($script:LCOpt.HideKey) { $switches += '-HideKey' }
                    if ($script:LCOpt.NoReport) { $switches += '-NoReport' }
                    if ($script:LCOpt.CpuSeconds -gt 0) { $switches += ('-CpuSeconds {0}' -f $script:LCOpt.CpuSeconds) }
                    if ($script:LCOpt.ScanMinutes -gt 0) { $switches += ('-ScanMinutes {0}' -f $script:LCOpt.ScanMinutes) }
                    if ($script:LCOpt.ReportPath) { $switches += ("-ReportPath '{0}'" -f ($script:LCOpt.ReportPath -replace "'", "''")) }
                    if ($PSCommandPath) { $command = "& '{0}' {1}" -f ($PSCommandPath -replace "'", "''"), ($switches -join ' ') }
                    else { $command = "& ([scriptblock]::Create((Invoke-RestMethod '{0}'))) {1}" -f $script:LCUrl, ($switches -join ' ') }
                    $encoded = [Convert]::ToBase64String([System.Text.Encoding]::Unicode.GetBytes($command))
                    $exe = (Get-Process -Id $PID).Path
                    Start-Process -FilePath $exe -Verb RunAs -ArgumentList '-NoExit', '-NoProfile', '-ExecutionPolicy', 'Bypass', '-EncodedCommand', $encoded -ErrorAction Stop
                    Write-Host ' The check continues in the new Administrator window.' -ForegroundColor Cyan
                    return
                }
                catch { Out-LC ' Administrator rights were not granted. Continuing with the limited check.' 'Yellow' }
            }
        }
    }

    $oldCulture = [System.Threading.Thread]::CurrentThread.CurrentCulture
    $oldProgress = $global:ProgressPreference
    $result = $null
    try {
        [System.Threading.Thread]::CurrentThread.CurrentCulture = [System.Globalization.CultureInfo]::InvariantCulture
        $global:ProgressPreference = 'SilentlyContinue'
        $script:LC.Engine = Initialize-LCEngine

        $tests = 'Test-LCModel', 'Test-LCWindows', 'Test-LCBattery', 'Test-LCProcessor', 'Test-LCMemory', 'Test-LCStorage', 'Test-LCGraphics', 'Test-LCDisplay', 'Test-LCAudio', 'Test-LCCamera', 'Test-LCWireless', 'Test-LCUsb', 'Test-LCSystem'
        foreach ($t in $tests) {
            $before = $script:LC.Sections.Count
            try { $null = & $t }
            catch {
                Clear-LCProgress
                if ($script:LC.Sections.Count -eq $before) { Start-LCSection ($t -replace '^Test-LC', '') ($t -replace '^Test-LC', '').ToUpper() }
                Add-LCCheck WARN 'Test stopped unexpectedly' $_.Exception.Message
                Complete-LCSection -Detail 'test stopped unexpectedly'
            }
        }
        $result = Write-LCSummary

        if (-not $script:LCOpt.NoReport) {
            try {
                $path = $script:LCOpt.ReportPath
                if (-not $path) {
                    $dir = [Environment]::GetFolderPath('Desktop')
                    if (-not $dir -or -not (Test-Path -LiteralPath $dir)) { $dir = $env:TEMP }
                    $safe = ($script:LC.Model -replace '[^A-Za-z0-9]+', '-').Trim('-')
                    if (-not $safe) { $safe = 'Computer' }
                    $path = Join-Path $dir ('LaptopCheck-{0}-{1}.txt' -f $safe, (Get-Date).ToString('yyyyMMdd-HHmm'))
                }
                $script:LC.Lines.Add('')
                Set-Content -LiteralPath $path -Value $script:LC.Lines -Encoding UTF8 -ErrorAction Stop
                $result.ReportPath = $path
                Write-Host ''
                Write-Host ('  Report saved to {0}' -f $path) -ForegroundColor Cyan
            }
            catch { Write-Host ('  The report could not be saved: {0}' -f $_.Exception.Message) -ForegroundColor Yellow }
        }
        if ($script:LC.KeyFile) { Write-Host ('  Product key saved to {0}' -f $script:LC.KeyFile) -ForegroundColor Cyan }
        Write-Host ''
    }
    finally {
        [System.Threading.Thread]::CurrentThread.CurrentCulture = $oldCulture
        $global:ProgressPreference = $oldProgress
    }
    if ($script:LCOpt.PassThru) { return $result }
}

Invoke-LaptopCheck
