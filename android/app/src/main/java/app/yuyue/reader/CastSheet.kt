package app.yuyue.reader

import androidx.compose.animation.core.LinearEasing
import androidx.compose.animation.core.RepeatMode
import androidx.compose.animation.core.animateFloat
import androidx.compose.animation.core.infiniteRepeatable
import androidx.compose.animation.core.rememberInfiniteTransition
import androidx.compose.animation.core.tween
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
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
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.shadow
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.compose.ui.window.Dialog
import app.yuyue.design.ButtonKind
import app.yuyue.design.ButtonSize
import app.yuyue.design.Icons
import app.yuyue.design.YY
import app.yuyue.design.YYButton
import app.yuyue.design.YYMotion
import app.yuyue.design.YYSegments
import app.yuyue.design.pressable
import app.yuyue.speech.BookVoice
import app.yuyue.speech.CloudVoice
import app.yuyue.speech.Player
import app.yuyue.speech.Voices
import app.yuyue.t
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import uniffi.yuyue_core.BubbleLine
import uniffi.yuyue_core.CastCharacter
import uniffi.yuyue_core.CastConfig
import uniffi.yuyue_core.CastLinePick
import uniffi.yuyue_core.CastMood
import uniffi.yuyue_core.CharacterGender
import uniffi.yuyue_core.UtteranceKind
import uniffi.yuyue_core.YuyueCore

// ── Shared Voice Capability, Sample Quotes & Avatar Primitives ──────────────────

enum class CastActingCapability {
    Free,
    EnumMood,
    Plain,
}

data class CastSampleQuote(
    val text: String,
    val direction: String,
    val mood: CastMood,
)

object CastVoiceHelper {
    val moodChoices: List<Pair<CastMood, String>>
        get() = listOf(
            CastMood.NEUTRAL to t("自然"),
            CastMood.CALM to t("平静"),
            CastMood.WARM to t("温和"),
            CastMood.HAPPY to t("开心"),
            CastMood.ANGRY to t("生气"),
            CastMood.SAD to t("难过"),
            CastMood.TENSE to t("紧张"),
            CastMood.SOFT to t("轻柔"),
            CastMood.WHISPER to t("低声"),
        )

    val directionPresets: List<String>
        get() = listOf(t("平静"), t("温和"), t("低声"), t("冷笑"), t("急切"), t("无奈"))

    fun moodLabel(mood: CastMood): String =
        moodChoices.firstOrNull { it.first == mood }?.second ?: t("自然")

    fun capability(voice: BookVoice?): CastActingCapability {
        if (voice == null) return CastActingCapability.Plain
        if (voice is CloudVoice) {
            return when (voice.provider) {
                CloudVoice.Provider.Xiaomi,
                CloudVoice.Provider.Moss,
                CloudVoice.Provider.Gemini,
                CloudVoice.Provider.Fish,
                CloudVoice.Provider.ElevenLabs,
                CloudVoice.Provider.Volcengine,
                CloudVoice.Provider.OpenAI,
                CloudVoice.Provider.DashScope,
                CloudVoice.Provider.SiliconFlow,
                -> CastActingCapability.Free
                CloudVoice.Provider.Azure,
                CloudVoice.Provider.MiniMax,
                -> CastActingCapability.EnumMood
                else -> CastActingCapability.Plain
            }
        }
        return CastActingCapability.Plain
    }

    fun capabilityBadge(voice: BookVoice?): String = when (capability(voice)) {
        CastActingCapability.Free -> t("带情绪")
        CastActingCapability.EnumMood -> t("情绪档位")
        CastActingCapability.Plain -> t("平调")
    }

    fun subtitle(voice: BookVoice): String {
        val parts = ArrayList<String>(3)
        voice.qualityName?.takeIf { it.isNotEmpty() }?.let { parts.add(it) }
        parts.add(if (voice.isOffline) t("本地离线") else t("云端"))
        when (capability(voice)) {
            CastActingCapability.Free -> parts.add(t("支持语气提示"))
            CastActingCapability.EnumMood -> parts.add(t("固定情绪档位"))
            CastActingCapability.Plain -> Unit
        }
        return parts.joinToString(" · ")
    }

