package app.yuyue.library

import android.content.Context
import android.util.Xml
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateListOf
import androidx.compose.runtime.mutableStateMapOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import app.yuyue.design.Prefs
import app.yuyue.sync.CertFailureKind
import app.yuyue.sync.CertInfo
import app.yuyue.sync.PinnedCert
import app.yuyue.sync.PinnedTls
import app.yuyue.t
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import okhttp3.Authenticator
import okhttp3.Credentials
import okhttp3.HttpUrl.Companion.toHttpUrlOrNull
import okhttp3.MediaType.Companion.toMediaType
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.RequestBody.Companion.toRequestBody
import okhttp3.Response
import okhttp3.Route
import org.json.JSONArray
import org.json.JSONObject
import org.xmlpull.v1.XmlPullParser
import java.io.File
import java.io.IOException
import java.net.URI
import java.net.URLDecoder
import java.net.URLEncoder
import java.security.MessageDigest
import java.util.UUID
import java.util.concurrent.TimeUnit

/** 远程书库, as on Apple: a Calibre, Kavita or Komga over OPDS, or a share (坚果云, a NAS) over
 *  WebDAV. Filled in once under 书库来源, then turned through like a catalogue and downloaded from. */
data class RemoteSource(
    val id: String = UUID.randomUUID().toString(),
    val name: String,
    val kind: Kind,
    val url: String,
    val user: String = "",
    val trustedCertSha256: String = "",
    val trustedCertHost: String = "",
) {
    enum class Kind { OPDS, WEBDAV }

    val password: String get() = Keys.read(passwordKey(id)) ?: ""
    val host: String get() = runCatching { URI(url).host }.getOrNull() ?: url
    val pinnedCert: PinnedCert? get() = PinnedTls.pinnedCert(trustedCertHost, trustedCertSha256)
    /** `OPDS · 192.168.1.8`. */
    val line: String get() = "${if (kind == Kind.OPDS) "OPDS" else "WebDAV"} · $host"

    fun json(): JSONObject = JSONObject()
        .put("id", id)
        .put("name", name)
        .put("kind", kind.name)
        .put("url", url)
        .put("user", user)
        .apply {
            if (trustedCertSha256.isNotEmpty() && trustedCertHost.isNotEmpty()) {
                put("certSha256", trustedCertSha256)
                put("certHost", trustedCertHost)
            }
        }

    companion object {
        fun passwordKey(id: String) = "source.$id.password"
        fun of(j: JSONObject) = RemoteSource(
            id = j.getString("id"),
            name = j.getString("name"),
            kind = Kind.valueOf(j.getString("kind")),
            url = j.getString("url"),
            user = j.optString("user"),
            trustedCertSha256 = j.optString("certSha256"),
            trustedCertHost = j.optString("certHost"),
        )
    }
}

/** One line in a catalogue: a way further in, or a book to take. */
data class RemoteEntry(val id: String, val title: String, val author: String? = null, val folder: String? = null, val book: String? = null, val type: String? = null, val size: Long? = null, val cover: String? = null, val format: String? = null,
                       /** 边下边听: a recording's files (an audio file, or a folder of them), in play order. */
                       val audiobook: List<app.yuyue.speech.ShareStream.FileRef>? = null) {
    val isBook: Boolean get() = book != null
}

data class RemoteFeed(val title: String = "", val entries: List<RemoteEntry> = emptyList(), val next: String? = null, val search: String? = null)

class RemoteError(message: String) : IOException(message)

/** Raised when a remote library HTTPS certificate fails verification; carries leaf cert details for TOFU. */
class RemoteTlsError(message: String, val cert: CertInfo?) : IOException(message)

/** The libraries filled in, and what is downloading from them. */
class RemoteSources {
    val all = mutableStateListOf<RemoteSource>()
    /** How far each download is, by `source/entry`. */
    val downloading = mutableStateMapOf<String, Float>()
    /** Taken from a library before (`source/entry` → `book.id`), so it says 在书架 while kept. */
    var got by mutableStateOf(parseGot(Prefs.string(GOT_BOOKS)))
        private set

    init {
        runCatching { JSONArray(Prefs.string(KEY, "[]")) }.getOrNull()?.let { a -> for (i in 0 until a.length()) all += RemoteSource.of(a.getJSONObject(i)) }
    }

