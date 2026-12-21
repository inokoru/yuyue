package app.yuyue.me

import android.os.StatFs
import android.text.format.Formatter
import androidx.compose.foundation.background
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
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.Icon
import androidx.compose.material3.Switch
import androidx.compose.material3.SwitchDefaults
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.SpanStyle
import androidx.compose.ui.text.buildAnnotatedString
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextDecoration
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.text.withStyle
import androidx.compose.ui.unit.dp
import app.yuyue.caption.CaptionSettingsRow
import app.yuyue.companion.CompanionConfig
import app.yuyue.companion.CompanionProvider
import app.yuyue.design.ButtonKind
import app.yuyue.design.ButtonSize
import app.yuyue.design.Icons
import app.yuyue.design.YY
import app.yuyue.design.YYButton
import app.yuyue.design.YYGroup
import app.yuyue.design.YYLabel
import app.yuyue.design.YYNote
import app.yuyue.design.YYPage
import app.yuyue.design.YYRow
import app.yuyue.design.YYSegments
import app.yuyue.design.YYSlider
import app.yuyue.design.rememberPref
import app.yuyue.library.Library
import app.yuyue.reader.ForeignPrefs
import app.yuyue.reader.ToolsTranslateContent
import app.yuyue.reader.WebSearchSettingsSection
import app.yuyue.shelf.BookCover
import app.yuyue.t
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import uniffi.yuyue_core.BookFormat
import java.io.File
import kotlinx.coroutines.launch
import androidx.compose.foundation.combinedClickable
import androidx.compose.foundation.clickable
import androidx.compose.foundation.ExperimentalFoundationApi

import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.rememberModalBottomSheetState
import androidx.compose.runtime.DisposableEffect
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.luminance
import app.yuyue.design.YYSheetDragHandle
import app.yuyue.reader.ColorSwatchStrip
import app.yuyue.reader.WordVoice
import app.yuyue.reader.swatchLabel
import app.yuyue.speech.BookVoice
import app.yuyue.speech.Voices
import uniffi.yuyue_core.colorPalette

@Composable
private fun Toggle(on: Boolean, change: (Boolean) -> Unit, enabled: Boolean = true) {
    Switch(on, change, enabled = enabled, colors = SwitchDefaults.colors(checkedTrackColor = YY.tint.fill, checkedThumbColor = YY.c.card, uncheckedTrackColor = YY.c.inset, uncheckedBorderColor = YY.c.line))
}

@Composable
private fun TwoLines(title: String, detail: String?, modifier: Modifier = Modifier) {
    Column(modifier, verticalArrangement = Arrangement.spacedBy(YY.s(1))) {
        Text(title, style = YY.font(11.5f), color = YY.c.t1)
        detail?.let { Text(it, style = YY.font(10f), color = YY.c.t3, maxLines = 1) }
    }
}

// MARK: 外文

