using System;
using System.Numerics;
using Microsoft.UI.Composition;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Hosting;
using Windows.UI.ViewManagement;

namespace Yuyue.Design;

/// <summary>
/// Unified WinUI 3 Composition motion engine backed by <see cref="YYDuration"/> tokens
/// (<c>docs/motion-spec.md</c> &amp; <c>design/tokens.json</c>).
/// Runs off the UI thread, automatically retargets from live presentation values on interruption,
/// and caches Windows <see cref="UISettings.AnimationsEnabled"/> alongside E-Ink mode.
/// </summary>
public static class YYMotion
{
    private static readonly object _settingsLock = new();
    private static UISettings? _uiSettings;
    private static volatile bool _systemAnimationsEnabled = true;

    /// <summary>Cached Windows "Animation effects" preference (zero per-event UISettings allocation).</summary>
    public static bool SystemAnimationsEnabled
    {
        get
        {
            EnsureSettingsHooked();
            return _systemAnimationsEnabled;
        }
    }

    /// <summary>True when E-Ink mode is active or Windows system animations are disabled.</summary>
    public static bool IsReducedMotion(bool eink = false) => eink || !SystemAnimationsEnabled;

    private static void EnsureSettingsHooked()
    {
        if (_uiSettings is not null) return;
        lock (_settingsLock)
        {
            if (_uiSettings is not null) return;
            try
            {
                var settings = new UISettings();
                _systemAnimationsEnabled = settings.AnimationsEnabled;
                settings.AnimationsEnabledChanged += (s, _) =>
                {
                    try { _systemAnimationsEnabled = s.AnimationsEnabled; } catch { }
                };
                _uiSettings = settings;
            }
            catch
            {
                _systemAnimationsEnabled = true;
            }
        }
    }

    /// <summary>Strong ease-out curve <c>cubic-bezier(0.23, 1, 0.32, 1)</c> shared across all platforms.</summary>
    public static CubicBezierEasingFunction CreateEaseOut(Compositor compositor) =>
        compositor.CreateCubicBezierEasingFunction(new Vector2(0.23f, 1.0f), new Vector2(0.32f, 1.0f));

    /// <summary>Drawer / sheet ease-out curve <c>cubic-bezier(0.32, 0.72, 0, 1)</c>.</summary>
    public static CubicBezierEasingFunction CreateDrawerEase(Compositor compositor) =>
        compositor.CreateCubicBezierEasingFunction(new Vector2(0.32f, 0.72f), new Vector2(0.0f, 1.0f));

    /// <summary>Interruptible Composition opacity animation (automatically retargets from current value).</summary>
    public static void AnimateOpacity(UIElement element, float toOpacity, int durationMs, bool reduced, Action? onCompleted = null)
    {
        try
        {
            var visual = ElementCompositionPreview.GetElementVisual(element);
            if (reduced || durationMs <= 0)
            {
                visual.StopAnimation("Opacity");
                visual.Opacity = toOpacity;
                onCompleted?.Invoke();
                return;
            }

            var compositor = visual.Compositor;
            var anim = compositor.CreateScalarKeyFrameAnimation();
            anim.InsertKeyFrame(1.0f, toOpacity, CreateEaseOut(compositor));
            anim.Duration = System.TimeSpan.FromMilliseconds(durationMs);

            if (onCompleted is not null)
            {
                var batch = compositor.CreateScopedBatch(CompositionBatchTypes.Animation);
                visual.StartAnimation("Opacity", anim);
                batch.End();
                batch.Completed += (_, _) => onCompleted();
            }
            else
            {
                visual.StartAnimation("Opacity", anim);
            }
        }
        catch
        {
            element.Opacity = toOpacity;
            onCompleted?.Invoke();
        }
    }

