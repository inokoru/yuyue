package app.yuyue.shelf

import android.graphics.Bitmap
import android.graphics.BitmapFactory
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.PickVisualMediaRequest
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.clickable
import androidx.compose.foundation.combinedClickable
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
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.Icon
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.rememberModalBottomSheetState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.foundation.background
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import app.yuyue.design.ButtonKind
import app.yuyue.design.YYSheetDragHandle
import app.yuyue.design.ButtonSize
import app.yuyue.design.Icons
import app.yuyue.design.YY
import app.yuyue.design.YYButton
import app.yuyue.design.YYField
import app.yuyue.design.YYGroup
import app.yuyue.design.YYLabel
import app.yuyue.design.YYNote
import app.yuyue.design.YYRow
import app.yuyue.library.Library
import app.yuyue.library.ShelfFilter
import app.yuyue.library.title
import app.yuyue.reader.TxtLayoutSheet
import app.yuyue.t
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import uniffi.yuyue_core.BookFormat
import java.io.ByteArrayOutputStream

/** 看哪些书: all, a status the app keeps, or one of your 合集 — which can be made, renamed and deleted here. */
@OptIn(ExperimentalMaterial3Api::class)
/** 换图标: the icons a collection can have, four to a row, and 按名字自动选. */
@Composable
internal fun IconPicker(c: uniffi.yuyue_core.BookCollection, dismiss: () -> Unit, pick: (String?) -> Unit) {
    val current = c.icon
    androidx.compose.material3.AlertDialog(
        onDismissRequest = dismiss,
        containerColor = YY.c.card,
        title = { Text(t("换图标"), color = YY.c.t1) },
        text = {
            Column(verticalArrangement = Arrangement.spacedBy(YY.s(8))) {
                for (line in app.yuyue.library.CollectionIcon.choices.chunked(4)) {
                    Row(horizontalArrangement = Arrangement.spacedBy(YY.s(8))) {
                        for ((symbol, name) in line) {
                            val on = symbol == current
                            Column(
                                Modifier.weight(1f).clip(RoundedCornerShape(YY.s(10)))
                                    .background(if (on) YY.tint.accentSoft else YY.c.inset).clickable { pick(symbol) }.padding(vertical = YY.s(8)),
                                horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(YY.s(3)),
                            ) {
                                Icon(app.yuyue.library.CollectionIcon.vector(symbol), null, tint = if (on) YY.tint.accent else YY.c.t1, modifier = Modifier.size(YY.s(18)))
                                Text(t(name), style = YY.font(10f), color = YY.c.t2, maxLines = 1)
                            }
                        }
                        repeat(4 - line.size) { Spacer(Modifier.weight(1f)) }
                    }
                }
            }
        },
        confirmButton = { androidx.compose.material3.TextButton({ pick(null) }) { Text(t("按名称自动匹配"), color = YY.tint.accent) } },
        dismissButton = { androidx.compose.material3.TextButton(dismiss) { Text(t("取消"), color = YY.c.t2) } },
    )
}

private enum class PickState { None, Partial, All }

@OptIn(androidx.compose.foundation.ExperimentalFoundationApi::class)
@Composable
private fun ChoiceRow(
    name: String,
    icon: androidx.compose.ui.graphics.vector.ImageVector,
    count: Int,
    state: PickState,
    onLong: (() -> Unit)? = null,
    onClick: () -> Unit,
) {
    Row(
        Modifier.fillMaxWidth().combinedClickable(onClick = onClick, onLongClick = onLong).padding(vertical = YY.s(10)),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(YY.s(10)),
    ) {
        Icon(icon, null, tint = YY.c.t2, modifier = Modifier.size(YY.s(16)))
        Text(
            name,
            style = YY.font(11.5f, if (state != PickState.None) FontWeight.SemiBold else FontWeight.Normal),
            color = YY.c.t1,
            maxLines = 1,
            overflow = TextOverflow.Ellipsis,
            modifier = Modifier.weight(1f),
        )
        Text("$count", style = YY.font(10.5f, tnum = true), color = YY.c.t3)
        when (state) {
            PickState.All -> Icon(Icons.check, null, tint = YY.tint.accent, modifier = Modifier.size(YY.s(13)))
            PickState.Partial -> Icon(Icons.minus, null, tint = YY.tint.accent, modifier = Modifier.size(YY.s(13)))
            PickState.None -> {}
        }
    }
}

