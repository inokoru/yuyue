package app.yuyue.sync

import android.content.Context
import android.net.ConnectivityManager
import android.net.NetworkCapabilities
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import app.yuyue.design.Prefs
import app.yuyue.library.Keys
import app.yuyue.library.Library
import app.yuyue.t
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import org.json.JSONObject
import org.xml.sax.Attributes
import org.xml.sax.helpers.DefaultHandler
import uniffi.yuyue_core.ConflictChoice
import uniffi.yuyue_core.DeviceInfo
import uniffi.yuyue_core.NoteConflict
import uniffi.yuyue_core.OneDriveApiError
import uniffi.yuyue_core.OneDriveErrorKind
import uniffi.yuyue_core.S3Addressing
import uniffi.yuyue_core.S3Config
import uniffi.yuyue_core.SyncPart
import uniffi.yuyue_core.YuyueCore
import uniffi.yuyue_core.s3ResolveEndpoint
import java.io.File
import java.io.IOException
import java.net.ConnectException
import java.net.SocketTimeoutException
import java.net.URI
import java.net.URLDecoder
import java.net.URLEncoder
import java.net.UnknownHostException
import java.util.Locale
import javax.xml.parsers.SAXParserFactory
import kotlin.coroutines.coroutineContext
import okhttp3.Credentials
import okhttp3.MediaType.Companion.toMediaType
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.RequestBody
import okhttp3.RequestBody.Companion.asRequestBody
import okhttp3.RequestBody.Companion.toRequestBody
import okhttp3.Response
import java.util.concurrent.TimeUnit

/**
 * 同步, with no server of ours, as on Apple: every device keeps one file in a folder the user
 * owns (a WebDAV share) holding every change it knows of, and reads the others'. The operation
 * log merges in any order, so nothing here has to be careful about who writes first. The
 * folder's layout is the same as Apple's, so phones, Macs and iPhones meet in the same one.
 */
class Sync(private val context: Context, private val core: YuyueCore, private val library: Library) {
    sealed interface BookDownloadResult {
        data object Downloaded : BookDownloadResult
        data object AlreadyDownloading : BookDownloadResult
        data object NotConfigured : BookDownloadResult
        data object NotFoundOnRemote : BookDownloadResult
        data class Failed(val message: String) : BookDownloadResult
    }

    sealed interface State {
        data object Idle : State
        data object Syncing : State
        data class Failed(val message: String, val needsReauth: Boolean = false) : State
    }

    data class WebDAVAccount(
        val url: String,
        val user: String,
        val password: String,
        val folder: String = "yuyue",
        val trustedCertSha256: String = "",
        val trustedCertHost: String = "",
    ) {
        val pinnedCert: PinnedCert?
            get() = PinnedTls.pinnedCert(trustedCertHost, trustedCertSha256)
    }

    data class S3Account(
        val endpoint: String,
        val bucket: String,
        val accessKeyId: String,
        val secretAccessKey: String,
        val region: String = "",
        val prefix: String = "yuyue",
        val addressing: S3Addressing = S3Addressing.AUTO,
        val userAgent: String = "",
    ) {
        val coreConfig: S3Config
            get() = S3Config(
                endpoint = endpoint,
                bucket = bucket,
                accessKeyId = accessKeyId,
                secretAccessKey = secretAccessKey,
                region = region,
                prefix = prefix,
                addressing = addressing,
                userAgent = userAgent,
            )
    }

    var state by mutableStateOf<State>(State.Idle)
        private set
    var lastSynced by mutableStateOf(Prefs.shared.getLong(LAST, 0L).takeIf { it > 0 })
        private set
    var devices by mutableStateOf<List<DeviceInfo>>(emptyList())
        private set
    /** Thoughts changed on two devices before either heard from the other. */
    var conflicts by mutableStateOf<List<NoteConflict>>(emptyList())
        private set
    /** "webdav", "s3", "drive", "onedrive", or "none". */
    var method by mutableStateOf(Prefs.string(METHOD, "none"))
        private set
    val on get() = method == "webdav" || method == "s3" || method == "drive" || method == "onedrive"
    /** The Google account's address, to show. */
    var driveEmail by mutableStateOf(Prefs.string(DriveAuth.EMAIL).ifEmpty { null })
        private set
    /** The Microsoft account's address, to show. */
    var oneDriveEmail by mutableStateOf(Prefs.string(OneDriveAuth.EMAIL).ifEmpty { null })
        private set
    /** 书文件: each book's own file goes into the folder too. On the phone only over Wi‑Fi unless allowed. */
    var syncsFiles by mutableStateOf(Prefs.bool(FILES, true))
        private set
    /** 允许使用移动网络: when on, book files and podcast clips also auto-sync over cellular/metered networks. */
    var syncsFilesOnCellular by mutableStateOf(Prefs.bool(FILES_CELLULAR, false))
        private set
    /** Book IDs currently being downloaded on demand from the sync folder. */
    var downloadingBooks by mutableStateOf<Set<String>>(emptySet())
        private set
    /** 同步这些: what this device neither sends nor takes. */
    var leftOut by mutableStateOf(Prefs.string(LEFT_OUT).split(',').filter { it.isNotEmpty() }.toSet())
        private set
    private var running: Job? = null
    private val bookDownloadJobs = mutableMapOf<String, Job>()
    private var pendingSync = false
    private var pendingForce = false
    @Volatile private var preparedTargetKey: String? = null
    private val _revision = MutableStateFlow(0L)
    /** Incremented whenever a sync applies remote changes so open readers can react immediately. */
    val revision: StateFlow<Long> = _revision.asStateFlow()

    /** Notifies open readers when external progress sync (e.g. KOSync) updates a book's remote progress. */
    fun notifyExternalProgressChanged() {
        _revision.value += 1
    }

    init {
        loadDevices()
        loadConflicts()
    }

    fun loadDevices() {
        library.scope.launch {
            devices = withContext(Dispatchers.IO) {
                runCatching { core.devices() }.getOrDefault(emptyList())
            }
        }
    }

    fun loadConflicts() {
        library.scope.launch {
            conflicts = withContext(Dispatchers.IO) {
                runCatching { core.noteConflicts() }.getOrDefault(emptyList())
            }
        }
    }

    /** Settles one conflicted thought so every device converges on the user's choice. */
    fun resolveConflict(book: String, mark: String, choice: ConflictChoice): String? =
        try {
            core.resolveNoteConflict(book, mark, choice)
            loadConflicts()
            library.reload()
            now()
            null
        } catch (e: Exception) {
            Library.message(e)
        }

