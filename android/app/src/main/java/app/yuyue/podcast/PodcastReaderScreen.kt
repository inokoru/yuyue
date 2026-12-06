package app.yuyue.podcast

import android.Manifest
import android.net.Uri
import androidx.activity.compose.BackHandler
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.slideInVertically
import androidx.compose.animation.slideOutVertically
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.navigationBars
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.statusBars
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.layout.windowInsetsPadding
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.selection.selectable
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.Slider
import androidx.compose.material3.SliderDefaults
import androidx.compose.material3.Text
import androidx.compose.material3.rememberModalBottomSheetState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.draw.blur
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.drawBehind
import androidx.compose.ui.draw.shadow
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.SpanStyle
import androidx.compose.ui.text.TextLayoutResult
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.buildAnnotatedString
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.style.TextDecoration
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import app.yuyue.design.Icons
import app.yuyue.design.Prefs
import app.yuyue.design.SyncDialogSystemBars
import app.yuyue.design.YY
import app.yuyue.design.YYMotion
import app.yuyue.design.YYSheetDragHandle
import app.yuyue.design.YYSlider
import app.yuyue.design.pressable
import app.yuyue.library.Library
import app.yuyue.reader.ColorSwatchStrip
import app.yuyue.reader.Dictionary
import app.yuyue.reader.READ_HIGHLIGHT_STYLES
import app.yuyue.reader.ReadHighlightPreviewCard
import app.yuyue.reader.ReadHighlightStyleRow
import app.yuyue.reader.StepModeCapsule
import app.yuyue.reader.WordDefinition
import app.yuyue.reader.detail
import app.yuyue.reader.readHighlightPreviewColors
import app.yuyue.reader.swatchLabel
import app.yuyue.reader.title
import app.yuyue.reader.tokens
import app.yuyue.t
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import uniffi.yuyue_core.MagazineSentence
import uniffi.yuyue_core.Paper
import uniffi.yuyue_core.PodcastEdition
import uniffi.yuyue_core.PodcastInterrupt
import uniffi.yuyue_core.PodcastIssue
import uniffi.yuyue_core.PodcastTrack
import uniffi.yuyue_core.Position
import uniffi.yuyue_core.ReadHighlightStyle
import uniffi.yuyue_core.ReaderSettings
import uniffi.yuyue_core.StepControlInput
import uniffi.yuyue_core.SubtitleWord
import uniffi.yuyue_core.colorPalette
import uniffi.yuyue_core.estimateSubtitleWords
import kotlin.math.abs
import kotlin.math.max
import kotlin.math.min
import kotlin.math.roundToInt

private sealed interface TranscriptBlock {
    data class SkipFold(val index: Int, val reason: String?, val count: Int, val sentences: List<MagazineSentence>) : TranscriptBlock
    data class Turn(val sentence: MagazineSentence, val showSpeaker: Boolean) : TranscriptBlock
}

private data class ActiveVocabCard(
    val word: String,
    val contextSentence: String,
    val definition: WordDefinition?,
    val saved: Boolean,
)

/**
 * Full-screen Audio-Magazine Episode Reader ("访谈书页"):
 * - Top bar (`播客`, `全文 / 精华`, `盲听`, `原声划线`, Clips/Voices drawer) + track bar (`英文原声 / 原声线中文 / 双语助教` when supported).
 * - Performance-isolated transcript `LazyColumn` (never recomposes on 4Hz `hub.currentTime` ticks!).
 * - Word lookup via offline ECDICT (`Dictionary.define`) + `+ 收进生词本` (`core.addWord`).
 * - Book citation anchors (`打开原书 ›`) jumping directly into the e-book section & sentence.
 * - Live microphone cut-in interjection (`语音插话`) with runtime permission, live RMS waveform, and spoken Companion Q&A.
 */
