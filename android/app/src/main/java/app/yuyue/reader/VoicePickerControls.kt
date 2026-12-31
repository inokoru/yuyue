package app.yuyue.reader

import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import app.yuyue.design.Icons
import app.yuyue.design.YY
import app.yuyue.design.YYGroup
import app.yuyue.design.YYLabel
import app.yuyue.design.YYSegments
import app.yuyue.speech.BookVoice
import app.yuyue.speech.CardVoice
import app.yuyue.speech.ClonedVoice
import app.yuyue.speech.CloudVoice
import app.yuyue.speech.KokoroVoice
import app.yuyue.speech.MiliVoice
import app.yuyue.speech.NeuTtsVoice
import app.yuyue.speech.PokkaClonedVoice
import app.yuyue.speech.PokkaVoice
import app.yuyue.speech.SystemVoice
import app.yuyue.t
import uniffi.yuyue_core.CharacterGender
import java.util.Locale

/** Pinned top preset option inside [VoicePickerSheet] (e.g. 跟随朗读设置 / 系统自带语音). */
data class VoicePickerQuickOption(
    val id: String,
    val avatarText: String,
    val title: String,
    val subtitle: String,
    val badge: String? = null,
    val keywords: String = "",
    val selected: Boolean,
    val onPreview: (() -> Unit)? = null,
    val onPick: () -> Unit,
)

/** Fine-grained voice source category shared by [VoicePickerSheet] and unit tests. */
sealed interface VoicePickerCategory {
    val id: String
    val title: String
    val searchAliases: String

    data object Mili : VoicePickerCategory {
        override val id: String = "mili"
        override val title: String get() = t("米粒离线")
        override val searchAliases: String = "mili 米粒 mili-tts 双语 离线 offline"
    }

    data object Pokka : VoicePickerCategory {
        override val id: String = "pokka"
        override val title: String get() = t("Pokka 离线")
        override val searchAliases: String = "pokka 离线 offline"
    }

    data object NeuTts : VoicePickerCategory {
        override val id: String = "neutts"
        override val title: String get() = t("NeuTTS 离线")
        override val searchAliases: String = "neutts 离线 offline"
    }

    data object Kokoro : VoicePickerCategory {
        override val id: String = "kokoro"
        override val title: String get() = t("Kokoro 离线")
        override val searchAliases: String = "kokoro 离线 offline"
    }

    data object Mine : VoicePickerCategory {
        override val id: String = "mine"
        override val title: String get() = t("我的")
        override val searchAliases: String = "clone cloned 克隆 我的"
    }

    data class Cloud(val provider: CloudVoice.Provider) : VoicePickerCategory {
        override val id: String = "cloud.${provider.key}"
        override val title: String get() = provider.title
        override val searchAliases: String get() = "${provider.title} ${provider.aliases} 云端 cloud"
    }

    data object System : VoicePickerCategory {
        override val id: String = "system"
        override val title: String get() = t("系统自带")
        override val searchAliases: String = "system android 系统自带 系统语音 本机"
    }
}

enum class VoicePickerGenderFilter {
    ALL, FEMALE, MALE;

    val title: String
        get() = when (this) {
            ALL -> t("全部")
            FEMALE -> t("女声")
            MALE -> t("男声")
        }

    fun matches(gender: CharacterGender): Boolean = when (this) {
        ALL -> true
        FEMALE -> gender == CharacterGender.F
        MALE -> gender == CharacterGender.M
    }
}

/** Pure categorization, query tokenization, and filtering engine for Android voice pickers. */
internal object VoicePickerCatalog {
    data class Item(
        val id: String,
        val name: String,
        val category: VoicePickerCategory,
        val detail: String,
        val badge: String?,
        val gender: CharacterGender,
        val searchText: String,
    )

    data class Section(
        val category: VoicePickerCategory,
        val items: List<Item>,
    ) {
        val id: String get() = category.id
        val title: String get() = category.title
    }

    fun sections(voices: List<BookVoice>): List<Section> = group(voices.map(::makeItem))

    fun group(items: List<Item>): List<Section> {
        val byCat = LinkedHashMap<VoicePickerCategory, MutableList<Item>>()
        for (item in items) {
            byCat.getOrPut(item.category) { mutableListOf() }.add(item)
        }
        val order = buildList<VoicePickerCategory> {
            add(VoicePickerCategory.Mili)
            add(VoicePickerCategory.Pokka)
            add(VoicePickerCategory.NeuTts)
            add(VoicePickerCategory.Kokoro)
            add(VoicePickerCategory.Mine)
            for (p in CloudVoice.Provider.entries) add(VoicePickerCategory.Cloud(p))
            add(VoicePickerCategory.System)
        }
        return order.mapNotNull { cat ->
            val list = byCat[cat]
            if (list.isNullOrEmpty()) null else Section(cat, list)
        }
    }

