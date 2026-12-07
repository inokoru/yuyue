package app.yuyue.speech

import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.os.Looper
import android.os.PowerManager
import androidx.core.content.ContextCompat
import androidx.media3.common.MediaItem
import androidx.media3.common.MediaMetadata
import androidx.media3.common.SimpleBasePlayer
import androidx.media3.common.util.UnstableApi
import androidx.media3.session.MediaSession
import androidx.media3.session.LibraryResult
import androidx.media3.session.MediaLibraryService
import androidx.media3.session.MediaLibraryService.LibraryParams
import androidx.media3.session.MediaLibraryService.MediaLibrarySession
import androidx.media3.session.SessionError
import com.google.common.collect.ImmutableList
import app.yuyue.AppActivity
import com.google.common.util.concurrent.Futures
import com.google.common.util.concurrent.ListenableFuture
import java.io.File
import androidx.media3.common.Player as Media3Player

/**
 * 通知栏、锁屏、耳机: the book being read aloud as one media item whose title is the book and
 * whose line is the sentence being read. Play and pause go to the player; next and previous
 * move by one sentence, as on iPhone's lock screen and headphones.
 */
@UnstableApi
object Session {
    /** The player the notification and the car control now. */
    var current: Player? = null
        private set
    val player: SessionPlayer by lazy { SessionPlayer() }

    /** This player is the one the notification controls now. */
    fun claim(p: Player) {
        val prev = current
        val prevAudio = audio
        val prevPodcast = podcast
        val switched = prevAudio != null || prevPodcast != null
        current = p
        audio = null
        podcast = null
        if (prev !== p) prev?.stop()
        prevAudio?.pause()
        prevPodcast?.pause()
        app.yuyue.YuyueApp.instance.library.stopOtherShelfPlayback(p.detail.summary.id)
        if (switched) onPlayerChanged?.invoke()
        player.refresh()
        p.startService()
    }

    fun release(p: Player) {
        if (current === p) {
            current = null
            player.refresh()
            stopServiceIfIdle()
        }
    }

    fun update() = player.refresh()
    fun updateLine() = player.refresh()

    /** Pauses any active playback (TTS, audiobook, podcast) before playing a voice preview. */
    fun pauseActivePlayback() {
        current?.pause()
        audio?.pause()
        podcast?.pause()
    }

    /** 有声书: its own ExoPlayer goes to the notification instead of the sentence player. */
    var audio: AudiobookPlayer? = null
        private set
    /** 播客 / 书房电台: its sessionPlayer goes to the notification and lock screen. */
    var podcast: app.yuyue.podcast.PodcastHub? = null
        private set
    /** Set while the service runs, to hand the session the player that's playing. */
    internal var onPlayerChanged: (() -> Unit)? = null
    internal var onStopService: (() -> Unit)? = null
    @Volatile
    internal var isServiceRunning: Boolean = false

    internal val hasOwner: Boolean get() = current != null || audio != null || podcast != null

    private fun stopServiceIfIdle() {
        if (!hasOwner) onStopService?.invoke()
    }

    fun claimAudio(p: AudiobookPlayer) {
        val prev = current
        val prevAudio = audio
        val prevPodcast = podcast
        current = null
        podcast = null
        audio = p
        prev?.stop()
        prevPodcast?.pause()
        if (prevAudio !== p) prevAudio?.pause()
        app.yuyue.YuyueApp.instance.library.stopOtherShelfPlayback(p.bookID)
        onPlayerChanged?.invoke()
        p.startService()
    }

    fun releaseAudio(p: AudiobookPlayer) {
        if (audio !== p) return
        audio = null
        onPlayerChanged?.invoke()
        stopServiceIfIdle()
    }

