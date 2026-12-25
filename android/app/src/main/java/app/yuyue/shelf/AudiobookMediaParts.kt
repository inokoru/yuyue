package app.yuyue.shelf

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
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.LinearProgressIndicator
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
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.media3.common.util.UnstableApi
import app.yuyue.design.BookVolumeButton
import app.yuyue.design.ButtonKind
import app.yuyue.design.ButtonSize
import app.yuyue.design.Icons
import app.yuyue.design.YY
import app.yuyue.design.YYButton
import app.yuyue.design.YYSegments
import app.yuyue.design.pressable
import app.yuyue.design.yyCard
import app.yuyue.library.Library
import app.yuyue.reader.MediaCompanionSheet
import app.yuyue.reader.MediaMarkInspectorBar
import app.yuyue.reader.MediaMarksStore
import app.yuyue.reader.MediaReaderController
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
import app.yuyue.speech.AudiobookLiveTranscript
import app.yuyue.speech.AudiobookPlayer
import app.yuyue.speech.AudiobookTranscriptLine
import app.yuyue.t
import uniffi.yuyue_core.MarkStyle
import java.io.File
import java.util.UUID
import kotlin.math.max
import uniffi.yuyue_core.TextPoint as CoreTextPoint

internal fun findActiveAudiobookLineIndex(lines: List<AudiobookTranscriptLine>, sec: Double): Int? {
    if (lines.isEmpty()) return null
    val exact = lines.indexOfFirst { sec >= it.startSec - 0.08 && sec <= it.endSec + 0.12 }
    if (exact >= 0) return exact
    val lastBefore = lines.indexOfLast { sec >= it.startSec }
    return if (lastBefore >= 0) lastBefore else 0
}

internal fun audiobookTranscriptWindow(lines: List<AudiobookTranscriptLine>, atSec: Double): String {
    if (lines.isEmpty()) return ""
    val idx = findActiveAudiobookLineIndex(lines, atSec) ?: 0
    val lo = max(0, idx - 4)
    val hi = minOf(lines.lastIndex, idx + 4)
    return lines.subList(lo, hi + 1).joinToString("\n") { it.text }
}

internal fun standaloneAudiobookMarksFile(library: Library, bookID: String): File =
    File(File(File(library.dataDir, "audiobooks"), bookID), "media_marks.json")

internal fun loadAudiobookChapterMarks(
    library: Library,
    bookID: String,
    chapter: Int,
    paired: Boolean,
    lines: List<AudiobookTranscriptLine>,
): List<MediaReaderMark> {
    val sec = chapter.coerceAtLeast(0).toUInt()
    if (paired) {
        val raw = runCatching { library.core.marks(bookID) }.getOrDefault(emptyList())
        return raw.filter { it.section == sec }.map { m ->
            val line = lines.getOrNull(m.start.sentence.toInt())
            MediaReaderMark(
                id = m.id,
                section = m.section,
                start = m.start,
                end = m.end,
                text = m.text,
                style = m.style,
                note = m.note,
                startSec = line?.startSec,
                endSec = line?.endSec,
                createdAt = m.at,
            )
        }
    }
    return MediaMarksStore.load(standaloneAudiobookMarksFile(library, bookID)).filter { it.section == sec }
}

internal fun saveAudiobookMark(
    library: Library,
    bookID: String,
    chapter: Int,
    paired: Boolean,
    lines: List<AudiobookTranscriptLine>,
    selection: TextSelection,
    style: MarkStyle,
    note: String?,
): MediaReaderMark? {
    val sec = chapter.coerceAtLeast(0).toUInt()
    val start = CoreTextPoint(max(0, selection.start.s).toUInt(), max(0, selection.start.o).toUInt())
    val end = CoreTextPoint(max(0, selection.end.s).toUInt(), max(0, selection.end.o).toUInt())
    val line = lines.getOrNull(selection.start.s)
    if (paired) {
        val created = runCatching {
            library.core.addMark(bookID, sec, start, end, selection.text.trim(), style, note?.takeIf { it.isNotBlank() })
        }.getOrNull() ?: return null
        library.notesChanged()
        return MediaReaderMark(
            id = created.id,
            section = created.section,
            start = created.start,
            end = created.end,
            text = created.text,
            style = created.style,
            note = created.note,
            startSec = line?.startSec,
            endSec = line?.endSec,
            createdAt = created.at,
        )
    }
    val file = standaloneAudiobookMarksFile(library, bookID)
    val all = MediaMarksStore.load(file).toMutableList()
    val created = MediaReaderMark(
        id = UUID.randomUUID().toString(),
        section = sec,
        start = start,
        end = end,
        text = selection.text.trim(),
        style = style,
        note = note?.takeIf { it.isNotBlank() },
        startSec = line?.startSec,
        endSec = line?.endSec,
        createdAt = System.currentTimeMillis(),
    )
    all.add(0, created)
    MediaMarksStore.save(file, all)
    return created
}

