package app.yuyue.update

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
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.remember
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalUriHandler
import androidx.compose.ui.text.SpanStyle
import androidx.compose.ui.text.buildAnnotatedString
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.withStyle
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import app.yuyue.AppLanguage
import app.yuyue.BuildConfig
import app.yuyue.design.YY
import app.yuyue.design.YYPage
import app.yuyue.t
import uniffi.yuyue_core.ChangelogItem
import uniffi.yuyue_core.StructuredRelease
import uniffi.yuyue_core.parseStructuredChangelog

/** Offline structured tri-lingual changelog backed by bundled `changelog/{zh-Hans,zh-Hant,en}.md`. */
@Composable
fun ChangelogScreen() {
    val context = LocalContext.current
    val open = LocalUriHandler.current
    val lang = remember(context) { AppLanguage.effective(context) }
    val isEn = lang == AppLanguage.EN
    val releases = remember(lang) { loadBundledStructuredChangelog(context, lang) }
    val paper = if (YY.dark) Color(0xFF1B1A17) else Color(0xFFF5F4ED)
    val ink = if (YY.dark) Color(0xFFE3DED0) else Color(0xFF26251F)
    val ink2 = if (YY.dark) Color(0xFF8C8779) else Color(0xFF716E62)

    YYPage {
        Spacer(Modifier.height(YY.s(8)))
        releases.forEachIndexed { index, release ->
            val edition = releases.size - index
            val isCurrent = release.version.equals(BuildConfig.VERSION_NAME, ignoreCase = true)
            ReleaseCard(
                release = release,
                edition = edition,
                isCurrent = isCurrent,
                isEn = isEn,
                paper = paper,
                ink = ink,
                ink2 = ink2,
            )
            Spacer(Modifier.height(YY.s(14)))
        }
        Box(Modifier.fillMaxWidth().padding(vertical = YY.s(12)), contentAlignment = Alignment.Center) {
            Text(
                t("在 GitHub 查看全部发布记录"),
                style = YY.font(12f, FontWeight.Medium),
                color = YY.tint.accent,
                modifier = Modifier
                    .clip(RoundedCornerShape(8.dp))
                    .clickable { open.openUri("https://github.com/inokoru/yuyue/releases") }
                    .padding(horizontal = 12.dp, vertical = 6.dp),
            )
        }
        Spacer(Modifier.height(YY.s(20)))
    }
}

@Composable
private fun ReleaseCard(
    release: StructuredRelease,
    edition: Int,
    isCurrent: Boolean,
    isEn: Boolean,
    paper: Color,
    ink: Color,
    ink2: Color,
) {
    Column(Modifier.fillMaxWidth()) {
        Row(
            Modifier.fillMaxWidth().padding(horizontal = 4.dp, vertical = 4.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(8.dp),
        ) {
            Text(
                t("第 %lld 版", edition.toLong()),
                fontFamily = YY.serif,
                fontSize = 15.sp,
                fontWeight = FontWeight.SemiBold,
                color = YY.c.t1,
            )
            Text(
                "v${release.version}",
                style = YY.font(11.5f, tnum = true),
                color = YY.c.t3,
            )
            if (isCurrent) {
                Box(
                    Modifier
                        .clip(RoundedCornerShape(6.dp))
                        .background(YY.c.inset)
                        .border(0.5.dp, YY.c.line, RoundedCornerShape(6.dp))
                        .padding(horizontal = 7.dp, vertical = 2.dp),
                ) {
                    Text(t("当前版本"), style = YY.font(10f, FontWeight.Medium), color = YY.c.t2)
                }
            }
            Spacer(Modifier.weight(1f))
            Text(
                Updates.monthDay(release.date) ?: release.date,
                style = YY.font(11.5f, tnum = true),
                color = YY.c.t3,
            )
        }
        Column(
            Modifier
                .fillMaxWidth()
                .clip(RoundedCornerShape(YY.s(14)))
                .background(paper)
                .border(0.5.dp, ink.copy(alpha = 0.14f), RoundedCornerShape(YY.s(14)))
                .padding(YY.s(14)),
            verticalArrangement = Arrangement.spacedBy(8.dp),
        ) {
            if (release.lead.isNotEmpty()) {
                Text(
                    release.lead,
                    style = YY.font(12.5f).copy(lineHeight = YY.sp(20f)),
                    color = ink2,
                )
            }
            for (section in release.sections) {
                Column(verticalArrangement = Arrangement.spacedBy(5.dp)) {
                    Text(
                        section.title,
                        style = YY.font(11f, FontWeight.SemiBold),
                        color = YY.c.t3,
                        modifier = Modifier.padding(top = 2.dp),
                    )
                    for (item in section.items) {
                        StructuredItemRow(item, isEn, ink, ink2)
                    }
                }
            }
        }
    }
}

@Composable
private fun StructuredItemRow(item: ChangelogItem, isEn: Boolean, ink: Color, ink2: Color) {
    val text = remember(item, isEn) {
        buildAnnotatedString {
            if (item.label.isNotEmpty()) {
                withStyle(SpanStyle(fontWeight = FontWeight.SemiBold, color = ink)) {
                    append(item.label)
                }
                val plat = item.platform?.takeIf { it.isNotEmpty() }
                if (plat != null) {
                    withStyle(SpanStyle(color = ink2)) {
                        append(if (isEn) " ($plat)" else "（$plat）")
                    }
                }
                append(if (isEn) ": " else "：")
            }
            append(item.body)
        }
    }
    Row(Modifier.fillMaxWidth()) {
        Box(
            Modifier
                .padding(top = 7.dp)
                .size(4.dp)
                .clip(CircleShape)
                .background(YY.c.t3.copy(alpha = 0.65f)),
        )
        Text(
            text,
            style = YY.font(12.5f).copy(lineHeight = YY.sp(20f)),
            color = ink,
            modifier = Modifier.padding(start = 8.dp),
        )
    }
}

private fun loadBundledStructuredChangelog(context: android.content.Context, lang: String): List<StructuredRelease> {
    val preferred = when (lang) {
        AppLanguage.EN -> "en.md"
        AppLanguage.ZH_HANT -> "zh-Hant.md"
        else -> "zh-Hans.md"
    }
    val candidates = linkedSetOf(preferred, "zh-Hans.md", "en.md")
    for (name in candidates) {
        val raw = runCatching { context.assets.open(name).bufferedReader(Charsets.UTF_8).use { it.readText() } }.getOrNull()
        if (!raw.isNullOrBlank()) {
            val parsed = runCatching { parseStructuredChangelog(raw) }.getOrDefault(emptyList())
            if (parsed.isNotEmpty()) return parsed
        }
    }
    return emptyList()
}
