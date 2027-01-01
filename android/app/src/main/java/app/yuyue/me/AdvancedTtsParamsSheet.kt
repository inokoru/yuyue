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
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.Text
import androidx.compose.material3.rememberModalBottomSheetState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.Stable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.focus.onFocusChanged
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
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
import app.yuyue.design.YYSegments
import app.yuyue.design.YYSheetDragHandle
import app.yuyue.design.YYSheetHeader
import app.yuyue.shelf.Field
import app.yuyue.speech.CloudVoice
import app.yuyue.speech.SystemVoice
import app.yuyue.t
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Job
import kotlinx.coroutines.launch

@Stable
private class AdvancedParamsDraftState(initial: CloudVoice.LocalTtsAdvancedParams) {
    private val initialParsedRows = CloudVoice.parseExtraParamRows(initial.extraBody)

    var responseFormat by mutableStateOf(initial.responseFormat)
    var languageMode by mutableStateOf(initial.languageMode)
    var languageCustom by mutableStateOf(initial.languageCustom)
    var headerRows by mutableStateOf(CloudVoice.parseHeaderRows(initial.customHeaders))
    var extraRows by mutableStateOf(initialParsedRows ?: emptyList())
    var extraJsonText by mutableStateOf(initial.extraBody)
    var jsonMode by mutableStateOf(initial.extraBody.isNotBlank() && initialParsedRows == null)
    var jsonError by mutableStateOf<String?>(null)
    var importedModelOverride by mutableStateOf<String?>(null)
    var importedInstructions by mutableStateOf<String?>(null)
    var testing by mutableStateOf(false)
    var previewSuccess by mutableStateOf<String?>(null)
    var previewError by mutableStateOf<String?>(null)

    fun canReset(p: CloudVoice.Provider, cloudMode: Boolean): Boolean {
        val base = CloudVoice.localAdvancedParams(p)
        val hasModel = (importedModelOverride ?: base.modelOverride).isNotBlank()
        val hasInst = (importedInstructions ?: base.instructions).isNotBlank()
        val hasExtra = if (jsonMode) {
            extraJsonText.isNotBlank()
        } else {
            extraRows.any { it.key.isNotBlank() || it.value.isNotBlank() }
        }
        val hasLocal = !cloudMode && (
            (responseFormat.isNotBlank() && responseFormat != "auto") ||
                (languageMode.isNotBlank() && languageMode != "off") ||
                languageCustom.isNotBlank() ||
                headerRows.any { it.key.isNotBlank() || it.value.isNotBlank() }
            )
        return hasModel || hasInst || hasExtra || hasLocal
    }

    fun buildParams(
        p: CloudVoice.Provider,
        cloudMode: Boolean,
        stripProtected: Boolean = false,
    ): CloudVoice.LocalTtsAdvancedParams? {
        if (jsonMode && CloudVoice.parseOptionalJsonObject(extraJsonText).isFailure) {
            jsonError = t("附加 JSON 参数格式有误，需为 JSON 对象")
            return null
        }
        jsonError = null
        val base = CloudVoice.localAdvancedParams(p)
        val protectedKeys = CloudVoice.protectedExtraKeys(p)
        val resolvedExtra = if (jsonMode) {
            extraJsonText.trim()
        } else {
            val rowsToEncode = if (stripProtected) {
                extraRows.filter { it.key.trim().lowercase() !in protectedKeys }
            } else {
                extraRows
            }
            CloudVoice.encodeExtraParamRows(rowsToEncode)
        }
        val resolvedHeaders = if (!cloudMode) CloudVoice.encodeHeaderRows(headerRows) else base.customHeaders
        val resolvedModelOverride = importedModelOverride ?: base.modelOverride
        val resolvedInstructions = importedInstructions ?: base.instructions
        return CloudVoice.LocalTtsAdvancedParams(
            responseFormat = if (cloudMode) base.responseFormat else responseFormat,
            languageMode = if (cloudMode) base.languageMode else languageMode,
            languageCustom = if (cloudMode) base.languageCustom else languageCustom,
            instructions = resolvedInstructions,
            extraBody = resolvedExtra,
            customHeaders = resolvedHeaders,
            modelOverride = resolvedModelOverride,
        )
    }

