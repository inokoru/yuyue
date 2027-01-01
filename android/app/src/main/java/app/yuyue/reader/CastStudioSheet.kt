package app.yuyue.reader

import android.net.Uri
import androidx.activity.compose.BackHandler
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.WindowInsets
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
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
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
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.compose.ui.window.Dialog
import androidx.compose.ui.window.DialogProperties
import app.yuyue.design.Icons
import app.yuyue.design.SyncDialogSystemBars
import app.yuyue.design.YY
import app.yuyue.design.YYMotion
import app.yuyue.design.YYSegments
import app.yuyue.design.fullScreenDialogTopPadding
import app.yuyue.design.pressable
import app.yuyue.speech.BookVoice
import app.yuyue.speech.CastScriptWorker
import app.yuyue.speech.ChapterAudioExport
import app.yuyue.speech.Player
import app.yuyue.speech.SystemVoice
import app.yuyue.speech.VoiceActing
import app.yuyue.speech.Voices
import app.yuyue.t
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import uniffi.yuyue_core.CastCharacter
import uniffi.yuyue_core.CastConfig
import uniffi.yuyue_core.CastEditOp
import uniffi.yuyue_core.CastMode
import uniffi.yuyue_core.CastMood
import uniffi.yuyue_core.UtteranceKind
import uniffi.yuyue_core.YuyueCore
import java.io.File

/**
 * 04 Cast Studio Sheet (演员表 + 角色详情 · Android full-screen sheet).
 * Split into focused child composables to stay well below the 256 DEX register ceiling.
 */
@Composable
fun CastStudioSheet(
    core: YuyueCore,
    dataDir: File,
    bookId: String,
    bookTitle: String,
    section: UInt,
    chapterTitle: String,
    language: String,
    player: Player?,
    returnLabel: String? = null,
    initialCharId: String? = null,
    onChanged: (() -> Unit)? = null,
    onClose: () -> Unit,
) {
    Dialog(
        onDismissRequest = onClose,
        properties = DialogProperties(usePlatformDefaultWidth = false, decorFitsSystemWindows = false),
    ) {
        SyncDialogSystemBars(fullScreen = true)
        CastStudioHost(
            core = core,
            dataDir = dataDir,
            bookId = bookId,
            bookTitle = bookTitle,
            section = section,
            chapterTitle = chapterTitle,
            language = language,
            player = player,
            returnLabel = returnLabel,
            initialCharId = initialCharId,
            onChanged = onChanged,
            onClose = onClose,
        )
    }
}

