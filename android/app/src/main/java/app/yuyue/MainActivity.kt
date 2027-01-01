package app.yuyue

import androidx.compose.foundation.layout.statusBars
import android.content.Intent
import android.net.Uri
import android.os.Bundle
import androidx.activity.ComponentActivity
import androidx.activity.SystemBarStyle
import androidx.activity.compose.BackHandler
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.testTagsAsResourceId
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.drawBehind
import androidx.compose.ui.draw.shadow
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.text.style.TextOverflow
import kotlin.math.roundToInt
import androidx.compose.foundation.clickable
import androidx.compose.foundation.selection.selectable
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.RowScope
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.navigationBars
import androidx.compose.foundation.layout.asPaddingValues
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.windowInsetsPadding
import androidx.compose.foundation.layout.width
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.staticCompositionLocalOf
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.animation.togetherWith
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableDoubleStateOf
import androidx.compose.runtime.mutableStateListOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.zIndex
import androidx.compose.ui.layout.onSizeChanged
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.core.content.IntentCompat
import app.yuyue.design.pressScale
import app.yuyue.design.pressable
import app.yuyue.design.BottomNav
import app.yuyue.design.BottomTab
import app.yuyue.design.Icons
import app.yuyue.design.TabIcons
import app.yuyue.design.YY
import app.yuyue.design.YuyueTheme
import app.yuyue.design.Prefs
import app.yuyue.design.rememberPref
import app.yuyue.library.Library
import app.yuyue.reader.ReaderScreen
import app.yuyue.shelf.ShelfScreen
import com.kyant.backdrop.Backdrop
import com.kyant.backdrop.backdrops.layerBackdrop
import com.kyant.backdrop.backdrops.rememberLayerBackdrop
import dev.chrisbanes.haze.HazeInput
import dev.chrisbanes.haze.HazeState
import dev.chrisbanes.haze.blur.HazeBlurStyle
import dev.chrisbanes.haze.blur.HazeColorEffect
import dev.chrisbanes.haze.blur.hazeBlur
import dev.chrisbanes.haze.hazeSource
import dev.chrisbanes.haze.rememberHazeState
import kotlinx.coroutines.launch

/**
 * Single host activity targeted by all launcher icon `<activity-alias>` entries in `AndroidManifest.xml`
 * (including `.MainActivity`, the default blue fish alias). Keeping the real activity distinct from
 * the launcher aliases lets icon switching toggle aliases without ever disabling this activity.
 */
class AppActivity : ComponentActivity() {
    private val library: Library get() = (application as YuyueApp).library
    private val xiaomiPen by lazy { app.yuyue.reader.XiaomiPenEngine(this) }

    override fun onCreate(savedInstanceState: Bundle?) {
        AppLanguage.apply(this)
        enableEdgeToEdge(
            statusBarStyle = SystemBarStyle.auto(android.graphics.Color.TRANSPARENT, android.graphics.Color.TRANSPARENT),
            navigationBarStyle = SystemBarStyle.auto(android.graphics.Color.TRANSPARENT, android.graphics.Color.TRANSPARENT),
        )
        super.onCreate(savedInstanceState)
        // Made again for a new language (通用 › 语言): the words, and the core's, in it.
        val wantKind = when (AppLanguage.effective(this)) {
            AppLanguage.ZH_HANT -> L10n.Kind.Hant
            AppLanguage.EN -> L10n.Kind.En
            else -> L10n.Kind.Hans
        }
        if (wantKind != L10n.kind) {
            L10n.load(this)
            uniffi.yuyue_core.setUiLanguage(when (L10n.kind) {
                L10n.Kind.Hant -> "zh-Hant"
                L10n.Kind.Hans -> "zh-Hans"
                L10n.Kind.En -> "en"
            })
        }
        if (savedInstanceState == null) handle(intent)
        setContent {
            YuyueTheme {
                androidx.compose.foundation.layout.Box(
                    Modifier.semantics { testTagsAsResourceId = true }
                ) {
                    Root(library)
                    app.yuyue.design.InkSweepOnce()
                }
            }
        }
    }

    override fun onConfigurationChanged(newConfig: android.content.res.Configuration) {
        super.onConfigurationChanged(newConfig)
        AppLanguage.apply(this)
    }

    /** 音量键与小米触控笔手势翻页: down turns on, up turns back. */
    override fun onKeyDown(keyCode: Int, event: android.view.KeyEvent): Boolean {
        // Xiaomi Focus Pen Pro gestures (#7875) reuse gamepad keycodes. They are
        // pen gestures only while HyperOS's engine has registered 语阅, never from
        // a gamepad/joystick. Forward the first DOWN of a held gesture to the
        // reader's page-turn handler; an unbound gesture is a no-op there.
        val penForward = app.yuyue.reader.XiaomiPenKeys.forward(keyCode)
        if (penForward != null &&
            app.yuyue.reader.XiaomiPenKeys.nameFor(keyCode, event.source, xiaomiPen.registered) != null
        ) {
            if (event.repeatCount == 0) app.yuyue.reader.VolumeKeys.handler?.invoke(penForward)
            return true
        }

        if (event.repeatCount == 0 && event.isCtrlPressed && keyCode == android.view.KeyEvent.KEYCODE_G) {
            if (app.yuyue.reader.ProgressKeys.handler?.invoke() == true) return true
        }

        if (event.repeatCount == 0 && app.yuyue.reader.StepKeys.handler?.invoke(keyCode) == true) {
            return true
        }

        if (app.yuyue.reader.VolumeKeys.onVolumeKeyDown(keyCode)) return true
        return super.onKeyDown(keyCode, event)
    }

    override fun onKeyUp(keyCode: Int, event: android.view.KeyEvent): Boolean {
        if (app.yuyue.reader.VolumeKeys.onVolumeKeyUp(keyCode)) return true
        return super.onKeyUp(keyCode, event)
    }

    override fun onStart() {
        super.onStart()
        app.yuyue.caption.CaptionManager.setAppInBackground(false, applicationContext)
    }

    override fun onStop() {
        if (!isChangingConfigurations) {
            app.yuyue.caption.CaptionManager.setAppInBackground(true, applicationContext)
        }
        super.onStop()
    }

    // The pen engine sends gestures to the registered app instead of the system,
    // so hold the registration only while 语阅 is in front (as Xiaomi's guide does).
    override fun onResume() {
        super.onResume()
        xiaomiPen.register()
    }

    override fun onPause() {
        app.yuyue.reader.VolumeKeys.resetPressedKeys()
        xiaomiPen.unregister()
        super.onPause()
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        handle(intent)
    }

