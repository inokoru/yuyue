package app.yuyue.me

import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.ExperimentalMaterial3Api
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
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import app.yuyue.design.ButtonKind
import app.yuyue.design.ButtonSize
import app.yuyue.design.Icons
import app.yuyue.design.YY
import app.yuyue.design.YYButton
import app.yuyue.design.YYField
import app.yuyue.design.YYGroup
import app.yuyue.design.YYLabel
import app.yuyue.design.YYNote
import app.yuyue.design.YYRow
import app.yuyue.design.YYSegments
import app.yuyue.design.YYSheetDragHandle
import app.yuyue.library.RemoteSource
import app.yuyue.shelf.Field
import app.yuyue.sync.KosyncSync
import app.yuyue.t
import kotlinx.coroutines.launch
import uniffi.yuyue_core.KosyncMatchMode
import uniffi.yuyue_core.kosyncNormalizeServerUrl

private enum class KosyncPreset {
    BookOrbit, KOReader, Komga, Custom;

    fun label(): String = when (this) {
        BookOrbit -> "BookOrbit"
        KOReader -> "KOReader"
        Komga -> "Komga"
        Custom -> t("自定义")
    }

    fun placeholder(): String = when (this) {
        BookOrbit -> "https://books.example.com/api/v1/koreader"
        KOReader -> "https://sync.koreader.rocks"
        Komga -> "https://komga.example.com/koreader"
        Custom -> "https://kosync.example.com"
    }

    fun userPlaceholder(): String = when (this) {
        Komga -> t("Komga API 密钥")
        BookOrbit -> t("BookOrbit KOReader 用户名")
        KOReader, Custom -> t("用户名")
    }

    fun passwordPlaceholder(): String = when (this) {
        Komga -> t("可留空（Komga 仅校验密钥）")
        BookOrbit -> t("BookOrbit KOReader 密码")
        KOReader, Custom -> t("密码")
    }

    fun hint(): String = when (this) {
        BookOrbit -> t("在 BookOrbit 设置 → KOReader 创建同步凭据，地址填到 /api/v1/koreader；经 OPDS 导入的书会自动按文件内容匹配。")
        KOReader -> t("使用 KOReader 进度同步账号（sync.koreader.rocks 或自建服务），与 Kindle / Kobo / 墨水屏互通进度。")
        Komga -> t("请为 Komga 账号开启 KOREADER_SYNC 权限并生成 API 密钥，填入用户名，密码可留空。")
        Custom -> t("支持任意兼容 KOReader Sync API v1 的服务端（BookLore、Calibre-Web、自建 kosync 等，支持局域网 http://）。")
    }

    companion object {
        fun detect(url: String): KosyncPreset {
            val lower = url.trim().lowercase()
            return when {
                lower.contains("sync.koreader.rocks") -> KOReader
                lower.contains("/api/v1/koreader") -> BookOrbit
                lower.endsWith("/koreader") || lower.contains("/koreader/") -> Komga
                else -> Custom
            }
        }
    }
}

