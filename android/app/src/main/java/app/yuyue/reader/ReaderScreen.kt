package app.yuyue.reader

import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.platform.testTag
import androidx.activity.compose.BackHandler
import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.ExperimentalSharedTransitionApi
import androidx.compose.animation.SharedTransitionLayout
import androidx.compose.animation.SharedTransitionScope
import androidx.compose.animation.animateContentSize
import androidx.compose.animation.core.Animatable
import androidx.compose.animation.core.Spring
import androidx.compose.animation.core.animateDpAsState
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.core.spring
import androidx.compose.animation.core.tween
import androidx.compose.animation.expandVertically
import androidx.compose.animation.shrinkVertically
import androidx.compose.runtime.rememberCoroutineScope
import app.yuyue.design.pressable
import androidx.compose.foundation.gestures.awaitEachGesture
import androidx.compose.foundation.gestures.awaitFirstDown
import androidx.compose.foundation.gestures.detectDragGestures
import androidx.compose.foundation.gestures.detectHorizontalDragGestures
import androidx.compose.foundation.gestures.detectVerticalDragGestures
import androidx.compose.ui.semantics.CustomAccessibilityAction
import androidx.compose.ui.semantics.customActions
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.input.pointer.pointerInput
import kotlin.math.abs
import kotlin.math.roundToInt
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.scaleIn
import androidx.compose.animation.scaleOut
import androidx.compose.animation.slideInVertically
import androidx.compose.animation.slideOutVertically
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.asPaddingValues
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.defaultMinSize
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.navigationBars
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.statusBars
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.layout.windowInsetsPadding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.rememberModalBottomSheetState
import app.yuyue.design.YYSheetDragHandle
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.SideEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.drawBehind
import androidx.compose.ui.draw.shadow
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Rect
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.graphics.TransformOrigin
import androidx.compose.ui.graphics.toArgb
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.hapticfeedback.HapticFeedbackType
import androidx.compose.ui.layout.onSizeChanged
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalHapticFeedback
import androidx.compose.ui.platform.LocalLayoutDirection
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.IntOffset
import androidx.compose.ui.unit.LayoutDirection
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.compose.ui.viewinterop.AndroidView
import androidx.core.view.WindowCompat
import androidx.core.view.WindowInsetsCompat
import androidx.core.view.WindowInsetsControllerCompat
import app.yuyue.design.Icons
import app.yuyue.design.LiquidGlassStepGuideCard
import app.yuyue.design.LiquidGlassStepOrb
import app.yuyue.design.LiquidGlassStepRail
import app.yuyue.design.LocalStatusBarDark
import app.yuyue.design.LocalSystemBarOverride
import app.yuyue.design.LocalTint
import app.yuyue.design.Prefs
import app.yuyue.design.YY
import app.yuyue.design.YYMotion
import app.yuyue.design.YYPaper
import app.yuyue.design.YYPapers
import app.yuyue.design.findActivity
import app.yuyue.design.rememberPref
import app.yuyue.library.Library
import app.yuyue.notes.MarkStyleRail
import app.yuyue.notes.markFillStyles
import app.yuyue.notes.swatchFill
import app.yuyue.shelf.UndoToast
import app.yuyue.t
import dev.chrisbanes.haze.HazeState
import dev.chrisbanes.haze.rememberHazeState
import kotlinx.coroutines.launch
import uniffi.yuyue_core.BookFormat
import uniffi.yuyue_core.Mark
import uniffi.yuyue_core.MarkStyle
import uniffi.yuyue_core.Paper
import uniffi.yuyue_core.capsuleIsDrag
import uniffi.yuyue_core.capsulePositionAfterDrag
import uniffi.yuyue_core.capsulePositionFromRatio
import kotlin.math.roundToInt

val Paper.tokens: YYPaper
    get() = when (this) {
        Paper.PLAIN -> YYPapers.Plain
        Paper.DARK -> YYPapers.Dark
        Paper.KAMI -> YYPapers.Kami
        Paper.KAMI_NIGHT -> YYPapers.Kaminight
        Paper.SAGE -> YYPapers.Sage
        Paper.EINK -> YYPapers.Eink
    }

/** A book over the tabs, full screen, as on iPhone: only the words and one capsule at the
 *  bottom (目录, where the reader is, ‹ 朗读 ›, Aa); a tap in the middle floats 返回, the
 *  book's name and page, 搜索, 书签 and 更多 along the top. */
@Composable
fun ReaderScreen(library: Library, bookID: String, close: () -> Unit) {
    val context = LocalContext.current
    val density = LocalDensity.current
    val top = WindowInsets.statusBars.getTop(density)
    val bottom = WindowInsets.navigationBars.getBottom(density)
    val model = remember(bookID) {
        // Still being read aloud with its pages closed: picked up as it is.
        (library.nowPlaying as? ReaderModel)?.takeIf { it.bookID == bookID }?.also {
            library.nowPlaying = null
            it.pager.insetTop = top
            it.pager.insetBottom = bottom
            it.syncPagerToActivePlaybackIfNeeded()
        } ?: run {
            val pager = ReaderPager(context, library.core, bookID)
            pager.insetTop = top
            pager.insetBottom = bottom
            ReaderModel(library, bookID, pager, context)
        }
    }
    val paper = model.paperTokens
    model.pager.background = paper.bg.toArgb()
    model.pager.ink = paper.ink.toArgb()
    model.pager.accent = paper.accent.toArgb()
    val pageTurnRaw by app.yuyue.design.rememberPref(PageTurnPrefs.KEY, PageTurn.SLIDE.key)
    val pageTurnSound by app.yuyue.design.rememberPref(PageTurnPrefs.SOUND_KEY, false)
    val pageTurnSoundStyleRaw by app.yuyue.design.rememberPref(PageTurnPrefs.SOUND_STYLE_KEY, PageTurnSoundStyle.SOFT_PAPER.key)
    val pageTurnHaptic by app.yuyue.design.rememberPref(PageTurnPrefs.HAPTIC_KEY, false)
    val twoColumns by app.yuyue.design.rememberPref(ReaderColumns.KEY, ReaderColumns.DEFAULT)
    model.pager.pageTurn = PageTurn.of(pageTurnRaw)
    model.pager.soundEnabled = pageTurnSound
    model.pager.hapticEnabled = pageTurnHaptic
    model.pager.prefersTwoColumns = twoColumns
    model.pager.isReadingAloud = model.isPlaying
    LaunchedEffect(pageTurnSound, pageTurnSoundStyleRaw) {
        if (pageTurnSound) PageTurnSound.prepareSelection(context, pageTurnSoundStyleRaw)
    }
    val papersKey = Papers.version to PaperAppearance.version
    val initialPapersKey = remember(model) { papersKey }
    LaunchedEffect(model, papersKey) { if (papersKey != initialPapersKey) model.papersChanged() }
    LaunchedEffect(model, ScriptSettings.version) { model.defaultScriptChanged() }
    LaunchedEffect(model, bookID) { model.consumeIntent() }
    LaunchedEffect(model) {
        kotlinx.coroutines.delay(app.yuyue.design.YYDuration.Quick.toLong() + 50L)
        model.pager.nudgeActiveWebView()
    }
    DisposableEffect(model) {
        // 音量键与触控笔翻页: on unless reading aloud or in scroll mode.
        val pageTurnHandler: (Boolean) -> Boolean = { forward ->
            if (!model.isPlaying && model.effectiveMode == uniffi.yuyue_core.LayoutMode.PAGINATED) {
                model.turn(forward); true
            } else false
        }
        VolumeKeys.handler = pageTurnHandler
        StepKeys.handler = { keyCode ->
            if (model.stepMode && model.player?.spot != null && !model.searchShown) {
                when (keyCode) {
                    android.view.KeyEvent.KEYCODE_DPAD_DOWN -> { model.step(true); true }
                    android.view.KeyEvent.KEYCODE_DPAD_UP -> { model.step(false); true }
                    android.view.KeyEvent.KEYCODE_DPAD_LEFT -> { model.replayCurrentSentence(); true }
                    android.view.KeyEvent.KEYCODE_DPAD_RIGHT -> { model.finishCurrentSentence(); true }
                    android.view.KeyEvent.KEYCODE_SPACE -> { model.togglePlay(); true }
                    else -> false
                }
            } else false
        }
        ProgressKeys.handler = {
            if (!model.searchShown) {
                model.openProgressJump(editing = true)
                true
            } else false
        }
        onDispose {
            VolumeKeys.clear(pageTurnHandler)
            StepKeys.handler = null
            ProgressKeys.handler = null
            // Pages closed while the voice reads on: it goes on, with the 播放条 over the tabs.
            if (model.isPlaying) {
                model.flush(refreshShelf = true)
                library.sync.pushIfDirty()
                library.kosync.pushBook(bookID)
                library.nowPlaying = model
            } else {
                model.close()
                library.kosync.pushBook(bookID)
            }
        }
    }
    // Flush & push reading progress immediately when the screen locks or the user switches apps.
    val lifecycle = androidx.lifecycle.compose.LocalLifecycleOwner.current.lifecycle
    var readerForeground by remember {
        mutableStateOf(lifecycle.currentState.isAtLeast(androidx.lifecycle.Lifecycle.State.STARTED))
    }
    val restSessionId = remember { java.util.UUID.randomUUID() }
    DisposableEffect(lifecycle, model) {
        RestReminderManager.beginSession(restSessionId) {
            val player = model.player
            RestReminderManager.SessionSnapshot(
                isListening = model.isPlaying,
                isSleepArmed = (player?.sleep ?: app.yuyue.speech.Player.Sleep.Off) != app.yuyue.speech.Player.Sleep.Off,
                pauseListening = { player?.pause() },
            )
        }
        val observer = androidx.lifecycle.LifecycleEventObserver { _, event ->
            when (event) {
                androidx.lifecycle.Lifecycle.Event.ON_START -> {
                    readerForeground = true
                    RestReminderManager.setForeground(true)
                }
                androidx.lifecycle.Lifecycle.Event.ON_RESUME -> {
                    readerForeground = true
                    RestReminderManager.setForeground(true)
                    model.pager.onHostResume(
                        hasActiveSelection = model.selection != null,
                        isDraggingMark = model.markDragging,
                    )
                }
                androidx.lifecycle.Lifecycle.Event.ON_PAUSE -> {
                    model.autoPage.pause()
                    RestReminderManager.setForeground(false)
                    model.pager.onHostPause()
                }
                androidx.lifecycle.Lifecycle.Event.ON_STOP -> {
                    readerForeground = false
                    RestReminderManager.setForeground(false)
                    model.pager.onHostPause()
                    model.flush(refreshShelf = true)
                    library.sync.pushIfDirty()
                    library.kosync.pushBook(bookID)
                }
                else -> Unit
            }
        }
        lifecycle.addObserver(observer)
        onDispose {
            model.autoPage.stop()
            lifecycle.removeObserver(observer)
            RestReminderManager.endSession(restSessionId)
        }
    }
    // A downloaded or added font arrived: the open sections load again, now with its @font-face.
    val fonts = WenKai.version + FontShelf.version
    val initialFonts = remember(model) { fonts }
    LaunchedEffect(fonts) { if (fonts != initialFonts) model.pager.reload() }
    // Intercept back only for inline overlays; closing the book delegates to MainActivity's
    // PredictiveBackSurface so left/right edge-swipe shrinks the page 1:1 over the shelf (D3).
    val hasInlineBackOverlay = model.openImage != null ||
        model.progressJumpShown ||
        model.selection != null ||
        model.openMark != null ||
        model.openNote != null ||
        model.searchShown
    BackHandler(enabled = hasInlineBackOverlay) {
        when {
            model.openImage != null -> model.openImage = null
            model.progressJumpShown -> model.progressJumpShown = false
            model.selection != null || model.openMark != null || model.openNote != null -> model.dismissCards()
            model.searchShown -> model.endSearch()
        }
    }

    // The status bar only with the controls, as on iPhone; its icons follow the paper.
    val activity = context.findActivity()
    val latestAppDark by rememberUpdatedState(YY.dark)
    val barOverride = LocalSystemBarOverride.current
    val barOwner = remember { Any() }
    DisposableEffect(barOverride, paper.isDark) {
        barOverride?.set(barOwner, paper.isDark, paper.isDark)
        onDispose { }
    }
    val hidesStatusBar by rememberPref(ImmersivePrefs.STATUS, true)
    LaunchedEffect(model.chromeShown, model.searchShown, model.immersive, hidesStatusBar, paper, latestAppDark) {
        val window = activity?.window ?: return@LaunchedEffect
        val controller = WindowCompat.getInsetsController(window, window.decorView)
        controller.isAppearanceLightStatusBars = !paper.isDark
        controller.isAppearanceLightNavigationBars = !paper.isDark
        controller.systemBarsBehavior = WindowInsetsControllerCompat.BEHAVIOR_SHOW_TRANSIENT_BARS_BY_SWIPE
        val show = model.chromeShown || model.searchShown || (!model.immersive && !hidesStatusBar)
        if (show) controller.show(WindowInsetsCompat.Type.statusBars()) else controller.hide(WindowInsetsCompat.Type.statusBars())
        if (!model.searchShown) controller.hide(WindowInsetsCompat.Type.ime())
        // 沉浸: the navigation bar goes too, until a swipe from the edge.
        if (model.immersive && !model.chromeShown) controller.hide(WindowInsetsCompat.Type.navigationBars()) else controller.show(WindowInsetsCompat.Type.navigationBars())
    }
    // Independent reading brightness: restores system control automatically on leaving the reader.
    val brightnessFollow by app.yuyue.design.rememberPref(ReaderBrightness.FOLLOW_KEY, true)
    val readerBrightness by app.yuyue.design.rememberPref(ReaderBrightness.VALUE_KEY, 0.6f)
    var eyeCare by app.yuyue.design.rememberPref(ReaderBrightness.EYE_CARE_KEY, false)
    val eyeCareAlpha by animateFloatAsState(
        targetValue = if (eyeCare && !EInk.on) (if (paper.isDark) 0.08f else 0.12f) else 0f,
        animationSpec = YYMotion.standard(),
        label = "eyeCare",
    )
    LaunchedEffect(activity, brightnessFollow, readerBrightness) {
        val window = activity?.window ?: return@LaunchedEffect
        val lp = window.attributes
        lp.screenBrightness = if (brightnessFollow) android.view.WindowManager.LayoutParams.BRIGHTNESS_OVERRIDE_NONE else readerBrightness.coerceIn(0.05f, 1f)
        window.attributes = lp
    }
    DisposableEffect(activity) {
        onDispose {
            val window = activity?.window ?: return@onDispose
            val lp = window.attributes
            if (lp.screenBrightness != android.view.WindowManager.LayoutParams.BRIGHTNESS_OVERRIDE_NONE) {
                lp.screenBrightness = android.view.WindowManager.LayoutParams.BRIGHTNESS_OVERRIDE_NONE
                window.attributes = lp
            }
        }
    }

    var thought by remember { mutableStateOf<Mark?>(null) }
    var translating by remember { mutableStateOf<String?>(null) }
    var webSearchRequest by remember { mutableStateOf<WebSearchRequest?>(null) }
    var readyVoicePickerShown by remember { mutableStateOf(false) }
    var pickedReadyVoiceId by remember { mutableStateOf<String?>(null) }
    var moreShown by remember { mutableStateOf(false) }
    var timerDirectShown by remember { mutableStateOf(false) }
    var toolbarSettingsShown by remember { mutableStateOf(false) }
    var tocInitialTab by remember { mutableIntStateOf(0) }
    var chromeActivity by remember { mutableIntStateOf(0) }

    val chromeBusy = moreShown || timerDirectShown || RestReminderManager.bannerVisible || toolbarSettingsShown || model.listenShown || model.settingsShown || model.tocShown
        || model.progressJumpShown || model.openImage != null
        || model.immersiveShown || model.rulesShown || model.colorRulesShown || model.quickColorText != null || model.txtShown
        || model.infoShown || model.companionShown || readyVoicePickerShown
        || model.searchShown || thought != null || translating != null || webSearchRequest != null || model.translatingSentence != null

    // 读书时通知不打扰: only active during foreground immersive reading; turns off on leaving the page
    // (even when background listening continues) or switching apps, without touching user-enabled DND.
    ImmersiveDoNotDisturbEffect(immersive = model.immersive, foreground = readerForeground)
    // Auto-hide summoned chrome after idle (4 s in Focus Reading, 5 s in normal reading)
    // so the full top & bottom bars never stay stuck over the page text.
    LaunchedEffect(model.chromeShown, chromeBusy, model.immersive, chromeActivity) {
        if (model.chromeShown && !chromeBusy) {
            kotlinx.coroutines.delay(if (model.immersive) 4000L else 5000L)
            if (model.chromeShown && !chromeBusy) model.chromeShown = false
        }
    }
    DisposableEffect(barOverride) {
        onDispose {
            val cleared = barOverride?.clear(barOwner) ?: true
            if (!cleared) return@onDispose
            val window = activity?.window ?: return@onDispose
            val controller = WindowCompat.getInsetsController(window, window.decorView)
            controller.isAppearanceLightStatusBars = !latestAppDark
            controller.isAppearanceLightNavigationBars = !latestAppDark
            controller.show(WindowInsetsCompat.Type.systemBars())
        }
    }

    val haze = rememberHazeState()
    val popupOpen = model.selection != null || model.openMark != null || model.lookup != null || model.speakerPick != null || model.openImage != null
    val topBarVisible = (model.chromeShown || model.searchShown) && !popupOpen
    val showsStepCapsule = model.stepMode && model.player != null && !model.chromeShown && !model.searchShown && !popupOpen && !chromeBusy
    var stepCapsuleX by rememberPref(STEP_CAPSULE_X_KEY, 1.0f)
    var stepGuideSeen by rememberPref(STEP_GUIDE_SEEN_KEY, false)
    if (showsStepCapsule && !stepGuideSeen) {
        StepGuideSentenceObserver(model = model, onGuided = { stepGuideSeen = true })
    }
    val stepSideClear = model.stepMode && model.player != null
    // Snap WebView side clearance directly instead of animating .padding around AndroidView(WebView) every spring frame.
    val stepStartPad = if (stepSideClear && stepCapsuleX < 0.5f) 26.dp else 0.dp
    val stepEndPad = if (stepSideClear && stepCapsuleX >= 0.5f) 26.dp else 0.dp

    CompositionLocalProvider(LocalStatusBarDark provides paper.isDark) {
        Box(Modifier.fillMaxSize().background(paper.bg)) {
            // AndroidView(WebView) inside hazeSource triggers a continuous 60fps functor invalidation
            // loop between Chromium's hardware layer and Haze's GraphicsLayer recording.
            Box(Modifier.fillMaxSize().padding(start = stepStartPad, end = stepEndPad)) {
                AndroidView({ model.pager.also { (it.parent as? android.view.ViewGroup)?.removeView(it) } }, Modifier.fillMaxSize())
                AutoReadingOverlay(model)
                PageTapHint(model, paper, blocked = chromeBusy || popupOpen)
            }
            if (model.effectiveMode == uniffi.yuyue_core.LayoutMode.SCROLLED && !model.isPodcast && !model.searchShown && !popupOpen) {
                ScrolledEdgeScrubber(
                    model = model,
                    paper = paper,
                    topInset = WindowInsets.statusBars.asPaddingValues().calculateTopPadding() + 18.dp,
                    bottomInset = WindowInsets.navigationBars.asPaddingValues().calculateBottomPadding() + 86.dp,
                    modifier = Modifier.padding(end = stepEndPad),
                )
            }
            Chrome(
                model = model,
                paper = paper,
                haze = haze,
                popupOpen = popupOpen,
                showsStepCapsule = showsStepCapsule,
                eyeCare = eyeCare,
                toggleEyeCare = { eyeCare = !eyeCare },
                openMore = { moreShown = true },
                openTimer = { timerDirectShown = true },
                openToc = { tocInitialTab = 0; model.tocShown = true },
                openNotes = { tocInitialTab = 2; model.tocShown = true },
                openReadyVoicePicker = { readyId ->
                    pickedReadyVoiceId = readyId
                    readyVoicePickerShown = true
                },
                onChromeActivity = { chromeActivity++ },
                close = close,
            )
            if (showsStepCapsule) {
                StepModeCapsule(
                    paper = paper,
                    playing = model.isPlaying,
                    showsGuide = !stepGuideSeen,
                    xRatio = stepCapsuleX,
                    onDockSideChange = { stepCapsuleX = it },
                    onPrevious = { model.step(false) },
                    onPlayPause = { model.togglePlay() },
                    onNext = { model.step(true) },
                    onReplay = { model.replayCurrentSentence() },
                    onExpandChrome = { model.chromeShown = true },
                    onDismissGuide = { stepGuideSeen = true },
                )
            }
            Cards(
                model = model,
                paper = paper,
                thought = { thought = it },
                translate = { translating = it },
                webSearch = { engine, q ->
                    model.dismissCards()
                    openWebSearch(context, engine, q) { req -> webSearchRequest = req }
                },
            )
            SpeakerLayer(model)
            WordCardHost(model)
            model.toast?.let {
                UndoToast(
                    it, undo = { model.undoToast() },
                    modifier = Modifier.align(Alignment.TopCenter).windowInsetsPadding(WindowInsets.statusBars)
                        .padding(start = 16.dp, end = 16.dp, top = if (topBarVisible) 52.dp else 6.dp, bottom = 6.dp),
                )
            }
            if (model.detail == null) app.yuyue.shelf.BookFailure(model.failure, close)
            else model.failure?.let { app.yuyue.shelf.FailureDialog(it) { model.failure = null } }
            var lastOpenImage by remember { mutableStateOf<ReaderImage?>(null) }
            if (model.openImage != null) lastOpenImage = model.openImage
            val reduceLightbox = YYMotion.isReduceMotion() || EInk.on
            AnimatedVisibility(
                visible = model.openImage != null,
                enter = YYMotion.popoverIn(TransformOrigin.Center, reduceLightbox),
                exit = YYMotion.popoverOut(TransformOrigin.Center, reduceLightbox),
            ) {
                lastOpenImage?.let { img ->
                    ReaderImageLightbox(
                        image = img,
                        core = library.core,
                        bookID = bookID,
                        paper = paper,
                        dismiss = { model.openImage = null },
                    )
                }
            }
            if (eyeCareAlpha > 0.001f) {
                Box(Modifier.fillMaxSize().background(Color(0xFFF5A63B).copy(alpha = eyeCareAlpha)))
            }
        }

        var companionSettings by remember { mutableStateOf(false) }
        var translateSettings by remember { mutableStateOf(false) }
        var companionVersion by remember { mutableStateOf(0) }
        LaunchedEffect(companionSettings, translateSettings) {
            if (!companionSettings && !translateSettings) companionVersion++
        }

        AutoPageControls(model, chromeBusy || companionSettings || translateSettings)
        if (moreShown) {
            ReaderMoreSheet(
                model = model,
                openNotes = {
                    tocInitialTab = 2
                    model.tocShown = true
                },
                openToolbarSettings = {
                    toolbarSettingsShown = true
                },
                openTranslateSettings = {
                    translateSettings = true
                },
                dismiss = { moreShown = false },
            )
        }
        if (toolbarSettingsShown) {
            ReaderToolbarDialog(paper = paper) {
                toolbarSettingsShown = false
            }
        }
        if (timerDirectShown) {
            ReaderTimerSheet(model = model) {
                timerDirectShown = false
            }
        }
        if (model.tocShown) TocSheet(model, initialTab = tocInitialTab) { model.tocShown = false }
        if (model.settingsShown) TypesetSheet(model) { model.settingsShown = false }
        if (model.listenShown) ListenSheet(model) { model.listenShown = false }
        if (model.castShown) {
            val sec = (model.player?.spot?.section ?: model.section).coerceAtLeast(0).toUInt()
            val lang = model.player?.language ?: model.detail?.summary?.language ?: "zh-Hans"
            CastStudioSheet(
                core = library.core,
                dataDir = library.dataDir,
                bookId = bookID,
                bookTitle = model.detail?.summary?.title.orEmpty(),
                section = sec,
                chapterTitle = model.chapterTitle.orEmpty(),
                language = lang,
                player = model.player,
                initialCharId = model.castInitialCharId,
                onChanged = { model.castChanged() },
                onClose = {
                    model.castShown = false
                    model.castInitialCharId = null
                },
            )
        }
        if (model.theatreShown) {
            val sec = (model.player?.spot?.section ?: model.section).coerceAtLeast(0).toUInt()
            val lang = model.player?.language ?: model.detail?.summary?.language ?: "zh-Hans"
            TheatreRootSheet(
                core = library.core,
                dataDir = library.dataDir,
                bookId = bookID,
                bookTitle = model.detail?.summary?.title.orEmpty(),
                coverPath = model.detail?.summary?.coverPath,
                sections = model.detail?.sections.orEmpty(),
                toc = model.detail?.toc.orEmpty(),
                currentSection = sec,
                language = lang,
                player = model.player,
                onJumpToProse = { targetSec, sent ->
                    model.jump(targetSec.toInt(), sent)
                },
                onClose = { model.theatreShown = false },
            )
        }
        model.shadowingRequest?.let { req ->
            ShadowingPracticeSheet(req) { model.shadowingRequest = null }
        }
        if (model.immersiveShown) ImmersiveSheet(model) { model.immersiveShown = false }
        if (model.rulesShown) ReplaceRulesSheet(library.core, bookID, changed = model::reloadBookText) { model.rulesShown = false }
        model.quickColorText?.let { pickedText ->
            QuickColorRuleSheet(
                core = library.core,
                bookID = bookID,
                rawText = pickedText,
                onChanged = { model.pager.refreshColorLayers() },
                onToast = { toast -> model.show(toast) },
                onOpenFullEditor = { draft ->
                    model.quickColorText = null
                    model.pendingColorRuleDraft = draft
                    model.colorRulesShown = true
                },
                dismiss = { model.quickColorText = null },
            )
        }
        if (model.colorRulesShown) {
            ColorRulesSheet(
                core = library.core,
                bookID = bookID,
                initialDraft = model.pendingColorRuleDraft,
                changed = { model.pager.refreshColorLayers() },
            ) {
                model.colorRulesShown = false
                model.pendingColorRuleDraft = null
            }
        }
        if (model.txtShown) TxtLayoutSheet(library, bookID, model.detail?.summary?.title ?: "", jump = { section ->
            model.txtShown = false
            model.jump(section, 0)
        }, rebuilt = {
            // The book was built again: closed and opened afresh, at the place the core carried over.
            model.txtShown = false
            close()
            library.scope.launch { kotlinx.coroutines.delay(150); library.presented = bookID }
        }) { model.txtShown = false }
        if (model.infoShown) library.books.firstOrNull { it.id == bookID }?.let { app.yuyue.shelf.BookInfoSheet(library, it) { model.infoShown = false } }
        if (model.companionShown) app.yuyue.companion.CompanionSheet(model, settings = { companionSettings = true }) { model.companionShown = false }
        val activeTranslating = translating ?: model.translatingSentence
        activeTranslating?.let { text ->
            TranslateSheet(model, text, companionVersion, openSettings = { translateSettings = true }) {
                translating = null
                model.translatingSentence = null
            }
        }
        webSearchRequest?.let { req ->
            WebSearchSheet(model = model, initial = req) {
                webSearchRequest = null
            }
        }
        if (translateSettings) {
            TranslateSettingsSheet(
                core = library.core,
                openCompanionSettings = {
                    translateSettings = false
                    companionSettings = true
                },
                dismiss = { translateSettings = false },
            )
        }
        if (companionSettings) app.yuyue.companion.CompanionSettingsSheet { companionSettings = false }
        model.adjustingSentence?.let { (sec, sen) ->
            TimingAdjustSheet(model, sec, sen) { model.adjustingSentence = null }
        }
        model.player?.let { PlayerFailure(it) }
        val thermalNotice = model.player?.thermalNotice
        LaunchedEffect(thermalNotice) {
            if (!thermalNotice.isNullOrEmpty()) {
                model.show(Library.Toast(Library.Toast.Icon.Error, thermalNotice, ""))
            }
        }
        if (readyVoicePickerShown) {
            model.player?.let { player ->
                val lang = player.language
                val sec = player.spot?.section ?: model.section
                val curSentence = player.spot?.sentence ?: model.sentence
                val nextLine = remember(sec, curSentence) {
                    val all = runCatching { model.core.spokenSentences(model.bookID, sec.toUInt()) }.getOrDefault(emptyList())
                    all.drop(curSentence + 1).firstOrNull { s -> s.any { it.isLetterOrDigit() } }
                        ?: all.getOrNull(curSentence)?.takeIf { s -> s.any { it.isLetterOrDigit() } }
                }
                var currentVoice by remember(lang) { mutableStateOf<app.yuyue.speech.BookVoice?>(null) }
                LaunchedEffect(lang, player.spot?.section) {
                    currentVoice = player.currentVoice(lang)
                }
                val keepLabel = currentVoice?.let {
                    t("暂不更换，继续用「%@」", app.yuyue.speech.Voices.title(it))
                } ?: t("暂不更换")
                VoicePickerSheet(
                    core = model.core,
                    dataDir = model.library.dataDir,
                    bookID = model.bookID,
                    bookTitle = model.detail?.summary?.title,
                    language = lang,
                    selectedId = currentVoice?.id,
                    nextBookSentence = nextLine,
                    readyVoiceId = pickedReadyVoiceId ?: player.readyOfflineVoice?.id,
                    keepCurrentLabel = keepLabel,
                    onSelect = { v ->
                        val prevId = currentVoice?.id
                        player.choose(v, lang)
                        readyVoicePickerShown = false
                        pickedReadyVoiceId = null
                        if (prevId != v.id) {
                            model.show(
                                Library.Toast(
                                    Library.Toast.Icon.Check,
                                    t("已切换为「%@」", app.yuyue.speech.Voices.title(v)),
                                    t("从当前句继续"),
                                )
                            )
                        }
                    },
                    dismiss = {
                        readyVoicePickerShown = false
                        pickedReadyVoiceId = null
                        player.dismissReadyOfflineVoice()
                    },
                )
            } ?: run {
                readyVoicePickerShown = false
                pickedReadyVoiceId = null
            }
        }
        thought?.let { mark ->
            ThoughtDialog(
                initial = mark.note ?: "",
                quote = mark.text,
                currentStyle = mark.style,
                onCopy = { model.copyText(it) },
                onStyleChange = { model.setStyle(it, mark) },
            ) { text ->
                if (text != null) model.setNote(text, mark)
                thought = null
            }
        }
    }
}

