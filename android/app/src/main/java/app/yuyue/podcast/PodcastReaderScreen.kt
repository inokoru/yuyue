package app.yuyue.podcast

import android.Manifest
import android.net.Uri
import androidx.activity.compose.BackHandler
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.navigationBars
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.statusBars
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.windowInsetsPadding
import androidx.compose.foundation.selection.selectable
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.Slider
import androidx.compose.material3.SliderDefaults
import androidx.compose.material3.Text
import androidx.compose.material3.rememberModalBottomSheetState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import app.yuyue.design.Icons
import app.yuyue.design.Prefs
import app.yuyue.design.SyncDialogSystemBars
import app.yuyue.design.YY
import app.yuyue.design.YYSheetDragHandle
import app.yuyue.design.YYSlider
import app.yuyue.design.pressable
import app.yuyue.library.Library
import app.yuyue.reader.ColorSwatchStrip
import app.yuyue.reader.FontShelf
import app.yuyue.reader.MediaMarksStore
import app.yuyue.reader.MediaReaderController
import app.yuyue.reader.MediaReaderMark
import app.yuyue.reader.PaperAppearance
import app.yuyue.reader.Papers
import app.yuyue.reader.ReadHighlightPreviewCard
import app.yuyue.reader.ReadHighlightStyleRow
import app.yuyue.reader.SHADOWING_FEATURE_ENABLED
import app.yuyue.reader.ShadowingPosition
import app.yuyue.reader.ShadowingPracticeItem
import app.yuyue.reader.ShadowingPracticeMode
import app.yuyue.reader.ShadowingPracticeRequest
import app.yuyue.reader.ShadowingPracticeSheet
import app.yuyue.reader.ShadowingTextSplitter
import app.yuyue.reader.ShadowingTtsPlayer
import app.yuyue.reader.ShadowingWordInfo
import app.yuyue.reader.StepModeCapsule
import app.yuyue.reader.TextPoint
import app.yuyue.reader.TextSelection
import app.yuyue.reader.detail
import app.yuyue.reader.readHighlightPreviewColors
import app.yuyue.reader.swatchLabel
import app.yuyue.reader.title
import app.yuyue.reader.tokens
import app.yuyue.t
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import uniffi.yuyue_core.MagazineSentence
import uniffi.yuyue_core.Paper
import uniffi.yuyue_core.PodcastEdition
import uniffi.yuyue_core.PodcastInterrupt
import uniffi.yuyue_core.PodcastIssue
import uniffi.yuyue_core.PodcastTrack
import uniffi.yuyue_core.Position
import uniffi.yuyue_core.ReadHighlightStyle
import uniffi.yuyue_core.ReaderSettings
import uniffi.yuyue_core.StepControlInput
import uniffi.yuyue_core.colorPalette
import kotlin.math.abs
import kotlin.math.max
import kotlin.math.roundToInt

/**
 * Full-screen Audio-Magazine Episode Reader ("访谈书页"):
 * Powered by unified `MediaReaderWebHost` (`MediaReaderKind.Podcast` 清透访谈录 · 柔和声部标)
 * alongside the `只听` cover stage, preserving edition/track switch, blind listen, filler clean,
 * audio focus, shadowing practice, voice interrupt/cut-in, book citations, clips/voices drawer,
 * shared `Aa` typography, `回声条`, instant search, bilingual translation, word lookup, and companion.
 */
