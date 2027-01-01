package app.yuyue.reader

import android.graphics.Bitmap
import android.graphics.BitmapFactory
import androidx.activity.compose.BackHandler
import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.Image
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
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.statusBars
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.windowInsetsPadding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.shadow
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.ImageBitmap
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.compose.ui.window.Dialog
import androidx.compose.ui.window.DialogProperties
import app.yuyue.design.Icons
import app.yuyue.design.LocalTint
import app.yuyue.design.Prefs
import app.yuyue.design.SyncDialogSystemBars
import app.yuyue.design.fullScreenDialogTopPadding
import app.yuyue.design.YY
import app.yuyue.design.YYMotion
import app.yuyue.design.YYSegments
import app.yuyue.design.pressable
import app.yuyue.design.rememberPref
import app.yuyue.speech.CastScriptWorker
import app.yuyue.speech.Player
import app.yuyue.speech.SystemVoice
import app.yuyue.speech.TheatreWorker
import app.yuyue.speech.Voices
import app.yuyue.t
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import uniffi.yuyue_core.CastCharacter
import uniffi.yuyue_core.CastConfig
import uniffi.yuyue_core.CastMode
import uniffi.yuyue_core.SectionSummary
import uniffi.yuyue_core.TheatreEngine
import uniffi.yuyue_core.TheatreEpisode
import uniffi.yuyue_core.TheatreStatus
import uniffi.yuyue_core.TocItem
import uniffi.yuyue_core.YuyueCore
import java.io.File
import java.util.Locale
import kotlin.math.roundToInt

// ── Shared Theatre Surface Tokens & Engine Options ──────────────────────────────

internal fun theatreEstimatedMinutes(summary: SectionSummary): Int {
    if (summary.units > 0u) return (summary.units.toDouble() / 260.0).roundToInt().coerceAtLeast(1)
    if (summary.sentences > 0u) return (summary.sentences.toDouble() / 12.0).roundToInt().coerceAtLeast(1)
    return 10
}

internal data class TheatreEngineOption(
    val engine: TheatreEngine,
    val name: String,
    val icon: ImageVector,
    val price: String,
    val perChapterYuan: Double?,
    val tags: List<String>,
    val supportsBgm: Boolean,
) {
    companion object {
        val all: List<TheatreEngineOption>
            get() = listOf(
                TheatreEngineOption(
                    engine = TheatreEngine.SEED_AUDIO15,
                    name = "Seed Audio 1.5",
                    icon = Icons.musicNote,
                    price = t("约 ¥0.8 / 章"),
                    perChapterYuan = 0.8,
                    tags = listOf(t("含配乐"), t("空间环境声"), t("自然气口")),
                    supportsBgm = true,
                ),
                TheatreEngineOption(
                    engine = TheatreEngine.GEMINI38_MULTI,
                    name = t("Gemini 3.8 多角色"),
                    icon = Icons.sparkles,
                    price = t("约 ¥0.4 / 章"),
                    perChapterYuan = 0.4,
                    tags = listOf(t("纯多人对白"), t("中文读音准")),
                    supportsBgm = false,
                ),
                TheatreEngineOption(
                    engine = TheatreEngine.L2_SEQUENTIAL,
                    name = t("多角色朗读拼接"),
                    icon = Icons.personTwo,
                    price = t("不额外计费"),
                    perChapterYuan = 0.0,
                    tags = listOf(t("复用已配音色"), t("不含配乐")),
                    supportsBgm = false,
                ),
                TheatreEngineOption(
                    engine = TheatreEngine.ELEVEN_DIALOGUE,
                    name = t("ElevenLabs 对话"),
                    icon = Icons.waveform,
                    price = t("按字数"),
                    perChapterYuan = null,
                    tags = listOf(t("纯多人对白"), t("毫秒对齐")),
                    supportsBgm = false,
                ),
                TheatreEngineOption(
                    engine = TheatreEngine.FISH_DRAMA3,
                    name = "Fish Drama 3",
                    icon = Icons.headphones,
                    price = t("按时长"),
                    perChapterYuan = null,
                    tags = listOf(t("纯多人对白"), t("最多 16 角色")),
                    supportsBgm = false,
                ),
            )

        fun option(engine: TheatreEngine): TheatreEngineOption =
            all.firstOrNull { it.engine == engine } ?: all[2]
    }
}

internal data class TheatreSurfaceTokens(
    val isAmbient: Boolean,
    val isDark: Boolean,
    val accentId: String,
    val coverHueSat: Pair<Float, Float>?,
) {
    val backgroundBrush: Brush
        get() {
            if (!isAmbient) {
                val bg = if (isDark) Color(0xFF191A1D) else Color(0xFFEBEBED)
                return Brush.verticalGradient(listOf(bg, bg))
            }
            val hs = coverHueSat
            if (hs != null) {
                val (hue, sat) = hs
                if (sat > 0.08f) {
                    val s = (sat * 0.48f).coerceIn(0.14f, 0.24f)
                    return Brush.verticalGradient(
                        listOf(
                            Color.hsv(hue, s, 0.39f),
                            Color.hsv(hue, (s * 1.04f).coerceAtMost(1f), 0.31f),
                            Color.hsv(hue, (s * 1.06f).coerceAtMost(1f), 0.24f),
                        ),
                    )
                }
                return Brush.verticalGradient(listOf(Color(0xFF4C5258), Color(0xFF3C4147), Color(0xFF2E3237)))
            }
            return when (accentId) {
                "mist" -> Brush.verticalGradient(listOf(Color(0xFF495969), Color(0xFF394756), Color(0xFF2C3744)))
                "blush" -> Brush.verticalGradient(listOf(Color(0xFF6E5258), Color(0xFF584046), Color(0xFF453237)))
                "camel" -> Brush.verticalGradient(listOf(Color(0xFF5D5347), Color(0xFF484037), Color(0xFF38312A)))
                else -> Brush.verticalGradient(listOf(Color(0xFF5A6454), Color(0xFF464F42), Color(0xFF373F34)))
            }
        }

    val fg1: Color get() = if (isAmbient || isDark) Color(0xFFF7F7F5) else Color(0xFF1E2024)
    val fg2: Color get() = if (isAmbient || isDark) Color.White.copy(alpha = 0.76f) else Color(0xFF5C5F66)
    val fg3: Color get() = if (isAmbient || isDark) Color.White.copy(alpha = 0.52f) else Color(0xFF858890)
    val cardFill: Color get() = if (isAmbient) Color.White.copy(alpha = 0.115f) else if (isDark) Color.White.copy(alpha = 0.075f) else Color.White.copy(alpha = 0.64f)
    val cardStroke: Color get() = if (isAmbient) Color.White.copy(alpha = 0.14f) else if (isDark) Color.White.copy(alpha = 0.09f) else Color.Black.copy(alpha = 0.05f)
    val secFill: Color get() = if (isAmbient) Color.White.copy(alpha = 0.14f) else if (isDark) Color.White.copy(alpha = 0.11f) else Color(0xFF181A20).copy(alpha = 0.065f)
    val secFg: Color get() = if (isAmbient || isDark) Color.White else Color(0xFF26282D)
    val priFill: Color get() = if (isDark && !isAmbient) Color.White.copy(alpha = 0.95f) else Color.White
    val priFg: Color get() = Color(0xFF1C1E22)
    val rowDiv: Color get() = if (isAmbient || isDark) Color.White.copy(alpha = 0.11f) else Color.Black.copy(alpha = 0.07f)
    val roundFill: Color get() = if (isAmbient) Color.White.copy(alpha = 0.14f) else if (isDark) Color.White.copy(alpha = 0.12f) else Color.White.copy(alpha = 0.78f)
    val roundStroke: Color get() = if (isAmbient) Color.White.copy(alpha = 0.18f) else if (isDark) Color.White.copy(alpha = 0.12f) else Color.Black.copy(alpha = 0.07f)
    val switchOff: Color get() = if (isAmbient || isDark) Color.White.copy(alpha = 0.18f) else Color.Black.copy(alpha = 0.16f)
    val switchOn: Color get() = if (isAmbient) Color.White.copy(alpha = 0.40f) else if (isDark) Color.White.copy(alpha = 0.36f) else Color(0xFF2A2C31)
}

private sealed interface TheatreRoute {
    data object Make : TheatreRoute
    data object Chapters : TheatreRoute
    data object Engines : TheatreRoute
    data object Cast : TheatreRoute
    data class Progress(val section: UInt) : TheatreRoute
    data class Stage(val section: UInt) : TheatreRoute
}

private data class AuditionActor(
    val id: String,
    val name: String,
    val glyph: String,
    val hex: String,
)

private data class RangeSummary(
    val heroTitle: String,
    val rowValue: String,
    val shortTitle: String,
    val shortMeta: String,
    val metaLine: String,
    val primaryButtonTitle: String,
)

// ── 05 / 05b / 06 / 07 Theatre Root Sheet ───────────────────────────────────────

