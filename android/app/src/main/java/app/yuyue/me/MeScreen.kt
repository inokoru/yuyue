package app.yuyue.me

import androidx.activity.compose.BackHandler
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.gestures.awaitEachGesture
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.statusBars
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.windowInsetsPadding
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.Icon
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Slider
import androidx.compose.material3.SliderDefaults
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.derivedStateOf
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateListOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalHapticFeedback
import androidx.compose.ui.res.painterResource
import app.yuyue.R
import android.text.format.Formatter
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.shadow
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.graphics.drawscope.clipPath
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.hapticfeedback.HapticFeedbackType
import androidx.compose.ui.input.pointer.PointerInputScope
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import app.yuyue.BuildConfig
import app.yuyue.design.Appearance
import app.yuyue.design.Icons
import app.yuyue.design.YY
import app.yuyue.design.YYGroup
import app.yuyue.design.YYLabel
import app.yuyue.design.YYNote
import app.yuyue.design.YYPage
import app.yuyue.design.YYRow
import app.yuyue.design.YYTints
import app.yuyue.design.isCustomTint
import app.yuyue.design.rememberPref
import app.yuyue.design.resolveTintPalette
import app.yuyue.design.resolveYYTint
import app.yuyue.design.tintHexColor
import app.yuyue.design.tintShortLabel
import app.yuyue.library.Library
import app.yuyue.t
import uniffi.yuyue_core.ReadingStatus
import java.time.DayOfWeek
import kotlin.math.roundToInt
import java.time.Instant
import java.time.LocalDate
import java.time.ZoneId
import java.time.temporal.TemporalAdjusters

/** A page under 我的: the Mac's settings pages, then what only the phone has. */
enum class MePage {
    General, Appearance, BottomNav, Reading, ReaderToolbar, Foreign, Listening, VoiceSource, VoiceSourceSettings, Companion, CompanionService, CompanionModels,
    Tools, ToolsTranslate, ToolsSearch, ToolsCaption,
    Sync, NoteExport, NoteTarget, Storage, Snapshot, History,
    Feedback, Update, Changelog, EInk, Sources, Stats, About, Privacy, Licences, Wifi,
}

/** A page and what it is about (a voice source, a service). */
data class MeRoute(val page: MePage, val arg: String? = null)

/** 我的, as on iPhone: this week's reading and listening on top, the year's
 *  totals under it, then the Mac's settings sidebar, in its order and its groups. */
@Composable
fun MeScreen(library: Library, pop: Int = 0, isForeground: Boolean = true, onOpenCaption: (() -> Unit)? = null) {
    val stack = remember {
        mutableStateListOf<MeRoute>().apply {
            // Made again for a new language: back on 通用, where it was chosen.
            if (app.yuyue.AppLanguage.reopenGeneral) { add(MeRoute(MePage.General)); app.yuyue.AppLanguage.reopenGeneral = false }
        }
    }
    LaunchedEffect(pop) { if (pop > 0) stack.clear() }
    val meScreenName = when (stack.lastOrNull()?.page) {
        null -> "Me"
        MePage.About, MePage.Changelog, MePage.Privacy, MePage.Licences -> "About"
        MePage.Feedback -> "Feedback"
        else -> "Settings"
    }
    LaunchedEffect(isForeground, meScreenName) {
        if (isForeground) app.yuyue.analytics.AirTraffic.screen(meScreenName)
    }
    val push: (MePage) -> Unit = { page ->
        if (page == MePage.ToolsCaption && onOpenCaption != null) onOpenCaption()
        else stack += MeRoute(page)
    }
    val open: (MePage, String) -> Unit = { page, arg -> stack += MeRoute(page, arg) }
    val back: () -> Unit = { if (stack.isNotEmpty()) stack.removeAt(stack.lastIndex) }
    val reduce = app.yuyue.design.YYMotion.isReduceMotion()
    app.yuyue.design.PredictiveBackSurface(
        enabled = isForeground && stack.isNotEmpty(),
        reduce = reduce,
        onBack = back,
    ) {
    androidx.compose.animation.AnimatedContent(
        stack.lastOrNull() to stack.size,
        transitionSpec = { app.yuyue.design.YYMotion.push(targetState.second > initialState.second, reduce) },
        label = "me",
    ) { (route, _) ->
    when (route?.page) {
        null -> Main(library, push)
        MePage.Sources -> app.yuyue.shelf.SourcesHome(library, back)
        else -> SubPage(route.title, back, action = subPageAction(route) { open(MePage.VoiceSourceSettings, route.arg ?: "") }) {
            when (route.page) {
                MePage.General -> GeneralPage(library, push)
                MePage.Appearance -> AppearancePage(push)
                MePage.BottomNav -> app.yuyue.design.BottomNavPage(collectionCount = library.collections.size)
                MePage.Reading -> ReadingPage(library, push)
                MePage.ReaderToolbar -> app.yuyue.reader.ReaderToolbarSettingsPage()
                MePage.Foreign -> ForeignPage(library.core)
                MePage.Listening -> ListeningPage(library) { open(MePage.VoiceSource, it) }
                MePage.VoiceSource -> VoiceSourcePage(route.arg ?: "") { open(MePage.VoiceSourceSettings, route.arg ?: "") }
                MePage.Companion -> app.yuyue.companion.CompanionSettings { open(MePage.CompanionService, it) }
                MePage.CompanionService -> app.yuyue.companion.ServicePage(route.arg ?: "", { open(MePage.CompanionModels, route.arg ?: "") }, back)
                MePage.CompanionModels -> app.yuyue.companion.ModelsPage(route.arg ?: "", back)
                MePage.Tools -> ToolsPage(library, push)
                MePage.ToolsTranslate -> ToolsTranslatePage(library.core) { push(MePage.Companion) }
                MePage.ToolsSearch -> ToolsSearchPage(library.core)
                MePage.ToolsCaption -> app.yuyue.caption.CaptionSettingsPage(library)
                MePage.Sync -> SyncPage(library.sync)
                MePage.NoteExport -> app.yuyue.notes.NoteExportPage { open(MePage.NoteTarget, it.key) }
                MePage.NoteTarget -> app.yuyue.notes.NoteExport.Target.entries.firstOrNull { it.key == route.arg }?.let { app.yuyue.notes.NoteTargetPage(it) }
                MePage.VoiceSourceSettings -> VoiceSourceSettings(route.arg ?: "", back)
                MePage.Storage -> StoragePage(library)
                MePage.Snapshot -> SnapshotPage(library)
                MePage.History -> HistoryPage(push)
                MePage.Stats -> StatsPage(library)
                MePage.About -> About(push)
                MePage.Feedback -> app.yuyue.feedback.FeedbackPage(back)
                MePage.Privacy -> TextPage(PRIVACY)
                MePage.Licences -> TextPage(LICENCES)
                MePage.Wifi -> app.yuyue.shelf.WifiPage(library)
                MePage.EInk -> app.yuyue.reader.EInkPage(library.core)
                MePage.Sources -> {}
                MePage.Update -> app.yuyue.update.UpdateScreen()
                MePage.Changelog -> app.yuyue.update.ChangelogScreen()
            }
        }
    }
    }
    }
}