    suspend fun resolvedVoice(
        charId: String,
        bookId: String,
        language: String,
        config: CastConfig,
        characters: List<CastCharacter>,
        player: Player?,
    ): BookVoice? {
        if (charId == "nar") {
            config.narratorVoice?.takeIf { it.isNotEmpty() }?.let { ov ->
                Voices.find(ov, bookId)?.let { return it }
            }
            return player?.currentVoice(language) ?: Voices.all(language, bookId).firstOrNull()
        }
        if (charId == "__dual__") {
            config.dialogueVoice?.takeIf { it.isNotEmpty() }?.let { dlg ->
                Voices.find(dlg, bookId)?.let { return it }
            }
            return player?.currentVoice(language) ?: Voices.all(language, bookId).firstOrNull()
        }
        characters.firstOrNull { it.id == charId }?.voiceOverride?.takeIf { it.isNotEmpty() }?.let { ov ->
            Voices.find(ov, bookId)?.let { return it }
        }
        config.dialogueVoice?.takeIf { it.isNotEmpty() }?.let { dlg ->
            Voices.find(dlg, bookId)?.let { return it }
        }
        return player?.currentVoice(language) ?: Voices.all(language, bookId).firstOrNull()
    }

    fun sampleQuotes(
        core: YuyueCore,
        bookId: String,
        section: UInt,
        charId: String,
    ): List<CastSampleQuote> {
        val sents = runCatching { core.sentences(bookId, section) }.getOrDefault(emptyList())
        if (charId == "nar" || charId == "__dual__") {
            val line = sents.firstOrNull { it.trim().length >= 8 } ?: t("细看形容，与众各别。")
            return listOf(CastSampleQuote(line, t("旁白示例句"), CastMood.NEUTRAL))
        }
        val bubbles = runCatching { core.sectionBubbles(bookId, section) }.getOrDefault(emptyList())
        val out = ArrayList<CastSampleQuote>()
        for (b in bubbles) {
            if (b.roleId != charId) continue
            val raw = sents.getOrNull(b.first.toInt())?.trim().orEmpty()
            if (raw.isNotEmpty()) out.add(CastSampleQuote(raw, b.direction, b.mood))
        }
        if (out.isEmpty()) {
            val fallback = sents.firstOrNull { it.trim().length >= 8 } ?: t("「你好，这一段由我来读。」")
            out.add(CastSampleQuote(fallback, t("示例句"), CastMood.NEUTRAL))
        }
        return out
    }
}

fun castHexColor(s: String): Color =
    runCatching { Color(android.graphics.Color.parseColor(s)) }.getOrDefault(Color(0xFF797B82))

@Composable
fun CastAvatarCircle(
    avatar: String,
    hex: String,
    sizeDp: Int,
    active: Boolean = false,
    modifier: Modifier = Modifier,
) {
    val base = castHexColor(hex)
    Box(
        modifier
            .size(sizeDp.dp)
            .clip(CircleShape)
            .background(base.copy(alpha = 0.18f))
            .then(if (active) Modifier.border(1.5.dp, base.copy(alpha = 0.78f), CircleShape) else Modifier),
        contentAlignment = Alignment.Center,
    ) {
        Text(
            text = avatar.take(1).ifEmpty { "?" },
            fontFamily = YY.serif,
            fontSize = (sizeDp * 0.44f).sp,
            fontWeight = FontWeight.SemiBold,
            color = base,
            maxLines = 1,
        )
    }
}