internal fun updateAudiobookMarkStyle(
    library: Library,
    bookID: String,
    paired: Boolean,
    mark: MediaReaderMark,
    style: MarkStyle,
) {
    if (paired) {
        runCatching { library.core.setMarkStyle(bookID, mark.id, style) }
        library.notesChanged()
        return
    }
    val file = standaloneAudiobookMarksFile(library, bookID)
    val next = MediaMarksStore.load(file).map { if (it.id == mark.id) it.copy(style = style) else it }
    MediaMarksStore.save(file, next)
}

internal fun updateAudiobookMarkNote(
    library: Library,
    bookID: String,
    paired: Boolean,
    mark: MediaReaderMark,
    note: String?,
) {
    val cleaned = note?.trim()?.takeIf { it.isNotEmpty() }
    if (paired) {
        runCatching { library.core.setMarkNote(bookID, mark.id, cleaned) }
        library.notesChanged()
        return
    }
    val file = standaloneAudiobookMarksFile(library, bookID)
    val next = MediaMarksStore.load(file).map { if (it.id == mark.id) it.copy(note = cleaned) else it }
    MediaMarksStore.save(file, next)
}

internal fun updateAudiobookMarkRange(
    library: Library,
    bookID: String,
    paired: Boolean,
    lines: List<AudiobookTranscriptLine>,
    mark: MediaReaderMark,
    start: CoreTextPoint,
    end: CoreTextPoint,
    text: String,
) {
    if (paired) {
        runCatching { library.core.setMarkRange(bookID, mark.id, start, end, text) }
        library.notesChanged()
        return
    }
    val file = standaloneAudiobookMarksFile(library, bookID)
    val sLine = lines.getOrNull(start.sentence.toInt())
    val eLine = lines.getOrNull(end.sentence.toInt())
    val next = MediaMarksStore.load(file).map {
        if (it.id == mark.id) {
            it.copy(
                start = start,
                end = end,
                text = text,
                startSec = sLine?.startSec ?: it.startSec,
                endSec = eLine?.endSec ?: it.endSec,
            )
        } else it
    }
    MediaMarksStore.save(file, next)
}

internal fun deleteAudiobookMark(
    library: Library,
    bookID: String,
    paired: Boolean,
    mark: MediaReaderMark,
) {
    if (paired) {
        runCatching { library.core.deleteMark(bookID, mark.id) }
        library.notesChanged()
        return
    }
    val file = standaloneAudiobookMarksFile(library, bookID)
    val next = MediaMarksStore.load(file).filterNot { it.id == mark.id }
    MediaMarksStore.save(file, next)
}

/**
 * Isolated recomposition scope so 150ms `player.time` updates never recompose the outer
 * `AudiobookScreen` tree or WebView host.
 */
@UnstableApi
@Composable
internal fun AudiobookPlaybackBridge(
    player: AudiobookPlayer,
    controller: MediaReaderController,
    lines: List<AudiobookTranscriptLine>,
) {
    val sec = player.time
    val playing = player.isPlaying
    LaunchedEffect(sec, playing, lines) {
        if (lines.isEmpty()) {
            controller.syncPlayback(null, 0.0, 0.0, false)
            return@LaunchedEffect
        }
        val idx = findActiveAudiobookLineIndex(lines, sec)
        val line = idx?.let { lines.getOrNull(it) }
        val durMs = if (line != null) max(800.0, (line.endSec - line.startSec) * 1000.0) else 1500.0
        val elapsedMs = if (line != null) max(0.0, (sec - line.startSec) * 1000.0) else 0.0
        controller.syncPlayback(idx, elapsedMs, durMs, playing)
    }
}