/** A paper-tinted glass shape over the page, opaque in 墨水屏模式. */
@Composable
private fun Modifier.glass(paper: YYPaper, @Suppress("UNUSED_PARAMETER") haze: HazeState, shape: androidx.compose.ui.graphics.Shape = CircleShape): Modifier {
    val eink = EInk.on
    if (eink) {
        return this.clip(shape).background(paper.bg).border(1.dp, paper.ink, shape)
    }
    return this.shadow(if (paper.isDark) 6.dp else 10.dp, shape, ambientColor = Color.Black.copy(alpha = 0.08f), spotColor = Color.Black.copy(alpha = 0.14f))
        .clip(shape)
        .background(paper.glass.copy(alpha = 0.92f))
        .border(0.5.dp, if (paper.isDark) Color.White.copy(alpha = 0.10f) else paper.line, shape)
}

private enum class BottomBarMode {
    Search, FullCapsule, MiniOrb, Footer, None
}

@OptIn(ExperimentalSharedTransitionApi::class)
@Composable
private fun Chrome(
    model: ReaderModel,
    paper: YYPaper,
    haze: HazeState,
    popupOpen: Boolean,
    showsStepCapsule: Boolean,
    eyeCare: Boolean,
    toggleEyeCare: () -> Unit,
    openMore: () -> Unit,
    openTimer: () -> Unit,
    openToc: () -> Unit,
    openNotes: () -> Unit,
    openReadyVoicePicker: (String) -> Unit,
    onChromeActivity: () -> Unit,
    close: () -> Unit,
) {
    val toolbarConfig = rememberReaderToolbarConfig()
    val hidesProgress by rememberPref(ImmersivePrefs.PROGRESS, true)
    val keepsLine by rememberPref(ImmersivePrefs.LINE, true)
    val hidesFooter by rememberPref(ImmersivePrefs.FOOTER, false)
    val showsNormalHairline by rememberPref(ImmersivePrefs.NORMAL_HAIRLINE, false)
    val format = model.detail?.summary?.format
    val isPdf = format == BookFormat.PDF
    val isPodcast = format == BookFormat.PODCAST
    val eink = EInk.on
    val visibleTopTools = remember(toolbarConfig, isPdf, isPodcast, eink) {
        ReaderToolbarPrefs.visibleTop(toolbarConfig, isPdf = isPdf, isPodcast = isPodcast, eink = eink)
    }
    val visibleThumbTool = remember(toolbarConfig, isPdf, isPodcast, eink) {
        ReaderToolbarPrefs.visibleThumb(toolbarConfig, isPdf = isPdf, isPodcast = isPodcast, eink = eink)
    }
    val runTool: (ReaderTool) -> Unit = { tool ->
        when (tool) {
            ReaderTool.Search -> {
                model.chromeShown = false
                model.searchShown = true
            }
            ReaderTool.Bookmark -> {
                onChromeActivity()
                model.toggleBookmark()
            }
            ReaderTool.Companion -> {
                model.chromeShown = false
                model.companionShown = true
            }
            ReaderTool.Notes -> openNotes()
            ReaderTool.Translate -> {
                onChromeActivity()
                model.setTranslateShown(model.translateMode == TranslateMode.OFF)
            }
            ReaderTool.DayNight -> {
                onChromeActivity()
                PaperAppearance.togglePolarity(model.settings) { model.update(it) }
            }
            ReaderTool.Immersive -> {
                model.chromeShown = false
                model.immersive = !model.immersive
            }
            ReaderTool.EyeCare -> {
                onChromeActivity()
                toggleEyeCare()
            }
        }
    }
    // 跳过了片头: offered for 5 seconds.
    val head = model.player?.skippedHead
    LaunchedEffect(head) {
        if (head != null) { kotlinx.coroutines.delay(5000); model.player.dismissHead() }
    }
    val topShown = (model.chromeShown || model.searchShown || model.progressJumpShown) && !popupOpen
    val reduce = YYMotion.isReduceMotion()
    // The banners move down and up with the bar rather than jumping under it.
    val bannerTop by androidx.compose.animation.core.animateDpAsState(if (topShown) 52.dp else 6.dp, YYMotion.standard(), label = "bannerTop")
    Box(Modifier.fillMaxSize()) {
        val restBanner = RestReminderManager.bannerVisible && !popupOpen
        AnimatedVisibility(
            visible = restBanner,
            modifier = Modifier.align(Alignment.TopCenter),
            enter = YYMotion.barIn(true, reduce),
            exit = YYMotion.barOut(true, reduce),
        ) {
            RestReminderBanner(
                paper = paper,
                intervalMinutes = RestReminderManager.intervalMinutes,
                onSnooze = { RestReminderManager.snooze() },
                onAcknowledge = { RestReminderManager.acknowledge() },
                modifier = Modifier
                    .windowInsetsPadding(WindowInsets.statusBars)
                    .padding(top = bannerTop)
                    .padding(horizontal = 16.dp),
            )
        }
        val chapterBanner = !restBanner && model.chapterOnlyHere && !model.searchShown && !popupOpen
        AnimatedVisibility(chapterBanner, Modifier.align(Alignment.TopCenter), enter = androidx.compose.animation.fadeIn(YYMotion.standard()), exit = androidx.compose.animation.fadeOut(YYMotion.exit())) {
            // 只按章跟着走: over a chapter the recording doesn't line up with sentence by sentence.
            Row(
                Modifier.windowInsetsPadding(WindowInsets.statusBars)
                    .padding(top = bannerTop).padding(horizontal = 16.dp).widthIn(max = 520.dp)
                    .clip(RoundedCornerShape(10.dp)).background(paper.line.copy(alpha = 0.55f)).heightIn(min = 44.dp).padding(start = 12.dp, end = 4.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                Text(t("这一章录音和书对不上逐句，只按章跟着走"), fontSize = 12.sp, color = paper.ink2, maxLines = 1, overflow = androidx.compose.ui.text.style.TextOverflow.Ellipsis, modifier = Modifier.weight(1f, fill = false))
                app.yuyue.design.YYButton(t("校准一句"), size = app.yuyue.design.ButtonSize.Small, modifier = Modifier.padding(start = 8.dp)) { model.calibrateChapter() }
            }
        }
        AnimatedVisibility(!chapterBanner && model.textVersion && topShown && !model.searchShown, Modifier.align(Alignment.TopCenter), enter = YYMotion.barIn(true, reduce), exit = YYMotion.barOut(true, reduce)) {
            // 文字版: made from a recording's words, so the page says so.
            Row(
                Modifier.windowInsetsPadding(WindowInsets.statusBars)
                    .padding(top = 52.dp).padding(horizontal = 16.dp)
                    .clip(RoundedCornerShape(10.dp)).background(paper.line.copy(alpha = 0.55f)).heightIn(min = 36.dp).padding(horizontal = 12.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                val polishing = app.yuyue.speech.TextPolishRuns.states[model.bookID]
                val fixed = app.yuyue.speech.TextPolishRuns.fixed(model.bookID)
                val label = when {
                    polishing is app.yuyue.speech.TextPolishRuns.State.Running -> t("正在整理 · %lld / %lld 段 · 改了 %lld 处", polishing.done.toLong(), polishing.of.toLong(), polishing.fixed.toLong())
                    polishing is app.yuyue.speech.TextPolishRuns.State.Failed -> polishing.why
                    fixed != null -> t("整理过了，改了 %lld 处同音字和人名，可能还有错字", fixed.toLong())
                    else -> t("这是录音转出来的文字，可能有错字")
                }
                Text(label, fontSize = 12.sp, color = paper.ink2, style = YY.tnum, maxLines = 1, modifier = Modifier.weight(1f, fill = false))
                // 整理错字: only with a model connected (书伴).
                if (polishing is app.yuyue.speech.TextPolishRuns.State.Running) {
                    app.yuyue.design.YYButton(t("停止"), size = app.yuyue.design.ButtonSize.Small, modifier = Modifier.padding(start = 8.dp)) { app.yuyue.speech.TextPolishRuns.stop(model.bookID) }
                } else if (fixed == null && app.yuyue.speech.CastScriptWorker.llmConfig != null) {
                    app.yuyue.design.YYButton(t("整理错字"), size = app.yuyue.design.ButtonSize.Small, modifier = Modifier.padding(start = 8.dp)) { app.yuyue.speech.TextPolishRuns.start(model.library, model.bookID) }
                }
            }
        }
        AnimatedVisibility(topShown, enter = YYMotion.barIn(fromTop = true, reduce), exit = YYMotion.barOut(toTop = true, reduce), modifier = Modifier.align(Alignment.TopCenter)) {
            // The page fades out under the bar, so a chapter title never shows through the title pill.
            val edge = Brush.verticalGradient(0f to paper.bg, 0.72f to paper.bg, 1f to paper.bg.copy(alpha = 0f))
            Column(
                Modifier.fillMaxWidth().background(edge).padding(bottom = 16.dp),
                horizontalAlignment = Alignment.CenterHorizontally,
            ) {
                Box(Modifier.windowInsetsPadding(WindowInsets.statusBars).padding(horizontal = 12.dp).padding(top = 4.dp).widthIn(max = 560.dp)) {
                    androidx.compose.animation.AnimatedContent(
                        targetState = model.searchShown,
                        transitionSpec = { YYMotion.swap(reduce) },
                        label = "readerTopBarMode",
                    ) { searching ->
                        if (searching) {
                            SearchField(model, paper, haze)
                        } else {
                            TopBar(
                                model = model,
                                paper = paper,
                                haze = haze,
                                tools = visibleTopTools,
                                eyeCare = eyeCare,
                                onTool = runTool,
                                openMore = openMore,
                                close = close,
                            )
                        }
                    }
                }
                if (!model.searchShown && !RestReminderManager.bannerVisible) {
                    ReaderTimerStatusPill(
                        player = model.player,
                        paper = paper,
                        onClick = {
                            onChromeActivity()
                            openTimer()
                        },
                        modifier = Modifier.padding(top = 6.dp),
                    )
                }
            }
        }
        AnimatedVisibility(
            visible = model.progressJumpShown && !model.searchShown && !popupOpen,
            enter = YYMotion.popoverIn(TransformOrigin(0.5f, 0f), reduce),
            exit = YYMotion.popoverOut(TransformOrigin(0.5f, 0f), reduce),
            modifier = Modifier.fillMaxSize(),
        ) {
            Box(Modifier.fillMaxSize()) {
                Box(
                    Modifier
                        .fillMaxSize()
                        .clickable(
                            interactionSource = remember { MutableInteractionSource() },
                            indication = null,
                        ) {
                            model.progressJumpShown = false
                        },
                )
                Box(
                    Modifier
                        .align(Alignment.TopCenter)
                        .windowInsetsPadding(WindowInsets.statusBars)
                        .padding(top = 56.dp, start = 14.dp, end = 14.dp)
                        .widthIn(max = 420.dp),
                ) {
                    ProgressJumpCard(
                        model = model,
                        paper = paper,
                        initialEditing = model.progressJumpEditing,
                        onDismiss = { model.progressJumpShown = false },
                    )
                }
            }
        }
        // Mutually exclusive bottom chrome state:
        // - Search → SearchCapsule
        // - Center tap / actionable recording alert / reading aloud (unless tucked) → single unified FullCapsule
        // - Manual tuck / scrolling while listening → corner MiniListenOrb
        // - Pure reading (non-immersive) → quiet single-line ReadingFooter clear of text
        val bottomMode = when {
            popupOpen -> BottomBarMode.None
            model.searchShown -> BottomBarMode.Search
            showsStepCapsule && model.capsuleAlert == null ->
                if (!model.immersive && !hidesFooter && !model.barsAway) BottomBarMode.Footer else BottomBarMode.None
            model.playerTucked && model.capsuleAlert == null -> BottomBarMode.MiniOrb
            model.chromeShown || (model.capsuleAlert != null && !model.immersive && !model.barsAway) -> BottomBarMode.FullCapsule
            !model.immersive && model.isPlaying -> if (model.barsAway) BottomBarMode.MiniOrb else BottomBarMode.FullCapsule
            !model.immersive && !hidesFooter && !model.barsAway -> BottomBarMode.Footer
            else -> BottomBarMode.None
        }
        Column(
            Modifier.align(Alignment.BottomCenter).windowInsetsPadding(WindowInsets.navigationBars).padding(bottom = 4.dp).fillMaxWidth(),
            horizontalAlignment = Alignment.CenterHorizontally,
        ) {
        SharedTransitionLayout(
            Modifier.padding(horizontal = 12.dp).widthIn(max = 560.dp),
        ) {
        val sharedScope = this@SharedTransitionLayout
        val listenDock = rememberSharedContentState(key = "listenDock")
        Column(
            Modifier.fillMaxWidth(),
            horizontalAlignment = Alignment.CenterHorizontally,
        ) {
            var lastBottomMode by remember { mutableStateOf(bottomMode) }
            val fromOrb = lastBottomMode == BottomBarMode.MiniOrb
            val toOrb = bottomMode == BottomBarMode.MiniOrb
            SideEffect { lastBottomMode = bottomMode }
            val tuckBounds = spring<Rect>(
                dampingRatio = Spring.DampingRatioNoBouncy,
                stiffness = 380f,
            )
            val pillsAllowed = !model.barsAway && !model.immersive && !model.searchShown && !popupOpen
            val back = model.returnTo?.takeIf { pillsAllowed }
            var lastBack by remember { mutableStateOf(back) }
            if (back != null) lastBack = back
            AnimatedVisibility(back != null, enter = YYMotion.barIn(false, reduce), exit = YYMotion.barOut(false, reduce)) { lastBack?.let { (_, page) ->
                val dirIcon = if (model.returnDirection == ProgressReturnDirection.Up) Icons.arrowUp else Icons.arrowDown
                val dirTint = if (EInk.on) paper.ink else if (paper.isDark) app.yuyue.design.LocalTint.current.paperAccentDark else app.yuyue.design.LocalTint.current.paperAccentLight
                Row(
                    Modifier.padding(bottom = if (bottomMode == BottomBarMode.Footer) 10.dp else 8.dp).glass(paper, haze),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    Row(
                        Modifier
                            .pressable(scale = 0.97f, role = null) { model.goBack() }
                            .padding(start = 13.dp, end = 6.dp, top = 8.dp, bottom = 8.dp),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(5.dp),
                    ) {
                        Icon(dirIcon, null, tint = dirTint, modifier = Modifier.size(14.dp))
                        Text(page?.let { t("回到第 %lld 页", it) } ?: t("回到原处"), fontSize = 13.sp, fontWeight = FontWeight.SemiBold, color = paper.ink, style = YY.tnum)
                    }
                    Box(Modifier.width(0.5.dp).height(14.dp).background(paper.ink.copy(alpha = 0.16f)))
                    Box(
                        Modifier
                            .size(width = 30.dp, height = 34.dp)
                            .clip(CircleShape)
                            .clickable(onClickLabel = t("保持当前位置")) { model.dismissReturn() },
                        contentAlignment = Alignment.Center,
                    ) {
                        Icon(Icons.close, t("保持当前位置"), tint = paper.ink.copy(alpha = 0.5f), modifier = Modifier.size(11.dp))
                    }
                }
            } }
            val flag = model.narrationFlag?.takeIf { !popupOpen }
            var lastFlag by remember { mutableStateOf(flag) }
            if (flag != null) lastFlag = flag
            AnimatedVisibility(flag != null, enter = YYMotion.barIn(false, reduce), exit = YYMotion.barOut(false, reduce)) {
                lastFlag?.let { f -> NarrationFlagCard(f, letBe = { model.letFlagBe() }, adjust = { model.adjustFlag() }) }
            }
            val elsewhere = model.elsewhere?.takeIf { !model.searchShown && !popupOpen }
            var lastElsewhere by remember { mutableStateOf(elsewhere) }
            if (elsewhere != null) lastElsewhere = elsewhere
            AnimatedVisibility(elsewhere != null, enter = YYMotion.barIn(false, reduce), exit = YYMotion.barOut(false, reduce)) {
                lastElsewhere?.let { e ->
                    ReaderElsewhereCard(
                        elsewhere = e,
                        stay = { model.dismissElsewhere() },
                        jump = { model.jumpElsewhere() },
                    )
                }
            }
            val openNote = model.openNote?.takeIf { !model.searchShown && !popupOpen }
            var lastNote by remember { mutableStateOf(openNote) }
            if (openNote != null) lastNote = openNote
            AnimatedVisibility(openNote != null, enter = YYMotion.barIn(false, reduce), exit = YYMotion.barOut(false, reduce)) {
                lastNote?.let { note ->
                    ReaderFootnoteCard(
                        open = note,
                        bookTitle = model.detail?.summary?.title ?: "",
                        toNotes = { model.goToNotes() },
                        done = { model.dismissNote() },
                    )
                }
            }
            val sleep = model.sleepReturn?.takeIf { elsewhere == null && openNote == null && !popupOpen }
            var lastSleep by remember { mutableStateOf(sleep) }
            if (sleep != null) lastSleep = sleep
            AnimatedVisibility(sleep != null, enter = YYMotion.barIn(false, reduce), exit = YYMotion.barOut(false, reduce)) {
                lastSleep?.let { r -> SleepReturnCard(r.whenText, "${r.chapter} ${r.at}", paper, haze) { model.answerSleepReturn(it) } }
            }
            val readyVoice = model.player?.readyOfflineVoice?.takeIf { !model.searchShown && !popupOpen }
            var lastReadyVoice by remember { mutableStateOf(readyVoice) }
            if (readyVoice != null) lastReadyVoice = readyVoice
            AnimatedVisibility(
                readyVoice != null,
                modifier = Modifier.align(Alignment.End),
                enter = YYMotion.barIn(false, reduce),
                exit = YYMotion.barOut(false, reduce),
            ) {
                lastReadyVoice?.let { ready ->
                    ReadyOfflineVoiceOrb(
                        voiceId = ready.id,
                        voiceName = app.yuyue.speech.Voices.title(ready),
                        paper = paper,
                        haze = haze,
                        openPicker = { openReadyVoicePicker(ready.id) },
                        dismiss = { model.player?.dismissReadyOfflineVoice() },
                        modifier = Modifier.padding(bottom = if (bottomMode == BottomBarMode.None) 12.dp else 10.dp),
                    )
                }
            }
            model.pager.bottomClearanceDp = when (bottomMode) {
                BottomBarMode.Search, BottomBarMode.FullCapsule -> 68f
                BottomBarMode.MiniOrb -> 48f
                BottomBarMode.Footer -> 28f
                BottomBarMode.None -> 16f
            }
            AnimatedVisibility(
                bottomMode == BottomBarMode.Search || bottomMode == BottomBarMode.FullCapsule,
                enter = if (fromOrb) fadeIn(YYMotion.standard()) else YYMotion.barIn(fromTop = false, reduce),
                exit = if (toOrb) fadeOut(YYMotion.standard()) else YYMotion.barOut(toTop = false, reduce),
            ) {
                if (model.searchShown) {
                    SearchCapsule(model, paper, haze)
                } else {
                    Box(
                        if (reduce) Modifier else with(sharedScope) {
                            Modifier.sharedBounds(
                                listenDock,
                                animatedVisibilityScope = this@AnimatedVisibility,
                                enter = fadeIn(YYMotion.standard()),
                                exit = fadeOut(YYMotion.standard()),
                                boundsTransform = { _, _ -> tuckBounds },
                                resizeMode = SharedTransitionScope.ResizeMode.RemeasureToBounds,
                            )
                        }
                    ) {
                        val capsuleContent: @Composable () -> Unit = {
                            Capsule(model, paper, haze, reduce, openToc, onChromeActivity)
                        }
                        if (visibleThumbTool != null) {
                            val outerDir = LocalLayoutDirection.current
                            CompositionLocalProvider(LocalLayoutDirection provides LayoutDirection.Ltr) {
                                Row(
                                    modifier = Modifier.fillMaxWidth(),
                                    verticalAlignment = Alignment.CenterVertically,
                                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                                ) {
                                    if (toolbarConfig.thumbSide == ThumbSide.Left) {
                                        ReaderThumbOrb(
                                            tool = visibleThumbTool,
                                            model = model,
                                            paper = paper,
                                            haze = haze,
                                            eyeCare = eyeCare,
                                            onClick = { runTool(visibleThumbTool) },
                                        )
                                    }
                                    Box(Modifier.weight(1f)) {
                                        CompositionLocalProvider(LocalLayoutDirection provides outerDir) {
                                            capsuleContent()
                                        }
                                    }
                                    if (toolbarConfig.thumbSide == ThumbSide.Right) {
                                        ReaderThumbOrb(
                                            tool = visibleThumbTool,
                                            model = model,
                                            paper = paper,
                                            haze = haze,
                                            eyeCare = eyeCare,
                                            onClick = { runTool(visibleThumbTool) },
                                        )
                                    }
                                }
                            }
                        } else {
                            capsuleContent()
                        }
                    }
                }
            }
            AnimatedVisibility(
                bottomMode == BottomBarMode.MiniOrb,
                modifier = Modifier.align(if (model.playerTuckOnRight) Alignment.End else Alignment.Start),
                enter = fadeIn(YYMotion.standard()),
                exit = fadeOut(YYMotion.exit()),
            ) {
                Box(
                    if (reduce) Modifier else with(sharedScope) {
                        Modifier.sharedBounds(
                            listenDock,
                            animatedVisibilityScope = this@AnimatedVisibility,
                            enter = fadeIn(YYMotion.standard()),
                            exit = fadeOut(YYMotion.standard()),
                            boundsTransform = { _, _ -> tuckBounds },
                            resizeMode = SharedTransitionScope.ResizeMode.RemeasureToBounds,
                        )
                    }
                ) {
                    MiniListenOrb(model, paper, haze)
                }
            }
            val showImmersiveText = bottomMode == BottomBarMode.None && !popupOpen && model.immersive && !hidesProgress
            AnimatedVisibility(showImmersiveText, enter = fadeIn(YYMotion.standard()), exit = fadeOut(YYMotion.exit())) {
                val footerModeRaw by rememberPref(ReaderFooterMode.STORAGE_KEY, ReaderFooterMode.BookPage.raw)
                Text(
                    model.footerProgressText(ReaderFooterMode.of(footerModeRaw)),
                    fontSize = 12.sp,
                    color = paper.ink2,
                    style = YY.tnum,
                    modifier = Modifier.padding(bottom = 2.dp),
                )
            }
        }
        }
        AnimatedVisibility(
            bottomMode == BottomBarMode.Footer,
            enter = fadeIn(YYMotion.standard()),
            exit = fadeOut(YYMotion.exit()),
        ) {
            val footerModifier = Modifier.fillMaxWidth().padding(horizontal = maxOf(12, model.activeSideMargin.roundToInt()).dp)
            ReadingFooter(model, paper, footerModifier)
        }
        val showHairline = !popupOpen && !model.chromeShown && !model.searchShown && (
            (model.immersive && bottomMode == BottomBarMode.None && hidesProgress && keepsLine) ||
            (!model.immersive && showsNormalHairline && !model.barsAway && (bottomMode == BottomBarMode.Footer || bottomMode == BottomBarMode.None))
        )
        AnimatedVisibility(
            showHairline,
            enter = fadeIn(YYMotion.standard()),
            exit = fadeOut(YYMotion.exit()),
        ) {
            val frac = model.bookFraction.toFloat().coerceIn(0f, 1f)
            val lineColor = paper.ink.copy(alpha = 0.25f)
            Box(Modifier.fillMaxWidth().height(1.5.dp).drawBehind {
                if (frac > 0f) drawRect(lineColor, size = Size(size.width * frac, size.height))
            })
        }
        }
    }
}

private data class ReaderToolVisual(
    val icon: ImageVector,
    val label: String,
    val tint: Color,
)

@Composable
private fun readerToolVisual(tool: ReaderTool, model: ReaderModel, paper: YYPaper, eyeCare: Boolean): ReaderToolVisual {
    val eink = EInk.on
    val activeTint = if (eink) paper.ink else YY.tint.accent
    return when (tool) {
        ReaderTool.Search -> ReaderToolVisual(Icons.search, t("搜索这本书"), paper.ink)
        ReaderTool.Bookmark -> {
            val on = model.bookmarkHere != null
            ReaderToolVisual(
                if (on) Icons.bookmark else Icons.bookmarkOutline,
                if (on) t("取消书签") else t("加书签"),
                if (on) activeTint else paper.ink,
            )
        }
        ReaderTool.Companion -> ReaderToolVisual(Icons.sparkle, t("AI 书伴"), paper.ink)
        ReaderTool.Notes -> ReaderToolVisual(Icons.docText, t("本书笔记"), paper.ink)
        ReaderTool.Translate -> {
            val on = model.translateMode != TranslateMode.OFF
            ReaderToolVisual(
                Icons.translate,
                if (on) t("收起译文") else t("双语译文"),
                if (on) activeTint else paper.ink,
            )
        }
        ReaderTool.DayNight -> {
            val dark = PaperAppearance.resolve(model.settings).isDark
            ReaderToolVisual(
                if (dark) Icons.appearance else Icons.moon,
                if (dark) t("切换日间") else t("切换夜间"),
                paper.ink,
            )
        }
        ReaderTool.Immersive -> {
            val on = model.immersive
            ReaderToolVisual(
                Icons.viewfinder,
                if (on) t("退出沉浸阅读") else t("沉浸阅读"),
                if (on) activeTint else paper.ink,
            )
        }
        ReaderTool.EyeCare -> {
            ReaderToolVisual(
                Icons.eye,
                if (eyeCare) t("关闭护眼柔光") else t("开启护眼柔光"),
                if (eyeCare) activeTint else paper.ink,
            )
        }
    }
}

@Composable
private fun TopBar(
    model: ReaderModel,
    paper: YYPaper,
    haze: HazeState,
    tools: List<ReaderTool>,
    eyeCare: Boolean,
    onTool: (ReaderTool) -> Unit,
    openMore: () -> Unit,
    close: () -> Unit,
) {
    val totalPages = model.totalEstimatedPages
    val line = listOfNotNull(
        model.chapterTitle?.takeIf { it != model.detail?.summary?.title },
        model.bookPage?.let { t("第 %lld / %lld 页", it, totalPages) },
    ).joinToString(" · ")
    val pct = (model.bookFraction * 100.0).roundToInt()
    val accent = if (EInk.on) paper.ink else if (paper.isDark) app.yuyue.design.LocalTint.current.paperAccentDark else app.yuyue.design.LocalTint.current.paperAccentLight
    Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
        Box(Modifier.defaultMinSize(minWidth = 44.dp, minHeight = 44.dp).glass(paper, haze).pressable(label = t("返回书架"), scale = 0.92f, onClick = close), contentAlignment = Alignment.Center) {
            Icon(Icons.back, t("返回书架"), tint = paper.ink, modifier = Modifier.size(20.dp))
        }
        Column(
            Modifier
                .weight(1f)
                .heightIn(min = 40.dp)
                .glass(paper, haze)
                .pressable(label = t("调节进度或跳页"), scale = 0.97f) {
                    model.progressJumpEditing = false
                    model.progressJumpShown = !model.progressJumpShown
                }
                .padding(horizontal = 12.dp, vertical = 4.dp),
            horizontalAlignment = Alignment.CenterHorizontally,
            verticalArrangement = Arrangement.Center,
        ) {
            Text(model.detail?.summary?.title ?: "", fontSize = 13.sp, fontWeight = FontWeight.SemiBold, color = paper.ink, maxLines = 1, overflow = TextOverflow.Ellipsis)
            val translateProg = model.translateProgress
            if (translateProg != null) {
                Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(5.dp)) {
                    androidx.compose.material3.CircularProgressIndicator(
                        modifier = Modifier.size(10.dp),
                        strokeWidth = 1.4.dp,
                        color = accent,
                    )
                    Text(
                        if (translateProg.total > 0) t("正在翻译 %lld/%lld", translateProg.completed, translateProg.total)
                        else t("正在翻译…"),
                        fontSize = 11.sp,
                        fontWeight = FontWeight.Medium,
                        color = accent,
                        style = YY.tnum,
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis,
                    )
                }
            } else {
                Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(4.dp)) {
                    if (line.isNotEmpty()) {
                        Text(line, fontSize = 11.sp, color = paper.ink2, style = YY.tnum, maxLines = 1, overflow = TextOverflow.Ellipsis, modifier = Modifier.weight(1f, fill = false))
                        Text("·", fontSize = 10.sp, color = paper.ink2.copy(alpha = 0.6f))
                    }
                    Text("$pct%", fontSize = 11.sp, fontWeight = FontWeight.SemiBold, color = accent, style = YY.tnum, maxLines = 1)
                    Icon(
                        if (model.progressJumpShown) Icons.chevronUp else Icons.chevronDown,
                        null,
                        tint = paper.ink2.copy(alpha = 0.6f),
                        modifier = Modifier.size(9.dp),
                    )
                }
            }
        }
        Row(Modifier.heightIn(min = 40.dp).glass(paper, haze).padding(horizontal = 3.dp), verticalAlignment = Alignment.CenterVertically) {
            for (tool in tools) {
                val visual = readerToolVisual(tool, model, paper, eyeCare)
                val busy = tool == ReaderTool.Translate && model.translateProgress != null
                if (busy) {
                    Box(
                        Modifier
                            .size(width = 36.dp, height = 40.dp)
                            .pressable(label = t("正在翻译"), scale = 0.92f) { onTool(tool) },
                        contentAlignment = Alignment.Center,
                    ) {
                        androidx.compose.material3.CircularProgressIndicator(
                            modifier = Modifier.size(16.dp),
                            strokeWidth = 1.8.dp,
                            color = visual.tint,
                        )
                    }
                } else {
                    Glyph(visual.icon, visual.label, visual.tint) { onTool(tool) }
                }
            }
            Glyph(Icons.more, t("更多"), paper.ink, testTagId = "yy.reader.more", onClick = openMore)
        }
    }
}

