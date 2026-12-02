package app.yuyue.sync

import com.sun.net.httpserver.HttpServer
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Test
import uniffi.yuyue_core.S3Addressing
import java.io.File
import java.net.InetSocketAddress
import java.util.concurrent.CopyOnWriteArrayList

class S3FolderTest {

    private data class Captured(
        val method: String,
        val rawPath: String,
        val rawQuery: String?,
        val auth: String?,
        val amzDate: String?,
        val contentSha: String?,
        val userAgent: String?,
        val body: ByteArray,
    )

    private fun withServer(
        handler: (Captured) -> Triple<Int, String, ByteArray>,
        block: (endpoint: String, requests: List<Captured>) -> Unit,
    ) {
        val requests = CopyOnWriteArrayList<Captured>()
        val server = HttpServer.create(InetSocketAddress("127.0.0.1", 0), 0)
        server.createContext("/") { exchange ->
            val body = exchange.requestBody.use { it.readBytes() }
            val cap = Captured(
                method = exchange.requestMethod,
                rawPath = exchange.requestURI.rawPath,
                rawQuery = exchange.requestURI.rawQuery,
                auth = exchange.requestHeaders.getFirst("Authorization"),
                amzDate = exchange.requestHeaders.getFirst("x-amz-date"),
                contentSha = exchange.requestHeaders.getFirst("x-amz-content-sha256"),
                userAgent = exchange.requestHeaders.getFirst("User-Agent"),
                body = body,
            )
            requests.add(cap)
            val (code, contentType, respBody) = handler(cap)
            if (contentType.isNotEmpty()) {
                exchange.responseHeaders.add("Content-Type", contentType)
            }
            if (respBody.isEmpty()) {
                exchange.sendResponseHeaders(code, -1)
            } else {
                exchange.sendResponseHeaders(code, respBody.size.toLong())
                exchange.responseBody.use { it.write(respBody) }
            }
            exchange.close()
        }
        server.start()
        try {
            block("http://127.0.0.1:${server.address.port}", requests)
        } finally {
            server.stop(0)
        }
    }

    @Test
    fun listPaginatesAndSignsWithSigV4() {
        val page1 = """
            <?xml version="1.0" encoding="UTF-8"?>
            <ListBucketResult xmlns="http://s3.amazonaws.com/doc/2006-03-01/">
              <IsTruncated>true</IsTruncated>
              <NextContinuationToken>page-2</NextContinuationToken>
              <Contents>
                <Key>语阅/dev1.yuyue-sync.json</Key>
                <LastModified>2026-12-01T00:00:00.000Z</LastModified>
                <ETag>"etag1"</ETag>
                <Size>12</Size>
              </Contents>
            </ListBucketResult>
        """.trimIndent().toByteArray()
        val page2 = """
            <?xml version="1.0" encoding="UTF-8"?>
            <ListBucketResult xmlns="http://s3.amazonaws.com/doc/2006-03-01/">
              <IsTruncated>false</IsTruncated>
              <Contents>
                <Key>语阅/dev2.yuyue-sync.json</Key>
                <LastModified>2026-12-01T00:01:00.000Z</LastModified>
                <ETag>"etag2"</ETag>
                <Size>34</Size>
              </Contents>
            </ListBucketResult>
        """.trimIndent().toByteArray()

        withServer({ req ->
            val q = req.rawQuery ?: ""
            if ("continuation-token=page-2" in q) Triple(200, "application/xml", page2)
            else Triple(200, "application/xml", page1)
        }) { endpoint, requests ->
            val folder = S3Folder(
                Sync.S3Account(
                    endpoint = endpoint,
                    bucket = "my-bucket",
                    accessKeyId = "AKIA_TEST",
                    secretAccessKey = "SECRET_TEST",
                    prefix = "语阅",
                    addressing = S3Addressing.AUTO,
                ),
            )
            val listed = folder.list()
            assertEquals(2, listed.size)
            assertEquals("etag1|2026-12-01T00:00:00.000Z|12", listed["dev1.yuyue-sync.json"])
            assertEquals("etag2|2026-12-01T00:01:00.000Z|34", listed["dev2.yuyue-sync.json"])
            assertEquals(2, requests.size)
            assertTrue(requests.all { it.auth?.startsWith("AWS4-HMAC-SHA256 Credential=AKIA_TEST/") == true })
            assertTrue(requests.all { !it.amzDate.isNullOrEmpty() && !it.contentSha.isNullOrEmpty() })
            assertTrue(requests.all { it.userAgent == "Yuyue/1.0" })
            assertEquals("/my-bucket", requests[0].rawPath)
        }
    }