@Composable
internal fun CastStudioHost(
    core: YuyueCore,
    dataDir: File,
    bookId: String,
    bookTitle: String,
    section: UInt,
    chapterTitle: String,
    language: String,
    player: Player?,
    returnLabel: String? = null,
    initialCharId: String? = null,
    onChanged: (() -> Unit)? = null,
    onClose: () -> Unit,
) {
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    var reloadNonce by remember { mutableIntStateOf(0) }
    var config by remember {
        mutableStateOf(
            CastConfig(
                enabled = false,
                mode = CastMode.OFF,
                troupePreset = "cloud_director",
                narratorVoice = null,
                dialogueVoice = null,
                skipSpeechTags = false,
            ),
        )
    }
    var characters by remember { mutableStateOf<List<CastCharacter>>(emptyList()) }
    var availableVoices by remember { mutableStateOf<List<BookVoice>>(emptyList()) }
    var voiceByCharId by remember { mutableStateOf<Map<String, BookVoice?>>(emptyMap()) }
    var selectedCharId by remember { mutableStateOf(initialCharId?.takeIf { it.isNotEmpty() } ?: "nar") }
    var detailOpen by remember { mutableStateOf(!initialCharId.isNullOrEmpty() && initialCharId != "nar") }
    var sampleIndex by remember { mutableIntStateOf(0) }
    var previewingKey by remember { mutableStateOf<String?>(null) }
    var previewJob by remember { mutableStateOf<Job?>(null) }
    var cloneTargetName by remember { mutableStateOf<String?>(null) }
    var mergePickerOpen by remember { mutableStateOf(false) }
    var statusMessage by remember { mutableStateOf<String?>(null) }

    fun showStatus(msg: String) {
        statusMessage = msg
        scope.launch {
            delay(2200L)
            if (statusMessage == msg) statusMessage = null
        }
    }

    fun stopPreview() {
        previewJob?.cancel()
        previewJob = null
        SystemVoice.Engine.stopPreview()
        previewingKey = null
    }

    fun notifyChanged() {
        player?.speakersChanged()
        CastScriptWorker.updated.tryEmit(bookId)
        onChanged?.invoke()
        reloadNonce++
    }

    fun togglePreview(
        key: String,
        voice: BookVoice?,
        charId: String? = null,
        text: String? = null,
        direction: String = "",
        mood: CastMood = CastMood.NEUTRAL,
    ) {
        if (previewingKey == key) {
            stopPreview()
            return
        }
        if (voice == null) return
        stopPreview()
        previewingKey = key
        previewJob = scope.launch {
            val spoken = text?.takeIf { it.isNotEmpty() } ?: withContext(Dispatchers.IO) {
                charId?.let { CastVoiceHelper.sampleQuotes(core, bookId, section, it).firstOrNull()?.text }
            } ?: t("你好，这一段由我来读。")
            try {
                if (voice is SystemVoice) {
                    val ok = voice.preview(spoken, language) {
                        scope.launch { if (previewingKey == key) previewingKey = null }
                    }
                    if (!ok && previewingKey == key) previewingKey = null
                } else {
                    val acting = VoiceActing(direction = direction, mood = mood, utteranceKind = UtteranceKind.DIALOGUE)
                    val speech = withContext(Dispatchers.IO) {
                        voice.render(spoken, language, acting.takeIf { !it.isFlat })
                    }
                    if (speech != null) {
                        val ok = SystemVoice.Engine.preview(speech) {
                            scope.launch { if (previewingKey == key) previewingKey = null }
                        }
                        if (!ok && previewingKey == key) previewingKey = null
                    } else if (previewingKey == key) {
                        previewingKey = null
                    }
                }
            } catch (_: Throwable) {
                if (previewingKey == key) previewingKey = null
            }
        }
    }

    fun applyVoice(voiceId: String, forCharId: String) {
        scope.launch {
            withContext(Dispatchers.IO) {
                when (forCharId) {
                    "nar" -> {
                        val next = config.copy(narratorVoice = voiceId)
                        runCatching { core.castSetConfig(bookId, next) }
                    }
                    "__dual__" -> {
                        val next = config.copy(dialogueVoice = voiceId)
                        runCatching { core.castSetConfig(bookId, next) }
                    }
                    else -> {
                        runCatching { core.castEditCharacter(bookId, CastEditOp.SetVoice(forCharId, voiceId)) }
                    }
                }
            }
            val title = Voices.find(voiceId, bookId)?.let(Voices::title)
            notifyChanged()
            if (title != null) showStatus(t("已改用「%@」", title))
        }
    }

    val importLauncher = rememberLauncherForActivityResult(ActivityResultContracts.OpenDocument()) { uri: Uri? ->
        if (uri == null) return@rememberLauncherForActivityResult
        scope.launch {
            val raw = withContext(Dispatchers.IO) {
                runCatching {
                    context.contentResolver.openInputStream(uri)?.bufferedReader(Charsets.UTF_8)?.use { it.readText() }
                }.getOrNull()
            }
            if (raw == null) {
                showStatus(t("读取角色配置文件失败"))
                return@launch
            }
            val count = withContext(Dispatchers.IO) {
                runCatching { core.castImportScript(bookId, raw) }.getOrNull()
            }
            if (count != null) {
                notifyChanged()
                showStatus(t("已导入 %lld 条角色配置", count.toLong()))
            } else {
                showStatus(t("角色配置格式无法识别"))
            }
        }
    }

    DisposableEffect(Unit) { onDispose { stopPreview() } }

    LaunchedEffect(bookId) {
        CastScriptWorker.updated.collect { id ->
            if (id == bookId) reloadNonce++
        }
    }

    LaunchedEffect(bookId, section, language, reloadNonce) {
        val loaded = withContext(Dispatchers.IO) {
            val cfg = runCatching { core.castConfig(bookId) }.getOrElse { config }
            val chars = runCatching { core.castCharacters(bookId, section) }.getOrDefault(emptyList())
            val voices = Voices.all(language, bookId)
            Triple(cfg, chars, voices)
        }
        config = loaded.first
        characters = loaded.second
        availableVoices = loaded.third
        val map = HashMap<String, BookVoice?>()
        map["nar"] = CastVoiceHelper.resolvedVoice("nar", bookId, language, config, characters, player)
        map["__dual__"] = CastVoiceHelper.resolvedVoice("__dual__", bookId, language, config, characters, player)
        for (ch in characters) {
            map[ch.id] = CastVoiceHelper.resolvedVoice(ch.id, bookId, language, config, characters, player)
        }
        voiceByCharId = map
        if (config.mode == CastMode.TROUPE) {
            CastScriptWorker.ensureAttributed(core, bookId, section.toInt(), prefetchNext = true, userInitiated = false)
        }
    }

    BackHandler(enabled = detailOpen) {
        detailOpen = false
    }

    val displayName: (String) -> String = { id ->
        when (id) {
            "nar" -> t("旁白")
            "__dual__" -> t("全部对白")
            else -> characters.firstOrNull { it.id == id }?.name ?: id
        }
    }

    Column(
        Modifier
            .fillMaxSize()
            .background(YY.c.card)
            .fullScreenDialogTopPadding()
            .navigationBarsPadding(),
    ) {
        CastStudioTopBar(
            detailOpen = detailOpen,
            title = if (detailOpen) displayName(selectedCharId) else (returnLabel ?: ""),
            onBack = { if (detailOpen) detailOpen = false else onClose() },
            onExport = {
                scope.launch {
                    val file = withContext(Dispatchers.IO) {
                        val json = runCatching { core.castExportScript(bookId) }.getOrNull() ?: return@withContext null
                        val stem = ChapterAudioExport.sanitizeFilename(bookTitle, "cast")
                        val dir = File(context.cacheDir, "export/cast").apply { mkdirs() }
                        File(dir, "$stem.yyscript.json").also { it.writeText(json, Charsets.UTF_8) }
                    }
                    if (file != null) {
                        ChapterAudioExport.shareFiles(context, listOf(file to "application/json"), t("分享角色配置"))
                        showStatus(t("已导出角色配置"))
                    }
                }
            },
            onImport = { importLauncher.launch(arrayOf("application/json", "text/plain", "*/*")) },
            onClear = {
                scope.launch {
                    withContext(Dispatchers.IO) { runCatching { core.castClearBook(bookId) } }
                    selectedCharId = "nar"
                    detailOpen = false
                    notifyChanged()
                    showStatus(t("已清空本书角色识别"))
                }
            },
        )

        AnimatedVisibility(
            visible = statusMessage != null,
            enter = fadeIn(YYMotion.quick()),
            exit = fadeOut(YYMotion.exit()),
        ) {
            statusMessage?.let { msg ->
                Text(
                    msg,
                    fontSize = 11.5.sp,
                    color = YY.c.t2,
                    textAlign = TextAlign.Center,
                    modifier = Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 4.dp),
                )
            }
        }

        if (detailOpen) {
            CastDetailBody(
                core = core,
                bookId = bookId,
                section = section,
                charId = selectedCharId,
                config = config,
                characters = characters,
                availableVoices = availableVoices,
                currentVoice = voiceByCharId[selectedCharId],
                sampleIndex = sampleIndex,
                previewingKey = previewingKey,
                onNextSample = { sampleIndex++ },
                onPreview = { key, voice, text, dir, mood -> togglePreview(key, voice, text = text, direction = dir, mood = mood) },
                onPickVoice = { voiceId -> applyVoice(voiceId, selectedCharId) },
                onSavePersona = { text ->
                    scope.launch {
                        withContext(Dispatchers.IO) {
                            runCatching { core.castEditCharacter(bookId, CastEditOp.SetPersona(selectedCharId, text.trim())) }
                        }
                        notifyChanged()
                        showStatus(t("已保存声线描述"))
                    }
                },
                onOpenClone = { cloneTargetName = displayName(selectedCharId) },
                onOpenMerge = { mergePickerOpen = true },
                onRemoveCharacter = {
                    scope.launch {
                        withContext(Dispatchers.IO) {
                            runCatching { core.castEditCharacter(bookId, CastEditOp.RemoveCharacter(selectedCharId)) }
                        }
                        selectedCharId = "nar"
                        detailOpen = false
                        notifyChanged()
                        showStatus(t("已移出演员表，台词改由旁白朗读"))
                    }
                },
            )
        } else {
            CastListBody(
                bookId = bookId,
                bookTitle = bookTitle,
                chapterTitle = chapterTitle,
                config = config,
                characters = characters,
                voiceByCharId = voiceByCharId,
                previewingKey = previewingKey,
                onModeSelect = { mode ->
                    val next = config.copy(mode = mode, enabled = mode != CastMode.OFF)
                    config = next
                    scope.launch {
                        withContext(Dispatchers.IO) { runCatching { core.castSetConfig(bookId, next) } }
                        if (mode == CastMode.OFF) selectedCharId = "nar"
                        if (mode == CastMode.TROUPE) {
                            CastScriptWorker.ensureAttributed(core, bookId, section.toInt(), prefetchNext = true, userInitiated = true)
                        }
                        notifyChanged()
                    }
                },
                onRetryAttribution = {
                    CastScriptWorker.ensureAttributed(core, bookId, section.toInt(), prefetchNext = true, userInitiated = true)
                },
                onOpenChar = { cid ->
                    selectedCharId = cid
                    sampleIndex = 0
                    detailOpen = true
                },
                onPreviewChar = { cid, voice ->
                    togglePreview("cast:$cid", voice, charId = if (cid == "__dual__") "nar" else cid)
                },
            )
        }
    }

    if (mergePickerOpen) {
        CastMergeDialog(
            candidates = characters.filter { it.id != selectedCharId },
            onDismiss = { mergePickerOpen = false },
            onMerge = { target ->
                mergePickerOpen = false
                scope.launch {
                    withContext(Dispatchers.IO) {
                        runCatching { core.castEditCharacter(bookId, CastEditOp.Merge(selectedCharId, target.id)) }
                    }
                    selectedCharId = target.id
                    notifyChanged()
                    showStatus(t("已并入「%@」", target.name))
                }
            },
        )
    }

    cloneTargetName?.let { targetName ->
        Dialog(
            onDismissRequest = { cloneTargetName = null },
            properties = DialogProperties(usePlatformDefaultWidth = false, decorFitsSystemWindows = false),
        ) {
            SyncDialogSystemBars(fullScreen = true)
            Column(
                Modifier
                    .fillMaxSize()
                    .background(YY.c.bg)
                    .fullScreenDialogTopPadding()
                    .navigationBarsPadding()
                    .verticalScroll(rememberScrollState())
                    .padding(16.dp),
            ) {
                VoiceClonePanel(
                    core = core,
                    dataDir = dataDir,
                    language = language,
                    previewSentence = t("你好，这一段由我来读。"),
                    bookTitle = bookTitle,
                    initialName = targetName,
                    onCancel = { cloneTargetName = null },
                    onSaved = { card ->
                        applyVoice(card.id, selectedCharId)
                        cloneTargetName = null
                        showStatus(t("已克隆并绑定音色"))
                    },
                )
            }
        }
    }
}

