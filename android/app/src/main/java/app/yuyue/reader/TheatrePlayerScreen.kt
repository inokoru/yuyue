package app.yuyue.reader

import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.statusBars
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.windowInsetsPadding
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.Switch
import androidx.compose.material3.SwitchDefaults
import androidx.compose.material3.Text
import androidx.compose.material3.rememberModalBottomSheetState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.shadow
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.compose.ui.window.Dialog
import app.yuyue.design.Icons
import app.yuyue.design.fullScreenDialogTopPadding
import app.yuyue.design.YY
import app.yuyue.design.YYSegments
import app.yuyue.design.YYSheetDragHandle
import app.yuyue.design.pressable
import app.yuyue.speech.BookVoice
import app.yuyue.speech.ChapterAudioExport
import app.yuyue.speech.TheatreWorker
import app.yuyue.speech.Voices
import app.yuyue.t
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import uniffi.yuyue_core.TheatreEngine
import uniffi.yuyue_core.TheatreEpisode
import uniffi.yuyue_core.TheatreEvent
import uniffi.yuyue_core.TheatreEventKind
import uniffi.yuyue_core.TheatreScene
import uniffi.yuyue_core.TheatreStatus
import uniffi.yuyue_core.YuyueCore
import java.io.File
import java.util.Locale
import kotlin.math.abs
import kotlin.math.roundToInt

private enum class StageTab { Stage, Text }

/**
 * 07 Theatre Stage Player Screen (声剧舞台 · 角色色彩流 + V1/V2 A/B 切换 + 声学与演员编辑 + 导出 M4B).
 */
@Composable
internal fun TheatrePlayerScreenContent(
    core: YuyueCore,
    dataDir: File,
    bookId: String,
    bookTitle: String,
    section: UInt,
    chapterTitle: String,
    language: String,
    defaultNarratorId: String,
    episode: TheatreEpisode?,
    episodesBySection: Map<UInt, TheatreEpisode>,
    onOpenCast: () -> Unit,
    onJumpToProse: (UInt, Int) -> Unit,
    onRefresh: () -> Unit,
    onEpisodeDeleted: () -> Unit,
    onBack: () -> Unit,
) {
    val scope = rememberCoroutineScope()
    val scenes = episode?.scenes.orEmpty()
    var tab by remember { mutableStateOf(StageTab.Stage) }
    var activeSceneIdx by remember(bookId, section) {
        val init = if (TheatreWorker.playingBookID == bookId && TheatreWorker.playingSection == section) {
            TheatreWorker.playingSceneIndex ?: scenes.firstOrNull()?.sceneIndex ?: 0u
        } else {
            scenes.firstOrNull()?.sceneIndex ?: 0u
        }
        mutableStateOf(init)
    }
    var retakeTargetSceneIdx by remember { mutableStateOf(activeSceneIdx) }
    var scenesSheetShown by remember { mutableStateOf(false) }
    var retakeSheetShown by remember { mutableStateOf(false) }
    var editSceneSheetIdx by remember { mutableStateOf<UInt?>(null) }
    var exportSheetShown by remember { mutableStateOf(false) }
    var deleteConfirmShown by remember { mutableStateOf(false) }
    var proseSentences by remember(bookId, section) { mutableStateOf<List<String>>(emptyList()) }
    var castColorsByName by remember(bookId, section) { mutableStateOf<Map<String, String>>(emptyMap()) }

    LaunchedEffect(bookId, section) {
        val (sents, colors) = withContext(Dispatchers.IO) {
            val s = runCatching { core.sentences(bookId, section) }.getOrDefault(emptyList())
            val chars = runCatching { core.castCharacters(bookId, section) }.getOrDefault(emptyList())
            val map = HashMap<String, String>()
            for (c in chars) {
                map[c.id] = c.color
                map[c.name] = c.color
            }
            s to map
        }
        proseSentences = sents
        castColorsByName = colors
    }

    LaunchedEffect(TheatreWorker.playingSceneIndex, TheatreWorker.playingBookID, TheatreWorker.playingSection) {
        val playing = TheatreWorker.playingSceneIndex
        if (playing != null && TheatreWorker.playingBookID == bookId && TheatreWorker.playingSection == section) {
            activeSceneIdx = playing
        }
    }

    val currentScene = scenes.firstOrNull { it.sceneIndex == activeSceneIdx } ?: scenes.firstOrNull()
    val isPlayingThis = TheatreWorker.playingBookID == bookId && TheatreWorker.playingSection == section && TheatreWorker.isPlaying
    val isRetakingCurrent = (TheatreWorker.jobStates[TheatreWorker.episodeKey(bookId, section)] as? TheatreWorker.JobState.Retaking)?.sceneIndex == activeSceneIdx

    fun stepScene(delta: Int) {
        val ep = episode ?: return
        val pos = scenes.indexOfFirst { it.sceneIndex == activeSceneIdx }
        if (pos < 0) return
        val target = scenes.getOrNull(pos + delta) ?: return
        if (TheatreWorker.playableRelPath(target) == null) return
        activeSceneIdx = target.sceneIndex
        TheatreWorker.play(ep, dataDir, target.sceneIndex, bookTitle)
    }

    Column(
        Modifier
            .fillMaxSize()
            .background(YY.c.bg)
            .fullScreenDialogTopPadding()
            .navigationBarsPadding(),
    ) {
        TheatreStageTopBar(
            tab = tab,
            onTabChange = { tab = it },
            onBack = onBack,
            onOpenCast = onOpenCast,
            onOpenSceneEditor = { currentScene?.let { editSceneSheetIdx = it.sceneIndex } },
            onDeleteEpisode = { deleteConfirmShown = true },
        )

        Box(Modifier.weight(1f).fillMaxWidth()) {
            if (tab == StageTab.Stage) {
                TheatreStageTimeline(
                    bookId = bookId,
                    bookTitle = bookTitle,
                    section = section,
                    episode = episode,
                    scene = currentScene,
                    dataDir = dataDir,
                    isPlayingThis = isPlayingThis,
                    isRetaking = isRetakingCurrent,
                    castColorsByName = castColorsByName,
                    onSwapTake = { sc ->
                        scope.launch {
                            TheatreWorker.swapSceneTake(core, dataDir, bookId, section, sc.sceneIndex)
                            onRefresh()
                        }
                    },
                    onKeepTake = { sc ->
                        scope.launch {
                            TheatreWorker.keepSceneTake(core, bookId, section, sc.sceneIndex)
                            onRefresh()
                        }
                    },
                )
            } else {
                TheatreProseFollowBody(
                    chapterTitle = chapterTitle,
                    proseSentences = proseSentences,
                    activeSentence = TheatreWorker.activeSourceSentence,
                    onJump = { sent -> onJumpToProse(section, sent) },
                )
            }
        }

        TheatreTransportFooter(
            bookId = bookId,
            bookTitle = bookTitle,
            section = section,
            episode = episode,
            scenes = scenes,
            activeSceneIdx = activeSceneIdx,
            currentScene = currentScene,
            isPlayingThis = isPlayingThis,
            dataDir = dataDir,
            onSelectScene = { sc ->
                val ep = episode ?: return@TheatreTransportFooter
                activeSceneIdx = sc.sceneIndex
                TheatreWorker.play(ep, dataDir, sc.sceneIndex, bookTitle)
            },
            onStepScene = ::stepScene,
            onOpenScenes = { scenesSheetShown = true },
            onOpenRetake = {
                retakeTargetSceneIdx = activeSceneIdx
                retakeSheetShown = true
            },
            onOpenExport = { exportSheetShown = true },
        )
    }

    if (scenesSheetShown) {
        TheatreScenesBottomSheet(
            chapterTitle = chapterTitle,
            scenes = scenes,
            activeSceneIdx = activeSceneIdx,
            isPlayingThis = isPlayingThis,
            onSelectScene = { sc ->
                val ep = episode ?: return@TheatreScenesBottomSheet
                activeSceneIdx = sc.sceneIndex
                TheatreWorker.play(ep, dataDir, sc.sceneIndex, bookTitle)
                scenesSheetShown = false
            },
            onRetakeScene = { sc ->
                retakeTargetSceneIdx = sc.sceneIndex
                scenesSheetShown = false
                retakeSheetShown = true
            },
            onEditScene = { sc ->
                scenesSheetShown = false
                editSceneSheetIdx = sc.sceneIndex
            },
            onDismiss = { scenesSheetShown = false },
        )
    }

    if (retakeSheetShown) {
        val targetScene = scenes.firstOrNull { it.sceneIndex == retakeTargetSceneIdx } ?: currentScene
        TheatreRetakeBottomSheet(
            engine = episode?.engine ?: TheatreEngine.L2_SEQUENTIAL,
            sceneIndex = retakeTargetSceneIdx,
            scene = targetScene,
            onSubmit = { note ->
                TheatreWorker.retakeScene(
                    core = core,
                    dataDir = dataDir,
                    bookId = bookId,
                    section = section,
                    sceneIndex = retakeTargetSceneIdx,
                    language = language,
                    defaultNarratorId = defaultNarratorId,
                    userNote = note,
                )
                retakeSheetShown = false
            },
            onDismiss = { retakeSheetShown = false },
        )
    }

    editSceneSheetIdx?.let { targetIdx ->
        val targetScene = scenes.firstOrNull { it.sceneIndex == targetIdx }
        if (targetScene != null) {
            TheatreSceneEditSheet(
                core = core,
                dataDir = dataDir,
                bookId = bookId,
                section = section,
                language = language,
                defaultNarratorId = defaultNarratorId,
                engine = episode?.engine ?: TheatreEngine.L2_SEQUENTIAL,
                scene = targetScene,
                onChanged = onRefresh,
                onDismiss = { editSceneSheetIdx = null },
            )
        } else {
            editSceneSheetIdx = null
        }
    }

    if (exportSheetShown) {
        TheatreExportBottomSheet(
            core = core,
            dataDir = dataDir,
            bookId = bookId,
            bookTitle = bookTitle,
            section = section,
            chapterTitle = chapterTitle,
            sceneCount = scenes.size,
            episodesBySection = episodesBySection,
            onDismiss = { exportSheetShown = false },
        )
    }

    if (deleteConfirmShown) {
        Dialog(onDismissRequest = { deleteConfirmShown = false }) {
            Column(
                Modifier
                    .fillMaxWidth()
                    .clip(RoundedCornerShape(18.dp))
                    .background(YY.c.card)
                    .padding(18.dp),
                verticalArrangement = Arrangement.spacedBy(12.dp),
            ) {
                Text(t("删除本章声剧"), fontSize = 15.sp, fontWeight = FontWeight.Bold, color = YY.c.t1)
                Text(t("将删除本章已生成的声剧分镜与音频文件，正文和演员表不受影响。"), fontSize = 13.sp, color = YY.c.t2)
                Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(8.dp, Alignment.End)) {
                    Text(
                        t("取消"),
                        fontSize = 13.5.sp,
                        color = YY.c.t2,
                        modifier = Modifier.clip(CircleShape).clickable { deleteConfirmShown = false }.padding(horizontal = 14.dp, vertical = 8.dp),
                    )
                    Text(
                        t("删除"),
                        fontSize = 13.5.sp,
                        fontWeight = FontWeight.SemiBold,
                        color = YY.c.danger,
                        modifier = Modifier.clip(CircleShape).background(YY.c.danger.copy(alpha = 0.10f)).clickable {
                            deleteConfirmShown = false
                            TheatreWorker.deleteEpisode(core, bookId, section)
                            onEpisodeDeleted()
                        }.padding(horizontal = 14.dp, vertical = 8.dp),
                    )
                }
            }
        }
    }
}

