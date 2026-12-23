package app.yuyue.reader

import androidx.compose.foundation.ExperimentalFoundationApi
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.combinedClickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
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
import androidx.compose.ui.draw.clip
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import app.yuyue.companion.BookCompanion
import app.yuyue.companion.Companion
import app.yuyue.companion.CompanionConfig
import app.yuyue.companion.CompanionUsage
import app.yuyue.design.Icons
import app.yuyue.design.Prefs
import app.yuyue.design.YY
import app.yuyue.library.Library
import app.yuyue.t
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import uniffi.yuyue_core.BookFormat
import uniffi.yuyue_core.ChapterSummaryPromptPlan
import uniffi.yuyue_core.ChapterSummaryRecord
import uniffi.yuyue_core.ChapterSummarySource
import uniffi.yuyue_core.SectionKind
import java.util.UUID

/** Global reading preference controlling whether chapter-top summary headnotes appear at the start
 *  of chapters. Turning this off hides the headnote across every chapter and every book while
 *  keeping generated summaries intact in the TOC "摘要" tab and Book Companion. */
object ChapterSummaryPrefs {
    const val SHOW_AT_TOP_KEY = "reader.chapterSummaryAtTop"

    var version by mutableIntStateOf(0)
        private set

    val showAtTop: Boolean
        get() = if (Prefs.isReady) Prefs.bool(SHOW_AT_TOP_KEY, true) else true

    fun setShowAtTop(enabled: Boolean) {
        if (Prefs.isReady) Prefs.set(SHOW_AT_TOP_KEY, enabled)
        version++
    }
}

/** Snapshot pushed into `window.yy.setChapterSummary(...)` for a single section WebView. */
data class ChapterSummaryHeadnoteState(
    val enabled: Boolean,
    val text: String?,
    val loading: Boolean,
    val collapsed: Boolean,
    val error: String?,
) {
    fun toJson(): String {
        fun quote(s: String?): String {
            if (s == null) return "null"
            val sb = StringBuilder(s.length + 2)
            sb.append('"')
            for (ch in s) {
                when (ch) {
                    '"' -> sb.append("\\\"")
                    '\\' -> sb.append("\\\\")
                    '\b' -> sb.append("\\b")
                    '\u000C' -> sb.append("\\f")
                    '\n' -> sb.append("\\n")
                    '\r' -> sb.append("\\r")
                    '\t' -> sb.append("\\t")
                    else -> if (ch.code < 0x20) sb.append(String.format("\\u%04x", ch.code)) else sb.append(ch)
                }
            }
            sb.append('"')
            return sb.toString()
        }
        return "{\"enabled\":$enabled,\"text\":${quote(text)},\"loading\":$loading,\"collapsed\":$collapsed,\"error\":${quote(error)}}"
    }
}

/** Manages CRDT-synced per-chapter AI summaries for an open book on Android: loading from Rust core,
 *  streaming single-chapter or batch generation via the configured Companion LLM, deletion, and
 *  synchronizing chapter-top headnotes with [ReaderPager]. */
class ChapterSummaryController(private val model: ReaderModel) {
    var records by mutableStateOf<Map<Int, ChapterSummaryRecord>>(emptyMap())
        private set
    var generatingSection by mutableStateOf<Int?>(null)
        private set
    var streamingText by mutableStateOf("")
        private set
    var errors by mutableStateOf<Map<Int, String>>(emptyMap())
        private set
    var collapsedSections by mutableStateOf<Set<Int>>(emptySet())
        private set
    var batchActive by mutableStateOf(false)
        private set
    var batchCompleted by mutableIntStateOf(0)
        private set
    var batchTotal by mutableIntStateOf(0)
        private set

    private var activeJob: Job? = null
    private var batchJob: Job? = null
    private var loadJob: Job? = null
    private var generationID: String = UUID.randomUUID().toString()
    private var lastStreamPushMs: Long = 0L

    val isSupported: Boolean
        get() {
            val format = model.detail?.summary?.format ?: return false
            return format != BookFormat.PDF && format != BookFormat.PODCAST && format != BookFormat.AUDIO
        }

    fun load() {
        loadJob?.cancel()
        loadJob = null
        if (!isSupported) {
            records = emptyMap()
            return
        }
        val core = model.core
        val bookID = model.bookID
        val lang = BookCompanion.currentUILang()
        loadJob = model.library.scope.launch {
            val list = withContext(Dispatchers.IO) {
                runCatching { core.chapterSummaries(bookID, lang) }.getOrNull()
            }
            loadJob = null
            if (list != null) {
                records = list.associateBy { it.section.toInt() }
                syncPager()
            }
        }
    }

