using Yuyue.Core;

namespace Yuyue.Speech;

/// <summary>
/// Per-book independent listening volume state (0%–150%).
/// Defaults to following the system media volume (<see cref="FollowSystem"/> = true, gain 1.0)
/// so adjusting one book never alters or overwrites any other book's volume.
/// </summary>
public readonly record struct BookVolumeState(bool FollowSystem, float Volume)
{
    public BookVolumeState() : this(true, BookVolumeStore.DefaultVolume) { }
    public float ClampedVolume => BookVolumeStore.Clamp(Volume);
    public int Percent => (int)Math.Round(ClampedVolume * 100f);
    public float EffectiveGain => FollowSystem ? 1.0f : ClampedVolume;
    public bool IsBoosted => !FollowSystem && Percent > 100;
}

public readonly record struct BookPlaybackGain(double LinearVolume, float BoostGain)
{
    public float BoostDb => BoostGain > 1.001f ? (float)(20.0 * Math.Log10(BoostGain)) : 0f;
}

public static class BookVolumeStore
{
    public const float DefaultVolume = 1.0f;
    public const float MaxVolume = 1.5f;
    public const float DefaultRestoreVolume = 0.7f;
    public const float MinRestoreVolume = 0.15f;
    public const int BaseSegments = 12;
    public const int BoostSegments = 4;
    public const int TotalSegments = BaseSegments + BoostSegments;
    public const float Snap100Threshold = 0.03f;
    private const float BaseBarRatio = (float)BaseSegments / TotalSegments; // 0.75f

    public static float Clamp(float value) =>
        float.IsNaN(value) || float.IsInfinity(value) ? DefaultVolume : Math.Clamp(value, 0f, MaxVolume);

    /// <summary>
    /// Maps normalized horizontal touch ratio (0..1) across the 12 | 4 segmented bar
    /// into volume (0.0..1.5), snapping magnetically onto 1.0 (100%) within ±3%.
    /// </summary>
    public static float VolumeFromBarRatio(float ratio, bool snapTo100 = true)
    {
        float r = float.IsNaN(ratio) || float.IsInfinity(ratio) ? BaseBarRatio : Math.Clamp(ratio, 0f, 1f);
        float raw = r <= BaseBarRatio
            ? (r / BaseBarRatio) * 1.0f
            : 1.0f + ((r - BaseBarRatio) / (1f - BaseBarRatio)) * (MaxVolume - 1.0f);
        float snapped = snapTo100 && MathF.Abs(raw - 1.0f) <= Snap100Threshold ? 1.0f : raw;
        return Clamp(snapped);
    }

    public static BookVolumeState Load(DevicePrefs? prefs, string? bookId)
    {
        if (prefs is null || string.IsNullOrWhiteSpace(bookId))
            return new BookVolumeState();

        bool custom = prefs.BookListenCustomVolumeBooks is not null &&
                      prefs.BookListenCustomVolumeBooks.Contains(bookId);
        float level = prefs.BookListenVolumes is not null &&
                      prefs.BookListenVolumes.TryGetValue(bookId, out float saved)
            ? Clamp(saved)
            : DefaultVolume;
        return new BookVolumeState(FollowSystem: !custom, Volume: level);
    }

    public static void Save(DevicePrefs? prefs, string? bookId, BookVolumeState state)
    {
        if (prefs is null || string.IsNullOrWhiteSpace(bookId))
            return;

        prefs.BookListenCustomVolumeBooks ??= new();
        prefs.BookListenVolumes ??= new();

        if (state.FollowSystem)
            prefs.BookListenCustomVolumeBooks.Remove(bookId);
        else
            prefs.BookListenCustomVolumeBooks.Add(bookId);

        prefs.BookListenVolumes[bookId] = state.ClampedVolume;
    }

    public static BookPlaybackGain ResolvePlaybackGain(double baseGain, BookVolumeState state, double fadeFactor = 1.0)
    {
        double safeBase = double.IsNaN(baseGain) || double.IsInfinity(baseGain) || baseGain <= 0.0
            ? 1.0
            : Math.Clamp(baseGain, 0.01, 4.0);
        double safeFade = double.IsNaN(fadeFactor) || double.IsInfinity(fadeFactor)
            ? 1.0
            : Math.Clamp(fadeFactor, 0.0, 1.0);
        double combined = Math.Clamp(safeBase * state.EffectiveGain * safeFade, 0.0, 5.62);
        return combined <= 1.0
            ? new BookPlaybackGain(LinearVolume: combined, BoostGain: 1.0f)
            : new BookPlaybackGain(LinearVolume: 1.0, BoostGain: (float)combined);
    }

    public static double EffectivePlaybackVolume(double baseGain, BookVolumeState state, double fadeFactor = 1.0) =>
        ResolvePlaybackGain(baseGain, state, fadeFactor).LinearVolume;

    /// <summary>
    /// Toggles mute from the speaker icon:
    /// - If following system or audible (> 0%), mutes this book (FollowSystem = false, Volume = 0).
    /// - If muted, restores <paramref name="lastNonZero"/> (falling back to <see cref="DefaultRestoreVolume"/>).
    /// </summary>
    public static (BookVolumeState State, float Remembered) ToggleMute(BookVolumeState current, float lastNonZero)
    {
        float clampedRestore = Clamp(lastNonZero);
        float safeRestore = clampedRestore >= MinRestoreVolume ? clampedRestore : DefaultRestoreVolume;
        if (current.FollowSystem || current.ClampedVolume > 0.005f)
        {
            float remembered = !current.FollowSystem && current.ClampedVolume >= MinRestoreVolume
                ? current.ClampedVolume
                : safeRestore;
            return (new BookVolumeState(FollowSystem: false, Volume: 0f), remembered);
        }
        return (new BookVolumeState(FollowSystem: false, Volume: safeRestore), safeRestore);
    }
}