    fun save(source: RemoteSource, password: String) {
        if (password.isEmpty()) Keys.delete(RemoteSource.passwordKey(source.id)) else Keys.write(RemoteSource.passwordKey(source.id), password)
        val i = all.indexOfFirst { it.id == source.id }
        if (i >= 0) all[i] = source else all += source
        store()
    }

    fun remove(source: RemoteSource) {
        Keys.delete(RemoteSource.passwordKey(source.id))
        all.removeAll { it.id == source.id }
        store()
    }

    private fun store() = Prefs.set(KEY, JSONArray(all.map { it.json() }).toString())

    fun key(s: RemoteSource, e: RemoteEntry) = "${s.id}/${e.id}"

    /** Already on the shelf: taken from here and still on the shelf, or a book there by the same name. */
    fun has(e: RemoteEntry, s: RemoteSource, library: Library): Boolean =
        hasEntry(e.id, e.title, s.id, got, library.books)

    /** Downloads a book and puts it on the shelf. */
    suspend fun take(e: RemoteEntry, s: RemoteSource, library: Library, context: Context) {
        val k = key(s, e)
        if (k in downloading) return
        downloading[k] = 0f
        try {
            val client = RemoteClient(s)
            val file = client.download(e, File(context.cacheDir, "remote-${UUID.randomUUID()}")) { f -> downloading[k] = f }
            val had = library.books.filter { it.available }.map { it.id }.toSet()
            val imported = try {
                val needsCover = AudioImporter.isAudio(file.name) || file.extension.equals("pdf", ignoreCase = true)
                val cover = if (needsCover) e.cover?.let { runCatching { client.data(it) }.getOrNull() } else null
                val book = withContext(Dispatchers.IO) { library.importPath(file.path, title = e.title, author = e.author, cover = cover) }
                library.reload()
                library.consumeImportNotice(book.id)
                if (book.id !in had) {
                    val sourceTag = if (s.kind == RemoteSource.Kind.OPDS) "opds" else "webdav"
                    app.yuyue.analytics.AirTraffic.trackBookImported(
                        app.yuyue.analytics.AirTraffic.resolveBookFormat(book.format, file.name),
                        sourceTag,
                    )
                }
                book
            } finally {
                file.parentFile?.deleteRecursively()
            }
            got = got + (k to imported.id)
            Prefs.set(GOT_BOOKS, got.entries.joinToString("\n") { "${it.key}\t${it.value}" })
            if (s.kind == RemoteSource.Kind.OPDS) {
                library.kosync.pullBook(imported.id)
            }
        } finally {
            downloading.remove(k)
        }
    }

    companion object {
        private const val KEY = "remote.sources"
        private const val GOT_BOOKS = "remote.gotBooks"

        internal fun plain(s: String) = s.lowercase().filter { !it.isWhitespace() && it.isLetterOrDigit() }

        internal fun parseGot(raw: String): Map<String, String> =
            raw.lineSequence()
                .mapNotNull { line ->
                    val tab = line.indexOf('\t')
                    if (tab <= 0 || tab >= line.lastIndex) null
                    else line.substring(0, tab) to line.substring(tab + 1)
                }
                .toMap()

        internal fun hasEntry(
            entryId: String,
            entryTitle: String,
            sourceId: String,
            got: Map<String, String>,
            books: List<uniffi.yuyue_core.BookSummary>,
        ): Boolean {
            val present = books.filter { it.available && !it.record }
            got["$sourceId/$entryId"]?.let { id ->
                if (present.any { it.id == id }) return true
            }
            val title = plain(entryTitle)
            return title.isNotEmpty() && present.any { plain(it.title) == title }
        }
    }
}

