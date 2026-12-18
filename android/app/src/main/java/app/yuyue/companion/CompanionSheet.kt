package app.yuyue.companion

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
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.text.ClickableText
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
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.draw.clip
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.platform.LocalSoftwareKeyboardController
import androidx.compose.ui.text.AnnotatedString
import androidx.compose.ui.text.SpanStyle
import androidx.compose.ui.text.TextRange
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.buildAnnotatedString
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.TextFieldValue
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.text.withStyle
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import app.yuyue.design.ButtonKind
import app.yuyue.design.ButtonSize
import app.yuyue.design.Icons
import app.yuyue.design.Prefs
import app.yuyue.design.YY
import app.yuyue.design.YYButton
import app.yuyue.design.YYMotion
import app.yuyue.design.YYSegments
import app.yuyue.design.YYSheetDragHandle
import app.yuyue.design.pressable
import app.yuyue.design.rememberPref
import app.yuyue.reader.OfflineVoiceMicButton
import app.yuyue.reader.ReaderModel
import app.yuyue.shelf.BookCover
import app.yuyue.t
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import uniffi.yuyue_core.BookSummary
import uniffi.yuyue_core.ReadingStatus
import kotlin.math.roundToInt

/** 书伴 on the phone, as on iPhone: the talk in a sheet over the page; a 出处
 *  tag turns the page underneath, `@` adds books to compare, `/` opens quick reading commands,
 *  and answers can be saved straight into 想法. */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun CompanionSheet(model: ReaderModel, settings: () -> Unit, dismiss: () -> Unit) {
    val companion = model.companion
    var draft by remember { mutableStateOf(TextFieldValue("")) }
    var contextBookIds by remember { mutableStateOf(listOf(model.bookID)) }
    var shelfBooks by remember { mutableStateOf<List<BookSummary>>(emptyList()) }
    var slashDismissedFor by remember { mutableStateOf<String?>(null) }
    var slashManualOpen by remember { mutableStateOf(false) }
    var mentionDismissedFor by remember { mutableStateOf<String?>(null) }
    var mentionManualOpen by remember { mutableStateOf(false) }
    var undoSnapshot by remember { mutableStateOf<List<BookCompanion.Turn>?>(null) }
    var undoToastMessage by remember { mutableStateOf<String?>(null) }
    var undoToastTick by remember { mutableIntStateOf(0) }
    var modelPickerOpen by remember { mutableStateOf(false) }
    var modelTick by remember { mutableIntStateOf(0) }
    var pickingThought by remember { mutableStateOf(false) }
    var pickedMessages by remember { mutableStateOf<Set<BookCompanion.MessagePick>>(emptySet()) }
    var previewMerged by remember { mutableStateOf(false) }
    var expandedPrompts by remember { mutableStateOf<Set<String>>(emptySet()) }
    var expandedContexts by remember { mutableStateOf<Set<String>>(emptySet()) }
    var expandedWholeTurns by remember { mutableStateOf<Set<String>>(emptySet()) }
    var scopeMenuOpen by remember { mutableStateOf(false) }
    var scopeDetailOpen by remember { mutableStateOf(false) }
    val context = androidx.compose.ui.platform.LocalContext.current
    val focusRequester = remember { FocusRequester() }
    val keyboard = LocalSoftwareKeyboardController.current
    val activeProviderPref by rememberPref("companion.provider", "")
    val addedProvidersPref by rememberPref("companion.added", "")
    val currentConfig = remember(activeProviderPref, addedProvidersPref, modelTick) { CompanionConfig.current }

    LaunchedEffect(model.bookID) {
        contextBookIds = listOf(model.bookID)
        companion.refreshCoverageSummary()
        val libBooks = model.library.books
        shelfBooks = if (libBooks.isNotEmpty()) {
            libBooks
        } else {
            withContext(Dispatchers.IO) { runCatching { model.core.books() }.getOrDefault(emptyList()) }
        }
    }

    LaunchedEffect(undoToastTick) {
        if (undoToastMessage == null) return@LaunchedEffect
        val waitMs = if (undoSnapshot != null) 5000L else 1800L
        delay(waitMs)
        undoToastMessage = null
        undoSnapshot = null
    }

    val allReadableBooks = remember(model.library.books, shelfBooks, model.detail?.summary) {
        val base = model.library.books.ifEmpty { shelfBooks }
        val current = model.detail?.summary
        if (current != null && base.none { it.id == current.id }) listOf(current) + base else base
    }
    val booksById = remember(allReadableBooks) { allReadableBooks.associateBy { it.id } }
    val resolvedContextBooks = remember(contextBookIds, booksById, model.detail?.summary, model.bookID) {
        contextBookIds.mapNotNull { id ->
            booksById[id] ?: if (id == model.bookID) model.detail?.summary else null
        }
    }
    val hasMultiBookContext = resolvedContextBooks.size > 1 ||
        (resolvedContextBooks.size == 1 && resolvedContextBooks[0].id != model.bookID)

    fun allSelectablePicks(): Set<BookCompanion.MessagePick> {
        val out = LinkedHashSet<BookCompanion.MessagePick>()
        for (turn in companion.turns) {
            if (turn.question.trim().isNotEmpty()) out += BookCompanion.MessagePick(turn.id, BookCompanion.MessagePick.Role.Question)
            if (turn.answer != null) out += BookCompanion.MessagePick(turn.id, BookCompanion.MessagePick.Role.Answer)
        }
        return out
    }

    fun dismissSlashMenu() {
        slashManualOpen = false
        if (CompanionCommand.slashQuery(draft.text) != null) slashDismissedFor = draft.text
    }

    fun dismissMentionMenu() {
        mentionManualOpen = false
        if (CompanionMention.activeQuery(draft.text, draft.selection.end) != null) mentionDismissedFor = draft.text
    }

    fun dismissAllPickers() {
        dismissSlashMenu()
        dismissMentionMenu()
    }

    fun clearChatWithUndo() {
        if (companion.turns.isEmpty() && !companion.busy) return
        val count = maxOf(1, companion.turns.size)
        val snap = companion.clearWithUndo()
        if (snap.isNotEmpty()) {
            undoSnapshot = snap
            undoToastMessage = t("已清空 %lld 轮对话", count)
            undoToastTick++
        }
    }

    fun undoClearChat() {
        val snap = undoSnapshot ?: return
        undoSnapshot = null
        undoToastMessage = null
        companion.restore(snap)
    }

    fun enterPicking(initial: BookCompanion.MessagePick? = null) {
        dismissAllPickers()
        pickedMessages = initial?.let { setOf(it) } ?: emptySet()
        previewMerged = false
        pickingThought = true
    }

    fun exitPicking() {
        pickingThought = false
        previewMerged = false
        pickedMessages = emptySet()
    }

    fun togglePick(pick: BookCompanion.MessagePick) {
        pickedMessages = if (pick in pickedMessages) pickedMessages - pick else pickedMessages + pick
        if (pickedMessages.isEmpty()) previewMerged = false
    }

    val promptVersion = CompanionPrompts.version
    val mentionMatch = remember(draft.text, draft.selection.end, mentionDismissedFor) {
        if (mentionDismissedFor == draft.text) null
        else CompanionMention.activeQuery(draft.text, draft.selection.end)
    }
    val mentionQuery = mentionMatch?.query ?: if (mentionManualOpen) "" else null
    val mentionMenuOpen = mentionQuery != null
    val mentionMatches = remember(mentionQuery, allReadableBooks, model.bookID) {
        if (mentionQuery != null) CompanionMention.matching(mentionQuery, allReadableBooks, model.bookID) else emptyList()
    }

    val slashQuery = if (mentionMenuOpen) {
        null
    } else {
        CompanionCommand.slashQuery(draft.text)?.takeIf { slashDismissedFor != draft.text }
            ?: if (slashManualOpen) "" else null
    }
    val slashMatches = remember(slashQuery, promptVersion) {
        if (slashQuery != null) CompanionCommand.matching(slashQuery) else emptyList()
    }

    fun insertAtTrigger() {
        slashManualOpen = false
        mentionDismissedFor = null
        val text = draft.text
        val caret = draft.selection.end.coerceIn(0, text.length)
        val prefix = text.substring(0, caret)
        val suffix = text.substring(caret)
        val needsSpace = prefix.isNotEmpty() && !prefix.last().isWhitespace()
        val insertion = (if (needsSpace) " " else "") + "@"
        val nextText = prefix + insertion + suffix
        val nextCaret = prefix.length + insertion.length
        draft = TextFieldValue(nextText, TextRange(nextCaret))
        runCatching { focusRequester.requestFocus() }
    }

    fun toggleMentionMenu() {
        slashManualOpen = false
        if (mentionMenuOpen) {
            if (mentionMatch != null && mentionMatch.query.isEmpty()) {
                val (nextText, nextCaret) = CompanionMention.removing(mentionMatch, draft.text)
                draft = TextFieldValue(nextText, TextRange(nextCaret))
            }
            dismissMentionMenu()
            return
        }
        insertAtTrigger()
    }

    fun pickMentionBook(book: BookSummary) {
        if (mentionMatch != null) {
            val (nextText, nextCaret) = CompanionMention.removing(mentionMatch, draft.text)
            draft = TextFieldValue(nextText, TextRange(nextCaret))
        }
        contextBookIds = if (book.id in contextBookIds) {
            if (book.id != model.bookID) contextBookIds.filterNot { it == book.id } else contextBookIds
        } else {
            contextBookIds + book.id
        }
        mentionManualOpen = false
        mentionDismissedFor = null
        runCatching { focusRequester.requestFocus() }
    }

    fun send(text: String, action: CompanionCommand.Action? = null, displayQuestion: String? = null) {
        val q = text.trim()
        if (q.isEmpty() || companion.busy) return
        val refs = resolvedContextBooks.map(BookCompanion.ReferencedBook::fromSummary)
        companion.ask(
            question = q,
            quote = model.companionQuote,
            anchor = model.companionAnchor,
            action = action,
            displayQuestion = displayQuestion,
            referencedBooks = refs,
        )
        draft = TextFieldValue("")
        slashManualOpen = false
        slashDismissedFor = null
        mentionManualOpen = false
        mentionDismissedFor = null
        if (contextBookIds.size > 1 || (contextBookIds.size == 1 && contextBookIds[0] != model.bookID)) {
            contextBookIds = listOf(model.bookID)
        }
        model.clearCompanionQuote()
    }

    fun executeCommand(command: CompanionCommand, argument: String) {
        val arg = argument.trim()
        when (val act = command.action) {
            CompanionCommand.Action.Recap,
            CompanionCommand.Action.Chapter,
            CompanionCommand.Action.Characters,
            CompanionCommand.Action.Explain,
            CompanionCommand.Action.Quote,
            CompanionCommand.Action.Quiz,
            CompanionCommand.Action.Notes,
            is CompanionCommand.Action.Custom -> {
                if (companion.busy) return
                command.question(arg, model.companionQuote != null, model.chapterTitle)?.let { q ->
                    slashManualOpen = false
                    slashDismissedFor = null
                    val display = if (act is CompanionCommand.Action.Custom) {
                        if (arg.isEmpty()) command.title else "${command.title}：$arg"
                    } else null
                    send(q, act, displayQuestion = display)
                }
            }
            is CompanionCommand.Action.Scope -> {
                slashManualOpen = false
                slashDismissedFor = null
                companion.selectScope(act.scope)
                draft = TextFieldValue("")
                if (arg.isNotEmpty() && !companion.busy) {
                    val refs = resolvedContextBooks.map(BookCompanion.ReferencedBook::fromSummary)
                    companion.ask(
                        question = arg,
                        quote = model.companionQuote,
                        scope = act.scope,
                        anchor = model.companionAnchor,
                        referencedBooks = refs,
                    )
                    model.clearCompanionQuote()
                }
            }
            CompanionCommand.Action.Model -> {
                slashManualOpen = false
                slashDismissedFor = null
                draft = TextFieldValue("")
                keyboard?.hide()
                modelPickerOpen = true
            }
            CompanionCommand.Action.Settings -> {
                slashManualOpen = false
                slashDismissedFor = null
                draft = TextFieldValue("")
                keyboard?.hide()
                settings()
            }
            CompanionCommand.Action.Clear -> {
                slashManualOpen = false
                slashDismissedFor = null
                draft = TextFieldValue("")
                clearChatWithUndo()
            }
        }
    }

    fun submitDraft() {
        val parsed = CompanionCommand.parse(draft.text)
        if (parsed != null) {
            executeCommand(parsed.command, parsed.argument)
        } else {
            send(draft.text)
        }
    }

    val canSubmit = remember(draft.text, companion.busy) {
        val trimmed = draft.text.trim()
        if (trimmed.isEmpty()) false
        else {
            val parsed = CompanionCommand.parse(draft.text)
            if (parsed != null && parsed.command.category == CompanionCommand.Category.Control && parsed.argument.isEmpty()) true
            else !companion.busy
        }
    }

    ModalBottomSheet({ model.pager.setSource(null); dismiss() }, sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true), containerColor = YY.c.bg, dragHandle = { YYSheetDragHandle(bottom = 2.dp) }) {
        Column(Modifier.fillMaxWidth().fillMaxHeight(0.92f).imePadding()) {
            Row(Modifier.fillMaxWidth().padding(start = 16.dp, end = 12.dp), verticalAlignment = Alignment.CenterVertically) {
                if (pickingThought) {
                    val all = allSelectablePicks()
                    val allChosen = all.isNotEmpty() && pickedMessages == all
                    Text(
                        if (pickedMessages.isEmpty()) t("勾选要存的消息") else t("已选 %lld 条", pickedMessages.size),
                        fontSize = 16.sp,
                        fontWeight = FontWeight.SemiBold,
                        color = YY.c.t1,
                        modifier = Modifier.weight(1f),
                    )
                    Text(
                        if (allChosen) t("取消全选") else t("全选"),
                        fontSize = 13.sp,
                        fontWeight = FontWeight.Medium,
                        color = YY.tint.accent,
                        modifier = Modifier.clickable {
                            pickedMessages = if (allChosen) emptySet() else all
                            if (allChosen) previewMerged = false
                        }.padding(horizontal = 8.dp, vertical = 10.dp),
                    )
                    Text(
                        t("取消"),
                        fontSize = 13.sp,
                        color = YY.c.t2,
                        modifier = Modifier.clickable { exitPicking() }.padding(horizontal = 8.dp, vertical = 10.dp),
                    )
                } else {
                    Row(Modifier.weight(1f), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                        Box(Modifier.size(26.dp).background(YY.c.inset, RoundedCornerShape(8.dp)), contentAlignment = Alignment.Center) {
                            Icon(Icons.sparkle, null, tint = YY.c.t2, modifier = Modifier.size(14.dp))
                        }
                        Text(t("书伴"), fontSize = 17.sp, fontWeight = FontWeight.SemiBold, color = YY.c.t1)
                    }
                    if (companion.turns.isNotEmpty()) {
                        Text(t("多选存"), fontSize = 13.sp, color = YY.c.t2, modifier = Modifier.clickable { enterPicking() }.padding(horizontal = 8.dp, vertical = 10.dp))
                        Text(t("清空对话"), fontSize = 13.sp, color = YY.c.t2, modifier = Modifier.clickable { clearChatWithUndo() }.padding(horizontal = 8.dp, vertical = 10.dp))
                    }
                    Box(Modifier.size(44.dp).clip(CircleShape).clickable(onClickLabel = t("书伴设置"), onClick = settings), contentAlignment = Alignment.Center) {
                        Icon(Icons.settings, t("书伴设置"), tint = YY.c.t2, modifier = Modifier.size(20.dp))
                    }
                }
            }
            val summary = companion.coverageSummary
            val scopeTitle = when (companion.scope) {
                BookCompanion.Scope.Read -> summary?.scopeLabel ?: t("仅限已读")
                BookCompanion.Scope.WholeOnce -> t("这次查全书 · 可能剧透")
                BookCompanion.Scope.Whole -> t("全书 · 本书总是查全书")
            }
            Column(Modifier.padding(horizontal = 16.dp, vertical = 6.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                Row(
                    Modifier.fillMaxWidth(),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                ) {
                    Box {
                        Row(
                            Modifier.height(32.dp)
                                .background(if (companion.scope.isWhole) YY.c.warn.copy(alpha = 0.12f) else YY.c.inset, CircleShape)
                                .border(0.5.dp, if (companion.scope.isWhole) YY.c.warn.copy(alpha = 0.35f) else YY.c.line, CircleShape)
                                .clip(CircleShape)
                                .clickable { scopeMenuOpen = true }
                                .padding(horizontal = 11.dp),
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(6.dp),
                        ) {
                            Icon(
                                if (companion.scope.isWhole) Icons.book else Icons.bookClosed,
                                null,
                                tint = if (companion.scope.isWhole) YY.c.warn else YY.c.t2,
                                modifier = Modifier.size(13.dp),
                            )
                            Text(
                                scopeTitle,
                                fontSize = 12.5.sp,
                                fontWeight = FontWeight.SemiBold,
                                color = YY.c.t1,
                                maxLines = 1,
                                overflow = TextOverflow.Ellipsis,
                            )
                            Icon(Icons.chevronDown, null, tint = YY.c.t3, modifier = Modifier.size(11.dp))
                        }
                        DropdownMenu(
                            expanded = scopeMenuOpen,
                            onDismissRequest = { scopeMenuOpen = false },
                            containerColor = YY.c.card,
                            shape = RoundedCornerShape(14.dp),
                        ) {
                            val scopeItems = listOf(
                                Triple(BookCompanion.Scope.Read, t("仅限已读") to t("防剧透"), Icons.bookClosed),
                                Triple(BookCompanion.Scope.WholeOnce, t("仅本次查全书") to t("可能剧透"), Icons.sparkles),
                                Triple(BookCompanion.Scope.Whole, t("本书总是查全书") to t("可能剧透"), Icons.book),
                            )
                            for ((itemScope, labels, icon) in scopeItems) {
                                val selected = companion.scope == itemScope
                                val activeTint = if (itemScope.isWhole) YY.c.warn else YY.c.t1
                                DropdownMenuItem(
                                    leadingIcon = {
                                        Icon(
                                            icon,
                                            contentDescription = null,
                                            tint = if (selected) activeTint else YY.c.t2,
                                            modifier = Modifier.size(16.dp),
                                        )
                                    },
                                    text = {
                                        Row(
                                            modifier = Modifier.widthIn(min = 172.dp),
                                            verticalAlignment = Alignment.CenterVertically,
                                            horizontalArrangement = Arrangement.spacedBy(10.dp),
                                        ) {
                                            Text(
                                                labels.first,
                                                style = YY.font(12f, if (selected) FontWeight.SemiBold else FontWeight.Normal),
                                                color = if (selected) activeTint else YY.c.t1,
                                            )
                                            Spacer(Modifier.weight(1f))
                                            Text(
                                                labels.second,
                                                style = YY.font(10f),
                                                color = YY.c.t3,
                                            )
                                        }
                                    },
                                    trailingIcon = if (selected) {
                                        { Icon(Icons.check, null, tint = activeTint, modifier = Modifier.size(15.dp)) }
                                    } else null,
                                    onClick = {
                                        scopeMenuOpen = false
                                        companion.selectScope(itemScope)
                                    },
                                )
                            }
                            HorizontalDivider(color = YY.c.line, thickness = 0.5.dp)
                            val notesOn = companion.includeNotes
                            DropdownMenuItem(
                                leadingIcon = {
                                    Icon(
                                        Icons.pencilLine,
                                        contentDescription = null,
                                        tint = if (notesOn) YY.tint.accent else YY.c.t2,
                                        modifier = Modifier.size(16.dp),
                                    )
                                },
                                text = {
                                    Row(
                                        modifier = Modifier.widthIn(min = 172.dp),
                                        verticalAlignment = Alignment.CenterVertically,
                                        horizontalArrangement = Arrangement.spacedBy(10.dp),
                                    ) {
                                        Text(
                                            t("查阅我的划线与想法"),
                                            style = YY.font(12f, if (notesOn) FontWeight.SemiBold else FontWeight.Normal),
                                            color = YY.c.t1,
                                        )
                                        Spacer(Modifier.weight(1f))
                                        Text(
                                            if (notesOn) t("已开启") else t("已关闭"),
                                            style = YY.font(10f),
                                            color = if (notesOn) YY.tint.accent else YY.c.t3,
                                        )
                                    }
                                },
                                trailingIcon = if (notesOn) {
                                    { Icon(Icons.check, null, tint = YY.tint.accent, modifier = Modifier.size(15.dp)) }
                                } else null,
                                onClick = {
                                    companion.setIncludeNotes(!notesOn)
                                },
                            )
                            if (companion.scope == BookCompanion.Scope.Read && summary != null && summary.coveredSections > 0u) {
                                HorizontalDivider(color = YY.c.line, thickness = 0.5.dp)
                                DropdownMenuItem(
                                    leadingIcon = {
                                        Icon(Icons.clockwise, contentDescription = null, tint = YY.c.danger, modifier = Modifier.size(16.dp))
                                    },
                                    text = {
                                        Text(t("清除已读范围"), style = YY.font(12f), color = YY.c.danger)
                                    },
                                    onClick = {
                                        scopeMenuOpen = false
                                        companion.clearReadCoverage()
                                    },
                                )
                            }
                        }
                    }

                    if (companion.strictTextOnly) {
                        Box(
                            Modifier.height(26.dp)
                                .background(YY.c.inset, CircleShape)
                                .border(0.5.dp, YY.c.line, CircleShape)
                                .padding(horizontal = 8.dp),
                            contentAlignment = Alignment.Center,
                        ) {
                            Text(t("只据原文"), fontSize = 11.sp, fontWeight = FontWeight.Medium, color = YY.c.t2)
                        }
                    }

                    Spacer(Modifier.weight(1f))

                    if (summary != null && summary.sections.isNotEmpty() && !companion.scope.isWhole) {
                        Text(
                            if (scopeDetailOpen) t("收起") else t("范围详情"),
                            fontSize = 12.sp,
                            color = YY.c.t3,
                            modifier = Modifier.clickable { scopeDetailOpen = !scopeDetailOpen }.padding(horizontal = 4.dp, vertical = 4.dp),
                        )
                    }

                    if (model.companionReturnSpot != null) {
                        Row(
                            Modifier.clip(CircleShape)
                                .clickable { model.returnFromCompanionSource() }
                                .padding(horizontal = 6.dp, vertical = 4.dp),
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(3.dp),
                        ) {
                            Icon(Icons.undo, null, tint = YY.tint.accent, modifier = Modifier.size(12.dp))
                            Text(t("返回提问处"), fontSize = 12.sp, fontWeight = FontWeight.Medium, color = YY.tint.accent)
                        }
                    }
                }

                if (scopeDetailOpen && summary != null && summary.sections.isNotEmpty()) {
                    Column(
                        Modifier.fillMaxWidth()
                            .background(YY.c.inset, RoundedCornerShape(10.dp))
                            .padding(10.dp),
                        verticalArrangement = Arrangement.spacedBy(4.dp),
                    ) {
                        Text(
                            t("本机已确认可读区间（共 %lld/%lld 节）：", summary.coveredSections.toLong(), maxOf(1, summary.totalSections.toInt())),
                            fontSize = 11.5.sp,
                            fontWeight = FontWeight.Medium,
                            color = YY.c.t2,
                        )
                        Text(
                            summary.sections.take(6).joinToString(t("、")) { if (it.full) it.label else t("%@（部分）", it.label) },
                            fontSize = 11.5.sp,
                            color = YY.c.t3,
                        )
                    }
                }

                if (summary != null && summary.hasConflict && !companion.scope.isWhole) {
                    Row(
                        Modifier.fillMaxWidth()
                            .background(YY.c.warn.copy(alpha = 0.14f), RoundedCornerShape(10.dp))
                            .padding(horizontal = 10.dp, vertical = 8.dp),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(8.dp),
                    ) {
                        Text(
                            t("设备间的阅读范围不同（当前仅开放交集）"),
                            fontSize = 12.sp,
                            color = YY.c.t2,
                            maxLines = 2,
                            modifier = Modifier.weight(1f),
                        )
                        Text(
                            t("合并范围"),
                            fontSize = 12.sp,
                            fontWeight = FontWeight.SemiBold,
                            color = YY.tint.accent,
                            modifier = Modifier.clickable { companion.mergeCoverageBranches("union") }.padding(vertical = 2.dp),
                        )
                    }
                }

                if (summary != null && summary.needsLegacyConfirm && !companion.scope.isWhole) {
                    Row(
                        Modifier.fillMaxWidth()
                            .background(YY.c.inset, RoundedCornerShape(10.dp))
                            .padding(horizontal = 10.dp, vertical = 8.dp),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(8.dp),
                    ) {
                        Icon(Icons.clockwise, null, tint = YY.c.t2, modifier = Modifier.size(14.dp))
                        Text(
                            t("检测到旧版阅读断点，尚未计入已读范围"),
                            fontSize = 12.sp,
                            color = YY.c.t2,
                            maxLines = 2,
                            modifier = Modifier.weight(1f),
                        )
                        Text(
                            t("把开头到这里计入已读"),
                            fontSize = 12.sp,
                            fontWeight = FontWeight.SemiBold,
                            color = YY.tint.accent,
                            modifier = Modifier.clickable { companion.confirmLegacyReadUpTo() }.padding(vertical = 2.dp),
                        )
                    }
                }

                val preview = companion.previewingSource
                if (preview != null) {
                    val isExternalBook = preview.bookId != null && preview.bookId != model.bookID
                    Column(
                        Modifier.fillMaxWidth()
                            .background(YY.c.card, RoundedCornerShape(12.dp))
                            .border(0.5.dp, YY.c.line, RoundedCornerShape(12.dp))
                            .padding(10.dp),
                        verticalArrangement = Arrangement.spacedBy(6.dp),
                    ) {
                        Row(
                            Modifier.fillMaxWidth(),
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(8.dp),
                        ) {
                            Icon(Icons.quote, null, tint = YY.c.t2, modifier = Modifier.size(13.dp))
                            Text(
                                preview.sectionLabel ?: preview.page?.let { t("第 %lld 页", it) } ?: t("原文出处"),
                                fontSize = 12.sp,
                                fontWeight = FontWeight.SemiBold,
                                color = YY.c.t1,
                                maxLines = 1,
                                overflow = TextOverflow.Ellipsis,
                                modifier = Modifier.weight(1f),
                            )
                            if (!isExternalBook) {
                                Text(
                                    t("回听这一句"),
                                    fontSize = 12.sp,
                                    fontWeight = FontWeight.Medium,
                                    color = YY.c.t2,
                                    modifier = Modifier.clickable { companion.replaySourceAudio(preview) }.padding(horizontal = 4.dp),
                                )
                                val bp = app.yuyue.design.currentButtonPalette()
                                val jumpShape = RoundedCornerShape(9.dp)
                                Box(
                                    Modifier.height(26.dp)
                                        .clip(jumpShape)
                                        .background(bp.dryFill, jumpShape)
                                        .border(bp.mainBorderDp.dp, bp.stroke, jumpShape)
                                        .clickable { companion.jumpToSource(preview) }
                                        .padding(horizontal = 10.dp),
                                    contentAlignment = Alignment.Center,
                                ) {
                                    Text(t("到原文"), fontSize = 12.sp, fontWeight = FontWeight.SemiBold, color = bp.ink)
                                }
                            }
                            Box(
                                Modifier.size(24.dp).clip(CircleShape).clickable { companion.previewingSource = null },
                                contentAlignment = Alignment.Center,
                            ) {
                                Icon(Icons.close, t("关闭"), tint = YY.c.t3, modifier = Modifier.size(13.dp))
                            }
                        }
                        val quoteText = preview.quoteText
                        if (!quoteText.isNullOrEmpty()) {
                            Text(
                                quoteText,
                                fontFamily = YY.serif,
                                fontSize = 13.sp,
                                lineHeight = 19.sp,
                                color = YY.c.t1,
                                maxLines = 5,
                                overflow = TextOverflow.Ellipsis,
                            )
                        }
                        val noteText = preview.noteText
                        if (!noteText.isNullOrEmpty()) {
                            Row(
                                Modifier.fillMaxWidth()
                                    .background(YY.c.inset, RoundedCornerShape(8.dp))
                                    .padding(horizontal = 9.dp, vertical = 7.dp),
                                verticalAlignment = Alignment.Top,
                                horizontalArrangement = Arrangement.spacedBy(6.dp),
                            ) {
                                Icon(Icons.pencilLine, null, tint = YY.tint.accent, modifier = Modifier.padding(top = 2.dp).size(12.dp))
                                Text(
                                    t("你的想法：%@", noteText),
                                    fontSize = 12.sp,
                                    lineHeight = 17.sp,
                                    color = YY.c.t2,
                                    maxLines = 4,
                                    overflow = TextOverflow.Ellipsis,
                                )
                            }
                        }
                    }
                }
            }
            val list = rememberLazyListState()
            val reduce = YYMotion.isReduceMotion()
            val lastStreamingLen = companion.turns.lastOrNull()?.streaming?.length ?: 0
            LaunchedEffect(companion.turns.size, companion.busy) {
                if (companion.turns.isNotEmpty()) list.animateScrollToItem(companion.turns.size)
            }
            LaunchedEffect(lastStreamingLen) {
                if (lastStreamingLen > 0 && companion.turns.isNotEmpty()) list.scrollToItem(companion.turns.size)
            }
            LazyColumn(Modifier.weight(1f).fillMaxWidth(), state = list, contentPadding = androidx.compose.foundation.layout.PaddingValues(16.dp), verticalArrangement = Arrangement.spacedBy(16.dp)) {
                if (companion.turns.isEmpty()) {
                    item(key = "welcome") {
                        Box(Modifier.animateItem(fadeInSpec = YYMotion.standard(), placementSpec = YYMotion.place(), fadeOutSpec = YYMotion.exit())) {
                            Welcome(
                                settings = settings,
                                onQuickCommand = { cmdId ->
                                    CompanionCommand.all.firstOrNull { it.id == cmdId }?.let { executeCommand(it, "") }
                                },
                                onCompare = { insertAtTrigger() },
                            )
                        }
                    }
                }
                items(companion.turns, key = { it.id }) { turn ->
                    Column(Modifier.animateItem(fadeInSpec = YYMotion.standard(), placementSpec = YYMotion.place(), fadeOutSpec = YYMotion.exit()), verticalArrangement = Arrangement.spacedBy(10.dp)) {
                        val qPick = BookCompanion.MessagePick(turn.id, BookCompanion.MessagePick.Role.Question)
                        SelectableMessage(enabled = pickingThought, selected = qPick in pickedMessages, onToggle = { togglePick(qPick) }) {
                            Column(Modifier.fillMaxWidth(), horizontalAlignment = Alignment.End, verticalArrangement = Arrangement.spacedBy(5.dp)) {
                                Row(Modifier.fillMaxWidth()) {
                                    Spacer(Modifier.weight(1f).width(48.dp))
                                    Bubble(
                                        turn = turn,
                                        expanded = turn.id in expandedPrompts,
                                        onToggleExpand = {
                                            expandedPrompts = if (turn.id in expandedPrompts) expandedPrompts - turn.id else expandedPrompts + turn.id
                                        },
                                    )
                                }
                                val showBookRefs = turn.referencedBooks.size > 1 ||
                                    (turn.referencedBooks.size == 1 && turn.referencedBooks[0].id != model.bookID)
                                if (showBookRefs) {
                                    Row(
                                        Modifier.horizontalScroll(rememberScrollState()),
                                        horizontalArrangement = Arrangement.spacedBy(5.dp),
                                        verticalAlignment = Alignment.CenterVertically,
                                    ) {
                                        for (ref in turn.referencedBooks) {
                                            val summary = booksById[ref.id]
                                            Row(
                                                Modifier.height(22.dp)
                                                    .background(YY.c.card, RoundedCornerShape(6.dp))
                                                    .border(0.5.dp, YY.c.line, RoundedCornerShape(6.dp))
                                                    .padding(start = 4.dp, end = 7.dp),
                                                verticalAlignment = Alignment.CenterVertically,
                                                horizontalArrangement = Arrangement.spacedBy(4.dp),
                                            ) {
                                                if (summary != null) {
                                                    BookCover(summary, Modifier.width(12.dp))
                                                } else {
                                                    Icon(Icons.bookClosed, null, tint = YY.c.t3, modifier = Modifier.size(10.dp))
                                                }
                                                Text(
                                                    ref.title,
                                                    fontSize = 11.sp,
                                                    color = YY.c.t2,
                                                    maxLines = 1,
                                                    overflow = TextOverflow.Ellipsis,
                                                    modifier = Modifier.widthIn(max = 120.dp),
                                                )
                                            }
                                        }
                                    }
                                }
                            }
                        }
                        val aPick = BookCompanion.MessagePick(turn.id, BookCompanion.MessagePick.Role.Answer)
                        SelectableMessage(enabled = pickingThought && turn.answer != null, selected = aPick in pickedMessages, onToggle = { togglePick(aPick) }) {
                            androidx.compose.animation.AnimatedContent(
                                targetState = when {
                                    turn.answer != null -> 2
                                    turn.incomplete -> 4
                                    turn.failed != null -> 3
                                    !turn.streaming.isNullOrEmpty() -> 1
                                    else -> 0
                                },
                                transitionSpec = { YYMotion.swap(reduce) },
                                label = "reply",
                            ) { _ ->
                                Reply(
                                    model = model,
                                    turn = turn,
                                    pickingThought = pickingThought,
                                    contextExpanded = turn.id in expandedContexts,
                                    wholeExpanded = turn.id in expandedWholeTurns,
                                    onExpandWhole = { expandedWholeTurns = expandedWholeTurns + turn.id },
                                    onToggleContext = {
                                        expandedContexts = if (turn.id in expandedContexts) expandedContexts - turn.id else expandedContexts + turn.id
                                    },
                                    onStartPicking = { enterPicking(aPick) },
                                    onPickModel = { modelPickerOpen = true },
                                )
                            }
                        }
                    }
                }
            }
            if (pickingThought) {
                val previewText = if (previewMerged && pickedMessages.isNotEmpty()) {
                    BookCompanion.composedThought(companion.turns, pickedMessages)
                } else ""
                Column(
                    Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 10.dp)
                        .background(YY.c.card, RoundedCornerShape(16.dp))
                        .border(0.5.dp, YY.c.line, RoundedCornerShape(16.dp))
                        .padding(12.dp),
                    verticalArrangement = Arrangement.spacedBy(8.dp),
                ) {
                    Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                        Text(
                            t("可同时勾选你的提问与多条回答，合并存为 1 条想法"),
                            fontSize = 12.sp,
                            color = YY.c.t3,
                            maxLines = 1,
                            overflow = TextOverflow.Ellipsis,
                            modifier = Modifier.weight(1f),
                        )
                        if (pickedMessages.isNotEmpty()) {
                            Text(
                                if (previewMerged) t("收起预览") else t("预览合并"),
                                fontSize = 12.sp,
                                fontWeight = FontWeight.SemiBold,
                                color = YY.tint.accent,
                                modifier = Modifier.clickable { previewMerged = !previewMerged }.padding(horizontal = 2.dp, vertical = 2.dp),
                            )
                        }
                    }
                    if (previewText.isNotEmpty()) {
                        Box(
                            Modifier.fillMaxWidth().heightIn(max = 124.dp)
                                .background(YY.c.inset, RoundedCornerShape(12.dp))
                                .verticalScroll(rememberScrollState())
                                .padding(horizontal = 12.dp, vertical = 9.dp),
                        ) {
                            Text(previewText, fontSize = 13.sp, lineHeight = 20.sp, color = YY.c.t2)
                        }
                    }
                    Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                        YYButton(t("取消"), ButtonKind.Raised, ButtonSize.Small, onClick = { exitPicking() })
                        Spacer(Modifier.weight(1f))
                        YYButton(
                            if (pickedMessages.size > 1) t("合并存为想法 (%lld)", pickedMessages.size) else t("存为想法 (%lld)", pickedMessages.size),
                            ButtonKind.Main,
                            ButtonSize.Small,
                            enabled = pickedMessages.isNotEmpty(),
                        ) {
                            if (companion.saveThought(pickedMessages)) exitPicking()
                        }
                    }
                }
            } else Column(Modifier.padding(horizontal = 14.dp, vertical = 10.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                val toastMsg = undoToastMessage
                if (toastMsg != null) {
                    Row(
                        Modifier.align(Alignment.CenterHorizontally)
                            .height(34.dp)
                            .background(YY.c.t1, CircleShape)
                            .padding(start = 13.dp, end = if (undoSnapshot != null) 6.dp else 13.dp),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(10.dp),
                    ) {
                        Text(toastMsg, fontSize = 12.sp, color = YY.c.card)
                        if (undoSnapshot != null) {
                            Box(
                                Modifier.height(24.dp)
                                    .clip(CircleShape)
                                    .background(YY.c.card.copy(alpha = 0.18f), CircleShape)
                                    .clickable { undoClearChat() }
                                    .padding(horizontal = 10.dp),
                                contentAlignment = Alignment.Center,
                            ) {
                                Text(t("撤销"), fontSize = 11.5.sp, fontWeight = FontWeight.SemiBold, color = YY.c.card)
                            }
                        }
                    }
                }
                if (mentionMenuOpen) {
                    MentionBookCard(
                        books = mentionMatches,
                        currentBookId = model.bookID,
                        attachedIds = contextBookIds.toSet(),
                        query = mentionQuery,
                        onDismiss = {
                            if (mentionMatch != null && mentionMatch.query.isEmpty()) {
                                val (nextText, nextCaret) = CompanionMention.removing(mentionMatch, draft.text)
                                draft = TextFieldValue(nextText, TextRange(nextCaret))
                            }
                            dismissMentionMenu()
                        },
                        onSelect = { pickMentionBook(it) },
                    )
                } else if (slashMatches.isNotEmpty()) {
                    SlashCommandCard(
                        commands = slashMatches,
                        currentScope = companion.scope,
                        busy = companion.busy,
                        onDismiss = {
                            if (draft.text == "/" || draft.text == "／") draft = TextFieldValue("")
                            dismissSlashMenu()
                        },
                        onSelect = { executeCommand(it, "") },
                    )
                } else {
                    val quote = model.companionQuote
                    var lastQuote by remember { mutableStateOf(quote) }
                    if (quote != null) lastQuote = quote
                    androidx.compose.animation.AnimatedVisibility(
                        quote != null,
                        enter = androidx.compose.animation.fadeIn(YYMotion.standard()) + androidx.compose.animation.expandVertically(YYMotion.layout()),
                        exit = androidx.compose.animation.fadeOut(YYMotion.exit()) + androidx.compose.animation.shrinkVertically(YYMotion.layout()),
                    ) {
                        lastQuote?.let { q ->
                            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                                Box(Modifier.width(1.5.dp).height(36.dp).background(YY.tint.accent))
                                Text(q, fontFamily = YY.serif, fontSize = 13.sp, color = YY.c.t2, maxLines = 2, modifier = Modifier.weight(1f))
                                Box(Modifier.size(36.dp).clip(CircleShape).clickable(onClickLabel = t("不带这句")) { model.clearCompanionQuote() }, contentAlignment = Alignment.CenterEnd) {
                                    Icon(Icons.close, t("不带这句"), tint = YY.c.t3, modifier = Modifier.size(20.dp))
                                }
                            }
                        }
                    }
                }
                Column(
                    Modifier.fillMaxWidth()
                        .background(YY.c.card, RoundedCornerShape(18.dp))
                        .border(0.5.dp, YY.c.line, RoundedCornerShape(18.dp))
                        .padding(start = 12.dp, end = 10.dp, top = 10.dp, bottom = 8.dp),
                    verticalArrangement = Arrangement.spacedBy(8.dp),
                ) {
                    androidx.compose.animation.AnimatedVisibility(
                        hasMultiBookContext,
                        enter = androidx.compose.animation.fadeIn(YYMotion.quick()) + androidx.compose.animation.expandVertically(YYMotion.layout()),
                        exit = androidx.compose.animation.fadeOut(YYMotion.exit()) + androidx.compose.animation.shrinkVertically(YYMotion.layout()),
                    ) {
                        Row(
                            Modifier.fillMaxWidth().horizontalScroll(rememberScrollState()),
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(6.dp),
                        ) {
                            if (resolvedContextBooks.size > 1) {
                                Box(
                                    Modifier.height(26.dp)
                                        .background(YY.tint.accentSoft, RoundedCornerShape(7.dp))
                                        .padding(horizontal = 8.dp),
                                    contentAlignment = Alignment.Center,
                                ) {
                                    Text(
                                        t("%lld 本对照", resolvedContextBooks.size),
                                        fontSize = 11.sp,
                                        fontWeight = FontWeight.SemiBold,
                                        color = YY.tint.accent,
                                    )
                                }
                            }
                            for (book in resolvedContextBooks) {
                                Row(
                                    Modifier.height(30.dp)
                                        .background(YY.c.inset, RoundedCornerShape(8.dp))
                                        .border(0.5.dp, YY.c.line, RoundedCornerShape(8.dp))
                                        .padding(start = 5.dp, end = 4.dp),
                                    verticalAlignment = Alignment.CenterVertically,
                                    horizontalArrangement = Arrangement.spacedBy(5.dp),
                                ) {
                                    BookCover(book, Modifier.width(15.dp))
                                    Text(
                                        book.title,
                                        fontSize = 12.sp,
                                        fontWeight = FontWeight.Medium,
                                        color = YY.c.t1,
                                        maxLines = 1,
                                        overflow = TextOverflow.Ellipsis,
                                        modifier = Modifier.widthIn(max = 128.dp),
                                    )
                                    Box(
                                        Modifier.size(20.dp)
                                            .clip(CircleShape)
                                            .clickable(onClickLabel = t("移出书籍")) {
                                                val remaining = contextBookIds.filterNot { it == book.id }
                                                contextBookIds = remaining.ifEmpty { listOf(model.bookID) }
                                            },
                                        contentAlignment = Alignment.Center,
                                    ) {
                                        Icon(Icons.close, t("移出书籍"), tint = YY.c.t3, modifier = Modifier.size(11.dp))
                                    }
                                }
                            }
                        }
                    }

                    BasicTextField(
                        draft,
                        onValueChange = { next ->
                            if (slashDismissedFor != next.text) slashDismissedFor = null
                            if (mentionDismissedFor != next.text) mentionDismissedFor = null
                            if (CompanionMention.activeQuery(next.text, next.selection.end) != null) {
                                mentionManualOpen = false
                                slashManualOpen = false
                            } else if (CompanionCommand.slashQuery(next.text) != null || next.text.isNotEmpty()) {
                                slashManualOpen = false
                                mentionManualOpen = false
                            }
                            draft = next
                        },
                        maxLines = 5,
                        textStyle = TextStyle(fontSize = 15.5.sp, color = YY.c.t1),
                        cursorBrush = SolidColor(YY.tint.accent),
                        modifier = Modifier.fillMaxWidth().padding(horizontal = 2.dp).focusRequester(focusRequester),
                        decorationBox = { inner ->
                            if (draft.text.isEmpty()) {
                                val placeholder = when {
                                    resolvedContextBooks.size > 1 -> t("问问这几本书的异同…")
                                    companion.turns.isEmpty() -> t("问问这本书… / 指令 · @ 加书对照")
                                    else -> t("继续问… / 指令 · @ 加书")
                                }
                                Text(
                                    placeholder,
                                    fontSize = 15.5.sp,
                                    color = YY.c.t3,
                                    maxLines = 1,
                                    overflow = TextOverflow.Ellipsis,
                                )
                            }
                            inner()
                        },
                    )
                    Row(
                        Modifier.fillMaxWidth(),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(8.dp),
                    ) {
                        Row(
                            Modifier.weight(1f),
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(4.dp),
                        ) {
                            Box(
                                Modifier.size(32.dp).clip(CircleShape)
                                    .background(if (mentionMenuOpen) YY.tint.accentSoft else Color.Transparent, CircleShape)
                                    .clickable(onClickLabel = t("提及书籍")) { toggleMentionMenu() },
                                contentAlignment = Alignment.Center,
                            ) {
                                Text(
                                    "@",
                                    fontFamily = FontFamily.SansSerif,
                                    fontSize = 15.sp,
                                    fontWeight = FontWeight.SemiBold,
                                    color = if (mentionMenuOpen) YY.tint.accent else YY.c.t2,
                                )
                            }

                            val slashActive = slashMatches.isNotEmpty()
                            Box(
                                Modifier.size(32.dp).clip(CircleShape)
                                    .background(if (slashActive) YY.tint.accentSoft else Color.Transparent, CircleShape)
                                    .clickable(onClickLabel = t("快捷指令")) {
                                        mentionManualOpen = false
                                        if (slashActive) {
                                            if (draft.text == "/" || draft.text == "／") draft = TextFieldValue("")
                                            dismissSlashMenu()
                                        } else {
                                            slashDismissedFor = null
                                            if (draft.text.isEmpty()) {
                                                draft = TextFieldValue("/", TextRange(1))
                                            } else {
                                                slashManualOpen = true
                                            }
                                            runCatching { focusRequester.requestFocus() }
                                        }
                                    },
                                contentAlignment = Alignment.Center,
                            ) {
                                Text(
                                    "/",
                                    fontFamily = FontFamily.Monospace,
                                    fontSize = 14.sp,
                                    fontWeight = FontWeight.SemiBold,
                                    color = if (slashActive) YY.tint.accent else YY.c.t2,
                                )
                            }

                            val modelLabel = when {
                                currentConfig == null -> t("选择模型…")
                                currentConfig.model.isEmpty() -> currentConfig.provider.title
                                else -> CompanionModelCatalog.prettyName(currentConfig.model)
                            }
                            Row(
                                Modifier.height(32.dp)
                                    .weight(1f, fill = false)
                                    .background(YY.c.bg, CircleShape)
                                    .border(0.5.dp, YY.c.line, CircleShape)
                                    .clip(CircleShape)
                                    .pressable(scale = 0.97f) {
                                        dismissAllPickers()
                                        keyboard?.hide()
                                        modelPickerOpen = true
                                    }
                                    .padding(start = 7.dp, end = 9.dp),
                                verticalAlignment = Alignment.CenterVertically,
                                horizontalArrangement = Arrangement.spacedBy(5.dp),
                            ) {
                                if (currentConfig != null) {
                                    ProviderLogo(currentConfig.provider, 16.dp)
                                } else {
                                    Icon(Icons.sparkle, null, tint = YY.c.t3, modifier = Modifier.size(14.dp))
                                }
                                Text(
                                    modelLabel,
                                    fontSize = 12.sp,
                                    fontWeight = FontWeight.SemiBold,
                                    color = if (currentConfig?.isReady == true) YY.c.t1 else YY.c.t2,
                                    maxLines = 1,
                                    overflow = TextOverflow.Ellipsis,
                                    modifier = Modifier.weight(1f, fill = false),
                                )
                                Icon(Icons.chevronUpDown, null, tint = YY.c.t3, modifier = Modifier.size(11.dp))
                            }
                        }

                        OfflineVoiceMicButton(
                            dataDir = model.library.dataDir,
                            language = model.detail?.summary?.language?.takeIf { it.isNotBlank() } ?: "auto",
                            compact = true,
                        ) { spoken ->
                            val cur = draft.text
                            val next = if (cur.isBlank()) spoken else if (cur.endsWith(" ") || cur.endsWith("\n")) cur + spoken else "$cur $spoken"
                            draft = TextFieldValue(next, TextRange(next.length))
                        }

                        if (companion.busy) {
                            Box(
                                Modifier.size(32.dp)
                                    .clip(CircleShape)
                                    .background(YY.c.danger, CircleShape)
                                    .clickable(onClickLabel = t("停止生成")) { companion.stop() },
                                contentAlignment = Alignment.Center,
                            ) {
                                Box(Modifier.size(10.dp).background(Color.White, RoundedCornerShape(2.dp)))
                            }
                        } else {
                            val sendAlpha by androidx.compose.animation.core.animateFloatAsState(
                                if (canSubmit) 1f else 0.28f,
                                YYMotion.quick(),
                                label = "sendAlpha",
                            )
                            Box(
                                Modifier.size(32.dp)
                                    .alpha(sendAlpha)
                                    .clip(CircleShape)
                                    .background(YY.c.t1, CircleShape)
                                    .clickable(enabled = canSubmit, onClickLabel = t("发送")) { submitDraft() },
                                contentAlignment = Alignment.Center,
                            ) {
                                Icon(Icons.send, t("发送"), tint = YY.c.card, modifier = Modifier.size(15.dp))
                            }
                        }
                    }
                }
                if (companion.needsCloudDisclosure) {
                    Text(
                        t("首次使用云端模型提示：发送提问时仅会把本次授权范围内检索到的原文片段与获准查阅的划线和想法发往你所选服务商。"),
                        fontSize = 11.5.sp,
                        lineHeight = 16.sp,
                        color = YY.c.t3,
                        modifier = Modifier.padding(horizontal = 4.dp),
                    )
                }
            }
        }
    }

    if (modelPickerOpen) {
        CompanionModelPickerSheet(
            openSettings = {
                modelPickerOpen = false
                settings()
            },
            onPicked = {
                modelTick++
                modelPickerOpen = false
            },
            dismiss = { modelPickerOpen = false },
        )
    }
}