@Composable
fun TheatreRootSheet(
    core: YuyueCore,
    dataDir: File,
    bookId: String,
    bookTitle: String,
    coverPath: String?,
    sections: List<SectionSummary>,
    toc: List<TocItem> = emptyList(),
    currentSection: UInt,
    language: String,
    player: Player?,
    onJumpToProse: ((UInt, Int) -> Unit)? = null,
    onClose: () -> Unit,
) {
    Dialog(
        onDismissRequest = onClose,
        properties = DialogProperties(usePlatformDefaultWidth = false, decorFitsSystemWindows = false),
    ) {
        SyncDialogSystemBars(fullScreen = true)
        TheatreRootHost(
            core = core,
            dataDir = dataDir,
            bookId = bookId,
            bookTitle = bookTitle,
            coverPath = coverPath,
            sections = sections,
            toc = toc,
            currentSection = currentSection,
            language = language,
            player = player,
            onJumpToProse = onJumpToProse,
            onClose = onClose,
        )
    }
}

@Composable
private fun TheatreRootHost(
    core: YuyueCore,
    dataDir: File,
    bookId: String,
    bookTitle: String,
    coverPath: String?,
    sections: List<SectionSummary>,
    toc: List<TocItem>,
    currentSection: UInt,
    language: String,
    player: Player?,
    onJumpToProse: ((UInt, Int) -> Unit)?,
    onClose: () -> Unit,
) {
    val scope = rememberCoroutineScope()
    val tint = LocalTint.current
    val isDark = YY.dark
    var surfaceMode by rememberPref("theatre.surface", "ambient")

    var route by remember(bookId, currentSection) { mutableStateOf<TheatreRoute>(TheatreRoute.Make) }
    var initializedRoute by remember(bookId, currentSection) { mutableStateOf(false) }
    var pickedSections by remember(bookId, currentSection) { mutableStateOf(setOf(currentSection)) }
    var draftSections by remember(bookId, currentSection) { mutableStateOf(setOf(currentSection)) }
    var selectedEngine by remember { mutableStateOf(TheatreWorker.recommendedEngine()) }
    var bgmOn by remember { mutableStateOf(true) }
    var episodesBySection by remember { mutableStateOf<Map<UInt, TheatreEpisode>>(emptyMap()) }
    var characters by remember { mutableStateOf<List<CastCharacter>>(emptyList()) }
    var castConfig by remember {
        mutableStateOf(CastConfig(false, CastMode.OFF, "cloud_director", null, null, false))
    }
    var defaultNarratorId by remember { mutableStateOf("") }
    var coverBitmap by remember(coverPath) { mutableStateOf<ImageBitmap?>(null) }
    var coverHueSat by remember(coverPath) { mutableStateOf<Pair<Float, Float>?>(null) }
    var reloadNonce by remember { mutableIntStateOf(0) }

    val tocTitles = remember(toc) {
        val m = HashMap<UInt, String>()
        for (item in toc) {
            val trimmed = item.title.trim()
            if (trimmed.isNotEmpty() && !m.containsKey(item.section)) m[item.section] = trimmed
        }
        m
    }

    fun sectionTitle(sec: UInt): String {
        val idx = sec.toInt()
        sections.getOrNull(idx)?.title?.trim()?.takeIf { it.isNotEmpty() }?.let { return it }
        tocTitles[sec]?.takeIf { it.isNotEmpty() }?.let { return it }
        return t("第 %lld 章", (sec.toInt() + 1).toLong())
    }

    fun computeRangeSummary(set: Set<UInt>): RangeSummary {
        val sorted = set.sorted()
        val count = sorted.size
        val eng = TheatreEngineOption.option(selectedEngine)
        val mins = sorted.sumOf { sec ->
            sections.getOrNull(sec.toInt())?.let(::theatreEstimatedMinutes) ?: 10
        }
        val durStr = when {
            count == 0 -> "—"
            mins >= 60 -> t("约 %lld 小时 %lld 分", (mins / 60).toLong(), (mins % 60).toLong())
            else -> t("约 %lld 分钟", mins.toLong())
        }
        val waitStr = when {
            count == 0 -> "—"
            count == 1 -> t("3–5 分钟")
            else -> t("约 %lld 分钟", (count * 3).toLong())
        }
        val costStr = when {
            count == 0 -> "—"
            eng.perChapterYuan == 0.0 -> t("不额外计费")
            eng.perChapterYuan != null -> t("约 ¥%@", String.format(Locale.US, "%.1f", eng.perChapterYuan * count))
            else -> eng.price
        }
        val regenCount = sorted.count { episodesBySection[it]?.status == TheatreStatus.READY }
        val regenSuffix = if (regenCount > 0) t(" · 含 %lld 章重做", regenCount.toLong()) else ""
        if (count == 0) {
            return RangeSummary(
                heroTitle = t("请选择章节"),
                rowValue = t("尚未选择"),
                shortTitle = t("未选章节"),
                shortMeta = t("请至少选 1 章"),
                metaLine = t("请先选择要生成的章节"),
                primaryButtonTitle = t("先选章节"),
            )
        }
        if (count == 1) {
            val only = sorted.first()
            val title = sectionTitle(only)
            return RangeSummary(
                heroTitle = title,
                rowValue = if (only == currentSection) t("仅本章") else title,
                shortTitle = title,
                shortMeta = "$title · $durStr · $costStr",
                metaLine = t("成品%@ · 耗时 %@ · %@%@", durStr, waitStr, costStr, regenSuffix),
                primaryButtonTitle = t("开始生成"),
            )
        }
        val isContig = sorted.zipWithNext().all { (a, b) -> b == a + 1u }
        val span = if (isContig) {
            t("第 %lld–%lld 章", (sorted.first().toInt() + 1).toLong(), (sorted.last().toInt() + 1).toLong())
        } else {
            t("已选 %lld 章", count.toLong())
        }
        return RangeSummary(
            heroTitle = if (isContig) t("%@ · 共 %lld 章", span, count.toLong()) else span,
            rowValue = t("%@（%lld 章）", span, count.toLong()),
            shortTitle = span,
            shortMeta = "$span · $durStr · $costStr",
            metaLine = t("成品%@ · 耗时 %@ · %@%@", durStr, waitStr, costStr, regenSuffix),
            primaryButtonTitle = t("生成 %lld 章", count.toLong()),
        )
    }

    LaunchedEffect(coverPath) {
        if (coverPath.isNullOrEmpty()) return@LaunchedEffect
        val loaded = withContext(Dispatchers.IO) {
            runCatching {
                val opts = BitmapFactory.Options().apply { inSampleSize = 2 }
                val bmp = BitmapFactory.decodeFile(coverPath, opts) ?: return@runCatching null
                bmp.asImageBitmap() to measureCoverHueSat(bmp)
            }.getOrNull()
        }
        if (loaded != null) {
            coverBitmap = loaded.first
            coverHueSat = loaded.second
        }
    }

    LaunchedEffect(bookId, currentSection, language, reloadNonce) {
        val (eps, chars, cfg, defVoice) = withContext(Dispatchers.IO) {
            val epList = runCatching { core.theatreListEpisodes(bookId) }.getOrDefault(emptyList())
            val chList = runCatching { core.castCharacters(bookId, currentSection) }.getOrDefault(emptyList())
            val c = runCatching { core.castConfig(bookId) }.getOrElse { castConfig }
            val narrator = player?.currentVoice(language)?.id
                ?: Voices.all(language, bookId).firstOrNull()?.id.orEmpty()
            Quad(epList.associateBy { it.section }, chList, c, narrator)
        }
        episodesBySection = eps
        characters = chars
        castConfig = cfg
        defaultNarratorId = defVoice
        if (!initializedRoute) {
            initializedRoute = true
            route = when {
                TheatreWorker.isBusy(bookId, currentSection) -> TheatreRoute.Progress(currentSection)
                eps[currentSection]?.status == TheatreStatus.READY -> TheatreRoute.Stage(currentSection)
                TheatreWorker.jobState(bookId, currentSection) is TheatreWorker.JobState.Failed -> TheatreRoute.Progress(currentSection)
                eps.values.any { it.status == TheatreStatus.READY } -> {
                    val readySec = eps.values.filter { it.status == TheatreStatus.READY }.minByOrNull { it.section }?.section ?: currentSection
                    if (currentSection == 0u && readySec != 0u) TheatreRoute.Stage(readySec) else TheatreRoute.Make
                }
                else -> TheatreRoute.Make
            }
            if (chars.none { it.linesHere > 0u }) {
                CastScriptWorker.ensureAttributed(core, bookId, currentSection.toInt(), prefetchNext = false, userInitiated = false)
            }
        } else {
            val r = route
            if (r is TheatreRoute.Progress && eps[r.section]?.status == TheatreStatus.READY && !TheatreWorker.isBusy(bookId, r.section)) {
                route = TheatreRoute.Stage(r.section)
            }
        }
    }

    LaunchedEffect(bookId) {
        launch { TheatreWorker.updated.collect { reloadNonce++ } }
        launch { CastScriptWorker.updated.collect { if (it == bookId) reloadNonce++ } }
    }

    DisposableEffect(Unit) { onDispose { SystemVoice.Engine.stopPreview() } }

    BackHandler(enabled = route != TheatreRoute.Make && route !is TheatreRoute.Stage && route !is TheatreRoute.Progress) {
        route = TheatreRoute.Make
    }

    val surface = remember(surfaceMode, isDark, tint.id, coverHueSat) {
        TheatreSurfaceTokens(
            isAmbient = surfaceMode == "ambient",
            isDark = isDark,
            accentId = tint.id,
            coverHueSat = coverHueSat,
        )
    }

    when (val r = route) {
        TheatreRoute.Make -> {
            val auditionList = remember(characters) {
                val out = ArrayList<AuditionActor>()
                out.add(AuditionActor("nar", t("旁白"), t("旁"), "#797B82"))
                val active = characters.filter { it.linesHere > 0u }.sortedByDescending { it.linesHere }
                val others = characters.filter { it.linesHere == 0u }.sortedByDescending { it.linesSoFar }
                (active + others).take(7).forEach { c ->
                    out.add(AuditionActor(c.id, c.name, c.avatar, c.color))
                }
                out
            }
            TheatreStudioContent(
                core = core,
                bookId = bookId,
                bookTitle = bookTitle,
                currentSection = currentSection,
                language = language,
                player = player,
                surface = surface,
                coverBitmap = coverBitmap,
                pickedSections = pickedSections,
                selectedEngine = selectedEngine,
                bgmOn = bgmOn,
                rangeSummary = computeRangeSummary(pickedSections),
                castConfig = castConfig,
                characters = characters,
                auditionList = auditionList,
                onToggleSurface = {
                    val next = if (surface.isAmbient) "mist" else "ambient"
                    surfaceMode = next
                    if (Prefs.isReady) Prefs.set("theatre.surface", next)
                },
                onToggleBgm = { bgmOn = it },
                onOpenChapters = {
                    draftSections = pickedSections
                    route = TheatreRoute.Chapters
                },
                onOpenEngines = { route = TheatreRoute.Engines },
                onOpenCast = { route = TheatreRoute.Cast },
                onStartGenerate = {
                    val sorted = pickedSections.sorted()
                    val first = sorted.firstOrNull() ?: return@TheatreStudioContent
                    val note = if (TheatreEngineOption.option(selectedEngine).supportsBgm && !bgmOn) {
                        "不要背景配乐，只保留人声与自然环境声。"
                    } else null
                    TheatreWorker.generateChapters(
                        core = core,
                        dataDir = dataDir,
                        bookId = bookId,
                        sections = sorted,
                        language = language,
                        defaultNarratorId = defaultNarratorId,
                        preferredEngine = selectedEngine,
                        directorNote = note,
                    )
                    route = TheatreRoute.Progress(first)
                },
                onClose = onClose,
            )
        }
        TheatreRoute.Chapters -> {
            TheatreChapterPickerScreen(
                sections = sections,
                tocTitles = tocTitles,
                currentSection = currentSection,
                readySections = episodesBySection.values.filter { it.status == TheatreStatus.READY }.map { it.section }.toSet(),
                draftSections = draftSections,
                summaryMeta = computeRangeSummary(draftSections).shortMeta,
                onDraftChange = { draftSections = it },
                onCancel = { route = TheatreRoute.Make },
                onDone = {
                    pickedSections = draftSections
                    route = TheatreRoute.Make
                },
            )
        }
        TheatreRoute.Engines -> {
            TheatreEnginePickerScreen(
                selectedEngine = selectedEngine,
                onSelect = {
                    selectedEngine = it
                    route = TheatreRoute.Make
                },
                onBack = { route = TheatreRoute.Make },
            )
        }
        TheatreRoute.Cast -> {
            CastStudioHost(
                core = core,
                dataDir = dataDir,
                bookId = bookId,
                bookTitle = bookTitle,
                section = currentSection,
                chapterTitle = sectionTitle(currentSection),
                language = language,
                player = player,
                returnLabel = t("返回生成声剧"),
                onChanged = { reloadNonce++ },
                onClose = { route = TheatreRoute.Make },
            )
        }
        is TheatreRoute.Progress -> {
            TheatreProgressSheetContent(
                core = core,
                dataDir = dataDir,
                bookId = bookId,
                bookTitle = bookTitle,
                section = r.section,
                chapterTitle = sectionTitle(r.section),
                language = language,
                defaultNarratorId = defaultNarratorId,
                preferredEngine = selectedEngine,
                episode = episodesBySection[r.section],
                onOpenStage = { readySec, sceneIdx ->
                    episodesBySection[readySec]?.let { ep ->
                        TheatreWorker.play(ep, dataDir, sceneIdx, bookTitle)
                    }
                    route = TheatreRoute.Stage(readySec)
                },
                onMinimize = onClose,
            )
        }
        is TheatreRoute.Stage -> {
            TheatrePlayerScreenContent(
                core = core,
                dataDir = dataDir,
                bookId = bookId,
                bookTitle = bookTitle,
                section = r.section,
                chapterTitle = sectionTitle(r.section),
                language = language,
                defaultNarratorId = defaultNarratorId,
                episode = episodesBySection[r.section],
                episodesBySection = episodesBySection,
                onOpenCast = { route = TheatreRoute.Cast },
                onJumpToProse = { sec, sent ->
                    onJumpToProse?.invoke(sec, sent)
                    onClose()
                },
                onRefresh = { reloadNonce++ },
                onEpisodeDeleted = {
                    reloadNonce++
                    route = TheatreRoute.Make
                },
                onBack = onClose,
            )
        }
    }
}

