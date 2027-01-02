package app.yuyue.podcast

import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import app.yuyue.design.Icons
import app.yuyue.design.YY
import app.yuyue.design.YYSegments
import app.yuyue.library.Library
import app.yuyue.reader.MediaCompanionSheet
import app.yuyue.reader.MediaMarkInspectorBar
import app.yuyue.reader.MediaMarksStore
import app.yuyue.reader.MediaReaderController
import app.yuyue.reader.MediaReaderDocument
import app.yuyue.reader.MediaReaderKind
import app.yuyue.reader.MediaReaderLine
import app.yuyue.reader.MediaReaderMark
import app.yuyue.reader.MediaReaderOpenMark
import app.yuyue.reader.MediaReaderWebHost
import app.yuyue.reader.MediaSearchBar
import app.yuyue.reader.MediaSelectionBar
import app.yuyue.reader.MediaSentenceTranslateSheet
import app.yuyue.reader.MediaTypesetSheet
import app.yuyue.reader.MediaVoiceReturnPill
import app.yuyue.reader.MediaWordLookupSheet
import app.yuyue.reader.TextSelection
import app.yuyue.reader.ThoughtDialog
import app.yuyue.reader.TranslateMode
import app.yuyue.t
import uniffi.yuyue_core.MagazineSentence
import uniffi.yuyue_core.MarkStyle
import uniffi.yuyue_core.PodcastEdition
import uniffi.yuyue_core.PodcastIssue
import uniffi.yuyue_core.PodcastTrack
import java.io.File
import java.util.UUID
import kotlin.math.max
import uniffi.yuyue_core.TextPoint as CoreTextPoint

internal fun podcastMarksFile(library: Library, issueID: String): File {
    val safe = issueID.replace('/', '_').replace(':', '_')
    return File(File(File(library.dataDir, "podcasts"), "marks"), "$safe.json")
}

internal fun podcastTurnDisplay(sentence: MagazineSentence, track: PodcastTrack): Pair<String, String?> =
    when (track) {
        PodcastTrack.DUB -> (sentence.textTrans?.takeIf { it.isNotBlank() } ?: sentence.textOrig) to null
        PodcastTrack.COACH -> {
            val sub = sentence.textTrans?.takeIf { it.isNotBlank() && it != sentence.textOrig }
            sentence.textOrig to sub
        }
        PodcastTrack.ORIGINAL -> sentence.textOrig to null
    }