    fun record(section: Int): ChapterSummaryRecord? = records[section]

    fun state(section: Int): ChapterSummaryHeadnoteState {
        if (!isSupported || !ChapterSummaryPrefs.showAtTop) {
            return ChapterSummaryHeadnoteState(false, null, false, false, null)
        }
        val detail = model.detail
        if (detail != null && detail.sections.getOrNull(section)?.kind != SectionKind.TEXT) {
            return ChapterSummaryHeadnoteState(false, null, false, false, null)
        }
        if (generatingSection == section) {
            val live = streamingText.trim()
            return ChapterSummaryHeadnoteState(
                enabled = true,
                text = live.ifEmpty { null },
                loading = true,
                collapsed = false,
                error = null,
            )
        }
        errors[section]?.let { err ->
            return ChapterSummaryHeadnoteState(true, null, false, false, err)
        }
        records[section]?.let { rec ->
            return ChapterSummaryHeadnoteState(
                enabled = true,
                text = rec.summary,
                loading = false,
                collapsed = collapsedSections.contains(section),
                error = null,
            )
        }
        return ChapterSummaryHeadnoteState(true, null, false, false, null)
    }

    fun syncPager() {
        model.pager.refreshChapterSummaries()
    }

    fun setShowAtTop(enabled: Boolean) {
        ChapterSummaryPrefs.setShowAtTop(enabled)
        syncPager()
    }

    fun handleWebAction(action: String, section: Int) {
        when (action) {
            "generate", "regenerate" -> generate(section)
            "delete" -> delete(section)
            "collapse" -> {
                errors = errors - section
                collapsedSections = collapsedSections + section
                model.pager.refreshChapterSummary(section)
            }
            "expand" -> {
                collapsedSections = collapsedSections - section
                model.pager.refreshChapterSummary(section)
            }
            "hideAll" -> {
                setShowAtTop(false)
                model.show(
                    Library.Toast(
                        icon = Library.Toast.Icon.Check,
                        title = t("已隐藏所有章首摘要"),
                        detail = t("可在「设置 › 阅读」重新开启"),
                    )
                )
            }
            "cancel" -> cancelAll()
        }
    }

    fun generate(section: Int) {
        if (!isSupported) return
        cancelAll()
        val id = generationID
        activeJob = model.library.scope.launch {
            runGeneration(section, id)
        }
    }

    fun fillMissing(chapters: List<TocChapter>) {
        if (!isSupported) return
        cancelAll()
        batchActive = true
        batchCompleted = 0
        batchTotal = 0
        val id = generationID
        batchJob = model.library.scope.launch {
            try {
                loadJob?.join()
                if (generationID != id) return@launch
                val seen = HashSet<Int>()
                val targets = chapters.mapNotNull { ch ->
                    if (ch.isBoilerplate) return@mapNotNull null
                    val sec = ch.item.section.toInt()
                    if (!seen.add(sec)) return@mapNotNull null
                    val detail = model.detail
                    if (detail != null && detail.sections.getOrNull(sec)?.kind != SectionKind.TEXT) return@mapNotNull null
                    if (records[sec] != null) return@mapNotNull null
                    sec
                }
                batchTotal = targets.size
                for (sec in targets) {
                    if (generationID != id) break
                    val ok = runGeneration(sec, id)
                    if (generationID != id) break
                    if (ok) {
                        batchCompleted += 1
                    } else if (CompanionConfig.current?.isReady != true) {
                        break
                    }
                }
                if (generationID == id && batchCompleted > 0) {
                    model.show(
                        Library.Toast(
                            icon = Library.Toast.Icon.Check,
                            title = t("已生成 %lld 章摘要", batchCompleted),
                            detail = "",
                        )
                    )
                }
            } finally {
                if (generationID == id) {
                    batchActive = false
                    batchJob = null
                    generatingSection = null
                    streamingText = ""
                    syncPager()
                }
            }
        }
    }

    fun delete(section: Int) {
        if (generatingSection == section) cancelAll()
        model.library.scope.launch {
            val result = withContext(Dispatchers.IO) {
                runCatching { model.core.deleteChapterSummary(model.bookID, section.toUInt()) }
            }
            result.onSuccess {
                records = records - section
                if (loadJob != null) load()
                errors = errors - section
                collapsedSections = collapsedSections - section
                model.pager.refreshChapterSummary(section)
                model.show(Library.Toast(Library.Toast.Icon.Delete, t("已移除本章摘要"), ""))
            }.onFailure { err ->
                errors = errors + (section to (err.message?.takeIf { it.isNotBlank() } ?: t("移除摘要失败，请稍后重试")))
                model.pager.refreshChapterSummary(section)
            }
        }
    }

