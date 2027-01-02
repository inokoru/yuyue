package app.yuyue.podcast

import android.text.format.Formatter
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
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
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.LinearProgressIndicator
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.Text
import androidx.compose.material3.rememberModalBottomSheetState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import app.yuyue.design.ButtonKind
import app.yuyue.design.ButtonSize
import app.yuyue.design.Icons
import app.yuyue.design.LocalEInkOn
import app.yuyue.design.YY
import app.yuyue.design.YYButton
import app.yuyue.design.YYSheetDragHandle
import app.yuyue.design.YYSheetHeader
import app.yuyue.speech.ChapterAudioExport
import app.yuyue.t
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import uniffi.yuyue_core.PodcastIssue
import java.io.File

internal enum class PodcastExportChoice {
    AUDIO_AND_LRC,
    AUDIO_ONLY,
    LRC_ONLY,
}

private fun podcastExportedStatusLabel(choice: PodcastExportChoice): String = when (choice) {
    PodcastExportChoice.AUDIO_AND_LRC -> t("已导出音频与 LRC 字幕")
    PodcastExportChoice.AUDIO_ONLY -> t("已导出音频")
    PodcastExportChoice.LRC_ONLY -> t("已导出 LRC 字幕")
}

private fun podcastExportChooserTitle(choice: PodcastExportChoice): String = when (choice) {
    PodcastExportChoice.AUDIO_AND_LRC -> t("导出音频与字幕")
    PodcastExportChoice.AUDIO_ONLY -> t("导出音频")
    PodcastExportChoice.LRC_ONLY -> t("导出 LRC 字幕")
}

/** Shared dropdown menu items for per-episode offline download/removal and unified 1-row export entry. */
@Composable
internal fun PodcastAudioExportMenuItems(
    issue: PodcastIssue,
    hub: PodcastHub,
    hasSentences: Boolean,
    scope: CoroutineScope,
    onDismissMenu: () -> Unit,
    onOpenExport: () -> Unit,
    onMessage: (String) -> Unit,
) {
    val hasOffline = hub.hasOfflineAudio(issue.id)
    val hasCached = remember(issue.id, hub.audioCacheVersion) { hub.cachedAudioFile(issue.id) != null }
    val isDownloading = issue.id in hub.downloadingAudioIds
    val hasRemoteAudio = !issue.audioUrl.isNullOrBlank()

    if (hasRemoteAudio && !hasOffline) {
        DropdownMenuItem(
            text = { Text(if (isDownloading) t("正在下载…") else t("下载音频"), color = YY.c.t1, fontSize = 13.sp) },
            leadingIcon = { Icon(Icons.download, null, tint = YY.c.t2, modifier = Modifier.size(17.dp)) },
            enabled = !isDownloading,
            onClick = {
                onDismissMenu()
                scope.launch {
                    val file = hub.downloadEpisodeAudio(issue)
                    if (file != null) onMessage(t("已下载离线音频"))
                }
            },
        )
    } else if (hasCached) {
        DropdownMenuItem(
            text = { Text(t("移除离线音频"), color = YY.c.t2, fontSize = 13.sp) },
            leadingIcon = { Icon(Icons.delete, null, tint = YY.c.t2, modifier = Modifier.size(17.dp)) },
            onClick = {
                onDismissMenu()
                hub.removeDownloadedAudio(issue.id)
            },
        )
    }

    if (hasOffline || hasRemoteAudio || hasSentences) {
        DropdownMenuItem(
            text = { Text(t("导出音频与字幕"), color = YY.c.t1, fontSize = 13.sp) },
            leadingIcon = { Icon(Icons.share, null, tint = YY.c.t2, modifier = Modifier.size(17.dp)) },
            onClick = {
                onDismissMenu()
                onOpenExport()
            },
        )
    }
}