internal fun buildPodcastMediaDocument(
    issue: PodcastIssue,
    shownSentences: List<MagazineSentence>,
    track: PodcastTrack,
    edition: PodcastEdition,
    supportsTrack: Boolean,
): MediaReaderDocument {
    val spoken = shownSentences.filter { it.skipReason == null }
    val distinctSpeakers = spoken
        .mapNotNull { it.speaker?.trim()?.takeIf { s -> s.isNotEmpty() } }
        .toSet()
    val isSolo = distinctSpeakers.size <= 1
    val speakerSlots = LinkedHashMap<String, Int>()
    var nextSlot = 0
    val mediaLines = ArrayList<MediaReaderLine>(spoken.size)

    var pendingAd: String? = null
    var prevSpoken: MagazineSentence? = null
    var prevSpeakerName: String? = null
    var blockSentences = 0
    var blockChars = 0
    var sentIdx = 0
    val sortedChapters = issue.chapters.sortedBy { it.startSec }
    val usedChapterStarts = HashSet<Int>()

    for (s in shownSentences) {
        if (s.skipReason != null) {
            val dur = PodcastFormat.clock(max(1.0, s.t1 - s.t0))
            pendingAd = s.textTrans?.takeIf { it.isNotBlank() }
                ?: t("已静默折叠%@（%@ · %@）", PodcastFormat.skipReasonLabel(s.skipReason), PodcastFormat.clock(s.t0), dur)
            continue
        }
        val (mainText, subText) = podcastTurnDisplay(s, track)
        val rawSpeaker = s.speaker?.trim().orEmpty()
        val speakerName = rawSpeaker.ifEmpty { issue.showTitle }
        val slot = speakerSlots.getOrPut(speakerName) { nextSlot++ }

        var matchedChapterTitle: String? = null
        for ((ci, ch) in sortedChapters.withIndex()) {
            if (ci in usedChapterStarts) continue
            if (s.t0 >= ch.startSec - 1.5 && s.t0 <= ch.startSec + 4.0) {
                usedChapterStarts.add(ci)
                val clean = ch.title.trim()
                if (clean.isNotEmpty()) matchedChapterTitle = clean
                break
            }
        }

        val gap = prevSpoken?.let { s.t0 - it.t1 } ?: 0.0
        val speakerChanged = !isSolo && prevSpeakerName != null && speakerName != prevSpeakerName
        val breakBefore = if (isSolo) {
            prevSpoken == null ||
                pendingAd != null ||
                matchedChapterTitle != null ||
                (gap >= 2.2 && blockChars >= 28) ||
                gap >= 6.0 ||
                (blockSentences >= 3 && blockChars >= 76) ||
                blockChars >= 132
        } else {
            prevSpoken == null ||
                pendingAd != null ||
                matchedChapterTitle != null ||
                speakerChanged ||
                gap >= 1.4 ||
                (blockSentences >= 3 && blockChars >= 72) ||
                blockChars >= 126
        }
        if (breakBefore) {
            blockSentences = 0
            blockChars = 0
        }

        val coachSub = if (track == PodcastTrack.COACH) subText else null
        val coachTip = if (track == PodcastTrack.COACH) s.coachNote?.takeIf { it.isNotBlank() } else null
        val bookRef = s.bookTitle?.takeIf { it.isNotBlank() }
        mediaLines.add(
            MediaReaderLine(
                index = sentIdx,
                id = s.id,
                startSec = s.t0,
                endSec = max(s.t0 + 0.5, s.t1),
                text = mainText,
                speaker = if (isSolo) null else speakerName,
                speakerSlot = if (isSolo) 0 else slot,
                speakerRole = null,
                sectionTitle = matchedChapterTitle,
                paragraphBreakBefore = breakBefore,
                adNoticeBefore = pendingAd,
                markFillers = true,
                translationText = coachSub,
                coachNote = coachTip,
                bookRefTitle = bookRef,
            ),
        )
        pendingAd = null
        prevSpoken = s
        prevSpeakerName = speakerName
        blockSentences += 1
        blockChars += mainText.length
        sentIdx += 1
    }

    val lang = issue.language.ifBlank { "zh-CN" }
    val sub = if (supportsTrack) PodcastFormat.trackLabel(track, issue.language) else ""
    val meta = PodcastFormat.compactDuration(issue.durationSec)
    return MediaReaderDocument(
        docKey = "pod-${issue.id}-${track.name}-${edition.name}",
        kind = MediaReaderKind.Podcast,
        section = 0u,
        lang = lang,
        kicker = "${issue.showTitle} · $meta",
        title = issue.title,
        subtitle = sub,
        isSoloPodcast = isSolo,
        showMonogram = if (issue.studioKind != null) t("书房电台") else issue.showTitle,
        lines = mediaLines,
    )
}

internal fun podcastTranscriptWindow(
    issue: PodcastIssue,
    spoken: List<MagazineSentence>,
    activeSentenceID: String?,
    track: PodcastTrack,
): String {
    if (spoken.isEmpty()) return issue.summary
    val idx = spoken.indexOfFirst { it.id == activeSentenceID }.coerceAtLeast(0)
    val lo = max(0, idx - 4)
    val hi = minOf(spoken.lastIndex, idx + 4)
    return spoken.subList(lo, hi + 1).joinToString("\n") { podcastTurnDisplay(it, track).first }
}