private data class Quad<A, B, C, D>(val first: A, val second: B, val third: C, val fourth: D)

// ── 05 Theatre Studio Screen ────────────────────────────────────────────────────

@Composable
private fun TheatreStudioContent(
    core: YuyueCore,
    bookId: String,
    bookTitle: String,
    currentSection: UInt,
    language: String,
    player: Player?,
    surface: TheatreSurfaceTokens,
    coverBitmap: ImageBitmap?,
    pickedSections: Set<UInt>,
    selectedEngine: TheatreEngine,
    bgmOn: Boolean,
    rangeSummary: RangeSummary,
    castConfig: CastConfig,
    characters: List<CastCharacter>,
    auditionList: List<AuditionActor>,
    onToggleSurface: () -> Unit,
    onToggleBgm: (Boolean) -> Unit,
    onOpenChapters: () -> Unit,
    onOpenEngines: () -> Unit,
    onOpenCast: () -> Unit,
    onStartGenerate: () -> Unit,
    onClose: () -> Unit,
) {
    val scope = rememberCoroutineScope()
    var auditionOpen by remember { mutableStateOf(false) }
    var auditionCharId by remember { mutableStateOf<String?>(null) }
    var auditionQuote by remember { mutableStateOf("") }
    var previewJob by remember { mutableStateOf<Job?>(null) }
    val castBusy = CastScriptWorker.states[bookId] is CastScriptWorker.State.Running
    val engOpt = TheatreEngineOption.option(selectedEngine)

    fun stopAudition() {
        previewJob?.cancel()
        previewJob = null
        SystemVoice.Engine.stopPreview()
        auditionCharId = null
    }

    Column(
        Modifier
            .fillMaxSize()
            .background(surface.backgroundBrush)
            .fullScreenDialogTopPadding()
            .navigationBarsPadding(),
    ) {
        // Top bar: Back + Surface Mode Toggle
        Row(
            Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 10.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            Box(
                Modifier
                    .size(34.dp)
                    .clip(CircleShape)
                    .background(surface.roundFill)
                    .border(0.5.dp, surface.roundStroke, CircleShape)
                    .pressable(scale = 0.92f, label = t("返回"), onClick = onClose),
                contentAlignment = Alignment.Center,
            ) {
                Icon(Icons.chevronLeft, t("返回"), tint = surface.secFg, modifier = Modifier.size(16.dp))
            }
            Spacer(Modifier.weight(1f))
            Box(
                Modifier
                    .size(34.dp)
                    .clip(CircleShape)
                    .background(surface.roundFill)
                    .border(0.5.dp, surface.roundStroke, CircleShape)
                    .pressable(scale = 0.92f, label = t("切换封面氛围与素白浅雾背景"), onClick = onToggleSurface),
                contentAlignment = Alignment.Center,
            ) {
                Icon(Icons.sparkles, null, tint = surface.secFg, modifier = Modifier.size(15.dp))
            }
        }

        Column(
            Modifier
                .weight(1f)
                .verticalScroll(rememberScrollState())
                .padding(horizontal = 18.dp)
                .padding(bottom = 32.dp),
            verticalArrangement = Arrangement.spacedBy(12.dp),
        ) {
            // Centered Cover + Title + Meta + Audition Pill
            Column(Modifier.fillMaxWidth().padding(bottom = 4.dp), horizontalAlignment = Alignment.CenterHorizontally) {
                TheatreBookCoverCard(bookTitle = bookTitle, coverBitmap = coverBitmap, surface = surface)
                Text(
                    if (pickedSections.isEmpty()) t("同步声剧 · 待选章节") else t("同步声剧 · %lld 章", pickedSections.size.toLong()),
                    fontSize = 11.5.sp,
                    letterSpacing = 1.sp,
                    color = surface.fg3,
                    modifier = Modifier.padding(top = 14.dp),
                )
                Text(
                    rangeSummary.heroTitle,
                    fontFamily = YY.serif,
                    fontSize = 21.sp,
                    fontWeight = FontWeight.Bold,
                    color = surface.fg1,
                    textAlign = TextAlign.Center,
                    maxLines = 2,
                    overflow = TextOverflow.Ellipsis,
                    modifier = Modifier.padding(top = 3.dp),
                )
                Text(
                    rangeSummary.metaLine,
                    fontSize = 12.sp,
                    color = surface.fg2,
                    style = YY.tnum,
                    textAlign = TextAlign.Center,
                    modifier = Modifier.padding(top = 4.dp),
                )
                Row(
                    Modifier
                        .padding(top = 12.dp)
                        .height(32.dp)
                        .clip(CircleShape)
                        .background(surface.secFill)
                        .pressable(scale = 0.96f, label = t("试听台词")) {
                            auditionOpen = !auditionOpen
                            if (!auditionOpen) stopAudition()
                        }
                        .padding(start = 6.dp, end = 12.dp),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                ) {
                    if (castBusy && auditionList.size <= 1) {
                        CircularProgressIndicator(Modifier.size(13.dp), strokeWidth = 1.6.dp, color = surface.fg2)
                    } else {
                        Row(horizontalArrangement = Arrangement.spacedBy((-5).dp)) {
                            auditionList.take(5).forEach { actor ->
                                StudioMiniAvatar(actor.glyph, actor.hex, surface, sizeDp = 22)
                            }
                        }
                    }
                    Text(
                        if (castBusy) {
                            t("正在识别角色（已发现 %lld 位）…", auditionList.size.toLong())
                        } else {
                            t("共 %lld 位角色 · %@", auditionList.size.toLong(), if (auditionOpen) t("收起试听") else t("试听台词"))
                        },
                        fontSize = 12.sp,
                        color = surface.fg2,
                        maxLines = 1,
                    )
                    Icon(if (auditionOpen) Icons.chevronUp else Icons.chevronDown, null, tint = surface.fg3, modifier = Modifier.size(11.dp))
                }
            }

            AnimatedVisibility(
                visible = auditionOpen,
                enter = fadeIn(YYMotion.popover()),
                exit = fadeOut(YYMotion.exit()),
            ) {
                TheatreAuditionDrawer(
                    auditionList = auditionList,
                    auditionCharId = auditionCharId,
                    auditionQuote = auditionQuote,
                    surface = surface,
                    onStop = { stopAudition() },
                    onPickActor = { actor ->
                        if (auditionCharId == actor.id) {
                            stopAudition()
                        } else {
                            stopAudition()
                            auditionCharId = actor.id
                            previewJob = scope.launch {
                                val (voice, quote) = withContext(Dispatchers.IO) {
                                    val v = CastVoiceHelper.resolvedVoice(actor.id, bookId, language, castConfig, characters, player)
                                    val q = CastVoiceHelper.sampleQuotes(core, bookId, currentSection, actor.id).firstOrNull()?.text
                                        ?: t("你好，这一段由我来读。")
                                    v to q
                                }
                                auditionQuote = quote
                                if (voice == null) {
                                    if (auditionCharId == actor.id) auditionCharId = null
                                    return@launch
                                }
                                try {
                                    if (voice is SystemVoice) {
                                        val ok = voice.preview(quote, language) {
                                            scope.launch { if (auditionCharId == actor.id) auditionCharId = null }
                                        }
                                        if (!ok && auditionCharId == actor.id) auditionCharId = null
                                    } else {
                                        val speech = withContext(Dispatchers.IO) { voice.render(quote, language) }
                                        if (speech != null) {
                                            val ok = SystemVoice.Engine.preview(speech) {
                                                scope.launch { if (auditionCharId == actor.id) auditionCharId = null }
                                            }
                                            if (!ok && auditionCharId == actor.id) auditionCharId = null
                                        } else if (auditionCharId == actor.id) {
                                            auditionCharId = null
                                        }
                                    }
                                } catch (_: Throwable) {
                                    if (auditionCharId == actor.id) auditionCharId = null
                                }
                            }
                        }
                    },
                )
            }

            // Frosted Glass制作 Card with exact 1 : 1.28 Twin Pills
            Column(
                Modifier
                    .fillMaxWidth()
                    .clip(RoundedCornerShape(20.dp))
                    .background(surface.cardFill)
                    .border(0.5.dp, surface.cardStroke, RoundedCornerShape(20.dp))
                    .padding(15.dp),
                verticalArrangement = Arrangement.spacedBy(14.dp),
            ) {
                Row(
                    Modifier.fillMaxWidth(),
                    verticalAlignment = Alignment.Top,
                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                ) {
                    Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
                        Text(t("声剧制作"), fontSize = 14.5.sp, fontWeight = FontWeight.SemiBold, color = surface.fg1)
                        Text(
                            if (pickedSections.isEmpty()) t("选择章节后即可开始后台生成")
                            else t("%@ · 后台生成期间可照常阅读", rangeSummary.shortTitle),
                            fontSize = 12.sp,
                            color = surface.fg2,
                            maxLines = 1,
                            overflow = TextOverflow.Ellipsis,
                        )
                    }
                    Row(
                        Modifier
                            .height(27.dp)
                            .clip(CircleShape)
                            .background(surface.secFill)
                            .pressable(scale = 0.95f, label = t("选择章节"), onClick = onOpenChapters)
                            .padding(horizontal = 10.dp),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(3.dp),
                    ) {
                        Text(
                            if (pickedSections.size <= 1) t("选多章") else t("改章节"),
                            fontSize = 11.5.sp,
                            fontWeight = FontWeight.Medium,
                            color = surface.fg1,
                        )
                        Icon(Icons.chevronRight, null, tint = surface.fg1, modifier = Modifier.size(11.dp))
                    }
                }

                // 1 : 1.28 Twin Pills: Frosted Secondary [演员表] + Pure-White Lifted Primary [🎧 开始生成]
                Row(
                    Modifier.fillMaxWidth().height(44.dp),
                    horizontalArrangement = Arrangement.spacedBy(10.dp),
                ) {
                    Row(
                        Modifier
                            .weight(1f)
                            .fillMaxHeight()
                            .clip(CircleShape)
                            .background(surface.secFill)
                            .pressable(scale = 0.968f, label = t("演员表"), onClick = onOpenCast),
                        horizontalArrangement = Arrangement.spacedBy(5.dp, Alignment.CenterHorizontally),
                        verticalAlignment = Alignment.CenterVertically,
                    ) {
                        Icon(Icons.personTwo, null, tint = surface.secFg, modifier = Modifier.size(15.dp))
                        Text(t("演员表"), fontSize = 14.sp, fontWeight = FontWeight.Medium, color = surface.secFg, maxLines = 1)
                    }
                    val canStart = pickedSections.isNotEmpty()
                    Row(
                        Modifier
                            .weight(1.28f)
                            .fillMaxHeight()
                            .alpha(if (canStart) 1f else 0.38f)
                            .shadow(if (surface.isAmbient) 10.dp else 6.dp, CircleShape, ambientColor = Color.Black.copy(alpha = 0.16f), spotColor = Color.Black.copy(alpha = 0.22f))
                            .clip(CircleShape)
                            .background(surface.priFill)
                            .pressable(scale = 0.968f, enabled = canStart, label = rangeSummary.primaryButtonTitle, onClick = onStartGenerate),
                        horizontalArrangement = Arrangement.spacedBy(6.dp, Alignment.CenterHorizontally),
                        verticalAlignment = Alignment.CenterVertically,
                    ) {
                        Icon(Icons.headphones, null, tint = surface.priFg, modifier = Modifier.size(15.dp))
                        Text(rangeSummary.primaryButtonTitle, fontSize = 14.5.sp, fontWeight = FontWeight.SemiBold, color = surface.priFg, maxLines = 1)
                    }
                }
            }

            // Frosted Grouped Settings Card
            Column(
                Modifier
                    .fillMaxWidth()
                    .clip(RoundedCornerShape(20.dp))
                    .background(surface.cardFill)
                    .border(0.5.dp, surface.cardStroke, RoundedCornerShape(20.dp))
                    .padding(3.dp),
            ) {
                StudioSettingsRow(t("章节范围"), rangeSummary.rowValue, surface, onOpenChapters)
                Box(Modifier.fillMaxWidth().padding(horizontal = 12.dp).height(0.5.dp).background(surface.rowDiv))
                StudioSettingsRow(t("语音服务"), engOpt.name, surface, onOpenEngines)
                if (engOpt.supportsBgm) {
                    Box(Modifier.fillMaxWidth().padding(horizontal = 12.dp).height(0.5.dp).background(surface.rowDiv))
                    Row(
                        Modifier.fillMaxWidth().padding(horizontal = 12.dp, vertical = 11.dp),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(10.dp),
                    ) {
                        Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(1.5.dp)) {
                            Text(t("背景配乐"), fontSize = 13.5.sp, fontWeight = FontWeight.Medium, color = surface.fg1)
                            Text(t("仅在情绪转折处克制加入"), fontSize = 11.5.sp, color = surface.fg3)
                        }
                        TheatreNeutralSwitch(
                            checked = bgmOn,
                            onCheckedChange = onToggleBgm,
                            offColor = surface.switchOff,
                            onColor = surface.switchOn,
                            luminousRim = surface.isAmbient || surface.isDark,
                        )
                    }
                }
            }
        }
    }
}

