using System.Buffers.Binary;
using System.Runtime.InteropServices;
using Windows.Media.MediaProperties;
using Windows.Media.Transcoding;
using Windows.Storage;
using Yuyue.Core;

namespace Yuyue.Speech;

/// <summary>
/// 1:1 Windows implementation of <c>android/.../speech/Aligner.kt</c> and <c>apple/Yuyue/App/Aligner.swift</c>:
/// decodes any audiobook or podcast audio file to 16 kHz mono 16-bit PCM WAV via Windows Media Foundation
/// (<see cref="MediaTranscoder"/>), reads WAV headers, and measures 30 ms dB loudness frames for VAD pause snapping.
/// </summary>
public static class Aligner
{
    public const int SampleRate = 16_000;
    public const int VadFrameSamples = 480; // 30 ms @ 16 kHz

    public static string ModelsDir(string dataDir) => Path.Combine(dataDir, "models");

    /// <summary>
    /// Decodes an audiobook file (<c>.m4b</c>, <c>.mp3</c>, <c>.m4a</c>, <c>.flac</c>, <c>.wav</c>, etc.)
    /// into a 16 kHz mono 16-bit PCM WAV file for constant-memory sliding-window VAD and Cohere 2.0 ASR.
    /// </summary>
    public static async Task<string> EnsurePcm16kWavAsync(string audioPath, string scratchDir, int fileIndex, CancellationToken ct)
    {
        if (!File.Exists(audioPath))
            throw new FileNotFoundException("找不到有声书音频文件", audioPath);

        // Fast path: already a standard 16 kHz mono 16-bit PCM WAV
        if (audioPath.EndsWith(".wav", StringComparison.OrdinalIgnoreCase) && TryReadWavInfo(audioPath, out var existingInfo)
            && existingInfo.AudioFormat == 1 && existingInfo.SampleRate == SampleRate && existingInfo.Channels == 1 && existingInfo.BitsPerSample == 16)
        {
            return audioPath;
        }

        Directory.CreateDirectory(scratchDir);
        string wavPath = Path.Combine(scratchDir, $"pcm16k-{fileIndex}.wav");
        if (File.Exists(wavPath) && new FileInfo(wavPath).Length > 64 && TryReadWavInfo(wavPath, out var cachedInfo)
            && cachedInfo.DataBytes > 0)
        {
            return wavPath;
        }

        string partWav = wavPath + ".part";
        if (File.Exists(partWav)) File.Delete(partWav);

        var srcFile = await StorageFile.GetFileFromPathAsync(Path.GetFullPath(audioPath));
        var dstFolder = await StorageFolder.GetFolderFromPathAsync(Path.GetFullPath(scratchDir));
        var dstFile = await dstFolder.CreateFileAsync(Path.GetFileName(partWav), CreationCollisionOption.ReplaceExisting);

        var profile = new MediaEncodingProfile
        {
            Audio = AudioEncodingProperties.CreatePcm(SampleRate, 1, 16),
            Container = new ContainerEncodingProperties { Subtype = MediaEncodingSubtypes.Wave },
        };

        var transcoder = new MediaTranscoder { HardwareAccelerationEnabled = true };
        var prep = await transcoder.PrepareFileTranscodeAsync(srcFile, dstFile, profile);
        if (!prep.CanTranscode)
        {
            try { File.Delete(partWav); } catch { }
            throw new UserFacingException(
                prep.FailureReason == TranscodeFailureReason.CodecNotFound
                    ? $"系统缺少该音频格式的解码器（{Path.GetExtension(audioPath)}）。可在 Microsoft Store 安装免费的「Web 媒体扩展」或转换为 M4B/MP3。"
                    : "无法解码该音频文件，请确认文件完整或转换为 M4B / MP3 后重试。");
        }

        var op = prep.TranscodeAsync();
        using var reg = ct.Register(() => { try { op.Cancel(); } catch { } });
        await op;
        ct.ThrowIfCancellationRequested();

        if (File.Exists(wavPath)) File.Delete(wavPath);
        File.Move(partWav, wavPath);
        return wavPath;
    }

