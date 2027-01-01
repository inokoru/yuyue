package app.yuyue.reader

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
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.selection.selectable
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.Icon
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
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import app.yuyue.caption.CaptionManager
import app.yuyue.design.BookVolumeControl
import app.yuyue.design.Icons
import app.yuyue.design.YY
import app.yuyue.design.YYSegments
import app.yuyue.design.YYSheetDragHandle
import app.yuyue.design.YYSlider
import app.yuyue.design.pressable
import app.yuyue.speech.BookVoice
import app.yuyue.speech.CastScriptWorker
import app.yuyue.speech.Player
import app.yuyue.speech.SystemVoice
import app.yuyue.speech.TheatreWorker
import app.yuyue.speech.Voices
import app.yuyue.t
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import uniffi.yuyue_core.CastCharacter
import uniffi.yuyue_core.CastConfig
import uniffi.yuyue_core.CastMode
import uniffi.yuyue_core.TheatreEpisode
import uniffi.yuyue_core.TheatreStatus
import kotlin.math.abs
import kotlin.math.roundToInt

/** 听书, over the capsule (as on iPhone): cast mode (单声 / 旁白对白 / 全角色), voice & 试听,
 *  standalone 声剧 entry, speed with −/+ & 重置, volume, highlight, sleep timer, and 逐句模式. */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun ListenSheet(model: ReaderModel, dismiss: () -> Unit) {
    val player = model.player ?: return dismiss()
    var pickingVoice by remember { mutableStateOf(false) }
    var exportingChapter by remember { mutableStateOf(false) }
    var currentVoice by remember { mutableStateOf<BookVoice?>(null) }
    var page by remember { mutableStateOf(ListenPage.Main) }

    ModalBottomSheet(
        onDismissRequest = dismiss,
        sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true),
        containerColor = YY.c.card,
        dragHandle = { YYSheetDragHandle() },
    ) {
        Column(
            Modifier
                .fillMaxWidth()
                .verticalScroll(rememberScrollState())
                .padding(horizontal = 16.dp)
                .padding(bottom = 24.dp),
            verticalArrangement = Arrangement.spacedBy(12.dp),
        ) {
            when (page) {
                ListenPage.Sleep -> ReaderTimerSubpage(
                    model = model,
                    initialTab = ReaderTimerTab.Sleep,
                    backTitle = t("听书"),
                    onBack = { page = ListenPage.Main },
                )
                ListenPage.Highlight -> ReadHighlightListenSubpage(model) { page = ListenPage.Main }
                ListenPage.Main -> ListenMainContent(
                    model = model,
                    player = player,
                    currentVoice = currentVoice,
                    onCurrentChanged = { currentVoice = it },
                    onExport = if (currentVoice != null) ({ exportingChapter = true }) else null,
                    onSleep = { page = ListenPage.Sleep },
                    onHighlight = { page = ListenPage.Highlight },
                    onPickVoice = { pickingVoice = true },
                    onOpenCast = {
                        dismiss()
                        model.castInitialCharId = null
                        model.castShown = true
                    },
                    onOpenTheatre = {
                        dismiss()
                        model.theatreShown = true
                    },
                    dismiss = dismiss,
                )
            }
        }
    }

    if (exportingChapter) {
        val voice = currentVoice
        if (voice != null) {
            app.yuyue.speech.ChapterAudioExportSheet(
                core = model.core,
                bookId = model.bookID,
                section = player.spot?.section ?: model.section,
                bookTitle = model.detail?.summary?.title.orEmpty(),
                chapterTitle = model.chapterTitle.orEmpty(),
                author = model.detail?.summary?.authors?.firstOrNull(),
                voice = voice,
                language = player.language,
                dismiss = { exportingChapter = false },
            )
        } else {
            exportingChapter = false
        }
    }

    if (pickingVoice) {
        val sec = player.spot?.section ?: model.section
        val curSentence = player.spot?.sentence ?: model.sentence
        val nextLine = remember(sec, curSentence) {
            val all = runCatching { model.core.spokenSentences(model.bookID, sec.toUInt()) }.getOrDefault(emptyList())
            all.drop(curSentence + 1).firstOrNull { s -> s.any { it.isLetterOrDigit() } }
                ?: all.getOrNull(curSentence)?.takeIf { s -> s.any { it.isLetterOrDigit() } }
        }
        VoicePickerSheet(
            core = model.core,
            dataDir = model.library.dataDir,
            bookID = model.bookID,
            bookTitle = model.detail?.summary?.title,
            language = player.language,
            selectedId = currentVoice?.id,
            nextBookSentence = nextLine,
            readyVoiceId = player.readyOfflineVoice?.id,
            onSelect = { v ->
                player.choose(v, player.language)
                currentVoice = v
            },
            dismiss = {
                pickingVoice = false
                player.dismissReadyOfflineVoice()
            },
        )
    }
}

