package app.yuyue.me

import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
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
import app.yuyue.design.YYRow
import app.yuyue.shelf.Field
import app.yuyue.speech.CloudVoice
import app.yuyue.t

/** Quiet custom voice IDs card for Tier 1 Local / Custom and Tier 2 Paid Cloud TTS providers. */
@Composable
internal fun LocalCustomVoicesCard(
    p: CloudVoice.Provider,
    externalTick: Int = 0,
    onChanged: () -> Unit,
) {
    var adding by remember(p) { mutableStateOf(false) }
    var voiceIdInput by remember(p) { mutableStateOf("") }
    var nameInput by remember(p) { mutableStateOf("") }
    var langInput by remember(p) { mutableStateOf("") }
    var listVersion by remember { mutableIntStateOf(0) }
    val saved = remember(p, listVersion, externalTick) { CloudVoice.customLocalVoices(p) }

    fun resetForm() {
        voiceIdInput = ""
        nameInput = ""
        langInput = ""
        adding = false
    }

    fun submit() {
        val cleanId = voiceIdInput.trim()
        if (cleanId.isEmpty()) return
        CloudVoice.saveCustomLocalVoice(p, cleanId, nameInput, langInput)
        resetForm()
        listVersion++
        onChanged()
    }

    YYLabel(t("自定义音色"), top = YY.s(14))
    YYGroup {
        saved.forEach { v ->
            row {
                SavedCustomVoiceRow(v) {
                    CloudVoice.removeCustomLocalVoice(p, v.id)
                    listVersion++
                    onChanged()
                }
            }
        }
        if (!adding) {
            row {
                Row(
                    Modifier
                        .fillMaxWidth()
                        .heightIn(min = YY.s(38))
                        .clickable { adding = true },
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(YY.s(7)),
                ) {
                    Icon(Icons.add, null, tint = YY.c.ok, modifier = Modifier.size(YY.s(14)))
                    Text(t("添加自定义音色"), style = YY.font(11.5f), color = YY.c.ok, modifier = Modifier.weight(1f))
                }
            }
        } else {
            row { YYField(t("音色 ID"), 58f) { Field(voiceIdInput, t("音色 ID")) { voiceIdInput = it } } }
            row { YYField(t("名称"), 58f) { Field(nameInput, t("显示名称（可选）")) { nameInput = it } } }
            row { YYField(t("语种"), 58f) { Field(langInput, t("语种（留空表示多语言，如 ja / fr）")) { langInput = it } } }
            row {
                Row(
                    Modifier
                        .fillMaxWidth()
                        .padding(vertical = YY.s(7)),
                    horizontalArrangement = Arrangement.spacedBy(YY.s(8), Alignment.End),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    YYButton(t("取消"), ButtonKind.Ghost, ButtonSize.Small, onClick = ::resetForm)
                    YYButton(
                        t("保存"),
                        ButtonKind.Main,
                        ButtonSize.Small,
                        enabled = voiceIdInput.trim().isNotEmpty(),
                        onClick = ::submit,
                    )
                }
            }
        }
    }
}

@Composable
private fun SavedCustomVoiceRow(v: CloudVoice.CustomLocalVoice, onRemove: () -> Unit) {
    Row(
        Modifier
            .fillMaxWidth()
            .heightIn(min = YY.s(42))
            .padding(vertical = YY.s(4)),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(YY.s(8)),
    ) {
        Column(Modifier.weight(1f)) {
            Text(v.name, style = YY.font(11.5f), color = YY.c.t1, maxLines = 1, overflow = TextOverflow.Ellipsis)
            val detail = listOfNotNull(v.id, v.lang.takeIf { it.isNotEmpty() }).joinToString(" · ")
            Text(
                detail,
                style = YY.font(10f).copy(fontFamily = FontFamily.Monospace),
                color = YY.c.t3,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis,
            )
        }
        Icon(
            Icons.xmarkCircleFill,
            contentDescription = t("移除"),
            tint = YY.c.t3,
            modifier = Modifier
                .size(YY.s(16))
                .clickable(onClick = onRemove),
        )
    }
}

private val TONE_PRESET_PROMPTS = listOf(
    "平和旁白" to "语速平稳，用温和克制的旁白口吻朗读",
    "深夜轻读" to "声音轻柔舒缓，句尾略作停顿",
    "明快清晰" to "吐字清晰，节奏轻快",
)

