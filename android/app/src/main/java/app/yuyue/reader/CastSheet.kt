package app.yuyue.reader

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
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Switch
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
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
import androidx.compose.ui.draw.shadow
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.compose.ui.window.Dialog
import app.yuyue.design.ButtonKind
import app.yuyue.design.ButtonSize
import app.yuyue.design.Icons
import app.yuyue.design.YY
import app.yuyue.design.YYButton
import app.yuyue.design.YYSegments
import app.yuyue.speech.BookVoice
import app.yuyue.speech.CastScriptWorker
import app.yuyue.speech.ClonedVoices
import app.yuyue.speech.SystemVoice
import app.yuyue.speech.Voices
import app.yuyue.t
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import uniffi.yuyue_core.BubbleLine
import uniffi.yuyue_core.CastCharacter
import uniffi.yuyue_core.CastConfig
import uniffi.yuyue_core.CastEditOp
import uniffi.yuyue_core.CastLinePick
import uniffi.yuyue_core.CastMode
import uniffi.yuyue_core.CastSectionStatus
import uniffi.yuyue_core.CharacterGender
import uniffi.yuyue_core.YuyueCore

private fun castHexColor(s: String): Color =
    runCatching { Color(android.graphics.Color.parseColor(s)) }.getOrDefault(Color.Gray)

// ── In-Place Single-Line Speaker Pick (Tap Bubble Avatar / Name) ──────────────────

data class SpeakerPick(
    val section: UInt,
    val line: BubbleLine,
    val x: Double,
    val y: Double,
    val characters: List<CastCharacter> = emptyList(),
)