@Composable
private fun ListenMainContent(
    model: ReaderModel,
    player: Player,
    currentVoice: BookVoice?,
    onCurrentChanged: (BookVoice?) -> Unit,
    onExport: (() -> Unit)?,
    onSleep: () -> Unit,
    onHighlight: () -> Unit,
    onPickVoice: () -> Unit,
    onOpenCast: () -> Unit,
    onOpenTheatre: () -> Unit,
    dismiss: () -> Unit,
) {
    val ctx = LocalContext.current
    val sec = (player.spot?.section ?: model.section).coerceAtLeast(0).toUInt()

    ListenHeader(player = player, onExport = onExport, onSleep = onSleep)

    ListenVoiceAndCastCard(
        model = model,
        player = player,
        section = sec,
        currentVoice = currentVoice,
        onCurrentChanged = onCurrentChanged,
        onPickVoice = onPickVoice,
        onOpenCast = onOpenCast,
    )

    PrepareBetterVoiceRow(model.core, model.library.dataDir, player.language)

    player.thermalNotice?.let { notice ->
        Text(notice, fontSize = 11.sp, color = YY.c.warn, modifier = Modifier.padding(horizontal = 4.dp))
    }

    Speed(model, player)

    BookVolumeControl(
        followSystem = player.followSystemVolume,
        volume = player.bookVolume,
        onFollowSystemChange = { player.changeFollowSystemVolume(it) },
        onVolumeChange = { player.changeBookVolume(it) },
        onToggleMute = { player.toggleMute() },
    )

    ReadHighlightListenRow(model, onHighlight)

    if (!model.isPodcast) {
        TheatreEntryBar(model = model, section = sec, onClick = onOpenTheatre)
    }

    ListenActionTiles(model = model, player = player, ctx = ctx, dismiss = dismiss)
}

