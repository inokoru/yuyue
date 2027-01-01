package app.yuyue.speech

import android.content.Context
import android.content.Intent
import android.net.Uri
import android.provider.DocumentsContract
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.Icon
import androidx.compose.material3.LinearProgressIndicator
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.Text
import androidx.compose.material3.rememberModalBottomSheetState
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
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.core.content.FileProvider
import app.yuyue.design.ButtonKind
import app.yuyue.design.ButtonSize
import app.yuyue.design.Icons
import app.yuyue.design.YY
import app.yuyue.design.YYButton
import app.yuyue.design.YYGroup
import app.yuyue.design.YYSheetDragHandle
import app.yuyue.design.YYSheetHeader
import app.yuyue.t
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import uniffi.yuyue_core.LrcLine
import uniffi.yuyue_core.LrcMeta
import uniffi.yuyue_core.YuyueCore
import uniffi.yuyue_core.formatLrc
import uniffi.yuyue_core.stripMp3MetadataAndDuration
import java.io.ByteArrayOutputStream
import java.io.File
import java.io.FileOutputStream
import java.nio.ByteBuffer
import java.nio.ByteOrder

/**
 * Synthesizes an entire book chapter with the active TTS voice, stitching raw MP3 frames
 * (via `stripMp3MetadataAndDuration`) or PCM16 WAV audio alongside a synchronized `.lrc` file
 * (via `formatLrc`).
 */
object ChapterAudioExport {
    enum class ExportContent {
        AUDIO_AND_LRC,
        AUDIO_ONLY,
        LRC_ONLY,
    }

    data class ExportResult(
        val audioFile: File?,
        val lrcFile: File?,
        val audioMime: String,
        val sentenceCount: Int,
        val durationMs: Long,
        val content: ExportContent = ExportContent.AUDIO_AND_LRC,
    ) {
        val exportedFiles: List<File>
            get() = listOfNotNull(audioFile, lrcFile)

        val exportedFilesWithMime: List<Pair<File, String>>
            get() = buildList {
                audioFile?.let { add(it to audioMime) }
                lrcFile?.let { add(it to "text/plain") }
            }
    }

    private sealed interface Chunk {
        data class Mp3(val frames: ByteArray, val durationMs: Long) : Chunk
        data class Pcm(val speech: Speech, val durationMs: Long) : Chunk
    }

    internal fun sanitizeFilename(raw: String, fallback: String): String {
        val cleaned = raw.trim()
            .replace(Regex("""[\\/:*?"<>|\r\n]+"""), " ")
            .replace(Regex("""\s+"""), " ")
            .trim()
            .take(64)
        return cleaned.ifEmpty { fallback }
    }

    internal fun buildStem(bookTitle: String, chapterTitle: String, sectionIndex: Int): String {
        val book = sanitizeFilename(bookTitle, "Book")
        val chap = sanitizeFilename(chapterTitle, "Chapter-${sectionIndex + 1}")
        return if (chap.equals(book, ignoreCase = true)) "$book - ${sectionIndex + 1}" else "$book - $chap"
    }