@Composable
internal fun KosyncSyncSection(kosync: KosyncSync, onOpen: () -> Unit) {
    YYLabel(t("外部进度同步"))
    val failed = kosync.state as? KosyncSync.State.Failed
    val detail = when {
        failed != null -> failed.message
        kosync.state == KosyncSync.State.Syncing -> t("正在同步阅读进度…")
        kosync.isOn -> {
            val host = kosync.hostSummary
            val last = kosync.lastSynced
            if (last != null) "$host · ${ago(last)}" else host.ifEmpty { t("已启用") }
        }
        else -> t("与 BookOrbit、KOReader、Komga 双向同步阅读进度")
    }
    YYGroup {
        row {
            Row(
                Modifier
                    .fillMaxWidth()
                    .testTag("yy.settings.sync.kosync")
                    .clickable(onClick = onOpen)
                    .padding(vertical = YY.s(8)),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(YY.s(10)),
            ) {
                Box(
                    Modifier
                        .size(YY.s(26))
                        .clip(RoundedCornerShape(YY.s(7)))
                        .background(if (kosync.isOn) YY.tint.accentSoft else YY.c.inset),
                    contentAlignment = Alignment.Center,
                ) {
                    Icon(
                        Icons.swapHoriz,
                        null,
                        tint = if (kosync.isOn) YY.tint.accent else YY.c.t1,
                        modifier = Modifier.size(YY.s(14)),
                    )
                }
                Column(Modifier.weight(1f)) {
                    Text("KOReader 进度同步（KOSync）", style = YY.font(11.5f, FontWeight.SemiBold), color = YY.c.t1)
                    Text(detail, style = YY.font(10f), color = if (failed != null) YY.c.danger else YY.c.t3, maxLines = 2)
                }
                if (kosync.isOn) {
                    YYButton(
                        t("同步"),
                        ButtonKind.Plain,
                        ButtonSize.Small,
                        enabled = kosync.state != KosyncSync.State.Syncing,
                    ) { kosync.syncAll(force = true) }
                } else {
                    Icon(Icons.chevronRight, null, tint = YY.c.t3, modifier = Modifier.size(YY.s(13)))
                }
            }
        }
    }
    YYNote(t("仅同步阅读进度，可与上方网盘同步同时开启；远端进度较新时会弹出跳转提示，不会静默覆盖。"))
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
internal fun KosyncSheet(kosync: KosyncSync, sources: List<RemoteSource>, dismiss: () -> Unit) {
    val saved = kosync.account
    val opdsSuggested = remember(sources) { KosyncSync.suggestServer(sources) }
    var serverUrl by remember { mutableStateOf(saved?.serverUrl ?: opdsSuggested?.second ?: "") }
    var preset by remember { mutableStateOf(KosyncPreset.detect(serverUrl.ifEmpty { "/api/v1/koreader" })) }
    var username by remember { mutableStateOf(saved?.username ?: "") }
    var password by remember { mutableStateOf(saved?.password ?: "") }
    var deviceName by remember { mutableStateOf(saved?.deviceName ?: KosyncSync.defaultDeviceName()) }
    var matchMode by remember { mutableStateOf(saved?.matchMode ?: KosyncMatchMode.BINARY) }
    var checking by remember { mutableStateOf(false) }
    var problem by remember { mutableStateOf<String?>(null) }
    val scope = rememberCoroutineScope()

    val validUrl = remember(serverUrl) {
        runCatching { kosyncNormalizeServerUrl(serverUrl) }.isSuccess
    }
    val canConnect = !checking && validUrl && username.isNotBlank()

    ModalBottomSheet(
        dismiss,
        sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true),
        containerColor = YY.c.bg,
        dragHandle = { YYSheetDragHandle() },
    ) {
        Column(
            Modifier
                .verticalScroll(rememberScrollState())
                .padding(horizontal = 16.dp)
                .padding(bottom = 28.dp),
        ) {
            Text("KOReader 进度同步（KOSync）", style = YY.font(14f, FontWeight.Bold), color = YY.c.t1, modifier = Modifier.padding(start = 4.dp, bottom = 10.dp))
            if (opdsSuggested != null && serverUrl.trim().lowercase() != opdsSuggested.second.lowercase()) {
                KosyncOpdsSuggestionCard(opdsSuggested.first, opdsSuggested.second) {
                    serverUrl = opdsSuggested.second
                    preset = KosyncPreset.detect(opdsSuggested.second)
                    problem = null
                }
                Spacer(Modifier.height(10.dp))
            }
            KosyncFormFields(
                preset = preset,
                onPreset = { next ->
                    preset = next
                    if (next == KosyncPreset.KOReader) serverUrl = "https://sync.koreader.rocks"
                    problem = null
                },
                serverUrl = serverUrl,
                onServerUrl = { serverUrl = it; problem = null },
                username = username,
                onUsername = { username = it; problem = null },
                password = password,
                onPassword = { password = it; problem = null },
                deviceName = deviceName,
                onDeviceName = { deviceName = it },
                matchMode = matchMode,
                onMatchMode = { matchMode = it },
            )
            YYNote(problem ?: preset.hint(), if (problem != null) YY.c.danger else YY.c.t3)
            Spacer(Modifier.height(16.dp))
            YYButton(
                if (checking) t("正在验证…") else if (kosync.isOn) t("保存并重新验证") else t("验证并启用"),
                ButtonKind.Main,
                ButtonSize.Large,
                wide = true,
                enabled = canConnect,
            ) {
                checking = true
                problem = null
                scope.launch {
                    try {
                        kosync.connect(
                            KosyncSync.Account(
                                serverUrl = serverUrl.trim(),
                                username = username.trim(),
                                password = password,
                                deviceName = deviceName.trim().ifEmpty { KosyncSync.defaultDeviceName() },
                                matchMode = matchMode,
                            ),
                        )
                        dismiss()
                    } catch (e: Exception) {
                        problem = KosyncSync.message(e)
                    }
                    checking = false
                }
            }
            if (kosync.isOn) {
                Spacer(Modifier.height(10.dp))
                YYButton(
                    if (kosync.state == KosyncSync.State.Syncing) t("正在同步…") else t("立即同步进度"),
                    ButtonKind.Plain,
                    ButtonSize.Large,
                    wide = true,
                    enabled = kosync.state != KosyncSync.State.Syncing,
                ) { kosync.syncAll(force = true) }
                Spacer(Modifier.height(10.dp))
                DestructiveCard(t("停用进度同步")) {
                    kosync.disable()
                    dismiss()
                }
            }
        }
    }
}