@Composable
private fun ListenVoiceAndCastCard(
    model: ReaderModel,
    player: Player,
    section: UInt,
    currentVoice: BookVoice?,
    onCurrentChanged: (BookVoice?) -> Unit,
    onPickVoice: () -> Unit,
    onOpenCast: () -> Unit,
) {
    val scope = rememberCoroutineScope()
    var reloadNonce by remember { mutableIntStateOf(0) }
    var castConfig by remember {
        mutableStateOf(CastConfig(false, CastMode.OFF, "cloud_director", null, null, false))
    }
    var castCharacters by remember { mutableStateOf<List<CastCharacter>>(emptyList()) }
    var narratorTitle by remember { mutableStateOf("") }
    var dialogueTitle by remember { mutableStateOf("") }

    LaunchedEffect(model.bookID) {
        CastScriptWorker.updated.collect { id -> if (id == model.bookID) reloadNonce++ }
    }

    LaunchedEffect(model.bookID, section, player.language, player.voiceVersion, reloadNonce) {
        val loaded = withContext(Dispatchers.IO) {
            val cfg = runCatching { model.core.castConfig(model.bookID) }.getOrElse { castConfig }
            val chars = runCatching { model.core.castCharacters(model.bookID, section) }.getOrDefault(emptyList())
            val narV = cfg.narratorVoice?.let { Voices.find(it, model.bookID) } ?: player.currentVoice(player.language)
            val dlgV = cfg.dialogueVoice?.let { Voices.find(it, model.bookID) } ?: player.currentVoice(player.language)
            Triple(cfg, chars, (narV?.let(Voices::title) ?: t("默认")) to (dlgV?.let(Voices::title) ?: t("默认")))
        }
        castConfig = loaded.first
        castCharacters = loaded.second
        narratorTitle = loaded.third.first
        dialogueTitle = loaded.third.second
    }

    Column(
        Modifier
            .fillMaxWidth()
            .clip(RoundedCornerShape(14.dp))
            .background(YY.c.inset)
            .padding(horizontal = 9.dp, vertical = 8.dp),
        verticalArrangement = Arrangement.spacedBy(8.dp),
    ) {
        if (!model.isPodcast) {
            YYSegments(
                items = listOf(
                    CastMode.OFF to t("单声"),
                    CastMode.DUAL_VOICE to t("旁白对白"),
                    CastMode.TROUPE to t("全角色"),
                ),
                selection = castConfig.mode,
                onSelect = { mode ->
                    val next = castConfig.copy(mode = mode, enabled = mode != CastMode.OFF)
                    castConfig = next
                    scope.launch {
                        withContext(Dispatchers.IO) {
                            runCatching { model.core.castSetConfig(model.bookID, next) }
                        }
                        if (mode == CastMode.TROUPE) {
                            CastScriptWorker.ensureAttributed(
                                core = model.core,
                                bookId = model.bookID,
                                section = section.toInt(),
                                prefetchNext = true,
                                userInitiated = true,
                            )
                        }
                        player.speakersChanged()
                        CastScriptWorker.updated.tryEmit(model.bookID)
                    }
                },
                small = true,
                modifier = Modifier.fillMaxWidth(),
            )
        }

        when {
            !model.isPodcast && castConfig.mode == CastMode.DUAL_VOICE -> {
                Row(
                    Modifier
                        .fillMaxWidth()
                        .clip(RoundedCornerShape(10.dp))
                        .clickable(onClick = onOpenCast)
                        .padding(vertical = 2.dp),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(10.dp),
                ) {
                    Box(
                        Modifier
                            .size(32.dp)
                            .clip(RoundedCornerShape(9.dp))
                            .background(YY.c.card)
                            .border(0.5.dp, YY.c.line, RoundedCornerShape(9.dp)),
                        contentAlignment = Alignment.Center,
                    ) {
                        SpeakingBars(paused = !model.isPlaying, size = 14.dp)
                    }
                    Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
                        Text(t("旁白与对白"), fontSize = 12.5.sp, fontWeight = FontWeight.SemiBold, color = YY.c.t1)
                        Text(
                            t("旁白 %@ · 对白 %@", narratorTitle, dialogueTitle),
                            fontSize = 10.5.sp,
                            color = YY.c.t2,
                            maxLines = 1,
                            overflow = TextOverflow.Ellipsis,
                        )
                    }
                    Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(2.dp)) {
                        Text(t("更换声音"), fontSize = 11.sp, color = YY.c.t2)
                        Icon(Icons.chevronRight, null, tint = YY.c.t2, modifier = Modifier.size(13.dp))
                    }
                }
            }
            !model.isPodcast && castConfig.mode == CastMode.TROUPE -> {
                TroupeSummaryRow(
                    model = model,
                    section = section,
                    characters = castCharacters,
                    onOpenCast = onOpenCast,
                )
            }
            else -> {
                VoiceRowInner(model, player, currentVoice, onCurrentChanged, onPickVoice)
            }
        }
    }
}