@Composable
private fun TheatreStageTopBar(
    tab: StageTab,
    onTabChange: (StageTab) -> Unit,
    onBack: () -> Unit,
    onOpenCast: () -> Unit,
    onOpenSceneEditor: () -> Unit,
    onDeleteEpisode: () -> Unit,
) {
    var menuOpen by remember { mutableStateOf(false) }
    Row(
        Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 12.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(8.dp),
    ) {
        Box(
            Modifier
                .size(32.dp)
                .clip(CircleShape)
                .background(YY.c.card)
                .pressable(scale = 0.92f, label = t("返回"), onClick = onBack),
            contentAlignment = Alignment.Center,
        ) {
            Icon(Icons.chevronLeft, t("返回"), tint = YY.c.t1, modifier = Modifier.size(16.dp))
        }
        Spacer(Modifier.weight(1f))
        YYSegments(
            items = listOf(StageTab.Stage to t("舞台"), StageTab.Text to t("原文")),
            selection = tab,
            onSelect = onTabChange,
            small = true,
            modifier = Modifier.width(140.dp),
        )
        Spacer(Modifier.weight(1f))
        Box(
            Modifier
                .size(32.dp)
                .clip(CircleShape)
                .background(YY.c.card)
                .pressable(scale = 0.92f, label = t("演员表"), onClick = onOpenCast),
            contentAlignment = Alignment.Center,
        ) {
            Icon(Icons.personTwo, t("演员表"), tint = YY.c.t1, modifier = Modifier.size(15.dp))
        }
        Box {
            Box(
                Modifier
                    .size(32.dp)
                    .clip(CircleShape)
                    .background(YY.c.card)
                    .pressable(scale = 0.92f, label = t("更多")) { menuOpen = true },
                contentAlignment = Alignment.Center,
            ) {
                Icon(Icons.more, t("更多"), tint = YY.c.t1, modifier = Modifier.size(15.dp))
            }
            DropdownMenu(
                expanded = menuOpen,
                onDismissRequest = { menuOpen = false },
                containerColor = YY.c.card,
                shape = RoundedCornerShape(14.dp),
            ) {
                DropdownMenuItem(
                    leadingIcon = { Icon(Icons.general, null, tint = YY.c.t1, modifier = Modifier.size(15.dp)) },
                    text = { Text(t("本场声学与配乐"), fontSize = 13.5.sp, color = YY.c.t1) },
                    onClick = { menuOpen = false; onOpenSceneEditor() },
                )
                HorizontalDivider(color = YY.c.line, thickness = 0.5.dp)
                DropdownMenuItem(
                    leadingIcon = { Icon(Icons.delete, null, tint = YY.c.danger, modifier = Modifier.size(15.dp)) },
                    text = { Text(t("删除本章声剧"), fontSize = 13.5.sp, color = YY.c.danger) },
                    onClick = { menuOpen = false; onDeleteEpisode() },
                )
            }
        }
    }
}