/** Unified 3-card podcast audio & LRC export sheet matching ChapterAudioExportSheet 1:1 visually. */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
internal fun PodcastEpisodeExportSheet(
    issueId: String,
    issue: PodcastIssue?,
    hub: PodcastHub,
    hasSentences: Boolean,
    onMessage: (String) -> Unit = {},
    dismiss: () -> Unit,
) {
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    val hasOffline = hub.hasOfflineAudio(issueId)
    val hasRemoteAudio = !issue?.audioUrl.isNullOrBlank()
    val canAudio = hasOffline || hasRemoteAudio
    val canLrc = hasSentences
    val canBoth = canAudio && canLrc

    var choice by remember(issueId, canBoth, canAudio) {
        mutableStateOf(
            when {
                canBoth -> PodcastExportChoice.AUDIO_AND_LRC
                canAudio -> PodcastExportChoice.AUDIO_ONLY
                else -> PodcastExportChoice.LRC_ONLY
            },
        )
    }
    var working by remember { mutableStateOf(false) }
    var statusText by remember { mutableStateOf<String?>(null) }
    var errorText by remember { mutableStateOf<String?>(null) }
    var successText by remember { mutableStateOf<String?>(null) }
    var pendingSaveFiles by remember { mutableStateOf<List<Pair<File, String>>?>(null) }

    val audioExt = remember(issueId, hub.audioCacheVersion) { hub.exportAudioExtension(issueId, issue) }
    val stem = remember(issueId, issue) { hub.exportFileStem(issueId, issue) }

    val treeLauncher = rememberLauncherForActivityResult(ActivityResultContracts.OpenDocumentTree()) { uri ->
        val files = pendingSaveFiles
        pendingSaveFiles = null
        if (uri == null || files.isNullOrEmpty()) return@rememberLauncherForActivityResult
        scope.launch {
            val ok = withContext(Dispatchers.IO) {
                runCatching { ChapterAudioExport.saveFilesToTree(context, uri, files) }.getOrDefault(false)
            }
            if (ok) {
                val msg = podcastExportedStatusLabel(choice)
                successText = msg
                errorText = null
                onMessage(msg)
            } else {
                errorText = t("保存失败，请重试")
            }
        }
    }

    fun selectionEnabled(target: PodcastExportChoice): Boolean = when (target) {
        PodcastExportChoice.AUDIO_AND_LRC -> canBoth
        PodcastExportChoice.AUDIO_ONLY -> canAudio
        PodcastExportChoice.LRC_ONLY -> canLrc
    }

    fun runExport(toFolder: Boolean) {
        if (working || !selectionEnabled(choice)) return
        val includeAudio = choice != PodcastExportChoice.LRC_ONLY
        val includeLrc = choice != PodcastExportChoice.AUDIO_ONLY
        val needsDownload = includeAudio && !hasOffline
        working = true
        errorText = null
        successText = null
        statusText = if (needsDownload) t("正在下载音频并准备导出…") else t("正在准备导出文件…")
        scope.launch {
            try {
                val files = hub.prepareExportFiles(issueId, includeAudio = includeAudio, includeLrc = includeLrc)
                if (files.isEmpty()) {
                    errorText = hub.lastNotice ?: t("导出失败，请重试")
                } else if (toFolder) {
                    pendingSaveFiles = files
                    treeLauncher.launch(null)
                } else {
                    ChapterAudioExport.shareFiles(context, files, podcastExportChooserTitle(choice))
                    val msg = podcastExportedStatusLabel(choice)
                    successText = msg
                    onMessage(msg)
                }
            } catch (_: Throwable) {
                errorText = t("导出失败，请重试")
            } finally {
                working = false
                statusText = null
            }
        }
    }

    ModalBottomSheet(
        onDismissRequest = { if (!working) dismiss() },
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
            YYSheetHeader(
                title = t("导出音频与字幕"),
                subtitle = issue?.title?.takeIf { it.isNotBlank() } ?: issueId,
                close = { if (!working) dismiss() },
            )
            PodcastExportOptionsGroup(
                audioExt = audioExt,
                hasOffline = hasOffline,
                canAudio = canAudio,
                canLrc = canLrc,
                canBoth = canBoth,
                selected = choice,
                enabled = !working,
                onSelect = {
                    choice = it
                    errorText = null
                    successText = null
                },
            )
            PodcastExportFilenameRow(stem = stem, audioExt = audioExt, choice = choice)
            PodcastExportStatusFeedback(working = working, statusText = statusText, successText = successText, errorText = errorText)
            Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                YYButton(
                    title = t("保存到文件夹"),
                    kind = ButtonKind.Plain,
                    size = ButtonSize.Regular,
                    wide = true,
                    enabled = !working && selectionEnabled(choice),
                    modifier = Modifier.weight(1f),
                    onClick = { runExport(toFolder = true) },
                )
                YYButton(
                    title = t("导出"),
                    kind = ButtonKind.Main,
                    size = ButtonSize.Regular,
                    wide = true,
                    enabled = !working && selectionEnabled(choice),
                    modifier = Modifier.weight(1f),
                    onClick = { runExport(toFolder = false) },
                )
            }
        }
    }
}