/** A name typed in: a new 合集, or a new name for one. Null when cancelled. */
@Composable
fun NameDialog(title: String, initial: String, done: (String?) -> Unit) {
    var name by remember { mutableStateOf(initial) }
    AlertDialog(
        onDismissRequest = { done(null) },
        containerColor = YY.c.card,
        title = { Text(title, color = YY.c.t1) },
        text = { OutlinedTextField(name, { name = it }, singleLine = true, placeholder = { Text(t("合集名称")) }) },
        confirmButton = { TextButton({ done(name.trim().ifEmpty { null }) }) { Text(t("确定"), color = YY.tint.accent) } },
        // 取消 beside a name being typed is red, as the phone's own prompts have it.
        dismissButton = { TextButton({ done(null) }) { Text(t("取消"), color = YY.c.danger) } },
    )
}

/** 书的信息, from 长按 · 编辑信息: the cover and 换封面, the name and author the shelf shows,
 *  its status and 合集. */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun BookInfoSheet(library: Library, book: uniffi.yuyue_core.BookSummary, dismiss: () -> Unit) {
    var title by remember { mutableStateOf(book.title) }
    var author by remember { mutableStateOf(book.authors.joinToString(t("、"))) }
    var comment by remember(book.id) { mutableStateOf(book.comment ?: "") }
    var picking by remember { mutableStateOf(false) }
    var statusShown by remember { mutableStateOf(false) }
    var txtLayoutShown by remember { mutableStateOf(false) }
    var txtDoubt by remember { mutableStateOf<String?>(null) }
    val context = LocalContext.current
    val current = library.books.firstOrNull { it.id == book.id } ?: book
    LaunchedEffect(current.id, current.format) {
        txtDoubt = if (current.format == BookFormat.TXT) {
            withContext(Dispatchers.IO) { runCatching { library.core.txtDoubt(current.id) }.getOrNull() }
        } else {
            null
        }
    }
    val photo = rememberLauncherForActivityResult(ActivityResultContracts.PickVisualMedia()) { uri ->
        uri ?: return@rememberLauncherForActivityResult
        val bytes = context.contentResolver.openInputStream(uri)?.use { it.readBytes() } ?: return@rememberLauncherForActivityResult
        coverJpeg(bytes)?.let { library.setCover(current, it) }
    }
    fun save() {
        val authors = author.split('、', ',', '，', ';', '；', '/').map { it.trim() }.filter { it.isNotEmpty() }
        if (title.trim() != current.title || authors != current.authors) library.editInfo(current, title.trim(), authors)
        val nextComment = comment.trim()
        if (nextComment != (current.comment ?: "")) library.setComment(current, nextComment)
    }
    ModalBottomSheet({ save(); dismiss() }, sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true), containerColor = YY.c.bg, dragHandle = { YYSheetDragHandle() }) {
        Column(Modifier.verticalScroll(rememberScrollState()).padding(horizontal = 16.dp).padding(bottom = 28.dp)) {
            Row(verticalAlignment = Alignment.Bottom, horizontalArrangement = Arrangement.spacedBy(14.dp)) {
                BookCover(current, Modifier.width(84.dp))
                YYButton(t("换封面"), ButtonKind.Raised, ButtonSize.Small) { photo.launch(PickVisualMediaRequest(ActivityResultContracts.PickVisualMedia.ImageOnly)) }
                Spacer(Modifier.weight(1f))
                YYButton(t("完成"), ButtonKind.Main, ButtonSize.Small) { save(); dismiss() }
            }
            Spacer(Modifier.size(14.dp))
            YYGroup {
                row { YYField(t("书名"), 44f) { Field(title, t("留空则使用文件自带信息")) { title = it } } }
                row { YYField(t("作者"), 44f) { Field(author, t("几位作者用顿号隔开")) { author = it } } }
            }
            YYLabel(t("短评"))
            YYGroup {
                row {
                    Box(Modifier.fillMaxWidth().heightIn(min = YY.s(64)).padding(vertical = YY.s(10))) {
                        if (comment.isEmpty()) Text(t("写一句短评或备注（选填）"), style = YY.font(11.5f), color = YY.c.t3)
                        BasicTextField(
                            comment,
                            { comment = it },
                            textStyle = YY.font(11.5f).copy(color = YY.c.t1, lineHeight = 18.sp),
                            cursorBrush = SolidColor(YY.tint.accent),
                            modifier = Modifier.fillMaxWidth(),
                        )
                    }
                }
            }
            YYLabel(t("这本书"))
            YYGroup {
                row {
                    Box {
                        YYRow(t("状态"), value = current.status.title, chevron = true, onClick = { statusShown = true })
                        StatusMenu(statusShown, { statusShown = false }, current, library, pick = null, delete = null)
                    }
                }
                row {
                    val names = library.collections.filter { it.id in current.collections }.joinToString(t("、")) { it.name }
                    YYRow(t("合集"), value = names.ifEmpty { t("没有") }, chevron = true, onClick = { picking = true })
                }
                if (current.format == BookFormat.TXT) row {
                    YYRow(
                        t("编码和目录"),
                        chevron = true,
                        trailing = {
                            txtDoubt?.let { doubt ->
                                Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(4.dp)) {
                                    Icon(Icons.warning, null, tint = YY.c.warn, modifier = Modifier.size(YY.s(12)))
                                    Text(doubt, style = YY.font(10.5f), color = YY.c.warn, maxLines = 1, overflow = TextOverflow.Ellipsis)
                                }
                            }
                        },
                        onClick = { txtLayoutShown = true },
                    )
                }
                if (current.readMinutes > 0u) row { YYRow(t("全书阅读"), value = t("约 %@", app.yuyue.library.hoursText(current.readMinutes.toInt()))) }
                if (current.listenMinutes > 0u) row { YYRow(t("全书听书"), value = t("约 %@", app.yuyue.library.hoursText(current.listenMinutes.toInt()))) }
            }
            YYNote(t("仅修改书架显示信息，不会改动原文件。"))
        }
    }
    if (picking) CollectionPickerSheet(library, current.id) { picking = false }
    if (txtLayoutShown) TxtLayoutSheet(library, current.id, current.title, rebuilt = { txtLayoutShown = false; dismiss() }) { txtLayoutShown = false }
}