@Composable
private fun TroupeSummaryRow(
    model: ReaderModel,
    section: UInt,
    characters: List<CastCharacter>,
    onOpenCast: () -> Unit,
) {
    val active = remember(characters) { characters.filter { it.linesHere > 0u }.sortedByDescending { it.linesHere } }
    val names = remember(active) {
        active.take(4).joinToString("、") { it.name } + if (active.size > 4) t(" 等") else ""
    }
    val castState = CastScriptWorker.states[model.bookID] ?: CastScriptWorker.State.Idle
    val isRunning = castState is CastScriptWorker.State.Running
    val runDetail = (castState as? CastScriptWorker.State.Running)?.let { st ->
        when {
            active.isEmpty() -> t("正在分析本章对白，角色将逐一出现")
            st.totalQuotes > 0 -> t("已发现 %lld 位 · 匹配 %lld / %lld 句", active.size.toLong(), st.appliedQuotes.toLong(), st.totalQuotes.toLong())
            else -> names
        }
    }
    val stopReason = (castState as? CastScriptWorker.State.Stopped)?.message

    Row(
        Modifier.fillMaxWidth().padding(vertical = 2.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(8.dp),
    ) {
        Row(
            Modifier.weight(1f).clip(RoundedCornerShape(10.dp)).clickable(onClick = onOpenCast),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(10.dp),
        ) {
            if (isRunning && active.isEmpty()) {
                Box(Modifier.size(26.dp).clip(CircleShape).background(YY.c.card), contentAlignment = Alignment.Center) {
                    CircularProgressIndicator(Modifier.size(13.dp), strokeWidth = 1.6.dp, color = YY.c.t2)
                }
            } else {
                Row(horizontalArrangement = Arrangement.spacedBy((-6).dp)) {
                    if (active.isEmpty()) {
                        CastGhostAvatar(t("旁"), 26)
                    } else {
                        active.take(4).forEach { ch -> CastAvatarCircle(ch.avatar, ch.color, 26) }
                    }
                }
            }
            Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
                Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(5.dp)) {
                    Text(
                        when {
                            isRunning && active.isEmpty() -> t("正在识别本章角色…")
                            isRunning -> t("识别中 · 已发现 %lld 位角色", active.size.toLong())
                            active.isEmpty() -> t("全角色朗读")
                            else -> t("本章 %lld 位出场角色", active.size.toLong())
                        },
                        fontSize = 12.5.sp,
                        fontWeight = FontWeight.SemiBold,
                        color = YY.c.t1,
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis,
                        modifier = Modifier.weight(1f, fill = false),
                    )
                    if (isRunning && active.isNotEmpty()) {
                        CircularProgressIndicator(Modifier.size(11.dp), strokeWidth = 1.5.dp, color = YY.c.t2)
                    }
                }
                Text(
                    stopReason ?: runDetail ?: if (active.isEmpty()) t("点右侧查看或分配角色声音") else names,
                    fontSize = 10.5.sp,
                    color = if (stopReason != null) YY.c.danger else YY.c.t2,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                )
            }
            if (stopReason == null) {
                Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(2.dp)) {
                    Text(t("演员表"), fontSize = 11.sp, color = YY.c.t2)
                    Icon(Icons.chevronRight, null, tint = YY.c.t2, modifier = Modifier.size(13.dp))
                }
            }
        }
        if (stopReason != null) {
            Text(
                t("重试"),
                fontSize = 11.sp,
                fontWeight = FontWeight.SemiBold,
                color = YY.c.danger,
                modifier = Modifier.clickable {
                    CastScriptWorker.ensureAttributed(
                        core = model.core,
                        bookId = model.bookID,
                        section = section.toInt(),
                        prefetchNext = true,
                        userInitiated = true,
                    )
                }.padding(horizontal = 6.dp, vertical = 4.dp),
            )
        }
    }
}

