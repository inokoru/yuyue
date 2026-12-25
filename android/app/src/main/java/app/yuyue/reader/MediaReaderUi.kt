package app.yuyue.reader

import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.slideInVertically
import androidx.compose.animation.slideOutVertically
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.Slider
import androidx.compose.material3.SliderDefaults
import androidx.compose.material3.Switch
import androidx.compose.material3.SwitchDefaults
import androidx.compose.material3.Text
import androidx.compose.material3.rememberModalBottomSheetState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateListOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.shadow
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.stateDescription
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.compose.ui.viewinterop.AndroidView
import app.yuyue.companion.BookCompanion
import app.yuyue.companion.Companion
import app.yuyue.companion.CompanionConfig
import app.yuyue.companion.CompanionUsage
import app.yuyue.design.ButtonKind
import app.yuyue.design.ButtonSize
import app.yuyue.design.Icons
import app.yuyue.design.SyncDialogSystemBars
import app.yuyue.design.YY
import app.yuyue.design.YYButton
import app.yuyue.design.YYMotion
import app.yuyue.design.YYSegments
import app.yuyue.design.YYSheetDragHandle
import app.yuyue.design.pressable
import app.yuyue.notes.MarkLineGlyph
import app.yuyue.notes.fills
import app.yuyue.notes.markFillStyles
import app.yuyue.notes.markStyles
import app.yuyue.notes.swatchFill
import app.yuyue.t
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Job
import kotlinx.coroutines.launch
import uniffi.yuyue_core.MarkStyle
import uniffi.yuyue_core.Paper
import uniffi.yuyue_core.PaperImageMode
import uniffi.yuyue_core.PaperTexture
import uniffi.yuyue_core.ReadHighlightStyle
import uniffi.yuyue_core.colorPalette
import kotlin.math.roundToInt

// MARK: - 1. WebView Host

@Composable
fun MediaReaderWebHost(
    controller: MediaReaderController,
    modifier: Modifier = Modifier,
) {
    BoxWithConstraints(modifier) {
        val widthDp = maxWidth.value.toDouble()
        LaunchedEffect(widthDp) {
            controller.updateViewportWidth(widthDp)
        }
        AndroidView(
            factory = { controller.webView },
            modifier = Modifier.fillMaxSize(),
        )
    }
}

// MARK: - 2. Voice Return Pill ("回声条")

