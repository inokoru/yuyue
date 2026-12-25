package app.yuyue.sync

import android.content.Context
import android.content.Intent
import android.net.Uri
import android.util.Base64
import app.yuyue.BuildConfig
import app.yuyue.library.Keys
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import okhttp3.FormBody
import okhttp3.MediaType.Companion.toMediaType
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.RequestBody
import okhttp3.RequestBody.Companion.asRequestBody
import okhttp3.RequestBody.Companion.toRequestBody
import okhttp3.Response
import org.json.JSONObject
import uniffi.yuyue_core.OneDriveErrorKind
import uniffi.yuyue_core.onedriveAuthorizeUrl
import uniffi.yuyue_core.onedriveChildrenUrl
import uniffi.yuyue_core.onedriveItemUrl
import uniffi.yuyue_core.onedriveNormalizeClientId
import uniffi.yuyue_core.onedriveParseError
import uniffi.yuyue_core.onedriveParseList
import uniffi.yuyue_core.onedriveParseUploadSession
import uniffi.yuyue_core.onedriveParseUserEmail
import uniffi.yuyue_core.onedriveUploadRanges
import java.io.File
import java.io.IOException
import java.io.RandomAccessFile
import java.net.InetAddress
import java.net.ServerSocket
import java.net.SocketTimeoutException
import java.net.URLDecoder
import java.security.MessageDigest
import java.security.SecureRandom
import java.util.concurrent.TimeUnit

/**
 * 同步 · OneDrive: stores devices' sync files inside OneDrive's `special/approot` app folder
 * (`Files.ReadWrite.AppFolder`). Uses OAuth 2.0 loopback PKCE (`http://localhost:<port>`),
 * keeping only the refresh token (in encrypted [Keys]) and account email (for display).
 */
object OneDriveAuth {
    const val EMAIL = "sync.onedrive.email"
    const val REFRESH_TOKEN = "sync.onedrive.refresh"
    const val SCOPE = "Files.ReadWrite.AppFolder offline_access User.Read"
    private const val TOKEN_URL = "https://login.microsoftonline.com/consumers/oauth2/v2.0/token"
    internal const val SIMPLE_UPLOAD_LIMIT = 4_000_000L
    internal const val DEFAULT_CHUNK_SIZE = 3_276_800UL

    private val oauthHttp: OkHttpClient by lazy {
        OkHttpClient.Builder()
            .connectTimeout(30, TimeUnit.SECONDS)
            .readTimeout(30, TimeUnit.SECONDS)
            .writeTimeout(30, TimeUnit.SECONDS)
            .build()
    }

    val clientId: String?
        get() = onedriveNormalizeClientId(BuildConfig.ONEDRIVE_CLIENT_ID)

    private val cacheLock = Any()
    private var cachedAccessToken: String? = null
    private var cachedExpiresAtMs: Long = 0L

    internal fun cacheToken(accessToken: String, expiresInSeconds: Long, nowMs: Long = System.currentTimeMillis()) {
        if (accessToken.isBlank()) return
        synchronized(cacheLock) {
            cachedAccessToken = accessToken
            cachedExpiresAtMs = nowMs + maxOf(60L, expiresInSeconds - 60L) * 1000L
        }
    }

    fun clearCachedToken() {
        synchronized(cacheLock) {
            cachedAccessToken = null
            cachedExpiresAtMs = 0L
        }
    }

    fun clearCredentials() {
        clearCachedToken()
        Keys.delete(REFRESH_TOKEN)
    }

    private fun base64Url(bytes: ByteArray): String =
        Base64.encodeToString(bytes, Base64.URL_SAFE or Base64.NO_WRAP or Base64.NO_PADDING)