    fun claimPodcast(hub: app.yuyue.podcast.PodcastHub) {
        val prev = current
        val prevAudio = audio
        val prevPodcast = podcast
        current = null
        audio = null
        podcast = hub
        prev?.stop()
        prevAudio?.pause()
        if (prevPodcast !== hub) prevPodcast?.pause()
        onPlayerChanged?.invoke()
        runCatching { PlaybackService.start(app.yuyue.YuyueApp.instance) }.onFailure { hub.startService() }
    }

    fun releasePodcast(hub: app.yuyue.podcast.PodcastHub) {
        if (podcast !== hub) return
        podcast = null
        onPlayerChanged?.invoke()
        stopServiceIfIdle()
    }

    /** What the session should hold now. */
    val sessionPlayer: Media3Player get() = podcast?.sessionPlayer ?: audio?.sessionPlayer ?: player

    class SessionPlayer : SimpleBasePlayer(Looper.getMainLooper()) {
        private var artBook: String? = null
        private var art: ByteArray? = null
        private val artCache = android.util.LruCache<String, ByteArray>(12)
        private val artExecutor = java.util.concurrent.Executors.newSingleThreadExecutor()
        private val mainHandler = android.os.Handler(Looper.getMainLooper())

        fun refresh() = invalidateState()

        override fun getState(): State {
            val p = current
            val commands = Media3Player.Commands.Builder().addAll(
                COMMAND_PLAY_PAUSE, COMMAND_STOP, COMMAND_SEEK_TO_NEXT, COMMAND_SEEK_TO_PREVIOUS,
                COMMAND_SEEK_TO_NEXT_MEDIA_ITEM, COMMAND_SEEK_TO_PREVIOUS_MEDIA_ITEM,
                COMMAND_GET_CURRENT_MEDIA_ITEM, COMMAND_GET_METADATA, COMMAND_GET_TIMELINE,
                // Android Auto picks a book to hear.
                COMMAND_SET_MEDIA_ITEM, COMMAND_CHANGE_MEDIA_ITEMS, COMMAND_PREPARE,
            ).build()
            val builder = State.Builder().setAvailableCommands(commands)
            if (p == null || p.state == Player.State.Stopped) {
                return builder.setPlaybackState(STATE_IDLE).setPlayWhenReady(false, PLAY_WHEN_READY_CHANGE_REASON_USER_REQUEST).build()
            }
            val book = p.detail.summary
            if (artBook != book.id) {
                artBook = book.id
                val path = book.coverPath
                val cached = path?.let { artCache.get(it) }
                art = cached
                if (cached == null && path != null) {
                    val targetBookId = book.id
                    artExecutor.execute {
                        val bytes = boundedArtwork(path) ?: return@execute
                        artCache.put(path, bytes)
                        mainHandler.post {
                            if (artBook == targetBookId) {
                                art = bytes
                                invalidateState()
                            }
                        }
                    }
                }
            }
            val chapter = p.sectionTitle
            val meta = MediaMetadata.Builder()
                .setTitle(p.line ?: book.title)
                .setArtist(listOfNotNull(book.title, chapter).joinToString(" · "))
                .setAlbumTitle(book.title)
                .apply { art?.let { setArtworkData(it, MediaMetadata.PICTURE_TYPE_FRONT_COVER) } }
                .build()
            val item = MediaItemData.Builder(book.id).setMediaItem(MediaItem.Builder().setMediaId(book.id).build()).setMediaMetadata(meta).build()
            return builder
                .setPlaylist(listOf(item))
                .setCurrentMediaItemIndex(0)
                .setPlaybackState(if (p.state == Player.State.Loading) STATE_BUFFERING else STATE_READY)
                .setPlayWhenReady(p.state == Player.State.Playing || p.state == Player.State.Loading, PLAY_WHEN_READY_CHANGE_REASON_USER_REQUEST)
                .build()
        }

        override fun handleSetPlayWhenReady(playWhenReady: Boolean): ListenableFuture<*> {
            // Any key while the timer fades out: 10 minutes more instead.
            current?.let {
                if (it.fading) it.extendSleep()
                else it.handleControl(if (playWhenReady) uniffi.yuyue_core.StepControlInput.PLAY else uniffi.yuyue_core.StepControlInput.PAUSE)
            }
            return Futures.immediateVoidFuture()
        }

