package app.yuyue.caption

import android.annotation.SuppressLint
import android.graphics.Color as AndroidColor
import android.net.Uri
import android.webkit.WebView
import android.webkit.WebViewClient
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.PickVisualMediaRequest
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.Icon
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.Switch
import androidx.compose.material3.SwitchDefaults
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.rememberModalBottomSheetState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.key
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.viewinterop.AndroidView
import app.yuyue.LocalTabBarHeight
import app.yuyue.design.Icons
import app.yuyue.design.TabIcons
import app.yuyue.design.YY
import app.yuyue.design.YYGroup
import app.yuyue.design.YYRow
import app.yuyue.design.YYSegments
import app.yuyue.design.YYSheetDragHandle
import app.yuyue.design.YYSheetHeader
import app.yuyue.design.YYSlider
import app.yuyue.library.Library
import app.yuyue.me.DetailRow
import app.yuyue.me.DetailSwitch
import app.yuyue.me.FontTiles
import app.yuyue.reader.FontShelf
import app.yuyue.reader.PaperImageLayer
import app.yuyue.reader.PaperImageProcessor
import app.yuyue.reader.Papers
import app.yuyue.t
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import uniffi.yuyue_core.CaptionSubMode
import uniffi.yuyue_core.CaptionTriggerMode
import uniffi.yuyue_core.CaptionWeightMode
import uniffi.yuyue_core.PaperImageMode
import kotlin.math.roundToInt

private val CustomCaptionBgSwatches = listOf(
    "夜墨" to "#181B24",
    "深黛" to "#243242",
    "松青" to "#1D3127",
    "暮紫" to "#2C2338",
    "陶褐" to "#3A2B24",
    "暖笺" to "#F6EFE2",
    "月白" to "#EEF2F7",
    "竹素" to "#E7EFE8",
)

private fun parseCaptionComposeColor(hex: String, fallback: Color = Color(0xFF243242)): Color {
    val (r, g, b) = CaptionManager.parseHexRgb(hex) ?: return fallback
    return Color(r / 255f, g / 255f, b / 255f, 1f)
}

private val LiteraryAccents = listOf(
    "默认" to "",
    "烟青" to "#3D566E",
    "松翠" to "#31C27C",
    "天青" to "#5B9BD5",
    "琥珀" to "#D99B43",
    "梅红" to "#C76B7E",
    "素银" to "#8FA9C2",
)

private enum class CaptionSettingsTab {
    Appearance,
    Text,
    Behavior,
}

/** Compact entry row inside 设置 → 工具. */
@Composable
fun CaptionSettingsRow(
    library: Library,
    tick: Int,
    onOpen: () -> Unit,
) {
    val _t = tick
    val _lib = library
    val context = LocalContext.current
    val s = CaptionManager.settings
    val info = CaptionManager.styleInfo(s.style)
    val isIsland = CaptionManager.presentationMode == CaptionPresentationMode.ISLAND
    val statusLabel = if (s.enabled) {
        if (isIsland) t("灵动岛") else t(info.name)
    } else null

    YYRow(
        title = t("悬浮书词"),
        icon = Icons.quote,
        value = statusLabel,
        chevron = true,
        trailing = {
            Switch(
                checked = s.enabled,
                onCheckedChange = { on -> CaptionManager.setEnabledFromUI(context, on) },
                colors = SwitchDefaults.colors(
                    checkedTrackColor = YY.tint.fill,
                    checkedThumbColor = YY.c.card,
                    uncheckedTrackColor = YY.c.inset,
                    uncheckedBorderColor = YY.c.line,
                ),
            )
        },
    ) { onOpen() }
}

/**
 * Full pushed destination inside `我的 → 工具 → 悬浮书词` (matching iOS `PhoneCaptionSettingsPage`):
 * pinned live preview at top, 4-tab segmented switcher, white grouped cards, native switches,
 * porcelain segments, font tiles, and circular swatch dots — zero solid-fill capsules.
 */
@Composable
fun CaptionSettingsPage(library: Library) {
    CaptionSettingsBody(
        library = library,
        pinnedPreview = true,
    )
}

