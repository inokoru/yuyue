package app.yuyue.reader

import android.view.HapticFeedbackConstants
import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.animateContentSize
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.slideInVertically
import androidx.compose.animation.slideOutVertically
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.gestures.detectDragGestures
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.statusBars
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.layout.windowInsetsPadding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.Immutable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.key
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.shadow
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.layout.onSizeChanged
import androidx.compose.ui.platform.LocalView
import androidx.compose.ui.semantics.CustomAccessibilityAction
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.customActions
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.compose.ui.window.Dialog
import androidx.compose.ui.window.DialogProperties
import androidx.compose.ui.zIndex
import app.yuyue.LocalTabBarHeight
import app.yuyue.design.Icons
import app.yuyue.design.LocalTint
import app.yuyue.design.Prefs
import app.yuyue.design.SyncDialogSystemBars
import app.yuyue.design.YY
import app.yuyue.design.YYMotion
import app.yuyue.design.YYNote
import app.yuyue.design.YYPaper
import app.yuyue.design.YYPapers
import app.yuyue.design.YYSegments
import app.yuyue.design.pressable
import app.yuyue.design.rememberPref
import app.yuyue.t
import kotlinx.coroutines.delay

/**
 * Every reader tool that can be placed onto the mobile reader's top bar or detached bottom thumb orb.
 * Shares canonical raw IDs and normalization rules with iOS (`PhoneReaderToolbar.swift`).
 */
enum class ReaderTool(val id: String) {
    Search("search"),
    Bookmark("bookmark"),
    Companion("companion"),
    Notes("notes"),
    Translate("translate"),
    DayNight("daynight"),
    Immersive("immersive"),
    EyeCare("eyecare");

    val title: String
        get() = when (this) {
            Search -> t("搜索")
            Bookmark -> t("书签")
            Companion -> t("AI 书伴")
            Notes -> t("本书笔记")
            Translate -> t("双语译文")
            DayNight -> t("日夜切换")
            Immersive -> t("沉浸阅读")
            EyeCare -> t("护眼柔光")
        }

    /** Short 2-character label for the compact bottom thumb orb and summary text. */
    val shortTitle: String
        get() = when (this) {
            Search -> t("搜索")
            Bookmark -> t("书签")
            Companion -> t("书伴")
            Notes -> t("笔记")
            Translate -> t("译文")
            DayNight -> t("日夜")
            Immersive -> t("沉浸")
            EyeCare -> t("护眼")
        }

    val subtitle: String
        get() = when (this) {
            Search -> t("书内全文检索")
            Bookmark -> t("收藏或移除当前页")
            Companion -> t("随时提问 · 总结与追问")
            Notes -> t("查看划线与想法")
            Translate -> t("原文 / 双语对照切换")
            DayNight -> t("一键切换日间 / 夜间")
            Immersive -> t("隐藏栏位专注阅读")
            EyeCare -> t("暖色滤蓝光开关")
        }

    val icon: ImageVector
        get() = when (this) {
            Search -> Icons.search
            Bookmark -> Icons.bookmarkOutline
            Companion -> Icons.sparkle
            Notes -> Icons.docText
            Translate -> Icons.translate
            DayNight -> Icons.moon
            Immersive -> Icons.viewfinder
            EyeCare -> Icons.eye
        }

    /** Whether this tool is applicable for the active book format and display mode. */
    fun isAvailable(isPdf: Boolean, isPodcast: Boolean, eink: Boolean): Boolean = when (this) {
        Companion -> !isPdf
        Translate -> !isPdf && !isPodcast
        DayNight, EyeCare -> !eink
        Search, Bookmark, Notes, Immersive -> true
    }

    companion object Factory {
        fun of(id: String): ReaderTool? = entries.firstOrNull { it.id == id }
    }
}

/** Which side of the bottom capsule the optional one-handed quick thumb orb docks to. */
enum class ThumbSide(val id: String) {
    Left("left"),
    Right("right");

    val title: String
        get() = when (this) {
            Left -> t("左手侧")
            Right -> t("右手侧")
        }

    companion object {
        fun of(raw: String?): ThumbSide = when (raw?.trim()) {
            Left.id -> Left
            else -> Right
        }
    }
}

/**
 * Immutable snapshot of the mobile reader's customizable chrome:
 * - [top]: 0..[ReaderToolbarPrefs.MAX_TOP] tools shown to the left of the pinned `···` button.
 * - [thumb]: optional single one-handed shortcut orb docked beside the bottom capsule.
 * - [thumbSide]: physical left or right side of the bottom capsule for [thumb].
 *
 * Strict mutual exclusion invariant: [thumb] never appears in [top].
 */
@Immutable
data class ReaderToolbarConfig(
    val top: List<ReaderTool> = ReaderToolbarPrefs.DEFAULT_TOP,
    val thumb: ReaderTool? = null,
    val thumbSide: ThumbSide = ThumbSide.Right,
)

/** Persistence, normalization, mutual exclusion, and mutation helpers for [ReaderToolbarConfig]. */
object ReaderToolbarPrefs {
    const val TOP_KEY = "reader.toolbar.top"
    const val THUMB_KEY = "reader.toolbar.thumb"
    const val THUMB_SIDE_KEY = "reader.toolbar.thumbSide"
    const val MAX_TOP = 3

    val DEFAULT_TOP: List<ReaderTool> = listOf(ReaderTool.Search, ReaderTool.Bookmark)
    val DEFAULT_TOP_RAW: String = serializeTop(DEFAULT_TOP)
    const val DEFAULT_THUMB_RAW: String = ""
    val DEFAULT_THUMB_SIDE: ThumbSide = ThumbSide.Right
    const val DEFAULT_THUMB_SIDE_RAW: String = "right"
    val DEFAULT_CONFIG = ReaderToolbarConfig(top = DEFAULT_TOP, thumb = null, thumbSide = DEFAULT_THUMB_SIDE)