@OptIn(ExperimentalLayoutApi::class, ExperimentalMaterial3Api::class)
@Composable
fun PodcastReaderScreen(
    library: Library,
    issueID: String,
    onClose: () -> Unit,
) {
    val context = LocalContext.current
    val hub = library.podcastHub
    val scope = rememberCoroutineScope()

    val issue = hub.issue(issueID)
    if (issue == null) {
        Box(Modifier.fillMaxSize().background(YY.c.bg), contentAlignment = Alignment.Center) {
            Column(horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(12.dp)) {
                Icon(Icons.headphones, null, tint = YY.c.t3, modifier = Modifier.size(36.dp))
                Text(t("该期节目已不存在或已被移除"), fontSize = 14.sp, color = YY.c.t2)
                PodcastPaperPill(t("返回收听台"), onClick = onClose)
            }
        }
        return
    }

    val controller = remember(issueID) {
        MediaReaderController(
            context = context,
            core = library.core,
            audioFocusKey = "podcast.audioFocus",
            defaultAudioFocus = true,
            topInset = 14.0,
            bottomInset = 88.0,
        )
    }

    var edition by remember(issueID) { mutableStateOf(issue.edition) }
    var track by remember(issueID) { mutableStateOf(issue.track) }
    var coverOnly by remember(issueID) { mutableStateOf(false) }
    var clipFlash by remember { mutableStateOf(false) }
    var drawerTab by remember { mutableStateOf<PodcastDrawerTab?>(null) }
    var listenSheetOpen by remember { mutableStateOf(false) }
    var typesetShown by remember { mutableStateOf(false) }
    var companionShown by remember { mutableStateOf(false) }
    var companionQuote by remember { mutableStateOf<String?>(null) }
    var thoughtSelection by remember { mutableStateOf<TextSelection?>(null) }
    var editingMark by remember { mutableStateOf<MediaReaderMark?>(null) }
    var podcastMarks by remember(issueID) {
        mutableStateOf(MediaMarksStore.load(podcastMarksFile(library, issueID)))
    }

    var interrupting by remember { mutableStateOf(false) }
    var interruptQuestion by remember { mutableStateOf("") }
    var sendingInterrupt by remember { mutableStateOf(false) }
    var latestInterruptReply by remember { mutableStateOf<PodcastInterrupt?>(null) }

    var shadowingRequest by remember(issueID) { mutableStateOf<ShadowingPracticeRequest?>(null) }
    var shadowingClipJob by remember(issueID) { mutableStateOf<kotlinx.coroutines.Job?>(null) }
    var shadowingSavedRate by remember(issueID) { mutableStateOf<Float?>(null) }
    val shadowingWordPlayer = remember(issueID) { ShadowingTtsPlayer(context) }
    val shadowing = shadowingRequest != null

    fun showToast(msg: String) {
        if (msg.isNotBlank()) library.note(Library.Toast.Icon.Check, msg, "")
    }

    fun saveMarks(next: List<MediaReaderMark>) {
        podcastMarks = next
        controller.syncMarks(next)
        MediaMarksStore.save(podcastMarksFile(library, issue.id), next)
    }

    fun stopPodcastShadowingPlayback() {
        val wasShadowingAudio = shadowingClipJob != null || shadowingSavedRate != null
        shadowingClipJob?.cancel()
        shadowingClipJob = null
        shadowingWordPlayer.stop()
        shadowingSavedRate?.let { saved ->
            shadowingSavedRate = null
            hub.setPlaybackRate(saved)
        }
        if (wasShadowingAudio && hub.isPlaying) hub.pause()
    }

    fun openPodcastShadowing(targetIssue: PodcastIssue, sentences: List<MagazineSentence>) {
        if (sentences.isEmpty()) return
        if (interrupting || hub.isDucked || hub.isListeningInterrupt || hub.isSpeakingInterruptReply) {
            interrupting = false
            latestInterruptReply = null
            hub.clearInterruptAudioState()
        }
        hub.pause()
        val activeId = hub.activeSentence(targetIssue.id)?.id
        val startIdx = sentences.indexOfFirst { it.id == activeId }.coerceAtLeast(0)
        val byId = sentences.associateBy { it.id }
        val items = sentences.map { s ->
            val sub = listOfNotNull(
                PodcastFormat.clock(s.t0),
                s.speaker?.trim()?.takeIf { it.isNotEmpty() },
            ).joinToString(" · ")
            ShadowingPracticeItem(
                id = s.id,
                text = s.textOrig,
                durationSec = (s.t1 - s.t0).coerceAtLeast(0.0),
                subtitle = sub,
                translation = s.textTrans,
            )
        }
        shadowingRequest = ShadowingPracticeRequest(
            mode = ShadowingPracticeMode.Stream,
            items = items,
            initialIndex = startIdx,
            fullText = items[startIdx].text,
            language = targetIssue.language,
            dataDir = library.dataDir,
            onPlayOriginal = { item, rate, isWordDrill, progress, onFinish ->
                shadowingClipJob?.cancel()
                shadowingClipJob = null
                shadowingWordPlayer.stop()
                if (isWordDrill) {
                    if (hub.isPlaying) hub.pause()
                    val lang = ShadowingTextSplitter.effectiveLanguage(targetIssue.language, item.text)
                    shadowingWordPlayer.speak(item.text, lang, rate, progress, onFinish)
                } else {
                    val seg = byId[item.id]
                    if (seg == null) {
                        onFinish(false)
                    } else {
                        if (shadowingSavedRate == null) shadowingSavedRate = hub.rate
                        hub.setPlaybackRate(rate)
                        hub.jumpToSentence(targetIssue, seg, seg.t0)
                        val expectedMs = (((seg.t1 - seg.t0).coerceAtLeast(0.35) / rate.coerceAtLeast(0.5f)) * 1000.0).toLong()
                        val maxWaitMs = maxOf(expectedMs + 12_000L, expectedMs * 3L)
                        val deadline = android.os.SystemClock.elapsedRealtime() + maxWaitMs
                        shadowingClipJob = scope.launch {
                            var completed = false
                            try {
                                var sawNearStart = false
                                while (android.os.SystemClock.elapsedRealtime() < deadline) {
                                    val pos = hub.currentTime
                                    if (pos >= seg.t0 - 0.5 && pos <= seg.t1 + 0.5) sawNearStart = true
                                    if (seg.t1 > seg.t0 && pos in seg.t0..seg.t1) {
                                        progress(ShadowingPosition.Fraction((pos - seg.t0) / (seg.t1 - seg.t0)))
                                    }
                                    if (sawNearStart && pos >= seg.t1 - 0.04) {
                                        completed = true
                                        break
                                    }
                                    if (!hub.isPlaying && sawNearStart && pos > seg.t0 + 0.1) break
                                    delay(45L)
                                }
                                if (hub.isPlaying) hub.pause()
                            } finally {
                                shadowingSavedRate?.let { saved ->
                                    shadowingSavedRate = null
                                    hub.setPlaybackRate(saved)
                                }
                                if (shadowingClipJob === coroutineContext[kotlinx.coroutines.Job]) {
                                    shadowingClipJob = null
                                }
                            }
                            onFinish(completed)
                        }
                    }
                }
            },
            onStopOriginal = ::stopPodcastShadowingPlayback,
            onLookupWord = { word ->
                val clean = ShadowingTextSplitter.cleanLookupToken(word)
                if (clean.isEmpty()) null
                else runCatching { library.core.lookUp(clean) }.getOrNull()?.let {
                    ShadowingWordInfo(meaning = it.summary)
                }
            },
        )
    }

    DisposableEffect(issueID, controller) {
        onDispose {
            controller.destroy()
            stopPodcastShadowingPlayback()
            shadowingWordPlayer.release()
            hub.stopVoiceInterrupt()
            hub.stopSpeakingInterruptAnswer()
        }
    }

    var stepGuideSeen by remember { mutableStateOf(Prefs.bool("listen.stepGuideSeen", false)) }
    var stepCapsuleX by remember { mutableFloatStateOf(Prefs.float("listen.stepCapsuleX", 1f)) }
    val paper = controller.paperTokens

    var autoCheckPending by remember(issueID) { mutableStateOf(true) }
    val transcriberIdle = hub.isTranscribingIssueID == null
    LaunchedEffect(issueID, transcriberIdle) {
        autoCheckPending = true
        try {
            hub.ensureTranscriptIfNeeded(issue)
        } finally {
            autoCheckPending = false
        }
    }

    val subtitleLauncher = rememberLauncherForActivityResult(ActivityResultContracts.OpenDocument()) { uri: Uri? ->
        if (uri != null) {
            scope.launch {
                val count = hub.importSubtitle(issue.id, uri)
                if (count > 0) {
                    showToast(t("已导入字幕（共 %lld 句），支持逐字逐行跟读", count))
                } else if (hub.lastNotice != null) {
                    showToast(hub.lastNotice!!)
                }
            }
        }
    }

    val micPermissionLauncher = rememberLauncherForActivityResult(ActivityResultContracts.RequestPermission()) { granted ->
        if (granted) {
            hub.startVoiceInterrupt { partial -> interruptQuestion = partial }
        } else {
            showToast(t("需要麦克风权限才能语音插话，你也可以直接打字提问"))
        }
    }

    fun closeInterrupt(rewind: Boolean = true) {
        interrupting = false
        latestInterruptReply = null
        hub.endInterruptSession(rewindOnResume = rewind)
    }

    val allSentences = hub.sentences(issueID)
    val highlightIDs = hub.highlightSet(issueID)
    val supportsTrack = hub.supportsTrackSwitch(issue)
    val isActiveIssue = hub.activeIssueID == issueID

    val shownSentences = remember(allSentences, edition, highlightIDs) {
        if (edition == PodcastEdition.HIGHLIGHTS && highlightIDs.isNotEmpty()) {
            allSentences.filter { it.id in highlightIDs }
        } else {
            allSentences
        }
    }
    val spokenSentences = remember(shownSentences) {
        shownSentences.filter { it.skipReason == null }
    }

    val currentActiveSentenceID = remember(isActiveIssue, hub.activeSentenceID, spokenSentences, issue.positionSec) {
        if (isActiveIssue && hub.activeSentenceID != null) {
            hub.activeSentenceID
        } else {
            val pos = issue.positionSec
            spokenSentences.firstOrNull { pos >= it.t0 && pos <= it.t1 }?.id
                ?: spokenSentences.lastOrNull { pos >= it.t0 }?.id
                ?: spokenSentences.firstOrNull()?.id
        }
    }

    LaunchedEffect(PaperAppearance.version, Papers.version, FontShelf.version) {
        controller.syncAppearance()
    }
    LaunchedEffect(issue.id, shownSentences, track, edition, supportsTrack) {
        controller.vocabBookId = issue.bookIds.firstOrNull() ?: "podcast:${issue.id}"
        val doc = buildPodcastMediaDocument(issue, shownSentences, track, edition, supportsTrack)
        controller.syncDocument(doc)
        controller.syncMarks(podcastMarks)
    }
    LaunchedEffect(controller, issue.id, spokenSentences, podcastMarks) {
        controller.onSeekSentence = { idx ->
            spokenSentences.getOrNull(idx)?.let { s ->
                hub.jumpToSentence(issue, s, s.t0)
            }
        }
        controller.onSaveMark = { sel, style, note ->
            val (created, next) = savePodcastHighlightAndClip(library, issue, spokenSentences, podcastMarks, sel, style, note)
            podcastMarks = next
            controller.syncMarks(next)
            showToast(t("已划线并绑定原声片段"))
            created
        }
        controller.onThoughtSelection = { sel -> thoughtSelection = sel }
        controller.onUpdateMarkStyle = { mark, style ->
            saveMarks(podcastMarks.map { if (it.id == mark.id) it.copy(style = style) else it })
        }
        controller.onUpdateMarkNote = { mark, note ->
            val cleaned = note?.trim()?.takeIf { it.isNotEmpty() }
            saveMarks(podcastMarks.map { if (it.id == mark.id) it.copy(note = cleaned) else it })
        }
        controller.onUpdateMarkRange = { mark, st, en, txt ->
            val s0 = spokenSentences.getOrNull(st.sentence.toInt())
            val s1 = spokenSentences.getOrNull(en.sentence.toInt())
            saveMarks(
                podcastMarks.map {
                    if (it.id == mark.id) {
                        it.copy(start = st, end = en, text = txt, startSec = s0?.t0 ?: it.startSec, endSec = s1?.t1 ?: it.endSec)
                    } else it
                },
            )
        }
        controller.onDeleteMark = { mark ->
            saveMarks(podcastMarks.filterNot { it.id == mark.id })
        }
        controller.onOpenCompanion = { q ->
            companionQuote = q
            companionShown = true
        }
        controller.onVocabChanged = { library.notesChanged() }
        controller.onToast = ::showToast
    }

    // Let PredictiveBackSurface handle edge-swipe return when no inline reader overlay is active.
    val hasInlineBackOverlay = controller.lookup != null ||
        controller.sentenceTranslation != null ||
        controller.selection != null ||
        controller.openMark != null ||
        controller.searchShown ||
        shadowing ||
        drawerTab != null ||
        interrupting
    BackHandler(enabled = hasInlineBackOverlay) {
        when {
            controller.lookup != null -> controller.closeLookup()
            controller.sentenceTranslation != null -> controller.sentenceTranslation = null
            controller.selection != null || controller.openMark != null -> controller.dismissCards()
            controller.searchShown -> controller.closeSearch()
            shadowing -> {
                stopPodcastShadowingPlayback()
                shadowingRequest = null
            }
            drawerTab != null -> drawerTab = null
            interrupting -> closeInterrupt()
        }
    }

    if (!coverOnly && spokenSentences.isNotEmpty()) {
        PodcastPlaybackBridge(hub, issue, controller, spokenSentences, currentActiveSentenceID)
    }

    Box(Modifier.fillMaxSize().background(YY.c.bg)) {
        Column(Modifier.fillMaxSize()) {
            Column(
                modifier = Modifier
                    .fillMaxWidth()
                    .background(YY.c.bg)
                    .windowInsetsPadding(WindowInsets.statusBars),
            ) {
                PodcastReaderTopBar(
                    issue = issue,
                    hub = hub,
                    controller = controller,
                    edition = edition,
                    hasHighlights = highlightIDs.isNotEmpty(),
                    hasSentences = spokenSentences.isNotEmpty(),
                    coverOnly = coverOnly,
                    onToggleCoverOnly = { coverOnly = it },
                    onToggleEdition = {
                        val next = if (edition == PodcastEdition.FULL) PodcastEdition.HIGHLIGHTS else PodcastEdition.FULL
                        edition = next
                        hub.setViewMode(issue.id, next, track)
                    },
                    onToggleSearch = {
                        if (controller.searchShown) controller.closeSearch() else controller.searchShown = true
                    },
                    onToggleBilingual = { controller.toggleBilingual() },
                    onOpenTypeset = { typesetShown = true },
                    onOpenCompanion = {
                        companionQuote = null
                        companionShown = true
                    },
                    onTranscribeNow = {
                        scope.launch {
                            hub.transcribeOnDevice(issue.id)
                            hub.lastNotice?.let(::showToast)
                        }
                    },
                    onFetchRemoteTranscript = {
                        scope.launch {
                            hub.fetchRemoteTranscript(issue.id, issue.transcriptUrl!!, issue.transcriptMime ?: issue.transcriptUrl!!)
                            hub.lastNotice?.let(::showToast)
                        }
                    },
                    onImportSubtitle = { subtitleLauncher.launch(arrayOf("*/*")) },
                    onCancelTranscribe = {
                        hub.cancelTranscription()
                        showToast(t("已取消生成字幕"))
                    },
                    onOpenDrawer = { drawerTab = PodcastDrawerTab.Clips },
                    onMessage = ::showToast,
                    onClose = onClose,
                )

                HorizontalDivider(color = YY.c.line, thickness = 0.5.dp)

                if (supportsTrack || spokenSentences.isEmpty() || issue.studioKind != null || (!coverOnly && spokenSentences.isNotEmpty())) {
                    PodcastSubBar(
                        issue = issue,
                        hub = hub,
                        controller = controller,
                        track = track,
                        supportsTrack = supportsTrack,
                        hasSentences = spokenSentences.isNotEmpty(),
                        onPickTrack = { newTrack ->
                            track = newTrack
                            controller.closeLookup()
                            hub.setViewMode(issue.id, edition, newTrack)
                            hub.issue(issue.id)?.let { hub.setTrack(newTrack, it) }
                            showToast(t("同句无缝切换：%@", PodcastFormat.trackLabel(newTrack, issue.language)))
                        },
                    )
                }
            }

            if (coverOnly) {
                PodcastCoverStage(
                    issue = issue,
                    hub = hub,
                    spoken = spokenSentences,
                    activeSentenceID = currentActiveSentenceID,
                    onSwitchToPaper = { coverOnly = false },
                    modifier = Modifier.weight(1f).fillMaxWidth(),
                )
            } else {
                PodcastPaperStage(
                    library = library,
                    issue = issue,
                    controller = controller,
                    spoken = spokenSentences,
                    autoCheckPending = autoCheckPending,
                    onImportSubtitle = { subtitleLauncher.launch(arrayOf("*/*")) },
                    onOpenThoughtForSelection = { sel -> thoughtSelection = sel },
                    onOpenThoughtForMark = { om -> editingMark = om.mark },
                    onOpenCompanion = { q ->
                        companionQuote = q
                        companionShown = true
                    },
                    onOpenBook = { bookId, bookTitle, sec, sen ->
                        val book = library.book(bookId)
                        if (book != null && book.available) {
                            onClose()
                            library.open(bookId, Position(sec ?: 0u, sen ?: 0u))
                        } else {
                            showToast(t("原书《%@》不在当前设备书架上", bookTitle))
                        }
                    },
                    onNotice = ::showToast,
                    modifier = Modifier.weight(1f).fillMaxWidth(),
                )
            }

            PodcastReaderPlayerDock(
                library = library,
                issue = issue,
                hasSentences = spokenSentences.isNotEmpty(),
                blindBlur = controller.blindBlur,
                onOpenListenSheet = { listenSheetOpen = true },
                clipFlash = clipFlash,
                onClipCurrentMoment = {
                    scope.launch {
                        if (!isActiveIssue) {
                            hub.start(issue, from = issue.positionSec)
                            hub.pause()
                        }
                        if (hub.markCurrentMoment() != null) {
                            clipFlash = true
                            showToast(hub.lastNotice ?: t("已记下原声书摘"))
                            delay(1400)
                            clipFlash = false
                        }
                    }
                },
                interrupting = interrupting,
                onStartInterrupt = {
                    stopPodcastShadowingPlayback()
                    shadowingRequest = null
                    interrupting = true
                    hub.beginInterruptSession()
                },
                shadowing = shadowing,
                onToggleShadowing = {
                    if (shadowing) {
                        stopPodcastShadowingPlayback()
                        shadowingRequest = null
                    } else {
                        openPodcastShadowing(issue, spokenSentences)
                    }
                },
            )
        }

        shadowingRequest?.let { req ->
            ShadowingPracticeSheet(req) {
                stopPodcastShadowingPlayback()
                shadowingRequest = null
            }
        }

        if (!interrupting && !shadowing && spokenSentences.isNotEmpty() && hub.stepMode) {
            StepModeCapsule(
                paper = paper,
                playing = isActiveIssue && hub.isPlaying,
                showsGuide = !stepGuideSeen,
                xRatio = stepCapsuleX,
                onDockSideChange = {
                    stepCapsuleX = it
                    Prefs.set("listen.stepCapsuleX", it)
                },
                onPrevious = { hub.handleStepControl(StepControlInput.PREVIOUS, issue) },
                onPlayPause = { hub.handleStepControl(StepControlInput.PLAY_PAUSE, issue) },
                onNext = { hub.handleStepControl(StepControlInput.NEXT, issue) },
                onReplay = { hub.handleStepControl(StepControlInput.REPLAY_CURRENT, issue) },
                onExpandChrome = { listenSheetOpen = true },
                onDismissGuide = {
                    stepGuideSeen = true
                    Prefs.set("listen.stepGuideSeen", true)
                },
            )
        }
    }

    if (listenSheetOpen) {
        PodcastListenSheet(
            library = library,
            issue = issue,
            hasSentences = spokenSentences.isNotEmpty(),
            controller = controller,
            onToggleStepMode = { on -> hub.setStepMode(on, issue.id) },
            onOpenShadowing = {
                listenSheetOpen = false
                openPodcastShadowing(issue, spokenSentences)
            },
            onDismiss = { listenSheetOpen = false },
        )
    }

    PodcastMediaSheetsHost(
        issue = issue,
        controller = controller,
        spoken = spokenSentences,
        activeSentenceID = currentActiveSentenceID,
        track = track,
        typesetShown = typesetShown,
        companionShown = companionShown,
        companionQuote = companionQuote,
        thoughtSelection = thoughtSelection,
        editingMark = editingMark,
        onDismissTypeset = { typesetShown = false },
        onDismissCompanion = { companionShown = false },
        onDismissThoughtSelection = { thoughtSelection = null },
        onSaveSelectionThought = { sel, note ->
            val (_, next) = savePodcastHighlightAndClip(library, issue, spokenSentences, podcastMarks, sel, controller.lastStyle, note)
            podcastMarks = next
            controller.syncMarks(next)
            controller.clearSelection()
            showToast(t("已保存想法"))
        },
        onDismissEditMark = { editingMark = null },
        onSaveMarkThought = { mark, note ->
            val cleaned = note?.trim()?.takeIf { it.isNotEmpty() }
            saveMarks(podcastMarks.map { if (it.id == mark.id) it.copy(note = cleaned) else it })
            controller.dismissCards()
        },
        onSaveCompanionAsNote = { answer ->
            val idx = spokenSentences.indexOfFirst { it.id == currentActiveSentenceID }.coerceAtLeast(0)
            val sent = spokenSentences.getOrNull(idx)
            if (sent != null) {
                val sel = TextSelection(
                    section = 0,
                    start = TextPoint(idx, 0),
                    end = TextPoint(idx, sent.textOrig.length),
                    text = sent.textOrig,
                    rect = null,
                )
                val (_, next) = savePodcastHighlightAndClip(library, issue, spokenSentences, podcastMarks, sel, controller.lastStyle, answer)
                podcastMarks = next
                controller.syncMarks(next)
                showToast(t("已存为想法"))
            }
        },
        onNotice = ::showToast,
    )

    if (interrupting) {
        ModalBottomSheet(
            onDismissRequest = { closeInterrupt(rewind = true) },
            sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true),
            containerColor = YY.c.card,
            shape = RoundedCornerShape(topStart = 20.dp, topEnd = 20.dp),
            dragHandle = null,
        ) {
            SyncDialogSystemBars()
            PodcastInterruptSheetCard(
                library = library,
                issue = issue,
                question = interruptQuestion,
                onQuestionChange = { interruptQuestion = it },
                sending = sendingInterrupt,
                latestReply = latestInterruptReply,
                onMicTap = {
                    if (hub.isListeningInterrupt) {
                        hub.finishVoiceInterrupt()
                    } else if (hub.hasMicPermission()) {
                        hub.startVoiceInterrupt { partial -> interruptQuestion = partial }
                    } else {
                        micPermissionLauncher.launch(Manifest.permission.RECORD_AUDIO)
                    }
                },
                onSend = {
                    val q = interruptQuestion.trim()
                    if (q.isNotEmpty() && !sendingInterrupt) {
                        sendingInterrupt = true
                        scope.launch {
                            val reply = hub.submitInterrupt(issue, q, speakAnswer = true)
                            latestInterruptReply = reply
                            sendingInterrupt = false
                            interruptQuestion = ""
                        }
                    }
                },
                onResume = { closeInterrupt(rewind = true) },
            )
        }
    }

    drawerTab?.let { initialTab ->
        PodcastDrawerSheet(
            library = library,
            initialTab = initialTab,
            onOpenIssue = { targetId ->
                drawerTab = null
                if (targetId != issue.id) {
                    hub.requestedOpenIssueID = targetId
                }
            },
            onDismiss = { drawerTab = null },
        )
    }
}

