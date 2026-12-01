package app.yuyue.reader

import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.animateColorAsState
import androidx.compose.animation.core.animateDpAsState
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.Icon
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Slider
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.rememberModalBottomSheetState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import app.yuyue.design.Icons
import app.yuyue.design.YY
import app.yuyue.design.YYMotion
import app.yuyue.design.YYNote
import app.yuyue.design.YYPaper
import app.yuyue.design.YYSheetDragHandle
import app.yuyue.design.YYSheetHeader
import app.yuyue.design.pressable
import app.yuyue.library.Library
import app.yuyue.t
import uniffi.yuyue_core.ColorSwatch
import uniffi.yuyue_core.Paper
import uniffi.yuyue_core.ReadHighlightStyle
import uniffi.yuyue_core.ReaderSettings
import uniffi.yuyue_core.colorPalette
import uniffi.yuyue_core.resolveColorPair
import kotlin.math.roundToInt

private val AUTO_LIGHT_COLOR = Color(0xFF1F5CC4)
private val AUTO_DARK_COLOR = Color(0xFF7BB6FA)

val READ_HIGHLIGHT_STYLES: List<ReadHighlightStyle> = listOf(
    ReadHighlightStyle.TEXT,
    ReadHighlightStyle.FILL,
    ReadHighlightStyle.SWEEP,
    ReadHighlightStyle.FOCUS,
    ReadHighlightStyle.LINE,
)

fun ReadHighlightStyle.cssName(): String = when (this) {
    ReadHighlightStyle.TEXT -> "text"
    ReadHighlightStyle.FILL -> "fill"
    ReadHighlightStyle.SWEEP -> "sweep"
    ReadHighlightStyle.FOCUS -> "focus"
    ReadHighlightStyle.LINE -> "line"
}

fun ReadHighlightStyle.title(): String = when (this) {
    ReadHighlightStyle.TEXT -> t("文字变色")
    ReadHighlightStyle.FILL -> t("底色高亮")
    ReadHighlightStyle.SWEEP -> t("流光扫读")
    ReadHighlightStyle.FOCUS -> t("聚光专注")
    ReadHighlightStyle.LINE -> t("墨线")
}

fun ReadHighlightStyle.detail(): String = when (this) {
    ReadHighlightStyle.TEXT -> t("朗读中的句子直接变色，干净无下划线")
    ReadHighlightStyle.FILL -> t("柔和荧光底色贴合字高，醒目不刺眼")
    ReadHighlightStyle.SWEEP -> t("柔光底色随声音进度流畅推进")
    ReadHighlightStyle.FOCUS -> t("柔化周围文字，视线自然聚焦当前句")
    ReadHighlightStyle.LINE -> t("经典细墨线随声音在句底生长")
}

fun inkColorsCss(spec: String?): String? {
    val s = spec?.trim()?.takeIf { it.isNotEmpty() } ?: return null
    val p = resolveColorPair(s, null)
    return "--yy-read-l:${p.light};--yy-read-d:${p.dark};--yy-read-bg-l:${p.bgLight};--yy-read-bg-d:${p.bgDark}"
}

fun readHighlightPreviewColors(spec: String?, dark: Boolean, style: ReadHighlightStyle, paper: YYPaper): Pair<Color, Color> {
    if (!spec.isNullOrBlank()) {
        val p = resolveColorPair(spec, null)
        val fg = hexColor(if (dark) p.dark else p.light)
        return fg to fg.copy(alpha = if (dark) 0.30f else 0.22f)
    }
    return when (style) {
        ReadHighlightStyle.LINE -> paper.accent to paper.accent.copy(alpha = if (dark) 0.28f else 0.20f)
        ReadHighlightStyle.FILL, ReadHighlightStyle.SWEEP, ReadHighlightStyle.FOCUS -> {
            if (dark) {
                val gold = Color(0xFFE9D28C)
                gold to gold.copy(alpha = 0.24f)
            } else {
                Color(0xFFC8921A) to Color(0xFFEFE3B8).copy(alpha = 0.86f)
            }
        }
        ReadHighlightStyle.TEXT -> {
            val fg = if (dark) AUTO_DARK_COLOR else AUTO_LIGHT_COLOR
            fg to fg.copy(alpha = if (dark) 0.28f else 0.21f)
        }
    }
}

fun swatchLabel(spec: String?, palette: List<ColorSwatch>): String {
    if (spec.isNullOrBlank()) return t("跟随纸色")
    return palette.firstOrNull { it.id.equals(spec, ignoreCase = true) }?.name ?: spec.uppercase()
}