@Composable
fun MediaVoiceReturnPill(
    direction: MediaDetachDirection,
    visible: Boolean,
    onReturn: () -> Unit,
    modifier: Modifier = Modifier,
) {
    val reduce = YYMotion.isReduceMotion()
    AnimatedVisibility(
        visible = visible,
        modifier = modifier,
        enter = if (reduce) fadeIn(YYMotion.quick()) else fadeIn(YYMotion.quick()) + slideInVertically(YYMotion.quick()) { it / 2 },
        exit = if (reduce) fadeOut(YYMotion.exit()) else fadeOut(YYMotion.exit()) + slideOutVertically(YYMotion.exit()) { it / 2 },
    ) {
        Row(
            modifier = Modifier
                .shadow(8.dp, CircleShape)
                .clip(CircleShape)
                .background(YY.c.card)
                .border(0.75.dp, YY.tint.edge, CircleShape)
                .pressable(label = t("回到朗读处"), scale = 0.95f, onClick = onReturn)
                .padding(horizontal = 14.dp, vertical = 8.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(6.dp),
        ) {
            Icon(Icons.waveform, null, tint = YY.tint.accent, modifier = Modifier.size(14.dp))
            Text(t("回到朗读处"), fontSize = 12.5.sp, fontWeight = FontWeight.SemiBold, color = YY.c.t1)
            Icon(
                if (direction == MediaDetachDirection.Above) Icons.arrowUp else Icons.arrowDown,
                null,
                tint = YY.tint.accent,
                modifier = Modifier.size(13.dp),
            )
        }
    }
}

// MARK: - 3. Instant Full-Transcript Search Bar

@Composable
fun MediaSearchBar(
    query: String,
    hitCount: Int,
    activeHitIndex: Int?,
    onQueryChange: (String) -> Unit,
    onPrev: () -> Unit,
    onNext: () -> Unit,
    onClose: () -> Unit,
    modifier: Modifier = Modifier,
) {
    Row(
        modifier = modifier
            .fillMaxWidth()
            .background(YY.c.card)
            .padding(horizontal = 12.dp, vertical = 7.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(6.dp),
    ) {
        Row(
            modifier = Modifier
                .weight(1f)
                .height(34.dp)
                .clip(RoundedCornerShape(10.dp))
                .background(YY.c.inset)
                .padding(horizontal = 10.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(6.dp),
        ) {
            Icon(Icons.search, null, tint = YY.c.t3, modifier = Modifier.size(14.dp))
            BasicTextField(
                value = query,
                onValueChange = onQueryChange,
                singleLine = true,
                textStyle = TextStyle(fontSize = 13.sp, color = YY.c.t1),
                cursorBrush = SolidColor(YY.tint.accent),
                keyboardOptions = KeyboardOptions(imeAction = ImeAction.Search),
                keyboardActions = KeyboardActions(onSearch = { onNext() }),
                modifier = Modifier.weight(1f),
                decorationBox = { inner ->
                    if (query.isEmpty()) Text(t("搜索本集文稿…"), fontSize = 12.5.sp, color = YY.c.t3)
                    inner()
                },
            )
            if (query.isNotEmpty()) {
                val badge = if (hitCount == 0) t("无结果") else "${(activeHitIndex ?: 0) + 1}/$hitCount"
                Text(badge, fontSize = 11.sp, color = YY.c.t3, style = YY.tnum)
                Icon(
                    Icons.xmarkCircleFill,
                    contentDescription = t("清空"),
                    tint = YY.c.t3,
                    modifier = Modifier.size(15.dp).clickable { onQueryChange("") },
                )
            }
        }
        MediaSmallIconButton(Icons.chevronUp, t("上一个"), enabled = hitCount > 0, onClick = onPrev)
        MediaSmallIconButton(Icons.chevronDown, t("下一个"), enabled = hitCount > 0, onClick = onNext)
        MediaSmallIconButton(Icons.close, t("关闭"), onClick = onClose)
    }
}

@Composable
private fun MediaSmallIconButton(
    icon: ImageVector,
    label: String,
    enabled: Boolean = true,
    onClick: () -> Unit,
) {
    Box(
        modifier = Modifier
            .size(30.dp)
            .clip(CircleShape)
            .clickable(enabled = enabled, onClickLabel = label, onClick = onClick),
        contentAlignment = Alignment.Center,
    ) {
        Icon(icon, label, tint = if (enabled) YY.c.t1 else YY.c.t3.copy(alpha = 0.4f), modifier = Modifier.size(16.dp))
    }
}

// MARK: - 4. Selection Action Bar

@Composable
fun MediaSelectionBar(
    selection: TextSelection,
    onListenFromHere: () -> Unit,
    onHighlight: (MarkStyle) -> Unit,
    onThought: () -> Unit,
    onLookup: () -> Unit,
    onTranslate: () -> Unit,
    onAskCompanion: () -> Unit,
    onCopy: () -> Unit,
    onDismiss: () -> Unit,
    modifier: Modifier = Modifier,
) {
    Column(
        modifier = modifier
            .widthIn(max = 420.dp)
            .shadow(12.dp, RoundedCornerShape(16.dp))
            .clip(RoundedCornerShape(16.dp))
            .background(YY.c.card)
            .border(0.6.dp, YY.c.line, RoundedCornerShape(16.dp))
            .padding(horizontal = 12.dp, vertical = 10.dp),
        verticalArrangement = Arrangement.spacedBy(8.dp),
    ) {
        Row(
            modifier = Modifier.fillMaxWidth(),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(8.dp),
        ) {
            Text(
                selection.text,
                fontSize = 12.sp,
                color = YY.c.t2,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis,
                modifier = Modifier.weight(1f),
            )
            MediaStyleSwatchRow(activeStyle = null, styles = markFillStyles + MarkStyle.WAVE, onSelect = onHighlight)
            MediaSmallIconButton(Icons.close, t("关闭"), onClick = onDismiss)
        }
        Row(
            modifier = Modifier.fillMaxWidth().horizontalScroll(rememberScrollState()),
            horizontalArrangement = Arrangement.spacedBy(6.dp),
        ) {
            MediaActionChip(Icons.play, t("从这句听"), accent = true, onClick = onListenFromHere)
            MediaActionChip(Icons.highlighter, t("划线")) { onHighlight(MarkStyle.YELLOW) }
            MediaActionChip(Icons.noteEdit, t("写想法"), onClick = onThought)
            MediaActionChip(Icons.book, t("查词"), onClick = onLookup)
            MediaActionChip(Icons.translate, t("翻译"), onClick = onTranslate)
            MediaActionChip(Icons.sparkle, t("问书伴"), onClick = onAskCompanion)
            MediaActionChip(Icons.copy, t("复制"), onClick = onCopy)
        }
    }
}

@Composable
private fun MediaActionChip(
    icon: ImageVector,
    label: String,
    accent: Boolean = false,
    onClick: () -> Unit,
) {
    Row(
        modifier = Modifier
            .clip(RoundedCornerShape(9.dp))
            .background(if (accent) YY.tint.accentSoft else YY.c.inset)
            .clickable(onClick = onClick)
            .padding(horizontal = 9.dp, vertical = 6.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(4.dp),
    ) {
        Icon(icon, null, tint = if (accent) YY.tint.accent else YY.c.t1, modifier = Modifier.size(13.dp))
        Text(label, fontSize = 11.5.sp, fontWeight = FontWeight.Medium, color = if (accent) YY.tint.accent else YY.c.t1)
    }
}

@Composable
private fun MediaStyleSwatchRow(
    activeStyle: MarkStyle?,
    styles: List<MarkStyle>,
    onSelect: (MarkStyle) -> Unit,
) {
    Row(horizontalArrangement = Arrangement.spacedBy(6.dp), verticalAlignment = Alignment.CenterVertically) {
        for (st in styles) {
            val selected = st == activeStyle
            if (st.fills) {
                Box(
                    modifier = Modifier
                        .size(22.dp)
                        .clip(CircleShape)
                        .background(st.swatchFill)
                        .border(if (selected) 1.8.dp else 0.6.dp, if (selected) YY.c.t1 else YY.c.line, CircleShape)
                        .clickable { onSelect(st) },
                )
            } else {
                Box(
                    modifier = Modifier
                        .size(24.dp)
                        .clip(RoundedCornerShape(6.dp))
                        .background(if (selected) YY.tint.accentSoft else Color.Transparent)
                        .clickable { onSelect(st) },
                    contentAlignment = Alignment.Center,
                ) {
                    MarkLineGlyph(style = st, selected = selected, width = 18.dp, height = 15.dp)
                }
            }
        }
    }
}

// MARK: - 5. Mark Inspector Bar

@Composable
fun MediaMarkInspectorBar(
    openMark: MediaReaderOpenMark,
    onChangeStyle: (MarkStyle) -> Unit,
    onEditNote: () -> Unit,
    onCopy: () -> Unit,
    onDelete: () -> Unit,
    onDismiss: () -> Unit,
    modifier: Modifier = Modifier,
) {
    val m = openMark.mark
    Column(
        modifier = modifier
            .widthIn(max = 420.dp)
            .shadow(12.dp, RoundedCornerShape(16.dp))
            .clip(RoundedCornerShape(16.dp))
            .background(YY.c.card)
            .border(0.6.dp, YY.c.line, RoundedCornerShape(16.dp))
            .padding(horizontal = 12.dp, vertical = 10.dp),
        verticalArrangement = Arrangement.spacedBy(8.dp),
    ) {
        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            MediaStyleSwatchRow(activeStyle = m.style, styles = markStyles, onSelect = onChangeStyle)
            Spacer(Modifier.weight(1f))
            MediaSmallIconButton(Icons.close, t("关闭"), onClick = onDismiss)
        }
        if (!m.note.isNullOrBlank()) {
            Text(m.note, fontSize = 12.5.sp, color = YY.c.t1, maxLines = 2, overflow = TextOverflow.Ellipsis)
        }
        Row(horizontalArrangement = Arrangement.spacedBy(6.dp)) {
            MediaActionChip(Icons.noteEdit, if (m.note.isNullOrBlank()) t("写想法") else t("编辑想法"), onClick = onEditNote)
            MediaActionChip(Icons.copy, t("复制"), onClick = onCopy)
            Row(
                modifier = Modifier
                    .clip(RoundedCornerShape(9.dp))
                    .background(YY.c.inset)
                    .clickable(onClick = onDelete)
                    .padding(horizontal = 9.dp, vertical = 6.dp),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(4.dp),
            ) {
                Icon(Icons.delete, null, tint = YY.c.danger, modifier = Modifier.size(13.dp))
                Text(t("删除"), fontSize = 11.5.sp, fontWeight = FontWeight.Medium, color = YY.c.danger)
            }
        }
    }
}

// MARK: - 6. Word Lookup Sheet

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun MediaWordLookupSheet(
    lookup: MediaWordLookup,
    onToggleVocab: () -> Unit,
    onDismiss: () -> Unit,
) {
    ModalBottomSheet(
        onDismissRequest = onDismiss,
        sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true),
        containerColor = YY.c.card,
        dragHandle = { YYSheetDragHandle() },
    ) {
        SyncDialogSystemBars()
        Column(
            modifier = Modifier
                .fillMaxWidth()
                .padding(horizontal = 18.dp)
                .padding(bottom = 26.dp),
            verticalArrangement = Arrangement.spacedBy(10.dp),
        ) {
            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                Text(lookup.headword, fontFamily = YY.serif, fontWeight = FontWeight.Bold, fontSize = 20.sp, color = YY.c.t1)
                lookup.definition?.phonetic?.takeIf { it.isNotBlank() }?.let { ph ->
                    Text(ph, fontSize = 13.sp, color = YY.c.t3)
                }
                Spacer(Modifier.weight(1f))
                YYButton(
                    title = if (lookup.kept) t("移出生词本") else t("加入生词本"),
                    kind = if (lookup.kept) ButtonKind.Plain else ButtonKind.Main,
                    size = ButtonSize.Small,
                    onClick = onToggleVocab,
                )
            }
            val body = lookup.mdictSummary?.takeIf { it.isNotBlank() }
                ?: lookup.definition?.lines?.joinToString("\n")?.takeIf { it.isNotBlank() }
                ?: lookup.gloss?.takeIf { it.isNotBlank() }
                ?: t("词典中暂无离线释义，仍可加入生词本")
            Text(body, fontSize = 14.sp, lineHeight = 21.sp, color = YY.c.t1)
            if (lookup.context.isNotBlank()) {
                Text(
                    lookup.context,
                    fontSize = 12.sp,
                    lineHeight = 18.sp,
                    color = YY.c.t3,
                    maxLines = 3,
                    overflow = TextOverflow.Ellipsis,
                    modifier = Modifier
                        .fillMaxWidth()
                        .clip(RoundedCornerShape(10.dp))
                        .background(YY.c.inset)
                        .padding(10.dp),
                )
            }
        }
    }
}

// MARK: - 7. Single Sentence Translation Sheet

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun MediaSentenceTranslateSheet(
    translation: MediaSentenceTranslation,
    onCopy: (String) -> Unit,
    onDismiss: () -> Unit,
) {
    ModalBottomSheet(
        onDismissRequest = onDismiss,
        sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true),
        containerColor = YY.c.card,
        dragHandle = { YYSheetDragHandle() },
    ) {
        SyncDialogSystemBars()
        Column(
            modifier = Modifier
                .fillMaxWidth()
                .padding(horizontal = 18.dp)
                .padding(bottom = 26.dp),
            verticalArrangement = Arrangement.spacedBy(12.dp),
        ) {
            Row(verticalAlignment = Alignment.CenterVertically) {
                Text(t("句子翻译"), fontSize = 15.sp, fontWeight = FontWeight.Bold, color = YY.c.t1)
                Spacer(Modifier.weight(1f))
                translation.engineName?.let { eng ->
                    Text(eng, fontSize = 11.sp, color = YY.c.t3)
                }
            }
            Text(
                translation.text,
                fontFamily = YY.serif,
                fontSize = 14.sp,
                lineHeight = 21.sp,
                color = YY.c.t2,
            )
            HorizontalDivider(color = YY.c.line, thickness = 0.5.dp)
            when {
                translation.translated != null -> {
                    Text(
                        translation.translated,
                        fontSize = 15.sp,
                        lineHeight = 23.sp,
                        color = YY.c.t1,
                    )
                    Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.End) {
                        YYButton(t("复制译文"), size = ButtonSize.Small) {
                            onCopy(translation.translated)
                            onDismiss()
                        }
                    }
                }
                translation.failed != null -> {
                    Text(translation.failed, fontSize = 13.sp, color = YY.c.danger)
                }
                else -> {
                    Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                        CircularProgressIndicator(Modifier.size(16.dp), strokeWidth = 2.dp, color = YY.tint.accent)
                        Text(t("正在翻译…"), fontSize = 13.sp, color = YY.c.t2)
                    }
                }
            }
        }
    }
}