@Composable
private fun PodcastExportOptionsGroup(
    audioExt: String,
    hasOffline: Boolean,
    canAudio: Boolean,
    canLrc: Boolean,
    canBoth: Boolean,
    selected: PodcastExportChoice,
    enabled: Boolean,
    onSelect: (PodcastExportChoice) -> Unit,
) {
    val audioBadge = audioExt.uppercase()
    Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
        PodcastExportOptionCard(
            title = t("音频与字幕"),
            summary = when {
                !canBoth -> t("需同时有音频与字幕")
                !hasOffline -> t("将先下载音频后导出")
                else -> t("同时导出音频与同步字幕")
            },
            badges = listOf(audioBadge, "LRC"),
            selected = selected == PodcastExportChoice.AUDIO_AND_LRC && canBoth,
            enabled = enabled && canBoth,
            onClick = { onSelect(PodcastExportChoice.AUDIO_AND_LRC) },
        )
        PodcastExportOptionCard(
            title = t("仅音频"),
            summary = when {
                !canAudio -> t("尚无可用音频")
                !hasOffline -> t("将先下载音频后导出")
                else -> t("仅导出本集完整音频")
            },
            badges = listOf(audioBadge),
            selected = selected == PodcastExportChoice.AUDIO_ONLY && canAudio,
            enabled = enabled && canAudio,
            onClick = { onSelect(PodcastExportChoice.AUDIO_ONLY) },
        )
        PodcastExportOptionCard(
            title = t("仅字幕"),
            summary = if (!canLrc) t("尚无字幕") else t("仅导出带时间轴的同步字幕"),
            badges = listOf("LRC"),
            selected = selected == PodcastExportChoice.LRC_ONLY && canLrc,
            enabled = enabled && canLrc,
            onClick = { onSelect(PodcastExportChoice.LRC_ONLY) },
        )
    }
}

@Composable
private fun PodcastExportOptionCard(
    title: String,
    summary: String,
    badges: List<String>,
    selected: Boolean,
    enabled: Boolean,
    onClick: () -> Unit,
) {
    val eink = LocalEInkOn.current
    val dark = YY.dark
    val activeInk = if (eink) YY.c.t1 else if (dark) Color(0xFF6ED09A) else Color(0xFF2D8256)
    val activeBg = if (eink) YY.c.inset else if (dark) Color(0x295DBB88) else Color(0xFFEAF5EF)
    val shape = RoundedCornerShape(12.dp)
    val borderColor = if (selected) activeInk.copy(alpha = 0.45f) else YY.c.line
    val borderWidth = if (selected) 1.dp else 0.5.dp
    val cardBg = if (selected) activeBg else YY.c.card

    Row(
        Modifier
            .fillMaxWidth()
            .alpha(if (enabled) 1f else 0.48f)
            .clip(shape)
            .background(cardBg)
            .border(borderWidth, borderColor, shape)
            .clickable(enabled = enabled, onClick = onClick)
            .padding(horizontal = 12.dp, vertical = 11.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(10.dp),
    ) {
        Box(
            Modifier
                .size(18.dp)
                .clip(CircleShape)
                .then(
                    if (selected) Modifier.background(activeInk)
                    else Modifier.border(1.25.dp, YY.c.t3.copy(alpha = 0.45f), CircleShape),
                ),
            contentAlignment = Alignment.Center,
        ) {
            if (selected) {
                Icon(Icons.check, null, tint = if (eink) YY.c.card else Color.White, modifier = Modifier.size(11.dp))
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
                        .background(if (selected) YY.c.card.copy(alpha = 0.72f) else YY.c.inset)
                        .padding(horizontal = 6.dp, vertical = 2.5.dp),
                )
            }
        }
    }
}