    suspend fun exportChapter(
        context: Context,
        core: YuyueCore,
        bookId: String,
        section: Int,
        bookTitle: String,
        chapterTitle: String,
        author: String?,
        voice: BookVoice,
        language: String,
        content: ExportContent = ExportContent.AUDIO_AND_LRC,
        onProgress: (done: Int, total: Int) -> Unit,
    ): ExportResult = withContext(Dispatchers.IO) {
        val rawSpoken = runCatching { core.spokenSentences(bookId, section.toUInt()) }.getOrDefault(emptyList())
        val rawDisplay = runCatching { core.sentences(bookId, section.toUInt()) }.getOrDefault(rawSpoken)
        val pairs = rawSpoken.mapIndexedNotNull { idx, spoken ->
            val s = spoken.trim()
            if (s.none { it.isLetterOrDigit() }) return@mapIndexedNotNull null
            val disp = rawDisplay.getOrNull(idx)?.trim().orEmpty().ifEmpty { s }
            s to disp
        }
        if (pairs.isEmpty()) throw IllegalStateException(t("本章暂无可导出的朗读文本"))

        val total = pairs.size
        withContext(Dispatchers.Main) { onProgress(0, total) }

        val needAudio = content != ExportContent.LRC_ONLY
        val needLrc = content != ExportContent.AUDIO_ONLY
        val chunks = if (needAudio) ArrayList<Chunk>(total) else null
        val lines = ArrayList<LrcLine>(total)
        var cursorMs = 0L
        var allMp3 = voice is CloudVoice

        for ((idx, pair) in pairs.withIndex()) {
            currentCoroutineContext().ensureActive()
            val (spokenText, displayText) = pair
            val durMs: Long = if (voice is CloudVoice && (allMp3 || !needAudio)) {
                val (bytes, ext) = voice.renderAudioBytes(spokenText, language)
                if (ext == "mp3") {
                    val stripped = stripMp3MetadataAndDuration(bytes)
                    if (stripped.frames.isNotEmpty() && stripped.durationMs > 0uL) {
                        val ms = stripped.durationMs.toLong()
                        chunks?.add(Chunk.Mp3(stripped.frames, ms))
                        ms
                    } else {
                        allMp3 = false
                        val speech = CloudVoice.decodeAudioBytes(bytes, ext)
                            ?: throw IllegalStateException(t("无法解析音频数据"))
                        val ms = (speech.samples.size.toLong() * 1000L) / speech.rate.coerceAtLeast(1)
                        chunks?.add(Chunk.Pcm(speech, ms))
                        ms
                    }
                } else {
                    allMp3 = false
                    val speech = CloudVoice.decodeAudioBytes(bytes, ext)
                        ?: throw IllegalStateException(t("无法解析音频数据"))
                    val ms = (speech.samples.size.toLong() * 1000L) / speech.rate.coerceAtLeast(1)
                    chunks?.add(Chunk.Pcm(speech, ms))
                    ms
                }
            } else {
                allMp3 = false
                val speech = voice.render(spokenText, language)
                    ?: throw IllegalStateException(t("朗读合成失败，请稍后重试"))
                val ms = (speech.samples.size.toLong() * 1000L) / speech.rate.coerceAtLeast(1)
                chunks?.add(Chunk.Pcm(speech, ms))
                ms
            }
            val startMs = cursorMs.coerceAtLeast(0L).toULong()
            cursorMs += durMs.coerceAtLeast(0L)
            val endMs = cursorMs.coerceAtLeast(0L).toULong()
            lines += LrcLine(startMs = startMs, endMs = endMs, text = displayText)
            withContext(Dispatchers.Main) { onProgress(idx + 1, total) }
        }

        val exportDir = File(context.cacheDir, "export/chapter-audio").apply { mkdirs() }
        val stem = buildStem(bookTitle, chapterTitle, section)

        val (audioFile, audioMime) = if (needAudio && chunks != null) {
            if (allMp3 && chunks.all { it is Chunk.Mp3 }) {
                val mp3File = File(exportDir, "$stem.mp3")
                FileOutputStream(mp3File).buffered().use { out ->
                    for (c in chunks) {
                        out.write((c as Chunk.Mp3).frames)
                    }
                }
                mp3File to "audio/mpeg"
            } else {
                val pcmChunks = chunks.map { c ->
                    when (c) {
                        is Chunk.Pcm -> c.speech
                        is Chunk.Mp3 -> CloudVoice.decodeAudioBytes(c.frames, "mp3")
                            ?: throw IllegalStateException(t("无法解析音频数据"))
                    }
                }
                val wavFile = File(exportDir, "$stem.wav")
                writeWav(wavFile, pcmChunks)
                wavFile to "audio/wav"
            }
        } else {
            null to "audio/mpeg"
        }

        val lrcFile = if (needLrc) {
            val lrcText = formatLrc(
                lines = lines,
                meta = LrcMeta(
                    title = chapterTitle.takeIf { it.isNotBlank() },
                    artist = author?.takeIf { it.isNotBlank() },
                    album = bookTitle.takeIf { it.isNotBlank() },
                ),
                enhanced = false,
            )
            File(exportDir, "$stem.lrc").also { it.writeText(lrcText, Charsets.UTF_8) }
        } else {
            null
        }

        ExportResult(
            audioFile = audioFile,
            lrcFile = lrcFile,
            audioMime = audioMime,
            sentenceCount = lines.size,
            durationMs = cursorMs,
            content = content,
        )
    }

    internal fun writeWav(dest: File, clips: List<Speech>) {
        val targetRate = clips.firstOrNull()?.rate?.takeIf { it > 0 } ?: 24_000
        val pcmOut = ByteArrayOutputStream()
        for (clip in clips) {
            val samples = if (clip.rate == targetRate || clip.rate <= 0) {
                clip.samples
            } else {
                resampleLinear(clip.samples, clip.rate, targetRate)
            }
            val buf = ByteBuffer.allocate(samples.size * 2).order(ByteOrder.LITTLE_ENDIAN)
            for (s in samples) buf.putShort(s)
            pcmOut.write(buf.array())
        }
        val pcmBytes = pcmOut.toByteArray()
        val dataSize = pcmBytes.size
        val header = ByteBuffer.allocate(44).order(ByteOrder.LITTLE_ENDIAN).apply {
            put("RIFF".toByteArray(Charsets.US_ASCII))
            putInt(36 + dataSize)
            put("WAVE".toByteArray(Charsets.US_ASCII))
            put("fmt ".toByteArray(Charsets.US_ASCII))
            putInt(16)
            putShort(1) // PCM
            putShort(1) // mono
            putInt(targetRate)
            putInt(targetRate * 2) // byteRate
            putShort(2) // blockAlign
            putShort(16) // bitsPerSample
            put("data".toByteArray(Charsets.US_ASCII))
            putInt(dataSize)
        }
        FileOutputStream(dest).use { out ->
            out.write(header.array())
            out.write(pcmBytes)
        }
    }