// MARK: - 8. Shared Media Typeset Sheet (`Aa`)

private enum class MediaTypesetPage { Main, MoreFonts, Highlight }

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun MediaTypesetSheet(
    controller: MediaReaderController,
    onDismiss: () -> Unit,
) {
    var page by remember { mutableStateOf(MediaTypesetPage.Main) }
    ModalBottomSheet(
        onDismissRequest = onDismiss,
        sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true),
        containerColor = YY.c.card,
        dragHandle = { YYSheetDragHandle() },
    ) {
        SyncDialogSystemBars()
        when (page) {
            MediaTypesetPage.Main -> MediaTypesetMainContent(
                controller = controller,
                onOpenMoreFonts = { page = MediaTypesetPage.MoreFonts },
                onOpenHighlight = { page = MediaTypesetPage.Highlight },
            )
            MediaTypesetPage.MoreFonts -> Box(Modifier.padding(horizontal = 16.dp).padding(bottom = 24.dp)) {
                app.yuyue.me.MoreFontsContent(
                    selected = FontShelf.id(controller.settings),
                    back = { page = MediaTypesetPage.Main },
                ) { id ->
                    FontShelf.addToRow(id)
                    controller.updateSettings { FontShelf.apply(id, it) }
                    FontShelf.ensure(id)
                }
            }
            MediaTypesetPage.Highlight -> MediaTypesetHighlightPage(
                controller = controller,
                onBack = { page = MediaTypesetPage.Main },
            )
        }
    }
}