/** 外文, as the Mac's: saying a word aloud, MDict dictionaries, 难词注释, and 生词 marks. */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun ForeignPage(core: uniffi.yuyue_core.YuyueCore) {
    val context = LocalContext.current
    val dark = YY.c.t1.luminance() > 0.5f
    var speak by rememberPref(ForeignPrefs.SPEAK, true)
    var voiceId by rememberPref(ForeignPrefs.VOICE, "")
    var accent by rememberPref(ForeignPrefs.ACCENT, "en-GB")
    var mark by rememberPref(ForeignPrefs.MARK, true)
    var gloss by rememberPref(ForeignPrefs.GLOSS, true)
    var level by rememberPref(ForeignPrefs.LEVEL, 3)
    var glossVocab by rememberPref(ForeignPrefs.GLOSS_VOCAB, false)
    var glossSizeKey by rememberPref(ForeignPrefs.GLOSS_SIZE, ForeignPrefs.GlossSize.MD.key)
    var glossColor by rememberPref(ForeignPrefs.GLOSS_COLOR, "")
    val glossPercent = ForeignPrefs.glossPercent(glossSizeKey)
    val glossPreset = ForeignPrefs.glossPreset(glossSizeKey)
    val palette = remember { colorPalette() }

    var voiceSheetOpen by remember { mutableStateOf(false) }
    var voiceLabel by remember { mutableStateOf(t("跟随朗读设置")) }
    var followDetail by remember { mutableStateOf("") }
    var voiceChoices by remember { mutableStateOf<List<BookVoice>>(emptyList()) }
    var previewingKey by remember { mutableStateOf<String?>(null) }
    var previewError by remember { mutableStateOf<String?>(null) }

    LaunchedEffect(voiceId, accent) {
        withContext(Dispatchers.IO) {
            voiceLabel = WordVoice.displayTitle(voiceId)
            followDetail = WordVoice.followReadingDetail(accent)
        }
    }
    LaunchedEffect(voiceSheetOpen, accent) {
        if (voiceSheetOpen) {
            voiceChoices = withContext(Dispatchers.IO) { Voices.all(accent) }
        }
    }
    DisposableEffect(Unit) {
        onDispose { WordVoice.stop() }
    }

    YYPage {
        SettingsLead(t("查词、MDict 词典、难词注释与生词"))
        YYLabel(t("查词"))
        YYGroup {
            row { YYRow(t("查词时自动发音"), trailing = { Toggle(speak, { speak = it }) }) }
            row {
                YYRow(
                    title = t("查词发音音色"),
                    value = voiceLabel,
                    chevron = true,
                ) {
                    previewError = null
                    voiceSheetOpen = true
                }
            }
            row {
                YYRow(t("英文发音"), trailing = {
                    YYSegments(listOf("en-GB" to t("英音"), "en-US" to t("美音")), accent, { accent = it }, small = true, modifier = Modifier.widthIn(min = YY.s(110)))
                })
            }
        }
        YYLabel(t("MDict 词典"))
        MDictList(core)
        YYNote(t("按列表顺序优先查词，未命中时使用内置离线英汉词典（支持词形还原）；长按可移除。"))
        YYLabel(t("难词注释"))
        YYGroup {
            row { DetailSwitch(t("难词行间释义"), t("阅读英文书时，在较难词汇上方标注简短中文词义"), gloss) { gloss = it } }
            row {
                // The five levels get the row's whole width: their English names are long.
                Column(Modifier.fillMaxWidth().padding(vertical = YY.s(8)), verticalArrangement = Arrangement.spacedBy(YY.s(6))) {
                    Row {
                        Text(t("词汇难度"), style = YY.font(11.5f), color = YY.c.t1, modifier = Modifier.weight(1f).alignByBaseline())
                        Text(t("等级越高，仅标注更生僻的词"), style = YY.font(10f), color = YY.c.t3, modifier = Modifier.alignByBaseline())
                    }
                    YYSegments(GLOSS_LEVELS.map { it.first to t(it.second) }, level, { if (gloss && !glossVocab) level = it }, small = true,
                        modifier = Modifier.fillMaxWidth().alpha(if (gloss && !glossVocab) 1f else 0.5f))
                }
            }
            row { YYRow(t("仅标注生词本中的词"), trailing = { Toggle(glossVocab, { glossVocab = it }, enabled = gloss) }) }
            row {
                Column(
                    Modifier.fillMaxWidth().padding(vertical = YY.s(8)).alpha(if (gloss) 1f else 0.5f),
                    verticalArrangement = Arrangement.spacedBy(YY.s(8)),
                ) {
                    Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(YY.s(8))) {
                        Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(YY.s(1))) {
                            Text(t("注释大小"), style = YY.font(11.5f), color = YY.c.t1)
                            Text(t("调整单词上方释义文字的大小，跟随正文比例缩放"), style = YY.font(10f), color = YY.c.t3)
                        }
                        if (glossPercent != ForeignPrefs.DEFAULT_GLOSS_PERCENT) {
                            Text(
                                t("恢复标准"),
                                style = YY.font(10f, FontWeight.Medium),
                                color = YY.tint.accent,
                                modifier = Modifier.clickable(enabled = gloss) {
                                    glossSizeKey = ForeignPrefs.GlossSize.MD.key
                                },
                            )
                        }
                        Text(
                            ForeignPrefs.glossSizeLabel(glossSizeKey),
                            style = YY.font(10f, FontWeight.Medium),
                            color = YY.c.t2,
                        )
                    }
                    YYSegments<String?>(
                        ForeignPrefs.GlossSize.entries.map { it.key to t(it.labelZh) },
                        glossPreset?.key,
                        { picked -> if (gloss && picked != null) glossSizeKey = picked },
                        small = true,
                        modifier = Modifier.fillMaxWidth(),
                    )
                    Row(
                        Modifier.fillMaxWidth(),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(YY.s(8)),
                    ) {
                        Text(t("小"), style = YY.font(10f), color = YY.c.t3)
                        YYSlider(
                            value = glossPercent.toFloat(),
                            onChange = { raw ->
                                if (gloss) {
                                    val next = ForeignPrefs.glossStorageValue(kotlin.math.round(raw).toInt())
                                    if (next != glossSizeKey) glossSizeKey = next
                                }
                            },
                            range = ForeignPrefs.GLOSS_PERCENT_MIN.toFloat()..ForeignPrefs.GLOSS_PERCENT_MAX.toFloat(),
                            modifier = Modifier.weight(1f),
                            description = t("注释大小"),
                            state = ForeignPrefs.glossSizeLabel(glossSizeKey),
                        )
                        Text(t("大"), style = YY.font(10f), color = YY.c.t3)
                    }
                }
            }
            row {
                Column(
                    Modifier.fillMaxWidth().padding(vertical = YY.s(8)).alpha(if (gloss) 1f else 0.5f),
                    verticalArrangement = Arrangement.spacedBy(YY.s(8)),
                ) {
                    Row(verticalAlignment = Alignment.CenterVertically) {
                        Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(YY.s(1))) {
                            Text(t("注释颜色"), style = YY.font(11.5f), color = YY.c.t1)
                            Text(t("自定义单词上方注释文字颜色，深色纸张自动适配亮度"), style = YY.font(10f), color = YY.c.t3)
                        }
                        Text(
                            swatchLabel(glossColor.ifBlank { null }, palette),
                            style = YY.font(10f, FontWeight.Medium),
                            color = YY.c.t2,
                        )
                    }
                    ColorSwatchStrip(
                        selectedSpec = glossColor.ifBlank { null },
                        allowAuto = true,
                        dark = dark,
                        onSelect = { picked -> if (gloss) glossColor = picked.orEmpty() },
                    )
                }
            }
            row {
                val glossInk = ForeignPrefs.glossPreviewColor(glossColor, dark, YY.c.t2)
                val glossScale = ForeignPrefs.glossPreviewScale(glossSizeKey)
                Column(Modifier.padding(vertical = YY.s(6)), verticalArrangement = Arrangement.spacedBy(YY.s(2))) {
                    Text(t("预览"), style = YY.font(10f), color = YY.c.t3)
                    val serif = FontFamily.Serif
                    Text(
                        "It is a truth universally known among readers,",
                        style = YY.font(12f, family = serif),
                        color = YY.c.t1,
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis,
                        modifier = Modifier.padding(top = YY.s(2)),
                    )
                    Row(verticalAlignment = Alignment.Bottom) {
                        Text("universally ", style = YY.font(12f, family = serif), color = YY.c.t1)
                        Column(horizontalAlignment = Alignment.CenterHorizontally) {
                            Text(
                                t("公认"),
                                style = YY.font(9.5f * glossScale),
                                color = if (gloss && !glossVocab && level <= 4) glossInk else YY.c.card.copy(alpha = 0f),
                            )
                            Text("acknowledged", style = YY.font(12f, family = serif), color = YY.c.t1)
                        }
                        Text(", that a single man…", style = YY.font(12f, family = serif), color = YY.c.t1, maxLines = 1, overflow = TextOverflow.Ellipsis)
                    }
                }
            }
        }
        YYLabel(t("生词"))
        YYGroup {
            row {
                Row(Modifier.fillMaxWidth().padding(vertical = YY.s(8)), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(YY.s(10))) {
                    Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(YY.s(3))) {
                        Text(t("在书中标记生词"), style = YY.font(11.5f, FontWeight.SemiBold), color = YY.c.t1)
                        Text(buildAnnotatedString {
                            append("…this truth is so well ")
                            withStyle(SpanStyle(color = YY.c.t1, textDecoration = if (mark) TextDecoration.Underline else null)) { append("fixed") }
                            append(" in the minds…")
                        }, style = YY.font(11f, family = FontFamily.Serif), color = YY.c.t2)
                    }
                    Toggle(mark, { mark = it })
                }
            }
        }
        YYNote(t("「在学」生词在所有书中以虚线标出，标为「已掌握」后不再标记。"))
    }

    if (voiceSheetOpen) {
        ModalBottomSheet(
            onDismissRequest = {
                WordVoice.stop()
                previewingKey = null
                voiceSheetOpen = false
            },
            sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true),
            containerColor = YY.c.bg,
            dragHandle = { YYSheetDragHandle() },
        ) {
            Column(
                modifier = Modifier
                    .fillMaxWidth()
                    .heightIn(max = 520.dp)
                    .verticalScroll(rememberScrollState())
                    .padding(horizontal = 16.dp)
                    .padding(bottom = 24.dp),
                verticalArrangement = Arrangement.spacedBy(10.dp),
            ) {
                Text(t("查词发音音色"), style = YY.font(15f, FontWeight.SemiBold), color = YY.c.t1)
                previewError?.takeIf { it.isNotBlank() }?.let { err ->
                    Text(err, style = YY.font(11f), color = YY.c.danger)
                }

                @Composable
                fun VoiceOptionRow(id: String, title: String, detail: String?) {
                    val selected = voiceId.trim() == id
                    val pKey = id.ifEmpty { "__follow__" }
                    val playing = previewingKey == pKey
                    Row(
                        modifier = Modifier
                            .fillMaxWidth()
                            .clickable {
                                voiceId = id
                                previewError = null
                            }
                            .padding(vertical = 8.dp),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(10.dp),
                    ) {
                        Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
                            Text(
                                title,
                                style = YY.font(13f, if (selected) FontWeight.SemiBold else FontWeight.Normal),
                                color = YY.c.t1,
                                maxLines = 1,
                                overflow = TextOverflow.Ellipsis,
                            )
                            detail?.takeIf { it.isNotBlank() }?.let {
                                Text(it, style = YY.font(11f), color = YY.c.t3, maxLines = 1, overflow = TextOverflow.Ellipsis)
                            }
                        }
                        if (selected) {
                            Icon(Icons.check, null, tint = YY.tint.accent, modifier = Modifier.size(16.dp))
                        }
                        Box(
                            modifier = Modifier
                                .size(30.dp)
                                .clip(CircleShape)
                                .background(YY.c.inset)
                                .clickable {
                                    if (playing) {
                                        WordVoice.stop()
                                        previewingKey = null
                                    } else {
                                        previewError = null
                                        previewingKey = pKey
                                        WordVoice.say(
                                            context = context,
                                            text = "acknowledged",
                                            language = accent,
                                            prefOverride = id,
                                            onFinished = { if (previewingKey == pKey) previewingKey = null },
                                            onError = { msg ->
                                                if (previewingKey == pKey) previewingKey = null
                                                previewError = msg
                                            },
                                        )
                                    }
                                },
                            contentAlignment = Alignment.Center,
                        ) {
                            Icon(
                                if (playing) Icons.stop else Icons.play,
                                if (playing) t("停止") else t("试听"),
                                tint = if (playing) YY.tint.accent else YY.c.t2,
                                modifier = Modifier.size(13.dp),
                            )
                        }
                    }
                }

                YYGroup {
                    row { VoiceOptionRow("", t("跟随朗读设置"), followDetail) }
                    row {
                        VoiceOptionRow(
                            ForeignPrefs.SYSTEM_VOICE_SENTINEL,
                            t("系统自带语音"),
                            if (accent == "en-US") t("美音 (en-US)") else t("英音 (en-GB)"),
                        )
                    }
                }
                if (voiceChoices.isNotEmpty()) {
                    YYLabel(t("指定音色"))
                    YYGroup {
                        voiceChoices.forEach { v ->
                            row { VoiceOptionRow(v.id, v.name, v.qualityName) }
                        }
                    }
                }
            }
        }
    }
}

