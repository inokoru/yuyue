package app.yuyue.sync

import com.sun.net.httpserver.HttpServer
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Test
import uniffi.yuyue_core.OneDriveErrorKind
import uniffi.yuyue_core.onedriveAuthorizeUrl
import uniffi.yuyue_core.onedriveNormalizeClientId
import java.io.File
import java.net.InetSocketAddress
import java.util.concurrent.CopyOnWriteArrayList

class OneDriveFolderTest {

    private data class Captured(
        val method: String,
        val rawPath: String,
        val rawQuery: String?,
        val auth: String?,
        val contentRange: String?,
        val body: ByteArray,
    )

    private fun withServer(
        handler: (Captured) -> Triple<Int, String, ByteArray>,
        block: (baseUrl: String, requests: List<Captured>) -> Unit,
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
                contentRange = exchange.requestHeaders.getFirst("Content-Range"),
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
    fun listPaginatesSkipsFoldersAndRetriesOnceOn401() {
        var authCount = 0
        var baseUrlHolder = ""
        withServer({ req ->
            if (req.auth == "Bearer expired-token") {
                Triple(401, "application/json", """{"error":{"code":"InvalidAuthenticationToken","message":"expired"}}""".toByteArray())
            } else if (req.rawQuery?.contains("page=2") == true) {
                Triple(
                    200,
                    "application/json",
                    """
                    {
                      "value": [
                        {
                          "id": "f2",
                          "name": "dev2.yuyue-sync.json",
                          "eTag": "\"etag-2\"",
                          "size": 42,
                          "lastModifiedDateTime": "2026-12-25T02:01:00Z",
                          "file": { "hashes": { "quickXorHash": "hash-2" } }
                        }
                      ]
                    }
                    """.trimIndent().toByteArray(),
                )
            } else {
                Triple(
                    200,
                    "application/json",
                    """
                    {
                      "value": [
                        { "id": "d1", "name": "Nested", "folder": { "childCount": 1 } },
                        {
                          "id": "f1",
                          "name": "dev1.yuyue-sync.json",
                          "eTag": "\"etag-1\"",
                          "size": 10,
                          "lastModifiedDateTime": "2026-12-25T02:00:00Z",
                          "file": { "hashes": { "quickXorHash": "hash-1" } }
                        }
                      ],
                      "@odata.nextLink": "$baseUrlHolder/me/drive/special/approot/children?page=2"
                    }
                    """.trimIndent().toByteArray(),
                )
            }
        }) { baseUrl, requests ->
            baseUrlHolder = baseUrl
            val folder = OneDriveFolder(
                graphBaseOverride = baseUrl,
                tokenProvider = { force ->
                    authCount++
                    if (force || authCount > 1) "fresh-token" else "expired-token"
                },
            )
            val listed = folder.list()
            assertEquals(2, listed.size)
            assertEquals("hash-1|2026-12-25T02:00:00Z|10", listed["dev1.yuyue-sync.json"])
            assertEquals("hash-2|2026-12-25T02:01:00Z|42", listed["dev2.yuyue-sync.json"])
            assertEquals(3, requests.size)
            assertEquals("Bearer expired-token", requests[0].auth)
            assertEquals("Bearer fresh-token", requests[1].auth)
        }
    }

    @Test
    fun chunkedUploadSessionSplitsLargeFileWithoutAuthOnUploadUrl() {
        val uploaded = ByteArray(4_200_000) { (it % 251).toByte() }
        val received = ByteArray(uploaded.size)
        var baseUrlHolder = ""

        withServer({ req ->
            when {
                req.method == "POST" && req.rawPath.endsWith(":/createUploadSession") -> {
                    Triple(200, "application/json", """{"uploadUrl":"$baseUrlHolder/upload-session/abc"}""".toByteArray())
                }
                req.method == "PUT" && req.rawPath == "/upload-session/abc" -> {
                    assertNull("uploadUrl must not receive Authorization header", req.auth)
                    val m = Regex("""bytes (\d+)-(\d+)/(\d+)""").matchEntire(req.contentRange ?: "")
                    assertTrue("invalid Content-Range: ${req.contentRange}", m != null)
                    val start = m!!.groupValues[1].toInt()
                    val end = m.groupValues[2].toInt()
                    assertEquals(end - start + 1, req.body.size)
                    System.arraycopy(req.body, 0, received, start, req.body.size)
                    Triple(if (end + 1 == uploaded.size) 201 else 202, "application/json", "{}".toByteArray())
                }
                else -> Triple(404, "application/json", """{"error":{"code":"itemNotFound","message":"not found"}}""".toByteArray())
            }
        }) { baseUrl, requests ->
            baseUrlHolder = baseUrl
            val tmp = File.createTempFile("od-big-", ".epub")
            try {
                tmp.writeBytes(uploaded)
                val folder = OneDriveFolder(
                    graphBaseOverride = baseUrl,
                    tokenProvider = { "valid-token" },
                    chunkSize = 3_276_800UL,
                )
                folder.upload("book1.book.epub", tmp)
            } finally {
                tmp.delete()
            }
            assertArrayEquals(uploaded, received)
            // 1 POST createUploadSession + 2 PUT chunks (3,276,800 + 923,200)
            assertEquals(3, requests.size)
            assertEquals("bytes 0-3276799/4200000", requests[1].contentRange)
            assertEquals("bytes 3276800-4199999/4200000", requests[2].contentRange)
        }
    }

    @Test
    fun classifiesGraphErrorsAndParsesUserEmailAndAuthUrl() {
        assertEquals(
            "a1b2c3d4-e5f6-4789-abcd-0123456789ef",
            onedriveNormalizeClientId("A1B2C3D4-E5F6-4789-ABCD-0123456789EF"),
        )
        assertNull(onedriveNormalizeClientId("not-a-uuid"))
        assertEquals("77196afa-1b5d-42db-aea4-fa564c8161c7", OneDriveAuth.clientId)

        val authUrl = onedriveAuthorizeUrl(
            "11111111-2222-3333-4444-555555555555",
            "http://localhost:54321",
            "challenge123",
            "state456",
        )
        assertTrue(authUrl.contains("Files.ReadWrite.AppFolder"))
        assertTrue(authUrl.contains("code_challenge_method=S256"))

        withServer({ req ->
            when {
                req.rawPath == "/me" ->
                    Triple(200, "application/json", """{"mail":"reader@outlook.com","userPrincipalName":"u@live.com"}""".toByteArray())
                else ->
                    Triple(507, "application/json", """{"error":{"code":"quotaLimitExceeded","message":"full"}}""".toByteArray())
            }
        }) { baseUrl, _ ->
            val folder = OneDriveFolder(graphBaseOverride = baseUrl, tokenProvider = { "tok" })
            assertEquals("reader@outlook.com", folder.email())
            try {
                folder.prepare()
                fail("expected quota error")
            } catch (e: Sync.OneDriveError) {
                assertEquals(OneDriveErrorKind.QUOTA_EXCEEDED, e.apiError.kind)
                assertTrue(Sync.isReauthError(Sync.OneDriveSignedOut()))
            }
        }
    }
}