private val MEDIA_SPACINGS = listOf(1.6, null, 2.2)

@Composable
private fun MediaTypesetMainContent(
    controller: MediaReaderController,
    onOpenMoreFonts: () -> Unit,
    onOpenHighlight: () -> Unit,
) {
    val s = controller.settings
    val palette = remember { colorPalette() }
    val hlStyle = s.readHighlight ?: ReadHighlightStyle.TEXT
    val isDark = YY.dark
    val hlDot = remember(s.readHighlightColor, isDark, hlStyle, controller.paperTokens) {
        readHighlightPreviewColors(s.readHighlightColor, isDark, hlStyle, controller.paperTokens).first
    }
    Column(
        modifier = Modifier
            .fillMaxWidth()
            .verticalScroll(rememberScrollState())
            .padding(horizontal = 16.dp)
            .padding(bottom = 26.dp),
        verticalArrangement = Arrangement.spacedBy(12.dp),
    ) {
        MediaPaperStrip(controller)
        app.yuyue.me.FontTiles(
            selected = FontShelf.id(s),
            titled = false,
            strip = true,
            onMore = onOpenMoreFonts,
        ) { id ->
            controller.updateSettings { FontShelf.apply(id, it) }
            FontShelf.ensure(id)
        }
        Row(
            Modifier.fillMaxWidth().height(40.dp).background(YY.c.inset, RoundedCornerShape(12.dp)).padding(horizontal = 10.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(10.dp),
        ) {
            Text("A", fontFamily = FontFamily.Serif, fontSize = 13.sp, color = YY.c.t1)
            Slider(
                value = s.fontSize.toFloat(),
                onValueChange = { v -> controller.updateSettings { it.copy(fontSize = v.roundToInt().toDouble()) } },
                valueRange = 12f..34f,
                steps = 21,
                modifier = Modifier.weight(1f).semantics {
                    contentDescription = t("字号")
                    stateDescription = "${s.fontSize.roundToInt()}"
                },
                colors = SliderDefaults.colors(
                    thumbColor = YY.tint.fill,
                    activeTrackColor = YY.tint.fill,
                    inactiveTrackColor = YY.c.line,
                    activeTickColor = Color.Transparent,
                    inactiveTickColor = Color.Transparent,
                ),
            )
            Text("A", fontFamily = FontFamily.Serif, fontSize = 19.sp, color = YY.c.t1)
            Text("${s.fontSize.roundToInt()}", fontSize = 12.sp, fontWeight = FontWeight.Bold, color = YY.c.t1, style = YY.tnum)
        }
        Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
            Text(t("字重"), fontSize = 12.sp, color = YY.c.t2, modifier = Modifier.weight(1f))
            YYSegments(
                fontWeightOptions(),
                normalizeFontWeight(s.fontWeight),
                { w -> controller.updateSettings { it.copy(fontWeight = w) } },
                small = true,
                modifier = Modifier.width(210.dp),
            )
        }
        Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
            Text(t("行距"), fontSize = 12.sp, color = YY.c.t2, modifier = Modifier.weight(1f))
            YYSegments(
                MEDIA_SPACINGS.mapIndexed { i, _ -> i to listOf(t("紧凑"), t("适中"), t("宽松"))[i] },
                MEDIA_SPACINGS.indexOf(s.lineHeight),
                { i -> controller.updateSettings { it.copy(lineHeight = MEDIA_SPACINGS[i]) } },
                small = true,
                modifier = Modifier.width(210.dp),
            )
        }
        Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
            Text(t("边距"), fontSize = 12.sp, color = YY.c.t2, modifier = Modifier.weight(1f))
            YYSegments(
                bodyWidthOptions(),
                normalizeBodyWidth(s.bodyWidth),
                { w -> controller.updateSettings { it.copy(bodyWidth = w, insets = it.insets?.copy(left = null, right = null)) } },
                small = true,
                modifier = Modifier.width(210.dp),
            )
        }
        Row(
            modifier = Modifier
                .fillMaxWidth()
                .clip(RoundedCornerShape(10.dp))
                .clickable(onClick = onOpenHighlight)
                .padding(vertical = 8.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(8.dp),
        ) {
            Icon(Icons.highlighter, null, tint = YY.c.t2, modifier = Modifier.size(16.dp))
            Text(t("朗读高亮"), fontSize = 13.sp, color = YY.c.t1)
            Spacer(Modifier.weight(1f))
            Box(Modifier.size(8.5.dp).clip(CircleShape).background(hlDot))
            Text("${hlStyle.title()} · ${swatchLabel(s.readHighlightColor, palette)}", fontSize = 11.5.sp, color = YY.c.t2)
            Icon(Icons.chevronRight, null, tint = YY.c.t3, modifier = Modifier.size(15.dp))
        }
        SwitchRow(t("聚焦朗读"), controller.audioFocus) { on ->
            controller.setAudioFocusEnabled(on)
        }
    }
}