@Composable
fun ReadHighlightPreviewCard(
    style: ReadHighlightStyle,
    colorSpec: String?,
    previewDark: Boolean,
    onToggleDark: () -> Unit,
) {
    val paper = remember(previewDark) { (if (previewDark) Paper.KAMI_NIGHT else Paper.KAMI).tokens }
    val (fg, bg) = remember(colorSpec, previewDark, style, paper) {
        readHighlightPreviewColors(colorSpec, previewDark, style, paper)
    }
    val dimOther = if (style == ReadHighlightStyle.FOCUS) 0.34f else 1f
    val borderColor = if (previewDark) Color.White.copy(alpha = 0.12f) else YY.c.line

    Column(
        modifier = Modifier
            .fillMaxWidth()
            .clip(RoundedCornerShape(12.dp))
            .background(paper.bg)
            .border(0.5.dp, borderColor, RoundedCornerShape(12.dp))
            .padding(horizontal = 14.dp, vertical = 12.dp),
        verticalArrangement = Arrangement.spacedBy(7.dp),
    ) {
        Row(verticalAlignment = Alignment.CenterVertically, modifier = Modifier.fillMaxWidth()) {
            Text(t("朗读效果预览"), style = YY.font(10f, FontWeight.Medium), color = paper.ink.copy(alpha = 0.5f))
            Spacer(Modifier.weight(1f))
            Row(
                modifier = Modifier
                    .clip(CircleShape)
                    .background(paper.ink.copy(alpha = 0.08f))
                    .clickable(onClick = onToggleDark)
                    .padding(horizontal = 8.dp, vertical = 3.dp),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(4.dp),
            ) {
                Icon(
                    if (previewDark) Icons.moon else Icons.appearance,
                    null,
                    tint = paper.ink.copy(alpha = 0.75f),
                    modifier = Modifier.size(11.dp),
                )
                Text(
                    if (previewDark) t("夜间纸") else t("日间纸"),
                    style = YY.font(9.5f, FontWeight.Medium),
                    color = paper.ink.copy(alpha = 0.75f),
                )
            }
        }

        Text(
            t("他往车外看了看，说："),
            fontFamily = FontFamily.Serif,
            fontSize = 13.5.sp,
            color = paper.ink,
            modifier = Modifier.alpha(dimOther),
        )

        val quote = t("“我买几个橘子去。你就在此地，不要走动。”")
        val splitIdx = (quote.length * 0.65).toInt().coerceIn(1, maxOf(1, quote.length))
        val spokenQuote = quote.substring(0, splitIdx)
        val unspokenQuote = quote.substring(splitIdx)
        val boxPadH = if (style == ReadHighlightStyle.FILL || style == ReadHighlightStyle.SWEEP || style == ReadHighlightStyle.FOCUS) 5.dp else 0.dp
        val boxPadV = if (style == ReadHighlightStyle.FILL || style == ReadHighlightStyle.SWEEP || style == ReadHighlightStyle.FOCUS) 2.dp else 0.dp

        Column {
            Box(
                modifier = Modifier
                    .clip(RoundedCornerShape(3.dp))
                    .then(
                        when (style) {
                            ReadHighlightStyle.FILL -> Modifier.background(
                                Brush.horizontalGradient(
                                    0f to bg,
                                    0.66f to bg,
                                    0.665f to Color.Transparent,
                                    1f to Color.Transparent,
                                )
                            )
                            ReadHighlightStyle.FOCUS -> Modifier.background(
                                Brush.horizontalGradient(
                                    0f to bg.copy(alpha = 0.62f),
                                    0.66f to bg.copy(alpha = 0.62f),
                                    0.665f to Color.Transparent,
                                    1f to Color.Transparent,
                                )
                            )
                            ReadHighlightStyle.SWEEP -> Modifier.background(
                                Brush.horizontalGradient(
                                    0f to bg.copy(alpha = bg.alpha * 0.55f),
                                    0.52f to bg,
                                    0.66f to fg.copy(alpha = 0.36f),
                                    0.665f to Color.Transparent,
                                    1f to Color.Transparent,
                                )
                            )
                            else -> Modifier
                        }
                    )
                    .padding(horizontal = boxPadH, vertical = boxPadV),
            ) {
                val spokenColor = when (style) {
                    ReadHighlightStyle.TEXT -> fg
                    ReadHighlightStyle.FOCUS -> if (!colorSpec.isNullOrBlank()) fg else paper.ink
                    else -> paper.ink
                }
                Text(
                    text = androidx.compose.ui.text.buildAnnotatedString {
                        pushStyle(androidx.compose.ui.text.SpanStyle(color = spokenColor))
                        append(spokenQuote)
                        pop()
                        pushStyle(androidx.compose.ui.text.SpanStyle(color = paper.ink))
                        append(unspokenQuote)
                        pop()
                    },
                    fontFamily = FontFamily.Serif,
                    fontSize = 13.5.sp,
                    fontWeight = if (style == ReadHighlightStyle.FOCUS) FontWeight.Medium else FontWeight.Normal,
                )
            }
            if (style == ReadHighlightStyle.LINE) {
                Spacer(Modifier.height(2.dp))
                Box(Modifier.fillMaxWidth(0.66f).height(2.dp).background(fg, CircleShape))
            }
        }

        Text(
            t("我看那边月台的栅栏外有几个卖东西的等着顾客。"),
            fontFamily = FontFamily.Serif,
            fontSize = 13.5.sp,
            color = paper.ink,
            modifier = Modifier.alpha(dimOther),
        )
    }
}