@UnstableApi
@Composable
internal fun AudiobookTopBar(
    player: AudiobookPlayer,
    controller: MediaReaderController,
    listenOnly: Boolean,
    volumeShown: Boolean,
    onToggleListenOnly: (Boolean) -> Unit,
    onToggleSearch: () -> Unit,
    onToggleBilingual: () -> Unit,
    onOpenTypeset: () -> Unit,
    onOpenCompanion: () -> Unit,
    onOpenVolume: () -> Unit,
    onClose: () -> Unit,
    modifier: Modifier = Modifier,
) {
    Row(
        modifier = modifier
            .fillMaxWidth()
            .padding(horizontal = 10.dp, vertical = 4.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(4.dp),
    ) {
        Box(
            Modifier
                .size(40.dp)
                .clip(CircleShape)
                .pressable(label = t("收起"), scale = 0.92f, onClick = onClose),
            contentAlignment = Alignment.Center,
        ) {
            Icon(Icons.chevronDown, t("收起"), tint = YY.c.t1, modifier = Modifier.size(21.dp))
        }

        YYSegments(
            items = listOf(false to t("书页"), true to t("只听")),
            selection = listenOnly,
            onSelect = onToggleListenOnly,
            small = true,
            modifier = Modifier.width(106.dp),
        )

        Spacer(Modifier.weight(1f))

        if (!listenOnly) {
            AudiobookTopIcon(Icons.search, t("搜索"), active = controller.searchShown, onClick = onToggleSearch)
            AudiobookTopTextButton(
                label = if (controller.isTranslating) "译…" else t("译"),
                active = controller.translateMode != TranslateMode.OFF,
                onClick = onToggleBilingual,
            )
            AudiobookTopTextButton(label = "Aa", active = false, onClick = onOpenTypeset)
            AudiobookTopIcon(Icons.sparkle, t("问书伴"), active = false, onClick = onOpenCompanion)
        }

        BookVolumeButton(
            followSystem = player.followSystemVolume,
            volume = player.bookVolume,
            active = volumeShown,
            onClick = onOpenVolume,
        )
    }
}

@Composable
private fun AudiobookTopIcon(
    icon: androidx.compose.ui.graphics.vector.ImageVector,
    label: String,
    active: Boolean,
    onClick: () -> Unit,
) {
    Box(
        modifier = Modifier
            .size(34.dp)
            .clip(CircleShape)
            .background(if (active) YY.tint.accentSoft else Color.Transparent)
            .clickable(onClickLabel = label, onClick = onClick),
        contentAlignment = Alignment.Center,
    ) {
        Icon(icon, label, tint = if (active) YY.tint.accent else YY.c.t1, modifier = Modifier.size(17.dp))
    }
}

@Composable
private fun AudiobookTopTextButton(
    label: String,
    active: Boolean,
    onClick: () -> Unit,
) {
    Box(
        modifier = Modifier
            .height(30.dp)
            .clip(RoundedCornerShape(8.dp))
            .background(if (active) YY.tint.accentSoft else Color.Transparent)
            .clickable(onClick = onClick)
            .padding(horizontal = 7.dp),
        contentAlignment = Alignment.Center,
    ) {
        Text(
            label,
            fontSize = 13.sp,
            fontWeight = FontWeight.SemiBold,
            color = if (active) YY.tint.accent else YY.c.t1,
        )
    }
}

@Composable
internal fun AudiobookLangPickerChip(
    live: AudiobookLiveTranscript,
    bookID: String,
    onPicked: (String) -> Unit,
) {
    var open by remember { mutableStateOf(false) }
    val currentCode = live.transcriptLanguage(bookID)
    val currentLabel = live.transcriptLanguageLabel(bookID)
    Box {
        Row(
            modifier = Modifier
                .clip(RoundedCornerShape(8.dp))
                .background(YY.c.inset)
                .border(0.5.dp, YY.c.line, RoundedCornerShape(8.dp))
                .clickable { open = true }
                .padding(horizontal = 9.dp, vertical = 5.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(4.dp),
        ) {
            Text(currentLabel, fontSize = 11.5.sp, fontWeight = FontWeight.Medium, color = YY.c.t1)
            Icon(Icons.chevronDown, null, tint = YY.c.t3, modifier = Modifier.size(12.dp))
        }
        DropdownMenu(open, { open = false }, containerColor = YY.c.card) {
            for ((code, label) in AudiobookLiveTranscript.languageOptions()) {
                val selected = code == currentCode
                DropdownMenuItem(
                    text = { Text(label, fontWeight = if (selected) FontWeight.SemiBold else FontWeight.Normal, color = YY.c.t1) },
                    trailingIcon = { if (selected) Icon(Icons.check, null, tint = YY.tint.accent, modifier = Modifier.size(14.dp)) },
                    onClick = {
                        open = false
                        live.setTranscriptLanguage(code, bookID)
                        onPicked(code)
                    },
                )
            }
        }
    }
}

@UnstableApi
@Composable
internal fun AudiobookLiveBanner(
    library: Library,
    player: AudiobookPlayer,
    onRestartWithLang: () -> Unit,
) {
    val live = library.recordings.liveTranscript
    val key = AudiobookLiveTranscript.key(player.bookID, player.chapter)
    val busy = live.isTranscribing(player.bookID, player.chapter)
    val statusText = live.status[key]
    val frac = live.fraction[key] ?: 0.0
    if (!busy && statusText == null) return
    Column(
        modifier = Modifier
            .fillMaxWidth()
            .background(YY.c.card)
            .padding(horizontal = 14.dp, vertical = 7.dp),
        verticalArrangement = Arrangement.spacedBy(5.dp),
    ) {
        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            CircularProgressIndicator(Modifier.size(13.dp), strokeWidth = 1.8.dp, color = YY.tint.accent)
            Text(
                statusText ?: t("边听边转中…"),
                fontSize = 11.5.sp,
                color = YY.c.t2,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis,
                modifier = Modifier.weight(1f),
            )
            AudiobookLangPickerChip(live, player.bookID) { onRestartWithLang() }
            Text(
                t("取消"),
                fontSize = 11.5.sp,
                color = YY.c.t3,
                modifier = Modifier
                    .clip(RoundedCornerShape(6.dp))
                    .clickable { live.cancelChapter(player.bookID, player.chapter) }
                    .padding(horizontal = 6.dp, vertical = 3.dp),
            )
        }
        LinearProgressIndicator(
            progress = { frac.toFloat().coerceIn(0.02f, 1f) },
            modifier = Modifier.fillMaxWidth().height(2.dp),
            color = YY.tint.accent,
            trackColor = YY.c.inset,
        )
    }
}

@UnstableApi
@Composable
internal fun AudiobookEmptyPaperCard(
    library: Library,
    player: AudiobookPlayer,
    onStartTranscribe: (forceRestart: Boolean) -> Unit,
    modifier: Modifier = Modifier,
) {
    val live = library.recordings.liveTranscript
    val key = AudiobookLiveTranscript.key(player.bookID, player.chapter)
    val busy = live.isTranscribing(player.bookID, player.chapter)
    val statusText = live.status[key]
    val errText = live.error[key]
    Box(
        modifier = modifier
            .fillMaxSize()
            .background(YY.c.bg)
            .padding(horizontal = 20.dp),
        contentAlignment = Alignment.Center,
    ) {
        Column(
            modifier = Modifier
                .fillMaxWidth()
                .yyCard(16.dp)
                .padding(18.dp),
            verticalArrangement = Arrangement.spacedBy(12.dp),
        ) {
            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                Icon(Icons.waveform, null, tint = YY.tint.accent, modifier = Modifier.size(18.dp))
                Text(player.title(player.chapter), style = YY.font(15f, FontWeight.Bold), color = YY.c.t1, maxLines = 2, overflow = TextOverflow.Ellipsis)
            }
            Text(
                when {
                    busy -> statusText ?: t("正在识别首屏文字…")
                    errText != null -> errText
                    else -> t("未配对电子书，可开启「边听边转」在纸页上同步跟读、划线、查词与问书伴。")
                },
                style = YY.font(12.5f),
                color = if (errText != null && !busy) YY.c.danger else YY.c.t2,
            )
            if (busy) {
                LinearProgressIndicator(
                    progress = { (live.fraction[key] ?: 0.05).toFloat().coerceIn(0.02f, 1f) },
                    modifier = Modifier.fillMaxWidth(),
                    color = YY.tint.accent,
                    trackColor = YY.c.inset,
                )
            }
            Row(
                modifier = Modifier.fillMaxWidth(),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(8.dp),
            ) {
                AudiobookLangPickerChip(live, player.bookID) {
                    if (busy) onStartTranscribe(true)
                }
                Spacer(Modifier.weight(1f))
                if (busy) {
                    YYButton(t("取消"), size = ButtonSize.Small) {
                        live.cancelChapter(player.bookID, player.chapter)
                    }
                } else {
                    YYButton(
                        title = if (errText != null) t("重试边听边转") else t("开启边听边转"),
                        kind = ButtonKind.Main,
                        size = ButtonSize.Small,
                    ) { onStartTranscribe(false) }
                }
            }
            PairCard(library, player.summary)
        }
    }
}

