package app.yuyue.sync

import android.os.Build
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import app.yuyue.design.Prefs
import app.yuyue.library.Keys
import app.yuyue.library.Library
import app.yuyue.library.RemoteSource
import app.yuyue.t
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import okhttp3.MediaType.Companion.toMediaType
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.RequestBody.Companion.toRequestBody
import uniffi.yuyue_core.KosyncConfig
import uniffi.yuyue_core.KosyncErrorKind
import uniffi.yuyue_core.KosyncMatchMode
import uniffi.yuyue_core.KosyncPullStatus
import uniffi.yuyue_core.KosyncRequest
import uniffi.yuyue_core.YuyueCore
import uniffi.yuyue_core.kosyncBuildAuthRequest
import uniffi.yuyue_core.kosyncBuildGetRequest
import uniffi.yuyue_core.kosyncBuildPutRequest
import uniffi.yuyue_core.kosyncClassifyHttpError
import uniffi.yuyue_core.kosyncInferServerFromOpds
import uniffi.yuyue_core.kosyncNormalizeServerUrl
import uniffi.yuyue_core.kosyncParseProgressResponse
import uniffi.yuyue_core.kosyncParsePutResponse
import java.io.IOException
import java.net.ConnectException
import java.net.SocketTimeoutException
import java.net.URI
import java.net.UnknownHostException
import java.util.concurrent.TimeUnit

/**
 * Orthogonal KOReader Progress Sync (KOSync API v1) companion service.
 *
 * Runs independently from or alongside Yuyue's primary cloud sync (WebDAV / S3 / Google Drive)
 * so Android phones and e-ink tablets can sync reading progress with BookOrbit (`/api/v1/koreader`),
 * KOReader (`sync.koreader.rocks` / self-hosted), Komga (`/koreader`), BookLore, or Calibre-Web.
 */
