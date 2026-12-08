package app.yuyue.shelf

import android.graphics.BitmapFactory
import android.text.format.Formatter
import androidx.activity.compose.BackHandler
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.combinedClickable
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.verticalScroll
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.Icon
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.Text
import androidx.compose.material3.rememberModalBottomSheetState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateListOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import app.yuyue.design.ButtonKind
import app.yuyue.design.YYSheetDragHandle
import app.yuyue.design.ButtonSize
import app.yuyue.design.Icons
import app.yuyue.design.YY
import app.yuyue.design.YYButton
import app.yuyue.design.YYField
import app.yuyue.design.YYGroup
import app.yuyue.design.YYNote
import app.yuyue.design.YYPage
import app.yuyue.design.YYRow
import app.yuyue.design.YYSegments
import app.yuyue.design.yyCard
import app.yuyue.library.Library
import app.yuyue.library.RemoteClient
import app.yuyue.library.RemoteEntry
import app.yuyue.library.RemoteFeed
import app.yuyue.library.RemoteSource
import app.yuyue.library.RemoteTlsError
import app.yuyue.me.Secret
import app.yuyue.me.SubPage
import app.yuyue.me.UntrustedCertCard
import app.yuyue.sync.CertInfo
import app.yuyue.sync.PinnedTls
import app.yuyue.t
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

/** 远程书库 from 导入: straight into the one library when there is only one, else the list. */
@Composable
fun RemotePage(library: Library, back: () -> Unit) {
    var open by remember { mutableStateOf<RemoteSource?>(null) }
    val only = library.sources.all.singleOrNull()
    val source = open ?: only
    if (source != null) {
        RemoteBrowser(library, source) { if (open != null && only == null) open = null else back() }
    } else {
        SubPage(t("书库来源"), back) { SourcesList(library) { open = it } }
    }
}

/** 我的 › 书库来源: the list, and a library opened from it. */
@Composable
fun SourcesHome(library: Library, back: () -> Unit) {
    var open by remember { mutableStateOf<RemoteSource?>(null) }
    val o = open
    if (o != null) RemoteBrowser(library, o) { open = null } else SubPage(t("书库来源"), back) { SourcesList(library) { open = it } }
}

/** 书库来源: the libraries filled in, 添加书库, and a long press to change or remove one. */
@OptIn(androidx.compose.foundation.ExperimentalFoundationApi::class)
@Composable
fun SourcesList(library: Library, open: (RemoteSource) -> Unit) {
    var editing by remember { mutableStateOf<RemoteSource?>(null) }
    var adding by remember { mutableStateOf(false) }
    var menuFor by remember { mutableStateOf<String?>(null) }
    var asking by remember { mutableStateOf<app.yuyue.me.Confirm?>(null) }
    app.yuyue.me.ConfirmHost(asking) { asking = null }
    YYPage {
        Spacer(Modifier.height(YY.s(10)))
        if (library.sources.all.isNotEmpty()) {
            YYGroup {
                for (s in library.sources.all) row {
                    Box {
                        Row(
                            Modifier.fillMaxWidth().heightIn(min = YY.s(44)).combinedClickable(onClick = { open(s) }, onLongClick = { menuFor = s.id }),
                            verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(YY.s(10)),
                        ) {
                            Icon(Icons.server, null, tint = YY.c.t2, modifier = Modifier.size(YY.s(15)))
                            Column(Modifier.weight(1f)) {
                                Text(s.name, style = YY.font(11.5f, FontWeight.SemiBold), color = YY.c.t1, maxLines = 1)
                                Text(s.line, style = YY.font(10f), color = YY.c.t3, maxLines = 1)
                            }
                            Icon(Icons.chevronRight, null, tint = YY.c.t3, modifier = Modifier.size(YY.s(11)))
                        }
                        DropdownMenu(menuFor == s.id, { menuFor = null }, containerColor = YY.c.card) {
                            Item(t("修改"), Icons.edit) { menuFor = null; editing = s }
                            Item(t("删除"), Icons.delete, danger = true) {
                                menuFor = null
                                asking = app.yuyue.me.Confirm(t("删除“%@”？", s.name), t("只删这个来源的地址和登录信息，已经下载到书架的书不受影响。"), t("删除")) { library.sources.remove(s) }
                            }
                        }
                    }
                }
            }
            Spacer(Modifier.height(YY.s(10)))
        }
        YYGroup { row { YYRow(t("添加书库"), Icons.add, chevron = true) { adding = true } } }
        YYNote(t("Calibre、Kavita、Komga 用 OPDS；坚果云、群晖、NAS 用 WebDAV。一次填好，以后在导入里直接翻。"))
    }
    if (adding || editing != null) SourceForm(library, editing) { adding = false; editing = null }
}