@Composable
private fun TheatreStageTimeline(
    bookId: String,
    bookTitle: String,
    section: UInt,
    episode: TheatreEpisode?,
    scene: TheatreScene?,
    dataDir: File,
    isPlayingThis: Boolean,
    isRetaking: Boolean,
    castColorsByName: Map<String, String>,
    onSwapTake: (TheatreScene) -> Unit,
    onKeepTake: (TheatreScene) -> Unit,
) {
    if (scene == null) {
        Box(Modifier.fillMaxSize(), contentAlignment = Alignment.Center) {
            Text(t("暂无可播放段落"), fontSize = 13.sp, color = YY.c.t3)
        }
        return
    }
    val hasBackup = !scene.prevAudioRelPath.isNullOrEmpty()
    val activeIdx = if (TheatreWorker.playingBookID == bookId && TheatreWorker.playingSection == section && TheatreWorker.playingSceneIndex == scene.sceneIndex) {
        TheatreWorker.activeEventIndex
    } else null
    val listState = rememberLazyListState()

    LaunchedEffect(activeIdx) {
        if (activeIdx != null) {
            val pos = scene.events.indexOfFirst { it.eventIndex == activeIdx }
            if (pos >= 0) runCatching { listState.animateScrollToItem(pos) }
        }
    }

    Column(Modifier.fillMaxSize(), horizontalAlignment = Alignment.CenterHorizontally) {
        Column(
            Modifier.fillMaxWidth().padding(horizontal = 20.dp).padding(bottom = 10.dp),
            horizontalAlignment = Alignment.CenterHorizontally,
            verticalArrangement = Arrangement.spacedBy(4.dp),
        ) {
            Text(
                t("第 %lld 段 · %@", (scene.sceneIndex.toInt() + 1).toLong(), scene.title),
                fontSize = 14.5.sp,
                fontWeight = FontWeight.SemiBold,
                color = YY.c.t1,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis,
            )
            if (scene.acousticSpace.isNotEmpty()) {
                Text(scene.acousticSpace, fontSize = 12.sp, color = YY.c.t3, maxLines = 1, overflow = TextOverflow.Ellipsis)
            }
            if (hasBackup && !isRetaking) {
                val showingV2 = scene.audioRelPath?.contains("_v2") == true
                Row(
                    Modifier.padding(top = 6.dp),
                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    Box(
                        Modifier
                            .height(28.dp)
                            .clip(CircleShape)
                            .background(YY.c.inset)
                            .pressable(scale = 0.96f, label = t("切换版本")) { onSwapTake(scene) }
                            .padding(horizontal = 11.dp),
                        contentAlignment = Alignment.Center,
                    ) {
                        Text(
                            if (showingV2) t("当前第 2 版 · 切回原版") else t("当前原版 · 切至第 2 版"),
                            fontSize = 11.5.sp,
                            fontWeight = FontWeight.Medium,
                            color = YY.c.t1,
                        )
                    }
                    Box(
                        Modifier
                            .height(28.dp)
                            .clip(CircleShape)
                            .background(YY.c.card)
                            .border(0.5.dp, YY.c.line, CircleShape)
                            .pressable(scale = 0.95f, label = t("采用此版")) { onKeepTake(scene) }
                            .padding(horizontal = 11.dp),
                        contentAlignment = Alignment.Center,
                    ) {
                        Text(t("采用此版"), fontSize = 11.5.sp, fontWeight = FontWeight.SemiBold, color = YY.c.t1)
                    }
                }
            }
            if (isRetaking) {
                Row(
                    Modifier
                        .padding(top = 6.dp)
                        .clip(CircleShape)
                        .background(YY.c.inset)
                        .padding(horizontal = 11.dp, vertical = 5.dp),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(6.dp),
                ) {
                    CircularProgressIndicator(Modifier.size(11.dp), strokeWidth = 1.5.dp, color = YY.c.t2)
                    Text(t("正在生成第 2 版 · 当前照常播放原版"), fontSize = 11.5.sp, color = YY.c.t2)
                }
            }
        }

        LazyColumn(
            state = listState,
            modifier = Modifier.weight(1f).fillMaxWidth(),
            contentPadding = PaddingValues(horizontal = 22.dp, vertical = 12.dp),
            verticalArrangement = Arrangement.spacedBy(14.dp),
        ) {
            items(scene.events, key = { it.eventIndex.toInt() }) { ev ->
                TheatreEventRow(
                    ev = ev,
                    scene = scene,
                    activeIdx = activeIdx,
                    isPlayingThis = isPlayingThis,
                    castColorsByName = castColorsByName,
                    onTap = {
                        episode?.let { ep ->
                            TheatreWorker.seekToEvent(ep, dataDir, scene.sceneIndex, ev, bookTitle)
                        }
                    },
                )
            }
        }
    }
}