/** Detached circular glass orb docked beside the bottom capsule for one-handed thumb access. */
@Composable
private fun ReaderThumbOrb(
    tool: ReaderTool,
    model: ReaderModel,
    paper: YYPaper,
    haze: HazeState,
    eyeCare: Boolean,
    onClick: () -> Unit,
) {
    val visual = readerToolVisual(tool, model, paper, eyeCare)
    val ink by androidx.compose.animation.animateColorAsState(visual.tint, YYMotion.quick(), label = "thumbOrbTint")
    Column(
        modifier = Modifier
            .size(50.dp)
            .glass(paper, haze, CircleShape)
            .pressable(label = visual.label, scale = 0.92f, onClick = onClick),
        horizontalAlignment = Alignment.CenterHorizontally,
        verticalArrangement = Arrangement.Center,
    ) {
        val busy = tool == ReaderTool.Translate && model.translateProgress != null
        if (busy) {
            androidx.compose.material3.CircularProgressIndicator(
                modifier = Modifier.size(16.dp),
                strokeWidth = 1.8.dp,
                color = ink,
            )
        } else {
            androidx.compose.animation.Crossfade(visual.icon, animationSpec = YYMotion.quick(), label = "thumbOrbIcon") { icon ->
                Icon(icon, null, tint = ink, modifier = Modifier.size(18.dp))
            }
        }
        Text(
            tool.shortTitle,
            fontSize = 9.sp,
            lineHeight = 11.sp,
            fontWeight = FontWeight.Medium,
            color = ink,
            maxLines = 1,
            overflow = TextOverflow.Ellipsis,
        )
    }
}

