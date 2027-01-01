package app.yuyue.reader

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
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.statusBars
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.windowInsetsPadding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.LinearProgressIndicator
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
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
import app.yuyue.design.Icons
import app.yuyue.design.YY
import app.yuyue.design.fullScreenDialogTopPadding
import app.yuyue.design.pressable
import app.yuyue.speech.TheatreWorker
import app.yuyue.t
import uniffi.yuyue_core.TheatreEngine
import uniffi.yuyue_core.TheatreEpisode
import uniffi.yuyue_core.TheatreScene
import uniffi.yuyue_core.TheatreStatus
import uniffi.yuyue_core.YuyueCore
import java.io.File

private enum class PipelineStageState { Done, Now, Wait, Fail }

/**
 * 06 Theatre Progress Screen (生成中 · 无底部悬空大胶囊，行内「从第 1 段听起」).
 */
@Composable
internal fun TheatreProgressSheetContent(
    core: YuyueCore,
    dataDir: File,
    bookId: String,
    bookTitle: String,
    section: UInt,
    chapterTitle: String,
    language: String,
    defaultNarratorId: String,
    preferredEngine: TheatreEngine,
    episode: TheatreEpisode?,
    onOpenStage: (UInt, UInt) -> Unit,
    onMinimize: () -> Unit,
) {
    val job = TheatreWorker.jobStates[TheatreWorker.episodeKey(bookId, section)] ?: TheatreWorker.JobState.Idle
    val batch = TheatreWorker.batchByBook[bookId]
    val scenes = episode?.scenes.orEmpty()
    val readyScenes = remember(scenes) { scenes.filter { TheatreWorker.playableRelPath(it) != null } }
    val isFailed = job is TheatreWorker.JobState.Failed

    val percent = when (job) {
        is TheatreWorker.JobState.Scripting ->
            ((job.part.coerceAtLeast(1).toDouble() / job.totalParts.coerceAtLeast(1).toDouble()) * 22.0).toInt().coerceAtMost(24)
        is TheatreWorker.JobState.Rendering ->
            (24 + ((job.done + 0.45) / job.total.coerceAtLeast(1).toDouble() * 70.0).toInt()).coerceAtMost(96)
        is TheatreWorker.JobState.Retaking -> 80
        is TheatreWorker.JobState.Failed ->
            ((readyScenes.size.toDouble() / scenes.size.coerceAtLeast(4).toDouble()) * 90.0).toInt().coerceAtLeast(15)
        TheatreWorker.JobState.Idle -> if (episode?.status == TheatreStatus.READY) 100 else 12
    }

    val subtitleText = when (job) {
        is TheatreWorker.JobState.Scripting -> t("正在编排声音导演分镜")
        is TheatreWorker.JobState.Rendering -> t("预计还需约 %lld 分钟", (job.total - job.done).coerceAtLeast(1).toLong())
        is TheatreWorker.JobState.Retaking -> t("正在重做第 %lld 段", (job.sceneIndex.toInt() + 1).toLong())
        is TheatreWorker.JobState.Failed -> t("部分段落暂时生成失败")
        TheatreWorker.JobState.Idle -> if (episode?.status == TheatreStatus.READY) t("全部段落已就绪") else t("正在准备任务")
    }

    val renderingCounter = when (job) {
        is TheatreWorker.JobState.Rendering -> "${minOf(job.total, job.done + 1)} / ${job.total}"
        else -> if (scenes.isNotEmpty()) "${readyScenes.size} / ${scenes.size}" else ""
    }

    fun stageState(idx: Int): PipelineStageState {
        val cur = when (job) {
            is TheatreWorker.JobState.Scripting -> 1
            is TheatreWorker.JobState.Rendering, is TheatreWorker.JobState.Retaking, is TheatreWorker.JobState.Failed -> 2
            TheatreWorker.JobState.Idle -> if (episode?.status == TheatreStatus.READY) 4 else 0
        }
        if (idx == 2 && isFailed) return PipelineStageState.Fail
        return when {
            cur > idx -> PipelineStageState.Done
            cur == idx -> PipelineStageState.Now
            else -> PipelineStageState.Wait
        }
    }

    var menuOpen by remember { mutableStateOf(false) }

    Column(
        Modifier
            .fillMaxSize()
            .background(YY.c.bg)
            .fullScreenDialogTopPadding()
            .navigationBarsPadding(),
    ) {
        // Top bar: 收起 | 生成中 | ⋯
        Row(
            Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 12.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            Text(
                t("收起"),
                fontSize = 13.5.sp,
                fontWeight = FontWeight.Medium,
                color = YY.c.t2,
                modifier = Modifier.width(56.dp).clickable(onClick = onMinimize).padding(vertical = 4.dp),
            )
            Column(Modifier.weight(1f), horizontalAlignment = Alignment.CenterHorizontally) {
                Text(t("生成中"), fontSize = 15.sp, fontWeight = FontWeight.SemiBold, color = YY.c.t1)
                Text(
                    "$bookTitle · ${t("声剧")}",
                    fontSize = 11.sp,
                    color = YY.c.t3,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                )
            }
            Box(Modifier.width(56.dp), contentAlignment = Alignment.CenterEnd) {
                Box(
                    Modifier
                        .size(32.dp)
                        .clip(CircleShape)
                        .background(YY.c.card)
                        .border(0.5.dp, YY.c.line, CircleShape)
                        .pressable(scale = 0.92f, label = t("更多")) { menuOpen = true },
                    contentAlignment = Alignment.Center,
                ) {
                    Icon(Icons.more, t("更多"), tint = YY.c.t1, modifier = Modifier.size(15.dp))
                }
                DropdownMenu(
                    expanded = menuOpen,
                    onDismissRequest = { menuOpen = false },
                    containerColor = YY.c.card,
                    shape = RoundedCornerShape(14.dp),
                ) {
                    DropdownMenuItem(
                        leadingIcon = { Icon(Icons.close, null, tint = YY.c.danger, modifier = Modifier.size(15.dp)) },
                        text = { Text(t("取消生成"), fontSize = 13.5.sp, color = YY.c.danger) },
                        onClick = {
                            menuOpen = false
                            TheatreWorker.cancel(bookId, section)
                            onMinimize()
                        },
                    )
                }
            }
        }

        Column(
            Modifier
                .weight(1f)
                .verticalScroll(rememberScrollState())
                .padding(horizontal = 18.dp)
                .padding(bottom = 28.dp),
            verticalArrangement = Arrangement.spacedBy(14.dp),
        ) {
            if (batch != null && batch.totalChapters > 1) {
                Row(
                    Modifier
                        .fillMaxWidth()
                        .clip(RoundedCornerShape(11.dp))
                        .background(YY.c.card)
                        .padding(horizontal = 12.dp, vertical = 9.dp),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    Text(
                        t("正在处理第 %lld / %lld 章 · %@", (batch.doneChapters + 1).toLong(), batch.totalChapters.toLong(), chapterTitle),
                        fontSize = 12.sp,
                        fontWeight = FontWeight.Medium,
                        color = YY.c.t1,
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis,
                        modifier = Modifier.weight(1f),
                    )
                    Text(
                        t("后续 %lld 章排队中", (batch.totalChapters - batch.doneChapters - 1).coerceAtLeast(0).toLong()),
                        fontSize = 11.5.sp,
                        color = YY.c.t3,
                    )
                }
            }

            // Big percentage + neutral/semantic progress bar
            Column(Modifier.fillMaxWidth().padding(vertical = 6.dp), horizontalAlignment = Alignment.CenterHorizontally) {
                Row(verticalAlignment = Alignment.Bottom, horizontalArrangement = Arrangement.spacedBy(2.dp)) {
                    Text("$percent", fontSize = 40.sp, fontWeight = FontWeight.Bold, color = YY.c.t1, style = YY.tnum)
                    Text("%", fontSize = 18.sp, fontWeight = FontWeight.SemiBold, color = YY.c.t3, modifier = Modifier.padding(bottom = 6.dp))
                }
                Text(subtitleText, fontSize = 12.5.sp, color = YY.c.t2)
                LinearProgressIndicator(
                    progress = { (percent / 100f).coerceIn(0f, 1f) },
                    modifier = Modifier.fillMaxWidth().padding(top = 10.dp).height(4.dp).clip(CircleShape),
                    color = when {
                        isFailed -> YY.c.danger
                        percent >= 100 -> YY.c.ok
                        else -> YY.c.t1
                    },
                    trackColor = YY.c.inset,
                )
            }

            // 4-step pipeline
            Column(
                Modifier
                    .fillMaxWidth()
                    .clip(RoundedCornerShape(15.dp))
                    .background(YY.c.card)
                    .border(0.5.dp, YY.c.line, RoundedCornerShape(15.dp)),
            ) {
                ProgressStageRow(t("读取章节"), stageState(0), chapterTitle)
                HorizontalDivider(color = YY.c.line, thickness = 0.5.dp, modifier = Modifier.padding(horizontal = 14.dp))
                ProgressStageRow(t("拆分段落"), stageState(1), episode?.let { t("%lld 段", it.scenes.size.toLong()) }.orEmpty())
                HorizontalDivider(color = YY.c.line, thickness = 0.5.dp, modifier = Modifier.padding(horizontal = 14.dp))
                ProgressStageRow(t("逐段生成"), stageState(2), renderingCounter)
                HorizontalDivider(color = YY.c.line, thickness = 0.5.dp, modifier = Modifier.padding(horizontal = 14.dp))
                ProgressStageRow(t("整理完成"), stageState(3), "")
            }

            if (job is TheatreWorker.JobState.Failed) {
                Row(
                    Modifier
                        .fillMaxWidth()
                        .clip(RoundedCornerShape(12.dp))
                        .background(YY.c.danger.copy(alpha = 0.10f))
                        .padding(12.dp),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(10.dp),
                ) {
                    Text(job.message, fontSize = 12.sp, color = YY.c.t1, modifier = Modifier.weight(1f))
                    Text(
                        t("重试"),
                        fontSize = 12.sp,
                        fontWeight = FontWeight.SemiBold,
                        color = YY.c.danger,
                        modifier = Modifier.clickable {
                            TheatreWorker.renderMissingScenes(
                                core = core,
                                dataDir = dataDir,
                                bookId = bookId,
                                section = section,
                                language = language,
                                defaultNarratorId = defaultNarratorId,
                                preferredEngine = preferredEngine,
                            )
                        }.padding(horizontal = 6.dp, vertical = 4.dp),
                    )
                }
            }

            // 2-col Scene Grid with inline header pill 「从第 1 段听起」
            if (scenes.isNotEmpty()) {
                Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                    Text(t("%lld 段进度", scenes.size.toLong()), fontSize = 12.5.sp, fontWeight = FontWeight.SemiBold, color = YY.c.t2)
                    Spacer(Modifier.weight(1f))
                    val firstReady = readyScenes.firstOrNull()
                    if (firstReady != null) {
                        Row(
                            Modifier
                                .height(26.dp)
                                .shadow(2.dp, CircleShape, ambientColor = Color.Black.copy(alpha = 0.06f))
                                .clip(CircleShape)
                                .background(YY.c.card)
                                .border(0.5.dp, YY.c.line, CircleShape)
                                .pressable(scale = 0.94f, label = t("从第 1 段听起")) {
                                    onOpenStage(section, firstReady.sceneIndex)
                                }
                                .padding(horizontal = 10.dp),
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(4.dp),
                        ) {
                            Icon(Icons.play, null, tint = YY.c.t1, modifier = Modifier.size(9.dp))
                            Text(t("从第 1 段听起"), fontSize = 11.5.sp, fontWeight = FontWeight.SemiBold, color = YY.c.t1)
                        }
                    } else {
                        Text(t("准备中"), fontSize = 11.5.sp, color = YY.c.t3)
                    }
                }

                ProgressSceneGrid(
                    scenes = scenes,
                    job = job,
                    onTapReady = { sc -> onOpenStage(section, sc.sceneIndex) },
                )
            }

            Text(
                t("点左上角「收起」可先去看书，任务在后台继续，完成后自动保存在「有声」中。"),
                fontSize = 12.sp,
                color = YY.c.t3,
                modifier = Modifier.padding(top = 2.dp),
            )
        }
    }
}