/** Top-right action on sub-pages: ⚙ on connected voice sources, or 恢复默认 on 底部导航. */
private fun subPageAction(route: MeRoute, openVoiceSettings: () -> Unit): (@Composable () -> Unit)? {
    if (route.page == MePage.BottomNav) {
        return {
            var rawTabs by rememberPref(app.yuyue.design.BottomNav.KEY, app.yuyue.design.BottomNav.DEFAULT_RAW)
            var rawHidden by rememberPref(app.yuyue.design.BottomNav.SHELF_HIDDEN_KEY, app.yuyue.design.BottomNav.DEFAULT_HIDDEN_SHELF_RAW)
            val isDefault = remember(rawTabs, rawHidden) {
                app.yuyue.design.BottomNav.isDefault(app.yuyue.design.BottomNav.config(rawTabs, rawHidden))
            }
            Text(
                t("恢复默认"),
                style = YY.font(11.5f, FontWeight.Medium),
                color = YY.tint.accent.copy(alpha = if (isDefault) 0.28f else 1f),
                modifier = Modifier
                    .clip(RoundedCornerShape(8.dp))
                    .then(
                        if (!isDefault) {
                            Modifier.clickable {
                                rawTabs = app.yuyue.design.BottomNav.DEFAULT_RAW
                                rawHidden = app.yuyue.design.BottomNav.DEFAULT_HIDDEN_SHELF_RAW
                            }
                        } else {
                            Modifier
                        },
                    )
                    .padding(horizontal = 10.dp, vertical = 8.dp),
            )
        }
    }
    if (route.page == MePage.ReaderToolbar) {
        return {
            val config = app.yuyue.reader.rememberReaderToolbarConfig()
            val isDefault = app.yuyue.reader.ReaderToolbarPrefs.isDefault(config)
            Text(
                t("恢复默认"),
                style = YY.font(11.5f, FontWeight.Medium),
                color = YY.tint.accent.copy(alpha = if (isDefault) 0.28f else 1f),
                modifier = Modifier
                    .clip(RoundedCornerShape(8.dp))
                    .then(
                        if (!isDefault) {
                            Modifier.clickable {
                                app.yuyue.reader.ReaderToolbarPrefs.write(app.yuyue.reader.ReaderToolbarPrefs.DEFAULT_CONFIG)
                            }
                        } else {
                            Modifier
                        },
                    )
                    .padding(horizontal = 10.dp, vertical = 8.dp),
            )
        }
    }
    if (route.page != MePage.VoiceSource) return null
    val p = app.yuyue.speech.CloudVoice.Provider.entries.firstOrNull { it.key == route.arg }
    if (p != null && !p.isSetUp) return null
    return {
        val label = t("%@ 的设置", voiceSourceTitle(route.arg ?: ""))
        Box(Modifier.size(44.dp).clip(CircleShape).clickable(onClickLabel = label, onClick = openVoiceSettings), contentAlignment = Alignment.Center) {
            Icon(Icons.settings, label, tint = YY.c.t2, modifier = Modifier.size(22.dp))
        }
    }
}

private val MeRoute.title: String
    get() = when (page) {
        MePage.VoiceSource -> voiceSourceTitle(arg ?: "")
        MePage.CompanionService -> app.yuyue.companion.CompanionProvider.find(arg ?: "")?.title ?: t("书伴")
        MePage.CompanionModels -> t("选择模型")
        MePage.NoteTarget -> app.yuyue.notes.NoteExport.Target.entries.firstOrNull { it.key == arg }?.title ?: t("笔记导出")
        MePage.VoiceSourceSettings -> voiceSourceTitle(arg ?: "")
        else -> page.title
    }

internal val MePage.title: String
    get() = when (this) {
        MePage.General -> t("通用")
        MePage.Appearance -> t("外观")
        MePage.BottomNav -> t("底部导航")
        MePage.Reading -> t("阅读")
        MePage.ReaderToolbar -> t("自定义阅读栏")
        MePage.Foreign -> t("外文")
        MePage.Listening, MePage.VoiceSource, MePage.VoiceSourceSettings -> t("朗读")
        MePage.Companion, MePage.CompanionService, MePage.CompanionModels -> t("书伴")
        MePage.Tools -> t("工具")
        MePage.ToolsTranslate -> t("多引擎翻译")
        MePage.ToolsSearch -> t("搜索引擎")
        MePage.ToolsCaption -> t("悬浮书词")
        MePage.Sync -> t("同步")
        MePage.NoteExport, MePage.NoteTarget -> t("笔记导出")
        MePage.Storage -> t("存储")
        MePage.Snapshot -> t("数据")
        MePage.History -> t("修改记录")
        MePage.Stats -> t("阅读统计")
        MePage.About -> t("关于")
        MePage.Feedback -> t("反馈")
        MePage.Privacy -> t("隐私说明")
        MePage.Licences -> t("开源许可")
        MePage.Sources -> t("书库来源")
        MePage.EInk -> t("墨水屏")
        MePage.Wifi -> t("Wi‑Fi 传书")
        MePage.Update -> t("检查更新")
        MePage.Changelog -> t("更新日志")
    }

/** Each page's icon, as the Mac's sidebar has it. */
internal val MePage.icon: ImageVector
    get() = when (this) {
        MePage.General -> Icons.general
        MePage.Appearance -> Icons.appearance
        MePage.BottomNav -> Icons.bottomNav
        MePage.Reading -> Icons.book
        MePage.ReaderToolbar -> Icons.general
        MePage.EInk -> Icons.eink
        MePage.Foreign -> Icons.globe
        MePage.Listening, MePage.VoiceSource, MePage.VoiceSourceSettings -> Icons.headphones
        MePage.Companion, MePage.CompanionService, MePage.CompanionModels -> Icons.textBubble
        MePage.Tools -> Icons.grid
        MePage.ToolsTranslate -> Icons.translate
        MePage.ToolsSearch -> Icons.search
        MePage.ToolsCaption -> Icons.headphones
        MePage.Sync -> Icons.icloud
        MePage.NoteExport, MePage.NoteTarget -> Icons.share
        MePage.Storage -> Icons.storage
        MePage.Snapshot -> Icons.snapshot
        MePage.History -> Icons.history
        MePage.Sources -> Icons.server
        MePage.Wifi -> Icons.wifi
        MePage.Feedback -> Icons.feedback
        MePage.Update -> Icons.arrowDownCircle
        MePage.Changelog -> Icons.docText
        else -> Icons.info
    }

/** A page pushed over 我的: its name in the middle, ‹ on the left. */
@Composable
fun SubPage(title: String, back: () -> Unit, action: (@Composable () -> Unit)? = null, content: @Composable () -> Unit) {
    Column(Modifier.fillMaxSize().background(YY.c.bg).windowInsetsPadding(WindowInsets.statusBars)) {
        Box(Modifier.fillMaxWidth().height(52.dp)) {
            Box(
                Modifier.align(Alignment.CenterStart).padding(start = 2.dp).size(44.dp).clip(CircleShape).clickable(onClickLabel = t("返回"), onClick = back),
                contentAlignment = Alignment.Center,
            ) {
                Icon(Icons.back, t("返回"), tint = YY.c.t1, modifier = Modifier.size(24.dp))
            }
            Text(title, fontSize = 17.sp, fontWeight = FontWeight.SemiBold, color = YY.c.t1, maxLines = 1, modifier = Modifier.align(Alignment.Center).padding(horizontal = 52.dp))
            if (action != null) Box(Modifier.align(Alignment.CenterEnd).padding(end = 2.dp)) { action() }
        }
        Box(Modifier.weight(1f)) { content() }
    }
}