    internal fun bookSummary(id: String) = library.books.firstOrNull { it.id == id }

    val webdav: WebDAVAccount?
        get() {
            val url = Prefs.string(URL_KEY).takeIf { it.isNotEmpty() } ?: return null
            return WebDAVAccount(
                url = url,
                user = Prefs.string(USER),
                password = Keys.read(PASSWORD) ?: "",
                folder = Prefs.string(FOLDER, "yuyue"),
                trustedCertSha256 = Prefs.string(CERT_SHA256),
                trustedCertHost = Prefs.string(CERT_HOST),
            )
        }

    val s3: S3Account?
        get() {
            val endpoint = Prefs.string(S3_ENDPOINT).takeIf { it.isNotEmpty() } ?: return null
            val bucket = Prefs.string(S3_BUCKET).takeIf { it.isNotEmpty() } ?: return null
            return S3Account(
                endpoint = endpoint,
                bucket = bucket,
                accessKeyId = Prefs.string(S3_ACCESS_KEY_ID),
                secretAccessKey = Keys.read(S3_SECRET_ACCESS_KEY) ?: "",
                region = Prefs.string(S3_REGION),
                prefix = Prefs.string(S3_PREFIX, "yuyue"),
                addressing = s3AddressingFromKey(Prefs.string(S3_ADDRESSING, "auto")),
                userAgent = Prefs.string(S3_USER_AGENT),
            )
        }

    fun includes(part: SyncPart) = part.name !in leftOut

    fun include(part: SyncPart, yes: Boolean) {
        leftOut = if (yes) leftOut - part.name else leftOut + part.name
        Prefs.set(LEFT_OUT, leftOut.sorted().joinToString(","))
        now()
    }

    fun syncFiles(yes: Boolean) {
        syncsFiles = yes
        Prefs.set(FILES, yes)
        now()
    }

    fun syncFilesOnCellular(yes: Boolean) {
        syncsFilesOnCellular = yes
        Prefs.set(FILES_CELLULAR, yes)
        if (yes && syncsFiles) now()
    }

    private fun cancelBookDownloads() {
        bookDownloadJobs.values.forEach { it.cancel() }
        bookDownloadJobs.clear()
        downloadingBooks = emptySet()
    }

    private fun normalizeWebDAVAccount(account: WebDAVAccount): WebDAVAccount {
        val normalizedUrl = account.url.trim().trimEnd('/') + "/"
        val hostPort = PinnedTls.canonicalHostPort(normalizedUrl)
        val validPin = account.pinnedCert?.takeIf { pin ->
            normalizedUrl.startsWith("https:", ignoreCase = true) &&
                hostPort != null &&
                pin.hostPort.equals(hostPort, ignoreCase = true)
        }
        return account.copy(
            url = normalizedUrl,
            user = account.user.trim(),
            folder = account.folder.trim('/', ' ', '\t', '\n', '\r'),
            trustedCertSha256 = validPin?.sha256 ?: "",
            trustedCertHost = validPin?.hostPort ?: "",
        )
    }

    /** Checks the account can be reached and listed, then keeps it and syncs. */
    suspend fun connect(account: WebDAVAccount) {
        val normalized = normalizeWebDAVAccount(account)
        val dav = WebDAVFolder(normalized)
        dav.prepare()
        dav.list()
        keep(normalized)
    }

    /** Keeps a WebDAV account that has passed connection checks and syncs with it. */
    suspend fun keep(account: WebDAVAccount) {
        val normalized = normalizeWebDAVAccount(account)
        val previous = webdav
        val targetChanged = method != "webdav" ||
            previous == null ||
            previous.url.trimEnd('/') != normalized.url.trimEnd('/') ||
            previous.user != normalized.user ||
            previous.folder != normalized.folder
        Prefs.set(URL_KEY, normalized.url)
        Prefs.set(USER, normalized.user)
        Prefs.set(FOLDER, normalized.folder)
        Prefs.set(CERT_SHA256, normalized.trustedCertSha256)
        Prefs.set(CERT_HOST, normalized.trustedCertHost)
        Keys.write(PASSWORD, normalized.password)
        withContext(Dispatchers.Main) {
            if (targetChanged) {
                running?.cancel()
                running = null
                cancelBookDownloads()
                pendingSync = false
                pendingForce = false
                resetRemoteCache()
            }
            Prefs.set(METHOD, "webdav")
            method = "webdav"
            startSync(force = true)
        }
    }

    /** Checks the S3 bucket can be listed and written, then keeps it and syncs. */
    suspend fun connectS3(account: S3Account) {
        val resolved = s3ResolveEndpoint(account.coreConfig)
        val normalized = account.copy(
            endpoint = resolved.endpoint,
            bucket = account.bucket.trim(),
            accessKeyId = account.accessKeyId.trim(),
            secretAccessKey = account.secretAccessKey.trim(),
            region = account.region.trim(),
            prefix = resolved.prefix,
            userAgent = account.userAgent.trim(),
        )
        S3Folder(normalized).verifyReadWrite()
        val previous = s3
        val targetChanged = method != "s3" ||
            previous == null ||
            previous.endpoint != normalized.endpoint ||
            previous.bucket != normalized.bucket ||
            previous.prefix != normalized.prefix ||
            previous.region != normalized.region ||
            previous.addressing != normalized.addressing
        Prefs.set(S3_ENDPOINT, normalized.endpoint)
        Prefs.set(S3_BUCKET, normalized.bucket)
        Prefs.set(S3_ACCESS_KEY_ID, normalized.accessKeyId)
        Prefs.set(S3_REGION, normalized.region)
        Prefs.set(S3_PREFIX, normalized.prefix)
        Prefs.set(S3_ADDRESSING, s3AddressingKey(normalized.addressing))
        Prefs.set(S3_USER_AGENT, normalized.userAgent)
        Keys.write(S3_SECRET_ACCESS_KEY, normalized.secretAccessKey)
        withContext(Dispatchers.Main) {
            if (targetChanged) {
                running?.cancel()
                running = null
                cancelBookDownloads()
                pendingSync = false
                pendingForce = false
                resetRemoteCache()
            }
            Prefs.set(METHOD, "s3")
            method = "s3"
            startSync(force = true)
        }
    }