@Composable
private fun TheatreEntryBar(model: ReaderModel, section: UInt, onClick: () -> Unit) {
    var episode by remember(model.bookID, section) { mutableStateOf<TheatreEpisode?>(null) }
    var reloadNonce by remember { mutableIntStateOf(0) }

    LaunchedEffect(model.bookID) {
        TheatreWorker.updated.collect { reloadNonce++ }
    }
    LaunchedEffect(model.bookID, section, reloadNonce) {
        episode = withContext(Dispatchers.IO) {
            runCatching { model.core.theatreEpisode(model.bookID, section) }.getOrNull()
        }
    }

    val busyText = TheatreWorker.backgroundStatusText(model.bookID, section)
    val isReady = episode?.status == TheatreStatus.READY
    val sceneCount = episode?.scenes?.size ?: 0
    val subText = when {
        busyText != null -> t("后台生成中 · %@", busyText)
        isReady -> t("已就绪 · %lld 段", sceneCount.toLong())
        else -> t("本章未生成 · 改编为多人演绎")
    }
    val actText = when {
        busyText != null -> t("看进度")
        isReady -> t("去收听")
        else -> t("生成")
    }

    Row(
        Modifier
            .fillMaxWidth()
            .clip(RoundedCornerShape(12.dp))
            .background(YY.c.inset)
            .pressable(scale = 0.985f, label = t("声剧"), onClick = onClick)
            .padding(horizontal = 9.dp, vertical = 8.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(10.dp),
    ) {
        Box(
            Modifier
                .size(32.dp)
                .clip(RoundedCornerShape(9.dp))
                .background(YY.c.card)
                .border(0.5.dp, YY.c.line, RoundedCornerShape(9.dp)),
            contentAlignment = Alignment.Center,
        ) {
            Icon(Icons.headphones, null, tint = YY.c.t1, modifier = Modifier.size(16.dp))
        }
        Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(5.dp)) {
                Text(t("声剧"), fontSize = 12.5.sp, fontWeight = FontWeight.SemiBold, color = YY.c.t1)
                if (isReady) {
                    Text(
                        t("已就绪"),
                        fontSize = 9.5.sp,
                        fontWeight = FontWeight.Medium,
                        color = YY.c.ok,
                        modifier = Modifier
                            .clip(RoundedCornerShape(4.dp))
                            .background(YY.c.ok.copy(alpha = 0.12f))
                            .padding(horizontal = 5.dp, vertical = 1.dp),
                    )
                }
            }
            Text(subText, fontSize = 10.5.sp, color = YY.c.t2, maxLines = 1, overflow = TextOverflow.Ellipsis)
        }
        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(2.dp)) {
            Text(actText, fontSize = 11.5.sp, fontWeight = FontWeight.Medium, color = YY.c.t1)
            Icon(Icons.chevronRight, null, tint = YY.c.t1, modifier = Modifier.size(13.dp))
        }
    }
}

@Composable
private fun ListenActionTiles(
    model: ReaderModel,
    player: Player,
    ctx: android.content.Context,
    dismiss: () -> Unit,
) {
    Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
        Row(horizontalArrangement = Arrangement.spacedBy(6.dp)) {
            if (model.hasDialogue) {
                Tile(
                    Icons.bubbles,
                    t("对话气泡"),
                    if (model.bubbles) t("开") else t("关"),
                    model.bubbles,
                    Modifier.weight(1f),
                ) { model.bubbles = !model.bubbles }
            }
            Tile(
                Icons.arrowDownCircle,
                t("逐句模式"),
                if (player.stepMode) t("每句停下") else t("关"),
                player.stepMode,
                Modifier.weight(1f),
            ) { player.stepMode = !player.stepMode }
            if (player.spot != null) {
                Tile(Icons.stop, t("停止朗读"), t("回到翻页"), false, Modifier.weight(1f)) {
                    player.stop()
                    dismiss()
                }
            }
        }
        val capOn = CaptionManager.overlayVisible
        val capInfo = CaptionManager.styleInfo(CaptionManager.settings.style)
        Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(6.dp)) {
            Tile(
                Icons.quote,
                t("悬浮书词"),
                if (capOn) t(capInfo.name) else t("关"),
                capOn,
                Modifier.weight(1f),
            ) {
                CaptionManager.toggleOverlay(ctx)
            }
            if (SHADOWING_FEATURE_ENABLED) {
                Tile(
                    Icons.waveform,
                    t("跟读"),
                    t("专注练句"),
                    false,
                    Modifier.weight(1f),
                ) {
                    dismiss()
                    model.shadowingRequest = buildBookStreamShadowingRequest(model, ctx)
                }
            }
        }
    }
}