@Composable
private fun MediaPaperStrip(controller: MediaReaderController) {
    val einkOn = app.yuyue.design.LocalEInkOn.current
    val resolved = PaperAppearance.resolve(controller.settings)
    val choice = resolved.choiceID
    val follow = PaperAppearance.follow
    Column(Modifier.fillMaxWidth(), verticalArrangement = Arrangement.spacedBy(8.dp)) {
        Row(
            Modifier.fillMaxWidth().alpha(if (einkOn) 0.45f else 1f),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(8.dp),
        ) {
            Text(t("纸色"), style = YY.font(11f, FontWeight.SemiBold), color = YY.c.t2)
            Spacer(Modifier.weight(1f))
            Text(t("跟随外观"), style = YY.font(11f), color = YY.c.t2)
            Switch(
                checked = follow,
                onCheckedChange = { PaperAppearance.setFollow(it, controller.settings) { edit -> controller.updateSettings(edit) } },
                enabled = !einkOn,
                colors = SwitchDefaults.colors(
                    checkedTrackColor = YY.tint.fill,
                    checkedThumbColor = YY.c.card,
                    uncheckedTrackColor = YY.c.inset,
                    uncheckedBorderColor = YY.c.line,
                ),
            )
        }
        Row(
            Modifier.fillMaxWidth().alpha(if (einkOn) 0.45f else 1f).horizontalScroll(rememberScrollState()),
            horizontalArrangement = Arrangement.spacedBy(6.dp),
        ) {
            for (p in paperPresets) {
                PaperTile(
                    tokens = p.tokens,
                    texture = if (p == Paper.EINK) PaperTexture.GRAIN else PaperTexture.NONE,
                    name = t(p.tokens.name),
                    on = choice == p.tokens.id,
                    modifier = Modifier.clickable(enabled = !einkOn) {
                        PaperAppearance.pick(p, controller.settings) { controller.updateSettings(it) }
                    },
                )
            }
            for (mine in Papers.list) {
                PaperTile(
                    tokens = Papers.tokens(mine.id) ?: customTokens(mine),
                    texture = mine.texture,
                    name = mine.name,
                    on = choice == mine.id,
                    modifier = Modifier.clickable(enabled = !einkOn) {
                        PaperAppearance.pick(mine, controller.settings) { controller.updateSettings(it) }
                    },
                    bgImage = mine.bgImage,
                    bgImageMode = mine.bgImageMode ?: PaperImageMode.COVER,
                    bgImageOpacity = mine.bgImageOpacity ?: 1.0,
                )
            }
        }
    }
}