internal fun savePodcastHighlightAndClip(
    library: Library,
    issue: PodcastIssue,
    spoken: List<MagazineSentence>,
    existingMarks: List<MediaReaderMark>,
    selection: TextSelection,
    style: MarkStyle,
    note: String?,
): Pair<MediaReaderMark, List<MediaReaderMark>> {
    val sent = spoken.getOrNull(selection.start.s)
    val created = MediaReaderMark(
        id = UUID.randomUUID().toString(),
        section = 0u,
        start = CoreTextPoint(max(0, selection.start.s).toUInt(), max(0, selection.start.o).toUInt()),
        end = CoreTextPoint(max(0, selection.end.s).toUInt(), max(0, selection.end.o).toUInt()),
        text = selection.text.trim(),
        style = style,
        note = note?.trim()?.takeIf { it.isNotEmpty() },
        startSec = sent?.t0,
        endSec = sent?.t1,
        createdAt = System.currentTimeMillis(),
    )
    val next = listOf(created) + existingMarks
    MediaMarksStore.save(podcastMarksFile(library, issue.id), next)
    if (sent != null) {
        val sp = sent.speaker?.trim()?.takeIf { it.isNotEmpty() } ?: issue.showTitle
        runCatching {
            library.core.podcastAddClip(
                issue.id,
                sent.t0,
                max(sent.t0 + 1.0, sent.t1),
                sp,
                selection.text.trim(),
                note?.trim()?.takeIf { it.isNotEmpty() },
                null,
            )
        }
        library.podcastHub.reload()
        library.notesChanged()
    }
    return created to next
}

/**
 * Isolated recomposition scope for 4Hz `hub.currentTime` updates so `PodcastReaderScreen` never
 * recomposes its whole tree while pushing live `yy.setActive(...)` progress into WebView.
 */
@Composable
internal fun PodcastPlaybackBridge(
    hub: PodcastHub,
    issue: PodcastIssue,
    controller: MediaReaderController,
    spoken: List<MagazineSentence>,
    activeSentenceID: String?,
) {
    val isActive = hub.activeIssueID == issue.id
    val liveSec = if (isActive) hub.currentTime else issue.positionSec
    val playing = isActive && hub.isPlaying
    LaunchedEffect(liveSec, playing, activeSentenceID, spoken) {
        if (spoken.isEmpty()) {
            controller.syncPlayback(null, 0.0, 0.0, false)
            return@LaunchedEffect
        }
        val idx = spoken.indexOfFirst { it.id == activeSentenceID }.takeIf { it >= 0 }
            ?: spoken.indexOfFirst { liveSec >= it.t0 && liveSec <= it.t1 }.takeIf { it >= 0 }
            ?: spoken.indexOfLast { liveSec >= it.t0 }.takeIf { it >= 0 }
            ?: 0
        val s = spoken[idx]
        val durMs = max(700.0, (s.t1 - s.t0) * 1000.0)
        val elapsedMs = max(0.0, (liveSec - s.t0) * 1000.0)
        controller.syncPlayback(idx, elapsedMs, durMs, playing)
    }
}

