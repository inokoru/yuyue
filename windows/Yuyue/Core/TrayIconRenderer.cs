using System.Buffers.Binary;
using System.IO.Compression;

namespace Yuyue.Core;

internal sealed record TrayIconFrameSet(
    int Side,
    uint[] StillBgra,
    uint[][] PlayingFrames);

/// <summary>
/// Decodes the full-color blue-fish Windows tray PNGs (<c>Assets/TrayIcon.png</c> and
/// 30-frame <c>Assets/TrayIconPlaying.png</c>) into premultiplied 32bpp BGRA pixel buffers
/// ready for Win32 <c>CreateBitmap</c> / <c>CreateIconIndirect</c>.
/// </summary>
internal static class TrayIconRenderer
{
    public const int ExpectedPlayingFrameCount = 30;
    public const int PlayingFrameIntervalMs = 100; // 10 fps, matching MacMenuBar.swift

    private static readonly byte[] PngSignature = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A];

    private static readonly Lazy<TrayIconFrameSet> s_defaultFrames = new(
        () => LoadFromDirectory(Path.Combine(AppContext.BaseDirectory, "Assets")),
        LazyThreadSafetyMode.ExecutionAndPublication);

    public static bool IsDefaultLoaded => s_defaultFrames.IsValueCreated;

    public static TrayIconFrameSet LoadDefault() => s_defaultFrames.Value;

    public static int MaskBufferByteLength(int side)
    {
        if (side <= 0) return 0;
        int dwordStride = ((side + 31) / 32) * 4;
        return dwordStride * side;
    }

    public static TrayIconFrameSet LoadFromDirectory(string assetsDirectory)
    {
        int side = 0;
        uint[]? stillBgra = null;
        uint[][] playingFrames = [];

        string stillPath = Path.Combine(assetsDirectory, "TrayIcon.png");
        if (File.Exists(stillPath))
        {
            try
            {
                byte[] bytes = File.ReadAllBytes(stillPath);
                if (TryDecodePngRgba(bytes, out int w, out int h, out byte[] rgba)
                    && w == h && w >= 16 && w <= 256)
                {
                    side = w;
                    stillBgra = ToPremultipliedBgra(rgba);
                }
            }
            catch { }
        }

        string playingPath = Path.Combine(assetsDirectory, "TrayIconPlaying.png");
        if (File.Exists(playingPath))
        {
            try
            {
                byte[] bytes = File.ReadAllBytes(playingPath);
                if (TryDecodePngRgba(bytes, out int w, out int h, out byte[] stripRgba)
                    && h >= 16 && h <= 256 && w > h && w % h == 0)
                {
                    if (side == 0 || side == h)
                    {
                        side = h;
                        int frameCount = w / h;
                        uint[] stripBgra = ToPremultipliedBgra(stripRgba);
                        var frames = new uint[frameCount][];
                        for (int f = 0; f < frameCount; f++)
                        {
                            var frame = new uint[side * side];
                            int xOffset = f * side;
                            for (int y = 0; y < side; y++)
                            {
                                Array.Copy(stripBgra, y * w + xOffset, frame, y * side, side);
                            }
                            frames[f] = frame;
                        }
                        playingFrames = frames;
                        stillBgra ??= frames[0];
                    }
                }
            }
            catch { }
        }

        if (stillBgra is not null && side > 0)
            return new TrayIconFrameSet(side, stillBgra, playingFrames);

        return CreateFallbackFrameSet();
    }

    /// <summary>
    /// Converts straight 8-bit RGBA bytes (<c>4 * pixelCount</c>) into premultiplied 32bpp
    /// BGRA (<c>0xAARRGGBB</c> little-endian <see cref="uint"/>) for Win32 <c>CreateBitmap</c>.
    /// </summary>
    public static uint[] ToPremultipliedBgra(byte[] rgba)
    {
        int pixelCount = rgba.Length / 4;
        uint[] bgra = new uint[pixelCount];
        for (int i = 0; i < pixelCount; i++)
        {
            int o = i * 4;
            byte a = rgba[o + 3];
            if (a == 0) continue;
            uint r = (uint)((rgba[o] * a + 127) / 255);
            uint g = (uint)((rgba[o + 1] * a + 127) / 255);
            uint b = (uint)((rgba[o + 2] * a + 127) / 255);
            bgra[i] = ((uint)a << 24) | (r << 16) | (g << 8) | b;
        }
        return bgra;
    }

    /// <summary>
    /// Decodes an 8-bit non-interlaced RGBA (color type 6) or RGB (color type 2) PNG into
    /// top-to-bottom straight RGBA bytes (<c>width * height * 4</c>).
    /// </summary>
    public static bool TryDecodePngRgba(byte[] pngBytes, out int width, out int height, out byte[] rgba)
    {
        width = 0;
        height = 0;
        rgba = [];

        if (pngBytes.Length < PngSignature.Length + 25) return false;
        for (int i = 0; i < PngSignature.Length; i++)
        {
            if (pngBytes[i] != PngSignature[i]) return false;
        }

        bool sawIhdr = false;
        int w = 0, h = 0, bpp = 0;
        using var idat = new MemoryStream();

        int pos = PngSignature.Length;
        while (pos <= pngBytes.Length - 12)
        {
            uint chunkLen = BinaryPrimitives.ReadUInt32BigEndian(pngBytes.AsSpan(pos, 4));
            if (chunkLen > (uint)(pngBytes.Length - pos - 12)) return false;

            int dataStart = pos + 8;
            byte c0 = pngBytes[pos + 4];
            byte c1 = pngBytes[pos + 5];
            byte c2 = pngBytes[pos + 6];
            byte c3 = pngBytes[pos + 7];

            if (c0 == (byte)'I' && c1 == (byte)'H' && c2 == (byte)'D' && c3 == (byte)'R')
            {
                if (chunkLen != 13) return false;
                uint rawW = BinaryPrimitives.ReadUInt32BigEndian(pngBytes.AsSpan(dataStart, 4));
                uint rawH = BinaryPrimitives.ReadUInt32BigEndian(pngBytes.AsSpan(dataStart + 4, 4));
                byte bitDepth = pngBytes[dataStart + 8];
                byte colorType = pngBytes[dataStart + 9];
                byte compression = pngBytes[dataStart + 10];
                byte filter = pngBytes[dataStart + 11];
                byte interlace = pngBytes[dataStart + 12];

                if (rawW == 0 || rawH == 0 || rawW > 8192 || rawH > 256) return false;
                if (bitDepth != 8 || (colorType != 6 && colorType != 2)) return false;
                if (compression != 0 || filter != 0 || interlace != 0) return false;

                w = (int)rawW;
                h = (int)rawH;
                bpp = colorType == 6 ? 4 : 3;
                sawIhdr = true;
            }
            else if (c0 == (byte)'I' && c1 == (byte)'D' && c2 == (byte)'A' && c3 == (byte)'T')
            {
                if (!sawIhdr) return false;
                idat.Write(pngBytes, dataStart, (int)chunkLen);
            }
            else if (c0 == (byte)'I' && c1 == (byte)'E' && c2 == (byte)'N' && c3 == (byte)'D')
            {
                break;
            }

            pos += 12 + (int)chunkLen;
        }

        if (!sawIhdr || idat.Length == 0) return false;

        int stride = w * bpp;
        int rawRowLen = stride + 1;
        long expectedLenLong = (long)h * rawRowLen;
        if (expectedLenLong <= 0 || expectedLenLong > 16 * 1024 * 1024) return false;
        int expectedLen = (int)expectedLenLong;

        byte[] raw = new byte[expectedLen];
        idat.Position = 0;
        try
        {
            using var zlib = new ZLibStream(idat, CompressionMode.Decompress, leaveOpen: true);
            int totalRead = 0;
            while (totalRead < expectedLen)
            {
                int read = zlib.Read(raw, totalRead, expectedLen - totalRead);
                if (read == 0) return false;
                totalRead += read;
            }
        }
        catch
        {
            return false;
        }

        byte[] recon = new byte[h * stride];
        for (int y = 0; y < h; y++)
        {
            int rawOff = y * rawRowLen;
            byte filterType = raw[rawOff];
            int rowOff = y * stride;
            int prevOff = (y - 1) * stride;

            switch (filterType)
            {
                case 0: // None
                    Buffer.BlockCopy(raw, rawOff + 1, recon, rowOff, stride);
                    break;
                case 1: // Sub
                    for (int i = 0; i < stride; i++)
                    {
                        byte a = i >= bpp ? recon[rowOff + i - bpp] : (byte)0;
                        recon[rowOff + i] = unchecked((byte)(raw[rawOff + 1 + i] + a));
                    }
                    break;
                case 2: // Up
                    for (int i = 0; i < stride; i++)
                    {
                        byte b = y > 0 ? recon[prevOff + i] : (byte)0;
                        recon[rowOff + i] = unchecked((byte)(raw[rawOff + 1 + i] + b));
                    }
                    break;
                case 3: // Average
                    for (int i = 0; i < stride; i++)
                    {
                        int a = i >= bpp ? recon[rowOff + i - bpp] : 0;
                        int b = y > 0 ? recon[prevOff + i] : 0;
                        recon[rowOff + i] = unchecked((byte)(raw[rawOff + 1 + i] + ((a + b) >> 1)));
                    }
                    break;
                case 4: // Paeth
                    for (int i = 0; i < stride; i++)
                    {
                        int a = i >= bpp ? recon[rowOff + i - bpp] : 0;
                        int b = y > 0 ? recon[prevOff + i] : 0;
                        int c = (y > 0 && i >= bpp) ? recon[prevOff + i - bpp] : 0;
                        recon[rowOff + i] = unchecked((byte)(raw[rawOff + 1 + i] + PaethPredictor(a, b, c)));
                    }
                    break;
                default:
                    return false;
            }
        }

        byte[] rgbaOut;
        if (bpp == 4)
        {
            rgbaOut = recon;
        }
        else
        {
            rgbaOut = new byte[w * h * 4];
            for (int i = 0; i < w * h; i++)
            {
                rgbaOut[i * 4] = recon[i * 3];
                rgbaOut[i * 4 + 1] = recon[i * 3 + 1];
                rgbaOut[i * 4 + 2] = recon[i * 3 + 2];
                rgbaOut[i * 4 + 3] = 255;
            }
        }

        width = w;
        height = h;
        rgba = rgbaOut;
        return true;
    }

    private static int PaethPredictor(int a, int b, int c)
    {
        int p = a + b - c;
        int pa = Math.Abs(p - a);
        int pb = Math.Abs(p - b);
        int pc = Math.Abs(p - c);
        if (pa <= pb && pa <= pc) return a;
        return pb <= pc ? b : c;
    }

    private static TrayIconFrameSet CreateFallbackFrameSet()
    {
        const int S = 32;
        byte[] rgba = new byte[S * S * 4];
        for (int y = 0; y < S; y++)
        {
            for (int x = 0; x < S; x++)
            {
                double nx = (x - 17.0) / 10.5;
                double ny = (y - 16.5) / 9.0;
                double bodyCov = Math.Clamp((1.0 - Math.Sqrt(nx * nx + ny * ny)) * 10.0, 0.0, 1.0);

                double tailCov = 0.0;
                if (x >= 3 && x <= 10)
                {
                    double t = (10.0 - x) / 7.0;
                    double halfH = 2.0 + t * 5.0;
                    double dy = Math.Abs(y - 16.5);
                    if (dy <= halfH + 0.8)
                        tailCov = Math.Clamp(halfH + 0.4 - dy, 0.0, 1.0);
                }

                double cov = Math.Max(bodyCov, tailCov);
                if (cov <= 0) continue;

                int o = (y * S + x) * 4;
                bool isTail = tailCov > bodyCov;
                rgba[o] = isTail ? (byte)28 : (byte)155;
                rgba[o + 1] = isTail ? (byte)124 : (byte)208;
                rgba[o + 2] = isTail ? (byte)214 : (byte)248;
                rgba[o + 3] = (byte)Math.Clamp((int)Math.Round(cov * 255.0), 0, 255);
            }
        }
        return new TrayIconFrameSet(S, ToPremultipliedBgra(rgba), []);
    }
}
