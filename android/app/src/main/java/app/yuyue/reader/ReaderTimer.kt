package app.yuyue.reader

import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.expandVertically
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.shrinkVertically
import androidx.compose.animation.animateColorAsState
import androidx.compose.animation.core.animateDpAsState
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.gestures.detectVerticalDragGestures
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.Icon
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.Text
import androidx.compose.material3.rememberModalBottomSheetState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.shadow
import androidx.compose.ui.focus.onFocusChanged
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.platform.LocalFocusManager
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.selected
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.IntOffset
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import app.yuyue.design.Icons
import app.yuyue.design.Prefs
import app.yuyue.design.SyncDialogSystemBars
import app.yuyue.design.YY
import app.yuyue.design.YYMotion
import app.yuyue.design.YYPaper
import app.yuyue.design.YYSheetDragHandle
import app.yuyue.design.YYSlider
import app.yuyue.design.pressable
import app.yuyue.speech.Player
import app.yuyue.t
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.delay
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import java.util.UUID
import kotlin.math.ceil
import kotlin.math.roundToInt

// MARK: - Pure Rest Reminder State Machine (Zero Android Dependencies, Unit-Tested)

data class RestReminderClock(
    val enabled: Boolean = false,
    val intervalMinutes: Int = DEFAULT_MINUTES,
    val skipDuringSleep: Boolean = true,
    val pauseAudioOnRemind: Boolean = true,
    val elapsedSeconds: Int = 0,
    val pausedSeconds: Int = 0,
    val bannerVisible: Boolean = false,
) {
    companion object {
        const val MIN_MINUTES = 5
        const val MAX_MINUTES = 180
        const val DEFAULT_MINUTES = 45
        const val SLIDER_MIN_MINUTES = 10
        const val SLIDER_MAX_MINUTES = 120
        const val SLIDER_STEP = 5
        val PRESETS = listOf(20, 30, 45, 60)
        const val IDLE_PAUSE_SECONDS = 180
        const val NATURAL_BREAK_RESET_SECONDS = 300
        const val SNOOZE_SECONDS = 600

        fun clampMinutes(raw: Int): Int = raw.coerceIn(MIN_MINUTES, MAX_MINUTES)
    }

    val intervalSeconds: Int get() = clampMinutes(intervalMinutes) * 60
    val remainingSeconds: Int get() = (intervalSeconds - elapsedSeconds).coerceAtLeast(0)
    val remainingMinutesCeil: Int get() = maxOf(1, ceil(remainingSeconds / 60.0).toInt())
    val elapsedMinutes: Int get() = (elapsedSeconds / 60).coerceAtLeast(0)
    val progress: Float
        get() = if (!enabled || intervalSeconds <= 0) 0f else (elapsedSeconds.toFloat() / intervalSeconds.toFloat()).coerceIn(0f, 1f)

    fun isPausedBySleep(isSleepArmed: Boolean): Boolean = enabled && skipDuringSleep && isSleepArmed

    fun withIntervalMinutes(raw: Int): RestReminderClock {
        val clamped = clampMinutes(raw)
        val limit = clamped * 60
        val nextElapsed = if (elapsedSeconds >= limit) maxOf(0, limit - 60) else elapsedSeconds
        return copy(intervalMinutes = clamped, elapsedSeconds = nextElapsed)
    }

    /** Returns the next state and whether this tick newly triggered the reminder banner. */
    fun tick(
        deltaSeconds: Int = 1,
        isActiveSession: Boolean,
        isForeground: Boolean,
        isListening: Boolean,
        isSleepArmed: Boolean,
        secondsSinceActivity: Int,
    ): Pair<RestReminderClock, Boolean> {
        if (deltaSeconds <= 0) return this to false
        if (!enabled) {
            return copy(bannerVisible = false, pausedSeconds = 0) to false
        }
        if (bannerVisible) return this to false

        val active = isActiveSession &&
            isForeground &&
            !isPausedBySleep(isSleepArmed) &&
            (isListening || secondsSinceActivity < IDLE_PAUSE_SECONDS)

        if (!active) {
            if (elapsedSeconds > 0) {
                val nextPaused = pausedSeconds + deltaSeconds
                return if (nextPaused >= NATURAL_BREAK_RESET_SECONDS) {
                    copy(elapsedSeconds = 0, pausedSeconds = 0) to false
                } else {
                    copy(pausedSeconds = nextPaused) to false
                }
            }
            return this to false
        }

        val nextElapsed = elapsedSeconds + deltaSeconds
        return if (nextElapsed >= intervalSeconds) {
            copy(elapsedSeconds = intervalSeconds, pausedSeconds = 0, bannerVisible = true) to true
        } else {
            copy(elapsedSeconds = nextElapsed, pausedSeconds = 0) to false
        }
    }

    fun snooze(): RestReminderClock {
        val snooze = minOf(SNOOZE_SECONDS, intervalSeconds)
        return copy(
            bannerVisible = false,
            pausedSeconds = 0,
            elapsedSeconds = (intervalSeconds - snooze).coerceAtLeast(0),
        )
    }

    fun acknowledge(): RestReminderClock = copy(bannerVisible = false, elapsedSeconds = 0, pausedSeconds = 0)

    fun reset(): RestReminderClock = copy(bannerVisible = false, elapsedSeconds = 0, pausedSeconds = 0)
}

// MARK: - App-Wide Persistent Manager

object RestReminderPrefs {
    const val ENABLED_KEY = "reader.rest.enabled"
    const val INTERVAL_KEY = "reader.rest.intervalMinutes"
    const val SKIP_DURING_SLEEP_KEY = "reader.rest.skipDuringSleep"
    const val PAUSE_AUDIO_KEY = "reader.rest.pauseAudio"
}