    fun serializeTop(tools: List<ReaderTool>): String = tools.joinToString(",") { it.id }

    fun serializeThumb(tool: ReaderTool?): String = tool?.id ?: ""

    /**
     * Parses top bar tools:
     * - `null` -> [DEFAULT_TOP]
     * - empty/blank string -> empty list (user intentionally removed every top shortcut; `···` stays pinned)
     * - non-blank string with only unknown tokens -> fallback to [DEFAULT_TOP]
     * - deduplicated and clamped to [MAX_TOP]
     */
    fun parseTop(raw: String?): List<ReaderTool> {
        if (raw == null) return DEFAULT_TOP
        val trimmed = raw.trim()
        if (trimmed.isEmpty()) return emptyList()
        val parsed = trimmed
            .split(',')
            .mapNotNull { ReaderTool.of(it.trim()) }
            .distinct()
            .take(MAX_TOP)
        return parsed.ifEmpty { DEFAULT_TOP }
    }

    fun parseThumb(raw: String?): ReaderTool? =
        raw?.trim()?.takeIf { it.isNotEmpty() }?.let(ReaderTool::of)

    fun config(topRaw: String?, thumbRaw: String?, thumbSideRaw: String?): ReaderToolbarConfig {
        val top = parseTop(topRaw)
        val thumb = parseThumb(thumbRaw)?.takeIf { it !in top }
        val side = ThumbSide.of(thumbSideRaw)
        return ReaderToolbarConfig(top = top, thumb = thumb, thumbSide = side)
    }

    fun addToTop(config: ReaderToolbarConfig, tool: ReaderTool): ReaderToolbarConfig {
        if (tool in config.top || config.top.size >= MAX_TOP) return config
        val nextThumb = if (config.thumb == tool) null else config.thumb
        return config.copy(top = config.top + tool, thumb = nextThumb)
    }

    fun removeFromTop(config: ReaderToolbarConfig, tool: ReaderTool): ReaderToolbarConfig {
        if (tool !in config.top) return config
        return config.copy(top = config.top.filterNot { it == tool })
    }

    fun moveInTop(config: ReaderToolbarConfig, from: Int, to: Int): ReaderToolbarConfig {
        if (from == to || from !in config.top.indices || to !in config.top.indices) return config
        val mutable = config.top.toMutableList()
        val item = mutable.removeAt(from)
        mutable.add(to, item)
        return config.copy(top = mutable)
    }

    /** Assigns or clears the bottom thumb shortcut, automatically removing it from [ReaderToolbarConfig.top]. */
    fun setThumb(config: ReaderToolbarConfig, tool: ReaderTool?): ReaderToolbarConfig {
        if (tool == null) return config.copy(thumb = null)
        return config.copy(top = config.top.filterNot { it == tool }, thumb = tool)
    }

    fun setThumbSide(config: ReaderToolbarConfig, side: ThumbSide): ReaderToolbarConfig =
        config.copy(thumbSide = side)

    fun isOnLevel1(config: ReaderToolbarConfig, tool: ReaderTool): Boolean =
        tool in config.top || config.thumb == tool

    /**
     * Default tools (`搜索`, `书签`) that were removed from both the top bar and thumb orb.
     * Automatically surfaced at the top of `ReaderMoreSheet` so they are never unreachable.
     */
    fun foldedDefaults(config: ReaderToolbarConfig): List<ReaderTool> =
        DEFAULT_TOP.filter { !isOnLevel1(config, it) }

    /** Tools currently stored inside 「更多」 (disjoint from both `top` and `thumb`). */
    fun availableInMore(config: ReaderToolbarConfig): List<ReaderTool> =
        ReaderTool.entries.filter { it !in config.top && it != config.thumb }

    fun visibleTop(config: ReaderToolbarConfig, isPdf: Boolean, isPodcast: Boolean, eink: Boolean): List<ReaderTool> =
        config.top.filter { it.isAvailable(isPdf, isPodcast, eink) }

    fun visibleThumb(config: ReaderToolbarConfig, isPdf: Boolean, isPodcast: Boolean, eink: Boolean): ReaderTool? =
        config.thumb?.takeIf { it.isAvailable(isPdf, isPodcast, eink) }

    fun isDefault(config: ReaderToolbarConfig): Boolean = config == DEFAULT_CONFIG

    fun summary(config: ReaderToolbarConfig): String {
        if (isDefault(config)) return t("默认")
        val all = config.top + listOfNotNull(config.thumb)
        if (all.isEmpty()) return t("仅更多")
        return all.joinToString(" · ") { it.shortTitle }
    }

    fun write(config: ReaderToolbarConfig) {
        Prefs.set(TOP_KEY, serializeTop(config.top))
        Prefs.set(THUMB_KEY, serializeThumb(config.thumb))
        Prefs.set(THUMB_SIDE_KEY, config.thumbSide.id)
    }
}

@Composable
fun rememberReaderToolbarConfig(): ReaderToolbarConfig {
    val topRaw by rememberPref(ReaderToolbarPrefs.TOP_KEY, ReaderToolbarPrefs.DEFAULT_TOP_RAW)
    val thumbRaw by rememberPref(ReaderToolbarPrefs.THUMB_KEY, ReaderToolbarPrefs.DEFAULT_THUMB_RAW)
    val sideRaw by rememberPref(ReaderToolbarPrefs.THUMB_SIDE_KEY, ReaderToolbarPrefs.DEFAULT_THUMB_SIDE_RAW)
    return remember(topRaw, thumbRaw, sideRaw) {
        ReaderToolbarPrefs.config(topRaw, thumbRaw, sideRaw)
    }
}

