package app.yuyue.companion

import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateListOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.graphics.vector.ImageVector
import app.yuyue.L10n
import app.yuyue.design.Icons
import app.yuyue.design.Prefs
import app.yuyue.library.Library
import app.yuyue.reader.ReaderModel
import app.yuyue.t
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import org.json.JSONArray
import org.json.JSONObject
import uniffi.yuyue_core.BookFormat
import uniffi.yuyue_core.BookSummary
import uniffi.yuyue_core.CompanionCapability
import uniffi.yuyue_core.CompanionPresentationMode
import uniffi.yuyue_core.CompanionPriorTurn
import uniffi.yuyue_core.CompanionRoute
import uniffi.yuyue_core.CompanionScope
import uniffi.yuyue_core.CompanionToolSpec
import uniffi.yuyue_core.CompanionToolStatus
import uniffi.yuyue_core.CompanionTurnPlan
import uniffi.yuyue_core.CompanionTurnRequest
import uniffi.yuyue_core.Position
import uniffi.yuyue_core.ReadCoverageSummary
import uniffi.yuyue_core.ReadingStatus
import uniffi.yuyue_core.ResearchBookSpec
import uniffi.yuyue_core.ResearchEvidence
import uniffi.yuyue_core.TextPoint
import uniffi.yuyue_core.TextSpan
import uniffi.yuyue_core.YuyueCore
import java.util.UUID
import kotlin.coroutines.coroutineContext

/** Selection or existing highlight carried along when opening 书伴 via 问, so an answer can be
 *  saved straight back onto that exact span as a thought. */
data class CompanionAnchor(
    val markID: String?,
    val section: UInt,
    val start: TextPoint,
    val end: TextPoint,
    val text: String,
)

/** 与书对话, as on Apple: by default only the part already read is handed to the
 *  model, so it can't give away what comes later; 问全书 lifts that. The sentences it gets are
 *  numbered, and the answer points back at them: 出处. */
class BookCompanion(private val model: ReaderModel) {
    enum class Scope {
        /** 仅限已读（默认，防剧透）. */
        Read,
        /** 这次查全书（单次授权，问完或取消即失效）. */
        WholeOnce,
        /** 本书总是查全书（按书持久保存，随时可收回）. */
        Whole;

        val isWhole: Boolean get() = this == Whole || this == WholeOnce
    }

    data class Source(
        val section: Int,
        val sentence: Int,
        val page: Int?,
        val later: Boolean = false,
        val evidenceId: String? = null,
        val startSentence: Int? = null,
        val startOffset: Int? = null,
        val endSentence: Int? = null,
        val endOffset: Int? = null,
        val sectionLabel: String? = null,
        val quoteText: String? = null,
        val bookId: String? = null,
        val bookTitle: String? = null,
        val markId: String? = null,
        val noteText: String? = null,
    ) {
        fun toTextSpan(): TextSpan? {
            val s0 = startSentence ?: return null
            val o0 = startOffset ?: return null
            val s1 = endSentence ?: return null
            val o1 = endOffset ?: return null
            return TextSpan(
                section = section.coerceAtLeast(0).toUInt(),
                start = TextPoint(s0.coerceAtLeast(0).toUInt(), o0.coerceAtLeast(0).toUInt()),
                end = TextPoint(s1.coerceAtLeast(0).toUInt(), o1.coerceAtLeast(0).toUInt()),
            )
        }
    }

    data class SentExcerpt(
        val index: Int,
        val section: Int,
        val sentence: Int,
        val page: Int?,
        val chapter: String?,
        val text: String,
        val later: Boolean = false,
        val markId: String? = null,
        val noteText: String? = null,
    )

    data class ContextInfo(
        val scope: String,
        val queryKind: String,
        val excerptCount: Int,
        val excerptChars: Int,
        val quoteChars: Int,
        val historyTurns: Int,
        val hasGlobalPrompt: Boolean,
        val inputTokens: Int,
        val cachedTokens: Int,
        val outputTokens: Int,
        val estimated: Boolean,
        val excerpts: List<SentExcerpt>,
        val coveredRanges: String? = null,
        val toolCallsUsed: Int? = null,
        val coverageNote: String? = null,
        val strictTextOnly: Boolean = false,
        val noteCount: Int? = null,
    ) {
        val totalInputTokens: Int get() = inputTokens + cachedTokens
    }

    data class Answer(
        val text: String,
        val sources: Map<Int, Source>,
        val label: String,
        val next: List<String>?,
        val context: ContextInfo? = null,
        val offerWholeOnce: Boolean = false,
        val coverageNote: String? = null,
        val strictTextOnly: Boolean = false,
    )

    data class ReferencedBook(
        val id: String,
        val title: String,
        val author: String? = null,
    ) {
        companion object {
            fun fromSummary(summary: BookSummary): ReferencedBook =
                ReferencedBook(summary.id, summary.title, summary.authors.firstOrNull())
        }
    }

    data class Turn(
        val question: String,
        val quote: String?,
        val scope: Scope,
        val anchor: CompanionAnchor? = null,
        val askedAt: Position = Position(0u, 0u),
        val streaming: String? = null,
        val thinking: Boolean = false,
        val answer: Answer? = null,
        val failed: String? = null,
        val modelUnavailable: Boolean = false,
        val savedMarkID: String? = null,
        val id: String = UUID.randomUUID().toString(),
        val displayQuestion: String? = null,
        val action: CompanionCommand.Action? = null,
        val referencedBooks: List<ReferencedBook> = emptyList(),
        val turnId: String? = null,
        val attemptId: String = UUID.randomUUID().toString(),
        val toolStatus: String? = null,
        val incomplete: Boolean = false,
        val strictTextOnly: Boolean = false,
        val collapsedWhole: Boolean = false,
    )

    var scope by mutableStateOf(Scope.Read)
    val turns = mutableStateListOf<Turn>()
    /** The source being shown on the page. */
    var shown by mutableStateOf<Source?>(null)
        private set
    /** Verified evidence currently previewed in the sheet before tapping "到原文". */
    var previewingSource by mutableStateOf<Source?>(null)
    /** Live coverage summary from Rust core for scope display & legacy breakpoint confirmation. */
    var coverageSummary by mutableStateOf<ReadCoverageSummary?>(null)
        private set
    /** Strict text-only mode ("只据原文"), independent of scope and inherited by follow-ups. */
    var strictTextOnly by mutableStateOf(false)
        private set
    /** Whether 书伴 is allowed to read/search the reader's authorized highlights and thoughts. */
    val includeNotes: Boolean
        get() {
            CompanionPrompts.version // subscribe Compose readers to changes
            return CompanionPrompts.includeNotes
        }

    fun setIncludeNotes(enabled: Boolean) {
        CompanionPrompts.includeNotes = enabled
    }
    /** Optional transport injection for unit tests. */
    var customTransport: CompanionChatTurnTransport? = null

    private var asking: Job? = null
    private var activeAttemptId: String? = null
    private var activeTurnId: String? = null

    val busy: Boolean get() = turns.lastOrNull()?.let { it.answer == null && it.failed == null && !it.incomplete } ?: false

    val needsCloudDisclosure: Boolean
        get() = CompanionConfig.current?.provider?.isPaidCloud == true &&
            (!Prefs.isReady || !Prefs.bool(CLOUD_DISCLOSED_KEY, false))

    fun markCloudDisclosed() {
        if (Prefs.isReady) Prefs.set(CLOUD_DISCLOSED_KEY, true)
    }

    fun clearShown() {
        shown = null
    }

    fun loadBookState() {
        val whole = runCatching { model.core.companionWholeBook(model.bookID) }.getOrDefault(false)
        scope = if (whole) Scope.Whole else Scope.Read
    }

    private var coverageRefreshEpoch = 0
    private var coverageRefreshJob: Job? = null

    fun refreshCoverageSummary() {
        val epoch = ++coverageRefreshEpoch
        coverageRefreshJob?.cancel()
        val lang = currentUILang()
        coverageRefreshJob = model.library.scope.launch {
            val summary = withContext(Dispatchers.IO) {
                runCatching { model.core.readCoverageSummary(model.bookID, lang) }.getOrNull()
            }
            if (coverageRefreshEpoch == epoch) {
                coverageRefreshJob = null
                coverageSummary = summary
            }
        }
    }

    private fun applyCoverageSummary(summary: ReadCoverageSummary) {
        coverageRefreshEpoch++
        coverageRefreshJob?.cancel()
        coverageRefreshJob = null
        coverageSummary = summary
    }

    /** Applies a user scope change from the scope menu or slash command (`/read`, `/whole`). */
    fun selectScope(newScope: Scope) {
        val wasWhole = scope.isWhole
        scope = newScope
        when (newScope) {
            Scope.Whole -> {
                runCatching { model.core.setCompanionWholeBook(model.bookID, true) }
                refreshCoverageSummary()
            }
            Scope.Read -> {
                runCatching { model.core.setCompanionWholeBook(model.bookID, false) }
                if (wasWhole) {
                    if (busy) stop()
                    for (i in turns.indices) {
                        if (turns[i].scope.isWhole) {
                            turns[i] = turns[i].copy(collapsedWhole = true)
                        }
                    }
                }
                refreshCoverageSummary()
            }
            Scope.WholeOnce -> Unit
        }
    }

    fun confirmLegacyReadUpTo() {
        val bp = coverageSummary?.legacyBreakpoint ?: return
        runCatching { model.core.confirmReadUpTo(model.bookID, bp, currentUILang()) }.getOrNull()?.let {
            applyCoverageSummary(it)
        }
    }

    fun setReadCoverage(spans: List<TextSpan>) {
        if (busy) stop()
        model.discardPendingReadSpans()
        runCatching { model.core.setReadCoverage(model.bookID, spans, currentUILang()) }.getOrNull()?.let {
            applyCoverageSummary(it)
        }
    }

    fun clearReadCoverage() {
        if (busy) stop()
        model.discardPendingReadSpans()
        runCatching { model.core.clearReadCoverage(model.bookID, currentUILang()) }.getOrNull()?.let {
            applyCoverageSummary(it)
        }
    }

    /** Explicitly resolves concurrent cross-device coverage calibration branches (spec §2). */
    fun mergeCoverageBranches(mode: String, preferredGeneration: String? = null) {
        if (busy) stop()
        model.discardPendingReadSpans()
        runCatching {
            model.core.mergeReadCoverageBranches(model.bookID, mode, preferredGeneration, currentUILang())
        }.getOrNull()?.let {
            applyCoverageSummary(it)
        }
    }

    /** Replays audio from a cited source sentence without widening read coverage ("回听这一句"). */
    fun replaySourceAudio(source: Source) {
        jumpToSource(source)
        model.playFromCompanionSource(Position(source.section.toUInt(), source.sentence.toUInt()))
    }

    /** Cancels the active turn immediately, invalidates core cursors, and marks partial output incomplete. */
    fun stop() {
        asking?.cancel()
        asking = null
        activeAttemptId = null
        activeTurnId?.let { tid ->
            activeTurnId = null
            runCatching { model.core.companionCancelTurn(tid) }
        }
        val idx = turns.lastIndex
        if (idx >= 0) {
            val cur = turns[idx]
            if (cur.answer == null && cur.failed == null && !cur.incomplete) {
                turns[idx] = cur.copy(
                    incomplete = true,
                    thinking = false,
                    toolStatus = null,
                    streaming = cur.streaming?.takeIf { it.isNotEmpty() },
                )
            }
        }
        if (scope == Scope.WholeOnce) {
            val persistent = runCatching { model.core.companionWholeBook(model.bookID) }.getOrDefault(false)
            scope = if (persistent) Scope.Whole else Scope.Read
        }
    }

