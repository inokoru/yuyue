package app.yuyue.reader

import androidx.compose.animation.animateColorAsState
import androidx.compose.animation.core.animateDpAsState
import androidx.compose.foundation.ExperimentalFoundationApi
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.combinedClickable
import androidx.compose.foundation.gestures.detectHorizontalDragGestures
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.defaultMinSize
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.Icon
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.Text
import androidx.compose.material3.rememberModalBottomSheetState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.shadow
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.selected
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.stateDescription
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import app.yuyue.design.Icons
import app.yuyue.design.SyncDialogSystemBars
import app.yuyue.design.YY
import app.yuyue.design.YYMotion
import app.yuyue.design.YYSheetDragHandle
import app.yuyue.design.pressable
import app.yuyue.design.rememberPref
import app.yuyue.library.Library
import app.yuyue.notes.NoteExportMenu
import app.yuyue.notes.NotedBook
import app.yuyue.t
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import uniffi.yuyue_core.BookFormat
import uniffi.yuyue_core.LayoutMode
import uniffi.yuyue_core.Paper
import uniffi.yuyue_core.TranslatePricingInfo
import uniffi.yuyue_core.translateProviderPricing
import uniffi.yuyue_core.translateSupportedLanguages
import kotlin.math.roundToInt

/**
 * The reader's top-right `···` quick control bottom sheet:
 * 1. Screen brightness light-bar with a slim "Follow System" micro-switch header + 3 quick paper cards
 * 2. 2×2 core stage (left: compact charcoal toggle switches for Focus & Bilingual; right: AI Companion & Book Notes)
 * 3. Page turn animation strip + sound toggle
 * 4. Bottom 3-card (4-card for TXT) bookstore tool row (Replace Rules, Export Notes, Book Info, Encoding)
 */