    private fun resampleLinear(input: ShortArray, fromRate: Int, toRate: Int): ShortArray {
        if (input.isEmpty() || fromRate <= 0 || toRate <= 0) return input
        val outLen = ((input.size.toLong() * toRate) / fromRate).toInt().coerceAtLeast(1)
        val out = ShortArray(outLen)
        val ratio = fromRate.toDouble() / toRate.toDouble()
        for (i in 0 until outLen) {
            val pos = i * ratio
            val idx = pos.toInt().coerceIn(0, input.lastIndex)
            val next = (idx + 1).coerceAtMost(input.lastIndex)
            val frac = pos - idx
            val sample = input[idx] * (1.0 - frac) + input[next] * frac
            out[i] = sample.toInt().coerceIn(Short.MIN_VALUE.toInt(), Short.MAX_VALUE.toInt()).toShort()
        }
        return out
    }

    fun saveFilesToTree(context: Context, treeUri: Uri, files: List<Pair<File, String>>): Boolean {
        val resolver = context.contentResolver
        val treeDocId = DocumentsContract.getTreeDocumentId(treeUri)
        val parentDocUri = DocumentsContract.buildDocumentUriUsingTree(treeUri, treeDocId)
        for ((file, mime) in files) {
            val created = DocumentsContract.createDocument(resolver, parentDocUri, mime, file.name) ?: return false
            resolver.openOutputStream(created)?.use { out ->
                file.inputStream().use { it.copyTo(out) }
            } ?: return false
        }
        return true
    }

    fun shareFiles(context: Context, files: List<Pair<File, String>>, chooserTitle: String) {
        if (files.isEmpty()) return
        val authority = "${context.packageName}.files"
        val uris = ArrayList<Uri>(files.size)
        for ((file, _) in files) {
            uris.add(FileProvider.getUriForFile(context, authority, file))
        }
        val intent = if (uris.size == 1) {
            Intent(Intent.ACTION_SEND).apply {
                type = files[0].second
                putExtra(Intent.EXTRA_STREAM, uris[0])
                addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
            }
        } else {
            Intent(Intent.ACTION_SEND_MULTIPLE).apply {
                type = "*/*"
                putParcelableArrayListExtra(Intent.EXTRA_STREAM, uris)
                addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
            }
        }
        val chooser = Intent.createChooser(intent, chooserTitle).apply {
            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        }
        context.startActivity(chooser)
    }
}

private enum class ChapterExportPhase {
    Idle,
    Running,
    Done,
    Failed,
}

private fun exportedStatusLabel(content: ChapterAudioExport.ExportContent): String = when (content) {
    ChapterAudioExport.ExportContent.AUDIO_AND_LRC -> t("已导出音频与 LRC 字幕")
    ChapterAudioExport.ExportContent.AUDIO_ONLY -> t("已导出音频")
    ChapterAudioExport.ExportContent.LRC_ONLY -> t("已导出 LRC 字幕")
}

private fun exportActionLabel(content: ChapterAudioExport.ExportContent): String = when (content) {
    ChapterAudioExport.ExportContent.AUDIO_AND_LRC -> t("导出音频与 LRC")
    ChapterAudioExport.ExportContent.AUDIO_ONLY -> t("导出音频")
    ChapterAudioExport.ExportContent.LRC_ONLY -> t("导出 LRC 字幕")
}