@Composable
internal fun PodcastReaderTopBar(
    issue: PodcastIssue,
    hub: PodcastHub,
    controller: MediaReaderController,
    edition: PodcastEdition,
    hasHighlights: Boolean,
    hasSentences: Boolean,
    coverOnly: Boolean,
    onToggleCoverOnly: (Boolean) -> Unit,
    onToggleEdition: () -> Unit,
    onToggleSearch: () -> Unit,
    onToggleBilingual: () -> Unit,
    onOpenTypeset: () -> Unit,
    onOpenCompanion: () -> Unit,
    onTranscribeNow: () -> Unit,
    onFetchRemoteTranscript: () -> Unit,
    onImportSubtitle: () -> Unit,
    onCancelTranscribe: () -> Unit,
    onOpenDrawer: () -> Unit,
    onMessage: (String) -> Unit = {},
    onClose: () -> Unit,
) {
    val scope = androidx.compose.runtime.rememberCoroutineScope()
    var subtitleMenuOpen by remember { mutableStateOf(false) }
    var exportSheetOpen by remember { mutableStateOf(false) }
    val subBusy = hub.isTranscribingIssueID == issue.id || hub.fetchingTranscriptIssueID == issue.id
    val hasAudio = !issue.localAudioPath.isNullOrBlank() || !issue.audioUrl.isNullOrBlank()

    Row(
        modifier = Modifier
            .fillMaxWidth()
            .padding(horizontal = 10.dp, vertical = 8.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(4.dp),
    ) {
        Row(
            modifier = Modifier
                .clip(RoundedCornerShape(8.dp))
                .clickable(onClick = onClose)
                .padding(horizontal = 3.dp, vertical = 4.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(2.dp),
        ) {
            Icon(Icons.chevronLeft, t("返回"), tint = YY.c.t2, modifier = Modifier.size(18.dp))
            Text(t("播客"), fontSize = 13.sp, fontWeight = FontWeight.Medium, color = YY.c.t2)
        }

        YYSegments(
            items = listOf(false to t("书页"), true to t("只听")),
            selection = coverOnly,
            onSelect = onToggleCoverOnly,
            small = true,
            modifier = Modifier.width(96.dp),
        )

        Spacer(Modifier.weight(1f))

        if (hasHighlights && !coverOnly) {
            PodcastPaperPill(
                title = if (edition == PodcastEdition.HIGHLIGHTS) t("精华") else t("全文"),
                accent = edition == PodcastEdition.HIGHLIGHTS,
                height = 26.dp,
                horizontalPadding = 8.dp,
                onClick = onToggleEdition,
            )
        }

        if (!coverOnly && hasSentences) {
            PodcastBarIcon(Icons.search, t("搜索"), active = controller.searchShown, onClick = onToggleSearch)
            PodcastBarText(
                label = if (controller.isTranslating) "译…" else t("译"),
                active = controller.translateMode != TranslateMode.OFF,
                onClick = onToggleBilingual,
            )
            PodcastBarText(label = "Aa", active = false, onClick = onOpenTypeset)
            PodcastBarIcon(Icons.sparkle, t("问书伴"), active = false, onClick = onOpenCompanion)
        }

        Box {
            PodcastPaperPill(
                title = if (subBusy) t("字幕中…") else t("字幕"),
                accent = subBusy,
                height = 26.dp,
                horizontalPadding = 8.dp,
            ) { subtitleMenuOpen = true }
            DropdownMenu(subtitleMenuOpen, { subtitleMenuOpen = false }, containerColor = YY.c.card, shape = RoundedCornerShape(14.dp)) {
                if (hasAudio) {
                    if (hub.isTranscribingIssueID == issue.id) {
                        DropdownMenuItem(
                            text = { Text(t("取消生成字幕"), color = YY.c.danger, fontSize = 13.sp) },
                            onClick = {
                                subtitleMenuOpen = false
                                onCancelTranscribe()
                            },
                        )
                    } else {
                        DropdownMenuItem(
                            text = { Text(if (!hasSentences) t("立即生成逐字字幕") else t("重新生成逐字字幕"), color = YY.c.t1, fontSize = 13.sp) },
                            onClick = {
                                subtitleMenuOpen = false
                                onTranscribeNow()
                            },
                        )
                    }
                }
                if (!issue.transcriptUrl.isNullOrBlank()) {
                    DropdownMenuItem(
                        text = { Text(t("拉取节目官方字幕"), color = YY.c.t1, fontSize = 13.sp) },
                        onClick = {
                            subtitleMenuOpen = false
                            onFetchRemoteTranscript()
                        },
                    )
                }
                HorizontalDivider(color = YY.c.line, thickness = 0.5.dp)
                DropdownMenuItem(
                    text = { Text(t("改用本地字幕文件（SRT / VTT / LRC / JSON）"), color = YY.c.t2, fontSize = 13.sp) },
                    onClick = {
                        subtitleMenuOpen = false
                        onImportSubtitle()
                    },
                )
                HorizontalDivider(color = YY.c.line, thickness = 0.5.dp)
                PodcastAudioExportMenuItems(
                    issue = issue,
                    hub = hub,
                    hasSentences = hasSentences,
                    scope = scope,
                    onDismissMenu = { subtitleMenuOpen = false },
                    onOpenExport = { exportSheetOpen = true },
                    onMessage = onMessage,
                )
            }
        }

        if (exportSheetOpen) {
            PodcastEpisodeExportSheet(
                issueId = issue.id,
                issue = issue,
                hub = hub,
                hasSentences = hasSentences,
                onMessage = onMessage,
                dismiss = { exportSheetOpen = false },
            )
        }

        PodcastCircleIconButton(
            icon = Icons.list,
            label = t("原声书摘与声音卡"),
            size = 28.dp,
            iconSize = 15.dp,
            onClick = onOpenDrawer,
        )
    }
}

@Composable
private fun PodcastBarIcon(
    icon: androidx.compose.ui.graphics.vector.ImageVector,
    label: String,
    active: Boolean,
    onClick: () -> Unit,
) {
    Box(
        modifier = Modifier
            .size(28.dp)
            .clip(CircleShape)
            .background(if (active) YY.tint.accentSoft else Color.Transparent)
            .clickable(onClickLabel = label, onClick = onClick),
        contentAlignment = Alignment.Center,
    ) {
        Icon(icon, label, tint = if (active) YY.tint.accent else YY.c.t1, modifier = Modifier.size(15.dp))
    }
}

@Composable
private fun PodcastBarText(
    label: String,
    active: Boolean,
    onClick: () -> Unit,
) {
    Box(
        modifier = Modifier
            .height(26.dp)
            .clip(RoundedCornerShape(7.dp))
            .background(if (active) YY.tint.accentSoft else Color.Transparent)
            .clickable(onClick = onClick)
            .padding(horizontal = 6.dp),
        contentAlignment = Alignment.Center,
    ) {
        Text(label, fontSize = 12.sp, fontWeight = FontWeight.SemiBold, color = if (active) YY.tint.accent else YY.c.t1)
    }
}

@Composable
internal fun PodcastBookCitationsBar(
    sentences: List<MagazineSentence>,
    onOpenBook: (bookId: String, title: String, sec: UInt?, sen: UInt?) -> Unit,
) {
    val refs = remember(sentences) {
        sentences
            .filter { !it.bookId.isNullOrBlank() && !it.bookTitle.isNullOrBlank() }
            .distinctBy { "${it.bookId}:${it.bookSection}:${it.bookSentence}" }
            .take(8)
    }
    if (refs.isEmpty()) return
    Row(
        modifier = Modifier
            .fillMaxWidth()
            .background(YY.c.card)
            .horizontalScroll(rememberScrollState())
            .padding(horizontal = 12.dp, vertical = 6.dp),
        horizontalArrangement = Arrangement.spacedBy(6.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        for (s in refs) {
            Row(
                modifier = Modifier
                    .clip(CircleShape)
                    .background(YY.c.bg)
                    .border(0.5.dp, YY.c.pillLine, CircleShape)
                    .clickable { onOpenBook(s.bookId!!, s.bookTitle!!, s.bookSection, s.bookSentence) }
                    .padding(horizontal = 9.dp, vertical = 4.dp),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(4.dp),
            ) {
                Icon(Icons.book, null, tint = YY.c.t2, modifier = Modifier.size(12.dp))
                Text(
                    t("《%@》 · 打开原书 ›", s.bookTitle!!),
                    fontSize = 11.sp,
                    fontWeight = FontWeight.Medium,
                    color = YY.c.t1,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                )
            }
        }
    }
    HorizontalDivider(color = YY.c.line, thickness = 0.5.dp)
}

@Composable
internal fun PodcastPaperStage(
    library: Library,
    issue: PodcastIssue,
    controller: MediaReaderController,
    spoken: List<MagazineSentence>,
    autoCheckPending: Boolean,
    onImportSubtitle: () -> Unit,
    onOpenThoughtForSelection: (TextSelection) -> Unit,
    onOpenThoughtForMark: (MediaReaderOpenMark) -> Unit,
    onOpenCompanion: (String?) -> Unit,
    onOpenBook: (bookId: String, title: String, sec: UInt?, sen: UInt?) -> Unit,
    onNotice: (String) -> Unit,
    modifier: Modifier = Modifier,
) {
    val hub = library.podcastHub
    Column(modifier.fillMaxSize()) {
        if (controller.searchShown) {
            MediaSearchBar(
                query = controller.searchQuery,
                hitCount = controller.searchHits.size,
                activeHitIndex = controller.activeHitIndex,
                onQueryChange = { controller.setSearchQuery(it) },
                onPrev = { controller.stepSearchHit(forward = false) },
                onNext = { controller.stepSearchHit(forward = true) },
                onClose = { controller.closeSearch() },
            )
            HorizontalDivider(color = YY.c.line, thickness = 0.5.dp)
        }

        if (hub.isTranscribingIssueID == issue.id && spoken.isNotEmpty()) {
            Row(
                modifier = Modifier
                    .fillMaxWidth()
                    .background(YY.c.inset)
                    .padding(horizontal = 14.dp, vertical = 6.dp),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(8.dp),
            ) {
                CircularProgressIndicator(Modifier.size(13.dp), strokeWidth = 1.8.dp, color = YY.c.t2)
                Text(hub.transcribeStatus ?: t("正在本机识别逐字字幕…"), fontSize = 11.5.sp, color = YY.c.t2, modifier = Modifier.weight(1f))
                PodcastPaperPill(t("取消"), height = 24.dp, horizontalPadding = 8.dp) {
                    hub.cancelTranscription()
                }
            }
        }

        if (issue.chapters.isNotEmpty() && spoken.isNotEmpty()) {
            Row(
                modifier = Modifier
                    .fillMaxWidth()
                    .background(YY.c.bg)
                    .horizontalScroll(rememberScrollState())
                    .padding(horizontal = 12.dp, vertical = 5.dp),
                horizontalArrangement = Arrangement.spacedBy(6.dp),
            ) {
                for (ch in issue.chapters) {
                    PodcastPaperPill(
                        title = "${PodcastFormat.clock(ch.startSec)} ${ch.title}",
                        height = 24.dp,
                        horizontalPadding = 9.dp,
                    ) {
                        hub.start(issue, from = ch.startSec)
                    }
                }
            }
        }

        if (spoken.isNotEmpty()) {
            PodcastBookCitationsBar(spoken, onOpenBook)
        }

        if (spoken.isEmpty()) {
            Column(
                modifier = Modifier
                    .weight(1f)
                    .fillMaxWidth()
                    .verticalScroll(rememberScrollState())
                    .padding(horizontal = 18.dp, vertical = 20.dp),
                verticalArrangement = Arrangement.spacedBy(12.dp),
            ) {
                Text(issue.title, fontFamily = YY.serif, fontWeight = FontWeight.Medium, fontSize = 21.sp, lineHeight = 29.sp, color = YY.c.t1)
                L0ShownotesView(
                    library = library,
                    issue = issue,
                    autoCheckPending = autoCheckPending,
                    onImportSubtitle = onImportSubtitle,
                    onNotice = onNotice,
                )
            }
        } else {
            Box(Modifier.weight(1f).fillMaxWidth()) {
                MediaReaderWebHost(controller = controller, modifier = Modifier.fillMaxSize())

                MediaVoiceReturnPill(
                    direction = controller.detachDirection,
                    visible = controller.isUserDetached && controller.selection == null && controller.openMark == null,
                    onReturn = { controller.returnToVoice() },
                    modifier = Modifier.align(Alignment.BottomCenter).padding(bottom = 14.dp),
                )

                controller.selection?.let { sel ->
                    MediaSelectionBar(
                        selection = sel,
                        onListenFromHere = {
                            controller.onSeekSentence?.invoke(sel.start.s)
                            controller.clearSelection()
                        },
                        onHighlight = { st -> controller.highlightSelection(st) },
                        onThought = { onOpenThoughtForSelection(sel) },
                        onLookup = {
                            val ctx = spoken.getOrNull(sel.start.s)?.textOrig ?: sel.text
                            controller.lookUpWord(sel.text, ctx, sel.start, sel.end)
                        },
                        onTranslate = { controller.translateSelectionOrSentence(sel.text, sel.start.s) },
                        onAskCompanion = {
                            controller.clearSelection()
                            onOpenCompanion(sel.text)
                        },
                        onCopy = {
                            controller.copyText(sel.text)
                            controller.clearSelection()
                            onNotice(t("已复制所选文字"))
                        },
                        onDismiss = { controller.clearSelection() },
                        modifier = Modifier.align(Alignment.BottomCenter).padding(horizontal = 12.dp, vertical = 12.dp),
                    )
                }

                controller.openMark?.let { om ->
                    MediaMarkInspectorBar(
                        openMark = om,
                        onChangeStyle = { controller.updateOpenMarkStyle(it) },
                        onEditNote = { onOpenThoughtForMark(om) },
                        onCopy = {
                            controller.copyText(om.mark.text)
                            controller.dismissCards()
                            onNotice(t("已复制所选文字"))
                        },
                        onDelete = { controller.deleteOpenMark() },
                        onDismiss = { controller.dismissCards() },
                        modifier = Modifier.align(Alignment.BottomCenter).padding(horizontal = 12.dp, vertical = 12.dp),
                    )
                }
            }
        }
    }
}

@Composable
internal fun PodcastCoverStage(
    issue: PodcastIssue,
    hub: PodcastHub,
    spoken: List<MagazineSentence>,
    activeSentenceID: String?,
    onSwitchToPaper: () -> Unit,
    modifier: Modifier = Modifier,
) {
    val activeLine = remember(spoken, activeSentenceID) {
        spoken.firstOrNull { it.id == activeSentenceID }
    }
    Column(
        modifier = modifier
            .fillMaxSize()
            .verticalScroll(rememberScrollState())
            .padding(horizontal = 24.dp, vertical = 24.dp),
        horizontalAlignment = Alignment.CenterHorizontally,
        verticalArrangement = Arrangement.spacedBy(16.dp),
    ) {
        Spacer(Modifier.height(10.dp))
        PodcastShowMark(
            title = if (issue.studioKind != null) t("书房电台") else issue.showTitle,
            artworkURL = issue.artworkUrl,
            isStudio = issue.studioKind != null,
            size = 184.dp,
        )
        Column(horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(6.dp)) {
            Text(
                issue.title,
                fontFamily = YY.serif,
                fontWeight = FontWeight.SemiBold,
                fontSize = 19.sp,
                lineHeight = 26.sp,
                color = YY.c.t1,
                textAlign = TextAlign.Center,
            )
            Text(
                "${issue.showTitle} · ${PodcastFormat.compactDuration(issue.durationSec)}",
                fontSize = 12.5.sp,
                color = YY.c.t3,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis,
            )
        }
        if (activeLine != null) {
            Column(
                modifier = Modifier
                    .fillMaxWidth()
                    .widthIn(max = 420.dp)
                    .clip(RoundedCornerShape(14.dp))
                    .background(YY.c.card)
                    .border(0.5.dp, YY.c.line, RoundedCornerShape(14.dp))
                    .clickable(onClick = onSwitchToPaper)
                    .padding(14.dp),
                verticalArrangement = Arrangement.spacedBy(4.dp),
            ) {
                activeLine.speaker?.takeIf { it.isNotBlank() }?.let { sp ->
                    Text(sp, fontSize = 11.sp, fontWeight = FontWeight.SemiBold, color = YY.tint.accent)
                }
                Text(
                    activeLine.textOrig,
                    fontFamily = YY.serif,
                    fontSize = 14.5.sp,
                    lineHeight = 22.sp,
                    color = YY.c.t1,
                    maxLines = 3,
                    overflow = TextOverflow.Ellipsis,
                )
            }
        }
        if (issue.chapters.isNotEmpty()) {
            Row(
                modifier = Modifier.fillMaxWidth().horizontalScroll(rememberScrollState()),
                horizontalArrangement = Arrangement.spacedBy(6.dp),
            ) {
                for (ch in issue.chapters) {
                    PodcastPaperPill(
                        title = "${PodcastFormat.clock(ch.startSec)} ${ch.title}",
                        height = 26.dp,
                        horizontalPadding = 10.dp,
                    ) {
                        hub.start(issue, from = ch.startSec)
                    }
                }
            }
        }
        PodcastPaperPill(
            title = t("切回访谈书页"),
            icon = Icons.book,
            accent = true,
            height = 30.dp,
            horizontalPadding = 14.dp,
            onClick = onSwitchToPaper,
        )
    }
}

@Composable
internal fun PodcastMediaSheetsHost(
    issue: PodcastIssue,
    controller: MediaReaderController,
    spoken: List<MagazineSentence>,
    activeSentenceID: String?,
    track: PodcastTrack,
    typesetShown: Boolean,
    companionShown: Boolean,
    companionQuote: String?,
    thoughtSelection: TextSelection?,
    editingMark: MediaReaderMark?,
    onDismissTypeset: () -> Unit,
    onDismissCompanion: () -> Unit,
    onDismissThoughtSelection: () -> Unit,
    onSaveSelectionThought: (TextSelection, String) -> Unit,
    onDismissEditMark: () -> Unit,
    onSaveMarkThought: (MediaReaderMark, String?) -> Unit,
    onSaveCompanionAsNote: (String) -> Unit,
    onNotice: (String) -> Unit,
) {
    if (typesetShown) {
        MediaTypesetSheet(controller = controller, onDismiss = onDismissTypeset)
    }
    controller.lookup?.let { wl ->
        MediaWordLookupSheet(
            lookup = wl,
            onToggleVocab = { controller.toggleLookupVocab() },
            onDismiss = { controller.closeLookup() },
        )
    }
    controller.sentenceTranslation?.let { st ->
        MediaSentenceTranslateSheet(
            translation = st,
            onCopy = {
                controller.copyText(it)
                onNotice(t("已复制译文"))
            },
            onDismiss = { controller.sentenceTranslation = null },
        )
    }
    if (companionShown) {
        MediaCompanionSheet(
            title = "${issue.showTitle} · ${issue.title}",
            initialQuote = companionQuote,
            transcriptWindowProvider = { podcastTranscriptWindow(issue, spoken, activeSentenceID, track) },
            onSaveThought = if (spoken.isNotEmpty()) onSaveCompanionAsNote else null,
            onCopy = {
                controller.copyText(it)
                onNotice(t("已复制回答"))
            },
            onDismiss = onDismissCompanion,
        )
    }
    thoughtSelection?.let { sel ->
        ThoughtDialog(
            initial = "",
            quote = sel.text,
            subtitle = issue.title,
            currentStyle = controller.lastStyle,
            onCopy = { controller.copyText(it) },
            onStyleChange = { controller.lastStyle = it },
        ) { result ->
            onDismissThoughtSelection()
            if (result != null) onSaveSelectionThought(sel, result)
        }
    }
    editingMark?.let { m ->
        ThoughtDialog(
            initial = m.note.orEmpty(),
            quote = m.text,
            subtitle = issue.title,
            currentStyle = m.style,
            onCopy = { controller.copyText(it) },
            onStyleChange = { controller.updateOpenMarkStyle(it) },
        ) { result ->
            onDismissEditMark()
            if (result != null) onSaveMarkThought(m, result)
        }
    }
}