/** Compatibility modal wrapper when invoked as a sheet. */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun CaptionSettingsSheet(
    library: Library,
    dismiss: () -> Unit,
) {
    ModalBottomSheet(
        onDismissRequest = dismiss,
        sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true),
        containerColor = YY.c.bg,
        dragHandle = { YYSheetDragHandle(bottom = 2.dp) },
    ) {
        Column(Modifier.fillMaxWidth()) {
            Box(Modifier.padding(horizontal = 16.dp)) {
                YYSheetHeader(t("悬浮书词"), t("17 款样式 · 跨端同步"), dismiss)
            }
            CaptionSettingsBody(
                library = library,
                pinnedPreview = false,
            )
        }
    }
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun CaptionSettingsBody(
    library: Library,
    pinnedPreview: Boolean,
) {
    val _lib = library
    val context = LocalContext.current
    val s = CaptionManager.settings
    val rev = CaptionManager.revision
    val _catRev = CaptionManager.catalogRevision
    val backdrop = CaptionManager.backdrop
    val backdropOpacity = CaptionManager.backdropOpacity
    val showCover = CaptionManager.showCover
    val presMode = CaptionManager.presentationMode
    val isIsland = presMode == CaptionPresentationMode.ISLAND
    val islCompact = CaptionManager.islandCompact
    val info = CaptionManager.styleInfo(s.style)
    val accent = YY.tint.accent

    val initialLight = !YY.dark
    var lightPreview by remember { mutableStateOf(initialLight) }
    var demoPlaying by remember { mutableStateOf(true) }
    var activeTab by rememberSaveable { mutableStateOf(CaptionSettingsTab.Appearance) }
    var pickerExpanded by remember { mutableStateOf(false) }
    var pickerQuery by remember { mutableStateOf("") }
    var pickerFilter by remember { mutableStateOf<CaptionBookFilter>(CaptionBookFilter.All) }
    var pickImageMenu by remember { mutableStateOf(false) }
    var loadingImage by remember { mutableStateOf(false) }
    var imageError by remember { mutableStateOf<String?>(null) }
    var customHexDialogOpen by remember { mutableStateOf(false) }
    val scope = rememberCoroutineScope()

    fun handlePickedImageUri(uri: Uri?) {
        if (uri == null) return
        imageError = null
        loadingImage = true
        scope.launch {
            val result = withContext(Dispatchers.IO) {
                runCatching {
                    val prepared = PaperImageProcessor.prepare(context, uri)
                        ?: error(t("无法读取图片"))
                    Papers.importImage(prepared.data) ?: error(t("导入图片失败"))
                }
            }
            loadingImage = false
            result.onSuccess { file ->
                CaptionManager.setBgImage(file, CaptionManager.bgImageMode, CaptionManager.bgImageOpacity)
            }.onFailure { err ->
                imageError = err.message ?: t("导入图片失败")
            }
        }
    }

    val photoPicker = rememberLauncherForActivityResult(ActivityResultContracts.PickVisualMedia()) { uri ->
        handlePickedImageUri(uri)
    }
    val filePicker = rememberLauncherForActivityResult(ActivityResultContracts.OpenDocument()) { uri ->
        handlePickedImageUri(uri)
    }

    LaunchedEffect(Unit) {
        if (CaptionManager.catalogBooks.isEmpty()) {
            CaptionManager.refreshCatalog()
        }
    }

    val bottomClearance = if (pinnedPreview) LocalTabBarHeight.current + 28.dp else 32.dp
    val customHex = CaptionManager.customBgColorHex
    val bgImageFile = CaptionManager.bgImage
    val bgImageMode = CaptionManager.bgImageMode
    val bgImageOpacity = CaptionManager.bgImageOpacity
    val bgTextTheme = CaptionManager.bgTextTheme

    @Composable
    fun PreviewCard(modifier: Modifier = Modifier) {
        val cardBorder = if (YY.dark) Color.White.copy(alpha = 0.06f) else YY.c.line
        Column(
            modifier = modifier
                .fillMaxWidth()
                .clip(RoundedCornerShape(13.dp))
                .background(YY.c.card)
                .border(0.5.dp, cardBorder, RoundedCornerShape(13.dp)),
        ) {
            val previewHeight = if (info.isVertical) 204.dp else 138.dp
            Box(
                modifier = Modifier
                    .fillMaxWidth()
                    .height(previewHeight)
                    .background(
                        Brush.linearGradient(
                            if (lightPreview) listOf(Color(0xFFE9EEF4), Color(0xFFF3F5F8))
                            else listOf(Color(0xFF13161D), Color(0xFF1A1F29)),
                        ),
                    )
                    .padding(10.dp),
                contentAlignment = Alignment.Center,
            ) {
                val alpha = backdropOpacity.toFloat().coerceIn(0.45f, 0.96f)
                val backdropDark = backdrop.isDarkSurface(
                    systemDark = !lightPreview,
                    customHex = customHex,
                    textTheme = bgTextTheme,
                )
                val innerBg = when (backdrop) {
                    CaptionBackdropPreset.OBSIDIAN -> Color(0xFF12141A).copy(alpha = alpha)
                    CaptionBackdropPreset.PAPER -> Color(0xFFF8F3E9).copy(alpha = alpha)
                    CaptionBackdropPreset.PINE -> Color(0xFF15231D).copy(alpha = alpha)
                    CaptionBackdropPreset.INDIGO -> Color(0xFF161F2F).copy(alpha = alpha)
                    CaptionBackdropPreset.CUSTOM -> parseCaptionComposeColor(customHex).copy(alpha = alpha)
                    CaptionBackdropPreset.FROST -> (if (backdropDark) Color(0xFF1A1C23) else Color(0xFFF6F6F9)).copy(alpha = alpha)
                }
                val innerBorder = when (backdrop) {
                    CaptionBackdropPreset.PAPER -> Color(0x287C5A38)
                    CaptionBackdropPreset.PINE -> Color(0x28D6ECE0)
                    CaptionBackdropPreset.INDIGO -> Color(0x28BAD8FF)
                    CaptionBackdropPreset.OBSIDIAN -> Color(0x1EFFFFFF)
                    CaptionBackdropPreset.CUSTOM -> if (backdropDark) Color(0x26FFFFFF) else Color(0x2018181B)
                    CaptionBackdropPreset.FROST -> if (backdropDark) Color(0x1EFFFFFF) else Color(0x1818181B)
                }
                val innerShape = RoundedCornerShape(14.dp)
                Box(
                    modifier = Modifier
                        .then(if (info.isVertical) Modifier.width(152.dp) else Modifier.fillMaxWidth())
                        .fillMaxSize()
                        .clip(innerShape)
                        .background(innerBg)
                        .border(0.8.dp, innerBorder, innerShape),
                ) {
                    if (bgImageFile != null) {
                        PaperImageLayer(
                            file = bgImageFile,
                            mode = bgImageMode,
                            opacity = bgImageOpacity,
                            modifier = Modifier.fillMaxSize(),
                            maxPixel = 720,
                        )
                        Box(
                            Modifier
                                .fillMaxSize()
                                .background(if (backdropDark) Color(0x420C0E12) else Color(0x42FCFAF6)),
                        )
                    }
                    Box(Modifier.fillMaxSize().padding(horizontal = 10.dp, vertical = 6.dp)) {
                        key(info.isVertical) {
                            CaptionPreviewWebView(
                                json = remember(rev, lightPreview, backdrop, customHex, bgTextTheme, demoPlaying) {
                                    CaptionManager.buildBridgeJson(
                                        lightBg = !backdropDark,
                                        lit = false,
                                        previewMode = true,
                                        compact = true,
                                        overridePlaying = demoPlaying,
                                    )
                                },
                                demoPlaying = demoPlaying,
                                modifier = Modifier.fillMaxSize(),
                            )
                        }
                    }
                }
            }

            Box(Modifier.fillMaxWidth().height(0.5.dp).background(YY.c.line))

            Row(
                modifier = Modifier
                    .fillMaxWidth()
                    .background(YY.c.card)
                    .padding(horizontal = 10.dp, vertical = 7.dp),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(8.dp),
            ) {
                Box(
                    modifier = Modifier
                        .size(26.dp)
                        .clip(CircleShape)
                        .background(YY.c.inset)
                        .clickable { demoPlaying = !demoPlaying },
                    contentAlignment = Alignment.Center,
                ) {
                    Icon(
                        if (demoPlaying) Icons.pauseOutline else Icons.playOutline,
                        contentDescription = if (demoPlaying) t("暂停样张") else t("播放样张"),
                        tint = YY.c.t1,
                        modifier = Modifier.size(12.dp),
                    )
                }

                if (!isIsland) {
                    Text(
                        t("恢复默认"),
                        style = YY.font(11f, FontWeight.Medium),
                        color = YY.c.t2,
                        modifier = Modifier
                            .clip(RoundedCornerShape(6.dp))
                            .clickable { CaptionManager.resetCurrentStyleDefaults() }
                            .padding(horizontal = 6.dp, vertical = 4.dp),
                    )
                }

                Spacer(Modifier.weight(1f))

                QuietPillButton(
                    label = if (lightPreview) t("日间桌面") else t("夜间桌面"),
                ) { lightPreview = !lightPreview }
            }
        }
    }

    Column(Modifier.fillMaxSize().background(YY.c.bg)) {
        if (pinnedPreview) {
            PreviewCard(
                modifier = Modifier
                    .background(YY.c.bg)
                    .padding(horizontal = 16.dp, vertical = 8.dp),
            )
        }

        Column(
            modifier = Modifier
                .weight(1f)
                .verticalScroll(rememberScrollState())
                .padding(horizontal = 16.dp)
                .padding(top = if (pinnedPreview) 4.dp else 8.dp, bottom = bottomClearance),
            verticalArrangement = Arrangement.spacedBy(12.dp),
        ) {
            if (!pinnedPreview) {
                PreviewCard()
            }

            // Companion active book + overlay window control card
            YYGroup {
                row {
                    Column(
                        modifier = Modifier
                            .fillMaxWidth()
                            .padding(vertical = 10.dp),
                        verticalArrangement = Arrangement.spacedBy(10.dp),
                    ) {
                        Row(
                            modifier = Modifier.fillMaxWidth(),
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(10.dp),
                        ) {
                            Box(
                                modifier = Modifier
                                    .size(28.dp)
                                    .clip(RoundedCornerShape(8.dp))
                                    .background(accent.copy(alpha = 0.12f)),
                                contentAlignment = Alignment.Center,
                            ) {
                                Icon(
                                    if (CaptionManager.isSessionActive) TabIcons.shelfOn else TabIcons.shelf,
                                    contentDescription = null,
                                    tint = accent,
                                    modifier = Modifier.size(15.dp),
                                )
                            }
                            Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(1.5.dp)) {
                                Text(
                                    if (CaptionManager.isSessionActive) CaptionManager.line.bookTitle else t("暂未朗读"),
                                    style = YY.font(12f, FontWeight.SemiBold),
                                    color = YY.c.t1,
                                    maxLines = 1,
                                    overflow = TextOverflow.Ellipsis,
                                )
                                Text(
                                    when {
                                        CaptionManager.isSessionActive && CaptionManager.isPlaying -> t("正在后台伴听")
                                        CaptionManager.isSessionActive -> t("已暂停伴听")
                                        else -> t("从书单挑一本书，直接开始后台伴听")
                                    },
                                    style = YY.font(10.5f),
                                    color = YY.c.t3,
                                    maxLines = 1,
                                    overflow = TextOverflow.Ellipsis,
                                )
                            }
                            QuietPillButton(
                                label = when {
                                    pickerExpanded -> t("收起")
                                    CaptionManager.isSessionActive -> t("换书")
                                    else -> t("选书")
                                },
                                active = pickerExpanded,
                            ) {
                                if (!pickerExpanded && CaptionManager.catalogBooks.isEmpty()) CaptionManager.refreshCatalog()
                                pickerExpanded = !pickerExpanded
                            }
                        }

                        if (pickerExpanded) {
                            val allBooks = CaptionManager.catalogBooks
                            val collections = CaptionManager.catalogCollections
                            val total = allBooks.size
                            val readingCount = allBooks.count { it.status == uniffi.yuyue_core.ReadingStatus.READING }
                            val audioCount = allBooks.count { it.format == uniffi.yuyue_core.BookFormat.AUDIO }
                            val filtered = CaptionManager.filterCatalog(allBooks, pickerFilter, pickerQuery)

                            if (allBooks.isNotEmpty()) {
                                Box(
                                    modifier = Modifier
                                        .fillMaxWidth()
                                        .clip(RoundedCornerShape(9.dp))
                                        .background(YY.c.bg)
                                        .border(0.5.dp, YY.c.line, RoundedCornerShape(9.dp))
                                        .padding(horizontal = 10.dp, vertical = 8.dp),
                                ) {
                                    if (pickerQuery.isEmpty()) {
                                        Text(t("搜索书名或作者…"), style = YY.font(11.5f), color = YY.c.t3)
                                    }
                                    BasicTextField(
                                        value = pickerQuery,
                                        onValueChange = { pickerQuery = it },
                                        singleLine = true,
                                        textStyle = YY.font(11.5f).copy(color = YY.c.t1),
                                        cursorBrush = SolidColor(accent),
                                        modifier = Modifier.fillMaxWidth(),
                                    )
                                }

                                val idleFill = if (YY.dark) Color.White.copy(alpha = 0.045f) else Color(0x0B2A2B2E)
                                val selectedBorder = if (YY.dark) Color.White.copy(alpha = 0.08f) else YY.c.line
                                val countBadgeFill = if (YY.dark) Color.White.copy(alpha = 0.09f) else Color(0xFFF1EFEA)
                                val countBadgeText = if (YY.dark) Color(0xFFBDB9B4) else Color(0xFF5E5B57)
                                val statusTabs = buildList<Triple<String, Int, CaptionBookFilter>> {
                                    add(Triple(t("全部"), total, CaptionBookFilter.All))
                                    if (readingCount > 0) add(Triple(t("在读"), readingCount, CaptionBookFilter.Reading))
                                    if (audioCount > 0) add(Triple(t("有声书"), audioCount, CaptionBookFilter.Audiobook))
                                }
                                Row(
                                    modifier = Modifier
                                        .fillMaxWidth()
                                        .horizontalScroll(rememberScrollState()),
                                    verticalAlignment = Alignment.CenterVertically,
                                    horizontalArrangement = Arrangement.spacedBy(6.dp),
                                ) {
                                    @Composable
                                    fun PorcelainChip(label: String, count: Int, flt: CaptionBookFilter) {
                                        val selected = pickerFilter == flt
                                        Row(
                                            modifier = Modifier
                                                .height(27.dp)
                                                .clip(CircleShape)
                                                .background(if (selected) YY.c.card else idleFill)
                                                .then(if (selected) Modifier.border(0.5.dp, selectedBorder, CircleShape) else Modifier)
                                                .clickable {
                                                    pickerFilter = if (selected && flt != CaptionBookFilter.All) CaptionBookFilter.All else flt
                                                }
                                                .padding(start = 12.dp, end = 8.dp),
                                            verticalAlignment = Alignment.CenterVertically,
                                            horizontalArrangement = Arrangement.spacedBy(5.dp),
                                        ) {
                                            Text(
                                                label,
                                                style = YY.font(11.5f, if (selected) FontWeight.SemiBold else FontWeight.Normal),
                                                color = if (selected) YY.c.t1 else YY.c.t2,
                                                maxLines = 1,
                                            )
                                            Box(
                                                modifier = Modifier
                                                    .clip(CircleShape)
                                                    .then(if (selected) Modifier.background(countBadgeFill) else Modifier)
                                                    .padding(horizontal = 5.dp, vertical = 1.dp),
                                                contentAlignment = Alignment.Center,
                                            ) {
                                                Text(
                                                    "$count",
                                                    style = YY.font(10f, if (selected) FontWeight.Medium else FontWeight.Normal),
                                                    color = if (selected) countBadgeText else YY.c.t3,
                                                    maxLines = 1,
                                                )
                                            }
                                        }
                                    }
                                    for ((label, count, flt) in statusTabs) {
                                        PorcelainChip(label, count, flt)
                                    }
                                    if (collections.isNotEmpty()) {
                                        Box(
                                            modifier = Modifier
                                                .padding(horizontal = 2.dp)
                                                .width(0.5.dp)
                                                .height(16.dp)
                                                .background(YY.c.line),
                                        )
                                        for (col in collections) {
                                            PorcelainChip(col.name, col.count, CaptionBookFilter.Collection(col.id))
                                        }
                                    }
                                }
                            }

                            if (filtered.isEmpty()) {
                                Text(
                                    if (allBooks.isEmpty()) t("书架还没有可朗读的书") else t("没有找到匹配的书籍"),
                                    style = YY.font(11.5f),
                                    color = YY.c.t3,
                                    modifier = Modifier.padding(vertical = 10.dp),
                                )
                            } else {
                                Column(
                                    modifier = Modifier
                                        .fillMaxWidth()
                                        .heightIn(max = 220.dp)
                                        .verticalScroll(rememberScrollState()),
                                    verticalArrangement = Arrangement.spacedBy(4.dp),
                                ) {
                                    for (book in filtered) {
                                        val isActive = CaptionManager.activeBookId == book.id
                                        val isPlaying = isActive && CaptionManager.isPlaying
                                        val (bgInt, inkInt, _) = CaptionManager.clothToneColors(book.title.ifBlank { book.id })
                                        Row(
                                            modifier = Modifier
                                                .fillMaxWidth()
                                                .clip(RoundedCornerShape(9.dp))
                                                .background(if (isActive) accent.copy(alpha = 0.08f) else YY.c.inset.copy(alpha = 0.55f))
                                                .then(if (isActive) Modifier.border(0.75.dp, accent.copy(alpha = 0.4f), RoundedCornerShape(9.dp)) else Modifier)
                                                .clickable {
                                                    pickerExpanded = false
                                                    CaptionManager.switchToBook(book.id, context)
                                                    if (s.enabled && CaptionManager.canDrawOverlays(context) && !CaptionManager.overlayVisible) {
                                                        CaptionManager.startOverlay(context, manual = true)
                                                    }
                                                }
                                                .padding(horizontal = 8.dp, vertical = 7.dp),
                                            verticalAlignment = Alignment.CenterVertically,
                                            horizontalArrangement = Arrangement.spacedBy(9.dp),
                                        ) {
                                            Box(
                                                modifier = Modifier
                                                    .size(width = 26.dp, height = 36.dp)
                                                    .clip(RoundedCornerShape(4.dp))
                                                    .background(Color(bgInt)),
                                                contentAlignment = Alignment.Center,
                                            ) {
                                                Text(
                                                    book.title.take(2),
                                                    style = YY.font(8.5f, FontWeight.Medium),
                                                    color = Color(inkInt),
                                                    maxLines = 1,
                                                )
                                            }
                                            Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
                                                Text(
                                                    if (isActive) "${book.title} · ${if (isPlaying) t("正在朗读") else t("已暂停")}" else book.title,
                                                    style = YY.font(12f, if (isActive) FontWeight.SemiBold else FontWeight.Medium),
                                                    color = if (isActive) accent else YY.c.t1,
                                                    maxLines = 1,
                                                    overflow = TextOverflow.Ellipsis,
                                                )
                                                Text(
                                                    book.metaLabel(),
                                                    style = YY.font(10f),
                                                    color = YY.c.t3,
                                                    maxLines = 1,
                                                    overflow = TextOverflow.Ellipsis,
                                                )
                                            }
                                            Icon(
                                                if (isPlaying) Icons.pauseOutline else Icons.playOutline,
                                                contentDescription = null,
                                                tint = if (isActive) accent else YY.c.t2,
                                                modifier = Modifier.size(13.dp),
                                            )
                                        }
                                    }
                                }
                            }
                        }
                    }
                }

                row {
                    val hasPerm = CaptionManager.canDrawOverlays(context)
                    if (hasPerm) {
                        DetailSwitch(
                            title = t("显示悬浮书词窗口"),
                            detail = if (CaptionManager.overlayVisible) t("当前浮窗已开启，可自由拖动位置") else t("开启后可在其他应用上方悬浮伴听"),
                            on = CaptionManager.overlayVisible,
                        ) { CaptionManager.toggleOverlay(context) }
                    } else {
                        YYRow(
                            title = t("授予悬浮窗权限"),
                            value = t("前往开启"),
                            chevron = true,
                        ) { CaptionManager.openOverlayPermissionSettings(context) }
                    }
                }
            }

            // Two-tier navigation (mirrors macOS VoiceSource-aligned header):
            // Tier 1: Primary icon-tile presentation mode switcher (自由浮卡 | 挖孔灵动岛)
            // Tier 2: Unified 3-tab sub-navigation (外观 / 文字 / 行为)
            Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                CaptionPresentationModeBar(
                    selection = presMode,
                    onSelect = { next -> CaptionManager.setPresentationMode(next) },
                )

                YYSegments(
                    items = listOf(
                        CaptionSettingsTab.Appearance to t("外观"),
                        CaptionSettingsTab.Text to t("文字"),
                        CaptionSettingsTab.Behavior to t("行为"),
                    ),
                    selection = activeTab,
                    onSelect = { activeTab = it },
                    small = true,
                    modifier = Modifier.fillMaxWidth(),
                )
            }

            when (activeTab) {
                CaptionSettingsTab.Appearance -> {
                    if (isIsland) {
                        CaptionSection(t("形态与展开")) {
                            YYGroup {
                                row {
                                    CaptionStackedRow(
                                        title = t("收起时显示"),
                                        detail = t("单行书词会持续显示当前句，仅封面与声波更省空间"),
                                    ) {
                                        YYSegments(
                                            items = listOf(
                                                CaptionIslandCompactMode.LYRICS to t("单行书词"),
                                                CaptionIslandCompactMode.MINIMAL to t("仅封面与声波"),
                                            ),
                                            selection = islCompact,
                                            onSelect = { CaptionManager.setIslandCompact(it) },
                                            small = true,
                                            modifier = Modifier.fillMaxWidth(),
                                        )
                                    }
                                }
                            }
                        }
                    } else {
                        CaptionSection(t("样式")) {
                            PlainCard {
                                CaptionStylePicker(columns = 4)
                            }
                        }
                    }

                    CaptionSection(t("背景")) {
                        YYGroup {
                        row {
                            Column(
                                modifier = Modifier
                                    .fillMaxWidth()
                                    .padding(vertical = 10.dp),
                                verticalArrangement = Arrangement.spacedBy(8.dp),
                            ) {
                                Row(
                                    modifier = Modifier.fillMaxWidth(),
                                    verticalAlignment = Alignment.CenterVertically,
                                ) {
                                    Text(t("背景材质"), style = YY.font(11.5f, FontWeight.Medium), color = YY.c.t1)
                                    Spacer(Modifier.weight(1f))
                                    Text(
                                        if (backdrop == CaptionBackdropPreset.CUSTOM) "${t("自选")} $customHex"
                                        else t(backdrop.label),
                                        style = YY.font(10.5f),
                                        color = YY.c.t3,
                                    )
                                }
                                Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(5.dp)) {
                                    for (preset in CaptionBackdropPreset.entries) {
                                        val selected = backdrop == preset
                                        val swatch = when (preset) {
                                            CaptionBackdropPreset.FROST -> listOf(Color(0xFFF6F7FA), Color(0xFFDFE4EC))
                                            CaptionBackdropPreset.OBSIDIAN -> listOf(Color(0xFF222530), Color(0xFF11131A))
                                            CaptionBackdropPreset.PAPER -> listOf(Color(0xFFF9F4EB), Color(0xFFEDE4D2))
                                            CaptionBackdropPreset.PINE -> listOf(Color(0xFF21362C), Color(0xFF13211A))
                                            CaptionBackdropPreset.INDIGO -> listOf(Color(0xFF202D42), Color(0xFF141C2C))
                                            CaptionBackdropPreset.CUSTOM -> {
                                                val c = parseCaptionComposeColor(customHex)
                                                listOf(c, c.copy(alpha = 0.85f))
                                            }
                                        }
                                        val tileShape = RoundedCornerShape(9.dp)
                                        Column(
                                            modifier = Modifier
                                                .weight(1f)
                                                .clip(tileShape)
                                                .background(if (selected) accent.copy(alpha = 0.06f) else YY.c.inset)
                                                .then(if (selected) Modifier.border(1.5.dp, accent, tileShape) else Modifier)
                                                .clickable { CaptionManager.updateBackdrop(preset) }
                                                .padding(horizontal = 4.dp, vertical = 6.dp),
                                            horizontalAlignment = Alignment.CenterHorizontally,
                                            verticalArrangement = Arrangement.spacedBy(4.dp),
                                        ) {
                                            Box(
                                                modifier = Modifier
                                                    .fillMaxWidth()
                                                    .height(18.dp)
                                                    .clip(RoundedCornerShape(5.dp))
                                                    .background(Brush.linearGradient(swatch))
                                                    .border(0.6.dp, YY.c.line.copy(alpha = 0.5f), RoundedCornerShape(5.dp)),
                                            )
                                            Text(
                                                t(preset.label),
                                                style = YY.font(10f, if (selected) FontWeight.SemiBold else FontWeight.Normal),
                                                color = if (selected) YY.c.t1 else YY.c.t2,
                                                maxLines = 1,
                                            )
                                        }
                                    }
                                }

                                if (backdrop == CaptionBackdropPreset.CUSTOM) {
                                    FlowRow(
                                        modifier = Modifier.padding(top = 2.dp),
                                        horizontalArrangement = Arrangement.spacedBy(8.dp),
                                        verticalArrangement = Arrangement.spacedBy(8.dp),
                                    ) {
                                        for ((_, hex) in CustomCaptionBgSwatches) {
                                            val sel = customHex.equals(hex, ignoreCase = true)
                                            Box(
                                                modifier = Modifier
                                                    .size(24.dp)
                                                    .clip(CircleShape)
                                                    .border(if (sel) 1.75.dp else 0.6.dp, if (sel) accent else YY.c.line, CircleShape)
                                                    .padding(2.5.dp)
                                                    .clip(CircleShape)
                                                    .background(parseCaptionComposeColor(hex))
                                                    .clickable { CaptionManager.setCustomBgColor(hex) },
                                            )
                                        }
                                        Row(
                                            modifier = Modifier
                                                .height(24.dp)
                                                .clip(CircleShape)
                                                .background(YY.c.inset)
                                                .border(0.5.dp, YY.c.line, CircleShape)
                                                .clickable { customHexDialogOpen = true }
                                                .padding(horizontal = 9.dp),
                                            verticalAlignment = Alignment.CenterVertically,
                                            horizontalArrangement = Arrangement.spacedBy(5.dp),
                                        ) {
                                            Box(
                                                Modifier
                                                    .size(10.dp)
                                                    .clip(CircleShape)
                                                    .background(parseCaptionComposeColor(customHex))
                                                    .border(0.5.dp, YY.c.line, CircleShape),
                                            )
                                            Text(
                                                customHex,
                                                style = YY.font(10.5f, FontWeight.Medium, tnum = true),
                                                color = YY.c.t1,
                                            )
                                        }
                                    }
                                }
                            }
                        }

                        row {
                            DetailRow(
                                title = t("背景图片"),
                                detail = if (bgImageFile != null) t("已叠加自定义图片，可调节铺满方式与浓度") else t("支持本地 PNG / JPG / WebP / GIF"),
                            ) {
                                Row(
                                    verticalAlignment = Alignment.CenterVertically,
                                    horizontalArrangement = Arrangement.spacedBy(6.dp),
                                ) {
                                    if (bgImageFile != null) {
                                        Box(
                                            modifier = Modifier
                                                .size(width = 34.dp, height = 22.dp)
                                                .clip(RoundedCornerShape(6.dp))
                                                .background(parseCaptionComposeColor(customHex))
                                                .border(0.6.dp, YY.c.line, RoundedCornerShape(6.dp)),
                                        ) {
                                            PaperImageLayer(bgImageFile, bgImageMode, bgImageOpacity, Modifier.fillMaxSize(), maxPixel = 120)
                                        }
                                    }
                                    Box {
                                        QuietPillButton(
                                            label = when {
                                                loadingImage -> t("导入中…")
                                                bgImageFile != null -> t("更换")
                                                else -> t("选择图片")
                                            },
                                        ) { if (!loadingImage) pickImageMenu = true }
                                        DropdownMenu(pickImageMenu, { pickImageMenu = false }, containerColor = YY.c.card) {
                                            DropdownMenuItem(
                                                text = { Text(t("从相册选择"), color = YY.c.t1) },
                                                onClick = {
                                                    pickImageMenu = false
                                                    photoPicker.launch(PickVisualMediaRequest(ActivityResultContracts.PickVisualMedia.ImageOnly))
                                                },
                                            )
                                            DropdownMenuItem(
                                                text = { Text(t("从文件选择"), color = YY.c.t1) },
                                                onClick = {
                                                    pickImageMenu = false
                                                    filePicker.launch(arrayOf("image/*"))
                                                },
                                            )
                                        }
                                    }
                                    if (bgImageFile != null) {
                                        Box(
                                            modifier = Modifier
                                                .size(24.dp)
                                                .clip(CircleShape)
                                                .background(YY.c.inset)
                                                .clickable { CaptionManager.setBgImage(null) },
                                            contentAlignment = Alignment.Center,
                                        ) {
                                            Icon(Icons.close, contentDescription = t("移除背景图片"), tint = YY.c.t3, modifier = Modifier.size(11.dp))
                                        }
                                    }
                                }
                            }
                        }

                        if (imageError != null) {
                            row {
                                Text(
                                    imageError!!,
                                    style = YY.font(10.5f),
                                    color = YY.c.danger,
                                    modifier = Modifier.padding(vertical = 6.dp),
                                )
                            }
                        }

                        if (bgImageFile != null) {
                            row {
                                DetailRow(t("显示方式"), null) {
                                    YYSegments(
                                        items = listOf(
                                            PaperImageMode.COVER to t("铺满"),
                                            PaperImageMode.STRETCH to t("拉伸"),
                                            PaperImageMode.TILE to t("平铺"),
                                        ),
                                        selection = bgImageMode,
                                        onSelect = { CaptionManager.setBgImageMode(it) },
                                        small = true,
                                    )
                                }
                            }
                            row {
                                CaptionSliderRow(
                                    title = t("图片浓度"),
                                    detail = t("降低浓度可与底色自然融合，提高读词对比度"),
                                    value = (bgImageOpacity * 100.0).toFloat(),
                                    range = 10f..100f,
                                    valueText = "${(bgImageOpacity * 100).roundToInt()}%",
                                ) { v ->
                                    CaptionManager.setBgImageOpacity(v.roundToInt().coerceIn(10, 100) / 100.0)
                                }
                            }
                        }

                        if (bgImageFile != null || backdrop == CaptionBackdropPreset.CUSTOM) {
                            row {
                                DetailRow(
                                    title = t("文字明暗"),
                                    detail = t("自动按底色亮度判断；叠加图片时可手动指定"),
                                ) {
                                    YYSegments(
                                        items = listOf(
                                            "auto" to t("自动"),
                                            "light" to t("浅色字"),
                                            "dark" to t("深色字"),
                                        ),
                                        selection = bgTextTheme,
                                        onSelect = { CaptionManager.setBgTextTheme(it) },
                                        small = true,
                                    )
                                }
                            }
                        }

                        row {
                            CaptionSliderRow(
                                title = t("背景透明度"),
                                detail = t("清透保留背景呼吸感，凝实增强阅读对比度"),
                                value = (backdropOpacity * 100.0).toFloat(),
                                range = 45f..96f,
                                valueText = "${(backdropOpacity * 100).roundToInt()}%",
                            ) { v ->
                                CaptionManager.updateBackdropOpacity(v.roundToInt().coerceIn(45, 96) / 100.0)
                            }
                        }

                        if (!isIsland) {
                            row {
                                DetailSwitch(
                                    title = t("显示书封"),
                                    detail = t("关闭时居中显示纯书词，卡片更紧凑"),
                                    on = showCover,
                                ) { CaptionManager.updateShowCover(it) }
                            }
                        }
                    }
                    }

                    if (!isIsland) {
                        CaptionSection(t("推荐搭配")) {
                            PlainCard {
                                Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                                    for (pair in CaptionManager.presets.chunked(2)) {
                                        Row(
                                            modifier = Modifier.fillMaxWidth(),
                                            horizontalArrangement = Arrangement.spacedBy(8.dp),
                                        ) {
                                            for (preset in pair) {
                                                Column(
                                                    modifier = Modifier
                                                        .weight(1f)
                                                        .clip(RoundedCornerShape(10.dp))
                                                        .background(YY.c.bg)
                                                        .border(0.5.dp, YY.c.line, RoundedCornerShape(10.dp))
                                                        .clickable { CaptionManager.updateSettings(preset.apply) }
                                                        .padding(horizontal = 12.dp, vertical = 10.dp),
                                                    verticalArrangement = Arrangement.spacedBy(3.dp),
                                                ) {
                                                    Text(
                                                        t(preset.name),
                                                        style = YY.font(12f, FontWeight.SemiBold),
                                                        color = YY.c.t1,
                                                        maxLines = 1,
                                                        overflow = TextOverflow.Ellipsis,
                                                    )
                                                    Text(
                                                        t(preset.subtitle),
                                                        style = YY.font(10.5f),
                                                        color = YY.c.t3,
                                                        maxLines = 2,
                                                        overflow = TextOverflow.Ellipsis,
                                                    )
                                                }
                                            }
                                            if (pair.size == 1) Spacer(Modifier.weight(1f))
                                        }
                                    }
                                }
                            }
                        }
                    }
                }

                CaptionSettingsTab.Text -> {
                    CaptionSection(t("字体")) {
                        PlainCard {
                            FontTiles(
                                selected = s.fontId,
                                titled = false,
                                title = t("字体"),
                                fallbackId = "system",
                                strip = true,
                            ) { fid ->
                                FontShelf.ensure(fid)
                                CaptionManager.updateSettings { it.copy(fontId = fid) }
                            }
                        }
                    }

                    CaptionSection(if (isIsland) t("字体粗细") else t("大小与间距")) {
                        YYGroup {
                        if (!isIsland) {
                            row {
                                CaptionSliderRow(
                                    title = t("字号"),
                                    detail = null,
                                    value = s.fontSize.toFloat(),
                                    range = 14f..56f,
                                    valueText = "${s.fontSize} px",
                                ) { v ->
                                    CaptionManager.updateSettings { it.copy(fontSize = v.roundToInt().coerceIn(14, 56).toUShort()) }
                                }
                            }
                        }
                        row {
                            CaptionStackedRow(
                                title = t("粗细"),
                                detail = t("自动按当前样式匹配合适粗细"),
                            ) {
                                YYSegments(
                                    items = listOf(
                                        CaptionWeightMode.AUTO to t("自动"),
                                        CaptionWeightMode.REGULAR to t("常规"),
                                        CaptionWeightMode.MEDIUM to t("中等"),
                                        CaptionWeightMode.SEMIBOLD to t("半粗"),
                                        CaptionWeightMode.BOLD to t("粗体"),
                                    ),
                                    selection = s.weightMode,
                                    onSelect = { wm -> CaptionManager.updateSettings { it.copy(weightMode = wm) } },
                                    small = true,
                                    modifier = Modifier.fillMaxWidth(),
                                )
                            }
                        }
                        if (!isIsland) {
                            row {
                                val trackingText = when {
                                    s.tracking.toInt() == 0 || s.tracking.toInt() == 2 -> t("标准")
                                    s.tracking > 0 -> "+${s.tracking}"
                                    else -> "${s.tracking}"
                                }
                                CaptionSliderRow(
                                    title = t("字距"),
                                    detail = null,
                                    value = s.tracking.toFloat(),
                                    range = -4f..24f,
                                    valueText = trackingText,
                                ) { v ->
                                    CaptionManager.updateSettings { it.copy(tracking = v.roundToInt().coerceIn(-4, 24).toShort()) }
                                }
                            }
                        }
                    }
                    }

                    CaptionSection(t("行数与高亮")) {
                        YYGroup {
                        row {
                            DetailRow(t("显示行数"), null) {
                                YYSegments(
                                    items = listOf(
                                        1 to t("单行"),
                                        2 to t("双行"),
                                    ),
                                    selection = if (s.rows.toInt() >= 2) 2 else 1,
                                    onSelect = { r -> CaptionManager.updateSettings { it.copy(rows = r.toUByte()) } },
                                    small = true,
                                )
                            }
                        }
                        if (s.rows.toInt() >= 2) {
                            row {
                                CaptionStackedRow(
                                    title = t("第二行显示"),
                                    detail = t("「智能」优先显示译文，没有译文时显示下一句"),
                                ) {
                                    YYSegments(
                                        items = listOf(
                                            CaptionSubMode.AUTO to t("智能"),
                                            CaptionSubMode.TRANSLATION to t("译文"),
                                            CaptionSubMode.NEXT_LINE to t("下句"),
                                            CaptionSubMode.META to t("出处"),
                                        ),
                                        selection = s.subMode,
                                        onSelect = { m -> CaptionManager.updateSettings { it.copy(subMode = m) } },
                                        small = true,
                                        modifier = Modifier.fillMaxWidth(),
                                    )
                                }
                            }
                        }
                        row {
                            CaptionSliderRow(
                                title = t("未读文字变淡"),
                                detail = null,
                                value = s.unreadOpacity.toFloat(),
                                range = 15f..88f,
                                valueText = "${s.unreadOpacity}%",
                            ) { v ->
                                CaptionManager.updateSettings { it.copy(unreadOpacity = v.roundToInt().coerceIn(15, 88).toUByte()) }
                            }
                        }
                        row {
                            CaptionStackedRow(
                                title = t("高亮色"),
                                detail = t("默认跟随样式配色，也可统一指定高亮颜色"),
                            ) {
                                CaptionAccentSwatchRow(
                                    currentHex = s.accentHex,
                                    accent = accent,
                                ) { hex ->
                                    CaptionManager.updateSettings { it.copy(accentHex = hex) }
                                }
                            }
                        }
                    }
                    }
                }

                CaptionSettingsTab.Behavior -> {
                    CaptionSection(t("显示时机")) {
                        YYGroup {
                        row {
                            CaptionStackedRow(
                                title = t("何时显示"),
                                detail = t("默认切离阅读页后自动出现，回到书页自动隐藏"),
                            ) {
                                YYSegments(
                                    items = listOf(
                                        CaptionTriggerMode.WHEN_READER_BACKGROUND to t("切出阅读页"),
                                        CaptionTriggerMode.ALWAYS_WHILE_PLAYING to t("始终显示"),
                                        CaptionTriggerMode.MANUAL_ONLY to t("仅手动"),
                                    ),
                                    selection = s.triggerMode,
                                    onSelect = { tm -> CaptionManager.updateSettings { it.copy(triggerMode = tm) } },
                                    small = true,
                                    modifier = Modifier.fillMaxWidth(),
                                )
                            }
                        }
                        row {
                            DetailSwitch(
                                title = t("暂停朗读 8 秒后自动隐藏"),
                                detail = t("避免暂停后持续停留；恢复播放自动重现"),
                                on = s.hideOnPause,
                            ) { on -> CaptionManager.updateSettings { it.copy(hideOnPause = on) } }
                        }
                        if (!isIsland) {
                            row {
                                DetailSwitch(
                                    title = t("触摸穿透"),
                                    detail = t("点击与滑动直接操作底层应用，关闭后可拖动位置"),
                                    on = CaptionManager.locked,
                                ) { on -> CaptionManager.updateLocked(on) }
                            }
                        }
                    }
                    }

                    CaptionSection(t("适用内容")) {
                        YYGroup {
                        row {
                            DetailSwitch(
                                title = t("电子书与分角色声剧"),
                                detail = t("支持句长推进、角色头像与逐句模式"),
                                on = s.sourceBook,
                            ) { on -> CaptionManager.updateSettings { it.copy(sourceBook = on) } }
                        }
                        row {
                            DetailSwitch(
                                title = t("有声书（对齐原文时间轴）"),
                                detail = null,
                                on = s.sourceAudiobook,
                            ) { on -> CaptionManager.updateSettings { it.copy(sourceAudiobook = on) } }
                        }
                        row {
                            DetailSwitch(
                                title = t("播客（词级字幕）"),
                                detail = null,
                                on = s.sourcePodcast,
                            ) { on -> CaptionManager.updateSettings { it.copy(sourcePodcast = on) } }
                        }
                        row {
                            DetailSwitch(
                                title = t("PDF 朗读"),
                                detail = null,
                                on = s.sourcePdf,
                            ) { on -> CaptionManager.updateSettings { it.copy(sourcePdf = on) } }
                        }
                    }
                    }
                }
            }
        }
    }

    if (customHexDialogOpen) {
        var hexInput by remember(customHex) { mutableStateOf(customHex) }
        val valid = CaptionManager.parseHexRgb(hexInput) != null
        AlertDialog(
            onDismissRequest = { customHexDialogOpen = false },
            containerColor = YY.c.card,
            title = { Text(t("自定义背景色"), color = YY.c.t1, style = YY.font(14f, FontWeight.SemiBold)) },
            text = {
                Column(verticalArrangement = Arrangement.spacedBy(10.dp)) {
                    Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                        Box(
                            Modifier
                                .size(32.dp)
                                .clip(RoundedCornerShape(8.dp))
                                .background(parseCaptionComposeColor(hexInput, parseCaptionComposeColor(customHex)))
                                .border(0.75.dp, YY.c.line, RoundedCornerShape(8.dp)),
                        )
                        BasicTextField(
                            value = hexInput,
                            onValueChange = { hexInput = it.take(7) },
                            singleLine = true,
                            textStyle = YY.font(13f, FontWeight.Medium).copy(color = YY.c.t1),
                            cursorBrush = SolidColor(accent),
                            modifier = Modifier
                                .weight(1f)
                                .clip(RoundedCornerShape(8.dp))
                                .background(YY.c.inset)
                                .border(0.75.dp, if (valid) YY.c.line else YY.c.danger, RoundedCornerShape(8.dp))
                                .padding(horizontal = 10.dp, vertical = 8.dp),
                        )
                    }
                    Text(t("输入 6 位十六进制颜色，例如 #243242 或 #F6EFE2"), style = YY.font(10.5f), color = YY.c.t3)
                }
            },
            confirmButton = {
                TextButton(
                    enabled = valid,
                    onClick = {
                        CaptionManager.setCustomBgColor(hexInput)
                        customHexDialogOpen = false
                    },
                ) { Text(t("应用"), color = if (valid) accent else YY.c.t3) }
            },
            dismissButton = {
                TextButton(onClick = { customHexDialogOpen = false }) { Text(t("取消"), color = YY.c.t2) }
            },
        )
    }
}