@Composable
private fun Main(library: Library, push: (MePage) -> Unit) {
    val mode by rememberPref(Appearance.KEY, Appearance.SYSTEM)
    val tintID by rememberPref("appearance.tint", YYTints.Default.id)
    // Read again whenever a setting changes, as the rows' grey values say what's set.
    val provider by rememberPref("companion.provider", "")
    val added by rememberPref("companion.added", "")
    val current = remember(provider, added) { app.yuyue.companion.CompanionConfig.current }
    var used by remember { mutableStateOf(MeStorageCache.cachedUsed) }
    var lastSnapshot by remember { mutableStateOf(MeStorageCache.cachedLastSnapshot) }
    LaunchedEffect(library.books.size, library.notesVersion) {
        val now = android.os.SystemClock.elapsedRealtime()
        val key = "${library.books.size}:${library.notesVersion}"
        if (MeStorageCache.cachedKey == key && MeStorageCache.cachedUsed != null && now - MeStorageCache.cachedAtMs < 30_000L) {
            used = MeStorageCache.cachedUsed
            lastSnapshot = MeStorageCache.cachedLastSnapshot
            return@LaunchedEffect
        }
        val (u, s) = withContext(Dispatchers.IO) {
            usedBytes(library) to lastSnapshotAt()
        }
        MeStorageCache.cachedKey = key
        MeStorageCache.cachedAtMs = android.os.SystemClock.elapsedRealtime()
        MeStorageCache.cachedUsed = u
        MeStorageCache.cachedLastSnapshot = s
        used = u
        lastSnapshot = s
    }
    val context = LocalContext.current
    val scroll = androidx.compose.foundation.rememberScrollState()
    val density = androidx.compose.ui.platform.LocalDensity.current
    val pinThresholdPx = with(density) { 50.dp.toPx() }
    // Scrolled past 我的: the small title pinned at the top.
    val pinned by remember(scroll, pinThresholdPx) { derivedStateOf { scroll.value > pinThresholdPx } }
    Box(Modifier.fillMaxSize().background(YY.c.bg).windowInsetsPadding(WindowInsets.statusBars)) {
        YYPage(scroll = scroll) {
            // The title is the page's own, as on the shelf.
            app.yuyue.shelf.PageTitle(app.yuyue.design.TabIcons.me, t("我的"), Modifier.padding(top = 14.dp, bottom = 4.dp))
            Box(Modifier.padding(top = YY.s(14), bottom = YY.s(10)).clickable { push(MePage.Stats) }) { WeekCard(library) }
            Group(null) {
                link(MePage.General, null, push)
                link(MePage.Appearance, "${modeTitle(mode)} · ${tintShortLabel(tintID)}", push)
            }
            Group(t("阅读与朗读")) {
                link(MePage.Reading, null, push)
                link(MePage.Foreign, null, push)
                link(MePage.Listening, null, push)
            }
            Group(t("连接")) {
                link(MePage.Companion, current?.provider?.title ?: t("未连接"), push)
                link(MePage.Tools, null, push)
                val sync = library.sync
                val place = when (sync.method) {
                    "drive" -> "Google Drive"
                    "onedrive" -> "OneDrive"
                    "s3" -> "S3"
                    else -> "WebDAV"
                }
                link(MePage.Sync, when {
                    !sync.on -> t("未开启")
                    sync.state is app.yuyue.sync.Sync.State.Failed -> t("%@ · 同步未成功", place)
                    else -> listOfNotNull(place, sync.lastSynced?.let { ago(it) }).joinToString(" · ")
                }, push)
                val on = app.yuyue.notes.NoteExport.Target.entries.filter { app.yuyue.notes.NoteExport.isSetUp(it) }.map { it.title }
                link(MePage.NoteExport, if (on.isEmpty()) t("未连接") else on.joinToString(" · "), push)
            }
            Group(t("本机")) {
                link(MePage.Storage, used?.let { Formatter.formatShortFileSize(context, it) }, push)
                link(MePage.Snapshot, lastSnapshot?.let { day(it) } ?: t("换设备、备份"), push)
                val n = SettingsLog.changedToday
                link(MePage.History, if (n > 0) t("今天 %lld 处", n) else null, push)
            }
            Group(null) {
                link(MePage.Feedback, if (app.yuyue.feedback.Feedback.EARLY) t("早期版本") else null, push)
                // A new version lights its dot here; 检查更新 is inside 关于.
                row {
                    val update = app.yuyue.update.Updates
                    val badge = update.enabled && update.showsBadge
                    YYRow(t("关于"), MePage.About.icon, if (badge) update.offer?.display else BuildConfig.VERSION_NAME, chevron = true, trailing = {
                        if (badge) Box(Modifier.size(8.dp).clip(CircleShape).background(YY.c.danger))
                    }) { push(MePage.About) }
                }
            }
        }
        androidx.compose.animation.AnimatedVisibility(pinned, enter = androidx.compose.animation.fadeIn(app.yuyue.design.YYMotion.quick()), exit = androidx.compose.animation.fadeOut(app.yuyue.design.YYMotion.exit())) {
            Column(Modifier.fillMaxWidth().background(YY.c.bg)) {
                Box(Modifier.fillMaxWidth().height(44.dp), contentAlignment = Alignment.Center) { Text(t("我的"), fontSize = 17.sp, fontWeight = FontWeight.SemiBold, color = YY.c.t1) }
                Box(Modifier.fillMaxWidth().height(0.5.dp).background(YY.c.line))
            }
        }
    }
}

private fun app.yuyue.design.GroupScope.link(page: MePage, value: String?, push: (MePage) -> Unit) {
    row { YYRow(page.title, page.icon, value, chevron = true) { push(page) } }
}

private object MeStorageCache {
    @Volatile var cachedKey: String? = null
    @Volatile var cachedAtMs: Long = 0L
    @Volatile var cachedUsed: Long? = null
    @Volatile var cachedLastSnapshot: Long? = null
}

private fun usedBytes(library: Library): Long {
    fun size(f: java.io.File): Long = if (f.isFile) f.length() else f.listFiles()?.sumOf(::size) ?: 0
    return size(library.dataDir)
}

private fun lastSnapshotAt(): Long? =
    java.io.File(app.yuyue.YuyueApp.instance.filesDir, "snapshots").listFiles()?.filter { it.extension == "yuyue" }?.maxOfOrNull { it.lastModified() }

/** One group, under its small grey name as in the Mac's sidebar. */
@Composable
private fun Group(title: String?, build: app.yuyue.design.GroupScope.() -> Unit) {
    if (title != null) Text(title, style = YY.font(10f, FontWeight.Medium), color = YY.c.t3,
        modifier = Modifier.padding(start = YY.s(4), top = YY.s(4), bottom = YY.s(6)))
    // A group without a name sits as far from the one above as a named group's name does.
    YYGroup(Modifier.padding(top = if (title == null) YY.s(6) else 0.dp, bottom = YY.s(10)), build = build)
}


private fun modeTitle(mode: String) = when (mode) {
    Appearance.LIGHT -> t("浅色")
    Appearance.DARK -> t("深色")
    else -> t("跟随系统")
}

// MARK: 这周

private data class DaySums(val day: LocalDate, val read: Int, val listen: Int)

private fun weekDays(of: LocalDate = LocalDate.now()): List<LocalDate> {
    val monday = of.with(TemporalAdjusters.previousOrSame(DayOfWeek.MONDAY))
    return (0 until 7).map { monday.plusDays(it.toLong()) }
}

private fun sums(library: Library, days: List<LocalDate>): List<DaySums> {
    val times = runCatching { library.core.dayTimes(days.first().toString(), days.last().toString()) }.getOrDefault(emptyList())
    return days.map { d ->
        val k = d.toString()
        val ts = times.filter { it.day == k }
        DaySums(d, ts.sumOf { it.readSeconds.toInt() }, ts.sumOf { it.listenSeconds.toInt() })
    }
}

private object WeekCardCache {
    var days: List<DaySums> = weekDays().map { DaySums(it, 0, 0) }
    var marks: Int = 0
    var words: Int = 0
}

/** This week's reading and listening, a column a day stacked, and under them the
 *  books finished this year, the lines marked and the words kept. */
@Composable
private fun WeekCard(library: Library) {
    var days by remember { mutableStateOf(WeekCardCache.days) }
    var marks by remember { mutableStateOf(WeekCardCache.marks) }
    var words by remember { mutableStateOf(WeekCardCache.words) }
    LaunchedEffect(library.notesVersion, library.books) {
        val availableIds = library.books.filter { it.available }.map { it.id }
        val loaded = withContext(Dispatchers.IO) {
            val d = sums(library, weekDays())
            val counts = runCatching { library.core.markCounts() }.getOrDefault(emptyMap())
            val m = availableIds.sumOf { (counts[it] ?: 0u).toInt() }
            val w = runCatching { library.core.words().count { !it.known } }.getOrDefault(0)
            Triple(d, m, w)
        }
        WeekCardCache.days = loaded.first
        WeekCardCache.marks = loaded.second
        WeekCardCache.words = loaded.third
        days = loaded.first
        marks = loaded.second
        words = loaded.third
    }
    val year = LocalDate.now().year
    val finished = remember(library.books, year) {
        library.books.count { b ->
            b.status == ReadingStatus.FINISHED && Instant.ofEpochMilli(b.finishedAt ?: b.openedAt ?: b.addedAt).atZone(ZoneId.systemDefault()).year == year
        }
    }
    Column(
        Modifier.fillMaxWidth().shadow(2.dp, RoundedCornerShape(YY.s(16))).background(YY.c.card, RoundedCornerShape(YY.s(16)))
            .border(0.5.dp, YY.c.line, RoundedCornerShape(YY.s(16))).padding(horizontal = YY.s(14), vertical = YY.s(12)),
    ) {
        Row(verticalAlignment = Alignment.CenterVertically) {
            Text(t("本周"), style = YY.font(10.5f), color = YY.c.t3, modifier = Modifier.weight(1f))
            Text(t("阅读统计"), style = YY.font(10.5f), color = YY.c.t2)
            Icon(Icons.chevronRight, null, tint = YY.c.t2, modifier = Modifier.size(YY.s(12)))
        }
        Row(Modifier.padding(top = YY.s(6)), horizontalArrangement = Arrangement.spacedBy(YY.s(20))) {
            PeriodTotal(t("读"), days.sumOf { it.read }, YY.tint.fill)
            PeriodTotal(t("听"), days.sumOf { it.listen }, YY.c.tint)
        }
        Bars(days, Modifier.padding(top = YY.s(10)).height(YY.s(70)))
        Box(Modifier.padding(top = YY.s(12)).fillMaxWidth().height(0.5.dp).background(YY.c.line))
        Row(Modifier.padding(top = YY.s(11)).fillMaxWidth()) {
            Tile("$finished", t("本"), t("今年读完"), Modifier.weight(1f))
            Box(Modifier.width(0.5.dp).height(YY.s(30)).background(YY.c.line))
            Tile("$marks", t("句"), t("划线"), Modifier.weight(1f))
            Box(Modifier.width(0.5.dp).height(YY.s(30)).background(YY.c.line))
            Tile("$words", t("个"), t("生词"), Modifier.weight(1f))
        }
    }
}