/**
 * Full-screen modal wrapper presented directly from `ReaderMoreSheet` inside the reader,
 * matching `SubPage`'s clean top bar (‹ 返回 | 自定义阅读栏 | 恢复默认).
 */
@Composable
fun ReaderToolbarDialog(
    paper: YYPaper? = null,
    dismiss: () -> Unit,
) {
    val config = rememberReaderToolbarConfig()
    val isDefault = ReaderToolbarPrefs.isDefault(config)
    Dialog(
        onDismissRequest = dismiss,
        properties = DialogProperties(usePlatformDefaultWidth = false, decorFitsSystemWindows = false),
    ) {
        SyncDialogSystemBars()
        Column(
            Modifier
                .fillMaxSize()
                .background(YY.c.bg)
                .windowInsetsPadding(WindowInsets.statusBars)
                .navigationBarsPadding(),
        ) {
            Box(Modifier.fillMaxWidth().height(52.dp)) {
                Box(
                    Modifier
                        .align(Alignment.CenterStart)
                        .padding(start = 2.dp)
                        .size(44.dp)
                        .clip(CircleShape)
                        .clickable(onClickLabel = t("返回"), onClick = dismiss),
                    contentAlignment = Alignment.Center,
                ) {
                    Icon(Icons.back, t("返回"), tint = YY.c.t1, modifier = Modifier.size(24.dp))
                }
                Text(
                    t("自定义阅读栏"),
                    fontSize = 17.sp,
                    fontWeight = FontWeight.SemiBold,
                    color = YY.c.t1,
                    maxLines = 1,
                    modifier = Modifier.align(Alignment.Center).padding(horizontal = 68.dp),
                )
                Text(
                    t("恢复默认"),
                    style = YY.font(11.5f, FontWeight.Medium),
                    color = YY.tint.accent.copy(alpha = if (isDefault) 0.28f else 1f),
                    modifier = Modifier
                        .align(Alignment.CenterEnd)
                        .padding(end = 6.dp)
                        .clip(RoundedCornerShape(8.dp))
                        .then(
                            if (!isDefault) {
                                Modifier.clickable { ReaderToolbarPrefs.write(ReaderToolbarPrefs.DEFAULT_CONFIG) }
                            } else {
                                Modifier
                            },
                        )
                        .padding(horizontal = 10.dp, vertical = 8.dp),
                )
            }
            Box(Modifier.weight(1f)) {
                ReaderToolbarSettingsPage(previewPaper = paper, inModal = true)
            }
        }
    }
}

/**
 * Two-section list customizer for the mobile reader toolbar:
 * - Sticky 1:1 warm-paper live preview pinned above the scrolling list
 * - Section 1: 显示在顶栏 (red − remove, vertical ≡ drag handle reorder, pinned locked 更多)
 * - Section 2: 底栏单手快捷位 (single-row native dropdown picker + conditional 左手侧/右手侧)
 * - Section 3: 收纳在「更多」中 (clean green + rows only, zero duplicate side buttons)
 */