@Composable
private fun TheatreBookCoverCard(bookTitle: String, coverBitmap: ImageBitmap?, surface: TheatreSurfaceTokens) {
    val shape = RoundedCornerShape(9.dp)
    Box(
        Modifier
            .size(width = 96.dp, height = 130.dp)
            .shadow(14.dp, shape, ambientColor = Color.Black.copy(alpha = 0.20f), spotColor = Color.Black.copy(alpha = 0.28f))
            .clip(shape)
            .border(0.5.dp, Color.White.copy(alpha = if (surface.isAmbient) 0.18f else 0.35f), shape),
    ) {
        if (coverBitmap != null) {
            Image(coverBitmap, null, contentScale = ContentScale.Crop, modifier = Modifier.fillMaxSize())
        } else {
            Box(Modifier.fillMaxSize().background(Color.White)) {
                Box(Modifier.fillMaxHeight().width(7.dp).background(Color(0xFF737880).copy(alpha = 0.45f)))
                Column(
                    Modifier.fillMaxSize().padding(start = 12.dp, end = 8.dp, top = 12.dp, bottom = 10.dp),
                    horizontalAlignment = Alignment.CenterHorizontally,
                ) {
                    Text(
                        bookTitle,
                        fontFamily = YY.serif,
                        fontSize = 14.sp,
                        fontWeight = FontWeight.Bold,
                        color = Color(0xFF202226),
                        textAlign = TextAlign.Center,
                        maxLines = 3,
                        overflow = TextOverflow.Ellipsis,
                    )
                    Spacer(Modifier.weight(1f))
                    Text(t("声剧"), fontSize = 10.sp, color = Color(0xFF82858C))
                }
            }
        }
    }
}