    fun filter(
        sections: List<Section>,
        query: String,
        category: VoicePickerCategory?,
        gender: VoicePickerGenderFilter,
    ): List<Section> {
        val tokens = queryTokens(query)
        return sections.mapNotNull { sec ->
            if (category != null && sec.category != category) return@mapNotNull null
            val matched = sec.items.filter { item ->
                if (!gender.matches(item.gender)) return@filter false
                if (tokens.isEmpty()) return@filter true
                tokens.all { item.searchText.contains(it) }
            }
            if (matched.isEmpty()) null else Section(sec.category, matched)
        }
    }

    fun matchesQuickOption(
        title: String,
        detail: String,
        keywords: String,
        query: String,
    ): Boolean {
        val tokens = queryTokens(query)
        if (tokens.isEmpty()) return true
        val hay = "$title $detail $keywords".lowercase(Locale.ROOT)
        return tokens.all { hay.contains(it) }
    }

    fun matchesVoice(
        hayParts: List<String>,
        gender: CharacterGender,
        query: String,
        genderFilter: VoicePickerGenderFilter,
    ): Boolean {
        if (!genderFilter.matches(gender)) return false
        val tokens = queryTokens(query)
        if (tokens.isEmpty()) return true
        val hay = (hayParts + genderKeywords(gender)).joinToString(" ").lowercase(Locale.ROOT)
        return tokens.all { hay.contains(it) }
    }

    fun queryTokens(query: String): List<String> =
        query.trim().lowercase(Locale.ROOT).split(Regex("\\s+")).filter { it.isNotEmpty() }

    fun genderKeywords(gender: CharacterGender): String = when (gender) {
        CharacterGender.F -> "女声 female woman"
        CharacterGender.M -> "男声 male man"
        CharacterGender.UNKNOWN -> ""
    }

    fun accentKeywords(tag: String): String {
        val lower = tag.replace('_', '-').lowercase(Locale.ROOT)
        return when {
            lower.startsWith("en-gb") -> "en-gb uk british 英音 英国"
            lower.startsWith("en-us") -> "en-us us american 美音 美国"
            lower.startsWith("en-au") -> "en-au au australian 澳音 澳大利亚"
            lower.startsWith("en-ie") -> "en-ie ie irish 爱尔兰"
            lower.startsWith("en-in") -> "en-in in indian 印度"
            else -> lower
        }
    }

    fun makeItem(voice: BookVoice): Item {
        val category: VoicePickerCategory
        val detail: String
        val badge: String?
        val gender: CharacterGender
        val extra = mutableListOf<String>()

        when (voice) {
            is MiliVoice -> {
                category = VoicePickerCategory.Mili
                detail = voice.summaryLine
                badge = null
                gender = voice.spec.gender
            }
            is PokkaVoice -> {
                category = VoicePickerCategory.Pokka
                detail = voice.summaryLine
                badge = voice.spec.variety.ifBlank { null }
                gender = voice.spec.gender
                if (voice.spec.variety.isNotBlank()) extra += accentKeywords(voice.spec.variety)
            }
            is NeuTtsVoice -> {
                category = VoicePickerCategory.NeuTts
                detail = voice.summaryLine
                badge = null
                gender = voice.spec.gender
            }
            is KokoroVoice -> {
                category = VoicePickerCategory.Kokoro
                detail = voice.summaryLine
                badge = null
                gender = voice.speaker.gender
            }
            is PokkaClonedVoice -> {
                category = VoicePickerCategory.Mine
                detail = voice.qualityName
                badge = null
                gender = CharacterGender.UNKNOWN
            }
            is ClonedVoice -> {
                category = VoicePickerCategory.Mine
                detail = voice.qualityName ?: t("克隆")
                badge = null
                gender = CharacterGender.UNKNOWN
            }
            is CardVoice -> {
                category = VoicePickerCategory.Mine
                detail = voice.qualityName ?: ""
                badge = null
                gender = voice.card.gender
            }
            is CloudVoice -> {
                category = VoicePickerCategory.Cloud(voice.provider)
                val lang = voice.language.orEmpty()
                detail = if (lang.isNotEmpty()) lang else voice.provider.title
                badge = lang.ifEmpty { null }
                gender = when (voice.gender?.lowercase(Locale.ROOT)) {
                    "female" -> CharacterGender.F
                    "male" -> CharacterGender.M
                    else -> CharacterGender.UNKNOWN
                }
                if (lang.isNotEmpty()) extra += accentKeywords(lang)
            }
            is SystemVoice -> {
                category = VoicePickerCategory.System
                val locTag = voice.localeTag.orEmpty()
                detail = if (voice.isSystemDefault) {
                    t("直接调用本机当前系统语音引擎")
                } else {
                    locTag.ifEmpty { t("系统自带") }
                }
                badge = voice.qualityName ?: locTag.ifEmpty { null }
                gender = voice.inferredGender
                if (locTag.isNotEmpty()) {
                    extra += locTag
                    extra += accentKeywords(locTag)
                }
            }
            else -> {
                category = VoicePickerCategory.System
                detail = voice.qualityName.orEmpty()
                badge = null
                gender = CharacterGender.UNKNOWN
            }
        }

        val hay = buildList {
            add(voice.id)
            add(voice.name)
            add(detail)
            badge?.let(::add)
            add(category.title)
            add(category.searchAliases)
            add(genderKeywords(gender))
            addAll(extra)
        }.joinToString(" ").lowercase(Locale.ROOT)

        return Item(
            id = voice.id,
            name = voice.name,
            category = category,
            detail = detail,
            badge = badge,
            gender = gender,
            searchText = hay,
        )
    }
}