@Composable
private fun MentionBookCard(
    books: List<BookSummary>,
    currentBookId: String,
    attachedIds: Set<String>,
    query: String,
    onDismiss: () -> Unit,
    onSelect: (BookSummary) -> Unit,
) {
    val currentBooks = remember(books, currentBookId) { books.filter { it.id == currentBookId } }
    val shelfBooks = remember(books, currentBookId) { books.filter { it.id != currentBookId } }
    Column(
        Modifier.fillMaxWidth()
            .background(YY.c.card, RoundedCornerShape(14.dp))
            .border(0.5.dp, YY.c.line, RoundedCornerShape(14.dp)),
    ) {
        Row(
            Modifier.fillMaxWidth().padding(start = 12.dp, end = 6.dp, top = 6.dp, bottom = 4.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            Text(t("添加对照书籍"), fontSize = 11.5.sp, fontWeight = FontWeight.SemiBold, color = YY.c.t3, modifier = Modifier.weight(1f))
            Box(Modifier.size(28.dp).clip(CircleShape).clickable(onClickLabel = t("关闭"), onClick = onDismiss), contentAlignment = Alignment.Center) {
                Icon(Icons.close, t("关闭"), tint = YY.c.t3, modifier = Modifier.size(14.dp))
            }
        }
        Box(Modifier.fillMaxWidth().height(0.5.dp).background(YY.c.line))
        if (books.isEmpty()) {
            Text(
                if (query.trim().isEmpty()) t("书架上暂时没有可对照的书籍") else t("书架上没有找到「%@」", query.trim()),
                fontSize = 12.5.sp,
                color = YY.c.t3,
                textAlign = TextAlign.Center,
                modifier = Modifier.fillMaxWidth().padding(vertical = 18.dp, horizontal = 12.dp),
            )
        } else {
            Column(
                Modifier.fillMaxWidth().heightIn(max = 240.dp)
                    .verticalScroll(rememberScrollState())
                    .padding(6.dp),
                verticalArrangement = Arrangement.spacedBy(2.dp),
            ) {
                if (currentBooks.isNotEmpty()) {
                    MentionSectionHeader(title = t("本书"), hint = t("选中后加入对照"))
                    for (book in currentBooks) {
                        MentionBookRow(book = book, attached = book.id in attachedIds, query = query, onSelect = { onSelect(book) })
                    }
                }
                if (shelfBooks.isNotEmpty()) {
                    MentionSectionHeader(title = t("书架"), hint = if (currentBooks.isEmpty()) t("选中后加入对照") else null)
                    for (book in shelfBooks) {
                        MentionBookRow(book = book, attached = book.id in attachedIds, query = query, onSelect = { onSelect(book) })
                    }
                }
            }
        }
    }
}

@Composable
private fun MentionSectionHeader(title: String, hint: String?) {
    Row(
        Modifier.fillMaxWidth().padding(horizontal = 8.dp, vertical = 4.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Text(title, fontSize = 11.sp, fontWeight = FontWeight.SemiBold, color = YY.c.t3, modifier = Modifier.weight(1f))
        if (hint != null) {
            Text(hint, fontSize = 10.5.sp, color = YY.c.t3)
        }
    }
}

@Composable
private fun MentionBookRow(
    book: BookSummary,
    attached: Boolean,
    query: String,
    onSelect: () -> Unit,
) {
    val pct = (book.progress * 100.0).roundToInt().coerceIn(0, 100)
    val status = if (book.status == ReadingStatus.FINISHED || pct >= 100) t("已读完") else t("已读 %lld%%", pct)
    val author = book.authors.firstOrNull().orEmpty()
    val sub = listOf(author, status).filter { it.isNotEmpty() }.joinToString(" · ")
    val accent = YY.tint.accent

    Row(
        Modifier.fillMaxWidth()
            .heightIn(min = 48.dp)
            .clip(RoundedCornerShape(10.dp))
            .clickable(onClick = onSelect)
            .padding(horizontal = 8.dp, vertical = 6.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(10.dp),
    ) {
        BookCover(book, Modifier.width(26.dp))
        Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
            Text(
                highlightedQueryText(book.title, query, accent),
                fontSize = 13.sp,
                fontWeight = FontWeight.SemiBold,
                color = YY.c.t1,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis,
            )
            Text(
                highlightedQueryText(sub, query, accent),
                fontSize = 11.5.sp,
                color = YY.c.t3,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis,
                style = YY.tnum,
            )
        }
        if (attached) {
            Box(
                Modifier.height(22.dp)
                    .background(YY.tint.accentSoft, RoundedCornerShape(6.dp))
                    .padding(horizontal = 7.dp),
                contentAlignment = Alignment.Center,
            ) {
                Icon(Icons.check, t("已加入"), tint = YY.tint.accent, modifier = Modifier.size(12.dp))
            }
        } else {
            Box(
                Modifier.width(42.dp).height(3.dp)
                    .clip(CircleShape)
                    .background(YY.c.line),
            ) {
                Box(
                    Modifier.fillMaxHeight()
                        .fillMaxWidth(pct / 100f)
                        .background(YY.tint.accent.copy(alpha = 0.55f), CircleShape),
                )
            }
        }
    }
}

private fun highlightedQueryText(text: String, query: String, accent: Color): AnnotatedString {
    val q = query.trim()
    if (q.isEmpty()) return AnnotatedString(text)
    val start = text.indexOf(q, ignoreCase = true)
    if (start < 0) return AnnotatedString(text)
    return buildAnnotatedString {
        append(text.substring(0, start))
        withStyle(SpanStyle(color = accent)) { append(text.substring(start, start + q.length)) }
        append(text.substring(start + q.length))
    }
}

@Composable
private fun SlashCommandCard(
    commands: List<CompanionCommand>,
    currentScope: BookCompanion.Scope,
    busy: Boolean,
    onDismiss: () -> Unit,
    onSelect: (CompanionCommand) -> Unit,
) {
    Column(
        Modifier.fillMaxWidth()
            .background(YY.c.card, RoundedCornerShape(14.dp))
            .border(0.5.dp, YY.c.line, RoundedCornerShape(14.dp)),
    ) {
        Row(
            Modifier.fillMaxWidth().padding(start = 12.dp, end = 6.dp, top = 6.dp, bottom = 4.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            Text(t("指令"), fontSize = 11.5.sp, fontWeight = FontWeight.SemiBold, color = YY.c.t3, modifier = Modifier.weight(1f))
            Box(Modifier.size(28.dp).clip(CircleShape).clickable(onClickLabel = t("关闭"), onClick = onDismiss), contentAlignment = Alignment.Center) {
                Icon(Icons.close, t("关闭"), tint = YY.c.t3, modifier = Modifier.size(14.dp))
            }
        }
        Box(Modifier.fillMaxWidth().height(0.5.dp).background(YY.c.line))
        Column(
            Modifier.fillMaxWidth().heightIn(max = 220.dp)
                .verticalScroll(rememberScrollState())
                .padding(6.dp),
            verticalArrangement = Arrangement.spacedBy(2.dp),
        ) {
            for (cmd in commands) {
                val disabled = busy && cmd.category == CompanionCommand.Category.Ask
                val isCurrentScope = (cmd.action as? CompanionCommand.Action.Scope)?.scope == currentScope
                Row(
                    Modifier.fillMaxWidth().heightIn(min = 44.dp).clip(RoundedCornerShape(10.dp))
                        .clickable(enabled = !disabled) { onSelect(cmd) }
                        .alpha(if (disabled) 0.42f else 1f)
                        .padding(horizontal = 10.dp, vertical = 7.dp),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(10.dp),
                ) {
                    Box(Modifier.size(28.dp).background(YY.c.inset, RoundedCornerShape(8.dp)), contentAlignment = Alignment.Center) {
                        Icon(cmd.icon, null, tint = YY.c.t2, modifier = Modifier.size(15.dp))
                    }
                    Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(1.dp)) {
                        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                            Text(cmd.slashName, fontFamily = FontFamily.Monospace, fontSize = 13.5.sp, fontWeight = FontWeight.SemiBold, color = YY.c.t1)
                            Text(cmd.title, fontSize = 13.5.sp, fontWeight = FontWeight.Medium, color = YY.c.t1, maxLines = 1, overflow = TextOverflow.Ellipsis)
                        }
                        Text(cmd.subtitle, fontSize = 12.sp, color = YY.c.t3, maxLines = 1, overflow = TextOverflow.Ellipsis)
                    }
                    if (isCurrentScope) {
                        Box(Modifier.background(YY.tint.accentSoft, CircleShape).padding(horizontal = 6.dp, vertical = 2.dp)) {
                            Text(t("当前"), fontSize = 11.sp, fontWeight = FontWeight.Medium, color = YY.tint.accent)
                        }
                    }
                }
            }
        }
    }
}

private enum class ModelPickerNav { Starred, Recent, Provider }

private data class ModelEntry(val provider: CompanionProvider, val model: String)

private object CompanionModelCatalog {
    private val starredKey = "companion.models.starred"
    private val recentKey = "companion.models.recent"
    private fun cacheKey(providerId: String) = "companion.models.cache.$providerId"

    fun prettyName(id: String): String {
        val trimmed = id.trim()
        if (trimmed.isEmpty()) return id
        val core = trimmed.substringAfterLast('/')
        return core.replace(Regex("-20\\d{6}$"), "")
    }

    fun routeBadge(id: String): String? {
        val idx = id.indexOf('/')
        if (idx <= 0) return null
        val prefix = id.substring(0, idx).trim()
        return prefix.takeIf { it.isNotEmpty() && it.length <= 14 }
    }

    fun family(id: String): String {
        val lower = id.lowercase()
        return when {
            "claude" in lower -> "Claude"
            "gpt" in lower || lower.startsWith("o1") || lower.startsWith("o3") || lower.startsWith("o4") -> "OpenAI"
            "gemini" in lower -> "Gemini"
            "deepseek" in lower -> "DeepSeek"
            "qwen" in lower || "qwq" in lower -> "Qwen"
            "kimi" in lower || "moonshot" in lower -> "Kimi"
            "glm" in lower -> "GLM"
            "doubao" in lower -> "豆包"
            "grok" in lower -> "Grok"
            "llama" in lower -> "Llama"
            "mistral" in lower -> "Mistral"
            "minimax" in lower -> "MiniMax"
            else -> routeBadge(id)?.replaceFirstChar { it.uppercase() } ?: t("其他")
        }
    }

    fun matches(query: String, id: String, providerTitle: String): Boolean {
        val q = query.lowercase().filterNot { it in " -_./:" }
        if (q.isEmpty()) return true
        val hay = "$id ${prettyName(id)} $providerTitle".lowercase().filterNot { it in " -_./:" }
        if (q in hay) return true
        var qi = 0
        for (ch in hay) {
            if (ch == q[qi]) {
                qi++
                if (qi == q.length) return true
            }
        }
        return false
    }

    private fun readPairs(key: String): List<Pair<String, String>> =
        Prefs.string(key).split('\n').mapNotNull { line ->
            val sep = line.indexOf('|')
            if (sep <= 0 || sep >= line.lastIndex) null
            else line.substring(0, sep) to line.substring(sep + 1)
        }

    private fun writePairs(key: String, pairs: List<Pair<String, String>>) {
        Prefs.set(key, pairs.joinToString("\n") { "${it.first}|${it.second}" })
    }

    fun isStarred(providerId: String, model: String): Boolean =
        readPairs(starredKey).any { it.first == providerId && it.second == model }

    fun toggleStar(providerId: String, model: String) {
        val cur = readPairs(starredKey).toMutableList()
        val idx = cur.indexOfFirst { it.first == providerId && it.second == model }
        if (idx >= 0) cur.removeAt(idx) else cur.add(0, providerId to model)
        writePairs(starredKey, cur.take(40))
    }

    fun starredEntries(providers: List<CompanionProvider>): List<ModelEntry> {
        val byId = providers.associateBy { it.id }
        return readPairs(starredKey).mapNotNull { (pid, m) -> byId[pid]?.let { ModelEntry(it, m) } }
    }

    fun recordRecent(providerId: String, model: String) {
        if (model.isBlank()) return
        val cur = readPairs(recentKey).filterNot { it.first == providerId && it.second == model }
        writePairs(recentKey, (listOf(providerId to model) + cur).take(20))
    }

    fun recentEntries(providers: List<CompanionProvider>): List<ModelEntry> {
        val byId = providers.associateBy { it.id }
        return readPairs(recentKey).mapNotNull { (pid, m) -> byId[pid]?.let { ModelEntry(it, m) } }
    }

    fun cached(providerId: String): List<String> =
        Prefs.string(cacheKey(providerId)).split('\n').filter { it.isNotBlank() }

    fun saveCache(providerId: String, models: List<String>) {
        Prefs.set(cacheKey(providerId), models.distinct().joinToString("\n"))
    }

    fun pool(provider: CompanionProvider, live: List<String>?): List<String> {
        val saved = CompanionConfig.saved(provider).model
        val base = when {
            !live.isNullOrEmpty() -> live
            cached(provider.id).isNotEmpty() -> cached(provider.id)
            else -> listOfNotNull(saved.ifBlank { null }, provider.defaultModel.ifBlank { null }, provider.defaultFastModel.ifBlank { null })
        }
        val out = LinkedHashSet<String>()
        if (saved.isNotBlank()) out += saved
        out.addAll(base)
        return out.toList()
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun CompanionModelPickerSheet(
    openSettings: () -> Unit,
    onPicked: () -> Unit,
    dismiss: () -> Unit,
) {
    val allProviders = remember { CompanionProvider.added }
    val readyProviders = remember(allProviders) { allProviders.filter { CompanionConfig.saved(it).isConnected } }
    val current = remember { CompanionConfig.current }
    var starTick by remember { mutableIntStateOf(0) }
    val starred = remember(starTick, readyProviders) { CompanionModelCatalog.starredEntries(readyProviders) }
    val recents = remember(starTick, readyProviders) { CompanionModelCatalog.recentEntries(readyProviders) }

    var navKind by remember {
        mutableStateOf(
            when {
                starred.isNotEmpty() && current?.isReady == true -> ModelPickerNav.Starred
                current != null -> ModelPickerNav.Provider
                readyProviders.isNotEmpty() -> ModelPickerNav.Provider
                else -> ModelPickerNav.Starred
            }
        )
    }
    var selectedProviderId by remember { mutableStateOf(current?.provider?.id ?: allProviders.firstOrNull()?.id) }
    var query by remember { mutableStateOf("") }
    var selectedFamily by remember { mutableStateOf<String?>(null) }
    var livePools by remember { mutableStateOf<Map<String, List<String>>>(emptyMap()) }
    var loadingProvider by remember { mutableStateOf<String?>(null) }
    val scope = rememberCoroutineScope()

    fun fetchModels(p: CompanionProvider, force: Boolean) {
        if (!force && livePools.containsKey(p.id)) return
        val cfg = CompanionConfig.saved(p)
        if (!cfg.isConnected) return
        scope.launch {
            loadingProvider = p.id
            val fetched = runCatching { Companion.models(cfg).sorted() }.getOrNull()
            if (!fetched.isNullOrEmpty()) {
                CompanionModelCatalog.saveCache(p.id, fetched)
                livePools = livePools + (p.id to fetched)
            }
            if (loadingProvider == p.id) loadingProvider = null
        }
    }

    LaunchedEffect(readyProviders) {
        for (p in readyProviders) {
            if (CompanionModelCatalog.cached(p.id).isEmpty()) fetchModels(p, force = false)
        }
    }

    LaunchedEffect(navKind, selectedProviderId) {
        selectedFamily = null
        if (navKind == ModelPickerNav.Provider) {
            allProviders.firstOrNull { it.id == selectedProviderId }?.let { p ->
                if (CompanionConfig.saved(p).isConnected) fetchModels(p, force = false)
            }
        }
    }

    fun pick(entry: ModelEntry) {
        current?.takeIf { it.isReady }?.let { CompanionModelCatalog.recordRecent(it.provider.id, it.model) }
        val next = CompanionConfig.saved(entry.provider).copy(model = entry.model)
        next.choose()
        CompanionModelCatalog.recordRecent(entry.provider.id, entry.model)
        onPicked()
    }

    ModalBottomSheet(
        dismiss,
        sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true),
        containerColor = YY.c.bg,
        dragHandle = { YYSheetDragHandle(bottom = 2.dp) },
    ) {
        Column(Modifier.fillMaxWidth().fillMaxHeight(0.86f).imePadding()) {
            Row(
                Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 4.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                Text(t("书伴设置"), fontSize = 13.5.sp, color = YY.tint.accent, modifier = Modifier.clickable(onClick = openSettings).padding(vertical = 8.dp))
                Text(t("选择模型"), fontSize = 16.sp, fontWeight = FontWeight.SemiBold, color = YY.c.t1, textAlign = TextAlign.Center, modifier = Modifier.weight(1f))
                Text(t("完成"), fontSize = 13.5.sp, fontWeight = FontWeight.SemiBold, color = YY.tint.accent, modifier = Modifier.clickable(onClick = dismiss).padding(vertical = 8.dp))
            }

            if (allProviders.isEmpty()) {
                Column(
                    Modifier.fillMaxWidth().weight(1f).padding(32.dp),
                    horizontalAlignment = Alignment.CenterHorizontally,
                    verticalArrangement = Arrangement.Center,
                ) {
                    Icon(Icons.sparkle, null, tint = YY.c.t3, modifier = Modifier.size(32.dp))
                    Spacer(Modifier.height(10.dp))
                    Text(t("尚未添加模型服务商"), fontSize = 15.sp, fontWeight = FontWeight.SemiBold, color = YY.c.t1)
                    Spacer(Modifier.height(4.dp))
                    Text(t("添加 OpenAI、Claude、DeepSeek、Kimi、通义或本机 Ollama 后即可在这里一键切换模型。"), fontSize = 13.sp, color = YY.c.t3, textAlign = TextAlign.Center)
                    Spacer(Modifier.height(14.dp))
                    YYButton(t("去设置 · 书伴"), ButtonKind.Main, ButtonSize.Small, onClick = openSettings)
                }
                return@ModalBottomSheet
            }

            Row(
                Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 6.dp)
                    .height(38.dp)
                    .background(YY.c.card, RoundedCornerShape(12.dp))
                    .border(0.5.dp, YY.c.line, RoundedCornerShape(12.dp))
                    .padding(horizontal = 12.dp),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(8.dp),
            ) {
                Icon(Icons.search, null, tint = YY.c.t3, modifier = Modifier.size(15.dp))
                BasicTextField(
                    query,
                    onValueChange = { query = it },
                    singleLine = true,
                    textStyle = TextStyle(fontSize = 14.sp, color = YY.c.t1),
                    cursorBrush = SolidColor(YY.tint.accent),
                    modifier = Modifier.weight(1f),
                    decorationBox = { inner ->
                        if (query.isEmpty()) Text(t("搜模型名、ID 或缩写（如 co46 / dsr1）…"), fontSize = 14.sp, color = YY.c.t3, maxLines = 1, overflow = TextOverflow.Ellipsis)
                        inner()
                    },
                )
                if (query.isNotEmpty()) {
                    Icon(Icons.close, t("清除"), tint = YY.c.t3, modifier = Modifier.size(15.dp).clickable { query = "" })
                }
            }

            val trimmed = query.trim()
            if (trimmed.isEmpty()) {
                Row(
                    Modifier.fillMaxWidth().horizontalScroll(rememberScrollState()).padding(horizontal = 16.dp, vertical = 6.dp),
                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                ) {
                    ModelNavChip(
                        selected = navKind == ModelPickerNav.Starred,
                        title = t("收藏"),
                        count = starred.size.takeIf { it > 0 }?.toString(),
                        icon = { Icon(Icons.starFill, null, tint = Color(0xFFD99126), modifier = Modifier.size(13.dp)) },
                    ) { navKind = ModelPickerNav.Starred }

                    ModelNavChip(
                        selected = navKind == ModelPickerNav.Recent,
                        title = t("最近"),
                        count = recents.size.takeIf { it > 0 }?.toString(),
                        icon = { Icon(Icons.clock, null, tint = YY.c.t2, modifier = Modifier.size(13.dp)) },
                    ) { navKind = ModelPickerNav.Recent }

                    for (p in allProviders) {
                        val cfg = CompanionConfig.saved(p)
                        val cnt = if (cfg.isConnected) CompanionModelCatalog.pool(p, livePools[p.id]).size.toString() else t("未配")
                        ModelNavChip(
                            selected = navKind == ModelPickerNav.Provider && selectedProviderId == p.id,
                            title = p.title,
                            count = cnt,
                            dimmed = !cfg.isConnected,
                            icon = { ProviderLogo(p, 16.dp) },
                        ) {
                            navKind = ModelPickerNav.Provider
                            selectedProviderId = p.id
                        }
                    }
                }
            }

            Box(Modifier.fillMaxWidth().height(0.5.dp).background(YY.c.line))

            val activeProvider = if (trimmed.isEmpty() && navKind == ModelPickerNav.Provider) allProviders.firstOrNull { it.id == selectedProviderId } else null
            if (activeProvider != null && !CompanionConfig.saved(activeProvider).isConnected) {
                Column(
                    Modifier.fillMaxWidth().weight(1f).padding(32.dp),
                    horizontalAlignment = Alignment.CenterHorizontally,
                    verticalArrangement = Arrangement.Center,
                ) {
                    ProviderLogo(activeProvider, 32.dp)
                    Spacer(Modifier.height(10.dp))
                    Text(t("尚未填写 %@ 的密钥", activeProvider.title), fontSize = 14.sp, color = YY.c.t2)
                    Spacer(Modifier.height(12.dp))
                    YYButton(t("去设置 · 书伴"), ButtonKind.Main, ButtonSize.Small, onClick = openSettings)
                }
            } else {
                val (entries, families, showProvider) = remember(trimmed, navKind, selectedProviderId, selectedFamily, livePools, starred, recents) {
                    if (trimmed.isNotEmpty()) {
                        val hits = readyProviders.flatMap { p ->
                            CompanionModelCatalog.pool(p, livePools[p.id])
                                .filter { CompanionModelCatalog.matches(trimmed, it, p.title) }
                                .map { ModelEntry(p, it) }
                        }
                        Triple(hits, emptyList<String>(), true)
                    } else when (navKind) {
                        ModelPickerNav.Starred -> Triple(starred, emptyList(), true)
                        ModelPickerNav.Recent -> Triple(recents, emptyList(), true)
                        ModelPickerNav.Provider -> {
                            val p = activeProvider
                            if (p == null) Triple(emptyList(), emptyList(), false)
                            else {
                                val models = CompanionModelCatalog.pool(p, livePools[p.id])
                                val fams = models.map { CompanionModelCatalog.family(it) }.distinct()
                                val filtered = models.filter { selectedFamily == null || CompanionModelCatalog.family(it) == selectedFamily }
                                Triple(filtered.map { ModelEntry(p, it) }, if (fams.size > 1) fams else emptyList(), false)
                            }
                        }
                    }
                }

                if (families.isNotEmpty() || activeProvider != null) {
                    Row(
                        Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 8.dp),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(8.dp),
                    ) {
                        if (families.isNotEmpty()) {
                            Row(Modifier.weight(1f).horizontalScroll(rememberScrollState()), horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                                FamilyChip(t("全部"), selectedFamily == null) { selectedFamily = null }
                                for (f in families) FamilyChip(f, selectedFamily == f) { selectedFamily = f }
                            }
                        } else {
                            Text(activeProvider?.title ?: "", fontSize = 12.sp, fontWeight = FontWeight.SemiBold, color = YY.c.t2, modifier = Modifier.weight(1f))
                        }
                        if (activeProvider != null) {
                            Box(
                                Modifier.size(28.dp).clip(CircleShape)
                                    .clickable(enabled = loadingProvider != activeProvider.id, onClickLabel = t("刷新模型列表")) { fetchModels(activeProvider, force = true) },
                                contentAlignment = Alignment.Center,
                            ) {
                                if (loadingProvider == activeProvider.id) CircularProgressIndicator(Modifier.size(14.dp), strokeWidth = 1.5.dp, color = YY.c.t3)
                                else Icon(Icons.clockwise, t("刷新模型列表"), tint = YY.c.t2, modifier = Modifier.size(15.dp))
                            }
                        }
                    }
                    Box(Modifier.fillMaxWidth().height(0.5.dp).background(YY.c.line))
                }

                val customTarget = activeProvider?.takeIf { CompanionConfig.saved(it).isConnected }
                    ?: current?.provider?.takeIf { CompanionConfig.saved(it).isConnected }
                    ?: readyProviders.firstOrNull()

                LazyColumn(
                    Modifier.fillMaxWidth().weight(1f),
                    contentPadding = androidx.compose.foundation.layout.PaddingValues(horizontal = 14.dp, vertical = 10.dp),
                    verticalArrangement = Arrangement.spacedBy(6.dp),
                ) {
                    items(entries, key = { "${it.provider.id}:${it.model}" }) { entry ->
                        val isActive = current?.provider?.id == entry.provider.id && current.model == entry.model
                        val isStarred = CompanionModelCatalog.isStarred(entry.provider.id, entry.model)
                        val displayName = CompanionModelCatalog.prettyName(entry.model)
                        val route = CompanionModelCatalog.routeBadge(entry.model)
                        val sub = listOfNotNull(
                            entry.provider.title.takeIf { showProvider },
                            entry.model.takeIf { it != displayName },
                        ).joinToString(" · ")
                        Row(
                            Modifier.fillMaxWidth()
                                .clip(RoundedCornerShape(12.dp))
                                .background(if (isActive) YY.tint.accentSoft.copy(alpha = 0.55f) else YY.c.card)
                                .border(0.5.dp, if (isActive) YY.tint.accent.copy(alpha = 0.35f) else YY.c.line, RoundedCornerShape(12.dp))
                                .clickable { pick(entry) }
                                .padding(horizontal = 12.dp, vertical = 10.dp),
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(8.dp),
                        ) {
                            if (showProvider) ProviderLogo(entry.provider, 20.dp)
                            Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
                                Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                                    Text(displayName, fontSize = 14.sp, fontWeight = FontWeight.SemiBold, color = YY.c.t1, maxLines = 1, overflow = TextOverflow.Ellipsis, modifier = Modifier.weight(1f, fill = false))
                                    if (route != null) {
                                        Text(
                                            route,
                                            fontFamily = FontFamily.Monospace,
                                            fontSize = 10.5.sp,
                                            color = YY.c.t2,
                                            modifier = Modifier.background(YY.c.inset, RoundedCornerShape(4.dp)).padding(horizontal = 5.dp, vertical = 1.dp),
                                        )
                                    }
                                }
                                if (sub.isNotEmpty()) Text(sub, fontSize = 11.5.sp, color = YY.c.t3, maxLines = 1, overflow = TextOverflow.Ellipsis)
                            }
                            Box(
                                Modifier.size(32.dp).clip(CircleShape).clickable {
                                    CompanionModelCatalog.toggleStar(entry.provider.id, entry.model)
                                    starTick++
                                },
                                contentAlignment = Alignment.Center,
                            ) {
                                Icon(
                                    Icons.starFill,
                                    if (isStarred) t("移出常用收藏") else t("加入常用收藏"),
                                    tint = if (isStarred) Color(0xFFD99126) else YY.c.t3.copy(alpha = 0.35f),
                                    modifier = Modifier.size(15.dp),
                                )
                            }
                            if (isActive) {
                                Icon(Icons.check, t("在用"), tint = YY.tint.accent, modifier = Modifier.size(15.dp))
                            }
                        }
                    }

                    if (customTarget != null && trimmed.isNotEmpty() && entries.none { it.provider.id == customTarget.id && it.model == trimmed }) {
                        item(key = "custom:$trimmed") {
                            Row(
                                Modifier.fillMaxWidth()
                                    .clip(RoundedCornerShape(12.dp))
                                    .background(YY.c.card)
                                    .border(0.8.dp, YY.c.line, RoundedCornerShape(12.dp))
                                    .clickable { pick(ModelEntry(customTarget, trimmed)) }
                                    .padding(horizontal = 12.dp, vertical = 12.dp),
                                verticalAlignment = Alignment.CenterVertically,
                                horizontalArrangement = Arrangement.spacedBy(8.dp),
                            ) {
                                ProviderLogo(customTarget, 18.dp)
                                Text(t("在 %@ 使用 ID：%@", customTarget.title, trimmed), fontSize = 13.sp, color = YY.tint.accent, maxLines = 1, overflow = TextOverflow.Ellipsis, modifier = Modifier.weight(1f))
                            }
                        }
                    }

                    if (entries.isEmpty() && trimmed.isEmpty()) {
                        item(key = "empty") {
                            Column(
                                Modifier.fillMaxWidth().padding(vertical = 56.dp),
                                horizontalAlignment = Alignment.CenterHorizontally,
                                verticalArrangement = Arrangement.spacedBy(8.dp),
                            ) {
                                Icon(if (navKind == ModelPickerNav.Starred) Icons.starFill else Icons.clock, null, tint = YY.c.t3.copy(alpha = 0.45f), modifier = Modifier.size(24.dp))
                                Text(
                                    if (navKind == ModelPickerNav.Starred) t("点模型右侧的 ★ 把常用模型收进这里") else t("切换过的模型会出现在这里"),
                                    fontSize = 13.sp,
                                    color = YY.c.t3,
                                    textAlign = TextAlign.Center,
                                )
                            }
                        }
                    }
                }
            }
        }
    }
}