@Composable
private fun MediaTypesetHighlightPage(
    controller: MediaReaderController,
    onBack: () -> Unit,
) {
    val s = controller.settings
    val hlStyle = s.readHighlight ?: ReadHighlightStyle.TEXT
    val palette = remember { colorPalette() }
    val initialDark = YY.dark
    var previewDark by remember { mutableStateOf(initialDark) }
    val previewPaper = remember(previewDark) { (if (previewDark) Paper.KAMI_NIGHT else Paper.KAMI).tokens }
    val accent = remember(s.readHighlightColor, previewDark, hlStyle, previewPaper) {
        readHighlightPreviewColors(s.readHighlightColor, previewDark, hlStyle, previewPaper).first
    }
    Column(
        modifier = Modifier
            .fillMaxWidth()
            .padding(horizontal = 16.dp)
            .padding(bottom = 26.dp),
        verticalArrangement = Arrangement.spacedBy(12.dp),
    ) {
        Row(Modifier.fillMaxWidth().clickable(onClick = onBack).padding(vertical = 4.dp), verticalAlignment = Alignment.CenterVertically) {
            Icon(Icons.chevronLeft, null, tint = YY.tint.accent, modifier = Modifier.size(16.dp))
            Text(t("排版"), fontSize = 13.sp, fontWeight = FontWeight.SemiBold, color = YY.tint.accent)
            Spacer(Modifier.weight(1f))
            Text(t("朗读高亮"), fontSize = 13.5.sp, fontWeight = FontWeight.SemiBold, color = YY.c.t1)
            Spacer(Modifier.weight(1f))
        }
        ReadHighlightPreviewCard(
            style = hlStyle,
            colorSpec = s.readHighlightColor,
            previewDark = previewDark,
            onToggleDark = { previewDark = !previewDark },
        )
        ReadHighlightStyleRow(selected = hlStyle, accent = accent, compact = true) { picked ->
            controller.updateSettings { it.copy(readHighlight = picked) }
        }
        ColorSwatchStrip(selectedSpec = s.readHighlightColor, allowAuto = true, dark = previewDark) { picked ->
            controller.updateSettings { it.copy(readHighlightColor = picked) }
        }
        Text(
            "${hlStyle.title()} · ${swatchLabel(s.readHighlightColor, palette)}",
            fontSize = 11.sp,
            color = YY.c.t3,
        )
    }
}