    /** Google Drive, once the phone's account has allowed it: checks it can be listed, then
     *  keeps it and syncs. Reuses the freshly granted [initialToken] directly so multi-account
     *  devices don't immediately re-trigger account resolution. */
    suspend fun connectDrive(initialToken: String? = null) {
        val folder = DriveFolder(context, initialToken = initialToken)
        try {
            folder.prepare()
            folder.list()
        } catch (e: Exception) {
            DriveAuth.clearCachedToken()
            throw e
        }
        val email = folder.email()
        if (!initialToken.isNullOrBlank()) {
            DriveAuth.cacheToken(initialToken, email)
        }
        Prefs.set(DriveAuth.EMAIL, email ?: "")
        withContext(Dispatchers.Main) {
            driveEmail = email
            running?.cancel()
            running = null
            cancelBookDownloads()
            pendingSync = false
            pendingForce = false
            resetRemoteCache()
            Prefs.set(METHOD, "drive")
            method = "drive"
            startSync(force = true)
        }
    }

    /** OneDrive, after OAuth 2.0 PKCE completes: verifies `special/approot`, keeps it, and syncs. */
    suspend fun connectOneDrive() {
        val folder = OneDriveFolder()
        try {
            folder.prepare()
            folder.list()
        } catch (e: Exception) {
            OneDriveAuth.clearCredentials()
            throw e
        }
        val email = folder.email()
        Prefs.set(OneDriveAuth.EMAIL, email ?: "")
        withContext(Dispatchers.Main) {
            oneDriveEmail = email
            running?.cancel()
            running = null
            cancelBookDownloads()
            pendingSync = false
            pendingForce = false
            resetRemoteCache()
            Prefs.set(METHOD, "onedrive")
            method = "onedrive"
            startSync(force = true)
        }
    }

    private fun resetRemoteCache() {
        preparedTargetKey = null
        Prefs.set(SEEN, "{}")
        Prefs.set(WRITTEN, "")
        Prefs.set(LEFT_OUT_DONE, "\u0000")
        Prefs.set("sync.companion.seen", "{}")
        Prefs.set("sync.companion.sent", "{}")
    }

    private fun targetKey(): String = when (method) {
        "webdav" -> webdav?.let { "webdav|${it.url}|${it.user}|${it.folder}" } ?: ""
        "s3" -> s3?.let { "s3|${it.endpoint}|${it.bucket}|${it.prefix}|${it.region}|${it.addressing}" } ?: ""
        "drive" -> "drive|${driveEmail.orEmpty()}"
        "onedrive" -> "onedrive|${oneDriveEmail.orEmpty()}"
        else -> ""
    }

    private fun folder(): SyncFolder? = when (method) {
        "webdav" -> webdav?.let(::WebDAVFolder)
        "s3" -> s3?.let(::S3Folder)
        "drive" -> DriveFolder(context, accountEmail = driveEmail)
        "onedrive" -> if (OneDriveAuth.clientId != null && !Keys.read(OneDriveAuth.REFRESH_TOKEN).isNullOrBlank()) OneDriveFolder() else null
        else -> null
    }

    fun stop() {
        running?.cancel()
        running = null
        cancelBookDownloads()
        pendingSync = false
        pendingForce = false
        preparedTargetKey = null
        if (method == "drive") {
            DriveAuth.clearCachedToken()
            DriveAuth.clearBrowserOAuth()
            Prefs.set(DriveAuth.EMAIL, "")
            driveEmail = null
        } else if (method == "onedrive") {
            OneDriveAuth.clearCredentials()
            Prefs.set(OneDriveAuth.EMAIL, "")
            oneDriveEmail = null
        }
        Prefs.set(METHOD, "none")
        method = "none"
        state = State.Idle
    }

    /** Exchanges changes now, queueing one follow-up round if an exchange is already under way.
     *  When [force] is true (e.g. user tapped 立即同步), peer sync logs are re-read regardless of
     *  cached remote ETag/modified tags. */
    fun now(force: Boolean = false) {
        library.scope.launch {
            startSync(force)
        }
    }

    /** Pulls peer changes when returning to the app; throttled unless local changes are waiting. */
    fun onForeground() {
        if (!on) return
        library.scope.launch {
            if (running != null) return@launch
            val nowMs = System.currentTimeMillis()
            if (shouldRunForegroundSync(nowMs, lastSynced, dirty = false)) {
                startSync(force = false)
            } else {
                val dirty = withContext(Dispatchers.IO) { hasPendingLocalChanges() }
                if (dirty) startSync(force = false)
            }
        }
    }

    /** Uploads local changes immediately when leaving a book or backgrounding the app. */
    fun pushIfDirty() {
        if (!on) return
        library.scope.launch {
            val dirty = withContext(Dispatchers.IO) { hasPendingLocalChanges() }
            if (dirty) startSync(force = false)
        }
    }

    private fun startSync(force: Boolean) {
        if (running != null) {
            pendingSync = true
            if (force) pendingForce = true
            return
        }
        running = library.scope.launch {
            val (folder, key) = withContext(Dispatchers.IO) { folder() to targetKey() }
            if (folder == null) {
                running = null
                return@launch
            }
            state = State.Syncing
            try {
                val canSyncFiles = shouldSyncBookFiles(syncsFiles, syncsFilesOnCellular, onWifi())
                val needsPrepare = force || preparedTargetKey != key
                val (exchangeApplied, remoteFiles) = withContext(Dispatchers.IO) {
                    val (n, files) = exchange(folder, force = force, prepare = needsPrepare)
                    if (key.isNotEmpty()) preparedTargetKey = key
                    var total = n
                    total += exchangePodcastFiles(folder, files, includeClips = canSyncFiles)
                    total += exchangeCompanionCaches(folder, files)
                    total to files
                }
                var applied = exchangeApplied
                var missed = 0
                if (canSyncFiles) {
                    withContext(Dispatchers.IO) { exchangeFiles(folder, remoteFiles) }.let { (took, notGot) ->
                        applied += took
                        missed = notGot
                    }
                }
                lastSynced = System.currentTimeMillis()
                Prefs.set(LAST, lastSynced!!)
                // Notes and progress went across; a book file that didn't come down isn't 已同步.
                state = if (missed > 0) State.Failed(t("有 %lld 本书的文件未下载完成，将在下次同步时重试", missed)) else State.Idle
                if (applied > 0) {
                    library.reload()
                    library.recordings.adopt()
                    app.yuyue.caption.CaptionManager.reloadSettings()
                    _revision.value += 1
                }
            } catch (e: CancellationException) {
                state = State.Idle
            } catch (e: Exception) {
                preparedTargetKey = null
                state = State.Failed(message(e), needsReauth = isReauthError(e))
            }
            loadDevices()
            loadConflicts()
            running = null
            if (pendingSync && on) {
                val nextForce = pendingForce
                pendingSync = false
                pendingForce = false
                startSync(nextForce)
            } else {
                pendingSync = false
                pendingForce = false
            }
        }
    }