/** The kinds of file the shelf takes, and what servers call them. */
object RemoteFormats {
    val extensions = WatchedFolder.EXTENSIONS
    /** A recording's files, on OPDS or a share. */
    val audio = setOf("mp3", "m4a", "m4b", "aac", "flac", "wav", "ogg", "opus")
    /** Best first, when a book comes in more than one: e-books ahead of audio. */
    private val types = listOf(
        "application/epub+zip" to "epub", "application/x-mobi8-ebook" to "azw3", "application/vnd.amazon.mobi8-ebook" to "azw3",
        "application/x-mobipocket-ebook" to "mobi", "application/pdf" to "pdf",
        "text/plain" to "txt", "text/markdown" to "md", "text/x-markdown" to "md",
        "audio/x-m4b" to "m4b", "audio/m4b" to "m4b", "audio/mp4b" to "m4b",
        "audio/mp4" to "m4a", "audio/x-m4a" to "m4a", "audio/m4a" to "m4a", "audio/mp4a-latm" to "m4a",
        "audio/mpeg" to "mp3", "audio/mp3" to "mp3", "audio/x-mp3" to "mp3",
        "audio/aac" to "aac", "audio/x-aac" to "aac",
        "audio/flac" to "flac", "audio/x-flac" to "flac",
        "audio/ogg" to "ogg", "audio/vorbis" to "ogg", "audio/opus" to "opus",
        "audio/wav" to "wav", "audio/x-wav" to "wav", "audio/wave" to "wav",
    )

    private fun plain(t: String) = t.substringBefore(';').trim().lowercase()

    private fun pathExt(href: String?): String? {
        if (href.isNullOrEmpty()) return null
        val path = runCatching { URLDecoder.decode(href.substringBefore('?'), "UTF-8") }.getOrDefault(href.substringBefore('?'))
        return path.substringAfterLast('.', "").lowercase().takeIf { it.isNotEmpty() }
    }

    fun ext(type: String?, href: String? = null): String? {
        val t = type?.let(::plain) ?: ""
        val urlExt = pathExt(href)
        types.firstOrNull { it.first == t }?.second?.let { mapped ->
            return if (mapped == "m4a" && urlExt == "m4b") "m4b" else mapped
        }
        if ((t.isEmpty() || t == "application/octet-stream" || t.startsWith("audio/")) && urlExt != null && (urlExt in extensions || urlExt in audio)) {
            return urlExt
        }
        return null
    }

    fun rank(type: String?, href: String? = null): Int? {
        val t = type?.let(::plain) ?: ""
        types.indexOfFirst { it.first == t }.takeIf { it >= 0 }?.let { return it }
        val urlExt = pathExt(href)
        if ((t.isEmpty() || t == "application/octet-stream" || t.startsWith("audio/")) && urlExt != null) {
            val normExt = if (urlExt == "markdown") "md" else urlExt
            return types.indexOfFirst { it.second == normExt }.takeIf { it >= 0 }
        }
        return null
    }
}

/** Talking to one library. */
class RemoteClient(private val source: RemoteSource, password: String? = null) {
    private val pass = password ?: source.password
    private val probePair = PinnedTls.probingClient(base, source.url, source.pinnedCert)
    private val observer = probePair.second
    private val http = probePair.first.newBuilder().authenticator(Login(source.user, pass)).build()

    /** A page of the catalogue: the start when no address is given. */
    suspend fun feed(url: String? = null): RemoteFeed = withContext(Dispatchers.IO) {
        val at = url ?: source.url
        when (source.kind) {
            RemoteSource.Kind.OPDS -> {
                val (feed, description) = OPDS.parse(fetch(request(at)), at)
                if (feed.search == null && description != null) feed.copy(search = runCatching { searchTemplate(description) }.getOrNull()) else feed
            }
            RemoteSource.Kind.WEBDAV -> {
                val body = """<?xml version="1.0" encoding="utf-8"?><d:propfind xmlns:d="DAV:"><d:prop><d:resourcetype/><d:getcontentlength/><d:displayname/></d:prop></d:propfind>"""
                val r = request(at).newBuilder().method("PROPFIND", body.toRequestBody("application/xml".toMediaType())).header("Depth", "1").build()
                DAV.parse(fetch(r), at)
            }
        }
    }

    /** 边下边听: whether a folder is a recording — audio files and no more folders — and its
     *  files in play order. */
    suspend fun probe(folder: String): List<app.yuyue.speech.ShareStream.FileRef>? {
        if (source.kind != RemoteSource.Kind.WEBDAV) return null
        val feed = runCatching { feed(folder) }.getOrNull() ?: return null
        val audio = feed.entries.mapNotNull { it.audiobook?.firstOrNull() }
        if (audio.isEmpty() || !feed.entries.all { it.isBook }) return null
        val collator = java.text.Collator.getInstance()
        return audio.sortedWith { a, b -> natural(a.name, b.name, collator) }
    }

