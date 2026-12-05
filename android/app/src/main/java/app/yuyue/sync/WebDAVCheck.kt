package app.yuyue.sync

import app.yuyue.library.Library
import app.yuyue.t
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import okhttp3.Credentials
import okhttp3.MediaType.Companion.toMediaType
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.RequestBody
import okhttp3.RequestBody.Companion.toRequestBody
import java.net.ConnectException
import java.net.SocketTimeoutException
import java.net.URI
import java.net.URLEncoder
import java.net.UnknownHostException
import java.util.Calendar
import java.util.UUID
import java.util.concurrent.TimeUnit

enum class WebDAVMethod {
    OPTIONS,
    PROPFIND,
    MKCOL,
    GET,
    PUT,
    DELETE,
}

/**
 * 4-step WebDAV diagnostic matching Apple's `WebDAVCheck.swift` and Windows' `WebDavCheckService.cs`:
 * 1) Reachability (`OPTIONS`)
 * 2) Encryption & TLS certificate (warns on plain `http://`, exposes SHA-256 TOFU confirmation on untrusted HTTPS)
 * 3) WebDAV endpoint & credentials (`PROPFIND Depth: 0`)
 * 4) Folder creation & write/delete probe (`MKCOL` + `405` disambiguation via `PROPFIND Depth: 0` + `PUT` + `DELETE`)
 */