@Composable
private fun PodcastSubBar(
    issue: PodcastIssue,
    hub: PodcastHub,
    controller: MediaReaderController,
    track: PodcastTrack,
    supportsTrack: Boolean,
    hasSentences: Boolean,
    onPickTrack: (PodcastTrack) -> Unit,
) {
    Row(
        modifier = Modifier
            .fillMaxWidth()
            .background(YY.c.card)
            .padding(horizontal = 12.dp, vertical = 6.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(8.dp),
    ) {
        if (supportsTrack) {
            PodcastTrackSegmentedControl(track, issue.language, onPickTrack)
            Spacer(Modifier.weight(1f))
        } else {
            val accentNote = when {
                issue.studioKind != null -> "${issue.studioKind!!.title} · ${t("防剧透锁")}"
                else -> t("原声播放中")
            }
            Text(accentNote, fontSize = 11.5.sp, fontWeight = FontWeight.Medium, color = YY.c.t2)
            Spacer(Modifier.weight(1f))
        }

        if (hasSentences) {
            PodcastPaperPill(
                title = t("去口水"),
                accent = controller.cleanFillers,
                selected = controller.cleanFillers,
                height = 24.dp,
                horizontalPadding = 8.dp,
            ) { controller.setCleanFillersEnabled(!controller.cleanFillers) }
            PodcastPaperPill(
                title = t("盲听"),
                accent = controller.blindBlur,
                selected = controller.blindBlur,
                height = 24.dp,
                horizontalPadding = 8.dp,
            ) { controller.setBlindBlurEnabled(!controller.blindBlur) }
        } else if (!issue.localAudioPath.isNullOrBlank() || !issue.audioUrl.isNullOrBlank()) {
            val transcribing = hub.isTranscribingIssueID == issue.id
            val fetching = hub.fetchingTranscriptIssueID == issue.id
            val willAuto = !transcribing && !fetching && hub.canAutoTranscribe(issue) &&
                issue.id !in hub.autoTranscribeSkippedIDs && hub.isTranscribingIssueID == null
            Text(
                when {
                    fetching -> t("正在拉取节目官方字幕…")
                    transcribing || willAuto -> t("正在自动生成字幕…")
                    else -> t("无字幕时自动生成")
                },
                fontSize = 11.sp,
                color = if (transcribing || fetching || willAuto) YY.c.t2 else YY.c.t3,
            )
        } else {
            Text(
                if (issue.studioKind != null) t("防剧透锁生效") else t("改用导入字幕"),
                fontSize = 11.sp,
                color = YY.c.t3,
            )
        }
    }
    HorizontalDivider(color = YY.c.line, thickness = 0.5.dp)
}

@Composable
internal fun L0ShownotesView(
    library: Library,
    issue: PodcastIssue,
    autoCheckPending: Boolean,
    onImportSubtitle: () -> Unit,
    onNotice: (String) -> Unit,
) {
    val hub = library.podcastHub
    val scope = rememberCoroutineScope()
    val body = issue.shownotes.ifBlank { issue.summary }
    val hasAudio = !issue.localAudioPath.isNullOrBlank() || !issue.audioUrl.isNullOrBlank()
    val busy = hub.isTranscribingIssueID == issue.id
    val fetching = hub.fetchingTranscriptIssueID == issue.id
    val canAuto = hub.canAutoTranscribe(issue)
    val willAutoStart = autoCheckPending && hasAudio && !busy && !fetching && canAuto &&
        issue.id !in hub.autoTranscribeSkippedIDs && hub.isTranscribingIssueID == null
    val isWorking = busy || fetching || willAutoStart
    val headline = when {
        busy -> hub.transcribeStatus ?: t("正在自动生成逐字字幕…")
        fetching -> t("正在拉取节目官方字幕…")
        willAutoStart -> t("正在自动准备字幕…")
        hasAudio && !canAuto -> t("准备离线模型后将自动生成字幕")
        issue.id in hub.autoTranscribeSkippedIDs -> t("已暂停自动生成字幕")
        else -> t("原声播放中 · 字幕尚未就绪")
    }
    val fallbackBody = when {
        isWorking -> t("无字幕时默认自动生成，首屏片刻即出；如需使用外部字幕可随时替换。")
        hasAudio && !canAuto -> t("完成一次准备后，打开无字幕节目会自动生成；少数场景也可手动导入替换。")
        else -> t("可随时重新生成逐字字幕，或手动导入外部字幕文件（SRT / VTT / LRC / JSON）替换。")
    }
    Column(verticalArrangement = Arrangement.spacedBy(14.dp)) {
        if (!isWorking && hub.lastNotice != null) {
            Text(hub.lastNotice!!, fontSize = 12.sp, color = YY.c.t2)
        }
        PodcastStationeryCard(cornerRadius = 14.dp) {
            Column(Modifier.padding(16.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
                Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    if (isWorking) {
                        CircularProgressIndicator(Modifier.size(13.dp), strokeWidth = 1.8.dp, color = YY.c.t2)
                    }
                    Text(headline, fontSize = 13.sp, fontWeight = FontWeight.SemiBold, color = YY.c.t1)
                }
                Text(
                    body.ifBlank { fallbackBody },
                    fontFamily = YY.serif,
                    fontSize = 14.5.sp,
                    lineHeight = 23.sp,
                    color = YY.c.t2,
                )
                Row(horizontalArrangement = Arrangement.spacedBy(12.dp), verticalAlignment = Alignment.CenterVertically) {
                    if (hasAudio) {
                        if (busy) {
                            PodcastPaperPill(title = t("取消"), height = 28.dp) {
                                hub.cancelTranscription()
                                onNotice(t("已取消生成字幕"))
                            }
                        } else if (!isWorking) {
                            PodcastPaperPill(
                                title = if (!canAuto) t("下载并生成字幕") else t("重新生成字幕"),
                                icon = Icons.waveform,
                                accent = true,
                                height = 28.dp,
                            ) {
                                scope.launch {
                                    hub.transcribeOnDevice(issue.id)
                                    hub.lastNotice?.let(onNotice)
                                }
                            }
                        }
                    }
                    Text(
                        t("改用导入字幕"),
                        fontSize = 12.sp,
                        color = YY.c.t3,
                        modifier = Modifier
                            .clickable(onClick = onImportSubtitle)
                            .padding(vertical = 4.dp),
                    )
                }
            }
        }
    }
}

@Composable
private fun PodcastReaderPlayerDock(
    library: Library,
    issue: PodcastIssue,
    hasSentences: Boolean,
    blindBlur: Boolean,
    onOpenListenSheet: () -> Unit,
    clipFlash: Boolean,
    onClipCurrentMoment: () -> Unit,
    interrupting: Boolean = false,
    onStartInterrupt: () -> Unit,
    shadowing: Boolean = false,
    onToggleShadowing: () -> Unit = {},
) {
    val hub = library.podcastHub
    val tint = YY.tint
    val isActive = hub.activeIssueID == issue.id
    val isPlaying = isActive && hub.isPlaying

    var scrubPos by remember { mutableStateOf<Float?>(null) }

    val liveTime = if (isActive) hub.currentTime else issue.positionSec
    val totalDur = max(
        if (isActive && hub.duration > 0) hub.duration else issue.durationSec.toDouble(),
        liveTime,
    )
    val shownTime = scrubPos?.toDouble() ?: liveTime

    val stepOn = hub.stepMode && hasSentences
    val triggerTitle = when {
        stepOn && blindBlur -> "${t("逐句")} · ${t("盲听")}"
        stepOn -> t("逐句模式")
        blindBlur -> t("盲听")
        else -> t("播客")
    }
    val triggerIcon = when {
        stepOn -> Icons.arrowDownCircle
        blindBlur -> Icons.eyeSlash
        else -> Icons.headphones
    }

    Column(
        modifier = Modifier
            .fillMaxWidth()
            .background(YY.c.card)
            .windowInsetsPadding(WindowInsets.navigationBars),
    ) {
        HorizontalDivider(color = YY.c.line, thickness = 0.5.dp)

        Column(Modifier.padding(horizontal = 16.dp, vertical = 8.dp), verticalArrangement = Arrangement.spacedBy(4.dp)) {
            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                Text(PodcastFormat.clock(shownTime), fontSize = 11.sp, color = YY.c.t3, style = YY.tnum, modifier = Modifier.width(42.dp))
                Slider(
                    value = if (totalDur > 0) (shownTime / totalDur).toFloat().coerceIn(0f, 1f) else 0f,
                    onValueChange = { frac -> scrubPos = (frac * totalDur).toFloat() },
                    onValueChangeFinished = {
                        scrubPos?.let { target ->
                            if (!isActive) hub.start(issue, from = target.toDouble())
                            else hub.seek(target.toDouble())
                        }
                        scrubPos = null
                    },
                    colors = SliderDefaults.colors(
                        thumbColor = YY.c.t1,
                        activeTrackColor = tint.accent,
                        inactiveTrackColor = YY.c.inset,
                    ),
                    modifier = Modifier.weight(1f).height(24.dp),
                )
                Text(PodcastFormat.clock(totalDur), fontSize = 11.sp, color = YY.c.t3, style = YY.tnum, modifier = Modifier.width(42.dp))
            }

            Row(
                modifier = Modifier.fillMaxWidth().padding(bottom = 2.dp),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.SpaceBetween,
            ) {
                Row(
                    modifier = Modifier
                        .height(30.dp)
                        .clip(RoundedCornerShape(9.dp))
                        .background(YY.c.inset)
                        .border(0.5.dp, YY.c.line, RoundedCornerShape(9.dp))
                        .clickable(onClick = onOpenListenSheet)
                        .padding(horizontal = 9.dp),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(5.dp),
                ) {
                    Icon(triggerIcon, contentDescription = null, tint = if (stepOn || blindBlur) tint.accent else YY.c.t2, modifier = Modifier.size(13.dp))
                    Text(triggerTitle, fontSize = 11.5.sp, fontWeight = FontWeight.Medium, color = YY.c.t1, maxLines = 1)
                    Icon(Icons.chevronUp, contentDescription = null, tint = YY.c.t3, modifier = Modifier.size(11.dp))
                }

                Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(4.dp)) {
                    Box(Modifier.size(32.dp).clip(CircleShape).clickable { hub.skip(-15.0) }, contentAlignment = Alignment.Center) {
                        Icon(Icons.back15, t("后退 15 秒"), tint = YY.c.t1, modifier = Modifier.size(18.dp))
                    }
                    Box(
                        modifier = Modifier
                            .size(40.dp)
                            .clip(CircleShape)
                            .background(YY.c.t1)
                            .pressable(label = if (isPlaying) t("暂停") else t("播放"), scale = 0.93f) { hub.selectAndPlay(issue) },
                        contentAlignment = Alignment.Center,
                    ) {
                        Icon(if (isPlaying) Icons.pause else Icons.play, contentDescription = null, tint = YY.c.card, modifier = Modifier.size(20.dp))
                    }
                    Box(Modifier.size(32.dp).clip(CircleShape).clickable { hub.skip(15.0) }, contentAlignment = Alignment.Center) {
                        Text("+15s", fontSize = 11.sp, fontWeight = FontWeight.SemiBold, color = YY.c.t1, style = YY.tnum)
                    }
                }

                Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(5.dp)) {
                    PodcastCircleIconButton(
                        icon = if (clipFlash) Icons.bookmark else Icons.bookmarkOutline,
                        label = t("原声划线"),
                        size = 28.dp,
                        iconSize = 14.dp,
                        onClick = onClipCurrentMoment,
                    )
                    if (SHADOWING_FEATURE_ENABLED && hasSentences) {
                        PodcastPaperPill(
                            title = if (shadowing) t("跟读中") else t("跟读"),
                            icon = Icons.waveform,
                            accent = shadowing,
                            selected = shadowing,
                            height = 28.dp,
                            horizontalPadding = 8.dp,
                            onClick = onToggleShadowing,
                        )
                    }
                    PodcastPaperPill(
                        title = if (interrupting) t("插话中") else t("插话"),
                        icon = Icons.microphoneFill,
                        accent = interrupting,
                        selected = interrupting,
                        height = 28.dp,
                        horizontalPadding = 9.dp,
                        onClick = onStartInterrupt,
                    )
                }
            }
        }
    }
}