    /// <summary>Interruptible Composition vertical translation + opacity transition (never ease-in).</summary>
    public static void AnimateSlideYAndOpacity(
        UIElement element,
        float toOpacity,
        float toY,
        int durationMs,
        bool reduced,
        float? fromOpacity = null,
        float? fromY = null,
        Action? onCompleted = null)
    {
        try
        {
            ElementCompositionPreview.SetIsTranslationEnabled(element, true);
            var visual = ElementCompositionPreview.GetElementVisual(element);
            if (reduced || durationMs <= 0)
            {
                visual.StopAnimation("Opacity");
                visual.StopAnimation("Translation");
                visual.Opacity = toOpacity;
                visual.Properties.InsertVector3("Translation", new Vector3(0f, toY, 0f));
                onCompleted?.Invoke();
                return;
            }

            var compositor = visual.Compositor;
            var ease = CreateEaseOut(compositor);

            var opAnim = compositor.CreateScalarKeyFrameAnimation();
            if (fromOpacity.HasValue) opAnim.InsertKeyFrame(0.0f, fromOpacity.Value);
            opAnim.InsertKeyFrame(1.0f, toOpacity, ease);
            opAnim.Duration = System.TimeSpan.FromMilliseconds(durationMs);

            var trAnim = compositor.CreateVector3KeyFrameAnimation();
            if (fromY.HasValue) trAnim.InsertKeyFrame(0.0f, new Vector3(0f, fromY.Value, 0f));
            trAnim.InsertKeyFrame(1.0f, new Vector3(0f, toY, 0f), ease);
            trAnim.Duration = System.TimeSpan.FromMilliseconds(durationMs);

            if (onCompleted is not null)
            {
                var batch = compositor.CreateScopedBatch(CompositionBatchTypes.Animation);
                visual.StartAnimation("Opacity", opAnim);
                visual.StartAnimation("Translation", trAnim);
                batch.End();
                batch.Completed += (_, _) => onCompleted();
            }
            else
            {
                visual.StartAnimation("Opacity", opAnim);
                visual.StartAnimation("Translation", trAnim);
            }
        }
        catch
        {
            element.Opacity = toOpacity;
            onCompleted?.Invoke();
        }
    }

    /// <summary>
    /// Critically damped Composition spring translation (zero overshoot by default, off-thread, interruptible).
    /// </summary>
    public static void AnimateTranslationSpring(
        UIElement element,
        Vector3 toTranslation,
        bool reduced,
        float dampingRatio = 1.0f,
        int periodMs = 56)
    {
        try
        {
            ElementCompositionPreview.SetIsTranslationEnabled(element, true);
            var visual = ElementCompositionPreview.GetElementVisual(element);
            if (reduced)
            {
                visual.StopAnimation("Translation");
                visual.Properties.InsertVector3("Translation", toTranslation);
                return;
            }

            var compositor = visual.Compositor;
            var spring = compositor.CreateSpringVector3Animation();
            spring.FinalValue = toTranslation;
            spring.DampingRatio = dampingRatio;
            spring.Period = System.TimeSpan.FromMilliseconds(periodMs);
            visual.StartAnimation("Translation", spring);
        }
        catch { }
    }

    /// <summary>
    /// Anchor-aware popover / floating card entrance (160ms strong ease-out, scale 0.95 -&gt; 1.0 + opacity + subtle rise).
    /// Degrades to crisp opacity-only under reduced motion / E-Ink.
    /// </summary>
    public static void AnimatePopoverEnter(
        UIElement element,
        float anchorX = 0.5f,
        float anchorY = 0.0f,
        float fromY = 4.0f,
        bool reduced = false,
        int durationMs = YYDuration.PopoverMs)
    {
        try
        {
            ElementCompositionPreview.SetIsTranslationEnabled(element, true);
            var visual = ElementCompositionPreview.GetElementVisual(element);
            var compositor = visual.Compositor;

            if (reduced || durationMs <= 0)
            {
                visual.StopAnimation("Opacity");
                visual.StopAnimation("Scale");
                visual.StopAnimation("Translation");
                visual.Opacity = 1.0f;
                visual.Scale = Vector3.One;
                visual.Properties.InsertVector3("Translation", Vector3.Zero);
                return;
            }

            if (element is FrameworkElement fe && fe.ActualWidth > 0 && fe.ActualHeight > 0)
            {
                visual.CenterPoint = new Vector3((float)(fe.ActualWidth * anchorX), (float)(fe.ActualHeight * anchorY), 0f);
            }

            var ease = CreateEaseOut(compositor);

            var opAnim = compositor.CreateScalarKeyFrameAnimation();
            opAnim.InsertKeyFrame(0.0f, 0.0f);
            opAnim.InsertKeyFrame(1.0f, 1.0f, ease);
            opAnim.Duration = System.TimeSpan.FromMilliseconds(Math.Max(YYDuration.ExitMs, durationMs - 20));

            var scaleAnim = compositor.CreateVector3KeyFrameAnimation();
            scaleAnim.InsertKeyFrame(0.0f, new Vector3(0.95f, 0.95f, 1.0f));
            scaleAnim.InsertKeyFrame(1.0f, Vector3.One, ease);
            scaleAnim.Duration = System.TimeSpan.FromMilliseconds(durationMs);

            var trAnim = compositor.CreateVector3KeyFrameAnimation();
            trAnim.InsertKeyFrame(0.0f, new Vector3(0f, fromY, 0f));
            trAnim.InsertKeyFrame(1.0f, Vector3.Zero, ease);
            trAnim.Duration = System.TimeSpan.FromMilliseconds(durationMs);

            visual.StartAnimation("Opacity", opAnim);
            visual.StartAnimation("Scale", scaleAnim);
            visual.StartAnimation("Translation", trAnim);
        }
        catch
        {
            element.Opacity = 1.0;
        }
    }