@Composable
fun ReadHighlightStyleRow(
    selected: ReadHighlightStyle,
    accent: Color,
    compact: Boolean = false,
    onSelect: (ReadHighlightStyle) -> Unit,
) {
    val dark = YY.dark
    val paperBg = if (dark) Color(0xFF25262B) else Color(0xFFFAF8F3)
    val ink = if (dark) Color(0xFFE5E2DA) else Color(0xFF26251F)

    Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(6.dp)) {
        for (style in READ_HIGHLIGHT_STYLES) {
            val on = style == selected
            val borderW by animateDpAsState(if (on) 1.75.dp else 0.5.dp, YYMotion.quick(), label = "hlBorderW")
            val borderC by animateColorAsState(if (on) accent else YY.c.line, YYMotion.quick(), label = "hlBorderC")
            Column(
                modifier = Modifier
                    .weight(1f)
                    .pressable { onSelect(style) },
                horizontalAlignment = Alignment.CenterHorizontally,
                verticalArrangement = Arrangement.spacedBy(if (compact) 4.dp else 5.dp),
            ) {
                Box(
                    modifier = Modifier
                        .fillMaxWidth()
                        .height(if (compact) 32.dp else 40.dp)
                        .clip(RoundedCornerShape(if (compact) 8.dp else 10.dp))
                        .background(paperBg)
                        .border(borderW, borderC, RoundedCornerShape(if (compact) 8.dp else 10.dp)),
                    contentAlignment = Alignment.Center,
                ) {
                    when (style) {
                        ReadHighlightStyle.TEXT -> Row {
                            Text("文字", fontFamily = FontFamily.Serif, fontSize = if (compact) 10.sp else 12.sp, fontWeight = FontWeight.SemiBold, color = accent)
                            Text("色", fontFamily = FontFamily.Serif, fontSize = if (compact) 10.sp else 12.sp, color = ink.copy(alpha = 0.45f))
                        }
                        ReadHighlightStyle.FILL -> {
                            val wash = if (dark) Color(0xFFE9D28C).copy(alpha = 0.28f) else Color(0xFFFBE7A0).copy(alpha = 0.90f)
                            Box(
                                Modifier
                                    .clip(RoundedCornerShape(3.dp))
                                    .background(
                                        Brush.horizontalGradient(
                                            0f to wash,
                                            0.65f to wash,
                                            0.655f to Color.Transparent,
                                            1f to Color.Transparent,
                                        )
                                    )
                                    .padding(horizontal = 5.dp, vertical = 1.dp),
                            ) {
                                Text("高亮", fontFamily = FontFamily.Serif, fontSize = if (compact) 10.sp else 11.5.sp, color = ink)
                            }
                        }
                        ReadHighlightStyle.SWEEP -> {
                            val startWash = if (dark) Color(0xFFE9D28C).copy(alpha = 0.12f) else Color(0xFFFBE7A0).copy(alpha = 0.45f)
                            val endWash = if (dark) Color(0xFFE9D28C).copy(alpha = 0.34f) else Color(0xFFF3D36B).copy(alpha = 0.92f)
                            Box(
                                Modifier
                                    .clip(RoundedCornerShape(3.dp))
                                    .background(
                                        Brush.horizontalGradient(
                                            0f to startWash,
                                            0.65f to endWash,
                                            0.655f to Color.Transparent,
                                            1f to Color.Transparent,
                                        )
                                    )
                                    .padding(horizontal = 5.dp, vertical = 1.dp),
                            ) {
                                Text("流光", fontFamily = FontFamily.Serif, fontSize = if (compact) 10.sp else 11.5.sp, color = ink)
                            }
                        }
                        ReadHighlightStyle.FOCUS -> Column(
                            horizontalAlignment = Alignment.CenterHorizontally,
                            verticalArrangement = Arrangement.spacedBy(2.dp),
                        ) {
                            Box(Modifier.width(22.dp).height(1.8.dp).background(ink.copy(alpha = 0.18f), CircleShape))
                            Text(
                                "聚焦",
                                fontFamily = FontFamily.Serif,
                                fontSize = if (compact) 9.5.sp else 10.5.sp,
                                fontWeight = FontWeight.SemiBold,
                                color = ink,
                                modifier = Modifier
                                    .clip(RoundedCornerShape(3.dp))
                                    .background(accent.copy(alpha = 0.16f))
                                    .padding(horizontal = 3.dp),
                            )
                            Box(Modifier.width(18.dp).height(1.8.dp).background(ink.copy(alpha = 0.18f), CircleShape))
                        }
                        ReadHighlightStyle.LINE -> Column(
                            horizontalAlignment = Alignment.CenterHorizontally,
                            verticalArrangement = Arrangement.spacedBy(2.dp),
                        ) {
                            Text("墨线", fontFamily = FontFamily.Serif, fontSize = if (compact) 10.sp else 11.5.sp, color = ink)
                            Box(Modifier.width(24.dp).height(2.dp).background(accent, CircleShape))
                        }
                    }
                }
                Text(
                    style.title(),
                    style = YY.font(if (compact) 9.5f else 10f, if (on) FontWeight.SemiBold else FontWeight.Normal),
                    color = if (on) YY.c.t1 else YY.c.t2,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                )
            }
        }
    }
}

