package app.yuyue.reader

import app.yuyue.design.BookVolumeControl
import app.yuyue.design.YYSlider
import app.yuyue.design.YYSheetDragHandle
import app.yuyue.design.RateMenu
import app.yuyue.design.rateLabel
import androidx.compose.ui.semantics.stateDescription
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.selection.selectable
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
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.ui.draw.clip
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.ExperimentalMaterial3Api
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
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.compose.ui.platform.LocalContext
import app.yuyue.caption.CaptionManager
import app.yuyue.design.Icons
import app.yuyue.design.YY
import app.yuyue.speech.BookVoice
import app.yuyue.speech.Player
import app.yuyue.speech.SystemVoice
import app.yuyue.speech.Voices
import app.yuyue.t
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import kotlin.math.abs
import kotlin.math.roundToInt

/** 听书, over the capsule (as on iPhone): the voice and 试听, speed (the pitch stays), the sleep
 *  timer, and 逐句模式. */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun ListenSheet(model: ReaderModel, dismiss: () -> Unit) {
    val player = model.player ?: return dismiss()
    var pickingVoice by remember { mutableStateOf(false) }
    var exportingChapter by remember { mutableStateOf(false) }
    var currentVoice by remember { mutableStateOf<BookVoice?>(null) }
    var page by remember { mutableStateOf(ListenPage.Main) }
    ModalBottomSheet(dismiss, sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true), containerColor = YY.c.card, dragHandle = { YYSheetDragHandle() }) {
        Column(Modifier.padding(horizontal = 16.dp).padding(bottom = 24.dp), verticalArrangement = Arrangement.spacedBy(14.dp)) {
            when (page) {
                ListenPage.Sleep -> ReaderTimerSubpage(
                    model = model,
                    initialTab = ReaderTimerTab.Sleep,
                    backTitle = t("听书"),
                    onBack = { page = ListenPage.Main },
                )
                ListenPage.Highlight -> ReadHighlightListenSubpage(model) { page = ListenPage.Main }
                ListenPage.Main -> Unit
            }
            if (page == ListenPage.Main) {
            ListenHeader(
                model = model,
                player = player,
                onExport = if (currentVoice != null) ({ exportingChapter = true }) else null,
                onSleep = { page = ListenPage.Sleep },
            )
            VoiceRow(model, player, currentVoice, onCurrentChanged = { currentVoice = it }) { pickingVoice = true }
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
            ReadHighlightListenRow(model) { page = ListenPage.Highlight }
            Row(horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                val stepModifier = if (player.spot != null) Modifier.weight(1f) else Modifier.fillMaxWidth()
                Tile(
                    Icons.arrowDownCircle,
                    t("逐句模式"),
                    if (player.stepMode) t("每句停下") else t("关"),
                    player.stepMode,
                    stepModifier,
                ) { player.stepMode = !player.stepMode }
                if (player.spot != null) {
                    Tile(Icons.stop, t("停止朗读"), t("回到翻页"), false, Modifier.weight(1f)) { player.stop(); dismiss() }
                }
            }
            run {
                val ctx = LocalContext.current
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
private fun VoiceRow(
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
    val miliState = app.yuyue.speech.MiliModel.state
    val miliDownloading = app.yuyue.speech.MiliModel.isDownloading
    var previewing by remember { mutableStateOf(false) }
    val scope = rememberCoroutineScope()
    DisposableEffect(Unit) { onDispose { SystemVoice.Engine.stopPreview() } }
    LaunchedEffect(language, kokoroState, neuTtsState, pokkaState, miliState, player.spot?.section, player.voiceVersion, current?.id) {
        onCurrentChanged(player.currentVoice(language))
    }
    Row(
        Modifier.fillMaxWidth().background(YY.c.inset, RoundedCornerShape(14.dp)).padding(start = 9.dp, end = 8.dp, top = 9.dp, bottom = 9.dp),
        verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(10.dp),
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
                    (kokoroState is app.yuyue.speech.KokoroModel.State.Downloading || pokkaDownloading || miliDownloading) ->
                    t("离线旁白下载中，下载完成后将提示切换")
                else ->
                    listOf(language, if (v?.isOffline == false) t("云端（已读内容本地缓存）") else t("本地离线")).filter { it.isNotEmpty() }.joinToString(" · ")
            }
            Text(subText, fontSize = 10.5.sp, color = YY.c.t2, maxLines = 1, overflow = TextOverflow.Ellipsis)
        }
        current?.let { v ->
            var previewJob by remember { mutableStateOf<kotlinx.coroutines.Job?>(null) }
            androidx.compose.runtime.DisposableEffect(Unit) {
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
        Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            Text(t("速度"), fontSize = 11.5.sp, fontWeight = FontWeight.SemiBold, color = YY.c.t1, modifier = Modifier.alignByBaseline())
            Text(rateText(player.rate) + "×", fontSize = 17.sp, fontWeight = FontWeight.Bold, color = YY.c.t1, style = YY.tnum, modifier = Modifier.alignByBaseline())
            Text(t("不变调"), fontSize = 10.sp, fontWeight = FontWeight.Medium, color = YY.c.t2, modifier = Modifier.alignByBaseline().background(YY.c.inset, RoundedCornerShape(5.dp)).padding(horizontal = 6.dp, vertical = 2.dp))
            Spacer(Modifier.weight(1f))
            Text(t("本%@约剩 %lld 分钟", t("章"), minutesLeft(model, player)), fontSize = 10.5.sp, color = YY.c.t3, style = YY.tnum, maxLines = 1, overflow = TextOverflow.Ellipsis, modifier = Modifier.alignByBaseline())
        }
        YYSlider(player.rate, { player.changeRate((it * 10).roundToInt() / 10f) }, 0.8f..3.0f, description = t("语速"), state = rateText(player.rate))
        Row(Modifier.fillMaxWidth().padding(horizontal = 2.dp), horizontalArrangement = Arrangement.SpaceBetween) {
            for (r in rates) {
                val on = abs(player.rate - r) < 0.05f
                Text(
                    rateText(r), fontSize = 11.sp, fontWeight = if (on) FontWeight.Bold else FontWeight.Normal,
                    color = if (on) YY.c.t1 else YY.c.t3, style = YY.tnum,
                    modifier = Modifier.clip(RoundedCornerShape(6.dp)).selectable(on, role = androidx.compose.ui.semantics.Role.RadioButton) { player.changeRate(r) }.padding(horizontal = 6.dp, vertical = 4.dp),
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
private fun ListenHeader(model: ReaderModel, player: Player, onExport: (() -> Unit)?, onSleep: () -> Unit) {
    val sleepOn = player.sleep != Player.Sleep.Off
    val restOn = RestReminderManager.enabled
    val timerOn = sleepOn || restOn
    val badge = ReaderTimerSummary.sleepBadge(player) ?: ReaderTimerSummary.restBadge(sleepOn)
    val icon = when {
        sleepOn -> Icons.sleepFill
        restOn -> Icons.cup
        else -> Icons.clock
    }
    val hasSession = player.spot != null
    Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
        Text(t("听书"), fontSize = 15.sp, fontWeight = FontWeight.Bold, color = YY.c.t1)
        if (hasSession) {
            Row(
                Modifier
                    .clip(CircleShape)
                    .background(YY.c.danger.copy(alpha = 0.11f))
                    .clickable(onClickLabel = t("停止朗读")) { model.stopListening() }
                    .padding(horizontal = 10.dp, vertical = 5.dp),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(4.dp),
            ) {
                Icon(Icons.stop, null, tint = YY.c.danger, modifier = Modifier.size(10.dp))
                Text(t("停止朗读"), fontSize = 11.5.sp, fontWeight = FontWeight.SemiBold, color = YY.c.danger)
            }
        } else {
            Row(
                Modifier
                    .clip(CircleShape)
                    .background(YY.tint.accentSoft)
                    .clickable(onClickLabel = t("开始朗读")) { model.togglePlay() }
                    .padding(horizontal = 10.dp, vertical = 5.dp),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(4.dp),
            ) {
                Icon(Icons.play, null, tint = YY.tint.accent, modifier = Modifier.size(10.dp))
                Text(t("开始朗读"), fontSize = 11.5.sp, fontWeight = FontWeight.SemiBold, color = YY.tint.accent)
            }
        }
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
private fun Tile(
    icon: androidx.compose.ui.graphics.vector.ImageVector,
    title: String,
    detail: String,
    on: Boolean,
    modifier: Modifier,
    onClick: () -> Unit,
) {
    val eink = app.yuyue.design.LocalEInkOn.current
    val dark = YY.dark
    val activeInk = if (dark) Color(0xFF6ED09A) else Color(0xFF2D8256)
    val activeBg = if (dark) Color(0x295DBB88) else Color(0xFFEAF5EF)
    val ink = if (on && !eink) activeInk else YY.c.t1
    val bg = if (on && !eink) activeBg else YY.c.inset
    Column(
        modifier.clip(RoundedCornerShape(12.dp)).background(bg).clickable(onClick = onClick).padding(10.dp),
        verticalArrangement = Arrangement.spacedBy(2.dp),
    ) {
        Icon(icon, null, tint = ink, modifier = Modifier.size(15.dp).padding(bottom = 1.dp))
        Text(title, fontSize = 12.sp, fontWeight = FontWeight.SemiBold, color = ink, maxLines = 1, overflow = TextOverflow.Ellipsis)
        Text(detail, fontSize = 10.5.sp, color = YY.c.t2, style = YY.tnum, maxLines = 1, overflow = TextOverflow.Ellipsis)
    }
}