@Composable
private fun CaptionSection(title: String, content: @Composable () -> Unit) {
    Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
        Text(
            title,
            style = YY.font(11.5f, FontWeight.SemiBold),
            color = YY.c.t2,
            modifier = Modifier.padding(start = 4.dp, top = 2.dp),
        )
        content()
    }
}

@Composable
private fun PlainCard(content: @Composable () -> Unit) {
    val border = if (YY.dark) Color.White.copy(alpha = 0.06f) else YY.c.line
    Box(
        modifier = Modifier
            .fillMaxWidth()
            .clip(RoundedCornerShape(YY.s(14)))
            .background(YY.c.card)
            .border(0.5.dp, border, RoundedCornerShape(YY.s(14)))
            .padding(12.dp),
    ) {
        content()
    }
}

/** Quiet light hairline button (soft surface with hairline stroke instead of a heavy solid pill). */
@Composable
private fun QuietPillButton(
    label: String,
    active: Boolean = false,
    onClick: () -> Unit,
) {
    val accent = YY.tint.accent
    val bg = if (active) accent.copy(alpha = 0.08f) else YY.c.inset
    val stroke = if (active) accent.copy(alpha = 0.55f) else YY.c.line
    Text(
        text = label,
        style = YY.font(11f, FontWeight.Medium),
        color = if (active) accent else YY.c.t1,
        modifier = Modifier
            .clip(CircleShape)
            .background(bg)
            .border(if (active) 0.75.dp else 0.5.dp, stroke, CircleShape)
            .clickable(onClick = onClick)
            .padding(horizontal = 10.dp, vertical = 5.dp),
    )
}