    /** 用语阅打开: books opened or shared from other apps go into the library. */
    @androidx.annotation.OptIn(androidx.media3.common.util.UnstableApi::class)
    private fun handle(intent: Intent?) {
        intent ?: return
        if (intent.action == app.yuyue.speech.PlaybackService.ACTION_OPEN_NOW_PLAYING) {
            if (library.presented == null) {
                val activeBookId = app.yuyue.speech.Session.current?.detail?.summary?.id
                    ?: app.yuyue.speech.Session.audio?.bookID
                    ?: library.listening
                if (activeBookId != null) {
                    library.presented = activeBookId
                } else {
                    val activePodcastId = app.yuyue.speech.Session.podcast?.activeIssueID
                        ?: library.podcastHub.takeIf { library.hasPodcastHub && it.isPlaying }?.activeIssueID
                    if (activePodcastId != null) {
                        library.podcastHub.requestedOpenIssueID = activePodcastId
                    }
                }
            }
            return
        }
        val uris = mutableListOf<Uri>()
        when (intent.action) {
            Intent.ACTION_VIEW -> intent.data?.let { uris += it }
            Intent.ACTION_SEND -> IntentCompat.getParcelableExtra(intent, Intent.EXTRA_STREAM, Uri::class.java)?.let { uris += it }
            Intent.ACTION_SEND_MULTIPLE -> IntentCompat.getParcelableArrayListExtra(intent, Intent.EXTRA_STREAM, Uri::class.java)?.let { uris += it }
        }
        if (uris.isNotEmpty()) library.importUris(uris, source = "share_in")
        // Debug builds: `-e listen <书 id>,<章>,<句>` reads the book aloud from there.
        if (BuildConfig.DEBUG) intent.getStringExtra("listen")?.split(',')?.takeIf { it.size == 3 }?.let { (b, sec, n) ->
            runCatching { library.core.saveProgress(b, uniffi.yuyue_core.Position(sec.toUInt(), n.toUInt())) }
            // `-e bubbles 1`: in 气泡模式.
            intent.getStringExtra("bubbles")?.let { on -> runCatching { library.core.setBookBubbles(b, on == "1") } }
            library.books.firstOrNull { it.id == b }?.let { library.open(it, Library.OpenIntent.Listen) }
        }
        // Debug builds: `-e importPath <file in the app's own folder>` brings it in as 导入 would.
        // Debug builds: `-e updateBase http://10.0.2.2:8000/` checks for updates in a folder of one's own.
        if (BuildConfig.DEBUG) intent.getStringExtra("updateBase")?.let { app.yuyue.design.Prefs.set(app.yuyue.update.Updates.BASE_KEY, it) }
        if (BuildConfig.DEBUG) intent.getStringExtra("importPath")?.let { library.importUris(listOf(Uri.fromFile(java.io.File(it)))) }
        // Debug builds: `-e relayout <有声书 id>,<电子书 id>` lays out again what was heard (the
        // transcript kept), then the new lay-out's work goes on.
        if (BuildConfig.DEBUG) intent.getStringExtra("relayout")?.split(',')?.takeIf { it.size == 2 }?.let { (a, e) ->
            runCatching { library.core.audiobookPair(a, e) }
            library.recordings.workOn(a, null)
        }
        // Debug builds: `-e pair <有声书 id>,<电子书 id>` lays the one against the other (合成).
        if (BuildConfig.DEBUG) intent.getStringExtra("pair")?.split(',')?.takeIf { it.size == 2 }?.let { (a, e) ->
            val audio = library.books.firstOrNull { it.id == a }
            val ebook = library.books.firstOrNull { it.id == e }
            if (audio != null && ebook != null) {
                library.recordings.make(audio, ebook)
                library.presented = audio.id
            }
        }
    }
}

/** A page pushed over a tab. */
sealed interface Page {
    data object Wifi : Page
    data object Remote : Page
    data object Watched : Page
    data object Feedback : Page
    data object Sync : Page
    data object Update : Page
    data class Record(val book: String) : Page
}

/** The phone, as on iPhone: customizable tabs along the bottom (2–5 entries, 我的 always kept),
 *  and a book over all of them, full screen. */
