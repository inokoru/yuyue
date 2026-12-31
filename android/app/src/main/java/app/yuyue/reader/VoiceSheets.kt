package app.yuyue.reader

import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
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
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import app.yuyue.design.ButtonKind
import app.yuyue.design.ButtonSize
import app.yuyue.design.Icons
import app.yuyue.design.Prefs
import app.yuyue.design.YY
import app.yuyue.design.YYButton
import app.yuyue.design.YYGroup
import app.yuyue.design.YYLabel
import app.yuyue.design.YYSheetDragHandle
import app.yuyue.design.pressable
import app.yuyue.speech.BookVoice
import app.yuyue.speech.CardVoice
import app.yuyue.speech.ClonedVoice
import app.yuyue.speech.ClonedVoices
import app.yuyue.speech.CloudVoice
import app.yuyue.speech.KokoroModel
import app.yuyue.speech.KokoroVoice
import app.yuyue.speech.MiliModel
import app.yuyue.speech.MiliVoice
import app.yuyue.speech.NeuTtsModel
import app.yuyue.speech.NeuTtsVoice
import app.yuyue.speech.Player
import app.yuyue.speech.PokkaModel
import app.yuyue.speech.PokkaVoice
import app.yuyue.speech.SystemVoice
import app.yuyue.speech.Voices
import app.yuyue.t
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import uniffi.yuyue_core.CharacterAge
import uniffi.yuyue_core.CharacterGender
import uniffi.yuyue_core.CastCharacter
import uniffi.yuyue_core.PokkaTier
import uniffi.yuyue_core.VoiceCard
import uniffi.yuyue_core.YuyueCore
import java.io.File
import kotlin.math.roundToInt

/**
 * Three-state inline preparation bar inside the read-aloud sheet:
 * - Wi‑Fi auto-download: `正在准备更好的声音 43%` + progress bar
 * - Cellular metered: `更好的声音 · 160 MB` + `下载`
 * - Download failed: `没下下来` + `再试` (no modal popup)
 */