@Composable
fun ReaderToolbarSettingsPage(
    previewPaper: YYPaper? = null,
    inModal: Boolean = false,
) {
    val view = LocalView.current
    val eink = EInk.on
    val config = rememberReaderToolbarConfig()
    val paper = previewPaper ?: if (eink) EInk.paper else if (YY.dark) YYPapers.Dark else YYPapers.Kami
    val available = remember(config) { ReaderToolbarPrefs.availableInMore(config) }
    val topFull = config.top.size >= ReaderToolbarPrefs.MAX_TOP
    var toastMsg by remember { mutableStateOf<String?>(null) }
    var toastNonce by remember { mutableStateOf(0) }
    var thumbMenuOpen by remember { mutableStateOf(false) }

    LaunchedEffect(toastNonce) {
        if (toastMsg != null) {
            delay(2000L)
            toastMsg = null
        }
    }

    fun commit(next: ReaderToolbarConfig, feedback: String? = null) {
        ReaderToolbarPrefs.write(next)
        view.performHapticFeedback(HapticFeedbackConstants.CLOCK_TICK)
        if (feedback != null) {
            toastMsg = feedback
            toastNonce++
        }
    }

    fun showHint(msg: String) {
        toastMsg = msg
        toastNonce++
    }

    val bottomPad = if (inModal) 28.dp else LocalTabBarHeight.current + 24.dp

    Box(Modifier.fillMaxSize().background(YY.c.bg)) {
        Column(
            modifier = Modifier
                .fillMaxSize()
                .widthIn(max = 520.dp)
                .align(Alignment.TopCenter),
        ) {
            // Sticky 1:1 live preview card — stays visible while scrolling and editing below.
            Box(
                Modifier
                    .fillMaxWidth()
                    .background(YY.c.bg)
                    .padding(horizontal = YY.s(14))
                    .padding(top = YY.s(6), bottom = YY.s(10)),
            ) {
                ReaderToolbarLivePreview(config = config, paper = paper, eink = eink)
            }
            Box(Modifier.fillMaxWidth().height(0.5.dp).background(YY.c.line))

            Column(
                modifier = Modifier
                    .weight(1f)
                    .fillMaxWidth()
                    .verticalScroll(rememberScrollState())
                    .padding(horizontal = YY.s(14))
                    .padding(top = YY.s(12), bottom = bottomPad),
                verticalArrangement = Arrangement.spacedBy(YY.s(14)),
            ) {
                // Section 1: Top bar items
                Column(verticalArrangement = Arrangement.spacedBy(YY.s(6))) {
                    ToolbarSectionHeader(
                        title = t("显示在顶栏（%lld/%lld）", config.top.size.toLong(), ReaderToolbarPrefs.MAX_TOP.toLong()),
                        hint = if (config.top.size > 1) t("拖右侧 ≡ 可调顺序") else t("最多放 3 个"),
                    )
                    TopBarEditableCard(
                        tools = config.top,
                        eink = eink,
                        onRemove = { tool -> commit(ReaderToolbarPrefs.removeFromTop(config, tool)) },
                        onMove = { from, to ->
                            val moved = ReaderToolbarPrefs.moveInTop(config, from, to)
                            if (moved != config) {
                                ReaderToolbarPrefs.write(moved)
                                view.performHapticFeedback(HapticFeedbackConstants.CLOCK_TICK)
                            }
                        },
                    )
                }

                // Section 2: Detached one-handed bottom thumb orb (single native dropdown row)
                Column(verticalArrangement = Arrangement.spacedBy(YY.s(6))) {
                    ToolbarSectionHeader(
                        title = t("底栏单手快捷位"),
                        hint = t("拇指直达 · 可选 1 个"),
                    )
                    Column(
                        Modifier
                            .fillMaxWidth()
                            .animateContentSize(YYMotion.layout())
                            .clip(RoundedCornerShape(YY.s(14)))
                            .background(YY.c.card)
                            .border(0.5.dp, if (YY.dark) Color.White.copy(alpha = 0.06f) else YY.c.line, RoundedCornerShape(YY.s(14))),
                    ) {
                        Row(
                            modifier = Modifier
                                .fillMaxWidth()
                                .heightIn(min = 50.dp)
                                .clickable(role = Role.DropdownList) { thumbMenuOpen = true }
                                .padding(horizontal = YY.s(12), vertical = YY.s(10)),
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(10.dp),
                        ) {
                            Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(1.dp)) {
                                Text(
                                    t("快捷按钮"),
                                    style = YY.font(12f, FontWeight.Medium),
                                    color = YY.c.t1,
                                )
                                Text(
                                    if (config.thumb == null) t("关闭时保持底栏原有宽度") else t("独立圆钮停靠底栏侧边，单手直达"),
                                    style = YY.font(10f),
                                    color = YY.c.t3,
                                    maxLines = 1,
                                    overflow = TextOverflow.Ellipsis,
                                )
                            }
                            // Anchor DropdownMenu directly on the trailing trigger so it opens on the right.
                            Box {
                                Row(
                                    modifier = Modifier.padding(vertical = 4.dp),
                                    verticalAlignment = Alignment.CenterVertically,
                                    horizontalArrangement = Arrangement.spacedBy(4.dp),
                                ) {
                                    Text(
                                        config.thumb?.title ?: t("关闭"),
                                        style = YY.font(12f, FontWeight.Medium),
                                        color = if (config.thumb != null && !eink) YY.tint.accent else YY.c.t2,
                                        maxLines = 1,
                                    )
                                    Icon(
                                        Icons.chevronUpDown,
                                        contentDescription = null,
                                        tint = if (config.thumb != null && !eink) YY.tint.accent.copy(alpha = 0.78f) else YY.c.t3,
                                        modifier = Modifier.size(12.dp),
                                    )
                                }
                                DropdownMenu(
                                    expanded = thumbMenuOpen,
                                    onDismissRequest = { thumbMenuOpen = false },
                                    containerColor = YY.c.card,
                                    shape = RoundedCornerShape(14.dp),
                                ) {
                                    DropdownMenuItem(
                                        leadingIcon = {
                                            Icon(
                                                Icons.minus,
                                                contentDescription = null,
                                                tint = if (config.thumb == null && !eink) YY.tint.accent else YY.c.t2,
                                                modifier = Modifier.size(16.dp),
                                            )
                                        },
                                        text = {
                                            Row(
                                                modifier = Modifier.widthIn(min = 172.dp),
                                                verticalAlignment = Alignment.CenterVertically,
                                                horizontalArrangement = Arrangement.spacedBy(10.dp),
                                            ) {
                                                Text(
                                                    t("关闭"),
                                                    style = YY.font(12f, if (config.thumb == null) FontWeight.SemiBold else FontWeight.Normal),
                                                    color = YY.c.t1,
                                                )
                                                Spacer(Modifier.weight(1f))
                                                Text(
                                                    t("保持底栏原宽"),
                                                    style = YY.font(10f),
                                                    color = YY.c.t3,
                                                )
                                            }
                                        },
                                        trailingIcon = if (config.thumb == null) {
                                            { Icon(Icons.check, null, tint = YY.tint.accent, modifier = Modifier.size(15.dp)) }
                                        } else null,
                                        onClick = {
                                            thumbMenuOpen = false
                                            commit(ReaderToolbarPrefs.setThumb(config, null))
                                        },
                                    )
                                    HorizontalDivider(color = YY.c.line, thickness = 0.5.dp)
                                    for (tool in ReaderTool.entries) {
                                        val selected = config.thumb == tool
                                        val inTop = tool in config.top
                                        DropdownMenuItem(
                                            leadingIcon = {
                                                Icon(
                                                    tool.icon,
                                                    contentDescription = null,
                                                    tint = if (selected && !eink) YY.tint.accent else YY.c.t2,
                                                    modifier = Modifier.size(16.dp),
                                                )
                                            },
                                            text = {
                                                Row(
                                                    modifier = Modifier.widthIn(min = 148.dp),
                                                    verticalAlignment = Alignment.CenterVertically,
                                                    horizontalArrangement = Arrangement.spacedBy(10.dp),
                                                ) {
                                                    Text(
                                                        tool.title,
                                                        style = YY.font(12f, if (selected) FontWeight.SemiBold else FontWeight.Normal),
                                                        color = if (selected && !eink) YY.tint.accent else YY.c.t1,
                                                    )
                                                    if (inTop) {
                                                        Spacer(Modifier.weight(1f))
                                                        Text(
                                                            t("从顶栏移来"),
                                                            style = YY.font(10f),
                                                            color = YY.c.t3,
                                                        )
                                                    }
                                                }
                                            },
                                            trailingIcon = if (selected) {
                                                { Icon(Icons.check, null, tint = YY.tint.accent, modifier = Modifier.size(15.dp)) }
                                            } else null,
                                            onClick = {
                                                thumbMenuOpen = false
                                                val feedback = if (inTop) t("已将「%@」移至底栏快捷位", tool.title) else null
                                                commit(ReaderToolbarPrefs.setThumb(config, tool), feedback = feedback)
                                            },
                                        )
                                    }
                                }
                            }
                        }
                        if (config.thumb != null) {
                            Box(
                                Modifier
                                    .fillMaxWidth()
                                    .padding(horizontal = YY.s(12))
                                    .height(0.5.dp)
                                    .background(YY.c.line),
                            )
                            Row(
                                modifier = Modifier
                                    .fillMaxWidth()
                                    .heightIn(min = 46.dp)
                                    .padding(horizontal = YY.s(12), vertical = YY.s(8)),
                                verticalAlignment = Alignment.CenterVertically,
                                horizontalArrangement = Arrangement.SpaceBetween,
                            ) {
                                Text(
                                    t("停靠侧"),
                                    style = YY.font(12f, FontWeight.Medium),
                                    color = YY.c.t1,
                                )
                                YYSegments(
                                    items = listOf(
                                        ThumbSide.Left to ThumbSide.Left.title,
                                        ThumbSide.Right to ThumbSide.Right.title,
                                    ),
                                    selection = config.thumbSide,
                                    onSelect = { side -> commit(ReaderToolbarPrefs.setThumbSide(config, side)) },
                                    small = true,
                                )
                            }
                        }
                    }
                }

                // Section 3: Tools tucked inside 「更多」 (clean green + rows only)
                Column(verticalArrangement = Arrangement.spacedBy(YY.s(6))) {
                    ToolbarSectionHeader(
                        title = t("收纳在「更多」中"),
                        hint = if (topFull) t("顶栏已满，可先点上方 − 收起") else t("点 + 添加到顶栏"),
                    )
                    Column(
                        Modifier
                            .fillMaxWidth()
                            .animateContentSize(YYMotion.layout())
                            .clip(RoundedCornerShape(YY.s(14)))
                            .background(YY.c.card)
                            .border(0.5.dp, if (YY.dark) Color.White.copy(alpha = 0.06f) else YY.c.line, RoundedCornerShape(YY.s(14))),
                    ) {
                        if (available.isEmpty()) {
                            Text(
                                t("全部工具都已放到阅读栏上"),
                                style = YY.font(11.5f),
                                color = YY.c.t3,
                                modifier = Modifier.padding(horizontal = YY.s(14), vertical = YY.s(16)),
                            )
                        } else {
                            available.forEachIndexed { index, tool ->
                                if (index > 0) {
                                    Box(
                                        Modifier
                                            .fillMaxWidth()
                                            .padding(start = 52.dp, end = YY.s(12))
                                            .height(0.5.dp)
                                            .background(YY.c.line),
                                    )
                                }
                                Row(
                                    modifier = Modifier
                                        .fillMaxWidth()
                                        .heightIn(min = 52.dp)
                                        .clickable(
                                            role = Role.Button,
                                            onClickLabel = t("添加到顶栏"),
                                        ) {
                                            if (topFull) {
                                                showHint(t("顶栏最多放 3 个按钮，可先点上方 − 收起"))
                                            } else {
                                                commit(ReaderToolbarPrefs.addToTop(config, tool))
                                            }
                                        }
                                        .padding(horizontal = YY.s(12), vertical = YY.s(9)),
                                    verticalAlignment = Alignment.CenterVertically,
                                    horizontalArrangement = Arrangement.spacedBy(10.dp),
                                ) {
                                    Box(
                                        modifier = Modifier
                                            .size(22.dp)
                                            .alpha(if (topFull) 0.32f else 1f)
                                            .clip(CircleShape)
                                            .background(if (eink) YY.c.bg else YY.c.ok)
                                            .then(if (eink) Modifier.border(1.dp, YY.c.t1, CircleShape) else Modifier),
                                        contentAlignment = Alignment.Center,
                                    ) {
                                        Icon(
                                            Icons.add,
                                            contentDescription = t("添加到顶栏"),
                                            tint = if (eink) YY.c.t1 else Color.White,
                                            modifier = Modifier.size(13.dp),
                                        )
                                    }
                                    ToolIconBadge(icon = tool.icon, eink = eink)
                                    Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(1.dp)) {
                                        Text(
                                            tool.title,
                                            style = YY.font(12f, FontWeight.Medium),
                                            color = YY.c.t1,
                                            maxLines = 1,
                                            overflow = TextOverflow.Ellipsis,
                                        )
                                        Text(
                                            tool.subtitle,
                                            style = YY.font(10f),
                                            color = YY.c.t3,
                                            maxLines = 1,
                                            overflow = TextOverflow.Ellipsis,
                                        )
                                    }
                                }
                            }
                        }
                    }
                    YYNote(t("移除「搜索」或「书签」后，它们会自动出现在「更多」最顶部，随时可用。"))
                }
            }
        }

        // Subtle floating pill toast feedback
        AnimatedVisibility(
            visible = toastMsg != null,
            modifier = Modifier
                .align(Alignment.BottomCenter)
                .padding(bottom = if (inModal) 20.dp else LocalTabBarHeight.current + 12.dp)
                .padding(horizontal = 20.dp),
            enter = fadeIn(YYMotion.quick()) + slideInVertically(YYMotion.quick()) { it / 2 },
            exit = fadeOut(YYMotion.quick()) + slideOutVertically(YYMotion.quick()) { it / 2 },
        ) {
            toastMsg?.let { msg ->
                Text(
                    msg,
                    style = YY.font(11f, FontWeight.Medium),
                    color = Color(0xFFF7F4EE),
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                    modifier = Modifier
                        .shadow(10.dp, CircleShape)
                        .clip(CircleShape)
                        .background(Color(0xEB1C1B19))
                        .padding(horizontal = 16.dp, vertical = 8.dp),
                )
            }
        }
    }
}