object RestReminderManager {
    data class SessionSnapshot(
        val isListening: Boolean,
        val isSleepArmed: Boolean,
        val pauseListening: () -> Unit,
    )

    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)
    private var loaded = false
    private var tickJob: Job? = null
    private var isForeground = true
    private var lastActivityMs = System.currentTimeMillis()
    private val sessions = linkedMapOf<UUID, () -> SessionSnapshot>()

    private var clockState by mutableStateOf(RestReminderClock())
    val clock: RestReminderClock
        get() {
            ensureLoaded()
            return clockState
        }

    var enabled: Boolean
        get() = clock.enabled
        set(value) {
            ensureLoaded()
            if (clockState.enabled == value) return
            clockState = if (value) clockState.copy(enabled = true) else clockState.copy(enabled = false).reset()
            if (Prefs.isReady) Prefs.set(RestReminderPrefs.ENABLED_KEY, value)
            lastActivityMs = System.currentTimeMillis()
            syncTicker()
        }

    var intervalMinutes: Int
        get() = clock.intervalMinutes
        set(value) {
            ensureLoaded()
            val clamped = RestReminderClock.clampMinutes(value)
            if (clockState.intervalMinutes == clamped) return
            clockState = clockState.withIntervalMinutes(clamped)
            if (Prefs.isReady) Prefs.set(RestReminderPrefs.INTERVAL_KEY, clamped)
        }

    var skipDuringSleep: Boolean
        get() = clock.skipDuringSleep
        set(value) {
            ensureLoaded()
            if (clockState.skipDuringSleep == value) return
            clockState = clockState.copy(skipDuringSleep = value)
            if (Prefs.isReady) Prefs.set(RestReminderPrefs.SKIP_DURING_SLEEP_KEY, value)
        }

    var pauseAudioOnRemind: Boolean
        get() = clock.pauseAudioOnRemind
        set(value) {
            ensureLoaded()
            if (clockState.pauseAudioOnRemind == value) return
            clockState = clockState.copy(pauseAudioOnRemind = value)
            if (Prefs.isReady) Prefs.set(RestReminderPrefs.PAUSE_AUDIO_KEY, value)
        }

    val bannerVisible: Boolean get() = clock.bannerVisible

    private fun ensureLoaded() {
        if (loaded || !Prefs.isReady) return
        loaded = true
        clockState = RestReminderClock(
            enabled = Prefs.bool(RestReminderPrefs.ENABLED_KEY, false),
            intervalMinutes = RestReminderClock.clampMinutes(
                Prefs.int(RestReminderPrefs.INTERVAL_KEY, RestReminderClock.DEFAULT_MINUTES),
            ),
            skipDuringSleep = Prefs.bool(RestReminderPrefs.SKIP_DURING_SLEEP_KEY, true),
            pauseAudioOnRemind = Prefs.bool(RestReminderPrefs.PAUSE_AUDIO_KEY, true),
        )
    }

    fun beginSession(id: UUID, provider: () -> SessionSnapshot) {
        ensureLoaded()
        sessions[id] = provider
        lastActivityMs = System.currentTimeMillis()
        syncTicker()
    }

    fun endSession(id: UUID) {
        sessions.remove(id)
        syncTicker()
    }

    fun recordActivity() {
        lastActivityMs = System.currentTimeMillis()
    }

    fun setForeground(foreground: Boolean) {
        isForeground = foreground
        if (foreground) lastActivityMs = System.currentTimeMillis()
    }

    fun snooze() {
        ensureLoaded()
        clockState = clockState.snooze()
        lastActivityMs = System.currentTimeMillis()
    }

    fun acknowledge() {
        ensureLoaded()
        clockState = clockState.acknowledge()
        lastActivityMs = System.currentTimeMillis()
    }

    fun resetTimer() {
        ensureLoaded()
        clockState = clockState.reset()
        lastActivityMs = System.currentTimeMillis()
    }

    private fun syncTicker() {
        val shouldRun = clockState.enabled && sessions.isNotEmpty()
        if (shouldRun && tickJob == null) {
            tickJob = scope.launch {
                while (isActive) {
                    delay(1000L)
                    handleTick()
                }
            }
        } else if (!shouldRun) {
            tickJob?.cancel()
            tickJob = null
        }
    }

    private fun handleTick() {
        val snapshots = sessions.values.map { it() }
        val anyListening = snapshots.any { it.isListening }
        val anySleep = snapshots.any { it.isSleepArmed }
        val idleSec = ((System.currentTimeMillis() - lastActivityMs) / 1000L).toInt().coerceAtLeast(0)
        val (next, triggered) = clockState.tick(
            deltaSeconds = 1,
            isActiveSession = sessions.isNotEmpty(),
            isForeground = isForeground,
            isListening = anyListening,
            isSleepArmed = anySleep,
            secondsSinceActivity = idleSec,
        )
        clockState = next
        if (triggered && next.pauseAudioOnRemind) {
            snapshots.filter { it.isListening }.forEach { it.pauseListening() }
        }
    }
}

// MARK: - Unified Summary & Formatting

enum class ReaderTimerTab { Sleep, Rest }

object ReaderTimerSummary {
    fun minutesRemaining(atMs: Long): Int = maxOf(1, ceil((atMs - System.currentTimeMillis()) / 60_000.0).toInt())

    fun sleepBadge(player: Player?): String? = when (val s = player?.sleep ?: Player.Sleep.Off) {
        Player.Sleep.Off -> null
        Player.Sleep.Sentence -> t("本句")
        Player.Sleep.Chapter -> t("本章")
        is Player.Sleep.Until -> t("%lld 分", minutesRemaining(s.at))
    }

    fun restBadge(isSleepArmed: Boolean): String? {
        val clock = RestReminderManager.clock
        if (!clock.enabled || clock.isPausedBySleep(isSleepArmed)) return null
        return t("%lld 分", clock.remainingMinutesCeil)
    }

    fun unifiedDetail(player: Player?): String {
        val sleepOn = (player?.sleep ?: Player.Sleep.Off) != Player.Sleep.Off
        val parts = mutableListOf<String>()
        sleepBadge(player)?.let { parts += t("睡眠 %@", it) }
        val clock = RestReminderManager.clock
        if (clock.enabled) {
            parts += if (clock.isPausedBySleep(sleepOn)) {
                t("休息已暂缓")
            } else {
                t("每 %lld 分休息", clock.intervalMinutes)
            }
        }
        return if (parts.isEmpty()) t("关") else parts.joinToString(" · ")
    }