    fun close() {
        loadJob?.cancel()
        loadJob = null
        cancelAll()
    }

    fun cancelAll() {
        generationID = UUID.randomUUID().toString()
        batchJob?.cancel()
        batchJob = null
        activeJob?.cancel()
        activeJob = null
        val prev = generatingSection
        batchActive = false
        generatingSection = null
        streamingText = ""
        if (prev != null) {
            model.pager.refreshChapterSummary(prev)
        } else {
            syncPager()
        }
    }

    private suspend fun runGeneration(section: Int, id: String): Boolean {
        if (generationID != id) return false
        val config = CompanionConfig.current
        if (config == null || !config.isReady) {
            errors = errors + (section to t("尚未配置 AI 模型，请先前往「我的 › 书伴」添加服务商"))
            collapsedSections = collapsedSections - section
            model.pager.refreshChapterSummary(section)
            return false
        }

        val uiLang = BookCompanion.currentUILang()
        val plan: ChapterSummaryPromptPlan? = try {
            withContext(Dispatchers.IO) {
                model.core.companionPrepareChapterSummary(model.bookID, section.toUInt(), false, uiLang)
            }
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            errors = errors + (section to (e.message?.takeIf { it.isNotBlank() } ?: t("读取本章正文失败，请稍后重试")))
            collapsedSections = collapsedSections - section
            model.pager.refreshChapterSummary(section)
            return false
        }

        if (generationID != id) return false
        if (plan == null) {
            errors = errors + (section to t("本章暂无可总结的正文"))
            collapsedSections = collapsedSections - section
            model.pager.refreshChapterSummary(section)
            return false
        }

        errors = errors - section
        collapsedSections = collapsedSections - section
        generatingSection = section
        streamingText = ""
        lastStreamPushMs = 0L
        model.pager.refreshChapterSummary(section)

        val maxTokens = plan.maxOutputTokens.toInt().coerceIn(256, 768)
        return try {
            val raw = app.yuyue.companion.Companion.answer(
                config = config,
                system = plan.systemPrompt,
                prompt = plan.userPrompt,
                maxTokens = maxTokens,
                fast = true,
                source = CompanionUsage.Source.Chat,
                onStream = { partial ->
                    val preview = BookCompanion.streamingPreview(partial).first
                    if (preview.isNotEmpty()) {
                        model.library.scope.launch {
                            if (generationID != id || generatingSection != section) return@launch
                            streamingText = preview
                            val now = android.os.SystemClock.elapsedRealtime()
                            if (now - lastStreamPushMs >= 80L) {
                                lastStreamPushMs = now
                                model.pager.refreshChapterSummary(section)
                            }
                        }
                    }
                },
            )
            if (generationID != id) return false
            val clean = cleanSummaryOutput(raw)
            if (clean.isEmpty()) throw IllegalStateException(t("模型未返回内容，请调整提问方式后重试"))
            val saved = withContext(Dispatchers.IO) {
                model.core.saveChapterSummary(
                    bookId = model.bookID,
                    section = section.toUInt(),
                    summary = clean,
                    source = ChapterSummarySource.AI,
                    revisionDigest = plan.revisionDigest,
                    coveredSpans = plan.coveredSpans,
                    uiLang = uiLang,
                )
            }
            if (generationID != id) return false
            records = records + (section to saved)
            if (loadJob != null) load()
            errors = errors - section
            generatingSection = null
            streamingText = ""
            model.pager.refreshChapterSummary(section)
            true
        } catch (e: CancellationException) {
            if (generationID == id && generatingSection == section) {
                generatingSection = null
                streamingText = ""
                model.pager.refreshChapterSummary(section)
            }
            false
        } catch (e: Exception) {
            if (generationID != id) return false
            if (generatingSection == section) {
                generatingSection = null
                streamingText = ""
            }
            errors = errors + (section to (e.message?.takeIf { it.isNotBlank() } ?: t("请求未能完成，请稍后重试")))
            model.pager.refreshChapterSummary(section)
            false
        }
    }