/** The glass row over a page: 返回, the book's name, 搜索 · 书签 · 更多. The snapshot uses this
 *  with fixture words; the WebView under it is not part of the picture. */
@Composable
internal fun ReaderTopBar(
    paper: YYPaper,
    haze: HazeState,
    title: String,
    subtitle: String,
    bookmarked: Boolean,
    onClose: () -> Unit,
    onSearch: () -> Unit,
    onBookmark: () -> Unit,
    more: @Composable () -> Unit,
) {
    Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
        Box(Modifier.defaultMinSize(minWidth = 44.dp, minHeight = 44.dp).glass(paper, haze).pressable(label = t("返回书架"), scale = 0.92f, onClick = onClose), contentAlignment = Alignment.Center) {
            Icon(Icons.back, t("返回书架"), tint = paper.ink, modifier = Modifier.size(20.dp))
        }
        Column(Modifier.weight(1f).heightIn(min = 40.dp).glass(paper, haze).padding(horizontal = 12.dp, vertical = 4.dp), horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.Center) {
            Text(title, fontSize = 13.sp, fontWeight = FontWeight.SemiBold, color = paper.ink, maxLines = 1, overflow = androidx.compose.ui.text.style.TextOverflow.Ellipsis)
            if (subtitle.isNotEmpty()) Text(subtitle, fontSize = 11.sp, color = paper.ink2, style = YY.tnum, maxLines = 1, overflow = androidx.compose.ui.text.style.TextOverflow.Ellipsis)
        }
        Row(Modifier.heightIn(min = 40.dp).glass(paper, haze).padding(horizontal = 3.dp), verticalAlignment = Alignment.CenterVertically) {
            Glyph(Icons.search, t("搜索这本书"), paper.ink, testTagId = "yy.reader.search", onClick = onSearch)
            Glyph(if (bookmarked) Icons.bookmark else Icons.bookmarkOutline, if (bookmarked) t("取消书签") else t("加书签"), if (bookmarked) YY.tint.accent else paper.ink, onClick = onBookmark)
            more()
        }
    }
}

@Composable
private fun Glyph(icon: ImageVector, label: String, tint: Color, testTagId: String? = null, onClick: () -> Unit) {
    val base = Modifier.size(width = 38.dp, height = 44.dp).let { if (testTagId != null) it.testTag(testTagId) else it }
    Box(base.clip(CircleShape).pressable(label = label, scale = 0.9f, onClick = onClick), contentAlignment = Alignment.Center) {
        // 书签 ⇄ 已加书签: the glyph and its colour cross over rather than flip.
        val ink by androidx.compose.animation.animateColorAsState(tint, YYMotion.quick(), label = "glyph")
        androidx.compose.animation.Crossfade(icon, animationSpec = YYMotion.quick(), label = "glyphIcon") { Icon(it, label, tint = ink, modifier = Modifier.size(19.dp)) }
    }
}

/** 平时只有一条胶囊: 目录, where the reader is, ‹ 朗读 ›, Aa, and how far into the chapter. */
@Composable
private fun Capsule(model: ReaderModel, paper: YYPaper, haze: HazeState, reduce: Boolean, openToc: () -> Unit, onChromeActivity: () -> Unit) {
    val alert = model.capsuleAlert
    val reading = model.player?.spot != null
    val n = model.sentenceCount
    // Horizontal swipe tucks to that side; downward swipe keeps the last side.
    // Vertical-only movement near system bars is not treated as a horizontal tuck.
    val canTuck = model.capsuleAlert == null
    val density = LocalDensity.current
    val scope = rememberCoroutineScope()
    val dragX = remember { Animatable(0f) }
    val dragY = remember { Animatable(0f) }
    val downThresholdPx = with(density) { 28.dp.toPx() }
    val sideThresholdPx = with(density) { 40.dp.toPx() }
    val fadeRangePx = with(density) { 176.dp.toPx() }
    val offsetX = if (reduce) 0f else {
        val v = dragX.value
        val mag = abs(v)
        val rubber = minOf(mag, 44f) + maxOf(0f, mag - 44f) * 0.15f
        rubber * if (v >= 0f) 1f else -1f
    }
    val offsetY = if (reduce) 0f else if (dragY.value >= 0f) dragY.value else dragY.value * 0.18f
    val dragAlpha = if (reduce) 1f else {
        val travel = maxOf(abs(dragX.value), dragY.value.coerceAtLeast(0f))
        (1f - (travel / fadeRangePx)).coerceIn(0.75f, 1f)
    }

    fun resetDrag(vx: Float = 0f, vy: Float = 0f) {
        scope.launch { dragX.animateTo(0f, YYMotion.tactileSpring(), initialVelocity = vx) }
        scope.launch { dragY.animateTo(0f, YYMotion.tactileSpring(), initialVelocity = vy) }
    }

    Box(
        Modifier
            .offset { IntOffset(offsetX.roundToInt(), offsetY.roundToInt()) }
            .alpha(dragAlpha)
            .pointerInput(canTuck, reduce) {
                if (!canTuck) return@pointerInput
                val velocityTracker = androidx.compose.ui.input.pointer.util.VelocityTracker()
                var totalX = 0f
                var totalY = 0f
                detectDragGestures(
                    onDragStart = {
                        totalX = 0f
                        totalY = 0f
                        velocityTracker.resetTracking()
                    },
                    onDrag = { change, amount ->
                        change.consume()
                        velocityTracker.addPosition(change.uptimeMillis, change.position)
                        totalX += amount.x
                        totalY += amount.y
                        if (!reduce) {
                            val horizontal = abs(totalX) > abs(totalY) * 1.25f
                            scope.launch {
                                if (horizontal) {
                                    dragX.snapTo(totalX)
                                    dragY.snapTo(0f)
                                } else {
                                    dragX.snapTo(0f)
                                    dragY.snapTo(totalY)
                                }
                            }
                        }
                    },
                    onDragEnd = {
                        val vel = velocityTracker.calculateVelocity()
                        val projX = totalX + vel.x * 0.12f
                        val projY = totalY + vel.y * 0.12f
                        val horizontal = abs(projX) > abs(projY) * 1.25f
                        when {
                            horizontal && abs(projX) > sideThresholdPx -> {
                                model.playerTuckOnRight = projX > 0f
                                model.chromeShown = false
                                model.playerTucked = true
                            }
                            projY > downThresholdPx && projY > abs(projX) -> {
                                model.chromeShown = false
                                model.playerTucked = true
                            }
                            else -> resetDrag(vel.x, vel.y)
                        }
                    },
                    onDragCancel = { resetDrag() },
                )
            },
    ) {
        val activeBubble = if (alert == null && (model.isPlaying || reading)) model.activeSpeakingBubble else null
        ReaderCapsuleBar(
            paper, haze,
            title = alert?.title ?: activeBubble?.who ?: if (reading && n > 0) t("第 %lld / %lld 句", minOf(model.sentence + 1, n), n) else model.chapterTitle ?: model.detail?.summary?.title ?: "",
            note = if (alert != null) alert.note else activeBubble?.direction?.takeIf { it.isNotEmpty() } ?: model.capsuleNote,
            noteAccent = alert != null,
            playing = model.isPlaying,
            progress = model.chapterProgress.toFloat().coerceIn(0f, 1f),
            playEnabled = model.player != null,
            sentenceStep = reading,
            speakerAvatar = activeBubble?.let { it.avatar.ifEmpty { it.who?.take(1) } },
            speakerHex = activeBubble?.color,
            onToc = openToc,
            onCenter = { if (alert != null) alert.action() else model.listenShown = true },
            onPrevious = {
                onChromeActivity()
                model.step(false)
            },
            onPlay = {
                val starting = !model.isPlaying
                model.togglePlay()
                if (starting && model.isPlaying) {
                    model.playerTucked = false
                    model.chromeShown = false
                } else {
                    onChromeActivity()
                }
            },
            onNext = {
                onChromeActivity()
                model.step(true)
            },
            onTypeset = { model.settingsShown = true },
        )
    }
}

/** The capsule under the page. [Capsule] fills it from the reader; the snapshot fills it from a fixture. */
@Composable
internal fun ReaderCapsuleBar(
    paper: YYPaper,
    haze: HazeState,
    title: String,
    note: String,
    noteAccent: Boolean,
    playing: Boolean,
    progress: Float,
    playEnabled: Boolean,
    sentenceStep: Boolean,
    speakerAvatar: String? = null,
    speakerHex: String? = null,
    onToc: () -> Unit,
    onCenter: () -> Unit,
    onPrevious: () -> Unit,
    onNext: () -> Unit,
    onPlay: () -> Unit,
    onTypeset: () -> Unit,
) {
    val eink = EInk.on
    val accentColor = if (eink) paper.ink else YY.tint.accent
    val pillShape = RoundedCornerShape(16.dp)
    val pillBg = when {
        noteAccent -> if (eink) paper.bg else YY.tint.accentSoft
        eink -> paper.bg
        else -> paper.ink.copy(alpha = if (paper.isDark) 0.09f else 0.055f)
    }
    val pillBorder = when {
        noteAccent -> if (eink) paper.ink else YY.tint.accent.copy(alpha = 0.32f)
        eink -> paper.line
        else -> paper.ink.copy(alpha = if (paper.isDark) 0.11f else 0.065f)
    }
    Box(Modifier.fillMaxWidth().heightIn(min = 50.dp).glass(paper, haze)) {
        Row(Modifier.fillMaxWidth().heightIn(min = 50.dp).padding(horizontal = 5.dp, vertical = 3.dp), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(2.dp)) {
            Glyph(Icons.list, t("目录、书签和笔记"), paper.ink, testTagId = "yy.reader.toc", onClick = onToc)
            Row(
                modifier = Modifier
                    .weight(1f)
                    .heightIn(min = 40.dp)
                    .clip(pillShape)
                    .background(pillBg)
                    .border(0.5.dp, pillBorder, pillShape)
                    .pressable(scale = 0.96f, enabled = playEnabled, label = t("听书：声音、速度、睡眠定时"), onClick = onCenter)
                    .padding(start = 9.dp, end = 7.dp, top = 3.dp, bottom = 3.dp),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(6.dp),
            ) {
                if (!noteAccent && !speakerAvatar.isNullOrEmpty()) {
                    CastAvatarCircle(
                        avatar = speakerAvatar,
                        hex = speakerHex ?: "#797B82",
                        sizeDp = 22,
                        active = false,
                    )
                }
                Column(Modifier.weight(1f)) {
                    Row(
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(4.dp),
                    ) {
                        if (noteAccent || speakerAvatar.isNullOrEmpty()) {
                            Icon(
                                imageVector = when {
                                    noteAccent -> Icons.warning
                                    playing || sentenceStep -> Icons.waveform
                                    else -> Icons.headphones
                                },
                                contentDescription = null,
                                tint = if (noteAccent || playing) accentColor else paper.ink2,
                                modifier = Modifier.size(11.dp),
                            )
                        }
                        Text(title, fontSize = 12.sp, fontWeight = FontWeight.SemiBold, color = paper.ink, style = YY.tnum, maxLines = 1, overflow = androidx.compose.ui.text.style.TextOverflow.Ellipsis)
                    }
                    Text(
                        note,
                        fontSize = 10.5.sp, fontWeight = if (noteAccent) FontWeight.SemiBold else FontWeight.Normal,
                        color = if (noteAccent) accentColor else paper.ink2, style = YY.tnum, maxLines = 1,
                        overflow = androidx.compose.ui.text.style.TextOverflow.Ellipsis,
                    )
                }
                Icon(
                    imageVector = if (noteAccent) Icons.chevronRight else Icons.chevronUp,
                    contentDescription = null,
                    tint = if (noteAccent) accentColor else paper.ink2.copy(alpha = 0.85f),
                    modifier = Modifier.size(11.dp),
                )
            }
            Box(Modifier.size(width = 32.dp, height = 44.dp).clip(CircleShape).pressable(label = if (sentenceStep) t("上一句") else t("上一页"), scale = 0.9f, onClick = onPrevious), contentAlignment = Alignment.Center) {
                Icon(Icons.chevronLeft, if (sentenceStep) t("上一句") else t("上一页"), tint = paper.ink, modifier = Modifier.size(18.dp))
            }
            // The play button takes the theme colour on every paper but e-ink (YYTint.play).
            Box(Modifier.testTag("yy.reader.listen").size(40.dp).clip(CircleShape).background(LocalTint.current.play(paper)).pressable(label = if (playing) t("暂停") else t("朗读"), enabled = playEnabled, scale = 0.92f, onClick = onPlay), contentAlignment = Alignment.Center) {
                androidx.compose.animation.Crossfade(playing, animationSpec = YYMotion.quick(), label = "play") { on -> Icon(if (on) Icons.pause else Icons.play, if (on) t("暂停") else t("朗读"), tint = paper.onMain, modifier = Modifier.size(20.dp)) }
            }
            Box(Modifier.size(width = 32.dp, height = 44.dp).clip(CircleShape).pressable(label = if (sentenceStep) t("下一句") else t("下一页"), scale = 0.9f, onClick = onNext), contentAlignment = Alignment.Center) {
                Icon(Icons.chevronRight, if (sentenceStep) t("下一句") else t("下一页"), tint = paper.ink, modifier = Modifier.size(18.dp))
            }
            Box(Modifier.testTag("yy.reader.typeset").size(width = 36.dp, height = 44.dp).clip(CircleShape).pressable(label = t("排版"), scale = 0.9f, onClick = onTypeset), contentAlignment = Alignment.Center) {
                Text("Aa", fontSize = 14.sp, fontWeight = FontWeight.SemiBold, color = paper.ink)
            }
        }
        val trackColor = paper.line
        val fillColor = YY.tint.accent
        val share = progress.coerceIn(0f, 1f)
        Box(Modifier.align(Alignment.BottomCenter).padding(horizontal = 24.dp).fillMaxWidth().height(2.dp).drawBehind {
            val r = CornerRadius(size.height / 2f)
            drawRoundRect(trackColor, cornerRadius = r)
            if (share > 0f) drawRoundRect(fillColor, size = Size(size.width * share, size.height), cornerRadius = r)
        })
    }
}