@Composable
private fun TheatreEventRow(
    ev: TheatreEvent,
    scene: TheatreScene,
    activeIdx: UInt?,
    isPlayingThis: Boolean,
    castColorsByName: Map<String, String>,
    onTap: () -> Unit,
) {
    if (ev.kind == TheatreEventKind.PAUSE || ev.text.isEmpty()) return
    val isActive = activeIdx == ev.eventIndex
    val distance = activeIdx?.let { ev.eventIndex.toInt() - it.toInt() } ?: 0
    val rowAlpha = if (activeIdx == null || isActive) 1.0f else if (abs(distance) <= 1) 0.62f else 0.34f

    if (ev.kind == TheatreEventKind.SFX) {
        Box(
            Modifier
                .padding(start = 44.dp)
                .alpha(if (isActive) 1f else 0.60f)
                .clip(CircleShape)
                .background(YY.c.card)
                .border(0.5.dp, YY.c.line, CircleShape)
                .padding(horizontal = 10.dp, vertical = 4.dp),
        ) {
            Text(ev.text, fontSize = 11.5.sp, color = YY.c.t3)
        }
        return
    }

    val spk = scene.speakers.firstOrNull { it.id == ev.speakerId }
    val name = spk?.name ?: t("旁白")
    val isNar = name == t("旁白")
    val hex = deterministicSpeakerHex(ev.speakerId.orEmpty(), name, castColorsByName)
    val spColor = castHexColor(hex)
    val isInner = ev.kind == TheatreEventKind.INNER_OS

    Row(
        Modifier
            .fillMaxWidth()
            .alpha(rowAlpha)
            .clip(RoundedCornerShape(12.dp))
            .clickable(onClick = onTap)
            .padding(end = 10.dp),
        verticalAlignment = Alignment.Top,
        horizontalArrangement = Arrangement.spacedBy(10.dp),
    ) {
        if (isNar) {
            CastGhostAvatar(name.take(1), if (isActive) 34 else 28, active = isActive && isPlayingThis)
        } else {
            CastAvatarCircle(name.take(1), hex, if (isActive) 34 else 28, active = isActive && isPlayingThis)
        }
        Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(3.dp)) {
            val caption = buildString {
                append(name)
                if (isInner) append(" · ").append(t("内心"))
                if (ev.direction.isNotEmpty()) append(" · ").append(ev.direction)
            }
            Text(
                caption,
                fontSize = 11.5.sp,
                fontWeight = if (isActive) FontWeight.SemiBold else FontWeight.Normal,
                color = YY.c.t3,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis,
            )
            val bubbleBg = when {
                isInner -> Color.Transparent
                isActive -> spColor.copy(alpha = 0.11f)
                else -> YY.c.inset.copy(alpha = 0.72f)
            }
            val bubbleBorder = when {
                isActive -> spColor.copy(alpha = 0.45f)
                isInner -> YY.c.line
                else -> Color.Transparent
            }
            Box(
                Modifier
                    .clip(RoundedCornerShape(14.dp))
                    .background(bubbleBg)
                    .border(1.dp, bubbleBorder, RoundedCornerShape(14.dp))
                    .padding(horizontal = 13.dp, vertical = 9.dp),
            ) {
                Text(
                    ev.text,
                    fontFamily = YY.serif,
                    fontSize = if (isActive) 16.sp else 14.5.sp,
                    color = if (isActive) YY.c.t1 else YY.c.t2,
                )
            }
        }
    }
}

@Composable
private fun TheatreProseFollowBody(
    chapterTitle: String,
    proseSentences: List<String>,
    activeSentence: Int?,
    onJump: (Int) -> Unit,
) {
    val listState = rememberLazyListState()
    LaunchedEffect(activeSentence) {
        if (activeSentence != null && activeSentence in proseSentences.indices) {
            runCatching { listState.animateScrollToItem(activeSentence) }
        }
    }
    Column(Modifier.fillMaxSize()) {
        Row(
            Modifier.fillMaxWidth().padding(horizontal = 20.dp, vertical = 6.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            Text(
                "$chapterTitle · ${t("点击句子可跳回原文阅读")}",
                fontSize = 11.5.sp,
                color = YY.c.t3,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis,
                modifier = Modifier.weight(1f),
            )
            if (activeSentence != null) {
                Text(
                    t("定位原文"),
                    fontSize = 11.5.sp,
                    fontWeight = FontWeight.Medium,
                    color = YY.c.t2,
                    modifier = Modifier.clickable { onJump(activeSentence) }.padding(start = 8.dp, top = 2.dp, bottom = 2.dp),
                )
            }
        }
        LazyColumn(
            state = listState,
            modifier = Modifier.weight(1f).fillMaxWidth(),
            contentPadding = PaddingValues(horizontal = 20.dp, vertical = 10.dp),
            verticalArrangement = Arrangement.spacedBy(8.dp),
        ) {
            itemsIndexed(proseSentences) { idx, text ->
                val isCur = activeSentence == idx
                Text(
                    text,
                    fontFamily = YY.serif,
                    fontSize = 16.sp,
                    color = if (isCur) YY.tint.accent else YY.c.t1,
                    modifier = Modifier
                        .fillMaxWidth()
                        .clip(RoundedCornerShape(6.dp))
                        .background(if (isCur) YY.tint.soft else Color.Transparent)
                        .clickable { onJump(idx) }
                        .padding(horizontal = 8.dp, vertical = 4.dp),
                )
            }
        }
    }
}

@Composable
private fun TheatreTransportFooter(
    bookId: String,
    bookTitle: String,
    section: UInt,
    episode: TheatreEpisode?,
    scenes: List<TheatreScene>,
    activeSceneIdx: UInt,
    currentScene: TheatreScene?,
    isPlayingThis: Boolean,
    dataDir: File,
    onSelectScene: (TheatreScene) -> Unit,
    onStepScene: (Int) -> Unit,
    onOpenScenes: () -> Unit,
    onOpenRetake: () -> Unit,
    onOpenExport: () -> Unit,
) {
    val curDur = if (TheatreWorker.playingBookID == bookId && TheatreWorker.playingSection == section) {
        TheatreWorker.duration.coerceAtLeast(1.0)
    } else {
        ((currentScene?.durationMs?.toDouble() ?: 180_000.0) / 1000.0).coerceAtLeast(1.0)
    }
    val curTime = if (TheatreWorker.playingBookID == bookId && TheatreWorker.playingSection == section) {
        TheatreWorker.currentTime
    } else 0.0

    Column(
        Modifier.fillMaxWidth().padding(horizontal = 20.dp).padding(top = 6.dp, bottom = 18.dp),
        verticalArrangement = Arrangement.spacedBy(10.dp),
    ) {
        // Segmented scene scrub bar
        Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(4.dp), verticalAlignment = Alignment.CenterVertically) {
            scenes.forEach { sc ->
                val playable = TheatreWorker.playableRelPath(sc) != null
                val fill = when {
                    sc.sceneIndex < activeSceneIdx -> 1f
                    sc.sceneIndex > activeSceneIdx -> 0f
                    else -> (curTime / curDur).toFloat().coerceIn(0f, 1f)
                }
                Box(
                    Modifier
                        .weight(1f)
                        .alpha(if (playable) 1f else 0.32f)
                        .clickable(enabled = playable) { onSelectScene(sc) }
                        .padding(vertical = 8.dp),
                ) {
                    val h = if (sc.sceneIndex == activeSceneIdx) 5.dp else 3.5.dp
                    Box(Modifier.fillMaxWidth().height(h).clip(CircleShape).background(YY.c.inset)) {
                        Box(
                            Modifier
                                .fillMaxWidth(fill)
                                .fillMaxHeight()
                                .clip(CircleShape)
                                .background(YY.c.t1.copy(alpha = if (sc.sceneIndex == activeSceneIdx) 0.85f else 0.45f)),
                        )
                    }
                }
            }
        }

        Row(Modifier.fillMaxWidth()) {
            Text(formatTheatreClock(curTime), fontSize = 11.sp, color = YY.c.t3, style = YY.tnum)
            Spacer(Modifier.weight(1f))
            Text("-${formatTheatreClock((curDur - curTime).coerceAtLeast(0.0))}", fontSize = 11.sp, color = YY.c.t3, style = YY.tnum)
        }

        // Fixed aligned transport icons: |◀  ↺15  ▶/⏸  ↻30  ▶|
        Row(
            Modifier.fillMaxWidth(),
            horizontalArrangement = Arrangement.spacedBy(24.dp, Alignment.CenterHorizontally),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            Box(Modifier.size(38.dp).clip(CircleShape).clickable { onStepScene(-1) }, contentAlignment = Alignment.Center) {
                Icon(Icons.previous, t("上一段"), tint = YY.c.t1, modifier = Modifier.size(18.dp))
            }
            Box(Modifier.size(38.dp).clip(CircleShape).clickable { TheatreWorker.seek(curTime - 15.0) }, contentAlignment = Alignment.Center) {
                Icon(Icons.back15, t("后退 15 秒"), tint = YY.c.t1, modifier = Modifier.size(21.dp))
            }
            Box(
                Modifier
                    .size(48.dp)
                    .clip(CircleShape)
                    .pressable(scale = 0.92f, label = if (isPlayingThis) t("暂停") else t("播放")) {
                        episode?.let { TheatreWorker.togglePlayPause(it, dataDir, bookTitle) }
                    },
                contentAlignment = Alignment.Center,
            ) {
                Icon(if (isPlayingThis) Icons.pause else Icons.play, null, tint = YY.c.t1, modifier = Modifier.size(28.dp))
            }
            Box(Modifier.size(38.dp).clip(CircleShape).clickable { TheatreWorker.seek(curTime + 30.0) }, contentAlignment = Alignment.Center) {
                Icon(Icons.ahead30, t("前进 30 秒"), tint = YY.c.t1, modifier = Modifier.size(21.dp))
            }
            Box(Modifier.size(38.dp).clip(CircleShape).clickable { onStepScene(1) }, contentAlignment = Alignment.Center) {
                Icon(Icons.next, t("下一段"), tint = YY.c.t1, modifier = Modifier.size(18.dp))
            }
        }

        // Bottom mobile tool row
        Row(Modifier.fillMaxWidth().padding(top = 4.dp)) {
            StageToolButton(icon = Icons.list, label = t("段落"), modifier = Modifier.weight(1f), onClick = onOpenScenes)
            StageToolButton(icon = Icons.counterclockwise, label = t("重做这段"), modifier = Modifier.weight(1f), onClick = onOpenRetake)
            StageToolButton(
                text = String.format(Locale.US, "%.1f×", TheatreWorker.playbackRate),
                label = t("倍速"),
                modifier = Modifier.weight(1f),
                onClick = { TheatreWorker.cyclePlaybackRate() },
            )
            StageToolButton(icon = Icons.share, label = t("导出"), modifier = Modifier.weight(1f), onClick = onOpenExport)
        }
    }
}