@Composable
private fun CaptionStackedRow(
    title: String,
    detail: String?,
    control: @Composable () -> Unit,
) {
    Column(
        modifier = Modifier
            .fillMaxWidth()
            .padding(vertical = 10.dp),
        verticalArrangement = Arrangement.spacedBy(8.dp),
    ) {
        Column(verticalArrangement = Arrangement.spacedBy(2.dp)) {
            Text(title, style = YY.font(11.5f), color = YY.c.t1)
            if (detail != null) {
                Text(detail, style = YY.font(10f), color = YY.c.t3)
            }
        }
        control()
    }
}

@Composable
private fun CaptionSliderRow(
    title: String,
    detail: String?,
    value: Float,
    range: ClosedFloatingPointRange<Float>,
    valueText: String,
    onChange: (Float) -> Unit,
) {
    Column(
        modifier = Modifier
            .fillMaxWidth()
            .padding(vertical = 10.dp),
        verticalArrangement = Arrangement.spacedBy(6.dp),
    ) {
        Row(verticalAlignment = Alignment.CenterVertically) {
            Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
                Text(title, style = YY.font(11.5f), color = YY.c.t1)
                if (detail != null) {
                    Text(detail, style = YY.font(10f), color = YY.c.t3)
                }
            }
            Text(valueText, style = YY.font(11f, tnum = true), color = YY.c.t2)
        }
        YYSlider(
            value = value,
            onChange = onChange,
            range = range,
            modifier = Modifier.fillMaxWidth(),
            description = title,
            state = valueText,
        )
    }
}