@Composable
private fun ToolbarSectionHeader(title: String, hint: String) {
    Row(
        modifier = Modifier.fillMaxWidth().padding(horizontal = YY.s(4)),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.SpaceBetween,
    ) {
        Text(
            title,
            style = YY.font(10.5f, FontWeight.Medium),
            color = YY.c.t2,
            maxLines = 1,
            overflow = TextOverflow.Ellipsis,
        )
        Text(
            hint,
            style = YY.font(10f),
            color = YY.c.t3,
            maxLines = 1,
            overflow = TextOverflow.Ellipsis,
        )
    }
}

@Composable
private fun ToolIconBadge(icon: ImageVector, eink: Boolean, muted: Boolean = false) {
    Box(
        modifier = Modifier
            .size(30.dp)
            .clip(RoundedCornerShape(8.dp))
            .background(if (eink) YY.c.bg else YY.c.inset)
            .then(if (eink) Modifier.border(0.75.dp, YY.c.line, RoundedCornerShape(8.dp)) else Modifier),
        contentAlignment = Alignment.Center,
    ) {
        Icon(
            icon,
            contentDescription = null,
            tint = if (muted) YY.c.t3 else YY.c.t1,
            modifier = Modifier.size(16.dp),
        )
    }
}

/**
 * Section 1 card: active top-bar tools with red `−` remove buttons, smooth vertical drag-to-reorder
 * on the trailing `≡` handle, TalkBack move actions, and the pinned locked `更多` row underneath.
 */