/** Focused sheet for exporting the current book chapter's TTS audio and/or synchronized `.lrc` subtitles. */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun ChapterAudioExportSheet(
    core: YuyueCore,
    bookId: String,
    section: Int,
    bookTitle: String,
    chapterTitle: String,
    author: String?,
    voice: BookVoice,
    language: String,
    dismiss: () -> Unit,
) {
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    var selectedContent by remember { mutableStateOf(ChapterAudioExport.ExportContent.AUDIO_AND_LRC) }
    var overrideVoice by remember { mutableStateOf<BookVoice?>(null) }
    var voicePickerOpen by remember { mutableStateOf(false) }
    var availableVoices by remember { mutableStateOf<List<BookVoice>>(listOf(voice)) }
    var phase by remember { mutableStateOf(ChapterExportPhase.Idle) }
    var done by remember { mutableIntStateOf(0) }
    var total by remember { mutableIntStateOf(0) }
    var result by remember { mutableStateOf<ChapterAudioExport.ExportResult?>(null) }
    var errorText by remember { mutableStateOf<String?>(null) }
    var savedMessage by remember { mutableStateOf<String?>(null) }
    var job by remember { mutableStateOf<Job?>(null) }

    val activeVoice = overrideVoice ?: voice
    val isVoiceOverridden = overrideVoice != null && overrideVoice?.id != voice.id

    LaunchedEffect(language, bookId, voice.id) {
        val loaded = withContext(Dispatchers.IO) {
            runCatching { Voices.all(language, bookId) }.getOrDefault(emptyList())
        }
        val ordered = ArrayList<BookVoice>(loaded.size + 1)
        ordered.add(voice)
        for (v in loaded) {
            if (v.id != voice.id && ordered.none { it.id == v.id }) ordered.add(v)
        }
        availableVoices = ordered
    }

    val treeLauncher = rememberLauncherForActivityResult(ActivityResultContracts.OpenDocumentTree()) { uri ->
        val res = result ?: return@rememberLauncherForActivityResult
        if (uri == null) return@rememberLauncherForActivityResult
        scope.launch {
            val ok = withContext(Dispatchers.IO) {
                runCatching {
                    ChapterAudioExport.saveFilesToTree(context, uri, res.exportedFilesWithMime)
                }.getOrDefault(false)
            }
            savedMessage = if (ok) exportedStatusLabel(res.content) else t("保存失败，请重试")
        }
    }

    fun startExport() {
        job?.cancel()
        done = 0
        total = 0
        errorText = null
        savedMessage = null
        result = null
        phase = ChapterExportPhase.Running
        voicePickerOpen = false
        val contentChoice = selectedContent
        val voiceChoice = activeVoice
        job = scope.launch {
            try {
                val res = ChapterAudioExport.exportChapter(
                    context = context,
                    core = core,
                    bookId = bookId,
                    section = section,
                    bookTitle = bookTitle,
                    chapterTitle = chapterTitle,
                    author = author,
                    voice = voiceChoice,
                    language = language,
                    content = contentChoice,
                    onProgress = { d, tot ->
                        done = d
                        total = tot
                    },
                )
                result = res
                phase = ChapterExportPhase.Done
            } catch (e: CancellationException) {
                throw e
            } catch (e: Throwable) {
                errorText = (e as? CloudVoice.Failure)?.message?.takeIf { it.isNotBlank() }
                    ?: (e as? SystemVoice.Failure)?.message?.takeIf { it.isNotBlank() }
                    ?: e.message?.takeIf { it.isNotBlank() }
                    ?: t("导出失败，请重试")
                phase = ChapterExportPhase.Failed
            }
        }
    }

    DisposableEffect(Unit) {
        onDispose { job?.cancel() }
    }

    ModalBottomSheet(
        onDismissRequest = {
            job?.cancel()
            dismiss()
        },
        sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true),
        containerColor = YY.c.bg,
        dragHandle = { YYSheetDragHandle() },
    ) {
        Column(
            Modifier
                .fillMaxWidth()
                .navigationBarsPadding()
                .padding(horizontal = 16.dp)
                .padding(bottom = 24.dp),
            verticalArrangement = Arrangement.spacedBy(12.dp),
        ) {
            if (phase == ChapterExportPhase.Idle && voicePickerOpen) {
                Row(
                    Modifier.fillMaxWidth(),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(4.dp),
                ) {
                    Box(
                        Modifier
                            .size(28.dp)
                            .clip(CircleShape)
                            .clickable(onClickLabel = t("返回")) { voicePickerOpen = false },
                        contentAlignment = Alignment.Center,
                    ) {
                        Icon(Icons.chevronLeft, t("返回"), tint = YY.c.t2, modifier = Modifier.size(16.dp))
                    }
                    Box(Modifier.weight(1f)) {
                        YYSheetHeader(
                            title = t("选择本次导出声音"),
                            subtitle = t("仅本次"),
                            close = {
                                job?.cancel()
                                dismiss()
                            },
                        )
                    }
                }
                ExportVoiceInlinePicker(
                    voices = availableVoices,
                    defaultVoiceId = voice.id,
                    selectedVoiceId = activeVoice.id,
                    onSelect = { picked ->
                        overrideVoice = if (picked.id == voice.id) null else picked
                        voicePickerOpen = false
                    },
                )
                Row(
                    Modifier.fillMaxWidth().padding(horizontal = 2.dp),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                ) {
                    Text(
                        t("仅本次导出生效，不影响当前朗读"),
                        fontSize = 11.sp,
                        color = YY.c.t3,
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis,
                        modifier = Modifier.weight(1f),
                    )
                    if (isVoiceOverridden) {
                        Text(
                            t("恢复默认"),
                            fontSize = 11.sp,
                            fontWeight = FontWeight.Medium,
                            color = YY.c.ok,
                            modifier = Modifier.clickable {
                                overrideVoice = null
                                voicePickerOpen = false
                            },
                        )
                    }
                }
            } else {
                YYSheetHeader(
                    title = t("导出本章音频与字幕"),
                    subtitle = chapterTitle.ifBlank { bookTitle },
                    close = {
                        job?.cancel()
                        dismiss()
                    },
                )
                when (phase) {
                    ChapterExportPhase.Idle -> ExportSetupSection(
                        voiceLabel = Voices.title(activeVoice),
                        isCloud = activeVoice is CloudVoice,
                        isOverridden = isVoiceOverridden,
                        onOpenVoicePicker = { voicePickerOpen = true },
                        onRestoreDefaultVoice = { overrideVoice = null },
                        fileStem = remember(bookTitle, chapterTitle, section) {
                            ChapterAudioExport.buildStem(bookTitle, chapterTitle, section)
                        },
                        selectedContent = selectedContent,
                        onSelectContent = { selectedContent = it },
                        onCancel = dismiss,
                        onStart = ::startExport,
                    )
                    ChapterExportPhase.Running -> ExportProgressSection(
                        content = selectedContent,
                        done = done,
                        total = total,
                        onCancel = {
                            job?.cancel()
                            dismiss()
                        },
                    )
                    ChapterExportPhase.Failed -> {
                        Text(errorText ?: t("导出失败，请重试"), fontSize = 12.5.sp, color = YY.c.danger)
                        Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.End) {
                            YYButton(t("关闭"), ButtonKind.Raised, ButtonSize.Regular, onClick = dismiss)
                        }
                    }
                    ChapterExportPhase.Done -> {
                        val res = result
                        if (res != null) {
                            ExportDoneSection(
                                result = res,
                                savedMessage = savedMessage,
                                onSaveToFolder = { treeLauncher.launch(null) },
                                onShare = {
                                    ChapterAudioExport.shareFiles(
                                        context,
                                        res.exportedFilesWithMime,
                                        exportActionLabel(res.content),
                                    )
                                },
                            )
                        }
                    }
                }
            }
        }
    }
}