    fun isAnyActive(player: Player?): Boolean =
        (player?.sleep ?: Player.Sleep.Off) != Player.Sleep.Off || RestReminderManager.enabled

    fun defaultTabForDirectOpen(player: Player?): ReaderTimerTab = when {
        (player?.sleep ?: Player.Sleep.Off) != Player.Sleep.Off -> ReaderTimerTab.Sleep
        RestReminderManager.enabled -> ReaderTimerTab.Rest
        else -> ReaderTimerTab.Sleep
    }
}

// MARK: - Unified Timer Subpage & Direct Sheet (Material 3 / Yuyue Native Styling)

private val SLEEP_PRESETS = listOf(15, 30, 60)

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun ReaderTimerSheet(
    model: ReaderModel,
    initialTab: ReaderTimerTab = ReaderTimerSummary.defaultTabForDirectOpen(model.player),
    dismiss: () -> Unit,
) {
    ModalBottomSheet(
        onDismissRequest = dismiss,
        sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true),
        containerColor = YY.c.card,
        dragHandle = { YYSheetDragHandle() },
    ) {
        SyncDialogSystemBars()
        Column(
            modifier = Modifier
                .fillMaxWidth()
                .verticalScroll(rememberScrollState())
                .navigationBarsPadding()
                .padding(horizontal = 16.dp)
                .padding(bottom = 24.dp),
        ) {
            ReaderTimerSubpage(
                model = model,
                initialTab = initialTab,
                backTitle = null,
                onBack = null,
            )
        }
    }
}

@Composable
fun ReaderTimerSubpage(
    model: ReaderModel,
    initialTab: ReaderTimerTab = ReaderTimerTab.Rest,
    backTitle: String? = null,
    onBack: (() -> Unit)? = null,
) {
    val player = model.player
    val clock = RestReminderManager.clock
    val sleepOn = (player?.sleep ?: Player.Sleep.Off) != Player.Sleep.Off

    var tab by remember(initialTab) { mutableStateOf(initialTab) }
    var sleepCustomOpen by remember { mutableStateOf(false) }
    val activeSleepUntil = player?.sleep as? Player.Sleep.Until
    val isCustomSleepSelected = activeSleepUntil != null && activeSleepUntil.minutes !in SLEEP_PRESETS
    var sleepCustomMinutes by remember {
        mutableStateOf(
            if (isCustomSleepSelected) RestReminderClock.clampMinutes(activeSleepUntil.minutes) else 45,
        )
    }
    var sleepInput by remember { mutableStateOf(sleepCustomMinutes.toString()) }
    var restInput by remember { mutableStateOf(clock.intervalMinutes.toString()) }
    var restFieldFocused by remember { mutableStateOf(false) }
    var sleepFieldFocused by remember { mutableStateOf(false) }

    LaunchedEffect(clock.intervalMinutes) {
        if (!restFieldFocused) restInput = clock.intervalMinutes.toString()
    }
    LaunchedEffect(sleepCustomMinutes) {
        if (!sleepFieldFocused) sleepInput = sleepCustomMinutes.toString()
    }

    Column(verticalArrangement = Arrangement.spacedBy(12.dp)) {
        // Header
        Box(Modifier.fillMaxWidth().heightIn(min = 32.dp), contentAlignment = Alignment.Center) {
            Text(t("定时"), fontSize = 14.sp, fontWeight = FontWeight.SemiBold, color = YY.c.t1)
            Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                if (backTitle != null && onBack != null) {
                    Row(
                        Modifier
                            .clickable(onClickLabel = backTitle, onClick = onBack)
                            .padding(vertical = 6.dp),
                        verticalAlignment = Alignment.CenterVertically,
                    ) {
                        Icon(Icons.chevronLeft, null, tint = YY.tint.accent, modifier = Modifier.size(16.dp))
                        Text(backTitle, fontSize = 13.sp, color = YY.tint.accent)
                    }
                }
                Spacer(Modifier.weight(1f))
                if (tab == ReaderTimerTab.Sleep && player != null && sleepOn) {
                    Text(
                        t("关闭"),
                        fontSize = 13.sp,
                        color = YY.tint.accent,
                        modifier = Modifier.clickable { player.sleep = Player.Sleep.Off }.padding(vertical = 6.dp),
                    )
                }
            }
        }

        // Sliding 2-segment bar
        TimerSegmentBar(
            tab = tab,
            sleepActive = sleepOn,
            restActive = clock.enabled,
            onSelect = { tab = it },
        )

        if (tab == ReaderTimerTab.Sleep) {
            SleepTimerTabContent(
                model = model,
                player = player,
                sleepCustomOpen = sleepCustomOpen,
                sleepCustomMinutes = sleepCustomMinutes,
                sleepInput = sleepInput,
                isCustomSleepSelected = isCustomSleepSelected,
                onToggleCustom = { sleepCustomOpen = !sleepCustomOpen },
                onCollapseCustom = { sleepCustomOpen = false },
                onSliderMinutes = { m ->
                    sleepCustomMinutes = m
                    sleepInput = m.toString()
                    player?.sleep = Player.Sleep.Until(System.currentTimeMillis() + m * 60_000L, m)
                },
                onInputChanged = { text ->
                    sleepInput = text.filter { it.isDigit() }.take(3)
                },
                onInputFocusChanged = { focused ->
                    val wasFocused = sleepFieldFocused
                    sleepFieldFocused = focused
                    if (wasFocused && !focused) {
                        val parsed = sleepInput.toIntOrNull() ?: sleepCustomMinutes
                        val clamped = RestReminderClock.clampMinutes(parsed)
                        sleepCustomMinutes = clamped
                        sleepInput = clamped.toString()
                        player?.sleep = Player.Sleep.Until(System.currentTimeMillis() + clamped * 60_000L, clamped)
                    }
                },
                onInputDone = {
                    val parsed = sleepInput.toIntOrNull() ?: sleepCustomMinutes
                    val clamped = RestReminderClock.clampMinutes(parsed)
                    sleepCustomMinutes = clamped
                    sleepInput = clamped.toString()
                    player?.sleep = Player.Sleep.Until(System.currentTimeMillis() + clamped * 60_000L, clamped)
                },
            )
        } else {
            RestReminderTabContent(
                clock = clock,
                sleepOn = sleepOn,
                restInput = restInput,
                onInputChanged = { text ->
                    restInput = text.filter { it.isDigit() }.take(3)
                },
                onInputFocusChanged = { focused ->
                    val wasFocused = restFieldFocused
                    restFieldFocused = focused
                    if (wasFocused && !focused) {
                        val parsed = restInput.toIntOrNull() ?: clock.intervalMinutes
                        val clamped = RestReminderClock.clampMinutes(parsed)
                        RestReminderManager.intervalMinutes = clamped
                        restInput = clamped.toString()
                    }
                },
                onInputDone = {
                    val parsed = restInput.toIntOrNull() ?: clock.intervalMinutes
                    val clamped = RestReminderClock.clampMinutes(parsed)
                    RestReminderManager.intervalMinutes = clamped
                    restInput = clamped.toString()
                },
            )
        }
    }
}