    /** Names with numbers in them, 2 before 10. */
    private fun natural(a: String, b: String, collator: java.text.Collator): Int {
        val ra = Regex("""\d+|\D+""").findAll(a).map { it.value }.toList()
        val rb = Regex("""\d+|\D+""").findAll(b).map { it.value }.toList()
        for (i in 0 until minOf(ra.size, rb.size)) {
            val x = ra[i]; val y = rb[i]
            val c = if (x[0].isDigit() && y[0].isDigit()) x.trimStart('0').length.compareTo(y.trimStart('0').length).takeIf { it != 0 } ?: x.trimStart('0').compareTo(y.trimStart('0'))
                else collator.compare(x, y)
            if (c != 0) return c
        }
        return ra.size.compareTo(rb.size)
    }

    /** The search a catalogue offers, its words put in. */
    fun search(template: String, words: String): String =
        resolve(source.url, template.replace("{searchTerms}", URLEncoder.encode(words, "UTF-8").replace("+", "%20"))) ?: template

    /** An OpenSearch description, for the address its Atom search goes to. */
    private fun searchTemplate(url: String): String? {
        val text = String(fetch(request(url)))
        for (m in Regex("""<Url\b[^>]*>""").findAll(text)) {
            val tag = m.value
            if ("atom" !in tag) continue
            Regex("""template="([^"]+)"""").find(tag)?.let { return it.groupValues[1].replace("&amp;", "&") }
        }
        return null
    }

    suspend fun data(url: String): ByteArray = withContext(Dispatchers.IO) { fetch(request(url)) }

    /** The file, under a name that says what it is, in a folder of its own. */
    suspend fun download(e: RemoteEntry, folder: File, progress: (Float) -> Unit): File = withContext(Dispatchers.IO) {
        val url = e.book ?: throw RemoteError(t("已连接服务器，但此地址不是有效的 OPDS 书库"))
        val response = execute(request(url), slow)
        response.use { r ->
            val body = r.body ?: throw RemoteError(t("远程书库返回错误（%lld），请稍后重试", r.code))
            folder.mkdirs()
            val file = File(folder, Companion.name(e, url, e.type ?: r.header("Content-Type"), r.header("Content-Disposition")))
            val total = body.contentLength()
            var done = 0L
            var last = 0L
            body.byteStream().use { input ->
                file.outputStream().use { out ->
                    val buf = ByteArray(64 * 1024)
                    while (true) {
                        val n = input.read(buf)
                        if (n < 0) break
                        out.write(buf, 0, n)
                        done += n
                        if (total > 0 && System.currentTimeMillis() - last > 250) {
                            last = System.currentTimeMillis()
                            val f = done.toFloat() / total
                            withContext(Dispatchers.Main) { progress(f) }
                        }
                    }
                }
            }
            file
        }
    }

    /** Bytes `from` to `from + count` of a file (an HTTP range), for a recording's id before
     *  the file is here (边下边听). */
    suspend fun range(url: String, from: Long, count: Long): ByteArray = withContext(Dispatchers.IO) {
        if (count <= 0) return@withContext ByteArray(0)
        fetch(request(url).newBuilder().header("Range", "bytes=$from-${from + count - 1}").build())
    }

    /** A file of the share saved to `to`, `progress` hearing 0–1. */
    suspend fun save(url: String, to: File, progress: (Float) -> Unit): Unit = withContext(Dispatchers.IO) {
        execute(request(url), slow).use { r ->
            val body = r.body ?: throw RemoteError(t("远程书库返回错误（%lld），请稍后重试", r.code))
            val total = body.contentLength()
            var done = 0L
            to.parentFile?.mkdirs()
            body.byteStream().use { input ->
                to.outputStream().use { out ->
                    val buf = ByteArray(64 * 1024)
                    while (true) {
                        val n = input.read(buf)
                        if (n < 0) break
                        out.write(buf, 0, n)
                        done += n
                        if (total > 0) progress(done.toFloat() / total)
                    }
                }
            }
        }
    }

    private fun request(url: String): Request {
        var u = url
        // A library on https that links to its own pages over http (Gutenberg's search does).
        if (source.url.startsWith("https:") && u.startsWith("http:")) u = "https:" + u.removePrefix("http:")
        return Request.Builder().url(u).header("User-Agent", "Yuyue").header("Cache-Control", "no-cache").build()
    }

    private fun fetch(r: Request): ByteArray = execute(r, http).use { it.body?.bytes() ?: ByteArray(0) }

    private fun execute(r: Request, client: OkHttpClient): Response {
        val response = try {
            client.newCall(r).execute()
        } catch (e: IOException) {
            val sslKind = PinnedTls.classifySslFailure(e)
            if (sslKind != null) {
                val hostPort = PinnedTls.canonicalHostPort(source.url) ?: source.host
                val info = observer.observedLeaf?.let { PinnedTls.certInfo(it, hostPort, sslKind) }
                val msg = when (sslKind) {
                    CertFailureKind.EXPIRED -> t("服务器证书已过期")
                    CertFailureKind.NOT_YET_VALID -> t("服务器证书尚未生效")
                    CertFailureKind.HOSTNAME_MISMATCH -> t("服务器证书与地址 %@ 不匹配", source.host)
                    CertFailureKind.UNTRUSTED -> if (source.pinnedCert != null) {
                        t("服务器证书与之前信任的指纹不一致")
                    } else {
                        t("服务器证书不受系统信任")
                    }
                }
                throw RemoteTlsError(msg, info)
            }
            throw RemoteError(t("无法连接 %@，请检查地址是否正确以及设备是否在同一网络", source.host))
        }
        if (response.isSuccessful) return response
        val code = response.code
        val detail = PinnedTls.extractServerDetail(
            runCatching { response.body?.string() }.getOrNull(),
            response.header("Content-Type"),
        )
        response.close()
        throw RemoteError(when (code) {
            401, 403 -> t("已连接服务器，但用户名或密码有误")
            404 -> if (source.kind == RemoteSource.Kind.OPDS) t("已连接服务器，但此地址上没有书库。OPDS 地址一般以 /opds 结尾") else t("已连接服务器，但找不到该目录")
            405 -> if (source.kind == RemoteSource.Kind.WEBDAV) {
                t("此地址不是有效的 WebDAV 入口（HTTP 405）。请确认路径包含 /dav/（OpenList / AList 需填到具体网盘目录）")
            } else {
                t("远程书库返回错误（%lld），请稍后重试", code)
            }
            else -> if (!detail.isNullOrBlank()) t("远程书库返回错误（%lld）：%@", code, detail) else t("远程书库返回错误（%lld），请稍后重试", code)
        })
    }

    private val slow get() = http.newBuilder().readTimeout(10, TimeUnit.MINUTES).build()

    companion object {
        private val base = OkHttpClient.Builder().connectTimeout(20, TimeUnit.SECONDS).readTimeout(30, TimeUnit.SECONDS).build()

        fun resolve(base: String, href: String?): String? {
            if (href.isNullOrEmpty()) return null
            return runCatching { base.toHttpUrlOrNull()?.resolve(href)?.toString() }.getOrNull() ?: href
        }

        /** The book's own name with the ending its kind has. */
        internal fun name(e: RemoteEntry, url: String, type: String?, disposition: String?): String {
            val known = RemoteFormats.extensions + RemoteFormats.audio
            val suggested = disposition?.let { Regex("""filename\*?=(?:UTF-8'')?"?([^";]+)"?""").find(it)?.groupValues?.get(1) }?.let { URLDecoder.decode(it, "UTF-8") }
            for (c in listOfNotNull(suggested, URLDecoder.decode(url.substringBefore('?').substringAfterLast('/'), "UTF-8"))) {
                if (c.substringAfterLast('.', "").lowercase() in known) return c.replace('/', '-')
            }
            val ext = RemoteFormats.ext(type, url) ?: "epub"
            return e.title.replace('/', '-').take(100) + "." + ext
        }
    }

    /** Answers the server's request for a login — Basic or Digest, Calibre uses the latter — once:
     *  a second ask means the password is wrong, and the 401 says so. */
    private class Login(private val user: String, private val password: String) : Authenticator {
        override fun authenticate(route: Route?, response: Response): Request? {
            if (user.isEmpty() || response.priorResponse != null) return null
            val challenge = response.headers("WWW-Authenticate").firstOrNull { it.startsWith("Digest", true) }
            if (challenge == null) return response.request.newBuilder().header("Authorization", Credentials.basic(user, password)).build()
            val p = Regex("""(\w+)="?([^",]*)"?""").findAll(challenge.substringAfter(' ')).associate { it.groupValues[1].lowercase() to it.groupValues[2] }
            val realm = p["realm"] ?: ""
            val nonce = p["nonce"] ?: return null
            val uri = response.request.url.encodedPath + (response.request.url.encodedQuery?.let { "?$it" } ?: "")
            fun md5(s: String) = MessageDigest.getInstance("MD5").digest(s.toByteArray()).joinToString("") { "%02x".format(it) }
            val ha1 = md5("$user:$realm:$password")
            val ha2 = md5("${response.request.method}:$uri")
            val qop = p["qop"]?.split(',')?.map { it.trim() }?.firstOrNull { it == "auth" }
            val cnonce = UUID.randomUUID().toString().replace("-", "").take(16)
            val header = buildString {
                append("Digest username=\"$user\", realm=\"$realm\", nonce=\"$nonce\", uri=\"$uri\"")
                if (qop != null) append(", qop=auth, nc=00000001, cnonce=\"$cnonce\", response=\"${md5("$ha1:$nonce:00000001:$cnonce:auth:$ha2")}\"")
                else append(", response=\"${md5("$ha1:$nonce:$ha2")}\"")
                p["opaque"]?.let { append(", opaque=\"$it\"") }
                p["algorithm"]?.let { append(", algorithm=$it") }
            }
            return response.request.newBuilder().header("Authorization", header).build()
        }
    }
}

/** OPDS (Atom): the feed's entries, its next page and its search. */
internal object OPDS {
    fun parse(data: ByteArray, base: String): Pair<RemoteFeed, String?> {
        val p = Xml.newPullParser()
        p.setFeature(XmlPullParser.FEATURE_PROCESS_NAMESPACES, true)
        p.setInput(data.inputStream(), null)
        var sawFeed = false
        var title = ""
        var next: String? = null
        var search: String? = null
        var description: String? = null
        val entries = mutableListOf<RemoteEntry>()
        var inEntry = false
        var inAuthor = false
        var id = ""
        var entryTitle = ""
        val authors = mutableListOf<String>()
        val links = mutableListOf<Map<String, String>>()
        var text = StringBuilder()
        fun resolve(h: String?) = RemoteClient.resolve(base, h)
        try {
            while (p.next() != XmlPullParser.END_DOCUMENT) {
                when (p.eventType) {
                    XmlPullParser.START_TAG -> {
                        text = StringBuilder()
                        when (p.name) {
                            "feed" -> sawFeed = true
                            "entry" -> { inEntry = true; id = ""; entryTitle = ""; authors.clear(); links.clear() }
                            "author" -> inAuthor = true
                            "link" -> {
                                val a = (0 until p.attributeCount).associate { p.getAttributeName(it) to p.getAttributeValue(it) }
                                if (inEntry) links += a else {
                                    val rel = a["rel"] ?: ""
                                    val type = a["type"] ?: ""
                                    if (rel == "next") next = resolve(a["href"])
                                    if (rel == "search") {
                                        val href = a["href"]
                                        if ("atom" in type && href != null && "{searchTerms}" in href) {
                                            search = resolve(href.replace("{searchTerms}", "SEARCHTERMS"))?.replace("SEARCHTERMS", "{searchTerms}")
                                        } else if ("opensearchdescription" in type) description = resolve(href)
                                    }
                                }
                            }
                        }
                    }
                    XmlPullParser.TEXT -> text.append(p.text)
                    XmlPullParser.END_TAG -> {
                        val v = text.toString().trim()
                        when (p.name) {
                            "title" -> if (inEntry) entryTitle = v else if (title.isEmpty()) title = v
                            "id" -> if (inEntry) id = v
                            "name" -> if (inAuthor && inEntry && v.isNotEmpty()) authors += v
                            "author" -> inAuthor = false
                            "entry" -> {
                                inEntry = false
                                make(id, entryTitle, authors, links, t("、"), ::resolve)?.let { entries += it }
                            }
                        }
                        text = StringBuilder()
                    }
                }
            }
        } catch (e: Exception) {
            if (!sawFeed) throw RemoteError(t("已连接服务器，但此地址不是有效的 OPDS 书库"))
        }
        if (!sawFeed) throw RemoteError(t("已连接服务器，但此地址不是有效的 OPDS 书库"))
        return RemoteFeed(title, entries, next, search) to description
    }