@Composable
private fun StudioSettingsRow(title: String, value: String, surface: TheatreSurfaceTokens, onClick: () -> Unit) {
    Row(
        Modifier
            .fillMaxWidth()
            .heightIn(min = 46.dp)
            .clip(RoundedCornerShape(14.dp))
            .clickable(onClick = onClick)
            .padding(horizontal = 12.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(8.dp),
    ) {
        Text(title, fontSize = 13.5.sp, fontWeight = FontWeight.Medium, color = surface.fg1)
        Spacer(Modifier.weight(1f))
        Text(value, fontSize = 12.5.sp, color = surface.fg2, maxLines = 1, overflow = TextOverflow.Ellipsis)
        Icon(Icons.chevronRight, null, tint = surface.fg3, modifier = Modifier.size(12.dp))
    }
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun TheatreAuditionDrawer(
    auditionList: List<AuditionActor>,
    auditionCharId: String?,
    auditionQuote: String,
    surface: TheatreSurfaceTokens,
    onStop: () -> Unit,
    onPickActor: (AuditionActor) -> Unit,
) {
    Column(
        Modifier
            .fillMaxWidth()
            .clip(RoundedCornerShape(18.dp))
            .background(surface.cardFill)
            .border(0.5.dp, surface.cardStroke, RoundedCornerShape(18.dp))
            .padding(12.dp),
        verticalArrangement = Arrangement.spacedBy(9.dp),
    ) {
        Row(
            Modifier.fillMaxWidth(),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(8.dp),
        ) {
            val active = auditionList.firstOrNull { it.id == auditionCharId }
            if (active != null) {
                SpeakingBars(paused = false, color = surface.fg1, size = 12.dp)
                Text(
                    "${active.name}：$auditionQuote",
                    fontFamily = YY.serif,
                    fontSize = 12.5.sp,
                    color = surface.fg1,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                    modifier = Modifier.weight(1f),
                )
                Box(
                    Modifier
                        .height(22.dp)
                        .clip(CircleShape)
                        .background(surface.priFill)
                        .clickable(onClick = onStop)
                        .padding(horizontal = 9.dp),
                    contentAlignment = Alignment.Center,
                ) {
                    Text(t("停止"), fontSize = 11.5.sp, fontWeight = FontWeight.SemiBold, color = surface.priFg)
                }
            } else {
                Text(t("点击任意角色试听一句真台词"), fontSize = 12.sp, color = surface.fg2)
            }
        }
        FlowRow(
            horizontalArrangement = Arrangement.spacedBy(6.dp),
            verticalArrangement = Arrangement.spacedBy(6.dp),
            modifier = Modifier.fillMaxWidth(),
        ) {
            auditionList.forEach { actor ->
                val playing = auditionCharId == actor.id
                Row(
                    Modifier
                        .height(30.dp)
                        .clip(CircleShape)
                        .background(if (playing) surface.priFill else surface.secFill)
                        .pressable(scale = 0.95f, label = actor.name) { onPickActor(actor) }
                        .padding(start = 4.dp, end = 10.dp),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(5.dp),
                ) {
                    StudioMiniAvatar(actor.glyph, actor.hex, surface, sizeDp = 22, onWhitePill = playing)
                    Text(
                        actor.name,
                        fontSize = 12.sp,
                        fontWeight = if (playing) FontWeight.SemiBold else FontWeight.Normal,
                        color = if (playing) surface.priFg else surface.fg1,
                        maxLines = 1,
                    )
                }
            }
        }
    }
}

@Composable
private fun StudioMiniAvatar(
    glyph: String,
    hex: String,
    surface: TheatreSurfaceTokens,
    sizeDp: Int = 22,
    onWhitePill: Boolean = false,
) {
    val base = castHexColor(hex)
    val bg = when {
        onWhitePill -> base.copy(alpha = 0.20f)
        surface.isAmbient -> Color(0xFF1A1E1A).copy(alpha = 0.78f)
        else -> base.copy(alpha = 0.18f)
    }
    Box(
        Modifier
            .size(sizeDp.dp)
            .clip(CircleShape)
            .background(bg)
            .then(if (surface.isAmbient && !onWhitePill) Modifier.background(base.copy(alpha = 0.42f)) else Modifier)
            .border(1.1.dp, Color.White.copy(alpha = if (surface.isAmbient) 0.22f else 0.48f), CircleShape),
        contentAlignment = Alignment.Center,
    ) {
        Text(
            glyph.take(1),
            fontFamily = YY.serif,
            fontSize = (sizeDp * 0.45f).sp,
            fontWeight = FontWeight.SemiBold,
            color = if (onWhitePill) base else if (surface.isAmbient) Color.White.copy(alpha = 0.94f) else base,
            maxLines = 1,
        )
    }
}

@Composable
private fun TheatreNeutralSwitch(
    checked: Boolean,
    onCheckedChange: (Boolean) -> Unit,
    offColor: Color,
    onColor: Color,
    luminousRim: Boolean,
) {
    Box(
        Modifier
            .size(width = 42.dp, height = 25.dp)
            .clip(CircleShape)
            .background(if (checked) onColor else offColor)
            .then(if (checked && luminousRim) Modifier.border(0.5.dp, Color.White.copy(alpha = 0.24f), CircleShape) else Modifier)
            .clickable { onCheckedChange(!checked) }
            .padding(2.dp),
        contentAlignment = if (checked) Alignment.CenterEnd else Alignment.CenterStart,
    ) {
        Box(Modifier.size(21.dp).shadow(2.dp, CircleShape).clip(CircleShape).background(Color.White))
    }
}

// ── 05b Chapter Picker Screen (5-Col Grid / List + Range / Multi + 20-Ch Tabs) ──

private enum class ChapterViewKind { Grid, List }
private enum class ChapterPickMode { Range, Multi }

@Composable
private fun TheatreChapterPickerScreen(
    sections: List<SectionSummary>,
    tocTitles: Map<UInt, String>,
    currentSection: UInt,
    readySections: Set<UInt>,
    draftSections: Set<UInt>,
    summaryMeta: String,
    onDraftChange: (Set<UInt>) -> Unit,
    onCancel: () -> Unit,
    onDone: () -> Unit,
) {
    val pageSize = 20
    val totalPages = ((sections.size + pageSize - 1) / pageSize).coerceAtLeast(1)
    var query by remember { mutableStateOf("") }
    var viewKind by remember { mutableStateOf(ChapterViewKind.Grid) }
    var pickMode by remember { mutableStateOf(ChapterPickMode.Range) }
    var skipDone by remember { mutableStateOf(true) }
    var pageIndex by remember(currentSection) { mutableIntStateOf(currentSection.toInt() / pageSize) }
    var rangeAnchor by remember { mutableStateOf<UInt?>(null) }
    var focusSection by remember(currentSection) { mutableStateOf(currentSection) }

    fun resolvedTitle(sec: UInt): String {
        sections.getOrNull(sec.toInt())?.title?.trim()?.takeIf { it.isNotEmpty() }?.let { return it }
        tocTitles[sec]?.takeIf { it.isNotEmpty() }?.let { return it }
        return t("第 %lld 章", (sec.toInt() + 1).toLong())
    }

    fun applyRange(a: UInt, b: UInt) {
        val lo = minOf(a, b)
        val hi = maxOf(a, b)
        val next = LinkedHashSet<UInt>()
        for (id in lo.toInt()..hi.toInt()) {
            val u = id.toUInt()
            if (skipDone && u in readySections) continue
            next.add(u)
        }
        if (next.isEmpty()) next.add(b)
        onDraftChange(next)
    }

    fun handleTap(id: UInt) {
        focusSection = id
        if (pickMode == ChapterPickMode.Range) {
            val anchor = rangeAnchor
            if (anchor != null) {
                if (anchor == id) {
                    rangeAnchor = null
                } else {
                    applyRange(anchor, id)
                    rangeAnchor = null
                }
            } else {
                rangeAnchor = id
                onDraftChange(setOf(id))
            }
        } else {
            onDraftChange(if (id in draftSections) draftSections - id else draftSections + id)
        }
    }

    val effectiveView = if (query.trim().isEmpty()) viewKind else ChapterViewKind.List
    val visibleIndices = remember(sections.size, query, pageIndex) {
        val q = query.trim()
        if (q.isNotEmpty()) {
            sections.indices.filter { idx ->
                val numStr = "${idx + 1}"
                numStr == q || resolvedTitle(idx.toUInt()).contains(q, ignoreCase = true)
            }
        } else {
            val start = (pageIndex * pageSize).coerceAtMost(sections.size)
            val end = (start + pageSize).coerceAtMost(sections.size)
            (start until end).toList()
        }
    }

    val hintLine = when {
        pickMode == ChapterPickMode.Range && rangeAnchor != null ->
            t("已定起点第 %lld 章，再点终点即可连选", (rangeAnchor!!.toInt() + 1).toLong())
        focusSection.toInt() in sections.indices -> {
            val mins = theatreEstimatedMinutes(sections[focusSection.toInt()])
            t("%@（%lld 分）", resolvedTitle(focusSection), mins.toLong())
        }
        else -> t("点起止连选或逐章勾选")
    }

    Column(
        Modifier
            .fillMaxSize()
            .background(YY.c.bg)
            .fullScreenDialogTopPadding()
            .navigationBarsPadding(),
    ) {
        // Symmetrical Top Bar: 取消 | 选择章节 + 摘要 | 完成
        Row(
            Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 12.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(8.dp),
        ) {
            Text(
                t("取消"),
                fontSize = 14.sp,
                fontWeight = FontWeight.Medium,
                color = YY.c.t2,
                modifier = Modifier.width(56.dp).clickable(onClick = onCancel).padding(vertical = 4.dp),
            )
            Column(Modifier.weight(1f), horizontalAlignment = Alignment.CenterHorizontally) {
                Text(t("选择章节"), fontSize = 15.sp, fontWeight = FontWeight.SemiBold, color = YY.c.t1)
                Text(
                    if (draftSections.isEmpty()) t("请至少选 1 章") else summaryMeta,
                    fontSize = 11.sp,
                    color = YY.c.t3,
                    style = YY.tnum,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                )
            }
            val enabled = draftSections.isNotEmpty()
            Box(
                Modifier
                    .width(56.dp)
                    .height(32.dp)
                    .alpha(if (enabled) 1f else 0.35f)
                    .shadow(2.dp, CircleShape, ambientColor = Color.Black.copy(alpha = 0.08f))
                    .clip(CircleShape)
                    .background(if (YY.dark) Color.White.copy(alpha = 0.92f) else YY.c.card)
                    .border(0.5.dp, YY.c.line, CircleShape)
                    .pressable(scale = 0.94f, enabled = enabled, label = t("完成"), onClick = onDone),
                contentAlignment = Alignment.Center,
            ) {
                Text(
                    t("完成"),
                    fontSize = 13.sp,
                    fontWeight = FontWeight.SemiBold,
                    color = if (YY.dark) Color(0xFF18191B) else YY.c.t1,
                )
            }
        }

        Column(
            Modifier
                .weight(1f)
                .verticalScroll(rememberScrollState())
                .padding(horizontal = 16.dp)
                .padding(bottom = 32.dp),
            verticalArrangement = Arrangement.spacedBy(9.dp),
        ) {
            // Search + Grid/List Toggle
            Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                Row(
                    Modifier
                        .weight(1f)
                        .height(36.dp)
                        .clip(RoundedCornerShape(10.dp))
                        .background(YY.c.card)
                        .border(0.5.dp, YY.c.line, RoundedCornerShape(10.dp))
                        .padding(horizontal = 10.dp),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(6.dp),
                ) {
                    Icon(Icons.search, null, tint = YY.c.t3, modifier = Modifier.size(14.dp))
                    BasicTextField(
                        value = query,
                        onValueChange = { query = it },
                        singleLine = true,
                        cursorBrush = SolidColor(YY.c.t1),
                        textStyle = YY.font(11.5f).copy(color = YY.c.t1),
                        decorationBox = { inner ->
                            if (query.isEmpty()) Text(t("搜章节名或数字"), fontSize = 12.5.sp, color = YY.c.t3)
                            inner()
                        },
                        modifier = Modifier.weight(1f),
                    )
                    if (query.isNotEmpty()) {
                        Icon(
                            Icons.xmarkCircleFill,
                            t("清空"),
                            tint = YY.c.t3,
                            modifier = Modifier.size(15.dp).clickable { query = "" },
                        )
                    }
                }
                Row(
                    Modifier
                        .clip(RoundedCornerShape(9.dp))
                        .background(YY.c.card)
                        .border(0.5.dp, YY.c.line, RoundedCornerShape(9.dp))
                        .padding(2.dp),
                    horizontalArrangement = Arrangement.spacedBy(2.dp),
                ) {
                    ChapterViewToggleBtn(Icons.grid, effectiveView == ChapterViewKind.Grid) {
                        query = ""
                        viewKind = ChapterViewKind.Grid
                    }
                    ChapterViewToggleBtn(Icons.list, effectiveView == ChapterViewKind.List) {
                        viewKind = ChapterViewKind.List
                    }
                }
            }

            // Pick Mode + Skip Done
            Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                YYSegments(
                    items = listOf(
                        ChapterPickMode.Range to t("连选区间"),
                        ChapterPickMode.Multi to t("逐章多选"),
                    ),
                    selection = pickMode,
                    onSelect = { pickMode = it; rangeAnchor = null },
                    small = true,
                    modifier = Modifier.width(172.dp),
                )
                Spacer(Modifier.weight(1f))
                Row(
                    Modifier
                        .clip(RoundedCornerShape(8.dp))
                        .clickable { skipDone = !skipDone }
                        .padding(horizontal = 6.dp, vertical = 4.dp),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(5.dp),
                ) {
                    Icon(
                        if (skipDone) Icons.checkCircleFill else Icons.circle,
                        null,
                        tint = if (skipDone) YY.c.t1 else YY.c.t3,
                        modifier = Modifier.size(15.dp),
                    )
                    Text(
                        t("跳过已生成"),
                        fontSize = 11.5.sp,
                        fontWeight = if (skipDone) FontWeight.Medium else FontWeight.Normal,
                        color = if (skipDone) YY.c.t1 else YY.c.t2,
                    )
                }
            }

            // Hint + 仅本章 / 清空
            Row(
                Modifier
                    .fillMaxWidth()
                    .heightIn(min = 36.dp)
                    .clip(RoundedCornerShape(10.dp))
                    .background(YY.c.card)
                    .border(0.5.dp, YY.c.line, RoundedCornerShape(10.dp))
                    .padding(horizontal = 10.dp),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(8.dp),
            ) {
                Text(hintLine, fontSize = 12.sp, color = YY.c.t2, maxLines = 1, overflow = TextOverflow.Ellipsis, modifier = Modifier.weight(1f))
                Text(
                    t("仅本章"),
                    fontSize = 11.5.sp,
                    fontWeight = FontWeight.Medium,
                    color = YY.c.t1,
                    modifier = Modifier.clickable {
                        onDraftChange(setOf(currentSection))
                        rangeAnchor = null
                        pageIndex = currentSection.toInt() / pageSize
                        focusSection = currentSection
                    }.padding(vertical = 4.dp),
                )
                if (draftSections.isNotEmpty()) {
                    Text(
                        t("清空"),
                        fontSize = 11.5.sp,
                        color = YY.c.t3,
                        modifier = Modifier.clickable {
                            onDraftChange(emptySet())
                            rangeAnchor = null
                        }.padding(vertical = 4.dp),
                    )
                }
            }

            // 20-chapter range pills
            if (query.trim().isEmpty() && totalPages > 1) {
                Row(
                    Modifier.fillMaxWidth().horizontalScroll(rememberScrollState()).padding(vertical = 2.dp),
                    horizontalArrangement = Arrangement.spacedBy(5.dp),
                ) {
                    for (p in 0 until totalPages) {
                        val lo = (p * pageSize).toUInt()
                        val hi = minOf(sections.size, (p + 1) * pageSize).toUInt()
                        val hasSel = draftSections.any { it >= lo && it < hi }
                        val active = p == pageIndex
                        Row(
                            Modifier
                                .height(27.dp)
                                .clip(RoundedCornerShape(8.dp))
                                .background(if (active) YY.c.card else YY.c.inset)
                                .border(0.5.dp, if (active) YY.c.t1.copy(alpha = 0.25f) else YY.c.line, RoundedCornerShape(8.dp))
                                .clickable { pageIndex = p }
                                .padding(horizontal = 9.dp),
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(4.dp),
                        ) {
                            Text(
                                "${lo.toInt() + 1}–${hi.toInt()}",
                                fontSize = 11.5.sp,
                                fontWeight = if (active) FontWeight.SemiBold else FontWeight.Normal,
                                color = if (active) YY.c.t1 else YY.c.t2,
                                style = YY.tnum,
                            )
                            if (hasSel) {
                                Box(Modifier.size(4.5.dp).clip(CircleShape).background(YY.c.t1.copy(alpha = 0.65f)))
                            }
                        }
                    }
                }
            }

            if (effectiveView == ChapterViewKind.Grid) {
                ChapterPickerGrid(
                    visibleIndices = visibleIndices,
                    sections = sections,
                    currentSection = currentSection,
                    readySections = readySections,
                    selected = draftSections,
                    isRangeMode = pickMode == ChapterPickMode.Range,
                    onTap = ::handleTap,
                )
                ChapterPickerLegend(pickMode == ChapterPickMode.Range)
            } else {
                ChapterPickerList(
                    visibleIndices = visibleIndices,
                    sections = sections,
                    query = query,
                    currentSection = currentSection,
                    readySections = readySections,
                    selected = draftSections,
                    titleFor = ::resolvedTitle,
                    onTap = ::handleTap,
                )
            }

            val regenCount = draftSections.count { it in readySections }
            if (regenCount > 0) {
                Text(
                    t("已选含 %lld 章已生成，确认后将重新制作。", regenCount.toLong()),
                    fontSize = 11.5.sp,
                    color = YY.c.warn,
                    modifier = Modifier.padding(top = 2.dp),
                )
            }
        }
    }
}