private fun exportVoiceSourceLabel(voice: BookVoice): String = when (voice) {
    is CloudVoice -> voice.provider.title
    is SystemVoice -> t("系统自带")
    else -> t("本机离线")
}

@Composable
private fun ExportVoiceHeaderRow(
    voiceLabel: String,
    isOverridden: Boolean,
    onOpen: () -> Unit,
    onRestoreDefault: () -> Unit,
) {
    val shape = RoundedCornerShape(12.dp)
    Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
        Row(
            Modifier
                .fillMaxWidth()
                .clip(shape)
                .background(YY.c.card)
                .border(0.5.dp, YY.c.line, shape)
                .clickable(onClick = onOpen)
                .padding(horizontal = 12.dp, vertical = 10.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(8.dp),
        ) {
            Box(
                Modifier
                    .size(24.dp)
                    .clip(CircleShape)
                    .background(YY.c.inset),
                contentAlignment = Alignment.Center,
            ) {
                Icon(Icons.waveform, null, tint = YY.c.t2, modifier = Modifier.size(13.dp))
            }
            Text(t("朗读声音"), fontSize = 12.sp, color = YY.c.t2)
            if (isOverridden) {
                Text(
                    t("仅本次"),
                    fontSize = 10.sp,
                    fontWeight = FontWeight.Medium,
                    color = YY.c.ok,
                    modifier = Modifier
                        .clip(RoundedCornerShape(5.dp))
                        .background(YY.c.ok.copy(alpha = 0.12f))
                        .padding(horizontal = 6.dp, vertical = 2.dp),
                )
            }
            Spacer(Modifier.weight(1f))
            Text(
                voiceLabel,
                fontSize = 12.5.sp,
                fontWeight = FontWeight.Medium,
                color = YY.c.t1,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis,
                modifier = Modifier.weight(1.4f, fill = false),
            )
            Icon(
                Icons.chevronRight,
                null,
                tint = YY.c.t3,
                modifier = Modifier.size(14.dp),
            )
        }
        if (isOverridden) {
            Row(
                Modifier.fillMaxWidth().padding(horizontal = 4.dp),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(8.dp),
            ) {
                Text(
                    t("仅本次导出生效，不影响当前朗读"),
                    fontSize = 11.sp,
                    color = YY.c.t3,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                    modifier = Modifier.weight(1f),
                )
                Text(
                    t("恢复默认"),
                    fontSize = 11.sp,
                    fontWeight = FontWeight.Medium,
                    color = YY.c.ok,
                    modifier = Modifier.clickable(onClick = onRestoreDefault),
                )
            }
        }
    }
}