/** Quiet voice preferences card (flat native model & tone pickers) for Tier 1 Local and Tier 2 Cloud providers. */
@Composable
internal fun VoicePreferencesCard(
    p: CloudVoice.Provider,
    cloudMode: Boolean,
    externalTick: Int = 0,
    onChanged: () -> Unit,
) {
    val showModel = cloudMode
    val showTone = !cloudMode || p.supportsCloudInstructions
    if (!showModel && !showTone) return

    var modelOverride by remember(p) { mutableStateOf(CloudVoice.localAdvancedParams(p).modelOverride) }
    var instructions by remember(p) { mutableStateOf(CloudVoice.localAdvancedParams(p).instructions) }
    var customModelMode by remember(p) { mutableStateOf(false) }
    var customToneMode by remember(p) {
        val initInst = CloudVoice.localAdvancedParams(p).instructions.trim()
        mutableStateOf(initInst.isNotEmpty() && TONE_PRESET_PROMPTS.none { it.second == initInst })
    }

    LaunchedEffect(p, externalTick) {
        val latest = CloudVoice.localAdvancedParams(p)
        modelOverride = latest.modelOverride
        instructions = latest.instructions
        val trimmedInst = latest.instructions.trim()
        customToneMode = trimmedInst.isNotEmpty() && TONE_PRESET_PROMPTS.none { it.second == trimmedInst }
        if (latest.modelOverride.isBlank() || p.modelPresets.any { it.equals(latest.modelOverride.trim(), ignoreCase = true) }) {
            customModelMode = false
        }
    }

    fun persistModel(next: String) {
        modelOverride = next
        val latest = CloudVoice.localAdvancedParams(p)
        CloudVoice.saveLocalAdvancedParams(p, latest.copy(modelOverride = next))
        onChanged()
    }

    fun persistInstructions(next: String) {
        instructions = next
        val latest = CloudVoice.localAdvancedParams(p)
        CloudVoice.saveLocalAdvancedParams(p, latest.copy(instructions = next))
        onChanged()
    }

    val matchedTone = TONE_PRESET_PROMPTS.firstOrNull { it.second == instructions.trim() }
    val showCustomToneInput = showTone && (customToneMode || (instructions.isNotBlank() && matchedTone == null))

    YYLabel(t("声音偏好"), top = YY.s(14))
    YYGroup {
        if (showModel) {
            row {
                ModelPreferenceRow(
                    defaultModel = p.defaultCloudModel,
                    presets = p.modelPresets,
                    modelOverride = modelOverride,
                    customMode = customModelMode,
                    onCustomModeChange = { customModelMode = it },
                    onModelChange = ::persistModel,
                )
            }
        }
        if (showTone) {
            row {
                TonePreferenceRow(
                    instructions = instructions,
                    customMode = customToneMode,
                    onCustomModeChange = { customToneMode = it },
                    onInstructionsChange = ::persistInstructions,
                )
            }
        }
        if (showCustomToneInput) {
            row {
                CustomToneInputRow(
                    instructions = instructions,
                    onInstructionsChange = ::persistInstructions,
                )
            }
        }
    }
}