    fun clear() {
        clearWithUndo()
    }

    /** Clears the conversation and returns a snapshot of the removed turns so the UI can offer Undo. */
    fun clearWithUndo(): List<Turn> {
        stop()
        val snapshot = turns.toList()
        turns.clear()
        shown = null
        previewingSource = null
        strictTextOnly = false
        model.pager.setSource(null)
        return snapshot
    }

    /** Restores a previously cleared conversation snapshot. */
    fun restore(snapshot: List<Turn>) {
        if (snapshot.isEmpty()) return
        stop()
        turns.clear()
        turns.addAll(snapshot)
    }

    /** Retries a failed or stopped turn under the intersection of current and original authorization. */
    fun retry(turnId: String) {
        if (busy) return
        val turn = turns.firstOrNull { it.id == turnId } ?: return
        val safeScope = if (this.scope.isWhole && turn.scope.isWhole) this.scope else Scope.Read
        ask(
            question = turn.question,
            quote = turn.quote,
            scope = safeScope,
            anchor = turn.anchor,
            action = turn.action,
            displayQuestion = turn.displayQuestion,
            retryOfTurnId = turn.turnId,
            referencedBooks = turn.referencedBooks,
            readingPosition = turn.askedAt.takeIf { turn.action == CompanionCommand.Action.Recap && !turn.referencedBooks.any { ref -> ref.id != model.bookID } },
        )
    }

    /** Asks, in `scope` (the current one when null). Words chosen on the page go along as `quote`.
     *  When `referencedBooks` includes books beyond the currently open book, runs a multi-book
     *  comparative session backed by `yuyue-core`'s isolated per-book research engine. */
    fun ask(
        question: String,
        quote: String? = null,
        scope: Scope? = null,
        anchor: CompanionAnchor? = null,
        action: CompanionCommand.Action? = null,
        displayQuestion: String? = null,
        retryOfTurnId: String? = null,
        referencedBooks: List<ReferencedBook> = emptyList(),
        readingPosition: Position? = null,
    ) {
        val q = question.trim()
        if (q.isEmpty() || busy) return
        val isResume = action == CompanionCommand.Action.Recap && quote == null && !referencedBooks.any { it.id != model.bookID }
        val effectiveScope = if (isResume) Scope.Read else scope ?: this.scope
        if (this.scope == Scope.WholeOnce) {
            val persistent = runCatching { model.core.companionWholeBook(model.bookID) }.getOrDefault(false)
            this.scope = if (persistent) Scope.Whole else Scope.Read
        }

        val config = CompanionConfig.current
        val detail = model.detail
        val here = readingPosition ?: model.companionListeningPosition.takeIf { anchor == null && quote == null }
            ?: model.pager.here()
            ?: runCatching { model.core.progress(model.bookID)?.position }.getOrNull()
            ?: Position(detail?.start ?: 0u, 0u)
        val resolvedAnchor = if (quote != null) (anchor ?: model.companionAnchor) else null
        val cleanDisplay = displayQuestion?.trim()?.takeIf { it.isNotEmpty() && it != q }
        val attemptId = UUID.randomUUID().toString()
        val turnEntry = Turn(
            question = q,
            quote = quote,
            scope = effectiveScope,
            anchor = resolvedAnchor,
            askedAt = here,
            displayQuestion = cleanDisplay,
            action = action,
            referencedBooks = referencedBooks,
            turnId = retryOfTurnId,
            attemptId = attemptId,
        )
        turns += turnEntry
        val turnIdKey = turnEntry.id

        if ((config == null || !config.isReady) && customTransport == null) {
            val idx = turns.indexOfFirst { it.id == turnIdKey }
            if (idx >= 0) {
                turns[idx] = turns[idx].copy(failed = t("尚未配置书伴服务，请在「设置 · 书伴」中添加服务商"))
            }
            return
        }
        val activeConfig = config ?: CompanionConfig(
            provider = CompanionProvider.catalog.first(),
            key = "",
            model = "test-model",
            fastModel = "",
            url = "",
        )
        if (activeConfig.provider.isPaidCloud) markCloudDisclosed()

        activeAttemptId = attemptId
        val core = model.core
        val book = model.bookID
        val uiLang = currentUILang()
        val globalPrompt = CompanionPrompts.globalPrompt.trim()
        val priorSummaries = buildPriorSummaries(turns.dropLast(1))
        val inheritedStrict = strictTextOnly
        val transport = customTransport
        val useMultiBook = referencedBooks.size > 1 || (referencedBooks.size == 1 && referencedBooks[0].id != book)

        asking = model.library.scope.launch {
            model.flushReadCoverageAsync()
            if (activeAttemptId != attemptId) return@launch

            val selectionSpan = resolvedAnchor?.let { TextSpan(it.section, it.start, it.end) }
            val actionTag = action?.let(::actionTag)
            val initialCap = CompanionToolCapabilityStore.capability(activeConfig)

            val handleToolStatus: (String?) -> Unit = { label ->
                model.library.scope.launch {
                    if (activeAttemptId != attemptId) return@launch
                    val idx = turns.indexOfFirst { it.id == turnIdKey }
                    if (idx >= 0) {
                        turns[idx] = turns[idx].copy(toolStatus = label)
                    }
                }
            }
            val handleStream: (String) -> Unit = { raw ->
                val (preview, isThinking) = streamingPreview(raw)
                model.library.scope.launch {
                    if (activeAttemptId != attemptId) return@launch
                    val idx = turns.indexOfFirst { it.id == turnIdKey }
                    if (idx >= 0 && turns[idx].answer == null && !turns[idx].incomplete) {
                        val cur = turns[idx]
                        val nextStreaming = if (preview.isNotEmpty()) preview else cur.streaming
                        val nextTool = if (preview.isNotEmpty()) null else cur.toolStatus
                        if (cur.thinking != isThinking || cur.streaming != nextStreaming || cur.toolStatus != nextTool) {
                            turns[idx] = cur.copy(thinking = isThinking, streaming = nextStreaming, toolStatus = nextTool)
                        }
                    }
                }
            }

            try {
                val outcome = if (useMultiBook) {
                    executeMultiBookTurn(
                        core = core,
                        config = activeConfig,
                        currentBookId = book,
                        referencedBooks = referencedBooks,
                        question = q,
                        quote = quote,
                        effectiveScope = effectiveScope,
                        initialCapability = initialCap,
                        uiLang = uiLang,
                        globalPrompt = globalPrompt.ifEmpty { null },
                        estimatePage = { sec, sent -> model.estimatedPage(sec, sent) },
                        here = here,
                        transport = transport,
                        onToolStatus = handleToolStatus,
                        onStream = handleStream,
                    )
                } else {
                    val makeRequest: (CompanionCapability) -> CompanionTurnRequest = { cap ->
                        CompanionTurnRequest(
                            bookId = book,
                            attemptId = attemptId,
                            question = q,
                            actionKind = actionTag,
                            scope = coreScope(effectiveScope),
                            capability = cap,
                            selectionSpan = selectionSpan,
                            selectionText = quote,
                            anchor = here,
                            strictTextOnlyInherited = inheritedStrict,
                            priorTurns = priorSummaries,
                            uiLang = uiLang,
                            globalPrompt = globalPrompt.ifEmpty { null },
                            contextCharBudget = if (activeConfig.provider.group == CompanionProvider.Group.Local) 1600u else null,
                            isCloudModel = activeConfig.provider.isPaidCloud,
                            retryOfTurnId = retryOfTurnId,
                            anchorMarkId = resolvedAnchor?.markID,
                            includeNotes = CompanionPrompts.includeNotes,
                        )
                    }
                    executeTurn(
                        core = core,
                        config = activeConfig,
                        makeRequest = makeRequest,
                        initialCapability = initialCap,
                        estimatePage = { sec, sent -> model.estimatedPage(sec, sent) },
                        here = here,
                        transport = transport,
                        onPlan = { plan ->
                            model.library.scope.launch {
                                if (activeAttemptId != attemptId) return@launch
                                activeTurnId = plan.turnId
                                val idx = turns.indexOfFirst { it.id == turnIdKey }
                                if (idx >= 0) {
                                    turns[idx] = turns[idx].copy(turnId = plan.turnId, strictTextOnly = plan.strictTextOnly)
                                }
                                strictTextOnly = plan.strictTextOnly
                                refreshCoverageSummary()
                            }
                        },
                        onToolStatus = handleToolStatus,
                        onStream = handleStream,
                    )
                }
                if (activeAttemptId != attemptId) return@launch
                activeTurnId = null
                activeAttemptId = null
                val idx = turns.indexOfFirst { it.id == turnIdKey }
                if (idx >= 0) {
                    turns[idx] = turns[idx].copy(streaming = null, thinking = false, toolStatus = null, answer = outcome)
                }
                refreshCoverageSummary()
            } catch (e: CancellationException) {
                val idx = turns.indexOfFirst { it.id == turnIdKey }
                if (activeAttemptId == attemptId && idx >= 0) {
                    activeAttemptId = null
                    activeTurnId = null
                    turns[idx] = turns[idx].copy(incomplete = true, streaming = null, thinking = false, toolStatus = null)
                }
                throw e
            } catch (e: Exception) {
                if (activeAttemptId != attemptId) return@launch
                activeTurnId?.let { tid -> runCatching { core.companionCancelTurn(tid) } }
                activeTurnId = null
                activeAttemptId = null
                val idx = turns.indexOfFirst { it.id == turnIdKey }
                if (idx >= 0) {
                    turns[idx] = turns[idx].copy(
                        streaming = null,
                        thinking = false,
                        toolStatus = null,
                        failed = app.yuyue.companion.Companion.message(e),
                        modelUnavailable = (e as? CompanionError)?.kind == CompanionError.Kind.ModelUnavailable,
                    )
                }
            }
        }
    }

    /** Preview verified evidence first; user taps "到原文" (`jumpToSource`) to jump without advancing coverage. */
    fun preview(s: Source) {
        previewingSource = s
    }

    /** Jumps to a verified source span without advancing coverage and saves a return spot. */
    fun jumpToSource(s: Source) {
        if (s.bookId != null && s.bookId != model.bookID) {
            previewingSource = s
            return
        }
        shown = s
        val position = Position(s.section.coerceAtLeast(0).toUInt(), s.sentence.coerceAtLeast(0).toUInt())
        model.jumpToCompanionSource(position, s.toTextSpan())
    }

    /** 出处: opens preview if full quote text is available (or if the source is from another book), otherwise jumps directly. */
    fun show(s: Source) {
        if (s.bookId != null && s.bookId != model.bookID) {
            previewingSource = s
            return
        }
        if (!s.quoteText.isNullOrEmpty()) {
            previewingSource = s
        } else {
            jumpToSource(s)
        }
    }

    data class MessagePick(val turnID: String, val role: Role) {
        enum class Role { Question, Answer }
    }