@Composable
private fun ExportVoiceInlinePicker(
    voices: List<BookVoice>,
    defaultVoiceId: String,
    selectedVoiceId: String,
    onSelect: (BookVoice) -> Unit,
) {
    var query by remember { mutableStateOf("") }
    var selectedSource by remember { mutableStateOf<String?>(null) }

    val sources = remember(voices) {
        voices.map(::exportVoiceSourceLabel).distinct()
    }
    val filtered = remember(voices, query, selectedSource) {
        val q = query.trim().lowercase()
        voices.filter { v ->
            if (selectedSource != null && exportVoiceSourceLabel(v) != selectedSource) return@filter false
            if (q.isEmpty()) return@filter true
            "${v.name} ${v.qualityName.orEmpty()} ${exportVoiceSourceLabel(v)}".lowercase().contains(q)
        }
    }

    val shape = RoundedCornerShape(12.dp)
    Column(
        Modifier
            .fillMaxWidth()
            .clip(shape)
            .background(YY.c.card)
            .border(0.5.dp, YY.c.line, shape)
            .padding(10.dp),
        verticalArrangement = Arrangement.spacedBy(8.dp),
    ) {
        if (voices.size > 6) {
            Row(
                Modifier
                    .fillMaxWidth()
                    .clip(RoundedCornerShape(8.dp))
                    .background(YY.c.inset)
                    .padding(horizontal = 9.dp, vertical = 7.dp),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(6.dp),
            ) {
                Icon(Icons.search, null, tint = YY.c.t3, modifier = Modifier.size(13.dp))
                Box(Modifier.weight(1f)) {
                    if (query.isEmpty()) {
                        Text(t("搜索声音名称或来源"), fontSize = 11.5.sp, color = YY.c.t3, maxLines = 1)
                    }
                    BasicTextField(
                        value = query,
                        onValueChange = { query = it },
                        singleLine = true,
                        textStyle = TextStyle(fontSize = 11.5.sp, color = YY.c.t1),
                        cursorBrush = SolidColor(YY.c.ok),
                        modifier = Modifier.fillMaxWidth(),
                    )
                }
                if (query.isNotEmpty()) {
                    Icon(
                        Icons.close,
                        null,
                        tint = YY.c.t3,
                        modifier = Modifier.size(13.dp).clickable { query = "" },
                    )
                }
            }
        }

        if (sources.size > 1) {
            Row(
                Modifier.fillMaxWidth().horizontalScroll(rememberScrollState()),
                horizontalArrangement = Arrangement.spacedBy(5.dp),
            ) {
                ExportSourceChip(t("全部"), selectedSource == null) { selectedSource = null }
                sources.forEach { src ->
                    ExportSourceChip(src, selectedSource == src) {
                        selectedSource = if (selectedSource == src) null else src
                    }
                }
            }
        }

        if (filtered.isEmpty()) {
            Box(Modifier.fillMaxWidth().padding(vertical = 24.dp), contentAlignment = Alignment.Center) {
                Text(t("未找到匹配的声音"), fontSize = 11.5.sp, color = YY.c.t3)
            }
        } else {
            Column(
                Modifier.fillMaxWidth().heightIn(min = 180.dp, max = 320.dp).verticalScroll(rememberScrollState()),
                verticalArrangement = Arrangement.spacedBy(3.dp),
            ) {
                filtered.forEach { item ->
                    ExportVoiceRow(
                        voice = item,
                        isDefault = item.id == defaultVoiceId,
                        selected = item.id == selectedVoiceId,
                        onClick = { onSelect(item) },
                    )
                }
            }
        }
    }
}

@Composable
private fun ExportSourceChip(label: String, active: Boolean, onClick: () -> Unit) {
    Text(
        label,
        fontSize = 10.5.sp,
        fontWeight = if (active) FontWeight.SemiBold else FontWeight.Normal,
        color = if (active) YY.c.ok else YY.c.t2,
        modifier = Modifier
            .clip(RoundedCornerShape(7.dp))
            .background(if (active) YY.c.ok.copy(alpha = 0.12f) else YY.c.inset)
            .clickable(onClick = onClick)
            .padding(horizontal = 8.dp, vertical = 4.dp),
    )
}

@Composable
private fun ExportVoiceRow(
    voice: BookVoice,
    isDefault: Boolean,
    selected: Boolean,
    onClick: () -> Unit,
) {
    val formatBadge = if (voice is CloudVoice) "MP3" else "WAV"
    Row(
        Modifier
            .fillMaxWidth()
            .clip(RoundedCornerShape(8.dp))
            .background(if (selected) YY.c.ok.copy(alpha = 0.11f) else Color.Transparent)
            .clickable(onClick = onClick)
            .padding(horizontal = 8.dp, vertical = 6.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(8.dp),
    ) {
        Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(1.dp)) {
            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(5.dp)) {
                Text(
                    voice.name,
                    fontSize = 12.sp,
                    fontWeight = FontWeight.Medium,
                    color = YY.c.t1,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                    modifier = Modifier.weight(1f, fill = false),
                )
                if (isDefault) {
                    Text(
                        t("当前"),
                        fontSize = 9.5.sp,
                        fontWeight = FontWeight.Medium,
                        color = YY.c.t2,
                        modifier = Modifier
                            .clip(RoundedCornerShape(4.dp))
                            .background(YY.c.inset)
                            .padding(horizontal = 5.dp, vertical = 1.dp),
                    )
                }
            }
            Text(
                voice.qualityName ?: exportVoiceSourceLabel(voice),
                fontSize = 10.5.sp,
                color = YY.c.t2,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis,
            )
        }
        Text(
            formatBadge,
            fontSize = 9.5.sp,
            fontFamily = FontFamily.Monospace,
            fontWeight = FontWeight.Medium,
            color = YY.c.t2,
            modifier = Modifier
                .clip(RoundedCornerShape(4.dp))
                .background(YY.c.inset)
                .padding(horizontal = 5.dp, vertical = 2.dp),
        )
        Box(
            Modifier
                .size(16.dp)
                .clip(CircleShape)
                .background(if (selected) YY.c.ok else Color.Transparent),
            contentAlignment = Alignment.Center,
        ) {
            if (selected) {
                Icon(Icons.check, null, tint = Color.White, modifier = Modifier.size(10.dp))
            }
        }
    }
}