/** 添加书库: the kind, a name, the address and a login; 连接并保存 checks it first. */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun SourceForm(library: Library, source: RemoteSource?, dismiss: () -> Unit) {
    var kind by remember { mutableStateOf(source?.kind ?: RemoteSource.Kind.OPDS) }
    var name by remember { mutableStateOf(source?.name ?: "") }
    var address by remember { mutableStateOf(source?.url ?: "") }
    var user by remember { mutableStateOf(source?.user ?: "") }
    var password by remember { mutableStateOf(source?.password ?: "") }
    var trustedCertSha256 by remember { mutableStateOf(source?.trustedCertSha256 ?: "") }
    var trustedCertHost by remember { mutableStateOf(source?.trustedCertHost ?: "") }
    var checking by remember { mutableStateOf(false) }
    var problem by remember { mutableStateOf<String?>(null) }
    var untrustedCert by remember { mutableStateOf<CertInfo?>(null) }
    // An in-flight connection may finish after the user has started editing a different address.
    var revision by remember { mutableIntStateOf(0) }
    fun changed() {
        revision++
        problem = null
        untrustedCert = null
    }
    val scope = rememberCoroutineScope()

    val normalizedAddressPreview = address.trim().let { if ("://" in it) it else "http://$it" }
    val activePin = PinnedTls.pinnedCert(trustedCertHost, trustedCertSha256)?.takeIf { pin ->
        normalizedAddressPreview.startsWith("https://", ignoreCase = true) &&
            PinnedTls.canonicalHostPort(normalizedAddressPreview)?.equals(pin.hostPort, ignoreCase = true) == true
    }

    fun submit(overrideSha256: String? = null, overrideHostPort: String? = null) {
        var text = address.trim()
        if ("://" !in text) text = "http://$text"
        if (kind == RemoteSource.Kind.WEBDAV && !text.endsWith("/")) text += "/"
        val host = runCatching { java.net.URI(text).host }.getOrNull()
        if (host == null) {
            problem = t("地址不对，像这样：http://192.168.1.8:8080/opds")
            return
        }
        val hostPort = PinnedTls.canonicalHostPort(text)
        val sha = overrideSha256 ?: (activePin?.sha256 ?: "")
        val pinnedHost = overrideHostPort ?: (activePin?.hostPort ?: "")
        val validPin = PinnedTls.pinnedCert(pinnedHost, sha)?.takeIf {
            text.startsWith("https://", ignoreCase = true) && hostPort != null && it.hostPort.equals(hostPort, ignoreCase = true)
        }
        val made = (source ?: RemoteSource(name = "", kind = kind, url = text)).copy(
            kind = kind,
            url = text,
            user = user.trim(),
            name = name.trim().ifEmpty { host },
            trustedCertSha256 = validPin?.sha256 ?: "",
            trustedCertHost = validPin?.hostPort ?: "",
        )
        val requestedRevision = revision
        val requestedPassword = password
        checking = true
        problem = null
        untrustedCert = null
        scope.launch {
            try {
                RemoteClient(made, requestedPassword).feed()
                if (revision == requestedRevision) {
                    library.sources.save(made, requestedPassword)
                    dismiss()
                }
            } catch (e: CancellationException) {
                throw e
            } catch (e: RemoteTlsError) {
                if (revision == requestedRevision) {
                    problem = e.message
                    untrustedCert = e.cert
                }
            } catch (e: Exception) {
                if (revision == requestedRevision) problem = e.message
            } finally {
                checking = false
            }
        }
    }

    ModalBottomSheet(dismiss, sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true), containerColor = YY.c.bg, dragHandle = { YYSheetDragHandle() }) {
        Column(Modifier.verticalScroll(rememberScrollState()).padding(horizontal = 16.dp).padding(bottom = 28.dp)) {
            Text(if (source == null) t("添加书库") else t("修改书库"), style = YY.font(14f, FontWeight.Bold), color = YY.c.t1, modifier = Modifier.padding(start = 4.dp, bottom = 10.dp))
            YYSegments(listOf(RemoteSource.Kind.OPDS to "OPDS", RemoteSource.Kind.WEBDAV to "WebDAV"), kind, { if (kind != it) changed(); kind = it }, modifier = Modifier.fillMaxWidth())
            Spacer(Modifier.height(12.dp))
            YYGroup {
                row { YYField(t("名称"), 50f) { Field(name, if (kind == RemoteSource.Kind.OPDS) t("家里的 Calibre") else t("坚果云")) { if (name != it) changed(); name = it } } }
                row {
                    YYField(t("地址"), 50f) {
                        Field(address, if (kind == RemoteSource.Kind.OPDS) "http://192.168.1.8:8080/opds" else "https://dav.jianguoyun.com/dav/") { next ->
                            if (address != next) {
                                changed()
                                val nextNorm = next.trim().let { if ("://" in it) it else "http://$it" }
                                val nextHostPort = PinnedTls.canonicalHostPort(nextNorm)
                                if (trustedCertHost.isNotEmpty() && !trustedCertHost.equals(nextHostPort, ignoreCase = true)) {
                                    trustedCertSha256 = ""
                                    trustedCertHost = ""
                                }
                            }
                            address = next
                        }
                    }
                }
                row { YYField(t("用户名"), 50f) { Field(user, t("没有就空着")) { if (user != it) changed(); user = it } } }
                row { YYField(t("密码"), 50f) { Secret(password, if (kind == RemoteSource.Kind.WEBDAV) t("坚果云填应用密码") else t("没有就空着")) { if (password != it) changed(); password = it } } }
                if (activePin != null) {
                    row {
                        Row(
                            Modifier.fillMaxWidth().padding(vertical = YY.s(8)),
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(YY.s(8)),
                        ) {
                            Icon(Icons.shieldCheck, null, tint = YY.c.ok, modifier = Modifier.size(YY.s(14)))
                            Column(Modifier.weight(1f)) {
                                Text(t("已信任自定义证书"), style = YY.font(11f, FontWeight.Medium), color = YY.c.t1)
                                Text(
                                    activePin.shortFingerprint,
                                    style = YY.font(9.5f).copy(fontFamily = androidx.compose.ui.text.font.FontFamily.Monospace),
                                    color = YY.c.t3,
                                    maxLines = 1,
                                    overflow = TextOverflow.Ellipsis,
                                )
                            }
                            YYButton(t("移除"), ButtonKind.Plain, ButtonSize.Small) {
                                trustedCertSha256 = ""
                                trustedCertHost = ""
                                changed()
                            }
                        }
                    }
                }
            }
            YYNote(
                problem ?: if (kind == RemoteSource.Kind.OPDS) t("Calibre：http://电脑地址:8080/opds\nKavita：设置里的 OPDS 地址，带着 API 密钥\nKomga：http://地址:25600/opds/v1.2/catalog")
                else t("填到放书的那个文件夹（OpenList / AList 如 http://地址:5244/dav/百度网盘/）。坚果云密码要在网页版“安全选项”里生成应用密码。"),
                if (problem != null) YY.c.danger else YY.c.t3,
            )
            untrustedCert?.let { cert ->
                Spacer(Modifier.height(12.dp))
                UntrustedCertCard(cert) { trusted ->
                    trustedCertSha256 = trusted.sha256
                    trustedCertHost = trusted.hostPort
                    submit(overrideSha256 = trusted.sha256, overrideHostPort = trusted.hostPort)
                }
            }
            Spacer(Modifier.height(18.dp))
            YYButton(if (checking) "…" else t("连接并保存"), ButtonKind.Main, ButtonSize.Large, wide = true, enabled = !checking && address.isNotBlank()) {
                submit()
            }
        }
    }
}