// MARK: 工具

/** 工具: extensible Hub for multi-engine translation, web search engines, desktop book-lyrics, and future tools. */
@Composable
fun ToolsPage(library: Library, push: (MePage) -> Unit) {
    val core = library.core
    var translateCount by remember { mutableIntStateOf(0) }
    var searchCount by remember { mutableIntStateOf(0) }
    var searchPlacement by app.yuyue.design.rememberPref(app.yuyue.reader.WebSearchPrefs.PLACEMENT, app.yuyue.reader.WebSearchPrefs.DEFAULT_PLACEMENT)
    var lastSearchPlacement by app.yuyue.design.rememberPref(app.yuyue.reader.WebSearchPrefs.LAST_ACTIVE_PLACEMENT, "rail")
    val captionTick = app.yuyue.caption.CaptionManager.revision
    LaunchedEffect(core) {
        withContext(Dispatchers.IO) {
            translateCount = runCatching { core.translateProviders().count { it.enabled } }.getOrDefault(0)
            searchCount = runCatching { core.webSearchEngines().count { it.enabled } }.getOrDefault(0)
        }
    }
    YYPage {
        SettingsLead(t("多引擎翻译、搜索引擎、悬浮书词与扩展工具"))
        YYLabel(t("查译与检索"))
        YYGroup {
            row {
                YYRow(
                    title = t("多引擎翻译"),
                    icon = Icons.translate,
                    value = t("已开启 %lld 个", translateCount),
                    chevron = true,
                ) { push(MePage.ToolsTranslate) }
            }
            row {
                val searchOn = searchPlacement != "off"
                YYRow(
                    title = t("搜索引擎"),
                    icon = Icons.search,
                    value = if (searchOn) t("已开启 %lld 个", searchCount) else null,
                    chevron = true,
                    trailing = {
                        Switch(
                            checked = searchOn,
                            onCheckedChange = { on ->
                                if (on) {
                                    searchPlacement = if (lastSearchPlacement == "drawer") "drawer" else "rail"
                                } else {
                                    if (searchPlacement != "off") lastSearchPlacement = searchPlacement
                                    searchPlacement = "off"
                                }
                            },
                            colors = SwitchDefaults.colors(
                                checkedTrackColor = YY.tint.fill,
                                checkedThumbColor = YY.c.card,
                                uncheckedTrackColor = YY.c.inset,
                                uncheckedBorderColor = YY.c.line,
                            ),
                        )
                    },
                ) { push(MePage.ToolsSearch) }
            }
        }
        YYLabel(t("悬浮伴听"))
        YYGroup {
            row { CaptionSettingsRow(library, captionTick) { push(MePage.ToolsCaption) } }
        }
        YYNote(t("工具引擎列表与顺序会跨设备同步；API 密钥仅保存在本机加密存储，不会同步到云端。"))
    }
}

