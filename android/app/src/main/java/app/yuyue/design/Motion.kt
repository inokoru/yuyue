package app.yuyue.design

import android.content.Context
import android.provider.Settings
import androidx.compose.animation.ContentTransform
import androidx.compose.animation.EnterTransition
import androidx.compose.animation.ExitTransition
import androidx.compose.animation.core.CubicBezierEasing
import androidx.compose.animation.core.FiniteAnimationSpec
import androidx.compose.animation.core.Spring
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.core.snap
import androidx.compose.animation.core.spring
import androidx.compose.animation.core.tween
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.scaleIn
import androidx.compose.animation.scaleOut
import androidx.compose.animation.slideInHorizontally
import androidx.compose.animation.slideInVertically
import androidx.compose.animation.slideOutHorizontally
import androidx.compose.animation.slideOutVertically
import androidx.compose.animation.togetherWith
import androidx.compose.foundation.clickable
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.interaction.collectIsPressedAsState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.ReadOnlyComposable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.remember
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.TransformOrigin
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.unit.IntOffset
import kotlin.math.roundToInt

/**
 * 语阅全端动效语义表（对应 docs/motion-spec.md & design/tokens.json）：
 * - Tier 0（瞬达）：墨水屏 / 减弱动态效果下关闭位移与弹性
 * - Tier 1（微交互与浮层）：强 ease-out (0.23, 1, 0.32, 1)，锚定触发点
 * - Tier 2（导航、面板、手势）：临界阻尼弹簧 (ζ = 1.0) + 全宽视差推进，拒绝 WinUI 1/6 微移
 * - Tier 3（离场）：永远快于入场（120ms），严禁 ease-in
 */
object YYMotion {
    /** Strong ease-out curve for crisp UI entrances, state changes and exits (never ease-in). */
    val EaseOut = CubicBezierEasing(0.23f, 1f, 0.32f, 1f)

    /** Drawer / sheet deceleration curve matching iOS / Telegram sheet physics. */
    val DrawerEase = CubicBezierEasing(0.32f, 0.72f, 0f, 1f)

    fun reduceMotion(context: Context): Boolean =
        (Prefs.isReady && Prefs.bool("eink.on", false)) ||
            Settings.Global.getFloat(context.contentResolver, Settings.Global.ANIMATOR_DURATION_SCALE, 1f) == 0f

    @Composable
    @ReadOnlyComposable
    fun isReduceMotion(): Boolean = LocalReduceMotion.current

    private fun isEink(): Boolean = Prefs.isReady && Prefs.bool("eink.on", false)

    /** Press-down feedback (80ms strong ease-out). */
    fun <T> press(): FiniteAnimationSpec<T> = if (isEink()) snap() else tween(YYDuration.Press, easing = EaseOut)

    /** Hover, release, icon change, compact state update (140ms strong ease-out). */
    fun <T> quick(): FiniteAnimationSpec<T> = if (isEink()) snap() else tween(YYDuration.Quick, easing = EaseOut)

    /** Trigger-anchored popovers, menus, floating cards (160ms strong ease-out). */
    fun <T> popover(): FiniteAnimationSpec<T> = if (isEink()) snap() else tween(YYDuration.Popover, easing = EaseOut)

    /** Standard panel, colour, or progress transition (220ms strong ease-out). */
    fun <T> standard(): FiniteAnimationSpec<T> = if (isEink()) snap() else tween(YYDuration.Standard, easing = EaseOut)

    /** Tactile spring for switches, segmented thumbs, press release, and drag snap-back. */
    fun <T> tactileSpring(): FiniteAnimationSpec<T> =
        if (isEink()) snap() else spring(dampingRatio = 0.84f, stiffness = 500f)

    /** Critically damped spring for navigation push, panels, and layout reordering (<= 280ms response, zero bounce). */
    fun <T> layout(): FiniteAnimationSpec<T> =
        if (isEink()) snap() else spring(dampingRatio = Spring.DampingRatioNoBouncy, stiffness = 400f)

    /** Navigation card stack spring: crisp full-width parallax push without overshoot. */
    fun <T> navSpring(): FiniteAnimationSpec<T> =
        if (isEink()) snap() else spring(dampingRatio = Spring.DampingRatioNoBouncy, stiffness = 380f)

    /** Exits: always quicker than entrance (120ms), strong ease-out so dismissal starts immediately. */
    fun <T> exit(): FiniteAnimationSpec<T> = if (isEink()) snap() else tween(YYDuration.Exit, easing = EaseOut)

    /** A layout spring for positions (LazyGrid / LazyColumn `animateItem`). */
    val PlaceSpring: FiniteAnimationSpec<IntOffset> = spring(dampingRatio = Spring.DampingRatioNoBouncy, stiffness = 400f)

    @Composable
    fun place(): FiniteAnimationSpec<IntOffset>? = if (isReduceMotion()) null else PlaceSpring