@Composable
private fun PodcastExportFilenameRow(
    stem: String,
    audioExt: String,
    choice: PodcastExportChoice,
) {
    val previewNames = remember(stem, audioExt, choice) {
        when (choice) {
            PodcastExportChoice.AUDIO_AND_LRC -> "$stem.$audioExt · $stem.lrc"
            PodcastExportChoice.AUDIO_ONLY -> "$stem.$audioExt"
            PodcastExportChoice.LRC_ONLY -> "$stem.lrc"
        }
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
}

@Composable
private fun PodcastExportStatusFeedback(
    working: Boolean,
    statusText: String?,
    successText: String?,
    errorText: String?,
) {
    val eink = LocalEInkOn.current
    val dark = YY.dark
    val activeInk = if (eink) YY.c.t1 else if (dark) Color(0xFF6ED09A) else Color(0xFF2D8256)
    when {
        working -> {
            Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
                Text(statusText ?: t("正在准备导出文件…"), fontSize = 11.5.sp, color = YY.c.t2)
                LinearProgressIndicator(
                    modifier = Modifier.fillMaxWidth().height(4.dp).clip(RoundedCornerShape(999.dp)),
                    color = activeInk,
                    trackColor = YY.c.inset,
                )
            }
        }
        errorText != null -> {
            Text(errorText, fontSize = 12.sp, color = YY.c.danger)
        }
        successText != null -> {
            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(5.dp)) {
                Icon(Icons.check, null, tint = activeInk, modifier = Modifier.size(14.dp))
                Text(successText, fontSize = 12.sp, color = activeInk, fontWeight = FontWeight.Medium)
            }
        }
    }
}

/** Unified management sheet for downloaded offline podcast audio AND episodes with saved transcripts. */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
internal fun PodcastDownloadsSheet(
    hub: PodcastHub,
    dismiss: () -> Unit,
) {
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    val items = remember(
        hub.audioCacheVersion,
        hub.cacheVersion,
        hub.deskIssues,
        hub.newsstandIssues,
        hub.archiveIssues,
    ) { hub.listDownloadedEpisodes() }
    var exportingEntry by remember { mutableStateOf<PodcastHub.DownloadedEpisode?>(null) }
    var notice by remember { mutableStateOf<String?>(null) }

    val summaryText = if (items.isEmpty()) "" else {
        val audioCount = items.count { it.file != null }
        val totalSize = items.sumOf { it.sizeBytes }
        val subCount = items.count { it.hasTranscript }
        buildList {
            if (audioCount > 0) {
                add("${t("%lld 个音频", audioCount.toLong())} (${Formatter.formatShortFileSize(context, totalSize)})")
            }
            if (subCount > 0) {
                add(t("%lld 份字幕", subCount.toLong()))
            }
        }.joinToString(" · ")
    }

    ModalBottomSheet(
        onDismissRequest = dismiss,
        sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true),
        containerColor = YY.c.bg,
        dragHandle = { YYSheetDragHandle() },
    ) {
        Column(
            Modifier
                .fillMaxWidth()
                .navigationBarsPadding()
                .padding(horizontal = 16.dp)
                .padding(bottom = 28.dp),
            verticalArrangement = Arrangement.spacedBy(10.dp),
        ) {
            Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                Text(t("下载与字幕管理"), fontSize = 15.sp, fontWeight = FontWeight.Bold, color = YY.c.t1, modifier = Modifier.weight(1f))
                if (summaryText.isNotEmpty()) {
                    Text(
                        summaryText,
                        fontSize = 11.sp,
                        color = YY.c.t3,
                        style = YY.tnum,
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis,
                    )
                }
            }
            if (notice != null) {
                Text(notice!!, fontSize = 12.sp, color = YY.c.ok)
            }
            if (items.isEmpty()) {
                Box(
                    Modifier
                        .fillMaxWidth()
                        .padding(vertical = 32.dp),
                    contentAlignment = Alignment.Center,
                ) {
                    Text(t("暂无已下载音频或转写字幕"), fontSize = 13.sp, color = YY.c.t3)
                }
            } else {
                Column(
                    Modifier
                        .fillMaxWidth()
                        .heightIn(max = 420.dp)
                        .verticalScroll(rememberScrollState()),
                    verticalArrangement = Arrangement.spacedBy(8.dp),
                ) {
                    items.forEach { entry ->
                        val isDownloading = entry.issueId in hub.downloadingAudioIds
                        val canRemoveOffline = remember(entry.issueId, hub.audioCacheVersion) {
                            hub.cachedAudioFile(entry.issueId) != null
                        }
                        DownloadedEpisodeCard(
                            entry = entry,
                            sizeLabel = if (entry.file != null) Formatter.formatShortFileSize(context, entry.sizeBytes) else null,
                            canRemoveOffline = canRemoveOffline,
                            isDownloading = isDownloading,
                            onDownload = {
                                val target = entry.issue ?: return@DownloadedEpisodeCard
                                scope.launch {
                                    val file = hub.downloadEpisodeAudio(target)
                                    if (file != null) notice = t("已下载离线音频")
                                }
                            },
                            onRemove = { hub.removeDownloadedAudio(entry.issueId) },
                            onOpenExport = { exportingEntry = entry },
                        )
                    }
                }
            }
        }
    }

    exportingEntry?.let { entry ->
        PodcastEpisodeExportSheet(
            issueId = entry.issueId,
            issue = entry.issue,
            hub = hub,
            hasSentences = entry.hasTranscript,
            onMessage = { notice = it },
            dismiss = { exportingEntry = null },
        )
    }
}