/** Quiet single-line reading footer shown during pure reading when full chrome is tucked away. */
@Composable
private fun ReadingFooter(model: ReaderModel, paper: YYPaper, modifier: Modifier = Modifier) {
    val label = model.chapterTitle ?: model.detail?.summary?.title ?: ""
    val ink = paper.ink2.copy(alpha = 0.8f)
    var footerModeRaw by rememberPref(ReaderFooterMode.STORAGE_KEY, ReaderFooterMode.BookPage.raw)
    val mode = ReaderFooterMode.of(footerModeRaw)
    val readout = model.footerProgressText(mode)
    Row(
        modifier.padding(bottom = 4.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(12.dp),
    ) {
        Text(
            label,
            fontSize = 11.sp,
            color = ink,
            maxLines = 1,
            overflow = androidx.compose.ui.text.style.TextOverflow.Ellipsis,
            modifier = Modifier.weight(1f),
        )
        Text(
            readout,
            fontSize = 11.sp,
            color = ink,
            style = YY.tnum,
            maxLines = 1,
            modifier = if (model.isPodcast) {
                Modifier
            } else {
                Modifier
                    .clip(RoundedCornerShape(6.dp))
                    .clickable(onClickLabel = t("切换底栏进度显示")) {
                        footerModeRaw = mode.next.raw
                    }
                    .padding(horizontal = 4.dp, vertical = 2.dp)
            },
        )
    }
}

/** Compact 36dp corner listening orb shown when the user tucks the capsule or scrolls down
 *  while listening. Displays a hairline progress ring; tapping expands back to the playback capsule. */
@Composable
private fun MiniListenOrb(model: ReaderModel, paper: YYPaper, haze: HazeState) {
    val accentColor = if (EInk.on) paper.ink else YY.tint.accent
    val trackColor = paper.line
    val share = model.chapterProgress.toFloat().coerceIn(0f, 1f)
    Box(
        Modifier
            .size(36.dp)
            .glass(paper, haze, CircleShape)
            .drawBehind {
                val stroke = Stroke(width = 2.dp.toPx(), cap = StrokeCap.Round)
                drawCircle(color = trackColor, style = stroke)
                if (share > 0f) {
                    drawArc(
                        color = accentColor,
                        startAngle = -90f,
                        sweepAngle = 360f * share,
                        useCenter = false,
                        style = stroke,
                    )
                }
            }
            .pressable(label = t("展开播放条"), scale = 0.92f) { model.expandListenBar() },
        contentAlignment = Alignment.Center,
    ) {
        Icon(Icons.waveform, t("展开播放条"), tint = accentColor, modifier = Modifier.size(15.dp))
    }
}

@Composable
private fun SearchField(model: ReaderModel, paper: YYPaper, haze: HazeState) {
    val focus = remember { FocusRequester() }
    LaunchedEffect(Unit) { focus.requestFocus() }
    Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
        Row(
            Modifier.weight(1f).heightIn(min = 44.dp).glass(paper, haze).padding(start = 12.dp, end = if (model.query.isNotEmpty()) 2.dp else 12.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(6.dp),
        ) {
            Icon(Icons.search, null, tint = paper.ink2, modifier = Modifier.size(17.dp))
            BasicTextField(
                model.query, { model.query = it; model.search() }, singleLine = true,
                textStyle = androidx.compose.ui.text.TextStyle(fontSize = 15.sp, color = paper.ink),
                cursorBrush = SolidColor(YY.tint.accent),
                modifier = Modifier.weight(1f).padding(vertical = 6.dp).focusRequester(focus).semantics { contentDescription = t("搜这本书") },
                decorationBox = { inner ->
                    if (model.query.isEmpty()) Text(t("搜这本书"), fontSize = 15.sp, color = paper.ink2)
                    inner()
                },
            )
            if (model.query.isNotEmpty()) {
                Box(
                    Modifier
                        .size(width = 40.dp, height = 40.dp)
                        .clip(CircleShape)
                        .pressable(label = t("清空"), scale = 0.9f) { model.query = ""; model.search() },
                    contentAlignment = Alignment.Center,
                ) {
                    Icon(
                        Icons.xmarkCircleFill,
                        t("清空"),
                        tint = paper.ink2,
                        modifier = Modifier.size(17.dp),
                    )
                }
            }
        }
        Box(
            Modifier.defaultMinSize(minWidth = 44.dp, minHeight = 44.dp).glass(paper, haze).pressable(label = t("结束搜索"), scale = 0.92f) { model.endSearch() },
            contentAlignment = Alignment.Center,
        ) {
            Icon(Icons.close, t("结束搜索"), tint = paper.ink, modifier = Modifier.size(18.dp))
        }
    }
}

@Composable
private fun SearchCapsule(model: ReaderModel, paper: YYPaper, haze: HazeState) {
    val q = model.query.trim()
    Row(Modifier.fillMaxWidth().heightIn(min = 50.dp).glass(paper, haze).padding(horizontal = 12.dp, vertical = 4.dp), verticalAlignment = Alignment.CenterVertically) {
        Column(Modifier.weight(1f)) {
            Text(
                when {
                    q.isEmpty() -> t("输入要找的字")
                    model.hits.isEmpty() -> t("没找到“%@”", q)
                    model.hits.size >= app.yuyue.search.SEARCH_HIT_LIMIT -> t("第 %lld / %lld+ 处", (model.hitIndex ?: 0) + 1, model.hits.size)
                    else -> t("第 %lld / %lld 处", (model.hitIndex ?: 0) + 1, model.hits.size)
                },
                fontSize = 12.sp, fontWeight = FontWeight.SemiBold, color = paper.ink, style = YY.tnum, maxLines = 1, overflow = androidx.compose.ui.text.style.TextOverflow.Ellipsis,
            )
            val hit = model.hitIndex?.let { model.hits.getOrNull(it) }
            Text(hit?.let { model.place(it.section.toInt(), it.sentence.toInt()) } ?: if (q.isEmpty()) t("输完直接跳到第一处") else "", fontSize = 10.5.sp, color = paper.ink2, style = YY.tnum, maxLines = 1, overflow = androidx.compose.ui.text.style.TextOverflow.Ellipsis)
        }
        Glyph(Icons.chevronLeft, t("上一处"), paper.ink.copy(alpha = if (model.hits.isEmpty()) 0.3f else 1f)) { model.nextHit(false) }
        Glyph(Icons.chevronRight, t("下一处"), paper.ink.copy(alpha = if (model.hits.isEmpty()) 0.3f else 1f)) { model.nextHit(true) }
    }
}

private data class CardSnapshot(
    val sel: TextSelection?,
    val open: OpenMark?,
    val text: String,
    val top: Float,
    val bottom: Float,
    val midX: Float?,
)

/** 选中文字, or a highlight tapped: the same card as on iPhone, over the words — three colours
 *  and the wave, the two underlines (and 删除 for a highlight), then 想法 · 从这听 · 翻译 · 复制 · 分享. */
@Composable
private fun Cards(
    model: ReaderModel,
    paper: YYPaper,
    thought: (Mark) -> Unit,
    translate: (String) -> Unit,
    webSearch: (uniffi.yuyue_core.WebSearchEngine, String) -> Unit,
) {
    val context = LocalContext.current
    val density = LocalDensity.current
    val reduce = YYMotion.isReduceMotion()
    val sel = model.selection
    val open = model.openMark
    val active = if (sel != null || open != null) {
        val txt = open?.mark?.text ?: sel?.text
        if (txt != null) CardSnapshot(
            sel = sel,
            open = open,
            text = txt,
            top = (sel?.rect?.y ?: open?.rect?.y ?: open?.y ?: 200.0).toFloat(),
            bottom = (sel?.rect?.let { it.y + it.height } ?: open?.rect?.let { it.y + it.height } ?: ((open?.y ?: 200.0) + 24)).toFloat(),
            midX = (sel?.rect?.let { it.x + it.width / 2.0 } ?: open?.rect?.let { it.x + it.width / 2.0 } ?: open?.x)?.toFloat(),
        ) else null
    } else null
    var last by remember { mutableStateOf<CardSnapshot?>(null) }
    if (active != null) last = active
    val snap = active ?: last ?: return
    val current = snap.open?.mark
    val overlapping = if (current == null && snap.sel != null) model.overlappingSelectionMark else null
    val deleteTarget = current ?: overlapping
    val text = snap.text
    val tint = YY.tint
    fun ringed(style: MarkStyle) = (current?.style ?: model.lastStyle) == style
    fun pick(style: MarkStyle) {
        if (current != null) {
            if (current.style == style) {
                model.deleteMark(current)
            } else {
                model.setStyle(style, current)
                model.dismissCards()
            }
        } else {
            model.mark(style)
        }
    }
    val hasNote = !current?.note.isNullOrBlank()
    var expanded by remember(snap.open?.mark?.id, snap.sel?.text) { mutableStateOf(false) }
    var cardHeightPx by remember { mutableIntStateOf(0) }
    var cardWidthPx by remember { mutableIntStateOf(0) }
    val chevronRot by animateFloatAsState(
        targetValue = if (expanded) 180f else 0f,
        animationSpec = if (reduce) tween(0) else spring(dampingRatio = 0.82f, stiffness = 420f),
        label = "selChevronRot",
    )
    BoxWithConstraints(Modifier.fillMaxSize()) {
        val cardHeight = if (cardHeightPx > 0) with(density) { cardHeightPx.toDp() } else if (hasNote) 168.dp else 116.dp
        val cardWidth = if (cardWidthPx > 0) with(density) { cardWidthPx.toDp() } else minOf(maxWidth - 32.dp, 340.dp)
        // Above the words when there is room, under them otherwise.
        val aboveCandidate = snap.top.dp - cardHeight - 12.dp
        val isAbove = aboveCandidate > 56.dp
        val maxY = (maxHeight - cardHeight - 12.dp).coerceAtLeast(56.dp)
        val targetY = (if (isAbove) aboveCandidate else (snap.bottom.dp + 12.dp)).coerceIn(56.dp, maxY)
        val y by animateDpAsState(
            targetValue = targetY,
            animationSpec = if (reduce) tween(0) else spring(dampingRatio = 0.86f, stiffness = 420f),
            label = "selCardY",
        )
        val cardLeft = (maxWidth - cardWidth) / 2f
        val selMidX = snap.midX?.dp
        val originX = if (selMidX != null && cardWidth > 1.dp) ((selMidX - cardLeft) / cardWidth).coerceIn(0.15f, 0.85f) else 0.5f
        val origin = TransformOrigin(originX, if (isAbove) 1f else 0f)
        AnimatedVisibility(
            visible = active != null && !model.markDragging,
            modifier = Modifier.align(Alignment.TopCenter).offset(y = y),
            enter = if (reduce) fadeIn(YYMotion.quick()) else fadeIn(YYMotion.quick()) + scaleIn(YYMotion.quick(), initialScale = 0.92f, transformOrigin = origin),
            exit = if (reduce) fadeOut(YYMotion.exit()) else fadeOut(YYMotion.exit()) + scaleOut(YYMotion.exit(), targetScale = 0.92f, transformOrigin = origin),
        ) {
            val eink = Prefs.isReady && Prefs.bool("eink.on", false)
            Column(
                Modifier.padding(horizontal = 16.dp).widthIn(max = 340.dp).fillMaxWidth()
                    .onSizeChanged {
                        cardHeightPx = it.height
                        cardWidthPx = it.width
                    }
                    .shadow(if (eink) 0.dp else 16.dp, RoundedCornerShape(14.dp), ambientColor = Color.Black.copy(alpha = 0.14f), spotColor = Color.Black.copy(alpha = 0.2f))
                    .clip(RoundedCornerShape(14.dp)).background(YY.c.card)
                    .border(0.5.dp, YY.c.line, RoundedCornerShape(14.dp)),
            ) {
                current?.note?.takeIf { it.isNotBlank() }?.let { note ->
                    Row(
                        Modifier.fillMaxWidth().clickable { model.dismissCards(); thought(current) }.padding(horizontal = 12.dp, vertical = 10.dp),
                        verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp),
                    ) {
                        Row(Modifier.weight(1f).height(androidx.compose.foundation.layout.IntrinsicSize.Min), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                            Box(Modifier.width(2.dp).fillMaxHeight().background(tint.accent))
                            Text(note, fontSize = 13.sp, lineHeight = 18.sp, color = YY.c.t1, maxLines = 3, overflow = androidx.compose.ui.text.style.TextOverflow.Ellipsis)
                        }
                        Icon(Icons.edit, t("改想法"), tint = tint.accent, modifier = Modifier.size(15.dp))
                    }
                    Box(Modifier.fillMaxWidth().height(0.5.dp).background(YY.c.line))
                }
                val tappedHighlightWord = snap.open?.word
                val tappedHighlightWordText = snap.open?.wordText
                if (tappedHighlightWord != null && tappedHighlightWordText != null) {
                    Row(
                        Modifier
                            .fillMaxWidth()
                            .heightIn(min = 40.dp)
                            .clickable(onClickLabel = t("查词典")) {
                                model.launchLookupWord(tappedHighlightWord)
                            }
                            .padding(horizontal = 12.dp, vertical = 8.dp),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(7.dp),
                    ) {
                        Icon(Icons.book, null, tint = tint.accent, modifier = Modifier.size(15.dp))
                        Text(t("查词典"), fontSize = 12.sp, color = YY.c.t2, maxLines = 1)
                        Text(
                            tappedHighlightWordText,
                            fontSize = 13.sp,
                            fontWeight = FontWeight.SemiBold,
                            color = YY.c.t1,
                            maxLines = 1,
                            overflow = androidx.compose.ui.text.style.TextOverflow.Ellipsis,
                            modifier = Modifier.weight(1f),
                        )
                        Icon(Icons.chevronRight, null, tint = YY.c.t3, modifier = Modifier.size(13.dp))
                    }
                    Box(Modifier.fillMaxWidth().height(0.5.dp).background(YY.c.line))
                }
                Row(Modifier.padding(start = 8.dp, end = 8.dp, top = 5.dp, bottom = 3.dp), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(2.dp)) {
                    val swatchSlotW = if (deleteTarget != null) 32.dp else 38.dp
                    for (style in markFillStyles) {
                        Box(
                            Modifier.size(width = swatchSlotW, height = 42.dp).clip(CircleShape).clickable { pick(style) },
                            contentAlignment = Alignment.Center,
                        ) {
                            Box(
                                Modifier.size(28.dp).border(1.5.dp, if (ringed(style)) tint.accent else Color.Transparent, CircleShape).padding(3.dp)
                                    .clip(CircleShape).background(style.swatchFill)
                                    .border(0.75.dp, if (YY.dark) Color.White.copy(alpha = 0.16f) else Color(0xFF332E29).copy(alpha = 0.10f), CircleShape),
                            )
                        }
                    }
                    Box(Modifier.weight(1f))
                    MarkStyleRail(
                        selected = current?.style ?: model.lastStyle,
                        compact = false,
                        onSelect = { pick(it) },
                    )
                    if (deleteTarget != null) {
                        Spacer(Modifier.width(4.dp))
                        Box(
                            Modifier
                                .heightIn(min = 42.dp)
                                .clickable(onClickLabel = t("删除划线")) { model.deleteMark(deleteTarget) },
                            contentAlignment = Alignment.Center,
                        ) {
                            Row(
                                Modifier
                                    .height(32.dp)
                                    .clip(CircleShape)
                                    .background(YY.c.danger.copy(alpha = if (YY.dark) 0.18f else 0.10f))
                                    .padding(horizontal = 9.dp),
                                verticalAlignment = Alignment.CenterVertically,
                                horizontalArrangement = Arrangement.spacedBy(4.dp),
                            ) {
                                Icon(Icons.delete, null, tint = YY.c.danger, modifier = Modifier.size(14.dp))
                                Text(t("清除"), fontSize = 11.5.sp, fontWeight = FontWeight.Medium, color = YY.c.danger, maxLines = 1)
                            }
                        }
                    }
                }
                Box(Modifier.fillMaxWidth().height(0.5.dp).background(YY.c.line))

                // Ordered actions: primary 5 + circular ⌄ spring-expanding drawer for secondary actions
                val shadowCtx = androidx.compose.ui.platform.LocalContext.current
                val allActions = buildList<SelectionActionSpec> {
                    add(SelectionActionSpec.Standard(
                        id = "thought",
                        icon = Icons.noteEdit,
                        title = if (hasNote) t("改想法") else t("想法"),
                        color = YY.c.t1,
                    ) {
                        val m = current ?: model.mark()
                        model.dismissCards()
                        if (m != null) thought(m)
                    })
                    if (model.player != null) {
                        add(SelectionActionSpec.Standard("listen", Icons.speakerWave, t("从这听"), YY.c.t1) { model.readFrom(current) })
                    }
                    add(SelectionActionSpec.Standard("ask", Icons.sparkle, t("问"), YY.c.t1) {
                        model.captureCompanionAnchor()
                        val capturedAnchor = model.companionAnchor
                        model.dismissCards()
                        model.chromeShown = false
                        model.companionShown = true
                        val auto = app.yuyue.companion.CompanionPrompts.resolvedSelectionPrompt()
                        if (auto != null) {
                            model.clearCompanionQuote()
                            model.companion.ask(
                                question = auto.question,
                                quote = text,
                                anchor = capturedAnchor,
                                action = auto.commandAction,
                                displayQuestion = auto.displayTitle,
                            )
                        } else {
                            model.companionQuote = text
                        }
                    })
                    add(SelectionActionSpec.Standard("translate", Icons.translate, t("翻译"), YY.c.t1) {
                        val s = text
                        model.dismissCards()
                        translate(s)
                    })
                    if (current != null && hasNote) {
                        add(SelectionActionSpec.CopyMenu(current))
                    } else {
                        add(SelectionActionSpec.Standard("copy", Icons.copy, t("复制"), YY.c.t1) { model.copySelection() })
                    }
                    val canLookupText = tappedHighlightWord == null && WordLookup.queryFromSelection(text) != null
                    if (canLookupText) {
                        add(SelectionActionSpec.Standard("lookup", Icons.book, t("查词典"), YY.c.t1) {
                            val s = snap.sel
                            val o = snap.open
                            when {
                                s != null -> model.launchLookupSelection(s)
                                o != null -> model.launchLookupMark(o)
                            }
                        })
                    }
                    if (current == null && text.isNotBlank()) {
                        add(SelectionActionSpec.Standard("color", Icons.dropHalffull, t("着色"), YY.c.t1) {
                            val picked = text
                            model.dismissCards()
                            model.chromeShown = false
                            model.quickColorText = picked
                        })
                    }
                    add(SelectionActionSpec.Standard("share", Icons.share, t("分享"), YY.c.t1) {
                        model.dismissCards()
                        val book = model.detail?.summary
                        val quote = t("“%@”", text) + (current?.note?.let { "\n$it" } ?: "") + (book?.let { "\n" + t("——《%@》", it.title) } ?: "")
                        context.startActivity(android.content.Intent.createChooser(android.content.Intent(android.content.Intent.ACTION_SEND).setType("text/plain").putExtra(android.content.Intent.EXTRA_TEXT, quote), null))
                    })
                    if (SHADOWING_FEATURE_ENABLED && text.isNotBlank()) {
                        add(SelectionActionSpec.Standard("shadow", Icons.waveform, t("跟读"), YY.c.t1) {
                            val picked = text
                            val sec = current?.section?.toInt() ?: model.section
                            model.shadowingRequest = buildBookSelectionShadowingRequest(
                                model = model,
                                context = shadowCtx,
                                rawText = picked,
                                section = sec,
                            )
                        })
                    }
                    if (current == null && model.contextLine != null) {
                        add(SelectionActionSpec.Standard("who", Icons.personCircle, t("说话人"), YY.c.t1) { model.pickSpeakerFromSelection() })
                    }
                    snap.sel?.takeIf { current == null }?.let { s ->
                        if (model.canPin) {
                            add(SelectionActionSpec.Standard("pin", Icons.target, t("对准"), YY.c.t1) { model.pinHere(s.section, s.start.s) })
                        }
                    }
                }
                val webPlacement by rememberPref(WebSearchPrefs.PLACEMENT, WebSearchPrefs.DEFAULT_PLACEMENT)
                val hasWebSearch = text.isNotBlank() && webPlacement != "off"
                val showsExpand = allActions.size > 5 || (hasWebSearch && webPlacement == "drawer")
                val primaryActions = if (allActions.size > 5) allActions.take(5) else allActions
                val extraActions = if (allActions.size > 5) allActions.drop(5) else emptyList()
                val actionColCount = primaryActions.size.coerceAtLeast(1)
                val expandGutter = if (showsExpand) 36.dp else 0.dp

                Row(
                    Modifier.fillMaxWidth().padding(horizontal = 4.dp, vertical = 5.dp),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    for (act in primaryActions) {
                        RenderSelectionAction(act, model, Modifier.weight(1f))
                    }
                    if (showsExpand) {
                        Box(
                            modifier = Modifier
                                .size(width = 36.dp, height = 44.dp)
                                .clip(RoundedCornerShape(10.dp))
                                .clickable { expanded = !expanded },
                            contentAlignment = Alignment.Center,
                        ) {
                            Box(
                                modifier = Modifier
                                    .size(24.dp)
                                    .clip(CircleShape)
                                    .background(YY.c.inset),
                                contentAlignment = Alignment.Center,
                            ) {
                                Icon(
                                    Icons.chevronDown,
                                    contentDescription = if (expanded) t("收起") else t("更多操作"),
                                    tint = if (expanded) YY.c.t1 else YY.c.t2,
                                    modifier = Modifier
                                        .size(12.dp)
                                        .graphicsLayer { rotationZ = chevronRot },
                                )
                            }
                        }
                    }
                }

                AnimatedVisibility(
                    visible = showsExpand && expanded && (extraActions.isNotEmpty() || (hasWebSearch && webPlacement == "drawer")),
                    enter = if (reduce) fadeIn(tween(0)) else fadeIn(YYMotion.popover()) + expandVertically(spring(dampingRatio = 0.84f, stiffness = 420f)),
                    exit = if (reduce) fadeOut(tween(0)) else fadeOut(YYMotion.exit()) + shrinkVertically(spring(dampingRatio = 0.88f, stiffness = 460f)),
                ) {
                    Column(Modifier.fillMaxWidth()) {
                        if (extraActions.isNotEmpty()) {
                            Box(Modifier.fillMaxWidth().height(0.5.dp).background(YY.c.line))
                            Column(Modifier.fillMaxWidth().padding(horizontal = 4.dp, vertical = 5.dp), verticalArrangement = Arrangement.spacedBy(2.dp)) {
                                for (row in extraActions.chunked(actionColCount)) {
                                    Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                                        for (i in 0 until actionColCount) {
                                            if (i < row.size) {
                                                RenderSelectionAction(row[i], model, Modifier.weight(1f))
                                            } else {
                                                Spacer(Modifier.weight(1f))
                                            }
                                        }
                                        if (expandGutter > 0.dp) {
                                            Spacer(Modifier.width(expandGutter))
                                        }
                                    }
                                }
                            }
                        }
                        if (hasWebSearch && webPlacement == "drawer") {
                            WebSearchOrbsStrip(
                                core = model.core,
                                query = text.trim(),
                                columns = actionColCount,
                                horizontalPadding = 4.dp,
                                trailingGutter = expandGutter,
                            ) { engine ->
                                webSearch(engine, text.trim())
                            }
                        }
                    }
                }
                if (hasWebSearch && webPlacement == "rail") {
                    WebSearchOrbsStrip(
                        core = model.core,
                        query = text.trim(),
                        columns = actionColCount,
                        horizontalPadding = 4.dp,
                        trailingGutter = expandGutter,
                    ) { engine ->
                        webSearch(engine, text.trim())
                    }
                }
            }
        }
    }
}

private sealed interface SelectionActionSpec {
    data class Standard(
        val id: String,
        val icon: ImageVector,
        val title: String,
        val color: Color,
        val onClick: () -> Unit,
    ) : SelectionActionSpec

