package app.yuyue.shelf

import androidx.compose.animation.Crossfade
import androidx.compose.animation.animateColorAsState
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableLongStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.draw.clip
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import app.yuyue.design.Icons
import app.yuyue.design.YY
import app.yuyue.design.YYMotion
import app.yuyue.me.ago
import app.yuyue.sync.Sync
import app.yuyue.t
import kotlinx.coroutines.delay

/** Pure display state for the shelf sync status indicator (#193, unit-tested on JVM). */
object ShelfSyncStatus {
    enum class Tone { Syncing, Ok, Failed }

    data class Presentation(
        val tone: Tone,
        val label: String,
        val canSyncNow: Boolean,
    )

    fun resolve(
        on: Boolean,
        state: Sync.State,
        lastSynced: Long?,
        conflictCount: Int = 0,
        nowMs: Long = System.currentTimeMillis(),
        formatAgo: (Long, Long) -> String = ::ago,
        tr: (String) -> String = ::t,
    ): Presentation? {
        if (!on && state == Sync.State.Idle) return null
        return when (state) {
            Sync.State.Syncing -> Presentation(
                tone = Tone.Syncing,
                label = tr("正在同步…"),
                canSyncNow = false,
            )
            is Sync.State.Failed -> Presentation(
                tone = Tone.Failed,
                label = tr("同步未成功"),
                canSyncNow = on,
            )
            Sync.State.Idle -> {
                if (conflictCount > 0) {
                    Presentation(
                        tone = Tone.Failed,
                        label = tr("同步冲突"),
                        canSyncNow = true,
                    )
                } else {
                    val label = if (lastSynced != null) {
                        "${tr("已同步")} · ${formatAgo(lastSynced, nowMs)}"
                    } else {
                        tr("已连接")
                    }
                    Presentation(
                        tone = Tone.Ok,
                        label = label,
                        canSyncNow = true,
                    )
                }
            }
        }
    }
}

/**
 * Quiet capsule indicator under the shelf title showing live sync state (#193):
 * tapping the status opens the full Sync page; tapping the sync icon triggers an immediate sync.
 */
@Composable
fun ShelfSyncIndicator(
    sync: Sync,
    onOpenSync: () -> Unit,
    modifier: Modifier = Modifier,
) {
    var nowMs by remember { mutableLongStateOf(System.currentTimeMillis()) }
    LaunchedEffect(sync.on, sync.lastSynced, sync.state) {
        nowMs = System.currentTimeMillis()
        while (sync.on || sync.state != Sync.State.Idle) {
            delay(30_000L)
            nowMs = System.currentTimeMillis()
        }
    }
    val model = ShelfSyncStatus.resolve(
        on = sync.on,
        state = sync.state,
        lastSynced = sync.lastSynced,
        conflictCount = sync.conflicts.size,
        nowMs = nowMs,
    ) ?: return

    val tint = YY.tint
    val targetDot = when (model.tone) {
        ShelfSyncStatus.Tone.Syncing -> tint.accent
        ShelfSyncStatus.Tone.Failed -> YY.c.danger
        ShelfSyncStatus.Tone.Ok -> YY.c.ok
    }
    val dotColor by animateColorAsState(targetDot, YYMotion.standard(), label = "shelfSyncDot")
    val textColor = if (model.tone == ShelfSyncStatus.Tone.Failed) YY.c.danger else YY.c.t2

    Row(
        modifier = modifier
            .heightIn(min = 30.dp)
            .clip(CircleShape)
            .background(YY.c.card)
            .border(0.5.dp, YY.c.line, CircleShape),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Row(
            Modifier
                .testTag("yy.shelf.syncStatus")
                .clip(CircleShape)
                .clickable(onClickLabel = t("同步"), onClick = onOpenSync)
                .padding(start = 10.dp, end = if (sync.on) 8.dp else 10.dp, top = 5.dp, bottom = 5.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(7.dp),
        ) {
            Box(Modifier.size(12.dp), contentAlignment = Alignment.Center) {
                Crossfade(model.tone == ShelfSyncStatus.Tone.Syncing, animationSpec = YYMotion.quick(), label = "shelfSyncMark") { syncing ->
                    if (syncing) {
                        CircularProgressIndicator(
                            modifier = Modifier.size(11.dp),
                            strokeWidth = 1.6.dp,
                            color = dotColor,
                        )
                    } else {
                        Box(
                            Modifier
                                .size(7.dp)
                                .clip(CircleShape)
                                .background(dotColor),
                        )
                    }
                }
            }
            Text(
                text = model.label,
                style = YY.font(11.5f, tnum = true),
                color = textColor,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis,
            )
        }
        if (sync.on) {
            Box(Modifier.width(0.5.dp).height(14.dp).background(YY.c.line))
            Box(
                Modifier
                    .size(width = 32.dp, height = 30.dp)
                    .testTag("yy.shelf.syncNow")
                    .clip(CircleShape)
                    .clickable(enabled = model.canSyncNow, onClickLabel = t("立即同步")) {
                        sync.now(force = true)
                    }
                    .semantics { contentDescription = t("立即同步") }
                    .alpha(if (model.canSyncNow) 1f else 0.35f),
                contentAlignment = Alignment.Center,
            ) {
                Icon(Icons.sync, t("立即同步"), tint = YY.c.t2, modifier = Modifier.size(13.dp))
            }
        }
    }
}