    @Test
    fun customUserAgentOverridesOkHttpDefaultAndPassesStrictGateway() {
        val emptyList = """<?xml version="1.0" encoding="UTF-8"?><ListBucketResult><IsTruncated>false</IsTruncated></ListBucketResult>""".toByteArray()
        withServer({ req ->
            if (req.userAgent != "S3Drive/1.0") {
                Triple(401, "application/xml", "<Error><Code>Unauthorized</Code><Message>Bad UA</Message></Error>".toByteArray())
            } else {
                Triple(200, "application/xml", emptyList)
            }
        }) { endpoint, requests ->
            val defaultFolder = S3Folder(
                Sync.S3Account(
                    endpoint = endpoint,
                    bucket = "books",
                    accessKeyId = "AKIA_TEST",
                    secretAccessKey = "SECRET_TEST",
                ),
            )
            try {
                defaultFolder.prepare()
                fail("expected 401 when gateway requires custom User-Agent")
            } catch (e: Sync.S3Error) {
                assertEquals(401, e.status)
            }

            val customFolder = S3Folder(
                Sync.S3Account(
                    endpoint = endpoint,
                    bucket = "books",
                    accessKeyId = "AKIA_TEST",
                    secretAccessKey = "SECRET_TEST",
                    userAgent = "S3Drive/1.0",
                ),
            )
            customFolder.prepare()
            assertEquals("Yuyue/1.0", requests[0].userAgent)
            assertEquals("S3Drive/1.0", requests[1].userAgent)
        }
    }

    @Test
    fun writeReadUploadDownloadAndErrorXmlWorkEndToEnd() {
        val objects = mutableMapOf<String, ByteArray>()
        withServer({ req ->
            when (req.method) {
                "PUT" -> {
                    objects[req.rawPath] = req.body
                    Triple(200, "", ByteArray(0))
                }
                "GET" -> {
                    val data = objects[req.rawPath]
                    if (data != null) {
                        Triple(200, "application/octet-stream", data)
                    } else {
                        val errXml = "<Error><Code>NoSuchKey</Code><Message>Missing</Message></Error>"
                        Triple(404, "application/xml", errXml.toByteArray())
                    }
                }
                "DELETE" -> {
                    objects.remove(req.rawPath)
                    Triple(204, "", ByteArray(0))
                }
                else -> Triple(405, "", ByteArray(0))
            }
        }) { endpoint, _ ->
            val folder = S3Folder(
                Sync.S3Account(
                    endpoint = endpoint,
                    bucket = "books",
                    accessKeyId = "AKIA_TEST",
                    secretAccessKey = "SECRET_TEST",
                    prefix = "语阅",
                ),
            )
            val json = """{"hello":"world"}""".toByteArray()
            folder.write("dev.yuyue-sync.json", json)
            assertArrayEquals(json, folder.read("dev.yuyue-sync.json"))

            val tmpIn = File.createTempFile("s3-up-", ".epub")
            val tmpOut = File.createTempFile("s3-dn-", ".epub")
            try {
                val payload = "binary-book-content".toByteArray()
                tmpIn.writeBytes(payload)
                folder.upload("abc.book.epub", tmpIn)
                folder.download("abc.book.epub", tmpOut)
                assertArrayEquals(payload, tmpOut.readBytes())
                folder.delete("abc.book.epub")
            } finally {
                tmpIn.delete()
                tmpOut.delete()
            }

            try {
                folder.read("missing.json")
                fail("expected S3Error")
            } catch (e: Sync.S3Error) {
                assertEquals(404, e.status)
                assertEquals("NoSuchKey", e.code)
            }
        }
    }

    @Test
    fun defaultSyncFolderAndS3PrefixUseLanguageIndependentAscii() {
        assertEquals("yuyue", Sync.WebDAVAccount("https://dav.example.com/", "u", "p").folder)
        assertEquals("yuyue", Sync.S3Account("https://s3.example.com", "b", "k", "s").prefix)
    }
}
