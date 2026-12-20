package app.yuyue.me

import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.ExperimentalFoundationApi
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.combinedClickable
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.Icon
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.Text
import androidx.compose.material3.rememberModalBottomSheetState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.drawWithContent
import androidx.compose.ui.draw.rotate
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.drawscope.clipRect
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import app.yuyue.design.Icons
import app.yuyue.design.YYSheetDragHandle
import app.yuyue.design.YY
import app.yuyue.design.YYOpenLabel
import app.yuyue.reader.FontShelf
import app.yuyue.t
import uniffi.yuyue_core.FontKind

// 字体 in 设置 › 阅读, as on iPhone and Mac: 永 in each face in a row of tiles — 系统、宋体、
// 霞鹜文楷, the faces you've picked, then 更多. A face coming down fills with ink from the bottom,
// its name turned to the per cent; tapped then, it stops. 更多 opens a sheet over half the page,
// the sample still showing above it: a face tapped there is chosen, fetched, and joins the row.

@Composable
internal fun FontTiles(
    selected: String,
    titled: Boolean = true,
    title: String = t("字体"),
    detail: String? = null,
    fallbackId: String? = null,
    isUiFont: Boolean = false,
    strip: Boolean = false,
    onMore: (() -> Unit)? = null,
    choose: (String) -> Unit,
) {
    var more by remember { mutableStateOf(false) }
    var asking by remember { mutableStateOf<Confirm?>(null) }
    @Suppress("UNUSED_EXPRESSION") FontShelf.version
    @Suppress("UNUSED_EXPRESSION") if (isUiFont) FontShelf.uiRowVersion else FontShelf.rowVersion
    val activeBuiltIn = if (isUiFont) FontShelf.uiBuiltIn else FontShelf.builtIn
    val row = if (isUiFont) FontShelf.uiRow() else FontShelf.row()
    val ids = buildList {
        addAll(activeBuiltIn)
        for (id in row) if (id !in this) add(id)
        if (selected !in this) add(selected)
    }
    Column(
        if (titled) Modifier.padding(top = YY.s(12), bottom = YY.s(8)) else Modifier,
        verticalArrangement = Arrangement.spacedBy(YY.s(8)),
    ) {
        if (titled) {
            Column(verticalArrangement = Arrangement.spacedBy(YY.s(2))) {
                Text(title, style = YY.font(11.5f, FontWeight.Medium), color = YY.c.t1)
                detail?.let { Text(it, style = YY.font(10f), color = YY.c.t2) }
            }
        }
        if (strip) {
            val scroll = rememberScrollState()
            val at = ids.indexOf(selected)
            val step = with(LocalDensity.current) { (YY.s(64) + YY.s(5)).roundToPx() }
            LaunchedEffect(selected) { if (at > 2) scroll.animateScrollTo((at - 2) * step) }
            Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                Row(
                    Modifier.weight(1f).horizontalScroll(scroll),
                    horizontalArrangement = Arrangement.spacedBy(YY.s(5)),
                ) {
                    for (id in ids) {
                        FontTile(
                            id = id,
                            on = id == selected,
                            removable = id !in activeBuiltIn,
                            modifier = Modifier.width(YY.s(64)),
                            compact = true,
                            choose = choose,
                            remove = {
                                if (isUiFont) FontShelf.removeFromUiRow(id) else FontShelf.removeFromRow(id)
                                if (id == selected) choose(fallbackId ?: fallback(id))
                            },
                            delete = {
                                asking = Confirm(t("删除%@？", FontShelf.name(id)),
                                    FontShelf.size(id)?.let { t("本机上的 %@ 字体文件将被删除，需要时可重新下载。", it) } ?: t("导入语阅的字体文件将被删除。"), t("删除")) {
                                    val was = id == selected
                                    FontShelf.delete(id)
                                    if (was) choose(fallbackId ?: fallback(id))
                                }
                            },
                        )
                    }
                }
                Box(Modifier.padding(start = 6.dp).width(0.5.dp).height(44.dp).background(YY.c.line))
                MoreTile(Modifier.padding(start = 6.dp).width(52.dp), compact = true) { if (onMore != null) onMore() else more = true }
            }
        } else {
            val cells: List<String?> = ids + listOf(null)
            Column(verticalArrangement = Arrangement.spacedBy(YY.s(6))) {
                for (line in cells.chunked(4)) Row(horizontalArrangement = Arrangement.spacedBy(YY.s(6))) {
                    for (id in line) {
                        if (id == null) MoreTile(Modifier.weight(1f)) { if (onMore != null) onMore() else more = true }
                        else FontTile(
                            id = id,
                            on = id == selected,
                            removable = id !in activeBuiltIn,
                            modifier = Modifier.weight(1f),
                            choose = choose,
                            remove = {
                                if (isUiFont) FontShelf.removeFromUiRow(id) else FontShelf.removeFromRow(id)
                                if (id == selected) choose(fallbackId ?: fallback(id))
                            },
                            delete = {
                                asking = Confirm(t("删除%@？", FontShelf.name(id)),
                                    FontShelf.size(id)?.let { t("本机上的 %@ 字体文件将被删除，需要时可重新下载。", it) } ?: t("导入语阅的字体文件将被删除。"), t("删除")) {
                                    val was = id == selected
                                    FontShelf.delete(id)
                                    if (was) choose(fallbackId ?: fallback(id))
                                }
                            },
                        )
                    }
                    repeat(4 - line.size) { Spacer(Modifier.weight(1f)) }
                }
            }
        }
    }
    if (more) MoreFonts(selected, isUiFont = isUiFont, close = { more = false }) { id ->
        if (isUiFont) FontShelf.addToUiRow(id) else FontShelf.addToRow(id)
        choose(id)
    }
    ConfirmHost(asking) { asking = null }
}