@OptIn(ExperimentalLayoutApi::class, ExperimentalMaterial3Api::class)
@Composable
fun PodcastReaderScreen(
    library: Library,
    issueID: String,
    onClose: () -> Unit,
) {
    val context = LocalContext.current
    val hub = library.podcastHub
    val scope = rememberCoroutineScope()
    val tint = YY.tint

    val issue = hub.issue(issueID)
    if (issue == null) {
        BackHandler(onBack = onClose)
        Box(Modifier.fillMaxSize().background(YY.c.bg), contentAlignment = Alignment.Center) {
            Column(horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(12.dp)) {
                Icon(Icons.headphones, null, tint = YY.c.t3, modifier = Modifier.size(36.dp))
                Text(t("这期节目不在了"), fontSize = 14.sp, color = YY.c.t2)
                PodcastPaperPill(t("返回收听台"), onClick = onClose)
            }
        }
        return
    }

    var edition by remember(issueID) { mutableStateOf(issue.edition) }
    var track by remember(issueID) { mutableStateOf(issue.track) }
    var listenOnly by remember { mutableStateOf(false) }
    var peekedSentenceID by remember { mutableStateOf<String?>(null) }
    var expandedSkipIndices by remember { mutableStateOf(setOf<Int>()) }
    var clipFlash by remember { mutableStateOf(false) }
    var drawerTab by remember { mutableStateOf<PodcastDrawerTab?>(null) }

    var interrupting by remember { mutableStateOf(false) }
    var interruptQuestion by remember { mutableStateOf("") }
    var sendingInterrupt by remember { mutableStateOf(false) }
    var latestInterruptReply by remember { mutableStateOf<PodcastInterrupt?>(null) }

    var vocabCard by remember { mutableStateOf<ActiveVocabCard?>(null) }
    var subtitleMenuOpen by remember { mutableStateOf(false) }
    var listenSheetOpen by remember { mutableStateOf(false) }

    // Unified Reader highlight style + color synced with global ReaderSettings
    var readerSettings by remember { mutableStateOf(runCatching { library.core.readerSettings() }.getOrNull()) }
    val readHighlightStyle = readerSettings?.readHighlight ?: ReadHighlightStyle.TEXT
    val readHighlightColor = readerSettings?.readHighlightColor

    fun updateReadHighlight(edit: (ReaderSettings) -> ReaderSettings) {
        val cur = readerSettings ?: runCatching { library.core.readerSettings() }.getOrNull() ?: return
        val next = edit(cur)
        if (next == cur) return
        readerSettings = next
        runCatching { library.core.setReaderSettings(next) }
    }

    // Shared edge-docked StepModeCapsule preferences (identical to Book Reader)
    var stepGuideSeen by remember { mutableStateOf(Prefs.bool("listen.stepGuideSeen", false)) }
    var stepCapsuleX by remember { mutableFloatStateOf(Prefs.float("listen.stepCapsuleX", 1f)) }
    val paper = (if (YY.dark) Paper.KAMI_NIGHT else Paper.KAMI).tokens

    fun showToast(msg: String) {
        library.note(Library.Toast.Icon.Check, msg, "")
    }

    LaunchedEffect(issueID) {
        hub.fetchRemoteTranscriptIfNeeded(issue)
    }

    val subtitleLauncher = rememberLauncherForActivityResult(ActivityResultContracts.OpenDocument()) { uri: Uri? ->
        if (uri != null) {
            scope.launch {
                val count = hub.importSubtitle(issue.id, uri)
                if (count > 0) {
                    showToast(t("已导入字幕（共 %lld 句），支持逐字逐行跟读", count))
                } else if (hub.lastNotice != null) {
                    showToast(hub.lastNotice!!)
                }
            }
        }
    }

    DisposableEffect(issueID) {
        onDispose {
            hub.stopVoiceInterrupt()
            hub.stopSpeakingInterruptAnswer()
        }
    }

    fun closeInterrupt(rewind: Boolean = true) {
        interrupting = false
        latestInterruptReply = null
        hub.endInterruptSession(rewindOnResume = rewind)
    }

    BackHandler {
        when {
            vocabCard != null -> vocabCard = null
            drawerTab != null -> drawerTab = null
            interrupting -> closeInterrupt()
            else -> onClose()
        }
    }

    val allSentences = hub.sentences(issueID)
    val highlightIDs = hub.highlightSet(issueID)
    val interrupts = hub.interrupts(issueID)
    val supportsTrack = hub.supportsTrackSwitch(issue)
    val isActiveIssue = hub.activeIssueID == issueID

    val shownSentences = remember(allSentences, edition, highlightIDs) {
        if (edition == PodcastEdition.HIGHLIGHTS && highlightIDs.isNotEmpty()) {
            allSentences.filter { it.id in highlightIDs }
        } else {
            allSentences
        }
    }

    val blocks = remember(shownSentences, expandedSkipIndices) {
        buildList {
            var i = 0
            var foldIdx = 0
            var prevSpeaker: String? = null
            while (i < shownSentences.size) {
                val s = shownSentences[i]
                if (s.skipReason != null) {
                    val start = i
                    val reason = s.skipReason
                    while (i < shownSentences.size && shownSentences[i].skipReason != null) i++
                    val group = shownSentences.subList(start, i)
                    val currentFold = foldIdx++
                    if (currentFold in expandedSkipIndices) {
                        for (item in group) {
                            val sp = item.speaker?.trim()?.takeIf { it.isNotEmpty() }
                            add(TranscriptBlock.Turn(item, sp != null && sp != prevSpeaker))
                            prevSpeaker = sp
                        }
                    } else {
                        add(TranscriptBlock.SkipFold(currentFold, reason, group.size, group))
                    }
                } else {
                    val sp = s.speaker?.trim()?.takeIf { it.isNotEmpty() }
                    add(TranscriptBlock.Turn(s, sp != null && sp != prevSpeaker))
                    prevSpeaker = sp
                    i++
                }
            }
        }
    }

    // Active sentence ID WITHOUT reading 4Hz `hub.currentTime`!
    val currentActiveSentenceID = remember(isActiveIssue, hub.activeSentenceID, shownSentences, issue.positionSec) {
        val spoken = shownSentences.filter { it.skipReason == null }
        if (isActiveIssue && hub.activeSentenceID != null) {
            hub.activeSentenceID
        } else {
            val pos = issue.positionSec
            spoken.firstOrNull { pos >= it.t0 && pos <= it.t1 }?.id
                ?: spoken.lastOrNull { pos >= it.t0 }?.id
                ?: spoken.firstOrNull()?.id
        }
    }

    val listState = rememberLazyListState()
    LaunchedEffect(currentActiveSentenceID, hub.isPlaying) {
        if (!isActiveIssue || !hub.isPlaying || listState.isScrollInProgress) return@LaunchedEffect
        val targetID = currentActiveSentenceID ?: return@LaunchedEffect
        val idx = blocks.indexOfFirst { (it as? TranscriptBlock.Turn)?.sentence?.id == targetID }
        if (idx >= 0) {
            // +1 accounts for the editorial header item at index 0
            val itemIndex = idx + 1
            val visible = listState.layoutInfo.visibleItemsInfo.map { it.index }
            if (itemIndex !in visible) {
                runCatching { listState.animateScrollToItem(max(0, itemIndex - 1)) }
            }
        }
    }

    val micPermissionLauncher = rememberLauncherForActivityResult(ActivityResultContracts.RequestPermission()) { granted ->
        if (granted) {
            hub.startVoiceInterrupt { partial -> interruptQuestion = partial }
        } else {
            showToast(t("需要麦克风权限才能语音插话，你也可以直接打字提问"))
        }
    }

    Box(Modifier.fillMaxSize().background(YY.c.bg)) {
        Column(Modifier.fillMaxSize()) {
            // 1. Top Bar + Track Bar
            Column(
                modifier = Modifier
                    .fillMaxWidth()
                    .background(YY.c.bg)
                    .windowInsetsPadding(WindowInsets.statusBars),
            ) {
                Row(
                    modifier = Modifier
                        .fillMaxWidth()
                        .padding(horizontal = 14.dp, vertical = 10.dp),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                ) {
                    Row(
                        modifier = Modifier
                            .clip(RoundedCornerShape(8.dp))
                            .clickable(onClick = onClose)
                            .padding(horizontal = 4.dp, vertical = 5.dp),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(3.dp),
                    ) {
                        Icon(Icons.chevronLeft, t("返回"), tint = YY.c.t2, modifier = Modifier.size(18.dp))
                        Text(t("播客"), fontSize = 13.5.sp, fontWeight = FontWeight.Medium, color = YY.c.t2)
                    }

                    Spacer(Modifier.weight(1f))

                    if (highlightIDs.isNotEmpty()) {
                        PodcastPaperPill(
                            title = if (edition == PodcastEdition.HIGHLIGHTS) t("精华") else t("全文"),
                            accent = edition == PodcastEdition.HIGHLIGHTS,
                            height = 26.dp,
                            horizontalPadding = 10.dp,
                        ) {
                            val next = if (edition == PodcastEdition.FULL) PodcastEdition.HIGHLIGHTS else PodcastEdition.FULL
                            edition = next
                            hub.setViewMode(issue.id, next, track)
                        }
                    }

                    // Subtitle menu (import .srt/.vtt/.lrc/.json or on-device transcribe)
                    Box {
                        val subBusy = hub.isTranscribingIssueID == issue.id || hub.fetchingTranscriptIssueID == issue.id
                        val hasAudio = !issue.localAudioPath.isNullOrBlank() || !issue.audioUrl.isNullOrBlank()
                        PodcastPaperPill(
                            title = if (subBusy) t("字幕中…") else t("字幕"),
                            accent = subBusy,
                            height = 26.dp,
                            horizontalPadding = 9.dp,
                        ) { subtitleMenuOpen = true }
                        DropdownMenu(subtitleMenuOpen, { subtitleMenuOpen = false }, containerColor = YY.c.card, shape = RoundedCornerShape(14.dp)) {
                            DropdownMenuItem(
                                text = { Text(t("导入字幕文件（SRT / VTT / LRC / JSON）"), color = YY.c.t1, fontSize = 13.sp) },
                                onClick = {
                                    subtitleMenuOpen = false
                                    subtitleLauncher.launch(arrayOf("*/*"))
                                },
                            )
                            if (hasAudio) {
                                if (hub.isTranscribingIssueID == issue.id) {
                                    DropdownMenuItem(
                                        text = { Text(t("取消本机生成字幕"), color = YY.c.danger, fontSize = 13.sp) },
                                        onClick = {
                                            subtitleMenuOpen = false
                                            hub.cancelTranscription()
                                            showToast(t("已取消生成字幕"))
                                        },
                                    )
                                } else {
                                    DropdownMenuItem(
                                        text = {
                                            Text(
                                                if (shownSentences.isEmpty()) t("本机生成逐字字幕") else t("重新本机生成逐字字幕"),
                                                color = YY.c.t1,
                                                fontSize = 13.sp,
                                            )
                                        },
                                        onClick = {
                                            subtitleMenuOpen = false
                                            scope.launch {
                                                hub.transcribeOnDevice(issue.id)
                                                hub.lastNotice?.let(::showToast)
                                            }
                                        },
                                    )
                                }
                            }
                            if (!issue.transcriptUrl.isNullOrBlank()) {
                                DropdownMenuItem(
                                    text = { Text(t("拉取节目官方字幕"), color = YY.c.t1, fontSize = 13.sp) },
                                    onClick = {
                                        subtitleMenuOpen = false
                                        scope.launch {
                                            hub.fetchRemoteTranscript(issue.id, issue.transcriptUrl!!, issue.transcriptMime ?: issue.transcriptUrl!!)
                                            hub.lastNotice?.let(::showToast)
                                        }
                                    },
                                )
                            }
                        }
                    }

                    PodcastCircleIconButton(
                        icon = Icons.list,
                        label = t("原声书摘与声音卡"),
                        size = 28.dp,
                        iconSize = 15.dp,
                    ) {
                        drawerTab = PodcastDrawerTab.Clips
                    }
                }

                HorizontalDivider(color = YY.c.line, thickness = 0.5.dp)

                // Track / Fidelity Sub-Bar (shown only for bilingual track switch, studio badge, or missing transcript)
                if (supportsTrack || shownSentences.isEmpty() || issue.studioKind != null) {
                    Row(
                        modifier = Modifier
                            .fillMaxWidth()
                            .background(YY.c.card)
                            .padding(horizontal = 14.dp, vertical = 7.dp),
                        verticalAlignment = Alignment.CenterVertically,
                    ) {
                        if (supportsTrack) {
                            PodcastTrackSegmentedControl(track, issue.language) { newTrack ->
                                track = newTrack
                                vocabCard = null
                                hub.setViewMode(issue.id, edition, newTrack)
                                hub.issue(issue.id)?.let { hub.setTrack(newTrack, it) }
                                showToast(t("同句无缝切换：%@", PodcastFormat.trackLabel(newTrack, issue.language)))
                            }
                            Spacer(Modifier.weight(1f))
                        } else {
                            val accentNote = when {
                                issue.studioKind != null -> "${issue.studioKind!!.title} · ${t("防剧透锁")}"
                                else -> t("原声播放中")
                            }
                            Text(accentNote, fontSize = 11.5.sp, fontWeight = FontWeight.SemiBold, color = tint.accent)
                            Spacer(Modifier.weight(1f))
                        }

                        if (shownSentences.isEmpty() && (!issue.localAudioPath.isNullOrBlank() || !issue.audioUrl.isNullOrBlank())) {
                            val transcribing = hub.isTranscribingIssueID == issue.id
                            PodcastPaperPill(
                                title = if (transcribing) t("生成中…") else t("本机生成字幕"),
                                icon = Icons.waveform,
                                accent = true,
                                enabled = !transcribing,
                                height = 24.dp,
                                horizontalPadding = 9.dp,
                            ) {
                                scope.launch {
                                    hub.transcribeOnDevice(issue.id)
                                    hub.lastNotice?.let(::showToast)
                                }
                            }
                        } else if (shownSentences.isEmpty()) {
                            Text(
                                if (issue.studioKind != null) t("防剧透锁生效") else t("可导入字幕文件"),
                                fontSize = 11.sp,
                                color = YY.c.t3,
                            )
                        }
                    }
                    HorizontalDivider(color = YY.c.line, thickness = 0.5.dp)
                }
            }

            // 2. Editorial Magazine Sheet (`LazyColumn`)
            LazyColumn(
                state = listState,
                modifier = Modifier.weight(1f).fillMaxWidth(),
                contentPadding = PaddingValues(start = 18.dp, end = 18.dp, top = 20.dp, bottom = 36.dp),
            ) {
                // Header item
                item(key = "header") {
                    Column(Modifier.fillMaxWidth().widthIn(max = 650.dp)) {
                        Row(
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(8.dp),
                            modifier = Modifier.padding(bottom = 10.dp),
                        ) {
                            PodcastShowMark(
                                title = if (issue.studioKind != null) t("书房电台") else issue.showTitle,
                                artworkURL = issue.artworkUrl,
                                isStudio = issue.studioKind != null,
                                size = 20.dp,
                            )
                            Text(
                                issue.showTitle,
                                fontSize = 12.sp,
                                color = YY.c.t3,
                                maxLines = 1,
                                overflow = TextOverflow.Ellipsis,
                                modifier = Modifier.weight(1f, fill = false),
                            )
                            Text("·", fontSize = 12.sp, color = YY.c.t3, maxLines = 1)
                            Text(PodcastFormat.compactDuration(issue.durationSec), fontSize = 12.sp, color = YY.c.t3, style = YY.tnum, maxLines = 1)
                        }

                        Text(
                            issue.title,
                            fontFamily = YY.serif,
                            fontWeight = FontWeight.Medium,
                            fontSize = 23.sp,
                            lineHeight = 31.sp,
                            color = YY.c.t1,
                        )

                        if (issue.chapters.isNotEmpty()) {
                            Row(
                                modifier = Modifier
                                    .padding(top = 12.dp)
                                    .fillMaxWidth()
                                    .horizontalScroll(rememberScrollState()),
                                horizontalArrangement = Arrangement.spacedBy(6.dp),
                            ) {
                                for (ch in issue.chapters) {
                                    PodcastPaperPill(
                                        title = "${PodcastFormat.clock(ch.startSec)} ${ch.title}",
                                        height = 25.dp,
                                        horizontalPadding = 10.dp,
                                    ) {
                                        hub.start(issue, from = ch.startSec)
                                    }
                                }
                            }
                        }

                        HorizontalDivider(
                            color = YY.c.line,
                            thickness = 0.5.dp,
                            modifier = Modifier.padding(top = 16.dp, bottom = 14.dp),
                        )

                        if (hub.isTranscribingIssueID == issue.id && shownSentences.isNotEmpty()) {
                            Row(
                                modifier = Modifier
                                    .fillMaxWidth()
                                    .padding(bottom = 12.dp)
                                    .clip(RoundedCornerShape(10.dp))
                                    .background(tint.accentSoft)
                                    .border(0.5.dp, tint.accent.copy(alpha = 0.25f), RoundedCornerShape(10.dp))
                                    .padding(horizontal = 12.dp, vertical = 8.dp),
                                verticalAlignment = Alignment.CenterVertically,
                                horizontalArrangement = Arrangement.spacedBy(8.dp),
                            ) {
                                CircularProgressIndicator(Modifier.size(14.dp), strokeWidth = 2.dp, color = tint.accent)
                                Text(
                                    hub.transcribeStatus ?: t("正在本机识别逐字字幕…"),
                                    fontSize = 12.sp,
                                    color = tint.accent,
                                    modifier = Modifier.weight(1f),
                                )
                                PodcastPaperPill(t("取消"), height = 24.dp, horizontalPadding = 9.dp) {
                                    hub.cancelTranscription()
                                }
                            }
                        }

                        if (shownSentences.isEmpty()) {
                            L0ShownotesView(
                                library = library,
                                issue = issue,
                                onImportSubtitle = { subtitleLauncher.launch(arrayOf("*/*")) },
                                onNotice = ::showToast,
                            )
                        }
                    }
                }

                // Transcript blocks
                itemsIndexed(
                    items = blocks,
                    key = { _, b ->
                        when (b) {
                            is TranscriptBlock.SkipFold -> "fold-${b.index}"
                            is TranscriptBlock.Turn -> b.sentence.id
                        }
                    }
                ) { _, block ->
                    when (block) {
                        is TranscriptBlock.SkipFold -> {
                            Row(
                                modifier = Modifier
                                    .padding(vertical = 8.dp)
                                    .fillMaxWidth()
                                    .clip(RoundedCornerShape(10.dp))
                                    .background(YY.c.inset)
                                    .border(0.5.dp, YY.c.line, RoundedCornerShape(10.dp))
                                    .clickable { expandedSkipIndices = expandedSkipIndices + block.index }
                                    .padding(horizontal = 12.dp, vertical = 8.dp),
                                verticalAlignment = Alignment.CenterVertically,
                            ) {
                                Text(
                                    t("已静默折叠 %lld 段%@ · 展开", block.count, PodcastFormat.skipReasonLabel(block.reason)),
                                    fontSize = 12.sp,
                                    color = YY.c.t3,
                                )
                            }
                        }

                        is TranscriptBlock.Turn -> {
                            val s = block.sentence
                            val isCurrent = currentActiveSentenceID == s.id
                            val blurred = listenOnly && !isCurrent && peekedSentenceID != s.id
                            val turnInterrupts = remember(interrupts, s.t0, s.t1) {
                                interrupts.filter { it.atSec >= s.t0 - 0.5 && it.atSec <= s.t1 + 0.5 }
                            }

                            TranscriptTurnItem(
                                sentence = s,
                                track = track,
                                language = issue.language,
                                showSpeaker = block.showSpeaker,
                                isActive = isCurrent,
                                isActiveIssue = isActiveIssue,
                                fallbackTime = issue.positionSec,
                                currentTimeProvider = { hub.currentTime },
                                isBlurred = blurred,
                                readHighlightStyle = readHighlightStyle,
                                readHighlightColor = readHighlightColor,
                                paper = paper,
                                interrupts = turnInterrupts,
                                onTapSentence = { atSec ->
                                    if (blurred) {
                                        peekedSentenceID = s.id
                                    } else {
                                        hub.jumpToSentence(issue, s, atSec ?: s.t0)
                                    }
                                },
                                onOpenBook = { bookId, sec, sen ->
                                    val book = library.book(bookId)
                                    if (book != null && book.available) {
                                        onClose()
                                        library.open(bookId, Position(sec ?: 0u, sen ?: 0u))
                                    } else {
                                        showToast(t("原书《%@》不在当前设备书架上", s.bookTitle ?: ""))
                                    }
                                },
                                onLookupWord = { rawWord ->
                                    scope.launch {
                                        val def = Dictionary.define(context, rawWord)
                                        val head = def?.headword ?: rawWord.lowercase().trim('\'', '’', '.', ',', '?', '!')
                                        val already = runCatching {
                                            library.core.words().any { it.word.equals(head, ignoreCase = true) && !it.known }
                                        }.getOrDefault(false)
                                        vocabCard = ActiveVocabCard(head, s.textOrig, def, already)
                                    }
                                },
                            )
                        }
                    }
                }
            }

            // 3. Performance-Isolated Bottom Slim Player Dock (opens Book-Reader-style PodcastListenSheet)
            PodcastReaderPlayerDock(
                library = library,
                issue = issue,
                hasSentences = shownSentences.isNotEmpty(),
                listenOnly = listenOnly,
                onOpenListenSheet = { listenSheetOpen = true },
                clipFlash = clipFlash,
                onClipCurrentMoment = {
                    scope.launch {
                        if (!isActiveIssue) {
                            hub.start(issue, from = issue.positionSec)
                            hub.pause()
                        }
                        if (hub.markCurrentMoment() != null) {
                            clipFlash = true
                            showToast(t("已记下原声书摘"))
                            delay(1400)
                            clipFlash = false
                        }
                    }
                },
                onStartInterrupt = {
                    interrupting = true
                    hub.beginInterruptSession()
                },
            )
        }

        // Unified Book Reader StepModeCapsule (draggable Liquid Glass edge capsule for `逐句模式`)
        if (!interrupting && shownSentences.isNotEmpty() && hub.stepMode) {
            StepModeCapsule(
                paper = paper,
                playing = isActiveIssue && hub.isPlaying,
                showsGuide = !stepGuideSeen,
                xRatio = stepCapsuleX,
                onDockSideChange = {
                    stepCapsuleX = it
                    Prefs.set("listen.stepCapsuleX", it)
                },
                onPrevious = { hub.handleStepControl(StepControlInput.PREVIOUS, issue) },
                onPlayPause = { hub.handleStepControl(StepControlInput.PLAY_PAUSE, issue) },
                onNext = { hub.handleStepControl(StepControlInput.NEXT, issue) },
                onReplay = { hub.handleStepControl(StepControlInput.REPLAY_CURRENT, issue) },
                onExpandChrome = { listenSheetOpen = true },
                onDismissGuide = {
                    stepGuideSeen = true
                    Prefs.set("listen.stepGuideSeen", true)
                },
            )
        }

        // Inline Vocabulary Lookup Card
        val reduceMotion = YYMotion.isReduceMotion()
        AnimatedVisibility(
            visible = vocabCard != null,
            modifier = Modifier
                .align(Alignment.BottomCenter)
                .padding(horizontal = 16.dp, vertical = 92.dp),
            enter = if (reduceMotion) fadeIn(YYMotion.quick()) else fadeIn(YYMotion.quick()) + slideInVertically(YYMotion.quick()) { it / 3 },
            exit = if (reduceMotion) fadeOut(YYMotion.exit()) else fadeOut(YYMotion.exit()) + slideOutVertically(YYMotion.exit()) { it / 3 },
        ) {
            vocabCard?.let { card ->
                PodcastStationeryCard(
                    modifier = Modifier.widthIn(max = 400.dp),
                    cornerRadius = 15.dp,
                ) {
                    Column(Modifier.padding(14.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                            Text(card.word, fontFamily = YY.serif, fontWeight = FontWeight.Bold, fontSize = 18.sp, color = YY.c.t1)
                            card.definition?.phonetic?.let { ph ->
                                Text(ph, fontSize = 12.5.sp, color = YY.c.t3)
                            }
                            Spacer(Modifier.weight(1f))
                            PodcastCircleIconButton(Icons.close, t("关闭"), size = 26.dp, iconSize = 13.dp) {
                                vocabCard = null
                            }
                        }
                        Text(
                            card.definition?.lines?.joinToString("\n") ?: t("词典中暂无离线释义，仍可收进生词本"),
                            fontSize = 13.sp,
                            lineHeight = 19.sp,
                            color = YY.c.t2,
                        )
                        Row(verticalAlignment = Alignment.CenterVertically) {
                            Text(t("播客语境点词"), fontSize = 11.sp, color = YY.c.t3)
                            Spacer(Modifier.weight(1f))
                            PodcastPaperPill(
                                title = if (card.saved) t("已在生词本") else t("+ 收进生词本"),
                                accent = !card.saved,
                                enabled = !card.saved,
                                height = 26.dp,
                            ) {
                                runCatching {
                                    library.core.addWord(
                                        card.word,
                                        card.definition?.phonetic,
                                        card.definition?.line,
                                        issue.bookIds.firstOrNull() ?: "podcast:${issue.id}",
                                        0u,
                                        0u,
                                        card.contextSentence.take(180),
                                    )
                                }
                                library.notesChanged()
                                vocabCard = card.copy(saved = true)
                                showToast(t("已把「%@」收进生词本", card.word))
                            }
                        }
                    }
                }
            }
        }

    }

    if (listenSheetOpen) {
        PodcastListenSheet(
            library = library,
            issue = issue,
            hasSentences = shownSentences.isNotEmpty(),
            listenOnly = listenOnly,
            readHighlightStyle = readHighlightStyle,
            readHighlightColor = readHighlightColor,
            paper = paper,
            onUpdateHighlight = ::updateReadHighlight,
            onToggleStepMode = { on ->
                hub.setStepMode(on, issue.id)
            },
            onToggleListenOnly = {
                listenOnly = !listenOnly
                peekedSentenceID = null
            },
            onDismiss = { listenSheetOpen = false },
        )
    }

    if (interrupting) {
        ModalBottomSheet(
            onDismissRequest = { closeInterrupt(rewind = true) },
            sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true),
            containerColor = YY.c.card,
            shape = RoundedCornerShape(topStart = 20.dp, topEnd = 20.dp),
            dragHandle = null,
        ) {
            SyncDialogSystemBars()
            PodcastInterruptSheetCard(
                library = library,
                issue = issue,
                question = interruptQuestion,
                onQuestionChange = { interruptQuestion = it },
                sending = sendingInterrupt,
                latestReply = latestInterruptReply,
                onMicTap = {
                    if (hub.isListeningInterrupt) {
                        hub.stopVoiceInterrupt()
                    } else if (hub.hasMicPermission()) {
                        hub.startVoiceInterrupt { partial -> interruptQuestion = partial }
                    } else {
                        micPermissionLauncher.launch(Manifest.permission.RECORD_AUDIO)
                    }
                },
                onSend = {
                    val q = interruptQuestion.trim()
                    if (q.isNotEmpty() && !sendingInterrupt) {
                        sendingInterrupt = true
                        scope.launch {
                            val reply = hub.submitInterrupt(issue, q, speakAnswer = true)
                            latestInterruptReply = reply
                            sendingInterrupt = false
                            interruptQuestion = ""
                        }
                    }
                },
                onResume = { closeInterrupt(rewind = true) },
            )
        }
    }

    drawerTab?.let { initialTab ->
        PodcastDrawerSheet(
            library = library,
            initialTab = initialTab,
            onOpenIssue = { targetId ->
                drawerTab = null
                if (targetId != issue.id) {
                    hub.requestedOpenIssueID = targetId
                }
            },
            onDismiss = { drawerTab = null },
        )
    }
}