// MARK: - 9. Media Companion Sheet (书伴伴读)

private data class MediaCompanionTurn(
    val id: String,
    val question: String,
    val answer: String,
    val streaming: Boolean = false,
    val error: String? = null,
)

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun MediaCompanionSheet(
    title: String,
    initialQuote: String?,
    transcriptWindowProvider: () -> String,
    onSaveThought: ((String) -> Unit)? = null,
    onCopy: (String) -> Unit,
    onDismiss: () -> Unit,
) {
    val scope = rememberCoroutineScope()
    val turns = remember { mutableStateListOf<MediaCompanionTurn>() }
    var quote by remember(initialQuote) { mutableStateOf(initialQuote?.trim()?.takeIf { it.isNotEmpty() }) }
    var input by remember { mutableStateOf("") }
    var activeJob by remember { mutableStateOf<Job?>(null) }
    val listState = rememberLazyListState()

    fun send(rawQuestion: String) {
        val q = rawQuestion.trim()
        if (q.isEmpty() || activeJob?.isActive == true) return
        val cfg = CompanionConfig.current
        val turnId = "t-${System.currentTimeMillis()}"
        if (cfg == null || !cfg.isReady) {
            turns += MediaCompanionTurn(turnId, q, "", error = t("尚未配置书伴服务，请在「设置 · 书伴」中添加服务商"))
            return
        }
        val activeQuote = quote
        quote = null
        input = ""
        turns += MediaCompanionTurn(turnId, q, "", streaming = true)
        val ctx = transcriptWindowProvider().trim()
        val system = "你是语阅的随听伴读助手。请基于当前有声书/播客的逐字稿上下文，简洁、准确、温和地使用${Companion.replyLanguage}回答读者问题。"
        val prompt = buildString {
            append("【当前收听内容】").append(title).append('\n')
            if (ctx.isNotEmpty()) append("【附近文稿】\n").append(ctx.take(2400)).append("\n\n")
            if (!activeQuote.isNullOrEmpty()) append("【读者选中的句子】\n").append(activeQuote).append("\n\n")
            append("【读者的问题】\n").append(q)
        }
        activeJob = scope.launch {
            try {
                val reply = Companion.answer(
                    config = cfg,
                    system = system,
                    prompt = prompt,
                    maxTokens = 1024,
                    source = CompanionUsage.Source.Chat,
                    onStream = { partial ->
                        val clean = BookCompanion.stripThinking(partial).first
                        val idx = turns.indexOfFirst { it.id == turnId }
                        if (idx >= 0) turns[idx] = turns[idx].copy(answer = clean)
                    },
                )
                val clean = BookCompanion.stripThinking(reply).first.trim()
                val idx = turns.indexOfFirst { it.id == turnId }
                if (idx >= 0) turns[idx] = turns[idx].copy(answer = clean, streaming = false)
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                val idx = turns.indexOfFirst { it.id == turnId }
                if (idx >= 0) turns[idx] = turns[idx].copy(streaming = false, error = e.message ?: t("回答失败，请稍后重试"))
            }
        }
    }

    LaunchedEffect(turns.size) {
        if (turns.isNotEmpty()) runCatching { listState.animateScrollToItem(turns.lastIndex) }
    }

    ModalBottomSheet(
        onDismissRequest = {
            activeJob?.cancel()
            onDismiss()
        },
        sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true),
        containerColor = YY.c.card,
        dragHandle = { YYSheetDragHandle() },
    ) {
        SyncDialogSystemBars()
        Column(
            modifier = Modifier
                .fillMaxWidth()
                .heightIn(min = 320.dp, max = 560.dp)
                .imePadding()
                .padding(horizontal = 16.dp)
                .padding(bottom = 18.dp),
            verticalArrangement = Arrangement.spacedBy(10.dp),
        ) {
            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                Icon(Icons.sparkle, null, tint = YY.tint.accent, modifier = Modifier.size(16.dp))
                Text(t("问书伴"), fontSize = 15.sp, fontWeight = FontWeight.Bold, color = YY.c.t1)
                Spacer(Modifier.weight(1f))
                Text(title, fontSize = 11.5.sp, color = YY.c.t3, maxLines = 1, overflow = TextOverflow.Ellipsis, modifier = Modifier.widthIn(max = 180.dp))
            }
            quote?.let { qText ->
                Row(
                    modifier = Modifier
                        .fillMaxWidth()
                        .clip(RoundedCornerShape(10.dp))
                        .background(YY.c.inset)
                        .padding(horizontal = 10.dp, vertical = 7.dp),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                ) {
                    Text("“$qText”", fontSize = 12.sp, color = YY.c.t2, maxLines = 2, overflow = TextOverflow.Ellipsis, modifier = Modifier.weight(1f))
                    MediaSmallIconButton(Icons.close, t("移除引用")) { quote = null }
                }
            }
            if (turns.isEmpty()) {
                Row(Modifier.fillMaxWidth().horizontalScroll(rememberScrollState()), horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                    for (chip in listOf(t("解释这段话"), t("提炼核心观点"), t("延伸思考"))) {
                        MediaActionChip(Icons.sparkle, chip) { send(chip) }
                    }
                }
            }
            LazyColumn(
                state = listState,
                modifier = Modifier.weight(1f).fillMaxWidth(),
                verticalArrangement = Arrangement.spacedBy(10.dp),
            ) {
                items(turns, key = { it.id }) { turn ->
                    MediaCompanionTurnCard(turn = turn, onSaveThought = onSaveThought, onCopy = onCopy)
                }
            }
            MediaCompanionInputRow(
                value = input,
                busy = activeJob?.isActive == true,
                onValueChange = { input = it },
                onSend = { send(input) },
            )
        }
    }
}