@Composable
private fun TimerSegmentBar(
    tab: ReaderTimerTab,
    sleepActive: Boolean,
    restActive: Boolean,
    onSelect: (ReaderTimerTab) -> Unit,
) {
    val idx = if (tab == ReaderTimerTab.Sleep) 0 else 1
    BoxWithConstraints(
        modifier = Modifier
            .fillMaxWidth()
            .height(34.dp)
            .clip(RoundedCornerShape(10.dp))
            .background(YY.c.inset)
            .padding(3.dp),
    ) {
        val halfWidth = maxWidth / 2
        val thumbOffset by animateDpAsState(if (idx == 0) 0.dp else halfWidth, YYMotion.layout(), label = "timerSegThumb")
        Box(
            modifier = Modifier
                .offset(x = thumbOffset)
                .width(halfWidth)
                .fillMaxHeight()
                .shadow(1.5.dp, RoundedCornerShape(7.5.dp), ambientColor = Color.Black.copy(alpha = 0.08f))
                .clip(RoundedCornerShape(7.5.dp))
                .background(YY.c.card),
        )
        Row(Modifier.fillMaxWidth().fillMaxHeight()) {
            SegmentOption(
                title = t("睡眠定时"),
                selected = tab == ReaderTimerTab.Sleep,
                activeDot = sleepActive,
                modifier = Modifier.weight(1f),
                onClick = { onSelect(ReaderTimerTab.Sleep) },
            )
            SegmentOption(
                title = t("休息提醒"),
                selected = tab == ReaderTimerTab.Rest,
                activeDot = restActive,
                modifier = Modifier.weight(1f),
                onClick = { onSelect(ReaderTimerTab.Rest) },
            )
        }
    }
}

@Composable
private fun SegmentOption(
    title: String,
    selected: Boolean,
    activeDot: Boolean,
    modifier: Modifier,
    onClick: () -> Unit,
) {
    Row(
        modifier = modifier
            .fillMaxHeight()
            .semantics { this.selected = selected }
            .clickable(onClick = onClick),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(5.dp, Alignment.CenterHorizontally),
    ) {
        if (activeDot) {
            Box(Modifier.size(5.5.dp).clip(CircleShape).background(YY.tint.fill))
        }
        Text(
            title,
            fontSize = 12.sp,
            fontWeight = if (selected) FontWeight.SemiBold else FontWeight.Normal,
            color = if (selected) YY.c.t1 else YY.c.t2,
            maxLines = 1,
        )
    }
}