    private fun currentVersionKey(): String =
        core.syncVersion() + "|" + leftOut.sorted().joinToString(",")

    private fun hasPendingLocalChanges(): Boolean =
        runCatching { Prefs.string(WRITTEN) != currentVersionKey() }.getOrDefault(false)

    /** Low-frequency foreground safety-net sync (caller cancels this coroutine when backgrounded). */
    suspend fun keepUp() {
        while (true) {
            delay(KEEP_UP_INTERVAL_MS)
            onForeground()
        }
    }

    private fun onWifi(): Boolean {
        val cm = context.getSystemService(Context.CONNECTIVITY_SERVICE) as ConnectivityManager
        val caps = cm.getNetworkCapabilities(cm.activeNetwork) ?: return false
        return caps.hasCapability(NetworkCapabilities.NET_CAPABILITY_NOT_METERED)
    }

    fun isOnCellular(): Boolean {
        val cm = context.getSystemService(Context.CONNECTIVITY_SERVICE) as ConnectivityManager
        val caps = cm.getNetworkCapabilities(cm.activeNetwork) ?: return false
        return !caps.hasCapability(NetworkCapabilities.NET_CAPABILITY_NOT_METERED)
    }

    fun needsCellularConfirm(): Boolean = shouldConfirmCellularDownload(syncsFilesOnCellular, isOnCellular())

    /** Downloads one unavailable synced book on demand over the active network (Wi‑Fi or cellular). */
    fun downloadBook(book: uniffi.yuyue_core.BookSummary, onComplete: (BookDownloadResult) -> Unit) {
        val folder = folder()
        if (folder == null) {
            onComplete(BookDownloadResult.NotConfigured)
            return
        }
        if (book.id in downloadingBooks) {
            onComplete(BookDownloadResult.AlreadyDownloading)
            return
        }
        downloadingBooks = downloadingBooks + book.id
        val job = library.scope.launch {
            val result = try {
                withContext(Dispatchers.IO) {
                    downloadBookFromFolder(book, folder, context.cacheDir) { path ->
                        library.importPath(path)
                    }
                }
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                BookDownloadResult.Failed(message(e))
            } finally {
                downloadingBooks = downloadingBooks - book.id
                bookDownloadJobs.remove(book.id)
            }
            if (result == BookDownloadResult.Downloaded) {
                library.reload()
                _revision.value += 1
            }
            onComplete(result)
        }
        bookDownloadJobs[book.id] = job
    }

    /** Reads every other device's file that changed since last time, then writes this device's
     *  own when it knows something new. Returns applied count and the single remote listing snapshot
     *  reused by book/podcast/companion exchanges in the same sync round. */
    private suspend fun exchange(folder: SyncFolder, force: Boolean = false, prepare: Boolean = true): Pair<Int, Map<String, String>> {
        if (prepare) folder.prepare()
        val mine = core.deviceId() + SUFFIX
        val files = folder.list()
        val parts = SyncPart.entries.filter { it.name in leftOut }
        val before = Prefs.string(LEFT_OUT_DONE, "\u0000").takeIf { it != "\u0000" }?.split(',')?.filter { it.isNotEmpty() }?.toSet()
        // A part on again: what was passed over in files already read is only in them, so read them all.
        val reread = before != null && !leftOut.containsAll(before)
        val seen = if (reread) {
            mutableMapOf()
        } else {
            runCatching {
                JSONObject(Prefs.string(SEEN, "{}")).let { j ->
                    j.keys().asSequence().associateWith { j.getString(it) }.toMutableMap()
                }
            }.getOrDefault(mutableMapOf())
        }
        var applied = 0
        for ((name, tag) in files) {
            if (!name.endsWith(SUFFIX) || name == mine) continue
            if (!force && isReliableTag(tag) && seen[name] == tag) continue
            coroutineContext.ensureActive()
            applied += core.importChangesExcept(String(folder.read(name), Charsets.UTF_8), parts).toInt()
            if (isReliableTag(tag)) seen[name] = tag else seen.remove(name)
        }
        Prefs.set(SEEN, JSONObject(seen as Map<*, *>).toString())
        val version = currentVersionKey()
        if (files[mine] == null || Prefs.string(WRITTEN) != version) {
            folder.write(mine, core.exportChangesExcept("{}", parts).toByteArray(Charsets.UTF_8))
            Prefs.set(WRITTEN, version)
        }
        Prefs.set(LEFT_OUT_DONE, leftOut.sorted().joinToString(","))
        return applied to files
    }

    /** 书文件: a book's file is `<id>.book.<ext>`; ids are the file's hash, so the same file
     *  imported anywhere is the same book. One failing doesn't stop the rest. */
    private suspend fun exchangeFiles(folder: SyncFolder, files: Map<String, String>): Pair<Int, Int> {
        val books = runCatching { core.books() }.getOrDefault(emptyList())
        var took = 0
        var missed = 0
        for (b in books.filter { it.available }) {
            val isMd = b.format == uniffi.yuyue_core.BookFormat.MARKDOWN
            val prefix = if (isMd) b.id + ".mdbook." else b.id + ".book."
            if (files.keys.any { it.startsWith(prefix) }) continue
            coroutineContext.ensureActive()
            if (runCatching { core.externalSource(b.id) }.getOrNull() != null) {
                library.prepareExternalBook(b.id)
            }
            val path = runCatching { core.originalFile(b.id) }.getOrNull() ?: continue
            val ext = if (isMd) "md" else File(path).extension
            runCatching { folder.upload("$prefix$ext", File(path)) }
        }
        val temp = File(context.cacheDir, "sync-${System.nanoTime()}").apply { mkdirs() }
        try {
            for (b in books.filter { !it.available }) {
                val isMd = b.format == uniffi.yuyue_core.BookFormat.MARKDOWN
                val name = remoteBookFileName(b.id, isMd, files.keys) ?: continue
                coroutineContext.ensureActive()
                // Named as the book is, so a TXT/Markdown title (taken from its file name) comes out the same.
                val file = File(temp, localBookFileName(b.title, name, isMd))
                runCatching {
                    folder.download(name, file)
                    library.importPath(file.path)
                    took++
                }.onFailure { if (it is CancellationException) throw it; missed++ }
                file.delete()
            }
        } finally {
            temp.deleteRecursively()
        }
        return took to missed
    }