@Composable
fun ColorSwatchStrip(
    selectedSpec: String?,
    allowAuto: Boolean,
    dark: Boolean,
    onSelect: (String?) -> Unit,
) {
    val palette = remember { colorPalette() }
    var customOpen by remember { mutableStateOf(false) }
    val customSpec = selectedSpec?.takeIf { s -> s.isNotBlank() && palette.none { it.id.equals(s, ignoreCase = true) } }
    val isCustom = customSpec != null

    val cells = remember(palette, allowAuto) {
        buildList<String> {
            if (allowAuto) add("__auto__")
            palette.forEach { add(it.id) }
            add("__custom__")
        }
    }

    Column(
        modifier = Modifier.fillMaxWidth().padding(vertical = 2.dp),
        verticalArrangement = Arrangement.spacedBy(10.dp),
    ) {
        cells.chunked(5).forEach { rowCells ->
            Row(
                modifier = Modifier.fillMaxWidth(),
                horizontalArrangement = Arrangement.spacedBy(6.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                for (cell in rowCells) {
                    Box(modifier = Modifier.weight(1f), contentAlignment = Alignment.Center) {
                        when (cell) {
                            "__auto__" -> {
                                val on = selectedSpec.isNullOrBlank()
                                val autoRing = if (dark) AUTO_DARK_COLOR else AUTO_LIGHT_COLOR
                                Column(
                                    modifier = Modifier.pressable { onSelect(null) },
                                    horizontalAlignment = Alignment.CenterHorizontally,
                                    verticalArrangement = Arrangement.spacedBy(4.dp),
                                ) {
                                    Box(
                                        modifier = Modifier
                                            .size(28.dp)
                                            .clip(CircleShape)
                                            .border(if (on) 2.dp else 0.dp, if (on) autoRing else Color.Transparent, CircleShape)
                                            .padding(3.dp)
                                            .clip(CircleShape)
                                            .background(Brush.horizontalGradient(listOf(Color(0xFFF5F4ED), AUTO_LIGHT_COLOR)))
                                            .border(0.5.dp, YY.c.line, CircleShape),
                                    )
                                    Text(t("自动"), style = YY.font(9.5f, if (on) FontWeight.SemiBold else FontWeight.Normal), color = if (on) YY.c.t1 else YY.c.t3)
                                }
                            }
                            "__custom__" -> {
                                Column(
                                    modifier = Modifier.pressable { customOpen = true },
                                    horizontalAlignment = Alignment.CenterHorizontally,
                                    verticalArrangement = Arrangement.spacedBy(4.dp),
                                ) {
                                    Box(
                                        modifier = Modifier
                                            .size(28.dp)
                                            .clip(CircleShape)
                                            .border(if (isCustom) 2.dp else 0.dp, if (isCustom) YY.tint.accent else Color.Transparent, CircleShape)
                                            .padding(3.dp)
                                            .clip(CircleShape)
                                            .background(
                                                Brush.sweepGradient(
                                                    listOf(
                                                        Color(0xFFE86A5E), Color(0xFFE8B05C), Color(0xFF5DBB88),
                                                        Color(0xFF4B9CE2), Color(0xFF9B72CF), Color(0xFFE86A5E),
                                                    )
                                                )
                                            ),
                                        contentAlignment = Alignment.Center,
                                    ) {
                                        if (customSpec != null) {
                                            val p = resolveColorPair(customSpec, null)
                                            Box(
                                                Modifier
                                                    .size(13.dp)
                                                    .clip(CircleShape)
                                                    .background(hexColor(if (dark) p.dark else p.light))
                                                    .border(1.5.dp, Color.White, CircleShape),
                                            )
                                        } else {
                                            Icon(Icons.add, t("自定义颜色"), tint = Color.White, modifier = Modifier.size(11.dp))
                                        }
                                    }
                                    Text(t("自选"), style = YY.font(9.5f, if (isCustom) FontWeight.SemiBold else FontWeight.Normal), color = if (isCustom) YY.c.t1 else YY.c.t3)
                                }
                            }
                            else -> {
                                val swatch = palette.first { it.id == cell }
                                val on = selectedSpec.equals(swatch.id, ignoreCase = true)
                                val fill = hexColor(if (dark) swatch.dark else swatch.light)
                                Column(
                                    modifier = Modifier.pressable { onSelect(swatch.id) },
                                    horizontalAlignment = Alignment.CenterHorizontally,
                                    verticalArrangement = Arrangement.spacedBy(4.dp),
                                ) {
                                    Box(
                                        modifier = Modifier
                                            .size(28.dp)
                                            .clip(CircleShape)
                                            .border(if (on) 2.dp else 0.dp, if (on) fill else Color.Transparent, CircleShape)
                                            .padding(3.dp)
                                            .clip(CircleShape)
                                            .background(fill)
                                            .border(0.5.dp, Color.Black.copy(alpha = 0.08f), CircleShape),
                                    )
                                    Text(swatch.name, style = YY.font(9.5f, if (on) FontWeight.SemiBold else FontWeight.Normal), color = if (on) YY.c.t1 else YY.c.t3)
                                }
                            }
                        }
                    }
                }
                repeat(5 - rowCells.size) {
                    Spacer(Modifier.weight(1f))
                }
            }
        }
    }

    if (customOpen) {
        CustomHexColorDialog(
            initialHex = customSpec ?: "#1F5CC4",
            onDismiss = { customOpen = false },
            onPick = { hex ->
                customOpen = false
                onSelect(hex)
            },
        )
    }
}

@Composable
private fun CustomHexColorDialog(initialHex: String, onDismiss: () -> Unit, onPick: (String) -> Unit) {
    val startRgb = remember(initialHex) {
        val h = initialHex.trim().removePrefix("#")
        val v = h.toLongOrNull(16) ?: 0x1F5CC4L
        Triple(((v shr 16) and 0xFF) / 255f, ((v shr 8) and 0xFF) / 255f, (v and 0xFF) / 255f)
    }
    val hsvInit = remember(startRgb) {
        val arr = FloatArray(3)
        android.graphics.Color.RGBToHSV(
            (startRgb.first * 255).roundToInt(),
            (startRgb.second * 255).roundToInt(),
            (startRgb.third * 255).roundToInt(),
            arr,
        )
        arr
    }
    var hue by remember { mutableFloatStateOf(hsvInit[0]) }
    var sat by remember { mutableFloatStateOf(hsvInit[1].coerceIn(0.15f, 1f)) }
    var bri by remember { mutableFloatStateOf(hsvInit[2].coerceIn(0.25f, 0.92f)) }
    var hexText by remember { mutableStateOf(initialHex.uppercase()) }

    fun currentHex(): String {
        val c = android.graphics.Color.HSVToColor(floatArrayOf(hue, sat, bri))
        return "#%06X".format(c and 0xFFFFFF)
    }

    val previewPair = remember(hexText) { resolveColorPair(hexText, null) }

    AlertDialog(
        onDismissRequest = onDismiss,
        containerColor = YY.c.card,
        title = { Text(t("自定义颜色"), style = YY.font(14f, FontWeight.Bold), color = YY.c.t1) },
        text = {
            Column(verticalArrangement = Arrangement.spacedBy(10.dp)) {
                Row(horizontalArrangement = Arrangement.spacedBy(8.dp), modifier = Modifier.fillMaxWidth()) {
                    Box(
                        Modifier
                            .weight(1f)
                            .clip(RoundedCornerShape(8.dp))
                            .background(Color(0xFFF5F4ED))
                            .padding(vertical = 8.dp),
                        contentAlignment = Alignment.Center,
                    ) {
                        Text(t("日间纸色"), fontFamily = FontFamily.Serif, fontSize = 13.sp, fontWeight = FontWeight.SemiBold, color = hexColor(previewPair.light))
                    }
                    Box(
                        Modifier
                            .weight(1f)
                            .clip(RoundedCornerShape(8.dp))
                            .background(Color(0xFF1B1A17))
                            .padding(vertical = 8.dp),
                        contentAlignment = Alignment.Center,
                    ) {
                        Text(t("夜间纸色"), fontFamily = FontFamily.Serif, fontSize = 13.sp, fontWeight = FontWeight.SemiBold, color = hexColor(previewPair.dark))
                    }
                }
                Text(t("色相"), style = YY.font(10.5f), color = YY.c.t2)
                Slider(value = hue, onValueChange = { hue = it; hexText = currentHex() }, valueRange = 0f..360f)
                Text(t("饱和度"), style = YY.font(10.5f), color = YY.c.t2)
                Slider(value = sat, onValueChange = { sat = it; hexText = currentHex() }, valueRange = 0.05f..1f)
                Text(t("明度"), style = YY.font(10.5f), color = YY.c.t2)
                Slider(value = bri, onValueChange = { bri = it; hexText = currentHex() }, valueRange = 0.2f..0.95f)
                OutlinedTextField(
                    value = hexText,
                    onValueChange = { hexText = it.take(7).uppercase() },
                    label = { Text("HEX") },
                    singleLine = true,
                )
            }
        },
        confirmButton = {
            TextButton(onClick = { onPick(previewPair.light) }) {
                Text(t("好"), color = YY.tint.accent, fontWeight = FontWeight.SemiBold)
            }
        },
        dismissButton = {
            TextButton(onClick = onDismiss) { Text(t("取消"), color = YY.c.t2) }
        },
    )
}

@Composable
fun ReadHighlightSettingsCard(library: Library) {
    var settings by remember { mutableStateOf(runCatching { library.core.readerSettings() }.getOrNull()) }
    val darkSystem = YY.dark
    var previewDark by remember { mutableStateOf(darkSystem) }
    val palette = remember { colorPalette() }
    val s = settings ?: return
    val activeStyle = s.readHighlight ?: ReadHighlightStyle.TEXT
    val previewPaper = remember(previewDark) { (if (previewDark) Paper.KAMI_NIGHT else Paper.KAMI).tokens }
    val accent = remember(s.readHighlightColor, previewDark, activeStyle, previewPaper) {
        readHighlightPreviewColors(s.readHighlightColor, previewDark, activeStyle, previewPaper).first
    }

    fun update(edit: (ReaderSettings) -> ReaderSettings) {
        val next = edit(s)
        if (next == s) return
        settings = next
        runCatching { library.core.setReaderSettings(next) }
    }

    Column(
        modifier = Modifier.fillMaxWidth().padding(vertical = YY.s(12)),
        verticalArrangement = Arrangement.spacedBy(12.dp),
    ) {
        ReadHighlightPreviewCard(
            style = activeStyle,
            colorSpec = s.readHighlightColor,
            previewDark = previewDark,
            onToggleDark = { previewDark = !previewDark },
        )

        Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
            Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                Text(t("高亮方式"), style = YY.font(11.5f, FontWeight.Medium), color = YY.c.t1)
                Spacer(Modifier.weight(1f))
                Text(activeStyle.detail(), style = YY.font(10f), color = YY.c.t3, maxLines = 1, overflow = TextOverflow.Ellipsis)
            }
            ReadHighlightStyleRow(selected = activeStyle, accent = accent) { picked ->
                update { it.copy(readHighlight = picked) }
            }
        }

        Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
            Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                Text(t("高亮颜色"), style = YY.font(11.5f, FontWeight.Medium), color = YY.c.t1)
                Spacer(Modifier.weight(1f))
                Text(swatchLabel(s.readHighlightColor, palette), style = YY.font(10.5f, FontWeight.Medium), color = YY.c.t2)
            }
            ColorSwatchStrip(
                selectedSpec = s.readHighlightColor,
                allowAuto = true,
                dark = previewDark,
            ) { picked ->
                update { it.copy(readHighlightColor = picked) }
            }
        }
    }
}