@Composable
fun SpeakerCard(
    pick: SpeakerPick,
    modifier: Modifier = Modifier,
    choose: (CastLinePick) -> Unit,
    others: () -> Unit,
) {
    Column(
        modifier
            .widthIn(min = 210.dp, max = 240.dp)
            .shadow(14.dp, RoundedCornerShape(14.dp))
            .clip(RoundedCornerShape(14.dp))
            .background(YY.c.card)
            .border(0.5.dp, YY.c.line, RoundedCornerShape(14.dp))
            .padding(vertical = 8.dp),
    ) {
        Row(
            Modifier.fillMaxWidth().padding(horizontal = 14.dp, vertical = 4.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            Text(t("这句是谁说的"), fontSize = 13.sp, fontWeight = FontWeight.Bold, color = YY.c.t1)
            Spacer(Modifier.weight(1f))
            pick.line.who?.let { Text(it, fontSize = 11.sp, color = YY.c.t3) }
        }
        HorizontalDivider(color = YY.c.line, modifier = Modifier.padding(horizontal = 12.dp, vertical = 4.dp))
        pick.characters.take(6).forEach { ch ->
            Row(
                Modifier
                    .fillMaxWidth()
                    .clickable { choose(CastLinePick.Character(ch.id)) }
                    .padding(horizontal = 14.dp, vertical = 8.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                CastAvatarCircle(ch.avatar, ch.color, 22)
                Spacer(Modifier.width(8.dp))
                Text(ch.name, fontSize = 13.sp, color = YY.c.t1, modifier = Modifier.weight(1f), maxLines = 1, overflow = TextOverflow.Ellipsis)
                if (pick.line.roleId == ch.id) {
                    Icon(Icons.check, null, tint = YY.c.t1, modifier = Modifier.size(14.dp))
                }
            }
        }
        HorizontalDivider(color = YY.c.line, modifier = Modifier.padding(horizontal = 12.dp, vertical = 4.dp))
        Row(
            Modifier.fillMaxWidth().clickable { choose(CastLinePick.Group) }.padding(horizontal = 14.dp, vertical = 7.dp),
        ) { Text(t("众人"), fontSize = 12.5.sp, color = YY.c.t1) }
        Row(
            Modifier.fillMaxWidth().clickable { choose(CastLinePick.NotSpeech) }.padding(horizontal = 14.dp, vertical = 7.dp),
        ) { Text(t("不是台词（改回旁白）"), fontSize = 12.5.sp, color = YY.c.t1) }
        Row(
            Modifier.fillMaxWidth().clickable(onClick = others).padding(horizontal = 14.dp, vertical = 7.dp),
        ) { Text(t("其他角色或新建…"), fontSize = 12.5.sp, color = YY.c.t2) }
    }
}

@Composable
fun NewOrPickCharacterDialog(
    core: YuyueCore,
    bookId: String,
    section: UInt,
    onDismiss: () -> Unit,
    onPick: (CastLinePick) -> Unit,
) {
    var query by remember { mutableStateOf("") }
    var gender by remember { mutableStateOf(CharacterGender.UNKNOWN) }
    var chars by remember { mutableStateOf<List<CastCharacter>>(emptyList()) }

    LaunchedEffect(bookId, section) {
        chars = withContext(Dispatchers.IO) { runCatching { core.castCharacters(bookId, section) }.getOrDefault(emptyList()) }
    }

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
                Text(t("指定说话人"), fontSize = 15.sp, fontWeight = FontWeight.Bold, color = YY.c.t1)
                Spacer(Modifier.weight(1f))
                Text(t("取消"), fontSize = 13.sp, color = YY.c.t3, modifier = Modifier.clickable(onClick = onDismiss))
            }
            OutlinedTextField(
                value = query,
                onValueChange = { query = it },
                placeholder = { Text(t("搜索角色名，或直接输入新名字"), fontSize = 13.sp) },
                singleLine = true,
                modifier = Modifier.fillMaxWidth(),
            )
            val trimmed = query.trim()
            if (trimmed.isNotEmpty()) {
                Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    YYSegments(
                        items = listOf(CharacterGender.UNKNOWN to t("未知"), CharacterGender.M to t("男"), CharacterGender.F to t("女")),
                        selection = gender,
                        onSelect = { gender = it },
                        modifier = Modifier.weight(1f),
                    )
                    YYButton(t("新建"), kind = ButtonKind.Main, size = ButtonSize.Small) {
                        onPick(CastLinePick.NewCharacter(trimmed, gender))
                        onDismiss()
                    }
                }
            }
            val filtered = if (trimmed.isEmpty()) chars else chars.filter {
                it.name.contains(trimmed, ignoreCase = true) || it.aliases.any { a -> a.contains(trimmed, ignoreCase = true) }
            }
            Column(Modifier.heightIn(max = 280.dp).verticalScroll(rememberScrollState())) {
                filtered.forEach { ch ->
                    Row(
                        Modifier
                            .fillMaxWidth()
                            .clickable {
                                onPick(CastLinePick.Character(ch.id))
                                onDismiss()
                            }
                            .padding(vertical = 8.dp, horizontal = 4.dp),
                        verticalAlignment = Alignment.CenterVertically,
                    ) {
                        CastAvatarCircle(ch.avatar, ch.color, 26)
                        Spacer(Modifier.width(10.dp))
                        Text(ch.name, fontSize = 13.5.sp, color = YY.c.t1, modifier = Modifier.weight(1f))
                        Text(t("%lld 句", ch.linesSoFar.toLong()), fontSize = 11.5.sp, color = YY.c.t3)
                    }
                }
            }
        }
    }
}

// ── Minimal Cast Sheet (Touchpoint 2) ────────────────────────────────────────────

private sealed interface VoiceTarget {
    data object Narrator : VoiceTarget
    data object Dialogue : VoiceTarget
    data class Character(val ch: CastCharacter) : VoiceTarget
}