/** 远程书库: the catalogue's ways in as chips at the top, then its books — each with a
 *  download button, a ring while it comes, or 在书架. Folders open further in; 返回 comes back out. */
@Composable
fun RemoteBrowser(library: Library, source: RemoteSource, back: () -> Unit) {
    class Level(val url: String?, val title: String)
    val stack = remember(source.id) { mutableStateListOf(Level(null, source.name)) }
    val here = stack.last()
    var feed by remember(source.id, here) { mutableStateOf<RemoteFeed?>(null) }
    var rootSearch by remember(source.id) { mutableStateOf<String?>(null) }
    var searchTemplate by remember(source.id, here) { mutableStateOf<String?>(null) }
    var chips by remember(source.id) { mutableStateOf<List<RemoteEntry>>(emptyList()) }
    var chip by remember(source.id) { mutableStateOf<RemoteEntry?>(null) }
    var problem by remember(source.id, here) { mutableStateOf<String?>(null) }
    var query by remember(source.id, here) { mutableStateOf("") }
    var searching by remember(source.id, here) { mutableStateOf(false) }
    var loadingMore by remember(source.id, here) { mutableStateOf(false) }
    var reload by remember(source.id, here) { mutableIntStateOf(0) }
    var requestJob by remember(source.id, here) { mutableStateOf<Job?>(null) }
    var requestToken by remember(source.id, here) { mutableIntStateOf(0) }
    val scope = rememberCoroutineScope()
    val client = remember(source) { RemoteClient(source) }
    fun goBack() = if (stack.size > 1) { stack.removeAt(stack.lastIndex); Unit } else back()
    BackHandler { goBack() }

    DisposableEffect(source.id, here) {
        onDispose { requestJob?.cancel() }
    }

    fun startSearch() {
        val template = feed?.search ?: searchTemplate ?: (if (here.url == null) rootSearch else null) ?: return
        val words = query.trim().ifEmpty { return }
        requestJob?.cancel()
        val token = ++requestToken
        searching = true
        loadingMore = false
        problem = null
        feed = null
        requestJob = scope.launch {
            try {
                val found = client.feed(client.search(template, words))
                if (token == requestToken) {
                    feed = found.copy(search = found.search ?: template)
                }
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                if (token == requestToken) problem = e.message
            }
        }
    }

    LaunchedEffect(here, reload) {
        requestJob?.cancel()
        val token = ++requestToken
        loadingMore = false
        problem = null
        feed = null
        try {
            val page = client.feed(here.url)
            if (token != requestToken) return@LaunchedEffect
            // At the start, a catalogue of only ways in shows them as chips, the first one open.
            if (here.url == null && page.entries.isNotEmpty() && page.entries.none { it.isBook } && source.kind == RemoteSource.Kind.OPDS) {
                rootSearch = page.search
                searchTemplate = page.search
                chips = page.entries
                val first = chip?.let { c -> chips.firstOrNull { it.id == c.id } } ?: chips[0]
                chip = first
                val opened = client.feed(first.folder)
                if (token == requestToken) {
                    val search = opened.search ?: page.search
                    if (search != null) searchTemplate = search
                    feed = opened.copy(search = search)
                }
            } else {
                if (here.url == null) rootSearch = page.search
                searchTemplate = page.search
                feed = page
            }
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            if (token == requestToken) problem = e.message
        }
    }

    SubPage(here.title, { goBack() }) {
        Column(Modifier.fillMaxSize()) {
            val activeSearch = feed?.search ?: searchTemplate ?: if (here.url == null) rootSearch else null
            if (activeSearch != null || searching) {
                Row(
                    Modifier.padding(horizontal = 16.dp, vertical = 6.dp).fillMaxWidth().height(40.dp).background(YY.c.inset, RoundedCornerShape(12.dp)).padding(horizontal = 10.dp),
                    verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp),
                ) {
                    Icon(Icons.search, null, tint = YY.c.t3, modifier = Modifier.size(18.dp))
                    BasicTextField(
                        query, { query = it }, singleLine = true, modifier = Modifier.weight(1f),
                        textStyle = YY.font(11.5f).copy(color = YY.c.t1), cursorBrush = SolidColor(YY.tint.accent),
                        keyboardOptions = KeyboardOptions(imeAction = ImeAction.Search),
                        keyboardActions = KeyboardActions(onSearch = { startSearch() }),
                        decorationBox = { inner -> if (query.isEmpty()) Text(t("搜书名、作者"), style = YY.font(11.5f), color = YY.c.t3); inner() },
                    )
                    if (searching) {
                        Box(
                            Modifier.size(40.dp).clip(CircleShape).clickable(onClickLabel = t("清空")) {
                                requestJob?.cancel()
                                requestToken++
                                query = ""
                                searching = false
                                loadingMore = false
                                problem = null
                                feed = null
                                reload++
                            },
                            contentAlignment = Alignment.Center,
                        ) {
                            Icon(Icons.xmarkCircleFill, t("清空"), tint = YY.c.t3, modifier = Modifier.size(16.dp))
                        }
                    }
                }
            }
            if (chips.size > 1 && stack.size == 1) {
                Row(Modifier.horizontalScroll(rememberScrollState()).padding(horizontal = 16.dp, vertical = 4.dp), horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                    for (c in chips) {
                        val on = chip?.id == c.id
                        Text(
                            c.title, style = YY.font(10.5f, if (on) FontWeight.SemiBold else FontWeight.Normal), color = if (on) YY.tint.onBlack else YY.c.t2,
                            modifier = Modifier.heightIn(min = YY.s(28)).background(if (on) YY.tint.black else YY.c.card, CircleShape).border(0.5.dp, if (on) YY.tint.black else YY.c.line, CircleShape)
                                .clickable {
                                    requestJob?.cancel()
                                    val token = ++requestToken
                                    chip = c
                                    query = ""
                                    searching = false
                                    loadingMore = false
                                    problem = null
                                    searchTemplate = rootSearch
                                    feed = null
                                    requestJob = scope.launch {
                                        try {
                                            val o = client.feed(c.folder)
                                            if (token == requestToken) {
                                                val search = o.search ?: rootSearch
                                                searchTemplate = search
                                                feed = o.copy(search = search)
                                            }
                                        } catch (e: CancellationException) {
                                            throw e
                                        } catch (e: Exception) {
                                            if (token == requestToken) problem = e.message
                                        }
                                    }
                                }.padding(horizontal = YY.s(11), vertical = YY.s(6)),
                        )
                    }
                }
            }
            val f = feed
            when {
                problem != null -> Column(Modifier.fillMaxWidth().padding(30.dp), horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(12.dp)) {
                    Box(
                        Modifier
                            .size(46.dp)
                            .background(YY.c.warn.copy(alpha = if (YY.dark) 0.16f else 0.11f), CircleShape),
                        contentAlignment = Alignment.Center,
                    ) {
                        Icon(Icons.warning, null, tint = YY.c.warn, modifier = Modifier.size(20.dp))
                    }
                    Column(horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(5.dp)) {
                        Text(t("无法连接远程书库"), style = YY.font(14f, FontWeight.SemiBold), color = YY.c.t1, textAlign = androidx.compose.ui.text.style.TextAlign.Center)
                        Text(problem ?: "", style = YY.font(12f), color = YY.c.t2, textAlign = androidx.compose.ui.text.style.TextAlign.Center)
                    }
                    YYButton(t("再试一次"), ButtonKind.Main, icon = Icons.clockwise, modifier = Modifier.padding(top = 4.dp)) {
                        if (searching && query.isNotBlank()) startSearch() else reload++
                    }
                }
                f == null -> Box(Modifier.fillMaxWidth().height(300.dp), contentAlignment = Alignment.Center) { CircularProgressIndicator(color = YY.c.t3) }
                f.entries.isEmpty() -> Text(if (searching) t("没有找到") else t("这里没有书"), style = YY.font(11.5f), color = YY.c.t3, modifier = Modifier.fillMaxWidth().padding(top = 80.dp), textAlign = androidx.compose.ui.text.style.TextAlign.Center)
                else -> LazyColumn(Modifier.weight(1f), contentPadding = PaddingValues(horizontal = 16.dp, vertical = 12.dp)) {
                    itemsIndexed(f.entries, key = { _, e -> e.id }) { i, e ->
                        Column(Modifier.fillMaxWidth().background(YY.c.card).padding(horizontal = YY.s(14))) {
                            if (i > 0) Box(Modifier.fillMaxWidth().height(0.5.dp).background(YY.c.line))
                            val files = e.audiobook
                            when {
                                files != null -> AudiobookRow(library, source, e, files)
                                e.isBook -> BookRow(library, source, client, e)
                                else -> FolderOrRecording(library, source, client, e) { stack += Level(e.folder, e.title) }
                            }
                        }
                        if (i == f.entries.lastIndex && f.next != null && !loadingMore) LaunchedEffect(f.next) {
                            val token = requestToken
                            loadingMore = true
                            try {
                                runCatching { client.feed(f.next) }.getOrNull()?.let { page ->
                                    if (token == requestToken) {
                                        val known = f.entries.map { it.id }.toSet()
                                        feed = f.copy(entries = f.entries + page.entries.filter { it.id !in known }, next = page.next)
                                    }
                                }
                            } finally {
                                if (token == requestToken) loadingMore = false
                            }
                        }
                    }
                    if (loadingMore) item { Box(Modifier.fillMaxWidth().padding(10.dp), contentAlignment = Alignment.Center) { CircularProgressIndicator(Modifier.size(20.dp), strokeWidth = 2.dp, color = YY.c.t3) } }
                }
            }
        }
    }
}