@Composable
private fun ExportOptionCard(
    title: String,
    summary: String,
    badges: List<String>,
    selected: Boolean,
    onClick: () -> Unit,
) {
    val shape = RoundedCornerShape(12.dp)
    val borderColor = if (selected) YY.c.ok.copy(alpha = 0.45f) else YY.c.line
    val borderWidth = if (selected) 1.dp else 0.5.dp
    Row(
        Modifier
            .fillMaxWidth()
            .clip(shape)
            .background(YY.c.card)
            .border(borderWidth, borderColor, shape)
            .clickable(onClick = onClick)
            .padding(horizontal = 12.dp, vertical = 11.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(10.dp),
    ) {
        Box(
            Modifier
                .size(18.dp)
                .clip(CircleShape)
                .then(
                    if (selected) Modifier.background(YY.c.ok)
                    else Modifier.border(1.25.dp, YY.c.t3.copy(alpha = 0.45f), CircleShape),
                ),
            contentAlignment = Alignment.Center,
        ) {
            if (selected) {
                Icon(Icons.check, null, tint = Color.White, modifier = Modifier.size(11.dp))
            }
        }
        Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
            Text(title, fontSize = 13.sp, fontWeight = FontWeight.SemiBold, color = YY.c.t1, maxLines = 1)
            Text(summary, fontSize = 11.sp, color = YY.c.t2, maxLines = 1, overflow = TextOverflow.Ellipsis)
        }
        Row(horizontalArrangement = Arrangement.spacedBy(4.dp)) {
            badges.forEach { badge ->
                Text(
                    badge,
                    fontSize = 10.sp,
                    fontFamily = FontFamily.Monospace,
                    fontWeight = FontWeight.Medium,
                    color = if (selected) YY.c.t1 else YY.c.t2,
                    modifier = Modifier
                        .clip(RoundedCornerShape(5.dp))
                        .background(YY.c.inset)
                        .padding(horizontal = 6.dp, vertical = 2.5.dp),
                )
            }
        }
    }
}

@Composable
private fun ExportSetupSection(
    voiceLabel: String,
    isCloud: Boolean,
    isOverridden: Boolean,
    onOpenVoicePicker: () -> Unit,
    onRestoreDefaultVoice: () -> Unit,
    fileStem: String,
    selectedContent: ChapterAudioExport.ExportContent,
    onSelectContent: (ChapterAudioExport.ExportContent) -> Unit,
    onCancel: () -> Unit,
    onStart: () -> Unit,
) {
    val audioBadge = if (isCloud) "MP3" else "WAV"
    val audioExt = if (isCloud) "mp3" else "wav"
    val previewNames = remember(fileStem, audioExt, selectedContent) {
        when (selectedContent) {
            ChapterAudioExport.ExportContent.AUDIO_AND_LRC -> "$fileStem.$audioExt · $fileStem.lrc"
            ChapterAudioExport.ExportContent.AUDIO_ONLY -> "$fileStem.$audioExt"
            ChapterAudioExport.ExportContent.LRC_ONLY -> "$fileStem.lrc"
        }
    }

    ExportVoiceHeaderRow(
        voiceLabel = voiceLabel,
        isOverridden = isOverridden,
        onOpen = onOpenVoicePicker,
        onRestoreDefault = onRestoreDefaultVoice,
    )

    Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
        ExportOptionCard(
            title = t("音频与字幕"),
            summary = t("同时导出朗读音频与同步字幕"),
            badges = listOf(audioBadge, "LRC"),
            selected = selectedContent == ChapterAudioExport.ExportContent.AUDIO_AND_LRC,
            onClick = { onSelectContent(ChapterAudioExport.ExportContent.AUDIO_AND_LRC) },
        )
        ExportOptionCard(
            title = t("仅音频"),
            summary = t("仅导出本章完整朗读音频"),
            badges = listOf(audioBadge),
            selected = selectedContent == ChapterAudioExport.ExportContent.AUDIO_ONLY,
            onClick = { onSelectContent(ChapterAudioExport.ExportContent.AUDIO_ONLY) },
        )
        ExportOptionCard(
            title = t("仅字幕"),
            summary = t("仅导出带时间轴的同步字幕"),
            badges = listOf("LRC"),
            selected = selectedContent == ChapterAudioExport.ExportContent.LRC_ONLY,
            onClick = { onSelectContent(ChapterAudioExport.ExportContent.LRC_ONLY) },
        )
    }

    Row(
        Modifier.fillMaxWidth().padding(horizontal = 2.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(8.dp),
    ) {
        Text(t("将保存为"), fontSize = 11.sp, color = YY.c.t3)
        Spacer(Modifier.weight(1f))
        Text(
            previewNames,
            fontSize = 11.sp,
            fontFamily = FontFamily.Monospace,
            color = YY.c.t2,
            maxLines = 1,
            overflow = TextOverflow.Ellipsis,
        )
    }

    Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
        YYButton(
            title = t("取消"),
            kind = ButtonKind.Plain,
            size = ButtonSize.Regular,
            wide = true,
            modifier = Modifier.weight(1f),
            onClick = onCancel,
        )
        YYButton(
            title = exportActionLabel(selectedContent),
            kind = ButtonKind.Main,
            size = ButtonSize.Regular,
            wide = true,
            modifier = Modifier.weight(1f),
            onClick = onStart,
        )
    }
}