    fun switchMode(toJson: Boolean) {
        if (toJson == jsonMode) return
        if (toJson) {
            extraJsonText = CloudVoice.encodeExtraParamRows(extraRows)
            jsonError = null
            jsonMode = true
        } else {
            val parsed = CloudVoice.parseExtraParamRows(extraJsonText)
            if (parsed == null) {
                jsonError = t("附加 JSON 参数格式有误，需为 JSON 对象")
            } else {
                extraRows = parsed
                jsonError = null
                jsonMode = false
            }
        }
    }

    fun validateJsonOnBlur() {
        if (!jsonMode) return
        jsonError = if (CloudVoice.parseOptionalJsonObject(extraJsonText).isFailure) {
            t("附加 JSON 参数格式有误，需为 JSON 对象")
        } else {
            null
        }
    }

    fun applyCurlImport(parsed: CloudVoice.ParsedCurlImport, cloudMode: Boolean) {
        if (cloudMode) {
            parsed.modelOverride?.let { importedModelOverride = it }
        }
        parsed.instructions?.let { importedInstructions = it }
        if (!cloudMode) {
            parsed.responseFormat?.let { responseFormat = it }
            if (parsed.headers.isNotEmpty()) {
                val mergedHeaders = headerRows.toMutableList()
                for (incoming in parsed.headers) {
                    val idx = mergedHeaders.indexOfFirst { it.key.equals(incoming.key, ignoreCase = true) }
                    if (idx >= 0) mergedHeaders[idx] = incoming else mergedHeaders += incoming
                }
                headerRows = mergedHeaders
            }
        }
        if (jsonMode) {
            CloudVoice.parseExtraParamRows(extraJsonText)?.let { extraRows = it }
        }
        val incomingRows = parsed.extraRows.toMutableList()
        if (!cloudMode && parsed.modelOverride != null && incomingRows.none { it.key.equals("model", ignoreCase = true) }) {
            incomingRows += CloudVoice.ExtraParamRow("model", parsed.modelOverride, CloudVoice.ExtraParamValueType.STRING)
        }
        if (incomingRows.isNotEmpty()) {
            val merged = extraRows.toMutableList()
            for (row in incomingRows) {
                val idx = merged.indexOfFirst { it.key.equals(row.key, ignoreCase = true) }
                if (idx >= 0) merged[idx] = row else merged += row
            }
            extraRows = merged
            extraJsonText = CloudVoice.encodeExtraParamRows(merged)
        }
        jsonError = null
        previewSuccess = null
        previewError = null
    }

    fun resetToDefaults() {
        importedModelOverride = ""
        importedInstructions = ""
        responseFormat = "auto"
        languageMode = "off"
        languageCustom = ""
        headerRows = emptyList()
        extraRows = emptyList()
        extraJsonText = ""
        jsonMode = false
        jsonError = null
        previewSuccess = null
        previewError = null
    }
}