    sealed interface RichSegment {
        data class Text(val value: String) : RichSegment
        data class Bold(val value: String) : RichSegment
        data class Italic(val value: String) : RichSegment
        data class Code(val value: String) : RichSegment
        data class Strike(val value: String) : RichSegment
        data object Bullet : RichSegment
        data object QuoteBar : RichSegment
        data class Heading(val value: String) : RichSegment
        data class Citation(val number: Int) : RichSegment
        data object Newline : RichSegment
    }

    /** Saves a completed answer onto the anchor highlight (or the cited / current sentence) as a thought. */
    fun saveThought(turnID: String) {
        val index = turns.indexOfFirst { it.id == turnID }
        if (index < 0) return
        val turn = turns[index]
        val answer = turn.answer ?: return
        turn.savedMarkID?.let { savedId ->
            model.marks.firstOrNull { it.id == savedId }?.let { existing ->
                model.jump(existing.section.toInt(), existing.start.sentence.toInt())
                return
            }
        }
        val clean = noteText(answer.text)
        if (clean.isEmpty()) return
        val firstCited = answer.sources.keys.minOrNull()?.let { answer.sources[it] }
        persistThought(
            clean = clean,
            anchor = turn.anchor,
            fallbackSource = firstCited,
            askedAt = turn.askedAt,
            markTurnIDs = listOf(turnID),
            merged = false,
        )
    }

    /** Merges any chosen combination of user questions and Companion replies into a single thought note. */
    fun saveThought(picks: Set<MessagePick>): Boolean {
        val clean = composedThought(turns, picks)
        if (clean.isEmpty()) return false
        val pickedTurns = turns.filter {
            MessagePick(it.id, MessagePick.Role.Question) in picks || MessagePick(it.id, MessagePick.Role.Answer) in picks
        }
        val firstTurn = pickedTurns.firstOrNull() ?: return false
        val anchor = pickedTurns.mapNotNull { it.anchor }.firstOrNull { it.markID != null }
            ?: pickedTurns.mapNotNull { it.anchor }.firstOrNull()
        val firstCited = pickedTurns.firstNotNullOfOrNull { t ->
            val a = t.answer ?: return@firstNotNullOfOrNull null
            a.sources.keys.minOrNull()?.let { a.sources[it] }
        }
        val answerTurnIDs = pickedTurns.mapNotNull { t ->
            if (MessagePick(t.id, MessagePick.Role.Answer) in picks) t.id else null
        }
        return persistThought(
            clean = clean,
            anchor = anchor,
            fallbackSource = firstCited,
            askedAt = firstTurn.askedAt,
            markTurnIDs = answerTurnIDs,
            merged = picks.size > 1,
        )
    }

    private fun persistThought(
        clean: String,
        anchor: CompanionAnchor?,
        fallbackSource: Source?,
        askedAt: Position,
        markTurnIDs: List<String>,
        merged: Boolean,
    ): Boolean {
        val toastTitle = if (merged) t("已合并存进想法") else t("已存进想法")
        val previousSaved = markTurnIDs.mapNotNull { tid ->
            turns.firstOrNull { it.id == tid }?.let { tid to it.savedMarkID }
        }.toMap()
        fun stampSaved(markID: String?) {
            for (tid in markTurnIDs) {
                val i = turns.indexOfFirst { it.id == tid }
                if (i >= 0) turns[i] = turns[i].copy(savedMarkID = markID)
            }
        }
        fun restoreSaved() {
            for ((tid, prev) in previousSaved) {
                val i = turns.indexOfFirst { it.id == tid }
                if (i >= 0) turns[i] = turns[i].copy(savedMarkID = prev)
            }
        }

        // 1. Existing highlight tapped via 问: append/update its thought.
        val existingMark = anchor?.markID?.let { id -> model.marks.firstOrNull { it.id == id } }
        if (existingMark != null) {
            val previousNote = existingMark.note
            val combined = mergeNote(previousNote, clean)
            return runCatching {
                model.core.setMarkNote(model.bookID, existingMark.id, combined)
                model.reloadNotes()
                stampSaved(existingMark.id)
                model.show(Library.Toast(Library.Toast.Icon.Highlight, toastTitle, "“${existingMark.text.take(16)}”") {
                    runCatching {
                        model.core.setMarkNote(model.bookID, existingMark.id, previousNote)
                        model.reloadNotes()
                        restoreSaved()
                    }
                })
                true
            }.onFailure { model.failure = Library.message(it) }.getOrDefault(false)
        }

        // 2. Fresh text selection handed via 问: highlight that exact span with the thought.
        if (anchor != null && anchor.text.isNotEmpty()) {
            return runCatching {
                val created = model.core.addMark(model.bookID, anchor.section, anchor.start, anchor.end, anchor.text, model.lastStyle, clean)
                model.pager.keepShown(created.id)
                model.reloadNotes()
                stampSaved(created.id)
                model.show(Library.Toast(Library.Toast.Icon.Highlight, toastTitle, "“${created.text.take(16)}”") {
                    runCatching {
                        model.core.deleteMark(model.bookID, created.id)
                        model.reloadNotes()
                        restoreSaved()
                    }
                })
                true
            }.onFailure { model.failure = Library.message(it) }.getOrDefault(false)
        }

        // 3. No selection quote: anchor to the first cited sentence, or where the question was asked.
        val targetSection = fallbackSource?.section?.toUInt() ?: askedAt.section
        val targetSentence = fallbackSource?.sentence ?: askedAt.sentence.toInt()
        val all = runCatching { model.core.sentences(model.bookID, targetSection) }.getOrDefault(emptyList())
        if (all.isEmpty()) return false
        val clamped = targetSentence.coerceIn(0, all.lastIndex)
        val chosenIndex = (clamped..all.lastIndex).firstOrNull { all[it].trim().isNotEmpty() }
            ?: (clamped - 1 downTo 0).firstOrNull { all[it].trim().isNotEmpty() }
            ?: clamped
        val raw = all[chosenIndex]
        val trimmed = raw.trim()
        if (trimmed.isEmpty()) return false
        val charStart = raw.indexOf(trimmed).coerceAtLeast(0)
        val utf16Start = raw.substring(0, charStart).length
        val utf16End = utf16Start + trimmed.length
        val start = TextPoint(chosenIndex.toUInt(), utf16Start.toUInt())
        val end = TextPoint(chosenIndex.toUInt(), utf16End.toUInt())

        val sameSpan = model.marks.firstOrNull { it.section == targetSection && it.start == start && it.end == end }
        if (sameSpan != null) {
            val previousNote = sameSpan.note
            val combined = mergeNote(previousNote, clean)
            return runCatching {
                model.core.setMarkNote(model.bookID, sameSpan.id, combined)
                model.reloadNotes()
                stampSaved(sameSpan.id)
                model.show(Library.Toast(Library.Toast.Icon.Highlight, toastTitle, "“${sameSpan.text.take(16)}”") {
                    runCatching {
                        model.core.setMarkNote(model.bookID, sameSpan.id, previousNote)
                        model.reloadNotes()
                        restoreSaved()
                    }
                })
                true
            }.onFailure { model.failure = Library.message(it) }.getOrDefault(false)
        }

        return runCatching {
            val created = model.core.addMark(model.bookID, targetSection, start, end, trimmed, model.lastStyle, clean)
            model.pager.keepShown(created.id)
            model.reloadNotes()
            stampSaved(created.id)
            model.show(Library.Toast(Library.Toast.Icon.Highlight, toastTitle, "“${created.text.take(16)}”") {
                runCatching {
                    model.core.deleteMark(model.bookID, created.id)
                    model.reloadNotes()
                    restoreSaved()
                }
            })
            true
        }.onFailure { model.failure = Library.message(it) }.getOrDefault(false)
    }