@Composable
private fun Tile(number: String, unit: String, label: String, modifier: Modifier) {
    Column(modifier, horizontalAlignment = Alignment.CenterHorizontally) {
        Row(horizontalArrangement = Arrangement.spacedBy(YY.s(2))) {
            Text(number, style = YY.font(15f, FontWeight.Bold, tnum = true), color = YY.c.t1, modifier = Modifier.alignByBaseline())
            if (unit.isNotEmpty()) Text(unit, style = YY.font(10f, FontWeight.Medium), color = YY.c.t2, modifier = Modifier.alignByBaseline())
        }
        Text(label, style = YY.font(10f), color = YY.c.t3)
    }
}

/** "■ 读 5 小时 12 分", the numbers big. */
@Composable
internal fun PeriodTotal(label: String, seconds: Int, color: Color) {
    val m = seconds / 60
    val parts = when {
        m < 60 -> listOf(m to t("分"))
        m % 60 == 0 -> listOf(m / 60 to t("小时"))
        else -> listOf(m / 60 to t("小时"), m % 60 to t("分"))
    }
    Row {
        Box(Modifier.align(Alignment.CenterVertically).padding(end = YY.s(3)).size(YY.s(7)).background(color, RoundedCornerShape(2.dp)))
        Text(label, style = YY.font(10.5f), color = YY.c.t2, modifier = Modifier.alignByBaseline())
        for ((n, unit) in parts) {
            Text("$n", style = YY.font(19f, FontWeight.Bold, tnum = true), color = YY.c.t1, modifier = Modifier.padding(start = YY.s(4), end = YY.s(1)).alignByBaseline())
            Text(unit, style = YY.font(10.5f), color = YY.c.t2, modifier = Modifier.alignByBaseline())
        }
    }
}

/** Seven columns, listening stacked on reading; today's column wider and its label dark. */
@Composable
private fun Bars(days: List<DaySums>, modifier: Modifier) {
    val most = maxOf(1, days.maxOf { it.read + it.listen })
    val today = LocalDate.now()
    val names = if (app.yuyue.L10n.chinese) listOf("一", "二", "三", "四", "五", "六", "日")
    else DayOfWeek.entries.map { it.getDisplayName(java.time.format.TextStyle.SHORT, java.util.Locale.getDefault()) }
    Row(modifier.fillMaxWidth(), verticalAlignment = Alignment.Bottom) {
        days.forEachIndexed { i, d ->
            val on = d.day == today
            Column(Modifier.weight(1f).fillMaxHeight(), horizontalAlignment = Alignment.CenterHorizontally) {
                Column(Modifier.weight(1f).width(YY.s(if (on) 12 else 8)), verticalArrangement = Arrangement.Bottom) {
                    if (d.listen > 0) Box(Modifier.fillMaxWidth().fillMaxHeight(d.listen.toFloat() / most).background(YY.c.tint, RoundedCornerShape(topStart = 2.5.dp, topEnd = 2.5.dp)))
                    if (d.read > 0) Box(Modifier.fillMaxWidth().fillMaxHeight(d.read.toFloat() / (most - d.listen).coerceAtLeast(1)).background(YY.tint.fill, RoundedCornerShape(if (d.listen > 0) 0.dp else 2.5.dp)))
                }
                Text(if (on) t("今天") else names[i], style = YY.font(10f, if (on) FontWeight.SemiBold else FontWeight.Normal), color = if (on) YY.c.t1 else YY.c.t3, modifier = Modifier.padding(top = YY.s(5)))
            }
        }
    }
}

// MARK: 阅读统计

// MARK: 外观