@Composable
private fun SleepTimerTabContent(
    model: ReaderModel,
    player: Player?,
    sleepCustomOpen: Boolean,
    sleepCustomMinutes: Int,
    sleepInput: String,
    isCustomSleepSelected: Boolean,
    onToggleCustom: () -> Unit,
    onCollapseCustom: () -> Unit,
    onSliderMinutes: (Int) -> Unit,
    onInputChanged: (String) -> Unit,
    onInputFocusChanged: (Boolean) -> Unit,
    onInputDone: () -> Unit,
) {
    if (player == null) {
        Text(
            t("打开书页开始听书后可设睡眠定时"),
            fontSize = 12.sp,
            color = YY.c.t2,
            modifier = Modifier
                .fillMaxWidth()
                .clip(RoundedCornerShape(14.dp))
                .background(YY.c.inset)
                .padding(14.dp),
        )
        return
    }

    val s = player.sleep
    val chapterMinutes = remember(model.section, model.sentence, player.rate) {
        val sec = model.detail?.sections?.getOrNull(model.section) ?: return@remember 0
        val n = maxOf(1, sec.sentences.toInt())
        val left = sec.units.toDouble() * (n - model.sentence) / n
        maxOf(1, (left / 220.0 / maxOf(0.5f, player.rate)).roundToInt())
    }

    Column(verticalArrangement = Arrangement.spacedBy(10.dp)) {
        Column(
            Modifier
                .fillMaxWidth()
                .clip(RoundedCornerShape(14.dp))
                .background(YY.c.inset),
        ) {
            TimerOptionRow(t("本句读完"), null, s == Player.Sleep.Sentence) {
                onCollapseCustom()
                player.sleep = if (s == Player.Sleep.Sentence) Player.Sleep.Off else Player.Sleep.Sentence
            }
            TimerDivider()
            TimerOptionRow(
                t("本章结束"),
                if (chapterMinutes > 0) t("约 %lld 分钟", chapterMinutes) else null,
                s == Player.Sleep.Chapter,
            ) {
                onCollapseCustom()
                player.sleep = if (s == Player.Sleep.Chapter) Player.Sleep.Off else Player.Sleep.Chapter
            }
            for (m in SLEEP_PRESETS) {
                val on = s is Player.Sleep.Until && s.minutes == m
                val left = (s as? Player.Sleep.Until)?.takeIf { it.minutes == m }?.let { ReaderTimerSummary.minutesRemaining(it.at) }
                TimerDivider()
                TimerOptionRow(t("%lld 分钟", m), left?.let { t("还剩 %lld 分", it) }, on) {
                    onCollapseCustom()
                    player.sleep = if (on) Player.Sleep.Off else Player.Sleep.Until(System.currentTimeMillis() + m * 60_000L, m)
                }
            }
            TimerDivider()
            val customDetail = (s as? Player.Sleep.Until)?.takeIf { it.minutes !in SLEEP_PRESETS }?.let {
                t("%lld 分钟 · 还剩 %lld 分", it.minutes, ReaderTimerSummary.minutesRemaining(it.at))
            }
            Row(
                Modifier
                    .fillMaxWidth()
                    .heightIn(min = 44.dp)
                    .background(if (isCustomSleepSelected) YY.tint.accentSoft else Color.Transparent)
                    .clickable(onClick = onToggleCustom)
                    .padding(horizontal = 14.dp),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(8.dp),
            ) {
                Text(
                    t("自定义"),
                    fontSize = 13.5.sp,
                    fontWeight = if (isCustomSleepSelected) FontWeight.SemiBold else FontWeight.Normal,
                    color = if (isCustomSleepSelected) YY.tint.accent else YY.c.t1,
                )
                if (customDetail != null) {
                    Text(
                        customDetail,
                        fontSize = 11.5.sp,
                        color = YY.tint.accent.copy(alpha = 0.82f),
                        style = YY.tnum,
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis,
                    )
                }
                Spacer(Modifier.weight(1f))
                if (isCustomSleepSelected) {
                    Icon(Icons.check, null, tint = YY.tint.accent, modifier = Modifier.size(14.dp))
                } else {
                    Icon(
                        if (sleepCustomOpen) Icons.chevronUp else Icons.chevronDown,
                        null,
                        tint = YY.c.t3,
                        modifier = Modifier.size(13.dp),
                    )
                }
            }

            val reduceCustom = YYMotion.isReduceMotion() || EInk.on
            AnimatedVisibility(
                visible = sleepCustomOpen,
                enter = if (reduceCustom) fadeIn(YYMotion.quick()) else fadeIn(YYMotion.popover()) + expandVertically(YYMotion.layout()),
                exit = if (reduceCustom) fadeOut(YYMotion.exit()) else fadeOut(YYMotion.exit()) + shrinkVertically(YYMotion.exit()),
            ) {
                Column(
                    Modifier
                        .fillMaxWidth()
                        .background(YY.c.card)
                        .border(0.5.dp, YY.c.line)
                        .padding(horizontal = 14.dp, vertical = 10.dp),
                    verticalArrangement = Arrangement.spacedBy(6.dp),
                ) {
                    Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                        Text(t("拖动滑条或直接输入"), fontSize = 11.5.sp, color = YY.c.t2)
                        Spacer(Modifier.weight(1f))
                        MinuteInputPill(
                            value = sleepInput,
                            onValueChange = onInputChanged,
                            onFocusChanged = onInputFocusChanged,
                            onDone = onInputDone,
                        )
                        Spacer(Modifier.width(5.dp))
                        Text(t("分钟"), fontSize = 11.5.sp, color = YY.c.t2)
                    }
                    YYSlider(
                        value = sleepCustomMinutes.coerceIn(5, 120).toFloat(),
                        onChange = { raw ->
                            val stepped = ((raw / 5f).roundToInt() * 5).coerceIn(5, 120)
                            if (stepped != sleepCustomMinutes || !isCustomSleepSelected) {
                                onSliderMinutes(stepped)
                            }
                        },
                        range = 5f..120f,
                        description = t("自定义睡眠时长"),
                        state = t("%lld 分钟", sleepCustomMinutes),
                    )
                    Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.SpaceBetween) {
                        Text(t("5 分"), fontSize = 10.sp, color = YY.c.t3, style = YY.tnum)
                        Text(t("45 分"), fontSize = 10.sp, color = YY.c.t3, style = YY.tnum)
                        Text(t("90 分"), fontSize = 10.sp, color = YY.c.t3, style = YY.tnum)
                        Text(t("120 分"), fontSize = 10.sp, color = YY.c.t3, style = YY.tnum)
                    }
                }
            }
        }

        Row(
            Modifier.fillMaxWidth().padding(horizontal = 4.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            Text(t("停止时自动添加书签"), fontSize = 11.sp, color = YY.c.t3)
            Spacer(Modifier.weight(1f))
            if (s is Player.Sleep.Until) {
                Text(
                    t("+10 分钟"),
                    fontSize = 11.5.sp,
                    fontWeight = FontWeight.SemiBold,
                    color = YY.tint.accent,
                    style = YY.tnum,
                    modifier = Modifier.clickable { player.extendSleep(10) }.padding(vertical = 2.dp),
                )
            }
        }
    }
}