@Composable
internal fun VoicePickerSearchAndFilterBar(
    query: String,
    onQueryChange: (String) -> Unit,
    categories: List<Pair<VoicePickerCategory, Int>>,
    totalCount: Int,
    selectedCategory: VoicePickerCategory?,
    onSelectCategory: (VoicePickerCategory?) -> Unit,
    genderFilter: VoicePickerGenderFilter,
    onSelectGender: (VoicePickerGenderFilter) -> Unit,
) {
    Column(
        modifier = Modifier
            .fillMaxWidth()
            .padding(horizontal = 16.dp)
            .padding(top = 4.dp, bottom = 5.dp),
        verticalArrangement = Arrangement.spacedBy(6.dp),
    ) {
        val shape = RoundedCornerShape(YY.s(10))
        Row(
            modifier = Modifier
                .fillMaxWidth()
                .height(YY.s(34))
                .clip(shape)
                .background(YY.c.card)
                .border(0.5.dp, YY.c.line, shape)
                .padding(horizontal = YY.s(10)),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(YY.s(6)),
        ) {
            Icon(Icons.search, null, tint = YY.c.t3, modifier = Modifier.size(YY.s(13)))
            Box(Modifier.weight(1f)) {
                BasicTextField(
                    value = query,
                    onValueChange = onQueryChange,
                    singleLine = true,
                    textStyle = YY.font(12f).copy(color = YY.c.t1),
                    cursorBrush = SolidColor(YY.tint.accent),
                    keyboardOptions = KeyboardOptions(imeAction = ImeAction.Search),
                    decorationBox = { inner ->
                        if (query.isEmpty()) {
                            Text(t("搜索音色、来源或特征…"), style = YY.font(12f), color = YY.c.t3, maxLines = 1)
                        }
                        inner()
                    },
                    modifier = Modifier.fillMaxWidth().testTag("yy.voicePicker.search"),
                )
            }
            if (query.isNotEmpty()) {
                Icon(
                    Icons.xmarkCircleFill,
                    contentDescription = t("清空搜索"),
                    tint = YY.c.t3,
                    modifier = Modifier
                        .size(YY.s(14))
                        .clickable { onQueryChange("") },
                )
            }
        }

        if (categories.size > 1) {
            Row(
                modifier = Modifier
                    .fillMaxWidth()
                    .horizontalScroll(rememberScrollState()),
                horizontalArrangement = Arrangement.spacedBy(6.dp),
            ) {
                VoicePickerCategoryChip(
                    title = t("全部"),
                    count = totalCount,
                    selected = selectedCategory == null,
                    onClick = { onSelectCategory(null) },
                )
                categories.forEach { (cat, count) ->
                    VoicePickerCategoryChip(
                        title = cat.title,
                        count = count,
                        selected = selectedCategory == cat,
                        onClick = { onSelectCategory(cat) },
                    )
                }
            }
        }

        YYSegments(
            items = VoicePickerGenderFilter.entries.map { it to it.title },
            selection = genderFilter,
            onSelect = onSelectGender,
            small = true,
        )
    }
}