@Composable
private fun VoiceRowInner(
    model: ReaderModel,
    player: Player,
    current: BookVoice?,
    onCurrentChanged: (BookVoice?) -> Unit,
    openPicker: () -> Unit,
) {
    val language = player.language
    val kokoroState = app.yuyue.speech.KokoroModel.state
    val neuTtsState = app.yuyue.speech.NeuTtsModel.state
    val pokkaState = app.yuyue.speech.PokkaModel.state
    val pokkaDownloading = app.yuyue.speech.PokkaModel.isDownloadingAny
    var previewing by remember { mutableStateOf(false) }
    val scope = rememberCoroutineScope()
    DisposableEffect(Unit) { onDispose { SystemVoice.Engine.stopPreview() } }
    LaunchedEffect(language, kokoroState, neuTtsState, pokkaState, player.spot?.section, player.voiceVersion, current?.id) {
        onCurrentChanged(player.currentVoice(language))
    }
    Row(
        Modifier.fillMaxWidth(),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(10.dp),
    ) {
        Box(Modifier.size(32.dp).background(YY.c.card, RoundedCornerShape(9.dp)), contentAlignment = Alignment.Center) {
            Icon(Icons.waveform, null, tint = YY.c.t1, modifier = Modifier.size(17.dp))
        }
        Column(Modifier.weight(1f).clickable { openPicker() }) {
            val v = current
            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(5.dp)) {
                Text(v?.let(Voices::title) ?: t("暂无可用声音"), fontSize = 12.5.sp, fontWeight = FontWeight.SemiBold, color = YY.c.t1, maxLines = 1, overflow = TextOverflow.Ellipsis, modifier = Modifier.weight(1f, fill = false))
                if (v is SystemVoice) {
                    Text(t("系统语音"), fontSize = 9.5.sp, color = YY.c.t2, modifier = Modifier.background(YY.c.card, RoundedCornerShape(4.dp)).padding(horizontal = 5.dp, vertical = 1.dp))
                }
            }
            val subText = when {
                player.readyOfflineVoice != null -> t("离线声音「%@」已就绪 · 点击右侧切换声音", Voices.title(player.readyOfflineVoice!!))
                (v is SystemVoice || (v as? app.yuyue.speech.CloudVoice)?.provider == app.yuyue.speech.CloudVoice.Provider.Free) &&
                    (kokoroState is app.yuyue.speech.KokoroModel.State.Downloading || pokkaDownloading) ->
                    t("离线旁白下载中，下载完成后将提示切换")
                else ->
                    listOf(language, if (v?.isOffline == false) t("云端（已读内容本地缓存）") else t("本地离线")).filter { it.isNotEmpty() }.joinToString(" · ")
            }
            Text(subText, fontSize = 10.5.sp, color = YY.c.t2, maxLines = 1, overflow = TextOverflow.Ellipsis)
        }
        current?.let { v ->
            var previewJob by remember { mutableStateOf<kotlinx.coroutines.Job?>(null) }
            DisposableEffect(Unit) {
                onDispose {
                    previewJob?.cancel()
                    SystemVoice.Engine.stopPreview()
                }
            }
            Text(
                if (previewing) t("合成中…") else t("试听"),
                fontSize = 11.sp,
                fontWeight = FontWeight.SemiBold,
                color = YY.c.t1,
                modifier = Modifier.clip(RoundedCornerShape(50)).background(YY.c.card).clickable {
                    if (model.isPlaying) player.pause()
                    if (previewing) {
                        previewJob?.cancel()
                        previewJob = null
                        SystemVoice.Engine.stopPreview()
                        previewing = false
                        return@clickable
                    }
                    if (v is SystemVoice) {
                        if (!v.preview(sample(language), language)) {
                            player.failure = t("本机系统语音尚未就绪，请稍后重试或检查系统文字转语音设置")
                        }
                    } else {
                        previewing = true
                        previewJob?.cancel()
                        previewJob = scope.launch {
                            try {
                                val speech = withContext(Dispatchers.IO) { v.render(sample(language), language) }
                                if (speech != null) {
                                    if (!SystemVoice.Engine.preview(speech)) {
                                        player.failure = t("试听播放失败，请重试")
                                    }
                                } else {
                                    player.failure = t("试听失败，请重试")
                                }
                            } catch (e: kotlinx.coroutines.CancellationException) {
                                throw e
                            } catch (e: Throwable) {
                                player.failure = (e as? app.yuyue.speech.CloudVoice.Failure)?.message?.takeIf { it.isNotBlank() }
                                    ?: (e as? SystemVoice.Failure)?.message?.takeIf { it.isNotBlank() }
                                    ?: t("试听失败，请重试")
                            } finally {
                                previewing = false
                            }
                        }
                    }
                }.padding(horizontal = 10.dp, vertical = 5.dp),
            )
        }
        Row(Modifier.clickable { openPicker() }.padding(vertical = 4.dp), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(3.dp)) {
            if (player.readyOfflineVoice != null) {
                Box(Modifier.size(6.dp).background(YY.c.ok, CircleShape))
            }
            Text(t("换声音"), fontSize = 11.sp, color = if (player.readyOfflineVoice != null) YY.c.t1 else YY.c.t2)
            Icon(Icons.chevronRight, null, tint = YY.c.t2, modifier = Modifier.size(14.dp))
        }
    }
}