@Composable
private fun ModelPreferenceRow(
    defaultModel: String,
    presets: List<String>,
    modelOverride: String,
    customMode: Boolean,
    onCustomModeChange: (Boolean) -> Unit,
    onModelChange: (String) -> Unit,
) {
    if (presets.size <= 1) {
        YYField(t("模型"), 58f) {
            Field(modelOverride, defaultModel.ifEmpty { t("留空使用默认模型") }, onModelChange)
        }
        return
    }
    if (customMode) {
        YYField(t("模型"), 58f) {
            Row(verticalAlignment = Alignment.CenterVertically) {
                Box(Modifier.weight(1f)) {
                    Field(modelOverride, defaultModel.ifEmpty { t("留空使用默认模型") }, onModelChange)
                }
                Text(
                    t("完成"),
                    style = YY.font(10.5f, FontWeight.Medium),
                    color = YY.c.ok,
                    modifier = Modifier
                        .clickable { onCustomModeChange(false) }
                        .padding(start = YY.s(8), top = YY.s(6), bottom = YY.s(6)),
                )
            }
        }
        return
    }

    var menuOpen by remember { mutableStateOf(false) }
    val trimmed = modelOverride.trim()
    val isUsingDefault = trimmed.isEmpty() || trimmed.equals(defaultModel, ignoreCase = true)
    val isCustomValue = trimmed.isNotEmpty() && presets.none { it.equals(trimmed, ignoreCase = true) }
    val displayLabel = if (isUsingDefault && defaultModel.isNotEmpty()) {
        "$defaultModel · ${t("默认")}"
    } else {
        trimmed.ifEmpty { defaultModel }
    }

    Row(
        Modifier
            .fillMaxWidth()
            .heightIn(min = YY.s(38))
            .clickable { menuOpen = true },
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(YY.s(10)),
    ) {
        Text(t("模型"), style = YY.font(11.5f), color = YY.c.t1)
        Box(Modifier.weight(1f), contentAlignment = Alignment.CenterEnd) {
            Box {
                Row(
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(YY.s(4)),
                ) {
                    Text(
                        displayLabel,
                        style = YY.font(10.5f, family = FontFamily.Monospace),
                        color = YY.c.t2,
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis,
                        textAlign = TextAlign.End,
                        modifier = Modifier.weight(1f, fill = false),
                    )
                    Icon(Icons.chevronUpDown, null, tint = YY.c.t3, modifier = Modifier.size(YY.s(11)))
                }
                DropdownMenu(
                    expanded = menuOpen,
                    onDismissRequest = { menuOpen = false },
                    containerColor = YY.c.card,
                ) {
                    presets.forEach { preset ->
                        val isDef = preset.equals(defaultModel, ignoreCase = true)
                        val isCurrent = if (trimmed.isEmpty()) isDef else trimmed.equals(preset, ignoreCase = true)
                        DropdownMenuItem(
                            text = {
                                Text(
                                    if (isDef) "$preset · ${t("默认")}" else preset,
                                    style = YY.font(11f, if (isCurrent) FontWeight.SemiBold else FontWeight.Normal, family = FontFamily.Monospace),
                                    color = YY.c.t1,
                                )
                            },
                            trailingIcon = {
                                if (isCurrent) Icon(Icons.check, null, tint = YY.c.t1, modifier = Modifier.size(YY.s(13)))
                            },
                            onClick = {
                                onModelChange(if (isDef) "" else preset)
                                menuOpen = false
                            },
                        )
                    }
                    HorizontalDivider(thickness = 0.5.dp, color = YY.c.line)
                    DropdownMenuItem(
                        text = {
                            Text(
                                t("自定义模型 ID…"),
                                style = YY.font(11.5f, if (isCustomValue) FontWeight.SemiBold else FontWeight.Normal),
                                color = YY.c.t2,
                            )
                        },
                        trailingIcon = {
                            if (isCustomValue) Icon(Icons.check, null, tint = YY.c.t1, modifier = Modifier.size(YY.s(13)))
                        },
                        onClick = {
                            menuOpen = false
                            onCustomModeChange(true)
                        },
                    )
                }
            }
        }
    }
}

@Composable
private fun localizedToneLabel(key: String): String = when (key) {
    "平和旁白" -> t("平和旁白")
    "深夜轻读" -> t("深夜轻读")
    "明快清晰" -> t("明快清晰")
    else -> key
}