@Composable
private fun ChapterViewToggleBtn(icon: ImageVector, active: Boolean, onClick: () -> Unit) {
    Box(
        Modifier
            .size(width = 32.dp, height = 30.dp)
            .clip(RoundedCornerShape(7.dp))
            .background(if (active) YY.c.inset else Color.Transparent)
            .clickable(onClick = onClick),
        contentAlignment = Alignment.Center,
    ) {
        Icon(icon, null, tint = if (active) YY.c.t1 else YY.c.t3, modifier = Modifier.size(15.dp))
    }
}

@Composable
private fun ChapterPickerGrid(
    visibleIndices: List<Int>,
    sections: List<SectionSummary>,
    currentSection: UInt,
    readySections: Set<UInt>,
    selected: Set<UInt>,
    isRangeMode: Boolean,
    onTap: (UInt) -> Unit,
) {
    val sortedSel = remember(selected) { selected.sorted() }
    val lo = sortedSel.firstOrNull()
    val hi = sortedSel.lastOrNull()
    val rows = remember(visibleIndices) { visibleIndices.chunked(5) }
    val accent = YY.tint.accent

    Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
        rows.forEach { row ->
            Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                row.forEach { idx ->
                    val secId = idx.toUInt()
                    val on = secId in selected
                    val done = secId in readySections
                    val isCur = secId == currentSection
                    val isEdge = isRangeMode && on && (secId == lo || secId == hi)
                    val estMin = theatreEstimatedMinutes(sections[idx])
                    val bg = when {
                        isEdge -> YY.c.t1.copy(alpha = 0.11f)
                        on -> YY.c.t1.copy(alpha = 0.065f)
                        done -> YY.c.ok.copy(alpha = 0.08f)
                        else -> YY.c.card
                    }
                    val borderColor = when {
                        isEdge -> YY.c.t1.copy(alpha = 0.68f)
                        on -> YY.c.t1.copy(alpha = 0.32f)
                        isCur -> YY.c.t1.copy(alpha = 0.24f)
                        else -> YY.c.line
                    }
                    val borderWidth = if (isEdge) 1.3.dp else if (on || isCur) 1.dp else 0.5.dp
                    Box(
                        Modifier
                            .weight(1f)
                            .height(50.dp)
                            .clip(RoundedCornerShape(10.dp))
                            .background(bg)
                            .border(borderWidth, borderColor, RoundedCornerShape(10.dp))
                            .clickable { onTap(secId) },
                    ) {
                        Column(
                            Modifier.fillMaxSize(),
                            horizontalAlignment = Alignment.CenterHorizontally,
                            verticalArrangement = Arrangement.spacedBy(2.dp, Alignment.CenterVertically),
                        ) {
                            Text(
                                "${idx + 1}",
                                fontSize = 14.sp,
                                fontWeight = if (on) FontWeight.SemiBold else FontWeight.Medium,
                                color = YY.c.t1,
                                style = YY.tnum,
                            )
                            Text(
                                when {
                                    done -> t("已生成")
                                    isCur -> t("当前")
                                    else -> t("%lld分", estMin.toLong())
                                },
                                fontSize = 9.5.sp,
                                color = when {
                                    done -> YY.c.ok
                                    on -> YY.c.t2
                                    else -> YY.c.t3
                                },
                            )
                        }
                        if (isCur) {
                            Box(
                                Modifier
                                    .align(Alignment.TopEnd)
                                    .padding(5.dp)
                                    .size(4.5.dp)
                                    .clip(CircleShape)
                                    .background(accent),
                            )
                        }
                    }
                }
                repeat(5 - row.size) { Spacer(Modifier.weight(1f)) }
            }
        }
    }
}