data class WebDAVCheck(
    val steps: List<Step> = defaultSteps(),
    val fixAfter: Int? = null,
    val fix: Fix? = null,
    val finishedMs: Long? = null,
    val tookMs: Long = 0L,
) {
    enum class Mark { OK, WARN, BAD, UNTESTED, RUNNING }

    data class Step(
        val id: Int,
        val title: String,
        val note: String = "",
        val mark: Mark = Mark.UNTESTED,
        val code: Boolean = false,
    )

    data class Fix(
        val headline: String,
        val before: String,
        val path: String? = null,
        val after: String = "",
        val link: String? = null,
        val url: String? = null,
        val serverDetail: String? = null,
        val untrustedCert: CertInfo? = null,
    )

    val passed: Boolean
        get() = finishedMs != null && steps.none { it.mark == Mark.BAD }

    val failed: Boolean
        get() = steps.any { it.mark == Mark.BAD }

    val summary: String
        get() {
            if (finishedMs == null) return t("正在检查…")
            val seconds = String.format(java.util.Locale.US, "%.1f", tookMs / 1000.0)
            return t("刚刚 · 用了 %@ 秒", seconds)
        }

    companion object {
        private val probeBaseHttp = OkHttpClient.Builder()
            .connectTimeout(15, TimeUnit.SECONDS)
            .readTimeout(20, TimeUnit.SECONDS)
            .writeTimeout(20, TimeUnit.SECONDS)
            .build()

        private fun defaultSteps(): List<Step> = listOf(
            Step(0, t("能连上服务器")),
            Step(1, t("证书有效")),
            Step(2, t("账号和密码对")),
            Step(3, t("文件夹能读写")),
        )

        private fun enc(s: String) = URLEncoder.encode(s, "UTF-8").replace("+", "%20")

        suspend fun run(
            account: Sync.WebDAVAccount,
            update: (WebDAVCheck) -> Unit = {},
        ): WebDAVCheck {
            var state = WebDAVCheck()
            val startedNs = System.nanoTime()

            fun elapsedMs(fromNs: Long): Long = ((System.nanoTime() - fromNs) / 1_000_000L).coerceAtLeast(1L)

            fun emit(next: WebDAVCheck) {
                state = next
                update(next)
            }

            fun done(cur: WebDAVCheck): WebDAVCheck {
                val finished = cur.copy(
                    finishedMs = System.currentTimeMillis(),
                    tookMs = elapsedMs(startedNs),
                )
                emit(finished)
                return finished
            }

            fun stop(
                at: Int,
                title: String,
                note: String,
                code: Boolean = false,
                fix: Fix,
            ): WebDAVCheck {
                val updated = state.steps.mapIndexed { i, step ->
                    when {
                        i == at -> step.copy(title = title, note = note, mark = Mark.BAD, code = code)
                        i > at -> step.copy(
                            note = when (at) {
                                0 -> t("没测，要先连上")
                                2 -> t("没测，要先登录")
                                else -> t("没测")
                            },
                            mark = Mark.UNTESTED,
                        )
                        else -> step
                    }
                }
                return done(state.copy(steps = updated, fixAfter = at, fix = fix))
            }

            val trimmedUrl = account.url.trim()
            val normalizedUrl = if (trimmedUrl.endsWith("/")) trimmedUrl else "$trimmedUrl/"
            val uri = runCatching { URI(normalizedUrl) }.getOrNull()
            val scheme = uri?.scheme?.lowercase()
            val host = uri?.host?.takeIf { it.isNotEmpty() }
            if (uri == null || (scheme != "http" && scheme != "https") || host == null) {
                return stop(
                    at = 0,
                    title = t("地址格式不对"),
                    note = "",
                    fix = Fix(
                        headline = t("请填写完整的 http:// 或 https:// 地址。"),
                        before = t("坚果云填 "),
                        path = "https://dav.jianguoyun.com/dav/",
                        after = t("；OpenList / AList 填到具体网盘路径，如 http://地址:5244/dav/百度网盘/。"),
                    ),
                )
            }

            val hostPort = PinnedTls.canonicalHostPort(normalizedUrl) ?: host
            val jianguo = host.contains("jianguoyun", ignoreCase = true)
            val baseNoSlash = normalizedUrl.trimEnd('/')
            val segments = account.folder.split('/').filter { it.isNotEmpty() }
            val dirUrl = if (segments.isEmpty()) "$baseNoSlash/" else "$baseNoSlash/${segments.joinToString("/") { enc(it) }}/"

            val (client, observer) = PinnedTls.probingClient(probeBaseHttp, normalizedUrl, account.pinnedCert)

            fun req(url: String, method: String, body: RequestBody? = null, includeAuth: Boolean = true): Request {
                val b = Request.Builder()
                    .url(url)
                    .method(method, body)
                    .header("Cache-Control", "no-cache")
                if (includeAuth && account.user.isNotEmpty()) {
                    b.header("Authorization", Credentials.basic(account.user, account.password))
                }
                return b.build()
            }

            // Step 0 & 1: Reachability + TLS certificate
            emit(state.copy(steps = state.steps.mapIndexed { i, s -> if (i == 0) s.copy(mark = Mark.RUNNING) else s }))
            val t0 = System.nanoTime()
            try {
                withContext(Dispatchers.IO) {
                    client.newCall(req(normalizedUrl, "OPTIONS", includeAuth = false)).execute().close()
                }
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                val sslKind = PinnedTls.classifySslFailure(e)
                if (sslKind != null) {
                    val reachMs = elapsedMs(t0)
                    state = state.copy(
                        steps = state.steps.mapIndexed { i, s ->
                            if (i == 0) s.copy(mark = Mark.OK, note = "$reachMs ms") else s
                        },
                    )
                    val leafInfo = observer.observedLeaf?.let { PinnedTls.certInfo(it, hostPort, sslKind) }
                    val hadPinForHost = account.pinnedCert?.hostPort?.equals(hostPort, ignoreCase = true) == true
                    val (stepTitle, stepNote) = when (sslKind) {
                        CertFailureKind.EXPIRED -> t("证书已经过期") to t("已过期")
                        CertFailureKind.NOT_YET_VALID -> t("证书还没生效") to t("未生效")
                        CertFailureKind.HOSTNAME_MISMATCH -> t("证书域名不匹配") to host
                        CertFailureKind.UNTRUSTED -> if (hadPinForHost) {
                            t("服务器证书已变更") to t("指纹不一致")
                        } else {
                            t("证书不受信任") to t("自签名或未知机构")
                        }
                    }
                    val headline = if (hadPinForHost) {
                        t("这台服务器的证书和之前信任的不一致。")
                    } else {
                        t("此服务器的 HTTPS 证书不受系统信任。")
                    }
                    val before = if (leafInfo != null) {
                        t("若这是你自己部署的内网服务，核对下方 SHA-256 指纹后，可以仅对 %@ 信任这张证书；以后证书更换时会再次拦截确认。", hostPort)
                    } else {
                        t("自建服务建议配置受信任证书（如 Let's Encrypt），或在局域网使用 http:// 地址。")
                    }
                    return stop(
                        at = 1,
                        title = stepTitle,
                        note = stepNote,
                        fix = Fix(
                            headline = headline,
                            before = before,
                            untrustedCert = leafInfo,
                        ),
                    )
                }

                val (title, note, headline) = when (e) {
                    is UnknownHostException -> Triple(t("找不到这个服务器"), host, t("看看地址拼写和网络连接。"))
                    is SocketTimeoutException -> Triple(t("连不上服务器"), t("超时"), t("服务器没有响应，检查地址、端口和防火墙。"))
                    is ConnectException -> Triple(t("连不上服务器"), t("连接被拒绝"), t("看看服务是否已启动，地址和端口对不对。"))
                    else -> Triple(t("连不上服务器"), "", t("看看地址对不对。"))
                }
                return stop(
                    at = 0,
                    title = title,
                    note = note,
                    fix = Fix(
                        headline = headline,
                        before = t("坚果云填 "),
                        path = "https://dav.jianguoyun.com/dav/",
                        after = t("；局域网服务支持 http://（如 OpenList 填 http://地址:5244/dav/网盘名/），出门在外要用外网能到的地址。"),
                        serverDetail = if (e !is UnknownHostException && e !is SocketTimeoutException && e !is ConnectException) {
                            Library.message(e)
                        } else {
                            null
                        },
                    ),
                )
            }

            val reachMs = elapsedMs(t0)
            val step1 = if (scheme == "http") {
                Step(
                    id = 1,
                    title = t("未加密（http）"),
                    note = t("局域网可用 · 明文传输"),
                    mark = Mark.WARN,
                )
            } else if (observer.matchedPin) {
                Step(
                    id = 1,
                    title = t("已信任自定义证书"),
                    note = observer.observedLeaf?.let { PinnedTls.shortFingerprint(PinnedTls.sha256Hex(it)) } ?: t("已钉扎"),
                    mark = Mark.OK,
                    code = true,
                )
            } else {
                val expiry = observer.observedLeaf?.notAfter?.let { date ->
                    val cal = Calendar.getInstance().apply { time = date }
                    t("到 %lld 年 %lld 月", cal.get(Calendar.YEAR).toLong(), (cal.get(Calendar.MONTH) + 1).toLong())
                } ?: t("已验证")
                Step(id = 1, title = t("证书有效"), note = expiry, mark = Mark.OK)
            }

            emit(
                state.copy(
                    steps = listOf(
                        state.steps[0].copy(mark = Mark.OK, note = "$reachMs ms"),
                        step1,
                        state.steps[2].copy(mark = Mark.RUNNING),
                        state.steps[3],
                    ),
                ),
            )

            // Step 2: PROPFIND Depth: 0 on base URL (checks credentials AND that URL is a WebDAV endpoint)
            val propBody = """<?xml version="1.0" encoding="utf-8"?><d:propfind xmlns:d="DAV:"><d:prop><d:resourcetype/></d:prop></d:propfind>"""
                .toRequestBody("application/xml".toMediaType())
            val (propCode, propDetail) = try {
                withContext(Dispatchers.IO) {
                    val r = req(normalizedUrl, "PROPFIND", propBody).newBuilder().header("Depth", "0").build()
                    client.newCall(r).execute().use { resp ->
                        val detail = if (resp.code !in 200..299) {
                            PinnedTls.extractServerDetail(runCatching { resp.body?.string() }.getOrNull(), resp.header("Content-Type"))
                        } else {
                            null
                        }
                        resp.code to detail
                    }
                }
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                return stop(
                    at = 2,
                    title = t("登录时断了"),
                    note = Sync.message(e),
                    fix = Fix(headline = t("网络不稳，再试一次。"), before = ""),
                )
            }

            when (propCode) {
                in 200..299 -> {
                    emit(
                        state.copy(
                            steps = state.steps.mapIndexed { i, s ->
                                when (i) {
                                    2 -> s.copy(mark = Mark.OK, note = account.user.ifEmpty { t("匿名") })
                                    3 -> s.copy(mark = Mark.RUNNING)
                                    else -> s
                                }
                            },
                        ),
                    )
                }
                401, 403 -> {
                    val fix = if (jianguo) {
                        Fix(
                            headline = t("坚果云要用应用密码，不是登录密码。"),
                            before = t("在网页版打开 "),
                            path = t("账户信息 › 安全选项 › 第三方应用管理"),
                            after = t("，添加一个应用，把生成的密码粘贴到上面。"),
                            link = t("打开坚果云网页版"),
                            url = "https://www.jianguoyun.com/d/account#safe",
                        )
                    } else {
                        Fix(
                            headline = t("再核对一遍账号、密码和权限。"),
                            before = t("开了两步验证的服务（Nextcloud、群晖）要建"),
                            path = t("应用密码"),
                            after = t("；OpenList / AList 需在后台给该账号勾选「WebDAV 读取」和「WebDAV 管理」。"),
                            serverDetail = propDetail,
                        )
                    }
                    return stop(at = 2, title = t("账号或密码不对"), note = "HTTP $propCode", code = true, fix = fix)
                }
                404, 405 -> {
                    return stop(
                        at = 2,
                        title = t("这个地址不是 WebDAV 入口"),
                        note = "PROPFIND $propCode",
                        code = true,
                        fix = Fix(
                            headline = t("地址最后那段多半不对，或服务器拦截了 WebDAV 请求。"),
                            before = t("坚果云填 …/dav/；OpenList / AList 填 "),
                            path = t("…/dav/网盘挂载名/"),
                            after = t("（不能直接填网页首页）；Nextcloud 填 …/remote.php/dav/files/账号/；若有 Nginx/宝塔反代，请放行 PROPFIND / MKCOL / PUT。"),
                            serverDetail = propDetail,
                        ),
                    )
                }
                else -> {
                    return stop(
                        at = 2,
                        title = t("服务器回了 %lld", propCode),
                        note = "HTTP $propCode",
                        code = true,
                        fix = Fix(
                            headline = t("服务器那边出了问题。"),
                            before = t("过一会儿再试；一直这样的话，看看服务器的日志。"),
                            serverDetail = propDetail,
                        ),
                    )
                }
            }

            // Step 3: Folder creation (MKCOL) + 405 disambiguation + write/delete probe (PUT + DELETE)
            try {
                var sawFinalMkcol405 = false
                var mkcolDetail: String? = null
                if (segments.isNotEmpty()) {
                    var current = baseNoSlash
                    for ((index, seg) in segments.withIndex()) {
                        current = "$current/${enc(seg)}"
                        val isLast = index == segments.lastIndex
                        val (mkCode, detail) = withContext(Dispatchers.IO) {
                            client.newCall(req("$current/", "MKCOL")).execute().use { resp ->
                                val d = if (resp.code !in 200..299) {
                                    PinnedTls.extractServerDetail(runCatching { resp.body?.string() }.getOrNull(), resp.header("Content-Type"))
                                } else {
                                    null
                                }
                                resp.code to d
                            }
                        }
                        when {
                            mkCode in 200..299 -> Unit
                            mkCode == 405 -> {
                                if (isLast) {
                                    sawFinalMkcol405 = true
                                    mkcolDetail = detail
                                }
                            }
                            !isLast && (mkCode == 301 || mkCode == 403) -> Unit
                            mkCode == 507 -> return stop(
                                at = 3,
                                title = t("网盘满了"),
                                note = "HTTP 507",
                                code = true,
                                fix = Fix(
                                    headline = t("腾出点空间再试。"),
                                    before = t("语阅只放几个很小的同步文件，有几百 KB 就够。"),
                                ),
                            )
                            mkCode == 409 -> return stop(
                                at = 3,
                                title = t("上级目录不存在"),
                                note = "MKCOL 409",
                                code = true,
                                fix = Fix(
                                    headline = t("无法逐级创建这个文件夹路径。"),
                                    before = t("先在网盘里建好上级目录，或者把“文件夹”改成单层名字（如 yuyue）。"),
                                    serverDetail = detail,
                                ),
                            )
                            mkCode == 401 || mkCode == 403 -> return stop(
                                at = 3,
                                title = t("没有创建文件夹的权限"),
                                note = "MKCOL $mkCode",
                                code = true,
                                fix = Fix(
                                    headline = t("这个账号不能在这里新建文件夹。"),
                                    before = t("在网盘或 OpenList / AList 后台给该账号开启「WebDAV 管理」和创建目录权限，或者先手动建好目标目录。"),
                                    serverDetail = detail,
                                ),
                            )
                            else -> return stop(
                                at = 3,
                                title = t("无法创建同步文件夹"),
                                note = "MKCOL $mkCode",
                                code = true,
                                fix = Fix(
                                    headline = t("服务器拒绝创建文件夹（HTTP %lld）。", mkCode),
                                    before = t("检查地址是否指向可写目录，以及服务端日志。"),
                                    serverDetail = detail,
                                ),
                            )
                        }
                    }
                }

                // RFC 4918: MKCOL 405 is ambiguous ("already exists" vs "MKCOL not allowed on this path").
                // Confirm the target directory genuinely exists via PROPFIND Depth: 0.
                if (sawFinalMkcol405) {
                    val (dirCode, dirDetail) = withContext(Dispatchers.IO) {
                        val r = req(dirUrl, "PROPFIND", propBody).newBuilder().header("Depth", "0").build()
                        client.newCall(r).execute().use { resp ->
                            val d = if (resp.code !in 200..299) {
                                PinnedTls.extractServerDetail(runCatching { resp.body?.string() }.getOrNull(), resp.header("Content-Type"))
                            } else {
                                null
                            }
                            resp.code to d
                        }
                    }
                    if (dirCode !in 200..299) {
                        return stop(
                            at = 3,
                            title = t("无法创建同步文件夹"),
                            note = "MKCOL 405",
                            code = true,
                            fix = Fix(
                                headline = t("服务器拒绝在此路径创建文件夹（HTTP 405）。"),
                                before = t("若使用 OpenList / AList，不能直接建在虚拟根目录 /dav/ 下，请把地址填到已挂载的具体网盘目录（如 "),
                                path = t("…/dav/百度网盘/"),
                                after = t("），并在后台给账号开启「WebDAV 管理」和「创建目录」权限。"),
                                serverDetail = mkcolDetail ?: dirDetail,
                            ),
                        )
                    }
                }

                // Write & clean up a tiny probe file
                val probeName = ".yuyue-check-${UUID.randomUUID().toString().take(8)}"
                val probeUrl = dirUrl + enc(probeName)
                val (putCode, putDetail) = withContext(Dispatchers.IO) {
                    val body = "ok".toByteArray().toRequestBody("application/octet-stream".toMediaType())
                    client.newCall(req(probeUrl, "PUT", body)).execute().use { resp ->
                        val d = if (resp.code !in 200..299) {
                            PinnedTls.extractServerDetail(runCatching { resp.body?.string() }.getOrNull(), resp.header("Content-Type"))
                        } else {
                            null
                        }
                        resp.code to d
                    }
                }
                if (putCode !in 200..299) {
                    return when (putCode) {
                        507 -> stop(
                            at = 3,
                            title = t("网盘满了"),
                            note = "HTTP 507",
                            code = true,
                            fix = Fix(
                                headline = t("腾出点空间再试。"),
                                before = t("语阅只放几个很小的同步文件，有几百 KB 就够。"),
                            ),
                        )
                        405 -> stop(
                            at = 3,
                            title = t("无法写入文件"),
                            note = "PUT 405",
                            code = true,
                            fix = Fix(
                                headline = t("服务器拒绝向此目录写入文件（HTTP 405）。"),
                                before = t("若用 OpenList / AList：① 地址需指向具体挂载的网盘子目录（不能直接写进 "),
                                path = "/dav/",
                                after = t(" 虚拟根目录）；② 后台账号需开启「WebDAV 管理」和上传权限；③ 若后端为百度网盘等网盘，查看 OpenList 日志确认是否底层写入失败；④ 若有反代，请放行 PUT。"),
                                serverDetail = putDetail,
                            ),
                        )
                        401, 403 -> stop(
                            at = 3,
                            title = t("文件夹没有写入权限"),
                            note = "PUT $putCode",
                            code = true,
                            fix = Fix(
                                headline = t("这个账号对这个文件夹没有写的权限。"),
                                before = t("换一个能写的文件夹，或在网盘 / OpenList 后台给这个账号开启写入与「WebDAV 管理」权限。"),
                                serverDetail = putDetail,
                            ),
                        )
                        else -> stop(
                            at = 3,
                            title = t("文件夹写不进去"),
                            note = "PUT $putCode",
                            code = true,
                            fix = Fix(
                                headline = t("写入测试文件失败（HTTP %lld）。", putCode),
                                before = t("检查目标目录是否可写，或查看服务器日志排查原因。"),
                                serverDetail = putDetail,
                            ),
                        )
                    }
                }

                // Best-effort cleanup of probe file
                withContext(Dispatchers.IO) {
                    runCatching { client.newCall(req(probeUrl, "DELETE")).execute().close() }
                }
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                return stop(
                    at = 3,
                    title = t("文件夹写不进去"),
                    note = Sync.message(e),
                    fix = Fix(headline = t("网络不稳，再试一次。"), before = ""),
                )
            }

            val folderNote = "/" + segments.joinToString("/")
            return done(
                state.copy(
                    steps = state.steps.mapIndexed { i, s ->
                        if (i == 3) s.copy(mark = Mark.OK, note = folderNote) else s
                    },
                ),
            )
        }
    }
}