@Composable
private fun KosyncOpdsSuggestionCard(sourceName: String, url: String, onApply: () -> Unit) {
    YYGroup {
        row {
            Column(
                Modifier
                    .fillMaxWidth()
                    .clickable(onClick = onApply)
                    .padding(vertical = YY.s(8)),
            ) {
                Text(t("从 OPDS 书库「%@」填入", sourceName), style = YY.font(11.5f, FontWeight.SemiBold), color = YY.tint.accent)
                Text(url, style = YY.font(10f), color = YY.c.t3, maxLines = 1)
            }
        }
    }
}

@Composable
private fun KosyncFormFields(
    preset: KosyncPreset,
    onPreset: (KosyncPreset) -> Unit,
    serverUrl: String,
    onServerUrl: (String) -> Unit,
    username: String,
    onUsername: (String) -> Unit,
    password: String,
    onPassword: (String) -> Unit,
    deviceName: String,
    onDeviceName: (String) -> Unit,
    matchMode: KosyncMatchMode,
    onMatchMode: (KosyncMatchMode) -> Unit,
) {
    YYGroup {
        row {
            YYRow(t("常见服务"), trailing = {
                YYSegments(
                    KosyncPreset.entries.map { it to it.label() },
                    preset,
                    onPreset,
                    small = true,
                )
            })
        }
        row { YYField(t("地址"), 64f) { Field(serverUrl, preset.placeholder(), onServerUrl) } }
        row { YYField(t("用户名"), 64f) { Field(username, preset.userPlaceholder(), onUsername) } }
        row { YYField(t("密码"), 64f) { Secret(password, preset.passwordPlaceholder(), onPassword) } }
    }
    Spacer(Modifier.height(10.dp))
    YYGroup {
        row { YYField(t("设备名"), 64f) { Field(deviceName, KosyncSync.defaultDeviceName(), onDeviceName) } }
        row {
            YYRow(t("匹配方式"), trailing = {
                YYSegments(
                    listOf(
                        KosyncMatchMode.BINARY to t("文件内容"),
                        KosyncMatchMode.FILENAME to t("文件名"),
                    ),
                    matchMode,
                    onMatchMode,
                    small = true,
                )
            })
        }
    }
}
