package app.yuyue.notes

import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.drawBehind
import androidx.compose.ui.draw.shadow
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.PathFillType
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.StrokeJoin
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.SpanStyle
import androidx.compose.ui.text.TextLayoutResult
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.buildAnnotatedString
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.text.withStyle
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import app.yuyue.design.Icons
import app.yuyue.design.YY
import app.yuyue.t
import uniffi.yuyue_core.Mark
import uniffi.yuyue_core.MarkStyle
import java.time.Instant
import java.time.LocalDate
import java.time.ZoneId
import java.time.temporal.ChronoUnit

/** The styles 笔记 filters by: the colours first, then the lines. */
val markStyles = listOf(MarkStyle.YELLOW, MarkStyle.BLUE, MarkStyle.PINK, MarkStyle.WAVE, MarkStyle.UNDERLINE, MarkStyle.DOTTED)
val markFillStyles = listOf(MarkStyle.YELLOW, MarkStyle.BLUE, MarkStyle.PINK)
val markStrokeStyles = listOf(MarkStyle.WAVE, MarkStyle.UNDERLINE, MarkStyle.DOTTED)

/** Whether it colours behind the words (the others draw a line under them). */
val MarkStyle.fills get() = this == MarkStyle.YELLOW || this == MarkStyle.BLUE || this == MarkStyle.PINK

/** Refined warm vermilion used for wavy marks, matching `--yy-mk-wave` in reader.css. */
val markWaveInk: Color
    @Composable get() = if (YY.dark) Color(0xFFE38275) else Color(0xFFDE7262)

/** The colour behind the words. */
val MarkStyle.fill: Color
    @Composable get() = when (this) {
        MarkStyle.YELLOW -> YY.c.mkY
        MarkStyle.BLUE -> YY.c.mkB
        MarkStyle.PINK -> YY.c.mkP
        else -> Color.Transparent
    }

/** Slightly richer watercolor drop face for circular swatch buttons on floating cards. */
val MarkStyle.swatchFill: Color
    @Composable get() = when (this) {
        MarkStyle.YELLOW -> if (YY.dark) Color(0xFFDEC06B) else Color(0xFFF5D678)
        MarkStyle.BLUE -> if (YY.dark) Color(0xFF85B8D4) else Color(0xFFA6D4EE)
        MarkStyle.PINK -> if (YY.dark) Color(0xFFD9948A) else Color(0xFFEEACA2)
        else -> Color.Transparent
    }

/** The solid dot standing for the colour in 笔记's filters. */
val MarkStyle.dot: Color
    @Composable get() = when (this) {
        MarkStyle.YELLOW -> YY.c.hlY
        MarkStyle.BLUE -> YY.c.hlB
        MarkStyle.PINK -> Color(0xFFF09E94)
        MarkStyle.WAVE -> markWaveInk
        else -> YY.tint.accent
    }

/** Bespoke tall literary serif "A" with crisp vector line beneath it (wave, editorial double-rule
 *  underline, or 4 spacious circular pearls) rendered in a 26×21 coordinate frame. */