    /** A reader bar or floating chrome sliding in from its edge using a critically damped spring. */
    @Composable
    fun barIn(fromTop: Boolean): EnterTransition = barIn(fromTop, isReduceMotion())

    fun barIn(fromTop: Boolean, reduce: Boolean): EnterTransition =
        if (reduce || isEink()) fadeIn(quick())
        else fadeIn(quick()) + slideInVertically(
            spring(dampingRatio = Spring.DampingRatioNoBouncy, stiffness = 440f),
        ) { if (fromTop) -it else it }

    @Composable
    fun barOut(toTop: Boolean): ExitTransition = barOut(toTop, isReduceMotion())

    fun barOut(toTop: Boolean, reduce: Boolean): ExitTransition =
        if (reduce || isEink()) fadeOut(exit())
        else fadeOut(exit()) + slideOutVertically(exit()) { if (toTop) -it else it }

    /** Trigger-anchored popover / card entrance (never scales from 0 or screen center). */
    fun popoverIn(origin: TransformOrigin, reduce: Boolean): EnterTransition =
        if (reduce || isEink()) fadeIn(quick())
        else fadeIn(popover()) + scaleIn(tactileSpring(), initialScale = 0.94f, transformOrigin = origin)

    /** Trigger-anchored popover / card exit, symmetrical with [popoverIn]. */
    fun popoverOut(origin: TransformOrigin, reduce: Boolean): ExitTransition =
        if (reduce || isEink()) fadeOut(exit())
        else fadeOut(exit()) + scaleOut(exit(), targetScale = 0.95f, transformOrigin = origin)

    /** Floating bottom pill toast entrance/exit honoring reduce-motion. */
    fun toastIn(reduce: Boolean): EnterTransition =
        if (reduce || isEink()) fadeIn(quick())
        else fadeIn(quick()) + slideInVertically(tactileSpring()) { it / 2 }

    fun toastOut(reduce: Boolean): ExitTransition =
        if (reduce || isEink()) fadeOut(exit())
        else fadeOut(exit()) + slideOutVertically(exit()) { it / 2 }

    /** Content changing in place (tab list, loading → loaded): clean crossfade with gentle scale. */
    @Composable
    fun swap(): ContentTransform = swap(isReduceMotion())

    fun swap(reduce: Boolean): ContentTransform =
        if (reduce || isEink()) fadeIn(quick()) togetherWith fadeOut(exit())
        else (fadeIn(popover()) + scaleIn(popover(), initialScale = 0.985f)) togetherWith fadeOut(exit())

    /** Telegram / iOS-style full-card parallax spring push/pop (replaces WinUI 1/6 micro-slide). */
    @Composable
    fun push(forward: Boolean): ContentTransform = push(forward, isReduceMotion())

    fun push(forward: Boolean, reduce: Boolean): ContentTransform {
        if (reduce || isEink()) return fadeIn(quick()) togetherWith fadeOut(exit())
        val slideSpec = navSpring<IntOffset>()
        val alphaSpec = tween<Float>(YYDuration.Standard, easing = EaseOut)
        return if (forward) {
            ContentTransform(
                targetContentEnter = slideInHorizontally(slideSpec) { it } + fadeIn(alphaSpec, initialAlpha = 0.94f),
                initialContentExit = slideOutHorizontally(slideSpec) { -(it * 0.24f).roundToInt() } + fadeOut(alphaSpec, targetAlpha = 0.86f),
                targetContentZIndex = 1f,
            )
        } else {
            ContentTransform(
                targetContentEnter = slideInHorizontally(slideSpec) { -(it * 0.24f).roundToInt() } + fadeIn(alphaSpec, initialAlpha = 0.86f),
                initialContentExit = slideOutHorizontally(slideSpec) { it },
                targetContentZIndex = 0f,
            )
        }
    }
}

/** Tactile press compression: crisp 80ms press-down, spring rebound on release. */
@Composable
fun Modifier.pressScale(source: MutableInteractionSource, scale: Float = 0.97f): Modifier {
    val reduce = YYMotion.isReduceMotion()
    val pressed by source.collectIsPressedAsState()
    val target = if (pressed && !reduce) scale else 1f
    val spec: FiniteAnimationSpec<Float> = when {
        reduce -> snap()
        pressed -> YYMotion.press()
        else -> YYMotion.tactileSpring()
    }
    val s by animateFloatAsState(target, spec, label = "press")
    return if (reduce && s == 1f) this else graphicsLayer { scaleX = s; scaleY = s }
}

/** A tappable thing with no ripple of its own: clickable, giving a little while pressed. */
@Composable
fun Modifier.pressable(
    label: String? = null,
    enabled: Boolean = true,
    scale: Float = 0.96f,
    role: Role? = Role.Button,
    onClick: () -> Unit,
): Modifier {
    val source = remember { MutableInteractionSource() }
    return pressScale(source, scale).clickable(source, null, enabled, label, role, onClick)
}