@UnstableApi
@Composable
internal fun AudiobookCoverLiveCard(
    library: Library,
    player: AudiobookPlayer,
    onStartAndOpenPaper: () -> Unit,
) {
    if (player.hasMap) return
    val live = library.recordings.liveTranscript
    val key = AudiobookLiveTranscript.key(player.bookID, player.chapter)
    val busy = live.isTranscribing(player.bookID, player.chapter)
    val hasLines = !live.lines[key].isNullOrEmpty()
    Row(
        modifier = Modifier
            .padding(top = YY.s(12))
            .fillMaxWidth()
            .yyCard(YY.s(14))
            .padding(horizontal = YY.s(12), vertical = YY.s(10)),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(8.dp),
    ) {
        Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
            Text(t("边听边转 · 纸页跟读"), style = YY.font(12f, FontWeight.SemiBold), color = YY.c.t1)
            Text(
                when {
                    busy -> live.status[key] ?: t("正在识别首屏文字…")
                    hasLines -> t("本集已有逐字稿，切到书页即可同步跟读与划线")
                    else -> t("离线识别本集文字，在书页中同步跟读、划线与查词")
                },
                style = YY.font(10f),
                color = YY.c.t3,
                maxLines = 2,
            )
        }
        AudiobookLangPickerChip(live, player.bookID) {}
        YYButton(
            title = if (hasLines || busy) t("看书页") else t("边听边转"),
            kind = ButtonKind.Main,
            size = ButtonSize.Small,
            onClick = onStartAndOpenPaper,
        )
    }
}