        override fun handleSeek(mediaItemIndex: Int, positionMs: Long, seekCommand: Int): ListenableFuture<*> {
            if (current?.fading == true) { current?.extendSleep(); return Futures.immediateVoidFuture() }
            when (seekCommand) {
                COMMAND_SEEK_TO_NEXT, COMMAND_SEEK_TO_NEXT_MEDIA_ITEM ->
                    current?.handleControl(uniffi.yuyue_core.StepControlInput.MEDIA_NEXT)
                COMMAND_SEEK_TO_PREVIOUS, COMMAND_SEEK_TO_PREVIOUS_MEDIA_ITEM ->
                    current?.handleControl(uniffi.yuyue_core.StepControlInput.MEDIA_PREVIOUS)
            }
            return Futures.immediateVoidFuture()
        }

        override fun handleSetMediaItems(mediaItems: MutableList<MediaItem>, startIndex: Int, startPositionMs: Long): ListenableFuture<*> {
            mediaItems.getOrNull(maxOf(0, startIndex))?.mediaId?.takeIf { it != CarListening.ROOT }?.let(CarListening::play)
            return Futures.immediateVoidFuture()
        }

        override fun handlePrepare(): ListenableFuture<*> = Futures.immediateVoidFuture()

        override fun handleStop(): ListenableFuture<*> {
            current?.stop()
            return Futures.immediateVoidFuture()
        }

        /** Keeps notification artwork under Binder limits so high-res EPUB covers cannot throw TransactionTooLargeException. */
        private fun boundedArtwork(path: String): ByteArray? = runCatching {
            val f = File(path)
            if (!f.isFile) return@runCatching null
            if (f.length() in 1..256_000L) return@runCatching f.readBytes()
            val opts = android.graphics.BitmapFactory.Options().apply { inJustDecodeBounds = true }
            android.graphics.BitmapFactory.decodeFile(path, opts)
            var sample = 1
            while (maxOf(opts.outWidth, opts.outHeight) / sample > 512) sample *= 2
            val bitmap = android.graphics.BitmapFactory.decodeFile(
                path,
                android.graphics.BitmapFactory.Options().apply { inSampleSize = sample },
            ) ?: return@runCatching null
            try {
                java.io.ByteArrayOutputStream().also {
                    bitmap.compress(android.graphics.Bitmap.CompressFormat.JPEG, 82, it)
                }.toByteArray().takeIf { it.isNotEmpty() }
            } finally {
                bitmap.recycle()
            }
        }.getOrNull()
    }
}

/** Keeps the voice going with the screen off and puts it in the notification; in a car, lists
 *  the books being read (Android Auto). */
@UnstableApi
class PlaybackService : MediaLibraryService() {
    private var session: MediaLibrarySession? = null
    private lateinit var playbackWakeLock: PowerManager.WakeLock
    private val playbackListener = object : Media3Player.Listener {
        override fun onEvents(player: Media3Player, events: Media3Player.Events) {
            if (player === session?.player) updatePlaybackWakeLock(player)
        }
    }