    /// <summary>
    /// Symmetrical popover / toast exit (120ms strong ease-out, never ease-in).
    /// Invokes <paramref name="onCompleted"/> when the Composition batch settles.
    /// </summary>
    public static void AnimatePopoverExit(
        UIElement element,
        float anchorX = 0.5f,
        float anchorY = 0.0f,
        float toY = 4.0f,
        bool reduced = false,
        Action? onCompleted = null)
    {
        try
        {
            ElementCompositionPreview.SetIsTranslationEnabled(element, true);
            var visual = ElementCompositionPreview.GetElementVisual(element);
            if (reduced)
            {
                visual.StopAnimation("Opacity");
                visual.StopAnimation("Scale");
                visual.StopAnimation("Translation");
                visual.Opacity = 0.0f;
                visual.Scale = Vector3.One;
                visual.Properties.InsertVector3("Translation", Vector3.Zero);
                onCompleted?.Invoke();
                return;
            }

            if (element is FrameworkElement fe && fe.ActualWidth > 0 && fe.ActualHeight > 0)
            {
                visual.CenterPoint = new Vector3((float)(fe.ActualWidth * anchorX), (float)(fe.ActualHeight * anchorY), 0f);
            }

            var compositor = visual.Compositor;
            var ease = CreateEaseOut(compositor);
            var dur = System.TimeSpan.FromMilliseconds(YYDuration.ExitMs);

            var opAnim = compositor.CreateScalarKeyFrameAnimation();
            opAnim.InsertKeyFrame(1.0f, 0.0f, ease);
            opAnim.Duration = dur;

            var scaleAnim = compositor.CreateVector3KeyFrameAnimation();
            scaleAnim.InsertKeyFrame(1.0f, new Vector3(0.96f, 0.96f, 1.0f), ease);
            scaleAnim.Duration = dur;

            var trAnim = compositor.CreateVector3KeyFrameAnimation();
            trAnim.InsertKeyFrame(1.0f, new Vector3(0f, toY, 0f), ease);
            trAnim.Duration = dur;

            if (onCompleted is not null)
            {
                var batch = compositor.CreateScopedBatch(CompositionBatchTypes.Animation);
                visual.StartAnimation("Opacity", opAnim);
                visual.StartAnimation("Scale", scaleAnim);
                visual.StartAnimation("Translation", trAnim);
                batch.End();
                batch.Completed += (_, _) => onCompleted();
            }
            else
            {
                visual.StartAnimation("Opacity", opAnim);
                visual.StartAnimation("Scale", scaleAnim);
                visual.StartAnimation("Translation", trAnim);
            }
        }
        catch
        {
            element.Opacity = 0.0;
            onCompleted?.Invoke();
        }
    }

    /// <summary>GPU Composition horizontal slide + fade for page turns (interruptible, off UI thread).</summary>
    public static void AnimateCardSlide(UIElement element, float fromX, bool reduced, int durationMs = YYDuration.StandardMs)
    {
        try
        {
            ElementCompositionPreview.SetIsTranslationEnabled(element, true);
            var visual = ElementCompositionPreview.GetElementVisual(element);
            if (reduced || durationMs <= 0)
            {
                visual.StopAnimation("Opacity");
                visual.StopAnimation("Translation");
                visual.Opacity = 1.0f;
                visual.Properties.InsertVector3("Translation", Vector3.Zero);
                return;
            }

            var compositor = visual.Compositor;
            var ease = CreateEaseOut(compositor);
            var dur = System.TimeSpan.FromMilliseconds(durationMs);

            var trAnim = compositor.CreateVector3KeyFrameAnimation();
            trAnim.InsertKeyFrame(0.0f, new Vector3(fromX, 0f, 0f));
            trAnim.InsertKeyFrame(1.0f, Vector3.Zero, ease);
            trAnim.Duration = dur;

            var opAnim = compositor.CreateScalarKeyFrameAnimation();
            opAnim.InsertKeyFrame(0.0f, 0.55f);
            opAnim.InsertKeyFrame(1.0f, 1.0f, ease);
            opAnim.Duration = dur;

            visual.StartAnimation("Translation", trAnim);
            visual.StartAnimation("Opacity", opAnim);
        }
        catch { }
    }