    companion object {
        const val CLOUD_DISCLOSED_KEY = "companion.cloudDisclosed.v1"

        fun currentUILang(): String = when (L10n.kind) {
            L10n.Kind.En -> "en"
            L10n.Kind.Hant -> "zh-Hant"
            L10n.Kind.Hans -> "zh"
        }

        /** Reusable, deterministic turn execution loop shared by runtime UI and fake-provider tests. */
        suspend fun executeTurn(
            core: YuyueCore,
            config: CompanionConfig,
            makeRequest: (CompanionCapability) -> CompanionTurnRequest,
            initialCapability: CompanionCapability,
            estimatePage: (Int, Int) -> Int?,
            here: Position,
            transport: CompanionChatTurnTransport? = null,
            onPlan: ((CompanionTurnPlan) -> Unit)? = null,
            onToolStatus: ((String?) -> Unit)? = null,
            onStream: ((String) -> Unit)? = null,
        ): Answer {
            var capability = initialCapability
            var downgradedOnce = false

            while (true) {
                val request = makeRequest(capability)
                val usageSource = if (request.actionKind == "recap") CompanionUsage.Source.Recap else CompanionUsage.Source.Chat
                val plan = withContext(Dispatchers.IO) { core.companionBeginTurn(request) }
                onPlan?.invoke(plan)

                if (plan.route == CompanionRoute.NEED_CLARIFICATION) {
                    val text = plan.clarificationPrompt ?: t("请先划选想问的句子，或直接说出词句、人名。")
                    withContext(Dispatchers.IO) { runCatching { core.companionFinishTurn(plan.turnId) } }
                    return Answer(
                        text = text,
                        sources = emptyMap(),
                        label = config.label,
                        next = null,
                        context = ContextInfo(
                            scope = plan.scopeLabel,
                            queryKind = "clarify",
                            excerptCount = 0,
                            excerptChars = 0,
                            quoteChars = 0,
                            historyTurns = plan.historyMessages.size / 2,
                            hasGlobalPrompt = false,
                            inputTokens = 0,
                            cachedTokens = 0,
                            outputTokens = 0,
                            estimated = false,
                            excerpts = emptyList(),
                            coveredRanges = plan.coveredRangesSummary,
                            toolCallsUsed = 0,
                            coverageNote = plan.coverageNote,
                            strictTextOnly = plan.strictTextOnly,
                        ),
                        offerWholeOnce = false,
                        coverageNote = plan.coverageNote,
                        strictTextOnly = plan.strictTextOnly,
                    )
                }

                val messages = ArrayList<CompanionChatMessage>()
                messages += CompanionChatMessage(CompanionChatMessage.Role.System, plan.systemPrompt)
                for (h in plan.historyMessages) {
                    val role = if (h.role == "assistant") CompanionChatMessage.Role.Assistant else CompanionChatMessage.Role.User
                    messages += CompanionChatMessage(role, h.content)
                }
                messages += CompanionChatMessage(CompanionChatMessage.Role.User, plan.userPrompt)

                var totalIn = 0
                var totalOut = 0
                var totalCached = 0
                var anyEstimated = false
                var finalRawText = ""
                var didDowngrade = false

                try {
                    val maxRounds = if (plan.tools.isEmpty()) 1 else maxOf(1, plan.maxToolRounds.toInt()) + 1
                    val filteredStream: ((String) -> Unit)? = when {
                        onStream == null -> null
                        plan.presentationMode == CompanionPresentationMode.STREAM_DIRECT -> { partial ->
                            if (runCatching { core.companionPreflightTurn(plan.turnId, false).allowed }.getOrDefault(false)) {
                                onStream.invoke(partial)
                            }
                        }
                        plan.presentationMode == CompanionPresentationMode.CONSERVATIVE_SPOILER_GUARD -> null
                        else -> { partial ->
                            val cut = partial.lastIndexOf("\n\n")
                            if (cut > 0) {
                                val completed = partial.substring(0, cut + 2)
                                val check = runCatching { core.companionValidateSegment(plan.turnId, completed) }.getOrNull()
                                if (check != null && !check.hasInvalidCitation) {
                                    onStream.invoke(check.safeText)
                                }
                            }
                        }
                    }

                    for (round in 0 until maxRounds) {
                        coroutineContext.ensureActive()
                        val preflight = withContext(Dispatchers.IO) {
                            core.companionPreflightTurn(plan.turnId, consumeGeneration = true)
                        }
                        if (!preflight.allowed) {
                            if (preflight.reason == "generation_limit_reached") break
                            throw CancellationException("Turn preflight rejected: ${preflight.reason}")
                        }
                        val isFinalForcedRound = plan.tools.isNotEmpty() && round == maxRounds - 1
                        val roundTools = if (isFinalForcedRound) emptyList() else plan.tools
                        val streamHandler: ((String) -> Unit)? = if (roundTools.isEmpty()) {
                            filteredStream
                        } else {
                            { partial -> if (partial.isNotEmpty()) filteredStream?.invoke(partial) }
                        }

                        val step = app.yuyue.companion.Companion.chatTurn(
                            config = config,
                            messages = messages,
                            tools = roundTools,
                            maxTokens = plan.maxOutputTokens.toInt(),
                            source = usageSource,
                            idleTimeoutMs = plan.idleTimeoutMs.toLong(),
                            totalTimeoutMs = plan.totalTimeoutMs.toLong(),
                            transport = transport,
                            onStream = streamHandler,
                        )
                        totalIn += step.inputTokens
                        totalOut += step.outputTokens
                        totalCached += step.cachedTokens
                        if (step.estimated) anyEstimated = true

                        if (step.toolCalls.isEmpty() || isFinalForcedRound) {
                            finalRawText = step.text
                            break
                        }

                        messages += CompanionChatMessage(
                            role = CompanionChatMessage.Role.Assistant,
                            content = step.text,
                            toolCalls = step.toolCalls,
                        )
                        var budgetExhausted = false
                        var protocolError = false
                        for (call in step.toolCalls) {
                            coroutineContext.ensureActive()
                            val toolRes = withContext(Dispatchers.IO) {
                                core.companionRunTool(plan.turnId, call.callId, call.name, call.argumentsJson)
                            }
                            if (toolRes.statusLabel.isNotEmpty()) {
                                onToolStatus?.invoke(toolRes.statusLabel)
                            }
                            if (toolRes.status == CompanionToolStatus.CANCELLED) {
                                throw CancellationException("Turn cancelled")
                            }
                            if (toolRes.status == CompanionToolStatus.PROTOCOL_ERROR) {
                                protocolError = true
                                break
                            }
                            if (toolRes.budgetExhausted) budgetExhausted = true
                            messages += CompanionChatMessage(
                                role = CompanionChatMessage.Role.Tool,
                                content = toolRes.resultJson,
                                toolCallId = call.callId,
                                toolName = call.name,
                            )
                        }
                        onToolStatus?.invoke(null)
                        if (protocolError || budgetExhausted) {
                            val finalPf = withContext(Dispatchers.IO) {
                                core.companionPreflightTurn(plan.turnId, consumeGeneration = true)
                            }
                            if (!finalPf.allowed) break
                            val finalStep = app.yuyue.companion.Companion.chatTurn(
                                config = config,
                                messages = messages,
                                tools = emptyList(),
                                maxTokens = plan.maxOutputTokens.toInt(),
                                source = usageSource,
                                idleTimeoutMs = plan.idleTimeoutMs.toLong(),
                                totalTimeoutMs = plan.totalTimeoutMs.toLong(),
                                transport = transport,
                                onStream = filteredStream,
                            )
                            totalIn += finalStep.inputTokens
                            totalOut += finalStep.outputTokens
                            totalCached += finalStep.cachedTokens
                            if (finalStep.estimated) anyEstimated = true
                            finalRawText = finalStep.text
                            break
                        }
                    }
                } catch (_: ToolsUnsupportedException) {
                    if (!downgradedOnce && capability == CompanionCapability.TOOL_CALLING) {
                        CompanionToolCapabilityStore.markUnsupported(config)
                        withContext(Dispatchers.IO) { runCatching { core.companionCancelTurn(plan.turnId) } }
                        capability = CompanionCapability.PLAIN_TEXT
                        downgradedOnce = true
                        didDowngrade = true
                    } else {
                        withContext(Dispatchers.IO) { runCatching { core.companionCancelTurn(plan.turnId) } }
                        throw CompanionError(t("当前模型不支持工具调用"))
                    }
                } catch (e: CompanionError) {
                    val canRetryPlain = (e.httpCode == 400 || e.httpCode == 422) &&
                        plan.tools.isNotEmpty() &&
                        !downgradedOnce &&
                        capability == CompanionCapability.TOOL_CALLING &&
                        messages.none { it.role == CompanionChatMessage.Role.Tool }
                    withContext(Dispatchers.IO) { runCatching { core.companionCancelTurn(plan.turnId) } }
                    if (canRetryPlain) {
                        capability = CompanionCapability.PLAIN_TEXT
                        downgradedOnce = true
                        didDowngrade = true
                    } else {
                        throw e
                    }
                } catch (e: CancellationException) {
                    withContext(Dispatchers.IO) { runCatching { core.companionCancelTurn(plan.turnId) } }
                    throw e
                } catch (e: Exception) {
                    withContext(Dispatchers.IO) { runCatching { core.companionCancelTurn(plan.turnId) } }
                    throw e
                }

                if (didDowngrade) continue

                var validated = withContext(Dispatchers.IO) { core.companionValidateAnswer(plan.turnId, finalRawText) }
                val repairPrompt = validated.repairPrompt
                if (validated.needsRepair && repairPrompt != null) {
                    coroutineContext.ensureActive()
                    val repairPf = withContext(Dispatchers.IO) {
                        core.companionPreflightTurn(plan.turnId, consumeGeneration = true)
                    }
                    if (repairPf.allowed) {
                        messages += CompanionChatMessage(CompanionChatMessage.Role.Assistant, finalRawText)
                        messages += CompanionChatMessage(CompanionChatMessage.Role.User, repairPrompt)
                        val repaired = runCatching {
                            app.yuyue.companion.Companion.chatTurn(
                                config = config,
                                messages = messages,
                                tools = emptyList(),
                                maxTokens = plan.maxOutputTokens.toInt(),
                                source = usageSource,
                                idleTimeoutMs = plan.idleTimeoutMs.toLong(),
                                totalTimeoutMs = plan.totalTimeoutMs.toLong(),
                                transport = transport,
                                onStream = null,
                            )
                        }.getOrNull()
                        if (repaired != null) {
                            totalIn += repaired.inputTokens
                            totalOut += repaired.outputTokens
                            totalCached += repaired.cachedTokens
                            if (repaired.estimated) anyEstimated = true
                            validated = withContext(Dispatchers.IO) { core.companionValidateAnswer(plan.turnId, repaired.text) }
                        }
                    }
                }

                val report = withContext(Dispatchers.IO) { core.companionFinishTurn(plan.turnId) }
                val isWhole = plan.effectiveScope != CompanionScope.READ_ONLY

                val sourcesMap = LinkedHashMap<Int, Source>()
                for (ev in validated.citedEvidence) {
                    val idx = evidenceNumber(ev.evidenceId) ?: continue
                    val sec = ev.span.section.toInt()
                    val sent = ev.span.start.sentence.toInt()
                    val later = isWhole && (ev.span.section > here.section || (ev.span.section == here.section && ev.span.start.sentence > here.sentence))
                    sourcesMap[idx] = Source(
                        section = sec,
                        sentence = sent,
                        page = estimatePage(sec, sent),
                        later = later,
                        evidenceId = ev.evidenceId,
                        startSentence = ev.span.start.sentence.toInt(),
                        startOffset = ev.span.start.offset.toInt(),
                        endSentence = ev.span.end.sentence.toInt(),
                        endOffset = ev.span.end.offset.toInt(),
                        sectionLabel = ev.sectionLabel,
                        quoteText = ev.text,
                        markId = ev.markId,
                        noteText = ev.noteText,
                    )
                }

                val sentExcerpts = report.evidence.mapIndexed { idx, ev ->
                    val sec = ev.span.section.toInt()
                    val sent = ev.span.start.sentence.toInt()
                    val later = isWhole && (ev.span.section > here.section || (ev.span.section == here.section && ev.span.start.sentence > here.sentence))
                    SentExcerpt(
                        index = idx + 1,
                        section = sec,
                        sentence = sent,
                        page = estimatePage(sec, sent),
                        chapter = ev.sectionLabel,
                        text = ev.text,
                        later = later,
                        markId = ev.markId,
                        noteText = ev.noteText,
                    )
                }

                val noteCount = sentExcerpts.count { !it.noteText.isNullOrEmpty() }
                val ctx = ContextInfo(
                    scope = plan.scopeLabel,
                    queryKind = routeTag(plan.route),
                    excerptCount = sentExcerpts.size,
                    excerptChars = report.charsRead.toInt(),
                    quoteChars = 0,
                    historyTurns = plan.historyMessages.size / 2,
                    hasGlobalPrompt = CompanionPrompts.globalPrompt.trim().isNotEmpty(),
                    inputTokens = totalIn,
                    cachedTokens = totalCached,
                    outputTokens = totalOut,
                    estimated = anyEstimated,
                    excerpts = sentExcerpts,
                    coveredRanges = plan.coveredRangesSummary,
                    toolCallsUsed = report.toolCallsUsed.toInt(),
                    coverageNote = report.coverageNote,
                    strictTextOnly = plan.strictTextOnly,
                    noteCount = noteCount.takeIf { it > 0 },
                )

                return Answer(
                    text = validated.cleanText,
                    sources = sourcesMap,
                    label = config.label,
                    next = validated.followUps.ifEmpty { null },
                    context = ctx,
                    offerWholeOnce = validated.offerWholeOnce,
                    coverageNote = report.coverageNote,
                    strictTextOnly = plan.strictTextOnly,
                )
            }
        }

        /** Multi-book comparative reading turn driven by `yuyue-core`'s isolated per-book research API. */
        suspend fun executeMultiBookTurn(
            core: YuyueCore,
            config: CompanionConfig,
            currentBookId: String,
            referencedBooks: List<ReferencedBook>,
            question: String,
            quote: String?,
            effectiveScope: Scope,
            initialCapability: CompanionCapability,
            uiLang: String,
            globalPrompt: String?,
            estimatePage: (Int, Int) -> Int?,
            here: Position,
            transport: CompanionChatTurnTransport? = null,
            onToolStatus: ((String?) -> Unit)? = null,
            onStream: ((String) -> Unit)? = null,
        ): Answer {
            val specs = referencedBooks.map { ref ->
                val bookScope = if (ref.id == currentBookId) coreScope(effectiveScope) else CompanionScope.READ_ONLY
                ResearchBookSpec(bookId = ref.id, scope = bookScope)
            }
            val plan = withContext(Dispatchers.IO) { core.companionResearchBegin(specs, question, uiLang) }

            val checkedStream: ((String) -> Unit)? = if (onStream != null) {
                { partial ->
                    if (runCatching { core.companionResearchPreflight(plan.sessionId) }.isSuccess) {
                        onStream.invoke(partial)
                    }
                }
            } else null

            val searchTool = CompanionToolSpec(
                name = "search_books",
                description = "Search across all selected books within each book's authorized reading scope. Returns matching passage IDs and previews grouped by book.",
                parametersJson = """{"type":"object","properties":{"query":{"type":"string","description":"Keywords, character name, theme, or phrase to search"}},"required":["query"]}""",
            )
            val readTool = CompanionToolSpec(
                name = "read_passage",
                description = "Read the full authorized passage text for a passageId returned by search_books. Returns a verified evidenceId (e.g. b1:e1) that can be cited.",
                parametersJson = """{"type":"object","properties":{"passageId":{"type":"string","description":"The passageId returned by search_books"}},"required":["passageId"]}""",
            )

            var systemText = plan.systemPrompt
            if (!globalPrompt.isNullOrEmpty()) {
                systemText += "\n\n用户附加偏好：\n$globalPrompt"
            }
            var userText = if (!quote.isNullOrEmpty()) {
                "选中的原文片段：\n「$quote」\n\n问题：$question"
            } else {
                question
            }

            var capability = initialCapability
            var downgradedOnce = false
            var totalIn = 0
            var totalOut = 0
            var totalCached = 0
            var anyEstimated = false
            var toolCallsUsed = 0
            val collectedEvidences = ArrayList<ResearchEvidence>()
            var finalRawText = ""

            while (true) {
                var didDowngrade = false
                val useTools = capability == CompanionCapability.TOOL_CALLING
                val messages = ArrayList<CompanionChatMessage>()
                messages += CompanionChatMessage(CompanionChatMessage.Role.System, systemText)

                if (!useTools) {
                    onToolStatus?.invoke(t("正在翻阅多本书籍…"))
                    val resp = withContext(Dispatchers.IO) { runCatching { core.companionResearchSearch(plan.sessionId, question) }.getOrNull() }
                    if (resp != null) {
                        val excerptBlocks = ArrayList<String>()
                        for (hit in resp.mergedHits.take(6)) {
                            val ev = withContext(Dispatchers.IO) {
                                runCatching { core.companionResearchReadPassage(plan.sessionId, hit.passageId) }.getOrNull()
                            } ?: continue
                            if (collectedEvidences.none { it.evidenceId == ev.evidenceId }) {
                                collectedEvidences += ev
                            }
                            excerptBlocks += "[${ev.evidenceId}] 《${ev.bookTitle}》· ${ev.sectionLabel}：\n${ev.text}"
                        }
                        if (excerptBlocks.isNotEmpty()) {
                            userText = "已授权范围内检索到的原文片段：\n\n" + excerptBlocks.joinToString("\n\n") + "\n\n问题：$question"
                        }
                    }
                    onToolStatus?.invoke(null)
                }
                messages += CompanionChatMessage(CompanionChatMessage.Role.User, userText)

                try {
                    val tools = if (useTools) listOf(searchTool, readTool) else emptyList()
                    val maxRounds = if (useTools) 6 else 1
                    for (round in 0 until maxRounds) {
                        coroutineContext.ensureActive()
                        withContext(Dispatchers.IO) { core.companionResearchPreflight(plan.sessionId) }
                        val isFinal = useTools && round == maxRounds - 1
                        val roundTools = if (isFinal) emptyList() else tools
                        val step = app.yuyue.companion.Companion.chatTurn(
                            config = config,
                            messages = messages,
                            tools = roundTools,
                            maxTokens = 1536,
                            source = CompanionUsage.Source.Chat,
                            idleTimeoutMs = 45_000L,
                            totalTimeoutMs = 120_000L,
                            transport = transport,
                            onStream = if (roundTools.isEmpty()) checkedStream else null,
                        )
                        totalIn += step.inputTokens
                        totalOut += step.outputTokens
                        totalCached += step.cachedTokens
                        if (step.estimated) anyEstimated = true

                        if (step.toolCalls.isEmpty() || isFinal) {
                            finalRawText = step.text
                            break
                        }

                        messages += CompanionChatMessage(CompanionChatMessage.Role.Assistant, step.text, step.toolCalls)
                        for (call in step.toolCalls) {
                            coroutineContext.ensureActive()
                            toolCallsUsed += 1
                            val args = CompanionJson.parseObject(call.argumentsJson)
                            val resultJson = when (call.name) {
                                "search_books" -> {
                                    val query = (args?.get("query") as? String)?.takeIf { it.isNotEmpty() }
                                    if (query != null) {
                                        onToolStatus?.invoke(t("正在对照检索「%@」…", query))
                                        val resp = withContext(Dispatchers.IO) {
                                            runCatching { core.companionResearchSearch(plan.sessionId, query) }.getOrNull()
                                        }
                                        if (resp != null) {
                                            val groupsPayload = resp.groups.map { g ->
                                                mapOf(
                                                    "bookTitle" to g.bookTitle,
                                                    "namespace" to g.namespace,
                                                    "hits" to g.hits.take(4).map { h ->
                                                        mapOf(
                                                            "passageId" to h.passageId,
                                                            "sectionLabel" to h.sectionLabel,
                                                            "preview" to h.preview,
                                                        )
                                                    },
                                                )
                                            }
                                            CompanionJson.encodeValue(mapOf("groups" to groupsPayload))
                                        } else {
                                            """{"groups":[]}"""
                                        }
                                    } else {
                                        """{"groups":[]}"""
                                    }
                                }
                                "read_passage" -> {
                                    val pid = (args?.get("passageId") as? String)?.takeIf { it.isNotEmpty() }
                                    if (pid != null) {
                                        onToolStatus?.invoke(t("正在翻阅对照原文…"))
                                        val ev = withContext(Dispatchers.IO) {
                                            runCatching { core.companionResearchReadPassage(plan.sessionId, pid) }.getOrNull()
                                        }
                                        if (ev != null) {
                                            if (collectedEvidences.none { it.evidenceId == ev.evidenceId }) {
                                                collectedEvidences += ev
                                            }
                                            CompanionJson.encodeValue(
                                                mapOf(
                                                    "evidenceId" to ev.evidenceId,
                                                    "bookTitle" to ev.bookTitle,
                                                    "sectionLabel" to ev.sectionLabel,
                                                    "text" to ev.text,
                                                ),
                                            )
                                        } else {
                                            """{"error":"passage_not_found"}"""
                                        }
                                    } else {
                                        """{"error":"passage_not_found"}"""
                                    }
                                }
                                else -> """{"error":"unknown_tool"}"""
                            }
                            messages += CompanionChatMessage(
                                role = CompanionChatMessage.Role.Tool,
                                content = resultJson,
                                toolCallId = call.callId,
                                toolName = call.name,
                            )
                        }
                        onToolStatus?.invoke(null)
                    }
                } catch (_: ToolsUnsupportedException) {
                    if (!downgradedOnce && capability == CompanionCapability.TOOL_CALLING) {
                        CompanionToolCapabilityStore.markUnsupported(config)
                        capability = CompanionCapability.PLAIN_TEXT
                        downgradedOnce = true
                        didDowngrade = true
                    } else {
                        throw CompanionError(t("当前模型不支持工具调用"))
                    }
                } catch (e: CompanionError) {
                    val canRetryPlain = (e.httpCode == 400 || e.httpCode == 422) &&
                        useTools &&
                        !downgradedOnce &&
                        capability == CompanionCapability.TOOL_CALLING &&
                        messages.none { it.role == CompanionChatMessage.Role.Tool }
                    if (canRetryPlain) {
                        capability = CompanionCapability.PLAIN_TEXT
                        downgradedOnce = true
                        didDowngrade = true
                    } else {
                        throw e
                    }
                }

                if (!didDowngrade) break
            }

            withContext(Dispatchers.IO) { core.companionResearchPreflight(plan.sessionId) }
            val (cleanedText, _) = stripThinking(finalRawText)
            var rewrittenText = cleanedText
            val sourcesMap = LinkedHashMap<Int, Source>()
            var nextIndex = 1
            val isWhole = effectiveScope.isWhole

            for (ev in collectedEvidences) {
                val token = "[${ev.evidenceId}]"
                if (token !in rewrittenText) continue
                val idx = nextIndex++
                rewrittenText = rewrittenText.replace(token, "[$idx]")
                val isCurrent = ev.bookId == currentBookId
                val sec = ev.span.section.toInt()
                val sent = ev.span.start.sentence.toInt()
                val later = isCurrent && isWhole && (ev.span.section > here.section || (ev.span.section == here.section && ev.span.start.sentence > here.sentence))
                sourcesMap[idx] = Source(
                    section = sec,
                    sentence = sent,
                    page = if (isCurrent) estimatePage(sec, sent) else null,
                    later = later,
                    evidenceId = ev.evidenceId,
                    startSentence = ev.span.start.sentence.toInt(),
                    startOffset = ev.span.start.offset.toInt(),
                    endSentence = ev.span.end.sentence.toInt(),
                    endOffset = ev.span.end.offset.toInt(),
                    sectionLabel = if (isCurrent) ev.sectionLabel else "《${ev.bookTitle}》· ${ev.sectionLabel}",
                    quoteText = ev.text,
                    bookId = ev.bookId,
                    bookTitle = ev.bookTitle,
                )
            }

            val sentExcerpts = collectedEvidences.mapIndexed { idx, ev ->
                val isCurrent = ev.bookId == currentBookId
                val sec = ev.span.section.toInt()
                val sent = ev.span.start.sentence.toInt()
                SentExcerpt(
                    index = idx + 1,
                    section = sec,
                    sentence = sent,
                    page = if (isCurrent) estimatePage(sec, sent) else null,
                    chapter = "《${ev.bookTitle}》· ${ev.sectionLabel}",
                    text = ev.text,
                    later = false,
                )
            }

            val totalChars = collectedEvidences.sumOf { it.text.length }
            val scopeSummary = t("多书对照（%lld 本）", plan.books.size)
            val ctx = ContextInfo(
                scope = scopeSummary,
                queryKind = "compare",
                excerptCount = sentExcerpts.size,
                excerptChars = totalChars,
                quoteChars = quote?.length ?: 0,
                historyTurns = 0,
                hasGlobalPrompt = !globalPrompt.isNullOrEmpty(),
                inputTokens = totalIn,
                cachedTokens = totalCached,
                outputTokens = totalOut,
                estimated = anyEstimated,
                excerpts = sentExcerpts,
                coveredRanges = plan.books.joinToString(" · ") { "《${it.bookTitle}》(${it.scopeLabel})" },
                toolCallsUsed = toolCallsUsed,
                coverageNote = null,
                strictTextOnly = false,
            )

            return Answer(
                text = rewrittenText,
                sources = sourcesMap,
                label = config.label,
                next = null,
                context = ctx,
                offerWholeOnce = false,
                coverageNote = null,
                strictTextOnly = false,
            )
        }

        private fun coreScope(scope: Scope): CompanionScope = when (scope) {
            Scope.Read -> CompanionScope.READ_ONLY
            Scope.WholeOnce -> CompanionScope.WHOLE_ONCE
            Scope.Whole -> CompanionScope.WHOLE_BOOK
        }

        private fun actionTag(action: CompanionCommand.Action): String? = when (action) {
            CompanionCommand.Action.Recap -> "recap"
            CompanionCommand.Action.Chapter -> "chapter"
            CompanionCommand.Action.Characters -> "characters"
            CompanionCommand.Action.Explain -> "explain"
            CompanionCommand.Action.Quote -> "quote"
            CompanionCommand.Action.Quiz -> "quiz"
            CompanionCommand.Action.Notes -> "notes"
            is CompanionCommand.Action.Custom -> "custom"
            else -> null
        }

        private fun routeTag(route: CompanionRoute): String = when (route) {
            CompanionRoute.DIRECT_SELECTION -> "direct"
            CompanionRoute.CHAPTER_RECAP -> "chapter"
            CompanionRoute.TOOL_LOOP -> "tool"
            CompanionRoute.PLAIN_TEXT_GUIDED -> "plain"
            CompanionRoute.NEED_CLARIFICATION -> "clarify"
        }

        private fun evidenceNumber(id: String): Int? =
            if (id.startsWith("e", ignoreCase = true)) id.drop(1).toIntOrNull() else id.toIntOrNull()

        private fun buildPriorSummaries(turns: List<Turn>): List<CompanionPriorTurn> =
            turns.map { t ->
                val completed = t.answer != null && !t.incomplete && t.failed == null
                val citedSpans = t.answer?.sources?.values?.mapNotNull { it.toTextSpan() }.orEmpty()
                val selSpan = t.anchor?.let { TextSpan(it.section, it.start, it.end) }
                CompanionPriorTurn(
                    turnId = t.turnId ?: t.id,
                    scopeIsWhole = t.scope.isWhole,
                    completed = completed,
                    strictTextOnly = t.strictTextOnly,
                    question = t.question,
                    answer = t.answer?.text ?: "",
                    selectionText = t.quote,
                    selectionSpan = selSpan,
                    citedSpans = citedSpans,
                )
            }

        private val closedThinkRegex = Regex("""(?is)<think>.*?</think>""")
        private val openThinkRegex = Regex("""(?i)<think>""")
        private val trailingBracketRegex = Regex("""\s*\[e?\d*$""", RegexOption.IGNORE_CASE)
        private val citationStripRegex = Regex("""[ \t\u00A0]*\[e?\d+]""", RegexOption.IGNORE_CASE)
        private val citationFindRegex = Regex("""\[e?(\d+)]""", RegexOption.IGNORE_CASE)

        /** Removes `<think>…</think>` blocks from reasoning models, reporting whether an unclosed `<think>` is still streaming. */
        fun stripThinking(raw: String): Pair<String, Boolean> {
            val completed = closedThinkRegex.replace(raw, "")
            val openMatch = openThinkRegex.find(completed)
            if (openMatch != null) {
                return completed.substring(0, openMatch.range.first).trim() to true
            }
            return completed.trim() to false
        }

        private fun isFollowUpLine(line: String): Boolean {
            val t = line.trim()
            return t.startsWith("接着问：") || t.lowercase().startsWith("follow-up:")
        }

        /** Live preview string during SSE streaming: hides `<think>`, hides the trailing `接着问` line,
         *  and trims an incomplete `[e1` or `[1` bracket at the very tail. */
        fun streamingPreview(raw: String): Pair<String, Boolean> {
            val (cleaned, thinking) = stripThinking(raw)
            if (cleaned.isEmpty()) return "" to thinking
            val lines = cleaned.split("\n").toMutableList()
            if (lines.isNotEmpty() && isFollowUpLine(lines.last())) {
                lines.removeAt(lines.lastIndex)
            }
            val body = trailingBracketRegex.replace(lines.joinToString("\n"), "").trim()
            return body to thinking
        }

        private val hrRegex = Regex("""^\s*([-*_])\1{2,}\s*$""")
        private val headingRegex = Regex("""^\s{0,3}#{1,6}\s+(.*)$""")
        private val bulletRegex = Regex("""^\s*[-*•]\s+(.*)$""")
        private val quoteBarRegex = Regex("""^\s*>\s?(.*)$""")
        private val multiNewlineRegex = Regex("""\n{3,}""")
        private val trailingMdTokenRegex = Regex("""(?:\*\*|\*|`|~~)$""")
        private val boldRegex = Regex("""\*\*(.+?)\*\*""")
        private val underscoreBoldRegex = Regex("""__(.+?)__""")
        private val inlineCodeRegex = Regex("""`([^`\n]+)`""")
        private val strikeRegex = Regex("""~~(.+?)~~""")
        private val italicRegex = Regex("""(?<!\*)\*(?!\s)(.+?)(?<!\s)\*(?!\*)""")
        private val prefixCiteRegex = Regex("""^\s?\[e?(\d+)]""", RegexOption.IGNORE_CASE)

        /** Strips `[n]` citation markers and raw Markdown syntax so an answer saved into 想法 or copied
         *  reads cleanly in notes & exports. */
        fun noteText(answerText: String): String {
            val noCites = citationStripRegex.replace(answerText, "")
            val lines = noCites.split("\n").map { rawLine ->
                if (hrRegex.matches(rawLine)) return@map ""
                val line = when {
                    headingRegex.matches(rawLine) -> headingRegex.find(rawLine)!!.groupValues[1]
                    bulletRegex.matches(rawLine) -> "• " + bulletRegex.find(rawLine)!!.groupValues[1]
                    quoteBarRegex.matches(rawLine) -> quoteBarRegex.find(rawLine)!!.groupValues[1]
                    else -> rawLine
                }
                stripInlineMarkdown(line)
            }
            return multiNewlineRegex.replace(lines.joinToString("\n"), "\n\n").trim()
        }

        private fun stripInlineMarkdown(line: String): String {
            var s = boldRegex.replace(line, "$1")
            s = underscoreBoldRegex.replace(s, "$1")
            s = inlineCodeRegex.replace(s, "$1")
            s = strikeRegex.replace(s, "$1")
            s = italicRegex.replace(s, "$1")
            return s
        }

        fun richSegments(rawText: String, streaming: Boolean = false): List<RichSegment> {
            var text = rawText.replace("\r\n", "\n").replace("\r", "\n")
            if (streaming) {
                text = trailingMdTokenRegex.replace(text, "")
            }
            text = multiNewlineRegex.replace(text, "\n\n")
            val lines = text.split("\n")
            val out = ArrayList<RichSegment>()
            lines.forEachIndexed { idx, rawLine ->
                if (idx > 0) out += RichSegment.Newline
                if (hrRegex.matches(rawLine)) return@forEachIndexed
                headingRegex.find(rawLine)?.let { m ->
                    val title = stripInlineMarkdown(m.groupValues[1]).trim()
                    if (title.isNotEmpty()) out += RichSegment.Heading(title)
                    return@forEachIndexed
                }
                val rest = when {
                    bulletRegex.matches(rawLine) -> {
                        out += RichSegment.Bullet
                        bulletRegex.find(rawLine)!!.groupValues[1]
                    }
                    quoteBarRegex.matches(rawLine) -> {
                        out += RichSegment.QuoteBar
                        quoteBarRegex.find(rawLine)!!.groupValues[1]
                    }
                    else -> rawLine
                }
                parseInlineSegments(rest, out)
            }
            return out
        }

        private fun parseInlineSegments(input: String, out: MutableList<RichSegment>) {
            var i = 0
            var plainStart = 0
            fun flushPlain(end: Int) {
                if (plainStart < end) out += RichSegment.Text(input.substring(plainStart, end))
            }
            while (i < input.length) {
                val slice = input.substring(i)
                val cite = prefixCiteRegex.find(slice)
                if (cite != null) {
                    flushPlain(i)
                    cite.groupValues[1].toIntOrNull()?.let { out += RichSegment.Citation(it) }
                    i += cite.value.length
                    plainStart = i
                    continue
                }
                if (slice.startsWith("**")) {
                    val close = input.indexOf("**", startIndex = i + 2)
                    if (close > i + 2) {
                        flushPlain(i)
                        val inner = input.substring(i + 2, close)
                        if (citationFindRegex.containsMatchIn(inner)) {
                            val sub = ArrayList<RichSegment>()
                            parseInlineSegments(inner, sub)
                            for (seg in sub) {
                                out += if (seg is RichSegment.Text) RichSegment.Bold(seg.value) else seg
                            }
                        } else {
                            out += RichSegment.Bold(inner)
                        }
                        i = close + 2
                        plainStart = i
                        continue
                    }
                }
                if (input[i] == '`') {
                    val close = input.indexOf('`', startIndex = i + 1)
                    if (close > i + 1) {
                        flushPlain(i)
                        out += RichSegment.Code(input.substring(i + 1, close))
                        i = close + 1
                        plainStart = i
                        continue
                    }
                }
                if (slice.startsWith("~~")) {
                    val close = input.indexOf("~~", startIndex = i + 2)
                    if (close > i + 2) {
                        flushPlain(i)
                        out += RichSegment.Strike(input.substring(i + 2, close))
                        i = close + 2
                        plainStart = i
                        continue
                    }
                }
                if (input[i] == '*' && !slice.startsWith("**")) {
                    val innerStart = i + 1
                    if (innerStart < input.length && !input[innerStart].isWhitespace()) {
                        val close = input.indexOf('*', startIndex = innerStart)
                        if (close > innerStart && !input[close - 1].isWhitespace()) {
                            val afterClose = close + 1
                            if (afterClose == input.length || input[afterClose] != '*') {
                                flushPlain(i)
                                out += RichSegment.Italic(input.substring(innerStart, close))
                                i = afterClose
                                plainStart = i
                                continue
                            }
                        }
                    }
                }
                i++
            }
            flushPlain(input.length)
        }

        internal fun mergeNote(existing: String?, addition: String): String {
            val old = existing?.trim().orEmpty()
            if (old.isEmpty()) return addition
            if (addition in old) return old
            return "$old\n\n$addition"
        }

        /** Combines user-selected questions and/or Companion answers into one clean thought note. */
        fun composedThought(turns: List<Turn>, picks: Set<MessagePick>): String {
            if (picks.isEmpty()) return ""
            val hasQuestions = turns.any { MessagePick(it.id, MessagePick.Role.Question) in picks && it.question.trim().isNotEmpty() }
            val hasAnswers = turns.any { turn ->
                MessagePick(turn.id, MessagePick.Role.Answer) in picks &&
                    turn.answer?.let { noteText(it.text).isNotEmpty() } == true
            }
            val labelBoth = hasQuestions && hasAnswers
            val blocks = ArrayList<String>()
            for (turn in turns) {
                val lines = ArrayList<String>()
                if (MessagePick(turn.id, MessagePick.Role.Question) in picks) {
                    val q = turn.question.trim()
                    if (q.isNotEmpty()) lines += if (labelBoth) t("问：%@", q) else q
                }
                if (MessagePick(turn.id, MessagePick.Role.Answer) in picks) {
                    val a = turn.answer?.let { noteText(it.text) }.orEmpty()
                    if (a.isNotEmpty()) lines += if (labelBoth) t("答：%@", a) else a
                }
                if (lines.isNotEmpty()) blocks += lines.joinToString("\n")
            }
            return blocks.joinToString("\n\n")
        }
    }
}