@Composable
private fun L0ShownotesView(
    library: Library,
    issue: PodcastIssue,
    onImportSubtitle: () -> Unit,
    onNotice: (String) -> Unit,
) {
    val hub = library.podcastHub
    val scope = rememberCoroutineScope()
    val body = issue.shownotes.ifBlank { issue.summary }
    val hasAudio = !issue.localAudioPath.isNullOrBlank() || !issue.audioUrl.isNullOrBlank()
    val busy = hub.isTranscribingIssueID == issue.id
    val fetching = hub.fetchingTranscriptIssueID == issue.id
    Column(verticalArrangement = Arrangement.spacedBy(14.dp)) {
        if (busy || fetching) {
            Row(
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(8.dp),
            ) {
                CircularProgressIndicator(Modifier.size(14.dp), strokeWidth = 2.dp, color = YY.tint.accent)
                Text(
                    if (busy) (hub.transcribeStatus ?: t("正在本机识别逐字字幕…")) else t("正在拉取节目官方字幕…"),
                    fontSize = 12.sp,
                    color = YY.tint.accent,
                )
            }
        } else if (hub.lastNotice != null) {
            Text(hub.lastNotice!!, fontSize = 12.sp, color = YY.tint.accent)
        }
        PodcastStationeryCard(cornerRadius = 14.dp) {
            Column(Modifier.padding(16.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
                Text(
                    t("原声播放中 · 字幕尚未就绪"),
                    fontSize = 13.sp,
                    fontWeight = FontWeight.SemiBold,
                    color = YY.c.t1,
                )
                Text(
                    body.ifBlank { t("可导入外部字幕文件（SRT / VTT / LRC / JSON），或用 SenseVoice 本机离线生成逐字字幕并逐字逐行跟读。") },
                    fontFamily = YY.serif,
                    fontSize = 14.5.sp,
                    lineHeight = 23.sp,
                    color = YY.c.t2,
                )
                Row(horizontalArrangement = Arrangement.spacedBy(8.dp), verticalAlignment = Alignment.CenterVertically) {
                    PodcastPaperPill(
                        title = t("导入字幕"),
                        height = 28.dp,
                        onClick = onImportSubtitle,
                    )
                    if (hasAudio) {
                        if (busy) {
                            PodcastPaperPill(
                                title = t("取消"),
                                height = 28.dp,
                            ) {
                                hub.cancelTranscription()
                                onNotice(t("已取消生成字幕"))
                            }
                        } else {
                            PodcastPaperPill(
                                title = t("本机生成字幕"),
                                icon = Icons.waveform,
                                accent = true,
                                height = 28.dp,
                            ) {
                                scope.launch {
                                    hub.transcribeOnDevice(issue.id)
                                    hub.lastNotice?.let(onNotice)
                                }
                            }
                        }
                    }
                }
            }
        }
    }
}

private fun resolveSubtitleWords(text: String, sentence: MagazineSentence): List<SubtitleWord> {
    if (text == sentence.textOrig && sentence.words.isNotEmpty()) return sentence.words
    if (sentence.t1 > sentence.t0 && text.isNotEmpty()) return estimateSubtitleWords(text, sentence.t0, sentence.t1)
    return emptyList()
}

private fun activeWordIndexAt(words: List<SubtitleWord>, time: Double, sentenceT0: Double): Int? {
    if (words.isEmpty()) return null
    if (time < max(0.0, sentenceT0 - 0.05)) return -1
    var chosen = 0
    for (i in words.indices) {
        if (time >= words[i].t0 - 0.02) chosen = i else break
    }
    val last = words.last()
    if (time > last.t1 + 0.08) return words.size
    return chosen
}

private fun wordSeekTimeForOffset(offset: Int, words: List<SubtitleWord>): Double? {
    if (words.isEmpty()) return null
    val exact = words.firstOrNull { offset >= it.startU16.toInt() && offset < it.endU16.toInt() }
    if (exact != null) return exact.t0
    return words.minByOrNull { abs(it.startU16.toInt() - offset) }?.t0
}

/**
 * Isolated recomposition scope for 15Hz word-by-word highlighting inside ONLY the single active
 * sentence row. Inactive rows never read `currentTimeProvider`.
 */
@Composable
private fun FollowAlongSentenceText(
    text: String,
    words: List<SubtitleWord>,
    sentenceT0: Double,
    isActiveRow: Boolean,
    isActiveIssue: Boolean,
    fallbackTime: Double,
    currentTimeProvider: () -> Double,
    isBlurred: Boolean,
    readHighlightStyle: ReadHighlightStyle,
    readHighlightColor: String?,
    paper: app.yuyue.design.YYPaper,
    fontSizeSp: Float,
    lineHeightSp: Float,
    onTapAtTime: (Double?) -> Unit,
) {
    val textPrimary = YY.c.t1
    val isDark = YY.dark
    val (hlFg, hlBg) = remember(readHighlightColor, isDark, readHighlightStyle, paper) {
        readHighlightPreviewColors(readHighlightColor, isDark, readHighlightStyle, paper)
    }
    val hasCustomColor = !readHighlightColor.isNullOrBlank()

    val activeIdx = if (isActiveRow && !isBlurred) {
        val live = if (isActiveIssue) currentTimeProvider() else fallbackTime
        activeWordIndexAt(words, live, sentenceT0)
    } else null

    val spokenEnd = remember(text, words, activeIdx) {
        if (activeIdx == null || words.isEmpty() || activeIdx < 0) 0
        else if (activeIdx >= words.size) text.length
        else words[activeIdx].endU16.toInt().coerceIn(0, text.length)
    }

    val annotated = remember(text, words, activeIdx, readHighlightStyle, hlFg, hlBg, hasCustomColor, textPrimary) {
        if (activeIdx == null || words.isEmpty() || activeIdx < 0) {
            null
        } else {
            val total = text.length
            val doneAll = activeIdx >= words.size
            val lo = if (doneAll) total else words[activeIdx].startU16.toInt().coerceIn(0, total)
            val hi = if (doneAll) total else words[activeIdx].endU16.toInt().coerceIn(lo, total)

            buildAnnotatedString {
                append(text)
                addStyle(SpanStyle(color = textPrimary), 0, total)
                when (readHighlightStyle) {
                    ReadHighlightStyle.TEXT -> {
                        if (hi > 0) addStyle(SpanStyle(color = hlFg), 0, hi)
                    }
                    ReadHighlightStyle.FILL -> {
                        if (hi > 0) addStyle(SpanStyle(color = textPrimary, background = hlBg), 0, hi)
                    }
                    ReadHighlightStyle.SWEEP -> {
                        val trailBg = hlBg.copy(alpha = hlBg.alpha * 0.62f)
                        if (lo > 0) addStyle(SpanStyle(color = textPrimary, background = trailBg), 0, lo)
                        if (hi > lo) addStyle(SpanStyle(color = textPrimary, background = hlBg), lo, hi)
                    }
                    ReadHighlightStyle.FOCUS -> {
                        val focusBg = hlBg.copy(alpha = hlBg.alpha * 0.72f)
                        val focusFg = if (hasCustomColor) hlFg else textPrimary
                        if (hi > 0) addStyle(SpanStyle(color = focusFg, background = focusBg, fontWeight = FontWeight.Medium), 0, hi)
                    }
                    ReadHighlightStyle.LINE -> {
                        // Spoken ink underline is rendered smoothly via `drawBehind` below.
                    }
                }
            }
        }
    }

    var layoutResult by remember(text) { mutableStateOf<TextLayoutResult?>(null) }
    val latestOnTap by rememberUpdatedState(onTapAtTime)
    val tapMod = Modifier
        .drawBehind {
            if (readHighlightStyle != ReadHighlightStyle.LINE || spokenEnd <= 0 || text.isEmpty()) return@drawBehind
            val layout = layoutResult ?: return@drawBehind
            val clampedEnd = spokenEnd.coerceAtMost(text.length)
            val endCharIdx = (clampedEnd - 1).coerceIn(0, text.length - 1)
            val startLine = layout.getLineForOffset(0)
            val endLine = layout.getLineForOffset(endCharIdx)
            val strokePx = 2.dp.toPx()
            for (line in startLine..endLine) {
                val lineStart = layout.getLineStart(line)
                val lineEndExclusive = layout.getLineEnd(line, visibleEnd = true)
                val segStart = max(0, lineStart)
                val segEnd = min(clampedEnd, lineEndExclusive)
                if (segEnd <= segStart || segStart >= text.length) continue
                val left = layout.getBoundingBox(segStart).left
                val right = layout.getBoundingBox((segEnd - 1).coerceIn(segStart, text.length - 1)).right
                val y = layout.getLineBottom(line) - strokePx * 0.5f
                if (right > left) {
                    drawLine(
                        color = hlFg,
                        start = Offset(left, y),
                        end = Offset(right, y),
                        strokeWidth = strokePx,
                        cap = StrokeCap.Round,
                    )
                }
            }
        }
        .pointerInput(text, words) {
            detectTapGestures { pos ->
                val targetTime = layoutResult?.let { layout ->
                    val charIdx = layout.getOffsetForPosition(pos)
                    wordSeekTimeForOffset(charIdx, words)
                }
                latestOnTap(targetTime)
            }
        }

    if (annotated != null) {
        Text(
            text = annotated,
            fontFamily = YY.serif,
            fontSize = fontSizeSp.sp,
            lineHeight = lineHeightSp.sp,
            onTextLayout = { layoutResult = it },
            modifier = tapMod,
        )
    } else {
        Text(
            text = text,
            fontFamily = YY.serif,
            fontSize = fontSizeSp.sp,
            lineHeight = lineHeightSp.sp,
            color = YY.c.t1,
            onTextLayout = { layoutResult = it },
            modifier = tapMod,
        )
    }
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun TranscriptTurnItem(
    sentence: MagazineSentence,
    track: PodcastTrack,
    language: String,
    showSpeaker: Boolean,
    isActive: Boolean,
    isActiveIssue: Boolean,
    fallbackTime: Double,
    currentTimeProvider: () -> Double,
    isBlurred: Boolean,
    readHighlightStyle: ReadHighlightStyle,
    readHighlightColor: String?,
    paper: app.yuyue.design.YYPaper,
    interrupts: List<PodcastInterrupt>,
    onTapSentence: (Double?) -> Unit,
    onOpenBook: (String, UInt?, UInt?) -> Unit,
    onLookupWord: (String) -> Unit,
) {
    val tint = YY.tint
    val bg = if (isActive) tint.accentSoft.copy(alpha = if (YY.dark) 0.55f else 0.72f) else Color.Transparent

    // Extract candidate English vocabulary words (length >= 6) for 1-tap lookup pills when active
    val englishWords = remember(sentence.textOrig, language, isActive) {
        if (!isActive || !language.lowercase().startsWith("en")) emptyList()
        else Regex("[A-Za-z][A-Za-z'-]{5,}")
            .findAll(sentence.textOrig)
            .map { it.value }
            .distinctBy { it.lowercase() }
            .take(5)
            .toList()
    }

    val mainText = when (track) {
        PodcastTrack.DUB -> sentence.textTrans?.takeIf { it.isNotBlank() } ?: sentence.textOrig
        PodcastTrack.ORIGINAL, PodcastTrack.COACH -> sentence.textOrig
    }
    val words = remember(sentence.id, mainText, sentence.words, sentence.t0, sentence.t1) {
        resolveSubtitleWords(mainText, sentence)
    }

    Column(
        modifier = Modifier
            .fillMaxWidth()
            .widthIn(max = 650.dp)
            .clip(RoundedCornerShape(11.dp))
            .background(bg)
            .clickable { onTapSentence(null) }
            .padding(horizontal = 10.dp, vertical = 9.dp),
    ) {
        Row(horizontalArrangement = Arrangement.spacedBy(12.dp), verticalAlignment = Alignment.Top) {
            Text(
                PodcastFormat.clock(sentence.t0),
                fontSize = 11.sp,
                fontWeight = if (isActive) FontWeight.SemiBold else FontWeight.Normal,
                color = if (isActive) tint.accent else YY.c.t3,
                style = YY.tnum,
                modifier = Modifier.width(40.dp).padding(top = 3.dp),
            )

            Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(5.dp)) {
                if (showSpeaker && !sentence.speaker.isNullOrBlank()) {
                    Text(
                        sentence.speaker!!,
                        fontSize = 11.5.sp,
                        fontWeight = FontWeight.SemiBold,
                        color = if (isActive) tint.accent else YY.c.t2,
                    )
                }

                val blurMod = when {
                    isBlurred -> Modifier.blur(7.dp).alpha(0.35f)
                    readHighlightStyle == ReadHighlightStyle.FOCUS && !isActive -> Modifier.alpha(0.36f)
                    else -> Modifier
                }
                Column(blurMod, verticalArrangement = Arrangement.spacedBy(4.dp)) {
                    FollowAlongSentenceText(
                        text = mainText,
                        words = words,
                        sentenceT0 = sentence.t0,
                        isActiveRow = isActive,
                        isActiveIssue = isActiveIssue,
                        fallbackTime = fallbackTime,
                        currentTimeProvider = currentTimeProvider,
                        isBlurred = isBlurred,
                        readHighlightStyle = readHighlightStyle,
                        readHighlightColor = readHighlightColor,
                        paper = paper,
                        fontSizeSp = if (track == PodcastTrack.COACH) 15.5f else 16f,
                        lineHeightSp = if (track == PodcastTrack.COACH) 24f else 25f,
                        onTapAtTime = onTapSentence,
                    )
                    if (track == PodcastTrack.COACH) {
                        sentence.textTrans?.takeIf { it.isNotBlank() && it != sentence.textOrig }?.let { zh ->
                            Text(zh, fontSize = 13.5.sp, lineHeight = 20.sp, color = YY.c.t2)
                        }
                        sentence.coachNote?.takeIf { it.isNotBlank() }?.let { note ->
                            Text(
                                note,
                                fontSize = 12.sp,
                                lineHeight = 18.sp,
                                color = tint.accent,
                                modifier = Modifier
                                    .padding(top = 2.dp)
                                    .clip(RoundedCornerShape(8.dp))
                                    .background(tint.accentSoft)
                                    .padding(horizontal = 9.dp, vertical = 5.dp),
                            )
                        }
                    }
                }

                // Quick English vocabulary lookup chips on the active sentence
                if (englishWords.isNotEmpty() && !isBlurred) {
                    FlowRow(
                        horizontalArrangement = Arrangement.spacedBy(6.dp),
                        verticalArrangement = Arrangement.spacedBy(4.dp),
                        modifier = Modifier.padding(top = 2.dp),
                    ) {
                        for (w in englishWords) {
                            Text(
                                w,
                                fontSize = 11.5.sp,
                                color = YY.c.t2,
                                textDecoration = TextDecoration.Underline,
                                modifier = Modifier
                                    .clip(RoundedCornerShape(6.dp))
                                    .background(YY.c.card.copy(alpha = 0.8f))
                                    .border(0.5.dp, YY.c.line, RoundedCornerShape(6.dp))
                                    .clickable { onLookupWord(w) }
                                    .padding(horizontal = 7.dp, vertical = 2.dp),
                            )
                        }
                    }
                }

                // Book citation anchor pill (`打开原书 ›`)
                if (!sentence.bookTitle.isNullOrBlank()) {
                    Row(
                        modifier = Modifier
                            .padding(top = 3.dp)
                            .clip(CircleShape)
                            .background(YY.c.card)
                            .border(0.5.dp, YY.c.pillLine, CircleShape)
                            .clickable {
                                val bid = sentence.bookId
                                if (!bid.isNullOrBlank()) onOpenBook(bid, sentence.bookSection, sentence.bookSentence)
                            }
                            .padding(horizontal = 10.dp, vertical = 4.dp),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(5.dp),
                    ) {
                        Icon(Icons.book, null, tint = tint.accent, modifier = Modifier.size(12.dp))
                        Text(
                            t("《%@》 · 打开原书 ›", sentence.bookTitle!!),
                            fontSize = 11.5.sp,
                            fontWeight = FontWeight.Medium,
                            color = tint.accent,
                            maxLines = 1,
                            overflow = TextOverflow.Ellipsis,
                        )
                    }
                }

                // Saved cut-in Q&A notes attached to this timestamp
                for (intr in interrupts) {
                    Column(
                        modifier = Modifier
                            .padding(top = 6.dp)
                            .fillMaxWidth()
                            .clip(RoundedCornerShape(10.dp))
                            .background(YY.c.card)
                            .border(0.5.dp, YY.c.line, RoundedCornerShape(10.dp))
                            .padding(horizontal = 11.dp, vertical = 8.dp),
                        verticalArrangement = Arrangement.spacedBy(3.dp),
                    ) {
                        Text("${t("插话")} · ${intr.question}", fontSize = 12.sp, fontWeight = FontWeight.SemiBold, color = tint.accent)
                        Text(intr.answer, fontSize = 12.5.sp, lineHeight = 18.sp, color = YY.c.t2)
                    }
                }
            }
        }
    }
}

/**
 * Isolated recomposition scope for 4Hz (`250ms`) `hub.currentTime` updates so the transcript
 * `LazyColumn` above stays completely untouched while audio plays.
 */
@Composable
private fun PodcastReaderPlayerDock(
    library: Library,
    issue: PodcastIssue,
    hasSentences: Boolean,
    listenOnly: Boolean,
    onOpenListenSheet: () -> Unit,
    clipFlash: Boolean,
    onClipCurrentMoment: () -> Unit,
    onStartInterrupt: () -> Unit,
) {
    val hub = library.podcastHub
    val tint = YY.tint
    val isActive = hub.activeIssueID == issue.id
    val isPlaying = isActive && hub.isPlaying

    var scrubPos by remember { mutableStateOf<Float?>(null) }

    val liveTime = if (isActive) hub.currentTime else issue.positionSec
    val totalDur = max(
        if (isActive && hub.duration > 0) hub.duration else issue.durationSec.toDouble(),
        liveTime,
    )
    val shownTime = scrubPos?.toDouble() ?: liveTime

    val stepOn = hub.stepMode && hasSentences
    val triggerTitle = when {
        stepOn && listenOnly -> "${t("逐句")} · ${t("盲听")}"
        stepOn -> t("逐句模式")
        listenOnly -> t("盲听")
        else -> t("播客")
    }
    val triggerIcon = when {
        stepOn -> Icons.arrowDownCircle
        listenOnly -> Icons.eyeSlash
        else -> Icons.headphones
    }

    Column(
        modifier = Modifier
            .fillMaxWidth()
            .background(YY.c.card)
            .windowInsetsPadding(WindowInsets.navigationBars),
    ) {
        HorizontalDivider(color = YY.c.line, thickness = 0.5.dp)

        Column(Modifier.padding(horizontal = 16.dp, vertical = 8.dp), verticalArrangement = Arrangement.spacedBy(4.dp)) {
            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                Text(PodcastFormat.clock(shownTime), fontSize = 11.sp, color = YY.c.t3, style = YY.tnum, modifier = Modifier.width(42.dp))
                Slider(
                    value = if (totalDur > 0) (shownTime / totalDur).toFloat().coerceIn(0f, 1f) else 0f,
                    onValueChange = { frac -> scrubPos = (frac * totalDur).toFloat() },
                    onValueChangeFinished = {
                        scrubPos?.let { target ->
                            if (!isActive) hub.start(issue, from = target.toDouble())
                            else hub.seek(target.toDouble())
                        }
                        scrubPos = null
                    },
                    colors = SliderDefaults.colors(
                        thumbColor = YY.c.t1,
                        activeTrackColor = tint.accent,
                        inactiveTrackColor = YY.c.inset,
                    ),
                    modifier = Modifier.weight(1f).height(24.dp),
                )
                Text(
                    PodcastFormat.clock(totalDur),
                    fontSize = 11.sp,
                    color = YY.c.t3,
                    style = YY.tnum,
                    modifier = Modifier.width(42.dp),
                )
            }

            Row(
                modifier = Modifier.fillMaxWidth().padding(bottom = 2.dp),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.SpaceBetween,
            ) {
                // Unified Book-Reader-style quiet Listen Sheet trigger (no speed number clutter)
                Row(
                    modifier = Modifier
                        .height(30.dp)
                        .clip(RoundedCornerShape(9.dp))
                        .background(YY.c.inset)
                        .border(0.5.dp, YY.c.line, RoundedCornerShape(9.dp))
                        .clickable(onClick = onOpenListenSheet)
                        .padding(horizontal = 9.dp),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(5.dp),
                ) {
                    Icon(
                        triggerIcon,
                        contentDescription = null,
                        tint = if (stepOn || listenOnly) tint.accent else YY.c.t2,
                        modifier = Modifier.size(13.dp),
                    )
                    Text(
                        triggerTitle,
                        fontSize = 11.5.sp,
                        fontWeight = FontWeight.Medium,
                        color = YY.c.t1,
                        maxLines = 1,
                    )
                    Icon(
                        Icons.chevronUp,
                        contentDescription = null,
                        tint = YY.c.t3,
                        modifier = Modifier.size(11.dp),
                    )
                }

                // Transport controls
                Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                    Box(
                        Modifier.size(36.dp).clip(CircleShape).clickable { hub.skip(-15.0) },
                        contentAlignment = Alignment.Center,
                    ) {
                        Icon(Icons.back15, t("后退 15 秒"), tint = YY.c.t1, modifier = Modifier.size(20.dp))
                    }
                    Box(
                        modifier = Modifier
                            .size(44.dp)
                            .clip(CircleShape)
                            .background(YY.c.t1)
                            .pressable(label = if (isPlaying) t("暂停") else t("播放"), scale = 0.93f) {
                                hub.selectAndPlay(issue)
                            },
                        contentAlignment = Alignment.Center,
                    ) {
                        Icon(
                            if (isPlaying) Icons.pause else Icons.play,
                            contentDescription = null,
                            tint = YY.c.card,
                            modifier = Modifier.size(22.dp),
                        )
                    }
                    Box(
                        Modifier.size(36.dp).clip(CircleShape).clickable { hub.skip(15.0) },
                        contentAlignment = Alignment.Center,
                    ) {
                        Text("+15s", fontSize = 11.5.sp, fontWeight = FontWeight.SemiBold, color = YY.c.t1, style = YY.tnum)
                    }
                }

                // Right: touch-only step-mode clip icon + Cut-in Q&A ("插话")
                Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                    if (hub.stepMode && hasSentences) {
                        PodcastCircleIconButton(
                            icon = if (clipFlash) Icons.bookmark else Icons.bookmarkOutline,
                            label = t("原声划线"),
                            size = 28.dp,
                            iconSize = 14.dp,
                            onClick = onClipCurrentMoment,
                        )
                    }
                    PodcastPaperPill(
                        title = t("插话"),
                        icon = Icons.microphoneFill,
                        accent = true,
                        height = 30.dp,
                        horizontalPadding = 12.dp,
                        onClick = onStartInterrupt,
                    )
                }
            }
        }
    }
}