@Composable
fun Root(library: Library) {
    val bottomTabsRaw by rememberPref(BottomNav.KEY, BottomNav.DEFAULT_RAW)
    val shelfHiddenRaw by rememberPref(BottomNav.SHELF_HIDDEN_KEY, BottomNav.DEFAULT_HIDDEN_SHELF_RAW)
    val navConfig = remember(bottomTabsRaw, shelfHiddenRaw) { BottomNav.config(bottomTabsRaw, shelfHiddenRaw) }
    val navTabs = navConfig.tabs
    var tab by rememberSaveable { mutableStateOf(if (BottomTab.Shelf in navTabs) BottomTab.Shelf else navTabs.first()) }
    LaunchedEffect(navTabs) {
        if (tab !in navTabs) tab = navTabs.first()
    }
    var notesPop by remember { androidx.compose.runtime.mutableIntStateOf(0) }
    var mePop by remember { androidx.compose.runtime.mutableIntStateOf(0) }
    var captionSettingsOpen by rememberSaveable { mutableStateOf(false) }
    val pages = remember { mutableStateListOf<Page>() }
    // 书架 tapped again, and where the shelf is, for its tab to wear (restored across tabs and launches).
    val chrome = remember {
        val initial = if (Prefs.isReady) {
            app.yuyue.shelf.ShelfPlace.parse(Prefs.string(app.yuyue.shelf.ShelfPlace.PREF_KEY, ""))
        } else {
            app.yuyue.shelf.ShelfPlace.Books
        }
        app.yuyue.shelf.ShelfChrome(initial)
    }
    val eink = app.yuyue.design.LocalEInkOn.current
    val liquidChosen by rememberPref(app.yuyue.design.LiquidGlass.KEY, false)
    val useLiquid = app.yuyue.design.LiquidGlass.supported && liquidChosen && !eink
    val shelfHasSwitcher = remember(navConfig, library.collections.size) {
        BottomNav.shelfHasSwitcher(navConfig, hasCollections = library.collections.isNotEmpty())
    }
    LaunchedEffect(navConfig, shelfHasSwitcher, useLiquid, library.collections) {
        chrome.hasSwitcher = shelfHasSwitcher
        val detached = useLiquid && BottomNav.usesDetachedSearchOrb(navTabs)
        val mainTabs = if (detached) navTabs.dropLast(1) else navTabs
        val shelfIdx = mainTabs.indexOf(BottomTab.Shelf)
        chrome.stackAlignment = when {
            shelfIdx <= 0 -> Alignment.BottomStart
            shelfIdx == mainTabs.lastIndex && !detached -> Alignment.BottomEnd
            else -> Alignment.BottomCenter
        }
        if (shelfIdx < 0 || !shelfHasSwitcher) chrome.switching = false
        // If the active shelf sub-place was promoted to its own tab, hidden, or its collection was deleted, reset immediately.
        val folded = BottomNav.foldedInShelf(navConfig)
        val foldedPlaces = listOf(app.yuyue.shelf.ShelfPlace.Books) + folded.mapNotNull {
            when (it) {
                BottomTab.Progress -> app.yuyue.shelf.ShelfPlace.Progress
                BottomTab.Podcasts -> app.yuyue.shelf.ShelfPlace.Podcasts
                BottomTab.Audio -> app.yuyue.shelf.ShelfPlace.Audio
                BottomTab.Notes -> app.yuyue.shelf.ShelfPlace.Notes
                else -> null
            }
        }
        val valid = app.yuyue.shelf.ShelfPlace.resolveValid(
            chrome.place,
            foldedPlaces,
            library.collections.map { it.id }.toSet(),
        )
        if (valid != chrome.place) {
            chrome.place = valid
            if (Prefs.isReady) Prefs.set(app.yuyue.shelf.ShelfPlace.PREF_KEY, valid.key)
        }
        chrome.name = when (val p = chrome.place) {
            app.yuyue.shelf.ShelfPlace.Books -> null
            app.yuyue.shelf.ShelfPlace.Progress -> t("进度")
            app.yuyue.shelf.ShelfPlace.Podcasts -> t("播客")
            app.yuyue.shelf.ShelfPlace.Audio -> t("有声")
            app.yuyue.shelf.ShelfPlace.Notes -> t("笔记")
            is app.yuyue.shelf.ShelfPlace.Collection -> library.collections.firstOrNull { it.id == p.id }?.name ?: t("合集")
        }
        chrome.icon = when (val p = chrome.place) {
            app.yuyue.shelf.ShelfPlace.Books -> null
            app.yuyue.shelf.ShelfPlace.Progress -> app.yuyue.shelf.PlaceIcons.progress
            app.yuyue.shelf.ShelfPlace.Podcasts -> app.yuyue.shelf.PlaceIcons.podcasts
            app.yuyue.shelf.ShelfPlace.Audio -> app.yuyue.shelf.PlaceIcons.audio
            app.yuyue.shelf.ShelfPlace.Notes -> app.yuyue.shelf.PlaceIcons.notes
            is app.yuyue.shelf.ShelfPlace.Collection -> library.collections.firstOrNull { it.id == p.id }?.let { app.yuyue.library.CollectionIcon.of(it) } ?: Icons.collection
        }
    }
    var lastBook by rememberPref("phone.lastBook", "")

    // 检查更新: once a day at most (the APK from GitHub only).
    val context = androidx.compose.ui.platform.LocalContext.current
    PlaybackNotificationPermissionEffect(library)
    LaunchedEffect(Unit) { app.yuyue.update.Updates.checkNow(context) }
    // 通用 › 启动时继续上次阅读: 上次停在书页上，打开 App 就直接回到那一页.
    LaunchedEffect(Unit) {
        if (library.presented == null) {
            val availableIds = library.books.asSequence().filter { it.available }.map { it.id }.toSet()
            app.yuyue.me.General.bookToReopen(
                reopenLast = Prefs.bool(app.yuyue.me.General.REOPEN_LAST, app.yuyue.me.General.REOPEN_LAST_DEFAULT),
                lastBook = lastBook,
                availableIds = availableIds,
            )?.let { library.presented = it }
        }
    }
    val haze = rememberHazeState()
    val paperBg by rememberUpdatedState(YY.c.bg)
    val pageBackdrop = rememberLayerBackdrop {
        drawRect(paperBg)
        drawContent()
    }
    val density = LocalDensity.current
    var barHeight by remember { mutableStateOf(0.dp) }
    val requestedBook = library.presented
    val presentedBook = requestedBook?.let { id -> library.books.firstOrNull { it.id == id } }
    val openPodcastID = if (library.hasPodcastHub) library.podcastHub.requestedOpenIssueID else null
    val activeScreen: String? = when {
        openPodcastID != null -> "Podcasts"
        presentedBook != null -> "Reader"
        pages.lastOrNull() == Page.Feedback -> "Feedback"
        pages.isEmpty() -> when (tab) {
            BottomTab.Shelf -> when (chrome.place) {
                app.yuyue.shelf.ShelfPlace.Podcasts -> "Podcasts"
                app.yuyue.shelf.ShelfPlace.Notes -> "Notes"
                else -> "Shelf"
            }
            BottomTab.Podcasts -> "Podcasts"
            BottomTab.Audio, BottomTab.Progress -> "Shelf"
            BottomTab.Notes -> "Notes"
            BottomTab.Me -> null // Tracked inside MeScreen based on its route stack.
            BottomTab.Search -> null
        }
        else -> null
    }
    LaunchedEffect(activeScreen) {
        activeScreen?.let { app.yuyue.analytics.AirTraffic.screen(it) }
    }
    Box(Modifier.fillMaxSize().background(YY.c.bg)) {
        val coveredByOpaqueReader = presentedBook != null || openPodcastID != null
        val rootTabForeground = pages.isEmpty() && !captionSettingsOpen && !coveredByOpaqueReader
        // The page runs under the tab bar (and 播放条), which blurs/refracts what scrolls beneath it.
        // Pause backdrop/haze capture while full-screen opaque Reader/PDF/Audiobook/Podcast covers the shelf.
        val backdropCaptureMod = when {
            coveredByOpaqueReader -> Modifier
            useLiquid -> Modifier.layerBackdrop(pageBackdrop)
            !eink -> Modifier.hazeSource(haze)
            else -> Modifier
        }
        val visitedTabs = remember { mutableStateListOf(tab) }
        if (tab !in visitedTabs) visitedTabs += tab
        CompositionLocalProvider(LocalTabBarHeight provides barHeight) {
            Box(Modifier.fillMaxSize().then(backdropCaptureMod)) {
                // Keep visited bottom-bar tabs mounted (measuring/placing ONLY the active tab) so
                // switching tabs is instant with zero disposal/SQLite re-query, while pushed sub-pages
                // animate cleanly over the preserved root tab.
                val reducePages = app.yuyue.design.YYMotion.isReduceMotion()
                PersistentTabHost(activeTab = tab, visitedTabs = visitedTabs) { currentTab ->
                    val isTabForeground = rootTabForeground && tab == currentTab
                    when (currentTab) {
                        BottomTab.Shelf -> ShelfScreen(library, chrome, openWifi = { pages += Page.Wifi }, openRemote = { pages += Page.Remote }, openWatched = { pages += Page.Watched }, openFeedback = { pages += Page.Feedback }, openSync = { pages += Page.Sync }, openRecord = { pages += Page.Record(it) }, isForeground = isTabForeground)
                        BottomTab.Podcasts -> ShelfScreen(library, chrome, openWifi = { pages += Page.Wifi }, openRemote = { pages += Page.Remote }, openWatched = { pages += Page.Watched }, openFeedback = { pages += Page.Feedback }, openSync = { pages += Page.Sync }, openRecord = { pages += Page.Record(it) }, fixedPlace = app.yuyue.shelf.ShelfPlace.Podcasts, isForeground = isTabForeground)
                        BottomTab.Audio -> ShelfScreen(library, chrome, openWifi = { pages += Page.Wifi }, openRemote = { pages += Page.Remote }, openWatched = { pages += Page.Watched }, openFeedback = { pages += Page.Feedback }, openSync = { pages += Page.Sync }, openRecord = { pages += Page.Record(it) }, fixedPlace = app.yuyue.shelf.ShelfPlace.Audio, isForeground = isTabForeground)
                        BottomTab.Progress -> ShelfScreen(library, chrome, openWifi = { pages += Page.Wifi }, openRemote = { pages += Page.Remote }, openWatched = { pages += Page.Watched }, openFeedback = { pages += Page.Feedback }, openSync = { pages += Page.Sync }, openRecord = { pages += Page.Record(it) }, fixedPlace = app.yuyue.shelf.ShelfPlace.Progress, isForeground = isTabForeground)
                        BottomTab.Notes -> app.yuyue.notes.NotesScreen(library, notesPop, isForeground = isTabForeground)
                        BottomTab.Me -> app.yuyue.me.MeScreen(
                            library = library,
                            pop = mePop,
                            isForeground = isTabForeground,
                            onOpenCaption = { captionSettingsOpen = true },
                        )
                        BottomTab.Search -> app.yuyue.search.SearchScreen(library)
                    }
                }
                androidx.compose.animation.AnimatedContent(
                    pages.lastOrNull() to pages.size,
                    transitionSpec = {
                        app.yuyue.design.YYMotion.push(targetState.second > initialState.second, reducePages)
                    },
                    label = "page",
                ) { (page, _) ->
                    if (page != null) {
                        app.yuyue.design.PredictiveBackSurface(
                            enabled = !captionSettingsOpen && pages.isNotEmpty(),
                            reduce = reducePages,
                            onBack = { if (pages.isNotEmpty()) pages.removeAt(pages.lastIndex) },
                        ) {
                            Box(Modifier.fillMaxSize().pointerInput(Unit) {}) {
                                when (page) {
                                    Page.Wifi -> app.yuyue.me.SubPage(t("Wi‑Fi 传书"), { pages.removeAt(pages.lastIndex) }) { app.yuyue.shelf.WifiPage(library) }
                                    Page.Remote -> app.yuyue.shelf.RemotePage(library) { pages.removeAt(pages.lastIndex) }
                                    Page.Watched -> app.yuyue.me.SubPage(t("自动导入文件夹"), { pages.removeAt(pages.lastIndex) }) { app.yuyue.shelf.WatchedPage(library) }
                                    Page.Feedback -> app.yuyue.me.SubPage(t("反馈"), { pages.removeAt(pages.lastIndex) }) { app.yuyue.feedback.FeedbackPage { pages.removeAt(pages.lastIndex) } }
                                    Page.Sync -> app.yuyue.me.SubPage(t("同步"), { pages.removeAt(pages.lastIndex) }) { app.yuyue.me.SyncPage(library) }
                                    Page.Update -> app.yuyue.me.SubPage(t("检查更新"), { pages.removeAt(pages.lastIndex) }) { app.yuyue.update.UpdateScreen() }
                                    is Page.Record -> app.yuyue.shelf.BookRecordPage(library, page.book) { pages.removeAt(pages.lastIndex) }
                                }
                            }
                        }
                    }
                }
            }
            // Rendered outside `hazeSource` / `layerBackdrop` so the live Caption WebView composites cleanly.
            androidx.compose.animation.AnimatedVisibility(
                visible = captionSettingsOpen,
                enter = app.yuyue.design.YYMotion.push(true, app.yuyue.design.YYMotion.isReduceMotion()).targetContentEnter,
                exit = app.yuyue.design.YYMotion.push(false, app.yuyue.design.YYMotion.isReduceMotion()).initialContentExit,
            ) {
                app.yuyue.design.PredictiveBackSurface(
                    enabled = captionSettingsOpen,
                    reduce = app.yuyue.design.YYMotion.isReduceMotion(),
                    keepStateOnCommit = true,
                    onBack = { captionSettingsOpen = false },
                ) {
                    app.yuyue.me.SubPage(t("悬浮书词"), { captionSettingsOpen = false }) {
                        app.yuyue.caption.CaptionSettingsPage(library)
                    }
                }
            }
        }
        val onPodcastShelf = pages.isEmpty() && ((tab == BottomTab.Shelf && chrome.place == app.yuyue.shelf.ShelfPlace.Podcasts) || tab == BottomTab.Podcasts)
        val capsuleHaze = if (!useLiquid && !eink && !captionSettingsOpen && !coveredByOpaqueReader) haze else null
        Column(Modifier.align(Alignment.BottomCenter).fillMaxWidth().onSizeChanged { barHeight = with(density) { it.height.toDp() } }) {
            TabBar(navTabs, tab, chrome, haze, pageBackdrop, useLiquid, eink, { NowPlayingBar(library, onPodcastShelf, capsuleHaze) }) {
                // 书架 tapped while already there: the shelf's folded places stand up over it (only when switcher is active).
                chrome.switching = it == BottomTab.Shelf && tab == BottomTab.Shelf && pages.isEmpty() && chrome.hasSwitcher && !chrome.switching
                if (it == BottomTab.Notes && tab == BottomTab.Notes && pages.isEmpty()) notesPop++
                if (it == BottomTab.Me && tab == BottomTab.Me && pages.isEmpty()) mePop++
                captionSettingsOpen = false
                tab = it; pages.clear()
            }
        }
        val activeToast = library.toast
        if (activeToast != null) {
            app.yuyue.shelf.UndoToast(activeToast, { library.undo() }, Modifier.align(Alignment.TopCenter).windowInsetsPadding(WindowInsets.statusBars).padding(horizontal = 16.dp, vertical = 6.dp))
        } else if (rootTabForeground && tab == BottomTab.Shelf && app.yuyue.update.Updates.showsFloatingCapsule) {
            app.yuyue.update.Updates.offer?.let { updateOffer ->
                app.yuyue.update.UpdateFloatingCapsule(
                    offer = updateOffer,
                    phase = app.yuyue.update.Updates.phase,
                    onOpenDetails = { pages += Page.Update },
                    onPrimaryAction = {
                        if (app.yuyue.update.Updates.phase == app.yuyue.update.UpdatePhase.Ready) {
                            app.yuyue.update.Updates.startInstall(context)
                        } else {
                            pages += Page.Update
                        }
                    },
                    onDismiss = { app.yuyue.update.Updates.dismissCapsule() },
                    modifier = Modifier.align(Alignment.TopCenter).windowInsetsPadding(WindowInsets.statusBars).padding(horizontal = 16.dp, vertical = 6.dp),
                )
            }
        }
        // A book opens via the WebView-safe cover hero overlay (or slides up like a sheet for
        // 有声书 matching its 收起 chevron), and closes smoothly back; the last one stays drawn while it goes.
        var shownBook by remember { mutableStateOf<String?>(null) }
        var shownFormat by remember { mutableStateOf<uniffi.yuyue_core.BookFormat?>(null) }
        if (presentedBook != null) {
            shownBook = presentedBook.id
            shownFormat = presentedBook.format
        }
        LaunchedEffect(requestedBook, presentedBook) {
            // A newly restored book is resolved by the next composition.
            if (requestedBook != null && presentedBook == null && library.presented == requestedBook) {
                library.presented = null
                lastBook = ""
            }
        }
        val reduceBook = app.yuyue.design.YYMotion.isReduceMotion()
        val isAudioBook = shownFormat == uniffi.yuyue_core.BookFormat.AUDIO
        val isWebReader = shownFormat != null && shownFormat != uniffi.yuyue_core.BookFormat.AUDIO && shownFormat != uniffi.yuyue_core.BookFormat.PDF
        // Avoid animating scale or starting from alpha=0 on WebView-backed ReaderScreen: Android 15/16
        // HWUI can skip or stall the initial WebView functor draw pass under animated transform layers.
        // Instead, BookOpenHeroOverlay below renders a pure Compose cover-to-page hero above the WebView.
        val bookEnter = when {
            isWebReader && reduceBook -> androidx.compose.animation.EnterTransition.None
            isWebReader -> androidx.compose.animation.fadeIn(app.yuyue.design.YYMotion.quick(), initialAlpha = 0.01f)
            reduceBook -> androidx.compose.animation.fadeIn(app.yuyue.design.YYMotion.quick())
            isAudioBook -> androidx.compose.animation.slideInVertically(app.yuyue.design.YYMotion.layout()) { it }
            else -> androidx.compose.animation.fadeIn(app.yuyue.design.YYMotion.popover()) +
                androidx.compose.animation.scaleIn(app.yuyue.design.YYMotion.layout(), initialScale = 0.95f)
        }
        val bookExit = when {
            isWebReader && reduceBook -> androidx.compose.animation.ExitTransition.None
            isWebReader -> androidx.compose.animation.fadeOut(app.yuyue.design.YYMotion.exit())
            reduceBook -> androidx.compose.animation.fadeOut(app.yuyue.design.YYMotion.exit())
            isAudioBook -> androidx.compose.animation.slideOutVertically(app.yuyue.design.YYMotion.exit()) { it }
            else -> androidx.compose.animation.fadeOut(app.yuyue.design.YYMotion.exit()) +
                androidx.compose.animation.scaleOut(app.yuyue.design.YYMotion.exit(), targetScale = 0.96f)
        }
        androidx.compose.animation.AnimatedVisibility(
            presentedBook != null,
            enter = bookEnter,
            exit = bookExit,
        ) {
            shownBook?.let { id ->
                LaunchedEffect(id) { lastBook = id }
                val closeBook = {
                    library.presented = null
                    lastBook = ""
                }
                app.yuyue.design.PredictiveBackSurface(
                    enabled = presentedBook != null,
                    reduce = reduceBook,
                    style = app.yuyue.design.PredictiveBackStyle.ReaderCard,
                    keepStateOnCommit = true,
                    resetKey = presentedBook?.id,
                    onBack = closeBook,
                ) {
                    when (shownFormat) {
                        uniffi.yuyue_core.BookFormat.PDF -> app.yuyue.pdf.PdfScreen(library, id, closeBook)
                        uniffi.yuyue_core.BookFormat.AUDIO -> app.yuyue.shelf.AudiobookScreen(library, id, closeBook)
                        null -> Unit
                        else -> ReaderScreen(library, id, closeBook)
                    }
                }
            }
        }
        app.yuyue.design.BookOpenHeroOverlay(
            book = if (isWebReader || shownFormat == uniffi.yuyue_core.BookFormat.PDF) presentedBook else null,
            paperBg = YY.c.bg,
            reduce = reduceBook,
        )

        library.presentedTheatreBookId?.let { theatreBookId ->
            var theatreDetail by remember(theatreBookId) { mutableStateOf<uniffi.yuyue_core.BookDetail?>(null) }
            var theatreStartSection by remember(theatreBookId) { mutableStateOf(0u) }
            LaunchedEffect(theatreBookId) {
                val loaded = kotlinx.coroutines.withContext(kotlinx.coroutines.Dispatchers.IO) {
                    val detail = runCatching { library.core.book(theatreBookId) }.getOrNull()
                    val eps = runCatching { library.core.theatreListEpisodes(theatreBookId) }.getOrDefault(emptyList())
                    val startSec = eps.firstOrNull { it.status == uniffi.yuyue_core.TheatreStatus.READY }?.section
                        ?: eps.firstOrNull()?.section
                        ?: runCatching { library.core.progress(theatreBookId)?.position?.section }.getOrNull()
                        ?: detail?.start
                        ?: 0u
                    detail to startSec
                }
                theatreDetail = loaded.first
                theatreStartSection = loaded.second
            }
            theatreDetail?.let { detail ->
                app.yuyue.reader.TheatreRootSheet(
                    core = library.core,
                    dataDir = library.dataDir,
                    bookId = theatreBookId,
                    bookTitle = detail.summary.title,
                    coverPath = detail.summary.coverPath,
                    sections = detail.sections,
                    toc = detail.toc,
                    currentSection = theatreStartSection,
                    language = detail.summary.language,
                    player = null,
                    onJumpToProse = { sec, sent ->
                        library.presentedTheatreBookId = null
                        library.open(theatreBookId, uniffi.yuyue_core.Position(sec, sent.coerceAtLeast(0).toUInt()))
                    },
                    onClose = { library.presentedTheatreBookId = null },
                )
            }
        }

        var shownPodcast by remember { mutableStateOf<String?>(null) }
        if (openPodcastID != null) shownPodcast = openPodcastID
        androidx.compose.animation.AnimatedVisibility(
            openPodcastID != null,
            enter = if (reduceBook) androidx.compose.animation.fadeIn(app.yuyue.design.YYMotion.standard()) else androidx.compose.animation.fadeIn(app.yuyue.design.YYMotion.standard()) + androidx.compose.animation.scaleIn(app.yuyue.design.YYMotion.standard(), initialScale = 0.97f),
            exit = if (reduceBook) androidx.compose.animation.fadeOut(app.yuyue.design.YYMotion.exit()) else androidx.compose.animation.fadeOut(app.yuyue.design.YYMotion.exit()) + androidx.compose.animation.scaleOut(app.yuyue.design.YYMotion.exit(), targetScale = 0.98f),
        ) {
            shownPodcast?.let { issueId ->
                val closePodcast = { library.podcastHub.requestedOpenIssueID = null }
                app.yuyue.design.PredictiveBackSurface(
                    enabled = openPodcastID != null,
                    reduce = reduceBook,
                    style = app.yuyue.design.PredictiveBackStyle.ReaderCard,
                    keepStateOnCommit = true,
                    resetKey = openPodcastID,
                    onBack = closePodcast,
                ) {
                    app.yuyue.podcast.PodcastReaderScreen(library, issueId, closePodcast)
                }
            }
        }
    }

    // Books put in the watched folder come in whenever 语阅 comes to the front; sync pulls on
    // foreground, runs a low-frequency keep-up only while foregrounded, and pushes local edits on background.
    val lifecycle = androidx.lifecycle.compose.LocalLifecycleOwner.current.lifecycle
    var isForeground by remember { mutableStateOf(lifecycle.currentState.isAtLeast(androidx.lifecycle.Lifecycle.State.STARTED)) }
    LaunchedEffect(isForeground) {
        if (isForeground) library.sync.keepUp()
    }
    androidx.compose.runtime.DisposableEffect(lifecycle) {
        val observer = androidx.lifecycle.LifecycleEventObserver { _, e ->
            if (e == androidx.lifecycle.Lifecycle.Event.ON_START) {
                isForeground = true
                library.scope.launch { library.watched.scan(library) }
                library.sync.onForeground()
                library.kosync.onForeground()
                app.yuyue.update.Updates.startCheck(context, byHand = false)
            }
            if (e == androidx.lifecycle.Lifecycle.Event.ON_RESUME) app.yuyue.update.Updates.launchPendingConfirmIfAny(context)
            if (e == androidx.lifecycle.Lifecycle.Event.ON_STOP) {
                isForeground = false
                library.sync.pushIfDirty()
                library.kosync.pushIfDirty()
            }
        }
        lifecycle.addObserver(observer)
        onDispose { lifecycle.removeObserver(observer) }
    }
    library.openedSnapshot?.let { (file, info) -> app.yuyue.me.SnapshotImportSheet(library, file, info) { library.openedSnapshot = null } }
    library.pendingRecording?.let { app.yuyue.shelf.AudiobookImportSheet(library, it) }

    library.pendingCellularDownload?.let { book ->
        AlertDialog(
            onDismissRequest = { library.dismissCellularDownload() },
            containerColor = YY.c.card,
            title = { Text(t("使用移动网络下载？"), color = YY.c.t1) },
            text = { Text(t("当前未连接 Wi‑Fi，将使用移动网络下载《%@》。", book.title), color = YY.c.t2) },
            confirmButton = { TextButton({ library.confirmCellularDownload() }) { Text(t("下载"), color = YY.tint.accent) } },
            dismissButton = { TextButton({ library.dismissCellularDownload() }) { Text(t("取消"), color = YY.c.t2) } },
        )
    }

    library.currentAlert?.let { alert ->
        AlertDialog(
            onDismissRequest = { library.alert = null },
            containerColor = YY.c.card,
            title = { Text(alert.title ?: t("操作遇到问题"), color = YY.c.t1) },
            text = { Text(alert.message, color = YY.c.t2) },
            confirmButton = { TextButton({ library.alert = null }) { Text(t("确定"), color = YY.tint.accent) } },
        )
    }
}