    companion object {
        private val CODE_FENCE_START = Regex("^```[a-zA-Z]*\\s*")
        private val CODE_FENCE_END = Regex("\\s*```$")
        private val LEAD_PREFIX = Regex(
            "^(?:本章摘要|章节摘要|章節摘要|一句话总结|一句話總結|核心摘要|摘要|Chapter Summary|One-sentence summary|Summary|Overview)\\s*[:：]\\s*",
            RegexOption.IGNORE_CASE,
        )

        fun cleanSummaryOutput(raw: String): String {
            var text = BookCompanion.streamingPreview(raw).first
            if (text.isEmpty()) text = raw.trim()
            text = text.replace(CODE_FENCE_START, "")
            text = text.replace(CODE_FENCE_END, "")
            text = text.replace(LEAD_PREFIX, "")
            return text.trim()
        }

        fun previewLine(summary: String): String {
            val cleaned = cleanSummaryOutput(summary)
            val first = cleaned.lineSequence().map { it.trim() }.firstOrNull { it.isNotEmpty() } ?: cleaned
            return first.replace("**", "")
        }
    }
}

/** Calm paper-and-ink chapter summary index inside Android [TocSheet]. */
@OptIn(ExperimentalFoundationApi::class)
@Composable
fun ChapterSummaryTocView(model: ReaderModel, onJump: () -> Unit) {
    val summaries = model.chapterSummaries
    val items = remember(model.detail) {
        val seen = HashSet<Int>()
        model.tocChapters.filter { ch ->
            if (ch.isBoilerplate) return@filter false
            val sec = ch.item.section.toInt()
            val detail = model.detail
            if (detail != null && detail.sections.getOrNull(sec)?.kind != SectionKind.TEXT) return@filter false
            seen.add(sec)
        }
    }
    val current = model.currentChapter(model.tocChapters)
    val summarizedCount = items.count { summaries.record(it.item.section.toInt()) != null }
    val missingCount = maxOf(0, items.size - summarizedCount)

    if (items.isEmpty()) {
        Box(Modifier.fillMaxSize().padding(top = YY.s(56)), contentAlignment = Alignment.TopCenter) {
            Column(horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(YY.s(6))) {
                Text(t("暂无章节"), style = YY.font(13f, FontWeight.SemiBold), color = YY.c.t2)
                Text(t("这本书没有可总结的正文章节"), style = YY.font(11.5f), color = YY.c.t3)
            }
        }
        return
    }

    val listState = rememberLazyListState()
    LaunchedEffect(current) {
        val idx = items.indexOfFirst { it.id == current }
        if (idx >= 0) listState.scrollToItem(maxOf(0, idx - 2))
    }

    Column(Modifier.fillMaxSize(), verticalArrangement = Arrangement.spacedBy(YY.s(10))) {
        Row(
            Modifier.fillMaxWidth().padding(horizontal = YY.s(16)),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(YY.s(6)),
        ) {
            Icon(Icons.list, contentDescription = null, tint = YY.c.t2, modifier = Modifier.size(13.dp))
            Text(
                text = if (summaries.batchActive) t("生成中 %lld/%lld", summaries.batchCompleted, summaries.batchTotal)
                else t("已生成 %lld / %lld 章", summarizedCount, items.size),
                style = YY.font(11.5f, if (summaries.batchActive) FontWeight.Medium else FontWeight.Normal),
                color = if (summaries.batchActive) YY.c.t2 else YY.c.t3,
            )
            Spacer(Modifier.weight(1f))
            if (summaries.batchActive) {
                Text(
                    t("停止"),
                    style = YY.font(11.5f, FontWeight.Medium),
                    color = YY.c.t2,
                    modifier = Modifier
                        .clip(CircleShape)
                        .combinedClickable(onClick = { summaries.cancelAll() })
                        .padding(horizontal = YY.s(8), vertical = YY.s(3)),
                )
            } else if (missingCount > 0) {
                Text(
                    t("补齐 %lld 章", missingCount),
                    style = YY.font(11.5f, FontWeight.Medium),
                    color = YY.c.t2,
                    modifier = Modifier
                        .clip(CircleShape)
                        .background(YY.c.inset)
                        .combinedClickable(onClick = { summaries.fillMissing(items) })
                        .padding(horizontal = YY.s(9), vertical = YY.s(3)),
                )
            }
        }

        LazyColumn(
            state = listState,
            modifier = Modifier
                .fillMaxSize()
                .padding(horizontal = YY.s(14))
                .padding(bottom = YY.s(16))
                .clip(RoundedCornerShape(YY.s(14)))
                .background(YY.c.card)
                .border(0.5.dp, YY.c.line, RoundedCornerShape(YY.s(14))),
        ) {
            itemsIndexed(items, key = { _, ch -> ch.id }) { index, ch ->
                if (index > 0) HorizontalDivider(color = YY.c.line, thickness = 0.5.dp, modifier = Modifier.padding(horizontal = YY.s(12)))
                val sec = ch.item.section.toInt()
                val isCurrent = ch.id == current
                val title = ChapterTitle(ch.title)
                val record = summaries.record(sec)
                val isGenerating = summaries.generatingSection == sec
                val error = summaries.errors[sec]
                var menuOpen by remember(ch.id) { mutableStateOf(false) }

                Box {
                    Column(
                        Modifier
                            .fillMaxWidth()
                            .combinedClickable(
                                onClick = {
                                    model.go(ch.item)
                                    onJump()
                                },
                                onLongClick = { menuOpen = true },
                            )
                            .padding(horizontal = YY.s(12), vertical = YY.s(11)),
                        verticalArrangement = Arrangement.spacedBy(YY.s(5)),
                    ) {
                        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(YY.s(5))) {
                            title.number?.let { num ->
                                Text(
                                    num,
                                    style = YY.font(11f, if (isCurrent) FontWeight.SemiBold else FontWeight.Normal),
                                    color = if (isCurrent) YY.tint.accent else YY.c.t3,
                                    maxLines = 1,
                                    overflow = TextOverflow.Ellipsis,
                                )
                            }
                            Text(
                                title.name,
                                style = YY.font(if (isCurrent) 12.5f else 12f, if (isCurrent) FontWeight.SemiBold else FontWeight.Normal),
                                color = if (isCurrent) YY.tint.accent else YY.c.t1,
                                maxLines = 1,
                                overflow = TextOverflow.Ellipsis,
                                modifier = Modifier.weight(1f),
                            )
                            if (isGenerating) {
                                Text(
                                    t("停止"),
                                    style = YY.font(11f),
                                    color = YY.c.t3,
                                    modifier = Modifier
                                        .clip(CircleShape)
                                        .combinedClickable(onClick = { summaries.cancelAll() })
                                        .padding(horizontal = YY.s(6), vertical = YY.s(2)),
                                )
                            } else if (record == null) {
                                Text(
                                    if (error == null) t("生成") else t("重试"),
                                    style = YY.font(11f, FontWeight.Medium),
                                    color = YY.c.t2,
                                    modifier = Modifier
                                        .clip(CircleShape)
                                        .background(YY.c.inset)
                                        .combinedClickable(onClick = { summaries.generate(sec) })
                                        .padding(horizontal = YY.s(8), vertical = YY.s(2)),
                                )
                            }
                        }

                        when {
                            isGenerating -> {
                                val text = if (summaries.streamingText.isNotEmpty()) {
                                    ChapterSummaryController.previewLine(summaries.streamingText)
                                } else {
                                    t("正在梳理本章…")
                                }
                                Text(
                                    text,
                                    style = YY.font(11.5f),
                                    color = if (summaries.streamingText.isNotEmpty()) YY.c.t2 else YY.c.t3,
                                    maxLines = 2,
                                    overflow = TextOverflow.Ellipsis,
                                )
                            }
                            error != null -> {
                                Text(error, style = YY.font(11f), color = YY.c.t3, maxLines = 2, overflow = TextOverflow.Ellipsis)
                            }
                            record != null -> {
                                Text(
                                    ChapterSummaryController.previewLine(record.summary),
                                    style = YY.font(11.5f),
                                    color = YY.c.t2,
                                    maxLines = 2,
                                    overflow = TextOverflow.Ellipsis,
                                )
                            }
                            else -> {
                                Text(
                                    t("约 %lld 分钟 · 暂无摘要", model.minutes(ch)),
                                    style = YY.font(10.5f),
                                    color = YY.c.t3,
                                )
                            }
                        }
                    }

                    DropdownMenu(expanded = menuOpen, onDismissRequest = { menuOpen = false }) {
                        if (record != null) {
                            DropdownMenuItem(
                                text = { Text(t("重写摘要")) },
                                onClick = {
                                    menuOpen = false
                                    summaries.generate(sec)
                                },
                            )
                            DropdownMenuItem(
                                text = { Text(t("移除摘要"), color = YY.c.danger) },
                                onClick = {
                                    menuOpen = false
                                    summaries.delete(sec)
                                },
                            )
                        } else {
                            DropdownMenuItem(
                                text = { Text(t("生成摘要")) },
                                onClick = {
                                    menuOpen = false
                                    summaries.generate(sec)
                                },
                            )
                        }
                    }
                }
            }
        }
    }
}