private enum class PodcastListenSheetPage { Main, Highlight }

private val PODCAST_SLIDER_MARKS = listOf(0.8f, 1.0f, 1.5f, 2.0f, 2.5f, 3.0f)

/**
 * Book-Reader-identical `ListenSheet` modal bottom sheet for Podcast playback:
 * speed slider (`0.8× .. 3×` · 不变调), in-sheet `朗读高亮` visual picker subpage,
 * and `逐句模式` / `盲听` toggle tiles.
 */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun PodcastListenSheet(
    library: Library,
    issue: PodcastIssue,
    hasSentences: Boolean,
    listenOnly: Boolean,
    readHighlightStyle: ReadHighlightStyle,
    readHighlightColor: String?,
    paper: app.yuyue.design.YYPaper,
    onUpdateHighlight: ((ReaderSettings) -> ReaderSettings) -> Unit,
    onToggleStepMode: (Boolean) -> Unit,
    onToggleListenOnly: () -> Unit,
    onDismiss: () -> Unit,
) {
    val hub = library.podcastHub
    val isActive = hub.activeIssueID == issue.id
    val liveTime = if (isActive) hub.currentTime else issue.positionSec
    val totalDur = max(if (isActive && hub.duration > 0) hub.duration else issue.durationSec.toDouble(), liveTime)
    val leftMin = max(1, ((max(0.0, totalDur - liveTime) / max(0.5, hub.rate.toDouble())) / 60.0).roundToInt())
    val palette = remember { colorPalette() }
    val darkNow = YY.dark
    var page by remember { mutableStateOf(PodcastListenSheetPage.Main) }
    var previewDark by remember { mutableStateOf(darkNow) }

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
                .padding(horizontal = 16.dp)
                .padding(bottom = 24.dp),
            verticalArrangement = Arrangement.spacedBy(14.dp),
        ) {
            if (page == PodcastListenSheetPage.Highlight) {
                // Header with `< 播客` back button (matching `Listen.kt`)
                Box(Modifier.fillMaxWidth().heightIn(min = 32.dp), contentAlignment = Alignment.Center) {
                    Text(t("朗读高亮"), fontSize = 14.sp, fontWeight = FontWeight.SemiBold, color = YY.c.t1)
                    Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                        Row(
                            Modifier
                                .clickable(onClickLabel = t("播客")) { page = PodcastListenSheetPage.Main }
                                .padding(vertical = 6.dp),
                            verticalAlignment = Alignment.CenterVertically,
                        ) {
                            Icon(Icons.chevronLeft, null, tint = YY.tint.accent, modifier = Modifier.size(16.dp))
                            Text(t("播客"), fontSize = 13.sp, color = YY.tint.accent)
                        }
                    }
                }

                val previewPaper = remember(previewDark) { (if (previewDark) Paper.KAMI_NIGHT else Paper.KAMI).tokens }
                val accent = remember(readHighlightColor, previewDark, readHighlightStyle, previewPaper) {
                    readHighlightPreviewColors(readHighlightColor, previewDark, readHighlightStyle, previewPaper).first
                }

                ReadHighlightPreviewCard(
                    style = readHighlightStyle,
                    colorSpec = readHighlightColor,
                    previewDark = previewDark,
                    onToggleDark = { previewDark = !previewDark },
                )

                Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
                    Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                        Text(t("高亮方式"), fontSize = 11.5.sp, fontWeight = FontWeight.Medium, color = YY.c.t1)
                        Spacer(Modifier.weight(1f))
                        Text(readHighlightStyle.detail(), fontSize = 10.sp, color = YY.c.t3, maxLines = 1, overflow = TextOverflow.Ellipsis)
                    }
                    ReadHighlightStyleRow(selected = readHighlightStyle, accent = accent, compact = true) { picked ->
                        onUpdateHighlight { it.copy(readHighlight = picked) }
                    }
                }

                Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
                    Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                        Text(t("高亮颜色"), fontSize = 11.5.sp, fontWeight = FontWeight.Medium, color = YY.c.t1)
                        Spacer(Modifier.weight(1f))
                        Text(swatchLabel(readHighlightColor, palette), fontSize = 10.5.sp, fontWeight = FontWeight.Medium, color = YY.c.t2)
                    }
                    ColorSwatchStrip(
                        selectedSpec = readHighlightColor,
                        allowAuto = true,
                        dark = previewDark,
                    ) { picked ->
                        onUpdateHighlight { it.copy(readHighlightColor = picked) }
                    }
                }
            } else {
                // Main page (matching `ListenSheet` in `Listen.kt`)
                Text(t("播客"), fontSize = 15.sp, fontWeight = FontWeight.Bold, color = YY.c.t1)

                // Speed section (exact match to `Listen.kt:Speed`)
                Column(verticalArrangement = Arrangement.spacedBy(4.dp)) {
                    Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                        Text(t("速度"), fontSize = 11.5.sp, fontWeight = FontWeight.SemiBold, color = YY.c.t1, modifier = Modifier.alignByBaseline())
                        Text(PodcastHub.formatRate(hub.rate), fontSize = 17.sp, fontWeight = FontWeight.Bold, color = YY.c.t1, style = YY.tnum, modifier = Modifier.alignByBaseline())
                        Text(
                            t("不变调"),
                            fontSize = 10.sp,
                            fontWeight = FontWeight.Medium,
                            color = YY.c.t2,
                            modifier = Modifier.alignByBaseline().background(YY.c.inset, RoundedCornerShape(5.dp)).padding(horizontal = 6.dp, vertical = 2.dp),
                        )
                        Spacer(Modifier.weight(1f))
                        Text(
                            t("本集约剩 %lld 分钟", leftMin),
                            fontSize = 10.5.sp,
                            color = YY.c.t3,
                            style = YY.tnum,
                            maxLines = 1,
                            overflow = TextOverflow.Ellipsis,
                            modifier = Modifier.alignByBaseline(),
                        )
                    }
                    YYSlider(
                        value = hub.rate.coerceIn(0.8f, 3.0f),
                        onChange = { hub.setPlaybackRate((it * 10).roundToInt() / 10f) },
                        range = 0.8f..3.0f,
                        description = t("语速"),
                        state = PodcastHub.formatRate(hub.rate),
                    )
                    Row(Modifier.fillMaxWidth().padding(horizontal = 2.dp), horizontalArrangement = Arrangement.SpaceBetween) {
                        for (r in PODCAST_SLIDER_MARKS) {
                            val on = abs(hub.rate - r) < 0.05f
                            val label = if (r == r.roundToInt().toFloat()) "${r.roundToInt()}" else String.format(java.util.Locale.US, "%.1f", r)
                            Text(
                                label,
                                fontSize = 11.sp,
                                fontWeight = if (on) FontWeight.Bold else FontWeight.Normal,
                                color = if (on) YY.c.t1 else YY.c.t3,
                                style = YY.tnum,
                                modifier = Modifier
                                    .clip(RoundedCornerShape(6.dp))
                                    .selectable(on, role = androidx.compose.ui.semantics.Role.RadioButton) { hub.setPlaybackRate(r) }
                                    .padding(horizontal = 6.dp, vertical = 4.dp),
                            )
                        }
                    }
                }

                // 朗读高亮 row (matching `ReadHighlightListenRow`)
                if (hasSentences) {
                    val hlDot = remember(readHighlightColor, darkNow, readHighlightStyle, paper) {
                        readHighlightPreviewColors(readHighlightColor, darkNow, readHighlightStyle, paper).first
                    }
                    Row(
                        modifier = Modifier
                            .fillMaxWidth()
                            .clip(RoundedCornerShape(10.dp))
                            .clickable {
                                previewDark = darkNow
                                page = PodcastListenSheetPage.Highlight
                            }
                            .padding(horizontal = 6.dp, vertical = 8.dp),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(8.dp),
                    ) {
                        Icon(Icons.highlighter, null, tint = YY.c.t2, modifier = Modifier.size(16.dp))
                        Text(t("朗读高亮"), fontSize = 12.5.sp, fontWeight = FontWeight.Medium, color = YY.c.t1)
                        Spacer(Modifier.weight(1f))
                        Box(Modifier.size(8.5.dp).clip(CircleShape).background(hlDot))
                        Text(
                            "${readHighlightStyle.title()} · ${swatchLabel(readHighlightColor, palette)}",
                            fontSize = 11.5.sp,
                            color = YY.c.t2,
                        )
                        Icon(Icons.chevronRight, null, tint = YY.c.t3, modifier = Modifier.size(14.dp))
                    }
                }

                // Mode Tiles (matching `Listen.kt:Tile`)
                Row(horizontalArrangement = Arrangement.spacedBy(8.dp), modifier = Modifier.fillMaxWidth()) {
                    if (hasSentences) {
                        PodcastListenTile(
                            icon = Icons.arrowDownCircle,
                            title = t("逐句模式"),
                            detail = if (hub.stepMode) t("每句停下") else t("关"),
                            on = hub.stepMode,
                            modifier = Modifier.weight(1f),
                            onClick = { onToggleStepMode(!hub.stepMode) },
                        )
                    }
                    PodcastListenTile(
                        icon = Icons.eyeSlash,
                        title = t("盲听"),
                        detail = if (listenOnly) t("已隐藏正文") else t("隐藏正文"),
                        on = listenOnly,
                        modifier = Modifier.weight(1f),
                        onClick = onToggleListenOnly,
                    )
                }
            }
        }
    }
}