private fun fallback(id: String) = when (FontShelf.kind(id)) {
    FontKind.HEI -> "system"
    FontKind.KAI, FontKind.HAND -> "wenkai"
    else -> "serif"
}

/** 永 in a face; not here yet, a pale 永 with the ink rising in it as the face comes down. */
@Composable
internal fun InkGlyph(id: String, size: Float, text: String = "永") {
    if (id == "publisher") {
        Box(contentAlignment = Alignment.Center) {
            Icon(Icons.bookClosed, null, tint = YY.c.t1, modifier = Modifier.size((size * 0.95f).dp))
        }
        return
    }
    val ready = FontShelf.isReady(id)
    val family = FontShelf.family(id)
    val p = FontShelf.progress[id] ?: 0f
    Box {
        if (ready) Text(text, fontFamily = family, fontSize = size.sp, color = YY.c.t1)
        else {
            Text(text, fontFamily = family, fontSize = size.sp, color = YY.c.t1.copy(alpha = 0.18f))
            Text(text, fontFamily = family, fontSize = size.sp, color = YY.c.t1, modifier = Modifier.drawWithContent {
                clipRect(top = this.size.height * (1 - p)) { this@drawWithContent.drawContent() }
            })
        }
    }
}

@OptIn(ExperimentalFoundationApi::class)
@Composable
private fun FontTile(id: String, on: Boolean, removable: Boolean, modifier: Modifier, compact: Boolean = false, choose: (String) -> Unit, remove: () -> Unit, delete: () -> Unit) {
    var menu by remember { mutableStateOf(false) }
    val p = FontShelf.progress[id]
    val failed = p == null && FontShelf.failure[id] != null
    val needsDownload = p == null && !failed && !FontShelf.isReady(id) && FontShelf.size(id) != null
    val tileMinHeight = if (compact) YY.s(50) else YY.s(58)
    Box(modifier) {
        Box(
            Modifier.fillMaxWidth().heightIn(min = tileMinHeight).clip(RoundedCornerShape(YY.s(10))).background(YY.c.card)
                .border(if (on) 1.5.dp else 0.5.dp, if (on) YY.tint.accent else YY.c.line, RoundedCornerShape(YY.s(10)))
                .combinedClickable(onLongClick = { if (removable) menu = true }) {
                    if (p != null) FontShelf.cancel(id) else choose(id)
                },
        ) {
            Column(
                Modifier.fillMaxWidth().padding(horizontal = YY.s(4), vertical = if (compact) YY.s(6) else YY.s(8)),
                horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(if (compact) YY.s(3) else YY.s(4)),
            ) {
                InkGlyph(id, if (compact) 18f else 20f)
                Text(
                    p?.let { "${(it * 100).toInt()}%" } ?: if (failed) t("重试") else FontShelf.name(id),
                    style = YY.font(9f, if (on) FontWeight.SemiBold else FontWeight.Normal, tnum = true),
                    color = when { failed -> YY.c.danger; on -> YY.c.t1; else -> YY.c.t2 },
                    maxLines = 1,
                    softWrap = false,
                    overflow = TextOverflow.Ellipsis,
                    textAlign = TextAlign.Center,
                )
            }
            if (needsDownload) {
                Icon(
                    Icons.download, null, tint = YY.c.t3,
                    modifier = Modifier.align(Alignment.TopEnd).padding(top = YY.s(4), end = YY.s(4)).size(YY.s(9)),
                )
            }
        }
        DropdownMenu(menu, { menu = false }, containerColor = YY.c.card) {
            DropdownMenuItem({ Text(t("从列表中移除"), color = YY.c.t1) }, { menu = false; remove() })
            if (FontShelf.isReady(id)) DropdownMenuItem({ Text(t("删除字体"), color = YY.c.danger) }, { menu = false; delete() })
        }
    }
}