private enum class PodcastListenSheetPage { Main, Highlight }

private val PODCAST_SLIDER_MARKS = listOf(0.8f, 1.0f, 1.5f, 2.0f, 2.5f, 3.0f)

@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun PodcastListenSheet(
    library: Library,
    issue: PodcastIssue,
    hasSentences: Boolean,
    controller: MediaReaderController,
    onToggleStepMode: (Boolean) -> Unit,
    onOpenShadowing: () -> Unit,
    onDismiss: () -> Unit,
) {
    val hub = library.podcastHub
    val isActive = hub.activeIssueID == issue.id
    val liveTime = if (isActive) hub.currentTime else issue.positionSec
    val totalDur = max(if (isActive && hub.duration > 0) hub.duration else issue.durationSec.toDouble(), liveTime)
    val leftMin = max(1, ((max(0.0, totalDur - liveTime) / max(0.5, hub.rate.toDouble())) / 60.0).roundToInt())
    val readHighlightStyle = controller.settings.readHighlight ?: ReadHighlightStyle.TEXT
    val readHighlightColor = controller.settings.readHighlightColor
    val paper = controller.paperTokens
    val palette = remember { colorPalette() }
    val darkNow = YY.dark
    var page by remember { mutableStateOf(PodcastListenSheetPage.Main) }
    var previewDark by remember { mutableStateOf(darkNow) }

    ModalBottomSheet(
        onDismissRequest = onDismiss,
        sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true),
        containerColor = YY.c.card,
        dragHandle = { YYSheetDragHandle() },
    ) {
        SyncDialogSystemBars()
        Column(
            modifier = Modifier
                .fillMaxWidth()
                .padding(horizontal = 16.dp)
                .padding(bottom = 24.dp),
            verticalArrangement = Arrangement.spacedBy(14.dp),
        ) {
            if (page == PodcastListenSheetPage.Highlight) {
                PodcastListenHighlightSubpage(
                    readHighlightStyle = readHighlightStyle,
                    readHighlightColor = readHighlightColor,
                    previewDark = previewDark,
                    palette = palette,
                    onTogglePreviewDark = { previewDark = !previewDark },
                    onBack = { page = PodcastListenSheetPage.Main },
                    onUpdateHighlight = { edit -> controller.updateSettings(edit) },
                )
            } else {
                Text(t("播客"), fontSize = 15.sp, fontWeight = FontWeight.Bold, color = YY.c.t1)

                Column(verticalArrangement = Arrangement.spacedBy(4.dp)) {
                    Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                        Text(t("速度"), fontSize = 11.5.sp, fontWeight = FontWeight.SemiBold, color = YY.c.t1, modifier = Modifier.alignByBaseline())
                        Text(PodcastHub.formatRate(hub.rate), fontSize = 17.sp, fontWeight = FontWeight.Bold, color = YY.c.t1, style = YY.tnum, modifier = Modifier.alignByBaseline())
                        Text(
                            t("不变调"),
                            fontSize = 10.sp,
                            fontWeight = FontWeight.Medium,
                            color = YY.c.t2,
                            modifier = Modifier.alignByBaseline().background(YY.c.inset, RoundedCornerShape(5.dp)).padding(horizontal = 6.dp, vertical = 2.dp),
                        )
                        Spacer(Modifier.weight(1f))
                        Text(t("本集约剩 %lld 分钟", leftMin), fontSize = 10.5.sp, color = YY.c.t3, style = YY.tnum, maxLines = 1, overflow = TextOverflow.Ellipsis, modifier = Modifier.alignByBaseline())
                    }
                    YYSlider(
                        value = hub.rate.coerceIn(0.8f, 3.0f),
                        onChange = { hub.setPlaybackRate((it * 10).roundToInt() / 10f) },
                        range = 0.8f..3.0f,
                        description = t("语速"),
                        state = PodcastHub.formatRate(hub.rate),
                    )
                    Row(Modifier.fillMaxWidth().padding(horizontal = 2.dp), horizontalArrangement = Arrangement.SpaceBetween) {
                        for (r in PODCAST_SLIDER_MARKS) {
                            val on = abs(hub.rate - r) < 0.05f
                            val label = if (r == r.roundToInt().toFloat()) "${r.roundToInt()}" else String.format(java.util.Locale.US, "%.1f", r)
                            Text(
                                label,
                                fontSize = 11.sp,
                                fontWeight = if (on) FontWeight.Bold else FontWeight.Normal,
                                color = if (on) YY.c.t1 else YY.c.t3,
                                style = YY.tnum,
                                modifier = Modifier
                                    .clip(RoundedCornerShape(6.dp))
                                    .selectable(on, role = androidx.compose.ui.semantics.Role.RadioButton) { hub.setPlaybackRate(r) }
                                    .padding(horizontal = 6.dp, vertical = 4.dp),
                            )
                        }
                    }
                }

                if (hasSentences) {
                    val hlDot = remember(readHighlightColor, darkNow, readHighlightStyle, paper) {
                        readHighlightPreviewColors(readHighlightColor, darkNow, readHighlightStyle, paper).first
                    }
                    Row(
                        modifier = Modifier
                            .fillMaxWidth()
                            .clip(RoundedCornerShape(10.dp))
                            .clickable {
                                previewDark = darkNow
                                page = PodcastListenSheetPage.Highlight
                            }
                            .padding(horizontal = 6.dp, vertical = 8.dp),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(8.dp),
                    ) {
                        Icon(Icons.highlighter, null, tint = YY.c.t2, modifier = Modifier.size(16.dp))
                        Text(t("朗读高亮"), fontSize = 12.5.sp, fontWeight = FontWeight.Medium, color = YY.c.t1)
                        Spacer(Modifier.weight(1f))
                        Box(Modifier.size(8.5.dp).clip(CircleShape).background(hlDot))
                        Text("${readHighlightStyle.title()} · ${swatchLabel(readHighlightColor, palette)}", fontSize = 11.5.sp, color = YY.c.t2)
                        Icon(Icons.chevronRight, null, tint = YY.c.t3, modifier = Modifier.size(14.dp))
                    }
                }

                Row(horizontalArrangement = Arrangement.spacedBy(8.dp), modifier = Modifier.fillMaxWidth()) {
                    if (hasSentences) {
                        PodcastListenTile(
                            icon = Icons.arrowDownCircle,
                            title = t("逐句模式"),
                            detail = if (hub.stepMode) t("每句停下") else t("关"),
                            on = hub.stepMode,
                            modifier = Modifier.weight(1f),
                            onClick = { onToggleStepMode(!hub.stepMode) },
                        )
                    }
                    PodcastListenTile(
                        icon = Icons.eyeSlash,
                        title = t("盲听"),
                        detail = if (controller.blindBlur) t("已隐藏正文") else t("隐藏正文"),
                        on = controller.blindBlur,
                        modifier = Modifier.weight(1f),
                        onClick = { controller.setBlindBlurEnabled(!controller.blindBlur) },
                    )
                }

                if (hasSentences) {
                    Row(horizontalArrangement = Arrangement.spacedBy(8.dp), modifier = Modifier.fillMaxWidth()) {
                        PodcastListenTile(
                            icon = Icons.sparkles,
                            title = t("去口水顺读"),
                            detail = if (controller.cleanFillers) t("已柔化口癖") else t("保留原话"),
                            on = controller.cleanFillers,
                            modifier = Modifier.weight(1f),
                            onClick = { controller.setCleanFillersEnabled(!controller.cleanFillers) },
                        )
                        PodcastListenTile(
                            icon = Icons.waveform,
                            title = t("聚焦朗读"),
                            detail = if (controller.audioFocus) t("柔化非当前段") else t("关"),
                            on = controller.audioFocus,
                            modifier = Modifier.weight(1f),
                            onClick = { controller.setAudioFocusEnabled(!controller.audioFocus) },
                        )
                    }
                }

                if (SHADOWING_FEATURE_ENABLED && hasSentences) {
                    PodcastListenTile(
                        icon = Icons.waveform,
                        title = t("跟读"),
                        detail = t("专注练句"),
                        on = false,
                        modifier = Modifier.fillMaxWidth(),
                        onClick = onOpenShadowing,
                    )
                }
            }
        }
    }
}