/** Circular swatch row matching iOS `accentSwatchRow` (rainbow ring for 默认 + 6 literary dots). */
@Composable
private fun CaptionAccentSwatchRow(
    currentHex: String,
    accent: Color,
    onSelect: (String) -> Unit,
) {
    Row(
        modifier = Modifier.fillMaxWidth(),
        horizontalArrangement = Arrangement.spacedBy(10.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        for ((name, hex) in LiteraryAccents) {
            val selected = currentHex.equals(hex, ignoreCase = true)
            Column(
                horizontalAlignment = Alignment.CenterHorizontally,
                verticalArrangement = Arrangement.spacedBy(3.dp),
                modifier = Modifier
                    .clip(RoundedCornerShape(8.dp))
                    .clickable { onSelect(hex) }
                    .padding(horizontal = 2.dp, vertical = 2.dp),
            ) {
                Box(
                    modifier = Modifier
                        .size(25.dp)
                        .clip(CircleShape)
                        .then(if (selected) Modifier.border(1.75.dp, accent, CircleShape) else Modifier)
                        .padding(2.5.dp),
                    contentAlignment = Alignment.Center,
                ) {
                    if (hex.isEmpty()) {
                        Box(
                            modifier = Modifier
                                .fillMaxSize()
                                .clip(CircleShape)
                                .background(
                                    Brush.sweepGradient(
                                        listOf(
                                            Color(0xFF31C27C),
                                            Color(0xFF5B9BD5),
                                            Color(0xFFF3C969),
                                            Color(0xFFE16B7D),
                                            Color(0xFF31C27C),
                                        ),
                                    ),
                                ),
                            contentAlignment = Alignment.Center,
                        ) {
                            Box(Modifier.size(9.dp).clip(CircleShape).background(YY.c.card))
                        }
                    } else {
                        Box(
                            modifier = Modifier
                                .fillMaxSize()
                                .clip(CircleShape)
                                .background(parseCaptionComposeColor(hex))
                                .border(0.5.dp, Color.Black.copy(alpha = 0.12f), CircleShape),
                        )
                    }
                }
                Text(
                    t(name),
                    style = YY.font(9.5f, if (selected) FontWeight.SemiBold else FontWeight.Normal),
                    color = if (selected) YY.c.t1 else YY.c.t3,
                    maxLines = 1,
                )
            }
        }
    }
}

/** Every style in one uniform grid, 竖笺 last like any other card; one card look everywhere. */
@Composable
fun CaptionStylePicker(columns: Int = 4) {
    val _rev = CaptionManager.revision
    val selected = CaptionManager.settings.style
    Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
        for (row in CaptionManager.allStyles.chunked(columns)) {
            Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                for (st in row) {
                    CaptionStyleCard(st, st.id == selected, Modifier.weight(1f)) {
                        CaptionManager.updateSettings { it.copy(style = st.id) }
                    }
                }
                repeat(columns - row.size) { Spacer(Modifier.weight(1f)) }
            }
        }
    }
}