/** 用户保存在「设置 · 书伴」里的常用提问、全局 Prompt 与划词默认行为. */
object CompanionPrompts {
    data class Item(
        val id: String,
        val command: String,
        val prompt: String,
        val title: String = "",
    ) {
        val displayTitle: String
            get() {
                val cleanTitle = title.trim()
                if (cleanTitle.isNotEmpty()) return cleanTitle
                val firstLine = prompt.lineSequence().firstOrNull()?.trim() ?: prompt.trim()
                return if (firstLine.length > 24) firstLine.take(24) + "…" else firstLine
            }
    }

    data class SelectionPrompt(
        val question: String,
        val displayTitle: String?,
        val commandAction: CompanionCommand.Action?,
    )

    const val KEY = "companion.customPrompts"
    const val GLOBAL_PROMPT_KEY = "companion.globalPrompt"
    const val SELECTION_ACTION_KEY = "companion.selectionAction"
    const val INCLUDE_NOTES_KEY = "companion.includeNotes"
    const val SELECTION_ACTION_EXPLAIN = "explain"
    const val SELECTION_ACTION_PROMPT_PREFIX = "prompt:"

    const val MAX_COUNT = 8
    /** Generous invisible safety guard so power users can paste long structured prompts freely. */
    const val MAX_LENGTH = 30_000
    const val MAX_TITLE_LENGTH = 30
    const val MAX_COMMAND_LENGTH = 20