@Composable
private fun ChapterPickerLegend(isRangeMode: Boolean) {
    Row(
        Modifier.fillMaxWidth().padding(top = 2.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(12.dp),
    ) {
        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(4.dp)) {
            Box(Modifier.size(7.dp).clip(CircleShape).background(YY.tint.accent))
            Text(t("当前阅读"), fontSize = 11.sp, color = YY.c.t3)
        }
        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(4.dp)) {
            Box(Modifier.size(8.dp).clip(RoundedCornerShape(2.5.dp)).background(YY.c.ok.copy(alpha = 0.18f)).border(0.9.dp, YY.c.ok, RoundedCornerShape(2.5.dp)))
            Text(t("已生成"), fontSize = 11.sp, color = YY.c.t3)
        }
        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(4.dp)) {
            Box(Modifier.size(8.dp).clip(RoundedCornerShape(2.5.dp)).background(YY.c.t1.copy(alpha = 0.14f)).border(0.9.dp, YY.c.t1.copy(alpha = 0.55f), RoundedCornerShape(2.5.dp)))
            Text(t("已选"), fontSize = 11.sp, color = YY.c.t3)
        }
        Spacer(Modifier.weight(1f))
        Text(if (isRangeMode) t("点起止连选") else t("逐章点选"), fontSize = 11.sp, color = YY.c.t3)
    }
}

@Composable
private fun ChapterPickerList(
    visibleIndices: List<Int>,
    sections: List<SectionSummary>,
    query: String,
    currentSection: UInt,
    readySections: Set<UInt>,
    selected: Set<UInt>,
    titleFor: (UInt) -> String,
    onTap: (UInt) -> Unit,
) {
    Column(
        Modifier
            .fillMaxWidth()
            .clip(RoundedCornerShape(14.dp))
            .background(YY.c.card)
            .border(0.5.dp, YY.c.line, RoundedCornerShape(14.dp)),
    ) {
        if (visibleIndices.isEmpty()) {
            Text(
                t("未找到包含「%@」的章节", query),
                fontSize = 12.5.sp,
                color = YY.c.t3,
                textAlign = TextAlign.Center,
                modifier = Modifier.fillMaxWidth().padding(vertical = 28.dp),
            )
        } else {
            visibleIndices.forEachIndexed { pos, idx ->
                if (pos > 0) {
                    HorizontalDivider(color = YY.c.line, thickness = 0.5.dp, modifier = Modifier.padding(horizontal = 14.dp))
                }
                val secId = idx.toUInt()
                val on = secId in selected
                val done = secId in readySections
                val isCur = secId == currentSection
                val estMin = theatreEstimatedMinutes(sections[idx])
                Row(
                    Modifier
                        .fillMaxWidth()
                        .background(if (on) YY.c.t1.copy(alpha = 0.04f) else Color.Transparent)
                        .clickable { onTap(secId) }
                        .padding(horizontal = 14.dp, vertical = 10.dp),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(10.dp),
                ) {
                    Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(3.dp)) {
                        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                            Text(
                                titleFor(secId),
                                fontSize = 13.5.sp,
                                fontWeight = if (on) FontWeight.SemiBold else FontWeight.Medium,
                                color = YY.c.t1,
                                maxLines = 1,
                                overflow = TextOverflow.Ellipsis,
                                modifier = Modifier.weight(1f, fill = false),
                            )
                            if (isCur) {
                                Row(
                                    Modifier
                                        .clip(RoundedCornerShape(4.dp))
                                        .background(YY.c.card)
                                        .border(0.5.dp, YY.c.line, RoundedCornerShape(4.dp))
                                        .padding(horizontal = 6.dp, vertical = 1.5.dp),
                                    verticalAlignment = Alignment.CenterVertically,
                                    horizontalArrangement = Arrangement.spacedBy(4.dp),
                                ) {
                                    Box(Modifier.size(4.5.dp).clip(CircleShape).background(YY.tint.accent))
                                    Text(t("当前阅读"), fontSize = 10.5.sp, fontWeight = FontWeight.Medium, color = YY.c.t2)
                                }
                            }
                            if (done) {
                                Text(
                                    t("已生成"),
                                    fontSize = 10.5.sp,
                                    color = YY.c.ok,
                                    modifier = Modifier
                                        .clip(RoundedCornerShape(4.dp))
                                        .background(YY.c.ok.copy(alpha = 0.10f))
                                        .padding(horizontal = 5.dp, vertical = 1.dp),
                                )
                            }
                        }
                        Text(t("第 %lld 章 · 约 %lld 分钟", (idx + 1).toLong(), estMin.toLong()), fontSize = 11.sp, color = YY.c.t3, style = YY.tnum)
                    }
                    Icon(
                        if (on) Icons.checkCircleFill else Icons.circle,
                        null,
                        tint = if (on) YY.c.t1 else YY.c.t3.copy(alpha = 0.45f),
                        modifier = Modifier.size(19.dp),
                    )
                }
            }
        }
    }
}