@Composable
private fun MediaCompanionTurnCard(
    turn: MediaCompanionTurn,
    onSaveThought: ((String) -> Unit)?,
    onCopy: (String) -> Unit,
) {
    Column(
        modifier = Modifier
            .fillMaxWidth()
            .clip(RoundedCornerShape(12.dp))
            .background(YY.c.bg)
            .border(0.5.dp, YY.c.line, RoundedCornerShape(12.dp))
            .padding(12.dp),
        verticalArrangement = Arrangement.spacedBy(6.dp),
    ) {
        Text(turn.question, fontSize = 12.5.sp, fontWeight = FontWeight.SemiBold, color = YY.c.t1)
        when {
            turn.error != null -> Text(turn.error, fontSize = 12.5.sp, color = YY.c.danger)
            turn.answer.isNotEmpty() -> Text(turn.answer, fontFamily = YY.serif, fontSize = 14.sp, lineHeight = 21.sp, color = YY.c.t1)
            turn.streaming -> Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                CircularProgressIndicator(Modifier.size(13.dp), strokeWidth = 1.8.dp, color = YY.tint.accent)
                Text(t("思考中…"), fontSize = 12.sp, color = YY.c.t3)
            }
        }
        if (!turn.streaming && turn.answer.isNotEmpty()) {
            Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                MediaActionChip(Icons.copy, t("复制")) { onCopy(turn.answer) }
                if (onSaveThought != null) {
                    MediaActionChip(Icons.noteEdit, t("存为想法")) { onSaveThought(turn.answer) }
                }
            }
        }
    }
}

@Composable
private fun MediaCompanionInputRow(
    value: String,
    busy: Boolean,
    onValueChange: (String) -> Unit,
    onSend: () -> Unit,
) {
    val canSend = value.isNotBlank() && !busy
    Row(
        modifier = Modifier.fillMaxWidth(),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(8.dp),
    ) {
        Box(
            modifier = Modifier
                .weight(1f)
                .heightIn(min = 38.dp)
                .clip(RoundedCornerShape(11.dp))
                .background(YY.c.inset)
                .border(0.5.dp, YY.c.line, RoundedCornerShape(11.dp))
                .padding(horizontal = 12.dp, vertical = 9.dp),
            contentAlignment = Alignment.CenterStart,
        ) {
            BasicTextField(
                value = value,
                onValueChange = onValueChange,
                textStyle = TextStyle(fontSize = 13.5.sp, color = YY.c.t1),
                cursorBrush = SolidColor(YY.tint.accent),
                keyboardOptions = KeyboardOptions(imeAction = ImeAction.Send),
                keyboardActions = KeyboardActions(onSend = { onSend() }),
                modifier = Modifier.fillMaxWidth(),
                decorationBox = { inner ->
                    if (value.isEmpty()) Text(t("关于当前内容，想问书伴什么…"), fontSize = 13.sp, color = YY.c.t3)
                    inner()
                },
            )
        }
        Box(
            modifier = Modifier
                .size(38.dp)
                .clip(CircleShape)
                .background(if (canSend) YY.tint.fill else YY.c.inset)
                .clickable(enabled = canSend, onClickLabel = t("提问"), onClick = onSend),
            contentAlignment = Alignment.Center,
        ) {
            if (busy) {
                CircularProgressIndicator(Modifier.size(15.dp), strokeWidth = 2.dp, color = YY.c.t2)
            } else {
                Icon(Icons.send, t("提问"), tint = if (canSend) YY.c.card else YY.c.t3, modifier = Modifier.size(16.dp))
            }
        }
    }
}