@Composable
private fun RestReminderTabContent(
    clock: RestReminderClock,
    sleepOn: Boolean,
    restInput: String,
    onInputChanged: (String) -> Unit,
    onInputFocusChanged: (Boolean) -> Unit,
    onInputDone: () -> Unit,
) {
    val pausedBySleep = clock.isPausedBySleep(sleepOn)
    val subtitle = when {
        !clock.enabled -> t("阅读时按时轻柔提醒休息")
        pausedBySleep -> t("睡眠定时中 · 已自动暂缓提醒")
        else -> t("本次已读 %lld 分 · 约 %lld 分后提醒", clock.elapsedMinutes, clock.remainingMinutesCeil)
    }
    val progressFraction by animateFloatAsState(clock.progress, YYMotion.standard(), label = "restProg")

    Column(verticalArrangement = Arrangement.spacedBy(10.dp)) {
        // Master Toggle Card with 2dp bottom progress bar
        Column(
            Modifier
                .fillMaxWidth()
                .clip(RoundedCornerShape(14.dp))
                .background(YY.c.inset),
        ) {
            Row(
                Modifier
                    .fillMaxWidth()
                    .clickable(role = Role.Switch) { RestReminderManager.enabled = !clock.enabled }
                    .padding(horizontal = 14.dp, vertical = 12.dp),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(10.dp),
            ) {
                Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
                    Text(t("定时提醒休息"), fontSize = 13.5.sp, fontWeight = FontWeight.SemiBold, color = YY.c.t1)
                    Row(
                        modifier = Modifier.heightIn(min = 20.dp),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(6.dp),
                    ) {
                        Text(
                            subtitle,
                            fontSize = 11.sp,
                            color = YY.c.t2,
                            style = YY.tnum,
                            maxLines = 1,
                            overflow = TextOverflow.Ellipsis,
                            modifier = Modifier.weight(1f, fill = false),
                        )
                        if (clock.enabled && !pausedBySleep && clock.elapsedMinutes > 0) {
                            Box(
                                modifier = Modifier
                                    .size(20.dp)
                                    .clip(CircleShape)
                                    .background(YY.c.card)
                                    .border(0.5.dp, YY.c.line, CircleShape)
                                    .clickable(
                                        role = Role.Button,
                                        onClickLabel = t("重新计时"),
                                    ) { RestReminderManager.resetTimer() },
                                contentAlignment = Alignment.Center,
                            ) {
                                Icon(
                                    Icons.counterclockwise,
                                    contentDescription = t("重新计时"),
                                    tint = YY.c.t2,
                                    modifier = Modifier.size(11.dp),
                                )
                            }
                        }
                    }
                }
                TimerSwitch(checked = clock.enabled)
            }
            Box(
                Modifier
                    .fillMaxWidth()
                    .height(2.dp)
                    .background(YY.c.line),
            ) {
                Box(
                    Modifier
                        .fillMaxHeight()
                        .fillMaxWidth(progressFraction)
                        .alpha(if (clock.enabled && !pausedBySleep) 1f else 0.25f)
                        .background(YY.tint.fill),
                )
            }
        }

        // Controls body (dimmed when disabled)
        Column(
            modifier = Modifier.alpha(if (clock.enabled) 1f else 0.45f),
            verticalArrangement = Arrangement.spacedBy(10.dp),
        ) {
            // Interval Card: Quick Chips + Smooth Slider + Direct Input
            Column(
                Modifier
                    .fillMaxWidth()
                    .clip(RoundedCornerShape(14.dp))
                    .background(YY.c.inset)
                    .padding(12.dp),
                verticalArrangement = Arrangement.spacedBy(10.dp),
            ) {
                Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                    Text(t("每隔多久提醒"), fontSize = 12.sp, fontWeight = FontWeight.Medium, color = YY.c.t2)
                    Spacer(Modifier.weight(1f))
                    Text(t("每"), fontSize = 11.5.sp, color = YY.c.t2)
                    Spacer(Modifier.width(4.dp))
                    MinuteInputPill(
                        value = restInput,
                        enabled = clock.enabled,
                        onValueChange = onInputChanged,
                        onFocusChanged = onInputFocusChanged,
                        onDone = onInputDone,
                    )
                    Spacer(Modifier.width(4.dp))
                    Text(t("分钟"), fontSize = 11.5.sp, color = YY.c.t2)
                }

                val presetTrack = Color.Black.copy(alpha = if (YY.dark) 0.28f else 0.06f)
                val presetPill = if (YY.dark) Color(0xFF38393D) else YY.c.card
                val presetRing = if (YY.dark) Color.White.copy(alpha = 0.08f) else Color.Black.copy(alpha = 0.04f)
                val selectedPresetIdx = RestReminderClock.PRESETS.indexOf(clock.intervalMinutes)
                BoxWithConstraints(
                    modifier = Modifier
                        .fillMaxWidth()
                        .height(34.dp)
                        .clip(RoundedCornerShape(10.dp))
                        .background(presetTrack)
                        .padding(3.dp),
                ) {
                    val slotWidth = maxWidth / RestReminderClock.PRESETS.size
                    if (selectedPresetIdx >= 0) {
                        val thumbOffset by animateDpAsState(slotWidth * selectedPresetIdx, YYMotion.layout(), label = "restPresetThumb")
                        Box(
                            modifier = Modifier
                                .offset(x = thumbOffset)
                                .width(slotWidth)
                                .fillMaxHeight()
                                .shadow(1.5.dp, RoundedCornerShape(7.5.dp), ambientColor = Color.Black.copy(alpha = 0.10f))
                                .clip(RoundedCornerShape(7.5.dp))
                                .background(presetPill)
                                .border(0.5.dp, presetRing, RoundedCornerShape(7.5.dp)),
                        )
                    }
                    Row(Modifier.fillMaxWidth().fillMaxHeight()) {
                        for (m in RestReminderClock.PRESETS) {
                            val on = clock.intervalMinutes == m
                            Box(
                                Modifier
                                    .weight(1f)
                                    .fillMaxHeight()
                                    .semantics { this.selected = on }
                                    .clickable(enabled = clock.enabled) {
                                        RestReminderManager.intervalMinutes = m
                                    },
                                contentAlignment = Alignment.Center,
                            ) {
                                Text(
                                    t("%lld 分", m),
                                    fontSize = 12.sp,
                                    fontWeight = if (on) FontWeight.SemiBold else FontWeight.Normal,
                                    color = if (on) YY.c.t1 else YY.c.t2,
                                    style = YY.tnum,
                                )
                            }
                        }
                    }
                }

                Column(verticalArrangement = Arrangement.spacedBy(2.dp)) {
                    YYSlider(
                        value = clock.intervalMinutes.coerceIn(
                            RestReminderClock.SLIDER_MIN_MINUTES,
                            RestReminderClock.SLIDER_MAX_MINUTES,
                        ).toFloat(),
                        onChange = { raw ->
                            if (!clock.enabled) return@YYSlider
                            val stepped = ((raw / RestReminderClock.SLIDER_STEP).roundToInt() * RestReminderClock.SLIDER_STEP)
                                .coerceIn(RestReminderClock.SLIDER_MIN_MINUTES, RestReminderClock.SLIDER_MAX_MINUTES)
                            if (stepped != clock.intervalMinutes) {
                                RestReminderManager.intervalMinutes = stepped
                            }
                        },
                        range = RestReminderClock.SLIDER_MIN_MINUTES.toFloat()..RestReminderClock.SLIDER_MAX_MINUTES.toFloat(),
                        description = t("休息提醒间隔"),
                        state = t("每 %lld 分钟", clock.intervalMinutes),
                    )
                    Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.SpaceBetween) {
                        Text(t("10 分"), fontSize = 10.sp, color = YY.c.t3, style = YY.tnum)
                        Text(t("45 分"), fontSize = 10.sp, color = YY.c.t3, style = YY.tnum)
                        Text(t("90 分"), fontSize = 10.sp, color = YY.c.t3, style = YY.tnum)
                        Text(t("120 分"), fontSize = 10.sp, color = YY.c.t3, style = YY.tnum)
                    }
                }
            }

            // Two Clean Options
            Column(
                Modifier
                    .fillMaxWidth()
                    .clip(RoundedCornerShape(14.dp))
                    .background(YY.c.inset),
            ) {
                RestSwitchRow(
                    title = t("睡眠定时期间暂不提醒"),
                    checked = clock.skipDuringSleep,
                    enabled = clock.enabled,
                ) { RestReminderManager.skipDuringSleep = !clock.skipDuringSleep }
                TimerDivider()
                RestSwitchRow(
                    title = t("提醒时暂停听书"),
                    checked = clock.pauseAudioOnRemind,
                    enabled = clock.enabled,
                ) { RestReminderManager.pauseAudioOnRemind = !clock.pauseAudioOnRemind }
            }

            Text(
                t("离开应用或长时间未翻页时自动暂停计时"),
                fontSize = 11.sp,
                color = YY.c.t3,
                modifier = Modifier.padding(horizontal = 4.dp),
            )
        }
    }
}