@Composable
fun PrepareBetterVoiceRow(core: YuyueCore, dataDir: File, language: String) {
    if (!CardVoice.speaksLanguage(language) || KokoroModel.deviceUnsupported) return
    val st = KokoroModel.state
    if (st is KokoroModel.State.Ready || KokoroModel.installed(dataDir)) return
    if (st is KokoroModel.State.Unsupported) return

    Row(
        Modifier
            .fillMaxWidth()
            .clip(RoundedCornerShape(10.dp))
            .background(YY.c.bg)
            .border(0.5.dp, YY.c.line, RoundedCornerShape(10.dp))
            .padding(horizontal = 11.dp, vertical = 8.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(8.dp),
    ) {
        when (st) {
            is KokoroModel.State.Downloading -> {
                val pct = (st.progress * 100).roundToInt().coerceIn(0, 99)
                Text(
                    t("正在准备离线语音 %lld%%", pct.toLong()),
                    fontSize = 11.5.sp,
                    color = YY.c.t2,
                    style = YY.tnum,
                    modifier = Modifier.weight(1f),
                )
                Box(
                    Modifier
                        .width(88.dp)
                        .height(3.dp)
                        .clip(CircleShape)
                        .background(YY.c.inset),
                ) {
                    Box(
                        Modifier
                            .fillMaxWidth(st.progress.toFloat().coerceIn(0.03f, 1f))
                            .height(3.dp)
                            .background(YY.tint.accent),
                    )
                }
            }
            KokoroModel.State.Failed -> {
                Text(t("Kokoro 离线语音下载失败"), fontSize = 11.5.sp, color = YY.c.t2, modifier = Modifier.weight(1f))
                Text(
                    t("再试"),
                    fontSize = 11.5.sp,
                    fontWeight = FontWeight.SemiBold,
                    color = YY.c.danger,
                    modifier = Modifier
                        .clip(RoundedCornerShape(6.dp))
                        .clickable { KokoroModel.startDownload(core, dataDir) }
                        .padding(horizontal = 6.dp, vertical = 2.dp),
                )
            }
            else -> {
                Text(t("Kokoro 离线语音 · 125 MB"), fontSize = 11.5.sp, color = YY.c.t2, modifier = Modifier.weight(1f))
                Text(
                    t("下载"),
                    fontSize = 11.5.sp,
                    fontWeight = FontWeight.SemiBold,
                    color = YY.tint.accent,
                    modifier = Modifier
                        .clip(RoundedCornerShape(6.dp))
                        .clickable { KokoroModel.startDownload(core, dataDir) }
                        .padding(horizontal = 6.dp, vertical = 2.dp),
                )
            }
        }
    }
}

@Composable
fun PrepareMiliRow(dataDir: File, language: String) {
    if (!MiliModel.supportsLanguage(language)) return
    val st = MiliModel.state
    if (st is MiliModel.State.Ready || MiliModel.installed(dataDir)) return

    Row(
        Modifier
            .fillMaxWidth()
            .clip(RoundedCornerShape(10.dp))
            .background(YY.c.bg)
            .border(0.5.dp, YY.c.line, RoundedCornerShape(10.dp))
            .padding(horizontal = 11.dp, vertical = 8.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(8.dp),
    ) {
        when (st) {
            is MiliModel.State.Downloading -> {
                val pct = (st.progress * 100).roundToInt().coerceIn(0, 99)
                Text(
                    t("正在下载米粒离线语音 %lld%%", pct.toLong()),
                    fontSize = 11.5.sp,
                    color = YY.c.t2,
                    style = YY.tnum,
                    modifier = Modifier.weight(1f),
                )
                Box(
                    Modifier
                        .width(72.dp)
                        .height(3.dp)
                        .clip(CircleShape)
                        .background(YY.c.inset),
                ) {
                    Box(
                        Modifier
                            .fillMaxWidth(st.progress.toFloat().coerceIn(0.03f, 1f))
                            .height(3.dp)
                            .background(YY.tint.accent),
                    )
                }
                Text(
                    t("取消"),
                    fontSize = 11.sp,
                    color = YY.c.t3,
                    modifier = Modifier
                        .clip(RoundedCornerShape(6.dp))
                        .clickable { MiliModel.cancelDownload() }
                        .padding(horizontal = 4.dp, vertical = 2.dp),
                )
            }
            MiliModel.State.Failed -> {
                Text(t("米粒离线语音下载失败"), fontSize = 11.5.sp, color = YY.c.t2, modifier = Modifier.weight(1f))
                Text(
                    t("再试"),
                    fontSize = 11.5.sp,
                    fontWeight = FontWeight.SemiBold,
                    color = YY.c.danger,
                    modifier = Modifier
                        .clip(RoundedCornerShape(6.dp))
                        .clickable { MiliModel.startDownload(dataDir) }
                        .padding(horizontal = 6.dp, vertical = 2.dp),
                )
            }
            else -> {
                Text(t("米粒离线语音 · 约 8.5 MB"), fontSize = 11.5.sp, color = YY.c.t2, modifier = Modifier.weight(1f))
                Text(
                    t("下载"),
                    fontSize = 11.5.sp,
                    fontWeight = FontWeight.SemiBold,
                    color = YY.tint.accent,
                    modifier = Modifier
                        .clip(RoundedCornerShape(6.dp))
                        .clickable { MiliModel.startDownload(dataDir) }
                        .padding(horizontal = 6.dp, vertical = 2.dp),
                )
            }
        }
    }
}

@Composable
fun PreparePokkaRow(dataDir: File, language: String) {
    if (!PokkaModel.supportsLanguage(language) || PokkaModel.deviceUnsupported) return
    val targetTier = PokkaModel.requiredTierForLanguage(language)
    val st = PokkaModel.stateFor(targetTier)
    val satisfied = if (targetTier == PokkaTier.STANDARD) {
        PokkaModel.installed(dataDir, PokkaTier.STANDARD)
    } else {
        PokkaModel.activeTier(dataDir) != null
    }
    if (st is PokkaModel.State.Ready || satisfied) return

    Row(
        Modifier
            .fillMaxWidth()
            .clip(RoundedCornerShape(10.dp))
            .background(YY.c.bg)
            .border(0.5.dp, YY.c.line, RoundedCornerShape(10.dp))
            .padding(horizontal = 11.dp, vertical = 8.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(8.dp),
    ) {
        when {
            !PokkaModel.tierSupported(targetTier) || st is PokkaModel.State.Unsupported -> {
                Text(t("当前设备内存不足，暂不支持该语种的 Pokka 标准版"), fontSize = 11.5.sp, color = YY.c.t3, modifier = Modifier.weight(1f))
            }
            st is PokkaModel.State.Downloading -> {
                val pct = (st.progress * 100).roundToInt().coerceIn(0, 99)
                Text(
                    t("正在下载 Pokka 离线语音 %lld%%", pct.toLong()),
                    fontSize = 11.5.sp,
                    color = YY.c.t2,
                    style = YY.tnum,
                    modifier = Modifier.weight(1f),
                )
                Box(
                    Modifier
                        .width(72.dp)
                        .height(3.dp)
                        .clip(CircleShape)
                        .background(YY.c.inset),
                ) {
                    Box(
                        Modifier
                            .fillMaxWidth(st.progress.toFloat().coerceIn(0.03f, 1f))
                            .height(3.dp)
                            .background(YY.tint.accent),
                    )
                }
                Text(
                    t("取消"),
                    fontSize = 11.sp,
                    color = YY.c.t3,
                    modifier = Modifier
                        .clip(RoundedCornerShape(6.dp))
                        .clickable { PokkaModel.cancelDownload(targetTier) }
                        .padding(horizontal = 4.dp, vertical = 2.dp),
                )
            }
            st is PokkaModel.State.Failed -> {
                Text(t("Pokka 离线语音下载失败"), fontSize = 11.5.sp, color = YY.c.t2, modifier = Modifier.weight(1f))
                Text(
                    t("再试"),
                    fontSize = 11.5.sp,
                    fontWeight = FontWeight.SemiBold,
                    color = YY.c.danger,
                    modifier = Modifier
                        .clip(RoundedCornerShape(6.dp))
                        .clickable { PokkaModel.startDownload(dataDir, targetTier) }
                        .padding(horizontal = 6.dp, vertical = 2.dp),
                )
            }
            else -> {
                val label = if (targetTier == PokkaTier.STANDARD) {
                    t("Pokka 标准版（含粤语）· 约 497 MB")
                } else {
                    t("Pokka 离线语音 · 约 162 MB")
                }
                Text(label, fontSize = 11.5.sp, color = YY.c.t2, modifier = Modifier.weight(1f))
                Text(
                    t("下载"),
                    fontSize = 11.5.sp,
                    fontWeight = FontWeight.SemiBold,
                    color = YY.tint.accent,
                    modifier = Modifier
                        .clip(RoundedCornerShape(6.dp))
                        .clickable { PokkaModel.startDownload(dataDir, targetTier) }
                        .padding(horizontal = 6.dp, vertical = 2.dp),
                )
            }
        }
    }
}

@Composable
fun PrepareNeuTtsRow(dataDir: File, language: String) {
    if (!NeuTtsModel.supportsLanguage(language) || NeuTtsModel.deviceUnsupported) return
    val st = NeuTtsModel.state
    if (st is NeuTtsModel.State.Ready || NeuTtsModel.installed(dataDir)) return

    Row(
        Modifier
            .fillMaxWidth()
            .clip(RoundedCornerShape(10.dp))
            .background(YY.c.bg)
            .border(0.5.dp, YY.c.line, RoundedCornerShape(10.dp))
            .padding(horizontal = 11.dp, vertical = 8.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(8.dp),
    ) {
        when {
            !NeuTtsModel.runtimeAvailable || st is NeuTtsModel.State.Unsupported -> {
                Text(t("当前构建暂未内置 NeuTTS 原生推理库"), fontSize = 11.5.sp, color = YY.c.t3, modifier = Modifier.weight(1f))
            }
            st is NeuTtsModel.State.Downloading -> {
                val pct = (st.progress * 100).roundToInt().coerceIn(0, 99)
                Text(
                    t("正在下载 NeuTTS 离线语音 %lld%%", pct.toLong()),
                    fontSize = 11.5.sp,
                    color = YY.c.t2,
                    style = YY.tnum,
                    modifier = Modifier.weight(1f),
                )
                Box(
                    Modifier
                        .width(72.dp)
                        .height(3.dp)
                        .clip(CircleShape)
                        .background(YY.c.inset),
                ) {
                    Box(
                        Modifier
                            .fillMaxWidth(st.progress.toFloat().coerceIn(0.03f, 1f))
                            .height(3.dp)
                            .background(YY.tint.accent),
                    )
                }
                Text(
                    t("取消"),
                    fontSize = 11.sp,
                    color = YY.c.t3,
                    modifier = Modifier
                        .clip(RoundedCornerShape(6.dp))
                        .clickable { NeuTtsModel.cancelDownload() }
                        .padding(horizontal = 4.dp, vertical = 2.dp),
                )
            }
            st is NeuTtsModel.State.Failed -> {
                Text(t("NeuTTS 离线语音下载失败"), fontSize = 11.5.sp, color = YY.c.t2, modifier = Modifier.weight(1f))
                Text(
                    t("再试"),
                    fontSize = 11.5.sp,
                    fontWeight = FontWeight.SemiBold,
                    color = YY.c.danger,
                    modifier = Modifier
                        .clip(RoundedCornerShape(6.dp))
                        .clickable { NeuTtsModel.startDownload(dataDir) }
                        .padding(horizontal = 6.dp, vertical = 2.dp),
                )
            }
            else -> {
                Text(t("NeuTTS 离线语音 · 67 MB"), fontSize = 11.5.sp, color = YY.c.t2, modifier = Modifier.weight(1f))
                Text(
                    t("下载"),
                    fontSize = 11.5.sp,
                    fontWeight = FontWeight.SemiBold,
                    color = YY.tint.accent,
                    modifier = Modifier
                        .clip(RoundedCornerShape(6.dp))
                        .clickable { NeuTtsModel.startDownload(dataDir) }
                        .padding(horizontal = 6.dp, vertical = 2.dp),
                )
            }
        }
    }
}

private sealed interface PickerSubRoute {
    data object List : PickerSubRoute
    data class Clone(val replacingId: String? = null, val initialName: String? = null) : PickerSubRoute
    data class Detail(val cardId: String) : PickerSubRoute
}

/**
 * Full Material bottom-sheet wrapper around [VoiceGroupsContent] + [VoiceClonePanel] + [ClonedCardDetailPanel].
 */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun VoicePickerSheet(
    core: YuyueCore,
    dataDir: File,
    bookID: String?,
    bookTitle: String?,
    language: String,
    selectedId: String?,
    nextBookSentence: String?,
    title: String = t("声音"),
    readyVoiceId: String? = null,
    keepCurrentLabel: String? = null,
    quickOptions: List<VoicePickerQuickOption> = emptyList(),
    showCloneAction: Boolean = true,
    onSelect: (BookVoice) -> Unit,
    dismiss: () -> Unit,
) {
    var route by remember { mutableStateOf<PickerSubRoute>(PickerSubRoute.List) }
    var refreshTick by remember { mutableIntStateOf(0) }
    var showAllLanguages by remember { mutableStateOf(false) }
    var query by remember { mutableStateOf("") }
    var selectedCategory by remember { mutableStateOf<VoicePickerCategory?>(null) }
    var genderFilter by remember { mutableStateOf(VoicePickerGenderFilter.ALL) }
    var availableCategories by remember { mutableStateOf<List<Pair<VoicePickerCategory, Int>>>(emptyList()) }
    var totalVoiceCount by remember { mutableIntStateOf(0) }
    val scope = rememberCoroutineScope()

    DisposableEffect(Unit) { onDispose { SystemVoice.Engine.stopPreview() } }

    ModalBottomSheet(
        onDismissRequest = dismiss,
        sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true),
        containerColor = YY.c.bg,
        dragHandle = { YYSheetDragHandle(bottom = 2.dp) },
    ) {
        when (val r = route) {
            PickerSubRoute.List -> {
                Column(Modifier.fillMaxWidth().fillMaxHeight(0.84f)) {
                    Row(
                        Modifier.fillMaxWidth().padding(horizontal = 16.dp),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(8.dp),
                    ) {
                        Text(title, fontSize = 15.sp, fontWeight = FontWeight.Bold, color = YY.c.t1, modifier = Modifier.weight(1f))
                        val chipShape = RoundedCornerShape(999.dp)
                        Box(
                            Modifier
                                .clip(chipShape)
                                .background(if (showAllLanguages) YY.tint.accentSoft else YY.c.inset)
                                .border(0.5.dp, if (showAllLanguages) YY.tint.accent.copy(alpha = 0.45f) else YY.c.line, chipShape)
                                .clickable { showAllLanguages = !showAllLanguages }
                                .padding(horizontal = 10.dp, vertical = 5.dp),
                        ) {
                            Text(
                                t("全部语言"),
                                fontSize = 11.5.sp,
                                fontWeight = if (showAllLanguages) FontWeight.SemiBold else FontWeight.Medium,
                                color = if (showAllLanguages) YY.tint.accent else YY.c.t2,
                            )
                        }
                        Box(
                            Modifier
                                .offset(x = 9.dp)
                                .size(44.dp)
                                .clip(CircleShape)
                                .pressable(label = t("关闭"), scale = 0.92f) { dismiss() },
                            contentAlignment = Alignment.Center,
                        ) {
                            Box(
                                Modifier
                                    .size(26.dp)
                                    .clip(CircleShape)
                                    .background(YY.c.inset),
                                contentAlignment = Alignment.Center,
                            ) {
                                Icon(Icons.close, t("关闭"), tint = YY.c.t2, modifier = Modifier.size(14.dp))
                            }
                        }
                    }
                    VoicePickerSearchAndFilterBar(
                        query = query,
                        onQueryChange = { query = it },
                        categories = availableCategories,
                        totalCount = totalVoiceCount,
                        selectedCategory = selectedCategory,
                        onSelectCategory = { selectedCategory = it },
                        genderFilter = genderFilter,
                        onSelectGender = { genderFilter = it },
                    )
                    Column(
                        Modifier
                            .fillMaxWidth()
                            .weight(1f)
                            .verticalScroll(rememberScrollState())
                            .padding(horizontal = 16.dp)
                            .padding(bottom = 24.dp),
                    ) {
                        val matchingQuick = if (selectedCategory == null && genderFilter == VoicePickerGenderFilter.ALL) {
                            quickOptions.filter {
                                VoicePickerCatalog.matchesQuickOption(it.title, it.subtitle, it.keywords, query)
                            }
                        } else emptyList()
                        VoicePickerQuickOptionsSection(matchingQuick)
                        VoiceGroupsContent(
                            core = core,
                            dataDir = dataDir,
                            bookID = bookID,
                            bookTitle = bookTitle,
                            language = language,
                            roleName = null,
                            narratorVoice = null,
                            roles = emptyList(),
                            selectedId = selectedId,
                            sampleText = previewSampleLine(nextBookSentence, language),
                            refreshKey = refreshTick,
                            showAllLanguages = showAllLanguages,
                            readyVoiceId = readyVoiceId,
                            query = query,
                            categoryFilter = selectedCategory,
                            genderFilter = genderFilter,
                            showCloneAction = showCloneAction,
                            hasQuickAbove = matchingQuick.isNotEmpty(),
                            onCategoriesComputed = { cats, total ->
                                availableCategories = cats
                                totalVoiceCount = total
                                if (selectedCategory != null && cats.none { it.first == selectedCategory }) {
                                    selectedCategory = null
                                }
                            },
                            onResetFilters = {
                                query = ""
                                selectedCategory = null
                                genderFilter = VoicePickerGenderFilter.ALL
                            },
                            onPickFollowNarrator = null,
                            onPickVoice = { v ->
                                onSelect(v)
                                dismiss()
                            },
                            onOpenClone = { replacingId, initName ->
                                route = PickerSubRoute.Clone(replacingId, initName)
                            },
                            onOpenDetail = { cardId ->
                                route = PickerSubRoute.Detail(cardId)
                            },
                        )
                    }
                    if (!keepCurrentLabel.isNullOrEmpty()) {
                        Box(Modifier.fillMaxWidth().height(0.5.dp).background(YY.c.line))
                        Box(
                            Modifier
                                .fillMaxWidth()
                                .clickable { dismiss() }
                                .padding(vertical = 13.dp),
                            contentAlignment = Alignment.Center,
                        ) {
                            Text(keepCurrentLabel, fontSize = 12.5.sp, fontWeight = FontWeight.Medium, color = YY.c.t2)
                        }
                    }
                }
            }
            is PickerSubRoute.Clone -> {
                Column(
                    Modifier
                        .padding(horizontal = 16.dp)
                        .padding(bottom = 24.dp)
                        .verticalScroll(rememberScrollState()),
                ) {
                    VoiceClonePanel(
                        core = core,
                        dataDir = dataDir,
                        language = language,
                        previewSentence = nextBookSentence ?: defaultSampleLine(language),
                        bookTitle = bookTitle,
                        replacingId = r.replacingId,
                        initialName = r.initialName,
                        onCancel = { route = PickerSubRoute.List },
                        onSaved = { card ->
                            refreshTick++
                            val voice: BookVoice = ClonedVoices.resolvePokkaVoice(card.id, card.name, card.lang)
                                ?: ClonedVoices.find(card.id)?.takeIf { it.isReady }
                                ?: CardVoice(card)
                            scope.launch {
                                onSelect(voice)
                                dismiss()
                            }
                        },
                    )
                }
            }
            is PickerSubRoute.Detail -> {
                Column(
                    Modifier
                        .padding(horizontal = 16.dp)
                        .padding(bottom = 24.dp)
                        .verticalScroll(rememberScrollState()),
                ) {
                    ClonedCardDetailPanel(
                        core = core,
                        dataDir = dataDir,
                        cardId = r.cardId,
                        language = language,
                        sampleLine = previewSampleLine(nextBookSentence, language),
                        onBack = {
                            refreshTick++
                            route = PickerSubRoute.List
                        },
                        onDeleted = { deletedId ->
                            for (lang in listOf("zh", "en", "yue", language).map(Player::canonicalLanguage).distinct()) {
                                if (Player.savedVoiceId(lang) == deletedId) {
                                    Player.saveVoicePreference(lang, "")
                                }
                            }
                            refreshTick++
                            route = PickerSubRoute.List
                        },
                    )
                }
            }
        }
    }
}

/**
 * Four-group voice list:
 * 1. 推荐 (built-in cards, `narrator == true` first; download row when uninstalled; `这台手机带不动` on < 6 GB RAM; hidden for unsupported languages like Japanese)
 * 2. 我的 (cloned cards + book-designed cards + `克隆一个声音`)
 * 3. 云端 (configured cloud voices)
 * 4. 系统自带 (system TTS voices)
 */
@Composable
fun VoiceGroupsContent(
    core: YuyueCore,
    dataDir: File,
    bookID: String?,
    bookTitle: String?,
    language: String,
    roleName: String?,
    narratorVoice: BookVoice?,
    roles: List<CastCharacter>,
    selectedId: String?,
    sampleText: String,
    refreshKey: Int = 0,
    showAllLanguages: Boolean = false,
    readyVoiceId: String? = null,
    query: String = "",
    categoryFilter: VoicePickerCategory? = null,
    genderFilter: VoicePickerGenderFilter = VoicePickerGenderFilter.ALL,
    showCloneAction: Boolean = true,
    hasQuickAbove: Boolean = false,
    onCategoriesComputed: ((List<Pair<VoicePickerCategory, Int>>, Int) -> Unit)? = null,
    onResetFilters: (() -> Unit)? = null,
    followTitle: String? = null,
    followSubtitle: String? = null,
    onPickFollowNarrator: (() -> Unit)? = null,
    onPickVoice: (BookVoice) -> Unit,
    onOpenClone: (replacingId: String?, initialName: String?) -> Unit,
    onOpenDetail: (cardId: String) -> Unit,
) {
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    val kokoroState = KokoroModel.state
    val neuTtsState = NeuTtsModel.state
    val miliState = MiliModel.state
    val pokkaStateKey = Triple(PokkaModel.miniState::class, PokkaModel.standardState::class, PokkaModel.preferredTier)
    var miliVoices by remember { mutableStateOf<List<MiliVoice>>(emptyList()) }
    var pokkaVoices by remember { mutableStateOf<List<PokkaVoice>>(emptyList()) }
    var neuTtsVoices by remember { mutableStateOf<List<NeuTtsVoice>>(emptyList()) }
    var kokoroVoices by remember { mutableStateOf<List<KokoroVoice>>(emptyList()) }
    var recommended by remember { mutableStateOf<List<VoiceCard>>(emptyList()) }
    var clonedCards by remember { mutableStateOf<List<VoiceCard>>(emptyList()) }
    var designedCards by remember { mutableStateOf<List<VoiceCard>>(emptyList()) }
    var cloudVoices by remember { mutableStateOf<List<CloudVoice>>(emptyList()) }
    var systemVoices by remember { mutableStateOf<List<SystemVoice>>(emptyList()) }
    var previewingId by remember { mutableStateOf<String?>(null) }
    var previewLoading by remember { mutableStateOf(false) }
    var previewJob by remember { mutableStateOf<Job?>(null) }
    var previewFailedKey by remember { mutableStateOf<String?>(null) }
    var previewError by remember { mutableStateOf<String?>(null) }
    var resumeTick by remember { mutableIntStateOf(0) }

    val lifecycle = androidx.lifecycle.compose.LocalLifecycleOwner.current.lifecycle
    DisposableEffect(lifecycle) {
        var sawFirstResume = false
        val observer = androidx.lifecycle.LifecycleEventObserver { _, event ->
            if (event == androidx.lifecycle.Lifecycle.Event.ON_RESUME) {
                if (sawFirstResume) resumeTick++ else sawFirstResume = true
            }
        }
        lifecycle.addObserver(observer)
        onDispose { lifecycle.removeObserver(observer) }
    }

    fun stopLocalPreview() {
        previewJob?.cancel()
        previewJob = null
        previewingId = null
        previewLoading = false
        previewFailedKey = null
        previewError = null
        SystemVoice.Engine.stopPreview()
    }

    DisposableEffect(Unit) { onDispose { stopLocalPreview() } }

    LaunchedEffect(language, showAllLanguages, bookID, refreshKey, resumeTick, kokoroState::class, neuTtsState::class, miliState::class, pokkaStateKey) {
        if (resumeTick > 0) SystemVoice.Engine.refresh(context) else SystemVoice.Engine.init(context)
        ClonedVoices.init(context)
        withContext(Dispatchers.IO) {
            KokoroModel.register(core, dataDir)
            val mil = if (showAllLanguages) MiliModel.voices(dataDir) else MiliModel.voices(dataDir, language)
            val pok = if (showAllLanguages) PokkaModel.voices(dataDir) else PokkaModel.voices(dataDir, language)
            val neu = if (showAllLanguages) NeuTtsModel.voices(dataDir) else NeuTtsModel.voices(dataDir, language)
            val kok = if (showAllLanguages) KokoroModel.voices(core, dataDir) else KokoroModel.voices(core, dataDir, language)
            val rec = emptyList<VoiceCard>()
            val cCards = core.cardsCloned()
            val des = emptyList<VoiceCard>()
            val cld = if (showAllLanguages) CloudVoice.all() else CloudVoice.all().filter { it.speaks(language) }
            val sys = SystemVoice.Engine.voices()
                .let { list -> if (showAllLanguages) list else list.filter { it.speaks(language) } }
                .sortedWith(compareByDescending<SystemVoice> { it.isSystemDefault }.thenByDescending { it.isOffline })
            miliVoices = mil
            pokkaVoices = pok
            neuTtsVoices = neu
            kokoroVoices = kok
            recommended = rec
            clonedCards = cCards
            designedCards = des
            cloudVoices = cld
            systemVoices = sys
        }
    }

    fun playPreview(v: BookVoice, key: String = v.id) {
        if (previewingId == key) {
            stopLocalPreview()
            return
        }
        stopLocalPreview()
        app.yuyue.speech.Session.pauseActivePlayback()
        previewingId = key
        if (v is SystemVoice) {
            previewLoading = false
            val started = v.preview(sampleText, language) {
                if (previewingId == key) {
                    previewingId = null
                    previewLoading = false
                }
            }
            if (!started && previewingId == key) {
                previewingId = null
                previewFailedKey = key
                previewError = t("试听暂不可用，请检查系统语音设置或稍后再试")
            }
            return
        }
        previewLoading = true
        previewJob = scope.launch {
            try {
                val s = withContext(Dispatchers.IO) { v.render(sampleText, language) }
                if (previewingId != key) return@launch
                if (s != null) {
                    previewLoading = false
                    val started = SystemVoice.Engine.preview(s) {
                        if (previewingId == key) {
                            previewingId = null
                            previewLoading = false
                        }
                    }
                    if (!started && previewingId == key) {
                        previewingId = null
                        previewFailedKey = key
                        previewError = t("试听暂不可用，请检查系统语音设置或稍后再试")
                    }
                } else if (previewingId == key) {
                    previewingId = null
                    previewLoading = false
                    previewFailedKey = key
                    previewError = t("试听暂不可用，请检查网络或稍后再试")
                }
            } catch (e: kotlinx.coroutines.CancellationException) {
                throw e
            } catch (e: Throwable) {
                if (previewingId == key) {
                    previewingId = null
                    previewLoading = false
                    previewFailedKey = key
                    previewError = (e as? CloudVoice.Failure)?.message?.ifBlank { null }
                        ?: (e as? SystemVoice.Failure)?.message?.ifBlank { null }
                        ?: t("试听暂不可用，请检查网络或稍后再试")
                }
            }
        }
    }

    fun previewStateOf(key: String): PreviewState = when {
        previewingId != key -> PreviewState.Idle
        previewLoading -> PreviewState.Loading
        else -> PreviewState.Playing
    }

    fun previewErrorOf(key: String): String? =
        if (previewFailedKey == key) previewError ?: t("试听暂不可用，请检查网络或稍后再试") else null

    val isFiltering = query.trim().isNotEmpty() || genderFilter != VoicePickerGenderFilter.ALL
    val fMili = remember(miliVoices, query, genderFilter) {
        miliVoices.filter { v ->
            VoicePickerCatalog.matchesVoice(listOf(v.id, v.name, v.summaryLine, "mili 米粒 mili-tts 双语 离线 offline"), v.spec.gender, query, genderFilter)
        }
    }
    val fPokka = remember(pokkaVoices, query, genderFilter) {
        pokkaVoices.filter { v ->
            VoicePickerCatalog.matchesVoice(
                listOf(v.id, v.name, v.summaryLine, v.spec.variety, "pokka 离线 offline", VoicePickerCatalog.accentKeywords(v.spec.variety)),
                v.spec.gender, query, genderFilter,
            )
        }
    }
    val fNeuTts = remember(neuTtsVoices, query, genderFilter) {
        neuTtsVoices.filter { v ->
            VoicePickerCatalog.matchesVoice(listOf(v.id, v.name, v.summaryLine, "neutts 离线 offline"), v.spec.gender, query, genderFilter)
        }
    }
    val fKokoro = remember(kokoroVoices, query, genderFilter) {
        kokoroVoices.filter { v ->
            VoicePickerCatalog.matchesVoice(listOf(v.id, v.name, v.summaryLine, "kokoro 离线 offline"), v.speaker.gender, query, genderFilter)
        }
    }
    val fCloned = remember(clonedCards, query, genderFilter) {
        clonedCards.filter { c ->
            VoicePickerCatalog.matchesVoice(listOf(c.id, c.name, "克隆 clone 我的"), c.gender, query, genderFilter)
        }
    }
    val fCloudByProvider = remember(cloudVoices, query, genderFilter) {
        CloudVoice.Provider.entries.mapNotNull { prov ->
            val list = cloudVoices.filter { v ->
                if (v.provider != prov) return@filter false
                val g = when (v.gender?.lowercase()) {
                    "female" -> CharacterGender.F
                    "male" -> CharacterGender.M
                    else -> CharacterGender.UNKNOWN
                }
                val lang = v.language.orEmpty()
                VoicePickerCatalog.matchesVoice(
                    listOf(v.id, v.name, lang, prov.title, prov.aliases, "云端 cloud", VoicePickerCatalog.accentKeywords(lang)),
                    g, query, genderFilter,
                )
            }
            if (list.isEmpty()) null else prov to list
        }
    }
    val fSystem = remember(systemVoices, query, genderFilter) {
        systemVoices.filter { v ->
            val loc = v.localeTag.orEmpty()
            VoicePickerCatalog.matchesVoice(
                listOf(v.id, v.name, loc, v.qualityName.orEmpty(), "system android 系统自带 系统语音 本机", VoicePickerCatalog.accentKeywords(loc)),
                v.inferredGender, query, genderFilter,
            )
        }
    }

    LaunchedEffect(fMili, fPokka, fNeuTts, fKokoro, fCloned, fCloudByProvider, fSystem, showCloneAction) {
        if (onCategoriesComputed != null) {
            val cats = buildList<Pair<VoicePickerCategory, Int>> {
                if (fMili.isNotEmpty()) add(VoicePickerCategory.Mili to fMili.size)
                if (fPokka.isNotEmpty()) add(VoicePickerCategory.Pokka to fPokka.size)
                if (fNeuTts.isNotEmpty()) add(VoicePickerCategory.NeuTts to fNeuTts.size)
                if (fKokoro.isNotEmpty()) add(VoicePickerCategory.Kokoro to fKokoro.size)
                if (fCloned.isNotEmpty()) add(VoicePickerCategory.Mine to fCloned.size)
                fCloudByProvider.forEach { (p, list) -> add(VoicePickerCategory.Cloud(p) to list.size) }
                if (fSystem.isNotEmpty()) add(VoicePickerCategory.System to fSystem.size)
            }
            onCategoriesComputed(cats, cats.sumOf { it.second })
        }
    }

    val hasFollowRow = roleName != null && onPickFollowNarrator != null && categoryFilter == null && !isFiltering
    val showMili = (categoryFilter == null || categoryFilter == VoicePickerCategory.Mili) &&
        ((fMili.isNotEmpty()) || (!isFiltering && (showAllLanguages || MiliModel.supportsLanguage(language)) && categoryFilter == null && miliVoices.isEmpty()))
    val showPokka = (categoryFilter == null || categoryFilter == VoicePickerCategory.Pokka) &&
        ((fPokka.isNotEmpty()) || (!isFiltering && (showAllLanguages || PokkaModel.supportsLanguage(language)) && !PokkaModel.deviceUnsupported && categoryFilter == null && pokkaVoices.isEmpty()))
    val showNeuTts = (categoryFilter == null || categoryFilter == VoicePickerCategory.NeuTts) &&
        ((fNeuTts.isNotEmpty()) || (!isFiltering && NeuTtsModel.supportsLanguage(language) && !NeuTtsModel.deviceUnsupported && categoryFilter == null && neuTtsVoices.isEmpty()))
    val showRecommended = (categoryFilter == null || categoryFilter == VoicePickerCategory.Kokoro) &&
        ((fKokoro.isNotEmpty()) || (!isFiltering && CardVoice.speaksLanguage(language) && categoryFilter == null && kokoroVoices.isEmpty()))
    val showMine = (categoryFilter == null || categoryFilter == VoicePickerCategory.Mine) &&
        (fCloned.isNotEmpty() || (!isFiltering && showCloneAction))
    val visibleCloud = fCloudByProvider.filter { (prov, _) ->
        categoryFilter == null || categoryFilter == VoicePickerCategory.Cloud(prov)
    }
    val showSystem = (categoryFilter == null || categoryFilter == VoicePickerCategory.System) &&
        (fSystem.isNotEmpty() || (!isFiltering && categoryFilter == null))

    val nothingShown = !hasFollowRow && !hasQuickAbove && !showMili && !showPokka && !showNeuTts && !showRecommended && !showMine && visibleCloud.isEmpty() && !showSystem
    if (nothingShown && onResetFilters != null) {
        VoicePickerEmptyState(onReset = onResetFilters)
        return
    }

    if (hasFollowRow) {
        val followKey = "__follow__"
        YYGroup(Modifier.padding(top = 4.dp)) {
            row {
                VoiceChoiceRow(
                    avatar = narratorVoice?.name?.take(1) ?: "旁",
                    title = followTitle ?: t("跟随旁白"),
                    badge = null,
                    badgeAccent = false,
                    subtitle = followSubtitle ?: t("现在旁白是%@，旁白换了%@也跟着换", narratorVoice?.name ?: "", roleName),
                    selected = selectedId == null,
                    previewState = if (narratorVoice != null) previewStateOf(followKey) else PreviewState.Idle,
                    error = previewErrorOf(followKey),
                    onPreview = narratorVoice?.let { nv -> { playPreview(nv, key = followKey) } },
                    onMore = null,
                    onClick = onPickFollowNarrator,
                )
            }
        }
    }

    // 1. 本机离线
    if (showMili) {
        MiliVoiceGroupSection(
            dataDir = dataDir,
            miliVoices = fMili,
            roleName = roleName,
            roles = roles,
            selectedId = selectedId,
            readyVoiceId = readyVoiceId,
            hasAboveSection = hasFollowRow || hasQuickAbove,
            previewStateOf = ::previewStateOf,
            previewErrorOf = ::previewErrorOf,
            onPreview = { playPreview(it) },
            onPickVoice = onPickVoice,
        )
    }

    if (showPokka) {
        PokkaVoiceGroupSection(
            dataDir = dataDir,
            language = language,
            pokkaVoices = fPokka,
            roleName = roleName,
            roles = roles,
            selectedId = selectedId,
            readyVoiceId = readyVoiceId,
            hasAboveSection = hasFollowRow || hasQuickAbove || showMili,
            previewStateOf = ::previewStateOf,
            previewErrorOf = ::previewErrorOf,
            onPreview = { playPreview(it) },
            onPickVoice = onPickVoice,
        )
    }

    if (showNeuTts) {
        NeuTtsVoiceGroupSection(
            dataDir = dataDir,
            language = language,
            neuTtsVoices = fNeuTts,
            roleName = roleName,
            roles = roles,
            selectedId = selectedId,
            readyVoiceId = readyVoiceId,
            hasAboveSection = hasFollowRow || hasQuickAbove || showMili || showPokka,
            previewStateOf = ::previewStateOf,
            previewErrorOf = ::previewErrorOf,
            onPreview = { playPreview(it) },
            onPickVoice = onPickVoice,
        )
    }

    if (showRecommended) {
        val defaultKokoroId = if (language.lowercase().startsWith("en")) "kokoro.af_maple" else "kokoro.zf_001"
        val primaryNarratorId = if (fKokoro.isNotEmpty()) defaultKokoroId else if (language.lowercase().startsWith("en")) "card.b.33" else "card.b.01"
        YYLabel(
            t("本机离线 · Kokoro"),
            if (fKokoro.isNotEmpty() || recommended.isNotEmpty()) t("跨端离线好声音") else null,
            top = if (!hasFollowRow && !hasQuickAbove && !showMili && !showPokka && !showNeuTts) 4.dp else YY.s(18),
        )
        YYGroup {
            when {
                KokoroModel.deviceUnsupported -> {
                    row {
                        Row(
                            Modifier.fillMaxWidth().padding(vertical = 10.dp),
                            verticalAlignment = Alignment.CenterVertically,
                        ) {
                            Text(t("当前设备内存不足，暂不支持离线语音，可使用云端「百度在线语音（免密钥）」"), fontSize = 12.sp, color = YY.c.t3)
                        }
                    }
                }
                fKokoro.isEmpty() && recommended.isEmpty() -> {
                    row {
                        Row(
                            Modifier.fillMaxWidth().padding(vertical = 10.dp),
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(10.dp),
                        ) {
                            when (kokoroState) {
                                is KokoroModel.State.Downloading -> {
                                    val pct = (kokoroState.progress * 100).roundToInt().coerceIn(0, 99)
                                    Column(Modifier.weight(1f)) {
                                        Text(t("正在准备离线语音 %lld%%", pct.toLong()), fontSize = 12.5.sp, fontWeight = FontWeight.Medium, color = YY.c.t1, style = YY.tnum)
                                        Text(t("跨端自然朗读 · 断网可用"), fontSize = 10.5.sp, color = YY.c.t3)
                                    }
                                    CircularProgressIndicator(Modifier.size(16.dp), strokeWidth = 2.dp, color = YY.tint.accent)
                                }
                                KokoroModel.State.Failed -> {
                                    Column(Modifier.weight(1f)) {
                                        Text(t("Kokoro 离线语音下载失败"), fontSize = 12.5.sp, fontWeight = FontWeight.Medium, color = YY.c.t1)
                                        Text(t("连上网再试一次"), fontSize = 10.5.sp, color = YY.c.t3)
                                    }
                                    YYButton(t("再试"), kind = ButtonKind.Main, size = ButtonSize.Small) {
                                        KokoroModel.startDownload(core, dataDir)
                                    }
                                }
                                else -> {
                                    Column(Modifier.weight(1f)) {
                                        Text(t("Kokoro 离线语音 · 125 MB"), fontSize = 12.5.sp, fontWeight = FontWeight.Medium, color = YY.c.t1)
                                        Text(t("跨端自然朗读 · 断网可用"), fontSize = 10.5.sp, color = YY.c.t3)
                                    }
                                    YYButton(t("下载"), kind = ButtonKind.Main, size = ButtonSize.Small) {
                                        KokoroModel.startDownload(core, dataDir)
                                    }
                                }
                            }
                        }
                    }
                }
                else -> {
                    for (kv in fKokoro) {
                        val used = roles.filter { it.voiceOverride == kv.id && it.name != roleName }.map { it.name }
                        val isReady = kv.id == readyVoiceId
                        val isDef = kv.id == primaryNarratorId
                        val badge = when {
                            isReady -> t("刚下好")
                            isDef -> t("默认旁白")
                            kv.speaker.narrator -> t("旁白")
                            else -> null
                        }
                        val sub = if (used.isNotEmpty()) {
                            t("%@在用", used.joinToString(t("、"))) + " · " + kv.summaryLine
                        } else {
                            kv.summaryLine
                        }
                        row {
                            VoiceChoiceRow(
                                avatar = kv.name.take(1).ifEmpty { "语" },
                                title = kv.name,
                                badge = badge,
                                badgeAccent = isReady || isDef,
                                subtitle = sub,
                                selected = selectedId == kv.id,
                                previewState = previewStateOf(kv.id),
                                error = previewErrorOf(kv.id),
                                onPreview = { playPreview(kv) },
                                onMore = null,
                                onClick = { onPickVoice(kv) },
                            )
                        }
                    }
                    for (card in recommended) {
                        val v = CardVoice(card)
                        val used = roles.filter { it.voiceOverride == card.id && it.name != roleName }.map { it.name }
                        val isReady = card.id == readyVoiceId
                        val badge = when {
                            isReady -> t("刚下好")
                            card.id == primaryNarratorId -> t("默认旁白")
                            card.narrator -> t("角色旁白")
                            else -> null
                        }
                        val sub = if (used.isNotEmpty()) {
                            t("%@在用", used.joinToString(t("、"))) + " · " + cardSummaryLine(card)
                        } else {
                            cardSummaryLine(card)
                        }
                        row {
                            VoiceChoiceRow(
                                avatar = card.name.take(1).ifEmpty { "声" },
                                title = card.name,
                                badge = badge,
                                badgeAccent = isReady || card.id == primaryNarratorId,
                                subtitle = sub,
                                selected = selectedId == card.id,
                                previewState = previewStateOf(card.id),
                                error = previewErrorOf(card.id),
                                onPreview = { playPreview(v) },
                                onMore = null,
                                onClick = { onPickVoice(v) },
                            )
                        }
                    }
                }
            }
        }
    }

    // 2. 我的
    if (showMine) {
        YYLabel(t("我的"), t("参考音色与克隆"), top = if (!hasFollowRow && !hasQuickAbove && !showPokka && !showNeuTts && !showRecommended) 4.dp else YY.s(18))
        YYGroup {
            for (card in fCloned) {
                val pokka = ClonedVoices.resolvePokkaVoice(card.id, card.name, card.lang)
                val eleven = ClonedVoices.find(card.id)?.takeIf { it.isReady }
                val v: BookVoice = pokka ?: eleven ?: CardVoice(card)
                val toneCount = card.clips.size
                val sub = when {
                    pokka != null -> t("Pokka 本地离线克隆")
                    eleven != null -> "ElevenLabs"
                    else -> t("参考音频已保存（%lld 档语气）· 连接 ElevenLabs 或生成 Pokka 本地音色后可朗读", toneCount.toLong())
                }
                row {
                    VoiceChoiceRow(
                        avatar = card.name.take(1).ifEmpty { t("我") },
                        title = card.name,
                        badge = if (pokka != null) t("离线克隆") else t("克隆"),
                        badgeAccent = pokka != null,
                        subtitle = sub,
                        selected = selectedId == card.id,
                        previewState = previewStateOf(card.id),
                        error = previewErrorOf(card.id),
                        onPreview = if (pokka != null || eleven != null) ({ playPreview(v) }) else null,
                        onMore = { onOpenDetail(card.id) },
                        onClick = { onPickVoice(v) },
                    )
                }
            }
            for (card in designedCards) {
                val v = CardVoice(card, bookID)
                val sub = if (!bookTitle.isNullOrEmpty()) {
                    t("为《%@》生成", bookTitle) + " · " + cardSummaryLine(card)
                } else {
                    cardSummaryLine(card)
                }
                row {
                    VoiceChoiceRow(
                        avatar = card.name.take(1).ifEmpty { t("角") },
                        title = card.name,
                        badge = t("本书角色"),
                        badgeAccent = false,
                        subtitle = sub,
                        selected = selectedId == card.id,
                        previewState = previewStateOf(card.id),
                        error = previewErrorOf(card.id),
                        onPreview = null,
                        onMore = null,
                        onClick = { onPickVoice(v) },
                    )
                }
            }
            if (showCloneAction && !isFiltering) {
                row {
                    Row(
                        Modifier
                            .fillMaxWidth()
                            .clickable { onOpenClone(null, null) }
                            .padding(vertical = 9.dp),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(10.dp),
                    ) {
                        Box(
                            Modifier
                                .size(28.dp)
                                .background(YY.tint.accentSoft, CircleShape),
                            contentAlignment = Alignment.Center,
                        ) {
                            Text("＋", fontSize = 14.sp, fontWeight = FontWeight.SemiBold, color = YY.tint.accent)
                        }
                        Column(Modifier.weight(1f)) {
                            Text(
                                t("克隆一个声音"),
                                fontSize = 12.5.sp,
                                fontWeight = FontWeight.SemiBold,
                                color = YY.tint.accent,
                            )
                            Text(
                                t("录 10 秒参考原声 · 保存音色卡或接 ElevenLabs 云端克隆"),
                                fontSize = 10.5.sp,
                                color = YY.c.t3,
                                maxLines = 1,
                                overflow = TextOverflow.Ellipsis,
                            )
                        }
                        Icon(Icons.chevronRight, null, tint = YY.c.t3, modifier = Modifier.size(12.dp))
                    }
                }
            }
        }
    }

    // 3. 云端（按服务商各自独立分组）
    visibleCloud.forEach { (provider, providerVoices) ->
        YYLabel("${provider.title} (${providerVoices.size})", provider.badge)
        YYGroup {
            for (v in providerVoices) {
                val used = roles.filter { it.voiceOverride == v.id && it.name != roleName }.map { it.name }
                val lang = v.language.orEmpty()
                val sub = when {
                    used.isNotEmpty() -> t("%@在用", used.joinToString(t("、")))
                    lang.isNotEmpty() -> lang
                    else -> t("云端")
                }
                row {
                    VoiceChoiceRow(
                        avatar = v.name.take(1).ifEmpty { "☁" },
                        title = v.name,
                        badge = lang.ifEmpty { null },
                        badgeAccent = false,
                        subtitle = sub,
                        selected = selectedId == v.id,
                        previewState = previewStateOf(v.id),
                        error = previewErrorOf(v.id),
                        onPreview = { playPreview(v) },
                        onMore = null,
                        onClick = { onPickVoice(v) },
                    )
                }
            }
        }
    }

    // 4. 系统自带
    if (showSystem) {
        YYLabel("${t("系统自带")} (${fSystem.size})", t("免下载 · 跟随本机系统语音"))
        YYGroup {
            for (v in fSystem) {
                val used = roles.filter { it.voiceOverride == v.id && it.name != roleName }.map { it.name }
                val sub = if (v.isSystemDefault) {
                    listOfNotNull(
                        if (used.isNotEmpty()) t("%@在用", used.joinToString(t("、"))) else null,
                        t("直接调用本机当前系统语音引擎"),
                        if (!v.isOffline) t("联网") else null,
                    ).joinToString(" · ")
                } else {
                    listOfNotNull(
                        if (used.isNotEmpty()) t("%@在用", used.joinToString(t("、"))) else null,
                        t("系统自带"),
                        if (!v.isOffline) t("联网") else null,
                    ).joinToString(" · ")
                }
                row {
                    VoiceChoiceRow(
                        avatar = if (v.isSystemDefault) t("系") else v.name.substringAfterLast(' ').take(1).ifEmpty { "A" },
                        title = v.name,
                        badge = if (v.isSystemDefault) (v.qualityName ?: t("系统默认")) else v.qualityName,
                        badgeAccent = false,
                        subtitle = sub,
                        selected = selectedId == v.id,
                        previewState = previewStateOf(v.id),
                        error = previewErrorOf(v.id),
                        onPreview = { playPreview(v) },
                        onMore = null,
                        onClick = { onPickVoice(v) },
                    )
                }
            }
            if (!isFiltering) {
                row {
                    Row(
                        Modifier
                            .fillMaxWidth()
                            .clickable { SystemVoice.Engine.openTtsSettings(context) }
                            .padding(vertical = 10.dp),
                        verticalAlignment = Alignment.CenterVertically,
                    ) {
                        Text(t("打开系统文字转语音设置"), fontSize = 12.sp, color = YY.tint.accent, modifier = Modifier.weight(1f))
                        Icon(Icons.chevronRight, null, tint = YY.c.t3, modifier = Modifier.size(12.dp))
                    }
                }
                if (systemVoices.isEmpty()) {
                    row {
                        Row(
                            Modifier
                                .fillMaxWidth()
                                .clickable { SystemVoice.Engine.openSettings(context) }
                                .padding(vertical = 10.dp),
                            verticalAlignment = Alignment.CenterVertically,
                        ) {
                            Text(t("下载系统文字转语音数据"), fontSize = 12.sp, color = YY.tint.accent, modifier = Modifier.weight(1f))
                            Icon(Icons.chevronRight, null, tint = YY.c.t3, modifier = Modifier.size(12.dp))
                        }
                    }
                }
            }
        }
    }
}

private enum class PreviewState { Idle, Loading, Playing }

@Composable
private fun VoiceChoiceRow(
    avatar: String,
    title: String,
    badge: String?,
    badgeAccent: Boolean,
    subtitle: String,
    selected: Boolean,
    previewState: PreviewState,
    error: String? = null,
    onPreview: (() -> Unit)?,
    onMore: (() -> Unit)?,
    onClick: () -> Unit,
) {
    Row(
        Modifier
            .fillMaxWidth()
            .padding(vertical = 8.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(9.dp),
    ) {
        Box(
            Modifier
                .size(28.dp)
                .clip(CircleShape)
                .background(if (selected || previewState != PreviewState.Idle) YY.tint.accentSoft else YY.c.inset)
                .then(if (onPreview != null) Modifier.clickable(onClick = onPreview) else Modifier),
            contentAlignment = Alignment.Center,
        ) {
            when {
                previewState == PreviewState.Loading -> {
                    CircularProgressIndicator(Modifier.size(12.dp), strokeWidth = 1.5.dp, color = YY.tint.accent)
                }
                previewState == PreviewState.Playing -> {
                    Icon(Icons.stop, t("停止试听"), tint = YY.tint.accent, modifier = Modifier.size(11.dp))
                }
                onPreview != null -> {
                    Icon(Icons.play, t("试听"), tint = if (selected) YY.tint.accent else YY.c.t2, modifier = Modifier.size(12.dp))
                }
                else -> {
                    Text(avatar, fontSize = 11.5.sp, fontWeight = FontWeight.SemiBold, color = if (selected) YY.tint.accent else YY.c.t2)
                }
            }
        }
        Column(
            Modifier
                .weight(1f)
                .clickable(onClick = onClick),
        ) {
            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(5.dp)) {
                Text(
                    title,
                    fontSize = 12.5.sp,
                    fontWeight = if (selected) FontWeight.SemiBold else FontWeight.Medium,
                    color = YY.c.t1,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                    modifier = Modifier.weight(1f, fill = false),
                )
                if (badge != null) {
                    Text(
                        badge,
                        fontSize = 9.5.sp,
                        fontWeight = if (badgeAccent) FontWeight.SemiBold else FontWeight.Medium,
                        color = if (badgeAccent) YY.tint.accent else YY.c.t2,
                        modifier = Modifier
                            .background(if (badgeAccent) YY.tint.accentSoft else YY.c.inset, RoundedCornerShape(4.dp))
                            .padding(horizontal = 5.dp, vertical = 1.dp),
                    )
                }
            }
            Text(subtitle, fontSize = 10.5.sp, color = YY.c.t3, maxLines = 1, overflow = TextOverflow.Ellipsis)
            if (error != null) {
                Text(
                    error,
                    fontSize = 10.sp,
                    color = YY.c.danger,
                    maxLines = 2,
                    overflow = TextOverflow.Ellipsis,
                    modifier = Modifier.padding(top = 2.dp),
                )
            }
        }
        if (selected) {
            Icon(Icons.check, null, tint = YY.tint.accent, modifier = Modifier.size(15.dp))
        }
        if (onMore != null) {
            Box(
                Modifier
                    .size(28.dp)
                    .clip(RoundedCornerShape(7.dp))
                    .clickable(onClick = onMore),
                contentAlignment = Alignment.Center,
            ) {
                Icon(Icons.more, t("卡的详情"), tint = YY.c.t3, modifier = Modifier.size(16.dp))
            }
        }
    }
}

private fun cardSummaryLine(card: VoiceCard): String {
    val g = when (card.gender) {
        CharacterGender.M -> t("男")
        CharacterGender.F -> t("女")
        CharacterGender.UNKNOWN -> null
    }
    val a = when (card.age) {
        CharacterAge.CHILD -> t("儿童")
        CharacterAge.TEEN -> t("少年")
        CharacterAge.YOUNG -> t("青年")
        CharacterAge.MIDDLE -> t("中年")
        CharacterAge.OLD -> t("老年")
        CharacterAge.UNKNOWN -> null
    }
    val tags = card.tags.takeIf { it.isNotEmpty() }?.joinToString(t("、"))
    return listOfNotNull(g, a, tags).joinToString(" · ").ifEmpty { card.lang }
}

private fun defaultSampleLine(language: String): String =
    if (language.lowercase().startsWith("en")) {
        "It was a quiet morning, and sunlight fell softly across the page."
    } else {
        "你好，我来给你读这本书。"
    }

/** Keeps preview text to a crisp single clause so on-device voice previews start quickly. */
internal fun previewSampleLine(raw: String?, language: String): String {
    val cleaned = raw?.trim().orEmpty()
    if (cleaned.isEmpty()) return defaultSampleLine(language)
    val isEn = language.lowercase().startsWith("en")
    val maxLen = if (isEn) 72 else 24
    if (cleaned.length <= maxLen) return cleaned
    val minCut = if (isEn) 24 else 8
    val breaks = charArrayOf('。', '！', '？', '；', '，', '.', '!', '?', ';', ',')
    val cut = cleaned.indexOfAny(breaks, startIndex = minCut)
    if (cut in minCut..maxLen) return cleaned.substring(0, cut + 1)
    return cleaned.take(maxLen)
}

@Composable
private fun MiliVoiceGroupSection(
    dataDir: File,
    miliVoices: List<MiliVoice>,
    roleName: String?,
    roles: List<CastCharacter>,
    selectedId: String?,
    readyVoiceId: String?,
    hasAboveSection: Boolean,
    previewStateOf: (String) -> PreviewState,
    previewErrorOf: (String) -> String?,
    onPreview: (BookVoice) -> Unit,
    onPickVoice: (BookVoice) -> Unit,
) {
    val st = MiliModel.state
    YYLabel(
        t("米粒离线语音"),
        if (miliVoices.isNotEmpty()) t("中英双语超轻量离线") else null,
        top = if (!hasAboveSection) 4.dp else YY.s(18),
    )
    YYGroup {
        if (miliVoices.isEmpty()) {
            row {
                Row(
                    Modifier.fillMaxWidth().padding(vertical = 10.dp),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(10.dp),
                ) {
                    when (st) {
                        is MiliModel.State.Downloading -> {
                            val pct = (st.progress * 100).roundToInt().coerceIn(0, 99)
                            Column(Modifier.weight(1f)) {
                                Text(t("正在下载米粒离线语音 %lld%%", pct.toLong()), fontSize = 12.5.sp, fontWeight = FontWeight.Medium, color = YY.c.t1, style = YY.tnum)
                                Text(t("中英双语 3 个音色 · 断网可用"), fontSize = 10.5.sp, color = YY.c.t3)
                            }
                            YYButton(t("取消"), kind = ButtonKind.Raised, size = ButtonSize.Small) {
                                MiliModel.cancelDownload()
                            }
                        }
                        MiliModel.State.Failed -> {
                            Column(Modifier.weight(1f)) {
                                Text(t("米粒离线语音下载失败"), fontSize = 12.5.sp, fontWeight = FontWeight.Medium, color = YY.c.t1)
                                Text(t("检查网络后重试"), fontSize = 10.5.sp, color = YY.c.t3)
                            }
                            YYButton(t("再试"), kind = ButtonKind.Main, size = ButtonSize.Small) {
                                MiliModel.startDownload(dataDir)
                            }
                        }
                        else -> {
                            Column(Modifier.weight(1f)) {
                                Text(t("米粒离线语音 · 约 8.5 MB"), fontSize = 12.5.sp, fontWeight = FontWeight.Medium, color = YY.c.t1)
                                Text(t("中英双语 3 个音色 · 含多音字与停顿模型"), fontSize = 10.5.sp, color = YY.c.t3)
                            }
                            YYButton(t("下载"), kind = ButtonKind.Main, size = ButtonSize.Small) {
                                MiliModel.startDownload(dataDir)
                            }
                        }
                    }
                }
            }
        } else {
            val primaryId = miliVoices.firstOrNull { it.spec.narrator }?.id ?: miliVoices.first().id
            for (mv in miliVoices) {
                val used = roles.filter { it.voiceOverride == mv.id && it.name != roleName }.map { it.name }
                val isReady = mv.id == readyVoiceId
                val isDef = mv.id == primaryId
                val badge = when {
                    isReady -> t("刚下好")
                    isDef -> t("默认旁白")
                    mv.spec.narrator -> t("旁白")
                    else -> null
                }
                val sub = if (used.isNotEmpty()) {
                    t("%@在用", used.joinToString(t("、"))) + " · " + mv.summaryLine
                } else {
                    mv.summaryLine
                }
                row {
                    VoiceChoiceRow(
                        avatar = mv.name.take(1).ifEmpty { "米" },
                        title = mv.name,
                        badge = badge,
                        badgeAccent = isReady || isDef,
                        subtitle = sub,
                        selected = selectedId == mv.id,
                        previewState = previewStateOf(mv.id),
                        error = previewErrorOf(mv.id),
                        onPreview = { onPreview(mv) },
                        onMore = null,
                        onClick = { onPickVoice(mv) },
                    )
                }
            }
        }
    }
}

@Composable
private fun PokkaVoiceGroupSection(
    dataDir: File,
    language: String,
    pokkaVoices: List<PokkaVoice>,
    roleName: String?,
    roles: List<CastCharacter>,
    selectedId: String?,
    readyVoiceId: String?,
    hasAboveSection: Boolean,
    previewStateOf: (String) -> PreviewState,
    previewErrorOf: (String) -> String?,
    onPreview: (BookVoice) -> Unit,
    onPickVoice: (BookVoice) -> Unit,
) {
    val targetTier = PokkaModel.requiredTierForLanguage(language)
    val st = PokkaModel.stateFor(targetTier)
    val activeTier = PokkaModel.activeTier(dataDir)
    val headerSub = when {
        pokkaVoices.isEmpty() -> null
        activeTier == PokkaTier.STANDARD -> t("25 语自然离线旁白")
        else -> t("15 语自然离线旁白")
    }
    YYLabel(
        t("Pokka 离线语音"),
        headerSub,
        top = if (!hasAboveSection) 4.dp else YY.s(18),
    )
    YYGroup {
        when {
            !PokkaModel.tierSupported(targetTier) || st is PokkaModel.State.Unsupported -> {
                row {
                    Row(Modifier.fillMaxWidth().padding(vertical = 10.dp), verticalAlignment = Alignment.CenterVertically) {
                        Text(t("当前设备内存不足，暂不支持该语种的 Pokka 标准版"), fontSize = 12.sp, color = YY.c.t3)
                    }
                }
            }
            pokkaVoices.isEmpty() -> {
                row {
                    Row(
                        Modifier.fillMaxWidth().padding(vertical = 10.dp),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(10.dp),
                    ) {
                        val subLine = if (targetTier == PokkaTier.STANDARD) {
                            t("25 语含粤语 · 断网可用")
                        } else {
                            t("15 语 30 音色 · 断网可用")
                        }
                        when (st) {
                            is PokkaModel.State.Downloading -> {
                                val pct = (st.progress * 100).roundToInt().coerceIn(0, 99)
                                Column(Modifier.weight(1f)) {
                                    Text(t("正在下载 Pokka 离线语音 %lld%%", pct.toLong()), fontSize = 12.5.sp, fontWeight = FontWeight.Medium, color = YY.c.t1, style = YY.tnum)
                                    Text(subLine, fontSize = 10.5.sp, color = YY.c.t3)
                                }
                                YYButton(t("取消"), kind = ButtonKind.Raised, size = ButtonSize.Small) {
                                    PokkaModel.cancelDownload(targetTier)
                                }
                            }
                            PokkaModel.State.Failed -> {
                                Column(Modifier.weight(1f)) {
                                    Text(t("Pokka 离线语音下载失败"), fontSize = 12.5.sp, fontWeight = FontWeight.Medium, color = YY.c.t1)
                                    Text(t("检查网络后重试"), fontSize = 10.5.sp, color = YY.c.t3)
                                }
                                YYButton(t("再试"), kind = ButtonKind.Main, size = ButtonSize.Small) {
                                    PokkaModel.startDownload(dataDir, targetTier)
                                }
                            }
                            else -> {
                                val title = if (targetTier == PokkaTier.STANDARD) {
                                    t("Pokka 标准版（含粤语）· 约 497 MB")
                                } else {
                                    t("Pokka 离线语音 · 约 162 MB")
                                }
                                Column(Modifier.weight(1f)) {
                                    Text(title, fontSize = 12.5.sp, fontWeight = FontWeight.Medium, color = YY.c.t1)
                                    Text(subLine, fontSize = 10.5.sp, color = YY.c.t3)
                                }
                                YYButton(t("下载"), kind = ButtonKind.Main, size = ButtonSize.Small) {
                                    PokkaModel.startDownload(dataDir, targetTier)
                                }
                            }
                        }
                    }
                }
            }
            else -> {
                val primaryId = pokkaVoices.firstOrNull { it.spec.narrator }?.id ?: pokkaVoices.first().id
                for (pv in pokkaVoices) {
                    val used = roles.filter { it.voiceOverride == pv.id && it.name != roleName }.map { it.name }
                    val isReady = pv.id == readyVoiceId
                    val isDef = pv.id == primaryId
                    val badge = when {
                        isReady -> t("刚下好")
                        isDef -> t("默认旁白")
                        pv.spec.narrator -> t("旁白")
                        else -> null
                    }
                    val sub = if (used.isNotEmpty()) {
                        t("%@在用", used.joinToString(t("、"))) + " · " + pv.summaryLine
                    } else {
                        pv.summaryLine
                    }
                    row {
                        VoiceChoiceRow(
                            avatar = pv.name.take(1).ifEmpty { "语" },
                            title = pv.name,
                            badge = badge,
                            badgeAccent = isReady || isDef,
                            subtitle = sub,
                            selected = selectedId == pv.id,
                            previewState = previewStateOf(pv.id),
                            error = previewErrorOf(pv.id),
                            onPreview = { onPreview(pv) },
                            onMore = null,
                            onClick = { onPickVoice(pv) },
                        )
                    }
                }
            }
        }
    }
}

@Composable
private fun NeuTtsVoiceGroupSection(
    dataDir: File,
    language: String,
    neuTtsVoices: List<NeuTtsVoice>,
    roleName: String?,
    roles: List<CastCharacter>,
    selectedId: String?,
    readyVoiceId: String?,
    hasAboveSection: Boolean,
    previewStateOf: (String) -> PreviewState,
    previewErrorOf: (String) -> String?,
    onPreview: (BookVoice) -> Unit,
    onPickVoice: (BookVoice) -> Unit,
) {
    val st = NeuTtsModel.state
    YYLabel(
        t("NeuTTS 离线语音"),
        if (neuTtsVoices.isNotEmpty()) t("9 语自然离线旁白") else null,
        top = if (!hasAboveSection) 4.dp else YY.s(18),
    )
    YYGroup {
        when {
            !NeuTtsModel.runtimeAvailable || st is NeuTtsModel.State.Unsupported -> {
                row {
                    Row(Modifier.fillMaxWidth().padding(vertical = 10.dp), verticalAlignment = Alignment.CenterVertically) {
                        Text(t("当前构建暂未内置 NeuTTS 原生推理库"), fontSize = 12.sp, color = YY.c.t3)
                    }
                }
            }
            neuTtsVoices.isEmpty() -> {
                row {
                    Row(
                        Modifier.fillMaxWidth().padding(vertical = 10.dp),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(10.dp),
                    ) {
                        when (st) {
                            is NeuTtsModel.State.Downloading -> {
                                val pct = (st.progress * 100).roundToInt().coerceIn(0, 99)
                                Column(Modifier.weight(1f)) {
                                    Text(t("正在下载 NeuTTS 离线语音 %lld%%", pct.toLong()), fontSize = 12.5.sp, fontWeight = FontWeight.Medium, color = YY.c.t1, style = YY.tnum)
                                    Text(t("9 语 22 音色 · 断网可用"), fontSize = 10.5.sp, color = YY.c.t3)
                                }
                                YYButton(t("取消"), kind = ButtonKind.Raised, size = ButtonSize.Small) {
                                    NeuTtsModel.cancelDownload()
                                }
                            }
                            NeuTtsModel.State.Failed -> {
                                Column(Modifier.weight(1f)) {
                                    Text(t("NeuTTS 离线语音下载失败"), fontSize = 12.5.sp, fontWeight = FontWeight.Medium, color = YY.c.t1)
                                    Text(t("检查网络后重试"), fontSize = 10.5.sp, color = YY.c.t3)
                                }
                                YYButton(t("再试"), kind = ButtonKind.Main, size = ButtonSize.Small) {
                                    NeuTtsModel.startDownload(dataDir)
                                }
                            }
                            else -> {
                                Column(Modifier.weight(1f)) {
                                    Text(t("NeuTTS 离线语音 · 67 MB"), fontSize = 12.5.sp, fontWeight = FontWeight.Medium, color = YY.c.t1)
                                    Text(t("9 语 22 音色 · 断网可用"), fontSize = 10.5.sp, color = YY.c.t3)
                                }
                                YYButton(t("下载"), kind = ButtonKind.Main, size = ButtonSize.Small) {
                                    NeuTtsModel.startDownload(dataDir)
                                }
                            }
                        }
                    }
                }
            }
            else -> {
                val primaryId = neuTtsVoices.firstOrNull { it.spec.narrator }?.id ?: neuTtsVoices.first().id
                for (nv in neuTtsVoices) {
                    val used = roles.filter { it.voiceOverride == nv.id && it.name != roleName }.map { it.name }
                    val isReady = nv.id == readyVoiceId
                    val isDef = nv.id == primaryId
                    val badge = when {
                        isReady -> t("刚下好")
                        isDef -> t("默认旁白")
                        nv.spec.narrator -> t("旁白")
                        else -> null
                    }
                    val sub = if (used.isNotEmpty()) {
                        t("%@在用", used.joinToString(t("、"))) + " · " + nv.summaryLine
                    } else {
                        nv.summaryLine
                    }
                    row {
                        VoiceChoiceRow(
                            avatar = nv.name.take(1).ifEmpty { "语" },
                            title = nv.name,
                            badge = badge,
                            badgeAccent = isReady || isDef,
                            subtitle = sub,
                            selected = selectedId == nv.id,
                            previewState = previewStateOf(nv.id),
                            error = previewErrorOf(nv.id),
                            onPreview = { onPreview(nv) },
                            onMore = null,
                            onClick = { onPickVoice(nv) },
                        )
                    }
                }
            }
        }
    }
}