    /** 播客逐字稿 / 书房电台剧本 (`*.pod-issue.json`) 与原声书摘切片 (`*.pod-clip`)，与 Apple 端目录协议一致. */
    private suspend fun exchangePodcastFiles(folder: SyncFolder, files: Map<String, String>, includeClips: Boolean): Int {
        val clipsPath = runCatching { core.podcastClipsDir() }.getOrNull() ?: return 0
        val hubDir = File(clipsPath).parentFile ?: return 0
        var took = 0

        if (SyncPart.READING.name !in leftOut) {
            val issuesDir = File(hubDir, "issues").apply { mkdirs() }
            val localIssues = issuesDir.listFiles()?.filter { it.isFile && it.name.endsWith(".json") && !it.name.startsWith(".") }.orEmpty()
            for (f in localIssues) {
                coroutineContext.ensureActive()
                val id = f.name.removeSuffix(".json")
                val remote = "$id.pod-issue.json"
                if (remote in files) continue
                runCatching { folder.write(remote, f.readBytes()) }
            }
            for (name in files.keys) {
                if (!name.endsWith(".pod-issue.json")) continue
                coroutineContext.ensureActive()
                val id = name.removeSuffix(".pod-issue.json")
                if (id.isEmpty() || "/" in id || ".." in id) continue
                val dest = File(issuesDir, "$id.json")
                if (dest.isFile) continue
                runCatching {
                    val data = folder.read(name)
                    dest.writeBytes(data)
                    took++
                }
            }
        }

        if (includeClips && SyncPart.NOTES.name !in leftOut) {
            val clipsDir = File(hubDir, "clips").apply { mkdirs() }
            val localClips = clipsDir.listFiles()?.filter { it.isFile && !it.name.startsWith(".") }.orEmpty()
            for (f in localClips) {
                coroutineContext.ensureActive()
                val remote = "${f.name}.pod-clip"
                if (remote in files) continue
                runCatching { folder.upload(remote, f) }
            }
            for (name in files.keys) {
                if (!name.endsWith(".pod-clip")) continue
                coroutineContext.ensureActive()
                val file = name.removeSuffix(".pod-clip")
                if (file.isEmpty() || file.startsWith(".") || "/" in file || ".." in file) continue
                val dest = File(clipsDir, file)
                if (dest.isFile) continue
                val partial = File(clipsDir, ".$file.download")
                runCatching {
                    folder.download(name, partial)
                    if (partial.renameTo(dest)) took++ else partial.delete()
                }.onFailure { partial.delete() }
            }
        }
        return took
    }

    /** 书伴问答与前情提要纯文本缓存 (`companion/<id>.json` / `<id>.recap.json`)，与 Apple 端协议一致，一处付费多端复用. */
    private suspend fun exchangeCompanionCaches(folder: SyncFolder, files: Map<String, String>): Int {
        if (SyncPart.READING.name in leftOut) return 0
        val compDir = File(library.dataDir, "companion").apply { mkdirs() }
        val seen = runCatching { org.json.JSONObject(Prefs.string("sync.companion.seen", "{}")) }.getOrDefault(org.json.JSONObject())
        val sent = runCatching { org.json.JSONObject(Prefs.string("sync.companion.sent", "{}")) }.getOrDefault(org.json.JSONObject())

        fun stamp(f: File) = "${f.lastModified()}-${f.length()}"
        fun remoteName(localFile: String): String? = when {
            localFile.endsWith(".recap.json") -> localFile.removeSuffix(".recap.json").takeIf { it.isNotEmpty() }?.let { "$it.recap.json" }
            localFile.endsWith(".json") -> localFile.removeSuffix(".json").takeIf { it.isNotEmpty() }?.let { "$it.companion.json" }
            else -> null
        }
        fun localName(remote: String): String? = when {
            remote.endsWith(".recap.json") -> remote.removeSuffix(".recap.json")
                .takeIf { it.isNotEmpty() && "/" !in it && ".." !in it }?.let { "$it.recap.json" }
            remote.endsWith(".companion.json") -> remote.removeSuffix(".companion.json")
                .takeIf { it.isNotEmpty() && "/" !in it && ".." !in it }?.let { "$it.json" }
            else -> null
        }

        var took = 0
        for ((remote, tag) in files) {
            if (seen.optString(remote) == tag) continue
            val local = localName(remote) ?: continue
            coroutineContext.ensureActive()
            runCatching {
                val data = folder.read(remote)
                val remoteObj = org.json.JSONObject(String(data, Charsets.UTF_8))
                val dest = File(compDir, local)
                val merged = if (dest.isFile) runCatching { org.json.JSONObject(dest.readText()) }.getOrDefault(org.json.JSONObject()) else org.json.JSONObject()
                var added = false
                val keys = remoteObj.keys()
                while (keys.hasNext()) {
                    val k = keys.next()
                    if (!merged.has(k)) {
                        merged.put(k, remoteObj.get(k))
                        added = true
                    }
                }
                if (added || !dest.isFile) {
                    dest.writeText(merged.toString())
                    took++
                }
                seen.put(remote, tag)
            }
        }

        val locals = compDir.listFiles()?.filter { it.isFile && it.name.endsWith(".json") && !it.name.startsWith(".") }.orEmpty()
        for (f in locals) {
            val remote = remoteName(f.name) ?: continue
            coroutineContext.ensureActive()
            val s = stamp(f)
            if (sent.optString(remote) == s && remote in files) continue
            val bytes = runCatching { f.readBytes() }.getOrNull() ?: continue
            if (bytes.isEmpty()) continue
            runCatching {
                folder.write(remote, bytes)
                sent.put(remote, s)
            }
        }

        Prefs.set("sync.companion.seen", seen.toString())
        Prefs.set("sync.companion.sent", sent.toString())
        return took
    }

    class Status(
        val code: Int,
        val method: WebDAVMethod? = null,
        val detail: String? = null,
    ) : IOException(
        buildString {
            if (method != null) append("${method.name} ")
            append("HTTP $code")
            if (!detail.isNullOrBlank()) append(": $detail")
        },
    )

    class S3Error(val status: Int, val code: String?, val detail: String?) : IOException(code ?: "HTTP $status")

    class DriveError(val status: Int, val reason: String?, val serverMessage: String?) : IOException(reason ?: "HTTP $status")

    class OneDriveError(val apiError: OneDriveApiError) : IOException(apiError.code.ifEmpty { "HTTP ${apiError.status}" })