/** Spacious BottomSheet for editing advanced TTS request parameters with draft state, cURL/JSON import, and live preview. */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
internal fun AdvancedTtsParamsSheet(
    p: CloudVoice.Provider,
    cloudMode: Boolean,
    onSaved: () -> Unit,
    dismiss: () -> Unit,
) {
    val draft = remember(p, cloudMode) { AdvancedParamsDraftState(CloudVoice.localAdvancedParams(p)) }
    val protectedKeys = remember(p) { CloudVoice.protectedExtraKeys(p) }
    val scope = rememberCoroutineScope()
    var previewJob by remember { mutableStateOf<Job?>(null) }

    DisposableEffect(Unit) {
        onDispose {
            previewJob?.cancel()
            SystemVoice.Engine.stopPreview()
        }
    }

    fun runPreview() {
        val params = draft.buildParams(p, cloudMode, stripProtected = true) ?: return
        previewJob?.cancel()
        SystemVoice.Engine.stopPreview()
        draft.testing = true
        draft.previewSuccess = null
        draft.previewError = null
        previewJob = scope.launch {
            try {
                val res = CloudVoice.testDraftPreview(p, params)
                SystemVoice.Engine.preview(res.speech)
                draft.previewSuccess = "${t("试听通过")} · ${res.format} · ${res.elapsedMs} ms"
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                draft.previewError = e.message?.takeIf { it.isNotBlank() } ?: t("试听暂不可用，请检查网络或稍后再试")
            } finally {
                draft.testing = false
            }
        }
    }

    fun saveAndDismiss() {
        val params = draft.buildParams(p, cloudMode, stripProtected = true) ?: return
        CloudVoice.saveLocalAdvancedParams(p, params)
        onSaved()
        dismiss()
    }

    ModalBottomSheet(
        onDismissRequest = dismiss,
        sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true),
        containerColor = YY.c.bg,
        dragHandle = { YYSheetDragHandle() },
    ) {
        Column(
            Modifier
                .fillMaxWidth()
                .imePadding()
                .navigationBarsPadding(),
        ) {
            Column(Modifier.padding(horizontal = 16.dp)) {
                YYSheetHeader(t("高级请求参数"), subtitle = p.title, close = dismiss)
            }
            Column(
                Modifier
                    .weight(1f, fill = false)
                    .verticalScroll(rememberScrollState())
                    .padding(horizontal = 16.dp)
                    .padding(bottom = YY.s(14)),
            ) {
                CurlImportSection(p) { parsed -> draft.applyCurlImport(parsed, cloudMode) }
                if (!cloudMode) {
                    LocalFormatAndLanguageSection(
                        responseFormat = draft.responseFormat,
                        languageMode = draft.languageMode,
                        languageCustom = draft.languageCustom,
                        onResponseFormatChange = { draft.responseFormat = it },
                        onLanguageModeChange = { draft.languageMode = it },
                        onLanguageCustomChange = { draft.languageCustom = it },
                    )
                    CustomHeadersEditorSection(
                        rows = draft.headerRows,
                        onChange = { draft.headerRows = it },
                    )
                }
                ExtraParamsEditorSection(protectedKeys = protectedKeys, draft = draft)
                TestPreviewActionCard(
                    testing = draft.testing,
                    previewSuccess = draft.previewSuccess,
                    previewError = draft.previewError,
                    onTest = ::runPreview,
                )
                if (draft.canReset(p, cloudMode)) {
                    ResetDefaultsActionCard { draft.resetToDefaults() }
                }
            }
            AdvancedParamsSheetFooter(
                onCancel = dismiss,
                onSave = ::saveAndDismiss,
            )
        }
    }
}

@Composable
private fun CurlImportSection(
    p: CloudVoice.Provider,
    onImport: (CloudVoice.ParsedCurlImport) -> Unit,
) {
    var expanded by remember { mutableStateOf(false) }
    var rawInput by remember { mutableStateOf("") }
    var errorMsg by remember { mutableStateOf<String?>(null) }

    Spacer(Modifier.height(YY.s(4)))
    YYGroup {
        row {
            Row(
                Modifier
                    .fillMaxWidth()
                    .heightIn(min = YY.s(38))
                    .clickable { expanded = !expanded },
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(YY.s(8)),
            ) {
                Text(
                    t("从 cURL / JSON 导入"),
                    style = YY.font(11.5f, FontWeight.Medium),
                    color = YY.c.t1,
                    modifier = Modifier.weight(1f),
                )
                Icon(
                    if (expanded) Icons.chevronUp else Icons.chevronDown,
                    null,
                    tint = YY.c.t3,
                    modifier = Modifier.size(YY.s(12)),
                )
            }
        }
        if (expanded) {
            row {
                Column(
                    Modifier
                        .fillMaxWidth()
                        .padding(vertical = YY.s(8)),
                    verticalArrangement = Arrangement.spacedBy(YY.s(8)),
                ) {
                    FlatMonospaceMultilineInput(
                        value = rawInput,
                        placeholder = t("粘贴 cURL 命令或 JSON 对象"),
                        minLines = 3,
                        maxLines = 6,
                        onValueChange = {
                            rawInput = it
                            if (errorMsg != null) errorMsg = null
                        },
                    )
                    errorMsg?.let { msg ->
                        Text(msg, style = YY.font(10f), color = YY.c.danger)
                    }
                    Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.End) {
                        YYButton(
                            title = t("解析并填入"),
                            kind = ButtonKind.Soft,
                            size = ButtonSize.Small,
                            enabled = rawInput.isNotBlank(),
                        ) {
                            val parsed = CloudVoice.parseCurlOrJson(rawInput, p)
                            if (parsed == null) {
                                errorMsg = t("未解析出有效的 cURL 或 JSON 对象")
                            } else {
                                onImport(parsed)
                                rawInput = ""
                                errorMsg = null
                                expanded = false
                            }
                        }
                    }
                }
            }
        }
    }
}