@Composable
private fun TopBarEditableCard(
    tools: List<ReaderTool>,
    eink: Boolean,
    onRemove: (ReaderTool) -> Unit,
    onMove: (Int, Int) -> Unit,
) {
    var draggingTool by remember { mutableStateOf<ReaderTool?>(null) }
    var dragOffsetY by remember { mutableFloatStateOf(0f) }
    var rowHeightPx by remember { mutableFloatStateOf(144f) }
    val latestTools by rememberUpdatedState(tools)
    val latestOnMove by rememberUpdatedState(onMove)

    Column(
        Modifier
            .fillMaxWidth()
            .animateContentSize(YYMotion.layout())
            .clip(RoundedCornerShape(YY.s(14)))
            .background(YY.c.card)
            .border(0.5.dp, if (YY.dark) Color.White.copy(alpha = 0.06f) else YY.c.line, RoundedCornerShape(YY.s(14))),
    ) {
        tools.forEachIndexed { index, tool ->
            key(tool.id) {
                val isDragging = draggingTool == tool
                if (index > 0) {
                    Box(
                        Modifier
                            .fillMaxWidth()
                            .padding(start = 52.dp, end = YY.s(12))
                            .height(0.5.dp)
                            .background(YY.c.line),
                    )
                }
                Row(
                    modifier = Modifier
                        .fillMaxWidth()
                        .zIndex(if (isDragging) 2f else 0f)
                        .graphicsLayer {
                            translationY = if (isDragging) dragOffsetY else 0f
                            val scale = if (isDragging && !eink) 1.015f else 1f
                            scaleX = scale
                            scaleY = scale
                            shadowElevation = if (isDragging && !eink) 12f else 0f
                        }
                        .background(if (isDragging) YY.c.card else Color.Transparent)
                        .onSizeChanged { if (it.height > 0) rowHeightPx = it.height.toFloat() }
                        .heightIn(min = 52.dp)
                        .semantics {
                            val actions = mutableListOf<CustomAccessibilityAction>()
                            if (index > 0) {
                                actions += CustomAccessibilityAction(t("上移")) {
                                    onMove(index, index - 1)
                                    true
                                }
                            }
                            if (index < tools.lastIndex) {
                                actions += CustomAccessibilityAction(t("下移")) {
                                    onMove(index, index + 1)
                                    true
                                }
                            }
                            actions += CustomAccessibilityAction(t("从顶栏移除")) {
                                onRemove(tool)
                                true
                            }
                            customActions = actions
                        }
                        .padding(start = YY.s(8), end = YY.s(6), top = YY.s(4), bottom = YY.s(4)),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                ) {
                    // Red circular − remove button with comfortable 36dp hit target
                    Box(
                        modifier = Modifier
                            .size(34.dp)
                            .clip(CircleShape)
                            .clickable(role = Role.Button, onClickLabel = t("从顶栏移除")) { onRemove(tool) },
                        contentAlignment = Alignment.Center,
                    ) {
                        Box(
                            modifier = Modifier
                                .size(22.dp)
                                .clip(CircleShape)
                                .background(if (eink) YY.c.bg else YY.c.danger)
                                .then(if (eink) Modifier.border(1.dp, YY.c.t1, CircleShape) else Modifier),
                            contentAlignment = Alignment.Center,
                        ) {
                            Icon(
                                Icons.minus,
                                contentDescription = t("从顶栏移除"),
                                tint = if (eink) YY.c.t1 else Color.White,
                                modifier = Modifier.size(13.dp),
                            )
                        }
                    }

                    ToolIconBadge(icon = tool.icon, eink = eink)

                    Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(1.dp)) {
                        Text(
                            tool.title,
                            style = YY.font(12f, FontWeight.Medium),
                            color = YY.c.t1,
                            maxLines = 1,
                            overflow = TextOverflow.Ellipsis,
                        )
                        Text(
                            tool.subtitle,
                            style = YY.font(10f),
                            color = YY.c.t3,
                            maxLines = 1,
                            overflow = TextOverflow.Ellipsis,
                        )
                    }

                    if (tools.size > 1) {
                        Box(
                            modifier = Modifier
                                .size(38.dp)
                                .clip(RoundedCornerShape(8.dp))
                                .pointerInput(tool.id) {
                                    detectDragGestures(
                                        onDragStart = {
                                            draggingTool = tool
                                            dragOffsetY = 0f
                                        },
                                        onDrag = { change, dragAmount ->
                                            change.consume()
                                            dragOffsetY += dragAmount.y
                                            val curTools = latestTools
                                            val currentIdx = curTools.indexOf(tool)
                                            if (currentIdx >= 0) {
                                                val threshold = rowHeightPx * 0.55f
                                                if (dragOffsetY > threshold && currentIdx < curTools.lastIndex) {
                                                    latestOnMove(currentIdx, currentIdx + 1)
                                                    dragOffsetY -= rowHeightPx
                                                } else if (dragOffsetY < -threshold && currentIdx > 0) {
                                                    latestOnMove(currentIdx, currentIdx - 1)
                                                    dragOffsetY += rowHeightPx
                                                }
                                            }
                                        },
                                        onDragEnd = {
                                            draggingTool = null
                                            dragOffsetY = 0f
                                        },
                                        onDragCancel = {
                                            draggingTool = null
                                            dragOffsetY = 0f
                                        },
                                    )
                                },
                            contentAlignment = Alignment.Center,
                        ) {
                            Icon(
                                Icons.dragHandle,
                                contentDescription = t("拖动调整顺序"),
                                tint = if (isDragging) YY.c.t1 else YY.c.t3,
                                modifier = Modifier.size(17.dp),
                            )
                        }
                    } else {
                        Spacer(Modifier.width(6.dp))
                    }
                }
            }
        }

        // Divider before pinned locked 更多 row
        if (tools.isNotEmpty()) {
            Box(
                Modifier
                    .fillMaxWidth()
                    .padding(start = 52.dp, end = YY.s(12))
                    .height(0.5.dp)
                    .background(YY.c.line),
            )
        }

        // Always-pinned locked 「更多」 row
        Row(
            modifier = Modifier
                .fillMaxWidth()
                .heightIn(min = 50.dp)
                .alpha(0.68f)
                .padding(start = YY.s(8), end = YY.s(12), top = YY.s(6), bottom = YY.s(6)),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(8.dp),
        ) {
            Box(Modifier.size(34.dp), contentAlignment = Alignment.Center) {
                Box(
                    modifier = Modifier
                        .size(22.dp)
                        .clip(CircleShape)
                        .background(YY.c.inset),
                    contentAlignment = Alignment.Center,
                ) {
                    Icon(
                        Icons.lock,
                        contentDescription = null,
                        tint = YY.c.t3,
                        modifier = Modifier.size(12.dp),
                    )
                }
            }
            ToolIconBadge(icon = Icons.more, eink = eink, muted = true)
            Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(1.dp)) {
                Text(
                    t("更多"),
                    style = YY.font(12f, FontWeight.Medium),
                    color = YY.c.t1,
                    maxLines = 1,
                )
                Text(
                    t("始终固定在顶栏最右侧"),
                    style = YY.font(10f),
                    color = YY.c.t3,
                    maxLines = 1,
                )
            }
        }
    }
}