    /** The Google account has to allow 语阅 again. */
    class SignedOut : IOException("signed out")

    /** The Microsoft OneDrive account has to allow 语阅 again. */
    class OneDriveSignedOut : IOException("onedrive signed out")

    /** No OneDrive Entra ID client id baked into this build. */
    class OneDriveNotRegistered : IOException("onedrive not registered")

    companion object {
        private const val SUFFIX = ".yuyue-sync.json"
        internal const val FOREGROUND_MIN_INTERVAL_MS = 2 * 60 * 1000L
        internal const val KEEP_UP_INTERVAL_MS = 30 * 60 * 1000L
        private const val METHOD = "sync.method"
        private const val LAST = "sync.last.ms"
        private const val URL_KEY = "sync.webdav.url"
        private const val USER = "sync.webdav.user"
        private const val PASSWORD = "sync.webdav.password"
        private const val FOLDER = "sync.webdav.folder"
        private const val CERT_SHA256 = "sync.webdav.certSha256"
        private const val CERT_HOST = "sync.webdav.certHost"
        private const val S3_ENDPOINT = "sync.s3.endpoint"
        private const val S3_BUCKET = "sync.s3.bucket"
        private const val S3_ACCESS_KEY_ID = "sync.s3.accessKeyId"
        private const val S3_SECRET_ACCESS_KEY = "sync.s3.secretAccessKey"
        private const val S3_REGION = "sync.s3.region"
        private const val S3_PREFIX = "sync.s3.prefix"
        private const val S3_ADDRESSING = "sync.s3.addressing"
        private const val S3_USER_AGENT = "sync.s3.userAgent"
        private const val FILES = "sync.files"
        private const val FILES_CELLULAR = "sync.files.cellular"
        private const val LEFT_OUT = "sync.leftOut"
        private const val LEFT_OUT_DONE = "sync.leftOut.done"
        private const val SEEN = "sync.seen"
        private const val WRITTEN = "sync.written"

        internal fun shouldRunForegroundSync(nowMs: Long, lastSyncedMs: Long?, dirty: Boolean): Boolean {
            if (dirty) return true
            val last = lastSyncedMs ?: return true
            return nowMs - last >= FOREGROUND_MIN_INTERVAL_MS
        }

        internal fun shouldSyncBookFiles(syncsFiles: Boolean, allowCellular: Boolean, onWifi: Boolean): Boolean =
            syncsFiles && (onWifi || allowCellular)

        internal fun shouldConfirmCellularDownload(allowCellular: Boolean, onCellular: Boolean): Boolean =
            !allowCellular && onCellular

        internal fun remoteBookFileName(bookId: String, isMarkdown: Boolean, remoteNames: Set<String>): String? =
            if (isMarkdown) {
                remoteNames.firstOrNull { it.startsWith("$bookId.mdbook.") }
                    ?: remoteNames.firstOrNull { it.startsWith("$bookId.book.") }
            } else {
                remoteNames.firstOrNull { it.startsWith("$bookId.book.") }
            }

        internal fun localBookFileName(title: String, remoteName: String, isMarkdown: Boolean): String {
            val rawExt = remoteName.substringAfterLast('.', "")
            val ext = if (isMarkdown && !rawExt.equals("md", ignoreCase = true) && !rawExt.equals("markdown", ignoreCase = true)) "md" else rawExt
            val base = title
                .replace(Regex("""[/\\:?*"<>|\u0000-\u001F]"""), "-")
                .trim()
                .take(80)
                .trim('.', ' ')
                .ifEmpty { "book" }
            return if (ext.isEmpty()) base else "$base.$ext"
        }

        internal suspend fun downloadBookFromFolder(
            book: uniffi.yuyue_core.BookSummary,
            folder: SyncFolder,
            tempRoot: File,
            importPath: (String) -> Unit,
        ): BookDownloadResult {
            val files = folder.list()
            val isMd = book.format == uniffi.yuyue_core.BookFormat.MARKDOWN
            val remoteName = remoteBookFileName(book.id, isMd, files.keys)
                ?: return BookDownloadResult.NotFoundOnRemote
            coroutineContext.ensureActive()
            val temp = File(tempRoot, "sync-book-${System.nanoTime()}").apply { mkdirs() }
            try {
                val file = File(temp, localBookFileName(book.title, remoteName, isMd))
                folder.download(remoteName, file)
                coroutineContext.ensureActive()
                importPath(file.path)
                return BookDownloadResult.Downloaded
            } finally {
                temp.deleteRecursively()
            }
        }

        /** Whether a remote listing tag carries enough change-detection metadata to cache-skip
         *  peer sync logs. For `etag|modified|length` tags (WebDAV / S3), content length alone can
         *  stay identical across fixed-width progress updates, so at least etag or modified time
         *  must be present. */
        internal fun isReliableTag(tag: String): Boolean {
            if (tag.isBlank()) return false
            if ('|' !in tag) return true
            val parts = tag.split('|')
            return parts.getOrNull(0)?.isNotBlank() == true || parts.getOrNull(1)?.isNotBlank() == true
        }

        fun s3AddressingKey(addressing: S3Addressing): String = when (addressing) {
            S3Addressing.AUTO -> "auto"
            S3Addressing.PATH -> "path"
            S3Addressing.VIRTUAL_HOSTED -> "virtual"
        }

        fun s3AddressingFromKey(raw: String?): S3Addressing = when (raw) {
            "path" -> S3Addressing.PATH
            "virtual" -> S3Addressing.VIRTUAL_HOSTED
            else -> S3Addressing.AUTO
        }

        internal fun isReauthError(e: Throwable): Boolean =
            e is SignedOut
                || e is OneDriveSignedOut
                || (e is OneDriveError && e.apiError.kind == OneDriveErrorKind.SIGNED_OUT)
                || (e is DriveAuth.AuthError && e.kind == DriveAuth.ErrorKind.SIGN_IN_REQUIRED)

        fun message(e: Throwable): String = when {
            e is SignedOut -> t("Google 账号授权已失效，请重新登录")
            e is OneDriveSignedOut -> t("OneDrive 账号授权已失效，请重新登录")
            e is OneDriveNotRegistered -> t("当前版本暂未支持 OneDrive 同步")
            e is OneDriveError -> when (e.apiError.kind) {
                OneDriveErrorKind.SIGNED_OUT -> t("OneDrive 账号授权已失效，请重新登录")
                OneDriveErrorKind.QUOTA_EXCEEDED -> t("OneDrive 云端空间不足")
                OneDriveErrorKind.RATE_LIMITED -> t("OneDrive 请求过于频繁，请稍后重试")
                OneDriveErrorKind.ACCESS_DENIED -> t("没有 OneDrive 应用目录的访问权限，请重新登录")
                OneDriveErrorKind.NOT_FOUND -> t("OneDrive 中找不到该同步文件")
                OneDriveErrorKind.CONFLICT -> t("OneDrive 文件冲突，将在下次同步时重试")
                OneDriveErrorKind.OTHER -> if (e.apiError.message.isNotBlank()) {
                    t("OneDrive 返回错误（%lld）：%@", e.apiError.status.toInt(), e.apiError.message.take(140))
                } else {
                    t("OneDrive 返回错误（%lld）", e.apiError.status.toInt())
                }
            }
            e is DriveAuth.AuthError -> when (e.kind) {
                DriveAuth.ErrorKind.NOT_REGISTERED -> t("此安装包的 Google Drive 授权尚未配置（状态码 %lld），请改用 WebDAV 或 S3 同步", e.statusCode)
                DriveAuth.ErrorKind.PLAY_SERVICES_UNAVAILABLE -> t("本机未安装或未启用 Google Play 服务（状态码 %lld），请改用 WebDAV 或 S3 同步", e.statusCode)
                DriveAuth.ErrorKind.NETWORK -> t("无法连接 Google 服务器；若正在使用 VPN 或代理，请将「Google Play 服务」加入代理后重试")
                DriveAuth.ErrorKind.SIGN_IN_REQUIRED -> t("请先在本机登录 Google 账号后重试")
                DriveAuth.ErrorKind.OTHER -> t("Google 账号授权失败（状态码 %lld），请稍后重试", e.statusCode)
            }
            e is DriveError -> when (e.reason) {
                "storageQuotaExceeded" -> t("Google Drive 云端空间不足")
                "rateLimitExceeded", "userRateLimitExceeded" -> t("Google Drive 请求过于频繁，请稍后重试")
                "accessNotConfigured" -> t("Google Drive 服务尚未启用，请稍后重试或改用 WebDAV / S3")
                else -> if (!e.serverMessage.isNullOrBlank()) {
                    t("Google Drive 返回错误（%lld）：%@", e.status, e.serverMessage.take(140))
                } else {
                    t("Google Drive 返回错误（%lld）", e.status)
                }
            }
            e is S3Error -> when (e.code) {
                "InvalidAccessKeyId", "SignatureDoesNotMatch" -> t("访问密钥无效或签名不匹配")
                "NoSuchBucket" -> t("找不到这个存储桶")
                "AccessDenied" -> t("没有这个存储桶的访问权限")
                "RequestTimeTooSkewed" -> t("设备时间偏差过大，请校准系统时间")
                "PermanentRedirect", "AuthorizationHeaderMalformed" -> t("区域或寻址方式不匹配")
                else -> when (e.status) {
                    401 -> t("访问密钥或权限无效（若服务端校验客户端标识，请填写 User-Agent）")
                    403 -> t("访问密钥或权限无效")
                    else -> t("服务器返回错误（%lld）", e.status)
                }
            }
            e is Status && (e.code == 401 || e.code == 403) -> t("账号或密码有误")
            e is Status && e.code == 404 -> t("服务器上不存在该路径")
            e is Status && e.code == 405 -> when (e.method) {
                WebDAVMethod.PROPFIND -> t("此地址不是有效的 WebDAV 入口（HTTP 405），请检查路径末尾如 /dav/")
                WebDAVMethod.MKCOL, WebDAVMethod.PUT -> t("服务器拒绝写入（HTTP 405），请检查目录路径与 WebDAV 写入权限")
                else -> t("服务器拒绝此操作（HTTP 405），请检查 WebDAV 路径与权限")
            }
            e is Status && e.code == 507 -> t("网盘空间不足（HTTP 507）")
            e is Status -> if (!e.detail.isNullOrBlank()) t("服务器返回错误（%lld）：%@", e.code, e.detail) else t("服务器返回错误（%lld）", e.code)
            PinnedTls.classifySslFailure(e) != null -> when (PinnedTls.classifySslFailure(e)) {
                CertFailureKind.EXPIRED -> t("服务器证书已过期，请点击「立即检查」查看证书")
                CertFailureKind.NOT_YET_VALID -> t("服务器证书尚未生效，请点击「立即检查」查看证书")
                CertFailureKind.HOSTNAME_MISMATCH -> t("服务器证书域名不匹配，请点击「立即检查」核对证书指纹")
                else -> t("服务器证书不受信任，请点击「立即检查」核对证书指纹")
            }
            e is UnknownHostException || e is ConnectException -> t("无法连接服务器")
            e is SocketTimeoutException -> t("连接超时")
            else -> Library.message(e)
        }
    }
}