    data class CopyMenu(val mark: Mark) : SelectionActionSpec
}

@Composable
private fun RenderSelectionAction(spec: SelectionActionSpec, model: ReaderModel, modifier: Modifier) {
    when (spec) {
        is SelectionActionSpec.Standard -> {
            CardAction(spec.icon, spec.title, modifier, color = spec.color, onClick = spec.onClick)
        }
        is SelectionActionSpec.CopyMenu -> {
            var copyMenu by remember { mutableStateOf(false) }
            Box(modifier) {
                CardAction(Icons.copy, t("复制"), Modifier.fillMaxWidth()) { copyMenu = true }
                DropdownMenu(copyMenu, { copyMenu = false }, containerColor = YY.c.card) {
                    DropdownMenuItem(
                        text = { Text(t("复制想法"), color = YY.c.t1) },
                        onClick = { copyMenu = false; spec.mark.note?.let(model::copyText); model.dismissCards() },
                    )
                    DropdownMenuItem(
                        text = { Text(t("复制原文"), color = YY.c.t1) },
                        onClick = { copyMenu = false; model.copyText(spec.mark.text); model.dismissCards() },
                    )
                    HorizontalDivider(color = YY.c.line)
                    DropdownMenuItem(
                        text = { Text(t("原文 + 想法"), color = YY.c.t1) },
                        onClick = { copyMenu = false; model.copyQuoteAndNote(spec.mark); model.dismissCards() },
                    )
                }
            }
        }
    }
}

@Composable
private fun CardAction(icon: ImageVector, title: String, modifier: Modifier, color: Color = YY.c.t1, onClick: () -> Unit) {
    Column(modifier.clip(RoundedCornerShape(8.dp)).clickable(onClick = onClick).padding(vertical = 5.dp), horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(4.dp)) {
        Icon(icon, title, tint = color, modifier = Modifier.size(19.dp))
        // Up to seven to a row: a longer English title (Read from here) gets smaller rather than cut off.
        androidx.compose.foundation.text.BasicText(
            title, maxLines = 1, overflow = androidx.compose.ui.text.style.TextOverflow.Ellipsis,
            style = androidx.compose.ui.text.TextStyle(fontSize = 11.sp, color = color),
            autoSize = androidx.compose.foundation.text.TextAutoSize.StepBased(minFontSize = 7.5.sp, maxFontSize = 11.sp, stepSize = 0.5.sp),
        )
    }
}

/** The colours 笔记 and the card show for a highlight, as on Apple (`YYColor.mkY` …), tuned so
 *  standalone swatch dots stay crisp on dark card surfaces. */
@Composable
private fun MarkStyle.swatch(paper: YYPaper): Color = when (this) {
    MarkStyle.YELLOW -> if (YY.dark) YY.c.hlY.copy(alpha = 0.72f) else YY.c.mkY
    MarkStyle.BLUE -> if (YY.dark) YY.c.hlB.copy(alpha = 0.68f) else YY.c.mkB
    MarkStyle.PINK -> if (YY.dark) Color(0xFFF6C7C0).copy(alpha = 0.68f) else YY.c.mkP
    else -> paper.wave
}

/** The volume keys and pen page-turn handler while a book is open. */
object VolumeKeys {
    var handler: ((forward: Boolean) -> Boolean)? = null
    private val consumedDownKeys = mutableSetOf<Int>()

    /** True for next page (volume down), false for previous page (volume up), null for other keys. */
    fun forwardFor(keyCode: Int): Boolean? = when (keyCode) {
        android.view.KeyEvent.KEYCODE_VOLUME_DOWN -> true
        android.view.KeyEvent.KEYCODE_VOLUME_UP -> false
        else -> null
    }

    /** Dispatches a hardware volume key DOWN event; respects the reader.volumeKeys preference. */
    fun onVolumeKeyDown(keyCode: Int, enabled: Boolean = PageTurnPrefs.volumeKeys): Boolean {
        val forward = forwardFor(keyCode) ?: return false
        if (!enabled) {
            consumedDownKeys.remove(keyCode)
            return false
        }
        val consumed = handler?.invoke(forward) == true
        if (consumed) consumedDownKeys.add(keyCode) else consumedDownKeys.remove(keyCode)
        return consumed
    }

    /** Consumes KEY_UP only when the matching KEY_DOWN was consumed as a page turn. */
    fun onVolumeKeyUp(keyCode: Int): Boolean {
        if (forwardFor(keyCode) == null) return false
        return consumedDownKeys.remove(keyCode)
    }

    /** Clears pending pressed-key tracking when the activity loses focus. */
    fun resetPressedKeys() {
        consumedDownKeys.clear()
    }

    /** Clears the handler (when it matches [expected], or unconditionally if null) and pending key state. */
    fun clear(expected: ((Boolean) -> Boolean)? = null) {
        if (expected == null || handler === expected) {
            handler = null
            consumedDownKeys.clear()
        }
    }
}

/** Hardware keyboard shortcuts (↑/↓/←/→/Space) in step-by-sentence TTS mode. */
object StepKeys {
    var handler: ((keyCode: Int) -> Boolean)? = null
}

/** Hardware keyboard shortcut (Ctrl+G) to open the progress jump card. */
object ProgressKeys {
    var handler: (() -> Boolean)? = null
}

private const val STEP_CAPSULE_X_KEY = "listen.stepCapsuleX"
private const val STEP_CAPSULE_Y_KEY = "listen.stepCapsuleY"
private const val STEP_GUIDE_SEEN_KEY = "listen.stepGuideSeen"

/**
 * Compact vertical Liquid Glass step rail (38 × 114 dp) + detached circular
 * Liquid Glass Replay orb (38 × 38 dp) shown in step-by-sentence TTS mode (Issue #137).
 *
 * Uses Kyant0 AndroidLiquidGlass on Android 13+ (WebView-safe canvas backdrop + sliding convex
 * refractive lens), specular frosted glass fallback on Android 12-, and clean flat borders on E-Ink.
 * Dragging horizontally snaps magnetically to the leading (0f) or trailing (1f) screen edge,
 * coordinating with ReaderScreen's Mode A side clearance for zero text overlap.
 */
@Composable
internal fun StepModeCapsule(
    paper: YYPaper,
    playing: Boolean,
    showsGuide: Boolean,
    xRatio: Float,
    onDockSideChange: (Float) -> Unit,
    onPrevious: () -> Unit,
    onPlayPause: () -> Unit,
    onNext: () -> Unit,
    onReplay: () -> Unit,
    onExpandChrome: () -> Unit,
    onDismissGuide: () -> Unit,
) {
    val density = LocalDensity.current
    val haptic = LocalHapticFeedback.current
    val scope = rememberCoroutineScope()
    val eink = EInk.on
    val reduce = YYMotion.isReduceMotion()
    val accent = if (eink) paper.ink else YY.tint.accent

    val railWidthDp = 38f
    val railPadDp = 3f
    val slotHeightDp = 36f
    val railHeightDp = railPadDp * 2f + slotHeightDp * 3f // 114
    val orbGapDp = 8f
    val orbSizeDp = 38f
    val totalHeightDp = railHeightDp + orbGapDp + orbSizeDp // 160
    val edgeInsetDp = 6f
    val guideWidthDp = 218f
    val guideGapDp = 10f

    var yRatio by remember { mutableFloatStateOf(Prefs.float(STEP_CAPSULE_Y_KEY, 0.48f)) }
    var liveCenterDp by remember { mutableStateOf<Pair<Float, Float>?>(null) }
    var dragging by remember { mutableStateOf(false) }
    var activeZone by remember { mutableIntStateOf(-1) } // 0=prev, 1=play/pause, 2=next, 3=replay
    val replayAngle = remember { Animatable(0f) }

    val latestDockChange by rememberUpdatedState(onDockSideChange)
    val latestPrevious by rememberUpdatedState(onPrevious)
    val latestPlayPause by rememberUpdatedState(onPlayPause)
    val latestNext by rememberUpdatedState(onNext)
    val latestReplay by rememberUpdatedState(onReplay)
    val latestExpand by rememberUpdatedState(onExpandChrome)
    val latestShowsGuide by rememberUpdatedState(showsGuide)
    val latestDismissGuide by rememberUpdatedState(onDismissGuide)

    val dockedXRatio = if (xRatio < 0.5f) 0f else 1f
    val animatedDockX by animateFloatAsState(
        targetValue = dockedXRatio,
        animationSpec = if (dragging || reduce || eink) androidx.compose.animation.core.snap()
        else spring(dampingRatio = 0.74f, stiffness = 360f),
        label = "stepCapsuleDockX",
    )

    val topInsetDp = with(density) { WindowInsets.statusBars.getTop(density).toDp().value } + 16f
    val bottomInsetDp = with(density) { WindowInsets.navigationBars.getBottom(density).toDp().value } + 56f

    val prevLabel = t("上一句")
    val playPauseLabel = if (playing) t("暂停") else t("播放")
    val nextLabel = t("下一句")
    val replayLabel = t("重播当前句")
    val expandLabel = t("展开播放条")
    val capsuleLabel = t("逐句朗读控制条")

    BoxWithConstraints(Modifier.fillMaxSize()) {
        val vw = maxWidth.value.toDouble()
        val vh = maxHeight.value.toDouble()
        val basePos = capsulePositionFromRatio(
            xRatio = animatedDockX.toDouble(),
            yRatio = yRatio.toDouble(),
            viewportW = vw,
            viewportH = vh,
            capsuleW = railWidthDp.toDouble(),
            capsuleH = totalHeightDp.toDouble(),
            insetLeft = edgeInsetDp.toDouble(),
            insetTop = topInsetDp.toDouble(),
            insetRight = edgeInsetDp.toDouble(),
            insetBottom = bottomInsetDp.toDouble(),
        )
        val cxDp = liveCenterDp?.first ?: basePos.centerX.toFloat()
        val cyDp = liveCenterDp?.second ?: basePos.centerY.toFloat()
        val currentCenter by rememberUpdatedState(cxDp to cyDp)
        val dockedLeft = dockedXRatio < 0.5f
        val rawGuideXDp = if (dockedLeft) {
            cxDp + railWidthDp / 2f + guideGapDp
        } else {
            cxDp - railWidthDp / 2f - guideGapDp - guideWidthDp
        }
        val guideXDp = rawGuideXDp.coerceIn(edgeInsetDp, (vw.toFloat() - guideWidthDp - edgeInsetDp).coerceAtLeast(edgeInsetDp))
        val guideYDp = cyDp - totalHeightDp / 2f

        val dragScale by animateFloatAsState(
            targetValue = if (dragging && !reduce && !eink) 1.05f else 1f,
            animationSpec = YYMotion.quick(),
            label = "stepCapsuleScale",
        )

        AnimatedVisibility(
            visible = showsGuide && !dragging,
            enter = androidx.compose.animation.fadeIn(YYMotion.standard()),
            exit = androidx.compose.animation.fadeOut(YYMotion.exit()),
            modifier = Modifier.offset {
                IntOffset(
                    (guideXDp * density.density).roundToInt(),
                    (guideYDp * density.density).roundToInt(),
                )
            },
        ) {
            LiquidGlassStepGuideCard(
                paperBg = paper.bg,
                paperGlass = paper.glass,
                paperDark = paper.isDark,
                paperInk = paper.ink,
                paperLine = paper.line,
                eink = eink,
                modifier = Modifier.width(guideWidthDp.dp).height(totalHeightDp.dp),
            ) {
                Column(Modifier.fillMaxSize()) {
                    // Upper 114 dp aligned with the vertical ↑ ▶ ↓ glass rail.
                    Column(
                        Modifier
                            .fillMaxWidth()
                            .height(railHeightDp.dp)
                            .padding(start = 14.dp, end = 10.dp, top = 10.dp, bottom = 9.dp),
                        verticalArrangement = Arrangement.SpaceBetween,
                    ) {
                        Row(
                            Modifier.fillMaxWidth(),
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(6.dp),
                        ) {
                            Text(t("逐句朗读"), fontSize = 12.5.sp, fontWeight = FontWeight.SemiBold, color = paper.ink, maxLines = 1)
                            Text(t("每句停下"), fontSize = 11.sp, color = paper.ink2, maxLines = 1, modifier = Modifier.weight(1f))
                            Box(
                                Modifier
                                    .size(22.dp)
                                    .clip(CircleShape)
                                    .background(paper.ink.copy(alpha = if (paper.isDark) 0.12f else 0.06f))
                                    .clickable(onClickLabel = t("关闭提示"), onClick = onDismissGuide),
                                contentAlignment = Alignment.Center,
                            ) {
                                Icon(Icons.close, t("关闭提示"), tint = paper.ink2, modifier = Modifier.size(9.dp))
                            }
                        }
                        Column(verticalArrangement = Arrangement.spacedBy(4.dp)) {
                            StepGuideBulletRow(t("点按或上下滑"), t("切句 · 播停"), paper, accent)
                            StepGuideBulletRow(t("左右拖边"), t("换侧停靠"), paper, accent)
                        }
                        Text(t("轻点正文任意一句直达"), fontSize = 11.sp, fontWeight = FontWeight.Medium, color = accent, maxLines = 1)
                    }
                    Box(Modifier.fillMaxWidth().height(0.5.dp).background(paper.line))
                    // Lower 45.5 dp aligned directly with the 8 dp gap + 38 dp Replay orb.
                    Row(
                        Modifier
                            .fillMaxWidth()
                            .weight(1f)
                            .padding(horizontal = 14.dp),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.SpaceBetween,
                    ) {
                        if (dockedLeft) {
                            Icon(
                                Icons.arrowRight,
                                null,
                                tint = paper.ink2,
                                modifier = Modifier.size(12.dp).graphicsLayer { scaleX = -1f },
                            )
                            Text(t("重播当前句"), fontSize = 11.5.sp, fontWeight = FontWeight.Medium, color = paper.ink, maxLines = 1)
                        } else {
                            Text(t("重播当前句"), fontSize = 11.5.sp, fontWeight = FontWeight.Medium, color = paper.ink, maxLines = 1)
                            Icon(Icons.arrowRight, null, tint = paper.ink2, modifier = Modifier.size(12.dp))
                        }
                    }
                }
            }
        }

        Column(
            modifier = Modifier
                .offset {
                    IntOffset(
                        ((cxDp - railWidthDp / 2f) * density.density).roundToInt(),
                        ((cyDp - totalHeightDp / 2f) * density.density).roundToInt(),
                    )
                }
                .width(railWidthDp.dp)
                .height(totalHeightDp.dp)
                .graphicsLayer {
                    scaleX = dragScale
                    scaleY = dragScale
                }
                .semantics(mergeDescendants = true) {
                    contentDescription = capsuleLabel
                    customActions = listOf(
                        CustomAccessibilityAction(prevLabel) {
                            if (latestShowsGuide) latestDismissGuide()
                            latestPrevious()
                            true
                        },
                        CustomAccessibilityAction(playPauseLabel) {
                            if (latestShowsGuide) latestDismissGuide()
                            latestPlayPause()
                            true
                        },
                        CustomAccessibilityAction(nextLabel) {
                            if (latestShowsGuide) latestDismissGuide()
                            latestNext()
                            true
                        },
                        CustomAccessibilityAction(replayLabel) {
                            if (latestShowsGuide) latestDismissGuide()
                            latestReplay()
                            true
                        },
                        CustomAccessibilityAction(expandLabel) { latestExpand(); true },
                    )
                }
                .pointerInput(vw, vh, topInsetDp, bottomInsetDp) {
                    val railPadPx = railPadDp * density.density
                    val slotPx = slotHeightDp * density.density
                    val railHPx = railHeightDp * density.density
                    val orbCutoffPx = (railHeightDp + orbGapDp / 2f) * density.density
                    fun railZoneForLocalY(yPx: Float): Int {
                        val rel = yPx - railPadPx
                        return when {
                            rel < slotPx -> 0
                            rel < slotPx * 2f -> 1
                            else -> 2
                        }
                    }
                    fun zoneForLocalY(yPx: Float): Int =
                        if (yPx >= orbCutoffPx) 3 else railZoneForLocalY(yPx)

                    awaitEachGesture {
                        val down = awaitFirstDown(requireUnconsumed = false)
                        val startCenter = currentCenter
                        val startZone = zoneForLocalY(down.position.y)
                        val startedOnOrb = startZone == 3
                        activeZone = startZone
                        var dxPx = 0f
                        var dyPx = 0f
                        var movedAsDrag = false
                        var cancelled = false
                        var lastScrubSlot = startZone

                        while (true) {
                            val event = awaitPointerEvent()
                            val change = event.changes.firstOrNull { it.id == down.id } ?: event.changes.firstOrNull()
                            if (change == null) {
                                cancelled = true
                                break
                            }
                            if (!change.pressed) {
                                val delta = change.position - change.previousPosition
                                dxPx += delta.x
                                dyPx += delta.y
                                change.consume()
                                break
                            }
                            val delta = change.position - change.previousPosition
                            if (delta.x != 0f || delta.y != 0f) {
                                dxPx += delta.x
                                dyPx += delta.y
                                val dxDp = (dxPx / density.density).toDouble()
                                val dyDp = (dyPx / density.density).toDouble()
                                val shouldDrag = abs(dxDp) > 14.0 ||
                                    (startedOnOrb && capsuleIsDrag(dxDp, dyDp)) ||
                                    abs(dyDp) > 96.0
                                if (!movedAsDrag && shouldDrag) {
                                    movedAsDrag = true
                                    dragging = true
                                    activeZone = -1
                                }
                                if (movedAsDrag) {
                                    val updated = capsulePositionAfterDrag(
                                        startCenterX = startCenter.first.toDouble(),
                                        startCenterY = startCenter.second.toDouble(),
                                        dx = dxDp,
                                        dy = dyDp,
                                        viewportW = vw,
                                        viewportH = vh,
                                        capsuleW = railWidthDp.toDouble(),
                                        capsuleH = totalHeightDp.toDouble(),
                                        insetLeft = edgeInsetDp.toDouble(),
                                        insetTop = topInsetDp.toDouble(),
                                        insetRight = edgeInsetDp.toDouble(),
                                        insetBottom = bottomInsetDp.toDouble(),
                                    )
                                    liveCenterDp = updated.centerX.toFloat() to updated.centerY.toFloat()
                                    change.consume()
                                } else if (!startedOnOrb) {
                                    val scrubbed = railZoneForLocalY(change.position.y.coerceIn(0f, railHPx))
                                    if (scrubbed != lastScrubSlot) {
                                        lastScrubSlot = scrubbed
                                        activeZone = scrubbed
                                        haptic.performHapticFeedback(HapticFeedbackType.TextHandleMove)
                                    }
                                    change.consume()
                                }
                            }
                        }

                        val committedZone = if (activeZone >= 0) activeZone else startZone
                        val dxDp = (dxPx / density.density).toDouble()
                        val dyDp = (dyPx / density.density).toDouble()
                        if (latestShowsGuide && !cancelled) latestDismissGuide()
                        if (movedAsDrag) {
                            val finalPos = capsulePositionAfterDrag(
                                startCenterX = startCenter.first.toDouble(),
                                startCenterY = startCenter.second.toDouble(),
                                dx = dxDp,
                                dy = dyDp,
                                viewportW = vw,
                                viewportH = vh,
                                capsuleW = railWidthDp.toDouble(),
                                capsuleH = totalHeightDp.toDouble(),
                                insetLeft = edgeInsetDp.toDouble(),
                                insetTop = topInsetDp.toDouble(),
                                insetRight = edgeInsetDp.toDouble(),
                                insetBottom = bottomInsetDp.toDouble(),
                            )
                            val snappedX = if (finalPos.centerX < vw / 2.0) 0f else 1f
                            yRatio = finalPos.yRatio.toFloat()
                            Prefs.set(STEP_CAPSULE_Y_KEY, yRatio)
                            latestDockChange(snappedX)
                            haptic.performHapticFeedback(HapticFeedbackType.TextHandleMove)
                        } else if (!cancelled) {
                            haptic.performHapticFeedback(HapticFeedbackType.TextHandleMove)
                            when (committedZone) {
                                0 -> latestPrevious()
                                1 -> latestPlayPause()
                                2 -> latestNext()
                                3 -> {
                                    if (!reduce && !eink) {
                                        scope.launch {
                                            replayAngle.animateTo(-38f, YYMotion.press())
                                            replayAngle.animateTo(0f, spring(dampingRatio = 0.62f, stiffness = 360f))
                                        }
                                    }
                                    latestReplay()
                                }
                            }
                        }
                        dragging = false
                        liveCenterDp = null
                        activeZone = -1
                    }
                },
            horizontalAlignment = Alignment.CenterHorizontally,
            verticalArrangement = Arrangement.spacedBy(orbGapDp.dp),
        ) {
            val railPressed = activeZone in 0..2
            val lensSlot = if (railPressed) activeZone else 1
            LiquidGlassStepRail(
                paperBg = paper.bg,
                paperDark = paper.isDark,
                paperInk = paper.ink,
                paperLine = paper.line,
                eink = eink,
                activeSlot = lensSlot,
                pressed = railPressed,
                playing = playing,
                modifier = Modifier.width(railWidthDp.dp).height(railHeightDp.dp),
            ) { index, highlighted ->
                val icon: ImageVector = when (index) {
                    0 -> Icons.arrowUp
                    1 -> if (playing) Icons.pause else Icons.play
                    else -> Icons.arrowDown
                }
                val tintColor = when {
                    highlighted -> accent
                    index == 1 && playing -> accent
                    else -> paper.ink.copy(alpha = if (index == 1) 0.86f else 0.78f)
                }
                Icon(
                    imageVector = icon,
                    contentDescription = null,
                    tint = tintColor,
                    modifier = Modifier
                        .size(14.dp)
                        .offset(x = if (index == 1 && !playing) 0.8.dp else 0.dp),
                )
            }

            val orbPressed = activeZone == 3
            LiquidGlassStepOrb(
                paperBg = paper.bg,
                paperDark = paper.isDark,
                paperInk = paper.ink,
                paperLine = paper.line,
                eink = eink,
                pressed = orbPressed,
                modifier = Modifier.size(orbSizeDp.dp),
            ) {
                Icon(
                    imageVector = Icons.counterclockwise,
                    contentDescription = null,
                    tint = if (orbPressed) accent else paper.ink.copy(alpha = 0.80f),
                    modifier = Modifier
                        .size(14.dp)
                        .graphicsLayer { rotationZ = replayAngle.value },
                )
            }
        }
    }
}