@Composable
fun CastGhostAvatar(
    glyph: String,
    sizeDp: Int,
    active: Boolean = false,
    modifier: Modifier = Modifier,
) {
    Box(
        modifier
            .size(sizeDp.dp)
            .clip(CircleShape)
            .background(YY.c.inset)
            .then(if (active) Modifier.border(1.4.dp, YY.c.t1.copy(alpha = 0.45f), CircleShape) else Modifier),
        contentAlignment = Alignment.Center,
    ) {
        Text(
            text = glyph.take(1),
            fontFamily = YY.serif,
            fontSize = (sizeDp * 0.44f).sp,
            fontWeight = FontWeight.SemiBold,
            color = YY.c.t2,
            maxLines = 1,
        )
    }
}

/** Three subtle vertical bars animated smoothly while speaking/previewing; static when paused or reduce-motion. */
@Composable
fun SpeakingBars(
    paused: Boolean,
    color: Color = YY.c.t1,
    size: Dp = 14.dp,
    modifier: Modifier = Modifier,
) {
    val reduce = YYMotion.isReduceMotion()
    val staticHeights = floatArrayOf(0.45f, 0.85f, 0.58f)
    val h1: Float
    val h2: Float
    val h3: Float
    if (paused || reduce) {
        h1 = staticHeights[0]
        h2 = staticHeights[1]
        h3 = staticHeights[2]
    } else {
        val transition = rememberInfiniteTransition(label = "speakingBars")
        h1 = transition.animateFloat(
            initialValue = 0.30f,
            targetValue = 0.92f,
            animationSpec = infiniteRepeatable(
                animation = tween(durationMillis = 420, easing = LinearEasing),
                repeatMode = RepeatMode.Reverse,
            ),
            label = "bar1",
        ).value
        h2 = transition.animateFloat(
            initialValue = 0.88f,
            targetValue = 0.32f,
            animationSpec = infiniteRepeatable(
                animation = tween(durationMillis = 520, easing = LinearEasing),
                repeatMode = RepeatMode.Reverse,
            ),
            label = "bar2",
        ).value
        h3 = transition.animateFloat(
            initialValue = 0.42f,
            targetValue = 0.86f,
            animationSpec = infiniteRepeatable(
                animation = tween(durationMillis = 380, easing = LinearEasing),
                repeatMode = RepeatMode.Reverse,
            ),
            label = "bar3",
        ).value
    }
    Row(
        modifier = modifier.size(size),
        horizontalArrangement = Arrangement.spacedBy(2.dp, Alignment.CenterHorizontally),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        val barWidth = (size / 5.5f).coerceAtLeast(2.dp)
        listOf(h1, h2, h3).forEach { frac ->
            Box(
                Modifier
                    .width(barWidth)
                    .height(size * frac)
                    .clip(RoundedCornerShape(1.dp))
                    .background(color),
            )
        }
    }
}

// ── 03 Anchored Frosted Popover (Speaker + Delivery / Tone) ──────────────────────

data class SpeakerPick(
    val section: UInt,
    val line: BubbleLine,
    val x: Double,
    val y: Double,
    val characters: List<CastCharacter> = emptyList(),
)

private enum class SpeakerTab { Who, Tone }