/**
 * Primary two-option presentation switcher (自由浮卡 | 挖孔灵动岛) with 18dp micro-icon tiles,
 * aligned with macOS `CaptionPresentationTabs` so Tier 1 mode choice reads clearly distinct
 * from the compact text-only Tier 2 sub-tabs below.
 */
@Composable
private fun CaptionPresentationModeBar(
    selection: CaptionPresentationMode,
    onSelect: (CaptionPresentationMode) -> Unit,
    modifier: Modifier = Modifier,
) {
    val cardTint = Color(0xFF2E8B6E)
    val trackShape = RoundedCornerShape(11.dp)
    val pillShape = RoundedCornerShape(8.dp)
    val selectedBorder = if (YY.dark) Color.White.copy(alpha = 0.09f) else YY.c.line

    Row(
        modifier = modifier
            .fillMaxWidth()
            .clip(trackShape)
            .background(YY.c.inset)
            .padding(3.dp),
        horizontalArrangement = Arrangement.spacedBy(3.dp),
    ) {
        val options = listOf(
            CaptionPresentationMode.CARD to t("自由浮卡"),
            CaptionPresentationMode.ISLAND to t("挖孔灵动岛"),
        )
        for ((mode, label) in options) {
            val selected = selection == mode
            Row(
                modifier = Modifier
                    .weight(1f)
                    .height(34.dp)
                    .clip(pillShape)
                    .background(if (selected) YY.c.card else Color.Transparent)
                    .then(if (selected) Modifier.border(0.5.dp, selectedBorder, pillShape) else Modifier)
                    .clickable { onSelect(mode) }
                    .padding(horizontal = 8.dp),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(6.dp, Alignment.CenterHorizontally),
            ) {
                val tileShape = RoundedCornerShape(5.dp)
                if (mode == CaptionPresentationMode.CARD) {
                    Box(
                        modifier = Modifier
                            .size(18.dp)
                            .clip(tileShape)
                            .background(
                                if (selected) cardTint.copy(alpha = if (YY.dark) 0.24f else 0.15f)
                                else YY.c.t1.copy(alpha = 0.07f),
                            ),
                        contentAlignment = Alignment.Center,
                    ) {
                        Icon(
                            Icons.quote,
                            contentDescription = null,
                            tint = if (selected) cardTint else YY.c.t2,
                            modifier = Modifier.size(10.dp),
                        )
                    }
                } else {
                    val glyphColor = if (selected) YY.c.t1 else YY.c.t2
                    Box(
                        modifier = Modifier
                            .size(18.dp)
                            .clip(tileShape)
                            .background(
                                if (selected) YY.c.t1.copy(alpha = if (YY.dark) 0.18f else 0.11f)
                                else YY.c.t1.copy(alpha = 0.07f),
                            ),
                        contentAlignment = Alignment.Center,
                    ) {
                        Box(
                            modifier = Modifier
                                .size(width = 11.dp, height = 9.dp)
                                .border(1.1.dp, glyphColor, RoundedCornerShape(2.2.dp)),
                            contentAlignment = Alignment.TopCenter,
                        ) {
                            Box(
                                modifier = Modifier
                                    .padding(top = 1.5.dp)
                                    .size(width = 5.dp, height = 2.2.dp)
                                    .clip(CircleShape)
                                    .background(glyphColor),
                            )
                        }
                    }
                }
                Text(
                    label,
                    style = YY.font(12f, if (selected) FontWeight.SemiBold else FontWeight.Normal),
                    color = if (selected) YY.c.t1 else YY.c.t2,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                )
            }
        }
    }
}