    val reservedCommands = setOf(
        "recap", "chapter", "characters", "explain", "quote", "quiz", "notes",
        "read", "whole", "model", "clear", "settings",
    )

    var version by androidx.compose.runtime.mutableIntStateOf(0)
        private set

    val defaults: List<Item>
        get() = listOf(
            Item(id = "default-grammar", command = "grammar", prompt = t("拆解这句语法与长难句")),
            Item(id = "default-baihua", command = "baihua", prompt = t("把这段古文译成现代白话")),
            Item(id = "default-logic", command = "logic", prompt = t("提炼核心论点与逻辑")),
        )

    val items: List<Item>
        get() {
            if (!app.yuyue.design.Prefs.isReady) return defaults
            val raw = app.yuyue.design.Prefs.string(KEY, "")
            if (raw.isNotEmpty()) {
                val arr = runCatching { JSONArray(raw) }.getOrNull()
                if (arr != null) {
                    val parsed = (0 until arr.length()).mapNotNull { idx ->
                        val obj = arr.optJSONObject(idx) ?: return@mapNotNull null
                        Item(
                            id = obj.optString("id", ""),
                            command = obj.optString("command", ""),
                            prompt = obj.optString("prompt", ""),
                            title = obj.optString("title", ""),
                        )
                    }
                    return normalized(parsed)
                }
            }
            return defaults
        }