private fun sample(language: String): String = when (Player.canonicalLanguage(language)) {
    "zh" -> "你好，我来给你读这本书。"
    "yue" -> "你好，我嚟同你读呢本书。"
    "ja" -> "こんにちは、この本を朗読します。"
    "fr" -> "Bonjour, je vais vous lire ce livre."
    "ko" -> "안녕하세요, 이 책을 읽어 드릴게요."
    "de" -> "Hallo, ich lese dir dieses Buch vor."
    "es" -> "Hola, te leeré este libro."
    "it" -> "Ciao, ti leggerò questo libro."
    "pt" -> "Olá, vou ler este livro para você."
    "ru" -> "Привет, я прочитаю тебе эту книгу."
    else -> "Hello, I'll read this book to you."
}

private val rates = listOf(0.8f, 1.0f, 1.5f, 2.0f, 2.5f, 3.0f)

private fun rateText(r: Float) = if (r == r.roundToInt().toFloat()) "${r.roundToInt()}" else "%.1f".format(r)

@Composable
private fun Speed(model: ReaderModel, player: Player) {
    Column(verticalArrangement = Arrangement.spacedBy(4.dp)) {
        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(7.dp)) {
            Text(t("速度"), fontSize = 11.5.sp, fontWeight = FontWeight.SemiBold, color = YY.c.t1)
            Text(rateText(player.rate) + "×", fontSize = 17.sp, fontWeight = FontWeight.Bold, color = YY.c.t1, style = YY.tnum)
            Row(horizontalArrangement = Arrangement.spacedBy(4.dp)) {
                Box(
                    Modifier
                        .size(24.dp)
                        .clip(RoundedCornerShape(6.dp))
                        .background(YY.c.inset)
                        .pressable(scale = 0.92f, label = t("减速")) {
                            val next = (((player.rate - 0.1f) * 10f).roundToInt() / 10f).coerceAtLeast(0.8f)
                            player.changeRate(next)
                        },
                    contentAlignment = Alignment.Center,
                ) {
                    Text("−", fontSize = 13.sp, fontWeight = FontWeight.Medium, color = YY.c.t1)
                }
                Box(
                    Modifier
                        .size(24.dp)
                        .clip(RoundedCornerShape(6.dp))
                        .background(YY.c.inset)
                        .pressable(scale = 0.92f, label = t("加速")) {
                            val next = (((player.rate + 0.1f) * 10f).roundToInt() / 10f).coerceAtMost(3.0f)
                            player.changeRate(next)
                        },
                    contentAlignment = Alignment.Center,
                ) {
                    Text("+", fontSize = 13.sp, fontWeight = FontWeight.Medium, color = YY.c.t1)
                }
            }
            if (abs(player.rate - 1.0f) > 0.02f) {
                Text(
                    t("重置"),
                    fontSize = 11.sp,
                    fontWeight = FontWeight.Medium,
                    color = YY.c.t2,
                    modifier = Modifier.clip(RoundedCornerShape(5.dp)).clickable { player.changeRate(1.0f) }.padding(horizontal = 4.dp, vertical = 2.dp),
                )
            } else {
                Text(t("不变调"), fontSize = 10.sp, fontWeight = FontWeight.Medium, color = YY.c.t2, modifier = Modifier.background(YY.c.inset, RoundedCornerShape(5.dp)).padding(horizontal = 6.dp, vertical = 2.dp))
            }
            Spacer(Modifier.weight(1f))
            Text(t("本%@约剩 %lld 分钟", t("章"), minutesLeft(model, player)), fontSize = 10.5.sp, color = YY.c.t3, style = YY.tnum, maxLines = 1, overflow = TextOverflow.Ellipsis)
        }
        YYSlider(player.rate, { player.changeRate((it * 10).roundToInt() / 10f) }, 0.8f..3.0f, description = t("语速"), state = rateText(player.rate))
        Row(Modifier.fillMaxWidth().padding(horizontal = 2.dp), horizontalArrangement = Arrangement.SpaceBetween) {
            for (r in rates) {
                val on = abs(player.rate - r) < 0.05f
                Text(
                    rateText(r), fontSize = 11.sp, fontWeight = if (on) FontWeight.Bold else FontWeight.Normal,
                    color = if (on) YY.c.t1 else YY.c.t3, style = YY.tnum,
                    modifier = Modifier.clip(RoundedCornerShape(6.dp)).selectable(on, role = Role.RadioButton) { player.changeRate(r) }.padding(horizontal = 6.dp, vertical = 4.dp),
                )
            }
        }
    }
}