@Composable
fun CastSheet(model: ReaderModel, dismiss: () -> Unit) {
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    val core = model.core
    val bookId = model.bookID
    val section = (model.player?.spot?.section ?: model.section).coerceAtLeast(0)
    val language = model.detail?.summary?.language ?: "zh"
    val dataDir = model.library.dataDir

    var tick by remember { mutableIntStateOf(0) }
    var config by remember {
        mutableStateOf(CastConfig(false, CastMode.OFF, "cloud_director", null, null, false))
    }
    var status by remember { mutableStateOf<CastSectionStatus?>(null) }
    var characters by remember { mutableStateOf<List<CastCharacter>>(emptyList()) }
    var voiceNames by remember { mutableStateOf<Map<String, String>>(emptyMap()) }
    var pickingTarget by remember { mutableStateOf<VoiceTarget?>(null) }
    var mergingSource by remember { mutableStateOf<CastCharacter?>(null) }
    var notice by remember { mutableStateOf<String?>(null) }

    fun notifyChanged() {
        tick++
        model.castChanged()
        model.player?.rolesChanged()
        CastScriptWorker.updated.tryEmit(bookId)
    }

    fun saveConfig(next: CastConfig) {
        config = next
        scope.launch {
            withContext(Dispatchers.IO) { runCatching { core.castSetConfig(bookId, next) } }
            notifyChanged()
        }
    }

    val importLauncher = rememberLauncherForActivityResult(ActivityResultContracts.OpenDocument()) { uri ->
        if (uri == null) return@rememberLauncherForActivityResult
        scope.launch {
            val count = withContext(Dispatchers.IO) {
                runCatching {
                    val json = context.contentResolver.openInputStream(uri)?.bufferedReader()?.use { it.readText() } ?: return@runCatching -1
                    core.castImportScript(bookId, json).toInt()
                }.getOrDefault(-1)
            }
            notice = if (count >= 0) t("已导入角色剧本，匹配 %lld 句对话", count.toLong()) else t("这个文件不是有效的角色剧本，请检查后再试")
            if (count >= 0) notifyChanged()
        }
    }

    val exportLauncher = rememberLauncherForActivityResult(ActivityResultContracts.CreateDocument("application/json")) { uri ->
        if (uri == null) return@rememberLauncherForActivityResult
        scope.launch {
            val ok = withContext(Dispatchers.IO) {
                runCatching {
                    val json = core.castExportScript(bookId)
                    context.contentResolver.openOutputStream(uri)?.bufferedWriter()?.use { it.write(json) }
                    true
                }.getOrDefault(false)
            }
            notice = if (ok) t("已导出角色剧本（不含书本正文）") else t("导出剧本失败")
        }
    }

    LaunchedEffect(Unit) {
        CastScriptWorker.updated.collect { if (it == bookId) tick++ }
    }

    LaunchedEffect(bookId, section, tick) {
        withContext(Dispatchers.IO) {
            runCatching { core.castConfig(bookId) }.getOrNull()?.let { config = it }
            status = runCatching { core.castSectionStatus(bookId, section.toUInt()) }.getOrNull()
            characters = runCatching { core.castCharacters(bookId, section.toUInt()) }.getOrDefault(emptyList())
        }
        val allVoices = Voices.all(language, bookId) + ClonedVoices.all()
        voiceNames = allVoices.associate { it.id to it.name }
    }

    fun labelFor(id: String?, fallback: String): String {
        if (id.isNullOrBlank()) return fallback
        return voiceNames[id] ?: id
    }

    Dialog(onDismissRequest = dismiss) {
        Column(
            Modifier
                .fillMaxWidth()
                .heightIn(max = 640.dp)
                .clip(RoundedCornerShape(20.dp))
                .background(YY.c.bg)
                .padding(16.dp),
            verticalArrangement = Arrangement.spacedBy(12.dp),
        ) {
            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                Text(t("分角色朗读"), fontSize = 16.sp, fontWeight = FontWeight.Bold, color = YY.c.t1)
                Spacer(Modifier.weight(1f))
                if (model.player != null) {
                    val playing = model.isPlaying
                    YYButton(if (playing) t("暂停") else t("朗读"), kind = ButtonKind.Plain, size = ButtonSize.Small) {
                        model.togglePlay()
                    }
                }
                Text(t("完成"), fontSize = 14.sp, fontWeight = FontWeight.SemiBold, color = YY.c.t1, modifier = Modifier.clickable(onClick = dismiss))
            }

            val activeGear = if (config.enabled) config.mode else CastMode.OFF
            val castIsOn = activeGear != CastMode.OFF
            val hasLLM = CastScriptWorker.llmConfig != null
            var preferredMode by remember {
                mutableStateOf(if (activeGear == CastMode.TROUPE) CastMode.TROUPE else CastMode.DUAL_VOICE)
            }
            if (activeGear == CastMode.DUAL_VOICE || activeGear == CastMode.TROUPE) {
                preferredMode = activeGear
            }

            fun setGear(mode: CastMode) {
                if (mode != CastMode.OFF) preferredMode = mode
                saveConfig(
                    config.copy(
                        enabled = mode != CastMode.OFF,
                        mode = mode,
                        troupePreset = if (mode == CastMode.TROUPE) "cloud_director" else "edge_free",
                        skipSpeechTags = false,
                    ),
                )
            }

            Column(Modifier.weight(1f, fill = false).verticalScroll(rememberScrollState()), verticalArrangement = Arrangement.spacedBy(12.dp)) {
                // 1. Master Switch + 2-Mode Selector (Dual / Multi-Character)
                Row(
                    Modifier.fillMaxWidth().clip(RoundedCornerShape(14.dp)).background(YY.c.card).padding(horizontal = 12.dp, vertical = 10.dp),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    Column(Modifier.weight(1f)) {
                        Text(t("开启分角色朗读"), fontSize = 13.sp, fontWeight = FontWeight.Medium, color = YY.c.t1)
                        Text(t("为旁白与不同角色分别配音，仍 100% 照原文高亮直读"), fontSize = 10.5.sp, color = YY.c.t3)
                    }
                    Switch(
                        checked = castIsOn,
                        onCheckedChange = { on -> setGear(if (on) preferredMode else CastMode.OFF) },
                    )
                }

                if (castIsOn) {
                    YYSegments(
                        items = listOf(
                            CastMode.DUAL_VOICE to t("双声"),
                            CastMode.TROUPE to t("多角色"),
                        ),
                        selection = if (activeGear == CastMode.TROUPE) CastMode.TROUPE else CastMode.DUAL_VOICE,
                        onSelect = { setGear(it) },
                        modifier = Modifier.fillMaxWidth(),
                    )
                    Text(
                        if (activeGear == CastMode.TROUPE) {
                            t("AI 识别本章人物并逐句配音，仍 100% 照原文高亮直读。")
                        } else {
                            t("旁白与引号里的对白分两个声音，免配置直接听。")
                        },
                        fontSize = 11.5.sp,
                        color = YY.c.t2,
                    )
                }

                // 3. Voices & Bubbles Switch
                if (castIsOn || model.hasDialogue) {
                    Column(
                        Modifier.fillMaxWidth().clip(RoundedCornerShape(14.dp)).background(YY.c.card).padding(12.dp),
                        verticalArrangement = Arrangement.spacedBy(10.dp),
                    ) {
                        if (castIsOn) {
                            VoiceSlotRow(t("旁白声音"), labelFor(config.narratorVoice, t("跟随本书朗读声音"))) {
                                pickingTarget = VoiceTarget.Narrator
                            }
                            if (activeGear == CastMode.DUAL_VOICE || characters.isEmpty()) {
                                VoiceSlotRow(t("对白声音"), labelFor(config.dialogueVoice, t("自动选用合适声音"))) {
                                    pickingTarget = VoiceTarget.Dialogue
                                }
                            }
                        }
                        if (model.hasDialogue) {
                            if (castIsOn) HorizontalDivider(color = YY.c.line)
                            Row(verticalAlignment = Alignment.CenterVertically) {
                                Column(Modifier.weight(1f)) {
                                    Text(t("对话气泡"), fontSize = 13.sp, fontWeight = FontWeight.Medium, color = YY.c.t1)
                                    Text(t("把人物对话显示成聊天气泡，点头像可改说话人"), fontSize = 10.5.sp, color = YY.c.t3)
                                }
                                Switch(checked = model.bubbles, onCheckedChange = { model.bubbles = it })
                            }
                        }
                    }
                }

                // 2. Attribution Status
                val workerState = CastScriptWorker.state(bookId)
                Column(
                    Modifier.fillMaxWidth().clip(RoundedCornerShape(14.dp)).background(YY.c.card).padding(12.dp),
                    verticalArrangement = Arrangement.spacedBy(8.dp),
                ) {
                    Row(verticalAlignment = Alignment.CenterVertically) {
                        Text(t("识别本章人物"), fontSize = 13.5.sp, fontWeight = FontWeight.SemiBold, color = YY.c.t1)
                        Spacer(Modifier.weight(1f))
                        status?.takeIf { it.totalQuotes > 0u }?.let {
                            Text(
                                if (it.attributedQuotes > 0u) {
                                    t("已识别 %lld 句", it.attributedQuotes.toLong())
                                } else {
                                    t("本章 %lld 句对话", it.totalQuotes.toLong())
                                },
                                fontSize = 11.sp,
                                color = YY.c.t3,
                            )
                        }
                    }
                    when (workerState) {
                        is CastScriptWorker.State.Running -> {
                            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                                CircularProgressIndicator(modifier = Modifier.size(16.dp), strokeWidth = 2.dp)
                                Text(t("正在识别人物（第 %lld/%lld 段）…", (workerState.done + 1).toLong(), workerState.total.toLong()), fontSize = 12.sp, color = YY.c.t2, modifier = Modifier.weight(1f))
                                YYButton(t("停止"), kind = ButtonKind.Plain, size = ButtonSize.Small) { CastScriptWorker.cancel(bookId) }
                            }
                        }
                        else -> {
                            if (hasLLM) {
                                YYButton(
                                    if (characters.isEmpty()) t("识别本章人物") else t("重新识别本章人物"),
                                    kind = ButtonKind.Main,
                                    size = ButtonSize.Small,
                                ) {
                                    CastScriptWorker.attributeSection(core, bookId, section)
                                }
                            } else {
                                Text(
                                    if (castIsOn) {
                                        t("配置 AI 后可自动识别每个角色并单独配音，也可以导入剧本")
                                    } else {
                                        t("无需配置 AI，开「双声」就能直接听书；配置 AI 后还能为每个角色单独配音")
                                    },
                                    fontSize = 11.5.sp,
                                    color = YY.c.t3,
                                )
                                if (!castIsOn) {
                                    YYButton(t("开启双声朗读"), kind = ButtonKind.Main, size = ButtonSize.Small) {
                                        saveConfig(config.copy(enabled = true, mode = CastMode.DUAL_VOICE, troupePreset = "edge_free"))
                                    }
                                }
                            }
                        }
                    }
                    if (workerState is CastScriptWorker.State.Stopped) {
                        Text(workerState.message, fontSize = 11.5.sp, color = YY.c.warn)
                    }
                    notice?.let { Text(it, fontSize = 11.5.sp, color = YY.c.ok) }
                }

                // 3. Spoiler-Safe Character List
                Column(
                    Modifier.fillMaxWidth().clip(RoundedCornerShape(14.dp)).background(YY.c.card).padding(12.dp),
                    verticalArrangement = Arrangement.spacedBy(8.dp),
                ) {
                    Text(t("本章人物"), fontSize = 13.5.sp, fontWeight = FontWeight.SemiBold, color = YY.c.t1)
                    if (characters.isEmpty()) {
                        Text(t("识别本章人物或导入角色剧本后，可在这里查看角色并分别换声音。"), fontSize = 12.sp, color = YY.c.t3)
                    } else {
                        characters.forEach { ch ->
                            Row(
                                Modifier.fillMaxWidth().padding(vertical = 4.dp),
                                verticalAlignment = Alignment.CenterVertically,
                                horizontalArrangement = Arrangement.spacedBy(8.dp),
                            ) {
                                CastAvatarCircle(ch.avatar, ch.color, 28)
                                Column(Modifier.weight(1f)) {
                                    Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                                        Text(ch.name, fontSize = 13.sp, fontWeight = FontWeight.SemiBold, color = YY.c.t1, maxLines = 1, overflow = TextOverflow.Ellipsis)
                                        val gLabel = when (ch.gender) {
                                            CharacterGender.M -> t("男")
                                            CharacterGender.F -> t("女")
                                            CharacterGender.UNKNOWN -> t("未定")
                                        }
                                        Text(
                                            gLabel,
                                            fontSize = 10.5.sp,
                                            color = YY.c.t2,
                                            modifier = Modifier
                                                .clip(RoundedCornerShape(8.dp))
                                                .background(YY.c.inset)
                                                .clickable {
                                                    val next = when (ch.gender) {
                                                        CharacterGender.M -> CharacterGender.F
                                                        CharacterGender.F -> CharacterGender.UNKNOWN
                                                        CharacterGender.UNKNOWN -> CharacterGender.M
                                                    }
                                                    scope.launch {
                                                        withContext(Dispatchers.IO) {
                                                            runCatching { core.castEditCharacter(bookId, CastEditOp.SetGender(ch.id, next)) }
                                                        }
                                                        notifyChanged()
                                                    }
                                                }
                                                .padding(horizontal = 6.dp, vertical = 2.dp),
                                        )
                                    }
                                    Text(
                                        labelFor(ch.voiceOverride, t("自动配音 · 本章 %lld 句", ch.linesHere.toLong())),
                                        fontSize = 11.sp,
                                        color = YY.c.t3,
                                        maxLines = 1,
                                        overflow = TextOverflow.Ellipsis,
                                    )
                                    if (ch.voicePersona.isNotEmpty()) {
                                        Text(
                                            ch.voicePersona,
                                            fontSize = 10.5.sp,
                                            color = YY.c.t3,
                                            maxLines = 1,
                                            overflow = TextOverflow.Ellipsis,
                                        )
                                    }
                                }
                                Text(
                                    "▶",
                                    fontSize = 12.sp,
                                    color = YY.c.t2,
                                    modifier = Modifier.clickable {
                                        scope.launch {
                                            val defaultId = config.narratorVoice ?: model.player?.currentVoice(language)?.id.orEmpty()
                                            val slots = CastScriptWorker.voiceSlots(core, dataDir, language, bookId, config.troupePreset)
                                            val seg = withContext(Dispatchers.IO) {
                                                runCatching { core.castSectionPlan(bookId, section.toUInt(), slots, defaultId) }
                                                    .getOrDefault(emptyList())
                                                    .firstOrNull { it.roleId == ch.id }
                                            }
                                            val vid = ch.voiceOverride ?: seg?.voiceId ?: defaultId
                                            val v = Voices.find(vid, bookId) ?: Voices.all(language, bookId).firstOrNull() ?: return@launch
                                            val line = seg?.text ?: previewSampleLine(null, language)
                                            val acting = seg?.let(CastScriptWorker::actingFor)
                                            val speech = withContext(Dispatchers.IO) { runCatching { v.render(line, language, acting) }.getOrNull() }
                                            if (speech != null) SystemVoice.Engine.preview(speech)
                                        }
                                    }.padding(horizontal = 4.dp),
                                )
                                YYButton(t("换声音"), kind = ButtonKind.Soft, size = ButtonSize.Small) {
                                    pickingTarget = VoiceTarget.Character(ch)
                                }
                                if (characters.size > 1) {
                                    Text(
                                        t("合并"),
                                        fontSize = 11.5.sp,
                                        color = YY.c.t3,
                                        modifier = Modifier.clickable { mergingSource = ch }.padding(horizontal = 4.dp),
                                    )
                                }
                            }
                        }
                    }
                }

                // 4. Role Script Import / Export & Reset
                Column(
                    Modifier.fillMaxWidth().clip(RoundedCornerShape(14.dp)).background(YY.c.card).padding(12.dp),
                    verticalArrangement = Arrangement.spacedBy(8.dp),
                ) {
                    Text(t("角色剧本"), fontSize = 13.5.sp, fontWeight = FontWeight.SemiBold, color = YY.c.t1)
                    Row(horizontalArrangement = Arrangement.spacedBy(8.dp), verticalAlignment = Alignment.CenterVertically) {
                        YYButton(t("导入剧本"), kind = ButtonKind.Soft, size = ButtonSize.Small) {
                            importLauncher.launch(arrayOf("application/json", "text/plain", "*/*"))
                        }
                        YYButton(t("导出剧本"), kind = ButtonKind.Soft, size = ButtonSize.Small) {
                            exportLauncher.launch("yuyue-script.yyscript")
                        }
                        Spacer(Modifier.weight(1f))
                        if (characters.isNotEmpty()) {
                            Text(
                                t("重置人物识别"),
                                fontSize = 12.sp,
                                color = YY.c.danger,
                                modifier = Modifier.clickable {
                                    scope.launch {
                                        withContext(Dispatchers.IO) {
                                            runCatching { core.castClearBook(bookId) }
                                        }
                                        notifyChanged()
                                    }
                                },
                            )
                        }
                    }
                }
            }
        }
    }

    pickingTarget?.let { target ->
        UniversalVoiceChooserDialog(
            language = language,
            bookId = bookId,
            selectedId = when (target) {
                VoiceTarget.Narrator -> config.narratorVoice
                VoiceTarget.Dialogue -> config.dialogueVoice
                is VoiceTarget.Character -> target.ch.voiceOverride
            },
            onDismiss = { pickingTarget = null },
            onSelect = { chosen ->
                pickingTarget = null
                when (target) {
                    VoiceTarget.Narrator -> saveConfig(config.copy(narratorVoice = chosen))
                    VoiceTarget.Dialogue -> saveConfig(config.copy(dialogueVoice = chosen))
                    is VoiceTarget.Character -> scope.launch {
                        withContext(Dispatchers.IO) {
                            runCatching { core.castEditCharacter(bookId, CastEditOp.SetVoice(target.ch.id, chosen)) }
                        }
                        notifyChanged()
                    }
                }
            },
        )
    }

    mergingSource?.let { src ->
        Dialog(onDismissRequest = { mergingSource = null }) {
            Column(
                Modifier.fillMaxWidth().clip(RoundedCornerShape(16.dp)).background(YY.c.card).padding(16.dp),
                verticalArrangement = Arrangement.spacedBy(8.dp),
            ) {
                Text(t("将「%@」合并到…", src.name), fontSize = 14.5.sp, fontWeight = FontWeight.Bold, color = YY.c.t1)
                Column(Modifier.heightIn(max = 260.dp).verticalScroll(rememberScrollState())) {
                    characters.filter { it.id != src.id }.forEach { dst ->
                        Row(
                            Modifier
                                .fillMaxWidth()
                                .clickable {
                                    mergingSource = null
                                    scope.launch {
                                        withContext(Dispatchers.IO) {
                                            runCatching { core.castEditCharacter(bookId, CastEditOp.Merge(src.id, dst.id)) }
                                        }
                                        notifyChanged()
                                    }
                                }
                                .padding(vertical = 8.dp),
                            verticalAlignment = Alignment.CenterVertically,
                        ) {
                            CastAvatarCircle(dst.avatar, dst.color, 24)
                            Spacer(Modifier.width(8.dp))
                            Text(dst.name, fontSize = 13.5.sp, color = YY.c.t1, modifier = Modifier.weight(1f))
                            Text(t("%lld 句", dst.linesSoFar.toLong()), fontSize = 11.5.sp, color = YY.c.t3)
                        }
                    }
                }
            }
        }
    }
}