@Composable
private fun StepGuideBulletRow(bold: String, note: String, paper: YYPaper, accent: Color) {
    Row(
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(6.dp),
    ) {
        Box(
            Modifier
                .size(4.dp)
                .clip(CircleShape)
                .background(accent.copy(alpha = 0.75f)),
        )
        Text(
            text = androidx.compose.ui.text.buildAnnotatedString {
                pushStyle(androidx.compose.ui.text.SpanStyle(color = paper.ink, fontWeight = FontWeight.Medium))
                append(bold)
                pop()
                append(" ")
                pushStyle(androidx.compose.ui.text.SpanStyle(color = paper.ink2))
                append(note)
                pop()
            },
            fontSize = 11.5.sp,
            maxLines = 1,
        )
    }
}

/** 第一次进阅读器或切换点击翻页区域后: faint tap zones — 上一页, 菜单, 下一页 — over the page,
 *  gone after three seconds until the tap-zone setting changes again. */
@Composable
private fun PageTapHint(model: ReaderModel, paper: YYPaper, blocked: Boolean) {
    var shown by remember { mutableStateOf(false) }
    var displayToken by remember { mutableIntStateOf(0) }
    val tapZoneRaw by app.yuyue.design.rememberPref(PageTurnPrefs.TAP_ZONE_KEY, TapTurnZone.HORIZONTAL.key)
    val tapSwap by app.yuyue.design.rememberPref(PageTurnPrefs.TAP_SWAP_KEY, false)
    val tapHintShown by app.yuyue.design.rememberPref(PageTurnPrefs.TAP_HINT_SHOWN_KEY, false)
    val tapZone = TapTurnZone.of(tapZoneRaw)
    val paginated = model.effectiveMode == uniffi.yuyue_core.LayoutMode.PAGINATED
    val rtl = model.isVertical
    val leftIsNext = rtl != tapSwap
    val leftTitle = if (leftIsNext) t("下一页") else t("上一页")
    val rightTitle = if (leftIsNext) t("上一页") else t("下一页")
    LaunchedEffect(tapHintShown, paginated, blocked) {
        if (tapHintShown || blocked || !paginated) return@LaunchedEffect
        Prefs.set(PageTurnPrefs.TAP_HINT_SHOWN_KEY, true)
        displayToken++
    }
    LaunchedEffect(displayToken) {
        if (displayToken == 0) return@LaunchedEffect
        shown = true
        try {
            kotlinx.coroutines.delay(3000)
        } finally {
            shown = false
        }
    }
    androidx.compose.animation.AnimatedVisibility(
        shown && paginated,
        enter = androidx.compose.animation.fadeIn(YYMotion.standard()),
        exit = androidx.compose.animation.fadeOut(YYMotion.exit()),
    ) {
        when (tapZone) {
            TapTurnZone.HORIZONTAL -> Row(Modifier.fillMaxSize()) {
                listOf(Triple(leftTitle, Icons.chevronLeft, 0.3f), Triple(t("菜单"), Icons.handTap, 0.4f), Triple(rightTitle, Icons.chevronRight, 0.3f))
                    .forEachIndexed { i, (title, icon, share) ->
                        Column(
                            Modifier.weight(share).fillMaxHeight().background(paper.ink.copy(alpha = if (i == 1) 0.07f else 0.035f)),
                            horizontalAlignment = Alignment.CenterHorizontally,
                            verticalArrangement = Arrangement.spacedBy(8.dp, Alignment.CenterVertically),
                        ) {
                            Icon(icon, null, tint = paper.ink.copy(alpha = 0.7f), modifier = Modifier.size(24.dp))
                            Text(title, fontSize = 14.sp, fontWeight = FontWeight.SemiBold, color = paper.ink.copy(alpha = 0.7f))
                        }
                        if (i < 2) Box(Modifier.width(0.5.dp).fillMaxHeight().background(paper.ink.copy(alpha = 0.12f)))
                    }
            }
            TapTurnZone.VERTICAL -> Column(Modifier.fillMaxSize()) {
                listOf(Triple(t("上一页"), Icons.chevronUp, 0.3f), Triple(t("菜单"), Icons.handTap, 0.4f), Triple(t("下一页"), Icons.chevronDown, 0.3f))
                    .forEachIndexed { i, (title, icon, share) ->
                        Column(
                            Modifier.fillMaxWidth().weight(share).background(paper.ink.copy(alpha = if (i == 1) 0.07f else 0.035f)),
                            horizontalAlignment = Alignment.CenterHorizontally,
                            verticalArrangement = Arrangement.spacedBy(8.dp, Alignment.CenterVertically),
                        ) {
                            Icon(icon, null, tint = paper.ink.copy(alpha = 0.7f), modifier = Modifier.size(24.dp))
                            Text(title, fontSize = 14.sp, fontWeight = FontWeight.SemiBold, color = paper.ink.copy(alpha = 0.7f))
                        }
                        if (i < 2) Box(Modifier.fillMaxWidth().height(0.5.dp).background(paper.ink.copy(alpha = 0.12f)))
                    }
            }
            TapTurnZone.BOTH -> Row(Modifier.fillMaxSize()) {
                Column(
                    Modifier.weight(0.3f).fillMaxHeight().background(paper.ink.copy(alpha = 0.035f)),
                    horizontalAlignment = Alignment.CenterHorizontally,
                    verticalArrangement = Arrangement.spacedBy(8.dp, Alignment.CenterVertically),
                ) {
                    Icon(Icons.chevronLeft, null, tint = paper.ink.copy(alpha = 0.7f), modifier = Modifier.size(24.dp))
                    Text(leftTitle, fontSize = 14.sp, fontWeight = FontWeight.SemiBold, color = paper.ink.copy(alpha = 0.7f))
                }
                Box(Modifier.width(0.5.dp).fillMaxHeight().background(paper.ink.copy(alpha = 0.12f)))
                Column(Modifier.weight(0.4f).fillMaxHeight()) {
                    listOf(Triple(t("上一页"), Icons.chevronUp, 0.3f), Triple(t("菜单"), Icons.handTap, 0.4f), Triple(t("下一页"), Icons.chevronDown, 0.3f))
                        .forEachIndexed { i, (title, icon, share) ->
                            Column(
                                Modifier.fillMaxWidth().weight(share).background(paper.ink.copy(alpha = if (i == 1) 0.07f else 0.035f)),
                                horizontalAlignment = Alignment.CenterHorizontally,
                                verticalArrangement = Arrangement.spacedBy(8.dp, Alignment.CenterVertically),
                            ) {
                                Icon(icon, null, tint = paper.ink.copy(alpha = 0.7f), modifier = Modifier.size(24.dp))
                                Text(title, fontSize = 14.sp, fontWeight = FontWeight.SemiBold, color = paper.ink.copy(alpha = 0.7f))
                            }
                            if (i < 2) Box(Modifier.fillMaxWidth().height(0.5.dp).background(paper.ink.copy(alpha = 0.12f)))
                        }
                }
                Box(Modifier.width(0.5.dp).fillMaxHeight().background(paper.ink.copy(alpha = 0.12f)))
                Column(
                    Modifier.weight(0.3f).fillMaxHeight().background(paper.ink.copy(alpha = 0.035f)),
                    horizontalAlignment = Alignment.CenterHorizontally,
                    verticalArrangement = Arrangement.spacedBy(8.dp, Alignment.CenterVertically),
                ) {
                    Icon(Icons.chevronRight, null, tint = paper.ink.copy(alpha = 0.7f), modifier = Modifier.size(24.dp))
                    Text(rightTitle, fontSize = 14.sp, fontWeight = FontWeight.SemiBold, color = paper.ink.copy(alpha = 0.7f))
                }
            }
        }
    }
}

/** Why reading aloud stopped. Offers downloaded offline voice pack first when available, then system TTS. */
@Composable
internal fun PlayerFailure(player: app.yuyue.speech.Player) {
    val message = player.failure ?: return
    val context = LocalContext.current
    val missing = player.missingVoice
    val offlineFallback = remember(
        message,
        missing,
        player.language,
        player.voiceVersion,
        app.yuyue.speech.KokoroModel.state,
    ) {
        player.offlineFallbackVoice()
    }
    AlertDialog(
        onDismissRequest = { player.failure = null },
        containerColor = YY.c.card,
        title = { Text(if (missing != null) t("当前设备尚未安装%@声音", missing) else t("朗读已暂停"), color = YY.c.t1) },
        text = { Text(message, color = YY.c.t2) },
        confirmButton = when {
            missing != null && offlineFallback != null -> {
                { TextButton({ player.useOfflineVoice() }) { Text(t("换成离线声音"), color = YY.tint.accent) } }
            }
            missing != null -> {
                {
                    TextButton({
                        player.failure = null
                        app.yuyue.speech.SystemVoice.Engine.openTtsSettings(context)
                    }) { Text(t("打开系统语音设置"), color = YY.tint.accent) }
                }
            }
            offlineFallback != null -> {
                { TextButton({ player.useOfflineVoice() }) { Text(t("换成离线声音"), color = YY.tint.accent) } }
            }
            else -> {
                { TextButton({ player.useSystemVoice() }) { Text(t("换成系统声音"), color = YY.tint.accent) } }
            }
        },
        dismissButton = if (missing != null) {
            { TextButton({ player.failure = null }) { Text(t("暂不播放"), color = YY.c.t2) } }
        } else {
            { TextButton({ player.retry() }) { Text(t("重试"), color = YY.c.t2) } }
        },
    )
}

/** 气泡: the card for who says a line + delivery/tone editor, anchored where its avatar was tapped. */
@Composable
private fun SpeakerLayer(model: ReaderModel) {
    val active = model.speakerPick
    var lastPick by remember { mutableStateOf<SpeakerPick?>(null) }
    if (active != null) lastPick = active
    val reduce = YYMotion.isReduceMotion()
    val scope = rememberCoroutineScope()
    var resolvedVoice by remember { mutableStateOf<app.yuyue.speech.BookVoice?>(null) }
    val lang = model.player?.language ?: model.detail?.summary?.language ?: "zh-Hans"

    LaunchedEffect(active?.section, active?.line?.quoteIndex, active?.line?.roleId, model.castVersion) {
        val p = active ?: return@LaunchedEffect
        resolvedVoice = kotlinx.coroutines.withContext(kotlinx.coroutines.Dispatchers.IO) {
            val cfg = runCatching { model.core.castConfig(model.bookID) }.getOrElse {
                uniffi.yuyue_core.CastConfig(false, uniffi.yuyue_core.CastMode.OFF, "cloud_director", null, null, false)
            }
            CastVoiceHelper.resolvedVoice(
                charId = p.line.roleId ?: "nar",
                bookId = model.bookID,
                language = lang,
                config = cfg,
                characters = p.characters,
                player = model.player,
            )
        }
    }

    if (active != null || lastPick != null) {
        BoxWithConstraints(Modifier.fillMaxSize()) {
            if (active != null) {
                Box(Modifier.fillMaxSize().clickable(interactionSource = null, indication = null) { model.speakerPick = null })
            }
            val pick = active ?: lastPick!!
            val w = maxWidth
            val h = maxHeight
            val x = (pick.x.toFloat().dp - 60.dp).coerceAtMost((w - 324.dp).coerceAtLeast(8.dp)).coerceAtLeast(8.dp)
            val y = (pick.y.toFloat().dp + 8.dp).coerceAtMost((h - 320.dp).coerceAtLeast(8.dp)).coerceAtLeast(8.dp)
            val originX = ((pick.x.toFloat().dp - x) / 316.dp).coerceIn(0f, 1f)
            val originY = ((pick.y.toFloat().dp - y) / 220.dp).coerceIn(0f, 1f)
            val origin = TransformOrigin(originX, originY)
            AnimatedVisibility(
                visible = active != null,
                modifier = Modifier.offset(x = x, y = y),
                enter = YYMotion.popoverIn(origin, reduce),
                exit = YYMotion.popoverOut(origin, reduce),
            ) {
                SpeakerCard(
                    pick = pick,
                    voiceCapability = CastVoiceHelper.capability(resolvedVoice),
                    voiceName = resolvedVoice?.let(app.yuyue.speech.Voices::title) ?: t("默认声音"),
                    choose = { model.setSpeaker(it, pick.section.toInt(), pick.line) },
                    onDelivery = { kind, mood, dir ->
                        model.setLineDelivery(pick.section.toInt(), pick.line.quoteIndex, kind, mood, dir)
                    },
                    onPreview = {
                        val voice = resolvedVoice ?: return@SpeakerCard
                        scope.launch {
                            val quoteText = kotlinx.coroutines.withContext(kotlinx.coroutines.Dispatchers.IO) {
                                val sents = runCatching { model.core.sentences(model.bookID, pick.section) }.getOrDefault(emptyList())
                                sents.getOrNull(pick.line.first.toInt())?.trim().orEmpty()
                            }.ifEmpty { t("你好，这一段由我来读。") }
                            val acting = app.yuyue.speech.VoiceActing(
                                direction = pick.line.direction,
                                mood = pick.line.mood,
                                utteranceKind = pick.line.utteranceKind,
                            )
                            if (voice is app.yuyue.speech.SystemVoice) {
                                voice.preview(quoteText, lang)
                            } else {
                                val speech = kotlinx.coroutines.withContext(kotlinx.coroutines.Dispatchers.IO) {
                                    runCatching { voice.render(quoteText, lang, acting.takeIf { !it.isFlat }) }.getOrNull()
                                }
                                if (speech != null) app.yuyue.speech.SystemVoice.Engine.preview(speech)
                            }
                        }
                    },
                    onOpenCast = {
                        model.speakerPick = null
                        model.castInitialCharId = pick.line.roleId ?: "nar"
                        model.castShown = true
                    },
                    onClose = { model.speakerPick = null },
                    others = { model.speakerOthers = pick; model.speakerPick = null },
                )
            }
        }
    }
    model.speakerOthers?.let { pick ->
        NewOrPickCharacterDialog(
            core = model.core,
            bookId = model.bookID,
            section = pick.section,
            onDismiss = { model.speakerOthers = null },
            onPick = { choice -> model.setSpeaker(choice, pick.section.toInt(), pick.line) },
        )
    }
}

/** 回到昨晚: the timer stopped the voice; 回到那里 / 不用. */
@Composable
private fun SleepReturnCard(whenText: String, place: String, paper: YYPaper, haze: HazeState, answer: (Boolean) -> Unit) {
    Row(
        Modifier.padding(bottom = 8.dp).fillMaxWidth().glass(paper, haze, RoundedCornerShape(16.dp)).padding(start = 14.dp, end = 8.dp, top = 8.dp, bottom = 8.dp),
        verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp),
    ) {
        Text(t("%@定时从 %@ 开始，之后睡着了？", whenText, place), fontSize = 12.5.sp, color = paper.ink, style = YY.tnum, modifier = Modifier.weight(1f))
        app.yuyue.design.YYButton(t("回到上次位置"), kind = app.yuyue.design.ButtonKind.Main, size = app.yuyue.design.ButtonSize.Small) { answer(true) }
        app.yuyue.design.YYButton(t("忽略"), size = app.yuyue.design.ButtonSize.Small) { answer(false) }
    }
}

/** 进度冲突: another device holds a newer position in this book, matching Apple `ElsewhereCard`. */
@Composable
private fun ReaderElsewhereCard(elsewhere: ReaderModel.Elsewhere, stay: () -> Unit, jump: () -> Unit) {
    val eink = Prefs.isReady && Prefs.bool("eink.on", false)
    val deviceName = elsewhere.progress.deviceName?.takeIf { it.isNotBlank() } ?: t("另一台设备")
    val heading = if (elsewhere.progress.fraction >= elsewhere.here) {
        t("%@ 上读到了更后面", deviceName)
    } else {
        t("%@ 上改到了更前面", deviceName)
    }
    val latestPct = "${(elsewhere.progress.fraction * 100.0).roundToInt().coerceIn(0, 100)}%"
    val herePct = "${(elsewhere.here * 100.0).roundToInt().coerceIn(0, 100)}%"
    val chapter = elsewhere.chapter?.takeIf { it.isNotBlank() }
    Column(
        Modifier.padding(bottom = 10.dp).fillMaxWidth()
            .shadow(if (eink) 0.dp else 14.dp, RoundedCornerShape(16.dp), ambientColor = Color.Black.copy(alpha = 0.12f), spotColor = Color.Black.copy(alpha = 0.18f))
            .clip(RoundedCornerShape(16.dp)).background(YY.c.card).border(0.5.dp, YY.c.line, RoundedCornerShape(16.dp))
            .padding(start = 16.dp, end = 16.dp, top = 14.dp, bottom = 12.dp),
    ) {
        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
            Icon(Icons.phone, null, tint = YY.c.t2, modifier = Modifier.size(13.dp))
            Text(heading, fontSize = 12.sp, fontWeight = FontWeight.SemiBold, color = YY.c.t1, maxLines = 1, overflow = TextOverflow.Ellipsis, modifier = Modifier.weight(1f))
            Text(app.yuyue.me.ago(elsewhere.progress.at), fontSize = 10.5.sp, color = YY.c.t3, style = YY.tnum)
        }
        elsewhere.text?.let { quote ->
            Row(
                Modifier.padding(top = 9.dp).fillMaxWidth().height(androidx.compose.foundation.layout.IntrinsicSize.Min),
                horizontalArrangement = Arrangement.spacedBy(9.dp),
            ) {
                Box(Modifier.width(2.dp).fillMaxHeight().background(YY.c.line))
                Text(
                    quote,
                    fontSize = 12.5.sp,
                    lineHeight = 19.sp,
                    fontFamily = androidx.compose.ui.text.font.FontFamily.Serif,
                    color = YY.c.t1,
                    maxLines = 2,
                    overflow = TextOverflow.Ellipsis,
                )
            }
        }
        chapter?.let { ch ->
            Text(
                ch,
                fontSize = 11.sp,
                color = YY.c.t3,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis,
                modifier = Modifier.padding(top = 7.dp),
            )
        }
        Box(Modifier.padding(top = 10.dp).fillMaxWidth().height(0.5.dp).background(YY.c.line))
        Row(
            Modifier.padding(top = 10.dp).fillMaxWidth(),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(8.dp),
        ) {
            Text(
                t("%@%@ · 这台在 %@", "", latestPct, herePct),
                fontSize = 10.5.sp,
                color = YY.c.t3,
                style = YY.tnum,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis,
                modifier = Modifier.weight(1f),
            )
            app.yuyue.design.YYButton(t("保持当前位置"), size = app.yuyue.design.ButtonSize.Small, onClick = stay)
            app.yuyue.design.YYButton(t("跳转至最新进度"), kind = app.yuyue.design.ButtonKind.Main, size = app.yuyue.design.ButtonSize.Small, onClick = jump)
        }
    }
}