@Composable
private fun StageToolButton(
    icon: ImageVector? = null,
    text: String? = null,
    label: String,
    modifier: Modifier,
    onClick: () -> Unit,
) {
    Column(
        modifier.height(44.dp).clip(RoundedCornerShape(10.dp)).clickable(onClick = onClick),
        horizontalAlignment = Alignment.CenterHorizontally,
        verticalArrangement = Arrangement.spacedBy(4.dp, Alignment.CenterVertically),
    ) {
        if (icon != null) Icon(icon, null, tint = YY.c.t2, modifier = Modifier.size(17.dp))
        else if (text != null) Text(text, fontSize = 13.5.sp, fontWeight = FontWeight.SemiBold, color = YY.c.t2, style = YY.tnum)
        Text(label, fontSize = 10.5.sp, color = YY.c.t2)
    }
}

// ── Bottom Sheets: Scenes / Retake / Scene Cues+Speaker Edit / Export M4B ───────

@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun TheatreScenesBottomSheet(
    chapterTitle: String,
    scenes: List<TheatreScene>,
    activeSceneIdx: UInt,
    isPlayingThis: Boolean,
    onSelectScene: (TheatreScene) -> Unit,
    onRetakeScene: (TheatreScene) -> Unit,
    onEditScene: (TheatreScene) -> Unit,
    onDismiss: () -> Unit,
) {
    ModalBottomSheet(
        onDismissRequest = onDismiss,
        sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true),
        containerColor = YY.c.card,
        dragHandle = { YYSheetDragHandle() },
    ) {
        Column(
            Modifier.fillMaxWidth().padding(horizontal = 18.dp).padding(bottom = 26.dp),
            verticalArrangement = Arrangement.spacedBy(12.dp),
        ) {
            Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                Text("${t("段落")} · $chapterTitle", fontSize = 15.sp, fontWeight = FontWeight.Bold, color = YY.c.t1, modifier = Modifier.weight(1f), maxLines = 1, overflow = TextOverflow.Ellipsis)
                Box(Modifier.size(28.dp).clip(CircleShape).background(YY.c.inset).clickable(onClick = onDismiss), contentAlignment = Alignment.Center) {
                    Icon(Icons.close, t("关闭"), tint = YY.c.t2, modifier = Modifier.size(12.dp))
                }
            }
            Column(
                Modifier
                    .fillMaxWidth()
                    .heightIn(max = 360.dp)
                    .clip(RoundedCornerShape(14.dp))
                    .background(YY.c.inset)
                    .verticalScroll(rememberScrollState()),
            ) {
                scenes.forEachIndexed { idx, sc ->
                    if (idx > 0) HorizontalDivider(color = YY.c.line, thickness = 0.5.dp, modifier = Modifier.padding(start = 36.dp))
                    val playable = TheatreWorker.playableRelPath(sc) != null
                    val isCur = sc.sceneIndex == activeSceneIdx
                    Row(
                        Modifier.fillMaxWidth().alpha(if (playable) 1f else 0.45f).padding(horizontal = 10.dp),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(6.dp),
                    ) {
                        Row(
                            Modifier
                                .weight(1f)
                                .clickable(enabled = playable) { onSelectScene(sc) }
                                .padding(vertical = 10.dp),
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(9.dp),
                        ) {
                            Box(Modifier.width(18.dp), contentAlignment = Alignment.Center) {
                                if (isCur && isPlayingThis) {
                                    SpeakingBars(paused = false, size = 12.dp)
                                } else {
                                    Text("${sc.sceneIndex.toInt() + 1}", fontSize = 12.sp, fontWeight = FontWeight.SemiBold, color = YY.c.t3, style = YY.tnum)
                                }
                            }
                            Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
                                Text(sc.title, fontSize = 13.sp, fontWeight = if (isCur) FontWeight.SemiBold else FontWeight.Normal, color = YY.c.t1, maxLines = 1, overflow = TextOverflow.Ellipsis)
                                if (sc.acousticSpace.isNotEmpty()) {
                                    Text(sc.acousticSpace, fontSize = 11.sp, color = YY.c.t3, maxLines = 1, overflow = TextOverflow.Ellipsis)
                                }
                            }
                            if (sc.durationMs > 0u) {
                                Text(formatTheatreClock(sc.durationMs.toDouble() / 1000.0), fontSize = 11.sp, color = YY.c.t3, style = YY.tnum)
                            }
                        }
                        Box(Modifier.size(28.dp).clip(CircleShape).clickable { onEditScene(sc) }, contentAlignment = Alignment.Center) {
                            Icon(Icons.general, t("本场声学与配乐"), tint = YY.c.t3, modifier = Modifier.size(13.dp))
                        }
                        Box(Modifier.size(28.dp).clip(CircleShape).clickable { onRetakeScene(sc) }, contentAlignment = Alignment.Center) {
                            Icon(Icons.counterclockwise, t("重做这段"), tint = YY.c.t3, modifier = Modifier.size(13.dp))
                        }
                    }
                }
            }
        }
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun TheatreRetakeBottomSheet(
    engine: TheatreEngine,
    sceneIndex: UInt,
    scene: TheatreScene?,
    onSubmit: (String) -> Unit,
    onDismiss: () -> Unit,
) {
    val engOpt = TheatreEngineOption.option(engine)
    val showBgm = engOpt.supportsBgm && !scene?.bgmCue.isNullOrEmpty()
    var dropBgm by remember { mutableStateOf(false) }
    var note by remember { mutableStateOf("") }

    ModalBottomSheet(
        onDismissRequest = onDismiss,
        sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true),
        containerColor = YY.c.bg,
        dragHandle = { YYSheetDragHandle() },
    ) {
        Column(
            Modifier.fillMaxWidth().padding(horizontal = 18.dp).padding(bottom = 26.dp),
            verticalArrangement = Arrangement.spacedBy(12.dp),
        ) {
            Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
                    Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(7.dp)) {
                        Text(t("重做第 %lld 段", (sceneIndex.toInt() + 1).toLong()), fontSize = 16.sp, fontWeight = FontWeight.Bold, color = YY.c.t1)
                        Text(
                            t("保留原版"),
                            fontSize = 10.5.sp,
                            fontWeight = FontWeight.Medium,
                            color = YY.c.ok,
                            modifier = Modifier
                                .clip(RoundedCornerShape(5.dp))
                                .background(YY.c.ok.copy(alpha = 0.11f))
                                .padding(horizontal = 6.dp, vertical = 2.dp),
                        )
                    }
                    Text(t("%@ · 完成前原版照常播放", scene?.title.orEmpty()), fontSize = 12.sp, color = YY.c.t3)
                }
                Box(Modifier.size(28.dp).clip(CircleShape).background(YY.c.inset).clickable(onClick = onDismiss), contentAlignment = Alignment.Center) {
                    Icon(Icons.close, t("关闭"), tint = YY.c.t2, modifier = Modifier.size(12.dp))
                }
            }

            val bgmText = scene?.bgmCue
            if (showBgm && !bgmText.isNullOrEmpty()) {
                Row(
                    Modifier.fillMaxWidth().clip(RoundedCornerShape(12.dp)).background(YY.c.card).padding(11.dp),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(10.dp),
                ) {
                    Box(Modifier.size(28.dp).clip(RoundedCornerShape(8.dp)).background(YY.c.bg), contentAlignment = Alignment.Center) {
                        Icon(Icons.musicNote, null, tint = YY.c.t2, modifier = Modifier.size(14.dp))
                    }
                    Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
                        Text(t("本场配乐 · %@", bgmText), fontSize = 13.sp, fontWeight = FontWeight.SemiBold, color = YY.c.t1, maxLines = 1, overflow = TextOverflow.Ellipsis)
                        Text(
                            if (dropBgm) t("第 2 版将去掉配乐，仅保留人声与环境声") else t("第 2 版保留当前配乐"),
                            fontSize = 11.5.sp,
                            color = YY.c.t3,
                        )
                    }
                    Switch(
                        checked = !dropBgm,
                        onCheckedChange = { dropBgm = !it },
                        colors = SwitchDefaults.colors(checkedTrackColor = YY.c.t1, checkedThumbColor = YY.c.card),
                    )
                }
            }

            BasicTextField(
                value = note,
                onValueChange = { note = it },
                cursorBrush = SolidColor(YY.c.t1),
                textStyle = YY.font(12f, family = YY.serif).copy(color = YY.c.t1),
                decorationBox = { inner ->
                    Box(
                        Modifier
                            .fillMaxWidth()
                            .heightIn(min = 84.dp)
                            .clip(RoundedCornerShape(12.dp))
                            .background(YY.c.card)
                            .padding(12.dp),
                    ) {
                        if (note.isEmpty()) {
                            Text(t("补充调整说明，例如调整某位角色的语气或停顿节奏（可选）"), fontSize = 13.sp, color = YY.c.t3)
                        }
                        inner()
                    }
                },
            )

            Text(
                t("当前服务：%@ · 预计 1–2 分钟", engOpt.name),
                fontSize = 11.5.sp,
                color = YY.c.t3,
                modifier = Modifier.align(Alignment.CenterHorizontally),
            )

            Row(
                Modifier
                    .fillMaxWidth()
                    .height(44.dp)
                    .shadow(8.dp, CircleShape, ambientColor = Color.Black.copy(alpha = 0.10f))
                    .clip(CircleShape)
                    .background(Color.White)
                    .pressable(scale = 0.968f, label = t("重新生成")) {
                        val parts = ArrayList<String>()
                        if (showBgm && dropBgm) parts.add("去掉背景配乐，只保留人声与环境声")
                        note.trim().takeIf { it.isNotEmpty() }?.let { parts.add(it) }
                        onSubmit(if (parts.isEmpty()) "微调表演节奏与语气自然度" else parts.joinToString("；"))
                    },
                horizontalArrangement = Arrangement.spacedBy(7.dp, Alignment.CenterHorizontally),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                Icon(Icons.counterclockwise, null, tint = Color(0xFF1C1E22), modifier = Modifier.size(15.dp))
                Text(t("重新生成"), fontSize = 14.sp, fontWeight = FontWeight.SemiBold, color = Color(0xFF1C1E22))
            }
        }
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun TheatreSceneEditSheet(
    core: YuyueCore,
    dataDir: File,
    bookId: String,
    section: UInt,
    language: String,
    defaultNarratorId: String,
    engine: TheatreEngine,
    scene: TheatreScene,
    onChanged: () -> Unit,
    onDismiss: () -> Unit,
) {
    var acousticSpace by remember(scene.sceneIndex, scene.acousticSpace) { mutableStateOf(scene.acousticSpace) }
    var ambienceCue by remember(scene.sceneIndex, scene.ambienceCue) { mutableStateOf(scene.ambienceCue) }
    var bgmCue by remember(scene.sceneIndex, scene.bgmCue) { mutableStateOf(scene.bgmCue.orEmpty()) }
    var voices by remember(bookId, language) { mutableStateOf<List<BookVoice>>(emptyList()) }
    var pickingSpeakerId by remember { mutableStateOf<String?>(null) }

    LaunchedEffect(bookId, language) {
        voices = withContext(Dispatchers.IO) { Voices.all(language, bookId) }
    }

    ModalBottomSheet(
        onDismissRequest = onDismiss,
        sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true),
        containerColor = YY.c.bg,
        dragHandle = { YYSheetDragHandle() },
    ) {
        Column(
            Modifier
                .fillMaxWidth()
                .verticalScroll(rememberScrollState())
                .padding(horizontal = 18.dp)
                .padding(bottom = 26.dp),
            verticalArrangement = Arrangement.spacedBy(12.dp),
        ) {
            Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                Text(t("本场声学与配乐"), fontSize = 15.5.sp, fontWeight = FontWeight.Bold, color = YY.c.t1, modifier = Modifier.weight(1f))
                Box(Modifier.size(28.dp).clip(CircleShape).background(YY.c.inset).clickable(onClick = onDismiss), contentAlignment = Alignment.Center) {
                    Icon(Icons.close, t("关闭"), tint = YY.c.t2, modifier = Modifier.size(12.dp))
                }
            }

            SceneCueField(t("声学空间"), acousticSpace) { acousticSpace = it }
            SceneCueField(t("环境底噪"), ambienceCue) { ambienceCue = it }
            SceneCueField(t("背景配乐（留空即无）"), bgmCue) { bgmCue = it }

            Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                Box(
                    Modifier
                        .weight(1f)
                        .height(38.dp)
                        .clip(CircleShape)
                        .background(YY.c.inset)
                        .pressable(scale = 0.96f, label = t("保存调整")) {
                            TheatreWorker.updateSceneCues(
                                core = core,
                                bookId = bookId,
                                section = section,
                                sceneIndex = scene.sceneIndex,
                                acousticSpace = acousticSpace.trim(),
                                ambienceCue = ambienceCue.trim(),
                                bgmCue = bgmCue.trim().ifEmpty { null },
                            )
                            onChanged()
                            onDismiss()
                        },
                    contentAlignment = Alignment.Center,
                ) {
                    Text(t("保存调整"), fontSize = 13.sp, fontWeight = FontWeight.Medium, color = YY.c.t1)
                }
                Box(
                    Modifier
                        .weight(1.28f)
                        .height(38.dp)
                        .shadow(4.dp, CircleShape, ambientColor = Color.Black.copy(alpha = 0.08f))
                        .clip(CircleShape)
                        .background(Color.White)
                        .pressable(scale = 0.96f, label = t("保存并重新合成")) {
                            TheatreWorker.updateSceneCues(
                                core = core,
                                bookId = bookId,
                                section = section,
                                sceneIndex = scene.sceneIndex,
                                acousticSpace = acousticSpace.trim(),
                                ambienceCue = ambienceCue.trim(),
                                bgmCue = bgmCue.trim().ifEmpty { null },
                            )
                            TheatreWorker.rerenderScene(
                                core = core,
                                dataDir = dataDir,
                                bookId = bookId,
                                section = section,
                                sceneIndex = scene.sceneIndex,
                                language = language,
                                defaultNarratorId = defaultNarratorId,
                                preferredEngine = engine,
                            )
                            onChanged()
                            onDismiss()
                        },
                    contentAlignment = Alignment.Center,
                ) {
                    Text(t("保存并重新合成"), fontSize = 13.sp, fontWeight = FontWeight.SemiBold, color = Color(0xFF1C1E22))
                }
            }

            if (scene.speakers.isNotEmpty()) {
                Text(t("本段演员音色"), fontSize = 12.sp, fontWeight = FontWeight.SemiBold, color = YY.c.t2, modifier = Modifier.padding(top = 4.dp))
                Column(Modifier.fillMaxWidth().clip(RoundedCornerShape(14.dp)).background(YY.c.card)) {
                    scene.speakers.forEachIndexed { idx, sp ->
                        if (idx > 0) HorizontalDivider(color = YY.c.line, thickness = 0.5.dp, modifier = Modifier.padding(horizontal = 12.dp))
                        val voiceTitle = voices.firstOrNull { it.id == sp.voiceId }?.let(Voices::title) ?: t("默认声音")
                        Box {
                            Row(
                                Modifier
                                    .fillMaxWidth()
                                    .clickable { pickingSpeakerId = sp.id }
                                    .padding(horizontal = 12.dp, vertical = 10.dp),
                                verticalAlignment = Alignment.CenterVertically,
                                horizontalArrangement = Arrangement.spacedBy(10.dp),
                            ) {
                                CastAvatarCircle(sp.name.take(1), deterministicSpeakerHex(sp.id, sp.name, emptyMap()), 26)
                                Column(Modifier.weight(1f)) {
                                    Text(sp.name, fontSize = 13.sp, fontWeight = FontWeight.Medium, color = YY.c.t1)
                                    Text(voiceTitle, fontSize = 11.sp, color = YY.c.t3, maxLines = 1, overflow = TextOverflow.Ellipsis)
                                }
                                Icon(Icons.chevronRight, null, tint = YY.c.t3, modifier = Modifier.size(12.dp))
                            }
                            DropdownMenu(
                                expanded = pickingSpeakerId == sp.id,
                                onDismissRequest = { pickingSpeakerId = null },
                                containerColor = YY.c.card,
                                shape = RoundedCornerShape(14.dp),
                            ) {
                                voices.take(12).forEach { v ->
                                    DropdownMenuItem(
                                        text = { Text(Voices.title(v), fontSize = 13.sp, color = YY.c.t1) },
                                        trailingIcon = if (v.id == sp.voiceId) ({ Icon(Icons.check, null, tint = YY.c.t1, modifier = Modifier.size(14.dp)) }) else null,
                                        onClick = {
                                            pickingSpeakerId = null
                                            TheatreWorker.updateSceneSpeaker(core, bookId, section, scene.sceneIndex, sp.id, v.id)
                                            onChanged()
                                        },
                                    )
                                }
                            }
                        }
                    }
                }
            }
        }
    }
}