/** One style tile: name + signature dot, short tag below. Selected = the app tint, 1.5dp. */
@Composable
private fun CaptionStyleCard(st: CaptionStyleInfo, selected: Boolean, modifier: Modifier, onClick: () -> Unit) {
    val accent = YY.tint.accent
    val shape = RoundedCornerShape(10.dp)
    Column(
        modifier = modifier
            .clip(shape)
            .background(if (selected) accent.copy(alpha = 0.06f) else YY.c.inset)
            .then(if (selected) Modifier.border(1.5.dp, accent, shape) else Modifier)
            .clickable(onClick = onClick)
            .padding(horizontal = 9.dp, vertical = 7.dp),
        verticalArrangement = Arrangement.spacedBy(2.dp),
    ) {
        Row(verticalAlignment = Alignment.CenterVertically) {
            Text(
                t(st.name),
                style = YY.font(12f, if (selected) FontWeight.SemiBold else FontWeight.Medium),
                color = YY.c.t1,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis,
                modifier = Modifier.weight(1f),
            )
            Spacer(Modifier.width(2.dp))
            Box(Modifier.size(6.dp).clip(CircleShape).background(Color(st.signatureColor)))
        }
        Text(t(st.tag), style = YY.font(10f), color = YY.c.t3, maxLines = 1, overflow = TextOverflow.Ellipsis)
    }
}