    /// <summary>
    /// Computes each 30 ms frame's loudness in dB over a 16 kHz mono 16-bit PCM WAV (1:1 <c>Aligner.levels</c>).
    /// </summary>
    public static float[] ComputeLevels(string pcmWavPath, CancellationToken ct)
    {
        if (!TryReadWavInfo(pcmWavPath, out var info) || info.SampleCount == 0)
            return [];

        int totalFrames = (int)(info.SampleCount / VadFrameSamples);
        if (totalFrames <= 0) return [];

        var levels = new float[totalFrames];
        const int chunkFrames = 2000;
        byte[] byteBuf = new byte[chunkFrames * VadFrameSamples * 2];

        using var fs = new FileStream(pcmWavPath, FileMode.Open, FileAccess.Read, FileShare.Read);
        fs.Seek(info.DataOffset, SeekOrigin.Begin);

        int outIdx = 0;
        long remainingBytes = info.DataBytes;
        while (outIdx < totalFrames && remainingBytes >= VadFrameSamples * 2)
        {
            ct.ThrowIfCancellationRequested();
            int wantFrames = Math.Min(chunkFrames, totalFrames - outIdx);
            int wantBytes = (int)Math.Min(wantFrames * VadFrameSamples * 2L, remainingBytes);
            wantBytes -= wantBytes % (VadFrameSamples * 2);
            if (wantBytes <= 0) break;

            int read = ReadExactOrAvailable(fs, byteBuf, wantBytes);
            int framesRead = read / (VadFrameSamples * 2);
            if (framesRead <= 0) break;

            var shorts = MemoryMarshal.Cast<byte, short>(byteBuf.AsSpan(0, framesRead * VadFrameSamples * 2));
            for (int f = 0; f < framesRead; f++)
            {
                double sumSq = 0;
                int baseOff = f * VadFrameSamples;
                for (int j = 0; j < VadFrameSamples; j++)
                {
                    double sample = shorts[baseOff + j] / 32768.0;
                    sumSq += sample * sample;
                }
                levels[outIdx++] = (float)(10.0 * Math.Log10(sumSq / VadFrameSamples + 1e-10));
            }
            remainingBytes -= framesRead * VadFrameSamples * 2L;
        }

        if (outIdx < levels.Length) Array.Resize(ref levels, outIdx);
        return levels;
    }

    internal readonly record struct WavInfo(
        ushort AudioFormat,
        ushort Channels,
        int SampleRate,
        ushort BitsPerSample,
        long DataOffset,
        long DataBytes)
    {
        public long SampleCount => BitsPerSample == 16 && Channels == 1 ? DataBytes / 2L : 0L;
    }

    internal static bool TryReadWavInfo(string wavPath, out WavInfo info)
    {
        info = default;
        try
        {
            using var fs = new FileStream(wavPath, FileMode.Open, FileAccess.Read, FileShare.Read);
            return TryReadWavInfo(fs, out info);
        }
        catch
        {
            return false;
        }
    }

    internal static bool TryReadWavInfo(Stream fs, out WavInfo info)
    {
        info = default;
        if (fs.Length < 44) return false;
        Span<byte> hdr = stackalloc byte[12];
        if (fs.Read(hdr) < 12) return false;
        if (hdr[0] != 'R' || hdr[1] != 'I' || hdr[2] != 'F' || hdr[3] != 'F' ||
            hdr[8] != 'W' || hdr[9] != 'A' || hdr[10] != 'V' || hdr[11] != 'E')
            return false;

        ushort format = 0, channels = 0, bps = 0;
        int rate = 0;
        long dataOffset = -1, dataBytes = 0;

        Span<byte> chunkHdr = stackalloc byte[8];
        Span<byte> fmt = stackalloc byte[16];
        while (fs.Position + 8 <= fs.Length)
        {
            if (fs.Read(chunkHdr) < 8) break;
            uint chunkSize = BinaryPrimitives.ReadUInt32LittleEndian(chunkHdr.Slice(4, 4));
            long nextPos = fs.Position + chunkSize + (chunkSize & 1);

            if (chunkHdr[0] == 'f' && chunkHdr[1] == 'm' && chunkHdr[2] == 't' && chunkHdr[3] == ' ' && chunkSize >= 16)
            {
                if (fs.Read(fmt) == 16)
                {
                    format = BinaryPrimitives.ReadUInt16LittleEndian(fmt.Slice(0, 2));
                    channels = BinaryPrimitives.ReadUInt16LittleEndian(fmt.Slice(2, 2));
                    rate = BinaryPrimitives.ReadInt32LittleEndian(fmt.Slice(4, 4));
                    bps = BinaryPrimitives.ReadUInt16LittleEndian(fmt.Slice(14, 2));
                }
            }
            else if (chunkHdr[0] == 'd' && chunkHdr[1] == 'a' && chunkHdr[2] == 't' && chunkHdr[3] == 'a')
            {
                dataOffset = fs.Position;
                dataBytes = Math.Min(chunkSize, fs.Length - fs.Position);
                break;
            }

            if (nextPos > fs.Length) break;
            fs.Seek(nextPos, SeekOrigin.Begin);
        }

        if (dataOffset < 0 || rate <= 0) return false;
        info = new WavInfo(format, channels, rate, bps, dataOffset, dataBytes);
        return true;
    }

    private static int ReadExactOrAvailable(Stream stream, byte[] buffer, int count)
    {
        int total = 0;
        while (total < count)
        {
            int n = stream.Read(buffer, total, count - total);
            if (n <= 0) break;
            total += n;
        }
        return total;
    }
}