/** 工具 › 多引擎翻译（与阅读页翻译弹窗设置复用同一内容）。 */
@Composable
fun ToolsTranslatePage(
    core: uniffi.yuyue_core.YuyueCore,
    openCompanionSettings: () -> Unit,
) {
    YYPage {
        SettingsLead(t("配置多引擎并发翻译、首选目标语言与书伴 AI 精翻"))
        ToolsTranslateContent(core, openCompanionSettings)
    }
}

/** 工具 › 搜索引擎。 */
@Composable
fun ToolsSearchPage(core: uniffi.yuyue_core.YuyueCore) {
    YYPage {
        SettingsLead(t("选词栏品牌圆点快捷搜索，中英文书通用"))
        WebSearchSettingsSection(core)
        YYNote(t("支持 {q}、%s 或 @ 查询占位符，自定义引擎列表跨设备同步。"))
    }
}

/** 难词注释's levels, as on Apple (`ForeignPrefs.levels`). */
internal val GLOSS_LEVELS = listOf(2 to "四级", 3 to "六级", 4 to "考研", 5 to "雅思", 6 to "GRE")


// MARK: 存储


private class Usage(
    val total: Long, val free: Long, val books: List<Pair<String, Long>>, val deleted: List<uniffi.yuyue_core.BookSummary>, val deletedBytes: Long,
    val audio: Long, val voiceModel: Long, val aligner: Long, val cohere: Long, val fonts: Long, val companion: Long, val sectionCacheClearable: Long,
)

private fun bytes(f: File): Long = if (f.isFile) f.length() else f.listFiles()?.sumOf(::bytes) ?: 0

/** Splits a book folder into `(nonCacheBytes, sectionCacheBytes)` (`sections.pak` / legacy `s/`). */
private fun splitBookBytes(dir: File): Pair<Long, Long> {
    var fileBytes = 0L
    var cacheBytes = 0L
    for (child in dir.listFiles().orEmpty()) {
        val sz = bytes(child)
        if (child.name == "sections.pak" || child.name == "s") {
            cacheBytes += sz
        } else {
            fileBytes += sz
        }
    }
    return fileBytes to cacheBytes
}