@Composable
fun Field(value: String, placeholder: String, onChange: (String) -> Unit) {
    BasicTextField(
        value, onChange, singleLine = true,
        textStyle = YY.font(11.5f).copy(color = YY.c.t1),
        cursorBrush = SolidColor(YY.tint.accent),
        decorationBox = { inner ->
            if (value.isEmpty()) Text(placeholder, style = YY.font(11.5f), color = YY.c.t3)
            inner()
        },
        modifier = Modifier.fillMaxWidth(),
    )
}

/** 加入合集: the book's 合集 ticked; a tap puts it in or takes it out; a name makes a new one. */
@Composable
fun CollectionPickerSheet(library: Library, bookID: String, dismiss: () -> Unit) =
    CollectionPickerSheet(library, listOf(bookID), dismiss)

/** 加入合集: supports single or multiple books; partial membership shows a dash, tapping puts all in or takes all out. */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun CollectionPickerSheet(library: Library, bookIDs: List<String>, dismiss: () -> Unit) {
    val ids = remember(bookIDs) { bookIDs.distinct() }
    val idSet = remember(ids) { ids.toSet() }
    val isBatch = ids.size > 1
    var query by remember { mutableStateOf("") }
    val books = library.books.filter { it.id in idSet }
    val subtitle = if (isBatch) t("已选 %lld 本", ids.size) else books.firstOrNull()?.title
    ModalBottomSheet(dismiss, sheetState = rememberModalBottomSheetState(), containerColor = YY.c.bg, dragHandle = { YYSheetDragHandle() }) {
        Column(Modifier.verticalScroll(rememberScrollState()).padding(horizontal = 16.dp).padding(bottom = 28.dp)) {
            Row(
                Modifier.fillMaxWidth().padding(start = 4.dp, end = 4.dp, bottom = 10.dp),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(12.dp),
            ) {
                Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
                    Text(t("加入合集"), style = YY.font(14f, FontWeight.Bold), color = YY.c.t1)
                    if (!subtitle.isNullOrBlank()) {
                        Text(subtitle, style = YY.font(11f, tnum = isBatch), color = YY.c.t3, maxLines = 1, overflow = TextOverflow.Ellipsis)
                    }
                }
                if (isBatch) {
                    YYButton(t("完成"), ButtonKind.Main, ButtonSize.Small, onClick = dismiss)
                }
            }
            YYGroup {
                row { YYField(t("找合集"), 44f) { Field(query, t("搜索或新建合集")) { query = it } } }
            }
            Spacer(Modifier.size(12.dp))
            val trimmed = query.trim()
            val shown = library.collections.filter { trimmed.isEmpty() || it.name.contains(trimmed, ignoreCase = true) }
            YYGroup {
                for (c in shown) {
                    row {
                        val memberCount = books.count { c.id in it.collections }
                        val state = when {
                            books.isNotEmpty() && memberCount == books.size -> PickState.All
                            memberCount > 0 -> PickState.Partial
                            else -> PickState.None
                        }
                        ChoiceRow(c.name, app.yuyue.library.CollectionIcon.of(c), c.count.toInt(), state) {
                            if (ids.isNotEmpty()) library.setBooks(ids, c.id, state != PickState.All)
                        }
                    }
                }
                if (trimmed.isNotEmpty() && library.collections.none { it.name.equals(trimmed, ignoreCase = true) }) {
                    row {
                        Row(
                            Modifier.fillMaxWidth().clickable {
                                if (ids.isNotEmpty()) {
                                    library.createCollection(trimmed, ids)
                                    query = ""
                                }
                            }.padding(vertical = YY.s(10)),
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(YY.s(10)),
                        ) {
                            Icon(Icons.add, null, tint = YY.tint.accent, modifier = Modifier.size(YY.s(16)))
                            Text(t("新建合集“%@”", trimmed), style = YY.font(11.5f, FontWeight.SemiBold), color = YY.tint.accent)
                        }
                    }
                }
                if (shown.isEmpty() && trimmed.isEmpty()) row { YYRow(t("输入名称即可新建合集")) }
            }
        }
    }
}

/** 换封面: the picked picture, as a JPEG no bigger than a cover needs. */
fun coverJpeg(bytes: ByteArray, longest: Int = 1200): ByteArray? {
    val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
    BitmapFactory.decodeByteArray(bytes, 0, bytes.size, bounds)
    if (bounds.outWidth <= 0) return null
    var sample = 1
    while (maxOf(bounds.outWidth, bounds.outHeight) / (sample * 2) >= longest) sample *= 2
    val b = BitmapFactory.decodeByteArray(bytes, 0, bytes.size, BitmapFactory.Options().apply { inSampleSize = sample }) ?: return null
    val scale = minOf(1f, longest.toFloat() / maxOf(b.width, b.height))
    val out = if (scale < 1f) Bitmap.createScaledBitmap(b, (b.width * scale).toInt(), (b.height * scale).toInt(), true) else b
    return ByteArrayOutputStream().use { out.compress(Bitmap.CompressFormat.JPEG, 85, it); it.toByteArray() }
}