@Composable
private fun LocalFormatAndLanguageSection(
    responseFormat: String,
    languageMode: String,
    languageCustom: String,
    onResponseFormatChange: (String) -> Unit,
    onLanguageModeChange: (String) -> Unit,
    onLanguageCustomChange: (String) -> Unit,
) {
    Spacer(Modifier.height(YY.s(12)))
    YYGroup {
        row {
            Column(
                Modifier
                    .fillMaxWidth()
                    .padding(vertical = YY.s(8)),
                verticalArrangement = Arrangement.spacedBy(YY.s(6)),
            ) {
                Text(t("返回音频格式"), style = YY.font(11.5f), color = YY.c.t1)
                YYSegments(
                    listOf(
                        "auto" to t("自动"),
                        "mp3" to "MP3",
                        "wav" to "WAV",
                        "opus" to "Opus",
                        "aac" to "AAC",
                    ),
                    responseFormat,
                    onResponseFormatChange,
                    small = true,
                    modifier = Modifier.fillMaxWidth(),
                )
            }
        }
        row {
            Column(
                Modifier
                    .fillMaxWidth()
                    .padding(vertical = YY.s(8)),
                verticalArrangement = Arrangement.spacedBy(YY.s(6)),
            ) {
                Text(t("请求语言参数"), style = YY.font(11.5f), color = YY.c.t1)
                YYSegments(
                    listOf(
                        "off" to t("不发送"),
                        "auto" to t("跟随当前书籍"),
                        "custom" to t("自定义"),
                    ),
                    languageMode,
                    onLanguageModeChange,
                    small = true,
                    modifier = Modifier.fillMaxWidth(),
                )
            }
        }
        if (languageMode == "custom") {
            row {
                YYField(t("语种"), 58f) {
                    Field(languageCustom, "zh / en / ja", onLanguageCustomChange)
                }
            }
        }
    }
}

@Composable
private fun CustomHeadersEditorSection(
    rows: List<CloudVoice.HeaderRow>,
    onChange: (List<CloudVoice.HeaderRow>) -> Unit,
) {
    YYLabel(t("自定义请求头"), top = YY.s(14))
    YYGroup {
        rows.forEachIndexed { idx, row ->
            row {
                HeaderRowEditor(
                    row = row,
                    onUpdate = { updated ->
                        onChange(rows.toMutableList().also { it[idx] = updated })
                    },
                    onDelete = {
                        onChange(rows.toMutableList().also { it.removeAt(idx) })
                    },
                )
            }
        }
        row {
            Row(
                Modifier
                    .fillMaxWidth()
                    .heightIn(min = YY.s(38)),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(YY.s(8)),
            ) {
                Row(
                    Modifier
                        .weight(1f)
                        .clickable { onChange(rows + CloudVoice.HeaderRow()) }
                        .padding(vertical = YY.s(6)),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(YY.s(6)),
                ) {
                    Icon(Icons.add, null, tint = YY.c.ok, modifier = Modifier.size(YY.s(13)))
                    Text(t("添加请求头"), style = YY.font(11.5f), color = YY.c.ok)
                }
                Text(
                    "+ X-API-Key",
                    style = YY.font(10.5f, FontWeight.Medium, family = FontFamily.Monospace),
                    color = YY.tint.accent,
                    modifier = Modifier
                        .clickable {
                            if (rows.none { it.key.equals("X-API-Key", ignoreCase = true) }) {
                                onChange(rows + CloudVoice.HeaderRow("X-API-Key", ""))
                            }
                        }
                        .padding(vertical = YY.s(6)),
                )
            }
        }
    }
}

@Composable
private fun HeaderRowEditor(
    row: CloudVoice.HeaderRow,
    onUpdate: (CloudVoice.HeaderRow) -> Unit,
    onDelete: () -> Unit,
) {
    Row(
        Modifier
            .fillMaxWidth()
            .heightIn(min = YY.s(38))
            .padding(vertical = YY.s(4)),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(YY.s(8)),
    ) {
        FlatInlineInput(
            value = row.key,
            placeholder = t("请求头名"),
            modifier = Modifier.weight(0.42f),
            onChange = { onUpdate(row.copy(key = it)) },
        )
        Box(Modifier.width(0.5.dp).height(YY.s(16)).background(YY.c.line))
        FlatInlineInput(
            value = row.value,
            placeholder = t("参数值"),
            modifier = Modifier.weight(0.58f),
            onChange = { onUpdate(row.copy(value = it)) },
        )
        Icon(
            Icons.xmarkCircleFill,
            contentDescription = t("移除"),
            tint = YY.c.t3,
            modifier = Modifier
                .size(YY.s(15))
                .clickable(onClick = onDelete),
        )
    }
}