@Composable
private fun ModelNavChip(
    selected: Boolean,
    title: String,
    count: String?,
    dimmed: Boolean = false,
    icon: @Composable () -> Unit,
    onClick: () -> Unit,
) {
    Row(
        Modifier.height(32.dp)
            .alpha(if (dimmed) 0.55f else 1f)
            .background(if (selected) YY.c.card else YY.c.inset, CircleShape)
            .border(if (selected) 1.dp else 0.5.dp, if (selected) YY.tint.accent.copy(alpha = 0.45f) else YY.c.line, CircleShape)
            .clip(CircleShape)
            .clickable(onClick = onClick)
            .padding(horizontal = 10.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(5.dp),
    ) {
        icon()
        Text(title, fontSize = 12.5.sp, fontWeight = if (selected) FontWeight.SemiBold else FontWeight.Medium, color = if (selected) YY.c.t1 else YY.c.t2, maxLines = 1)
        if (count != null) Text(count, fontSize = 10.5.sp, color = YY.c.t3, style = YY.tnum)
    }
}

@Composable
private fun FamilyChip(label: String, selected: Boolean, onClick: () -> Unit) {
    Box(
        Modifier.height(26.dp)
            .background(if (selected) YY.tint.accentSoft else YY.c.inset, CircleShape)
            .clip(CircleShape)
            .clickable(onClick = onClick)
            .padding(horizontal = 10.dp),
        contentAlignment = Alignment.Center,
    ) {
        Text(label, fontSize = 12.sp, fontWeight = if (selected) FontWeight.SemiBold else FontWeight.Normal, color = if (selected) YY.tint.accent else YY.c.t2)
    }
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun Welcome(
    settings: () -> Unit,
    onQuickCommand: (String) -> Unit,
    onCompare: () -> Unit,
) {
    val config = CompanionConfig.current
    Column(Modifier.fillMaxWidth(), verticalArrangement = Arrangement.spacedBy(12.dp)) {
        Column(Modifier.fillMaxWidth().background(YY.c.inset, RoundedCornerShape(16.dp)).padding(16.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
            Text(t("读到哪儿问到哪儿"), fontSize = 15.sp, fontWeight = FontWeight.SemiBold, color = YY.c.t1)
            Text(t("回答标着出处，点一下就翻到那句；输入 @ 对照书架上的其他书，/ 使用快捷指令，也可将回答存进想法。"), fontSize = 14.sp, lineHeight = 21.sp, color = YY.c.t2)
            if (config?.isReady != true) {
                Text(if (config == null) t("尚未添加服务商") else t("尚未填写 %@ 的密钥", config.provider.title), fontSize = 13.sp, color = YY.c.t3)
                YYButton(t("去设置 · 书伴"), ButtonKind.Raised, ButtonSize.Small, onClick = settings)
            }
        }
        FlowRow(
            horizontalArrangement = Arrangement.spacedBy(8.dp),
            verticalArrangement = Arrangement.spacedBy(8.dp),
        ) {
            StarterPill(Icons.clockwise, t("回顾前情")) { onQuickCommand("recap") }
            StarterPill(Icons.personTwo, t("人物关系")) { onQuickCommand("characters") }
            StarterPill(Icons.books, t("多书对照"), onClick = onCompare)
            StarterPill(Icons.textBubble, t("考考我")) { onQuickCommand("quiz") }
        }
    }
}

@Composable
private fun StarterPill(
    icon: androidx.compose.ui.graphics.vector.ImageVector,
    title: String,
    onClick: () -> Unit,
) {
    Row(
        Modifier.height(32.dp)
            .background(YY.c.card, CircleShape)
            .border(0.5.dp, YY.c.line, CircleShape)
            .clip(CircleShape)
            .pressable(scale = 0.96f, onClick = onClick)
            .padding(horizontal = 12.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(5.dp),
    ) {
        Icon(icon, null, tint = YY.c.t2, modifier = Modifier.size(13.dp))
        Text(title, fontSize = 12.5.sp, fontWeight = FontWeight.Medium, color = YY.c.t2)
    }
}

@Composable
private fun Bubble(
    turn: BookCompanion.Turn,
    expanded: Boolean,
    onToggleExpand: () -> Unit,
) {
    val hasLong = turn.displayQuestion != null || turn.question.length > 160
    val shownText = when {
        expanded -> turn.question
        turn.displayQuestion != null -> turn.displayQuestion
        turn.question.length > 160 -> turn.question.take(140) + "…"
        else -> turn.question
    }
    val shape = RoundedCornerShape(topStart = 16.dp, bottomStart = 16.dp, bottomEnd = 4.dp, topEnd = 16.dp)
    Column(
        modifier = Modifier
            .background(YY.c.pill, shape)
            .border(0.5.dp, YY.c.pillLine, shape)
            .padding(horizontal = 14.dp, vertical = 9.dp),
        verticalArrangement = Arrangement.spacedBy(6.dp),
    ) {
        val quote = turn.quote
        if (!quote.isNullOrEmpty()) {
            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(7.dp)) {
                Box(Modifier.width(1.5.dp).height(26.dp).background(YY.tint.accent.copy(alpha = 0.8f)))
                Text(quote, fontFamily = YY.serif, fontSize = 12.5.sp, lineHeight = 18.sp, color = YY.c.t2, maxLines = 2, overflow = TextOverflow.Ellipsis)
            }
        }
        Text(shownText, fontSize = 15.sp, lineHeight = 21.sp, color = YY.c.t1)
        if (hasLong) {
            Text(
                if (expanded) t("收起完整提问") else t("查看完整提问（%lld 字）", turn.question.length),
                fontSize = 12.sp,
                fontWeight = FontWeight.Medium,
                color = YY.tint.accent,
                modifier = Modifier.clickable(onClick = onToggleExpand).padding(vertical = 2.dp),
            )
        }
    }
}

@Composable
private fun SelectableMessage(
    enabled: Boolean,
    selected: Boolean,
    onToggle: () -> Unit,
    content: @Composable () -> Unit,
) {
    if (!enabled) {
        content()
        return
    }
    Row(
        Modifier.fillMaxWidth()
            .clip(RoundedCornerShape(12.dp))
            .background(if (selected) YY.tint.accentSoft.copy(alpha = 0.45f) else androidx.compose.ui.graphics.Color.Transparent)
            .border(1.dp, if (selected) YY.tint.accent.copy(alpha = 0.34f) else androidx.compose.ui.graphics.Color.Transparent, RoundedCornerShape(12.dp))
            .clickable(onClick = onToggle)
            .padding(horizontal = 8.dp, vertical = 6.dp),
        verticalAlignment = Alignment.Top,
        horizontalArrangement = Arrangement.spacedBy(10.dp),
    ) {
        Icon(
            if (selected) Icons.checkCircleFill else Icons.circle,
            null,
            tint = if (selected) YY.tint.accent else YY.c.t3,
            modifier = Modifier.padding(top = 4.dp).size(18.dp),
        )
        Box(Modifier.weight(1f)) { content() }
    }
}

@Composable
private fun Reply(
    model: ReaderModel,
    turn: BookCompanion.Turn,
    pickingThought: Boolean,
    contextExpanded: Boolean,
    wholeExpanded: Boolean,
    onExpandWhole: () -> Unit,
    onToggleContext: () -> Unit,
    onStartPicking: () -> Unit,
    onPickModel: () -> Unit,
) {
    val companion = model.companion
    val answer = turn.answer
    when {
        turn.collapsedWhole && !wholeExpanded && answer != null -> {
            Row(
                Modifier.fillMaxWidth()
                    .clip(RoundedCornerShape(12.dp))
                    .background(YY.c.inset, RoundedCornerShape(12.dp))
                    .clickable(onClick = onExpandWhole)
                    .padding(horizontal = 12.dp, vertical = 9.dp),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(6.dp),
            ) {
                Icon(Icons.eyeSlash, null, tint = YY.c.t3, modifier = Modifier.size(13.dp))
                Text(t("含全书内容 · 已在仅限已读模式折叠（点按查看）"), fontSize = 12.5.sp, color = YY.c.t3)
            }
        }
        answer != null -> Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
            val text = cited(answer.text, answer.sources, companion.shown, currentBookId = model.bookID)
            if (pickingThought) {
                Text(text, style = TextStyle(fontSize = 15.sp, lineHeight = 23.sp, color = YY.c.t1))
            } else {
                @Suppress("DEPRECATION")
                ClickableText(text, style = TextStyle(fontSize = 15.sp, lineHeight = 23.sp, color = YY.c.t1)) { offset ->
                    text.getStringAnnotations("cite", offset, offset).firstOrNull()?.item?.toIntOrNull()?.let { n -> answer.sources[n]?.let(companion::show) }
                }
            }
            if (!answer.coverageNote.isNullOrEmpty()) {
                Text(answer.coverageNote, fontSize = 12.sp, lineHeight = 18.sp, color = YY.c.t3)
            }
            if (answer.offerWholeOnce && !pickingThought) {
                Row(
                    Modifier.heightIn(min = 32.dp)
                        .background(YY.c.card, CircleShape)
                        .border(0.5.dp, YY.c.line, CircleShape)
                        .clip(CircleShape)
                        .clickable(enabled = !companion.busy) {
                            companion.ask(turn.question, turn.quote, BookCompanion.Scope.WholeOnce, anchor = turn.anchor, displayQuestion = turn.displayQuestion)
                        }
                        .padding(horizontal = 12.dp, vertical = 6.dp),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(6.dp),
                ) {
                    Text(t("这次查全书 · 可能剧透"), fontSize = 12.5.sp, fontWeight = FontWeight.SemiBold, color = YY.c.t1)
                }
            }
            if (!pickingThought) {
                val clipboard = androidx.compose.ui.platform.LocalClipboardManager.current
                Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    SaveThoughtChip(saved = turn.savedMarkID != null) { companion.saveThought(turn.id) }
                    CopyAnswerChip {
                        clipboard.setText(AnnotatedString(BookCompanion.noteText(answer.text)))
                        model.show(app.yuyue.library.Library.Toast(app.yuyue.library.Library.Toast.Icon.Check, t("已复制"), ""))
                    }
                    MultiPickChip(onClick = onStartPicking)
                }
            }
            Text(
                if (turn.scope.isWhole) answer.label + t(" · 用了全书") else answer.label,
                fontSize = 11.sp,
                color = YY.c.t3,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis,
            )
            val ctx = answer.context
            if (ctx != null && !pickingThought) {
                ContextDisclosure(
                    context = ctx,
                    expanded = contextExpanded,
                    onToggle = onToggleContext,
                    onJump = { ex ->
                        companion.show(
                            BookCompanion.Source(
                                section = ex.section,
                                sentence = ex.sentence,
                                page = ex.page,
                                later = ex.later,
                                sectionLabel = ex.chapter,
                                quoteText = ex.text,
                                markId = ex.markId,
                                noteText = ex.noteText,
                            ),
                        )
                    },
                )
            }
        }
        turn.incomplete -> Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
            if (!turn.streaming.isNullOrEmpty()) {
                val preview = cited(turn.streaming, emptyMap(), null, streaming = true)
                Text(preview, style = TextStyle(fontSize = 15.sp, lineHeight = 23.sp, color = YY.c.t2))
            }
            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                Text(t("已停止 · 未完成"), fontSize = 12.5.sp, color = YY.c.t3)
                Text(
                    t("重试"),
                    fontSize = 12.5.sp,
                    fontWeight = FontWeight.SemiBold,
                    color = YY.tint.accent,
                    modifier = Modifier.clickable(enabled = !companion.busy) { companion.retry(turn.id) }.padding(vertical = 2.dp),
                )
            }
        }
        turn.failed != null -> Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
            Text(turn.failed, fontSize = 13.sp, color = YY.c.danger)
            Row(horizontalArrangement = Arrangement.spacedBy(8.dp), verticalAlignment = Alignment.CenterVertically) {
                Box(
                    Modifier.height(30.dp)
                        .background(YY.c.inset, RoundedCornerShape(9.dp))
                        .clip(RoundedCornerShape(9.dp))
                        .clickable(enabled = !companion.busy) { companion.retry(turn.id) }
                        .padding(horizontal = 12.dp),
                    contentAlignment = Alignment.Center,
                ) {
                    Text(t("重试"), fontSize = 12.5.sp, fontWeight = FontWeight.Medium, color = YY.tint.accent)
                }
                if (turn.modelUnavailable) {
                    Box(
                        Modifier.height(30.dp)
                            .background(YY.c.inset, RoundedCornerShape(9.dp))
                            .clip(RoundedCornerShape(9.dp))
                            .clickable(onClick = onPickModel)
                            .padding(horizontal = 12.dp),
                        contentAlignment = Alignment.Center,
                    ) {
                        Text(t("切换模型"), fontSize = 12.5.sp, fontWeight = FontWeight.Medium, color = YY.c.t1)
                    }
                }
            }
        }
        !turn.streaming.isNullOrEmpty() -> Column(verticalArrangement = Arrangement.spacedBy(4.dp)) {
            val preview = cited(turn.streaming, emptyMap(), null, streaming = true)
            Text(preview, style = TextStyle(fontSize = 15.sp, lineHeight = 23.sp, color = YY.c.t1))
            if (!turn.toolStatus.isNullOrEmpty()) {
                Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                    CircularProgressIndicator(Modifier.size(13.dp), strokeWidth = 1.5.dp, color = YY.c.t3)
                    Text(turn.toolStatus, fontSize = 12.sp, color = YY.c.t3)
                }
            }
        }
        else -> Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            CircularProgressIndicator(Modifier.size(16.dp), strokeWidth = 2.dp, color = YY.c.t3)
            Text(turn.toolStatus ?: if (turn.thinking) t("正在思考…") else t("正在生成回答…"), fontSize = 13.sp, color = YY.c.t3)
        }
    }
}