@Composable
fun ReadHighlightSettingsRow(library: Library, refreshTick: Int = 0, onOpen: () -> Unit) {
    val s = remember(refreshTick) { runCatching { library.core.readerSettings() }.getOrNull() }
    val palette = remember { colorPalette() }
    val activeStyle = s?.readHighlight ?: ReadHighlightStyle.TEXT
    val dark = YY.dark
    val paper = remember(dark) { (if (dark) Paper.KAMI_NIGHT else Paper.KAMI).tokens }
    val accent = remember(s?.readHighlightColor, dark, activeStyle, paper) {
        readHighlightPreviewColors(s?.readHighlightColor, dark, activeStyle, paper).first
    }
    Row(
        modifier = Modifier
            .fillMaxWidth()
            .clickable(onClick = onOpen)
            .padding(vertical = YY.s(11)),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(YY.s(10)),
    ) {
        Box(
            modifier = Modifier
                .size(YY.s(28))
                .clip(RoundedCornerShape(YY.s(7)))
                .background(accent.copy(alpha = if (dark) 0.16f else 0.10f)),
            contentAlignment = Alignment.Center,
        ) {
            Icon(Icons.highlighter, null, tint = accent, modifier = Modifier.size(YY.s(14)))
        }
        Text(t("朗读高亮"), style = YY.font(11.5f, FontWeight.Medium), color = YY.c.t1)
        Spacer(Modifier.weight(1f))
        Box(Modifier.size(8.dp).clip(CircleShape).background(accent))
        Text(
            "${activeStyle.title()} · ${swatchLabel(s?.readHighlightColor, palette)}",
            style = YY.font(11f),
            color = YY.c.t2,
            maxLines = 1,
            overflow = TextOverflow.Ellipsis,
        )
        Icon(Icons.chevronRight, null, tint = YY.c.t3, modifier = Modifier.size(YY.s(11)))
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun ReadHighlightSettingsSheet(library: Library, dismiss: () -> Unit) {
    ModalBottomSheet(
        onDismissRequest = dismiss,
        sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true),
        containerColor = YY.c.bg,
        dragHandle = { YYSheetDragHandle(bottom = 2.dp) },
    ) {
        Column(
            modifier = Modifier
                .fillMaxWidth()
                .padding(horizontal = 16.dp)
                .padding(bottom = 28.dp),
            verticalArrangement = Arrangement.spacedBy(8.dp),
        ) {
            YYSheetHeader(t("朗读高亮"), t("作用于全部书 · 自动适配日夜纸色"), dismiss)
            Box(
                modifier = Modifier
                    .fillMaxWidth()
                    .clip(RoundedCornerShape(14.dp))
                    .background(YY.c.card)
                    .padding(horizontal = 14.dp),
            ) {
                ReadHighlightSettingsCard(library)
            }
            YYNote(t("支持文字变色、底色高亮、流光扫读、聚光专注与经典墨线，自动适配日夜纸色。"))
        }
    }
}

@Composable
fun ReadHighlightListenRow(model: ReaderModel, onOpen: () -> Unit) {
    val palette = remember { colorPalette() }
    val resolved = PaperAppearance.resolve(model.settings)
    val activeStyle = model.settings.readHighlight ?: ReadHighlightStyle.TEXT
    val accent = remember(model.settings.readHighlightColor, resolved.isDark, activeStyle, resolved.tokens) {
        readHighlightPreviewColors(model.settings.readHighlightColor, resolved.isDark, activeStyle, resolved.tokens).first
    }
    Row(
        modifier = Modifier
            .fillMaxWidth()
            .clip(RoundedCornerShape(10.dp))
            .clickable(onClick = onOpen)
            .padding(vertical = 8.dp, horizontal = 4.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(8.dp),
    ) {
        Icon(Icons.highlighter, null, tint = YY.c.t2, modifier = Modifier.size(15.dp))
        Text(t("朗读高亮"), style = YY.font(12f, FontWeight.Medium), color = YY.c.t1)
        Spacer(Modifier.weight(1f))
        Box(Modifier.size(8.5.dp).clip(CircleShape).background(accent))
        Text(
            "${activeStyle.title()} · ${swatchLabel(model.settings.readHighlightColor, palette)}",
            style = YY.font(11f),
            color = YY.c.t2,
        )
        Icon(Icons.chevronRight, null, tint = YY.c.t3, modifier = Modifier.size(12.dp))
    }
}

@Composable
fun ReadHighlightListenSubpage(model: ReaderModel, onBack: () -> Unit) {
    val palette = remember { colorPalette() }
    val resolved = PaperAppearance.resolve(model.settings)
    var previewDark by remember { mutableStateOf(resolved.isDark) }
    val previewPaper = remember(previewDark) { (if (previewDark) Paper.KAMI_NIGHT else Paper.KAMI).tokens }
    val activeStyle = model.settings.readHighlight ?: ReadHighlightStyle.TEXT
    val accent = remember(model.settings.readHighlightColor, previewDark, activeStyle, previewPaper) {
        readHighlightPreviewColors(model.settings.readHighlightColor, previewDark, activeStyle, previewPaper).first
    }

    fun applyHighlight(edit: (ReaderSettings) -> ReaderSettings) {
        model.update(edit)
        runCatching {
            val global = model.core.readerSettings()
            val synced = global.copy(
                readHighlight = model.settings.readHighlight,
                readHighlightColor = model.settings.readHighlightColor,
            )
            if (synced != global) model.core.setReaderSettings(synced)
        }
    }

    Column(verticalArrangement = Arrangement.spacedBy(12.dp)) {
        Box(Modifier.fillMaxWidth()) {
            Row(
                modifier = Modifier
                    .align(Alignment.CenterStart)
                    .clip(RoundedCornerShape(8.dp))
                    .clickable(onClick = onBack)
                    .padding(horizontal = 4.dp, vertical = 4.dp),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(3.dp),
            ) {
                Icon(Icons.chevronLeft, null, tint = YY.tint.accent, modifier = Modifier.size(13.dp))
                Text(t("听书"), style = YY.font(12.5f, FontWeight.Medium), color = YY.tint.accent)
            }
            Text(
                t("朗读高亮"),
                style = YY.font(13.5f, FontWeight.SemiBold),
                color = YY.c.t1,
                modifier = Modifier.align(Alignment.Center),
            )
        }
        ReadHighlightPreviewCard(
            style = activeStyle,
            colorSpec = model.settings.readHighlightColor,
            previewDark = previewDark,
            onToggleDark = { previewDark = !previewDark },
        )
        Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
            Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                Text(t("高亮方式"), style = YY.font(11.5f, FontWeight.Medium), color = YY.c.t1)
                Spacer(Modifier.weight(1f))
                Text(activeStyle.detail(), style = YY.font(10f), color = YY.c.t3, maxLines = 1, overflow = TextOverflow.Ellipsis)
            }
            ReadHighlightStyleRow(selected = activeStyle, accent = accent, compact = true) { picked ->
                applyHighlight { it.copy(readHighlight = picked) }
            }
        }
        Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
            Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                Text(t("高亮颜色"), style = YY.font(11.5f, FontWeight.Medium), color = YY.c.t1)
                Spacer(Modifier.weight(1f))
                Text(swatchLabel(model.settings.readHighlightColor, palette), style = YY.font(10.5f, FontWeight.Medium), color = YY.c.t2)
            }
            ColorSwatchStrip(
                selectedSpec = model.settings.readHighlightColor,
                allowAuto = true,
                dark = previewDark,
            ) { picked ->
                applyHighlight { it.copy(readHighlightColor = picked) }
            }
        }
    }
}

