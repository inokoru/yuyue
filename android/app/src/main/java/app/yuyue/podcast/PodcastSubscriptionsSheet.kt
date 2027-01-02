package app.yuyue.podcast

import android.content.ClipData
import android.content.ClipboardManager
import android.content.Context
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.defaultMinSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.Text
import androidx.compose.material3.rememberModalBottomSheetState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import app.yuyue.design.Icons
import app.yuyue.design.YY
import app.yuyue.design.YYSheetDragHandle
import app.yuyue.design.pressable
import app.yuyue.t
import kotlinx.coroutines.launch
import uniffi.yuyue_core.PodcastChannel
import uniffi.yuyue_core.PodcastUnsubscribeImpact
import uniffi.yuyue_core.PodcastUnsubscribeReceipt

data class PodcastUnsubscribeTarget(
    val channel: PodcastChannel,
    val impact: PodcastUnsubscribeImpact,
)

object PodcastUnsubscribeCopy {
    fun impactMessage(impact: PodcastUnsubscribeImpact): String {
        val removable = impact.removableEpisodes.toInt()
        val clips = impact.preservedClips.toInt()
        return when {
            removable > 0 && clips > 0 ->
                t("取消订阅后，不再自动获取该频道的新节目，并从「收听台」移除 %lld 期未收听的单集。已保存的 %lld 条「原声书摘」将始终保留。", removable, clips)
            removable > 0 ->
                t("取消订阅后，不再自动获取该频道的新节目，并从「收听台」移除 %lld 期未收听的单集。", removable)
            clips > 0 ->
                t("取消订阅后，不再自动获取该频道的新节目。已保存的 %lld 条「原声书摘」将始终保留。", clips)
            else ->
                t("取消订阅后，不再自动获取该频道的新节目。")
        }
    }

    fun toastTitle(receipt: PodcastUnsubscribeReceipt): String =
        t("已取消订阅《%@》", receipt.channelTitle)

    fun toastDetail(receipt: PodcastUnsubscribeReceipt): String {
        val clips = receipt.preservedClipCount.toInt()
        val kept = receipt.keptEpisodeCount.toInt()
        return when {
            clips > 0 && kept > 0 -> t("已保留 %lld 条原声书摘与 %lld 期已存单集", clips, kept)
            clips > 0 -> t("已保留 %lld 条原声书摘", clips)
            kept > 0 -> t("已保留 %lld 期已存单集", kept)
            else -> ""
        }
    }

    fun copyRssLink(context: Context, channel: PodcastChannel) {
        val cm = context.getSystemService(Context.CLIPBOARD_SERVICE) as? ClipboardManager ?: return
        cm.setPrimaryClip(ClipData.newPlainText("", channel.feedUrl))
    }
}