/** How much of the bottom the tab bar (and 播放条) covers: a tab's list pads its end by this so
 *  the last row scrolls clear of it. */
val LocalTabBarHeight = staticCompositionLocalOf { 0.dp }

/** The tab bar flush with the bottom edge: paper colour
 *  at 88% over a blur of the page, a hairline on top; four tabs with icon and word, the one that
 *  is on filled and in the theme's fill colour (墨蓝 by default, ink under 墨黑). While a book is read aloud the 播放条 sits inside it, on
 *  the same blurred paper, above the tabs. */
@Composable
private fun TabBar(
    navTabs: List<BottomTab>,
    tab: BottomTab,
    chrome: app.yuyue.shelf.ShelfChrome,
    haze: HazeState,
    backdrop: Backdrop,
    useLiquid: Boolean,
    eink: Boolean,
    playing: @Composable () -> Unit,
    select: (BottomTab) -> Unit,
) {
    if (useLiquid) {
        LiquidTabBar(navTabs, tab, chrome, backdrop, playing, select)
        return
    }
    val paper = YY.c.bg
    val style = remember(paper) {
        HazeBlurStyle {
            blurRadius(20.dp)
            backgroundColor(paper)
            colorEffects(listOf(HazeColorEffect.tint(paper.copy(alpha = 0.88f))))
        }
    }
    val barBg = if (eink) Modifier.background(paper) else Modifier.hazeBlur(HazeInput.Sources(haze), style)
    Column(Modifier.fillMaxWidth()) {
        // Floating 播放条 hovers in transparent space above the bottom navigation bar — never fused into it.
        playing()
        Column(Modifier.fillMaxWidth().then(barBg)) {
            Box(Modifier.fillMaxWidth().height(YY.s(0.5f)).background(YY.c.line))
            // Clear the system navigation bar (0 on hardware-key phones or hidden gesture bars) plus 7dp of breathing room.
            Row(
                Modifier
                    .fillMaxWidth()
                    .windowInsetsPadding(WindowInsets.navigationBars)
                    .padding(start = YY.s(4), end = YY.s(4), top = YY.s(5), bottom = 7.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                val placeIcon = chrome.icon
                val showMeBadge = app.yuyue.update.Updates.showsBadge
                for (item in navTabs) {
                    val icon = if (item == BottomTab.Shelf) (placeIcon ?: TabIcons.shelf) else item.icon
                    val iconOn = if (item == BottomTab.Shelf) (placeIcon?.let(app.yuyue.shelf.PlaceIcons::filled) ?: TabIcons.shelfOn) else item.iconOn
                    val label = if (item == BottomTab.Shelf) (chrome.name ?: item.title) else item.title
                    TabItem(
                        icon = icon,
                        iconOn = iconOn,
                        title = label,
                        on = tab == item,
                        switch = item == BottomTab.Shelf && chrome.hasSwitcher,
                        badge = item == BottomTab.Me && showMeBadge,
                    ) { select(item) }
                }
            }
        }
    }
}

/**
 * Floating Liquid Glass bottom bar (Android 13+ when `appearance.liquidGlass` is on):
 * renders the user's customized tabs with a draggable refractive glass selection lens powered
 * by Kyant0 Backdrop; when 搜索 sits last (and 3+ tabs are enabled), 搜索 stands in its own
 * detached circular glass orb on the right matching iOS 26.
 */
@Composable
private fun LiquidTabBar(
    navTabs: List<BottomTab>,
    tab: BottomTab,
    chrome: app.yuyue.shelf.ShelfChrome,
    backdrop: Backdrop,
    playing: @Composable () -> Unit,
    select: (BottomTab) -> Unit,
) {
    val inset = WindowInsets.navigationBars.asPaddingValues().calculateBottomPadding()
    val detachedSearch = BottomNav.usesDetachedSearchOrb(navTabs)
    val mainTabs = if (detachedSearch) navTabs.dropLast(1) else navTabs
    val mainIndex = mainTabs.indexOf(tab)
    val placeIcon = chrome.icon
    val shelfIcon = placeIcon ?: TabIcons.shelf
    val shelfIconOn = placeIcon?.let(app.yuyue.shelf.PlaceIcons::filled) ?: TabIcons.shelfOn
    val shelfTitle = chrome.name ?: BottomTab.Shelf.title
    val showMeBadge = app.yuyue.update.Updates.showsBadge
    val labels = mainTabs.map { if (it == BottomTab.Shelf) shelfTitle else it.title }

    Column(
        Modifier
            .fillMaxWidth()
            .padding(bottom = maxOf(12.dp, inset + 8.dp)),
    ) {
        playing()
        Row(
            Modifier
                .fillMaxWidth()
                .padding(horizontal = 16.dp)
                .zIndex(1f),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(10.dp),
        ) {
            // Left (or full) floating capsule with draggable refractive glass lens.
            app.yuyue.design.LiquidBottomTabBar(
                backdrop = backdrop,
                selectedIndex = mainIndex,
                tabCount = mainTabs.size,
                tabLabels = labels,
                onSelect = { idx -> mainTabs.getOrNull(idx)?.let(select) },
                modifier = Modifier.weight(1f).height(62.dp),
            ) { index, active ->
                val item = mainTabs.getOrNull(index) ?: return@LiquidBottomTabBar
                val icon = if (item == BottomTab.Shelf) shelfIcon else item.icon
                val iconOn = if (item == BottomTab.Shelf) shelfIconOn else item.iconOn
                val title = if (item == BottomTab.Shelf) shelfTitle else item.title
                LiquidTabSlot(
                    icon = icon,
                    iconOn = iconOn,
                    title = title,
                    active = active,
                    switch = item == BottomTab.Shelf && chrome.hasSwitcher,
                    badge = item == BottomTab.Me && showMeBadge,
                )
            }
            // Right floating circle: 搜索 (when 搜索 is placed last and 3+ tabs are shown).
            if (detachedSearch) {
                val searchOn = tab == BottomTab.Search
                app.yuyue.design.LiquidGlassOrb(
                    backdrop = backdrop,
                    selected = searchOn,
                    onClick = { select(BottomTab.Search) },
                    modifier = Modifier.size(62.dp),
                ) {
                    Icon(
                        if (searchOn) TabIcons.searchOn else TabIcons.search,
                        contentDescription = t("搜索"),
                        tint = if (searchOn) YY.tint.fill else YY.c.t1.copy(alpha = 0.78f),
                        modifier = Modifier.size(24.dp),
                    )
                }
            }
        }
    }
}

@Composable
private fun RowScope.LiquidTabSlot(
    icon: ImageVector,
    iconOn: ImageVector,
    title: String,
    active: Boolean,
    switch: Boolean = false,
    badge: Boolean = false,
) {
    val color = if (active) YY.tint.fill else YY.c.t1.copy(alpha = 0.78f)
    Column(
        Modifier.weight(1f).fillMaxHeight().padding(vertical = 2.dp),
        horizontalAlignment = Alignment.CenterHorizontally,
        verticalArrangement = Arrangement.spacedBy(YY.s(0.4f), Alignment.CenterVertically),
    ) {
        Row(verticalAlignment = Alignment.CenterVertically) {
            if (switch) androidx.compose.foundation.layout.Spacer(Modifier.width(7.dp))
            Box {
                Icon(if (active) iconOn else icon, null, tint = color, modifier = Modifier.size(24.dp))
                if (badge) Box(Modifier.align(Alignment.TopEnd).size(7.dp).offset(2.dp, (-2).dp).clip(CircleShape).background(YY.c.danger))
            }
            if (switch) Icon(TabIcons.switchChevron, null, tint = color.copy(alpha = if (active) 1f else 0f), modifier = Modifier.size(width = 7.dp, height = 24.dp))
        }
        Text(
            title,
            style = YY.font(10f, if (active) FontWeight.SemiBold else FontWeight.Medium).copy(lineHeight = YY.sp(12f)),
            color = color,
            maxLines = 1,
            overflow = TextOverflow.Ellipsis,
        )
    }
}

@Composable
private fun RowScope.TabItem(icon: ImageVector, iconOn: ImageVector, title: String, on: Boolean, switch: Boolean = false, badge: Boolean = false, onClick: () -> Unit) {
    val color = if (on) YY.tint.fill else YY.c.t2
    val press = remember { MutableInteractionSource() }
    Column(
        Modifier.weight(1f).heightIn(min = YY.s(44)).padding(vertical = 2.dp)
            .selectable(on, interactionSource = press, indication = null, role = androidx.compose.ui.semantics.Role.Tab, onClick = onClick),
        horizontalAlignment = Alignment.CenterHorizontally,
        // 2px wanted; Android's line box for the word already adds about 1.6 of it.
        verticalArrangement = Arrangement.spacedBy(YY.s(0.4f), Alignment.CenterVertically),
    ) {
        Row(verticalAlignment = Alignment.CenterVertically, modifier = Modifier.pressScale(press, 0.9f)) {
            // As much nothing on the left as the ⌃⌄ on the right keeps the icon over its name.
            if (switch) androidx.compose.foundation.layout.Spacer(Modifier.width(7.dp))
            Box {
                Icon(if (on) iconOn else icon, null, tint = color, modifier = Modifier.size(24.dp))
                if (badge) Box(Modifier.align(Alignment.TopEnd).size(7.dp).offset(2.dp, (-2).dp).clip(CircleShape).background(YY.c.danger))
            }
            if (switch) Icon(TabIcons.switchChevron, null, tint = color.copy(alpha = if (on) 1f else 0f), modifier = Modifier.size(width = 7.dp, height = 24.dp))
        }
        Text(title, style = YY.font(10f, if (on) FontWeight.SemiBold else FontWeight.Medium).copy(lineHeight = YY.sp(12f)), color = color)
    }
}

/** Requests `POST_NOTIFICATIONS` once on Android 13+ when listening starts so the media notification card displays reliably. */
@Composable
private fun PlaybackNotificationPermissionEffect(library: Library) {
    if (android.os.Build.VERSION.SDK_INT < android.os.Build.VERSION_CODES.TIRAMISU) return
    val context = androidx.compose.ui.platform.LocalContext.current
    val podcastPlaying = library.hasPodcastHub && library.podcastHub.isPlaying
    val listeningActive = library.listening != null || podcastPlaying
    val launcher = androidx.activity.compose.rememberLauncherForActivityResult(
        androidx.activity.result.contract.ActivityResultContracts.RequestPermission(),
    ) { }
    LaunchedEffect(listeningActive) {
        if (!listeningActive) return@LaunchedEffect
        val granted = androidx.core.content.ContextCompat.checkSelfPermission(
            context,
            android.Manifest.permission.POST_NOTIFICATIONS,
        ) == android.content.pm.PackageManager.PERMISSION_GRANTED
        if (granted) return@LaunchedEffect
        if (Prefs.isReady && Prefs.bool("notif.playbackPermissionAsked", false)) return@LaunchedEffect
        if (Prefs.isReady) Prefs.set("notif.playbackPermissionAsked", true)
        runCatching { launcher.launch(android.Manifest.permission.POST_NOTIFICATIONS) }
    }
}

@Composable
fun Placeholder(title: String) {
    Box(Modifier.fillMaxSize().background(YY.c.bg), contentAlignment = Alignment.Center) {
        Text(title, color = YY.c.t3)
    }
}

/** The 播放条 while a book or podcast plays in the background (52dp slim frosted milk-glass capsule
 *  with trailing fold pill, paused `×` close, and `appearance.nowPlayingBar` visibility toggle). */
@Composable
private fun NowPlayingBar(library: Library, onPodcastShelf: Boolean = false, haze: HazeState? = null) {
    val showBar by rememberPref(app.yuyue.design.NowPlayingBarPrefs.KEY, true)
    if (!showBar) return

    var collapsed by rememberSaveable { mutableStateOf(false) }
    val activeBookID = when (val held = library.nowPlaying) {
        is app.yuyue.speech.AudiobookPlayer -> held.bookID
        is app.yuyue.reader.ReaderModel -> held.bookID
        else -> null
    }
    LaunchedEffect(activeBookID) {
        if (activeBookID != null) collapsed = false
    }

    (library.nowPlaying as? app.yuyue.speech.AudiobookPlayer)?.let {
        AudioPlayingBar(library, it, collapsed, haze) { collapsed = it }
        return
    }
    val model = library.nowPlaying as? app.yuyue.reader.ReaderModel
    if (model == null) {
        if (!onPodcastShelf && library.hasPodcastHub) {
            val hub = library.podcastHub
            val issue = hub.activeIssue
            if (issue != null && hub.isPlaying && hub.requestedOpenIssueID == null) {
                app.yuyue.podcast.PodcastMiniPlayerBar(
                    library = library,
                    issue = issue,
                    collapsed = collapsed,
                    onCollapsedChange = { collapsed = it },
                    onDismiss = { hub.stopPlayback() },
                    haze = haze,
                ) {
                    hub.requestedOpenIssueID = issue.id
                }
            }
        }
        return
    }
    val player = model.player ?: return
    val book = library.books.firstOrNull { it.id == model.bookID } ?: return
    if (player.state == app.yuyue.speech.Player.State.Stopped) {
        LaunchedEffect(Unit) { model.close(); library.nowPlaying = null }
        return
    }
    val spot = player.spot
    val chapter = spot?.let { s -> model.detail?.let { app.yuyue.reader.ReaderModel.chapterTitle(it, s.section) } }
    val primaryLine = player.line?.takeIf { it.isNotBlank() } ?: chapter ?: book.title
    val playing = player.state == app.yuyue.speech.Player.State.Playing || player.state == app.yuyue.speech.Player.State.Loading
    var sentenceTickSec by remember(spot) { mutableDoubleStateOf(0.0) }
    LaunchedEffect(spot, playing) {
        if (!playing || spot == null) return@LaunchedEffect
        while (true) {
            kotlinx.coroutines.delay(1000L)
            sentenceTickSec += 1.0
        }
    }
    val clockText = remember(spot, player.rate, sentenceTickSec) {
        spot?.let { app.yuyue.podcast.PodcastFormat.clock(player.sectionElapsedSeconds(sentenceTickSec)) }
    }
    val durationText = remember(spot, player.rate) {
        player.sectionDurationSeconds.takeIf { it > 0.0 }?.let { app.yuyue.podcast.PodcastFormat.clock(it) }
    }

    app.yuyue.design.SlimNowPlayingCapsule(
        title = primaryLine,
        sourceName = book.title,
        clock = clockText,
        duration = durationText,
        isPlaying = playing,
        progress = player.sectionProgress.toFloat().coerceIn(0f, 1f),
        collapsed = collapsed,
        onCollapsedChange = { collapsed = it },
        onOpen = { library.presented = book.id },
        onTogglePlay = { player.toggle() },
        onDismiss = {
            library.nowPlaying = null
            model.close()
        },
        haze = haze,
    ) { mini ->
        val shape = RoundedCornerShape(if (mini) 3.5.dp else 5.dp)
        val borderColor = if (YY.dark) Color.White.copy(alpha = 0.14f) else Color.Black.copy(alpha = 0.09f)
        Box(
            Modifier
                .clip(shape)
                .border(0.5.dp, borderColor, shape),
        ) {
            if (mini) {
                app.yuyue.shelf.BookCover(book, Modifier.size(width = 15.dp, height = 20.dp))
            } else {
                app.yuyue.shelf.BookCover(book, Modifier.size(width = 23.dp, height = 31.dp))
            }
        }
    }
}

/** The 播放条 for an 有声书: 52dp slim frosted milk-glass capsule with fold & close. */
@androidx.annotation.OptIn(androidx.media3.common.util.UnstableApi::class)
@Composable
private fun AudioPlayingBar(
    library: Library,
    player: app.yuyue.speech.AudiobookPlayer,
    collapsed: Boolean,
    haze: HazeState?,
    onCollapsedChange: (Boolean) -> Unit,
) {
    val book = library.books.firstOrNull { it.id == player.bookID } ?: return
    val (at, of) = player.inChapter
    val progress = if (of > 0) (at / of).toFloat().coerceIn(0f, 1f) else 0f

    app.yuyue.design.SlimNowPlayingCapsule(
        title = player.title(player.chapter),
        sourceName = book.title,
        clock = app.yuyue.podcast.PodcastFormat.clock(at),
        duration = of.takeIf { it > 0.0 }?.let { app.yuyue.podcast.PodcastFormat.clock(it) },
        isPlaying = player.isPlaying,
        progress = progress,
        collapsed = collapsed,
        onCollapsedChange = onCollapsedChange,
        onOpen = { library.presented = book.id },
        onTogglePlay = { player.toggle() },
        onDismiss = {
            library.nowPlaying = null
            player.close()
        },
        haze = haze,
    ) { mini ->
        val shape = RoundedCornerShape(if (mini) 5.dp else 7.dp)
        val borderColor = if (YY.dark) Color.White.copy(alpha = 0.14f) else Color.Black.copy(alpha = 0.09f)
        Box(
            Modifier
                .clip(shape)
                .border(0.5.dp, borderColor, shape),
        ) {
            if (mini) {
                app.yuyue.shelf.SquareCover(book, Modifier.size(19.dp), radius = 5.dp, shadow = 0.dp)
            } else {
                app.yuyue.shelf.SquareCover(book, Modifier.size(30.dp), radius = 7.dp, shadow = 0.dp)
            }
        }
    }
}

/**
 * Keeps visited root tabs mounted in composition while measuring/placing ONLY [activeTab], so
 * switching tabs is instant with zero disposal/SQLite reload and inactive tabs incur zero layout,
 * draw, touch, or accessibility cost.
 */
@Composable
private fun PersistentTabHost(
    activeTab: BottomTab,
    visitedTabs: List<BottomTab>,
    content: @Composable (BottomTab) -> Unit,
) {
    val activeIndex = visitedTabs.indexOf(activeTab)
    androidx.compose.ui.layout.Layout(
        content = {
            for (t in visitedTabs) {
                androidx.compose.runtime.key(t) {
                    Box(Modifier.fillMaxSize()) {
                        content(t)
                    }
                }
            }
        },
        modifier = Modifier.fillMaxSize(),
    ) { measurables, constraints ->
        val placeable = measurables.getOrNull(activeIndex)?.measure(constraints)
        layout(constraints.maxWidth, constraints.maxHeight) {
            placeable?.placeRelative(0, 0)
        }
    }
}