/** The last tile: three 永 cards fanned, as on the Mac. */
@Composable
private fun MoreTile(modifier: Modifier, compact: Boolean = false, open: () -> Unit) {
    Column(
        modifier.heightIn(min = if (compact) YY.s(50) else YY.s(58)).clip(RoundedCornerShape(YY.s(10))).background(YY.c.card)
            .border(0.8.dp, YY.c.line, RoundedCornerShape(YY.s(10)))
            .clickable(onClick = open).padding(horizontal = YY.s(4), vertical = if (compact) YY.s(6) else YY.s(8)),
        horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(if (compact) YY.s(3) else YY.s(4)),
    ) {
        Box(Modifier.height(if (compact) YY.s(22) else YY.s(24)), contentAlignment = Alignment.Center) {
            MoreCard(FontShelf.family("wenkai"), Modifier.offset(x = (-4.5).dp).rotate(-10f))
            MoreCard(FontFamily.SansSerif, Modifier.offset(x = 4.5.dp).rotate(8f))
            MoreCard(FontFamily.Serif)
        }
        Text(t("更多"), style = YY.font(9f), color = YY.c.t2, maxLines = 1, softWrap = false, overflow = TextOverflow.Ellipsis, textAlign = TextAlign.Center)
    }
}

@Composable
private fun MoreCard(family: FontFamily, modifier: Modifier = Modifier) {
    Box(
        modifier.width(YY.s(16)).height(YY.s(19)).clip(RoundedCornerShape(YY.s(3)))
            .background(YY.c.card).border(0.5.dp, YY.c.line, RoundedCornerShape(YY.s(3))),
        contentAlignment = Alignment.Center,
    ) {
        Text("永", fontFamily = family, fontSize = 9.5.sp, color = YY.c.t2)
    }
}

private enum class Kind { SONG, KAI, HEI, MINE }

@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun MoreFonts(selected: String, isUiFont: Boolean = false, close: () -> Unit, choose: (String) -> Unit) {
    ModalBottomSheet(close, sheetState = rememberModalBottomSheetState(), containerColor = YY.c.bg, scrimColor = Color.Black.copy(alpha = 0.12f), dragHandle = { YYSheetDragHandle() }) {
        MoreFontsContent(selected, back = null, isUiFont = isUiFont, modifier = Modifier.padding(horizontal = YY.s(16)).navigationBarsPadding(), choose = choose)
    }
}