@Composable
fun SpeakerCard(
    pick: SpeakerPick,
    modifier: Modifier = Modifier,
    voiceCapability: CastActingCapability = CastActingCapability.Plain,
    voiceName: String = t("默认声音"),
    choose: (CastLinePick) -> Unit,
    onDelivery: ((UtteranceKind, CastMood, String) -> Unit)? = null,
    onPreview: (() -> Unit)? = null,
    onOpenCast: (() -> Unit)? = null,
    onClose: (() -> Unit)? = null,
    others: () -> Unit = {},
) {
    var tab by remember(pick.line.quoteIndex) { mutableStateOf(SpeakerTab.Who) }
    var searchOpen by remember(pick.line.quoteIndex) { mutableStateOf(false) }
    var searchQuery by remember(pick.line.quoteIndex) { mutableStateOf("") }
    var direction by remember(pick.line.quoteIndex, pick.line.direction) { mutableStateOf(pick.line.direction) }
    var mood by remember(pick.line.quoteIndex, pick.line.mood) { mutableStateOf(pick.line.mood) }
    var kind by remember(pick.line.quoteIndex, pick.line.utteranceKind) { mutableStateOf(pick.line.utteranceKind) }

    val isNarrator = pick.line.who == null
    val canEditTone = !isNarrator && onDelivery != null

    Column(
        modifier
            .width(316.dp)
            .shadow(16.dp, RoundedCornerShape(16.dp), ambientColor = Color.Black.copy(alpha = 0.14f), spotColor = Color.Black.copy(alpha = 0.22f))
            .clip(RoundedCornerShape(16.dp))
            .background(YY.c.card)
            .border(0.5.dp, YY.c.line, RoundedCornerShape(16.dp))
            .padding(horizontal = 14.dp, vertical = 12.dp),
        verticalArrangement = Arrangement.spacedBy(10.dp),
    ) {
        if (searchOpen) {
            SpeakerInlineSearch(
                characters = pick.characters,
                query = searchQuery,
                onQueryChange = { searchQuery = it },
                onBack = { searchOpen = false },
                onChoose = choose,
                onClose = onClose,
            )
        } else {
            SpeakerCardHeader(
                canEditTone = canEditTone,
                isNarrator = isNarrator,
                voiceCapability = voiceCapability,
                voiceName = voiceName,
                tab = tab,
                onTabChange = { tab = it },
                onPreview = onPreview,
                onOpenCast = onOpenCast,
                onClose = onClose,
            )
            if (tab == SpeakerTab.Tone && canEditTone) {
                val delivery = onDelivery
                SpeakerToneEditor(
                    voiceCapability = voiceCapability,
                    voiceName = voiceName,
                    direction = direction,
                    mood = mood,
                    kind = kind,
                    onDirectionChange = { direction = it.take(14) },
                    onMoodPick = { nextMood ->
                        mood = nextMood
                        delivery(kind, nextMood, direction)
                    },
                    onKindPick = { nextKind ->
                        kind = nextKind
                        delivery(nextKind, mood, direction)
                    },
                    onApply = { delivery(kind, mood, direction) },
                    onReset = {
                        direction = ""
                        delivery(kind, mood, "")
                    },
                    onOpenCast = onOpenCast,
                )
            } else {
                SpeakerQuickActorStrip(
                    pick = pick,
                    choose = choose,
                    onMore = {
                        if (pick.characters.isEmpty()) others() else searchOpen = true
                    },
                )
            }
        }
    }
}

@Composable
private fun SpeakerCardHeader(
    canEditTone: Boolean,
    isNarrator: Boolean,
    voiceCapability: CastActingCapability,
    voiceName: String,
    tab: SpeakerTab,
    onTabChange: (SpeakerTab) -> Unit,
    onPreview: (() -> Unit)?,
    onOpenCast: (() -> Unit)?,
    onClose: (() -> Unit)?,
) {
    Row(
        Modifier.fillMaxWidth(),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(6.dp),
    ) {
        if (canEditTone) {
            YYSegments(
                items = listOf(
                    SpeakerTab.Who to t("说话人"),
                    SpeakerTab.Tone to if (voiceCapability == CastActingCapability.EnumMood) t("情绪") else t("语气"),
                ),
                selection = tab,
                onSelect = onTabChange,
                small = true,
                modifier = Modifier.width(126.dp),
            )
        } else {
            Row(
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(5.dp),
                modifier = Modifier.weight(1f, fill = false),
            ) {
                Text(t("说话人"), fontSize = 13.sp, fontWeight = FontWeight.SemiBold, color = YY.c.t1)
                Text(
                    if (isNarrator) t("旁白") else "$voiceName · ${t("平调")}",
                    fontSize = 11.sp,
                    color = YY.c.t3,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                )
            }
        }
        Spacer(Modifier.weight(1f))
        if (!isNarrator && onPreview != null) {
            Row(
                Modifier
                    .height(26.dp)
                    .clip(CircleShape)
                    .pressable(scale = 0.95f, label = t("试听"), onClick = onPreview)
                    .padding(horizontal = 6.dp),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(4.dp),
            ) {
                Icon(Icons.play, null, tint = YY.c.t2, modifier = Modifier.size(10.dp))
                Text(t("试听"), fontSize = 12.sp, fontWeight = FontWeight.Medium, color = YY.c.t2)
            }
        }
        if (onOpenCast != null) {
            Box(
                Modifier
                    .size(26.dp)
                    .clip(CircleShape)
                    .pressable(scale = 0.94f, label = t("演员表"), onClick = onOpenCast),
                contentAlignment = Alignment.Center,
            ) {
                Icon(Icons.personTwo, t("演员表"), tint = YY.c.t2, modifier = Modifier.size(15.dp))
            }
        }
        if (onClose != null) {
            Box(
                Modifier
                    .size(24.dp)
                    .clip(CircleShape)
                    .background(YY.c.inset)
                    .pressable(scale = 0.93f, label = t("关闭"), onClick = onClose),
                contentAlignment = Alignment.Center,
            ) {
                Icon(Icons.close, t("关闭"), tint = YY.c.t2, modifier = Modifier.size(11.dp))
            }
        }
    }
}