@Composable
private fun PodcastListenTile(
    icon: androidx.compose.ui.graphics.vector.ImageVector,
    title: String,
    detail: String,
    on: Boolean,
    modifier: Modifier,
    onClick: () -> Unit,
) {
    val ink = if (on) YY.tint.accent else YY.c.t1
    Column(
        modifier
            .clip(RoundedCornerShape(12.dp))
            .background(if (on) YY.tint.accentSoft else YY.c.inset)
            .clickable(onClick = onClick)
            .padding(10.dp),
        verticalArrangement = Arrangement.spacedBy(2.dp),
    ) {
        Icon(icon, null, tint = ink, modifier = Modifier.size(15.dp).padding(bottom = 1.dp))
        Text(title, fontSize = 12.sp, fontWeight = FontWeight.SemiBold, color = ink, maxLines = 1, overflow = TextOverflow.Ellipsis)
        Text(detail, fontSize = 10.5.sp, color = YY.c.t2, style = YY.tnum, maxLines = 1, overflow = TextOverflow.Ellipsis)
    }
}

@Composable
private fun PodcastInterruptSheetCard(
    library: Library,
    issue: PodcastIssue,
    question: String,
    onQuestionChange: (String) -> Unit,
    sending: Boolean,
    latestReply: PodcastInterrupt?,
    onMicTap: () -> Unit,
    onSend: () -> Unit,
    onResume: () -> Unit,
) {
    val hub = library.podcastHub
    val tint = YY.tint
    val shape = RoundedCornerShape(topStart = 20.dp, topEnd = 20.dp)

    Column(
        modifier = Modifier
            .fillMaxWidth()
            .background(YY.c.card)
            .imePadding()
            .padding(start = 18.dp, end = 18.dp, top = 10.dp, bottom = 18.dp),
        verticalArrangement = Arrangement.spacedBy(12.dp),
    ) {
        Box(
            Modifier
                .align(Alignment.CenterHorizontally)
                .width(36.dp)
                .height(4.dp)
                .clip(CircleShape)
                .background(YY.c.line)
        )
        Row(verticalAlignment = Alignment.CenterVertically) {
            Column(Modifier.weight(1f)) {
                Text(t("边听边插话"), fontFamily = YY.serif, fontWeight = FontWeight.SemiBold, fontSize = 16.sp, color = YY.c.t1)
                Text(
                    hub.interruptVoiceHint ?: t("节目已压低音量 · 说完或问完后自动回退 3 秒接着听"),
                    fontSize = 11.5.sp,
                    color = if (hub.isListeningInterrupt) tint.accent else YY.c.t3,
                )
            }
            PodcastPaperPill(t("继续听"), height = 26.dp, onClick = onResume)
        }

        // Live 5-bar voice level indicator when microphone is capturing
        if (hub.isListeningInterrupt) {
            val lvl = hub.interruptVoiceLevel.coerceIn(0.08f, 1f)
            Row(
                modifier = Modifier
                    .fillMaxWidth()
                    .height(28.dp)
                    .clip(RoundedCornerShape(9.dp))
                    .background(tint.accentSoft)
                    .padding(horizontal = 14.dp),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(6.dp),
            ) {
                for (mult in listOf(0.55f, 0.85f, 1.0f, 0.75f, 0.5f)) {
                    Box(
                        Modifier
                            .width(3.dp)
                            .height((20f * (lvl * mult).coerceIn(0.18f, 1f)).dp)
                            .clip(CircleShape)
                            .background(tint.accent)
                    )
                }
                Text(t("正在听写你的问题…"), fontSize = 12.sp, color = tint.accent, modifier = Modifier.padding(start = 6.dp))
            }
        }

        // Answer card when a reply has arrived
        latestReply?.let { reply ->
            Column(
                modifier = Modifier
                    .fillMaxWidth()
                    .clip(RoundedCornerShape(12.dp))
                    .background(YY.c.bg)
                    .border(0.5.dp, YY.c.line, RoundedCornerShape(12.dp))
                    .padding(12.dp),
                verticalArrangement = Arrangement.spacedBy(6.dp),
            ) {
                Text(reply.question, fontSize = 12.sp, fontWeight = FontWeight.SemiBold, color = tint.accent)
                Text(reply.answer, fontFamily = YY.serif, fontSize = 14.sp, lineHeight = 21.sp, color = YY.c.t1)
                Row(horizontalArrangement = Arrangement.spacedBy(8.dp), verticalAlignment = Alignment.CenterVertically) {
                    PodcastPaperPill(
                        title = if (hub.isSpeakingInterruptReply) t("停止播报") else t("重听回答"),
                        icon = if (hub.isSpeakingInterruptReply) Icons.pause else Icons.play,
                        height = 25.dp,
                    ) {
                        if (hub.isSpeakingInterruptReply) hub.stopSpeakingInterruptAnswer()
                        else hub.speakInterruptAnswer(reply.answer)
                    }
                    Spacer(Modifier.weight(1f))
                    PodcastPaperPill(t("回退 3 秒继续听"), accent = true, height = 25.dp, onClick = onResume)
                }
            }
        }

        // Input row + Mic button + Send button
        Row(
            modifier = Modifier.fillMaxWidth(),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(8.dp),
        ) {
            Box(
                modifier = Modifier
                    .size(38.dp)
                    .clip(CircleShape)
                    .background(if (hub.isListeningInterrupt) tint.accent else tint.accentSoft)
                    .pressable(label = t("语音插话"), scale = 0.93f, onClick = onMicTap),
                contentAlignment = Alignment.Center,
            ) {
                Icon(
                    if (hub.isListeningInterrupt) Icons.stop else Icons.microphoneFill,
                    contentDescription = t("语音插话"),
                    tint = if (hub.isListeningInterrupt) YY.c.card else tint.accent,
                    modifier = Modifier.size(18.dp),
                )
            }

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
                    value = question,
                    onValueChange = onQuestionChange,
                    textStyle = TextStyle(fontSize = 13.5.sp, color = YY.c.t1),
                    cursorBrush = SolidColor(tint.accent),
                    keyboardOptions = KeyboardOptions(imeAction = ImeAction.Send),
                    keyboardActions = KeyboardActions(onSend = { onSend() }),
                    modifier = Modifier.fillMaxWidth(),
                    decorationBox = { inner ->
                        if (question.isEmpty()) {
                            Text(t("点左侧麦克风开口问，或直接输入问题…"), fontSize = 13.sp, color = YY.c.t3)
                        }
                        inner()
                    },
                )
            }

            Box(
                modifier = Modifier
                    .size(38.dp)
                    .clip(CircleShape)
                    .background(if (question.isNotBlank() && !sending) YY.c.t1 else YY.c.inset)
                    .pressable(label = t("提问"), enabled = question.isNotBlank() && !sending, scale = 0.93f, onClick = onSend),
                contentAlignment = Alignment.Center,
            ) {
                if (sending) {
                    CircularProgressIndicator(Modifier.size(16.dp), strokeWidth = 2.dp, color = YY.c.t2)
                } else {
                    Icon(
                        Icons.send,
                        contentDescription = t("提问"),
                        tint = if (question.isNotBlank()) YY.c.card else YY.c.t3,
                        modifier = Modifier.size(17.dp),
                    )
                }
            }
        }
    }
}