/** The 更多字体 picker body: used inside a sheet in 设置 › 阅读 and as a pushed page inside Aa. */
@Composable
internal fun MoreFontsContent(selected: String, back: (() -> Unit)?, isUiFont: Boolean = false, modifier: Modifier = Modifier, choose: (String) -> Unit) {
    val context = LocalContext.current
    var kind by remember {
        mutableStateOf(when {
            selected.startsWith("file:") -> Kind.MINE
            else -> when (FontShelf.kind(selected)) { FontKind.HEI -> Kind.HEI; FontKind.KAI, FontKind.HAND -> Kind.KAI; else -> Kind.SONG }
        })
    }
    var failed by remember { mutableStateOf(false) }
    val pick = rememberLauncherForActivityResult(ActivityResultContracts.OpenDocument()) { uri ->
        if (uri == null) return@rememberLauncherForActivityResult
        val id = FontShelf.add(context, uri)
        failed = id == null
        if (id != null) { kind = Kind.MINE; choose(id) }
    }
    @Suppress("UNUSED_EXPRESSION") FontShelf.version
    val base = if (isUiFont) FontShelf.builtIn.filter { it != "publisher" } else FontShelf.builtIn
    val all = base + FontShelf.catalog.map { it.id }.filter { it !in FontShelf.builtIn }
    val ids = when (kind) {
        Kind.MINE -> FontShelf.files.map { "file:$it" }
        Kind.SONG -> all.filter { FontShelf.kind(it) == FontKind.SONG || FontShelf.kind(it) == FontKind.FANG }
        Kind.KAI -> all.filter { FontShelf.kind(it) == FontKind.KAI || FontShelf.kind(it) == FontKind.HAND }
        Kind.HEI -> all.filter { FontShelf.kind(it) == FontKind.HEI }
    }
    Column(modifier) {
        if (back != null) {
            Row(Modifier.fillMaxWidth().height(40.dp), verticalAlignment = Alignment.CenterVertically) {
                Row(Modifier.clickable(onClick = back), verticalAlignment = Alignment.CenterVertically) {
                    Icon(Icons.chevronLeft, null, tint = YY.tint.accent, modifier = Modifier.size(18.dp))
                    Text(t("排版"), fontSize = 13.sp, fontWeight = FontWeight.SemiBold, color = YY.tint.accent)
                }
                Spacer(Modifier.weight(1f))
                Text(t("更多字体"), style = YY.font(13f, FontWeight.SemiBold), color = YY.c.t1)
                Spacer(Modifier.weight(1f))
                Spacer(Modifier.size(44.dp))
            }
        } else {
            Text(t("更多字体"), style = YY.font(14f, FontWeight.Medium), color = YY.c.t1, modifier = Modifier.padding(bottom = YY.s(10)))
        }
        Row(Modifier.horizontalScroll(rememberScrollState()).padding(top = if (back != null) YY.s(4) else 0.dp, bottom = YY.s(8)), horizontalArrangement = Arrangement.spacedBy(YY.s(6))) {
            for (k in Kind.entries) {
                val on = k == kind
                val (mark, family) = when (k) {
                    Kind.SONG -> "宋" to FontFamily.Serif
                    Kind.KAI -> "楷" to FontShelf.family("wenkai")
                    Kind.HEI -> "黑" to FontFamily.SansSerif
                    Kind.MINE -> "" to FontFamily.Default
                }
                Row(
                    Modifier.clip(CircleShape).background(YY.c.card).border(if (on) 1.dp else 0.5.dp, if (on) YY.c.t1 else YY.c.line, CircleShape)
                        .clickable { kind = k }.padding(horizontal = YY.s(10), vertical = YY.s(4)),
                    verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(YY.s(4)),
                ) {
                    if (mark.isNotEmpty()) Text(mark, fontFamily = family, fontSize = 14.sp, color = YY.c.t1)
                    Text(when (k) { Kind.SONG -> t("宋体"); Kind.KAI -> t("楷体"); Kind.HEI -> t("黑体"); Kind.MINE -> t("自定义导入") },
                        style = YY.font(10.5f, if (on) FontWeight.SemiBold else FontWeight.Normal), color = if (on) YY.c.t1 else YY.c.t2)
                }
            }
        }
        Column(Modifier.heightIn(max = 360.dp).verticalScroll(rememberScrollState()).padding(bottom = if (back != null) 0.dp else YY.s(16))) {
            if (kind == Kind.MINE && ids.isEmpty()) {
                Column(
                    Modifier
                        .fillMaxWidth()
                        .padding(top = YY.s(6), bottom = YY.s(10))
                        .clip(RoundedCornerShape(YY.s(12)))
                        .background(YY.c.inset.copy(alpha = 0.6f))
                        .border(0.5.dp, YY.c.line, RoundedCornerShape(YY.s(12)))
                        .padding(horizontal = YY.s(14), vertical = YY.s(16)),
                    horizontalAlignment = Alignment.CenterHorizontally,
                    verticalArrangement = Arrangement.spacedBy(YY.s(4)),
                ) {
                    Text(
                        t("还没有自定义字体"),
                        style = YY.font(12f, FontWeight.Medium),
                        color = YY.c.t1,
                        textAlign = TextAlign.Center,
                    )
                    Text(
                        t("支持导入 .ttf、.otf 字体文件，仅保存在本机。"),
                        style = YY.font(10.5f),
                        color = YY.c.t3,
                        textAlign = TextAlign.Center,
                    )
                }
            }
            for (id in ids) FontLineRow(id, id == selected) { if (FontShelf.progress[id] == null) choose(id) }
            Row(
                Modifier.fillMaxWidth().heightIn(min = YY.s(40)).clip(RoundedCornerShape(YY.s(10)))
                    .clickable { pick.launch(arrayOf("font/ttf", "font/otf", "application/x-font-ttf", "application/x-font-otf", "application/octet-stream", "font/*")) }
                    .padding(horizontal = YY.s(10)),
                verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(YY.s(8)),
            ) {
                Icon(Icons.add, null, tint = YY.c.t2, modifier = Modifier.size(YY.s(16)))
                YYOpenLabel(t("从文件添加"), style = YY.font(11.5f), color = YY.c.t2)
            }
            if (failed) Text(t("无法识别此字体文件，请选择有效的 TTF 或 OTF 字体"), style = YY.font(10f), color = YY.c.danger, modifier = Modifier.padding(horizontal = YY.s(10)))
        }
    }
}