@Composable
fun MarkLineGlyph(
    style: MarkStyle,
    selected: Boolean,
    width: Dp = 24.dp,
    height: Dp = 20.dp,
    modifier: Modifier = Modifier,
) {
    val dark = YY.dark
    val accent = YY.tint.accent
    val waveColor = markWaveInk
    val letterColor = when {
        selected && dark -> Color(0xFFF2ECE0)
        selected && style == MarkStyle.WAVE -> YY.c.t1
        selected -> accent
        else -> YY.c.t1.copy(alpha = if (dark) 0.74f else 0.80f)
    }
    val markColor = when {
        style == MarkStyle.WAVE -> waveColor
        selected -> accent
        else -> accent.copy(alpha = if (dark) 0.82f else 0.78f)
    }

    Canvas(modifier.size(width, height)) {
        val s = minOf(size.width / 26f, size.height / 21f)
        val ox = (size.width - 26f * s) / 2f
        val oy = (size.height - 21f * s) / 2f
        fun x(v: Float) = ox + v * s
        fun y(v: Float) = oy + v * s

        val aPath = Path().apply {
            fillType = PathFillType.EvenOdd
            moveTo(x(12.88f), y(1.55f))
            lineTo(x(8.24f), y(13.45f))
            lineTo(x(7.22f), y(13.56f))
            lineTo(x(7.22f), y(14.10f))
            lineTo(x(9.74f), y(14.10f))
            lineTo(x(9.74f), y(13.56f))
            lineTo(x(8.84f), y(13.45f))
            lineTo(x(10.08f), y(10.22f))
            lineTo(x(15.52f), y(10.22f))
            lineTo(x(16.78f), y(13.45f))
            lineTo(x(15.82f), y(13.56f))
            lineTo(x(15.82f), y(14.10f))
            lineTo(x(18.92f), y(14.10f))
            lineTo(x(18.92f), y(13.56f))
            lineTo(x(17.92f), y(13.45f))
            lineTo(x(13.34f), y(1.55f))
            close()
            moveTo(x(12.74f), y(3.35f))
            lineTo(x(15.16f), y(9.52f))
            lineTo(x(10.36f), y(9.52f))
            close()
        }
        drawPath(aPath, letterColor)

        when (style) {
            MarkStyle.WAVE -> {
                val wave = Path().apply {
                    moveTo(x(3.2f), y(17.5f))
                    quadraticTo(x(5.65f), y(15.6f), x(8.1f), y(17.5f))
                    quadraticTo(x(10.55f), y(19.4f), x(13.0f), y(17.5f))
                    quadraticTo(x(15.45f), y(15.6f), x(17.9f), y(17.5f))
                    quadraticTo(x(20.35f), y(19.4f), x(22.8f), y(17.5f))
                }
                drawPath(wave, markColor, style = Stroke(width = 1.45f * s, cap = StrokeCap.Round, join = StrokeJoin.Round))
            }
            MarkStyle.UNDERLINE -> {
                drawLine(markColor, Offset(x(3.4f), y(16.75f)), Offset(x(22.6f), y(16.75f)), strokeWidth = 1.3f * s, cap = StrokeCap.Round)
                drawLine(markColor.copy(alpha = markColor.alpha * 0.52f), Offset(x(4.5f), y(19.15f)), Offset(x(21.5f), y(19.15f)), strokeWidth = 0.82f * s, cap = StrokeCap.Round)
            }
            MarkStyle.DOTTED -> {
                val r = 1.28f * s
                for (px in floatArrayOf(4.6f, 10.2f, 15.8f, 21.4f)) {
                    drawCircle(markColor, radius = r, center = Offset(x(px), y(17.5f)))
                }
            }
            else -> {}
        }
    }
}

/** Native Yuyue warm-stone capsule rail (`YY.c.inset`) with an elevated white/stone active pill
 *  holding the three line-drawn styles (波浪线 · 下划线 · 点线). */