@Composable
internal fun AppearancePage(push: (MePage) -> Unit = {}) {
    var mode by rememberPref(Appearance.KEY, Appearance.SYSTEM)
    var tintID by rememberPref("appearance.tint", YYTints.Default.id)
    var lastCustomTint by rememberPref(Appearance.CUSTOM_TINT_LAST_KEY, Appearance.DEFAULT_CUSTOM_TINT_HEX)
    var customTintOpen by remember { mutableStateOf(false) }
    var uiFont by rememberPref(Appearance.FONT_KEY, Appearance.DEFAULT_FONT)
    var uiTextScale by rememberPref(Appearance.TEXT_SCALE_KEY, Appearance.DEFAULT_TEXT_SCALE)
    var followSystemScale by rememberPref(Appearance.FOLLOW_SYSTEM_TEXT_SCALE_KEY, true)
    var coverSize by rememberPref(Shelf.COVER_SIZE, 100f)
    var showProgress by rememberPref(Shelf.SHOW_PROGRESS, true)
    var viewStyleRaw by rememberPref(app.yuyue.shelf.ShelfStylePrefs.VIEW_KEY, app.yuyue.shelf.ShelfViewStyle.GRID.key)
    var woodLedge by rememberPref(app.yuyue.shelf.ShelfStylePrefs.WOOD_KEY, false)
    var liquidGlass by rememberPref(app.yuyue.design.LiquidGlass.KEY, false)
    var showNowPlayingBar by rememberPref(app.yuyue.design.NowPlayingBarPrefs.KEY, true)
    val bottomTabsRaw by rememberPref(app.yuyue.design.BottomNav.KEY, app.yuyue.design.BottomNav.DEFAULT_RAW)
    val eink = app.yuyue.design.LocalEInkOn.current
    val hostFontScale = app.yuyue.design.LocalBaseDensity.current?.fontScale ?: 1f
    val activeStopIndex = Appearance.stopIndex(if (followSystemScale) hostFontScale else uiTextScale)
    YYPage {
        SettingsLead(t("应用界面的外观、字体与文字大小；书页纸色在「阅读」或 Aa 中设置"))
        Spacer(Modifier.height(YY.s(12)))
        YYGroup {
            row {
                Column(Modifier.padding(vertical = YY.s(12)), verticalArrangement = Arrangement.spacedBy(YY.s(10))) {
                    Text(t("界面"), style = YY.font(11.5f, FontWeight.Medium), color = YY.c.t1)
                    Row(horizontalArrangement = Arrangement.spacedBy(YY.s(10))) {
                        for (m in listOf(Appearance.LIGHT, Appearance.DARK, Appearance.SYSTEM)) {
                            val on = m == mode
                            Column(Modifier.weight(1f).clickable { mode = m }, horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(YY.s(7))) {
                                ModeTile(m, on)
                                Text(modeTitle(m), style = YY.font(11f, if (on) FontWeight.SemiBold else FontWeight.Normal), color = if (on) YY.c.t1 else YY.c.t2)
                            }
                        }
                    }
                }
            }
        }
        Spacer(Modifier.height(YY.s(12)))
        YYGroup {
            row {
                val customActive = isCustomTint(tintID)
                val activeTint = resolveYYTint(tintID)
                Column(Modifier.padding(vertical = YY.s(12)), verticalArrangement = Arrangement.spacedBy(YY.s(12))) {
                    Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                        Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(YY.s(2))) {
                            Text(t("主题色"), style = YY.font(11.5f, FontWeight.Medium), color = YY.c.t1)
                            Text(t("用于按钮、开关与进度标记"), style = YY.font(10f), color = YY.c.t2)
                        }
                        if (customActive) {
                            Box(
                                Modifier
                                    .clip(RoundedCornerShape(999.dp))
                                    .background(YY.tint.accentSoft)
                                    .border(0.5.dp, YY.tint.edge.copy(alpha = 0.6f), RoundedCornerShape(999.dp))
                                    .padding(horizontal = YY.s(7), vertical = YY.s(2)),
                            ) {
                                Text(activeTint.id, style = YY.font(9.5f, FontWeight.Medium, FontFamily.Monospace), color = YY.tint.accent)
                            }
                        }
                    }
                    Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(YY.s(4))) {
                        for (tint in YYTints.All) {
                            val on = tint.id.equals(tintID, ignoreCase = true)
                            val swatchColor = tint.light.accent
                            Column(
                                Modifier.weight(1f).clickable { tintID = tint.id },
                                horizontalAlignment = Alignment.CenterHorizontally,
                                verticalArrangement = Arrangement.spacedBy(YY.s(5)),
                            ) {
                                Box(
                                    Modifier
                                        .size(YY.s(26))
                                        .border(2.dp, if (on) swatchColor else Color.Transparent, CircleShape)
                                        .padding(YY.s(2.5f))
                                        .background(swatchColor, CircleShape),
                                )
                                Text(t(tint.name), style = YY.font(10f, if (on) FontWeight.SemiBold else FontWeight.Normal), color = if (on) YY.c.t1 else YY.c.t2, maxLines = 1)
                            }
                        }
                        Column(
                            Modifier.weight(1f).clickable { customTintOpen = true },
                            horizontalAlignment = Alignment.CenterHorizontally,
                            verticalArrangement = Arrangement.spacedBy(YY.s(5)),
                        ) {
                            Box(
                                Modifier
                                    .size(YY.s(26))
                                    .border(2.dp, if (customActive) YY.tint.accent else Color.Transparent, CircleShape)
                                    .padding(YY.s(2.5f))
                                    .clip(CircleShape)
                                    .background(
                                        Brush.sweepGradient(
                                            listOf(
                                                Color(0xFFE86A5E), Color(0xFFE8B05C), Color(0xFF5DBB88),
                                                Color(0xFF4B9CE2), Color(0xFF9B72CF), Color(0xFFE86A5E),
                                            ),
                                        ),
                                    ),
                                contentAlignment = Alignment.Center,
                            ) {
                                if (customActive) {
                                    Box(
                                        Modifier
                                            .size(YY.s(13))
                                            .clip(CircleShape)
                                            .background(activeTint.light.accent)
                                            .border(1.5.dp, Color.White, CircleShape),
                                    )
                                } else {
                                    Icon(Icons.add, t("自定义主题色"), tint = Color.White, modifier = Modifier.size(YY.s(11)))
                                }
                            }
                            Text(t("自选"), style = YY.font(10f, if (customActive) FontWeight.SemiBold else FontWeight.Normal), color = if (customActive) YY.c.t1 else YY.c.t2, maxLines = 1)
                        }
                    }
                }
            }
        }
        if (customTintOpen) {
            CustomTintColorDialog(
                initialHex = if (isCustomTint(tintID)) tintID.uppercase() else lastCustomTint,
                onDismiss = { customTintOpen = false },
                onPick = { hex ->
                    val normalized = hex.uppercase()
                    lastCustomTint = normalized
                    tintID = normalized
                    customTintOpen = false
                },
            )
        }
        Spacer(Modifier.height(YY.s(12)))
        YYGroup {
            row {
                FontTiles(
                    selected = uiFont,
                    titled = true,
                    title = t("界面字体"),
                    detail = t("用于书架、设置与控制栏；书页正文排版在「阅读」或 Aa 中设置"),
                    fallbackId = Appearance.DEFAULT_FONT,
                    isUiFont = true,
                ) { id ->
                    uiFont = id
                    if (id != Appearance.DEFAULT_FONT) app.yuyue.reader.FontShelf.ensure(id)
                }
            }
            row {
                Column(Modifier.padding(vertical = YY.s(10)), verticalArrangement = Arrangement.spacedBy(YY.s(10))) {
                    Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(YY.s(8))) {
                        Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(YY.s(2))) {
                            Text(t("文字大小"), style = YY.font(11.5f, FontWeight.Medium), color = YY.c.t1)
                            Text(
                                if (followSystemScale) t("当前跟随系统字号；拨动刻度可单独指定") else t("调整书架、设置与控制栏的文字大小"),
                                style = YY.font(10f),
                                color = YY.c.t2,
                            )
                        }
                        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(YY.s(6))) {
                            Text(t("跟随系统"), style = YY.font(10.5f), color = YY.c.t2)
                            SettingSwitch(followSystemScale, { followSystemScale = it })
                        }
                    }
                    TickedTextSizeSlider(
                        selectedIndex = activeStopIndex,
                        dimmed = followSystemScale,
                    ) { idx ->
                        val picked = Appearance.TEXT_SCALE_STOPS[idx.coerceIn(0, Appearance.TEXT_SCALE_STOPS.lastIndex)]
                        followSystemScale = false
                        uiTextScale = picked
                    }
                }
            }
        }
        Spacer(Modifier.height(YY.s(12)))
        AppIconCard()
        Spacer(Modifier.height(YY.s(12)))
        YYGroup {
            row {
                Column(Modifier.padding(vertical = YY.s(10)), verticalArrangement = Arrangement.spacedBy(YY.s(8))) {
                    Column(verticalArrangement = Arrangement.spacedBy(YY.s(2))) {
                        Text(t("书架封面大小"), style = YY.font(11.5f, FontWeight.Medium), color = YY.c.t1)
                        Text(t("随屏幕宽度自动排布"), style = YY.font(10f), color = YY.c.t2)
                    }
                    Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(YY.s(10))) {
                        Box(Modifier.width(8.dp).height(11.dp).background(YY.c.tint, RoundedCornerShape(1.5.dp)))
                        app.yuyue.design.YYSlider(coverSize, { coverSize = ((it / 10f).roundToInt() * 10f).coerceIn(80f, 130f) }, 80f..130f, Modifier.weight(1f), description = t("书架封面大小"), state = "${coverSize.roundToInt()}")
                        Box(Modifier.width(11.dp).height(16.dp).background(YY.c.tint, RoundedCornerShape(2.dp)))
                    }
                }
            }
            row { DetailSwitch(t("封面下显示进度"), t("关闭后仅显示书名"), showProgress) { showProgress = it } }
            row {
                YYRow(t("书架样式"), trailing = {
                    app.yuyue.design.YYSegments(
                        listOf(
                            app.yuyue.shelf.ShelfViewStyle.GRID to t("封面"),
                            app.yuyue.shelf.ShelfViewStyle.LIST to t("列表"),
                            app.yuyue.shelf.ShelfViewStyle.SPINE to t("书脊"),
                        ),
                        app.yuyue.shelf.ShelfViewStyle.of(viewStyleRaw),
                        { viewStyleRaw = it.key },
                        small = true,
                    )
                })
            }
            row { DetailSwitch(t("浅木层板"), t("为书架每排加上浅木层板与柔和投影"), woodLedge) { woodLedge = it } }
        }
        Spacer(Modifier.height(YY.s(12)))
        YYGroup {
            row {
                YYRow(
                    title = t("底部导航"),
                    icon = Icons.bottomNav,
                    value = app.yuyue.design.BottomNav.summary(bottomTabsRaw),
                    chevron = true,
                ) { push(MePage.BottomNav) }
            }
            if (app.yuyue.design.LiquidGlass.supported) {
                row {
                    DetailSwitch(
                        t("液态玻璃效果"),
                        t("底部导航栏使用液态玻璃，关闭则为毛玻璃"),
                        liquidGlass && !eink,
                        enabled = !eink,
                    ) { liquidGlass = it }
                }
            }
            row {
                DetailSwitch(
                    t("悬浮播放条"),
                    t("后台听书时在底部显示细胶囊播放条，关闭不影响后台播放"),
                    showNowPlayingBar,
                ) { showNowPlayingBar = it }
            }
        }
    }
}