/** A folder on a WebDAV share: file name → a tag that changes when the file does. */
class WebDAVFolder(private val account: Sync.WebDAVAccount) : SyncFolder {
    private val client: OkHttpClient = PinnedTls.clientFor(http, account.url, account.pinnedCert)
    private val slowClient: OkHttpClient = PinnedTls.clientFor(slow, account.url, account.pinnedCert)

    private val baseUrl: String
        get() = account.url.trim().trimEnd('/')

    private val segments: List<String>
        get() = account.folder.split('/').filter { it.isNotEmpty() }

    private val dir: String
        get() {
            val path = segments.joinToString("/") { enc(it) }
            return if (path.isEmpty()) "$baseUrl/" else "$baseUrl/$path/"
        }

    private fun enc(s: String) = URLEncoder.encode(s, "UTF-8").replace("+", "%20")

    private fun request(url: String, method: WebDAVMethod, body: RequestBody? = null): Request {
        val b = Request.Builder().url(url).method(method.name, body).header("Cache-Control", "no-cache")
        if (account.user.isNotEmpty()) b.header("Authorization", Credentials.basic(account.user, account.password))
        return b.build()
    }

    private fun send(
        r: Request,
        method: WebDAVMethod,
        httpClient: OkHttpClient = client,
        ok: (Int) -> Boolean = { it in 200..299 },
    ): Response {
        val response = httpClient.newCall(r).execute()
        if (!ok(response.code)) {
            val code = response.code
            val detail = PinnedTls.extractServerDetail(
                runCatching { response.body?.string() }.getOrNull(),
                response.header("Content-Type"),
            )
            response.close()
            throw Sync.Status(code, method, detail)
        }
        return response
    }