@Composable
fun PodcastChannelMenuButton(
    channel: PodcastChannel,
    singleShow: Boolean,
    onRefresh: () -> Unit,
    onCopyRss: () -> Unit,
    onUnsubscribe: () -> Unit,
) {
    var expanded by remember(channel.id) { mutableStateOf(false) }
    val shape = RoundedCornerShape(8.dp)
    Box {
        if (singleShow) {
            Row(
                modifier = Modifier
                    .height(24.dp)
                    .clip(shape)
                    .background(YY.c.card)
                    .border(0.5.dp, YY.c.pillLine, shape)
                    .pressable(label = t("已订阅"), scale = 0.96f) { expanded = true }
                    .padding(horizontal = 8.5.dp)
                    .testTag("yy.podcast.channelMenu.${channel.id}"),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(3.5.dp),
            ) {
                Text(t("已订阅"), fontSize = 11.sp, color = YY.c.t1, maxLines = 1)
                Icon(Icons.chevronDown, null, tint = YY.c.t2, modifier = Modifier.size(10.dp))
            }
        } else {
            Box(
                modifier = Modifier
                    .defaultMinSize(minWidth = 32.dp, minHeight = 32.dp)
                    .clip(shape)
                    .pressable(label = t("频道操作"), scale = 0.94f) { expanded = true }
                    .testTag("yy.podcast.channelMenu.${channel.id}"),
                contentAlignment = Alignment.Center,
            ) {
                Icon(Icons.more, t("频道操作"), tint = YY.c.t3, modifier = Modifier.size(16.dp))
            }
        }

        DropdownMenu(
            expanded = expanded,
            onDismissRequest = { expanded = false },
            containerColor = YY.c.card,
            shape = RoundedCornerShape(14.dp),
        ) {
            DropdownMenuItem(
                text = { Text(t("立即刷新频道"), color = YY.c.t1) },
                leadingIcon = { Icon(Icons.clockwise, null, tint = YY.c.t2, modifier = Modifier.size(17.dp)) },
                onClick = { expanded = false; onRefresh() },
            )
            DropdownMenuItem(
                text = { Text(t("复制 RSS 链接"), color = YY.c.t1) },
                leadingIcon = { Icon(Icons.link, null, tint = YY.c.t2, modifier = Modifier.size(17.dp)) },
                onClick = { expanded = false; onCopyRss() },
            )
            HorizontalDivider(color = YY.c.line, thickness = 0.5.dp)
            DropdownMenuItem(
                text = { Text(t("取消订阅"), color = YY.c.danger) },
                leadingIcon = { Icon(Icons.delete, null, tint = YY.c.danger, modifier = Modifier.size(17.dp)) },
                onClick = { expanded = false; onUnsubscribe() },
            )
        }
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun PodcastSubscriptionsSheet(
    hub: PodcastHub,
    activeShowKey: String? = null,
    onSelectShow: (String) -> Unit,
    onRefreshedAll: (Int) -> Unit,
    onRequestUnsubscribe: (PodcastChannel) -> Unit,
    onDismiss: () -> Unit,
) {
    val scope = rememberCoroutineScope()
    var refreshing by remember { mutableStateOf(false) }

    ModalBottomSheet(
        onDismissRequest = onDismiss,
        sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true),
        containerColor = YY.c.card,
        dragHandle = { YYSheetDragHandle() },
    ) {
        Column(
            modifier = Modifier
                .fillMaxWidth()
                .padding(bottom = 24.dp),
        ) {
            Row(
                modifier = Modifier
                    .fillMaxWidth()
                    .padding(horizontal = 18.dp, vertical = 6.dp),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(8.dp),
            ) {
                Text(
                    t("已订阅频道（%lld）", hub.channels.size),
                    fontFamily = YY.serif,
                    fontSize = 16.sp,
                    color = YY.c.t1,
                    modifier = Modifier.weight(1f),
                )
                if (hub.channels.isNotEmpty()) {
                    PodcastPaperPill(
                        title = if (refreshing) t("刷新中…") else t("全部刷新"),
                        icon = Icons.clockwise,
                        enabled = !refreshing,
                        height = 26.dp,
                        horizontalPadding = 10.dp,
                    ) {
                        if (refreshing) return@PodcastPaperPill
                        refreshing = true
                        scope.launch {
                            val count = hub.channels.size
                            hub.refreshAllChannels()
                            refreshing = false
                            onRefreshedAll(count)
                        }
                    }
                }
            }

            HorizontalDivider(color = YY.c.line, thickness = 0.5.dp, modifier = Modifier.padding(top = 6.dp))

            if (hub.channels.isEmpty()) {
                Text(
                    t("暂无已订阅频道"),
                    fontSize = 13.sp,
                    color = YY.c.t3,
                    modifier = Modifier
                        .align(Alignment.CenterHorizontally)
                        .padding(vertical = 32.dp),
                )
            } else {
                Column(
                    modifier = Modifier
                        .fillMaxWidth()
                        .heightIn(max = 420.dp)
                        .verticalScroll(rememberScrollState())
                        .padding(horizontal = 16.dp, vertical = 6.dp),
                ) {
                    hub.channels.forEach { ch ->
                        val showKey = ch.title.ifBlank { ch.id }
                        val isActive = activeShowKey == showKey
                        val epCount = hub.allIssues.count { it.channelId == ch.id }
                        val meta = listOf(ch.author.trim(), t("已同步 %lld 期", epCount))
                            .filter { it.isNotEmpty() }
                            .joinToString(" · ")
                        val rowShape = RoundedCornerShape(10.dp)
                        Row(
                            modifier = Modifier
                                .fillMaxWidth()
                                .clip(rowShape)
                                .background(if (isActive) YY.c.inset else Color.Transparent)
                                .padding(horizontal = 8.dp, vertical = 8.dp),
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(8.dp),
                        ) {
                            Row(
                                modifier = Modifier
                                    .weight(1f)
                                    .clickable { onSelectShow(showKey) },
                                verticalAlignment = Alignment.CenterVertically,
                                horizontalArrangement = Arrangement.spacedBy(10.dp),
                            ) {
                                PodcastShowMark(title = showKey, artworkURL = ch.artworkUrl, size = 28.dp)
                                Column(Modifier.weight(1f)) {
                                    Text(
                                        showKey,
                                        fontSize = 13.5.sp,
                                        fontWeight = FontWeight.Medium,
                                        color = YY.c.t1,
                                        maxLines = 1,
                                        overflow = TextOverflow.Ellipsis,
                                    )
                                    Text(
                                        meta,
                                        fontSize = 11.5.sp,
                                        color = YY.c.t3,
                                        style = YY.tnum,
                                        maxLines = 1,
                                        overflow = TextOverflow.Ellipsis,
                                    )
                                }
                            }
                            val btnShape = RoundedCornerShape(8.dp)
                            Box(
                                modifier = Modifier
                                    .height(26.dp)
                                    .clip(btnShape)
                                    .background(YY.c.card)
                                    .border(0.5.dp, YY.c.pillLine, btnShape)
                                    .pressable(label = t("查看"), scale = 0.96f) { onSelectShow(showKey) }
                                    .padding(horizontal = 9.dp),
                                contentAlignment = Alignment.Center,
                            ) {
                                Text(t("查看"), fontSize = 11.5.sp, color = YY.c.t1, maxLines = 1)
                            }
                            Box(
                                modifier = Modifier
                                    .height(26.dp)
                                    .clip(btnShape)
                                    .border(0.5.dp, YY.c.pillLine, btnShape)
                                    .pressable(label = t("退订"), scale = 0.96f) { onRequestUnsubscribe(ch) }
                                    .padding(horizontal = 9.dp)
                                    .testTag("yy.podcast.unsubscribe.${ch.id}"),
                                contentAlignment = Alignment.Center,
                            ) {
                                Text(t("退订"), fontSize = 11.5.sp, color = YY.c.t2, maxLines = 1)
                            }
                        }
                    }
                }
            }
        }
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun PodcastUnsubscribeConfirmSheet(
    target: PodcastUnsubscribeTarget,
    onCancel: () -> Unit,
    onConfirm: (Boolean) -> Unit,
) {
    var keepSaved by remember(target.channel.id) { mutableStateOf(true) }
    val ch = target.channel
    val impact = target.impact
    val showTitle = ch.title.ifBlank { ch.id }
    val subtitle = listOf(ch.author.trim(), t("已同步 %lld 期", impact.totalEpisodes.toInt()))
        .filter { it.isNotEmpty() }
        .joinToString(" · ")
    val keptCount = impact.keptSavedEpisodes.toInt()
    val leafShape = RoundedCornerShape(10.dp)

    ModalBottomSheet(
        onDismissRequest = onCancel,
        sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true),
        containerColor = YY.c.card,
        dragHandle = { YYSheetDragHandle() },
    ) {
        Column(
            modifier = Modifier
                .fillMaxWidth()
                .padding(horizontal = 20.dp)
                .padding(bottom = 26.dp),
            verticalArrangement = Arrangement.spacedBy(13.dp),
        ) {
            Row(
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(12.dp),
            ) {
                PodcastShowMark(title = showTitle, artworkURL = ch.artworkUrl, size = 38.dp)
                Column(Modifier.weight(1f)) {
                    Text(
                        t("取消订阅《%@》", showTitle),
                        fontFamily = YY.serif,
                        fontSize = 17.sp,
                        color = YY.c.t1,
                        maxLines = 2,
                        overflow = TextOverflow.Ellipsis,
                    )
                    Text(
                        subtitle,
                        fontSize = 11.5.sp,
                        color = YY.c.t3,
                        style = YY.tnum,
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis,
                    )
                }
            }

            Text(
                PodcastUnsubscribeCopy.impactMessage(impact),
                fontSize = 13.sp,
                lineHeight = 20.sp,
                color = YY.c.t2,
            )

            Row(
                modifier = Modifier
                    .fillMaxWidth()
                    .clip(leafShape)
                    .background(YY.c.inset.copy(alpha = 0.72f))
                    .border(0.5.dp, YY.c.line, leafShape)
                    .clickable { keepSaved = !keepSaved }
                    .padding(12.dp)
                    .testTag("yy.podcast.unsubscribe.keepSaved"),
                verticalAlignment = Alignment.Top,
                horizontalArrangement = Arrangement.spacedBy(10.dp),
            ) {
                Icon(
                    if (keepSaved) Icons.checkCircleFill else Icons.circle,
                    contentDescription = null,
                    tint = if (keepSaved) YY.c.t1 else YY.c.t3,
                    modifier = Modifier.padding(top = 1.dp).size(18.dp),
                )
                Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
                    Text(
                        t("保留已下载音频、有进度及「稍后听」单集"),
                        fontSize = 12.5.sp,
                        fontWeight = FontWeight.Medium,
                        color = YY.c.t1,
                    )
                    Text(
                        if (keptCount > 0) {
                            t("当前有 %lld 期符合条件，取消订阅后仍可在本地继续收听", keptCount)
                        } else {
                            t("当前暂无已下载或「稍后听」单集")
                        },
                        fontSize = 11.5.sp,
                        color = YY.c.t3,
                    )
                }
            }

            Row(
                modifier = Modifier.fillMaxWidth().padding(top = 2.dp),
                horizontalArrangement = Arrangement.spacedBy(9.dp, Alignment.End),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                PodcastPaperPill(
                    title = t("取消"),
                    height = 34.dp,
                    horizontalPadding = 16.dp,
                    onClick = onCancel,
                )
                val dangerShape = RoundedCornerShape(9.dp)
                Box(
                    modifier = Modifier
                        .height(34.dp)
                        .clip(dangerShape)
                        .background(YY.c.danger)
                        .pressable(label = t("取消订阅"), scale = 0.97f) { onConfirm(keepSaved) }
                        .padding(horizontal = 16.dp)
                        .testTag("yy.podcast.unsubscribe.confirm"),
                    contentAlignment = Alignment.Center,
                ) {
                    Text(
                        t("取消订阅"),
                        fontSize = 12.5.sp,
                        fontWeight = FontWeight.Medium,
                        color = Color.White,
                        maxLines = 1,
                    )
                }
            }
        }
    }
}
