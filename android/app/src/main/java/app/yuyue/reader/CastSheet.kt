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
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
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
import app.yuyue.t
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import uniffi.yuyue_core.BubbleLine
import uniffi.yuyue_core.CastCharacter
import uniffi.yuyue_core.CastLinePick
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

@Composable
private fun CastAvatarCircle(avatar: String, hex: String, sizeDp: Int) {
    Box(
        Modifier.size(sizeDp.dp).clip(CircleShape).background(castHexColor(hex)),
        contentAlignment = Alignment.Center,
    ) {
        Text(avatar, fontSize = (sizeDp * 0.45f).sp, fontWeight = FontWeight.SemiBold, color = Color.White)
    }
}