@OptIn(ExperimentalMaterial3Api::class, ExperimentalFoundationApi::class)
@Composable
fun ReaderMoreSheet(
    model: ReaderModel,
    openNotes: () -> Unit,
    openToolbarSettings: () -> Unit = {},
    openTranslateSettings: () -> Unit = {},
    dismiss: () -> Unit,
) {
    val dark = YY.dark
    val eink = EInk.on
    val resolved = PaperAppearance.resolve(model.settings)
    val format = model.detail?.summary?.format
    val isPdf = format == BookFormat.PDF
    val isTxt = format == BookFormat.TXT
    val toolbarConfig = rememberReaderToolbarConfig()
    val foldedDefaults = remember(toolbarConfig) { ReaderToolbarPrefs.foldedDefaults(toolbarConfig) }

    val context = androidx.compose.ui.platform.LocalContext.current
    val view = androidx.compose.ui.platform.LocalView.current
    var followSystem by rememberPref(ReaderBrightness.FOLLOW_KEY, true)
    var readerBrightness by rememberPref(ReaderBrightness.VALUE_KEY, 0.6f)
    var eyeCare by rememberPref(ReaderBrightness.EYE_CARE_KEY, false)
    var pageTurnRaw by rememberPref(PageTurnPrefs.KEY, PageTurn.SLIDE.key)
    val tapTurnZoneRaw by rememberPref(PageTurnPrefs.TAP_ZONE_KEY, TapTurnZone.HORIZONTAL.key)
    val tapTurnSwap by rememberPref(PageTurnPrefs.TAP_SWAP_KEY, false)
    var pageTurnSound by rememberPref(PageTurnPrefs.SOUND_KEY, false)
    var pageTurnSoundStyleRaw by rememberPref(PageTurnPrefs.SOUND_STYLE_KEY, PageTurnSoundStyle.SOFT_PAPER.key)
    var pageTurnHaptic by rememberPref(PageTurnPrefs.HAPTIC_KEY, false)
    var volumeKeys by rememberPref(PageTurnPrefs.VOLUME_KEYS_KEY, PageTurnPrefs.VOLUME_KEYS_DEFAULT)
    var activeRuleCount by remember(model.bookID) { mutableIntStateOf(0) }
    var activeColorRuleCount by remember(model.bookID) { mutableIntStateOf(0) }
    var exportMenuOpen by remember { mutableStateOf(false) }
    var dramaNotice by remember { mutableStateOf<app.yuyue.speech.DramaUnavailableFeature?>(null) }
    var timerOpen by remember { mutableStateOf(false) }
    var engineSubpageOpen by remember { mutableStateOf(false) }
    var languageSubpageOpen by remember { mutableStateOf(false) }
    var selectedEngine by rememberPref(TranslatePrefs.BILINGUAL_ENGINE, "auto")

    LaunchedEffect(model.bookID, isPdf) {
        if (!isPdf) {
            val counts = withContext(Dispatchers.IO) {
                runCatching {
                    val bookRules = model.core.replaceRules(model.bookID).count { it.enabled }
                    val sharedRules = model.core.replaceRules(null).count { it.enabled }
                    val bookColors = model.core.colorRules(model.bookID).count { it.enabled }
                    val sharedColors = model.core.colorRules(null).count { it.enabled }
                    (bookRules + sharedRules) to (bookColors + sharedColors)
                }.getOrDefault(0 to 0)
            }
            activeRuleCount = counts.first
            activeColorRuleCount = counts.second
        }
    }

    // Palette tuned to warm paper-and-ink clarity matching the finalized prototype.
    val sheetBg = if (eink) YY.c.bg else if (dark) Color(0xFF1C1D20) else Color(0xFFF4F1EA)
    val cardBg = if (eink) YY.c.bg else if (dark) Color(0xFF272930) else Color(0xFFFFFFFF)
    val insetBg = if (eink) YY.c.bg else if (dark) Color(0xFF2F3137) else Color(0xFFECE8DF)
    val recessedBg = if (eink) YY.c.bg else if (dark) Color(0xFF212227) else Color(0xFFE9E4DB)
    val lightTrackBg = if (eink) YY.c.inset else if (dark) Color(0xFF2C2E34) else Color(0xFFE8E3D8)
    val lightFillBg = if (eink) YY.c.card else if (dark) Color(0xFF3A3D45) else Color(0xFFFFFFFF)
    val borderColor = if (eink) YY.c.t1 else if (dark) Color.White.copy(alpha = 0.08f) else Color.Black.copy(alpha = 0.075f)
    val ink = if (eink) YY.c.t1 else if (dark) Color(0xFFEDEDEE) else Color(0xFF262523)
    val ink2 = if (eink) YY.c.t2 else if (dark) Color(0xFF9A9895) else Color(0xFF736E67)
    val switchOnTrack = if (eink) YY.c.t1 else if (dark) Color(0xFFE6E4DF) else Color(0xFF3B3936)
    val switchOnKnob = if (eink) YY.c.bg else if (dark) Color(0xFF1C1D20) else Color(0xFFFFFFFF)
    val switchOffTrack = if (eink) YY.c.line else if (dark) Color(0xFF363840) else Color(0xFFDDD8CE)
    val iconActiveBg = if (eink) YY.c.inset else if (dark) Color(0xFF343740) else Color(0xFFF0ECE4)
    val companionIconBg = if (eink) YY.c.inset else if (dark) Color(0xFF303137) else Color(0xFFF2EEE8)
    val companionIconFg = if (eink) YY.c.t1 else if (dark) Color(0xFFD1C4B2) else Color(0xFF6B5A46)
    val notesNumFg = if (eink) YY.c.t1 else if (dark) Color(0xFFE2E0DA) else Color(0xFF2F3339)

    ModalBottomSheet(
        onDismissRequest = dismiss,
        sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true),
        containerColor = sheetBg,
        scrimColor = if (eink) Color.Black.copy(alpha = 0.15f) else Color.Black.copy(alpha = 0.08f),
        shape = RoundedCornerShape(topStart = 26.dp, topEnd = 26.dp),
        dragHandle = { YYSheetDragHandle() },
    ) {
        SyncDialogSystemBars()
        Column(
            modifier = Modifier
                .fillMaxWidth()
                .verticalScroll(rememberScrollState())
                .navigationBarsPadding()
                .padding(horizontal = 16.dp)
                .padding(bottom = 18.dp),
            verticalArrangement = Arrangement.spacedBy(10.dp),
        ) {
            if (timerOpen) {
                ReaderTimerSubpage(
                    model = model,
                    initialTab = ReaderTimerTab.Rest,
                    backTitle = t("更多"),
                    onBack = { timerOpen = false },
                )
            } else if (languageSubpageOpen) {
                ReaderTranslateLanguageSubpage(
                    model = model,
                    selectedEngine = selectedEngine,
                    onSelectTargetLang = { code ->
                        model.selectTranslateTargetLang(code)
                        languageSubpageOpen = false
                    },
                    onBack = { languageSubpageOpen = false },
                    cardBg = cardBg,
                    borderColor = borderColor,
                    ink = ink,
                    ink2 = ink2,
                    eink = eink,
                )
            } else if (engineSubpageOpen) {
                ReaderTranslateEngineSubpage(
                    model = model,
                    selectedEngine = selectedEngine,
                    onSelectEngine = { id ->
                        selectedEngine = id
                        model.selectBilingualEngine(id)
                    },
                    onOpenLanguagePicker = { languageSubpageOpen = true },
                    onBack = { engineSubpageOpen = false },
                    onOpenSettings = {
                        dismiss()
                        openTranslateSettings()
                    },
                    cardBg = cardBg,
                    insetBg = insetBg,
                    borderColor = borderColor,
                    ink = ink,
                    ink2 = ink2,
                    eink = eink,
                )
            } else {
            // 0. Auto-surfaced folded defaults (搜索 / 书签) when removed from both top bar and thumb orb
            if (foldedDefaults.isNotEmpty()) {
                Row(
                    modifier = Modifier.fillMaxWidth(),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                ) {
                    Text(
                        t("已收起"),
                        fontSize = 11.sp,
                        fontWeight = FontWeight.Medium,
                        color = ink2,
                        modifier = Modifier.padding(start = 4.dp),
                    )
                    for (tool in foldedDefaults) {
                        val bookmarked = tool == ReaderTool.Bookmark && model.bookmarkHere != null
                        val chipShape = RoundedCornerShape(12.dp)
                        Row(
                            modifier = Modifier
                                .weight(1f)
                                .height(38.dp)
                                .clip(chipShape)
                                .background(cardBg)
                                .border(if (eink) 1.dp else 0.5.dp, borderColor, chipShape)
                                .pressable(scale = 0.96f, label = tool.title) {
                                    when (tool) {
                                        ReaderTool.Search -> {
                                            dismiss()
                                            model.chromeShown = false
                                            model.searchShown = true
                                        }
                                        ReaderTool.Bookmark -> {
                                            model.toggleBookmark()
                                        }
                                        else -> {}
                                    }
                                }
                                .padding(horizontal = 12.dp),
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(6.dp, Alignment.CenterHorizontally),
                        ) {
                            Icon(
                                imageVector = if (bookmarked) Icons.bookmark else tool.icon,
                                contentDescription = null,
                                tint = if (bookmarked && !eink) YY.tint.accent else ink,
                                modifier = Modifier.size(15.dp),
                            )
                            Text(
                                text = if (bookmarked) t("已加书签") else tool.title,
                                fontSize = 12.sp,
                                fontWeight = FontWeight.SemiBold,
                                color = if (bookmarked && !eink) YY.tint.accent else ink,
                                maxLines = 1,
                                overflow = TextOverflow.Ellipsis,
                            )
                        }
                    }
                }
            }

            // 1. Brightness micro-header + full-width luminous light-bar + 3 paper cards
            Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
                    Row(
                        modifier = Modifier.fillMaxWidth().padding(horizontal = 4.dp),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.SpaceBetween,
                    ) {
                        Text(
                            t("屏幕亮度"),
                            fontSize = 11.sp,
                            fontWeight = FontWeight.Medium,
                            color = ink2,
                        )
                        Row(
                            modifier = Modifier
                                .clip(RoundedCornerShape(10.dp))
                                .clickable(role = Role.Switch) { followSystem = !followSystem }
                                .padding(vertical = 2.dp),
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(6.dp),
                        ) {
                            Text(
                                t("跟随系统"),
                                fontSize = 11.sp,
                                fontWeight = FontWeight.Medium,
                                color = if (followSystem) ink else ink2,
                            )
                            MoreMiniSwitch(
                                checked = followSystem,
                                onTrack = switchOnTrack,
                                onKnob = switchOnKnob,
                                offTrack = switchOffTrack,
                            )
                        }
                    }

                    // Full-width 48dp horizontal touch-bar (drag or tap anywhere; zero conflict with sheet swipe)
                    val displayFraction = (if (followSystem) 0.78f else readerBrightness).coerceIn(0.05f, 1f)
                    val pct = (readerBrightness.coerceIn(0.05f, 1f) * 100f).roundToInt()
                    BoxWithConstraints(
                        modifier = Modifier
                            .fillMaxWidth()
                            .height(48.dp)
                            .clip(RoundedCornerShape(16.dp))
                            .background(lightTrackBg)
                            .border(if (eink) 1.dp else 0.5.dp, borderColor, RoundedCornerShape(16.dp))
                            .semantics {
                                contentDescription = t("屏幕亮度")
                                stateDescription = if (followSystem) t("跟随系统") else "$pct%"
                            }
                            .pointerInput(Unit) {
                                detectTapGestures { offset ->
                                    val ratio = (offset.x / size.width.coerceAtLeast(1)).coerceIn(0f, 1f)
                                    followSystem = false
                                    readerBrightness = (0.05f + ratio * 0.95f).coerceIn(0.05f, 1f)
                                }
                            }
                            .pointerInput(Unit) {
                                detectHorizontalDragGestures { change, _ ->
                                    change.consume()
                                    val ratio = (change.position.x / size.width.coerceAtLeast(1)).coerceIn(0f, 1f)
                                    followSystem = false
                                    readerBrightness = (0.05f + ratio * 0.95f).coerceIn(0.05f, 1f)
                                }
                            },
                    ) {
                        val innerWidth = (maxWidth - 4.dp).coerceAtLeast(0.dp)
                        Box(
                            modifier = Modifier
                                .padding(2.dp)
                                .fillMaxHeight()
                                .width((innerWidth * displayFraction).coerceAtLeast(20.dp))
                                .alpha(if (followSystem) 0.58f else 0.96f)
                                .shadow(if (eink) 0.dp else 1.dp, RoundedCornerShape(13.dp))
                                .clip(RoundedCornerShape(13.dp))
                                .background(lightFillBg),
                        )
                        Row(
                            modifier = Modifier.align(Alignment.CenterStart).padding(horizontal = 14.dp),
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(8.dp),
                        ) {
                            Icon(Icons.appearance, null, tint = ink2, modifier = Modifier.size(16.dp))
                            Text(
                                if (followSystem) t("跟随系统") else "$pct%",
                                fontSize = 12.sp,
                                fontWeight = FontWeight.SemiBold,
                                color = ink,
                                style = YY.tnum,
                            )
                        }
                    }
                }

                // Day / Night Polarity Toggle (preserves the user's chosen day/night paper in Aa, hidden in E-Ink)
                if (!eink) {
                    val isDark = resolved.isDark
                    Row(
                        modifier = Modifier.fillMaxWidth(),
                        horizontalArrangement = Arrangement.spacedBy(8.dp),
                    ) {
                        val items = listOf(
                            Triple(t("日间"), Icons.appearance, false),
                            Triple(t("夜间"), Icons.moon, true),
                        )
                        items.forEach { (label, icon, wantDark) ->
                            val selected = isDark == wantDark
                            val shape = RoundedCornerShape(14.dp)
                            Row(
                                modifier = Modifier
                                    .weight(1f)
                                    .height(42.dp)
                                    .then(
                                        if (selected) Modifier.shadow(4.dp, shape, ambientColor = Color.Black.copy(alpha = 0.08f), spotColor = Color.Black.copy(alpha = 0.10f))
                                        else Modifier
                                    )
                                    .clip(shape)
                                    .background(if (selected) cardBg else recessedBg)
                                    .border(0.5.dp, if (selected) borderColor else Color.Transparent, shape)
                                    .semantics { this.selected = selected }
                                    .pressable(scale = 0.96f, label = label) {
                                        if (isDark != wantDark) {
                                            PaperAppearance.togglePolarity(model.settings) { model.update(it) }
                                        }
                                    },
                                verticalAlignment = Alignment.CenterVertically,
                                horizontalArrangement = Arrangement.spacedBy(7.dp, Alignment.CenterHorizontally),
                            ) {
                                Icon(
                                    icon,
                                    contentDescription = null,
                                    tint = if (selected) ink else ink2,
                                    modifier = Modifier.size(16.dp),
                                )
                                Text(
                                    label,
                                    fontSize = 12.5.sp,
                                    fontWeight = FontWeight.SemiBold,
                                    color = if (selected) ink else ink2,
                                    maxLines = 1,
                                    overflow = TextOverflow.Ellipsis,
                                )
                            }
                        }
                    }
                }

                // Compact 2-column row: Eye-Care Warmth (when !eink) + Unified Timer
                Row(
                    modifier = Modifier.fillMaxWidth(),
                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                ) {
                    if (!eink) {
                        val eyeShape = RoundedCornerShape(16.dp)
                        Row(
                            modifier = Modifier
                                .weight(1f)
                                .height(52.dp)
                                .clip(eyeShape)
                                .background(cardBg)
                                .border(0.5.dp, borderColor, eyeShape)
                                .pressable(scale = 0.97f, role = Role.Switch, label = t("护眼柔光")) {
                                    eyeCare = !eyeCare
                                }
                                .padding(horizontal = 10.dp),
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(7.dp),
                        ) {
                            Box(
                                Modifier
                                    .size(28.dp)
                                    .clip(RoundedCornerShape(8.dp))
                                    .background(if (eyeCare) iconActiveBg else insetBg),
                                contentAlignment = Alignment.Center,
                            ) {
                                Icon(Icons.eye, null, tint = if (eyeCare) ink else ink2, modifier = Modifier.size(15.dp))
                            }
                            Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(1.dp)) {
                                Text(
                                    t("护眼柔光"),
                                    fontSize = 12.sp,
                                    fontWeight = FontWeight.SemiBold,
                                    color = ink,
                                    maxLines = 1,
                                    overflow = TextOverflow.Ellipsis,
                                )
                                Text(
                                    if (eyeCare) t("已开启") else t("暖色滤蓝光"),
                                    fontSize = 10.5.sp,
                                    color = ink2,
                                    maxLines = 1,
                                    overflow = TextOverflow.Ellipsis,
                                )
                            }
                            MoreMiniSwitch(
                                checked = eyeCare,
                                onTrack = switchOnTrack,
                                onKnob = switchOnKnob,
                                offTrack = switchOffTrack,
                            )
                        }
                    }

                    val timerShape = RoundedCornerShape(16.dp)
                    val timerActive = ReaderTimerSummary.isAnyActive(model.player)
                    val activeInk = if (eink) ink else YY.tint.accent
                    Row(
                        modifier = Modifier
                            .weight(1f)
                            .height(52.dp)
                            .clip(timerShape)
                            .background(cardBg)
                            .border(if (eink) 1.dp else 0.5.dp, borderColor, timerShape)
                            .pressable(scale = 0.97f, label = t("定时")) {
                                timerOpen = true
                            }
                            .padding(horizontal = 10.dp),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(8.dp),
                    ) {
                        Box(
                            Modifier
                                .size(28.dp)
                                .clip(RoundedCornerShape(8.dp))
                                .background(if (timerActive && !eink) YY.tint.accentSoft else insetBg),
                            contentAlignment = Alignment.Center,
                        ) {
                            Icon(Icons.clock, null, tint = if (timerActive) activeInk else ink2, modifier = Modifier.size(15.dp))
                        }
                        Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(1.dp)) {
                            Text(
                                t("定时"),
                                fontSize = 12.sp,
                                fontWeight = FontWeight.SemiBold,
                                color = ink,
                                maxLines = 1,
                                overflow = TextOverflow.Ellipsis,
                            )
                            Text(
                                if (timerActive) ReaderTimerSummary.unifiedDetail(model.player) else t("睡眠 · 休息"),
                                fontSize = 10.5.sp,
                                fontWeight = if (timerActive) FontWeight.SemiBold else FontWeight.Normal,
                                color = if (timerActive) activeInk else ink2,
                                style = YY.tnum,
                                maxLines = 1,
                                overflow = TextOverflow.Ellipsis,
                            )
                        }
                        Icon(
                            Icons.chevronRight,
                            contentDescription = null,
                            tint = ink2,
                            modifier = Modifier.size(12.dp),
                        )
                    }
                }
            }

            // 2. Core Switches (Focus Reading + Dialogue Bubbles) & Action Entries (AI Companion + Book Notes)
            Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                // Row 1: Reading Mode Switches
                Row(
                    modifier = Modifier.fillMaxWidth(),
                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                ) {
                    val focusShape = RoundedCornerShape(16.dp)
                    Row(
                        modifier = Modifier
                            .weight(1f)
                            .height(54.dp)
                            .clip(focusShape)
                            .background(cardBg)
                            .border(if (eink) 1.dp else 0.5.dp, borderColor, focusShape)
                            .combinedClickable(
                                onClick = {
                                    model.chromeShown = false
                                    model.immersive = !model.immersive
                                },
                                onLongClick = {
                                    dismiss()
                                    model.immersiveShown = true
                                },
                            )
                            .padding(horizontal = 11.dp),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(8.dp),
                    ) {
                        Box(
                            Modifier
                                .size(28.dp)
                                .clip(RoundedCornerShape(8.dp))
                                .background(if (model.immersive) iconActiveBg else insetBg),
                            contentAlignment = Alignment.Center,
                        ) {
                            Icon(Icons.viewfinder, null, tint = if (model.immersive) ink else ink2, modifier = Modifier.size(15.dp))
                        }
                        Column(Modifier.weight(1f)) {
                            Text(t("沉浸阅读"), fontSize = 12.sp, fontWeight = FontWeight.SemiBold, color = ink, maxLines = 1, overflow = TextOverflow.Ellipsis)
                            Text(
                                if (model.immersive) t("已开启") else t("无打扰模式"),
                                fontSize = 10.5.sp,
                                color = ink2,
                                maxLines = 1,
                                overflow = TextOverflow.Ellipsis,
                            )
                        }
                        MoreMiniSwitch(
                            checked = model.immersive,
                            onTrack = switchOnTrack,
                            onKnob = switchOnKnob,
                            offTrack = switchOffTrack,
                        )
                    }

                    if (model.hasDialogue) {
                        val bubblesOn = !app.yuyue.speech.DramaSynth.TEMPORARILY_UNAVAILABLE && model.bubbles
                        val bubbleShape = RoundedCornerShape(16.dp)
                        Row(
                            modifier = Modifier
                                .weight(1f)
                                .height(54.dp)
                                .clip(bubbleShape)
                                .background(cardBg)
                                .border(if (eink) 1.dp else 0.5.dp, borderColor, bubbleShape)
                                .clickable(role = Role.Switch) {
                                    if (app.yuyue.speech.DramaSynth.TEMPORARILY_UNAVAILABLE) {
                                        dramaNotice = app.yuyue.speech.DramaUnavailableFeature.Bubbles
                                    } else {
                                        model.bubbles = !model.bubbles
                                    }
                                }
                                .padding(horizontal = 11.dp),
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(8.dp),
                        ) {
                            Box(
                                Modifier
                                    .size(28.dp)
                                    .clip(RoundedCornerShape(8.dp))
                                    .background(if (bubblesOn) iconActiveBg else insetBg),
                                contentAlignment = Alignment.Center,
                            ) {
                                Icon(Icons.bubbles, null, tint = if (bubblesOn) ink else ink2, modifier = Modifier.size(15.dp))
                            }
                            Column(Modifier.weight(1f)) {
                                Text(t("对话气泡"), fontSize = 12.sp, fontWeight = FontWeight.SemiBold, color = ink, maxLines = 1, overflow = TextOverflow.Ellipsis)
                                Text(
                                    if (bubblesOn) t("已开启") else t("聊天气泡"),
                                    fontSize = 10.5.sp,
                                    color = ink2,
                                    maxLines = 1,
                                    overflow = TextOverflow.Ellipsis,
                                )
                            }
                            MoreMiniSwitch(
                                checked = bubblesOn,
                                onTrack = switchOnTrack,
                                onKnob = switchOnKnob,
                                offTrack = switchOffTrack,
                            )
                        }
                    }

                    if (model.chapterSummaries.isSupported && !model.hasDialogue) {
                        val summaryVersion = ChapterSummaryPrefs.version
                        val summaryOn = remember(summaryVersion) { ChapterSummaryPrefs.showAtTop }
                        val sumShape = RoundedCornerShape(16.dp)
                        Row(
                            modifier = Modifier
                                .weight(1f)
                                .height(54.dp)
                                .clip(sumShape)
                                .background(cardBg)
                                .border(if (eink) 1.dp else 0.5.dp, borderColor, sumShape)
                                .clickable(role = Role.Switch) {
                                    model.chapterSummaries.setShowAtTop(!summaryOn)
                                }
                                .padding(horizontal = 11.dp),
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(8.dp),
                        ) {
                            Box(
                                Modifier
                                    .size(28.dp)
                                    .clip(RoundedCornerShape(8.dp))
                                    .background(if (summaryOn) iconActiveBg else insetBg),
                                contentAlignment = Alignment.Center,
                            ) {
                                Icon(Icons.list, null, tint = if (summaryOn) ink else ink2, modifier = Modifier.size(15.dp))
                            }
                            Column(Modifier.weight(1f)) {
                                Text(t("章首摘要"), fontSize = 12.sp, fontWeight = FontWeight.SemiBold, color = ink, maxLines = 1, overflow = TextOverflow.Ellipsis)
                                Text(
                                    if (summaryOn) t("已开启") else t("章节开头"),
                                    fontSize = 10.5.sp,
                                    color = ink2,
                                    maxLines = 1,
                                    overflow = TextOverflow.Ellipsis,
                                )
                            }
                            MoreMiniSwitch(
                                checked = summaryOn,
                                onTrack = switchOnTrack,
                                onKnob = switchOnKnob,
                                offTrack = switchOffTrack,
                            )
                        }
                    }
                }

                if (model.chapterSummaries.isSupported && model.hasDialogue) {
                    val summaryVersion = ChapterSummaryPrefs.version
                    val summaryOn = remember(summaryVersion) { ChapterSummaryPrefs.showAtTop }
                    val sumShape = RoundedCornerShape(16.dp)
                    Row(
                        modifier = Modifier
                            .fillMaxWidth()
                            .height(50.dp)
                            .clip(sumShape)
                            .background(cardBg)
                            .border(if (eink) 1.dp else 0.5.dp, borderColor, sumShape)
                            .clickable(role = Role.Switch) {
                                model.chapterSummaries.setShowAtTop(!summaryOn)
                            }
                            .padding(horizontal = 12.dp),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(8.dp),
                    ) {
                        Box(
                            Modifier
                                .size(28.dp)
                                .clip(RoundedCornerShape(8.dp))
                                .background(if (summaryOn) iconActiveBg else insetBg),
                            contentAlignment = Alignment.Center,
                        ) {
                            Icon(Icons.list, null, tint = if (summaryOn) ink else ink2, modifier = Modifier.size(15.dp))
                        }
                        Column(Modifier.weight(1f)) {
                            Text(t("章首摘要"), fontSize = 12.sp, fontWeight = FontWeight.SemiBold, color = ink, maxLines = 1, overflow = TextOverflow.Ellipsis)
                            Text(
                                if (summaryOn) t("已开启") else t("章节开头"),
                                fontSize = 10.5.sp,
                                color = ink2,
                                maxLines = 1,
                                overflow = TextOverflow.Ellipsis,
                            )
                        }
                        MoreMiniSwitch(
                            checked = summaryOn,
                            onTrack = switchOnTrack,
                            onKnob = switchOnKnob,
                            offTrack = switchOffTrack,
                        )
                    }
                }

                // Row 2: Book Entries (AI Companion + Book Notes)
                Row(
                    modifier = Modifier.fillMaxWidth(),
                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                ) {
                    if (!isPdf) {
                        val compShape = RoundedCornerShape(16.dp)
                        Row(
                            modifier = Modifier
                                .weight(1f)
                                .height(54.dp)
                                .clip(compShape)
                                .background(cardBg)
                                .border(if (eink) 1.dp else 0.5.dp, borderColor, compShape)
                                .pressable(scale = 0.97f, label = t("AI 书伴")) {
                                    dismiss()
                                    model.chromeShown = false
                                    model.companionShown = true
                                }
                                .padding(horizontal = 11.dp),
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(9.dp),
                        ) {
                            Box(
                                Modifier
                                    .size(32.dp)
                                    .clip(RoundedCornerShape(11.dp))
                                    .background(companionIconBg),
                                contentAlignment = Alignment.Center,
                            ) {
                                Icon(Icons.sparkle, null, tint = companionIconFg, modifier = Modifier.size(16.dp))
                            }
                            Column(Modifier.weight(1f)) {
                                Text(t("AI 书伴"), fontSize = 12.sp, fontWeight = FontWeight.SemiBold, color = ink, maxLines = 1, overflow = TextOverflow.Ellipsis)
                                Text(t("总结 · 追问"), fontSize = 10.5.sp, color = ink2, maxLines = 1, overflow = TextOverflow.Ellipsis)
                            }
                        }
                    }

                    val notesShape = RoundedCornerShape(16.dp)
                    Row(
                        modifier = Modifier
                            .weight(1f)
                            .height(54.dp)
                            .clip(notesShape)
                            .background(cardBg)
                            .border(if (eink) 1.dp else 0.5.dp, borderColor, notesShape)
                            .pressable(scale = 0.97f, label = t("本书笔记")) {
                                dismiss()
                                openNotes()
                            }
                            .padding(horizontal = 13.dp),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.SpaceBetween,
                    ) {
                        Column(Modifier.weight(1f).padding(end = 6.dp)) {
                            Text(t("本书笔记"), fontSize = 12.sp, fontWeight = FontWeight.SemiBold, color = ink, maxLines = 1, overflow = TextOverflow.Ellipsis)
                            Text(t("划线与想法"), fontSize = 10.5.sp, color = ink2, maxLines = 1, overflow = TextOverflow.Ellipsis)
                        }
                        Text(
                            "${model.marks.size}",
                            fontFamily = YY.serif,
                            fontSize = 19.sp,
                            fontWeight = FontWeight.Bold,
                            color = notesNumFg,
                            style = YY.tnum,
                        )
                    }
                }
            }

            // 3. Translation 3-Mode Strip (原文 / 对照 / 仅译文) + Engine Subpage Trigger
            if (!isPdf && format != BookFormat.PODCAST) {
                val engineOptions = remember(model.core) { bilingualEngineOptions(model.core) }
                val activeEngine = engineOptions.firstOrNull { it.id == selectedEngine }
                val enginePinned = selectedEngine != "auto"
                val trStripShape = RoundedCornerShape(15.dp)
                Column(
                    modifier = Modifier
                        .fillMaxWidth()
                        .clip(trStripShape)
                        .background(cardBg)
                        .border(if (eink) 1.dp else 0.5.dp, borderColor, trStripShape),
                ) {
                    Row(
                        modifier = Modifier
                            .fillMaxWidth()
                            .height(44.dp)
                            .padding(horizontal = 8.dp),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(8.dp),
                    ) {
                        Text(
                            t("译文"),
                            fontSize = 12.sp,
                            fontWeight = FontWeight.Medium,
                            color = ink2,
                            modifier = Modifier.padding(start = 4.dp),
                        )
                        Row(
                            modifier = Modifier
                                .weight(1f)
                                .height(34.dp)
                                .clip(RoundedCornerShape(11.dp))
                                .background(insetBg)
                                .padding(3.dp),
                            horizontalArrangement = Arrangement.spacedBy(3.dp),
                        ) {
                            val modes = listOf(
                                TranslateMode.OFF to t("原文"),
                                TranslateMode.BILINGUAL to t("对照"),
                                TranslateMode.ONLY to t("仅译文"),
                            )
                            for ((mode, label) in modes) {
                                val on = model.translateMode == mode
                                val segShape = RoundedCornerShape(8.dp)
                                Box(
                                    modifier = Modifier
                                        .weight(1f)
                                        .fillMaxHeight()
                                        .then(if (on && !eink) Modifier.shadow(1.5.dp, segShape) else Modifier)
                                        .clip(segShape)
                                        .background(if (on) cardBg else Color.Transparent)
                                        .clickable { model.setTranslateMode(mode) },
                                    contentAlignment = Alignment.Center,
                                ) {
                                    Text(
                                        label,
                                        fontSize = 12.sp,
                                        fontWeight = if (on) FontWeight.SemiBold else FontWeight.Medium,
                                        color = if (on) ink else ink2,
                                        maxLines = 1,
                                        overflow = TextOverflow.Ellipsis,
                                    )
                                }
                            }
                        }

                        val btnShape = RoundedCornerShape(11.dp)
                        val btnHighlighted = enginePinned && !eink
                        Box(
                            modifier = Modifier
                                .size(width = 34.dp, height = 32.dp)
                                .clip(btnShape)
                                .background(if (btnHighlighted) YY.tint.accentSoft else insetBg)
                                .border(0.5.dp, if (btnHighlighted) YY.tint.accent.copy(alpha = 0.35f) else Color.Transparent, btnShape)
                                .pressable(scale = 0.92f, label = t("翻译引擎")) {
                                    engineSubpageOpen = true
                                },
                            contentAlignment = Alignment.Center,
                        ) {
                            val orb = activeEngine?.orb
                            if (orb != null) {
                                TranslateBrandOrb(orb, size = 16.dp)
                            } else {
                                Icon(
                                    Icons.settings,
                                    contentDescription = null,
                                    tint = if (btnHighlighted) YY.tint.accent else ink2,
                                    modifier = Modifier.size(15.dp),
                                )
                            }
                        }
                    }

                    val prog = model.translateProgress
                    if (prog != null) {
                        Box(Modifier.fillMaxWidth().padding(horizontal = 10.dp).height(0.5.dp).background(borderColor))
                        Row(
                            modifier = Modifier
                                .fillMaxWidth()
                                .padding(horizontal = 12.dp, vertical = 8.dp),
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(6.dp),
                        ) {
                            androidx.compose.material3.CircularProgressIndicator(
                                modifier = Modifier.size(13.dp),
                                strokeWidth = 1.6.dp,
                                color = if (eink) ink else YY.tint.accent,
                            )
                            Text(
                                if (prog.total > 0) {
                                    t("正在翻译为 %@ · %@ %lld/%lld", prog.targetLabel, prog.engineName, prog.completed, prog.total)
                                } else {
                                    t("正在翻译为 %@ · %@…", prog.targetLabel, prog.engineName)
                                },
                                fontSize = 11.sp,
                                fontWeight = FontWeight.Medium,
                                color = if (eink) ink else YY.tint.accent,
                                maxLines = 1,
                                overflow = TextOverflow.Ellipsis,
                                modifier = Modifier.weight(1f),
                            )
                            Text(
                                t("停止"),
                                fontSize = 11.sp,
                                fontWeight = FontWeight.Medium,
                                color = ink2,
                                modifier = Modifier
                                    .clickable { model.setTranslateMode(TranslateMode.OFF) }
                                    .padding(horizontal = 4.dp, vertical = 2.dp),
                            )
                        }
                    }
                }
            }

            // 4. Page Turn Strip + Tap Zone + Sound Style Picker (paginated)
            if (model.effectiveMode == LayoutMode.PAGINATED) {
                val currentTurn = PageTurn.of(pageTurnRaw)
                val currentTapZone = TapTurnZone.of(tapTurnZoneRaw)
                val stripShape = RoundedCornerShape(15.dp)
                Column(
                    modifier = Modifier
                        .fillMaxWidth()
                        .clip(stripShape)
                        .background(cardBg)
                        .border(0.5.dp, borderColor, stripShape),
                ) {
                    if (!eink) {
                        Row(
                            modifier = Modifier
                                .fillMaxWidth()
                                .height(46.dp)
                                .padding(horizontal = 8.dp),
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(8.dp),
                        ) {
                            Text(
                                t("翻页"),
                                fontSize = 12.sp,
                                fontWeight = FontWeight.Medium,
                                color = ink2,
                                modifier = Modifier.padding(start = 4.dp),
                            )
                            Row(
                                modifier = Modifier
                                    .weight(1f)
                                    .height(34.dp)
                                    .clip(RoundedCornerShape(11.dp))
                                    .background(insetBg)
                                    .padding(3.dp),
                                horizontalArrangement = Arrangement.spacedBy(3.dp),
                            ) {
                                val turns = listOf(
                                    PageTurn.SLIDE to t("滑动"),
                                    PageTurn.COVER to t("覆盖"),
                                    PageTurn.CURL to t("仿真"),
                                    PageTurn.NONE to t("无"),
                                )
                                for ((pt, label) in turns) {
                                    val on = currentTurn == pt
                                    val segShape = RoundedCornerShape(8.dp)
                                    Box(
                                        modifier = Modifier
                                            .weight(1f)
                                            .fillMaxHeight()
                                            .then(if (on) Modifier.shadow(1.5.dp, segShape) else Modifier)
                                            .clip(segShape)
                                            .background(if (on) cardBg else Color.Transparent)
                                            .clickable { pageTurnRaw = pt.key },
                                        contentAlignment = Alignment.Center,
                                    ) {
                                        Text(
                                            label,
                                            fontSize = 12.sp,
                                            fontWeight = if (on) FontWeight.SemiBold else FontWeight.Medium,
                                            color = if (on) ink else ink2,
                                            maxLines = 1,
                                            overflow = TextOverflow.Ellipsis,
                                        )
                                    }
                                }
                            }
                            val btnShape = RoundedCornerShape(11.dp)
                            Box(
                                modifier = Modifier
                                    .size(width = 34.dp, height = 32.dp)
                                    .clip(btnShape)
                                    .background(if (pageTurnHaptic) YY.tint.accentSoft else insetBg)
                                    .border(
                                        0.5.dp,
                                        if (pageTurnHaptic) YY.tint.accent.copy(alpha = 0.35f) else Color.Transparent,
                                        btnShape,
                                    )
                                    .pressable(scale = 0.92f, label = t("翻页轻震")) {
                                        val next = !pageTurnHaptic
                                        pageTurnHaptic = next
                                        if (next) {
                                            view.performHapticFeedback(android.view.HapticFeedbackConstants.CLOCK_TICK)
                                        }
                                    },
                                contentAlignment = Alignment.Center,
                            ) {
                                Icon(
                                    Icons.handTap,
                                    t("翻页轻震"),
                                    tint = if (pageTurnHaptic) YY.tint.accent else ink2,
                                    modifier = Modifier.size(15.dp),
                                )
                            }
                            Box(
                                modifier = Modifier
                                    .size(width = 34.dp, height = 32.dp)
                                    .clip(btnShape)
                                    .background(if (pageTurnSound) YY.tint.accentSoft else insetBg)
                                    .border(
                                        0.5.dp,
                                        if (pageTurnSound) YY.tint.accent.copy(alpha = 0.35f) else Color.Transparent,
                                        btnShape,
                                    )
                                    .pressable(scale = 0.92f, label = t("翻页音效")) {
                                        val next = !pageTurnSound
                                        pageTurnSound = next
                                        if (next) {
                                            PageTurnSound.previewSelection(context, pageTurnSoundStyleRaw)
                                        }
                                    },
                                contentAlignment = Alignment.Center,
                            ) {
                                Icon(
                                    if (pageTurnSound) Icons.speakerWave else Icons.speakerSlash,
                                    t("翻页音效"),
                                    tint = if (pageTurnSound) YY.tint.accent else ink2,
                                    modifier = Modifier.size(15.dp),
                                )
                            }
                        }
                        Box(
                            modifier = Modifier
                                .fillMaxWidth()
                                .padding(horizontal = 10.dp)
                                .height(0.5.dp)
                                .background(borderColor),
                        )
                    }
                    Row(
                        modifier = Modifier
                            .fillMaxWidth()
                            .height(44.dp)
                            .padding(horizontal = 8.dp),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(8.dp),
                    ) {
                        Text(
                            t("点击翻页"),
                            fontSize = 12.sp,
                            fontWeight = FontWeight.Medium,
                            color = ink2,
                            modifier = Modifier.padding(start = 4.dp),
                        )
                        Row(
                            modifier = Modifier
                                .weight(1f)
                                .height(32.dp)
                                .clip(RoundedCornerShape(10.dp))
                                .background(insetBg)
                                .padding(3.dp),
                            horizontalArrangement = Arrangement.spacedBy(3.dp),
                        ) {
                            val zones = listOf(
                                TapTurnZone.HORIZONTAL,
                                TapTurnZone.VERTICAL,
                                TapTurnZone.BOTH,
                            )
                            for (zone in zones) {
                                val on = currentTapZone == zone
                                val segShape = RoundedCornerShape(7.dp)
                                Box(
                                    modifier = Modifier
                                        .weight(1f)
                                        .fillMaxHeight()
                                        .then(if (on && !eink) Modifier.shadow(1.5.dp, segShape) else Modifier)
                                        .clip(segShape)
                                        .background(if (on) cardBg else Color.Transparent)
                                        .clickable { PageTurnPrefs.setTapZone(zone) },
                                    contentAlignment = Alignment.Center,
                                ) {
                                    Text(
                                        zone.title(),
                                        fontSize = 11.5.sp,
                                        fontWeight = if (on) FontWeight.SemiBold else FontWeight.Medium,
                                        color = if (on) ink else ink2,
                                        maxLines = 1,
                                        overflow = TextOverflow.Ellipsis,
                                    )
                                }
                            }
                        }
                    }
                    if (currentTapZone != TapTurnZone.VERTICAL) {
                        Box(
                            modifier = Modifier
                                .fillMaxWidth()
                                .padding(horizontal = 10.dp)
                                .height(0.5.dp)
                                .background(borderColor),
                        )
                        Row(
                            modifier = Modifier
                                .fillMaxWidth()
                                .clickable { PageTurnPrefs.setTapSwap(!tapTurnSwap) }
                                .padding(horizontal = 12.dp, vertical = 9.dp),
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(8.dp),
                        ) {
                            Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(1.dp)) {
                                Text(
                                    t("左右点击互换"),
                                    fontSize = 12.sp,
                                    fontWeight = FontWeight.Medium,
                                    color = ink,
                                    maxLines = 1,
                                    overflow = TextOverflow.Ellipsis,
                                )
                                Text(
                                    t("点击左侧翻到下一页，适合左手阅读"),
                                    fontSize = 10.sp,
                                    color = ink2,
                                    maxLines = 1,
                                    overflow = TextOverflow.Ellipsis,
                                )
                            }
                            MoreMiniSwitch(
                                checked = tapTurnSwap,
                                onTrack = switchOnTrack,
                                onKnob = switchOnKnob,
                                offTrack = switchOffTrack,
                            )
                        }
                    }
                    Box(
                        modifier = Modifier
                            .fillMaxWidth()
                            .padding(horizontal = 10.dp)
                            .height(0.5.dp)
                            .background(borderColor),
                    )
                    Row(
                        modifier = Modifier
                            .fillMaxWidth()
                            .clickable { volumeKeys = !volumeKeys }
                            .padding(horizontal = 12.dp, vertical = 9.dp),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(8.dp),
                    ) {
                        Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(1.dp)) {
                            Text(
                                t("音量键翻页"),
                                fontSize = 12.sp,
                                fontWeight = FontWeight.Medium,
                                color = ink,
                                maxLines = 1,
                                overflow = TextOverflow.Ellipsis,
                            )
                            Text(
                                t("按音量键翻页，朗读时自动恢复调音量"),
                                fontSize = 10.sp,
                                color = ink2,
                                maxLines = 1,
                                overflow = TextOverflow.Ellipsis,
                            )
                        }
                        MoreMiniSwitch(
                            checked = volumeKeys,
                            onTrack = switchOnTrack,
                            onKnob = switchOnKnob,
                            offTrack = switchOffTrack,
                        )
                    }
                    if (!eink && pageTurnSound) {
                        Box(
                            modifier = Modifier
                                .fillMaxWidth()
                                .padding(horizontal = 10.dp)
                                .height(0.5.dp)
                                .background(borderColor),
                        )
                        Column(
                            modifier = Modifier
                                .fillMaxWidth()
                                .padding(start = 10.dp, end = 10.dp, top = 8.dp, bottom = 10.dp),
                            verticalArrangement = Arrangement.spacedBy(7.dp),
                        ) {
                            Row(
                                modifier = Modifier.fillMaxWidth().padding(horizontal = 2.dp),
                                verticalAlignment = Alignment.CenterVertically,
                                horizontalArrangement = Arrangement.SpaceBetween,
                            ) {
                                Text(t("翻页音效"), fontSize = 11.sp, fontWeight = FontWeight.Medium, color = ink2)
                                Text(t("点按试听"), fontSize = 10.5.sp, color = ink2.copy(alpha = 0.8f))
                            }
                            PageTurnSoundStyleGrid(
                                selectedRaw = pageTurnSoundStyleRaw,
                                onSelectKey = { pageTurnSoundStyleRaw = it },
                                showSubtitle = false,
                                compact = false,
                                insetBg = insetBg,
                                ink = ink,
                                ink2 = ink2,
                                borderColor = borderColor,
                                eink = eink,
                            )
                        }
                    }
                }
            }

            // 4. Bottom 3-Card (4-Card for TXT) Bookstore Tool Footer
            val pctRead = (model.bookFraction * 100.0).roundToInt().coerceIn(0, 100)
            val formatName = when (format) {
                BookFormat.EPUB -> "EPUB"
                BookFormat.TXT -> "TXT"
                BookFormat.MARKDOWN -> "Markdown"
                BookFormat.PDF -> "PDF"
                else -> "BOOK"
            }
            Row(
                modifier = Modifier.fillMaxWidth(),
                horizontalArrangement = Arrangement.spacedBy(8.dp),
            ) {
                if (!isPdf) {
                    FooterToolCard(
                        icon = Icons.swapHoriz,
                        title = t("替换规则"),
                        subtitle = if (activeRuleCount > 0) t("%lld 条生效", activeRuleCount.toLong()) else t("去广告 · 读音"),
                        accent = false,
                        cardBg = cardBg,
                        insetBg = insetBg,
                        borderColor = borderColor,
                        ink = ink,
                        ink2 = ink2,
                        eink = eink,
                        modifier = Modifier.weight(1f),
                    ) {
                        dismiss()
                        model.rulesShown = true
                    }
                    FooterToolCard(
                        icon = Icons.dropHalffull,
                        title = t("着色规则"),
                        subtitle = if (activeColorRuleCount > 0) t("%lld 条生效", activeColorRuleCount.toLong()) else t("引号 · 词句"),
                        accent = false,
                        cardBg = cardBg,
                        insetBg = insetBg,
                        borderColor = borderColor,
                        ink = ink,
                        ink2 = ink2,
                        eink = eink,
                        modifier = Modifier.weight(1f),
                    ) {
                        dismiss()
                        model.colorRulesShown = true
                    }
                }

                // Export Notes card with anchored NoteExportMenu
                Box(Modifier.weight(1f)) {
                    FooterToolCard(
                        icon = Icons.share,
                        title = t("导出笔记"),
                        subtitle = t("MD · 分享"),
                        accent = true,
                        cardBg = cardBg,
                        insetBg = insetBg,
                        borderColor = borderColor,
                        ink = ink,
                        ink2 = ink2,
                        eink = eink,
                        modifier = Modifier.fillMaxWidth(),
                    ) {
                        if (model.marks.isEmpty()) {
                            dismiss()
                            model.show(Library.Toast(Library.Toast.Icon.Highlight, t("这本书还没有划线和想法"), t("选中文字点“划线”，就会出现在这里")))
                        } else {
                            exportMenuOpen = true
                        }
                    }
                    val summary = model.detail?.summary
                    val title = summary?.title ?: t("笔记")
                    val currentNoted: () -> List<NotedBook> = {
                        NotedBook.load(model.library, only = setOf(model.bookID))
                    }
                    NoteExportMenu(
                        library = model.library,
                        open = exportMenuOpen,
                        dismiss = { exportMenuOpen = false },
                        markdown = { NotedBook.markdown(currentNoted(), t("《%@》的笔记", title)) },
                        name = t("%@ 笔记.md", title),
                        books = currentNoted,
                        book = summary,
                    )
                }

                FooterToolCard(
                    icon = Icons.info,
                    title = t("书的信息"),
                    subtitle = "$formatName · $pctRead%",
                    accent = false,
                    cardBg = cardBg,
                    insetBg = insetBg,
                    borderColor = borderColor,
                    ink = ink,
                    ink2 = ink2,
                    eink = eink,
                    modifier = Modifier.weight(1f),
                ) {
                    dismiss()
                    model.flush(refreshShelf = true)
                    model.infoShown = true
                }

                if (isTxt) {
                    FooterToolCard(
                        icon = Icons.docSearch,
                        title = t("编码目录"),
                        subtitle = t("乱码 · 章节"),
                        accent = false,
                        cardBg = cardBg,
                        insetBg = insetBg,
                        borderColor = borderColor,
                        ink = ink,
                        ink2 = ink2,
                        eink = eink,
                        modifier = Modifier.weight(1f),
                    ) {
                        dismiss()
                        model.txtShown = true
                    }
                }
            }

            // 5. Customize reader toolbar entry
            val customShape = RoundedCornerShape(14.dp)
            Row(
                modifier = Modifier
                    .fillMaxWidth()
                    .height(44.dp)
                    .clip(customShape)
                    .background(cardBg)
                    .border(if (eink) 1.dp else 0.5.dp, borderColor, customShape)
                    .pressable(scale = 0.98f, label = t("自定义阅读栏")) {
                        dismiss()
                        openToolbarSettings()
                    }
                    .padding(horizontal = 12.dp),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(10.dp),
            ) {
                Icon(
                    Icons.general,
                    contentDescription = null,
                    tint = ink2,
                    modifier = Modifier.size(15.dp),
                )
                Text(
                    t("自定义阅读栏"),
                    fontSize = 12.5.sp,
                    fontWeight = FontWeight.SemiBold,
                    color = ink,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                    modifier = Modifier.weight(1f),
                )
                Text(
                    ReaderToolbarPrefs.summary(toolbarConfig),
                    fontSize = 11.sp,
                    color = ink2,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                )
                Icon(
                    Icons.chevronRight,
                    contentDescription = null,
                    tint = ink2,
                    modifier = Modifier.size(11.dp),
                )
            }
            }
        }
    }
    DramaUnavailableDialog(dramaNotice) { dramaNotice = null }
}