@Composable
private fun DownloadedEpisodeCard(
    entry: PodcastHub.DownloadedEpisode,
    sizeLabel: String?,
    canRemoveOffline: Boolean,
    isDownloading: Boolean,
    onDownload: () -> Unit,
    onRemove: () -> Unit,
    onOpenExport: () -> Unit,
) {
    val eink = LocalEInkOn.current
    val dark = YY.dark
    val okInk = if (eink) YY.c.t1 else if (dark) Color(0xFF6ED09A) else Color(0xFF2D8256)
    val okBg = if (eink) YY.c.inset else if (dark) Color(0x295DBB88) else Color(0xFFEAF5EF)
    val shape = RoundedCornerShape(12.dp)

    Column(
        Modifier
            .fillMaxWidth()
            .clip(shape)
            .background(YY.c.card)
            .border(0.5.dp, YY.c.line, shape)
            .padding(12.dp),
        verticalArrangement = Arrangement.spacedBy(8.dp),
    ) {
        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(4.dp)) {
                Text(
                    entry.issue?.title ?: entry.issueId,
                    fontSize = 13.sp,
                    fontWeight = FontWeight.SemiBold,
                    color = YY.c.t1,
                    maxLines = 2,
                    overflow = TextOverflow.Ellipsis,
                )
                val subtitle = listOfNotNull(
                    entry.issue?.showTitle?.takeIf { it.isNotBlank() },
                    sizeLabel,
                ).joinToString(" · ")
                if (subtitle.isNotEmpty()) {
                    Text(subtitle, fontSize = 11.sp, color = YY.c.t3, maxLines = 1, overflow = TextOverflow.Ellipsis)
                }
                Row(horizontalArrangement = Arrangement.spacedBy(6.dp), verticalAlignment = Alignment.CenterVertically) {
                    if (entry.file != null) {
                        Text(
                            t("已下载离线音频"),
                            fontSize = 10.sp,
                            fontWeight = FontWeight.Medium,
                            color = okInk,
                            modifier = Modifier
                                .clip(RoundedCornerShape(5.dp))
                                .background(okBg)
                                .padding(horizontal = 6.dp, vertical = 2.dp),
                        )
                    }
                    if (entry.hasTranscript) {
                        Text(
                            "LRC",
                            fontSize = 10.sp,
                            fontFamily = FontFamily.Monospace,
                            fontWeight = FontWeight.Medium,
                            color = YY.c.t2,
                            modifier = Modifier
                                .clip(RoundedCornerShape(5.dp))
                                .background(YY.c.inset)
                                .padding(horizontal = 6.dp, vertical = 2.dp),
                        )
                    }
                }
            }
            if (canRemoveOffline) {
                Icon(
                    Icons.delete,
                    contentDescription = t("移除离线音频"),
                    tint = YY.c.t3,
                    modifier = Modifier
                        .size(20.dp)
                        .clickable(onClick = onRemove),
                )
            }
        }
        HorizontalDivider(color = YY.c.line, thickness = 0.5.dp)
        Row(horizontalArrangement = Arrangement.spacedBy(8.dp), verticalAlignment = Alignment.CenterVertically) {
            if (entry.file == null && entry.hasRemoteAudio && entry.issue != null) {
                CompactActionPill(
                    label = if (isDownloading) t("正在下载…") else t("下载音频"),
                    enabled = !isDownloading,
                    onClick = onDownload,
                )
            }
            CompactActionPill(label = t("导出"), onClick = onOpenExport)
        }
    }
}

@Composable
private fun CompactActionPill(label: String, enabled: Boolean = true, onClick: () -> Unit) {
    val shape = RoundedCornerShape(8.dp)
    Box(
        Modifier
            .alpha(if (enabled) 1f else 0.5f)
            .clip(shape)
            .background(YY.c.inset)
            .clickable(enabled = enabled, onClick = onClick)
            .padding(horizontal = 10.dp, vertical = 5.dp),
    ) {
        Text(label, fontSize = 11.sp, fontWeight = FontWeight.Medium, color = YY.c.t1, maxLines = 1)
    }
}