@Composable
private fun TonePreferenceRow(
    instructions: String,
    customMode: Boolean,
    onCustomModeChange: (Boolean) -> Unit,
    onInstructionsChange: (String) -> Unit,
) {
    var menuOpen by remember { mutableStateOf(false) }
    val trimmed = instructions.trim()
    val matchedPreset = TONE_PRESET_PROMPTS.firstOrNull { it.second == trimmed }
    val isCustomActive = customMode || (trimmed.isNotEmpty() && matchedPreset == null)
    val isDefaultActive = !isCustomActive && trimmed.isEmpty()
    val displayLabel = when {
        matchedPreset != null -> localizedToneLabel(matchedPreset.first)
        isCustomActive -> t("自定义")
        else -> t("默认")
    }

    Row(
        Modifier
            .fillMaxWidth()
            .heightIn(min = YY.s(38))
            .clickable { menuOpen = true },
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(YY.s(10)),
    ) {
        Text(t("朗读语气"), style = YY.font(11.5f), color = YY.c.t1)
        Box(Modifier.weight(1f), contentAlignment = Alignment.CenterEnd) {
            Box {
                Row(
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(YY.s(4)),
                ) {
                    Text(
                        displayLabel,
                        style = YY.font(11f),
                        color = YY.c.t2,
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis,
                    )
                    Icon(Icons.chevronUpDown, null, tint = YY.c.t3, modifier = Modifier.size(YY.s(11)))
                }
                DropdownMenu(
                    expanded = menuOpen,
                    onDismissRequest = { menuOpen = false },
                    containerColor = YY.c.card,
                ) {
                    DropdownMenuItem(
                        text = {
                            Text(
                                t("默认"),
                                style = YY.font(11.5f, if (isDefaultActive) FontWeight.SemiBold else FontWeight.Normal),
                                color = YY.c.t1,
                            )
                        },
                        trailingIcon = {
                            if (isDefaultActive) Icon(Icons.check, null, tint = YY.c.t1, modifier = Modifier.size(YY.s(13)))
                        },
                        onClick = {
                            onCustomModeChange(false)
                            onInstructionsChange("")
                            menuOpen = false
                        },
                    )
                    TONE_PRESET_PROMPTS.forEach { (key, prompt) ->
                        val selected = !customMode && matchedPreset?.first == key
                        DropdownMenuItem(
                            text = {
                                Text(
                                    localizedToneLabel(key),
                                    style = YY.font(11.5f, if (selected) FontWeight.SemiBold else FontWeight.Normal),
                                    color = YY.c.t1,
                                )
                            },
                            trailingIcon = {
                                if (selected) Icon(Icons.check, null, tint = YY.c.t1, modifier = Modifier.size(YY.s(13)))
                            },
                            onClick = {
                                onCustomModeChange(false)
                                onInstructionsChange(prompt)
                                menuOpen = false
                            },
                        )
                    }
                    HorizontalDivider(thickness = 0.5.dp, color = YY.c.line)
                    DropdownMenuItem(
                        text = {
                            Text(
                                t("自定义"),
                                style = YY.font(11.5f, if (isCustomActive) FontWeight.SemiBold else FontWeight.Normal),
                                color = YY.c.t2,
                            )
                        },
                        trailingIcon = {
                            if (isCustomActive) Icon(Icons.check, null, tint = YY.c.t1, modifier = Modifier.size(YY.s(13)))
                        },
                        onClick = {
                            onCustomModeChange(true)
                            menuOpen = false
                        },
                    )
                }
            }
        }
    }
}

@Composable
private fun CustomToneInputRow(
    instructions: String,
    onInstructionsChange: (String) -> Unit,
) {
    val inputStyle = YY.font(11f).copy(lineHeight = YY.sp(16f))
    BasicTextField(
        value = instructions,
        onValueChange = onInstructionsChange,
        minLines = 2,
        maxLines = 4,
        textStyle = inputStyle.copy(color = YY.c.t1),
        cursorBrush = SolidColor(YY.tint.accent),
        decorationBox = { inner ->
            if (instructions.isEmpty()) {
                Text(t("默认朗读指令（可选）"), style = inputStyle, color = YY.c.t3)
            }
            inner()
        },
        modifier = Modifier
            .fillMaxWidth()
            .padding(vertical = YY.s(8)),
    )
}

private fun countCustomizedAdvancedParams(
    params: CloudVoice.LocalTtsAdvancedParams,
    cloudMode: Boolean,
): Int {
    var count = 0
    if (!cloudMode) {
        if (params.responseFormat.isNotBlank() && params.responseFormat != "auto") count++
        if (params.languageMode.isNotBlank() && params.languageMode != "off") count++
        count += CloudVoice.parseHeaderRows(params.customHeaders).size
    }
    count += CloudVoice.parseExtraParamRows(params.extraBody)?.size
        ?: if (params.extraBody.isNotBlank()) 1 else 0
    return count
}

/** Quiet single-row entry opening the spacious Advanced Request Parameters BottomSheet. */
@Composable
internal fun LocalAdvancedParamsCard(
    p: CloudVoice.Provider,
    cloudMode: Boolean = false,
    externalTick: Int = 0,
    onChanged: () -> Unit,
) {
    var sheetOpen by remember(p) { mutableStateOf(false) }
    var localTick by remember(p) { mutableIntStateOf(0) }
    val customCount = remember(p, cloudMode, externalTick, localTick) {
        countCustomizedAdvancedParams(CloudVoice.localAdvancedParams(p), cloudMode)
    }
    val summary = if (customCount == 0) t("默认") else "${t("已自定义")} · $customCount"

    Spacer(Modifier.height(YY.s(12)))
    YYGroup {
        row {
            YYRow(
                title = t("高级请求参数"),
                value = summary,
                chevron = true,
                onClick = { sheetOpen = true },
            )
        }
    }

    if (sheetOpen) {
        AdvancedTtsParamsSheet(
            p = p,
            cloudMode = cloudMode,
            onSaved = {
                localTick++
                onChanged()
            },
            dismiss = { sheetOpen = false },
        )
    }
}