private fun measure(library: Library): Usage {
    val active = library.books.map { it.id }.toSet()
    val dirs = File(library.dataDir, "books").listFiles()?.filter { !it.name.startsWith(".") } ?: emptyList()
    val sectionStats = runCatching { library.core.sectionCacheStats() }.getOrNull()
    val clearableBookIds = sectionStats?.clearableEntries?.mapTo(HashSet()) { it.bookId }.orEmpty()
    val kept = ArrayList<Pair<String, Long>>()
    var sectionCacheClearable = 0L
    val totalSizes = HashMap<String, Long>()
    for (dir in dirs) {
        val (fileBytes, cacheBytes) = splitBookBytes(dir)
        val fullBytes = fileBytes + cacheBytes
        totalSizes[dir.name] = fullBytes
        if (dir.name in active) {
            if (dir.name in clearableBookIds) {
                kept.add(dir.name to fileBytes)
                sectionCacheClearable += cacheBytes
            } else {
                kept.add(dir.name to fullBytes)
            }
        }
    }
    val deleted = library.core.deletedBooks()
    val deletedIds = deleted.map { it.id }.toSet()
    val deletedBytes = totalSizes.filterKeys { it in deletedIds }.values.sum()
    val alignerFile = app.yuyue.speech.Aligner.file(library.dataDir)
    val aligner = bytes(alignerFile) + bytes(File(alignerFile.parentFile, ".${alignerFile.name}.part"))
    val modelsDir = File(library.dataDir, "models")
    val cohere = app.yuyue.speech.CohereListener.allManagedModelFiles.sumOf { name ->
        bytes(File(modelsDir, name)) + bytes(File(modelsDir, ".$name.part"))
    }
    val voiceModel = maxOf(0L, bytes(File(library.dataDir, "models")) - aligner - cohere)
    return Usage(
        bytes(library.dataDir), StatFs(library.dataDir.path).availableBytes, kept.sortedByDescending { it.second }, deleted, deletedBytes,
        audio = bytes(File(library.dataDir, "audiobooks")), voiceModel = voiceModel, aligner = aligner, cohere = cohere,
        fonts = bytes(File(library.dataDir, "fonts")),
        companion = bytes(File(library.dataDir, "companion")),
        sectionCacheClearable = sectionCacheClearable,
    )
}

/** 存储, as the Mac's: what 语阅 takes, the books deleted (kept 30 days), and each book from
 *  the largest. */