@Composable
private fun ExportProgressSection(
    content: ChapterAudioExport.ExportContent,
    done: Int,
    total: Int,
    onCancel: () -> Unit,
) {
    val frac = if (total > 0) (done.toFloat() / total.toFloat()).coerceIn(0f, 1f) else 0f
    val statusText = when (content) {
        ChapterAudioExport.ExportContent.AUDIO_ONLY -> t("正在生成音频（%lld / %lld）", done.toLong(), total.toLong())
        ChapterAudioExport.ExportContent.LRC_ONLY -> t("正在生成 LRC 字幕（%lld / %lld）", done.toLong(), total.toLong())
        ChapterAudioExport.ExportContent.AUDIO_AND_LRC -> t("正在生成音频与字幕（%lld / %lld）", done.toLong(), total.toLong())
    }
    Column(
        Modifier
            .fillMaxWidth()
            .clip(RoundedCornerShape(12.dp))
            .background(YY.c.card)
            .border(0.5.dp, YY.c.line, RoundedCornerShape(12.dp))
            .padding(horizontal = 12.dp, vertical = 12.dp),
        verticalArrangement = Arrangement.spacedBy(8.dp),
    ) {
        Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
            Text(
                statusText,
                fontSize = 12.5.sp,
                fontWeight = FontWeight.Medium,
                color = YY.c.t1,
                style = YY.tnum,
                modifier = Modifier.weight(1f),
            )
            if (total > 0) {
                Text(
                    "${(frac * 100f).toInt()}%",
                    fontSize = 11.sp,
                    fontFamily = FontFamily.Monospace,
                    color = YY.c.t2,
                    style = YY.tnum,
                )
            }
        }
        if (total > 0) {
            LinearProgressIndicator(
                progress = { frac },
                modifier = Modifier.fillMaxWidth().height(4.dp).clip(RoundedCornerShape(999.dp)),
                color = YY.c.ok,
                trackColor = YY.c.inset,
            )
        } else {
            LinearProgressIndicator(
                modifier = Modifier.fillMaxWidth().height(4.dp).clip(RoundedCornerShape(999.dp)),
                color = YY.c.ok,
                trackColor = YY.c.inset,
            )
        }
    }
    Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.End) {
        YYButton(t("取消"), ButtonKind.Ghost, ButtonSize.Regular, onClick = onCancel)
    }
}

@Composable
private fun ExportDoneSection(
    result: ChapterAudioExport.ExportResult,
    savedMessage: String?,
    onSaveToFolder: () -> Unit,
    onShare: () -> Unit,
) {
    YYGroup {
        row {
            Column(
                Modifier
                    .fillMaxWidth()
                    .padding(vertical = YY.s(10)),
                verticalArrangement = Arrangement.spacedBy(YY.s(4)),
            ) {
                Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                    Icon(Icons.check, null, tint = YY.c.ok, modifier = Modifier.size(15.dp))
                    Text(
                        savedMessage ?: exportedStatusLabel(result.content),
                        fontSize = 13.sp,
                        fontWeight = FontWeight.SemiBold,
                        color = YY.c.t1,
                    )
                }
                result.exportedFiles.forEach { file ->
                    Text(
                        file.name,
                        fontSize = 11.sp,
                        color = YY.c.t2,
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis,
                    )
                }
            }
        }
    }
    Spacer(Modifier.height(2.dp))
    Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
        YYButton(
            title = exportActionLabel(result.content),
            kind = ButtonKind.Main,
            size = ButtonSize.Regular,
            wide = true,
            modifier = Modifier.weight(1f),
            onClick = onSaveToFolder,
        )
        YYButton(
            title = t("分享"),
            kind = ButtonKind.Raised,
            size = ButtonSize.Regular,
            wide = true,
            modifier = Modifier.weight(1f),
            onClick = onShare,
        )
    }
}