@Composable
private fun ReaderTranslateEngineSubpage(
    model: ReaderModel,
    selectedEngine: String,
    onSelectEngine: (String) -> Unit,
    onOpenLanguagePicker: () -> Unit,
    onBack: () -> Unit,
    onOpenSettings: () -> Unit,
    cardBg: Color,
    insetBg: Color,
    borderColor: Color,
    ink: Color,
    ink2: Color,
    eink: Boolean,
) {
    val providers = remember(model.core) { enabledTranslateProviders(model.core) }
    val langs = remember { translateSupportedLanguages() }
    val aiCfg = app.yuyue.companion.CompanionConfig.current
    val aiReady = aiCfg?.isReady == true
    val accent = if (eink) ink else YY.tint.accent

    val resolved = remember(model.isForeign, model.translateTargetLang, selectedEngine, aiReady, providers, langs) {
        model.resolvedBilingualTarget(providers = providers, langs = langs)
    }

    Column(verticalArrangement = Arrangement.spacedBy(12.dp)) {
        Box(modifier = Modifier.fillMaxWidth().height(32.dp)) {
            Row(
                modifier = Modifier
                    .align(Alignment.CenterStart)
                    .pressable(scale = 0.94f, label = t("更多"), onClick = onBack)
                    .padding(vertical = 4.dp),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(3.dp),
            ) {
                Icon(Icons.chevronLeft, null, tint = accent, modifier = Modifier.size(13.dp))
                Text(t("更多"), fontSize = 13.sp, fontWeight = FontWeight.Medium, color = accent)
            }
            Text(
                t("翻译引擎"),
                fontSize = 14.sp,
                fontWeight = FontWeight.SemiBold,
                color = ink,
                modifier = Modifier.align(Alignment.Center),
            )
            Text(
                t("管理"),
                fontSize = 13.sp,
                fontWeight = FontWeight.Medium,
                color = accent,
                modifier = Modifier
                    .align(Alignment.CenterEnd)
                    .pressable(scale = 0.94f, label = t("管理"), onClick = onOpenSettings)
                    .padding(vertical = 4.dp),
            )
        }

        val langCardShape = RoundedCornerShape(14.dp)
        val isCustomTarget = model.translateTargetLang != "auto"
        Row(
            modifier = Modifier
                .fillMaxWidth()
                .clip(langCardShape)
                .background(cardBg)
                .border(if (eink) 1.dp else 0.5.dp, borderColor, langCardShape)
                .pressable(scale = 0.98f, label = t("目标语言"), onClick = onOpenLanguagePicker)
                .padding(horizontal = 12.dp, vertical = 10.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(10.dp),
        ) {
            Icon(Icons.translate, null, tint = if (isCustomTarget) accent else ink2, modifier = Modifier.size(15.dp))
            Column(modifier = Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(1.5.dp)) {
                Text(t("目标语言"), fontSize = 12.5.sp, fontWeight = FontWeight.SemiBold, color = ink, maxLines = 1)
                Text(resolved.headerTitle, fontSize = 11.sp, color = ink2, maxLines = 1, overflow = TextOverflow.Ellipsis)
            }
            Text(
                resolved.activeLabel,
                fontSize = 12.sp,
                fontWeight = if (isCustomTarget) FontWeight.SemiBold else FontWeight.Normal,
                color = if (isCustomTarget) accent else ink2,
                maxLines = 1,
            )
            Icon(Icons.chevronRight, null, tint = ink2, modifier = Modifier.size(12.dp))
        }

        val listShape = RoundedCornerShape(16.dp)
        Column(
            modifier = Modifier
                .fillMaxWidth()
                .clip(listShape)
                .background(cardBg)
                .border(if (eink) 1.dp else 0.5.dp, borderColor, listShape),
        ) {
            TranslateEngineRow(
                orb = null,
                name = t("自动选择（免费优先）"),
                pricing = null,
                subtitle = if (!model.isForeign && aiReady) t("中文书优先书伴白话，外文按顺序调用免费引擎") else t("按顺序自动调用已启用的免费引擎"),
                selected = selectedEngine == "auto",
                accent = accent,
                insetBg = insetBg,
                ink = ink,
                ink2 = ink2,
                eink = eink,
                onClick = { onSelectEngine("auto") },
            )
            for (prov in providers) {
                Box(Modifier.fillMaxWidth().padding(start = 48.dp).height(0.5.dp).background(borderColor))
                TranslateEngineRow(
                    orb = TranslateOrbSource.of(prov.kind),
                    name = prov.name,
                    pricing = translateProviderPricing(prov.kind),
                    subtitle = providerSubtitle(prov),
                    selected = selectedEngine == prov.id,
                    accent = accent,
                    insetBg = insetBg,
                    ink = ink,
                    ink2 = ink2,
                    eink = eink,
                    onClick = { onSelectEngine(prov.id) },
                )
            }
            if (aiReady && aiCfg != null) {
                Box(Modifier.fillMaxWidth().padding(start = 48.dp).height(0.5.dp).background(borderColor))
                TranslateEngineRow(
                    orb = TranslateOrbSource.COMPANION_AI,
                    name = t("书伴 AI（%@）", aiCfg.provider.title),
                    pricing = null,
                    subtitle = t("支持文言译白话与文学精翻"),
                    selected = selectedEngine == "companion_ai",
                    accent = accent,
                    insetBg = insetBg,
                    ink = ink,
                    ink2 = ink2,
                    eink = eink,
                    onClick = { onSelectEngine("companion_ai") },
                )
            }
        }

        val manageShape = RoundedCornerShape(14.dp)
        Row(
            modifier = Modifier
                .fillMaxWidth()
                .height(44.dp)
                .clip(manageShape)
                .background(cardBg)
                .border(if (eink) 1.dp else 0.5.dp, borderColor, manageShape)
                .pressable(scale = 0.98f, label = t("管理翻译引擎与目标语言"), onClick = onOpenSettings)
                .padding(horizontal = 12.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(10.dp),
        ) {
            Icon(Icons.general, null, tint = ink2, modifier = Modifier.size(15.dp))
            Text(
                t("管理翻译引擎与目标语言"),
                fontSize = 12.5.sp,
                fontWeight = FontWeight.SemiBold,
                color = ink,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis,
                modifier = Modifier.weight(1f),
            )
            Icon(Icons.chevronRight, null, tint = ink2, modifier = Modifier.size(12.dp))
        }
    }
}

@Composable
private fun ReaderTranslateLanguageSubpage(
    model: ReaderModel,
    selectedEngine: String,
    onSelectTargetLang: (String) -> Unit,
    onBack: () -> Unit,
    cardBg: Color,
    borderColor: Color,
    ink: Color,
    ink2: Color,
    eink: Boolean,
) {
    val providers = remember(model.core) { enabledTranslateProviders(model.core) }
    val langs = remember { translateSupportedLanguages() }
    val aiReady = app.yuyue.companion.CompanionConfig.current?.isReady == true
    val canUseBaihua = !model.isForeign && aiReady
    val accent = if (eink) ink else YY.tint.accent
    val resolved = remember(model.isForeign, model.translateTargetLang, selectedEngine, aiReady, providers, langs) {
        model.resolvedBilingualTarget(providers = providers, langs = langs)
    }
    val current = model.translateTargetLang

    Column(verticalArrangement = Arrangement.spacedBy(12.dp)) {
        Box(modifier = Modifier.fillMaxWidth().height(32.dp)) {
            Row(
                modifier = Modifier
                    .align(Alignment.CenterStart)
                    .pressable(scale = 0.94f, label = t("翻译引擎"), onClick = onBack)
                    .padding(vertical = 4.dp),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(3.dp),
            ) {
                Icon(Icons.chevronLeft, null, tint = accent, modifier = Modifier.size(13.dp))
                Text(t("翻译引擎"), fontSize = 13.sp, fontWeight = FontWeight.Medium, color = accent)
            }
            Text(
                t("目标语言"),
                fontSize = 14.sp,
                fontWeight = FontWeight.SemiBold,
                color = ink,
                modifier = Modifier.align(Alignment.Center),
            )
        }

        val listShape = RoundedCornerShape(16.dp)
        Column(
            modifier = Modifier
                .fillMaxWidth()
                .clip(listShape)
                .background(cardBg)
                .border(if (eink) 1.dp else 0.5.dp, borderColor, listShape),
        ) {
            TranslateLangOptionRow(
                title = t("自动（跟随默认）"),
                subtitle = resolved.defaultLabel,
                selected = current == "auto",
                accent = accent,
                ink = ink,
                ink2 = ink2,
                onClick = { onSelectTargetLang("auto") },
            )
            if (canUseBaihua) {
                Box(Modifier.fillMaxWidth().padding(start = 14.dp).height(0.5.dp).background(borderColor))
                TranslateLangOptionRow(
                    title = t("现代白话文"),
                    subtitle = t("书伴 AI"),
                    selected = current == "zh-baihua",
                    accent = accent,
                    ink = ink,
                    ink2 = ink2,
                    onClick = { onSelectTargetLang("zh-baihua") },
                )
            }
            for (lang in langs) {
                Box(Modifier.fillMaxWidth().padding(start = 14.dp).height(0.5.dp).background(borderColor))
                TranslateLangOptionRow(
                    title = lang.nativeName,
                    subtitle = lang.displayName.takeIf { it != lang.nativeName },
                    selected = current == lang.code,
                    accent = accent,
                    ink = ink,
                    ink2 = ink2,
                    onClick = { onSelectTargetLang(lang.code) },
                )
            }
        }
    }
}

@Composable
private fun TranslateLangOptionRow(
    title: String,
    subtitle: String?,
    selected: Boolean,
    accent: Color,
    ink: Color,
    ink2: Color,
    onClick: () -> Unit,
) {
    Row(
        modifier = Modifier
            .fillMaxWidth()
            .defaultMinSize(minHeight = 42.dp)
            .clickable(onClick = onClick)
            .padding(horizontal = 14.dp, vertical = 10.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(8.dp),
    ) {
        Text(
            title,
            fontSize = 13.sp,
            fontWeight = if (selected) FontWeight.SemiBold else FontWeight.Normal,
            color = ink,
            maxLines = 1,
            overflow = TextOverflow.Ellipsis,
        )
        if (!subtitle.isNullOrEmpty()) {
            Text(
                subtitle,
                fontSize = 11.5.sp,
                color = ink2,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis,
            )
        }
        Spacer(Modifier.weight(1f))
        if (selected) {
            Icon(Icons.check, null, tint = accent, modifier = Modifier.size(13.dp))
        }
    }
}

@Composable
private fun TranslateEngineRow(
    orb: TranslateOrbSource?,
    name: String,
    pricing: TranslatePricingInfo?,
    subtitle: String,
    selected: Boolean,
    accent: Color,
    insetBg: Color,
    ink: Color,
    ink2: Color,
    eink: Boolean,
    onClick: () -> Unit,
) {
    Row(
        modifier = Modifier
            .fillMaxWidth()
            .clickable(onClick = onClick)
            .padding(horizontal = 12.dp, vertical = 10.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(10.dp),
    ) {
        if (orb != null) {
            TranslateBrandOrb(orb, size = 24.dp)
        } else {
            Box(
                modifier = Modifier
                    .size(24.dp)
                    .clip(CircleShape)
                    .background(if (selected && !eink) YY.tint.accentSoft else insetBg),
                contentAlignment = Alignment.Center,
            ) {
                Icon(Icons.sparkles, null, tint = if (selected) accent else ink2, modifier = Modifier.size(13.dp))
            }
        }
        Column(modifier = Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(5.dp)) {
                Text(
                    name,
                    fontSize = 12.5.sp,
                    fontWeight = if (selected) FontWeight.SemiBold else FontWeight.Medium,
                    color = ink,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                )
                if (pricing != null) {
                    TranslatePricingBadge(pricing, compact = true)
                }
            }
            Text(
                subtitle,
                fontSize = 10.5.sp,
                color = ink2,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis,
            )
        }
        Icon(
            if (selected) Icons.checkCircleFill else Icons.check,
            contentDescription = null,
            tint = if (selected) accent else Color.Transparent,
            modifier = Modifier.size(16.dp),
        )
    }
}

@Composable
private fun MoreMiniSwitch(
    checked: Boolean,
    onTrack: Color,
    onKnob: Color,
    offTrack: Color,
) {
    val track by animateColorAsState(if (checked) onTrack else offTrack, YYMotion.quick(), label = "miniTrack")
    val knobOffset by animateDpAsState(if (checked) 14.dp else 0.dp, YYMotion.quick(), label = "miniKnob")
    Box(
        modifier = Modifier
            .size(width = 34.dp, height = 20.dp)
            .clip(CircleShape)
            .background(track)
            .padding(2.dp),
        contentAlignment = Alignment.CenterStart,
    ) {
        Box(
            modifier = Modifier
                .offset(x = knobOffset)
                .size(16.dp)
                .shadow(1.dp, CircleShape)
                .clip(CircleShape)
                .background(if (checked) onKnob else Color.White),
        )
    }
}

@Composable
private fun FooterToolCard(
    icon: ImageVector,
    title: String,
    subtitle: String,
    accent: Boolean,
    cardBg: Color,
    insetBg: Color,
    borderColor: Color,
    ink: Color,
    ink2: Color,
    eink: Boolean,
    modifier: Modifier = Modifier,
    onClick: () -> Unit,
) {
    val shape = RoundedCornerShape(16.dp)
    Column(
        modifier = modifier
            .heightIn(min = 68.dp)
            .clip(shape)
            .background(cardBg)
            .border(if (eink) 1.dp else 0.5.dp, borderColor, shape)
            .pressable(scale = 0.96f, label = title, onClick = onClick)
            .padding(horizontal = 6.dp, vertical = 10.dp),
        horizontalAlignment = Alignment.CenterHorizontally,
        verticalArrangement = Arrangement.spacedBy(4.dp, Alignment.CenterVertically),
    ) {
        Box(
            modifier = Modifier
                .size(28.dp)
                .clip(CircleShape)
                .background(if (accent && !eink) YY.tint.accentSoft else insetBg),
            contentAlignment = Alignment.Center,
        ) {
            Icon(
                icon,
                null,
                tint = if (accent && !eink) YY.tint.accent else ink,
                modifier = Modifier.size(14.dp),
            )
        }
        Text(
            title,
            fontSize = 11.sp,
            fontWeight = FontWeight.SemiBold,
            color = ink,
            maxLines = 1,
            overflow = TextOverflow.Ellipsis,
        )
        Text(
            subtitle,
            fontSize = 10.sp,
            color = ink2,
            maxLines = 1,
            overflow = TextOverflow.Ellipsis,
        )
    }
}