/** A folder; on a share, one of only audio files is a recording, shown as one. */
@Composable
private fun FolderOrRecording(library: Library, source: RemoteSource, client: RemoteClient, e: RemoteEntry, open: () -> Unit) {
    var files by remember(e.id) { mutableStateOf<List<app.yuyue.speech.ShareStream.FileRef>?>(null) }
    LaunchedEffect(e.id) { files = e.folder?.let { client.probe(it) } }
    val f = files
    if (f != null) AudiobookRow(library, source, e, f) else FolderRow(e, open)
}

/** 边下边听: a recording on the share — its ring fetches it (and opens it to listen at once),
 *  then shows how far it has come; a tap on the ring pauses or goes on. */
@Composable
private fun AudiobookRow(library: Library, source: RemoteSource, e: RemoteEntry, files: List<app.yuyue.speech.ShareStream.FileRef>) {
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    val stream = library.shareStream
    var taking by remember(e.id) { mutableStateOf(false) }
    val id = remember(e.id, taking, stream.fetching.size) { stream.recording(files) }
    // Read so the row redraws as it comes.
    val coming = id?.let { stream.fetching[it] }
    val p = id?.let { remember(coming, stream.paused[it]) { stream.progress(it) } }
    val done = p != null && p.second > 0 && p.first == p.second
    val detail = when {
        p != null && done -> t("已在书架")
        p != null -> t("已下 %lld / %lld 集", p.first.toLong(), p.second.toLong())
        else -> t("有声书 · %lld 集 · %@", files.size.toLong(), Formatter.formatShortFileSize(context, files.sumOf { it.size }))
    }
    Row(Modifier.fillMaxWidth().padding(vertical = YY.s(10)), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(YY.s(10))) {
        Box(Modifier.size(YY.s(28)).background(YY.c.inset, RoundedCornerShape(YY.s(8))), contentAlignment = Alignment.Center) {
            Icon(Icons.headphones, null, tint = YY.c.t1, modifier = Modifier.size(YY.s(14)))
        }
        Column(Modifier.weight(1f)) {
            Text(e.title, style = YY.font(11.5f, FontWeight.SemiBold), color = YY.c.t1, maxLines = 1, overflow = TextOverflow.Ellipsis)
            Text(detail, style = YY.font(10f, tnum = true), color = YY.c.t3, maxLines = 1, overflow = TextOverflow.Ellipsis)
        }
        if (!done) {
            val state = when {
                id == null || p == null -> if (taking) app.yuyue.design.ShareRingState.Coming(0f) else app.yuyue.design.ShareRingState.Get
                stream.paused[id] == true -> app.yuyue.design.ShareRingState.Paused(p.third)
                else -> app.yuyue.design.ShareRingState.Coming(p.third)
            }
            app.yuyue.design.ShareRing(state, label = if (id == null) t("边下边听") else t("暂停或接着下")) {
                if (id != null) {
                    if (stream.paused[id] == true) stream.carryOn(id) else stream.pause(id)
                    return@ShareRing
                }
                if (taking) return@ShareRing
                taking = true
                scope.launch {
                    try {
                        val book = stream.take(files, e.title, source)
                        library.open(book)
                    } catch (x: CancellationException) {
                        throw x
                    } catch (x: Exception) {
                        library.alert = t("《%@》下载失败：%@", e.title, x.message ?: "")
                    }
                    taking = false
                }
            }
        }
    }
}