@Composable
private fun ExtraParamsEditorSection(
    protectedKeys: Set<String>,
    draft: AdvancedParamsDraftState,
) {
    Row(
        Modifier
            .fillMaxWidth()
            .padding(top = YY.s(14), bottom = YY.s(8), start = YY.s(2), end = YY.s(2)),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(YY.s(8)),
    ) {
        Text(
            t("附加请求参数"),
            style = YY.font(12.5f, FontWeight.SemiBold),
            color = YY.c.t1,
            modifier = Modifier.weight(1f),
        )
        YYSegments(
            items = listOf(false to t("键值"), true to "JSON"),
            selection = draft.jsonMode,
            onSelect = { draft.switchMode(it) },
            small = true,
        )
    }

    if (!draft.jsonMode) {
        YYGroup {
            draft.extraRows.forEachIndexed { idx, row ->
                row {
                    ExtraParamRowEditor(
                        row = row,
                        isProtected = row.key.trim().lowercase() in protectedKeys,
                        onUpdate = { updated ->
                            draft.extraRows = draft.extraRows.toMutableList().also { it[idx] = updated }
                        },
                        onDelete = {
                            draft.extraRows = draft.extraRows.toMutableList().also { it.removeAt(idx) }
                        },
                    )
                }
            }
            row {
                Row(
                    Modifier
                        .fillMaxWidth()
                        .heightIn(min = YY.s(38))
                        .clickable {
                            draft.extraRows = draft.extraRows + CloudVoice.ExtraParamRow()
                        },
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(YY.s(6)),
                ) {
                    Icon(Icons.add, null, tint = YY.c.ok, modifier = Modifier.size(YY.s(13)))
                    Text(t("添加参数"), style = YY.font(11.5f), color = YY.c.ok, modifier = Modifier.weight(1f))
                }
            }
        }
    } else {
        var hadFocus by remember { mutableStateOf(false) }
        YYGroup {
            row {
                Box(Modifier.fillMaxWidth().padding(vertical = YY.s(8))) {
                    FlatMonospaceMultilineInput(
                        value = draft.extraJsonText,
                        placeholder = "{\n  \"speed\": 1.1\n}",
                        minLines = 5,
                        maxLines = 10,
                        modifier = Modifier.onFocusChanged { state ->
                            if (state.isFocused) {
                                hadFocus = true
                            } else if (hadFocus) {
                                draft.validateJsonOnBlur()
                            }
                        },
                        onValueChange = { next ->
                            draft.extraJsonText = next
                            if (draft.jsonError != null && CloudVoice.parseOptionalJsonObject(next).isSuccess) {
                                draft.jsonError = null
                            }
                        },
                    )
                }
            }
        }
    }

    draft.jsonError?.let { msg ->
        Text(
            msg,
            style = YY.font(10.5f),
            color = YY.c.danger,
            modifier = Modifier.padding(top = YY.s(6), start = YY.s(4), end = YY.s(4)),
        )
    }
    YYNote(t("修改参数后将自动跳过旧缓存重新合成。"))
}

@Composable
private fun localizedTypeLabel(canonical: String): String = when (canonical) {
    "文本" -> t("文本")
    "数字" -> t("数字")
    "布尔" -> t("布尔")
    else -> canonical
}