@Composable
private fun ContextDisclosure(
    context: BookCompanion.ContextInfo,
    expanded: Boolean,
    onToggle: () -> Unit,
    onJump: (BookCompanion.SentExcerpt) -> Unit,
) {
    val estSuffix = if (context.estimated) t(" 估") else ""
    val summary = t(
        "参考 %lld 段（%lld 字）· %@↑ %@↓%@",
        context.excerptCount,
        context.excerptChars,
        CompanionUsage.formatCount(context.totalInputTokens),
        CompanionUsage.formatCount(context.outputTokens),
        estSuffix,
    )
    Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
        Row(
            Modifier.height(26.dp)
                .background(YY.c.inset, CircleShape)
                .clip(CircleShape)
                .clickable(onClick = onToggle)
                .padding(horizontal = 10.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(5.dp),
        ) {
            Icon(
                Icons.docSearch,
                null,
                tint = YY.c.t3,
                modifier = Modifier.size(11.dp),
            )
            Text(
                summary,
                fontSize = 11.5.sp,
                fontWeight = FontWeight.Medium,
                color = YY.c.t3,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis,
                style = YY.tnum,
            )
            Text(if (expanded) "▴" else "▾", fontSize = 10.sp, color = YY.c.t3)
        }
        if (expanded) {
            val parts = buildList {
                add(if (context.scope == "whole") t("全书范围") else if (context.scope == "read") t("仅限已读（防剧透）") else context.scope)
                if (!context.coveredRanges.isNullOrEmpty()) add(context.coveredRanges)
                if ((context.toolCallsUsed ?: 0) > 0) add(t("调用工具 %lld 次", context.toolCallsUsed ?: 0))
                if (context.strictTextOnly) add(t("只据原文"))
                if (context.excerptCount > 0) add(t("原文 %lld 段 / %lld 字", context.excerptCount, context.excerptChars))
                if ((context.noteCount ?: 0) > 0) add(t("含想法 %lld 条", context.noteCount ?: 0))
                if (context.quoteChars > 0) add(t("选文 %lld 字", context.quoteChars))
                if (context.historyTurns > 0) add(t("对话历史 %lld 轮", context.historyTurns))
                if (context.hasGlobalPrompt) add(t("已附全局提示词"))
                if (context.cachedTokens > 0) add(t("提示词缓存命中 %@", CompanionUsage.formatCount(context.cachedTokens)))
            }
            Column(
                Modifier.fillMaxWidth()
                    .background(YY.c.inset, RoundedCornerShape(12.dp))
                    .border(0.5.dp, YY.c.line, RoundedCornerShape(12.dp))
                    .padding(11.dp),
                verticalArrangement = Arrangement.spacedBy(8.dp),
            ) {
                Text(parts.joinToString(" · "), fontSize = 12.sp, lineHeight = 18.sp, color = YY.c.t2, style = YY.tnum)
                if (context.excerpts.isNotEmpty()) {
                    Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
                        for (ex in context.excerpts) {
                            Column(
                                Modifier.fillMaxWidth()
                                    .clip(RoundedCornerShape(10.dp))
                                    .background(YY.c.card, RoundedCornerShape(10.dp))
                                    .clickable { onJump(ex) }
                                    .padding(horizontal = 10.dp, vertical = 7.dp),
                                verticalArrangement = Arrangement.spacedBy(3.dp),
                            ) {
                                Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(5.dp)) {
                                    Text(
                                        "[${ex.index}]",
                                        fontSize = 11.sp,
                                        fontWeight = FontWeight.SemiBold,
                                        fontFamily = FontFamily.Monospace,
                                        color = YY.tint.accent,
                                    )
                                    if (!ex.chapter.isNullOrEmpty()) {
                                        Text(ex.chapter, fontSize = 11.sp, fontWeight = FontWeight.Medium, color = YY.c.t2, maxLines = 1, overflow = TextOverflow.Ellipsis, modifier = Modifier.weight(1f, fill = false))
                                    }
                                    ex.page?.let { pg ->
                                        Text(t("第 %lld 页", pg), fontSize = 11.sp, color = YY.c.t3, style = YY.tnum)
                                    }
                                    if (ex.later) {
                                        Text(t("未读"), fontSize = 10.5.sp, fontWeight = FontWeight.SemiBold, color = YY.c.warn)
                                    }
                                }
                                Text(ex.text, fontFamily = YY.serif, fontSize = 12.sp, lineHeight = 18.sp, color = YY.c.t3, maxLines = 2, overflow = TextOverflow.Ellipsis)
                                if (!ex.noteText.isNullOrEmpty()) {
                                    Text(
                                        t("想法：%@", ex.noteText),
                                        fontSize = 11.sp,
                                        lineHeight = 16.sp,
                                        color = YY.tint.accent,
                                        maxLines = 2,
                                        overflow = TextOverflow.Ellipsis,
                                    )
                                }
                            }
                        }
                    }
                }
            }
        }
    }
}