@Composable
private fun PodcastListenHighlightSubpage(
    readHighlightStyle: ReadHighlightStyle,
    readHighlightColor: String?,
    previewDark: Boolean,
    palette: List<uniffi.yuyue_core.ColorSwatch>,
    onTogglePreviewDark: () -> Unit,
    onBack: () -> Unit,
    onUpdateHighlight: ((ReaderSettings) -> ReaderSettings) -> Unit,
) {
    Box(Modifier.fillMaxWidth().heightIn(min = 32.dp), contentAlignment = Alignment.Center) {
        Text(t("朗读高亮"), fontSize = 14.sp, fontWeight = FontWeight.SemiBold, color = YY.c.t1)
        Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
            Row(
                Modifier.clickable(onClickLabel = t("播客"), onClick = onBack).padding(vertical = 6.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                Icon(Icons.chevronLeft, null, tint = YY.c.t2, modifier = Modifier.size(16.dp))
                Text(t("播客"), fontSize = 13.sp, color = YY.c.t2)
            }
        }
    }
    val previewPaper = remember(previewDark) { (if (previewDark) Paper.KAMI_NIGHT else Paper.KAMI).tokens }
    val accent = remember(readHighlightColor, previewDark, readHighlightStyle, previewPaper) {
        readHighlightPreviewColors(readHighlightColor, previewDark, readHighlightStyle, previewPaper).first
    }
    ReadHighlightPreviewCard(readHighlightStyle, readHighlightColor, previewDark, onTogglePreviewDark)
    Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
        Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
            Text(t("高亮方式"), fontSize = 11.5.sp, fontWeight = FontWeight.Medium, color = YY.c.t1)
            Spacer(Modifier.weight(1f))
            Text(readHighlightStyle.detail(), fontSize = 10.sp, color = YY.c.t3, maxLines = 1, overflow = TextOverflow.Ellipsis)
        }
        ReadHighlightStyleRow(selected = readHighlightStyle, accent = accent, compact = true) { picked ->
            onUpdateHighlight { it.copy(readHighlight = picked) }
        }
    }
    Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
        Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
            Text(t("高亮颜色"), fontSize = 11.5.sp, fontWeight = FontWeight.Medium, color = YY.c.t1)
            Spacer(Modifier.weight(1f))
            Text(swatchLabel(readHighlightColor, palette), fontSize = 10.5.sp, fontWeight = FontWeight.Medium, color = YY.c.t2)
        }
        ColorSwatchStrip(selectedSpec = readHighlightColor, allowAuto = true, dark = previewDark) { picked ->
            onUpdateHighlight { it.copy(readHighlightColor = picked) }
        }
    }
}