@Composable
private fun ExtraParamRowEditor(
    row: CloudVoice.ExtraParamRow,
    isProtected: Boolean,
    onUpdate: (CloudVoice.ExtraParamRow) -> Unit,
    onDelete: () -> Unit,
) {
    val inferredLabel = remember(row.value, row.valueType) {
        CloudVoice.inferExtraParamValue(row.value, row.valueType).first
    }
    val autoInferredLabel = remember(row.value) {
        CloudVoice.inferExtraParamValue(row.value, CloudVoice.ExtraParamValueType.AUTO).first
    }
    Column(
        Modifier
            .fillMaxWidth()
            .padding(vertical = YY.s(6)),
        verticalArrangement = Arrangement.spacedBy(YY.s(4)),
    ) {
        Row(
            Modifier
                .fillMaxWidth()
                .heightIn(min = YY.s(28)),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(YY.s(8)),
        ) {
            FlatInlineInput(
                value = row.key,
                placeholder = t("参数名"),
                modifier = Modifier.weight(0.40f),
                onChange = { onUpdate(row.copy(key = it)) },
            )
            Box(Modifier.width(0.5.dp).height(YY.s(16)).background(YY.c.line))
            FlatInlineInput(
                value = row.value,
                placeholder = t("参数值"),
                modifier = Modifier.weight(0.60f),
                onChange = { onUpdate(row.copy(value = it)) },
            )
            ExtraParamTypePicker(
                valueType = row.valueType,
                inferredLabel = inferredLabel,
                autoInferredLabel = autoInferredLabel,
                onSelect = { onUpdate(row.copy(valueType = it)) },
            )
            Icon(
                Icons.xmarkCircleFill,
                contentDescription = t("移除"),
                tint = YY.c.t3,
                modifier = Modifier
                    .size(YY.s(15))
                    .clickable(onClick = onDelete),
            )
        }
        if (isProtected) {
            Row(
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(YY.s(4)),
            ) {
                Icon(Icons.warning, null, tint = YY.c.warn, modifier = Modifier.size(YY.s(11)))
                Text(
                    t("核心字段由语阅自动填写，保存时将忽略"),
                    style = YY.font(10f),
                    color = YY.c.warn,
                )
            }
        }
    }
}

@Composable
private fun ExtraParamTypePicker(
    valueType: CloudVoice.ExtraParamValueType,
    inferredLabel: String,
    autoInferredLabel: String,
    onSelect: (CloudVoice.ExtraParamValueType) -> Unit,
) {
    var menuOpen by remember { mutableStateOf(false) }
    val explicitOptions = listOf(
        CloudVoice.ExtraParamValueType.STRING to "文本",
        CloudVoice.ExtraParamValueType.NUMBER to "数字",
        CloudVoice.ExtraParamValueType.BOOLEAN to "布尔",
    )
    Box {
        Row(
            Modifier
                .clickable { menuOpen = true }
                .padding(horizontal = YY.s(2), vertical = YY.s(4)),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(YY.s(2)),
        ) {
            Text(
                localizedTypeLabel(inferredLabel),
                style = YY.font(10.5f, FontWeight.Medium),
                color = if (valueType == CloudVoice.ExtraParamValueType.AUTO) YY.c.t2 else YY.tint.accent,
                maxLines = 1,
            )
            Icon(Icons.chevronUpDown, null, tint = YY.c.t3, modifier = Modifier.size(YY.s(10)))
        }
        DropdownMenu(
            expanded = menuOpen,
            onDismissRequest = { menuOpen = false },
            containerColor = YY.c.card,
        ) {
            val isAuto = valueType == CloudVoice.ExtraParamValueType.AUTO
            DropdownMenuItem(
                text = {
                    Text(
                        "${t("自动")}（${localizedTypeLabel(autoInferredLabel)}）",
                        style = YY.font(11.5f, if (isAuto) FontWeight.SemiBold else FontWeight.Normal),
                        color = YY.c.t1,
                    )
                },
                trailingIcon = {
                    if (isAuto) Icon(Icons.check, null, tint = YY.c.t1, modifier = Modifier.size(YY.s(13)))
                },
                onClick = {
                    onSelect(CloudVoice.ExtraParamValueType.AUTO)
                    menuOpen = false
                },
            )
            HorizontalDivider(thickness = 0.5.dp, color = YY.c.line)
            explicitOptions.forEach { (type, canonical) ->
                val selected = valueType == type
                DropdownMenuItem(
                    text = {
                        Text(
                            localizedTypeLabel(canonical),
                            style = YY.font(11.5f, if (selected) FontWeight.SemiBold else FontWeight.Normal),
                            color = YY.c.t1,
                        )
                    },
                    trailingIcon = {
                        if (selected) Icon(Icons.check, null, tint = YY.c.t1, modifier = Modifier.size(YY.s(13)))
                    },
                    onClick = {
                        onSelect(type)
                        menuOpen = false
                    },
                )
            }
        }
    }
}