    /** Opens Microsoft sign-in in the system browser via loopback PKCE (`http://localhost:<port>`). */
    suspend fun authorizeViaBrowser(context: Context): String = withContext(Dispatchers.IO) {
        val cid = clientId ?: throw Sync.OneDriveNotRegistered()
        val rng = SecureRandom()
        val verifier = base64Url(ByteArray(48).also(rng::nextBytes))
        val challenge = base64Url(MessageDigest.getInstance("SHA-256").digest(verifier.toByteArray(Charsets.UTF_8)))
        val state = base64Url(ByteArray(16).also(rng::nextBytes))

        ServerSocket(0, 4, InetAddress.getLoopbackAddress()).use { server ->
            server.soTimeout = 180_000
            val redirectUri = "http://localhost:${server.localPort}"
            val authUrl = onedriveAuthorizeUrl(cid, redirectUri, challenge, state)

            withContext(Dispatchers.Main) {
                val intent = Intent(Intent.ACTION_VIEW, Uri.parse(authUrl)).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                context.startActivity(intent)
            }

            var code: String? = null
            var userCanceled = false
            val deadline = System.currentTimeMillis() + 180_000L
            while (code == null && !userCanceled && System.currentTimeMillis() < deadline) {
                val sock = try {
                    server.accept()
                } catch (_: SocketTimeoutException) {
                    throw SocketTimeoutException("OneDrive OAuth timed out")
                }
                sock.use { client ->
                    client.soTimeout = 10_000
                    val reader = client.getInputStream().bufferedReader(Charsets.UTF_8)
                    val reqLine = reader.readLine() ?: return@use
                    val target = reqLine.split(' ').getOrNull(1).orEmpty()
                    if (!target.startsWith("/?")) {
                        client.getOutputStream().write("HTTP/1.1 204 No Content\r\nConnection: close\r\n\r\n".toByteArray())
                        client.getOutputStream().flush()
                        return@use
                    }
                    val query = target.substringAfter('?', "").split('&')
                        .mapNotNull { part ->
                            val i = part.indexOf('=')
                            if (i <= 0) null
                            else URLDecoder.decode(part.substring(0, i), "UTF-8") to URLDecoder.decode(part.substring(i + 1), "UTF-8")
                        }.toMap()
                    val ok = !query["code"].isNullOrBlank() && query["state"] == state && query["error"] == null
                    if (query["error"] == "access_denied") userCanceled = true
                    if (ok) code = query["code"]
                    val body = if (ok) {
                        "<!doctype html><meta charset=utf-8><body style='font:16px sans-serif;padding:48px 24px;text-align:center'>已完成 OneDrive 授权，现在可以返回语阅。</body>"
                    } else {
                        "<!doctype html><meta charset=utf-8><body style='font:16px sans-serif;padding:48px 24px;text-align:center'>授权未完成，请返回语阅重试。</body>"
                    }
                    val bodyBytes = body.toByteArray(Charsets.UTF_8)
                    val head = "HTTP/1.1 200 OK\r\nContent-Type: text/html; charset=utf-8\r\nContent-Length: ${bodyBytes.size}\r\nConnection: close\r\n\r\n"
                    client.getOutputStream().write(head.toByteArray(Charsets.UTF_8))
                    client.getOutputStream().write(bodyBytes)
                    client.getOutputStream().flush()
                }
            }
            if (userCanceled) throw CancellationException("OneDrive OAuth canceled")
            val authCode = code ?: throw Sync.OneDriveSignedOut()

            val form = FormBody.Builder()
                .add("client_id", cid)
                .add("code", authCode)
                .add("code_verifier", verifier)
                .add("grant_type", "authorization_code")
                .add("redirect_uri", redirectUri)
                .add("scope", SCOPE)
                .build()
            val (accessToken, refreshToken, expiresIn) = exchangeToken(form)
            if (refreshToken.isBlank()) throw Sync.OneDriveSignedOut()
            Keys.write(REFRESH_TOKEN, refreshToken)
            cacheToken(accessToken, expiresIn)
            accessToken
        }
    }