@Composable
fun MarkStyleRail(
    selected: MarkStyle,
    compact: Boolean = false,
    onSelect: (MarkStyle) -> Unit,
) {
    val dark = YY.dark
    val slotW = if (compact) 30.dp else 44.dp
    val slotH = if (compact) 23.dp else 32.dp
    val glyphW = if (compact) 18.dp else 24.dp
    val glyphH = if (compact) 15.dp else 20.dp
    val activeFill = if (dark) Color(0xFF45433D) else Color.White
    val activeRim = if (dark) Color.White.copy(alpha = 0.10f) else Color.Black.copy(alpha = 0.05f)

    Row(
        Modifier
            .clip(CircleShape)
            .background(YY.c.inset)
            .border(0.5.dp, YY.c.pillLine, CircleShape)
            .padding(if (compact) 2.dp else 3.dp),
        horizontalArrangement = Arrangement.spacedBy(if (compact) 1.dp else 2.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        for (style in markStrokeStyles) {
            val on = selected == style
            val desc = when (style) {
                MarkStyle.WAVE -> t("波浪线")
                MarkStyle.DOTTED -> t("点线")
                else -> t("下划线")
            }
            Box(
                Modifier
                    .size(width = slotW, height = slotH)
                    .then(
                        if (on) Modifier
                            .shadow(if (compact) 1.5.dp else 3.dp, CircleShape, clip = false)
                            .clip(CircleShape)
                            .background(activeFill)
                            .border(0.5.dp, activeRim, CircleShape)
                        else Modifier.clip(CircleShape)
                    )
                    .semantics { contentDescription = desc }
                    .clickable { onSelect(style) },
                contentAlignment = Alignment.Center,
            ) {
                MarkLineGlyph(style = style, selected = on, width = glyphW, height = glyphH)
            }
        }
    }
}

/** The words of a highlight drawn as in the book: a colour behind, or a crisp editorial line under
 *  (warm vermilion sine wave, tinted double-rule underline, or spacious circular pearls). */
@Composable
fun MarkText(mark: Mark, style: TextStyle, color: Color, modifier: Modifier = Modifier, maxLines: Int = Int.MAX_VALUE) {
    MarkText(mark.text, mark.style, style, color, modifier, maxLines)
}

@Composable
fun MarkText(
    text: String,
    markStyle: MarkStyle,
    style: TextStyle,
    color: Color,
    modifier: Modifier = Modifier,
    maxLines: Int = Int.MAX_VALUE,
    overflow: TextOverflow = TextOverflow.Clip,
) {
    val annotated = buildAnnotatedString {
        if (markStyle.fills) {
            withStyle(SpanStyle(background = markStyle.fill)) { append(text) }
        } else {
            append(text)
        }
    }
    var layout by remember(text, markStyle) { mutableStateOf<TextLayoutResult?>(null) }
    val accent = YY.tint.accent
    val waveColor = markWaveInk
    val drawn = if (!markStyle.fills) Modifier.drawBehind {
        val l = layout ?: return@drawBehind
        for (i in 0 until l.lineCount) {
            val left = l.getLineLeft(i)
            val right = l.getLineRight(i)
            val base = l.getLineBottom(i)
            when (markStyle) {
                MarkStyle.WAVE -> {
                    val path = Path()
                    val y = base + 0.5.dp.toPx()
                    val step = 6.5.dp.toPx()
                    val amp = 1.85.dp.toPx()
                    path.moveTo(left, y)
                    var x = left
                    var up = true
                    while (x < right) {
                        val next = minOf(x + step, right)
                        val frac = (next - x) / step
                        path.quadraticTo((x + next) / 2f, y + (if (up) -amp else amp) * frac, next, y)
                        x = next
                        up = !up
                    }
                    drawPath(path, waveColor, style = Stroke(1.25.dp.toPx(), cap = StrokeCap.Round, join = StrokeJoin.Round))
                }
                MarkStyle.UNDERLINE -> {
                    val y1 = base
                    val y2 = base + 3.dp.toPx()
                    drawLine(accent.copy(alpha = 0.88f), Offset(left, y1), Offset(right, y1), 1.2.dp.toPx())
                    drawLine(accent.copy(alpha = 0.40f), Offset(left, y2), Offset(right, y2), 0.72.dp.toPx())
                }
                MarkStyle.DOTTED -> {
                    val y = base + 0.8.dp.toPx()
                    val pitch = 7.6.dp.toPx()
                    val radius = 1.05.dp.toPx()
                    val dotColor = accent.copy(alpha = 0.82f)
                    var x = left + pitch / 2f
                    while (x <= right - radius) {
                        drawCircle(dotColor, radius = radius, center = Offset(x, y))
                        x += pitch
                    }
                }
                else -> {}
            }
        }
    } else Modifier
    Text(annotated, style = style, color = color, maxLines = maxLines, overflow = overflow, onTextLayout = { layout = it }, modifier = modifier.then(drawn))
}

/** When a note was made, a small headphone before it when it was marked by 双击耳机. */
@Composable
fun NoteStamp(mark: Mark, text: String, size: Float = 11.5f) {
    Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(3.dp)) {
        if (mark.heard) Icon(Icons.headphones, t("听书时划的"), tint = YY.c.t3, modifier = Modifier.size((size - 1.5f).dp))
        Text(text, fontSize = size.sp, color = YY.c.t3, style = YY.tnum)
    }
}

object Notes {
    fun date(ms: Long): LocalDate = Instant.ofEpochMilli(ms).atZone(ZoneId.systemDefault()).toLocalDate()

    fun monthDay(d: LocalDate) = t("%lld 月 %lld 日", d.monthValue, d.dayOfMonth)

    fun shortDay(d: LocalDate): String = when (d) {
        LocalDate.now() -> t("今天")
        LocalDate.now().minusDays(1) -> t("昨天")
        else -> monthDay(d)
    }

    /** 划线 12 · 想法 3. */
    fun counts(marks: List<Mark>): String {
        val thoughts = marks.count { it.note != null }
        return t("划线 %lld", marks.size) + if (thoughts > 0) t(" · 想法 %lld", thoughts) else ""
    }

    /** 90 天前划的. */
    fun whenMarked(ms: Long): String {
        val days = ChronoUnit.DAYS.between(date(ms), LocalDate.now())
        return when {
            days < 1 -> t("今天划的")
            days == 1L -> t("昨天划的")
            days < 365 -> t("%lld 天前划的", days)
            else -> t("%lld 年前划的", days / 365)
        }
    }

    /** “…”\n——《书名》, for sharing as text. */
    fun plain(mark: Mark, title: String?) = t("“%@”", mark.text) + (mark.note?.let { "\n$it" } ?: "") + (title?.let { "\n" + t("——《%@》", it) } ?: "")
}