    /// <summary>GPU Composition press compression (80ms down, 140ms release, center-anchored).</summary>
    public static void AnimatePressScale(UIElement element, bool pressed, bool reduced, float pressedScale = 0.97f)
    {
        try
        {
            var visual = ElementCompositionPreview.GetElementVisual(element);
            if (element is FrameworkElement fe && fe.ActualWidth > 0 && fe.ActualHeight > 0)
            {
                visual.CenterPoint = new Vector3((float)(fe.ActualWidth * 0.5), (float)(fe.ActualHeight * 0.5), 0f);
            }

            float target = (!reduced && pressed) ? pressedScale : 1.0f;
            if (reduced)
            {
                visual.StopAnimation("Scale");
                visual.Scale = Vector3.One;
                return;
            }

            var compositor = visual.Compositor;
            var anim = compositor.CreateVector3KeyFrameAnimation();
            anim.InsertKeyFrame(1.0f, new Vector3(target, target, 1.0f), CreateEaseOut(compositor));
            anim.Duration = System.TimeSpan.FromMilliseconds(pressed ? YYDuration.PressMs : YYDuration.QuickMs);
            visual.StartAnimation("Scale", anim);
        }
        catch { }
    }

    /// <summary>
    /// GPU Composition countdown bar (<c>Scale.X: 1 -&gt; 0</c>, left-anchored) — replaces <c>EnableDependentAnimation = true</c>.
    /// </summary>
    public static void AnimateCountdownScaleX(UIElement element, double durationSeconds, bool reduced)
    {
        try
        {
            var visual = ElementCompositionPreview.GetElementVisual(element);
            visual.CenterPoint = Vector3.Zero;
            if (reduced || durationSeconds <= 0.05)
            {
                visual.StopAnimation("Scale");
                visual.Scale = Vector3.One;
                return;
            }

            var compositor = visual.Compositor;
            var anim = compositor.CreateScalarKeyFrameAnimation();
            anim.InsertKeyFrame(0.0f, 1.0f);
            anim.InsertKeyFrame(1.0f, 0.0f, compositor.CreateLinearEasingFunction());
            anim.Duration = System.TimeSpan.FromSeconds(durationSeconds);
            visual.StartAnimation("Scale.X", anim);
        }
        catch { }
    }

    /// <summary>GPU Composition vertical scale for equalizer bars (replaces timer-driven <c>.Height</c> layout mutations).</summary>
    public static void AnimateScaleY(UIElement element, float scaleY, int durationMs, bool reduced, float anchorY = 0.5f)
    {
        try
        {
            var visual = ElementCompositionPreview.GetElementVisual(element);
            if (element is FrameworkElement fe && fe.ActualWidth > 0 && fe.ActualHeight > 0)
            {
                visual.CenterPoint = new Vector3((float)(fe.ActualWidth * 0.5), (float)(fe.ActualHeight * anchorY), 0f);
            }

            float clamped = Math.Clamp(scaleY, 0.1f, 1.0f);
            if (reduced || durationMs <= 0)
            {
                visual.StopAnimation("Scale");
                visual.Scale = new Vector3(1.0f, clamped, 1.0f);
                return;
            }

            var compositor = visual.Compositor;
            var anim = compositor.CreateScalarKeyFrameAnimation();
            anim.InsertKeyFrame(1.0f, clamped, CreateEaseOut(compositor));
            anim.Duration = System.TimeSpan.FromMilliseconds(durationMs);
            visual.StartAnimation("Scale.Y", anim);
        }
        catch { }
    }

    /// <summary>Resets any running Composition opacity/scale/translation back to rest.</summary>
    public static void ResetVisual(UIElement element)
    {
        try
        {
            var visual = ElementCompositionPreview.GetElementVisual(element);
            visual.StopAnimation("Opacity");
            visual.StopAnimation("Scale");
            visual.StopAnimation("Translation");
            visual.Opacity = 1.0f;
            visual.Scale = Vector3.One;
            visual.Properties.InsertVector3("Translation", Vector3.Zero);
        }
        catch { }
    }
}