    fun token(forceRefresh: Boolean = false): String {
        if (!forceRefresh) {
            synchronized(cacheLock) {
                val tok = cachedAccessToken
                if (!tok.isNullOrBlank() && System.currentTimeMillis() < cachedExpiresAtMs) {
                    return tok
                }
            }
        }
        val cid = clientId ?: throw Sync.OneDriveNotRegistered()
        val refresh = Keys.read(REFRESH_TOKEN)?.trim().orEmpty()
        if (refresh.isEmpty()) throw Sync.OneDriveSignedOut()
        val form = FormBody.Builder()
            .add("client_id", cid)
            .add("refresh_token", refresh)
            .add("grant_type", "refresh_token")
            .add("scope", SCOPE)
            .build()
        val (accessToken, rotatedRefresh, expiresIn) = exchangeToken(form)
        if (rotatedRefresh.isNotBlank() && rotatedRefresh != refresh) {
            Keys.write(REFRESH_TOKEN, rotatedRefresh)
        }
        cacheToken(accessToken, expiresIn)
        return accessToken
    }

    private fun exchangeToken(form: FormBody): Triple<String, String, Long> {
        val resp = oauthHttp.newCall(Request.Builder().url(TOKEN_URL).post(form).build()).execute()
        val bodyStr = resp.use { r ->
            val text = r.body?.string().orEmpty()
            if (r.code !in 200..299) {
                val parsed = onedriveParseError(r.code.toUShort(), text)
                if (parsed.kind == OneDriveErrorKind.SIGNED_OUT || r.code == 400 || r.code == 401) {
                    clearCachedToken()
                    throw Sync.OneDriveSignedOut()
                }
                throw Sync.OneDriveError(parsed)
            }
            text
        }
        val json = JSONObject(bodyStr)
        val access = json.optString("access_token").trim()
        val refresh = json.optString("refresh_token").trim()
        val expiresIn = json.optLong("expires_in", 3500L)
        if (access.isEmpty()) throw Sync.OneDriveSignedOut()
        return Triple(access, refresh, expiresIn)
    }
}