/** A little page in light, dark, or both split down a slant; the chosen one ringed. */
@Composable
private fun ModeTile(m: String, on: Boolean) {
    val radius = YY.s(13)
    val ring = YY.s(4.5f)
    val tint = YY.tint
    Box(
        Modifier.fillMaxWidth()
            .then(if (on) Modifier.border(YY.s(2.5f), tint.accentSoft, RoundedCornerShape(radius + ring)).padding(YY.s(2.5f))
                .border(2.dp, tint.accent, RoundedCornerShape(radius + YY.s(2f))).padding(YY.s(2f)) else Modifier.padding(ring))
            .height(YY.s(74)).clip(RoundedCornerShape(radius)).border(0.5.dp, YY.c.line, RoundedCornerShape(radius)),
    ) {
        androidx.compose.foundation.Canvas(Modifier.matchParentSize()) {
            fun page(bg: Color, bar: Color, title: Color) {
                drawRect(bg)
                val left = 11.dp.toPx(); val top = 13.dp.toPx(); val w = size.width - left * 2
                drawRoundRect(title, androidx.compose.ui.geometry.Offset(left, top), androidx.compose.ui.geometry.Size(w * 0.55f, 7.dp.toPx()), androidx.compose.ui.geometry.CornerRadius(3.dp.toPx()))
                drawRoundRect(bar, androidx.compose.ui.geometry.Offset(left, top + 15.dp.toPx()), androidx.compose.ui.geometry.Size(w, 9.dp.toPx()), androidx.compose.ui.geometry.CornerRadius(3.dp.toPx()))
                drawRoundRect(bar, androidx.compose.ui.geometry.Offset(left, top + 29.dp.toPx()), androidx.compose.ui.geometry.Size(w, 9.dp.toPx()), androidx.compose.ui.geometry.CornerRadius(3.dp.toPx()))
            }
            val light = Triple(Color(0xFFF6F5F3), Color.White, Color(0xBF2A2B2E))
            val dark = Triple(Color(0xFF101112), Color(0xFF1B1C1E), Color(0xBFEDEDEE))
            when (m) {
                Appearance.LIGHT -> page(light.first, light.second, light.third)
                Appearance.DARK -> page(dark.first, dark.second, dark.third)
                else -> {
                    page(light.first, light.second, light.third)
                    // The dark half: right of a line leaning 20° off upright.
                    val lean = size.height * kotlin.math.tan(Math.PI / 9).toFloat() / 2
                    val path = androidx.compose.ui.graphics.Path().apply {
                        moveTo(size.width / 2 + lean, 0f); lineTo(size.width, 0f); lineTo(size.width, size.height); lineTo(size.width / 2 - lean, size.height); close()
                    }
                    clipPath(path) { page(dark.first, dark.second, dark.third) }
                }
            }
        }
    }
}

// MARK: 关于

@Composable
private fun About(push: (MePage) -> Unit) {
    YYPage {
        val open = androidx.compose.ui.platform.LocalUriHandler.current
        val starGold = if (YY.dark) Color(0xFFF0B43C) else Color(0xFFE5A020)
        val starBorder = if (YY.dark) Color(0x24FFFFFF) else Color(0xFFD4D0C8)
        Column(Modifier.fillMaxWidth().padding(top = YY.s(24)), horizontalAlignment = Alignment.CenterHorizontally) {
            Image(
                painter = painterResource(R.drawable.about_brand_mark),
                contentDescription = null,
                modifier = Modifier.size(YY.s(64)),
            )
            Text(t("语阅"), style = YY.font(17f, FontWeight.Bold), color = YY.c.t1, modifier = Modifier.padding(top = YY.s(10)))
            Text(t("版本 %@", "${BuildConfig.VERSION_NAME} (${BuildConfig.VERSION_CODE})"), style = YY.font(10f, tnum = true), color = YY.c.t3)
            Text(t("免费，书库与笔记留在本地，没有账号与广告。"), style = YY.font(12.5f, FontWeight.SemiBold), color = YY.c.t1, modifier = Modifier.padding(top = YY.s(22), bottom = YY.s(14)))
            Row(
                modifier = Modifier
                    .padding(bottom = YY.s(24))
                    .shadow(if (YY.dark) 0.dp else 3.dp, CircleShape, ambientColor = Color(0x14191612), spotColor = Color(0x14191612))
                    .clip(CircleShape)
                    .background(YY.c.card, CircleShape)
                    .border(0.5.dp, starBorder, CircleShape)
                    .clickable { open.openUri("https://github.com/inokoru/yuyue") }
                    .padding(horizontal = YY.s(14), vertical = YY.s(7)),
                horizontalArrangement = Arrangement.spacedBy(YY.s(6)),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                Icon(Icons.starFill, contentDescription = null, tint = starGold, modifier = Modifier.size(YY.s(13)))
                Text(t("给语阅点个 Star"), style = YY.font(12f, FontWeight.Medium), color = YY.c.t1)
                Icon(Icons.external, contentDescription = null, tint = YY.c.t3, modifier = Modifier.size(YY.s(11.5f)))
            }
        }
        YYGroup {
            if (app.yuyue.update.Updates.enabled) row {
                val update = app.yuyue.update.Updates
                YYRow(t("检查更新"), Icons.arrowDownCircle, if (update.showsBadge) update.offer?.display else null, chevron = true, trailing = {
                    if (update.showsBadge) Box(Modifier.size(8.dp).clip(CircleShape).background(YY.c.danger))
                }) { push(MePage.Update) }
            }
            row { YYRow(t("更新日志"), Icons.docText, BuildConfig.VERSION_NAME, chevron = true) { push(MePage.Changelog) } }
            row { YYRow(t("开源许可"), Icons.code, chevron = true) { push(MePage.Licences) } }
            row { YYRow(t("隐私说明"), Icons.shieldCheck, t("书库仅存本机 · 可关匿名统计"), chevron = true) { push(MePage.Privacy) } }
        }
        Spacer(Modifier.height(YY.s(12)))
        var analyticsEnabled by rememberPref(app.yuyue.analytics.AirTraffic.PREF_KEY, true)
        YYGroup {
            row {
                DetailSwitch(
                    t("匿名使用统计"),
                    t("仅记录功能使用形态，不关联身份，绝不收集书名、笔记或搜索词"),
                    analyticsEnabled,
                ) {
                    analyticsEnabled = it
                    app.yuyue.analytics.AirTraffic.setEnabled(it)
                }
            }
        }
        Spacer(Modifier.height(YY.s(12)))
        YYGroup {
            row { YYRow(t("作者"), Icons.person, "nowtin", chevron = true) { open.openUri("https://github.com/nowtin") } }
            row { YYRow(t("源代码"), Icons.link, "GitHub", chevron = true) { open.openUri("https://github.com/inokoru/yuyue") } }
            row { YYRow(t("问题与建议"), Icons.feedback, t("前往 GitHub 反馈"), chevron = true) { open.openUri("https://github.com/inokoru/yuyue/issues") } }
        }
        Box(Modifier.fillMaxWidth().padding(top = YY.s(96), bottom = YY.s(40)), contentAlignment = Alignment.Center) { PencilSignature() }
    }
}

@Composable
private fun TextPage(text: String) {
    YYPage {
        Text(
            text, style = YY.font(11.5f).copy(lineHeight = YY.sp(19.5f)), color = YY.c.t1,
            modifier = Modifier.padding(top = YY.s(10)).fillMaxWidth().background(YY.c.card, RoundedCornerShape(YY.s(16))).padding(YY.s(14)),
        )
        Spacer(Modifier.height(20.dp))
    }
}

