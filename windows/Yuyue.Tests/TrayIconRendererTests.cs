using Xunit;
using Yuyue.Core;

namespace Yuyue.Tests;

public sealed class TrayIconRendererTests
{
    [Fact]
    public void LoadFromAssetsDirectory_DecodesColoredBlueFishStillAnd30PlayingFrames()
    {
        string assetsDir = Path.Combine(TestPaths.RepoRoot, "windows", "Yuyue", "Assets");
        TrayIconFrameSet frames = TrayIconRenderer.LoadFromDirectory(assetsDir);

        Assert.Equal(32, frames.Side);
        Assert.Equal(32 * 32, frames.StillBgra.Length);

        bool sawTransparent = false;
        bool sawBlue = false;
        bool sawOrange = false;
        foreach (uint px in frames.StillBgra)
        {
            byte a = (byte)((px >> 24) & 0xFF);
            byte r = (byte)((px >> 16) & 0xFF);
            byte g = (byte)((px >> 8) & 0xFF);
            byte b = (byte)(px & 0xFF);

            Assert.True(r <= a && g <= a && b <= a, $"Channel exceeds alpha: 0x{px:X8}");
            if (a == 0)
            {
                sawTransparent = true;
                Assert.Equal(0u, px);
            }
            else if (a >= 200)
            {
                if (b > r + 40) sawBlue = true;
                if (r > b + 80) sawOrange = true;
            }
        }

        Assert.True(sawTransparent, "Tray icon should have a transparent background");
        Assert.True(sawBlue, "Tray icon should preserve the blue fish body and fins");
        Assert.True(sawOrange, "Tray icon should preserve the orange mouth and sound marks");

        Assert.Equal(TrayIconRenderer.ExpectedPlayingFrameCount, frames.PlayingFrames.Length);
        bool anyDiffFromStill = false;
        bool anyDiffFromFrameZero = false;
        for (int i = 0; i < frames.PlayingFrames.Length; i++)
        {
            uint[] frame = frames.PlayingFrames[i];
            Assert.Equal(32 * 32, frame.Length);
            AssertValidPremultipliedBuffer(frame);
            if (!frame.SequenceEqual(frames.StillBgra)) anyDiffFromStill = true;
            if (i > 0 && !frame.SequenceEqual(frames.PlayingFrames[0])) anyDiffFromFrameZero = true;
        }

        Assert.True(anyDiffFromStill, "Playing strip frames should animate sound marks relative to still icon");
        Assert.True(anyDiffFromFrameZero, "Playing strip should vary across its 30 frames");

        // Verify copied assets stay copied into build output too
        TrayIconFrameSet runtimeFrames = TrayIconRenderer.LoadDefault();
        Assert.Equal(32, runtimeFrames.Side);
        Assert.Equal(TrayIconRenderer.ExpectedPlayingFrameCount, runtimeFrames.PlayingFrames.Length);
    }

    [Fact]
    public void ToPremultipliedBgra_PreservesChannelsAndPremultipliesAlpha()
    {
        byte[] rgba =
        [
            0x20, 0x80, 0xFF, 0x00, // transparent -> 0
            0xFD, 0x7B, 0x2F, 0xFF, // opaque orange -> 0xFFFD7B2F
            0x00, 0x80, 0xFF, 0x80, // ~50% translucent blue
        ];

        uint[] bgra = TrayIconRenderer.ToPremultipliedBgra(rgba);
        Assert.Equal(3, bgra.Length);
        Assert.Equal(0u, bgra[0]);
        Assert.Equal(0xFFFD7B2Fu, bgra[1]);
        AssertValidPremultipliedBuffer(bgra);

        byte a2 = (byte)((bgra[2] >> 24) & 0xFF);
        byte g2 = (byte)((bgra[2] >> 8) & 0xFF);
        byte b2 = (byte)(bgra[2] & 0xFF);
        Assert.Equal(0x80, a2);
        Assert.InRange(g2, 63, 65);
        Assert.Equal(0x80, b2);
    }

    [Fact]
    public void LoadFromDirectory_FallsBackGracefullyWhenAssetsMissing()
    {
        string missingDir = Path.Combine(Path.GetTempPath(), $"yuyue-tray-missing-{Guid.NewGuid():N}");
        TrayIconFrameSet fallback = TrayIconRenderer.LoadFromDirectory(missingDir);

        Assert.Equal(32, fallback.Side);
        Assert.Equal(32 * 32, fallback.StillBgra.Length);
        AssertValidPremultipliedBuffer(fallback.StillBgra);
        Assert.Contains(fallback.StillBgra, px => (px >> 24) == 255);
        Assert.Empty(fallback.PlayingFrames);
    }

    [Fact]
    public void MaskBufferByteLength_CoversWordAndDwordAlignment()
    {
        Assert.Equal(128, TrayIconRenderer.MaskBufferByteLength(32));
        Assert.Equal(288, TrayIconRenderer.MaskBufferByteLength(36));
        Assert.Equal(0, TrayIconRenderer.MaskBufferByteLength(0));
    }

    [Fact]
    public void TryDecodePngRgba_RejectsInvalidOrTruncatedInput()
    {
        Assert.False(TrayIconRenderer.TryDecodePngRgba([], out _, out _, out _));
        Assert.False(TrayIconRenderer.TryDecodePngRgba([0x89, 0x50, 0x4E, 0x47], out _, out _, out _));

        byte[] valid = File.ReadAllBytes(Path.Combine(TestPaths.RepoRoot, "windows", "Yuyue", "Assets", "TrayIcon.png"));
        byte[] truncated = valid[..(valid.Length / 2)];
        Assert.False(TrayIconRenderer.TryDecodePngRgba(truncated, out _, out _, out _));
    }

    private static void AssertValidPremultipliedBuffer(uint[] bgra)
    {
        for (int i = 0; i < bgra.Length; i++)
        {
            uint px = bgra[i];
            byte a = (byte)((px >> 24) & 0xFF);
            byte r = (byte)((px >> 16) & 0xFF);
            byte g = (byte)((px >> 8) & 0xFF);
            byte b = (byte)(px & 0xFF);
            Assert.True(r <= a && g <= a && b <= a, $"Channel exceeds alpha at pixel {i}: 0x{px:X8}");
        }
    }
}