@Composable
private fun FontLineRow(id: String, on: Boolean, pick: () -> Unit) {
    val p = FontShelf.progress[id]
    val ready = FontShelf.isReady(id)
    Row(
        Modifier.fillMaxWidth().heightIn(min = YY.s(48)).clip(RoundedCornerShape(YY.s(10)))
            .background(if (on) YY.c.inset.copy(alpha = 0.8f) else Color.Transparent).clickable(onClick = pick).padding(horizontal = YY.s(10)),
        verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(YY.s(10)),
    ) {
        Column(Modifier.weight(1f)) {
            Text(FontShelf.name(id), fontFamily = FontShelf.family(id), fontSize = 18.sp, color = YY.c.t1)
            val size = FontShelf.size(id) ?: ""
            Text(when {
                id == "publisher" -> t("保留精排书内置字体（正文、注释、批注等）")
                id == "system" -> t("跟随手机系统字体")
                id == "serif" -> t("语阅自带")
                id.startsWith("file:") -> t("从文件添加")
                p != null -> t("开源 · %@ · 下载中 %lld%%", size, (p * 100).toInt())
                ready -> t("开源 · %@ · 已下载", size)
                else -> t("开源 · %@", size)
            }, style = YY.font(9.5f), color = YY.c.t3, maxLines = 1)
        }
        if (p != null) CircularProgressIndicator(progress = { p }, color = YY.c.t1, trackColor = YY.c.line, strokeWidth = 2.dp, modifier = Modifier.size(YY.s(15)))
        else if (!ready) Icon(Icons.download, null, tint = YY.c.t3, modifier = Modifier.size(YY.s(15)))
    }
}