/**
 * 1:1 warm-paper mini reading preview showing live TopBar + sample prose + Bottom Capsule (+ optional Thumb Orb).
 */
@Composable
private fun ReaderToolbarLivePreview(
    config: ReaderToolbarConfig,
    paper: YYPaper,
    eink: Boolean,
) {
    val cardShape = RoundedCornerShape(18.dp)
    val glassBg = if (eink) paper.bg else paper.glass.copy(alpha = 0.94f)
    val glassBorder = if (eink) paper.ink else if (paper.isDark) Color.White.copy(alpha = 0.10f) else paper.line
    val accent = if (eink) paper.ink else YY.tint.accent

    Column(
        modifier = Modifier
            .fillMaxWidth()
            .clip(cardShape)
            .background(paper.bg)
            .border(if (eink) 1.dp else 0.5.dp, if (eink) paper.ink else YY.c.line, cardShape)
            .padding(horizontal = 10.dp, vertical = 10.dp),
        verticalArrangement = Arrangement.spacedBy(9.dp),
    ) {
        // Mini Top Bar
        Row(
            modifier = Modifier.fillMaxWidth(),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(6.dp),
        ) {
            Box(
                modifier = Modifier
                    .size(30.dp)
                    .clip(CircleShape)
                    .background(glassBg)
                    .border(if (eink) 1.dp else 0.5.dp, glassBorder, CircleShape),
                contentAlignment = Alignment.Center,
            ) {
                Icon(Icons.back, null, tint = paper.ink, modifier = Modifier.size(14.dp))
            }
            Column(
                modifier = Modifier
                    .weight(1f)
                    .height(30.dp)
                    .clip(CircleShape)
                    .background(glassBg)
                    .border(if (eink) 1.dp else 0.5.dp, glassBorder, CircleShape)
                    .padding(horizontal = 10.dp),
                horizontalAlignment = Alignment.CenterHorizontally,
                verticalArrangement = Arrangement.Center,
            ) {
                Text(
                    t("故乡"),
                    fontSize = 10.sp,
                    fontWeight = FontWeight.SemiBold,
                    color = paper.ink,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                )
            }
            Row(
                modifier = Modifier
                    .height(30.dp)
                    .animateContentSize(YYMotion.quick())
                    .clip(CircleShape)
                    .background(glassBg)
                    .border(if (eink) 1.dp else 0.5.dp, glassBorder, CircleShape)
                    .padding(horizontal = 4.dp),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(1.dp),
            ) {
                config.top.forEach { tool ->
                    Box(Modifier.size(24.dp), contentAlignment = Alignment.Center) {
                        Icon(
                            tool.icon,
                            contentDescription = null,
                            tint = if (tool == ReaderTool.Companion) accent else paper.ink,
                            modifier = Modifier.size(13.dp),
                        )
                    }
                }
                Box(
                    modifier = Modifier
                        .size(24.dp)
                        .clip(CircleShape)
                        .background(paper.ink.copy(alpha = 0.08f)),
                    contentAlignment = Alignment.Center,
                ) {
                    Icon(Icons.more, null, tint = paper.ink, modifier = Modifier.size(13.dp))
                }
            }
        }

        // Subtle 2-line sample prose
        Text(
            t("我冒了严寒，回到相隔二千余里，别了二十余年的故乡去。"),
            fontFamily = YY.serif,
            fontSize = 10.5.sp,
            lineHeight = 16.sp,
            color = paper.ink.copy(alpha = 0.42f),
            maxLines = 2,
            overflow = TextOverflow.Ellipsis,
            modifier = Modifier.padding(horizontal = 6.dp),
        )

        // Mini Bottom Capsule + Optional Detached Thumb Orb
        Row(
            modifier = Modifier
                .fillMaxWidth()
                .animateContentSize(YYMotion.quick()),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(7.dp),
        ) {
            val thumbTool = config.thumb
            if (thumbTool != null && config.thumbSide == ThumbSide.Left) {
                PreviewThumbOrb(tool = thumbTool, paper = paper, glassBg = glassBg, glassBorder = glassBorder, accent = accent, eink = eink)
            }
            Row(
                modifier = Modifier
                    .weight(1f)
                    .height(40.dp)
                    .clip(CircleShape)
                    .background(glassBg)
                    .border(if (eink) 1.dp else 0.5.dp, glassBorder, CircleShape)
                    .padding(horizontal = 8.dp),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(5.dp),
            ) {
                Icon(Icons.list, null, tint = paper.ink, modifier = Modifier.size(13.dp))
                Row(
                    modifier = Modifier
                        .weight(1f)
                        .height(26.dp)
                        .clip(RoundedCornerShape(10.dp))
                        .background(paper.ink.copy(alpha = if (paper.isDark) 0.09f else 0.055f))
                        .padding(horizontal = 7.dp),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(4.dp),
                ) {
                    Icon(Icons.headphones, null, tint = paper.ink2, modifier = Modifier.size(10.dp))
                    Text(
                        "12%",
                        fontSize = 9.5.sp,
                        fontWeight = FontWeight.Medium,
                        color = paper.ink2,
                        style = YY.tnum,
                        maxLines = 1,
                    )
                }
                Icon(Icons.chevronLeft, null, tint = paper.ink, modifier = Modifier.size(12.dp))
                Box(
                    modifier = Modifier
                        .size(26.dp)
                        .clip(CircleShape)
                        .background(LocalTint.current.play(paper)),
                    contentAlignment = Alignment.Center,
                ) {
                    Icon(Icons.play, null, tint = paper.onMain, modifier = Modifier.size(12.dp))
                }
                Icon(Icons.chevronRight, null, tint = paper.ink, modifier = Modifier.size(12.dp))
                Text("Aa", fontSize = 10.5.sp, fontWeight = FontWeight.SemiBold, color = paper.ink)
            }
            if (thumbTool != null && config.thumbSide == ThumbSide.Right) {
                PreviewThumbOrb(tool = thumbTool, paper = paper, glassBg = glassBg, glassBorder = glassBorder, accent = accent, eink = eink)
            }
        }
    }
}

@Composable
private fun PreviewThumbOrb(
    tool: ReaderTool,
    paper: YYPaper,
    glassBg: Color,
    glassBorder: Color,
    accent: Color,
    eink: Boolean,
) {
    Column(
        modifier = Modifier
            .size(40.dp)
            .clip(CircleShape)
            .background(glassBg)
            .border(if (eink) 1.dp else 0.75.dp, if (eink) paper.ink else accent.copy(alpha = 0.35f), CircleShape),
        horizontalAlignment = Alignment.CenterHorizontally,
        verticalArrangement = Arrangement.Center,
    ) {
        Icon(tool.icon, contentDescription = null, tint = accent, modifier = Modifier.size(14.dp))
        Text(
            tool.shortTitle,
            fontSize = 8.sp,
            fontWeight = FontWeight.Medium,
            color = paper.ink,
            maxLines = 1,
        )
    }
}