@Composable
private fun FolderRow(e: RemoteEntry, open: () -> Unit) {
    Row(Modifier.fillMaxWidth().clickable(onClick = open).padding(vertical = YY.s(10)), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(YY.s(10))) {
        Box(Modifier.size(YY.s(28)).background(YY.c.inset, RoundedCornerShape(YY.s(8))), contentAlignment = Alignment.Center) {
            Icon(Icons.folder, null, tint = YY.c.t1, modifier = Modifier.size(YY.s(14)))
        }
        Text(e.title, style = YY.font(11.5f, FontWeight.SemiBold), color = YY.c.t1, maxLines = 1, modifier = Modifier.weight(1f))
        Icon(Icons.chevronRight, null, tint = YY.c.t3, modifier = Modifier.size(YY.s(11)))
    }
}

@Composable
private fun BookRow(library: Library, source: RemoteSource, client: RemoteClient, e: RemoteEntry) {
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    val key = library.sources.key(source, e)
    val fraction = library.sources.downloading[key]
    Row(Modifier.fillMaxWidth().padding(vertical = YY.s(10)), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(YY.s(10))) {
        RemoteCover(client, e, Modifier.width(YY.s(34)).height(YY.s(51)))
        Column(Modifier.weight(1f)) {
            Text(e.title, style = YY.font(11.5f, FontWeight.SemiBold), color = YY.c.t1, maxLines = 2)
            val parts = listOfNotNull(e.author, e.format) + when {
                fraction != null -> listOf(t("正在下载 %lld%%", (fraction * 100).toInt()))
                (e.size ?: 0) > 0 -> listOf(Formatter.formatShortFileSize(context, e.size!!))
                else -> emptyList()
            }
            Text(parts.joinToString(" · "), style = YY.font(10f, tnum = true), color = YY.c.t3, maxLines = 1, overflow = TextOverflow.Ellipsis)
        }
        when {
            fraction != null -> CircularProgressIndicator({ maxOf(0.03f, fraction) }, Modifier.size(YY.s(26)), color = YY.tint.accent, trackColor = YY.c.inset, strokeWidth = YY.s(3))
            library.sources.has(e, source, library) -> Row(verticalAlignment = Alignment.CenterVertically) {
                Icon(Icons.check, null, tint = YY.c.t3, modifier = Modifier.size(YY.s(11)))
                Text(t("在书架"), style = YY.font(10f), color = YY.c.t3)
            }
            else -> Box(Modifier.size(44.dp).clip(CircleShape).clickable(onClickLabel = t("下载《%@》", e.title)) {
                scope.launch {
                    try {
                        library.sources.take(e, source, library, context)
                    } catch (x: CancellationException) {
                        throw x
                    } catch (x: Exception) {
                        library.alert = t("《%@》没有下载下来：%@", e.title, x.message ?: "")
                    }
                }
            }, contentAlignment = Alignment.CenterEnd) {
                Box(Modifier.size(YY.s(30)).background(YY.c.inset, CircleShape), contentAlignment = Alignment.Center) {
                    Icon(Icons.arrowDown, null, tint = YY.c.t1, modifier = Modifier.size(YY.s(14)))
                }
            }
        }
    }
}

/** The library's own picture of the book, or a plain paper with its name. */
@Composable
private fun RemoteCover(client: RemoteClient, e: RemoteEntry, modifier: Modifier) {
    var bitmap by remember(e.cover) { mutableStateOf<android.graphics.Bitmap?>(null) }
    LaunchedEffect(e.cover) {
        val url = e.cover ?: return@LaunchedEffect
        bitmap = runCatching { client.data(url) }.getOrNull()?.let { withContext(Dispatchers.Default) { BitmapFactory.decodeByteArray(it, 0, it.size) } }
    }
    val b = bitmap
    Box(modifier.yyCard(radius = 3.dp)) {
        if (b != null) Image(b.asImageBitmap(), null, Modifier.fillMaxSize(), contentScale = ContentScale.Crop)
        else Box(Modifier.fillMaxSize().background(app.yuyue.design.YYPapers.Kami.bg).padding(3.dp)) {
            Text(e.title, style = YY.font(6.5f, family = YY.serif), color = app.yuyue.design.YYPapers.Kami.ink, maxLines = 4)
        }
    }
}