@Composable
private fun SceneCueField(label: String, value: String, onValueChange: (String) -> Unit) {
    Column(verticalArrangement = Arrangement.spacedBy(4.dp)) {
        Text(label, fontSize = 12.sp, fontWeight = FontWeight.Medium, color = YY.c.t2)
        BasicTextField(
            value = value,
            onValueChange = onValueChange,
            singleLine = true,
            cursorBrush = SolidColor(YY.c.t1),
            textStyle = YY.font(11.5f).copy(color = YY.c.t1),
            decorationBox = { inner ->
                Box(
                    Modifier
                        .fillMaxWidth()
                        .clip(RoundedCornerShape(11.dp))
                        .background(YY.c.card)
                        .padding(horizontal = 12.dp, vertical = 10.dp),
                ) { inner() }
            },
        )
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun TheatreExportBottomSheet(
    core: YuyueCore,
    dataDir: File,
    bookId: String,
    bookTitle: String,
    section: UInt,
    chapterTitle: String,
    sceneCount: Int,
    episodesBySection: Map<UInt, TheatreEpisode>,
    onDismiss: () -> Unit,
) {
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    val readyEps = remember(episodesBySection) {
        episodesBySection.values.filter { it.status == TheatreStatus.READY }.sortedBy { it.section }
    }
    var exportAll by remember { mutableStateOf(false) }
    var exporting by remember { mutableStateOf(false) }
    var exportError by remember { mutableStateOf<String?>(null) }

    ModalBottomSheet(
        onDismissRequest = onDismiss,
        sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true),
        containerColor = YY.c.bg,
        dragHandle = { YYSheetDragHandle() },
    ) {
        Column(
            Modifier.fillMaxWidth().padding(horizontal = 18.dp).padding(bottom = 26.dp),
            verticalArrangement = Arrangement.spacedBy(12.dp),
        ) {
            Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
                    Text(t("导出 M4B"), fontSize = 16.sp, fontWeight = FontWeight.Bold, color = YY.c.t1)
                    Text(
                        "$bookTitle · ${if (exportAll) t("共 %lld 章", readyEps.size.toLong()) else chapterTitle}.m4b",
                        fontSize = 12.sp,
                        color = YY.c.t3,
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis,
                    )
                }
                Box(Modifier.size(28.dp).clip(CircleShape).background(YY.c.inset).clickable(onClick = onDismiss), contentAlignment = Alignment.Center) {
                    Icon(Icons.close, t("关闭"), tint = YY.c.t2, modifier = Modifier.size(12.dp))
                }
            }

            Column(Modifier.fillMaxWidth().clip(RoundedCornerShape(14.dp)).background(YY.c.card)) {
                Row(
                    Modifier.fillMaxWidth().clickable { exportAll = false }.padding(13.dp),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
                        Text(t("仅导出本章"), fontSize = 13.5.sp, fontWeight = if (!exportAll) FontWeight.SemiBold else FontWeight.Normal, color = YY.c.t1)
                        Text(t("%@ · %lld 段", chapterTitle, sceneCount.toLong()), fontSize = 11.5.sp, color = YY.c.t3)
                    }
                    if (!exportAll) Icon(Icons.check, null, tint = YY.c.t1, modifier = Modifier.size(15.dp))
                }
                if (readyEps.size > 1) {
                    HorizontalDivider(color = YY.c.line, thickness = 0.5.dp, modifier = Modifier.padding(horizontal = 13.dp))
                    Row(
                        Modifier.fillMaxWidth().clickable { exportAll = true }.padding(13.dp),
                        verticalAlignment = Alignment.CenterVertically,
                    ) {
                        Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
                            Text(t("已生成的全部章节"), fontSize = 13.5.sp, fontWeight = if (exportAll) FontWeight.SemiBold else FontWeight.Normal, color = YY.c.t1)
                            Text(t("共 %lld 章", readyEps.size.toLong()), fontSize = 11.5.sp, color = YY.c.t3)
                        }
                        if (exportAll) Icon(Icons.check, null, tint = YY.c.t1, modifier = Modifier.size(15.dp))
                    }
                }
            }

            exportError?.let { err ->
                Text(err, fontSize = 11.5.sp, color = YY.c.danger)
            }

            Row(
                Modifier
                    .fillMaxWidth()
                    .height(44.dp)
                    .shadow(8.dp, CircleShape, ambientColor = Color.Black.copy(alpha = 0.10f))
                    .clip(CircleShape)
                    .background(Color.White)
                    .pressable(scale = 0.968f, enabled = !exporting, label = t("导出 M4B")) {
                        exporting = true
                        exportError = null
                        val targets = if (exportAll) readyEps.map { it.section } else listOf(section)
                        scope.launch {
                            try {
                                val exportDir = File(context.cacheDir, "export/theatre").apply { mkdirs() }
                                val stem = ChapterAudioExport.sanitizeFilename(bookTitle, "drama")
                                val dest = File(exportDir, "$stem.m4b")
                                if (targets.size > 1) {
                                    TheatreWorker.exportBookM4B(core, dataDir, bookId, targets, dest)
                                } else {
                                    TheatreWorker.exportM4B(core, dataDir, bookId, targets.firstOrNull() ?: section, dest)
                                }
                                exporting = false
                                onDismiss()
                                ChapterAudioExport.shareFiles(context, listOf(dest to "audio/mp4"), t("导出 M4B"))
                            } catch (e: Throwable) {
                                exporting = false
                                exportError = e.message ?: t("导出失败，请重试")
                            }
                        }
                    },
                horizontalArrangement = Arrangement.spacedBy(7.dp, Alignment.CenterHorizontally),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                if (exporting) {
                    CircularProgressIndicator(Modifier.size(14.dp), strokeWidth = 1.8.dp, color = Color(0xFF1C1E22))
                } else {
                    Icon(Icons.share, null, tint = Color(0xFF1C1E22), modifier = Modifier.size(15.dp))
                }
                Text(
                    if (exporting) t("正在导出") else t("导出 M4B"),
                    fontSize = 14.sp,
                    fontWeight = FontWeight.SemiBold,
                    color = Color(0xFF1C1E22),
                )
            }
        }
    }
}

private fun deterministicSpeakerHex(id: String, name: String, castColors: Map<String, String>): String {
    castColors[id]?.let { return it }
    castColors[name]?.let { return it }
    val palette = listOf("#5E7B95", "#8D6E7C", "#807958", "#5C8273", "#6E758C", "#8A6D5D")
    var h = -3750763034362895579L // FNV-1a 64-bit offset basis
    for (b in name.toByteArray(Charsets.UTF_8)) {
        h = h xor (b.toLong() and 0xFFL)
        h *= 1099511628211L
    }
    val idx = ((h xor (h ushr 32)) and 0x7FFFFFFFL).toInt() % palette.size
    return palette[idx]
}

private fun formatTheatreClock(seconds: Double): String {
    val s = seconds.roundToInt().coerceAtLeast(0)
    return String.format(Locale.US, "%d:%02d", s / 60, s % 60)
}