@Composable
fun StoragePage(library: Library) {
    val context = LocalContext.current
    val scope = androidx.compose.runtime.rememberCoroutineScope()
    var version by remember { mutableIntStateOf(0) }
    var usage by remember { mutableStateOf<Usage?>(null) }
    var rebuildingIndex by remember { mutableStateOf(false) }
    var rebuiltMarkCount by remember { mutableStateOf<Int?>(null) }
    LaunchedEffect(version, library.books) {
        try {
            usage = withContext(Dispatchers.IO) { measure(library) }
        } catch (e: kotlinx.coroutines.CancellationException) {
            throw e
        } catch (e: Exception) {
            library.alert = Library.message(e)
        }
    }
    fun size(b: Long) = Formatter.formatShortFileSize(context, b)
    val u = usage
    val deleted = u?.deleted.orEmpty()
    val bookBytes = u?.books?.sumOf { it.second } ?: 0
    val sectionCache = u?.sectionCacheClearable ?: 0L
    val audio = u?.audio ?: 0
    val voiceModel = u?.voiceModel ?: 0
    val aligner = u?.aligner ?: 0
    val cohere = u?.cohere ?: 0
    val fonts = u?.fonts ?: 0
    val deletedBytes = u?.deletedBytes ?: 0
    // As the Mac's bar: books, layout cache, recordings, voice models, aligner, cohere ASR, fonts, what's deleted, the rest; the empty ones left out.
    val parts = listOf(
        t("书籍文件") to bookBytes,
        t("排版缓存") to sectionCache,
        t("有声书录音") to audio,
        t("朗读模型") to voiceModel,
        t("识别模型") to cohere,
        t("对齐模型") to aligner,
        t("字体") to fonts,
        t("已删除") to deletedBytes,
        t("其他") to maxOf(0L, (u?.total ?: 0L) - bookBytes - sectionCache - audio - voiceModel - cohere - aligner - fonts - deletedBytes),
    ).filterIndexed { i, p -> i == 0 || p.second > 0 }
    val fill = YY.tint.fill
    val colors = mapOf(
        t("书籍文件") to fill,
        t("排版缓存") to YY.c.t2.copy(alpha = 0.55f),
        t("有声书录音") to fill.copy(alpha = 0.6f),
        t("朗读模型") to YY.c.t2,
        t("识别模型") to fill.copy(alpha = 0.48f),
        t("对齐模型") to YY.c.t3,
        t("字体") to fill.copy(alpha = 0.35f),
        t("已删除") to YY.c.danger.copy(alpha = 0.7f),
        t("其他") to YY.c.tint,
    )
    YYPage {
        SettingsLead(t("书库、有声书与本地缓存占用的空间"))
        Column(Modifier.padding(top = YY.s(10), bottom = YY.s(14)).fillMaxWidth().background(YY.c.card, RoundedCornerShape(YY.s(16))).padding(horizontal = YY.s(14), vertical = YY.s(13))) {
            Text(t("已用空间"), style = YY.font(10.5f), color = YY.c.t3)
            Row {
                val (number, unit) = (u?.let { size(it.total) } ?: "…").let { s -> s.substringBeforeLast(' ', s) to s.substringAfterLast(' ', "") }
                Text(number, style = YY.font(26f, FontWeight.Bold, tnum = true), color = YY.c.t1, modifier = Modifier.alignByBaseline())
                if (unit.isNotEmpty() && unit != number) {
                    Text(unit, style = YY.font(12f, FontWeight.SemiBold), color = YY.c.t1, modifier = Modifier.padding(start = YY.s(3)).alignByBaseline())
                }
                Spacer(Modifier.weight(1f))
                u?.let { Text(t("本机可用 %@", size(it.free)), style = YY.font(10f, tnum = true), color = YY.c.t3, modifier = Modifier.alignByBaseline()) }
            }
            val total = maxOf(1L, parts.sumOf { it.second })
            Row(Modifier.padding(top = YY.s(10)).fillMaxWidth().height(YY.s(10)).background(YY.c.inset, RoundedCornerShape(YY.s(5))), horizontalArrangement = Arrangement.spacedBy(2.dp)) {
                parts.forEachIndexed { i, (_, b) ->
                    if (b > 0) Box(Modifier.weight(maxOf(0.01f, b.toFloat() / total)).height(YY.s(10)).background(colors[parts[i].first] ?: YY.c.tint))
                }
            }
            Column(Modifier.padding(top = YY.s(12)), verticalArrangement = Arrangement.spacedBy(YY.s(7))) {
                for (pair in parts.chunked(2)) Row(horizontalArrangement = Arrangement.spacedBy(YY.s(16))) {
                    for ((label, b) in pair) Row(Modifier.weight(1f), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(YY.s(6))) {
                        Box(Modifier.size(YY.s(8)).background(colors[label] ?: YY.c.tint, CircleShape))
                        Text(label, style = YY.font(10.5f), color = YY.c.t2, maxLines = 1, overflow = TextOverflow.Ellipsis, modifier = Modifier.weight(1f))
                        Text(size(b), style = YY.font(10.5f, FontWeight.Medium, tnum = true), color = YY.c.t1)
                    }
                }
            }
        }
        // Each thing that can be thrown away is a card: what it is, then the red words that do it, after asking.
        var asking by remember { mutableStateOf<String?>(null) }
        YYGroup {
            row { DetailRow(t("最近删除 · %lld 本（%@）", deleted.size, size(u?.deletedBytes ?: 0)), t("保留 30 天以便恢复，到期自动清理")) }
            deleted.forEach { book ->
                row {
                    Row(
                        Modifier.fillMaxWidth().padding(vertical = YY.s(7)),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(YY.s(10)),
                    ) {
                        BookCover(book, Modifier.width(YY.s(24)))
                        Text(book.title, color = YY.c.t1, style = YY.font(12f, FontWeight.SemiBold), modifier = Modifier.weight(1f))
                        YYButton(t("恢复"), ButtonKind.Raised, ButtonSize.Small) { library.restoreBook(book.id) }
                    }
                }
            }
            row { DestructiveRow(t("立即清空"), enabled = deleted.isNotEmpty()) { asking = "deleted" } }
        }
        if (voiceModel > 0) {
            Spacer(Modifier.height(YY.s(12)))
            YYGroup {
                row { DetailRow(t("朗读模型与声音包 · %@", size(voiceModel)), t("离线朗读模型、自带声音与音效包；移除后可在听书设置里重新下载")) }
                row { DestructiveRow(t("移除"), enabled = app.yuyue.speech.LiveVoiceModel.state !is app.yuyue.speech.LiveVoiceModel.State.Downloading) { asking = "voiceModel" } }
            }
        }
        if (aligner > 0) {
            Spacer(Modifier.height(YY.s(12)))
            YYGroup {
                row { DetailRow(t("语音对齐模型 · %@", size(aligner)), t("用于有声书句级对齐；移除后下次合成时重新下载（约 300 MB）")) }
                row { DestructiveRow(t("移除")) { asking = "model" } }
            }
        }
        if (cohere > 0) {
            Spacer(Modifier.height(YY.s(12)))
            YYGroup {
                row { DetailRow(t("Cohere 2.0 离线识别模型 · %@", size(cohere)), t("用于播客字幕、说话人分离、静音降噪与有声书转写；移除后可在朗读设置重新下载")) }
                row { DestructiveRow(t("移除")) { asking = "cohere" } }
            }
        }
        Spacer(Modifier.height(YY.s(12)))
        YYGroup {
            row { DetailRow(t("阅读排版缓存 · %@", size(u?.sectionCacheClearable ?: 0)), t("仅清理章节排版与分句缓存，不影响书籍原文件、进度和笔记，下次打开自动重建")) }
            row { DestructiveRow(t("清理"), enabled = (u?.sectionCacheClearable ?: 0) > 0) { asking = "sectionCache" } }
        }
        Spacer(Modifier.height(YY.s(12)))
        YYGroup {
            row { DetailRow(t("书伴问答缓存 · %@", size(u?.companion ?: 0)), t("同章节重复提问直接读取本地缓存，不重复调用模型")) }
            row { DestructiveRow(t("清理"), enabled = (u?.companion ?: 0) > 0) { asking = "companion" } }
        }
        Spacer(Modifier.height(YY.s(12)))
        YYGroup {
            row {
                val idxTitle = rebuiltMarkCount?.let { t("笔记搜索索引 · 已索引 %lld 条", it) } ?: t("笔记搜索索引")
                DetailRow(idxTitle, t("用于加速全部笔记列表与全局搜索；若章节名或条目未同步，可手动重建")) {
                    YYButton(t("重建索引"), ButtonKind.Raised, ButtonSize.Small, enabled = !rebuildingIndex) {
                        rebuildingIndex = true
                        scope.launch {
                            val count = withContext(Dispatchers.IO) {
                                runCatching { library.core.rebuildMarkIndex().toInt() }.getOrNull()
                            }
                            if (count != null) {
                                rebuiltMarkCount = count
                                library.notesChanged()
                            }
                            rebuildingIndex = false
                        }
                    }
                }
            }
        }
        when (asking) {
            "deleted" -> ConfirmDialog(t("清空最近删除的 %lld 本书？", deleted.size), t("清空后文件将彻底删除，无法恢复。"), t("立即清空"), {
                scope.launch {
                    withContext(Dispatchers.IO) { runCatching { library.core.purgeDeleted(0) } }
                    version++
                }
            }) { asking = null }
            "sectionCache" -> ConfirmDialog(t("清理阅读排版缓存？"), t("仅清理章节排版与分句缓存，不影响书籍原文件、进度和笔记，下次打开书籍时会自动重新生成。"), t("清理"), {
                scope.launch {
                    withContext(Dispatchers.IO) { runCatching { library.core.pruneSectionCache(0u, 0UL) } }
                    version++
                }
            }) { asking = null }
            "voiceModel" -> ConfirmDialog(t("移除朗读模型与声音包？"), t("移除后将改用在线或系统声音朗读，随时可以在听书设置里重新下载。"), t("移除"), {
                scope.launch {
                    withContext(Dispatchers.IO) {
                        app.yuyue.speech.KokoroVoice.Engine.close()
                        val modelsDir = File(library.dataDir, "models")
                        val alignerName = app.yuyue.speech.Aligner.file(library.dataDir).name
                        val cohereNames = app.yuyue.speech.CohereListener.allManagedModelFiles
                            .flatMap { listOf(it, ".$it.part") }
                            .toSet()
                        modelsDir.listFiles()?.forEach { f ->
                            if (f.name != alignerName && f.name != ".$alignerName.part" && f.name !in cohereNames) {
                                f.deleteRecursively()
                            }
                        }
                        app.yuyue.speech.KokoroModel.refresh(library.dataDir)
                        app.yuyue.speech.LiveVoiceModel.refresh(library.dataDir)
                    }
                    version++
                }
            }) { asking = null }
            "cohere" -> ConfirmDialog(t("移除离线语音识别模型？"), t("已生成的播客字幕与有声书文字版不受影响；移除后可随时重新下载。"), t("移除"), {
                scope.launch {
                    withContext(Dispatchers.IO) {
                        app.yuyue.speech.CohereListener.deleteModel(library.dataDir)
                        app.yuyue.speech.CohereListener.deleteVad(library.dataDir)
                        app.yuyue.speech.CohereListener.deleteDiarize(library.dataDir)
                    }
                    version++
                }
            }) { asking = null }
            "model" -> ConfirmDialog(t("移除语音对齐模型？"), t("已合成的有声书不受影响；下次合成时将重新下载（约 300 MB）。"), t("移除"), {
                scope.launch {
                    withContext(Dispatchers.IO) {
                        val f = app.yuyue.speech.Aligner.file(library.dataDir)
                        f.delete()
                        File(f.parentFile, ".${f.name}.part").delete()
                    }
                    version++
                }
            }) { asking = null }
            "companion" -> ConfirmDialog(t("清理书伴问答缓存？"), t("将清理此设备保存的书伴问答缓存。"), t("清理"), {
                scope.launch {
                    withContext(Dispatchers.IO) { File(library.dataDir, "companion").deleteRecursively() }
                    version++
                }
            }) { asking = null }
        }
        if (u != null && u.books.isNotEmpty()) {
            YYLabel(t("各书占用空间"))
            YYGroup {
                for ((id, b) in u.books.take(30)) {
                    val book = library.books.firstOrNull { it.id == id } ?: continue
                    row {
                        Row(Modifier.fillMaxWidth().padding(vertical = YY.s(7)), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(YY.s(10))) {
                            BookCover(book, Modifier.width(YY.s(24)))
                            TwoLines(book.title, when (book.format) { BookFormat.PDF -> "PDF"; BookFormat.TXT -> "TXT"; BookFormat.MARKDOWN -> "Markdown"; BookFormat.MOBI -> "MOBI"; BookFormat.EPUB -> "EPUB"; BookFormat.AUDIO -> t("有声书"); BookFormat.PODCAST -> t("播客") }, Modifier.weight(1f))
                            Text(size(b), style = YY.font(11f, FontWeight.SemiBold, tnum = true), color = YY.c.t1)
                        }
                    }
                }
            }
        }
    }
}