@Composable
private fun CastStudioTopBar(
    detailOpen: Boolean,
    title: String,
    onBack: () -> Unit,
    onExport: () -> Unit,
    onImport: () -> Unit,
    onClear: () -> Unit,
) {
    var menuOpen by remember { mutableStateOf(false) }
    Row(
        Modifier
            .fillMaxWidth()
            .padding(horizontal = 16.dp, vertical = 10.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Box(
            Modifier
                .size(34.dp)
                .clip(CircleShape)
                .background(YY.c.inset)
                .pressable(scale = 0.92f, label = t("返回"), onClick = onBack),
            contentAlignment = Alignment.Center,
        ) {
            Icon(Icons.chevronLeft, t("返回"), tint = YY.c.t1, modifier = Modifier.size(16.dp))
        }
        Spacer(Modifier.weight(1f))
        if (title.isNotEmpty()) {
            Text(
                title,
                fontSize = if (detailOpen) 15.sp else 12.sp,
                fontWeight = if (detailOpen) FontWeight.SemiBold else FontWeight.Normal,
                color = if (detailOpen) YY.c.t1 else YY.c.t3,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis,
            )
        }
        Spacer(Modifier.weight(1f))
        if (detailOpen) {
            Spacer(Modifier.size(34.dp))
        } else {
            Box {
                Box(
                    Modifier
                        .size(34.dp)
                        .clip(CircleShape)
                        .background(YY.c.inset)
                        .pressable(scale = 0.92f, label = t("更多")) { menuOpen = true },
                    contentAlignment = Alignment.Center,
                ) {
                    Icon(Icons.more, t("更多"), tint = YY.c.t1, modifier = Modifier.size(16.dp))
                }
                DropdownMenu(
                    expanded = menuOpen,
                    onDismissRequest = { menuOpen = false },
                    containerColor = YY.c.card,
                    shape = RoundedCornerShape(14.dp),
                ) {
                    DropdownMenuItem(
                        leadingIcon = { Icon(Icons.share, null, tint = YY.c.t1, modifier = Modifier.size(16.dp)) },
                        text = { Text(t("分享角色配置"), fontSize = 13.5.sp, color = YY.c.t1) },
                        onClick = { menuOpen = false; onExport() },
                    )
                    DropdownMenuItem(
                        leadingIcon = { Icon(Icons.squareArrowDown, null, tint = YY.c.t1, modifier = Modifier.size(16.dp)) },
                        text = { Text(t("导入角色配置"), fontSize = 13.5.sp, color = YY.c.t1) },
                        onClick = { menuOpen = false; onImport() },
                    )
                    HorizontalDivider(color = YY.c.line, thickness = 0.5.dp)
                    DropdownMenuItem(
                        leadingIcon = { Icon(Icons.delete, null, tint = YY.c.danger, modifier = Modifier.size(16.dp)) },
                        text = { Text(t("清空本书角色记录"), fontSize = 13.5.sp, color = YY.c.danger) },
                        onClick = { menuOpen = false; onClear() },
                    )
                }
            }
        }
    }
}

@Composable
private fun CastListBody(
    bookId: String,
    bookTitle: String,
    chapterTitle: String,
    config: CastConfig,
    characters: List<CastCharacter>,
    voiceByCharId: Map<String, BookVoice?>,
    previewingKey: String?,
    onModeSelect: (CastMode) -> Unit,
    onRetryAttribution: () -> Unit,
    onOpenChar: (String) -> Unit,
    onPreviewChar: (String, BookVoice?) -> Unit,
) {
    val activeChars = remember(characters) { characters.filter { it.linesHere > 0u }.sortedByDescending { it.linesHere } }
    val otherChars = remember(characters) { characters.filter { it.linesHere == 0u }.sortedByDescending { it.linesSoFar } }
    val sheetTitle = if (config.mode == CastMode.OFF) t("朗读声音") else t("演员表")

    Column(
        Modifier
            .fillMaxSize()
            .verticalScroll(rememberScrollState())
            .padding(horizontal = 16.dp)
            .padding(bottom = 32.dp),
        verticalArrangement = Arrangement.spacedBy(12.dp),
    ) {
        Column(
            Modifier.fillMaxWidth().padding(bottom = 4.dp),
            horizontalAlignment = Alignment.CenterHorizontally,
            verticalArrangement = Arrangement.spacedBy(4.dp),
        ) {
            Text(
                if (chapterTitle.isEmpty()) bookTitle else "$bookTitle · $chapterTitle",
                fontSize = 11.5.sp,
                color = YY.c.t3,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis,
            )
            Text(
                sheetTitle,
                fontFamily = YY.serif,
                fontSize = 24.sp,
                fontWeight = FontWeight.Bold,
                letterSpacing = 4.sp,
                color = YY.c.t1,
            )
            Box(Modifier.padding(top = 4.dp).width(28.dp).height(1.dp).background(YY.c.t3.copy(alpha = 0.45f)))
        }

        YYSegments(
            items = listOf(
                CastMode.OFF to t("单声"),
                CastMode.DUAL_VOICE to t("旁白对白"),
                CastMode.TROUPE to t("全角色"),
            ),
            selection = config.mode,
            onSelect = onModeSelect,
            small = true,
            modifier = Modifier.fillMaxWidth(),
        )

        if (config.mode == CastMode.TROUPE) {
            CastStreamingBanner(
                bookId = bookId,
                activeCount = activeChars.size,
                onRetry = onRetryAttribution,
            )
        }

        when (config.mode) {
            CastMode.OFF -> {
                Text(
                    t("单声模式，全书使用同一朗读声音。"),
                    fontSize = 12.sp,
                    color = YY.c.t3,
                    textAlign = TextAlign.Center,
                    modifier = Modifier.fillMaxWidth().padding(top = 6.dp),
                )
                CastCharacterRow(
                    charId = "nar",
                    character = null,
                    voice = voiceByCharId["nar"],
                    previewing = previewingKey == "cast:nar",
                    onOpen = { onOpenChar("nar") },
                    onPreview = { onPreviewChar("nar", voiceByCharId["nar"]) },
                )
            }
            CastMode.DUAL_VOICE -> {
                Text(
                    t("旁白一个声音，所有角色台词共用一个声音。"),
                    fontSize = 12.sp,
                    color = YY.c.t3,
                    textAlign = TextAlign.Center,
                    modifier = Modifier.fillMaxWidth().padding(top = 6.dp),
                )
                CastCharacterRow(
                    charId = "nar",
                    character = null,
                    voice = voiceByCharId["nar"],
                    previewing = previewingKey == "cast:nar",
                    onOpen = { onOpenChar("nar") },
                    onPreview = { onPreviewChar("nar", voiceByCharId["nar"]) },
                )
                CastCharacterRow(
                    charId = "__dual__",
                    character = null,
                    voice = voiceByCharId["__dual__"],
                    previewing = previewingKey == "cast:__dual__",
                    onOpen = { onOpenChar("__dual__") },
                    onPreview = { onPreviewChar("__dual__", voiceByCharId["__dual__"]) },
                )
            }
            CastMode.TROUPE -> {
                Row(Modifier.fillMaxWidth().padding(top = 4.dp), verticalAlignment = Alignment.CenterVertically) {
                    Text(t("本章出场"), fontSize = 12.sp, fontWeight = FontWeight.SemiBold, color = YY.c.t2)
                    Spacer(Modifier.weight(1f))
                    Text(t("%lld 位 · 点右侧图标试听", (activeChars.size + 1).toLong()), fontSize = 11.sp, color = YY.c.t3)
                }
                Column {
                    CastCharacterRow(
                        charId = "nar",
                        character = null,
                        voice = voiceByCharId["nar"],
                        previewing = previewingKey == "cast:nar",
                        onOpen = { onOpenChar("nar") },
                        onPreview = { onPreviewChar("nar", voiceByCharId["nar"]) },
                    )
                    activeChars.forEach { ch ->
                        HorizontalDivider(color = YY.c.line, thickness = 0.5.dp, modifier = Modifier.padding(start = 52.dp))
                        CastCharacterRow(
                            charId = ch.id,
                            character = ch,
                            voice = voiceByCharId[ch.id],
                            previewing = previewingKey == "cast:${ch.id}",
                            onOpen = { onOpenChar(ch.id) },
                            onPreview = { onPreviewChar(ch.id, voiceByCharId[ch.id]) },
                        )
                    }
                }
                if (otherChars.isNotEmpty()) {
                    Row(Modifier.fillMaxWidth().padding(top = 6.dp), verticalAlignment = Alignment.CenterVertically) {
                        Text(t("全书其他角色"), fontSize = 12.sp, fontWeight = FontWeight.SemiBold, color = YY.c.t2)
                        Spacer(Modifier.weight(1f))
                        Text(t("本章未发言"), fontSize = 11.sp, color = YY.c.t3)
                    }
                    Column {
                        otherChars.forEachIndexed { idx, ch ->
                            if (idx > 0) {
                                HorizontalDivider(color = YY.c.line, thickness = 0.5.dp, modifier = Modifier.padding(start = 52.dp))
                            }
                            CastCharacterRow(
                                charId = ch.id,
                                character = ch,
                                voice = voiceByCharId[ch.id],
                                previewing = previewingKey == "cast:${ch.id}",
                                onOpen = { onOpenChar(ch.id) },
                                onPreview = { onPreviewChar(ch.id, voiceByCharId[ch.id]) },
                            )
                        }
                    }
                }
                Text(
                    t("声剧与分角色朗读共用这份演员表。生僻字读音可在「书的信息 · 替换规则」里设置。"),
                    fontSize = 11.5.sp,
                    color = YY.c.t3,
                    textAlign = TextAlign.Center,
                    modifier = Modifier.fillMaxWidth().padding(top = 8.dp),
                )
            }
        }
    }
}

@Composable
private fun CastStreamingBanner(
    bookId: String,
    activeCount: Int,
    onRetry: () -> Unit,
) {
    val castState = CastScriptWorker.states[bookId] ?: CastScriptWorker.State.Idle
    when {
        CastScriptWorker.llmConfig == null -> {
            Row(
                Modifier
                    .fillMaxWidth()
                    .clip(RoundedCornerShape(11.dp))
                    .background(YY.c.warn.copy(alpha = 0.10f))
                    .padding(10.dp),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(8.dp),
            ) {
                Icon(Icons.warning, null, tint = YY.c.warn, modifier = Modifier.size(14.dp))
                Text(
                    t("尚未配置书伴服务，暂无法自动识别全角色，可先使用旁白对白模式。"),
                    fontSize = 11.5.sp,
                    color = YY.c.t1,
                )
            }
        }
        castState is CastScriptWorker.State.Running -> {
            Row(
                Modifier
                    .fillMaxWidth()
                    .clip(RoundedCornerShape(11.dp))
                    .background(YY.c.inset)
                    .padding(10.dp),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(10.dp),
            ) {
                CircularProgressIndicator(Modifier.size(14.dp), strokeWidth = 1.8.dp, color = YY.c.t2)
                Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(1.5.dp)) {
                    Text(t("正在流式识别本章角色…"), fontSize = 11.5.sp, fontWeight = FontWeight.Medium, color = YY.c.t1)
                    Text(
                        if (castState.totalQuotes > 0) {
                            t("已发现 %lld 位角色 · 匹配 %lld / %lld 句", activeCount.toLong(), castState.appliedQuotes.toLong(), castState.totalQuotes.toLong())
                        } else {
                            t("正在分析本章对白，角色将逐一出现")
                        },
                        fontSize = 10.5.sp,
                        color = YY.c.t3,
                        style = YY.tnum,
                    )
                }
            }
        }
        castState is CastScriptWorker.State.Stopped -> {
            Row(
                Modifier
                    .fillMaxWidth()
                    .clip(RoundedCornerShape(11.dp))
                    .background(YY.c.danger.copy(alpha = 0.09f))
                    .padding(10.dp),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(8.dp),
            ) {
                Icon(Icons.error, null, tint = YY.c.danger, modifier = Modifier.size(14.dp))
                Text(castState.message, fontSize = 11.5.sp, color = YY.c.t1, maxLines = 2, modifier = Modifier.weight(1f))
                Text(
                    t("重试"),
                    fontSize = 11.5.sp,
                    fontWeight = FontWeight.SemiBold,
                    color = YY.c.danger,
                    modifier = Modifier.clickable(onClick = onRetry).padding(horizontal = 6.dp, vertical = 3.dp),
                )
            }
        }
    }
}