private val PRIVACY: String
    get() = t("语阅没有账号、没有广告，也不做跨应用追踪。你的书、进度、笔记、划线和搜索词都只留在本地设备。") + "\n\n" +
        t("匿名使用统计：默认开启，仅记录功能使用形态（如导入格式、界面浏览、朗读与音频功能使用），不关联个人身份，绝不收集书名、作者、文件名、笔记、划线、搜索词、网址或邮箱；随时可以在「我的 › 关于」关闭。") + "\n\n" +
        t("书籍、进度、笔记和生词均保存在本机。开启同步时，数据仅在你的设备与自行选择的网盘（WebDAV、Google Drive 或 S3 对象存储）之间传输，语阅不会经过或存储你的数据。") + "\n\n" +
        t("百度在线语音与微软 Edge 语音会将当前朗读的句子发送至对应语音服务；主动使用在线多引擎翻译时，仅将选中文本发往所选翻译引擎；试听页每日名句按需拉取一言接口；书伴、自行配置的云端语音和笔记导出仅在你启用并填写个人密钥时联网，提问、朗读文本或笔记直接发往你选择的服务商；密钥仅加密保存在本机。") + "\n\n" +
        t("本地模型与声音包：对齐模型、离线语音模型、开源字体和内置声音包会在你需要时从 GitHub Releases、魔搭（ModelScope）或 Hugging Face 下载，运行全在这台设备上完成，原文与录音不出本机。") + "\n\n" +
        t("问题反馈：只有在你主动提交反馈时才会联网，正文和截图仅发给开发者，不会公开，也不收集邮箱。") + "\n\n" +
        t("检查更新：从 GitHub 下载安装的版本每天从 GitHub 取一个小文件，看有没有新版本，不带任何关于你和设备的信息；在我的 › 关于 › 检查更新里能关掉。App Store 和 Google Play 的版本不查，由商店更新。")

private val LICENCES: String
    get() = t("语阅用到了这些开源项目，感谢它们的作者：") + "\n\n" +
        "UniFFI (MPL-2.0) · rusqlite / SQLite (MIT / Public Domain) · serde, serde_json, regex, encoding_rs, chardetng, zip, html5ever, roxmltree, ICU4X, blake3, percent-encoding, thiserror, aho-corasick, base64, flate2, getrandom, lewton, markup5ever_rcdom, ripemd (MIT / Apache-2.0) · rars, rust-lzo1x (MIT) · foliate-js (MIT) · zhconv (GPL-2.0-or-later) · OpenCC dictionaries (Apache-2.0) · ECDICT (MIT) · pinyin, pypinyin (MIT) · ONNX Runtime, transcribe.cpp / ggml (MIT) · OkHttp, JNA (Apache-2.0) · AndroidX, Jetpack Compose, Media3, kotlinx.coroutines, Haze, AndroidLiquidGlass / Backdrop (Apache-2.0) · Sparkle (MIT) · PdfPig (Apache-2.0) · Simple Icons (CC0 1.0) · Kokoro-82M-v1.1-zh (Apache-2.0) · Cohere Transcribe 2.0 Nano / Full (Apache-2.0) · Silero VAD v6.2 (MIT) · NVIDIA Sortformer v2.1 (NVIDIA Open Model License)" + "\n\n" +
        t("完整的许可文本随源代码一起发布。")

@Composable
private fun TickedTextSizeSlider(
    selectedIndex: Int,
    dimmed: Boolean = false,
    onSelect: (Int) -> Unit,
) {
    val count = Appearance.TEXT_SCALE_STOPS.size
    val clampedIdx = selectedIndex.coerceIn(0, count - 1)
    val haptic = LocalHapticFeedback.current
    val currentOnSelect = rememberUpdatedState(onSelect)
    val currentIdx = rememberUpdatedState(clampedIdx)
    val currentDimmed = rememberUpdatedState(dimmed)
    val accent = YY.tint.fill
    val lineColor = YY.c.line
    val knobFill = if (YY.dark) Color(0xFFEBEBEB) else Color.White
    val defaultLabel = t("标准")

    Row(
        modifier = Modifier.fillMaxWidth(),
        verticalAlignment = Alignment.Top,
        horizontalArrangement = Arrangement.spacedBy(YY.s(10)),
    ) {
        Box(Modifier.height(20.dp), contentAlignment = Alignment.Center) {
            Text("A", fontSize = 11.sp, fontWeight = FontWeight.Medium, color = YY.c.t3)
        }
        BoxWithConstraints(
            modifier = Modifier
                .weight(1f)
                .height(34.dp)
                .alpha(if (dimmed) 0.62f else 1f)
                .pointerInput(count) {
                    val insetPx = 10.dp.toPx()
                    val usablePx = (this.size.width - insetPx * 2f).coerceAtLeast(1f)
                    detectTapOrDragStop(count, insetPx, usablePx) { next ->
                        if (next != currentIdx.value || currentDimmed.value) {
                            haptic.performHapticFeedback(HapticFeedbackType.TextHandleMove)
                            currentOnSelect.value(next)
                        }
                    }
                },
        ) {
            val insetDp = 10.dp
            val usableDp = (maxWidth - insetDp * 2).coerceAtLeast(1.dp)
            val defaultX = insetDp + usableDp * (Appearance.DEFAULT_STOP_INDEX.toFloat() / (count - 1).coerceAtLeast(1))

            Canvas(Modifier.fillMaxWidth().height(20.dp)) {
                val insetPx = 10.dp.toPx()
                val usablePx = (this.size.width - insetPx * 2f).coerceAtLeast(1f)
                val stepPx = usablePx / (count - 1).coerceAtLeast(1)
                val cy = 10.dp.toPx()
                val activeX = insetPx + stepPx * clampedIdx

                drawRoundRect(
                    color = lineColor,
                    topLeft = Offset(insetPx, cy - 1.5.dp.toPx()),
                    size = Size(usablePx, 3.dp.toPx()),
                    cornerRadius = CornerRadius(1.5.dp.toPx()),
                )
                if (activeX > insetPx) {
                    drawRoundRect(
                        color = accent,
                        topLeft = Offset(insetPx, cy - 1.5.dp.toPx()),
                        size = Size(activeX - insetPx, 3.dp.toPx()),
                        cornerRadius = CornerRadius(1.5.dp.toPx()),
                    )
                }
                for (i in 0 until count) {
                    val tx = insetPx + stepPx * i
                    val th = if (i == Appearance.DEFAULT_STOP_INDEX) 11.dp.toPx() else 9.dp.toPx()
                    val tw = 2.5.dp.toPx()
                    drawRoundRect(
                        color = if (i <= clampedIdx) accent else lineColor,
                        topLeft = Offset(tx - tw / 2f, cy - th / 2f),
                        size = Size(tw, th),
                        cornerRadius = CornerRadius(tw / 2f),
                    )
                }
                val r = 8.dp.toPx()
                drawCircle(color = knobFill, radius = r, center = Offset(activeX, cy))
                drawCircle(
                    color = accent,
                    radius = r - 1.dp.toPx(),
                    center = Offset(activeX, cy),
                    style = Stroke(width = 2.dp.toPx()),
                )
            }
            Text(
                text = defaultLabel,
                fontSize = 10.sp,
                fontWeight = if (clampedIdx == Appearance.DEFAULT_STOP_INDEX) FontWeight.Medium else FontWeight.Normal,
                color = if (clampedIdx == Appearance.DEFAULT_STOP_INDEX) YY.c.t2 else YY.c.t3,
                modifier = Modifier.padding(top = 20.dp, start = (defaultX - 12.dp).coerceAtLeast(0.dp)),
                maxLines = 1,
            )
        }
        Box(Modifier.height(20.dp), contentAlignment = Alignment.Center) {
            Text("A", fontSize = 16.sp, fontWeight = FontWeight.Medium, color = YY.c.t2)
        }
    }
}

private suspend fun PointerInputScope.detectTapOrDragStop(
    count: Int,
    insetPx: Float,
    usablePx: Float,
    onStop: (Int) -> Unit,
) {
    fun xToStop(x: Float): Int {
        val frac = ((x - insetPx) / usablePx).coerceIn(0f, 1f)
        return (frac * (count - 1)).roundToInt().coerceIn(0, count - 1)
    }
    awaitEachGesture {
        val down = awaitPointerEvent().changes.firstOrNull { it.pressed } ?: return@awaitEachGesture
        onStop(xToStop(down.position.x))
        while (true) {
            val event = awaitPointerEvent()
            val drag = event.changes.firstOrNull { it.id == down.id } ?: break
            if (!drag.pressed) break
            if (kotlin.math.abs(drag.position.x - down.position.x) > 4f) {
                drag.consume()
            }
            onStop(xToStop(drag.position.x))
        }
    }
}

private val CURATED_CUSTOM_TINTS = listOf(
    "#3B6EA5",
    "#7A46AD",
    "#B8600E",
    "#C2473A",
    "#157980",
    "#2A2B2E",
)