@Composable
private fun ProgressStageRow(title: String, state: PipelineStageState, value: String) {
    Row(
        Modifier.fillMaxWidth().height(44.dp).padding(horizontal = 14.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(10.dp),
    ) {
        Box(Modifier.size(18.dp), contentAlignment = Alignment.Center) {
            when (state) {
                PipelineStageState.Done -> Icon(Icons.checkCircleFill, null, tint = YY.c.ok, modifier = Modifier.size(17.dp))
                PipelineStageState.Now -> CircularProgressIndicator(Modifier.size(14.dp), strokeWidth = 1.8.dp, color = YY.c.t1)
                PipelineStageState.Fail -> Icon(Icons.xmarkCircle, null, tint = YY.c.danger, modifier = Modifier.size(17.dp))
                PipelineStageState.Wait -> Box(Modifier.size(15.dp).border(1.5.dp, YY.c.line, CircleShape))
            }
        }
        Text(
            title,
            fontSize = 13.5.sp,
            color = if (state == PipelineStageState.Wait) YY.c.t3 else YY.c.t1,
            modifier = Modifier.weight(1f),
        )
        if (value.isNotEmpty()) {
            Text(value, fontSize = 12.sp, color = YY.c.t3, style = YY.tnum, maxLines = 1, overflow = TextOverflow.Ellipsis)
        }
    }
}

@Composable
private fun ProgressSceneGrid(
    scenes: List<TheatreScene>,
    job: TheatreWorker.JobState,
    onTapReady: (TheatreScene) -> Unit,
) {
    val rows = remember(scenes) { scenes.chunked(2) }
    Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
        rows.forEach { pair ->
            Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                pair.forEach { sc ->
                    val ready = TheatreWorker.playableRelPath(sc) != null
                    val active = when (job) {
                        is TheatreWorker.JobState.Rendering -> job.done.toUInt() == sc.sceneIndex
                        is TheatreWorker.JobState.Retaking -> job.sceneIndex == sc.sceneIndex
                        else -> false
                    }
                    Row(
                        Modifier
                            .weight(1f)
                            .clip(RoundedCornerShape(12.dp))
                            .background(if (ready) YY.c.ok.copy(alpha = 0.09f) else YY.c.card)
                            .border(
                                width = if (active) 1.2.dp else 0.6.dp,
                                color = when {
                                    active -> YY.c.t1.copy(alpha = 0.45f)
                                    ready -> YY.c.ok.copy(alpha = 0.42f)
                                    else -> YY.c.line
                                },
                                shape = RoundedCornerShape(12.dp),
                            )
                            .clickable(enabled = ready) { onTapReady(sc) }
                            .padding(horizontal = 11.dp, vertical = 10.dp),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(6.dp),
                    ) {
                        Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
                            Text(
                                "${sc.sceneIndex.toInt() + 1}. ${sc.title}",
                                fontSize = 12.5.sp,
                                fontWeight = FontWeight.SemiBold,
                                color = if (ready) YY.c.ok else YY.c.t1,
                                maxLines = 1,
                                overflow = TextOverflow.Ellipsis,
                            )
                            Text(
                                when {
                                    ready -> t("已就绪 · 点击试听")
                                    active -> t("生成中")
                                    else -> t("等待中")
                                },
                                fontSize = 11.sp,
                                color = if (ready) YY.c.ok.copy(alpha = 0.88f) else YY.c.t3,
                                maxLines = 1,
                            )
                        }
                        if (ready) {
                            Icon(Icons.play, null, tint = YY.c.ok, modifier = Modifier.size(11.dp))
                        } else if (active) {
                            CircularProgressIndicator(Modifier.size(12.dp), strokeWidth = 1.6.dp, color = YY.c.t2)
                        }
                    }
                }
                if (pair.size == 1) Spacer(Modifier.weight(1f))
            }
        }
    }
}