    internal fun make(id0: String, title: String, authors: List<String>, links: List<Map<String, String>>, authorSep: String = "、", resolve: (String?) -> String?): RemoteEntry? {
        val id = id0.ifEmpty { links.firstOrNull()?.get("href") ?: title }
        val author = authors.take(2).joinToString(authorSep).ifEmpty { null }
        val cover = listOf("http://opds-spec.org/image/thumbnail", "http://opds-spec.org/thumbnail", "x-stanza-cover-image-thumbnail", "http://opds-spec.org/image", "http://opds-spec.org/cover")
            .firstNotNullOfOrNull { rel -> links.firstOrNull { it["rel"] == rel } }?.let { resolve(it["href"]) }
        val takes = links.filter { (it["rel"] ?: "").startsWith("http://opds-spec.org/acquisition") }
        if (takes.isNotEmpty()) {
            // The best kind the shelf can open; none of them, and it isn't shown.
            val best = takes.mapNotNull { l -> RemoteFormats.rank(l["type"], l["href"])?.let { l to it } }.minByOrNull { it.second }?.first ?: return null
            val url = resolve(best["href"]) ?: return null
            val type = best["type"]
            return RemoteEntry(id, title, author, book = url, type = type, size = best["length"]?.toLongOrNull(), cover = cover, format = RemoteFormats.ext(type, best["href"])?.uppercase())
        }
        val nav = links.firstOrNull { (it["type"] ?: "").let { t -> "atom+xml" in t || "opds" in t } } ?: links.firstOrNull() ?: return null
        return RemoteEntry(id, title, folder = resolve(nav["href"]) ?: return null)
    }
}

/** WebDAV: a folder's folders, then the books in it. */
private object DAV {
    fun parse(data: ByteArray, base: String): RemoteFeed {
        val p = Xml.newPullParser()
        p.setFeature(XmlPullParser.FEATURE_PROCESS_NAMESPACES, true)
        p.setInput(data.inputStream(), null)
        val out = mutableListOf<RemoteEntry>()
        var href = ""
        var name = ""
        var size: Long? = null
        var folder = false
        var text = StringBuilder()
        val basePath = runCatching { URI(base).path.trim('/') }.getOrDefault("")
        while (p.next() != XmlPullParser.END_DOCUMENT) {
            when (p.eventType) {
                XmlPullParser.START_TAG -> {
                    text = StringBuilder()
                    when (p.name) {
                        "response" -> { href = ""; name = ""; size = null; folder = false }
                        "collection" -> folder = true
                    }
                }
                XmlPullParser.TEXT -> text.append(p.text)
                XmlPullParser.END_TAG -> {
                    val v = text.toString().trim()
                    when (p.name) {
                        "href" -> href = v
                        "displayname" -> name = v
                        "getcontentlength" -> size = v.toLongOrNull()
                        "response" -> {
                            val url = RemoteClient.resolve(base, href) ?: continue
                            // The folder itself comes first in the answer.
                            if (runCatching { URI(url).path.trim('/') }.getOrDefault("") == basePath) continue
                            val file = URLDecoder.decode(url.trimEnd('/').substringAfterLast('/').replace("+", "%2B"), "UTF-8")
                            if (file.startsWith(".")) continue
                            if (folder) out += RemoteEntry(url, name.ifEmpty { file }, folder = url)
                            else {
                                val ext = file.substringAfterLast('.', "").lowercase()
                                if (ext in RemoteFormats.extensions) out += RemoteEntry(url, file.substringBeforeLast('.'), book = url, size = size, format = ext.uppercase())
                                // A recording's file: an 有声书 of one file (a folder of them is found by `probe`).
                                else if (ext in RemoteFormats.audio) out += RemoteEntry(url, file.substringBeforeLast('.'), book = url, type = "audio", size = size, format = ext.uppercase(),
                                    audiobook = listOf(app.yuyue.speech.ShareStream.FileRef(file, url, size ?: 0)))
                            }
                        }
                    }
                    text = StringBuilder()
                }
            }
        }
        val collator = java.text.Collator.getInstance()
        val folders = out.filter { !it.isBook }.sortedWith { a, b -> collator.compare(a.title, b.title) }
        val books = out.filter { it.isBook }.sortedWith { a, b -> collator.compare(a.title, b.title) }
        return RemoteFeed(URLDecoder.decode(base.trimEnd('/').substringAfterLast('/'), "UTF-8"), folders + books)
    }
}