/** 导入 MDict 词典: the ones imported, on or off, 导入 from the files on the phone. */
@OptIn(ExperimentalFoundationApi::class)
@Composable
private fun MDictList(core: uniffi.yuyue_core.YuyueCore) {
    val context = androidx.compose.ui.platform.LocalContext.current
    val scope = androidx.compose.runtime.rememberCoroutineScope()
    var list by androidx.compose.runtime.remember { androidx.compose.runtime.mutableStateOf(runCatching { core.dictionaries() }.getOrDefault(emptyList())) }
    var expandDefinition by rememberPref(ForeignPrefs.EXPAND_DEFINITION, true)
    var importing by androidx.compose.runtime.remember { androidx.compose.runtime.mutableStateOf<String?>(null) }
    var failed by androidx.compose.runtime.remember { androidx.compose.runtime.mutableStateOf<String?>(null) }
    fun reload() { list = runCatching { core.dictionaries() }.getOrDefault(emptyList()) }
    val picker = androidx.activity.compose.rememberLauncherForActivityResult(androidx.activity.result.contract.ActivityResultContracts.OpenMultipleDocuments()) { uris ->
        scope.launch {
            failed = null
            val files = kotlinx.coroutines.withContext(kotlinx.coroutines.Dispatchers.IO) {
                uris.map { uri ->
                    val name = runCatching {
                        context.contentResolver.query(uri, arrayOf(android.provider.OpenableColumns.DISPLAY_NAME), null, null, null)
                            ?.use { if (it.moveToFirst()) it.getString(0) else null }
                    }.getOrNull() ?: uri.lastPathSegment?.substringAfterLast('/').orEmpty()
                    name to uri
                }
            }
            val styles = files.filter { (name, _) -> name.endsWith(".css", ignoreCase = true) }
            for ((fileName, uri) in files.filter { (name, _) -> name.endsWith(".mdx", ignoreCase = true) }) {
                val name = fileName.substringBeforeLast('.')
                importing = name
                val result = kotlinx.coroutines.withContext(kotlinx.coroutines.Dispatchers.IO) {
                    runCatching {
                        val dir = java.nio.file.Files.createTempDirectory(context.cacheDir.toPath(), "mdict-").toFile()
                        try {
                            val file = dir.resolve(fileName.substringAfterLast('/').substringAfterLast('\\'))
                            fun copy(source: android.net.Uri, target: java.io.File) {
                                requireNotNull(context.contentResolver.openInputStream(source)).use { input ->
                                    target.outputStream().use { input.copyTo(it) }
                                }
                            }
                            copy(uri, file)
                            val css = styles.firstOrNull { it.first.substringBeforeLast('.').equals(name, ignoreCase = true) }
                                ?: styles.singleOrNull()?.takeIf { files.size == 2 }
                            val cssFile = css?.let { dir.resolve("stylesheet.css").also { target -> copy(it.second, target) } }
                            core.importDictionaryWithCss(file.path, cssFile?.path)
                        } finally {
                            dir.deleteRecursively()
                        }
                    }
                }
                result.exceptionOrNull()?.let { failed = Library.message(it) }
                reload()
            }
            importing = null
        }
    }
    var menuFor by androidx.compose.runtime.remember { androidx.compose.runtime.mutableStateOf<String?>(null) }
    var removing by androidx.compose.runtime.remember { androidx.compose.runtime.mutableStateOf<uniffi.yuyue_core.DictionaryInfo?>(null) }
    /** 往上挪 / 往下挪 — a word is looked up in this order. */
    fun move(id: String, step: Int) {
        val ids = list.map { it.id }.toMutableList()
        val i = ids.indexOf(id)
        if (i < 0 || i + step !in ids.indices) return
        java.util.Collections.swap(ids, i, i + step)
        runCatching { core.orderDictionaries(ids) }
        reload()
    }
    YYGroup {
        for ((n, d) in list.withIndex()) {
            row {
                // A long press opens a menu: removing one isn't a single slip of the finger away.
                Box(Modifier.combinedClickable(onClick = {}, onLongClick = { menuFor = d.id })) {
                    YYRow(d.title, value = t("%lld 个词条", d.entries.toLong()), trailing = {
                        Toggle(d.enabled, { on -> runCatching { core.setDictionary(d.id, on) }; reload() })
                    })
                    androidx.compose.material3.DropdownMenu(menuFor == d.id, { menuFor = null }, containerColor = YY.c.card) {
                        if (n > 0) app.yuyue.shelf.Item(t("上移"), Icons.arrowUp) { menuFor = null; move(d.id, -1) }
                        if (n < list.size - 1) app.yuyue.shelf.Item(t("下移"), Icons.arrowDown) { menuFor = null; move(d.id, 1) }
                        app.yuyue.shelf.Item(t("移除"), Icons.delete, danger = true) { menuFor = null; removing = d }
                    }
                }
            }
        }
        row {
            Row(Modifier.fillMaxWidth().clickable(enabled = importing == null) { picker.launch(arrayOf("*/*")) }.padding(vertical = YY.s(10)),
                verticalAlignment = Alignment.CenterVertically) {
                Text(importing?.let { t("正在导入 %@…", it) } ?: t("导入词典（.mdx / .css）"), style = YY.font(11.5f), color = YY.tint.accent)
            }
        }
        failed?.let { f -> row { Text(f, style = YY.font(10.5f), color = YY.c.danger, modifier = Modifier.padding(vertical = YY.s(6))) } }
        row { YYRow(t("点词时展开完整释义"), trailing = { Toggle(expandDefinition, { expandDefinition = it }) }) }
    }
    removing?.let { d ->
        ConfirmDialog(t("移除“%@”？", d.title), t("查词时不再检索；词典文件将从语阅中删除，需要时可重新导入。"), t("移除"),
            { runCatching { core.removeDictionary(d.id) }; reload() }) { removing = null }
    }
}