@UnstableApi
@Composable
internal fun AudiobookPaperStage(
    library: Library,
    player: AudiobookPlayer,
    controller: MediaReaderController,
    lines: List<AudiobookTranscriptLine>,
    onStartTranscribe: (Boolean) -> Unit,
    onOpenThoughtForSelection: (TextSelection) -> Unit,
    onOpenThoughtForMark: (MediaReaderOpenMark) -> Unit,
    onOpenCompanion: (String?) -> Unit,
    onOpenChapters: (Int) -> Unit,
    onOpenRecordingSettings: () -> Unit,
    modifier: Modifier = Modifier,
) {
    val live = library.recordings.liveTranscript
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

        if (!player.hasMap && lines.isNotEmpty()) {
            AudiobookLiveBanner(library, player) {
                live.cancelChapter(player.bookID, player.chapter)
                onStartTranscribe(true)
            }
        }

        if (lines.isEmpty()) {
            AudiobookEmptyPaperCard(
                library = library,
                player = player,
                onStartTranscribe = onStartTranscribe,
                modifier = Modifier.weight(1f).fillMaxWidth(),
            )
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
                            val ctx = lines.getOrNull(sel.start.s)?.text ?: sel.text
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
                            player.toast = Library.Toast(Library.Toast.Icon.Check, t("已复制所选文字"), "")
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
                            player.toast = Library.Toast(Library.Toast.Icon.Check, t("已复制所选文字"), "")
                        },
                        onDelete = { controller.deleteOpenMark() },
                        onDismiss = { controller.dismissCards() },
                        modifier = Modifier.align(Alignment.BottomCenter).padding(horizontal = 12.dp, vertical = 12.dp),
                    )
                }
            }
        }

        AudiobookPaperDock(
            player = player,
            onOpenChapters = onOpenChapters,
            onOpenRecordingSettings = onOpenRecordingSettings,
        )
    }
}