@Composable
private fun MinuteInputPill(
    value: String,
    enabled: Boolean = true,
    onValueChange: (String) -> Unit,
    onFocusChanged: (Boolean) -> Unit,
    onDone: () -> Unit,
) {
    val focusManager = LocalFocusManager.current
    var focused by remember { mutableStateOf(false) }
    val borderColor by animateColorAsState(if (focused) YY.tint.fill else YY.c.line, YYMotion.quick(), label = "minInputBorder")
    Box(
        modifier = Modifier
            .width(46.dp)
            .height(26.dp)
            .clip(RoundedCornerShape(7.dp))
            .background(YY.c.card)
            .border(if (focused) 1.2.dp else 0.7.dp, borderColor, RoundedCornerShape(7.dp)),
        contentAlignment = Alignment.Center,
    ) {
        BasicTextField(
            value = value,
            onValueChange = onValueChange,
            enabled = enabled,
            singleLine = true,
            textStyle = TextStyle(
                fontSize = 12.sp,
                fontWeight = FontWeight.SemiBold,
                color = YY.tint.accent,
                textAlign = TextAlign.Center,
                fontFeatureSettings = "tnum",
            ),
            cursorBrush = SolidColor(YY.tint.fill),
            keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Number, imeAction = ImeAction.Done),
            keyboardActions = KeyboardActions(onDone = {
                onDone()
                focusManager.clearFocus()
            }),
            modifier = Modifier
                .fillMaxWidth()
                .onFocusChanged { fs ->
                    focused = fs.isFocused
                    onFocusChanged(fs.isFocused)
                },
        )
    }
}