@Composable
private fun SpeakerQuickActorStrip(
    pick: SpeakerPick,
    choose: (CastLinePick) -> Unit,
    onMore: () -> Unit,
) {
    val quickActors = remember(pick.characters, pick.line.roleId) {
        val sorted = pick.characters.sortedByDescending { it.linesHere }
        val top = sorted.take(3).toMutableList()
        val rid = pick.line.roleId
        if (rid != null && top.none { it.id == rid }) {
            pick.characters.firstOrNull { it.id == rid }?.let { cur ->
                val rebuilt = listOf(cur) + top.take(2)
                top.clear()
                top.addAll(rebuilt)
            }
        }
        top
    }
    val isNarrator = pick.line.who == null
    val isGroup = pick.line.who != null && pick.line.roleId == null

    Row(
        Modifier.fillMaxWidth().padding(top = 2.dp),
        horizontalArrangement = Arrangement.spacedBy(4.dp),
    ) {
        quickActors.forEach { ch ->
            val selected = pick.line.roleId == ch.id
            Column(
                Modifier
                    .weight(1f)
                    .clip(RoundedCornerShape(10.dp))
                    .pressable(scale = 0.94f, label = ch.name) { choose(CastLinePick.Character(ch.id)) }
                    .padding(vertical = 2.dp),
                horizontalAlignment = Alignment.CenterHorizontally,
                verticalArrangement = Arrangement.spacedBy(4.dp),
            ) {
                CastAvatarCircle(ch.avatar, ch.color, 30, active = selected)
                Text(
                    ch.name,
                    fontSize = 10.5.sp,
                    fontWeight = if (selected) FontWeight.SemiBold else FontWeight.Normal,
                    color = if (selected) YY.c.t1 else YY.c.t2,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                )
            }
        }
        Column(
            Modifier
                .weight(1f)
                .clip(RoundedCornerShape(10.dp))
                .pressable(scale = 0.94f, label = t("众人")) { choose(CastLinePick.Group) }
                .padding(vertical = 2.dp),
            horizontalAlignment = Alignment.CenterHorizontally,
            verticalArrangement = Arrangement.spacedBy(4.dp),
        ) {
            CastGhostAvatar(t("众"), 30, active = isGroup)
            Text(
                t("众人"),
                fontSize = 10.5.sp,
                fontWeight = if (isGroup) FontWeight.SemiBold else FontWeight.Normal,
                color = if (isGroup) YY.c.t1 else YY.c.t2,
                maxLines = 1,
            )
        }
        Column(
            Modifier
                .weight(1f)
                .clip(RoundedCornerShape(10.dp))
                .pressable(scale = 0.94f, label = t("旁白")) { choose(CastLinePick.NotSpeech) }
                .padding(vertical = 2.dp),
            horizontalAlignment = Alignment.CenterHorizontally,
            verticalArrangement = Arrangement.spacedBy(4.dp),
        ) {
            CastGhostAvatar(t("旁"), 30, active = isNarrator)
            Text(
                t("旁白"),
                fontSize = 10.5.sp,
                fontWeight = if (isNarrator) FontWeight.SemiBold else FontWeight.Normal,
                color = if (isNarrator) YY.c.t1 else YY.c.t2,
                maxLines = 1,
            )
        }
        Column(
            Modifier
                .weight(1f)
                .clip(RoundedCornerShape(10.dp))
                .pressable(scale = 0.94f, label = t("更多"), onClick = onMore)
                .padding(vertical = 2.dp),
            horizontalAlignment = Alignment.CenterHorizontally,
            verticalArrangement = Arrangement.spacedBy(4.dp),
        ) {
            Box(
                Modifier
                    .size(30.dp)
                    .clip(CircleShape)
                    .border(1.dp, YY.c.line, CircleShape),
                contentAlignment = Alignment.Center,
            ) {
                Icon(Icons.add, t("更多"), tint = YY.c.t2, modifier = Modifier.size(13.dp))
            }
            Text(t("更多"), fontSize = 10.5.sp, color = YY.c.t2, maxLines = 1)
        }
    }
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun SpeakerToneEditor(
    voiceCapability: CastActingCapability,
    voiceName: String,
    direction: String,
    mood: CastMood,
    kind: UtteranceKind,
    onDirectionChange: (String) -> Unit,
    onMoodPick: (CastMood) -> Unit,
    onKindPick: (UtteranceKind) -> Unit,
    onApply: () -> Unit,
    onReset: () -> Unit,
    onOpenCast: (() -> Unit)?,
) {
    Column(verticalArrangement = Arrangement.spacedBy(9.dp)) {
        if (voiceCapability == CastActingCapability.EnumMood) {
            FlowRow(
                horizontalArrangement = Arrangement.spacedBy(6.dp),
                verticalArrangement = Arrangement.spacedBy(6.dp),
                modifier = Modifier.fillMaxWidth(),
            ) {
                CastVoiceHelper.moodChoices.forEach { (m, label) ->
                    val on = m == mood
                    Box(
                        Modifier
                            .clip(CircleShape)
                            .background(if (on) YY.c.card else YY.c.bg)
                            .border(0.5.dp, if (on) YY.c.t1.copy(alpha = 0.28f) else YY.c.line, CircleShape)
                            .pressable(scale = 0.95f, label = label) { onMoodPick(m) }
                            .padding(horizontal = 11.dp, vertical = 5.dp),
                    ) {
                        Text(
                            label,
                            fontSize = 11.5.sp,
                            fontWeight = if (on) FontWeight.SemiBold else FontWeight.Normal,
                            color = if (on) YY.c.t1 else YY.c.t2,
                        )
                    }
                }
            }
        } else {
            // Quick preset chips + <=14-char custom input
            Row(
                Modifier.fillMaxWidth().horizontalScroll(rememberScrollState()),
                horizontalArrangement = Arrangement.spacedBy(5.dp),
            ) {
                CastVoiceHelper.directionPresets.forEach { preset ->
                    val on = direction == preset
                    Box(
                        Modifier
                            .clip(CircleShape)
                            .background(if (on) YY.c.t1.copy(alpha = 0.10f) else YY.c.inset)
                            .border(0.5.dp, if (on) YY.c.t1.copy(alpha = 0.35f) else Color.Transparent, CircleShape)
                            .pressable(scale = 0.95f, label = preset) {
                                onDirectionChange(preset)
                                onApply()
                            }
                            .padding(horizontal = 9.dp, vertical = 4.dp),
                    ) {
                        Text(
                            preset,
                            fontSize = 11.sp,
                            fontWeight = if (on) FontWeight.SemiBold else FontWeight.Normal,
                            color = if (on) YY.c.t1 else YY.c.t2,
                        )
                    }
                }
            }

            Column {
                Row(
                    Modifier.fillMaxWidth().padding(bottom = 6.dp),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(6.dp),
                ) {
                    BasicTextField(
                        value = direction,
                        onValueChange = onDirectionChange,
                        singleLine = true,
                        cursorBrush = SolidColor(YY.c.t1),
                        textStyle = YY.font(12f, family = YY.serif).copy(color = YY.c.t1),
                        decorationBox = { inner ->
                            if (direction.isEmpty()) {
                                Text(
                                    t("描述这句的语气与神态（14 字内）"),
                                    fontSize = 12.sp,
                                    color = YY.c.t3,
                                    maxLines = 1,
                                    overflow = TextOverflow.Ellipsis,
                                )
                            }
                            inner()
                        },
                        modifier = Modifier.weight(1f),
                    )
                    Text("${direction.length}/14", fontSize = 10.5.sp, color = YY.c.t3, style = YY.tnum)
                }
                Box(Modifier.fillMaxWidth().height(0.8.dp).background(YY.c.line))
            }
        }

        Row(
            Modifier.fillMaxWidth(),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(8.dp),
        ) {
            YYSegments(
                items = listOf(
                    UtteranceKind.DIALOGUE to t("开口说"),
                    UtteranceKind.INNER_THOUGHT to t("心里想"),
                ),
                selection = if (kind == UtteranceKind.INNER_THOUGHT) UtteranceKind.INNER_THOUGHT else UtteranceKind.DIALOGUE,
                onSelect = onKindPick,
                small = true,
                modifier = Modifier.width(128.dp),
            )
            Spacer(Modifier.weight(1f))
            if (voiceCapability != CastActingCapability.EnumMood) {
                if (direction.isNotEmpty()) {
                    Text(
                        t("恢复自然"),
                        fontSize = 11.5.sp,
                        color = YY.c.t3,
                        modifier = Modifier.clickable(onClick = onReset).padding(horizontal = 4.dp, vertical = 3.dp),
                    )
                }
                Box(
                    Modifier
                        .height(26.dp)
                        .clip(CircleShape)
                        .background(YY.c.inset)
                        .border(0.5.dp, YY.c.line, CircleShape)
                        .pressable(scale = 0.95f, label = t("应用"), onClick = onApply)
                        .padding(horizontal = 10.dp),
                    contentAlignment = Alignment.Center,
                ) {
                    Text(t("应用"), fontSize = 11.5.sp, fontWeight = FontWeight.SemiBold, color = YY.c.t1)
                }
            } else {
                Text(t("固定情绪"), fontSize = 11.sp, color = YY.c.t3)
            }
        }

        if (voiceCapability == CastActingCapability.Plain) {
            Row(
                Modifier.fillMaxWidth().padding(top = 1.dp),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(6.dp),
            ) {
                Text(
                    t("当前「%@」为平调，语气提示将在声剧或换用带情绪声音后生效", voiceName),
                    fontSize = 10.5.sp,
                    color = YY.c.t3,
                    maxLines = 2,
                    modifier = Modifier.weight(1f),
                )
                if (onOpenCast != null) {
                    Text(
                        t("更换声音"),
                        fontSize = 10.5.sp,
                        fontWeight = FontWeight.Medium,
                        color = YY.c.t2,
                        modifier = Modifier.clickable(onClick = onOpenCast).padding(vertical = 2.dp),
                    )
                }
            }
        }
    }
}

@Composable
private fun SpeakerInlineSearch(
    characters: List<CastCharacter>,
    query: String,
    onQueryChange: (String) -> Unit,
    onBack: () -> Unit,
    onChoose: (CastLinePick) -> Unit,
    onClose: (() -> Unit)?,
) {
    val q = query.trim()
    val filtered = remember(characters, q) {
        if (q.isEmpty()) characters else characters.filter { ch ->
            ch.name.contains(q, ignoreCase = true) || ch.aliases.any { it.contains(q, ignoreCase = true) }
        }
    }
    Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
        Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
            Row(
                Modifier.clickable(onClick = onBack).padding(vertical = 2.dp),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(4.dp),
            ) {
                Icon(Icons.chevronLeft, null, tint = YY.c.t1, modifier = Modifier.size(13.dp))
                Text(t("返回说话人"), fontSize = 12.5.sp, fontWeight = FontWeight.SemiBold, color = YY.c.t1)
            }
            Spacer(Modifier.weight(1f))
            if (onClose != null) {
                Box(
                    Modifier
                        .size(24.dp)
                        .clip(CircleShape)
                        .background(YY.c.inset)
                        .clickable(onClick = onClose),
                    contentAlignment = Alignment.Center,
                ) {
                    Icon(Icons.close, t("关闭"), tint = YY.c.t2, modifier = Modifier.size(11.dp))
                }
            }
        }
        Row(
            Modifier
                .fillMaxWidth()
                .clip(RoundedCornerShape(9.dp))
                .background(YY.c.inset)
                .padding(horizontal = 10.dp, vertical = 7.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(7.dp),
        ) {
            Icon(Icons.search, null, tint = YY.c.t3, modifier = Modifier.size(13.dp))
            BasicTextField(
                value = query,
                onValueChange = onQueryChange,
                singleLine = true,
                cursorBrush = SolidColor(YY.c.t1),
                textStyle = YY.font(11.5f).copy(color = YY.c.t1),
                decorationBox = { inner ->
                    if (query.isEmpty()) Text(t("搜索角色名，或直接输入新名字"), fontSize = 12.sp, color = YY.c.t3)
                    inner()
                },
                modifier = Modifier.weight(1f),
            )
        }
        Column(
            Modifier
                .fillMaxWidth()
                .heightIn(max = 176.dp)
                .clip(RoundedCornerShape(11.dp))
                .background(YY.c.inset)
                .verticalScroll(rememberScrollState()),
        ) {
            filtered.forEach { ch ->
                Row(
                    Modifier
                        .fillMaxWidth()
                        .clickable { onChoose(CastLinePick.Character(ch.id)) }
                        .padding(horizontal = 10.dp, vertical = 8.dp),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(9.dp),
                ) {
                    CastAvatarCircle(ch.avatar, ch.color, 24)
                    Text(ch.name, fontSize = 13.sp, color = YY.c.t1, modifier = Modifier.weight(1f), maxLines = 1, overflow = TextOverflow.Ellipsis)
                    if (ch.linesHere > 0u) {
                        Text(t("%lld 句", ch.linesHere.toLong()), fontSize = 11.sp, color = YY.c.t3, style = YY.tnum)
                    }
                }
            }
            if (q.isNotEmpty() && characters.none { it.name == q }) {
                Row(
                    Modifier
                        .fillMaxWidth()
                        .clickable { onChoose(CastLinePick.NewCharacter(q, CharacterGender.UNKNOWN)) }
                        .padding(horizontal = 10.dp, vertical = 8.dp),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(9.dp),
                ) {
                    Icon(Icons.add, null, tint = YY.c.t2, modifier = Modifier.size(16.dp))
                    Text(t("新建「%@」", q), fontSize = 13.sp, fontWeight = FontWeight.Medium, color = YY.c.t1)
                }
            }
        }
    }
}

// ── Legacy Others Dialog Compatibility ───────────────────────────────────────────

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
                        items = listOf(CharacterGender.UNKNOWN to t("未定"), CharacterGender.M to t("男"), CharacterGender.F to t("女")),
                        selection = gender,
                        onSelect = { gender = it },
                        modifier = Modifier.weight(1f),
                    )
                    YYButton(t("新建「%@」", trimmed), kind = ButtonKind.Main, size = ButtonSize.Small) {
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