@Composable
private fun PodcastListenTile(
    icon: androidx.compose.ui.graphics.vector.ImageVector,
    title: String,
    detail: String,
    on: Boolean,
    modifier: Modifier,
    onClick: () -> Unit,
) {
    val ink = if (on) YY.tint.accent else YY.c.t1
    Column(
        modifier
            .clip(RoundedCornerShape(12.dp))
            .background(if (on) YY.tint.accentSoft else YY.c.inset)
            .clickable(onClick = onClick)
            .padding(10.dp),
        verticalArrangement = Arrangement.spacedBy(2.dp),
    ) {
        Icon(icon, null, tint = ink, modifier = Modifier.size(15.dp).padding(bottom = 1.dp))
        Text(title, fontSize = 12.sp, fontWeight = FontWeight.SemiBold, color = ink, maxLines = 1, overflow = TextOverflow.Ellipsis)
        Text(detail, fontSize = 10.5.sp, color = YY.c.t2, style = YY.tnum, maxLines = 1, overflow = TextOverflow.Ellipsis)
    }
}

@Composable
private fun PodcastInterruptSheetCard(
    library: Library,
    issue: PodcastIssue,
    question: String,
    onQuestionChange: (String) -> Unit,
    sending: Boolean,
    latestReply: PodcastInterrupt?,
    onMicTap: () -> Unit,
    onSend: () -> Unit,
    onResume: () -> Unit,
) {
    val hub = library.podcastHub
    val tint = YY.tint

    Column(
        modifier = Modifier
            .fillMaxWidth()
            .background(YY.c.card)
            .imePadding()
            .padding(start = 18.dp, end = 18.dp, top = 10.dp, bottom = 18.dp),
        verticalArrangement = Arrangement.spacedBy(12.dp),
    ) {
        Box(
            Modifier
                .align(Alignment.CenterHorizontally)
                .width(36.dp)
                .height(4.dp)
                .clip(CircleShape)
                .background(YY.c.line),
        )
        Row(verticalAlignment = Alignment.CenterVertically) {
            Column(Modifier.weight(1f)) {
                Text(t("边听边插话"), fontFamily = YY.serif, fontWeight = FontWeight.SemiBold, fontSize = 16.sp, color = YY.c.t1)
                Text(
                    hub.interruptVoiceHint ?: t("节目已压低音量 · 说完或问完后自动回退 3 秒接着听"),
                    fontSize = 11.5.sp,
                    color = if (hub.isListeningInterrupt) YY.c.t2 else YY.c.t3,
                )
            }
            PodcastPaperPill(t("继续听"), height = 26.dp, onClick = onResume)
        }

        if (hub.isListeningInterrupt) {
            val lvl = hub.interruptVoiceLevel.coerceIn(0.08f, 1f)
            Row(
                modifier = Modifier
                    .fillMaxWidth()
                    .height(28.dp)
                    .clip(RoundedCornerShape(9.dp))
                    .background(tint.accentSoft)
                    .padding(horizontal = 14.dp),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(6.dp),
            ) {
                for (mult in listOf(0.55f, 0.85f, 1.0f, 0.75f, 0.5f)) {
                    Box(
                        Modifier
                            .width(3.dp)
                            .height((20f * (lvl * mult).coerceIn(0.18f, 1f)).dp)
                            .clip(CircleShape)
                            .background(tint.accent),
                    )
                }
                Text(t("正在听写你的问题…"), fontSize = 12.sp, color = tint.accent, modifier = Modifier.padding(start = 6.dp))
            }
        }

        latestReply?.let { reply ->
            Column(
                modifier = Modifier
                    .fillMaxWidth()
                    .clip(RoundedCornerShape(12.dp))
                    .background(YY.c.bg)
                    .border(0.5.dp, YY.c.line, RoundedCornerShape(12.dp))
                    .padding(12.dp),
                verticalArrangement = Arrangement.spacedBy(6.dp),
            ) {
                Text(reply.question, fontSize = 12.sp, fontWeight = FontWeight.SemiBold, color = YY.c.t1)
                Text(reply.answer, fontFamily = YY.serif, fontSize = 14.sp, lineHeight = 21.sp, color = YY.c.t1)
                Row(horizontalArrangement = Arrangement.spacedBy(8.dp), verticalAlignment = Alignment.CenterVertically) {
                    PodcastPaperPill(
                        title = if (hub.isSpeakingInterruptReply) t("停止播报") else t("重听回答"),
                        icon = if (hub.isSpeakingInterruptReply) Icons.pause else Icons.play,
                        height = 25.dp,
                    ) {
                        if (hub.isSpeakingInterruptReply) hub.stopSpeakingInterruptAnswer()
                        else hub.speakInterruptAnswer(reply.answer)
                    }
                    Spacer(Modifier.weight(1f))
                    PodcastPaperPill(t("回退 3 秒继续听"), accent = true, height = 25.dp, onClick = onResume)
                }
            }
        }

        Row(
            modifier = Modifier.fillMaxWidth(),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(8.dp),
        ) {
            Box(
                modifier = Modifier
                    .size(38.dp)
                    .clip(CircleShape)
                    .background(if (hub.isListeningInterrupt) tint.accentSoft else YY.c.card)
                    .border(
                        if (hub.isListeningInterrupt) 0.75.dp else 0.5.dp,
                        if (hub.isListeningInterrupt) tint.edge else YY.c.pillLine,
                        CircleShape,
                    )
                    .pressable(label = t("语音插话"), scale = 0.93f, onClick = onMicTap),
                contentAlignment = Alignment.Center,
            ) {
                Icon(
                    if (hub.isListeningInterrupt) Icons.stop else Icons.microphoneFill,
                    contentDescription = t("语音插话"),
                    tint = if (hub.isListeningInterrupt) tint.accent else YY.c.t2,
                    modifier = Modifier.size(18.dp),
                )
            }

            Box(
                modifier = Modifier
                    .weight(1f)
                    .heightIn(min = 38.dp)
                    .clip(RoundedCornerShape(11.dp))
                    .background(YY.c.inset)
                    .border(0.5.dp, YY.c.line, RoundedCornerShape(11.dp))
                    .padding(horizontal = 12.dp, vertical = 9.dp),
                contentAlignment = Alignment.CenterStart,
            ) {
                BasicTextField(
                    value = question,
                    onValueChange = onQuestionChange,
                    textStyle = TextStyle(fontSize = 13.5.sp, color = YY.c.t1),
                    cursorBrush = SolidColor(tint.accent),
                    keyboardOptions = KeyboardOptions(imeAction = ImeAction.Send),
                    keyboardActions = KeyboardActions(onSend = { onSend() }),
                    modifier = Modifier.fillMaxWidth(),
                    decorationBox = { inner ->
                        if (question.isEmpty()) {
                            Text(t("点左侧麦克风开口问，或直接输入问题…"), fontSize = 13.sp, color = YY.c.t3)
                        }
                        inner()
                    },
                )
            }

            val bp = app.yuyue.design.currentButtonPalette()
            val canSend = question.isNotBlank() && !sending
            Box(
                modifier = Modifier
                    .size(38.dp)
                    .clip(CircleShape)
                    .background(if (canSend) bp.dryFill else YY.c.inset)
                    .border(if (canSend) bp.mainBorderDp.dp else 0.5.dp, if (canSend) bp.stroke else YY.c.line, CircleShape)
                    .pressable(label = t("提问"), enabled = canSend, scale = 0.93f, onClick = onSend),
                contentAlignment = Alignment.Center,
            ) {
                if (sending) {
                    CircularProgressIndicator(Modifier.size(16.dp), strokeWidth = 2.dp, color = YY.c.t2)
                } else {
                    Icon(Icons.send, contentDescription = t("提问"), tint = if (canSend) bp.ink else YY.c.t3, modifier = Modifier.size(17.dp))
                }
            }
        }
    }
}