@Composable
private fun CastCharacterRow(
    charId: String,
    character: CastCharacter?,
    voice: BookVoice?,
    previewing: Boolean,
    onOpen: () -> Unit,
    onPreview: () -> Unit,
) {
    val isNar = charId == "nar"
    val isDual = charId == "__dual__"
    val name = when {
        isNar -> t("旁白")
        isDual -> t("全部对白")
        else -> character?.name ?: charId
    }
    val glyph = when {
        isNar -> t("旁")
        isDual -> t("白")
        else -> character?.avatar ?: "?"
    }
    val hex = character?.color ?: "#797B82"

    Row(
        Modifier
            .fillMaxWidth()
            .padding(horizontal = 4.dp, vertical = 3.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(8.dp),
    ) {
        Row(
            Modifier
                .weight(1f)
                .clip(RoundedCornerShape(10.dp))
                .clickable(onClick = onOpen)
                .padding(vertical = 6.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(10.dp),
        ) {
            if (isNar || isDual) {
                CastGhostAvatar(glyph, 36, active = previewing)
            } else {
                CastAvatarCircle(glyph, hex, 36, active = previewing)
            }
            Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
                Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(5.dp)) {
                    Text(
                        name,
                        fontFamily = YY.serif,
                        fontSize = 15.sp,
                        fontWeight = FontWeight.SemiBold,
                        color = YY.c.t1,
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis,
                        modifier = Modifier.weight(1f, fill = false),
                    )
                    if (character != null && character.linesHere > 0u) {
                        Text(t("%lld 句", character.linesHere.toLong()), fontSize = 11.sp, color = YY.c.t3, style = YY.tnum)
                    }
                }
                character?.voicePersona?.takeIf { it.isNotEmpty() }?.let { persona ->
                    Text(persona, fontSize = 11.5.sp, color = YY.c.t2, maxLines = 1, overflow = TextOverflow.Ellipsis)
                }
            }
            Column(horizontalAlignment = Alignment.End, verticalArrangement = Arrangement.spacedBy(1.dp)) {
                Text(
                    voice?.let(Voices::title) ?: t("默认声音"),
                    fontSize = 11.5.sp,
                    fontWeight = FontWeight.Medium,
                    color = YY.c.t1,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                )
                Text(CastVoiceHelper.capabilityBadge(voice), fontSize = 10.5.sp, color = YY.c.t3)
            }
        }
        Box(
            Modifier
                .size(30.dp)
                .clip(CircleShape)
                .background(if (previewing) YY.c.t1.copy(alpha = 0.08f) else YY.c.inset)
                .pressable(scale = 0.92f, label = t("试听 %@", name), onClick = onPreview),
            contentAlignment = Alignment.Center,
        ) {
            if (previewing) {
                SpeakingBars(paused = false, size = 12.dp)
            } else {
                Icon(Icons.play, null, tint = YY.c.t2, modifier = Modifier.size(11.dp))
            }
        }
    }
}