@SuppressLint("SetJavaScriptEnabled")
@Composable
private fun CaptionPreviewWebView(
    json: String,
    demoPlaying: Boolean = true,
    modifier: Modifier = Modifier,
) {
    var webViewRef by remember { mutableStateOf<WebView?>(null) }
    var loaded by remember { mutableStateOf(false) }

    LaunchedEffect(json, demoPlaying, loaded) {
        if (loaded) {
            val demo = if (demoPlaying) "true" else "false"
            webViewRef?.evaluateJavascript("window.yyCaption&&window.yyCaption.updateState($json);window.yyCaption&&window.yyCaption.setDemo($demo);", null)
        }
    }

    DisposableEffect(Unit) {
        onDispose {
            webViewRef?.let { wv ->
                runCatching { wv.evaluateJavascript("window.yyCaption&&window.yyCaption.setDemo(false);", null) }
                runCatching { wv.stopLoading() }
                runCatching { wv.destroy() }
            }
            webViewRef = null
            loaded = false
        }
    }

    AndroidView(
        modifier = modifier,
        factory = { ctx ->
            WebView(ctx).apply {
                setBackgroundColor(AndroidColor.TRANSPARENT)
                settings.javaScriptEnabled = true
                settings.allowFileAccess = true
                webViewClient = object : WebViewClient() {
                    override fun onPageFinished(view: WebView?, url: String?) {
                        loaded = true
                        val demo = if (demoPlaying) "true" else "false"
                        view?.evaluateJavascript("window.yyCaption&&window.yyCaption.updateState($json);window.yyCaption&&window.yyCaption.setDemo($demo);", null)
                    }
                }
                loadUrl("file:///android_asset/caption.html")
                webViewRef = this
            }
        },
    )
}