@Composable
private fun SaveThoughtChip(saved: Boolean, onClick: () -> Unit) {
    Row(
        Modifier.height(28.dp)
            .background(if (saved) YY.c.ok.copy(alpha = 0.12f) else YY.c.card, CircleShape)
            .border(0.5.dp, if (saved) YY.c.ok.copy(alpha = 0.32f) else YY.c.line, CircleShape)
            .clip(CircleShape)
            .pressable(scale = 0.96f, onClick = onClick)
            .padding(horizontal = 10.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(4.dp),
    ) {
        Icon(if (saved) Icons.check else Icons.noteEdit, null, tint = if (saved) YY.c.ok else YY.c.t1, modifier = Modifier.size(12.dp))
        Text(
            if (saved) t("已存想法") else t("存为想法"),
            fontSize = 12.sp,
            fontWeight = if (saved) FontWeight.SemiBold else FontWeight.Medium,
            color = if (saved) YY.c.ok else YY.c.t1,
        )
    }
}

@Composable
private fun CopyAnswerChip(onClick: () -> Unit) {
    Row(
        Modifier.height(28.dp)
            .background(YY.c.card, CircleShape)
            .border(0.5.dp, YY.c.line, CircleShape)
            .clip(CircleShape)
            .pressable(scale = 0.96f, onClick = onClick)
            .padding(horizontal = 10.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(4.dp),
    ) {
        Icon(Icons.copy, null, tint = YY.c.t2, modifier = Modifier.size(12.dp))
        Text(t("复制"), fontSize = 12.sp, fontWeight = FontWeight.Medium, color = YY.c.t2)
    }
}

@Composable
private fun MultiPickChip(onClick: () -> Unit) {
    Row(
        Modifier.height(28.dp)
            .background(YY.c.card, CircleShape)
            .border(0.5.dp, YY.c.line, CircleShape)
            .clip(CircleShape)
            .pressable(scale = 0.96f, onClick = onClick)
            .padding(horizontal = 10.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(4.dp),
    ) {
        Icon(Icons.list, null, tint = YY.c.t2, modifier = Modifier.size(12.dp))
        Text(t("多选"), fontSize = 12.sp, fontWeight = FontWeight.Medium, color = YY.c.t2)
    }
}

/** Renders Markdown (bold, lists, headings, inline code) and turns each `[n]` into a clickable `第 N 页` or `《书名》` tag. */
@Composable
private fun cited(
    rawText: String,
    sources: Map<Int, BookCompanion.Source>,
    shown: BookCompanion.Source?,
    streaming: Boolean = false,
    currentBookId: String? = null,
): AnnotatedString {
    val accent = YY.tint.accent
    val soft = YY.tint.accentSoft
    val card = YY.c.card
    val inset = YY.c.inset
    val t3 = YY.c.t3
    return buildAnnotatedString {
        for (segment in BookCompanion.richSegments(rawText, streaming = streaming)) {
            when (segment) {
                is BookCompanion.RichSegment.Text -> append(segment.value)
                is BookCompanion.RichSegment.Bold -> withStyle(SpanStyle(fontWeight = FontWeight.SemiBold)) { append(segment.value) }
                is BookCompanion.RichSegment.Italic -> withStyle(SpanStyle(fontStyle = androidx.compose.ui.text.font.FontStyle.Italic)) { append(segment.value) }
                is BookCompanion.RichSegment.Code -> withStyle(SpanStyle(fontFamily = FontFamily.Monospace, fontSize = 13.5.sp, background = inset)) { append(" ${segment.value} ") }
                is BookCompanion.RichSegment.Strike -> withStyle(SpanStyle(color = t3, textDecoration = androidx.compose.ui.text.style.TextDecoration.LineThrough)) { append(segment.value) }
                BookCompanion.RichSegment.Bullet -> withStyle(SpanStyle(fontWeight = FontWeight.Bold, color = accent)) { append("•\u00A0") }
                BookCompanion.RichSegment.QuoteBar -> withStyle(SpanStyle(color = t3)) { append("▎\u00A0") }
                is BookCompanion.RichSegment.Heading -> withStyle(SpanStyle(fontWeight = FontWeight.SemiBold, fontSize = 15.5.sp)) { append(segment.value) }
                is BookCompanion.RichSegment.Citation -> {
                    val source = sources[segment.number]
                    if (source != null) {
                        val place = when {
                            source.bookTitle != null && source.bookId != null && source.bookId != currentBookId -> "《${source.bookTitle}》"
                            source.page != null -> t("第 %lld 页", source.page)
                            else -> t("出处")
                        }
                        val label = "\u00A0" + place + (if (source.later) t(" · 未读") else "") + "\u00A0"
                        val on = shown == source
                        append(" ")
                        pushStringAnnotation("cite", "${segment.number}")
                        withStyle(SpanStyle(fontSize = 11.sp, fontWeight = FontWeight.SemiBold, fontFeatureSettings = "tnum", color = if (on) card else accent, background = if (on) accent else soft)) { append(label) }
                        pop()
                    }
                }
                BookCompanion.RichSegment.Newline -> append("\n")
            }
        }
    }
}