@Composable
private fun CastDetailBody(
    core: YuyueCore,
    bookId: String,
    section: UInt,
    charId: String,
    config: CastConfig,
    characters: List<CastCharacter>,
    availableVoices: List<BookVoice>,
    currentVoice: BookVoice?,
    sampleIndex: Int,
    previewingKey: String?,
    onNextSample: () -> Unit,
    onPreview: (key: String, voice: BookVoice?, text: String, dir: String, mood: CastMood) -> Unit,
    onPickVoice: (String) -> Unit,
    onSavePersona: (String) -> Unit,
    onOpenClone: () -> Unit,
    onOpenMerge: () -> Unit,
    onRemoveCharacter: () -> Unit,
) {
    val isNar = charId == "nar"
    val isDual = charId == "__dual__"
    val ch = characters.firstOrNull { it.id == charId }
    val name = when {
        isNar -> t("旁白")
        isDual -> t("全部对白")
        else -> ch?.name ?: charId
    }
    var samples by remember(bookId, section, charId) {
        mutableStateOf(listOf(CastSampleQuote(t("你好，这一段由我来读。"), "", CastMood.NEUTRAL)))
    }
    LaunchedEffect(bookId, section, charId) {
        samples = withContext(Dispatchers.IO) {
            CastVoiceHelper.sampleQuotes(core, bookId, section, if (isDual) "nar" else charId)
        }
    }
    val curSample = samples[sampleIndex % samples.size.coerceAtLeast(1)]
    val actingVoices = remember(availableVoices) { availableVoices.filter { CastVoiceHelper.capability(it) != CastActingCapability.Plain } }
    val plainVoices = remember(availableVoices) { availableVoices.filter { CastVoiceHelper.capability(it) == CastActingCapability.Plain } }

    Column(
        Modifier
            .fillMaxSize()
            .verticalScroll(rememberScrollState())
            .padding(horizontal = 18.dp)
            .padding(bottom = 32.dp),
        verticalArrangement = Arrangement.spacedBy(14.dp),
    ) {
        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(14.dp)) {
            if (isNar || isDual) {
                CastGhostAvatar(if (isNar) t("旁") else t("白"), 48)
            } else {
                CastAvatarCircle(ch?.avatar ?: "?", ch?.color ?: "#797B82", 48)
            }
            Column(verticalArrangement = Arrangement.spacedBy(3.dp)) {
                Text(name, fontFamily = YY.serif, fontSize = 20.sp, fontWeight = FontWeight.Bold, color = YY.c.t1)
                Text(
                    when {
                        isNar -> t("朗读所有叙述文字")
                        isDual -> t("统一朗读全部角色台词")
                        (ch?.linesHere ?: 0u) > 0u -> t("本章 %lld 句台词", (ch?.linesHere ?: 0u).toLong())
                        else -> t("本章暂未发言 · 预设声线")
                    },
                    fontSize = 12.sp,
                    color = YY.c.t3,
                )
            }
        }

        CastSampleCard(
            sample = curSample,
            canCycle = samples.size > 1,
            voiceTitle = currentVoice?.let(Voices::title).orEmpty(),
            playing = previewingKey == "sample",
            onNextSample = onNextSample,
            onTogglePlay = { onPreview("sample", currentVoice, curSample.text, curSample.direction, curSample.mood) },
        )

        if (actingVoices.isNotEmpty()) {
            CastVoiceSection(
                title = t("声音"),
                subtitle = t("点左侧按钮可直接试听候选音色"),
                voices = actingVoices,
                currentId = currentVoice?.id,
                charId = charId,
                config = config,
                characters = characters,
                previewingKey = previewingKey,
                onPreview = { v -> onPreview("v:${v.id}", v, curSample.text, "", CastMood.NEUTRAL) },
                onSelect = { onPickVoice(it.id) },
            )
        }
        if (plainVoices.isNotEmpty()) {
            CastVoiceSection(
                title = t("基础声音"),
                subtitle = t("平调朗读"),
                voices = plainVoices,
                currentId = currentVoice?.id,
                charId = charId,
                config = config,
                characters = characters,
                previewingKey = previewingKey,
                onPreview = { v -> onPreview("v:${v.id}", v, curSample.text, "", CastMood.NEUTRAL) },
                onSelect = { onPickVoice(it.id) },
            )
        }

        if (!isDual) {
            CastMoreSettingsSection(
                isNar = isNar,
                charName = name,
                initialPersona = ch?.voicePersona.orEmpty(),
                canMerge = characters.size > 1,
                onSavePersona = onSavePersona,
                onOpenClone = onOpenClone,
                onOpenMerge = onOpenMerge,
                onRemoveCharacter = onRemoveCharacter,
            )
        }
    }
}