/** 脚注: note marker tapped, shown in place with optional jump to notes page (matching Apple `FootnoteCard`). */
@Composable
private fun ReaderFootnoteCard(
    open: ReaderModel.OpenNote,
    bookTitle: String,
    toNotes: () -> Unit,
    done: () -> Unit,
) {
    val eink = Prefs.isReady && Prefs.bool("eink.on", false)
    val labelText = if (open.label.isBlank()) t("注") else t("注 %@", open.label)
    val place = open.note.index?.let { idx -> t("注释 %u / %u", idx, open.note.count) } ?: open.note.title
    val footer = listOfNotNull(bookTitle.takeIf { it.isNotBlank() }, place?.takeIf { it.isNotBlank() }).joinToString(" · ")
    Column(
        Modifier.padding(bottom = 10.dp).fillMaxWidth()
            .shadow(if (eink) 0.dp else 14.dp, RoundedCornerShape(16.dp), ambientColor = Color.Black.copy(alpha = 0.12f), spotColor = Color.Black.copy(alpha = 0.18f))
            .clip(RoundedCornerShape(16.dp)).background(YY.c.card).border(0.5.dp, YY.c.line, RoundedCornerShape(16.dp))
            .padding(start = 16.dp, end = 16.dp, top = 12.dp, bottom = 10.dp),
    ) {
        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(7.dp)) {
            Text(labelText, fontSize = 13.sp, fontWeight = FontWeight.SemiBold, color = YY.tint.accent)
            if (open.before.isNotBlank()) {
                Text(
                    open.before,
                    fontSize = 12.sp,
                    color = YY.c.t3,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                    modifier = Modifier.weight(1f),
                )
            } else {
                Spacer(Modifier.weight(1f))
            }
            Box(
                Modifier.size(28.dp).clip(CircleShape).clickable(onClick = done),
                contentAlignment = Alignment.Center,
            ) {
                Icon(Icons.close, t("关闭注释"), tint = YY.c.t3, modifier = Modifier.size(12.dp))
            }
        }
        Box(
            Modifier.padding(top = 6.dp, bottom = 10.dp)
                .fillMaxWidth()
                .heightIn(max = 220.dp)
                .verticalScroll(rememberScrollState()),
        ) {
            androidx.compose.foundation.text.selection.SelectionContainer {
                Text(
                    open.note.text,
                    fontSize = 15.sp,
                    lineHeight = 23.sp,
                    fontFamily = androidx.compose.ui.text.font.FontFamily.Serif,
                    color = YY.c.t1,
                    modifier = Modifier.fillMaxWidth(),
                )
            }
        }
        Box(Modifier.fillMaxWidth().height(0.5.dp).background(YY.c.line))
        Row(
            Modifier.padding(top = 9.dp).fillMaxWidth(),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(8.dp),
        ) {
            Text(
                footer,
                fontSize = 11.sp,
                color = YY.c.t3,
                style = YY.tnum,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis,
                modifier = Modifier.weight(1f),
            )
            Row(
                Modifier.clip(RoundedCornerShape(8.dp)).clickable(onClick = toNotes).padding(horizontal = 4.dp, vertical = 2.dp),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(2.dp),
            ) {
                Text(t("到注释页"), fontSize = 12.sp, fontWeight = FontWeight.Medium, color = YY.c.t2)
                Icon(Icons.chevronRight, null, tint = YY.c.t2, modifier = Modifier.size(11.dp))
            }
        }
    }
}

/** 这一段对得不太准: card above the reading capsule, matching Apple `NarrationFlagCard`. */
@Composable
private fun NarrationFlagCard(flag: ReaderModel.Flag, letBe: () -> Unit, adjust: () -> Unit) {
    val eink = Prefs.isReady && Prefs.bool("eink.on", false)
    Column(
        Modifier.padding(bottom = 8.dp).widthIn(max = 360.dp).fillMaxWidth()
            .shadow(if (eink) 0.dp else 14.dp, RoundedCornerShape(16.dp), ambientColor = Color.Black.copy(alpha = 0.12f), spotColor = Color.Black.copy(alpha = 0.18f))
            .clip(RoundedCornerShape(16.dp)).background(YY.c.card).border(0.5.dp, YY.c.line, RoundedCornerShape(16.dp))
            .padding(start = 16.dp, end = 16.dp, top = 14.dp, bottom = 12.dp),
    ) {
        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
            Box(Modifier.size(6.dp).background(YY.c.warn, CircleShape))
            Text(t("此段对齐可能存在偏差"), fontSize = 12.sp, fontWeight = FontWeight.SemiBold, color = YY.c.t1, modifier = Modifier.weight(1f))
            Text(t("第 %lld / %lld 处", flag.number.toLong(), flag.total.toLong()), fontSize = 10.sp, color = YY.c.t3, style = YY.tnum)
        }
        val note = if (flag.count > 1) t("这 %lld 句录音只听清一部分，墨线可能跟声音错开。可以先听着，回头再调。", flag.count.toLong())
        else t("这句录音只听清一部分，墨线可能跟声音错开。可以先听着，回头再调。")
        Text(note, fontSize = 11.sp, lineHeight = 16.sp, color = YY.c.t2, modifier = Modifier.padding(top = 6.dp))
        Box(Modifier.padding(top = 10.dp).fillMaxWidth().height(0.5.dp).background(YY.c.line))
        Row(Modifier.padding(top = 9.dp).fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(8.dp, Alignment.End)) {
            app.yuyue.design.YYButton(t("稍后再说"), size = app.yuyue.design.ButtonSize.Small, onClick = letBe)
            app.yuyue.design.YYButton(t("微调"), size = app.yuyue.design.ButtonSize.Small, onClick = adjust)
        }
    }
}

/** 微调: nudges one sentence's start against the recording (`−0.1 秒`, `试听这句`, `+0.1 秒`,
 *  `这一段后面的句子跟着挪`, `<` / `>`), matching Apple `TimingAdjust`. */
@OptIn(androidx.compose.material3.ExperimentalMaterial3Api::class)
@Composable
private fun TimingAdjustSheet(model: ReaderModel, initialSection: Int, initialSentence: Int, dismiss: () -> Unit) {
    var sec by remember { mutableStateOf(initialSection) }
    var sen by remember { mutableStateOf(initialSentence) }
    var follow by remember { mutableStateOf(true) }
    var tick by remember { mutableStateOf(0) }
    val scope = androidx.compose.runtime.rememberCoroutineScope()
    var previewTrack by remember { mutableStateOf<android.media.AudioTrack?>(null) }
    fun stopPreview() {
        runCatching { previewTrack?.stop(); previewTrack?.release() }
        previewTrack = null
    }
    DisposableEffect(Unit) { onDispose { stopPreview() } }
    val allOrdered = remember(model.bookID, tick) {
        model.library.recordings.timings(model.bookID)?.values?.sortedWith(compareBy({ it.section }, { it.sentence })).orEmpty()
    }
    val cur = allOrdered.firstOrNull { it.section == sec && it.sentence == sen } ?: allOrdered.firstOrNull()
    if (cur == null) {
        LaunchedEffect(Unit) { dismiss() }
        return
    }
    val curIdx = allOrdered.indexOf(cur)
    val sentences = remember(model.bookID, cur.section) {
        runCatching { model.core.sentences(model.bookID, cur.section.toUInt()) }.getOrDefault(emptyList())
    }
    fun stamp(seconds: Double): String {
        val tenths = (maxOf(0.0, seconds) * 10.0).roundToInt()
        val s = tenths / 10
        val head = if (s >= 3600) "%d:%02d:%02d".format(s / 3600, s / 60 % 60, s % 60) else "%d:%02d".format(s / 60, s % 60)
        return "$head.${tenths % 10}"
    }
    fun shift(delta: Double) {
        stopPreview()
        model.library.recordings.moveStart(model.bookID, cur.section, cur.sentence, cur.start + delta, follow)
        tick++
    }
    fun preview() {
        stopPreview()
        val start = cur.start
        val end = maxOf(cur.end, start + 1.0)
        scope.launch(kotlinx.coroutines.Dispatchers.IO) {
            val clip = model.library.recordings.voice(model.bookID)?.range(start, minOf(end, start + 15.0)) ?: return@launch
            if (clip.samples.isEmpty()) return@launch
            val track = android.media.AudioTrack.Builder()
                .setAudioAttributes(android.media.AudioAttributes.Builder().setUsage(android.media.AudioAttributes.USAGE_MEDIA).setContentType(android.media.AudioAttributes.CONTENT_TYPE_SPEECH).build())
                .setAudioFormat(android.media.AudioFormat.Builder().setEncoding(android.media.AudioFormat.ENCODING_PCM_16BIT).setSampleRate(clip.rate).setChannelMask(android.media.AudioFormat.CHANNEL_OUT_MONO).build())
                .setBufferSizeInBytes(maxOf(clip.samples.size * 2, android.media.AudioTrack.getMinBufferSize(clip.rate, android.media.AudioFormat.CHANNEL_OUT_MONO, android.media.AudioFormat.ENCODING_PCM_16BIT)))
                .setTransferMode(android.media.AudioTrack.MODE_STATIC)
                .build()
            track.write(clip.samples, 0, clip.samples.size)
            kotlinx.coroutines.withContext(kotlinx.coroutines.Dispatchers.Main) {
                previewTrack = track
                runCatching { track.play() }
            }
        }
    }
    androidx.compose.material3.ModalBottomSheet(onDismissRequest = { stopPreview(); dismiss() }, sheetState = androidx.compose.material3.rememberModalBottomSheetState(skipPartiallyExpanded = true), containerColor = YY.c.bg, dragHandle = { app.yuyue.design.YYSheetDragHandle(bottom = 2.dp) }) {
        Column(Modifier.padding(horizontal = 16.dp).padding(bottom = 24.dp), verticalArrangement = Arrangement.spacedBy(12.dp)) {
            app.yuyue.design.YYSheetHeader(t("微调"), t("第 %lld 章 · 第 %lld 句", (cur.section + 1).toLong(), (cur.sentence + 1).toLong())) { stopPreview(); dismiss() }
            Column(Modifier.fillMaxWidth().clip(RoundedCornerShape(14.dp)).background(YY.c.card).border(0.5.dp, YY.c.line, RoundedCornerShape(14.dp)).padding(12.dp)) {
                val contextText = androidx.compose.ui.text.buildAnnotatedString {
                    sentences.getOrNull(cur.sentence - 1)?.let { pushStyle(androidx.compose.ui.text.SpanStyle(color = YY.c.t3)); append(it); pop() }
                    sentences.getOrNull(cur.sentence)?.let { pushStyle(androidx.compose.ui.text.SpanStyle(color = YY.c.t1, background = YY.tint.accentSoft, fontWeight = FontWeight.Medium)); append(it); pop() }
                    sentences.getOrNull(cur.sentence + 1)?.let { pushStyle(androidx.compose.ui.text.SpanStyle(color = YY.c.t3)); append(it); pop() }
                }
                Text(contextText, fontSize = 13.sp, lineHeight = 20.sp, maxLines = 4, overflow = androidx.compose.ui.text.style.TextOverflow.Ellipsis)
                Text(t("这句从 %@ 开始", stamp(cur.start)), fontSize = 11.sp, fontWeight = FontWeight.SemiBold, color = YY.tint.accent, style = YY.tnum, modifier = Modifier.padding(top = 8.dp))
            }
            Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                app.yuyue.design.YYButton(t("−0.1 秒"), wide = true, modifier = Modifier.weight(1f)) { shift(-0.1) }
                app.yuyue.design.YYButton(t("试听这句"), kind = app.yuyue.design.ButtonKind.Raised, icon = Icons.play, wide = true, modifier = Modifier.weight(1.4f)) { preview() }
                app.yuyue.design.YYButton(t("+0.1 秒"), wide = true, modifier = Modifier.weight(1f)) { shift(0.1) }
            }
            app.yuyue.design.YYGroup {
                row {
                    Row(Modifier.fillMaxWidth().padding(vertical = 8.dp), verticalAlignment = Alignment.CenterVertically) {
                        Text(t("这一段后面的句子跟着挪"), fontSize = 13.sp, color = YY.c.t1, modifier = Modifier.weight(1f))
                        androidx.compose.material3.Switch(
                            follow, { follow = it },
                            colors = androidx.compose.material3.SwitchDefaults.colors(checkedTrackColor = YY.tint.fill, checkedThumbColor = YY.c.card, uncheckedTrackColor = YY.c.inset, uncheckedBorderColor = YY.c.line),
                        )
                    }
                }
            }
            Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                app.yuyue.design.YYButton("", icon = Icons.chevronLeft, wide = true, enabled = curIdx > 0, modifier = Modifier.weight(1f).semantics { contentDescription = t("上一句") }) {
                    stopPreview()
                    allOrdered.getOrNull(curIdx - 1)?.let { sec = it.section; sen = it.sentence }
                }
                app.yuyue.design.YYButton("", icon = Icons.chevronRight, wide = true, enabled = curIdx in 0 until allOrdered.lastIndex, modifier = Modifier.weight(1f).semantics { contentDescription = t("下一句") }) {
                    stopPreview()
                    allOrdered.getOrNull(curIdx + 1)?.let { sec = it.section; sen = it.sentence }
                }
                app.yuyue.design.YYButton(t("完成"), kind = app.yuyue.design.ButtonKind.Main, wide = true, modifier = Modifier.weight(1.2f)) { stopPreview(); dismiss() }
            }
        }
    }
}

/**
 * 阅读中离线旁白下好后的毛玻璃轻提示：
 * 刚下好时展开 3.2 秒提示并支持一键点 × 关闭；未操作则收起为带绿点的圆形声波图标，
 * 支持点击左上角 × 或向右轻滑关闭，点击打开「选择声音」面板。
 */
@Composable
private fun ReadyOfflineVoiceOrb(
    voiceId: String,
    voiceName: String,
    paper: YYPaper,
    haze: HazeState,
    openPicker: () -> Unit,
    dismiss: () -> Unit,
    modifier: Modifier = Modifier,
) {
    var expanded by remember(voiceId) { mutableStateOf(true) }
    var dragX by remember(voiceId) { mutableStateOf(0f) }
    val density = LocalDensity.current
    val dismissThresholdPx = with(density) { 34.dp.toPx() }
    val fadeRangePx = with(density) { 96.dp.toPx() }

    LaunchedEffect(voiceId) {
        expanded = true
        dragX = 0f
        kotlinx.coroutines.delay(3200)
        expanded = false
    }

    Box(
        modifier = modifier
            .offset { IntOffset(dragX.roundToInt(), 0) }
            .alpha((1f - dragX / fadeRangePx).coerceIn(0.2f, 1f))
            .pointerInput(voiceId, expanded) {
                if (expanded) return@pointerInput
                detectHorizontalDragGestures(
                    onHorizontalDrag = { _, dragAmount ->
                        dragX = (dragX + dragAmount).coerceAtLeast(0f)
                    },
                    onDragEnd = {
                        if (dragX >= dismissThresholdPx) {
                            dismiss()
                        } else {
                            dragX = 0f
                        }
                    },
                    onDragCancel = { dragX = 0f },
                )
            },
    ) {
        Row(
            modifier = Modifier
                .height(42.dp)
                .glass(paper, haze, CircleShape)
                .animateContentSize(YYMotion.standard())
                .clickable(onClick = openPicker)
                .semantics { contentDescription = t("离线声音「%@」已下好，点此选择声音", voiceName) },
            verticalAlignment = Alignment.CenterVertically,
        ) {
            Box(
                modifier = Modifier
                    .padding(start = if (expanded) 7.dp else 0.dp)
                    .size(if (expanded) 28.dp else 42.dp),
                contentAlignment = Alignment.Center,
            ) {
                Box(
                    modifier = Modifier
                        .size(28.dp)
                        .clip(CircleShape)
                        .background(if (expanded) YY.c.ok.copy(alpha = 0.14f) else Color.Transparent),
                    contentAlignment = Alignment.Center,
                ) {
                    Icon(
                        Icons.waveform,
                        contentDescription = null,
                        tint = if (expanded) YY.c.ok else paper.ink,
                        modifier = Modifier.size(16.dp),
                    )
                    Box(
                        Modifier
                            .align(Alignment.TopEnd)
                            .offset(x = (-1).dp, y = 1.dp)
                            .size(7.dp)
                            .background(YY.c.ok, CircleShape)
                            .border(1.5.dp, paper.glass, CircleShape),
                    )
                }
            }
            if (expanded) {
                Column(
                    modifier = Modifier.padding(start = 8.dp, end = 6.dp),
                    verticalArrangement = Arrangement.spacedBy(1.dp),
                ) {
                    Text(
                        t("离线声音「%@」已就绪", voiceName),
                        fontSize = 12.sp,
                        fontWeight = FontWeight.SemiBold,
                        color = paper.ink,
                        maxLines = 1,
                    )
                    Text(
                        t("点此选择声音"),
                        fontSize = 10.5.sp,
                        color = paper.ink2,
                        maxLines = 1,
                    )
                }
                Box(
                    modifier = Modifier
                        .padding(end = 6.dp)
                        .size(24.dp)
                        .clip(CircleShape)
                        .background(paper.ink.copy(alpha = 0.08f))
                        .clickable(onClick = dismiss)
                        .semantics { contentDescription = t("关闭声音提示") },
                    contentAlignment = Alignment.Center,
                ) {
                    Icon(Icons.close, contentDescription = null, tint = paper.ink2, modifier = Modifier.size(12.dp))
                }
            }
        }
        if (!expanded) {
            Box(
                modifier = Modifier
                    .align(Alignment.TopStart)
                    .offset(x = (-5).dp, y = (-5).dp)
                    .size(20.dp)
                    .shadow(2.dp, CircleShape)
                    .clip(CircleShape)
                    .background(paper.glass.copy(alpha = 0.96f))
                    .border(0.75.dp, if (paper.isDark) Color.White.copy(alpha = 0.12f) else paper.line, CircleShape)
                    .clickable(onClick = dismiss)
                    .semantics { contentDescription = t("暂不换声音，关闭提示") },
                contentAlignment = Alignment.Center,
            ) {
                Icon(Icons.close, contentDescription = null, tint = paper.ink2, modifier = Modifier.size(10.dp))
            }
        }
    }
}

/**
 * Isolated observer so `model.sentence` reads never trigger full `ReaderScreen` recomposition
 * on every page turn, scroll settle, or TTS sentence advance.
 */
@Composable
private fun StepGuideSentenceObserver(
    model: ReaderModel,
    onGuided: () -> Unit,
) {
    val latestOnGuided by rememberUpdatedState(onGuided)
    var lastGuidedSentence by remember { mutableStateOf<Int?>(null) }
    val currentSentence = model.sentence
    LaunchedEffect(currentSentence) {
        val prev = lastGuidedSentence
        if (prev != null && prev != currentSentence) {
            latestOnGuided()
        }
        lastGuidedSentence = currentSentence
    }
}