@Composable
fun ReadHighlightListenSection(model: ReaderModel) {
    var expanded by remember { mutableStateOf(false) }
    val palette = remember { colorPalette() }
    val resolved = PaperAppearance.resolve(model.settings)
    val activeStyle = model.settings.readHighlight ?: ReadHighlightStyle.TEXT
    val accent = remember(model.settings.readHighlightColor, resolved.isDark, activeStyle, resolved.tokens) {
        readHighlightPreviewColors(model.settings.readHighlightColor, resolved.isDark, activeStyle, resolved.tokens).first
    }

    fun applyHighlight(edit: (ReaderSettings) -> ReaderSettings) {
        model.update(edit)
        runCatching {
            val global = model.core.readerSettings()
            val synced = global.copy(
                readHighlight = model.settings.readHighlight,
                readHighlightColor = model.settings.readHighlightColor,
            )
            if (synced != global) model.core.setReaderSettings(synced)
        }
    }

    Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
        Row(
            modifier = Modifier
                .fillMaxWidth()
                .clip(RoundedCornerShape(10.dp))
                .clickable { expanded = !expanded }
                .padding(vertical = 8.dp, horizontal = 2.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(8.dp),
        ) {
            Icon(Icons.highlighter, null, tint = YY.c.t2, modifier = Modifier.size(15.dp))
            Text(t("朗读高亮"), style = YY.font(12f, FontWeight.Medium), color = YY.c.t1)
            Spacer(Modifier.weight(1f))
            Box(Modifier.size(9.dp).clip(CircleShape).background(accent))
            Text(
                "${activeStyle.title()} · ${swatchLabel(model.settings.readHighlightColor, palette)}",
                style = YY.font(11f),
                color = YY.c.t2,
            )
            Icon(if (expanded) Icons.chevronUp else Icons.chevronDown, null, tint = YY.c.t3, modifier = Modifier.size(12.dp))
        }
        AnimatedVisibility(expanded) {
            Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                ReadHighlightStyleRow(selected = activeStyle, accent = accent, compact = true) { picked ->
                    applyHighlight { it.copy(readHighlight = picked) }
                }
                ColorSwatchStrip(
                    selectedSpec = model.settings.readHighlightColor,
                    allowAuto = true,
                    dark = resolved.isDark,
                ) { picked ->
                    applyHighlight { it.copy(readHighlightColor = picked) }
                }
            }
        }
    }
}