    val list: List<String> get() = items.map { it.prompt }

    val isDefault: Boolean get() = items == defaults

    var globalPrompt: String
        get() = if (!app.yuyue.design.Prefs.isReady) "" else app.yuyue.design.Prefs.string(GLOBAL_PROMPT_KEY, "").take(MAX_LENGTH)
        set(value) {
            if (!app.yuyue.design.Prefs.isReady) return
            app.yuyue.design.Prefs.set(GLOBAL_PROMPT_KEY, value.trim().take(MAX_LENGTH))
            version++
        }

    var selectionAction: String
        get() = if (!app.yuyue.design.Prefs.isReady) "" else app.yuyue.design.Prefs.string(SELECTION_ACTION_KEY, "")
        set(value) {
            if (!app.yuyue.design.Prefs.isReady) return
            app.yuyue.design.Prefs.set(SELECTION_ACTION_KEY, value.trim())
            version++
        }

    /** Whether 书伴 is allowed to automatically search and read the reader's authorized highlights and thoughts (default: on). */
    var includeNotes: Boolean
        get() = if (!app.yuyue.design.Prefs.isReady) true else app.yuyue.design.Prefs.bool(INCLUDE_NOTES_KEY, true)
        set(value) {
            if (!app.yuyue.design.Prefs.isReady) return
            app.yuyue.design.Prefs.set(INCLUDE_NOTES_KEY, value)
            version++
        }

    fun selectionActionLabel(action: String = selectionAction, items: List<Item> = this.items): String {
        if (action == SELECTION_ACTION_EXPLAIN) return t("一键：结合前文解读")
        if (action.startsWith(SELECTION_ACTION_PROMPT_PREFIX)) {
            val pid = action.removePrefix(SELECTION_ACTION_PROMPT_PREFIX)
            val hit = items.firstOrNull { it.id == pid }
            if (hit != null) return t("一键：/%@ · %@", hit.command, hit.displayTitle)
        }
        return t("先放入输入框（默认）")
    }

    fun resolvedSelectionPrompt(action: String = selectionAction, items: List<Item> = this.items): SelectionPrompt? {
        if (action == SELECTION_ACTION_EXPLAIN) {
            return SelectionPrompt(
                question = t("请结合前文解读这段话。"),
                displayTitle = t("结合前文解读"),
                commandAction = CompanionCommand.Action.Explain,
            )
        }
        if (action.startsWith(SELECTION_ACTION_PROMPT_PREFIX)) {
            val pid = action.removePrefix(SELECTION_ACTION_PROMPT_PREFIX)
            val hit = items.firstOrNull { it.id == pid }
            if (hit != null) {
                return SelectionPrompt(
                    question = hit.prompt,
                    displayTitle = hit.displayTitle,
                    commandAction = CompanionCommand.Action.Custom(hit.prompt),
                )
            }
        }
        return null
    }

    fun sanitizeTitle(raw: String): String =
        (raw.lineSequence().firstOrNull() ?: raw).trim().take(MAX_TITLE_LENGTH)

    fun nextDefaultCommand(existing: List<Item> = items): String {
        val used = reservedCommands + existing.map { it.command.lowercase() }
        var n = 1
        while ("ask$n" in used) n++
        return "ask$n"
    }

    fun sanitizeCommand(
        raw: String,
        fallback: String,
        existing: List<Item> = emptyList(),
        excludingID: String? = null,
    ): String {
        val stripped = raw.trim().trimStart('/', '／').filterNot { it.isWhitespace() }.lowercase()
        val cleanFallback = fallback.trim().trimStart('/', '／').filterNot { it.isWhitespace() }.lowercase()
        val base = (stripped.ifEmpty { cleanFallback.ifEmpty { "ask1" } }).take(MAX_COMMAND_LENGTH)
        val used = reservedCommands + existing.filter { it.id != excludingID }.map { it.command.lowercase() }
        if (base !in used) return base
        var n = 2
        while (true) {
            val suffix = n.toString()
            val candidate = base.take(maxOf(1, MAX_COMMAND_LENGTH - suffix.length)) + suffix
            if (candidate !in used) return candidate
            n++
        }
    }

    fun normalized(rawItems: List<Item>): List<Item> {
        val seenPrompts = HashSet<String>()
        val seenIDs = HashSet<String>()
        val out = ArrayList<Item>()
        for (raw in rawItems) {
            val trimmedPrompt = raw.prompt.trim().take(MAX_LENGTH)
            if (trimmedPrompt.isEmpty() || !seenPrompts.add(trimmedPrompt)) continue
            val cleanID = raw.id.trim()
            val resolvedID = if (cleanID.isEmpty() || !seenIDs.add(cleanID)) UUID.randomUUID().toString() else cleanID
            val fallback = nextDefaultCommand(out)
            val cmd = sanitizeCommand(raw.command, fallback = fallback, existing = out, excludingID = resolvedID)
            val cleanTitle = sanitizeTitle(raw.title)
            out += Item(id = resolvedID, command = cmd, prompt = trimmedPrompt, title = cleanTitle)
            if (out.size >= MAX_COUNT) break
        }
        return out
    }

    fun upserting(item: Item, current: List<Item>): List<Item> {
        val base = normalized(current)
        val trimmedPrompt = item.prompt.trim().take(MAX_LENGTH)
        if (trimmedPrompt.isEmpty()) return base
        val cleanTitle = sanitizeTitle(item.title)
        val idx = base.indexOfFirst { it.id == item.id }
        if (idx >= 0) {
            if (base.withIndex().any { it.index != idx && it.value.prompt == trimmedPrompt }) return base
            val copy = base.toMutableList()
            val cmd = sanitizeCommand(item.command, fallback = copy[idx].command, existing = copy, excludingID = item.id)
            copy[idx] = Item(id = item.id, command = cmd, prompt = trimmedPrompt, title = cleanTitle)
            return copy
        }
        if (base.size >= MAX_COUNT || base.any { it.prompt == trimmedPrompt }) return base
        val resolvedID = item.id.trim().ifEmpty { UUID.randomUUID().toString() }
        val fallback = nextDefaultCommand(base)
        val cmd = sanitizeCommand(item.command, fallback = fallback, existing = base, excludingID = resolvedID)
        return base + Item(id = resolvedID, command = cmd, prompt = trimmedPrompt, title = cleanTitle)
    }

    fun removing(id: String, current: List<Item>): List<Item> =
        normalized(current).filter { it.id != id }

    fun upsert(item: Item) {
        val cur = items
        val next = upserting(item, cur)
        if (next == cur && app.yuyue.design.Prefs.string(KEY, "").isNotEmpty()) return
        save(next)
    }

    fun remove(id: String) {
        val cur = items
        val next = removing(id, cur)
        if (next == cur && app.yuyue.design.Prefs.string(KEY, "").isNotEmpty()) return
        if (selectionAction == SELECTION_ACTION_PROMPT_PREFIX + id) {
            app.yuyue.design.Prefs.set(SELECTION_ACTION_KEY, "")
        }
        save(next)
    }

    fun resetDefaults() {
        if (!app.yuyue.design.Prefs.isReady) return
        app.yuyue.design.Prefs.set(KEY, "")
        if (selectionAction.startsWith(SELECTION_ACTION_PROMPT_PREFIX)) {
            val pid = selectionAction.removePrefix(SELECTION_ACTION_PROMPT_PREFIX)
            if (defaults.none { it.id == pid }) {
                app.yuyue.design.Prefs.set(SELECTION_ACTION_KEY, "")
            }
        }
        version++
    }

    private fun save(next: List<Item>) {
        if (!app.yuyue.design.Prefs.isReady) return
        val arr = JSONArray()
        for (item in normalized(next)) {
            arr.put(
                JSONObject()
                    .put("id", item.id)
                    .put("command", item.command)
                    .put("prompt", item.prompt)
                    .put("title", item.title),
            )
        }
        app.yuyue.design.Prefs.set(KEY, arr.toString())
        version++
    }

    fun suggestions(
        hasQuote: Boolean,
        followUps: List<String>?,
        quoteDefaults: List<String>,
        startDefaults: List<String>,
        custom: List<String> = list,
    ): List<String> {
        val (primary, secondary) = when {
            hasQuote -> custom to quoteDefaults
            !followUps.isNullOrEmpty() -> followUps to custom
            else -> custom to startDefaults
        }
        val seen = LinkedHashSet<String>()
        for (s in primary + secondary) {
            if (s.isNotEmpty()) seen.add(s)
        }
        return seen.toList()
    }
}