@Composable
private fun CastSampleCard(
    sample: CastSampleQuote,
    canCycle: Boolean,
    voiceTitle: String,
    playing: Boolean,
    onNextSample: () -> Unit,
    onTogglePlay: () -> Unit,
) {
    Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
        Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
            Text(t("试听当前搭配"), fontSize = 12.sp, fontWeight = FontWeight.SemiBold, color = YY.c.t2)
            Spacer(Modifier.weight(1f))
            if (canCycle) {
                Text(
                    t("换一句"),
                    fontSize = 12.sp,
                    fontWeight = FontWeight.Medium,
                    color = YY.c.t2,
                    modifier = Modifier.clickable(onClick = onNextSample).padding(horizontal = 4.dp, vertical = 2.dp),
                )
            }
        }
        Row(
            Modifier
                .fillMaxWidth()
                .clip(RoundedCornerShape(14.dp))
                .background(YY.c.inset)
                .padding(12.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(12.dp),
        ) {
            Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(3.dp)) {
                Text(sample.text, fontFamily = YY.serif, fontSize = 14.sp, color = YY.c.t1, maxLines = 3, overflow = TextOverflow.Ellipsis)
                Text(sample.direction.ifEmpty { voiceTitle }, fontSize = 11.5.sp, color = YY.c.t3, maxLines = 1, overflow = TextOverflow.Ellipsis)
            }
            Row(
                Modifier
                    .height(30.dp)
                    .clip(CircleShape)
                    .background(YY.c.card)
                    .border(0.5.dp, YY.c.line, CircleShape)
                    .pressable(scale = 0.95f, label = if (playing) t("停止") else t("试听"), onClick = onTogglePlay)
                    .padding(horizontal = 12.dp),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(4.dp),
            ) {
                if (playing) SpeakingBars(paused = false, size = 11.dp)
                else Icon(Icons.play, null, tint = YY.c.t1, modifier = Modifier.size(10.dp))
                Text(if (playing) t("停止") else t("试听"), fontSize = 12.sp, fontWeight = FontWeight.Medium, color = YY.c.t1)
            }
        }
    }
}