// ── Engine Picker Screen ────────────────────────────────────────────────────────

@Composable
private fun TheatreEnginePickerScreen(
    selectedEngine: TheatreEngine,
    onSelect: (TheatreEngine) -> Unit,
    onBack: () -> Unit,
) {
    var seedKeyDraft by remember { mutableStateOf(TheatreWorker.seedAudioKey.orEmpty()) }
    var refreshTick by remember { mutableIntStateOf(0) }
    val all = remember(refreshTick) { TheatreEngineOption.all }
    val avail = remember(all, refreshTick) { all.filter { TheatreWorker.isEngineConfigured(it.engine) } }
    val unavail = remember(all, refreshTick) { all.filter { !TheatreWorker.isEngineConfigured(it.engine) } }

    Column(
        Modifier
            .fillMaxSize()
            .background(YY.c.bg)
            .fullScreenDialogTopPadding()
            .navigationBarsPadding(),
    ) {
        Row(
            Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 12.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            Box(
                Modifier
                    .size(34.dp)
                    .clip(CircleShape)
                    .background(YY.c.card)
                    .pressable(scale = 0.92f, label = t("返回"), onClick = onBack),
                contentAlignment = Alignment.Center,
            ) {
                Icon(Icons.chevronLeft, t("返回"), tint = YY.c.t1, modifier = Modifier.size(16.dp))
            }
            Spacer(Modifier.weight(1f))
            Text(t("语音服务"), fontSize = 15.sp, fontWeight = FontWeight.SemiBold, color = YY.c.t1)
            Spacer(Modifier.weight(1f))
            Spacer(Modifier.size(34.dp))
        }

        Column(
            Modifier
                .weight(1f)
                .verticalScroll(rememberScrollState())
                .padding(horizontal = 16.dp)
                .padding(bottom = 32.dp),
            verticalArrangement = Arrangement.spacedBy(12.dp),
        ) {
            Text(t("当前可用"), fontSize = 12.sp, fontWeight = FontWeight.SemiBold, color = YY.c.t2)
            Column(Modifier.fillMaxWidth().clip(RoundedCornerShape(14.dp)).background(YY.c.inset)) {
                avail.forEachIndexed { idx, opt ->
                    if (idx > 0) HorizontalDivider(color = YY.c.line, thickness = 0.5.dp, modifier = Modifier.padding(start = 56.dp))
                    TheatreEngineRow(opt, available = true, selected = opt.engine == selectedEngine) { onSelect(opt.engine) }
                }
            }

            if (unavail.isNotEmpty()) {
                Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                    Text(t("更多可接入服务"), fontSize = 12.sp, fontWeight = FontWeight.SemiBold, color = YY.c.t2)
                    Spacer(Modifier.weight(1f))
                    Text(t("需在设置中填密钥"), fontSize = 11.sp, color = YY.c.t3)
                }
                Column(Modifier.fillMaxWidth().clip(RoundedCornerShape(14.dp)).background(YY.c.inset)) {
                    unavail.forEachIndexed { idx, opt ->
                        if (idx > 0) HorizontalDivider(color = YY.c.line, thickness = 0.5.dp, modifier = Modifier.padding(start = 56.dp))
                        TheatreEngineRow(opt, available = false, selected = false) {}
                    }
                }
            }

            // Optional direct Seed Audio 1.5 (fal.ai) key entry
            Column(
                Modifier
                    .fillMaxWidth()
                    .clip(RoundedCornerShape(14.dp))
                    .background(YY.c.card)
                    .border(0.5.dp, YY.c.line, RoundedCornerShape(14.dp))
                    .padding(12.dp),
                verticalArrangement = Arrangement.spacedBy(8.dp),
            ) {
                Text(t("Seed Audio 1.5（fal.ai）密钥"), fontSize = 12.5.sp, fontWeight = FontWeight.SemiBold, color = YY.c.t1)
                Row(
                    Modifier
                        .fillMaxWidth()
                        .clip(RoundedCornerShape(10.dp))
                        .background(YY.c.inset)
                        .padding(horizontal = 10.dp, vertical = 8.dp),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                ) {
                    BasicTextField(
                        value = seedKeyDraft,
                        onValueChange = { seedKeyDraft = it },
                        singleLine = true,
                        cursorBrush = SolidColor(YY.c.t1),
                        textStyle = YY.font(11.5f).copy(color = YY.c.t1),
                        decorationBox = { inner ->
                            if (seedKeyDraft.isEmpty()) Text(t("粘贴 fal.ai 密钥以启用含配乐的原生声剧"), fontSize = 12.sp, color = YY.c.t3)
                            inner()
                        },
                        modifier = Modifier.weight(1f),
                    )
                    Box(
                        Modifier
                            .height(26.dp)
                            .clip(CircleShape)
                            .background(YY.c.card)
                            .border(0.5.dp, YY.c.line, CircleShape)
                            .clickable {
                                TheatreWorker.setSeedAudioKey(seedKeyDraft)
                                refreshTick++
                            }
                            .padding(horizontal = 10.dp),
                        contentAlignment = Alignment.Center,
                    ) {
                        Text(t("保存"), fontSize = 11.5.sp, fontWeight = FontWeight.Medium, color = YY.c.t1)
                    }
                }
            }
        }
    }
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun TheatreEngineRow(
    opt: TheatreEngineOption,
    available: Boolean,
    selected: Boolean,
    onClick: () -> Unit,
) {
    Row(
        Modifier
            .fillMaxWidth()
            .clickable(enabled = available, onClick = onClick)
            .padding(horizontal = 12.dp, vertical = 10.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(11.dp),
    ) {
        Box(
            Modifier.size(34.dp).clip(RoundedCornerShape(9.dp)).background(YY.c.card),
            contentAlignment = Alignment.Center,
        ) {
            Icon(opt.icon, null, tint = if (available) YY.c.t1 else YY.c.t3, modifier = Modifier.size(16.dp))
        }
        Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(4.dp)) {
            Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                Text(
                    opt.name,
                    fontSize = 13.5.sp,
                    fontWeight = if (selected) FontWeight.SemiBold else FontWeight.Medium,
                    color = if (available) YY.c.t1 else YY.c.t2,
                    modifier = Modifier.weight(1f),
                )
                Text(opt.price, fontSize = 11.5.sp, color = YY.c.t2, style = YY.tnum)
            }
            FlowRow(horizontalArrangement = Arrangement.spacedBy(5.dp), verticalArrangement = Arrangement.spacedBy(4.dp)) {
                opt.tags.forEach { tg ->
                    Text(
                        tg,
                        fontSize = 10.5.sp,
                        color = YY.c.t2,
                        modifier = Modifier
                            .clip(RoundedCornerShape(5.dp))
                            .background(YY.c.card)
                            .padding(horizontal = 6.dp, vertical = 2.dp),
                    )
                }
            }
        }
        if (available && selected) {
            Icon(Icons.check, null, tint = YY.c.t1, modifier = Modifier.size(15.dp))
        }
    }
}

private fun measureCoverHueSat(bmp: Bitmap): Pair<Float, Float>? {
    val w = bmp.width
    val h = bmp.height
    if (w <= 0 || h <= 0) return null
    val stepX = (w / 16).coerceAtLeast(1)
    val stepY = (h / 16).coerceAtLeast(1)
    val hsv = FloatArray(3)
    var bestSat = 0f
    var bestHue = 0f
    var satSum = 0f
    var count = 0
    var y = 0
    while (y < h) {
        var x = 0
        while (x < w) {
            android.graphics.Color.colorToHSV(bmp.getPixel(x, y), hsv)
            if (hsv[2] in 0.15f..0.92f) {
                satSum += hsv[1]
                count++
                if (hsv[1] > bestSat) {
                    bestSat = hsv[1]
                    bestHue = hsv[0]
                }
            }
            x += stepX
        }
        y += stepY
    }
    if (count == 0) return null
    return bestHue to (satSum / count)
}