@Composable
private fun VoicePickerCategoryChip(
    title: String,
    count: Int,
    selected: Boolean,
    onClick: () -> Unit,
) {
    val shape = RoundedCornerShape(999.dp)
    Row(
        modifier = Modifier
            .clip(shape)
            .background(if (selected) YY.c.card else YY.c.inset)
            .border(0.5.dp, if (selected) YY.tint.accent.copy(alpha = 0.45f) else YY.c.line, shape)
            .clickable(onClick = onClick)
            .padding(horizontal = 9.dp, vertical = 5.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(4.dp),
    ) {
        Text(
            title,
            style = YY.font(11.5f, if (selected) FontWeight.SemiBold else FontWeight.Medium),
            color = if (selected) YY.c.t1 else YY.c.t2,
            maxLines = 1,
        )
        Text(
            "$count",
            style = YY.font(10.5f),
            color = YY.c.t3,
            maxLines = 1,
        )
    }
}

@Composable
internal fun VoicePickerQuickOptionsSection(
    options: List<VoicePickerQuickOption>,
) {
    if (options.isEmpty()) return
    YYLabel(t("发音方式"), top = 4.dp)
    YYGroup {
        options.forEach { opt ->
            row {
                Row(
                    modifier = Modifier
                        .fillMaxWidth()
                        .clickable { opt.onPick() }
                        .padding(vertical = 8.dp),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(9.dp),
                ) {
                    Box(
                        modifier = Modifier
                            .size(28.dp)
                            .clip(CircleShape)
                            .background(if (opt.selected) YY.tint.accentSoft else YY.c.inset)
                            .then(if (opt.onPreview != null) Modifier.clickable { opt.onPreview.invoke() } else Modifier),
                        contentAlignment = Alignment.Center,
                    ) {
                        if (opt.onPreview != null) {
                            Icon(
                                Icons.play,
                                t("试听"),
                                tint = if (opt.selected) YY.tint.accent else YY.c.t2,
                                modifier = Modifier.size(12.dp),
                            )
                        } else {
                            Text(
                                opt.avatarText,
                                style = YY.font(11.5f, FontWeight.SemiBold),
                                color = if (opt.selected) YY.tint.accent else YY.c.t2,
                            )
                        }
                    }
                    Column(Modifier.weight(1f)) {
                        Row(
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(5.dp),
                        ) {
                            Text(
                                opt.title,
                                style = YY.font(12.5f, if (opt.selected) FontWeight.SemiBold else FontWeight.Medium),
                                color = YY.c.t1,
                                maxLines = 1,
                                overflow = TextOverflow.Ellipsis,
                            )
                            opt.badge?.takeIf { it.isNotBlank() }?.let { b ->
                                Text(
                                    b,
                                    style = YY.font(9.5f, FontWeight.Medium),
                                    color = YY.c.t2,
                                    modifier = Modifier
                                        .background(YY.c.inset, RoundedCornerShape(4.dp))
                                        .padding(horizontal = 5.dp, vertical = 1.dp),
                                )
                            }
                        }
                        if (opt.subtitle.isNotBlank()) {
                            Text(
                                opt.subtitle,
                                style = YY.font(10.5f),
                                color = YY.c.t3,
                                maxLines = 1,
                                overflow = TextOverflow.Ellipsis,
                            )
                        }
                    }
                    if (opt.selected) {
                        Icon(Icons.check, null, tint = YY.tint.accent, modifier = Modifier.size(15.dp))
                    }
                }
            }
        }
    }
}

@Composable
internal fun VoicePickerEmptyState(
    onReset: () -> Unit,
) {
    Column(
        modifier = Modifier
            .fillMaxWidth()
            .padding(vertical = 32.dp),
        horizontalAlignment = Alignment.CenterHorizontally,
        verticalArrangement = Arrangement.spacedBy(8.dp),
    ) {
        Icon(Icons.search, null, tint = YY.c.t3, modifier = Modifier.size(22.dp))
        Text(t("未找到匹配的音色"), style = YY.font(12.5f, FontWeight.Medium), color = YY.c.t2)
        Box(
            modifier = Modifier
                .clip(RoundedCornerShape(999.dp))
                .background(YY.tint.accentSoft)
                .clickable(onClick = onReset)
                .padding(horizontal = 14.dp, vertical = 6.dp),
        ) {
            Text(t("清空筛选"), style = YY.font(11.5f, FontWeight.Medium), color = YY.tint.accent)
        }
    }
}