/** Slash commands (`/recap`, `/chapter`, `/clear`, …) aligned 1:1 with Apple's `CompanionCommand`. */
data class CompanionCommand(
    val id: String,
    val name: String,
    val title: String,
    val subtitle: String,
    val icon: ImageVector,
    val category: Category,
    val action: Action,
    val takesArgument: Boolean,
    val keywords: List<String>,
) {
    enum class Category { Ask, Control }

    sealed interface Action {
        data object Recap : Action
        data object Chapter : Action
        data object Characters : Action
        data object Explain : Action
        data object Quote : Action
        data object Quiz : Action
        data object Notes : Action
        data class Custom(val prompt: String) : Action
        data class Scope(val scope: BookCompanion.Scope) : Action
        data object Model : Action
        data object Clear : Action
        data object Settings : Action
    }

    data class Parsed(val command: CompanionCommand, val argument: String)

    val slashName: String get() = "/$name"

    fun question(argument: String, hasQuote: Boolean, chapterTitle: String?): String? {
        val arg = argument.trim()
        return when (action) {
            Action.Recap -> if (arg.isNotEmpty()) t("帮我回顾一下目前为止关于「%@」的情节。", arg) else t("帮我回顾一下目前为止发生了什么？")
            Action.Chapter -> when {
                arg.isNotEmpty() -> t("结合「%@」，总结一下这一章讲了什么？", arg)
                !chapterTitle.isNullOrEmpty() -> t("总结一下「%@」这一章讲了什么？", chapterTitle)
                else -> t("总结一下这一章讲了什么？")
            }
            Action.Characters -> if (arg.isNotEmpty()) t("介绍一下「%@」是谁，以及和其他人物的关系。", arg) else t("梳理一下目前出场的主要人物和他们之间的关系。")
            Action.Explain -> when {
                arg.isNotEmpty() -> t("解释一下「%@」在书里的意思和作用。", arg)
                hasQuote -> t("这句是什么意思？结合上下文解释一下。")
                else -> t("结合上下文，解释一下当前这一段的意思和用意。")
            }
            Action.Quote -> if (arg.isNotEmpty()) t("从已读内容里挑几句和「%@」相关的精彩句子，并标出出处。", arg) else t("从目前读过的内容里，挑两三句值得回味的句子并简短点评。")
            Action.Quiz -> if (arg.isNotEmpty()) t("围绕「%@」，根据我已读的内容出两道思考题考考我。", arg) else t("根据我目前读过的内容，出两道有意思的思考题考考我。")
            Action.Notes -> if (arg.isNotEmpty()) t("结合我在本书里写过的想法与划线，帮我梳理与「%@」相关的内容，并对照书中原文点评。", arg) else t("帮我检索并梳理我在本书已读范围内写过的想法与划线，提炼重点并对照原文给出延伸思考。")
            is Action.Custom -> if (arg.isEmpty()) action.prompt else "${action.prompt}\n$arg"
            is Action.Scope, Action.Model, Action.Clear, Action.Settings -> null
        }
    }

    companion object {
        val all: List<CompanionCommand>
            get() = listOf(
                CompanionCommand(
                    id = "recap", name = "recap",
                    title = t("回顾前情"), subtitle = t("梳理目前为止发生了什么"),
                    icon = Icons.clockwise, category = Category.Ask, action = Action.Recap,
                    takesArgument = true, keywords = listOf("前情", "回顾", "剧情", "摘要", "summary", "previously"),
                ),
                CompanionCommand(
                    id = "chapter", name = "chapter",
                    title = t("总结本章"), subtitle = t("概括当前章节的主要内容"),
                    icon = Icons.docText, category = Category.Ask, action = Action.Chapter,
                    takesArgument = true, keywords = listOf("本章", "章节", "总结", "这一章", "summary"),
                ),
                CompanionCommand(
                    id = "characters", name = "characters",
                    title = t("人物关系"), subtitle = t("梳理已出场人物与关系"),
                    icon = Icons.personTwo, category = Category.Ask, action = Action.Characters,
                    takesArgument = true, keywords = listOf("人物", "角色", "关系", "谁", "who", "cast"),
                ),
                CompanionCommand(
                    id = "explain", name = "explain",
                    title = t("解释含义"), subtitle = t("解读选中句子或当前段落"),
                    icon = Icons.docSearch, category = Category.Ask, action = Action.Explain,
                    takesArgument = true, keywords = listOf("解释", "解析", "意思", "含义", "meaning"),
                ),
                CompanionCommand(
                    id = "quote", name = "quote",
                    title = t("挑出金句"), subtitle = t("从已读内容里找几句值得回味的话"),
                    icon = Icons.quote, category = Category.Ask, action = Action.Quote,
                    takesArgument = true, keywords = listOf("金句", "摘录", "名句", "句子", "highlight"),
                ),
                CompanionCommand(
                    id = "quiz", name = "quiz",
                    title = t("考考我"), subtitle = t("根据已读内容出两道思考题"),
                    icon = Icons.textBubble, category = Category.Ask, action = Action.Quiz,
                    takesArgument = true, keywords = listOf("考考我", "测验", "提问", "思考", "test"),
                ),
                CompanionCommand(
                    id = "notes", name = "notes",
                    title = t("我的想法"), subtitle = t("检索并梳理我在本书写过的想法与划线"),
                    icon = Icons.pencilLine, category = Category.Ask, action = Action.Notes,
                    takesArgument = true, keywords = listOf("想法", "笔记", "批注", "划线", "notes", "thoughts", "annotations"),
                ),
            ) + customCommands(CompanionPrompts.items) + listOf(
                CompanionCommand(
                    id = "read", name = "read",
                    title = t("仅限已读"), subtitle = t("切回不剧透模式"),
                    icon = Icons.eyeSlash, category = Category.Control, action = Action.Scope(BookCompanion.Scope.Read),
                    takesArgument = true, keywords = listOf("已读", "不剧透", "防剧透", "spoiler"),
                ),
                CompanionCommand(
                    id = "whole", name = "whole",
                    title = t("全书范围"), subtitle = t("检索整本书（可能剧透）"),
                    icon = Icons.book, category = Category.Control, action = Action.Scope(BookCompanion.Scope.Whole),
                    takesArgument = true, keywords = listOf("全书", "剧透", "整本", "all"),
                ),
                CompanionCommand(
                    id = "model", name = "model",
                    title = t("切换模型"), subtitle = t("打开模型与服务商选择"),
                    icon = Icons.sparkles, category = Category.Control, action = Action.Model,
                    takesArgument = false, keywords = listOf("模型", "服务商", "切换", "provider"),
                ),
                CompanionCommand(
                    id = "clear", name = "clear",
                    title = t("清空对话"), subtitle = t("清除当前这本书的对话记录"),
                    icon = Icons.delete, category = Category.Control, action = Action.Clear,
                    takesArgument = false, keywords = listOf("清空", "新对话", "清除", "重置", "reset", "new"),
                ),
                CompanionCommand(
                    id = "settings", name = "settings",
                    title = t("书伴设置"), subtitle = t("配置服务商与 API 密钥"),
                    icon = Icons.settings, category = Category.Control, action = Action.Settings,
                    takesArgument = false, keywords = listOf("设置", "配置", "key", "api"),
                ),
            )

        fun customCommands(items: List<CompanionPrompts.Item>): List<CompanionCommand> =
            items.map { item ->
                val hasTitle = item.title.trim().isNotEmpty()
                val preview = (item.prompt.lineSequence().firstOrNull() ?: item.prompt).trim().take(48)
                CompanionCommand(
                    id = "custom-${item.id}",
                    name = item.command,
                    title = item.displayTitle,
                    subtitle = if (hasTitle) preview else t("常用提问"),
                    icon = Icons.textBubble,
                    category = Category.Ask,
                    action = Action.Custom(item.prompt),
                    takesArgument = true,
                    keywords = listOf("常用", "自定义", "custom", "prompt", item.displayTitle, preview),
                )
            }

        fun slashQuery(draft: String): String? {
            val first = draft.firstOrNull() ?: return null
            if (first != '/' && first != '／') return null
            val rest = draft.substring(1)
            if (rest.any { it.isWhitespace() }) return null
            return rest
        }

        fun matching(query: String, commands: List<CompanionCommand> = all): List<CompanionCommand> {
            val q = query.trim().lowercase()
            if (q.isEmpty()) return commands
            return commands.mapNotNull { cmd ->
                val score = when {
                    cmd.name.startsWith(q) -> 0
                    cmd.title.lowercase().startsWith(q) -> 1
                    cmd.keywords.any { it.lowercase().startsWith(q) } -> 2
                    q in cmd.name || q in cmd.title.lowercase() || cmd.keywords.any { q in it.lowercase() } || q in cmd.subtitle.lowercase() -> 3
                    else -> return@mapNotNull null
                }
                score to cmd
            }.sortedBy { it.first }.map { it.second }
        }

        fun parse(draft: String, commands: List<CompanionCommand> = all): Parsed? {
            val trimmed = draft.trim()
            val first = trimmed.firstOrNull() ?: return null
            if (first != '/' && first != '／') return null
            val body = trimmed.substring(1)
            val splitIdx = body.indexOfFirst { it.isWhitespace() }.let { if (it < 0) body.length else it }
            val token = body.substring(0, splitIdx).lowercase()
            if (token.isEmpty()) return null
            val arg = body.substring(splitIdx).trim()
            val cmd = commands.firstOrNull { it.name == token || it.title.lowercase() == token } ?: return null
            return Parsed(cmd, arg)
        }
    }
}

/** Parses inline `@` / `＠` book mention queries in 书伴's composer and ranks shelf books,
 *  aligned 1:1 with Apple's `CompanionMention` and Windows' `CompanionMention`. */
object CompanionMention {
    data class Match(val start: Int, val end: Int, val query: String)

    private val leadingBoundaries = setOf(
        '，', '。', '、', '；', '：', ',', '.', '!', '?', '(', '（', '【', '「', '『',
    )

    /** Detects an active `@query` (or full-width `＠query`) ending at `cursor` (or end of `draft`). */
    fun activeQuery(draft: String, cursor: Int = draft.length): Match? {
        val caret = cursor.coerceIn(0, draft.length)
        var idx = caret
        while (idx > 0) {
            val prev = idx - 1
            val ch = draft[prev]
            if (ch == '@' || ch == '＠') {
                val validBoundary = prev == 0 || draft[prev - 1].isWhitespace() || draft[prev - 1] in leadingBoundaries
                if (!validBoundary) return null
                return Match(start = prev, end = caret, query = draft.substring(prev + 1, caret))
            }
            if (ch.isWhitespace()) return null
            idx = prev
        }
        return null
    }

    /** Removes the `@query` token from `draft` and returns the updated draft + caret offset. */
    fun removing(match: Match, draft: String): Pair<String, Int> {
        val start = match.start.coerceIn(0, draft.length)
        val end = match.end.coerceIn(start, draft.length)
        val prefix = draft.substring(0, start)
        val suffix = draft.substring(end)
        return (prefix + suffix) to start
    }

    /** Filters readable books by title or author, placing the current book first, then reading books. */
    fun matching(query: String, books: List<BookSummary>, currentBookId: String): List<BookSummary> {
        val readable = books.filter { it.format != BookFormat.PODCAST && it.format != BookFormat.AUDIO && !it.record }
        val q = query.trim().lowercase()
        val filtered = readable.filter { book ->
            if (q.isEmpty()) true
            else q in book.title.lowercase() || book.authors.any { q in it.lowercase() }
        }
        val current = ArrayList<BookSummary>()
        val reading = ArrayList<BookSummary>()
        val others = ArrayList<BookSummary>()
        for (book in filtered) {
            when {
                book.id == currentBookId -> current += book
                book.status == ReadingStatus.READING -> reading += book
                else -> others += book
            }
        }
        return current + reading + others
    }
}