/** Minutes of listening left in the chapter at this speed (about 220 characters a minute at 1×). */
private fun minutesLeft(model: ReaderModel, player: Player): Int {
    val s = model.detail?.sections?.getOrNull(model.section) ?: return 0
    val n = maxOf(1, s.sentences.toInt())
    val left = s.units.toDouble() * (n - model.sentence) / n
    return maxOf(1, (left / 220 / maxOf(0.5f, player.rate)).roundToInt())
}

private enum class ListenPage { Main, Sleep, Highlight }

@Composable
private fun ListenHeader(player: Player, onExport: (() -> Unit)?, onSleep: () -> Unit) {
    val sleepOn = player.sleep != Player.Sleep.Off
    val restOn = RestReminderManager.enabled
    val timerOn = sleepOn || restOn
    val badge = ReaderTimerSummary.sleepBadge(player) ?: ReaderTimerSummary.restBadge(sleepOn)
    val icon = when {
        sleepOn -> Icons.sleepFill
        restOn -> Icons.cup
        else -> Icons.clock
    }
    Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
        Text(t("听书"), fontSize = 15.sp, fontWeight = FontWeight.Bold, color = YY.c.t1)
        Spacer(Modifier.weight(1f))
        if (onExport != null) {
            Box(
                Modifier
                    .size(32.dp)
                    .clip(CircleShape)
                    .background(YY.c.inset)
                    .clickable(onClickLabel = t("导出本章音频与字幕"), onClick = onExport),
                contentAlignment = Alignment.Center,
            ) {
                Icon(Icons.share, t("导出本章音频与字幕"), tint = YY.c.t2, modifier = Modifier.size(15.dp))
            }
        }
        val ink = if (timerOn) YY.tint.accent else YY.c.t2
        Row(
            Modifier
                .heightIn(min = 32.dp)
                .clip(CircleShape)
                .background(if (timerOn) YY.tint.accentSoft else YY.c.inset)
                .clickable(onClickLabel = t("定时"), onClick = onSleep)
                .padding(horizontal = if (badge != null) 10.dp else 8.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(4.dp),
        ) {
            Icon(icon, t("定时"), tint = ink, modifier = Modifier.size(15.dp))
            badge?.let { text ->
                Text(text, fontSize = 11.sp, fontWeight = FontWeight.SemiBold, color = ink, style = YY.tnum, maxLines = 1)
            }
        }
    }
}

@Composable
private fun Tile(icon: androidx.compose.ui.graphics.vector.ImageVector, title: String, detail: String, on: Boolean, modifier: Modifier, onClick: () -> Unit) {
    val ink = if (on) YY.tint.accent else YY.c.t1
    Column(
        modifier.clip(RoundedCornerShape(12.dp)).background(if (on) YY.tint.accentSoft else YY.c.inset).clickable(onClick = onClick).padding(10.dp),
        verticalArrangement = Arrangement.spacedBy(2.dp),
    ) {
        Icon(icon, null, tint = ink, modifier = Modifier.size(15.dp).padding(bottom = 1.dp))
        Text(title, fontSize = 12.sp, fontWeight = FontWeight.SemiBold, color = ink, maxLines = 1, overflow = TextOverflow.Ellipsis)
        Text(detail, fontSize = 10.5.sp, color = YY.c.t2, style = YY.tnum, maxLines = 1, overflow = TextOverflow.Ellipsis)
    }
}