@Composable
private fun TestPreviewActionCard(
    testing: Boolean,
    previewSuccess: String?,
    previewError: String?,
    onTest: () -> Unit,
) {
    Spacer(Modifier.height(YY.s(14)))
    YYGroup {
        row {
            Row(
                Modifier
                    .fillMaxWidth()
                    .heightIn(min = YY.s(40))
                    .clickable(enabled = !testing, onClick = onTest)
                    .padding(vertical = YY.s(4)),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(YY.s(10)),
            ) {
                Text(
                    t("试听测试"),
                    style = YY.font(11.5f, FontWeight.Medium),
                    color = if (testing) YY.c.t3 else YY.c.ok,
                )
                Box(Modifier.weight(1f), contentAlignment = Alignment.CenterEnd) {
                    when {
                        testing -> Row(
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(YY.s(6)),
                        ) {
                            CircularProgressIndicator(Modifier.size(12.dp), color = YY.c.t3, strokeWidth = 1.5.dp)
                            Text(t("正在试听测试…"), style = YY.font(10.5f), color = YY.c.t3)
                        }
                        previewSuccess != null -> Text(
                            previewSuccess,
                            style = YY.font(10.5f, tnum = true),
                            color = YY.c.ok,
                            maxLines = 1,
                            overflow = TextOverflow.Ellipsis,
                            textAlign = TextAlign.End,
                        )
                        previewError != null -> Text(
                            previewError,
                            style = YY.font(10.5f),
                            color = YY.c.danger,
                            maxLines = 2,
                            overflow = TextOverflow.Ellipsis,
                            textAlign = TextAlign.End,
                        )
                    }
                }
            }
        }
    }
}

@Composable
private fun ResetDefaultsActionCard(onReset: () -> Unit) {
    Spacer(Modifier.height(YY.s(12)))
    YYGroup {
        row {
            Text(
                t("恢复默认"),
                style = YY.font(11.5f),
                color = YY.c.danger,
                textAlign = TextAlign.Center,
                modifier = Modifier
                    .fillMaxWidth()
                    .clickable(onClick = onReset)
                    .padding(vertical = YY.s(11)),
            )
        }
    }
}

@Composable
private fun FlatInlineInput(
    value: String,
    placeholder: String,
    modifier: Modifier = Modifier,
    onChange: (String) -> Unit,
) {
    val style = YY.font(11f, family = FontFamily.Monospace)
    BasicTextField(
        value = value,
        onValueChange = onChange,
        singleLine = true,
        textStyle = style.copy(color = YY.c.t1),
        cursorBrush = SolidColor(YY.tint.accent),
        decorationBox = { inner ->
            if (value.isEmpty()) {
                Text(placeholder, style = style, color = YY.c.t3, maxLines = 1, overflow = TextOverflow.Ellipsis)
            }
            inner()
        },
        modifier = modifier.padding(vertical = YY.s(4)),
    )
}

@Composable
private fun FlatMonospaceMultilineInput(
    value: String,
    placeholder: String,
    minLines: Int,
    maxLines: Int,
    modifier: Modifier = Modifier,
    onValueChange: (String) -> Unit,
) {
    val style = YY.font(10.5f, family = FontFamily.Monospace).copy(lineHeight = YY.sp(15.5f))
    BasicTextField(
        value = value,
        onValueChange = onValueChange,
        minLines = minLines,
        maxLines = maxLines,
        textStyle = style.copy(color = YY.c.t1),
        cursorBrush = SolidColor(YY.tint.accent),
        decorationBox = { inner ->
            if (value.isEmpty()) {
                Text(placeholder, style = style, color = YY.c.t3)
            }
            inner()
        },
        modifier = modifier.fillMaxWidth(),
    )
}

@Composable
private fun AdvancedParamsSheetFooter(
    onCancel: () -> Unit,
    onSave: () -> Unit,
) {
    Column(
        Modifier
            .fillMaxWidth()
            .background(YY.c.bg),
    ) {
        Box(Modifier.fillMaxWidth().height(0.5.dp).background(YY.c.line))
        Row(
            Modifier
                .fillMaxWidth()
                .padding(horizontal = 16.dp, vertical = YY.s(10)),
            horizontalArrangement = Arrangement.spacedBy(YY.s(8)),
        ) {
            YYButton(
                title = t("取消"),
                kind = ButtonKind.Plain,
                size = ButtonSize.Regular,
                wide = true,
                modifier = Modifier.weight(1f),
                onClick = onCancel,
            )
            YYButton(
                title = t("保存"),
                kind = ButtonKind.Main,
                size = ButtonSize.Regular,
                wide = true,
                modifier = Modifier.weight(1f),
                onClick = onSave,
            )
        }
    }
}