    override fun onCreate() {
        super.onCreate()
        val power = getSystemService(POWER_SERVICE) as PowerManager
        playbackWakeLock = power.newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "$packageName:Playback")
        val open = PendingIntent.getActivity(this, 0, Intent(this, AppActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP), PendingIntent.FLAG_IMMUTABLE)
        session = MediaLibrarySession.Builder(this, Session.sessionPlayer, Library()).setSessionActivity(open).build().also {
            // Started by the player, not by a controller: the notification needs the session added.
            addSession(it)
        }
        Session.sessionPlayer.addListener(playbackListener)
        updatePlaybackWakeLock(Session.sessionPlayer)
        Session.onPlayerChanged = {
            session?.let {
                val player = Session.sessionPlayer
                if (it.player !== player) {
                    it.player.removeListener(playbackListener)
                    it.player = player
                    player.addListener(playbackListener)
                    updatePlaybackWakeLock(player)
                }
            }
        }
        Session.onStopService = { stopSelf() }
        Session.isServiceRunning = true
    }

    private fun updatePlaybackWakeLock(player: Media3Player) {
        // Keep the CPU awake through buffering and synthesis without keeping the screen on.
        val playing = player.playWhenReady &&
            (player.playbackState == Media3Player.STATE_READY || player.playbackState == Media3Player.STATE_BUFFERING) &&
            player.playbackSuppressionReason == Media3Player.PLAYBACK_SUPPRESSION_REASON_NONE
        if (playing && !playbackWakeLock.isHeld) playbackWakeLock.acquire()
        if (!playing && playbackWakeLock.isHeld) playbackWakeLock.release()
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        val result = super.onStartCommand(intent, flags, startId)
        if (intent?.action == null && !Session.hasOwner) {
            stopSelf(startId)
        }
        return result
    }

    override fun onGetSession(controllerInfo: MediaSession.ControllerInfo): MediaLibrarySession? = session

    /** The car's list: one folder of books. */
    private class Library : MediaLibrarySession.Callback {
        override fun onGetLibraryRoot(session: MediaLibrarySession, browser: MediaSession.ControllerInfo, params: LibraryParams?): ListenableFuture<LibraryResult<MediaItem>> =
            Futures.immediateFuture(LibraryResult.ofItem(CarListening.root(), params))

        override fun onGetChildren(
            session: MediaLibrarySession, browser: MediaSession.ControllerInfo, parentId: String, page: Int, pageSize: Int, params: LibraryParams?,
        ): ListenableFuture<LibraryResult<ImmutableList<MediaItem>>> {
            val items = if (parentId == CarListening.ROOT) CarListening.books().map(CarListening::item) else emptyList()
            return Futures.immediateFuture(LibraryResult.ofItemList(ImmutableList.copyOf(items), params))
        }

        override fun onGetItem(session: MediaLibrarySession, browser: MediaSession.ControllerInfo, mediaId: String): ListenableFuture<LibraryResult<MediaItem>> {
            val book = CarListening.books().firstOrNull { it.id == mediaId } ?: return Futures.immediateFuture(LibraryResult.ofError(SessionError.ERROR_BAD_VALUE))
            return Futures.immediateFuture(LibraryResult.ofItem(CarListening.item(book), null))
        }

        // The ids a car sends back are ours; the session player takes them as they are.
        override fun onAddMediaItems(session: MediaSession, controller: MediaSession.ControllerInfo, mediaItems: MutableList<MediaItem>): ListenableFuture<MutableList<MediaItem>> =
            Futures.immediateFuture(mediaItems)
    }

    override fun onTaskRemoved(rootIntent: Intent?) {
        // Swiped away while paused: nothing left to keep going.
        if (!Session.sessionPlayer.playWhenReady) stopSelf()
    }

    override fun onDestroy() {
        Session.isServiceRunning = false
        Session.onStopService = null
        Session.onPlayerChanged = null
        session?.player?.removeListener(playbackListener)
        if (playbackWakeLock.isHeld) playbackWakeLock.release()
        session?.release()
        session = null
        super.onDestroy()
    }

    companion object {
        /** Starts PlaybackService safely from either foreground or background (API 26+). */
        fun start(context: Context) {
            if (Session.isServiceRunning) return
            val appCtx = context.applicationContext
            val intent = Intent(appCtx, PlaybackService::class.java)
            try {
                appCtx.startService(intent)
            } catch (_: IllegalStateException) {
                runCatching { ContextCompat.startForegroundService(appCtx, intent) }
            } catch (_: Throwable) {
            }
        }
    }
}