/** Microsoft Graph `special/approot` folder implementing [SyncFolder]. */
class OneDriveFolder(
    private val graphBaseOverride: String? = null,
    private val tokenProvider: ((Boolean) -> String)? = null,
    private val chunkSize: ULong = OneDriveAuth.DEFAULT_CHUNK_SIZE,
) : SyncFolder {
    private val baseOverride = graphBaseOverride?.trimEnd('/')

    private fun resolveToken(force: Boolean): String =
        tokenProvider?.invoke(force) ?: OneDriveAuth.token(forceRefresh = force)

    private fun rewriteUrl(raw: String): String {
        val override = baseOverride ?: return raw
        return if (raw.startsWith(DEFAULT_GRAPH_BASE)) {
            override + raw.removePrefix(DEFAULT_GRAPH_BASE)
        } else {
            raw
        }
    }

    private fun send(client: OkHttpClient = http, build: () -> Request.Builder): Response {
        for (attempt in 0..1) {
            val tok = resolveToken(attempt > 0)
            val r = client.newCall(build().header("Authorization", "Bearer $tok").build()).execute()
            if (r.code == 401 && attempt == 0) {
                r.close()
                continue
            }
            if (r.code !in 200..299) {
                val body = runCatching { r.body?.string().orEmpty() }.getOrDefault("")
                val code = r.code
                r.close()
                throw classifyError(code, body)
            }
            return r
        }
        OneDriveAuth.clearCachedToken()
        throw Sync.OneDriveSignedOut()
    }

    private fun classifyError(status: Int, body: String): IOException {
        val parsed = onedriveParseError(status.toUShort(), body)
        if (parsed.kind == OneDriveErrorKind.SIGNED_OUT) {
            OneDriveAuth.clearCachedToken()
            return Sync.OneDriveSignedOut()
        }
        return Sync.OneDriveError(parsed)
    }

    override fun prepare() {
        val url = rewriteUrl("$DEFAULT_GRAPH_BASE/me/drive/special/approot?\$select=id")
        send { Request.Builder().url(url).get() }.close()
    }

    override fun list(): Map<String, String> {
        val out = mutableMapOf<String, String>()
        var nextLink: String? = null
        repeat(500) {
            val url = rewriteUrl(onedriveChildrenUrl(nextLink))
            val body = send { Request.Builder().url(url).get() }.use { it.body!!.string() }
            val page = onedriveParseList(body)
            for (item in page.items) {
                out[item.name] = item.tag
            }
            val next = page.nextLink
            if (next.isNullOrEmpty() || next == nextLink) return out
            nextLink = next
        }
        return out
    }

    override fun read(name: String): ByteArray {
        val url = rewriteUrl(onedriveItemUrl(name, "/content"))
        return send { Request.Builder().url(url).get() }.use { it.body!!.bytes() }
    }

    override fun write(name: String, data: ByteArray) {
        if (data.size.toLong() > OneDriveAuth.SIMPLE_UPLOAD_LIMIT) {
            val temp = File.createTempFile("yuyue-od-", ".tmp")
            try {
                temp.writeBytes(data)
                upload(name, temp)
            } finally {
                temp.delete()
            }
            return
        }
        val url = rewriteUrl(onedriveItemUrl(name, "/content"))
        val mediaType = mediaTypeFor(name).toMediaType()
        send { Request.Builder().url(url).put(data.toRequestBody(mediaType)) }.close()
    }

    override fun upload(name: String, file: File) {
        val size = file.length()
        if (size <= OneDriveAuth.SIMPLE_UPLOAD_LIMIT) {
            val url = rewriteUrl(onedriveItemUrl(name, "/content"))
            val mediaType = mediaTypeFor(name).toMediaType()
            send(slow) { Request.Builder().url(url).put(file.asRequestBody(mediaType)) }.close()
            return
        }

        val sessionUrl = rewriteUrl(onedriveItemUrl(name, "/createUploadSession"))
        val sessionBody = """{"item":{"@microsoft.graph.conflictBehavior":"replace"}}"""
            .toRequestBody("application/json".toMediaType())
        val uploadUrl = rewriteUrl(
            send { Request.Builder().url(sessionUrl).post(sessionBody) }.use {
                onedriveParseUploadSession(it.body!!.string())
            },
        )

        val ranges = onedriveUploadRanges(size.toULong(), chunkSize)
        RandomAccessFile(file, "r").use { raf ->
            for (range in ranges) {
                val len = (range.endInclusive - range.start + 1UL).toInt()
                val buf = ByteArray(len)
                raf.seek(range.start.toLong())
                raf.readFully(buf)
                val req = Request.Builder()
                    .url(uploadUrl)
                    .put(buf.toRequestBody("application/octet-stream".toMediaType()))
                    .header("Content-Range", range.contentRange)
                    .build()
                // Graph upload sessions are pre-authenticated; omit Authorization header.
                slow.newCall(req).execute().use { r ->
                    if (r.code !in 200..299) {
                        val errBody = runCatching { r.body?.string().orEmpty() }.getOrDefault("")
                        throw classifyError(r.code, errBody)
                    }
                }
            }
        }
    }

    override fun download(name: String, to: File) {
        val url = rewriteUrl(onedriveItemUrl(name, "/content"))
        val part = File(to.path + ".download")
        send(slow) { Request.Builder().url(url).get() }.use { r ->
            r.body!!.byteStream().use { input ->
                part.outputStream().use { input.copyTo(it) }
            }
        }
        if (!part.renameTo(to)) throw IOException("rename")
    }

    fun email(): String? = runCatching {
        val url = rewriteUrl("$DEFAULT_GRAPH_BASE/me?\$select=mail,userPrincipalName")
        send { Request.Builder().url(url).get() }.use { onedriveParseUserEmail(it.body!!.string()) }
    }.getOrNull()

    private fun mediaTypeFor(name: String): String =
        if (name.endsWith(".json")) "application/json" else "application/octet-stream"

    companion object {
        private const val DEFAULT_GRAPH_BASE = "https://graph.microsoft.com/v1.0"
        private val http = OkHttpClient.Builder()
            .connectTimeout(30, TimeUnit.SECONDS)
            .readTimeout(60, TimeUnit.SECONDS)
            .writeTimeout(60, TimeUnit.SECONDS)
            .build()
        private val slow = http.newBuilder()
            .readTimeout(10, TimeUnit.MINUTES)
            .writeTimeout(10, TimeUnit.MINUTES)
            .build()
    }
}