@UnstableApi
@Composable
private fun AudiobookPaperDock(
    player: AudiobookPlayer,
    onOpenChapters: (Int) -> Unit,
    onOpenRecordingSettings: () -> Unit,
) {
    Column(
        modifier = Modifier
            .fillMaxWidth()
            .background(YY.c.card),
    ) {
        HorizontalDivider(color = YY.c.line, thickness = 0.5.dp)
        Column(Modifier.padding(horizontal = 14.dp, vertical = 6.dp)) {
            Scrubber(player, Modifier.height(32.dp))
            Times(player)
            NoticeLine(player)
            Row(
                modifier = Modifier.fillMaxWidth().padding(top = 4.dp),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.SpaceBetween,
            ) {
                Row(
                    modifier = Modifier.horizontalScroll(rememberScrollState()),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(2.dp),
                ) {
                    AudiobookDockChip(Icons.list, t("章节")) { onOpenChapters(0) }
                    AudiobookDockChip(Icons.bookmarkOutline, t("书签")) { onOpenChapters(1) }
                    if (player.hasMap) {
                        AudiobookDockChip(Icons.general, t("录音"), onClick = onOpenRecordingSettings)
                    }
                }
                Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                    Box(
                        Modifier.size(34.dp).clip(CircleShape).clickable(onClickLabel = t("后退 15 秒")) { player.skip(-AudiobookPlayer.BACK) },
                        contentAlignment = Alignment.Center,
                    ) {
                        Icon(Icons.back15, t("后退 15 秒"), tint = YY.c.t1, modifier = Modifier.size(19.dp))
                    }
                    Box(
                        Modifier
                            .size(42.dp)
                            .clip(CircleShape)
                            .background(YY.tint.black)
                            .pressable(label = if (player.isPlaying) t("暂停") else t("播放"), scale = 0.93f) { player.toggle() },
                        contentAlignment = Alignment.Center,
                    ) {
                        Icon(
                            if (player.isPlaying) Icons.pause else Icons.play,
                            null,
                            tint = YY.tint.onBlack,
                            modifier = Modifier.size(19.dp),
                        )
                    }
                    Box(
                        Modifier.size(34.dp).clip(CircleShape).clickable(onClickLabel = t("前进 30 秒")) { player.skip(AudiobookPlayer.AHEAD) },
                        contentAlignment = Alignment.Center,
                    ) {
                        Icon(Icons.ahead30, t("前进 30 秒"), tint = YY.c.t1, modifier = Modifier.size(19.dp))
                    }
                }
                Box(
                    Modifier
                        .size(36.dp)
                        .clip(CircleShape)
                        .combinedClickable(
                            onClickLabel = t("加书签"),
                            onLongClickLabel = t("标注刚听到的句子"),
                            onLongClick = { player.highlightHeard() },
                        ) { player.addBookmark() },
                    contentAlignment = Alignment.Center,
                ) {
                    Icon(Icons.bookmarkOutline, t("加书签"), tint = YY.c.t1, modifier = Modifier.size(17.dp))
                }
            }
        }
    }
}

@Composable
private fun AudiobookDockChip(
    icon: androidx.compose.ui.graphics.vector.ImageVector,
    label: String,
    onClick: () -> Unit,
) {
    Row(
        modifier = Modifier
            .clip(RoundedCornerShape(8.dp))
            .background(YY.c.inset)
            .clickable(onClick = onClick)
            .padding(horizontal = 8.dp, vertical = 5.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(4.dp),
    ) {
        Icon(icon, null, tint = YY.c.t2, modifier = Modifier.size(13.dp))
        Text(label, fontSize = 11.sp, color = YY.c.t1)
    }
}

@UnstableApi
@Composable
internal fun AudiobookMediaSheetsHost(
    player: AudiobookPlayer,
    controller: MediaReaderController,
    lines: List<AudiobookTranscriptLine>,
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
                player.toast = Library.Toast(Library.Toast.Icon.Check, t("已复制译文"), "")
            },
            onDismiss = { controller.sentenceTranslation = null },
        )
    }
    if (companionShown) {
        MediaCompanionSheet(
            title = "${player.summary.title} · ${player.title(player.chapter)}",
            initialQuote = companionQuote,
            transcriptWindowProvider = { audiobookTranscriptWindow(lines, player.time) },
            onSaveThought = if (lines.isNotEmpty()) onSaveCompanionAsNote else null,
            onCopy = {
                controller.copyText(it)
                player.toast = Library.Toast(Library.Toast.Icon.Check, t("已复制回答"), "")
            },
            onDismiss = onDismissCompanion,
        )
    }
    thoughtSelection?.let { sel ->
        ThoughtDialog(
            initial = "",
            quote = sel.text,
            subtitle = player.title(player.chapter),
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
            subtitle = player.title(player.chapter),
            currentStyle = m.style,
            onCopy = { controller.copyText(it) },
            onStyleChange = { controller.updateOpenMarkStyle(it) },
        ) { result ->
            onDismissEditMark()
            if (result != null) onSaveMarkThought(m, result)
        }
    }
}