@Composable
private fun RestSwitchRow(title: String, checked: Boolean, enabled: Boolean, onToggle: () -> Unit) {
    Row(
        Modifier
            .fillMaxWidth()
            .heightIn(min = 44.dp)
            .clickable(enabled = enabled, role = Role.Switch, onClick = onToggle)
            .padding(horizontal = 14.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(10.dp),
    ) {
        Text(title, fontSize = 13.sp, color = YY.c.t1, modifier = Modifier.weight(1f))
        TimerSwitch(checked = checked)
    }
}

@Composable
private fun TimerSwitch(checked: Boolean) {
    val reduce = YYMotion.isReduceMotion() || EInk.on
    val trackColor by animateColorAsState(if (checked) YY.tint.fill else YY.c.line, YYMotion.quick(), label = "timerSwTrack")
    val knobProgress by androidx.compose.animation.core.animateFloatAsState(
        targetValue = if (checked) 1f else 0f,
        animationSpec = if (reduce) androidx.compose.animation.core.snap() else YYMotion.tactileSpring(),
        label = "timerSwKnob",
    )
    val density = androidx.compose.ui.platform.LocalDensity.current
    val travelPx = with(density) { 16.dp.toPx() }
    Box(
        modifier = Modifier
            .width(40.dp)
            .height(24.dp)
            .clip(CircleShape)
            .background(trackColor)
            .padding(2.dp),
        contentAlignment = Alignment.CenterStart,
    ) {
        Box(
            modifier = Modifier
                .offset { androidx.compose.ui.unit.IntOffset((knobProgress * travelPx).roundToInt(), 0) }
                .size(20.dp)
                .shadow(1.5.dp, CircleShape, ambientColor = Color.Black.copy(alpha = 0.16f))
                .clip(CircleShape)
                .background(Color.White),
        )
    }
}

@Composable
private fun TimerDivider() {
    Box(Modifier.fillMaxWidth().padding(horizontal = 14.dp).height(0.5.dp).background(YY.c.line))
}

@Composable
private fun TimerOptionRow(title: String, detail: String?, on: Boolean, onClick: () -> Unit) {
    Row(
        Modifier
            .fillMaxWidth()
            .heightIn(min = 44.dp)
            .background(if (on) YY.tint.accentSoft else Color.Transparent)
            .clickable(onClick = onClick)
            .padding(horizontal = 14.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(8.dp),
    ) {
        Text(title, fontSize = 13.5.sp, fontWeight = if (on) FontWeight.SemiBold else FontWeight.Normal, color = if (on) YY.tint.accent else YY.c.t1)
        if (detail != null) {
            Text(detail, fontSize = 11.5.sp, color = if (on) YY.tint.accent.copy(alpha = 0.8f) else YY.c.t3, style = YY.tnum, maxLines = 1, overflow = TextOverflow.Ellipsis)
        }
        Spacer(Modifier.weight(1f))
        if (on) Icon(Icons.check, null, tint = YY.tint.accent, modifier = Modifier.size(14.dp))
    }
}

// MARK: - Top Rest Reminder Floating Banner

@Composable
fun RestReminderBanner(
    paper: YYPaper,
    intervalMinutes: Int,
    onSnooze: () -> Unit,
    onAcknowledge: () -> Unit,
    modifier: Modifier = Modifier,
) {
    val eink = EInk.on
    val accent = if (eink) paper.ink else paper.paperAccent
    val soft = if (eink) paper.bg else accent.copy(alpha = if (paper.isDark) 0.18f else 0.12f)
    var dragY by remember { mutableFloatStateOf(0f) }

    Column(
        modifier = modifier
            .widthIn(max = 400.dp)
            .fillMaxWidth()
            .offset { IntOffset(0, dragY.roundToInt()) }
            .shadow(if (eink) 0.dp else 10.dp, RoundedCornerShape(16.dp), ambientColor = Color.Black.copy(alpha = 0.14f))
            .clip(RoundedCornerShape(16.dp))
            .background(paper.glass)
            .border(if (eink) 1.dp else 0.5.dp, paper.line, RoundedCornerShape(16.dp))
            .pointerInput(Unit) {
                detectVerticalDragGestures(
                    onVerticalDrag = { change, delta ->
                        change.consume()
                        val next = dragY + delta
                        dragY = if (next > 0f) (next * 18f) / (18f + next) else next
                    },
                    onDragEnd = {
                        if (dragY < -56f) onAcknowledge()
                        dragY = 0f
                    },
                    onDragCancel = { dragY = 0f },
                )
            }
            .padding(horizontal = 14.dp, vertical = 12.dp),
        verticalArrangement = Arrangement.spacedBy(10.dp),
    ) {
        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(10.dp)) {
            Box(
                Modifier.size(30.dp).clip(CircleShape).background(soft),
                contentAlignment = Alignment.Center,
            ) {
                Icon(Icons.cup, null, tint = accent, modifier = Modifier.size(15.dp))
            }
            Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(1.5.dp)) {
                Text(
                    t("已连续阅读 %lld 分钟，休息一下眼睛吧", intervalMinutes),
                    fontSize = 13.sp,
                    fontWeight = FontWeight.SemiBold,
                    color = paper.ink,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                )
                Text(
                    t("远眺片刻，或起身活动一下"),
                    fontSize = 11.5.sp,
                    color = paper.ink2,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                )
            }
        }
        Row(
            Modifier.fillMaxWidth(),
            horizontalArrangement = Arrangement.spacedBy(8.dp, Alignment.End),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            Text(
                t("再读 10 分"),
                Modifier.pressable(scale = 0.96f, label = t("再读 10 分"), onClick = onSnooze)
                    .padding(horizontal = 8.dp, vertical = 10.dp),
                fontSize = 13.sp, fontWeight = FontWeight.Medium, color = paper.ink2,
            )
            Spacer(Modifier.width(1.dp).height(14.dp).background(paper.line))
            Text(
                t("知道了"),
                Modifier.pressable(scale = 0.96f, label = t("知道了"), onClick = onAcknowledge)
                    .padding(horizontal = 8.dp, vertical = 10.dp),
                fontSize = 13.sp, fontWeight = FontWeight.SemiBold, color = accent,
            )
        }
    }
}

// MARK: - Compact Top Timer Status Pill

@Composable
fun ReaderTimerStatusPill(
    player: Player?,
    paper: YYPaper,
    onClick: () -> Unit,
    modifier: Modifier = Modifier,
) {
    val sleepOn = (player?.sleep ?: Player.Sleep.Off) != Player.Sleep.Off
    val sleepText = ReaderTimerSummary.sleepBadge(player)
    val restText = ReaderTimerSummary.restBadge(sleepOn)
    if (sleepText == null && restText == null) return

    val eink = EInk.on
    val accent = if (eink) paper.ink else paper.paperAccent
    val bg = if (eink) paper.bg else accent.copy(alpha = if (paper.isDark) 0.18f else 0.11f)
    val border = if (eink) paper.line else accent.copy(alpha = 0.24f)

    Row(
        modifier = modifier
            .height(30.dp)
            .clip(CircleShape)
            .background(bg)
            .border(0.5.dp, border, CircleShape)
            .pressable(scale = 0.94f, label = t("定时"), onClick = onClick)
            .padding(horizontal = 10.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(5.dp),
    ) {
        if (sleepText != null) {
            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(3.dp)) {
                Icon(Icons.sleepFill, null, tint = accent, modifier = Modifier.size(12.dp))
                Text(sleepText, fontSize = 11.sp, fontWeight = FontWeight.SemiBold, color = accent, style = YY.tnum, maxLines = 1)
            }
        }
        if (sleepText != null && restText != null) {
            Text("·", fontSize = 11.sp, fontWeight = FontWeight.Bold, color = accent.copy(alpha = 0.45f))
        }
        if (restText != null) {
            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(3.dp)) {
                Icon(Icons.cup, null, tint = accent, modifier = Modifier.size(12.dp))
                Text(restText, fontSize = 11.sp, fontWeight = FontWeight.SemiBold, color = accent, style = YY.tnum, maxLines = 1)
            }
        }
    }
}