class KosyncSync(
    private val core: YuyueCore,
    private val library: Library,
    private val onProgressChanged: () -> Unit,
) {
    sealed interface State {
        data object Idle : State
        data object Syncing : State
        data class Failed(val message: String) : State
    }

    data class Account(
        val serverUrl: String,
        val username: String,
        val password: String,
        val deviceName: String,
        val matchMode: KosyncMatchMode = KosyncMatchMode.BINARY,
    ) {
        val coreConfig: KosyncConfig
            get() = KosyncConfig(
                serverUrl = serverUrl,
                username = username,
                password = password,
                deviceName = deviceName,
                matchMode = matchMode,
            )
    }

    class HttpError(val status: Int, val kind: KosyncErrorKind) : IOException("KOSync HTTP $status ($kind)")

    var state by mutableStateOf<State>(State.Idle)
        private set
    var enabled by mutableStateOf(Prefs.bool(ENABLED, false))
        private set
    var lastSynced by mutableStateOf(Prefs.shared.getLong(LAST_SYNCED, 0L).takeIf { it > 0L })
        private set
    var account by mutableStateOf<Account?>(loadAccount())
        private set

    val isOn: Boolean
        get() = enabled && account != null

    val hostSummary: String
        get() = account?.serverUrl?.let { raw ->
            runCatching { URI(raw).host }.getOrNull()?.takeIf { it.isNotBlank() } ?: raw
        } ?: ""

    private var running: Job? = null
    private var pendingRun = false
    private var pendingForce = false

    private fun loadAccount(): Account? {
        val url = Prefs.string(SERVER_URL).trim()
        val user = Prefs.string(USERNAME).trim()
        if (url.isEmpty() || user.isEmpty()) return null
        val pass = Keys.read(PASSWORD) ?: ""
        val dev = Prefs.string(DEVICE_NAME).trim().ifEmpty { defaultDeviceName() }
        val mode = if (Prefs.string(MATCH_MODE) == "filename") KosyncMatchMode.FILENAME else KosyncMatchMode.BINARY
        return Account(url, user, pass, dev, mode)
    }

    /** Tests credentials against `GET /users/auth` and returns the normalized account on success. */
    suspend fun testConnection(draft: Account): Account = withContext(Dispatchers.IO) {
        val normalizedUrl = kosyncNormalizeServerUrl(draft.serverUrl)
        val normalized = Account(
            serverUrl = normalizedUrl,
            username = draft.username.trim(),
            password = draft.password,
            deviceName = draft.deviceName.trim().ifEmpty { defaultDeviceName() },
            matchMode = draft.matchMode,
        )
        val req = kosyncBuildAuthRequest(normalized.coreConfig)
        execute(req)
        normalized
    }

    suspend fun connect(draft: Account) {
        val verified = testConnection(draft)
        save(verified, enabled = true)
        syncAll(force = false)
    }

    fun save(account: Account, enabled: Boolean) {
        Prefs.shared.edit()
            .putBoolean(ENABLED, enabled)
            .putString(SERVER_URL, account.serverUrl)
            .putString(USERNAME, account.username)
            .putString(DEVICE_NAME, account.deviceName)
            .putString(MATCH_MODE, if (account.matchMode == KosyncMatchMode.FILENAME) "filename" else "binary")
            .apply()
        Keys.write(PASSWORD, account.password)
        this.account = account
        this.enabled = enabled
        this.state = State.Idle
    }

    fun disable() {
        running?.cancel()
        running = null
        Prefs.shared.edit().putBoolean(ENABLED, false).apply()
        enabled = false
        state = State.Idle
    }

    fun onForeground() {
        if (!isOn || running?.isActive == true) return
        val last = lastSynced
        if (last != null && System.currentTimeMillis() - last < FOREGROUND_MIN_INTERVAL_MS) return
        syncAll(force = false)
    }

    fun pushIfDirty() {
        if (!isOn) return
        syncAll(force = false)
    }

    fun pullBook(bookId: String) {
        val acc = account?.takeIf { isOn } ?: return
        library.scope.launch {
            val applied = withContext(Dispatchers.IO) {
                runCatching { pullOne(core, acc, bookId) }.getOrDefault(false)
            }
            if (applied) {
                onProgressChanged()
            }
        }
    }

    fun pushBook(bookId: String) {
        val acc = account?.takeIf { isOn } ?: return
        library.scope.launch {
            val pushed = withContext(Dispatchers.IO) {
                runCatching { pushOne(core, acc, bookId, force = false) }.getOrDefault(false)
            }
            if (pushed) {
                val now = System.currentTimeMillis()
                lastSynced = now
                Prefs.shared.edit().putLong(LAST_SYNCED, now).apply()
            }
        }
    }

    fun syncAll(force: Boolean = false) {
        if (!isOn) return
        if (running?.isActive == true) {
            pendingRun = true
            if (force) pendingForce = true
            return
        }
        var nextForce = force
        running = library.scope.launch {
            try {
                while (true) {
                    val acc = account?.takeIf { isOn } ?: break
                    val runForce = nextForce
                    state = State.Syncing
                    try {
                        val applied = withContext(Dispatchers.IO) {
                            syncBatch(core, acc, runForce)
                        }
                        val now = System.currentTimeMillis()
                        lastSynced = now
                        Prefs.shared.edit().putLong(LAST_SYNCED, now).apply()
                        state = State.Idle
                        if (applied > 0) {
                            onProgressChanged()
                        }
                    } catch (e: CancellationException) {
                        state = State.Idle
                        throw e
                    } catch (e: Exception) {
                        state = State.Failed(message(e))
                    }
                    if (pendingRun && isOn) {
                        nextForce = pendingForce
                        pendingRun = false
                        pendingForce = false
                    } else {
                        break
                    }
                }
            } finally {
                pendingRun = false
                pendingForce = false
                running = null
            }
        }
    }

    companion object {
        private const val ENABLED = "kosync.enabled"
        private const val SERVER_URL = "kosync.server_url"
        private const val USERNAME = "kosync.username"
        private const val PASSWORD = "kosync.password"
        private const val DEVICE_NAME = "kosync.device_name"
        private const val MATCH_MODE = "kosync.match_mode"
        private const val LAST_SYNCED = "kosync.last_synced"
        private const val FOREGROUND_MIN_INTERVAL_MS = 2 * 60 * 1000L
        private const val BATCH_CANDIDATE_LIMIT = 30u

        private val http = OkHttpClient.Builder()
            .connectTimeout(15, TimeUnit.SECONDS)
            .readTimeout(20, TimeUnit.SECONDS)
            .writeTimeout(20, TimeUnit.SECONDS)
            .build()

        fun defaultDeviceName(): String {
            val model = Build.MODEL?.trim().orEmpty()
            return if (model.isNotEmpty()) model else "Android"
        }

        fun suggestServer(sources: List<RemoteSource>): Pair<String, String>? {
            for (s in sources) {
                if (s.kind != RemoteSource.Kind.OPDS) continue
                val inferred = kosyncInferServerFromOpds(s.url)
                if (inferred != null) return s.name to inferred
            }
            return null
        }

        internal fun buildOkHttpRequest(spec: KosyncRequest): Request {
            val builder = Request.Builder().url(spec.url)
            for (h in spec.headers) {
                if (spec.body != null && h.name.equals("Content-Type", ignoreCase = true)) continue
                builder.header(h.name, h.value)
            }
            val body = spec.body?.toRequestBody("application/json; charset=utf-8".toMediaType())
            builder.method(spec.method, body)
            return builder.build()
        }

        internal fun execute(spec: KosyncRequest, client: OkHttpClient = http): String {
            val req = buildOkHttpRequest(spec)
            client.newCall(req).execute().use { resp ->
                val text = resp.body?.string().orEmpty()
                if (resp.code !in 200..299) {
                    val kind = kosyncClassifyHttpError(resp.code.coerceIn(0, 65535).toUShort(), text)
                    throw HttpError(resp.code, kind)
                }
                return text
            }
        }

        internal fun pullOne(core: YuyueCore, account: Account, bookId: String, client: OkHttpClient = http): Boolean {
            val doc = core.kosyncBookHash(bookId, account.matchMode) ?: return false
            val req = kosyncBuildGetRequest(account.coreConfig, doc)
            val text = try {
                execute(req, client)
            } catch (e: HttpError) {
                if (e.kind == KosyncErrorKind.NOT_FOUND) return false
                throw e
            }
            val remote = kosyncParseProgressResponse(text) ?: return false
            val outcome = core.kosyncApplyPull(bookId, remote)
            return outcome.status == KosyncPullStatus.APPLIED
        }

        internal fun pushOne(
            core: YuyueCore,
            account: Account,
            bookId: String,
            force: Boolean,
            client: OkHttpClient = http,
        ): Boolean {
            val payload = core.kosyncPreparePush(bookId, account.matchMode, account.deviceName, force) ?: return false
            val req = kosyncBuildPutRequest(account.coreConfig, payload)
            val text = try {
                execute(req, client)
            } catch (e: HttpError) {
                if (e.kind == KosyncErrorKind.NOT_FOUND) return false
                throw e
            }
            val serverTs = runCatching { kosyncParsePutResponse(text) }.getOrNull() ?: 0L
            core.kosyncMarkPushed(bookId, payload.document, payload.section, payload.sentence, serverTs)
            return true
        }

        internal fun syncBatch(
            core: YuyueCore,
            account: Account,
            force: Boolean,
            client: OkHttpClient = http,
        ): Int {
            val candidates = core.kosyncSyncCandidates(BATCH_CANDIDATE_LIMIT)
            var applied = 0
            for (bookId in candidates) {
                try {
                    if (pullOne(core, account, bookId, client)) applied++
                    pushOne(core, account, bookId, force, client)
                } catch (e: HttpError) {
                    when (e.kind) {
                        KosyncErrorKind.UNAUTHORIZED,
                        KosyncErrorKind.FORBIDDEN,
                        KosyncErrorKind.RATE_LIMITED,
                        KosyncErrorKind.PRECONDITION_FAILED -> throw e
                        else -> continue
                    }
                }
            }
            return applied
        }

        fun message(error: Throwable): String = when (error) {
            is HttpError -> when (error.kind) {
                KosyncErrorKind.UNAUTHORIZED -> t("用户名或密码（API 密钥）有误（HTTP 401）")
                KosyncErrorKind.FORBIDDEN -> t("该账号未开启 KOReader 进度同步权限（HTTP 403）")
                KosyncErrorKind.NOT_FOUND -> t("未找到同步接口，请检查地址路径（如 /api/v1/koreader 或 /koreader）")
                KosyncErrorKind.PRECONDITION_FAILED -> t("服务端拒绝了同步协议版本（HTTP 412）")
                KosyncErrorKind.RATE_LIMITED -> t("请求过于频繁，请稍后再试（HTTP 429）")
                KosyncErrorKind.SERVER_ERROR -> t("同步服务器内部错误（HTTP %@），请稍后重试", error.status)
                KosyncErrorKind.INVALID_RESPONSE, KosyncErrorKind.OTHER -> t("同步服务器返回错误（HTTP %@）", error.status)
            }
            is UnknownHostException, is ConnectException -> t("无法连接同步服务器，请检查地址与网络")
            is SocketTimeoutException -> t("连接同步服务器超时")
            else -> Library.message(error)
        }
    }
}