@Composable
private fun CustomTintColorDialog(
    initialHex: String,
    onDismiss: () -> Unit,
    onPick: (String) -> Unit,
) {
    fun hexToHsv(hex: String): FloatArray {
        val h = hex.trim().removePrefix("#")
        val v = h.toLongOrNull(16) ?: 0x3B6EA5L
        val arr = FloatArray(3)
        android.graphics.Color.RGBToHSV(
            ((v shr 16) and 0xFF).toInt(),
            ((v shr 8) and 0xFF).toInt(),
            (v and 0xFF).toInt(),
            arr,
        )
        return arr
    }

    val startHex = remember(initialHex) {
        if (isCustomTint(initialHex)) initialHex.trim().uppercase() else Appearance.DEFAULT_CUSTOM_TINT_HEX
    }
    val hsvInit = remember(startHex) { hexToHsv(startHex) }
    var hue by remember { mutableFloatStateOf(hsvInit[0]) }
    var sat by remember { mutableFloatStateOf(hsvInit[1].coerceIn(0f, 1f)) }
    var bri by remember { mutableFloatStateOf(hsvInit[2].coerceIn(0.12f, 1f)) }
    var hexText by remember { mutableStateOf(startHex) }

    fun currentHex(): String {
        val c = android.graphics.Color.HSVToColor(floatArrayOf(hue, sat, bri))
        return "#%06X".format(c and 0xFFFFFF)
    }

    fun applyHex(hex: String) {
        val norm = hex.trim().let { if (it.startsWith("#")) it else "#$it" }.uppercase()
        hexText = norm
        if (isCustomTint(norm)) {
            val hsv = hexToHsv(norm)
            hue = hsv[0]
            sat = hsv[1]
            bri = hsv[2].coerceIn(0.12f, 1f)
        }
    }

    val activeHex = remember(hexText) {
        val norm = hexText.trim().let { if (it.startsWith("#")) it else "#$it" }.uppercase()
        if (isCustomTint(norm)) norm else currentHex()
    }
    val preview = remember(activeHex) { resolveTintPalette(activeHex) }
    val sliderAccent = tintHexColor(if (YY.dark) preview.dark.fill else preview.light.fill)

    AlertDialog(
        onDismissRequest = onDismiss,
        containerColor = YY.c.card,
        title = { Text(t("自定义主题色"), style = YY.font(14f, FontWeight.Bold), color = YY.c.t1) },
        text = {
            Column(verticalArrangement = Arrangement.spacedBy(10.dp)) {
                Row(horizontalArrangement = Arrangement.spacedBy(8.dp), modifier = Modifier.fillMaxWidth()) {
                    TintPreviewTile(
                        label = t("浅色"),
                        bg = Color(0xFFF8F5F0),
                        card = Color.White,
                        textColor = Color(0xFF2A2B2E),
                        accent = tintHexColor(preview.light.accent),
                        fill = tintHexColor(preview.light.fill),
                        soft = tintHexColor(preview.light.soft),
                        buttonInk = tintHexColor(preview.light.buttonInk),
                        buttonStroke = tintHexColor(preview.light.buttonStroke),
                        modifier = Modifier.weight(1f),
                    )
                    TintPreviewTile(
                        label = t("深色"),
                        bg = Color(0xFF1A1613),
                        card = Color(0xFF1B1C1E),
                        textColor = Color(0xFFEDEDEE),
                        accent = tintHexColor(preview.dark.accent),
                        fill = tintHexColor(preview.dark.fill),
                        soft = tintHexColor(preview.dark.soft),
                        buttonInk = tintHexColor(preview.dark.buttonInk),
                        buttonStroke = tintHexColor(preview.dark.buttonStroke).copy(alpha = 0.44f),
                        modifier = Modifier.weight(1f),
                    )
                }

                Row(
                    modifier = Modifier.fillMaxWidth(),
                    horizontalArrangement = Arrangement.SpaceBetween,
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    for (hex in CURATED_CUSTOM_TINTS) {
                        val on = activeHex.equals(hex, ignoreCase = true)
                        val dot = tintHexColor(hex)
                        Box(
                            Modifier
                                .size(28.dp)
                                .border(2.dp, if (on) dot else Color.Transparent, CircleShape)
                                .padding(3.dp)
                                .clip(CircleShape)
                                .background(dot)
                                .clickable { applyHex(hex) },
                        )
                    }
                }

                Column(verticalArrangement = Arrangement.spacedBy(2.dp)) {
                    Text(t("色相"), style = YY.font(10.5f), color = YY.c.t2)
                    Slider(
                        value = hue,
                        onValueChange = { hue = it; hexText = currentHex() },
                        valueRange = 0f..360f,
                        colors = SliderDefaults.colors(thumbColor = sliderAccent, activeTrackColor = sliderAccent),
                    )
                    Text(t("饱和度"), style = YY.font(10.5f), color = YY.c.t2)
                    Slider(
                        value = sat,
                        onValueChange = { sat = it; hexText = currentHex() },
                        valueRange = 0f..1f,
                        colors = SliderDefaults.colors(thumbColor = sliderAccent, activeTrackColor = sliderAccent),
                    )
                    Text(t("明度"), style = YY.font(10.5f), color = YY.c.t2)
                    Slider(
                        value = bri,
                        onValueChange = { bri = it; hexText = currentHex() },
                        valueRange = 0.12f..1f,
                        colors = SliderDefaults.colors(thumbColor = sliderAccent, activeTrackColor = sliderAccent),
                    )
                }

                OutlinedTextField(
                    value = hexText,
                    onValueChange = { raw ->
                        val cleaned = raw.trim().take(7).uppercase()
                        hexText = cleaned
                        val normalized = if (cleaned.startsWith("#")) cleaned else "#$cleaned"
                        if (isCustomTint(normalized)) {
                            val hsv = hexToHsv(normalized)
                            hue = hsv[0]
                            sat = hsv[1]
                            bri = hsv[2].coerceIn(0.12f, 1f)
                        }
                    },
                    label = { Text("HEX") },
                    singleLine = true,
                    modifier = Modifier.fillMaxWidth(),
                )
            }
        },
        confirmButton = {
            TextButton(onClick = { onPick(activeHex) }) {
                Text(t("确定"), color = sliderAccent, fontWeight = FontWeight.SemiBold)
            }
        },
        dismissButton = {
            TextButton(onClick = onDismiss) { Text(t("取消"), color = YY.c.t2) }
        },
    )
}

@Composable
private fun TintPreviewTile(
    label: String,
    bg: Color,
    card: Color,
    textColor: Color,
    accent: Color,
    fill: Color,
    soft: Color,
    buttonInk: Color,
    buttonStroke: Color,
    modifier: Modifier = Modifier,
) {
    Column(
        modifier = modifier
            .clip(RoundedCornerShape(10.dp))
            .background(bg)
            .border(0.5.dp, buttonStroke.copy(alpha = 0.5f), RoundedCornerShape(10.dp))
            .padding(8.dp),
        verticalArrangement = Arrangement.spacedBy(7.dp),
    ) {
        Row(
            modifier = Modifier.fillMaxWidth(),
            horizontalArrangement = Arrangement.SpaceBetween,
            verticalAlignment = Alignment.CenterVertically,
        ) {
            Text(label, style = YY.font(9.5f, FontWeight.Medium), color = textColor.copy(alpha = 0.72f))
            Box(
                Modifier
                    .width(24.dp)
                    .height(14.dp)
                    .clip(CircleShape)
                    .background(fill)
                    .padding(2.dp),
                contentAlignment = Alignment.CenterEnd,
            ) {
                Box(Modifier.size(10.dp).clip(CircleShape).background(Color.White))
            }
        }
        Row(
            modifier = Modifier.fillMaxWidth(),
            horizontalArrangement = Arrangement.spacedBy(6.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            Box(
                Modifier
                    .clip(RoundedCornerShape(6.dp))
                    .background(card)
                    .border(1.dp, buttonStroke, RoundedCornerShape(6.dp))
                    .padding(horizontal = 7.dp, vertical = 2.dp),
            ) {
                Text(t("预览"), style = YY.font(9.5f, FontWeight.SemiBold), color = buttonInk)
            }
            Box(
                Modifier
                    .weight(1f)
                    .height(4.dp)
                    .clip(CircleShape)
                    .background(soft),
            ) {
                Box(Modifier.fillMaxWidth(0.68f).fillMaxHeight().clip(CircleShape).background(accent))
            }
        }
    }
}