@Composable
private fun VoiceSlotRow(label: String, value: String, onClick: () -> Unit) {
    Row(
        Modifier.fillMaxWidth().clickable(onClick = onClick).padding(vertical = 4.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Text(label, fontSize = 12.5.sp, color = YY.c.t2)
        Spacer(Modifier.weight(1f))
        Text(value, fontSize = 12.5.sp, fontWeight = FontWeight.Medium, color = YY.c.t1, maxLines = 1, overflow = TextOverflow.Ellipsis)
        Spacer(Modifier.width(4.dp))
        Icon(Icons.chevronRight, null, tint = YY.c.t3, modifier = Modifier.size(13.dp))
    }
}

@Composable
private fun UniversalVoiceChooserDialog(
    language: String,
    bookId: String,
    selectedId: String?,
    onDismiss: () -> Unit,
    onSelect: (String?) -> Unit,
) {
    var query by remember { mutableStateOf("") }
    var voices by remember { mutableStateOf<List<BookVoice>>(emptyList()) }
    LaunchedEffect(language, bookId) {
        voices = Voices.all(language, bookId) + ClonedVoices.all()
    }
    val q = query.trim()
    val shown = if (q.isEmpty()) voices else voices.filter {
        it.name.contains(q, ignoreCase = true) || it.id.contains(q, ignoreCase = true)
    }

    Dialog(onDismissRequest = onDismiss) {
        Column(
            Modifier.fillMaxWidth().heightIn(max = 460.dp).clip(RoundedCornerShape(16.dp)).background(YY.c.card).padding(16.dp),
            verticalArrangement = Arrangement.spacedBy(10.dp),
        ) {
            Row(verticalAlignment = Alignment.CenterVertically) {
                Text(t("选择声音"), fontSize = 15.sp, fontWeight = FontWeight.Bold, color = YY.c.t1)
                Spacer(Modifier.weight(1f))
                Text(t("关闭"), fontSize = 13.sp, color = YY.c.t3, modifier = Modifier.clickable(onClick = onDismiss))
            }
            OutlinedTextField(
                value = query,
                onValueChange = { query = it },
                placeholder = { Text(t("搜索声音名称"), fontSize = 12.5.sp) },
                singleLine = true,
                modifier = Modifier.fillMaxWidth(),
            )
            Column(Modifier.weight(1f).verticalScroll(rememberScrollState())) {
                Row(
                    Modifier.fillMaxWidth().clickable { onSelect(null) }.padding(vertical = 8.dp),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    Text(t("自动选择（默认）"), fontSize = 13.sp, fontWeight = FontWeight.Medium, color = YY.c.t1, modifier = Modifier.weight(1f))
                    if (selectedId == null) Icon(Icons.check, null, tint = YY.c.t1, modifier = Modifier.size(14.dp))
                }
                HorizontalDivider(color = YY.c.line)
                shown.forEach { v ->
                    Row(
                        Modifier.fillMaxWidth().clickable { onSelect(v.id) }.padding(vertical = 7.dp),
                        verticalAlignment = Alignment.CenterVertically,
                    ) {
                        Column(Modifier.weight(1f)) {
                            Text(v.name, fontSize = 13.sp, color = YY.c.t1, maxLines = 1, overflow = TextOverflow.Ellipsis)
                            v.qualityName?.let { Text(it, fontSize = 11.sp, color = YY.c.t3) }
                        }
                        if (selectedId == v.id) Icon(Icons.check, null, tint = YY.c.t1, modifier = Modifier.size(14.dp))
                    }
                }
            }
        }
    }
}

@Composable
private fun CastAvatarCircle(avatar: String, hex: String, sizeDp: Int) {
    Box(
        Modifier.size(sizeDp.dp).clip(CircleShape).background(castHexColor(hex)),
        contentAlignment = Alignment.Center,
    ) {
        Text(avatar, fontSize = (sizeDp * 0.45f).sp, fontWeight = FontWeight.SemiBold, color = Color.White)
    }
}
