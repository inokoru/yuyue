using Xunit;
using Yuyue.Core;
using Yuyue.Speech;

namespace Yuyue.Tests;

public sealed class BookVolumeTests
{
    [Fact]
    public void DefaultsToFollowSystemWithFullGain()
    {
        var prefs = new DevicePrefs();
        var state = BookVolumeStore.Load(prefs, "book-a");

        Assert.True(state.FollowSystem);
        Assert.Equal(1.0f, state.EffectiveGain, 4);
        Assert.Equal(100, state.Percent);
        Assert.False(state.IsBoosted);
    }

    [Fact]
    public void PerBookPersistenceNeverOverwritesAnotherBookAndPreservesBoost()
    {
        var prefs = new DevicePrefs();

        BookVolumeStore.Save(prefs, "book-a", new BookVolumeState(FollowSystem: false, Volume: 0.42f));
        BookVolumeStore.Save(prefs, "book-b", new BookVolumeState(FollowSystem: false, Volume: 1.35f));

        var a = BookVolumeStore.Load(prefs, "book-a");
        var b = BookVolumeStore.Load(prefs, "book-b");
        var c = BookVolumeStore.Load(prefs, "book-c");

        Assert.False(a.FollowSystem);
        Assert.Equal(0.42f, a.ClampedVolume, 4);
        Assert.False(a.IsBoosted);

        Assert.False(b.FollowSystem);
        Assert.Equal(1.35f, b.ClampedVolume, 4);
        Assert.True(b.IsBoosted);

        Assert.True(c.FollowSystem);
        Assert.Equal(1.0f, c.EffectiveGain, 4);

        // Switching followSystem back on preserves remembered boost level for book-b only.
        BookVolumeStore.Save(prefs, "book-b", new BookVolumeState(FollowSystem: true, Volume: b.ClampedVolume));
        var bFollow = BookVolumeStore.Load(prefs, "book-b");
        Assert.True(bFollow.FollowSystem);
        Assert.Equal(1.0f, bFollow.EffectiveGain, 4);
        Assert.Equal(1.35f, bFollow.ClampedVolume, 4);
        Assert.Equal(0.42f, BookVolumeStore.Load(prefs, "book-a").ClampedVolume, 4);
    }

    [Fact]
    public void BarRatioMapsTwelvePlusFourWithMagneticSnapAt100()
    {
        Assert.Equal(0.0f, BookVolumeStore.VolumeFromBarRatio(0.0f), 4);
        Assert.Equal(0.5f, BookVolumeStore.VolumeFromBarRatio(0.375f), 4);
        Assert.Equal(1.0f, BookVolumeStore.VolumeFromBarRatio(0.735f), 4);
        Assert.Equal(1.0f, BookVolumeStore.VolumeFromBarRatio(0.75f), 4);
        Assert.Equal(1.0f, BookVolumeStore.VolumeFromBarRatio(0.76f), 4);
        Assert.Equal(1.25f, BookVolumeStore.VolumeFromBarRatio(0.875f), 4);
        Assert.Equal(1.50f, BookVolumeStore.VolumeFromBarRatio(1.0f), 4);
    }

    [Fact]
    public void ResolvePlaybackGainDecomposesBoostAndFadeCleanly()
    {
        var boosted = new BookVolumeState(FollowSystem: false, Volume: 1.5f);
        var full = BookVolumeStore.ResolvePlaybackGain(1.0, boosted, 1.0);
        Assert.Equal(1.0, full.LinearVolume, 4);
        Assert.Equal(1.5f, full.BoostGain, 4);
        Assert.InRange(full.BoostDb, 3.45f, 3.60f);

        var faded = BookVolumeStore.ResolvePlaybackGain(1.0, boosted, 0.5);
        Assert.Equal(0.75, faded.LinearVolume, 4);
        Assert.Equal(1.0f, faded.BoostGain, 4);

        Assert.Equal(1.0f, BookVolumeStore.Clamp(float.NaN), 4);
        Assert.Equal(0.0f, BookVolumeStore.Clamp(-0.5f), 4);
        Assert.Equal(1.5f, BookVolumeStore.Clamp(2.2f), 4);
    }

    [Fact]
    public void ToggleMuteExitsFollowSystemAndRestoresRememberedBoostLevel()
    {
        var (muted, rem1) = BookVolumeStore.ToggleMute(new BookVolumeState(FollowSystem: false, Volume: 1.35f), 0.7f);
        Assert.False(muted.FollowSystem);
        Assert.Equal(0.0f, muted.ClampedVolume, 4);
        Assert.Equal(1.35f, rem1, 4);

        var (restored, _) = BookVolumeStore.ToggleMute(muted, rem1);
        Assert.Equal(1.35f, restored.ClampedVolume, 4);
    }

    [Fact]
    public void PodcastInterruptDuckingScalesBoostedEpisodeVolumeSafely()
    {
        var prefs = new DevicePrefs();
        BookVolumeStore.Save(prefs, "iss_ep1", new BookVolumeState(FollowSystem: false, Volume: 1.5f));
        var loaded = BookVolumeStore.Load(prefs, "iss_ep1");

        double ducked = BookVolumeStore.EffectivePlaybackVolume(0.063, loaded);
        Assert.InRange(ducked, 0.090, 0.100);
        Assert.Equal(1.0, BookVolumeStore.EffectivePlaybackVolume(1.0, loaded), 4);
    }
}