    override fun prepare() {
        val segs = segments
        if (segs.isEmpty()) return
        var current = baseUrl
        for ((index, seg) in segs.withIndex()) {
            current = "$current/${enc(seg)}"
            val isLast = index == segs.lastIndex
            // 405: collection already exists (or path rejects MKCOL, caught by subsequent PROPFIND/PUT);
            // non-final parent mounts may answer 301/403.
            send(request("$current/", WebDAVMethod.MKCOL), WebDAVMethod.MKCOL) { code ->
                code in 200..299 || code == 405 || (!isLast && (code == 301 || code == 403))
            }.close()
        }
    }

    override fun list(): Map<String, String> {
        val body = """<?xml version="1.0" encoding="utf-8"?><d:propfind xmlns:d="DAV:"><d:prop><d:resourcetype/><d:getetag/><d:getlastmodified/><d:getcontentlength/></d:prop></d:propfind>"""
            .toRequestBody("application/xml".toMediaType())
        val dirUrl = dir
        val r = request(dirUrl, WebDAVMethod.PROPFIND, body).newBuilder().header("Depth", "1").build()
        val basePath = resolvedPath(dirUrl)
        return send(r, WebDAVMethod.PROPFIND).use { parse(it.body!!.byteStream(), basePath) }
    }

    override fun read(name: String): ByteArray =
        send(request(dir + enc(name), WebDAVMethod.GET), WebDAVMethod.GET).use { it.body!!.bytes() }

    override fun write(name: String, data: ByteArray) {
        val mediaType = if (name.endsWith(".json")) "application/json" else "application/octet-stream"
        send(request(dir + enc(name), WebDAVMethod.PUT, data.toRequestBody(mediaType.toMediaType())), WebDAVMethod.PUT).close()
    }

    override fun upload(name: String, file: File) {
        send(request(dir + enc(name), WebDAVMethod.PUT, file.asRequestBody("application/octet-stream".toMediaType())), WebDAVMethod.PUT, slowClient).close()
    }

    override fun download(name: String, to: File) {
        val part = File(to.path + ".download")
        send(request(dir + enc(name), WebDAVMethod.GET), WebDAVMethod.GET, slowClient).use { r ->
            r.body!!.byteStream().use { input -> part.outputStream().use { input.copyTo(it) } }
        }
        if (!part.renameTo(to)) throw IOException("rename")
    }

    private fun normalizePath(raw: String): String = "/" + raw.trim('/')

    private fun resolvedPath(rawHref: String): String {
        val safe = rawHref.replace(" ", "%20")
        val path = runCatching { URI(safe).rawPath ?: safe }.getOrDefault(safe)
        val decoded = runCatching { URLDecoder.decode(path.replace("+", "%2B"), "UTF-8") }.getOrDefault(path)
        return normalizePath(decoded)
    }

    /** The file names and tags in a PROPFIND answer. Buffers per `<propstat>` so a trailing
     *  404 `<propstat>` for unsupported properties never wipes values from a 200 `<propstat>`. */
    internal fun parse(input: java.io.InputStream, basePath: String): Map<String, String> {
        val out = mutableMapOf<String, String>()
        val factory = SAXParserFactory.newInstance().apply {
            isNamespaceAware = true
            runCatching { setFeature("http://apache.org/xml/features/disallow-doctype-decl", true) }
            runCatching { setFeature("http://xml.org/sax/features/external-general-entities", false) }
            runCatching { setFeature("http://xml.org/sax/features/external-parameter-entities", false) }
        }
        factory.newSAXParser().parse(input, object : DefaultHandler() {
            private var href = ""
            private var tag = ""
            private var modified = ""
            private var length = ""
            private var isCollection = false

            private var inPropstat = false
            private var propTag = ""
            private var propModified = ""
            private var propLength = ""
            private var propCollection = false
            private var propStatus = ""

            private var text = StringBuilder()

            private fun local(localName: String?, qName: String?): String {
                val raw = if (!localName.isNullOrEmpty()) localName else (qName ?: "").substringAfter(':')
                return raw.lowercase(Locale.ROOT)
            }

            override fun startElement(uri: String?, localName: String?, qName: String?, attributes: Attributes?) {
                text = StringBuilder()
                when (local(localName, qName)) {
                    "response" -> {
                        href = ""
                        tag = ""
                        modified = ""
                        length = ""
                        isCollection = false
                    }
                    "propstat" -> {
                        inPropstat = true
                        propTag = ""
                        propModified = ""
                        propLength = ""
                        propCollection = false
                        propStatus = ""
                    }
                    "collection" -> if (inPropstat) propCollection = true else isCollection = true
                }
            }

            override fun characters(ch: CharArray, start: Int, length: Int) {
                text.append(ch, start, length)
            }

            override fun endElement(uri: String?, localName: String?, qName: String?) {
                val v = text.toString().trim()
                when (local(localName, qName)) {
                    "href" -> if (v.isNotEmpty()) href = v
                    "getetag" -> if (v.isNotEmpty()) { if (inPropstat) propTag = v else tag = v }
                    "getlastmodified" -> if (v.isNotEmpty()) { if (inPropstat) propModified = v else modified = v }
                    "getcontentlength" -> if (v.isNotEmpty()) { if (inPropstat) propLength = v else length = v }
                    "status" -> if (inPropstat && v.isNotEmpty()) propStatus = v
                    "propstat" -> {
                        val statusCode = propStatus.split(' ').getOrNull(1)?.toIntOrNull()
                        val ok = statusCode == null || statusCode in 200..299
                        if (ok) {
                            if (propTag.isNotEmpty()) tag = propTag
                            if (propModified.isNotEmpty()) modified = propModified
                            if (propLength.isNotEmpty()) length = propLength
                            if (propCollection) isCollection = true
                        }
                        inPropstat = false
                    }
                    "response" -> {
                        if (!isCollection && href.isNotEmpty() && !href.endsWith("/")) {
                            val itemPath = resolvedPath(href)
                            if (itemPath != basePath) {
                                val file = itemPath.substringAfterLast('/')
                                if (file.isNotEmpty()) out[file] = "$tag|$modified|$length"
                            }
                        }
                    }
                }
            }
        })
        return out
    }

    companion object {
        private val http = OkHttpClient.Builder().connectTimeout(20, TimeUnit.SECONDS).readTimeout(60, TimeUnit.SECONDS).build()
        /** 书文件 take a while. */
        private val slow = http.newBuilder().readTimeout(10, TimeUnit.MINUTES).writeTimeout(10, TimeUnit.MINUTES).build()
    }
}
