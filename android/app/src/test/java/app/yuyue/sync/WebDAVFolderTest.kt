package app.yuyue.sync

import com.sun.net.httpserver.HttpServer
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import java.net.InetSocketAddress
import java.util.concurrent.CopyOnWriteArrayList

class WebDAVFolderTest {

    private data class RecordedRequest(
        val method: String,
        val path: String,
        val contentType: String?,
        val auth: String?,
    )

    private fun withServer(
        handler: (RecordedRequest) -> Int,
        block: (baseUrl: String, requests: List<RecordedRequest>) -> Unit,
    ) {
        val requests = CopyOnWriteArrayList<RecordedRequest>()
        val server = HttpServer.create(InetSocketAddress("127.0.0.1", 0), 0)
        server.createContext("/") { exchange ->
            val rec = RecordedRequest(
                method = exchange.requestMethod,
                path = exchange.requestURI.rawPath,
                contentType = exchange.requestHeaders.getFirst("Content-Type"),
                auth = exchange.requestHeaders.getFirst("Authorization"),
            )
            requests.add(rec)
            exchange.requestBody.use { it.readBytes() }
            val code = handler(rec)
            exchange.sendResponseHeaders(code, -1)
            exchange.close()
        }
        server.start()
        try {
            block("http://127.0.0.1:${server.address.port}/dav", requests)
        } finally {
            server.stop(0)
        }
    }

    @Test
    fun prepareCreatesNestedFoldersSegmentBySegment() {
        withServer({ 201 }) { base, requests ->
            val folder = WebDAVFolder(Sync.WebDAVAccount(base, "alice", "secret", "Books/语阅"))
            folder.prepare()
            assertEquals(listOf("MKCOL", "MKCOL"), requests.map { it.method })
            assertEquals(listOf("/dav/Books/", "/dav/Books/%E8%AF%AD%E9%98%85/"), requests.map { it.path })
            assertTrue(requests.all { it.auth?.startsWith("Basic ") == true })
        }
    }

    @Test
    fun prepareSkipsMkcolWhenFolderIsEmpty() {
        withServer({ 403 }) { base, requests ->
            val folder = WebDAVFolder(Sync.WebDAVAccount(base, "alice", "secret", ""))
            folder.prepare()
            assertTrue(requests.isEmpty())
        }
    }

    @Test
    fun prepareToleratesReadOnlyParentMountWhenFinalFolderSucceeds() {
        withServer({ req ->
            if (req.path == "/dav/mnt/") 403 else 201
        }) { base, requests ->
            val folder = WebDAVFolder(Sync.WebDAVAccount(base, "alice", "secret", "mnt/Yuyue"))
            folder.prepare()
            assertEquals(listOf("/dav/mnt/", "/dav/mnt/Yuyue/"), requests.map { it.path })
        }
    }

    @Test
    fun writeUsesAppropriateContentTypeForJsonAndProbeFiles() {
        withServer({ 201 }) { base, requests ->
            val folder = WebDAVFolder(Sync.WebDAVAccount(base, "alice", "secret", "Yuyue"))
            folder.write("dev.yuyue-sync.json", "{}".toByteArray())
            folder.write(".yuyue-check-1234", "ok".toByteArray())
            assertEquals(2, requests.size)
            assertTrue(requests[0].contentType!!.startsWith("application/json"))
            assertTrue(requests[1].contentType!!.startsWith("application/octet-stream"))
        }
    }

    @Test
    fun listParsesPeerSyncFilesAndIgnoresTrailing404Propstat() {
        val xml = """
            <?xml version="1.0" encoding="utf-8"?>
            <d:multistatus xmlns:d="DAV:">
              <d:response>
                <d:href>/dav/yuyue/</d:href>
                <d:propstat>
                  <d:prop>
                    <d:resourcetype><d:collection/></d:resourcetype>
                  </d:prop>
                  <d:status>HTTP/1.1 200 OK</d:status>
                </d:propstat>
              </d:response>
              <d:response>
                <d:href>/dav/yuyue/aaaaaaaaaaaaaaaa.yuyue-sync.json</d:href>
                <d:propstat>
                  <d:prop>
                    <d:resourcetype/>
                    <d:getetag>"etag-a1"</d:getetag>
                    <d:getlastmodified>Sat, 05 Dec 2026 03:00:00 GMT</d:getlastmodified>
                    <d:getcontentlength>1024</d:getcontentlength>
                  </d:prop>
                  <d:status>HTTP/1.1 200 OK</d:status>
                </d:propstat>
                <d:propstat>
                  <d:prop>
                    <d:getetag/>
                    <d:getlastmodified/>
                    <d:getcontentlength/>
                  </d:prop>
                  <d:status>HTTP/1.1 404 Not Found</d:status>
                </d:propstat>
              </d:response>
              <d:response>
                <d:href>/dav/yuyue/bbbbbbbbbbbbbbbb.yuyue-sync.json</d:href>
                <d:propstat>
                  <d:prop>
                    <d:resourcetype/>
                    <d:getcontentlength>2048</d:getcontentlength>
                  </d:prop>
                  <d:status>HTTP/1.1 200 OK</d:status>
                </d:propstat>
              </d:response>
            </d:multistatus>
        """.trimIndent().toByteArray(Charsets.UTF_8)

        val server = HttpServer.create(InetSocketAddress("127.0.0.1", 0), 0)
        server.createContext("/") { exchange ->
            exchange.requestBody.use { it.readBytes() }
            exchange.responseHeaders.add("Content-Type", "application/xml; charset=utf-8")
            exchange.sendResponseHeaders(207, xml.size.toLong())
            exchange.responseBody.use { it.write(xml) }
            exchange.close()
        }
        server.start()
        try {
            val base = "http://127.0.0.1:${server.address.port}/dav"
            val folder = WebDAVFolder(Sync.WebDAVAccount(base, "alice", "secret", "yuyue"))
            val files = folder.list()
            assertEquals(2, files.size)
            assertEquals(
                "\"etag-a1\"|Sat, 05 Dec 2026 03:00:00 GMT|1024",
                files["aaaaaaaaaaaaaaaa.yuyue-sync.json"],
            )
            assertEquals("||2048", files["bbbbbbbbbbbbbbbb.yuyue-sync.json"])
        } finally {
            server.stop(0)
        }
    }

    @Test
    fun reliableTagRequiresValidatorBeyondContentLength() {
        assertTrue(Sync.isReliableTag("\"etag-1\"||1024"))
        assertTrue(Sync.isReliableTag("|Sat, 05 Dec 2026 03:00:00 GMT|1024"))
        assertTrue(Sync.isReliableTag("md5-checksum-drive"))
        assertFalse(Sync.isReliableTag(""))
        assertFalse(Sync.isReliableTag("||"))
        assertFalse(Sync.isReliableTag("||2048"))
    }

    @Test
    fun foregroundSyncCooldownAndKeepUpIntervalAreConservative() {
        assertEquals(2 * 60 * 1000L, Sync.FOREGROUND_MIN_INTERVAL_MS)
        assertEquals(30 * 60 * 1000L, Sync.KEEP_UP_INTERVAL_MS)
        val now = 1_000_000L
        assertTrue(Sync.shouldRunForegroundSync(now, null, dirty = false))
        assertFalse(Sync.shouldRunForegroundSync(now, now - 60_000L, dirty = false))
        assertTrue(Sync.shouldRunForegroundSync(now, now - 60_000L, dirty = true))
        assertTrue(Sync.shouldRunForegroundSync(now, now - Sync.FOREGROUND_MIN_INTERVAL_MS, dirty = false))
    }
}