@Composable
private fun CastVoiceSection(
    title: String,
    subtitle: String,
    voices: List<BookVoice>,
    currentId: String?,
    charId: String,
    config: CastConfig,
    characters: List<CastCharacter>,
    previewingKey: String?,
    onPreview: (BookVoice) -> Unit,
    onSelect: (BookVoice) -> Unit,
) {
    Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
        Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
            Text(title, fontSize = 12.sp, fontWeight = FontWeight.SemiBold, color = YY.c.t2)
            Spacer(Modifier.weight(1f))
            Text(subtitle, fontSize = 11.sp, color = YY.c.t3)
        }
        Column(Modifier.fillMaxWidth().clip(RoundedCornerShape(13.dp)).background(YY.c.inset)) {
            voices.take(16).forEachIndexed { idx, v ->
                if (idx > 0) {
                    HorizontalDivider(color = YY.c.line, thickness = 0.5.dp, modifier = Modifier.padding(start = 46.dp))
                }
                val sel = v.id == currentId
                val playing = previewingKey == "v:${v.id}"
                val occupied = when {
                    charId != "nar" && config.narratorVoice == v.id -> t("旁白在用")
                    else -> characters.firstOrNull { it.id != charId && it.voiceOverride == v.id }?.let { t("%@在用", it.name) }
                }
                Row(
                    Modifier.fillMaxWidth().padding(horizontal = 10.dp),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                ) {
                    Box(
                        Modifier
                            .size(28.dp)
                            .clip(CircleShape)
                            .background(if (playing) YY.c.t1.copy(alpha = 0.08f) else YY.c.card)
                            .pressable(scale = 0.92f, label = t("试听")) { onPreview(v) },
                        contentAlignment = Alignment.Center,
                    ) {
                        if (playing) SpeakingBars(paused = false, size = 11.dp)
                        else Icon(Icons.play, null, tint = YY.c.t2, modifier = Modifier.size(10.dp))
                    }
                    Row(
                        Modifier
                            .weight(1f)
                            .clickable { onSelect(v) }
                            .padding(vertical = 9.dp),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(8.dp),
                    ) {
                        Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
                            Text(
                                Voices.title(v),
                                fontSize = 13.sp,
                                fontWeight = if (sel) FontWeight.SemiBold else FontWeight.Normal,
                                color = YY.c.t1,
                                maxLines = 1,
                                overflow = TextOverflow.Ellipsis,
                            )
                            Text(CastVoiceHelper.subtitle(v), fontSize = 11.sp, color = YY.c.t3, maxLines = 1, overflow = TextOverflow.Ellipsis)
                        }
                        if (occupied != null) {
                            Text(
                                occupied,
                                fontSize = 10.5.sp,
                                fontWeight = FontWeight.Medium,
                                color = YY.c.t2,
                                modifier = Modifier
                                    .clip(RoundedCornerShape(6.dp))
                                    .background(YY.c.card)
                                    .border(0.5.dp, YY.c.line, RoundedCornerShape(6.dp))
                                    .padding(horizontal = 7.dp, vertical = 2.dp),
                            )
                        }
                        if (sel) {
                            Icon(Icons.check, null, tint = YY.c.t1, modifier = Modifier.size(15.dp))
                        }
                    }
                }
            }
        }
    }
}

@Composable
private fun CastMoreSettingsSection(
    isNar: Boolean,
    charName: String,
    initialPersona: String,
    canMerge: Boolean,
    onSavePersona: (String) -> Unit,
    onOpenClone: () -> Unit,
    onOpenMerge: () -> Unit,
    onRemoveCharacter: () -> Unit,
) {
    var open by remember { mutableStateOf(false) }
    var personaDraft by remember(initialPersona) { mutableStateOf(initialPersona) }

    Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
        Row(
            Modifier
                .fillMaxWidth()
                .clickable { open = !open }
                .padding(vertical = 8.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            Text(
                if (isNar) t("更多设置（克隆参考音频）") else t("更多设置（声线描述、克隆音色与角色整理）"),
                fontSize = 12.sp,
                fontWeight = FontWeight.Medium,
                color = YY.c.t2,
                modifier = Modifier.weight(1f),
            )
            Icon(if (open) Icons.chevronUp else Icons.chevronDown, null, tint = YY.c.t3, modifier = Modifier.size(13.dp))
        }
        if (open) {
            if (!isNar) {
                Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
                    Text(t("声线描述"), fontSize = 12.sp, fontWeight = FontWeight.SemiBold, color = YY.c.t2)
                    Row(
                        Modifier
                            .fillMaxWidth()
                            .clip(RoundedCornerShape(11.dp))
                            .background(YY.c.inset)
                            .padding(10.dp),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(8.dp),
                    ) {
                        BasicTextField(
                            value = personaDraft,
                            onValueChange = { personaDraft = it },
                            singleLine = true,
                            cursorBrush = SolidColor(YY.c.t1),
                            textStyle = YY.font(11.5f).copy(color = YY.c.t1),
                            decorationBox = { inner ->
                                if (personaDraft.isEmpty()) Text(t("描述年龄感、音域与语速特征"), fontSize = 12.5.sp, color = YY.c.t3)
                                inner()
                            },
                            modifier = Modifier.weight(1f),
                        )
                        Box(
                            Modifier
                                .height(26.dp)
                                .clip(CircleShape)
                                .background(YY.c.card)
                                .clickable { onSavePersona(personaDraft) }
                                .padding(horizontal = 10.dp),
                            contentAlignment = Alignment.Center,
                        ) {
                            Text(t("保存"), fontSize = 11.5.sp, fontWeight = FontWeight.Medium, color = YY.c.t1)
                        }
                    }
                }
            }

            Row(
                Modifier
                    .fillMaxWidth()
                    .clip(RoundedCornerShape(12.dp))
                    .background(YY.c.inset)
                    .clickable(onClick = onOpenClone)
                    .padding(12.dp),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(10.dp),
            ) {
                Icon(Icons.waveform, null, tint = YY.c.t2, modifier = Modifier.size(16.dp))
                Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
                    Text(t("上传短音频克隆这个角色的声音"), fontSize = 13.sp, fontWeight = FontWeight.Medium, color = YY.c.t1)
                    Text(t("支持 6–10 秒干净人声，自动识别文字"), fontSize = 11.5.sp, color = YY.c.t3)
                }
                Icon(Icons.chevronRight, null, tint = YY.c.t3, modifier = Modifier.size(13.dp))
            }

            if (!isNar) {
                Column(Modifier.fillMaxWidth().clip(RoundedCornerShape(12.dp)).background(YY.c.inset)) {
                    if (canMerge) {
                        Row(
                            Modifier
                                .fillMaxWidth()
                                .clickable(onClick = onOpenMerge)
                                .padding(12.dp),
                            verticalAlignment = Alignment.CenterVertically,
                        ) {
                            Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
                                Text(t("并入其他角色"), fontSize = 13.sp, color = YY.c.t1)
                                Text(t("把「%@」的台词合并过去", charName), fontSize = 11.5.sp, color = YY.c.t3)
                            }
                            Icon(Icons.chevronRight, null, tint = YY.c.t3, modifier = Modifier.size(13.dp))
                        }
                        HorizontalDivider(color = YY.c.line, thickness = 0.5.dp, modifier = Modifier.padding(horizontal = 12.dp))
                    }
                    Column(
                        Modifier
                            .fillMaxWidth()
                            .clickable(onClick = onRemoveCharacter)
                            .padding(12.dp),
                        verticalArrangement = Arrangement.spacedBy(2.dp),
                    ) {
                        Text(t("移出演员表"), fontSize = 13.sp, color = YY.c.danger)
                        Text(t("不再单独配音，台词改由旁白朗读"), fontSize = 11.5.sp, color = YY.c.t3)
                    }
                }
            }
        }
    }
}

@Composable
private fun CastMergeDialog(
    candidates: List<CastCharacter>,
    onDismiss: () -> Unit,
    onMerge: (CastCharacter) -> Unit,
) {
    Dialog(onDismissRequest = onDismiss) {
        Column(
            Modifier
                .fillMaxWidth()
                .clip(RoundedCornerShape(18.dp))
                .background(YY.c.card)
                .padding(16.dp),
            verticalArrangement = Arrangement.spacedBy(10.dp),
        ) {
            Row(verticalAlignment = Alignment.CenterVertically) {
                Text(t("并入其他角色"), fontSize = 15.sp, fontWeight = FontWeight.Bold, color = YY.c.t1)
                Spacer(Modifier.weight(1f))
                Text(t("取消"), fontSize = 13.sp, color = YY.c.t3, modifier = Modifier.clickable(onClick = onDismiss))
            }
            Column(Modifier.heightIn(max = 280.dp).verticalScroll(rememberScrollState())) {
                candidates.forEach { target ->
                    Row(
                        Modifier
                            .fillMaxWidth()
                            .clickable { onMerge(target) }
                            .padding(vertical = 9.dp, horizontal = 4.dp),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(10.dp),
                    ) {
                        CastAvatarCircle(target.avatar, target.color, 26)
                        Text(target.name, fontSize = 13.5.sp, color = YY.c.t1, modifier = Modifier.weight(1f))
                        Text(t("%lld 句", target.linesSoFar.toLong()), fontSize = 11.5.sp, color = YY.c.t3, style = YY.tnum)
                    }
                }
            }
        }
    }
}
